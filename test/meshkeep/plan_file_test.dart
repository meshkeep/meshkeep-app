// Meshkeep: sealed plan files (meshkeep-spec#214), through the real core on
// the host VM, a fixed clock and seeded randomness. Iterations are lowered to
// the core's minimum by the test sealer.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/seal.dart' as core;
import 'package:meshcore_open/meshkeep/bridge/api/testkit.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/clock.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/organiser/event_store.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_controller.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_screen.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_text.dart';
import 'package:meshcore_open/meshkeep/organiser/plan.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_file.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_file_io.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_ops.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart' show unhex;

// Fixed before the tests were written.
const seedPlan = 0x5eed0214;
const seedSeal = 0x5eed0215;

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

const pass = 'correct horse';

// The core's vector "seal-plan": 100000 iterations, passphrase "caf\u00e9 au lait".
const vectorFile =
    '4d4b504c01a0860100000102030405060708090a0b0c0d0e0f101112131415161718191a1b64a248e1ebd8bec58b23db4de649af271e5614389789dc069109b339681e4eb8e648c73ee3c78d48dc3cfcfbd65dd334272bd4';

class FixedClock implements EngineClock {
  FixedClock(this.now);

  int now;

  @override
  int get monoMs => 0;

  @override
  int? get unixS => now;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) =>
      throw UnimplementedError();
}

class TestSealer extends PlanSealer {
  const TestSealer();

  @override
  Uint8List seal(Uint8List plaintext, String passphrase, MkRng rng) =>
      testkitSealPlan(
        plaintext: plaintext,
        passphrase: passphrase,
        iterations: 100000,
        rng: rng,
      );
}

class FakeIo extends PlanFileIo {
  FakeIo() : super(sealer: const TestSealer());

  final saved = <String, Uint8List>{};
  Uint8List? picked;

  @override
  Future<void> save(String name, Uint8List bytes) async => saved[name] = bytes;

  @override
  Future<Uint8List?> pick() async => picked;
}

Invite makeInvite({String name = 'Reading Half', int seed = seedPlan}) =>
    createInvite(
      InviteDraft(eventName: name, validFrom: from, validUntil: until),
      MkRng.seeded(seed: seed),
    );

EventPlan makePlan({String name = 'Reading Half', int seed = seedPlan}) =>
    planFromInvite(makeInvite(name: name, seed: seed), '00000000000000a1', from);

