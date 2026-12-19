// Meshkeep: the web console's vault (meshkeep-spec#219): the data key sealed
// under a passphrase, and every stored record sealed under it. Storage is a
// fake in memory; sealing is the real core through the bridge.

// ignore_for_file: implementation_imports, depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/store.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/organiser/organiser_controller.dart';
import 'package:meshcore_open/meshkeep/radio/radio_cursor_store.dart';
import 'package:meshcore_open/meshkeep/ui/hidden_channels.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/invite/invite_builder.dart';
import 'package:meshcore_open/meshkeep/organiser/plan.dart';
import 'package:meshcore_open/meshkeep/organiser/plan_ops.dart';
import 'package:meshcore_open/meshkeep/vault/sealed_event_store.dart';
import 'package:meshcore_open/meshkeep/vault/sealed_session_store.dart';
import 'package:meshcore_open/meshkeep/vault/vault.dart';
import 'package:meshcore_open/meshkeep/vault/vault_screen.dart';
import 'package:meshcore_open/meshkeep/vault/vault_storage.dart';

import 'bridge_cases.dart' as cases;
import 'support/engine_fakes.dart' as ef;
import 'support/fake_clock.dart' show FakeClock;
import 'support/ui_rig.dart' show FakeHost, FakeLink, FakeRunner;

// Fixed before the tests were written.
const seedRng = 0x5eed0219;
const seedKey = 0x5eed021a;
const seedInvite = 0x5eed021b;
const seedEngine = 0x5eed0260;

const pass = 'correct horse';

// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const from = 1767312000;
const until = 1767398400;

Vault makeVault(MemVaultStorage s) => Vault(
  storage: s,
  rng: MkRng.seeded(seed: seedRng),
  random: Random(seedKey),
);

/// Counts reads of the whole bucket, which per-event commits must not do.
class CountingVaultStorage extends MemVaultStorage {
  int allCalls = 0;

  @override
  Future<Map<String, Uint8List>> all(String bucket) {
    allCalls++;
    return super.all(bucket);
  }
}

/// A vault that hands the test the future of the latest call the screen
/// started, so a test awaits the work itself instead of guessing how long it
/// takes.
class WatchedVault extends Vault {
  WatchedVault(MemVaultStorage s)
    : super(
        storage: s,
        rng: MkRng.seeded(seed: seedRng),
        random: Random(seedKey),
      );

  Future<void>? _last;

  /// Waits for the latest call to end, failed or not.
  Future<void> settled() async {
    final f = _last;
    _last = null;
    if (f == null) throw StateError('No vault call started.');
    await f.then((_) {}, onError: (_) {});
  }

  Future<void> _watch(Future<void> Function() call) => _last = call();

  @override
  Future<void> setUp(String passphrase) =>
      _watch(() => super.setUp(passphrase));

  @override
  Future<void> unlock(String passphrase) =>
      _watch(() => super.unlock(passphrase));

