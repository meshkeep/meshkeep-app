// Meshkeep: the web console's vault (meshkeep-spec#219): the data key sealed
// under a passphrase, and every stored record sealed under it. Storage is a
// fake in memory; sealing is the real core through the bridge.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/store.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/organiser/plan.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_ops.dart';
import 'package:meshcore_open/meshkeep/vault/sealed_event_store.dart';
import 'package:meshcore_open/meshkeep/vault/sealed_session_store.dart';
import 'package:meshcore_open/meshkeep/vault/vault.dart';
import 'package:meshcore_open/meshkeep/vault/vault_screen.dart';
import 'package:meshcore_open/meshkeep/vault/vault_storage.dart';

// Fixed before the tests were written.
const seedRng = 0x5eed0219;
const seedKey = 0x5eed021a;
const seedInvite = 0x5eed021b;

const pass = 'correct horse';

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

Vault makeVault(MemVaultStorage s) =>
    Vault(storage: s, rng: MkRng.seeded(seed: seedRng), random: Random(seedKey));

EventPlan makePlan() => planFromInvite(
  createInvite(
    InviteDraft(eventName: 'Reading Half', validFrom: from, validUntil: until),
    MkRng.seeded(seed: seedInvite),
  ),
  '00000000000000a1',
  from,
);

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

