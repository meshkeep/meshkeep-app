// Meshkeep: the Organiser section's plans, store, actions and screens
// (meshkeep-spec#213), through the real core on the host VM, a fake clock and
// seeded randomness.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/invite/invite_text.dart';
import 'package:meshcore_open/meshkeep/organiser/event_store.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_controller.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_screen.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_text.dart';
import 'package:meshcore_open/meshkeep/organiser/plan.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_ops.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart' show hex, unhex;

import 'support/fake_clock.dart' show FixedClock;

// Fixed before the tests were written.
const seedPlan = 0x5eed0213;
const seedOther = 0x5eed0214;

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

Uint8List depot(int n) => Uint8List.fromList([n, n, n, n]);

// 1-byte hash size, 2 hops: 0x02 then 2 bytes.
Uint8List path(int n) => Uint8List.fromList([0x02, n, n + 1]);

Invite makeInvite({List<Uint8List>? depots, int seed = seedPlan}) =>
    createInvite(
      InviteDraft(
        eventName: 'Reading Half',
        validFrom: from,
        validUntil: until,
        depots: depots ?? [depot(1), depot(2)],
      ),
      MkRng.seeded(seed: seed),
    );

EventPlan makePlan({List<Uint8List>? depots}) =>
    planFromInvite(makeInvite(depots: depots), '00000000000000a1', from);

EventPlan withPlanned(EventPlan p, String label, {int pathSeed = 0x10}) =>
    addPlannedDepot(p, label, [path(pathSeed)], from, notes: 'n-$label');

/// Plans in memory whose writes wait for [release] while [hold] is set, and
/// whose reads or writes fail when told to.
class _GatedStore extends MemEventStore {
  bool hold = false;
  bool failPut = false;
  bool failList = false;
  final List<Completer<void>> waiting = [];

  void release() {
    for (final w in waiting) {
      w.complete();
    }
    waiting.clear();
  }

  @override
  Future<List<EventPlan>> list() async {
    if (failList) throw const FileSystemException('locked');
    return super.list();
  }

  @override
  Future<void> put(EventPlan plan) async {
    if (failPut) throw const FileSystemException('disk full');
    if (hold) {
      final w = Completer<void>();
      waiting.add(w);
      await w.future;
    }
    return super.put(plan);
  }
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('plan json', () {
    test('round trip keeps unknown fields, format first', () {
      var p = withPlanned(makePlan(), 'Church tower');
      p = EventPlan.fromJson({
        ...p.toJson(),
        'future': {'a': 1},
        'depots': [
          for (final d in p.toJson()['depots']! as List<Object?>)
            {...(d! as Map<String, Object?>), 'dFuture': 'x'},
        ],
      });
      final text = jsonEncode(p.toJson());
      expect(text, startsWith('{"format":1,'));
      final back = EventPlan.fromJson(
        Map<String, Object?>.from(jsonDecode(text) as Map),
      );
      expect(back.toJson(), p.toJson());
      expect(back.extra['future'], {'a': 1});
      expect(back.depots.last.extra['dFuture'], 'x');
      expect(back.depots.last.label, 'Church tower');
      expect(hex(back.depots.last.areaPaths.single), '021011');
    });

    test('a later format or a damaged plan is refused', () {
      final j = makePlan().toJson();
      expect(
        () => EventPlan.fromJson({...j, 'format': 2}),
        throwsA(isA<PlanFormatException>()),
      );
      expect(
        () => EventPlan.fromJson({...j}..remove('invite')),
        throwsA(isA<PlanFormatException>()),
      );
      expect(
        () => EventPlan.fromJson({
          ...j,
          'depots': [
            {'label': 'x', 'state': 'planned', 'id': 'zz'},
          ],
        }),
        throwsA(isA<PlanFormatException>()),
      );
    });

    test('labels are 1 to 32 characters', () {
      expect(labelFits(''), isFalse);
      expect(labelFits('  '), isFalse);
      expect(labelFits('a' * 32), isTrue);
      expect(labelFits('a' * 33), isFalse);
    });
  });

