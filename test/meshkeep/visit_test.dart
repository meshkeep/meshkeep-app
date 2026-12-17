// Meshkeep: depot visits from the event plan (meshkeep-spec#215): what a visit
// stores in `lastVisit`, a refresh that only reads, the area paths digest, the
// removal after the event and the area path editor, against the core's test
// depot, on a fake clock and with seeded randomness.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/provision.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_depot.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/clock.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/organiser/event_store.dart';
import 'package:meshcore_open/meshkeep/organiser/health/health_model.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_controller.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_screen.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_text.dart';
import 'package:meshcore_open/meshkeep/organiser/plan.dart';
import 'package:meshcore_open/meshkeep/organiser/visit/area_path_editor.dart';
import 'package:meshcore_open/meshkeep/organiser/visit/visit.dart';
import 'package:meshcore_open/meshkeep/organiser/visit/visit_session.dart';
import 'package:meshcore_open/meshkeep/organiser/visit/visit_text.dart';
import 'package:meshcore_open/meshkeep/provision/announcements.dart';
import 'package:meshcore_open/meshkeep/provision/client.dart';
import 'package:meshcore_open/meshkeep/provision/controller.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/provision/links.dart';
import 'package:meshcore_open/meshkeep/provision/messages.dart';
import 'package:meshcore_open/meshkeep/provision/plan_visit.dart';
import 'package:meshcore_open/meshkeep/provision/provision_screen.dart';
import 'package:meshcore_open/models/contact.dart';

// Fixed before the tests were written.
const seedDepot = 0x5eed0215;
const seedDraw = 0x5eed0216;
const seedPlan = 0x5eed0218;
const seedOther = 0x5eed0219;

const pw = 'correct horse';

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

class FakeTimer implements EngineTimer {
  FakeTimer(this.at, this.callback);

  final int at;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;
}

class FakeClock implements EngineClock {
  FakeClock(this.wall);

  int wall;
  int mono = 1000;
  final List<FakeTimer> timers = [];

  @override
  int get monoMs => mono;

  @override
  int? get unixS => wall;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) {
    final t = FakeTimer(atMonoMs, callback);
    timers.add(t);
    return t;
  }

  void advance(int ms) {
    final end = mono + ms;
    while (true) {
      final due = timers.where((t) => !t.cancelled && t.at <= end).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (due.isEmpty) break;
      final t = due.first;
      timers.remove(t);
      if (t.at > mono) mono = t.at;
      t.callback();
    }
    mono = end;
  }
}

Future<void> flush() async {
  for (var i = 0; i < 256; i++) {
    await Future<void>.value();
  }
}

class Lcg {
  Lcg(this.state);

  int state;

  Uint8List bytes(int n) => Uint8List.fromList([
    for (var i = 0; i < n; i++)
      () {
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        return (state >> 16) & 0xff;
      }(),
  ]);
}

/// A companion-build link to a [TestDepot] over USB.
class DepotLink implements ProvisionLink {
  DepotLink(this.depot);

  final TestDepot depot;
  final _out = StreamController<Uint8List>.broadcast(sync: true);
  final List<Uint8List> sent = [];

  /// Drops the reply to the next frame this takes, once.
  bool Function(Uint8List frame)? dropOnce;

  @override
  Stream<Uint8List> get frames => _out.stream;

  @override
  void setMode(ProvMode m) {}

  @override
  Future<void> close() async {}

  Iterable<int> get ops => [
    for (final f in sent)
      if (f[0] == cmdMeshkeep && f.length > 1) f[1],
  ];

  @override
  Future<void> send(Uint8List frame) async {
    sent.add(Uint8List.fromList(frame));
    if (frame[0] == cmdStockDeviceQuery) {
      _out.add(Uint8List.fromList([respStockDeviceInfo, 3, 0, 0]));
      return;
    }
    if (frame[0] == 1) {
      _out.add(Uint8List.fromList([respStockSelfInfo, 0, 0]));
      return;
    }
    for (final r in depot.rx(transport: 0, frame: frame)) {
      if (dropOnce != null && dropOnce!(frame)) {
        dropOnce = null;
        continue;
      }
      _out.add(Uint8List.fromList(r));
    }
  }
}

class _Links implements ProvisionLinks {
  _Links(this.depot);

  final TestDepot depot;
  final List<DepotLink> links = [];

  @override
  ProvisionPlatform get platform => ProvisionPlatform.usbAndBle;

  @override
  Future<List<String>> ports() async => const ['/dev/ttyACM0'];

  @override
  Future<ProvisionLink> openUsb(String port) async {
    final l = DepotLink(depot);
    links.add(l);
    return l;
  }