bool contains(List<int> hay, List<int> needle) {
  for (var i = 0; i + needle.length <= hay.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('vault', () {
    test('first use sets the passphrase and leaves the vault open', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      expect(await v.isSet, isFalse);
      await v.setUp(pass);
      expect(v.unlocked, isTrue);
      expect(await v.isSet, isTrue);
    });

    test('a short passphrase is refused and nothing is stored', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await expectLater(
        v.setUp('short'),
        throwsA(
          isA<VaultException>().having(
            (e) => e.message,
            'message',
            VaultText.badLength,
          ),
        ),
      );
      expect(v.unlocked, isFalse);
      expect(await v.isSet, isFalse);
    });

    test('lock forgets the key; the right passphrase opens it again', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final sealed = v.seal(Uint8List.fromList(utf8.encode('hello')));
      await v.lock();
      expect(v.unlocked, isFalse);
      expect(() => v.open(sealed), throwsA(isA<VaultLocked>()));
      expect(() => v.seal(Uint8List(1)), throwsA(isA<VaultLocked>()));

      final again = makeVault(s);
      await again.unlock(pass);
      expect(utf8.decode(again.open(sealed)), 'hello');
    });

    test('lock runs its hooks while the key is still there', () async {
      final v = makeVault(MemVaultStorage());
      await v.setUp(pass);
      var wrote = false;
      v.beforeLock.add(() async {
        // A last write still works.
        v.seal(Uint8List.fromList([1, 2, 3, 4]));
        wrote = true;
      });
      await v.lock();
      expect(wrote, isTrue);
      expect(v.unlocked, isFalse);
    });

    test('a wrong passphrase says so and opens nothing', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      await v.lock();
      for (final p in ['wrong passphrase', 'x']) {
        await expectLater(
          v.unlock(p),
          throwsA(
            isA<VaultException>().having(
              (e) => e.message,
              'message',
              VaultText.wrong,
            ),
          ),
        );
        expect(v.unlocked, isFalse);
      }
    });

    test('the same record sealed twice differs (fresh nonce)', () async {
      final v = makeVault(MemVaultStorage());
      await v.setUp(pass);
      final p = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      final a = v.seal(p);
      final b = v.seal(p);
      expect(utf8.decode(a.sublist(0, 4)), 'MKSK');
      expect(a, isNot(b));
    });

    test('forgot clears every stored record and locks', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      await SealedEventStore(v, s).put(makePlan());
      await v.forgot();
      expect(v.unlocked, isFalse);
      expect(await v.isSet, isFalse);
      expect(s.dump(), isEmpty);
    });
  });

  group('sealed stores', () {
    test('a plan is not stored in clear and survives lock and reopen', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final plan = makePlan();
      await SealedEventStore(v, s).put(plan);

      final secret = plan.parsed.secret;
      final invite = plan.invite;
      final everything = [for (final b in s.dump()) ...b];
      expect(contains(everything, secret), isFalse);
      expect(contains(everything, utf8.encode(invite)), isFalse);
      expect(contains(everything, utf8.encode(hex(secret))), isFalse);
      expect(contains(everything, utf8.encode('Reading Half')), isFalse);

      await v.lock();
      final v2 = makeVault(s);
      await v2.unlock(pass);
      final store = SealedEventStore(v2, s);
      expect((await store.get(plan.planId))!.toJson(), plan.toJson());
      expect((await store.list()).single.planId, plan.planId);
      await store.delete(plan.planId);
      expect(await store.list(), isEmpty);
    });

    test('a locked store throws rather than writing in clear', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      await v.lock();
      await expectLater(
        SealedEventStore(v, s).put(makePlan()),
        throwsA(isA<VaultLocked>()),
      );
      expect(contains([for (final b in s.dump()) ...b], utf8.encode('Reading')), isFalse);
    });

    test('invite, log, records and history are sealed and read back', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final store = SealedSessionStore(v, s, historyKept: () => 3);
      const invite = 'MESHKEEP:AEBQAEBBGJBVIZLWQ6MKTOWL3TW74DYAXFKWTAHTLZUQFUGR2LJ6BYPC4MJCG4TFMFSGS3THFVUGC3DGFVVTGZRZBRJGKYLENFXGOICIMFWGM';
      await store.saveInvite(invite);
      await store.appendLog('# meshkeep-core x');
      await store.appendLog('a,b');

      final records = await store.openRecords('aa-bb');
      final key = RecordKey(class_: 2, id: Uint8List.fromList(List.filled(16, 9)));
      final value = Uint8List.fromList(utf8.encode('record bytes for the test'));
      await records.writeRecord(key, value);
      final msg = MessageId(
        senderPrefix: Uint8List.fromList([1, 2, 3, 4]),
        senderEpoch: 5,
        sequence: 6,
        digest: Uint8List.fromList(List.filled(8, 7)),
      );
      for (var i = 0; i < 5; i++) {
        await records.appendHistory(
          HistoryEntry(
            kind: HistoryKind.own,
            message: msg,
            senderTs: 100 + i,
            text: 'message number $i',
          ),
        );
      }
      await records.appendHistory(
        HistoryEntry(
          kind: HistoryKind.state,
          message: msg,
          state: const OutboxState(
            kind: OutboxStateKind.stored,
            storedDepots: 2,
            expired: false,
          ),
        ),
      );

      final everything = [for (final b in s.dump()) ...b];
      for (final clear in [invite, 'a,b', 'record bytes', 'message number']) {
        expect(contains(everything, utf8.encode(clear)), isFalse, reason: clear);
      }

      await v.lock();
      final v2 = makeVault(s);
      await v2.unlock(pass);
      final again = SealedSessionStore(v2, s, historyKept: () => 3);
      expect(await again.loadInvite(), invite);
      expect(await again.loadLog(), ['# meshkeep-core x', 'a,b']);
      final r2 = await again.openRecords('aa-bb');
      final loaded = await r2.loadRecords();
      expect(loaded.keys.single, key);
      expect(loaded.values.single, value);
      final hist = await r2.loadHistory();
      expect(hist.length, 3);
      expect(hist.map((e) => e.text), ['message number 3', 'message number 4', null]);
      expect(hist.last.state!.storedDepots, 2);
      expect(hist.first.message, msg);

      await r2.writeRecord(key, Uint8List(0));
      expect(await r2.loadRecords(), isEmpty);
      await again.clear();
      expect(await again.loadInvite(), isNull);
      expect(await (await again.openRecords('aa-bb')).loadHistory(), isEmpty);
    });
  });

  group('unlock screen', () {
    Widget host(Vault v) => MaterialApp(
      home: VaultGate(vault: v, child: const Text('inside')),
    );

    testWidgets('first use asks twice, then opens', (t) async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await t.pumpWidget(host(v));
      await t.pump();
      expect(find.byKey(const Key('vault-again')), findsOneWidget);
      await t.enterText(find.byKey(const Key('vault-pass')), pass);
      await t.enterText(find.byKey(const Key('vault-again')), 'other thing');
      await t.tap(find.byKey(const Key('vault-submit')));
      await t.pump();
      expect(find.text(VaultText.mismatch), findsOneWidget);
      expect(find.text('inside'), findsNothing);
      await t.enterText(find.byKey(const Key('vault-again')), pass);
      await t.runAsync(() async {
        await t.tap(find.byKey(const Key('vault-submit')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await t.pump();
      expect(find.text('inside'), findsOneWidget);
    });

    testWidgets('later it asks once; wrong says only that', (t) async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await t.runAsync(() async {
        await v.setUp(pass);
        await v.lock();
      });
      await t.pumpWidget(host(v));
      await t.pump();
      await t.pump();
      expect(find.byKey(const Key('vault-again')), findsNothing);
      await t.enterText(find.byKey(const Key('vault-pass')), 'wrong passphrase');
      await t.runAsync(() async {
        await t.tap(find.byKey(const Key('vault-submit')));
        await Future<void>.delayed(const Duration(seconds: 2));
      });
      await t.pump();
      expect(find.text(VaultText.wrong), findsOneWidget);
      expect(find.text('inside'), findsNothing);
    });

    testWidgets('forgot names what is lost and clears on confirm', (t) async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await t.runAsync(() async {
        await v.setUp(pass);
        await SealedEventStore(v, s).put(makePlan());
        await v.lock();
      });
      await t.pumpWidget(host(v));
      await t.pump();
      await t.pump();
      await t.tap(find.byKey(const Key('vault-forgot')));
      await t.pumpAndSettle();
      expect(find.text(VaultText.forgotBody), findsOneWidget);
      await t.runAsync(() async {
        await t.tap(find.byKey(const Key('vault-forgot-confirm')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await t.pumpAndSettle();
      expect(s.dump(), isEmpty);
      expect(find.byKey(const Key('vault-again')), findsOneWidget);
    });
  });
}