  group('actions', () {
    test('create: provisioned depots from the invite, version 1', () {
      final p = makePlan();
      expect(p.parsed.version, 1);
      expect(p.depots.map((d) => d.state), everyElement(DepotState.provisioned));
      expect(p.depots.map((d) => d.idHex), ['01010101', '02020202']);
      expect(p.replaced, isFalse);
    });

    test('reissue: version + 1, pins only provisioned depots', () {
      var p = withPlanned(makePlan(), 'Not yet');
      expect(p.depots, hasLength(3));
      final next = reissuePlan(p, from);
      expect(next.parsed.version, 2);
      expect(next.parsed.secret, p.parsed.secret);
      expect(next.parsed.depots.map(depotHex), ['01010101', '02020202']);
      expect(next.depots.last.state, DepotState.planned);
      // The base for the form leaves out anything not provisioned.
      p = p.copyWith(
        depots: [
          p.depots[0].copyWith(state: DepotState.retired),
          ...p.depots.skip(1),
        ],
      );
      expect(pinnedInvite(p).depots.map(depotHex), ['02020202']);
    });

    test('retire: ID leaves the invite and joins retired', () {
      final p = makePlan();
      final next = retireDepot(p, 0, from);
      expect(next.parsed.version, 2);
      expect(next.parsed.depots.map(depotHex), ['02020202']);
      expect(next.retired.map(depotHex), ['01010101']);
      expect(next.depots[0].state, DepotState.retired);
      expect(next.depots[1].state, DepotState.provisioned);
      expect(
        () => retireDepot(withPlanned(p, 'x'), 2, from),
        throwsStateError,
      );
    });

    test('new secret: a different secret, copies, replaced and read-only', () {
      var p = makePlan();
      p = editDepot(p, 0, from, label: 'Church tower', areaPaths: [path(5)]);
      p = retireDepot(p, 1, from);
      final r = newSecretPlan(p, MkRng.seeded(seed: seedOther), from + 60);
      expect(r.created.parsed.secret, isNot(p.parsed.secret));
      expect(r.created.parsed.version, 1);
      expect(r.created.parsed.eventName, 'Reading Half');
      expect(r.created.parsed.depots, isEmpty);
      expect(r.created.planId, isNot(p.planId));
      // The retired depot is not carried over.
      expect(r.created.depots, hasLength(1));
      final d = r.created.depots.single;
      expect(d.label, 'Church tower');
      expect(d.areaPaths.map(hex), ['020506']);
      expect(d.state, DepotState.planned);
      expect(d.id, isNull);
      expect(d.lastVisit, isNull);
      expect(r.replaced.replaced, isTrue);
      expect(r.replaced.replacedBy, r.created.planId);
      expect(() => reissuePlan(r.replaced, from), throwsStateError);
      expect(() => retireDepot(r.replaced, 0, from), throwsStateError);
      expect(() => withPlanned(r.replaced, 'x'), throwsStateError);
      expect(
        () => newSecretPlan(r.replaced, MkRng.seeded(seed: seedOther), from),
        throwsStateError,
      );
    });

    test('the same seed gives the same new secret', () {
      final p = makePlan();
      final a = newSecretPlan(p, MkRng.seeded(seed: seedOther), from);
      final b = newSecretPlan(p, MkRng.seeded(seed: seedOther), from);
      expect(a.created.invite, b.created.invite);
      expect(a.created.planId, b.created.planId);
    });

    test('depot fields: label and path limits, visit due on a path change', () {
      var p = makePlan();
      expect(
        () => addPlannedDepot(p, '', [], from),
        throwsArgumentError,
      );
      expect(
        () => addPlannedDepot(p, 'x', [for (var i = 0; i < 9; i++) path(i)], from),
        throwsArgumentError,
      );
      p = editDepot(p, 0, from, label: 'A', areaPaths: [path(1)]);
      expect(p.depots[0].visitDue, isTrue);
      // Planned depots have nothing to visit yet.
      p = withPlanned(p, 'B');
      p = editDepot(p, 2, from, label: 'B2', areaPaths: [path(9)]);
      expect(p.depots[2].visitDue, isFalse);
      p = removePlannedDepot(p, 2, from);
      expect(p.depots, hasLength(2));
      expect(() => removePlannedDepot(p, 0, from), throwsStateError);
    });

    test('only an added depot passes addsOnlyDepot', () {
      final old = makeInvite();
      final added = inviteWithDepot(old, depot(7));
      expect(addsOnlyDepot(old, added), isTrue);
      expect(addsOnlyDepot(old, old), isFalse);
      expect(
        addsOnlyDepot(old, reissueInvite(old, InviteDraft.fromInvite(old))),
        isFalse,
      );
      final moved = reissueInvite(
        old,
        InviteDraft(
          validFrom: from,
          validUntil: until + 1,
          depots: [...old.depots, depot(7)],
          espnowChannel: old.espnowChannel,
        ),
      );
      expect(addsOnlyDepot(old, moved), isFalse);
      final otherSecret = createInvite(
        InviteDraft(
          eventName: old.eventName,
          validFrom: old.validFrom,
          validUntil: old.validUntil,
          depots: [...old.depots, depot(7)],
          region: old.region,
          espnowChannel: old.espnowChannel,
        ),
        MkRng.seeded(seed: seedOther),
      );
      expect(addsOnlyDepot(old, otherSecret), isFalse);
    });

    test('a visit pins the new depot and stores the last visit', () {
      var p = withPlanned(makePlan(depots: []), 'Tower');
      final id = depot(7);
      final inv = inviteWithDepot(p.parsed, id);
      final visit = <String, Object?>{'at': from + 5};
      p = recordProvisioned(p, 0, id, inv, visit, from + 5);
      expect(p.depots.single.state, DepotState.provisioned);
      expect(p.depots.single.idHex, '07070707');
      expect(p.depots.single.lastVisit, visit);
      expect(p.parsed.version, 2);
      expect(p.parsed.depots.map(depotHex), ['07070707']);
    });
  });