  @override
  Future<void> forgot() => _watch(() => super.forgot());
}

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
  sessionTests();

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
    test('ten log rows appended at once are all kept, in order', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final store = SealedSessionStore(v, s);
      final rows = [for (var i = 0; i < 10; i++) 'row $i'];
      await Future.wait([for (final r in rows) store.appendLog(r)]);
      expect(await store.loadLog(), rows);
      expect(await SealedSessionStore(v, s).loadLog(), rows);
    });

    test(
      'the radio cursor store is bounded per channel and constant cost',
      () async {
        final s = CountingVaultStorage();
        final v = makeVault(s);
        await v.setUp(pass);
        final store = SealedSessionStore(v, s, historyKept: () => 5);
        final radio = await store.openRadioStore();
        const quiet = 0xa3;
        const busy = 0xb4;
        HistoryEntry message(int n) => HistoryEntry(
          kind: HistoryKind.message,
          message: MessageId(
            senderPrefix: Uint8List.fromList([1, 2, 3, 4]),
            senderEpoch: 1,
            sequence: n,
            digest: Uint8List(8),
          ),
          senderTs: n,
          received: n,
          text: 'm$n',
        );
        RadioCursor cursor(int n) => RadioCursor(
          journalId: 7,
          nextSequence: n,
          listKnown: true,
          channels: const {},
        );
        await radio.commit(
          radioKey: 'k',
          cursor: cursor(1),
          channel: quiet,
          effects: [message(0)],
        );
        final before = s.allCalls;
        for (var n = 0; n < 20; n++) {
          await radio.commit(
            radioKey: 'k',
            cursor: cursor(n + 2),
            channel: busy,
            effects: [message(n + 1)],
          );
        }
        for (var n = 0; n < 20; n++) {
          await radio.commit(radioKey: 'k', cursor: cursor(100 + n));
        }
        expect(s.allCalls, before);
        final rows = await s.all('radio-k');
        expect(rows.keys.where((k) => k.startsWith('h-$quiet-')), hasLength(1));
        expect(rows.keys.where((k) => k.startsWith('h-$busy-')), hasLength(5));
        expect(rows.containsKey('m'), isTrue);
        expect((await radio.loadCursor('k'))!.nextSequence, 119);
        final snap = await radio.loadSnapshot(radioKey: 'k', channel: quiet);
        expect(snap.cursor!.nextSequence, 119);
        expect(snap.history.single.text, 'm0');
        final busyHist = await radio.loadHistory(radioKey: 'k', channel: busy);
        expect(busyHist.map((e) => e.text), [
          'm16',
          'm17',
          'm18',
          'm19',
          'm20',
        ]);
        await radio.pruneHistory(radioKey: 'k', channel: quiet);
        expect(await radio.loadHistory(radioKey: 'k', channel: quiet), isEmpty);
        expect((await radio.loadCursor('k'))!.nextSequence, 119);
      },
    );

    test('a log an older build kept as one value is read first', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      await s.put('session', 'log', v.seal(utf8.encode('a,b\nc,d\n')));
      final store = SealedSessionStore(v, s);
      await store.appendLog('e,f');
      expect(await store.loadLog(), ['a,b', 'c,d', 'e,f']);
    });

    test(
      'a damaged or newer history entry is skipped and the channel starts',
      () async {
        final s = MemVaultStorage();
        final v = makeVault(s);
        await v.setUp(pass);
        MeshkeepChannelEngine engine(MeshkeepRecordStore store) =>
            MeshkeepChannelEngine(
              link: ef.FakeCompanion(),
              clock: FakeClock(),
              store: store,
              secret: ef.secret,
              senderPrefix: ef.ownPrefix,
              terms: ef.terms(),
              slotName: 'Marshals',
              rng: () => MkRng.seeded(seed: seedEngine),
            );
        final first = engine(
          await SealedSessionStore(v, s).openRecords('aa-bb'),
        );
        await first.start();
        final id = first.send('Checkpoint 4 clear')!;
        await first.settled();
        await first.dispose();

        final kept = (await s.all('hist-aa-bb')).keys.map(int.parse).toList()
          ..sort();
        expect(kept, isNotEmpty);
        String at(int n) => n.toString().padLeft(12, '0');
        await s.put(
          'hist-aa-bb',
          at(kept.last + 1),
          Uint8List.fromList([1, 2, 3]),
        );
        await s.put(
          'hist-aa-bb',
          at(kept.last + 2),
          v.seal(utf8.encode(jsonEncode({'kind': 99}))),
        );
        await s.put(
          'hist-aa-bb',
          at(kept.last + 3),
          v.seal(
            utf8.encode(
              jsonEncode({
                'kind': 2,
                'state': {'kind': 99, 'storedDepots': 0, 'expired': false},
              }),
            ),
          ),
        );

        final records = await SealedSessionStore(v, s).openRecords('aa-bb');
        expect(await records.loadHistory(), hasLength(kept.length));
        final second = engine(records);
        await second.start();
        expect(second.outboxState(id)!.kind, OutboxStateKind.queued);
        await second.dispose();
      },
    );

    test(
      'a plan is not stored in clear and survives lock and reopen',
      () async {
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
      },
    );

    test('a locked store throws rather than writing in clear', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      await v.lock();
      await expectLater(
        SealedEventStore(v, s).put(makePlan()),
        throwsA(isA<VaultLocked>()),
      );
      expect(
        contains([for (final b in s.dump()) ...b], utf8.encode('Reading')),
        isFalse,
      );
    });

    test('invite, log, records and history are sealed and read back', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final store = SealedSessionStore(v, s, historyKept: () => 3);
      const invite =
          'MESHKEEP:AEBQAEBBGJBVIZLWQ6MKTOWL3TW74DYAXFKWTAHTLZUQFUGR2LJ6BYPC4MJCG4TFMFSGS3THFVUGC3DGFVVTGZRZBRJGKYLENFXGOICIMFWGM';
      await store.saveInvite(invite);
      await store.appendLog('# meshkeep-core x');
      await store.appendLog('a,b');

      final records = await store.openRecords('aa-bb');
      final key = RecordKey(
        class_: 2,
        id: Uint8List.fromList(List.filled(16, 9)),
      );
      final value = Uint8List.fromList(
        utf8.encode('record bytes for the test'),
      );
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
        expect(
          contains(everything, utf8.encode(clear)),
          isFalse,
          reason: clear,
        );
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
      expect(hist.map((e) => e.text), [
        'message number 3',
        'message number 4',
        null,
      ]);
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
      final v = WatchedVault(s);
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
      await t.tap(find.byKey(const Key('vault-submit')));
      await v.settled();
      await t.pump();
      expect(find.text('inside'), findsOneWidget);
    });

    testWidgets('later it asks once; wrong says only that', (t) async {
      final s = MemVaultStorage();
      final v = WatchedVault(s);
      await t.runAsync(() async {
        await v.setUp(pass);
        await v.lock();
      });
      await t.pumpWidget(host(v));
      await t.pump();
      await t.pump();
      expect(find.byKey(const Key('vault-again')), findsNothing);
      await t.enterText(
        find.byKey(const Key('vault-pass')),
        'wrong passphrase',
      );
      await t.tap(find.byKey(const Key('vault-submit')));
      await v.settled();
      await t.pump();
      expect(find.text(VaultText.wrong), findsOneWidget);
      expect(find.text('inside'), findsNothing);
    });

    testWidgets('forgot names what is lost and clears on confirm', (t) async {
      final s = MemVaultStorage();
      final v = WatchedVault(s);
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
      await t.tap(find.byKey(const Key('vault-forgot-confirm')));
      await t.pump();
      await v.settled();
      await t.pumpAndSettle();
      expect(s.dump(), isEmpty);
      expect(find.byKey(const Key('vault-again')), findsOneWidget);
    });
  });
}

