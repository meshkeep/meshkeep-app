// Meshkeep: the event health dashboard (meshkeep-spec#217): each flag on a fake
// clock, and the Health tab with no radio, a depot never heard and a depot
// whose store epoch changed.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/clock.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/organiser/health/health_model.dart';
import 'package:meshcore_open/meshkeep/organiser/health/health_text.dart';
import 'package:meshcore_open/meshkeep/organiser/health/health_view.dart';
import 'package:meshcore_open/meshkeep/organiser/plan.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_ops.dart';

// Fixed before the tests were written.
const seedPlan = 0x5eed0217;

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

const min30 = Duration(minutes: 30);

class FakeTimer implements EngineTimer {
  FakeTimer(this.at, this.callback);

  final int at;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;
}

class FakeClock implements EngineClock {
  FakeClock({this.mono = 10000000, this.unix = from + 3600});

  int mono;
  int unix;
  final List<FakeTimer> timers = [];

  @override
  int get monoMs => mono;

  @override
  int? get unixS => unix;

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
      unix = from + 3600 + (mono - 10000000) ~/ 1000;
      t.callback();
    }
    mono = end;
    unix = from + 3600 + (mono - 10000000) ~/ 1000;
  }
}

class FakeSource implements HealthSource {
  FakeSource({
    this.hasRadio = true,
    this.listeningSince,
    this.byDepot = const {},
    this.heardSenders = const [],
    this.outboxCounts = const {},
  });

  @override
  final bool hasRadio;
  final int? listeningSince;
  final Map<int, DepotHeard> byDepot;

  @override
  int? get listeningSinceMonoMs => listeningSince;
  final List<SenderHeard> heardSenders;
  final Map<String, int> outboxCounts;

  @override
  DepotHeard? heard(Uint8List depot) => byDepot[depot[0]];

  @override
  List<SenderHeard> senders() => heardSenders;

  @override
  Map<String, int> outbox() => outboxCounts;
}

Uint8List depot(int n) => Uint8List.fromList([n, n, n, n]);

Invite makeInvite() => createInvite(
  InviteDraft(
    eventName: 'Reading Half',
    validFrom: from,
    validUntil: until,
    depots: [depot(1), depot(2)],
  ),
  MkRng.seeded(seed: seedPlan),
);