  group('visit and adopt rules', () {
    test('a visit never overwrites a depot ID or reuses another entry', () {
      var p = makePlan();
      final id = depot(9);
      final inv = inviteWithDepot(p.parsed, id);
      final q = recordProvisioned(p, 0, id, inv, {'at': 1}, from);
      expect(q.depots[0].idHex, '01010101');
      expect(q.depots[0].lastVisit, isNull);
      expect(q.depots.map((d) => d.idHex), contains('09090909'));
      // An ID that is another entry's is not taken either.
      p = withPlanned(makePlan(), 'T');
      final r = recordProvisioned(
        p,
        2,
        depot(1),
        inviteWithDepot(p.parsed, depot(3)),
        {'at': 1},
        from,
      );
      expect(r.depots[2].id, isNull);
    });

    test('a removal or setting change from a visit is taken', () {
      final p = makePlan();
      final next = inviteWithoutDepot(p.parsed, depot(1));
      final q = recordInvite(p, next, from);
      expect(q.parsed.version, 2);
      expect(q.retired.map(depotHex), ['01010101']);
      expect(identical(recordInvite(q, next, from), q), isTrue);
    });

    test('adopting a known event opens or updates its plan', () async {
      final c = OrganiserController(
        store: MemEventStore(),
        clock: FixedClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
      final inv = makeInvite(depots: []);
      final id = await c.create(inv);
      expect(await c.adopt(inv), id);
      final v2 = reissueInvite(inv, InviteDraft.fromInvite(inv));
      expect(await c.adopt(v2), id);
      expect(c.plans, hasLength(1));
      expect(c.byId(id)!.parsed.version, 2);
      expect(await c.adopt(inv), id);
      expect(c.byId(id)!.parsed.version, 2);
    });

    test('provisioned reports run in order', () async {
      final c = OrganiserController(
        store: MemEventStore(),
        clock: FixedClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
      final id = await c.create(makeInvite(depots: []));
      await c.addDepot(c.byId(id)!, 'A', [], '');
      await c.addDepot(c.byId(id)!, 'B', [], '');
      final base = c.byId(id)!.parsed;
      final a = depot(5);
      final b = depot(6);
      final inA = inviteWithDepot(base, a);
      final inB = inviteWithDepot(inA, b);
      final f1 = c.provisioned(id, 0, a, inA, {'at': 1});
      final f2 = c.provisioned(id, 1, b, inB, {'at': 2});
      await Future.wait([f1, f2]);
      final p = c.byId(id)!;
      expect(p.depots.map((d) => d.idHex), ['05050505', '06060606']);
      expect(p.parsed.version, 3);
    });
  });

  group('store', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('mk-plans'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('files: put, get, list, delete, skip damage, refuse odd ids', () async {
      final s = FileEventStore(() async => dir);
      final a = makePlan();
      await s.put(a);
      await s.put(a.copyWith(updatedAt: from + 1));
      File('${dir.path}/meshkeep/plans/ffffffffffffffff.json')
          .writeAsStringSync('{not json');
      final list = await s.list();
      expect(list, hasLength(1));
      expect((await s.get(a.planId))!.updatedAt, from + 1);
      expect(await s.get('0000000000000000'), isNull);
      await expectLater(s.get('../x'), throwsArgumentError);
      await s.delete(a.planId);
      expect(await s.list(), isEmpty);
    });

    test('the memory store round trips like the files', () async {
      final s = MemEventStore();
      final a = withPlanned(makePlan(), 'Tower');
      await s.put(a);
      expect((await s.get(a.planId))!.toJson(), a.toJson());
      await s.delete(a.planId);
      expect(await s.list(), isEmpty);
    });
  });

  group('controller', () {
    test('create pins no depot: only a provisioning visit does', () async {
      final c = OrganiserController(
        store: MemEventStore(),
        clock: FixedClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
      // IDs nobody provisioned, as the old form let an organiser type.
      final id = await c.create(makeInvite());
      var p = c.byId(id)!;
      expect(p.depots, isEmpty);
      expect(p.parsed.depots, isEmpty);
      expect(p.parsed.eventName, 'Reading Half');

      await c.addDepot(p, 'Church tower', [], '');
      p = c.byId(id)!;
      expect(p.depots.single.state, DepotState.planned);
      // Updating the invite pins nothing new.
      await c.issued(p, reissueInvite(p.parsed, InviteDraft.fromInvite(p.parsed)));
      p = c.byId(id)!;
      expect(p.depots.single.state, DepotState.planned);
      expect(p.parsed.depots, isEmpty);

      await c.provisioned(
        id,
        0,
        depot(9),
        inviteWithDepot(p.parsed, depot(9)),
        {'at': from + 60},
      );
      p = c.byId(id)!;
      expect(p.depots.single.state, DepotState.provisioned);
      expect(p.parsed.depots.map(depotHex), ['09090909']);
    });

    test('create, reissue, new secret and delete persist', () async {
      final store = MemEventStore();
      final clock = FixedClock(from);
      final c = OrganiserController(
        store: store,
        clock: clock,
        rng: MkRng.seeded(seed: seedPlan),
      );
      final id = await c.create(makeInvite(depots: []));
      expect(c.plans.single.planId, id);
      expect(c.plans.single.createdAt, from);

      var plan = c.byId(id)!;
      final next = reissueInvite(
        plan.parsed,
        InviteDraft.fromInvite(plan.parsed),
      );
      expect(await c.issued(plan, next), id);
      plan = c.byId(id)!;
      expect(plan.parsed.version, 2);

      clock.now = from + 600;
      final newSecret = newSecretInvite(plan.parsed, MkRng.seeded(seed: seedOther));
      final newId = await c.issued(plan, newSecret);
      expect(newId, isNot(id));
      expect(c.byId(id)!.replaced, isTrue);
      expect(c.byId(newId)!.replaced, isFalse);
      // Live plans come first.
      expect(c.plans.first.planId, newId);
      expect((await store.list()), hasLength(2));

      await c.deleteReplaced(c.byId(newId)!);
      expect(c.plans, hasLength(2));
      await c.deleteReplaced(c.byId(id)!);
      expect(c.plans.single.planId, newId);
    });
  });

  group('screens', () {
    late OrganiserController controller;
    late _GatedStore store;
    late List<String> calls;
    late ProvisionReport? lastReport;

    OrganiserEnv env({
      int pick = from - 3600,
      Future<String?> Function(BuildContext)? scanner,
    }) => OrganiserEnv(
      clock: FixedClock(from),
      rng: MkRng.seeded(seed: seedPlan),
      offsetAt: (_) => Duration.zero,
      pickTime: (context, current) async => pick,
      openProvision: (context, plan, index, report) async {
        calls.add('${plan.planId}:$index');
        lastReport = report;
      },
      scanner: scanner,
    );

    setUp(() {
      calls = [];
      lastReport = null;
      store = _GatedStore();
      controller = OrganiserController(
        store: store,
        clock: FixedClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
    });

    Future<void> pump(
      WidgetTester t, {
      double width = 800,
      OrganiserEnv? e,
    }) async {
      t.view.physicalSize = Size(width, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: OrganiserScreen(controller: controller, env: e ?? env()),
        ),
      );
      await t.pumpAndSettle();
    }

    testWidgets('empty list says so', (t) async {
      await pump(t);
      expect(find.text(OrgText.noEvents), findsOneWidget);
    });

    testWidgets('create form: name, window and region rules', (t) async {
      // The picker answers before the start, so the window is backwards.
      await pump(t);
      await t.tap(find.byKey(const Key('org-new')));
      await t.pumpAndSettle();

      await t.tap(find.text(InviteText.create));
      await t.pumpAndSettle();
      expect(find.text(InviteText.needName), findsOneWidget);
      expect(controller.plans, isEmpty);

      await t.enterText(find.byType(TextField).first, 'Reading Half');
      await t.tap(find.byKey(const ValueKey('until-field')));
      await t.pumpAndSettle();
      await t.tap(find.text(InviteText.create));
      await t.pumpAndSettle();
      expect(find.text(InviteText.endBeforeStart), findsOneWidget);
      expect(controller.plans, isEmpty);
    });

    testWidgets('create form: a bad region is refused, a good form creates',
        (t) async {
      await pump(t, e: env(pick: until + 86400));
      await t.tap(find.byKey(const Key('org-new')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Reading Half');
      await t.tap(find.byKey(const ValueKey('invite-advanced')));
      await t.pumpAndSettle();
      await t.enterText(find.widgetWithText(TextField, InviteText.region), 'reading');
      await t.tap(find.text(InviteText.create));
      await t.pumpAndSettle();
      expect(find.text(InviteText.badRegion), findsOneWidget);
      expect(controller.plans, isEmpty);

      await t.enterText(
        find.widgetWithText(TextField, InviteText.region),
        '#reading-1',
      );
      await t.tap(find.text(InviteText.create));
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(1));
      expect(controller.plans.single.parsed.region, '#reading-1');
      // The new event opens.
      expect(find.byType(EventDetailView), findsOneWidget);
    });

    testWidgets('retire asks first; cancel keeps the depot', (t) async {
      await controller.adopt(makeInvite());
      await pump(t);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('depot-retire')), findsNWidgets(2));

      await t.tap(find.byKey(const Key('depot-retire')).first);
      await t.pumpAndSettle();
      expect(find.text(OrgText.retireBody), findsOneWidget);
      await t.tap(find.text(OrgText.cancel));
      await t.pumpAndSettle();
      expect(controller.plans.single.parsed.version, 1);

      await t.tap(find.byKey(const Key('depot-retire')).first);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-confirm')));
      await t.pumpAndSettle();
      final p = controller.plans.single;
      expect(p.parsed.version, 2);
      expect(p.retired.map(depotHex), ['01010101']);
      expect(find.text(OrgText.retiredTitle), findsOneWidget);
      expect(find.byKey(const Key('depot-retire')), findsOneWidget);
    });

    testWidgets('a replaced plan shows no edit actions', (t) async {
      final id = await controller.adopt(makeInvite());
      final plan = controller.byId(id)!;
      await controller.issued(
        plan,
        newSecretInvite(plan.parsed, MkRng.seeded(seed: seedOther)),
      );
      await pump(t);
      await t.tap(find.text(OrgText.replaced));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('org-replaced')), findsOneWidget);
      for (final k in [
        'org-share',
        'org-reissue',
        'org-add-depot',
        'depot-provision',
        'depot-edit',
        'depot-retire',
        'depot-remove',
      ]) {
        expect(find.byKey(Key(k)), findsNothing, reason: k);
      }
      expect(find.byKey(const Key('org-open-new')), findsOneWidget);
    });

    testWidgets('two panes from 900 wide, one below', (t) async {
      await controller.adopt(makeInvite());
      await pump(t, width: 1000);
      expect(find.text(OrgText.pickEvent), findsOneWidget);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      expect(find.byType(EventDetailView), findsOneWidget);
      // The list is still on screen beside it.
      expect(find.byKey(ValueKey('event-${controller.plans.single.planId}')),
          findsOneWidget);

      await pump(t, width: 600);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      expect(find.byType(EventDetailView), findsOneWidget);
      expect(find.byKey(ValueKey('event-${controller.plans.single.planId}')),
          findsNothing);
    });

    testWidgets('add a depot, then provision it from the plan', (t) async {
      final id = await controller.create(makeInvite(depots: []));
      await pump(t);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const Key('org-add-depot')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('depot-save')));
      await t.pumpAndSettle();
      expect(find.text(OrgText.needLabel), findsOneWidget);
      await t.enterText(find.byKey(const Key('depot-label')), 'Church tower');
      await t.enterText(find.byKey(const Key('depot-paths')), 'zz');
      await t.tap(find.byKey(const Key('depot-save')));
      await t.pumpAndSettle();
      expect(find.text(OrgText.badPath), findsOneWidget);
      await t.enterText(find.byKey(const Key('depot-paths')), '02aabb');
      await t.tap(find.byKey(const Key('depot-save')));
      await t.pumpAndSettle();
      expect(controller.byId(id)!.depots.single.label, 'Church tower');
      expect(find.text(OrgText.noId), findsOneWidget);
      expect(find.text(OrgText.planned), findsOneWidget);
      expect(find.text(OrgText.provisioned), findsNothing);

      await t.tap(find.byKey(const Key('depot-provision')));
      await t.pumpAndSettle();
      expect(calls, ['$id:0']);

      // The provisioning screen reports the channel it added.
      final plan = controller.byId(id)!;
      final newId = unhex('0a0b0c0d')!;
      unawaited(lastReport!(
        newId,
        inviteWithDepot(plan.parsed, newId),
        {'at': from + 30},
      ));
      await t.pumpAndSettle();
      final d = controller.byId(id)!.depots.single;
      expect(d.state, DepotState.provisioned);
      expect(d.idHex, '0a0b0c0d');
      expect(controller.byId(id)!.parsed.version, 2);
      expect(find.text(OrgText.lastVisit('2026-01-02 00:00')), findsOneWidget);
      expect(find.text(OrgText.provisioned), findsOneWidget);
    });

