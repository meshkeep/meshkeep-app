// Meshkeep: the fake companion and in-memory record store the engine, end to
// end, screen and vault tests share, with the channel secret and depot id they
// agree on.

import 'dart:async';
import 'dart:typed_data';

import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/store.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';

import 'fake_clock.dart' show wall0;

final secret = Uint8List.fromList(List.generate(16, (i) => 0x40 + i));
final depot = Uint8List.fromList([0xd0, 0xd1, 0xd2, 0xd3]);
final ownPrefix = Uint8List.fromList([0xa1, 0xb2, 0xc3, 0xd4]);
const epoch = 0x0101;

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

InviteTerms terms() => InviteTerms(
  depots: [depot],
  validFrom: wall0 - 3600,
  validUntil: wall0 + 86400,
);
