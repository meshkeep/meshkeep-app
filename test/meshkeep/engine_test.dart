// Meshkeep: the channel engine over a fake stock companion, on a fake clock
// and an in-memory record store, with the real core through the bridge
// (meshkeep-spec#84).

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/record.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/store.dart';
import 'package:meshcore_open/meshkeep/bridge/api/testkit.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';

import 'support/engine_fakes.dart';
import 'support/fake_clock.dart';

// Fixed before the tests were written.
const seedFirst = 0x5eed0084;
const seedRestart = 0x5eed0085;

/// RESP_CODE_CHANNEL_DATA_RECV carrying a text from another member.
List<int> channelData(int slot, String text) {
  final keys = ChannelKeys.fromSecret(secret: secret);
  final record = keys.buildRecord(
    header: RecordHeaderFields(
      version: 1,
      kind: 1,
      attempt: 0,
      senderPrefix: Uint8List.fromList([0x11, 0x22, 0x33, 0x44]),
      senderEpoch: 0x0102,
      sequence: 0,
      timestamp: wall0,
    ),
    content: RecordContent.ofText(text: text),
  );
  return [
    mkRespChannelDataRecv, 24, 0, 0, slot, 2, //
    mkChannelDataType & 0xff, mkChannelDataType >> 8, record.length,
    ...record,
  ];
}

RecordKey syncKey(Uint8List depot) =>
    RecordKey(class_: 3, id: Uint8List(16)..setRange(0, 4, depot));

class Rig {
  Rig({MeshkeepRecordStore? store, this.seed = seedFirst})
    : store = store ?? MemoryStore() {
    final s = this.store;
    if (s is MemoryStore) s.companion = companion;
  }

  final FakeCompanion companion = FakeCompanion();
  final FakeClock clock = FakeClock();
  final MeshkeepRecordStore store;

  MemoryStore get mem => store as MemoryStore;
  final int seed;
  final List<MemberEvent> events = [];
  late final MeshkeepChannelEngine engine;

  Future<void> start() async {
    engine = MeshkeepChannelEngine(
      link: companion,
      clock: clock,
      store: store,
      secret: secret,
      senderPrefix: ownPrefix,
      terms: terms(),
      slotName: 'Marshals',
      rng: () => MkRng.seeded(seed: seed),
    );
    engine.events.listen(events.add);
    await engine.start();
    await engine.settled();
  }

  Future<void> settle() => engine.settled();

  bool hasState(MessageId id, OutboxStateKind kind, [int stored = 0]) =>
      events.any(
        (e) =>
            e.kind == MemberEventKind.state &&
            e.message == id &&
            e.state!.kind == kind &&
            e.state!.storedDepots == stored,
      );
}