EventPlan makePlan({Map<String, Object?>? visit1, bool due2 = false}) {
  var p = planFromInvite(makeInvite(), '00000000000000a1', from);
  p = p.copyWith(
    depots: [
      p.depots[0].copyWith(label: 'Church tower', lastVisit: visit1),
      p.depots[1].copyWith(label: 'Hall roof', visitDue: due2),
    ],
  );
  return p;
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('flags', () {
    Set<HealthFlag> flags({
      Duration? age,
      int now = from + 60,
      int? epoch,
      VisitFacts visit = const VisitFacts(),
      bool due = false,
      bool radio = true,
    }) => depotFlags(
      hasRadio: radio,
      silentFor: age,
      nowUnixS: now,
      validFrom: from,
      validUntil: until,
      heardEpoch: epoch,
      visit: visit,
      pathsDue: due,
    );

    test('not heard: 30 minutes is the edge', () {
      expect(flags(age: min30 - const Duration(milliseconds: 1)), isEmpty);
      expect(flags(age: min30), {HealthFlag.notHeard});
      // Nothing known about the silence: no claim.
      expect(flags(age: null), isEmpty);
    });

    test('not heard only inside the validity window, ends included', () {
      expect(flags(age: min30, now: from - 1), isEmpty);
      expect(flags(age: min30, now: from), {HealthFlag.notHeard});
      expect(flags(age: min30, now: until), {HealthFlag.notHeard});
      expect(flags(age: min30, now: until + 1), isEmpty);
    });

    test('not heard needs a radio', () {
      expect(flags(age: min30, radio: false), isEmpty);
    });

    test('epoch differs from the last visit', () {
      const v = VisitFacts(epoch: 7);
      expect(flags(age: Duration.zero, epoch: 7, visit: v), isEmpty);
      expect(flags(age: Duration.zero, epoch: 8, visit: v), {
        HealthFlag.epochChanged,
      });
      // Nothing to compare with: no flag.
      expect(flags(age: Duration.zero, epoch: 8), isEmpty);
      expect(flags(age: Duration.zero, visit: v), isEmpty);
    });

    test('store used: over 90 percent, not at 90', () {
      expect(
        flags(
          age: Duration.zero,
          visit: const VisitFacts(storeUsed: 900, storeBytes: 1000),
        ),
        isEmpty,
      );
      expect(
        flags(
          age: Duration.zero,
          visit: const VisitFacts(storeUsed: 901, storeBytes: 1000),
        ),
        {HealthFlag.storeFull},
      );
      expect(
        flags(
          age: Duration.zero,
          visit: const VisitFacts(storeUsed: 5, storeBytes: 0),
        ),
        isEmpty,
      );
    });

    test('fault set', () {
      expect(
        flags(age: Duration.zero, visit: const VisitFacts(faults: 0)),
        isEmpty,
      );
      expect(flags(age: Duration.zero, visit: const VisitFacts(faults: 4)), {
        HealthFlag.fault,
      });
    });

    test('area paths changed since the visit', () {
      expect(flags(age: Duration.zero, due: true), {HealthFlag.pathsChanged});
    });

    test('last visit facts are read from the visit map', () {
      final v = VisitFacts.fromJson({
        'at': from,
        'info': {'storeUsed': 50, 'storeBytes': 100, 'faults': 2},
        'epoch': 3,
        'held': 9,
      });
      expect(v.atUnixS, from);
      expect(v.usedPercent, 50);
      expect(v.hasFault, isTrue);
      expect(v.epoch, 3);
      expect(v.held, 9);
      expect(VisitFacts.fromJson(null).usedPercent, isNull);
    });
  });

  group('report', () {
    test('ages come from the clock; members and outbox from the source', () {
      final c = FakeClock();
      final r = buildHealth(
        plan: makePlan(visit1: {'at': from + 600}),
        source: FakeSource(
          listeningSince: c.mono - 180000,
          byDepot: {1: DepotHeard(announceMonoMs: c.mono - 120000, epoch: 2)},
          heardSenders: [
            SenderHeard(
              prefix: Uint8List.fromList([1, 2, 3, 10]),
              receivedUnixS: c.unix - 5,
            ),
          ],
          outboxCounts: const {'Stored (2)': 1},
        ),
        monoMs: c.mono,
        unixS: c.unix,
      );
      expect(r.depots[0].announceAge, const Duration(minutes: 2));
      expect(r.depots[0].visitAge, const Duration(seconds: 3000));
      expect(r.depots[1].announceAge, isNull);
      // Listening began 3 min ago: not heard yet, but no flag.
      expect(r.depots[1].listeningFor, const Duration(minutes: 3));
      expect(r.depots[1].flags, isEmpty);
      expect(r.members.single.prefixHex, '0102030a');
      expect(r.members.single.age, const Duration(seconds: 5));
      expect(r.outbox, {'Stored (2)': 1});
    });

    test(
      'a fresh start: never heard is flagged only after 30 min listening',
      () {
        HealthReport at(int listenedMs) {
          final c = FakeClock();
          return buildHealth(
            plan: makePlan(),
            source: FakeSource(listeningSince: c.mono - listenedMs),
            monoMs: c.mono,
            unixS: c.unix,
          );
        }

        expect(at(0).depots[1].flags, isEmpty);
        expect(at(min30.inMilliseconds - 1).depots[1].flags, isEmpty);
        expect(at(min30.inMilliseconds).depots[1].flags, {HealthFlag.notHeard});
      },
    );

    test('no radio: no on-air facts', () {
      final c = FakeClock();
      final r = buildHealth(
        plan: makePlan(),
        source: FakeSource(hasRadio: false),
        monoMs: c.mono,
        unixS: c.unix,
      );
      expect(r.depots.every((d) => d.onAir == null && d.flags.isEmpty), isTrue);
      expect(r.members, isEmpty);
      expect(r.outbox, isEmpty);
    });
  });

  group('screen', () {
    Future<void> pump(
      WidgetTester t,
      EventPlan plan,
      HealthSource? source,
      FakeClock clock,
    ) async {
      t.view.physicalSize = const Size(1400, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HealthView(plan: plan, source: () => source, clock: clock),
          ),
        ),
      );
    }

    testWidgets('no radio reads No radio and shows last-visit data', (t) async {
      final clock = FakeClock();
      await pump(
        t,
        makePlan(
          visit1: {
            'at': from + 600,
            'info': {'storeUsed': 10, 'storeBytes': 100},
          },
        ),
        null,
        clock,
      );
      expect(find.byKey(const Key('health-no-radio')), findsOneWidget);
      expect(find.text(HealthText.noRadio), findsWidgets);
      expect(find.text('10 of 100 bytes (10 %)'), findsOneWidget);
      expect(find.text('50 min ago'), findsOneWidget);
      expect(find.textContaining('Not heard for'), findsNothing);
    });

    testWidgets('a depot never heard and a depot with a new epoch', (t) async {
      final clock = FakeClock();
      final source = FakeSource(
        listeningSince: clock.mono - 31 * 60000,
        byDepot: {
          1: DepotHeard(
            announceMonoMs: clock.mono - 60000,
            epoch: 9,
            pathKnown: true,
          ),
        },
      );
      await pump(t, makePlan(visit1: {'at': from, 'epoch': 3}), source, clock);
      expect(find.text('1 min ago'), findsOneWidget);
      expect(
        find.text(HealthText.neverSince(const Duration(minutes: 31))),
        findsOneWidget,
      );
      expect(find.byKey(const Key('flag-Hall roof-notHeard')), findsOneWidget);
      expect(
        find.byKey(const Key('flag-Church tower-epochChanged')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('flag-Church tower-notHeard')), findsNothing);
    });

    testWidgets('ages refresh on the injected clock every 10 s', (t) async {
      final clock = FakeClock();
      final source = FakeSource(
        byDepot: {1: DepotHeard(announceMonoMs: clock.mono)},
      );
      await pump(t, makePlan(), source, clock);
      expect(find.text('0 s ago'), findsOneWidget);
      clock.advance(10000);
      await t.pump();
      expect(find.text('10 s ago'), findsOneWidget);
    });
  });
}
