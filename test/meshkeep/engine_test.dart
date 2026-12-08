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
import 'package:meshcore_open/meshkeep/engine/clock.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';

final secret = Uint8List.fromList(List.generate(16, (i) => 0x40 + i));
final depot = Uint8List.fromList([0xd0, 0xd1, 0xd2, 0xd3]);
final ownPrefix = Uint8List.fromList([0xa1, 0xb2, 0xc3, 0xd4]);
const epoch = 0x0101;
const wall0 = 1767300000;

// Fixed before the tests were written.
const seedFirst = 0x5eed0084;
const seedRestart = 0x5eed0085;

class FakeTimer implements EngineTimer {
  FakeTimer(this.at, this.callback);

  final int at;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;
}

class FakeClock implements EngineClock {
  int mono = 1000;
  final List<FakeTimer> timers = [];

  @override
  int get monoMs => mono;

  @override
  int? get unixS => wall0 + mono ~/ 1000;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) {
    final t = FakeTimer(atMonoMs, callback);
    timers.add(t);
    return t;
  }

  /// Moves time on, firing each timer as its time comes.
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

class FakeCompanion implements CompanionLink {
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _readiness = StreamController<bool>.broadcast(sync: true);
  final List<Uint8List> sent = [];
  final Map<int, CompanionSlot> slotMap = {
    0: CompanionSlot(index: 0, name: 'Public', secret: Uint8List(16)..[0] = 1),
  };
  bool ready = false;
  int connections = 0;
  Set<int> unknown = {};

  /// Raw packets sent with CMD_SEND_RAW_PACKET.
  List<Uint8List> get rawSent => [
    for (final f in sent)
      if (f[0] == mkCmdSendRawPacket) Uint8List.sublistView(f, 2),
  ];

  /// Channel packets flooded: GRP_DATA with route type 0 or 1.
  List<Uint8List> get floods => [
    for (final r in rawSent)
      if ((r[0] >> 2) & 0x0f == 0x06 && r[0] & 0x03 <= 1) r,
  ];

  void connect() {
    connections++;
    ready = true;
    _readiness.add(true);
  }

  void disconnect() {
    ready = false;
    _readiness.add(false);
  }

  /// The radio heard [raw]: PUSH_CODE_LOG_RX_DATA.
  void hear(List<int> raw) =>
      _frames.add(Uint8List.fromList([mkPushLogRxData, 24, 0xb0, ...raw]));

  void push(List<int> frame) => _frames.add(Uint8List.fromList(frame));

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Stream<bool> get readiness => _readiness.stream;

  @override
  bool get isReady => ready;

  @override
  int get connection => connections;

  @override
  List<CompanionSlot> get slots => slotMap.values.toList();

  @override
  Set<int> get unknownSlots => unknown;

  @override
  int get slotCount => 8;

  @override
  Future<void> sendFrame(Uint8List frame) async {
    if (!ready) throw StateError('not connected');
    sent.add(frame);
  }

  @override
  Future<void> setSlot(int index, String name, Uint8List secret) async {
    sent.add(Uint8List.fromList([32, index]));
    slotMap[index] = CompanionSlot(index: index, name: name, secret: secret);
  }
}

class MemoryStore implements MeshkeepRecordStore {
  final Map<RecordKey, Uint8List> records = {};

  /// When set, writes wait for it.
  Completer<void>? gate;

  /// Raw packets sent when each write became durable.
  final List<int> sentAtWrite = [];
  FakeCompanion? companion;

  final List<HistoryEntry> history = [];

  /// When true, history writes fail.
  bool historyFails = false;

  @override
  Future<Map<RecordKey, Uint8List>> loadRecords() async => Map.of(records);

  @override
  Future<List<HistoryEntry>> loadHistory() async => List.of(history);

  @override
  Future<void> appendHistory(HistoryEntry entry) async {
    if (historyFails) throw StateError('disk full');
    history.add(entry);
  }

  @override
  Future<void> writeRecord(RecordKey key, Uint8List value) async {
    final g = gate;
    if (g != null) await g.future;
    if (value.isEmpty) {
      records.remove(key);
    } else {
      records[key] = value;
    }
    sentAtWrite.add(companion?.rawSent.length ?? 0);
  }
}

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

InviteTerms terms() => InviteTerms(
  depots: [depot],
  validFrom: wall0 - 3600,
  validUntil: wall0 + 86400,
);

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