/// A runner that notes whether the vault was open at each call.
class WatchRunner extends FakeRunner {
  WatchRunner(this.vault);

  final Vault vault;
  int starts = 0;
  int disposes = 0;
  bool disposedWhileLocked = false;
  bool get running => starts > disposes;
  bool failStart = false;

  @override
  Future<void> start() async {
    if (failStart) throw StateError('store');
    starts++;
  }

  @override
  Future<void> dispose() async {
    disposes++;
    if (!vault.unlocked) disposedWhileLocked = true;
  }
}

class SessionRig {
  SessionRig(this.vault, this.storage, {Future<void>? openGate}) {
    MeshkeepHidden.clear();
    link = FakeLink();
    session = MeshkeepSession(
      host: FakeHost(link),
      clock: FakeClock(),
      store: _GatedStore(SealedSessionStore(vault, storage), () => openGate),
      makeRunner:
          ({
            required host,
            required records,
            required invite,
            required terms,
            required senderPrefix,
            required slotName,
          }) {
            final r = WatchRunner(vault)
              ..failStart = failFirstStart && runners.isEmpty;
            runners.add(r);
            return r;
          },
    );
    session.bindVault(vault);
  }

  final Vault vault;
  final MemVaultStorage storage;
  late final FakeLink link;
  late final MeshkeepSession session;
  final List<WatchRunner> runners = [];

  /// The first runner made fails to start.
  bool failFirstStart = false;
}