void main() {
  setUpAll(() async => MeshkeepCore.init());

  test('a send floods once, only after its records are durable', () async {
    final r = Rig();
    await r.start();
    r.companion.connect();
    await r.settle();
    final id = r.engine.send('Checkpoint 4 clear')!;
    await r.settle();
    expect(r.companion.floods, hasLength(1));
    expect(r.mem.records.keys.where((k) => k.class_ == 2), hasLength(1));
    expect(r.mem.records.keys.where((k) => k.class_ == 1), hasLength(1));
    expect(r.mem.sentAtWrite.every((n) => n == 0), isTrue);
    expect(r.hasState(id, OutboxStateKind.queued), isTrue);

    r.clock.advance(10 * 60 * 1000);
    await r.settle();
    expect(r.companion.floods, hasLength(1), reason: 'never flooded again');
  });

  test('nothing goes on air while a record write is unacknowledged', () async {
    final r = Rig();
    await r.start();
    r.companion.connect();
    await r.settle();
    final gate = Completer<void>();
    r.mem.gate = gate;
    r.engine.send('Runner 212 through');
    await pumpEventQueue();
    expect(r.companion.rawSent, isEmpty);
    gate.complete();
    r.mem.gate = null;
    await r.settle();
    expect(r.companion.floods, hasLength(1));
  });

  test('the own flood heard repeated gives Sent', () async {
    final r = Rig();
    await r.start();
    r.companion.connect();
    await r.settle();
    final id = r.engine.send('Checkpoint 4 clear')!;
    await r.settle();
    expect(r.engine.outboxState(id)!.kind, OutboxStateKind.queued);
    r.clock.advance(2000);
    r.companion.hear(testkitEcho(raw: r.companion.floods.single));
    await r.settle();
    expect(r.engine.outboxState(id)!.kind, OutboxStateKind.sent);
    expect(r.hasState(id, OutboxStateKind.sent), isTrue);
  });

  test('a depot announcement listing it gives Stored (1)', () async {
    final store = MemoryStore();
    store.records[syncKey(depot)] = testkitSyncRecord(
      secret: secret,
      depot: depot,
      epoch: epoch,
    );
    final r = Rig(store: store);
    await r.start();
    r.companion.connect();
    await r.settle();
    final id = r.engine.send('Checkpoint 4 clear')!;
    await r.settle();
    r.clock.advance(3000);
    r.companion.hear(
      testkitAnnouncement(
        secret: secret,
        depot: depot,
        epoch: epoch,
        counter: 1,
        depotTime: 100,
        listed: [r.companion.floods.single],
      ),
    );
    await r.settle();
    final st = r.engine.outboxState(id)!;
    expect(st.kind, OutboxStateKind.stored);
    expect(st.storedDepots, 1);
    expect(r.hasState(id, OutboxStateKind.stored, 1), isTrue);
    expect(r.companion.floods, hasLength(1));
  });

  test('an app restart restores the outbox', () async {
    final first = Rig();
    await first.start();
    first.companion.connect();
    await first.settle();
    final id = first.engine.send('Checkpoint 4 clear')!;
    await first.settle();
    expect(first.companion.floods, hasLength(1));
    await first.engine.dispose();

    final second = Rig(store: first.store, seed: seedRestart);
    await second.start();
    second.companion.connect();
    await second.settle();
    expect(second.engine.outboxState(id)!.kind, OutboxStateKind.queued);
    expect(second.engine.status()!.outboxMessages, 1);
    second.clock.advance(10 * 60 * 1000);
    await second.settle();
    expect(second.companion.floods, isEmpty, reason: 'not flooded again');

    // The stream carries on after the restored message.
    final next = second.engine.send('Runner 212 through')!;
    expect(next.senderEpoch, id.senderEpoch);
    expect(next.sequence, id.sequence + 1);
  });

  test('a restart on the durable store restores the view', () async {
    final dir = Directory.systemTemp.createTempSync('mk-engine-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/radio/channel';
    final store = await BridgeRecordStore.open(path);
    await store.writeRecord(
      syncKey(depot),
      testkitSyncRecord(secret: secret, depot: depot, epoch: epoch),
    );
    final first = Rig(store: store);
    await first.start();
    first.companion.connect();
    await first.settle();
    first.companion.push(channelData(first.engine.slot!, 'Water at 12'));
    final id = first.engine.send('Checkpoint 4 clear')!;
    await first.settle();
    first.clock.advance(3000);
    first.companion.hear(
      testkitAnnouncement(
        secret: secret,
        depot: depot,
        epoch: epoch,
        counter: 1,
        depotTime: 100,
        listed: [first.companion.floods.single],
      ),
    );
    await first.settle();
    expect(first.engine.outboxState(id)!.kind, OutboxStateKind.stored);
    await first.engine.dispose();
    store.dispose();

    final second = Rig(
      store: await BridgeRecordStore.open(path),
      seed: seedRestart,
    );
    await second.start();
    final items = second.engine
        .viewItems()
        .where((i) => i.kind == ViewItemKind.message)
        .toList();
    expect(
      items.map((i) => i.text),
      unorderedEquals(['Water at 12', 'Checkpoint 4 clear']),
    );
    final own = items.singleWhere((i) => i.text == 'Checkpoint 4 clear');
    expect(own.id, id);
    expect(own.state!.kind, OutboxStateKind.stored);
    expect(own.state!.storedDepots, 1);
  });

  test('a failed history write holds everything after it', () async {
    final r = Rig();
    await r.start();
    r.companion.connect();
    await r.settle();
    r.mem.historyFails = true;
    r.engine.send('Checkpoint 4 clear');
    await r.settle();
    expect(r.engine.historyFault, isTrue);
    expect(r.events.where((e) => e.kind == MemberEventKind.queued), isEmpty);
    expect(r.companion.rawSent, isEmpty);
    r.mem.historyFails = false;
    r.clock.advance(1000);
    await r.settle();
    expect(r.engine.historyFault, isFalse);
    expect(
      r.events.where((e) => e.kind == MemberEventKind.queued),
      hasLength(1),
    );
    expect(r.companion.floods, hasLength(1));
  });

  test('a slot that did not answer is never written', () async {
    final r = Rig();
    r.companion.unknown = {1, 2, 3, 4, 5, 6, 7};
    await r.start();
    r.companion.connect();
    await r.settle();
    expect(r.engine.state, ChannelEngineState.noSlot);
    expect(r.engine.slot, isNull);
    expect(r.companion.sent.where((f) => f[0] == 32), isEmpty);
    expect(noFreeSlotMessage, isNot(contains('\n')));

    r.companion.unknown = {1, 2};
    r.companion.disconnect();
    r.companion.connect();
    await r.settle();
    expect(r.engine.slot, 3);
    expect(r.engine.state, ChannelEngineState.running);
  });

  test('connecting puts the channel in a free slot once', () async {
    final r = Rig();
    await r.start();
    r.companion.connect();
    await r.settle();
    expect(r.engine.slot, 1);
    expect(r.companion.slotMap[1]!.secret, secret);
    r.companion.disconnect();
    r.companion.connect();
    await r.settle();
    expect(r.companion.sent.where((f) => f[0] == 32), hasLength(1));
  });

  test('channel data the companion queued reaches the view', () async {
    final r = Rig();
    await r.start();
    r.companion.connect();
    await r.settle();
    r.companion.push(channelData(r.engine.slot!, 'Water at 12'));
    await r.settle();
    expect(
      r.events
          .where((e) => e.kind == MemberEventKind.message)
          .map((e) => e.text),
      ['Water at 12'],
    );
    expect(
      r.engine
          .viewItems()
          .where((i) => i.kind == ViewItemKind.message)
          .single
          .text,
      'Water at 12',
    );
  });

  test('packets wait while the companion is away', () async {
    final r = Rig();
    await r.start();
    final id = r.engine.send('Checkpoint 4 clear')!;
    await r.settle();
    expect(r.companion.rawSent, isEmpty);
    expect(r.engine.outboxState(id)!.kind, OutboxStateKind.queued);
    r.companion.connect();
    await r.settle();
    expect(r.companion.floods, hasLength(1));
  });
}