Uint8List seal(EventPlan p, [String passphrase = pass]) => sealPlanFile(
  p,
  passphrase,
  MkRng.seeded(seed: seedSeal),
  sealer: const TestSealer(),
);

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('plan file', () {
    test('names keep a-z, 0-9 and hyphens', () {
      expect(planFileName('Reading Half'), 'reading-half.mkplan');
      expect(planFileName('RAYNET 10k (Sat)!'), 'raynet-10k-sat.mkplan');
      expect(planFileName('!!'), 'event.mkplan');
    });

    test('round trip through the bridge keeps the plan', () {
      final p = addPlannedDepot(makePlan(), 'Tower', [], from, notes: 'n');
      final file = seal(p);
      expect(utf8.decode(file.sublist(0, 4)), 'MKPL');
      final back = openPlanFile(file, pass, sealer: const TestSealer());
      expect(back.toJson(), p.toJson());
    });

    test('the same seed seals the same bytes', () {
      expect(seal(makePlan()), seal(makePlan()));
    });

    test('opens the core vector', () {
      final plain = core.openPlan(
        file: unhex(vectorFile)!,
        passphrase: 'caf\u00e9 au lait',
      );
      expect(utf8.decode(plain), '{"format":1,"event":"Reading Half"}');
      // That plaintext is JSON but not a plan.
      expect(
        () => openPlanFile(unhex(vectorFile)!, 'caf\u00e9 au lait'),
        throwsA(
          isA<PlanFileException>().having(
            (e) => e.message,
            'message',
            PlanFileText.notPlan,
          ),
        ),
      );
    });

    test('the decomposed form of the passphrase opens the same file', () {
      final plain = core.openPlan(
        file: unhex(vectorFile)!,
        passphrase: 'cafe\u0301 au lait',
      );
      expect(utf8.decode(plain), '{"format":1,"event":"Reading Half"}');
    });

    test('wrong passphrase, damage and foreign files give one-line errors', () {
      final file = seal(makePlan());
      Matcher say(String m) => throwsA(
        isA<PlanFileException>().having((e) => e.message, 'message', m),
      );
      expect(
        () => openPlanFile(file, 'another one!'),
        say(PlanFileText.wrongOrDamaged),
      );
      final bad = Uint8List.fromList(file)..[file.length - 1] ^= 1;
      expect(() => openPlanFile(bad, pass), say(PlanFileText.wrongOrDamaged));
      expect(
        () => openPlanFile(Uint8List.fromList(List.filled(80, 7)), pass),
        say(PlanFileText.notPlan),
      );
      expect(
        () => sealPlanFile(
          makePlan(),
          'short',
          MkRng.seeded(seed: seedSeal),
          sealer: const TestSealer(),
        ),
        say(PlanFileText.badLength),
      );
    });
  });

  group('screens', () {
    late OrganiserController controller;
    late FakeIo io;

    OrganiserEnv env() => OrganiserEnv(
      clock: FixedClock(from),
      rng: MkRng.seeded(seed: seedSeal),
      offsetAt: (_) => Duration.zero,
      pickTime: (context, current) async => from,
      openProvision: (context, plan, index, report) async {},
      planFiles: io,
    );

    setUp(() {
      io = FakeIo();
      controller = OrganiserController(
        store: MemEventStore(),
        clock: FixedClock(from),
        rng: MkRng.seeded(seed: seedPlan),
      );
    });

    Future<void> pump(WidgetTester t) async {
      t.view.physicalSize = const Size(1200, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(home: OrganiserScreen(controller: controller, env: env())),
      );
      await t.pumpAndSettle();
    }

    Future<void> enter(WidgetTester t, String a, [String? b]) async {
      await t.enterText(find.byKey(const Key('pf-pass')), a);
      if (b != null) await t.enterText(find.byKey(const Key('pf-pass2')), b);
      await t.tap(find.byKey(const Key('pf-ok')));
      await t.pumpAndSettle();
    }

    testWidgets('export: passphrases must match, then a file is saved', (t) async {
      await controller.create(makeInvite());
      await pump(t);
      await t.tap(find.text('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-export-file')));
      await t.pumpAndSettle();

      await enter(t, pass, 'different one');
      expect(find.text(PlanFileText.mismatch), findsOneWidget);
      expect(io.saved, isEmpty);

      await enter(t, pass, pass);
      expect(io.saved.keys, ['reading-half.mkplan']);
      final back = openPlanFile(
        io.saved.values.single,
        pass,
        sealer: const TestSealer(),
      );
      expect(back.eventName, 'Reading Half');
    });

    testWidgets('export: a short passphrase is refused', (t) async {
      await controller.create(makeInvite());
      await pump(t);
      await t.tap(find.text('Reading Half'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('org-export-file')));
      await t.pumpAndSettle();
      await enter(t, 'short', 'short');
      expect(find.text(PlanFileText.badLength), findsOneWidget);
      expect(io.saved, isEmpty);
    });

    testWidgets('import: a new event is added and opened', (t) async {
      io.picked = seal(makePlan(seed: seedSeal, name: 'Other Event'));
      await pump(t);
      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, pass);
      expect(controller.plans.single.eventName, 'Other Event');
    });

    testWidgets('import: a wrong passphrase adds nothing', (t) async {
      io.picked = seal(makePlan());
      await pump(t);
      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, 'not the one');
      expect(find.text(PlanFileText.wrongOrDamaged), findsOneWidget);
      expect(controller.plans, isEmpty);
    });

    testWidgets('import: an older file is refused', (t) async {
      final id = await controller.create(makeInvite());
      final v1 = seal(controller.byId(id)!);
      await controller.issued(
        controller.byId(id)!,
        reissueInvite(
          controller.byId(id)!.parsed,
          InviteDraft.fromInvite(controller.byId(id)!.parsed),
          nowUnix: from,
        ),
      );
      expect(controller.byId(id)!.parsed.version, 2);
      io.picked = v1;
      await pump(t);
      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, pass);
      expect(find.text(PlanFileText.older), findsOneWidget);
      expect(controller.byId(id)!.parsed.version, 2);
    });

    testWidgets('import: a replaced secret asks before adding a live plan', (t) async {
      final id = await controller.create(makeInvite());
      final old = controller.byId(id)!;
      await controller.issued(old, makeInvite(seed: seedSeal));
      expect(controller.byId(id)!.replaced, isTrue);
      io.picked = seal(old);
      await pump(t);

      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, pass);
      expect(find.text(PlanFileText.replacedTitle), findsOneWidget);
      await t.tap(find.text(OrgText.cancel));
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(2));

      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, pass);
      await t.tap(find.byKey(const Key('org-confirm')));
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(3));
    });

    testWidgets('import: the same event replaces the plan after asking', (t) async {
      final id = await controller.create(makeInvite());
      var edited = controller.byId(id)!;
      edited = addPlannedDepot(edited, 'From file', [], from);
      io.picked = seal(edited);
      expect(controller.byId(id)!.depots, isEmpty);
      await pump(t);

      // Declined: nothing changes.
      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, pass);
      expect(find.text(PlanFileText.replaceTitle), findsOneWidget);
      await t.tap(find.text(OrgText.cancel));
      await t.pumpAndSettle();
      expect(controller.byId(id)!.depots, isEmpty);

      await t.tap(find.byKey(const Key('org-import-file')));
      await t.pumpAndSettle();
      await enter(t, pass);
      await t.tap(find.byKey(const Key('org-confirm')));
      await t.pumpAndSettle();
      expect(controller.plans, hasLength(1));
      expect(controller.byId(id)!.depots.single.label, 'From file');
    });
  });
}