    testWidgets('Add a depot explains both kinds and links out', (t) async {
      final opened = <Uri>[];
      final base = env();
      await controller.create(makeInvite(depots: []));
      await pump(
        t,
        e: OrganiserEnv(
          clock: base.clock,
          rng: base.rng,
          offsetAt: base.offsetAt,
          pickTime: base.pickTime,
          openProvision: base.openProvision,
          openLink: (u) async => opened.add(u),
        ),
      );
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-add-depot')));
      await t.pumpAndSettle();
      expect(find.text(OrgText.hostTitle), findsOneWidget);
      expect(find.text(OrgText.firmwareTitle), findsOneWidget);
      expect(find.text(OrgText.firmwareBoards), findsOneWidget);
      await t.tap(find.byKey(const Key('depot-guide')));
      await t.tap(find.byKey(const Key('depot-firmware')));
      await t.pump();
      expect(opened, [
        Uri.parse('https://meshkeep.github.io/guides/depot.html'),
        Uri.parse('https://github.com/meshkeep/meshkeep-firmware/releases'),
      ]);
    });

    testWidgets('a pasted mkhost invite pins its depot as Provisioned', (
      t,
    ) async {
      final id = await controller.create(makeInvite(depots: []));
      final plan = controller.byId(id)!;
      // mkhost provisioned a depot and updated the invite with its ID.
      final fromHost = inviteWithDepot(plan.parsed, depot(7));
      await pump(t);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-add-depot')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('depot-paste')));
      await t.pumpAndSettle();
      await t.enterText(
        find.byKey(const Key('org-paste-field')),
        buildInvite(invite: fromHost),
      );
      await t.pump();
      await t.tap(find.byKey(const Key('org-paste-add')));
      await t.pumpAndSettle();
      final d = controller.byId(id)!.depots.single;
      expect(d.idHex, '07070707');
      expect(d.state, DepotState.provisioned);
      expect(controller.plans, hasLength(1));
    });