/// Holds openRecords until a gate future completes, to land a lock mid-start.
class _GatedStore extends SealedSessionStore {
  _GatedStore(SealedSessionStore inner, this.gate)
    : super(inner.vault, inner.storage);

  final Future<void>? Function() gate;

  @override
  Future<MeshkeepRecordStore> openRecords(String name) async {
    final g = gate();
    if (g != null) await g;
    return super.openRecords(name);
  }
}

void sessionTests() {
  group('session and the vault', () {
    Future<(SessionRig, MemVaultStorage)> joined({Future<void>? gate}) async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final r = SessionRig(v, s, openGate: gate);
      r.link.connect();
      await r.session.init();
      await r.session.join(cases.inviteText);
      return (r, s);
    }

    test(
      'lock disposes the runner before the key goes; unlock restarts it',
      () async {
        final (r, s) = await joined();
        expect(r.runners.single.running, isTrue);
        final before = s.dump().length;
        await r.vault.lock();
        expect(r.runners.single.running, isFalse);
        expect(r.runners.single.disposedWhileLocked, isFalse);
        expect(r.session.running, isFalse);
        expect(s.dump().length, before, reason: 'nothing written while locked');
        await r.vault.unlock(pass);
        await Future<void>.delayed(Duration.zero);
        expect(r.runners.length, 2);
        expect(r.runners.last.running, isTrue);
        expect(r.session.running, isTrue);
      },
    );

    test(
      'unlock retries a start that failed; a connector update does not',
      () async {
        final s = MemVaultStorage();
        final v = makeVault(s);
        await v.setUp(pass);
        final r = SessionRig(v, s)..failFirstStart = true;
        r.link.connect();
        await r.session.init();
        await r.session.join(cases.inviteText);
        expect(r.session.running, isFalse);
        expect(r.runners, hasLength(1));
        (r.session.host as FakeHost).notifier.notifyListeners();
        await Future<void>.delayed(Duration.zero);
        expect(r.runners, hasLength(1));
        await r.vault.lock();
        await r.vault.unlock(pass);
        await Future<void>.delayed(Duration.zero);
        expect(r.runners, hasLength(2));
        expect(r.session.running, isTrue);
      },
    );

    test('a lock during a start leaves no runner running', () async {
      final gate = Completer<void>();
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final r = SessionRig(v, s, openGate: gate.future);
      r.link.connect();
      await r.session.init();
      // join saves the invite, then starts; the start waits on the gate.
      final joining = r.session.join(cases.inviteText);
      await Future<void>.delayed(Duration.zero);
      final locking = v.lock();
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      await joining;
      await locking;
      expect(r.runners.where((x) => x.running), isEmpty);
      expect(r.session.running, isFalse);
      expect(v.unlocked, isFalse);
    });

    test('forgot then set-up does not bring the old channel back', () async {
      final (r, s) = await joined();
      await r.vault.forgot();
      expect(r.session.joined, isFalse);
      expect(s.dump(), isEmpty);
      await r.vault.setUp('another passphrase');
      await Future<void>.delayed(Duration.zero);
      expect(r.runners.length, 1);
      expect(r.runners.single.running, isFalse);
      expect(r.session.running, isFalse);
      expect(await SealedSessionStore(r.vault, s).loadInvite(), isNull);
    });

    test('the organiser forgets its plans on lock and on forgot', () async {
      final s = MemVaultStorage();
      final v = makeVault(s);
      await v.setUp(pass);
      final c = OrganiserController(
        store: SealedEventStore(v, s),
        clock: FakeClock(),
        rng: MkRng.seeded(seed: seedRng),
      );
      v.beforeLock.add(() async => c.reset());
      v.afterForgot.add(c.reset);
      await SealedEventStore(v, s).put(makePlan());
      await c.load();
      expect(c.plans, hasLength(1));
      await v.lock();
      expect(c.plans, isEmpty);
      await v.unlock(pass);
      await c.load();
      expect(c.plans, hasLength(1));
      await v.forgot();
      expect(c.plans, isEmpty);
    });
  });
}