  @override
  ProvisionLink? connectedBle() => null;

  @override
  bool get connectedOther => false;
}

Uint8List p(List<int> b) => Uint8List.fromList(b);

Invite makeInvite({List<Uint8List>? depots, int seed = seedPlan}) =>
    createInvite(
      InviteDraft(
        eventName: 'Reading Half',
        validFrom: from,
        validUntil: until,
        depots: depots ?? const [],
      ),
      MkRng.seeded(seed: seed),
    );

Contact contact(
  String name, {
  int type = advTypeRepeater,
  int hops = 2,
  int width = 1,
  List<int>? path,
}) => Contact(
  publicKey: Uint8List.fromList(List.filled(32, name.codeUnitAt(0))),
  name: name,
  type: type,
  pathLength: hops,
  pathHashWidth: width,
  path: Uint8List.fromList(path ?? List.filled(hops * width, 0xaa)),
  lastSeen: DateTime.utc(2026, 1, 1),
);

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('a visit from the plan', () {
    late TestDepot depot;
    late _Links links;
    late FakeClock clock;
    late OrganiserController org;
    late String planId;

    setUp(() async {
      depot = TestDepot(espnow: true, seed: seedDepot);
      links = _Links(depot);
      clock = FakeClock(from + 60);
      org = OrganiserController(
        store: MemEventStore(),
        clock: clock,
        rng: MkRng.seeded(seed: seedPlan),
      );
      planId = await org.create(makeInvite());
      await org.addDepot(org.byId(planId)!, 'Church tower', [
        p([0x02, 0xaa, 0xbb]),
      ], '');
    });

    ProvisionController session(int index) {
      final c = ProvisionController(
        links: links,
        clock: clock,
        random: Lcg(seedDraw).bytes,
      );
      attachVisit(
        c,
        org.byId(planId)!,
        index,
        clock,
        (id, invite, visit) =>
            org.provisioned(planId, index, id, invite, visit),
      );
      return c;
    }

    Future<ProvisionController> firstVisit({String paths = '02 aa bb'}) async {
      final c = session(0);
      await c.connectUsb('p');
      await c.claim(pw);
      c.setInvite(org.byId(planId)!.parsed);
      await c.add(paths);
      await flush();
      return c;
    }

    test('first visit pins the ID, reissues and stores the facts', () async {
      final c = await firstVisit();
      final plan = org.byId(planId)!;
      final d = plan.depots.single;
      expect(d.state, DepotState.provisioned);
      expect(d.id, c.lastAdded);
      expect(plan.parsed.version, 2);
      expect(plan.parsed.depots.single, d.id);
      expect(d.visitDue, isFalse);

      final v = d.lastVisit!;
      expect(v['at'], from + 60);
      expect(v['depotId'], d.idHex);
      expect(v['firmware'], matches(RegExp(r'^\d+\.\d+\.\d+$')));
      expect(v['pathsMatch'], isTrue);
      expect(v['pathCount'], 1);
      final info = v['info']! as Map<String, Object?>;
      expect(info['maxChannels'], 9);
      expect(info['espnow'], 1);
      expect(info['espnowChannel'], 1);
      final anns = (v['announcements']! as List).cast<Map<String, Object?>>();
      expect(anns, hasLength(2));
      expect(anns.first, {'t': 0x5a, 'kind': 1, 'where': 1, 'prefixes': 3});

      // The keys the health dashboard reads.
      final facts = VisitFacts.fromJson(v);
      expect(facts.atUnixS, from + 60);
      expect(facts.epoch, depot.epochOf(depotId: d.id!));
      expect(facts.held, 0);
      expect(facts.oldestHeldS, 0);
      expect(facts.storeBytes, info['storeBytes']);
      expect(facts.storeUsed, info['storeUsed']);
      expect(facts.faults, 0);
      expect(facts.pathsDiffer, isFalse);
    });

    test('a refresh reads only and updates lastVisit', () async {
      final c1 = await firstVisit();
      final id = c1.lastAdded!;
      final before = org.byId(planId)!;
      await c1.finish();

      clock.wall = from + 600;
      final c2 = session(0);
      await c2.connectUsb('p');
      await c2.unlock(pw);
      c2.setInvite(before.parsed);
      await c2.refreshVisit();
      await flush();

      final after = org.byId(planId)!;
      expect(after.depots.single.lastVisit!['at'], from + 600);
      expect(after.depots.single.id, id);
      expect(after.parsed.version, before.parsed.version);
      expect(after.invite, before.invite);
      expect(after.depots.single.state, DepotState.provisioned);
      expect(depot.channels(), 1);
      // No record was sent: reads only.
      expect(links.links.last.ops, isNot(contains(opConfigure)));
      expect(links.links.last.ops, contains(opDepotAnnouncements));
    });

    test('a lost reply is resent without a second depot ID', () async {
      final c = session(0);
      await c.connectUsb('p');
      await c.claim(pw);
      c.setInvite(org.byId(planId)!.parsed);
      links.links.last.dropOnce = (f) => f[1] == opConfigure;
      final op = c.add('02 aa bb');
      await flush();
      clock.advance(2000);
      await op;
      await flush();
      expect(
        links.links.last.sent.where((f) => f[1] == opConfigure),
        hasLength(2),
      );
      expect(depot.channels(), 1);
      final plan = org.byId(planId)!;
      expect(plan.depots.single.id, c.lastAdded);
      expect(plan.parsed.version, 2);
      expect(plan.parsed.depots, hasLength(1));
    });

    test('paths that differ from the plan are flagged', () async {
      await firstVisit(paths: '02 cc dd');
      final d = org.byId(planId)!.depots.single;
      expect(d.lastVisit!['pathsMatch'], isFalse);
      expect(VisitFacts.fromJson(d.lastVisit).pathsDiffer, isTrue);
    });

    test('the plan digest is the depot digest of the same paths', () async {
      final c = await firstVisit();
      final plan = org.byId(planId)!;
      final want = planPathsDigest(
        plan.parsed.secret,
        plan.depots[0].areaPaths,
      );
      expect(hex(want!), hex(c.held.single.data.digest));
    });

    test('remove after the event clears the depot and the entry', () async {
      final c1 = await firstVisit();
      final id = c1.lastAdded!;
      await c1.finish();

      clock.wall = until + 3600;
      var plan = org.byId(planId)!;
      expect(planVisitOf(plan, 0, clock.wall).canRemoveAfter, isTrue);
      expect(planVisitOf(plan, 0, from).canRemoveAfter, isFalse);

      final c2 = session(0);
      await c2.connectUsb('p');
      await c2.unlock(pw);
      c2.setInvite(plan.parsed);
      await c2.remove(id);
      await flush();

      plan = org.byId(planId)!;
      final d = plan.depots.single;
      expect(depot.channels(), 0);
      expect(d.state, DepotState.retired);
      expect(d.lastVisit!['removed'], isTrue);
      expect(d.lastVisit!['depotId'], hex(id));
      expect(plan.retired, isEmpty);
      expect(plan.parsed.depots, isEmpty);
      expect(
        links.links.last.sent.where((f) => f[1] == opConfigure),
        hasLength(1),
      );
    });

    test('a replaced plan can still remove its depot', () async {
      final c1 = await firstVisit();
      final id = c1.lastAdded!;
      await c1.finish();
      final old = org.byId(planId)!;
      await org.issued(
        old,
        newSecretInvite(old.parsed, MkRng.seeded(seed: seedOther)),
      );
      var plan = org.byId(planId)!;
      expect(plan.replaced, isTrue);
      expect(planVisitOf(plan, 0, from).canRemoveAfter, isTrue);

      final c2 = session(0);
      await c2.connectUsb('p');
      await c2.unlock(pw);
      c2.setInvite(plan.parsed);
      await c2.remove(id);
      await flush();

      plan = org.byId(planId)!;
      expect(depot.channels(), 0);
      expect(plan.depots.single.state, DepotState.retired);
      expect(plan.depots.single.lastVisit!['removed'], isTrue);
    });

    test(
      'changing paths marks a visit; the next visit resends the record',
      () async {
        final c1 = await firstVisit();
        await c1.finish();
        var plan = org.byId(planId)!;
        await org.edit(
          plan,
          0,
          label: 'Church tower',
          paths: [
            p([0x02, 0xcc, 0xdd]),
          ],
          notes: '',
        );
        plan = org.byId(planId)!;
        expect(plan.depots.single.visitDue, isTrue);

        final c2 = session(0);
        await c2.connectUsb('p');
        await c2.unlock(pw);
        c2.setInvite(plan.parsed);
        await c2.add(plan.depots.single.areaPaths.map(hex).join('\n'));
        await flush();
        plan = org.byId(planId)!;
        expect(plan.depots.single.visitDue, isFalse);
        expect(plan.depots.single.lastVisit!['pathsMatch'], isTrue);
        expect(depot.channels(), 1);
      },
    );

    testWidgets('the screen shows the differing paths and the removal', (
      t,
    ) async {
      final c1 = await t.runAsync(firstVisit);
      final id = c1!.lastAdded!;
      await t.runAsync(c1.finish);
      clock.wall = until + 1;
      final plan = org.byId(planId)!;
      final c = ProvisionController(
        links: links,
        clock: clock,
        random: Lcg(seedDraw).bytes,
      );
      await t.pumpWidget(
        MaterialApp(
          home: MeshkeepProvisionScreen(
            controller: c,
            initialInvite: plan.parsed,
            // The plan has since changed its paths.
            visit: PlanVisit(
              depotId: id,
              canRemoveAfter: planVisitOf(plan, 0, clock.wall).canRemoveAfter,
              expectedDigest: planPathsDigest(plan.parsed.secret, [
                p([0x02, 0x11, 0x22]),
              ]),
            ),
          ),
        ),
      );
      await t.runAsync(() async {
        await c.connectUsb('p');
        await c.unlock(pw);
      });
      await t.pump();
      expect(find.byKey(const Key('provision-paths-differ')), findsOneWidget);
      expect(find.text(ProvText.pathsDiffer), findsOneWidget);
      expect(find.byKey(const Key('provision-read')), findsOneWidget);
      await t.tap(find.byKey(const Key('provision-remove-event')));
      await t.pumpAndSettle();
      await t.tap(find.text(ProvText.removeAfter).last);
      await t.runAsync(flush);
      await t.pumpAndSettle();
      expect(depot.channels(), 0);
      expect(c.lastRemoved, id);
    });
  });

  group('area path editor', () {
    test('repeaters are offered by name, as 2-byte key prefixes', () {
      final choices = repeaterChoices([
        contact('Zulu'),
        contact('alpha'),
        contact('Chat', type: 1),
      ]);
      expect([for (final c in choices) c.name], ['alpha', 'Zulu']);
      expect(choices[0].prefixHex, '6161');
      expect(choices[1].prefixHex, '5a5a');
    });

    test('a path is 0x40|n then the prefixes in order, ending at the last', () {
      final a = RepeaterChoice('A', p([0x11, 0x22]));
      final b = RepeaterChoice('B', p([0x33, 0x44]));
      expect(hex(areaPathOf([a])), '411122');
      expect(hex(areaPathOf([a, b])), '4211223344');
      expect(parseAreaPath(hex(areaPathOf([a, b]))), isNotNull);
    });

    testWidgets('the picker builds one path in the order tapped', (t) async {
      final choices = [
        for (var i = 0; i < 3; i++) RepeaterChoice('R$i', p([0x10 + i, 0x20])),
      ];
      final ctl = TextEditingController(text: '02aabb');
      addTearDown(ctl.dispose);
      t.view.physicalSize = const Size(800, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AreaPathField(controller: ctl, choices: choices),
          ),
        ),
      );
      await t.tap(find.byKey(const Key('area-pick')));
      await t.pumpAndSettle();
      expect(
        t.widget<TextButton>(find.byKey(const Key('area-pick-done'))).onPressed,
        isNull,
      );
      await t.tap(find.byKey(const Key('area-choice-2')));
      await t.tap(find.byKey(const Key('area-choice-0')));
      await t.pump();
      await t.tap(find.byKey(const Key('area-pick-done')));
      await t.pumpAndSettle();
      expect(ctl.text.split('\n'), ['02aabb', '4212201020']);
    });

    testWidgets('no more than 8 paths: the picker is off at 8', (t) async {
      final choices = [
        RepeaterChoice('R', p([0x10, 0x20])),
      ];
      final ctl = TextEditingController(
        text: [for (var i = 0; i < 7; i++) '01aabb'].join('\n'),
      );
      addTearDown(ctl.dispose);
      t.view.physicalSize = const Size(800, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AreaPathField(controller: ctl, choices: choices),
          ),
        ),
      );
      expect(
        t.widget<TextButton>(find.byKey(const Key('area-pick'))).onPressed,
        isNotNull,
      );
      await t.tap(find.byKey(const Key('area-pick')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('area-choice-0')));
      await t.pump();
      await t.tap(find.byKey(const Key('area-pick-done')));
      await t.pumpAndSettle();
      expect(ctl.text.split('\n'), hasLength(8));
      expect(ctl.text.split('\n').last, '411020');
      expect(find.textContaining(VisitText.pathsCount(8, 8)), findsOneWidget);
      expect(
        t.widget<TextButton>(find.byKey(const Key('area-pick'))).onPressed,
        isNull,
      );
    });

    testWidgets('no radio paths: hex only', (t) async {
      final ctl = TextEditingController();
      addTearDown(ctl.dispose);
      t.view.physicalSize = const Size(800, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AreaPathField(controller: ctl, choices: const []),
          ),
        ),
      );
      expect(find.byKey(const Key('area-pick')), findsNothing);
      expect(find.byKey(const Key('depot-paths')), findsOneWidget);
    });

    testWidgets('the depot dialog picks from the radio', (t) async {
      final org = OrganiserController(
        store: MemEventStore(),
        clock: FakeClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
      final id = await org.create(makeInvite());
      t.view.physicalSize = const Size(800, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: OrganiserScreen(
            controller: org,
            env: OrganiserEnv(
              clock: FakeClock(from),
              rng: MkRng.seeded(seed: seedPlan),
              offsetAt: (_) => Duration.zero,
              pickTime: (context, current) async => from,
              openProvision: (context, plan, index, report) async {},
              repeaters: () => [
                RepeaterChoice('Hill', p([0x01, 0x42])),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-add-depot')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('depot-label')), 'Hill top');
      await t.tap(find.byKey(const Key('area-pick')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('area-choice-0')));
      await t.pump();
      await t.tap(find.byKey(const Key('area-pick-done')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('depot-save')));
      await t.pumpAndSettle();
      expect(hex(org.byId(id)!.depots.single.areaPaths.single), '410142');
    });
  });

  group('last visit panel', () {
    testWidgets('the depot card shows what the depot reported', (t) async {
      final org = OrganiserController(
        store: MemEventStore(),
        clock: FakeClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
      final id = await org.create(
        makeInvite(
          depots: [
            p([1, 2, 3, 4]),
          ],
        ),
      );
      final plan = org.byId(id)!;
      final visit = buildVisit(
        atUnixS: from + 5,
        firmware: '0.4.0',
        depotId: p([1, 2, 3, 4]),
        info: const ProvDepotInfo(
          passwordSet: true,
          unlocked: true,
          transport: 0,
          channels: 1,
          maxChannels: 9,
          storeState: 0,
          storeBytes: 2000,
          storeUsed: 500,
          runningS: 100,
          faults: 0,
          espnow: 1,
          espnowChannel: 6,
        ),
        channel: ProvChannelRead(
          hash: 1,
          depotId: p([1, 2, 3, 4]),
          epoch: 258,
          held: 3,
          oldestS: 125,
          pathCount: 1,
          digest: p([1, 2, 3, 4]),
        ),
        announcements: const [
          Announcement(timeS: 90, kind: 1, where: 2, prefixes: 4),
          Announcement(timeS: 30, kind: 0, where: 0, prefixes: 0),
        ],
        expectedDigest: p([9, 9, 9, 9]),
      );
      await org.store.put(
        plan.copyWith(depots: [plan.depots.single.copyWith(lastVisit: visit)]),
      );
      await org.load();
      t.view.physicalSize = const Size(800, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: OrganiserScreen(
            controller: org,
            env: OrganiserEnv(
              clock: FakeClock(from),
              rng: MkRng.seeded(seed: seedPlan),
              offsetAt: (_) => Duration.zero,
              pickTime: (context, current) async => from,
              openProvision: (context, plan, index, report) async {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('depot-paths-differ')), findsOneWidget);
      expect(find.text(VisitText.pathsDiffer), findsOneWidget);
      await t.tap(find.byKey(const Key('depot-visit-tile')));
      await t.pumpAndSettle();
      expect(find.text('0.4.0'), findsOneWidget);
      expect(find.text('500 of 2000 bytes (25 %)'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.text('2 min'), findsOneWidget);
      expect(find.text('258'), findsOneWidget);
      expect(find.text(VisitText.on(6)), findsOneWidget);
      expect(
        find.textContaining('1 min up: new prefixes (4), area path 2'),
        findsOneWidget,
      );
      expect(find.textContaining('30 s up: idle, zero-hop'), findsOneWidget);
      // A provisioned depot offers a visit, not provisioning.
      expect(find.text(VisitText.visit), findsOneWidget);
      expect(find.text(OrgText.provision), findsNothing);
    });
  });

  group('announcements reply', () {
    test('entries are read newest first; a malformed body is refused', () {
      final a = parseAnnouncements([1, 1, 10, 0, 0, 0, 1, 0xFF, 2]);
      expect(a!.channels, 1);
      expect(a.entries.single.timeS, 10);
      expect(a.entries.single.where, 0xFF);
      expect(parseAnnouncements([1])!.entries, isEmpty);
      expect(parseAnnouncements([1, 1, 10, 0]), isNull);
      expect(parseAnnouncements([]), isNull);
      expect(parseAnnouncements([1, 9, ...List.filled(63, 0)]), isNull);
    });
  });
}