    testWidgets('Update invite scans an invite that only adds a depot', (
      t,
    ) async {
      final id = await controller.adopt(makeInvite());
      final plan = controller.byId(id)!;
      final added = inviteWithDepot(plan.parsed, depot(7));
      await pump(t, e: env(scanner: (_) async => buildInvite(invite: added)));
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-reissue')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-update-scan')));
      await t.pumpAndSettle();
      final p = controller.byId(id)!;
      expect(p.parsed.version, 2);
      expect(
        p.parsed.depots.map(depotHex),
        ['01010101', '02020202', '07070707'],
      );
      expect(p.depots.last.state, DepotState.provisioned);
      expect(p.depots.last.idHex, '07070707');
      expect(find.byType(EventDetailView), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('Update invite pastes an invite that only adds a depot', (
      t,
    ) async {
      final id = await controller.adopt(makeInvite());
      final plan = controller.byId(id)!;
      final added = buildInvite(
        invite: inviteWithDepot(plan.parsed, depot(8)),
      );
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': added};
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await pump(t);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-reissue')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-update-paste')));
      await t.pumpAndSettle();
      final p = controller.byId(id)!;
      expect(p.parsed.version, 2);
      expect(p.parsed.depots.map(depotHex).last, '08080808');
      expect(p.depots.last.state, DepotState.provisioned);
      expect(find.byType(EventDetailView), findsOneWidget);
    });

    testWidgets('Update invite refuses an invite that changes more than a depot', (
      t,
    ) async {
      final id = await controller.adopt(makeInvite());
      final plan = controller.byId(id)!;
      final changed = reissueInvite(
        plan.parsed,
        InviteDraft(
          validFrom: plan.parsed.validFrom,
          validUntil: plan.parsed.validUntil + 60,
          depots: [...plan.parsed.depots, depot(7)],
          espnowChannel: plan.parsed.espnowChannel,
        ),
      );
      await pump(t, e: env(scanner: (_) async => buildInvite(invite: changed)));
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-reissue')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-update-scan')));
      await t.pumpAndSettle();
      expect(find.text(InviteText.onlyAddedDepot), findsOneWidget);
      expect(controller.byId(id)!.parsed.version, 1);
      expect(find.byKey(const Key('org-update-scan')), findsOneWidget);
    });

    testWidgets('new secret on then off keeps the depots', (t) async {
      final id = await controller.adopt(makeInvite());
      await pump(t);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-reissue')));
      await t.pumpAndSettle();
      await t.tap(find.text(InviteText.newSecret));
      await t.pumpAndSettle();
      await t.tap(find.text(InviteText.newSecret));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('invite-submit')));
      await t.pumpAndSettle();
      final p = controller.byId(id)!;
      expect(p.parsed.version, 2);
      expect(p.parsed.depots.map(depotHex), ['01010101', '02020202']);
      expect(p.retired, isEmpty);
      expect(controller.plans, hasLength(1));
    });

    testWidgets('a double tap on Create makes one event', (t) async {
      await pump(t, e: env(pick: until + 86400));
      await t.tap(find.byKey(const Key('org-new')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Reading Half');
      store.hold = true;
      await t.tap(find.text(InviteText.create));
      await t.pump();
      await t.tap(find.text(InviteText.create), warnIfMissed: false);
      await t.pump();
      store.hold = false;
      store.release();
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(1));
      // One pop: the Organiser is still open, on the new event.
      expect(find.byType(OrganiserScreen, skipOffstage: false), findsOneWidget);
      expect(find.byType(EventDetailView), findsOneWidget);
    });

    testWidgets('a store error on Create shows on the form', (t) async {
      await pump(t, e: env(pick: until + 86400));
      await t.tap(find.byKey(const Key('org-new')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Reading Half');
      store.failPut = true;
      await t.tap(find.text(InviteText.create));
      await t.pumpAndSettle();
      expect(find.text(InviteText.saveFailed), findsOneWidget);
      expect(controller.plans, isEmpty);
      // The button works again.
      store.failPut = false;
      await t.tap(find.text(InviteText.create));
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(1));
    });

    testWidgets('a double tap on Continue adds one event', (t) async {
      await pump(t);
      await t.tap(find.byKey(const Key('org-add-invite')));
      await t.pumpAndSettle();
      await t.enterText(
        find.byKey(const Key('org-paste-field')),
        buildInvite(invite: makeInvite()),
      );
      await t.pump();
      store.hold = true;
      await t.tap(find.byKey(const Key('org-paste-add')));
      await t.pump();
      await t.tap(find.byKey(const Key('org-paste-add')), warnIfMissed: false);
      await t.pump();
      store.hold = false;
      store.release();
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(1));
      expect(find.byType(OrganiserScreen, skipOffstage: false), findsOneWidget);
    });

    testWidgets('a list that cannot be read says so', (t) async {
      store.failList = true;
      await pump(t);
      expect(find.text(OrgText.loadFailed), findsOneWidget);
      expect(find.text(OrgText.noEvents), findsNothing);
    });

    testWidgets('the create form has no depot ID field', (t) async {
      await pump(t);
      await t.tap(find.byKey(const Key('org-new')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('depot-input')), findsNothing);
      expect(find.text(InviteText.depotsLabel), findsNothing);
    });

    testWidgets('remove asks first and only for a planned depot', (t) async {
      final id = await controller.create(makeInvite(depots: []));
      await controller.addDepot(controller.byId(id)!, 'Tower', [], '');
      await pump(t);
      await t.tap(find.textContaining('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('depot-remove')));
      await t.pumpAndSettle();
      expect(find.text(OrgText.removeBody), findsOneWidget);
      await t.tap(find.byKey(const Key('org-confirm')));
      await t.pumpAndSettle();
      expect(controller.byId(id)!.depots, isEmpty);
    });
  });
}
