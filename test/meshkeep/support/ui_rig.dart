// Meshkeep: the rig the channel screen and session tests share: a fake
// companion, a fake host and runner, an in-memory session store and a session
// over them. Building one clears the hidden-channel list, so no test depends
// on the one before it.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/channel_runner.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';
import 'package:meshcore_open/meshkeep/radio/radio_cursor_store.dart';
import 'package:meshcore_open/meshkeep/ui/hidden_channels.dart';
import 'package:meshcore_open/meshkeep/ui/host.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';
import 'package:meshcore_open/meshkeep/ui/session_store.dart';

import 'engine_fakes.dart';
import 'fake_clock.dart' show FakeClock, wall0;

// Fixed before the tests were written.
const seedUi = 0x5eed0099;

final Uint8List testOwnKey = Uint8List.fromList([
  ...ownPrefix,
  ...List.filled(28, 7),
]);

/// A companion that records the real `CMD_SET_CHANNEL` frames.
class FakeLink extends FakeCompanion {
  /// When it returns a list, that is what the slots read as.
  List<CompanionSlot>? Function()? slotsOverride;

  @override
  List<CompanionSlot> get slots => slotsOverride?.call() ?? super.slots;

  /// When set, [setSlot] throws it and changes nothing.
  Object? setSlotError;

  /// When set, [setSlot] waits for it.
  Completer<void>? setSlotGate;

  @override
  Future<void> setSlot(int index, String name, Uint8List secret) async {
    await setSlotGate?.future;
    final e = setSlotError;
    if (e != null) throw e;
    sent.add(buildSetChannelFrame(index, name, secret));
    slotMap[index] = CompanionSlot(index: index, name: name, secret: secret);
  }

  List<Uint8List> get setChannelFrames => [
    for (final f in sent)
      if (f[0] == cmdSetChannel) f,
  ];
}

class FakeHost implements MeshkeepHost {
  FakeHost(this.link);

  @override
  final FakeLink link;

  @override
  Uint8List? get ownKey => _ownKey;
  final Uint8List _ownKey = testOwnKey;

  @override
  String get deviceName => 'Radio 1';

  @override
  Uint8List? scopeKey;

  final ChangeNotifier notifier = ChangeNotifier();

  @override
  Listenable get changes => notifier;
}

class MemSessionStore implements MeshkeepSessionStore {
  MemSessionStore({RadioCursorStore? radioStore})
    : radioStore = radioStore ?? MemoryRadioCursorStore();

  String? invite;
  final List<String> log = [];
  final MemoryStore records = MemoryStore();
  bool cleared = false;

  /// When set, [clear] throws it and changes nothing.
  Object? clearError;

  @override
  Future<String?> loadInvite() async => invite;

  void Function()? onSaveInvite;

  @override
  Future<void> saveInvite(String text) async {
    invite = text;
    onSaveInvite?.call();
  }

  @override
  Future<void> clear() async {
    final e = clearError;
    if (e != null) throw e;
    invite = null;
    log.clear();
    cleared = true;
  }

  @override
  Future<List<String>> loadLog() async => List.of(log);

  @override
  Future<void> appendLog(String line) async => log.add(line);

  /// When set, [openRecords] waits for it.
  Completer<void>? openGate;

  @override
  Future<MeshkeepRecordStore> openRecords(String name) async {
    await openGate?.future;
    return records;
  }

  final RadioCursorStore radioStore;

  @override
  Future<RadioCursorStore> openRadioStore() async => radioStore;
}

class FakeRunner implements ChannelRunner {
  final _events = StreamController<MemberEvent>.broadcast(sync: true);
  final List<ViewItem> items = [];
  final List<String> sentTexts = [];
  final List<Uint8List> fetched = [];
  int seq = 0;
  void Function()? onFetch;

  @override
  Stream<MemberEvent> get events => _events.stream;

  @override
  ChannelEngineState state = ChannelEngineState.running;

  @override
  int? get slot => 1;

  /// When set, the next [start] throws it.
  Object? startError;
  int startCalls = 0;

  @override
  Future<void> start() async {
    startCalls++;
    final e = startError;
    startError = null;
    if (e != null) throw e;
  }

  /// When set, [send] is refused for this reason, as the core would.
  Refusal? refuse;

  @override
  DepotObservation? depotObservation(Uint8List depot) => null;

  @override
  bool isOwn(ViewItem item) {
    final id = item.id;
    if (id == null) return false;
    for (var n = 0; n < id.senderPrefix.length && n < 4; n++) {
      if (id.senderPrefix[n] != ownPrefix[n]) return false;
    }
    return true;
  }

  @override
  List<ViewItem> viewItems() => List.of(items);

  MessageId id(int n) => MessageId(
    senderPrefix: ownPrefix,
    senderEpoch: epoch,
    sequence: n,
    digest: Uint8List(8),
  );

  /// Own outbox messages still held; zero means the outbox is empty.
  int outboxMessages = 0;
  int drainOnlyCalls = 0;
  bool draining = false;

  @override
  bool get outboxEmpty => outboxMessages == 0;

  @override
  void drainOnly() {
    drainOnlyCalls++;
    draining = true;
  }

  @override
  bool get isDraining => draining;

  @override
  MessageId? send(String text) {
    if (draining) return null;
    final no = refuse;
    if (no != null) {
      emit(MemberEvent(kind: MemberEventKind.refused, refusal: no));
      return null;
    }
    sentTexts.add(text);
    final m = id(seq++);
    items.add(
      ViewItem(
        kind: ViewItemKind.message,
        id: m,
        text: text,
        state: const OutboxState(
          kind: OutboxStateKind.queued,
          storedDepots: 0,
          expired: false,
        ),
      ),
    );
    emit(
      MemberEvent(
        kind: MemberEventKind.queued,
        message: m,
        senderTs: wall0,
        text: text,
      ),
    );
    return m;
  }

  /// Gives message [n] a new state, as the core would.
  void setState(int n, OutboxStateKind kind, {int stored = 0}) {
    final i = items.indexWhere((x) => x.id == id(n));
    final st = OutboxState(kind: kind, storedDepots: stored, expired: false);
    items[i] = ViewItem(
      kind: ViewItemKind.message,
      id: id(n),
      text: items[i].text,
      state: st,
    );
    emit(MemberEvent(kind: MemberEventKind.state, message: id(n), state: st));
  }

  void emit(MemberEvent ev) => _events.add(ev);

  @override
  void retry(MessageId message) {}

  final List<MessageId> discarded = [];

  @override
  void discard(MessageId message) => discarded.add(message);

  @override
  void fetchOlder(Uint8List depot) {
    fetched.add(depot);
    onFetch?.call();
  }

  @override
  void inviteChanged(InviteTerms terms) {}

  @override
  Future<void> settled() async {}

  int disposals = 0;

  @override
  Future<void> dispose() async => disposals++;
}

class Rig {
  Rig({bool real = false, int occupied = 1}) {
    MeshkeepHidden.clear();
    for (var i = 1; i < occupied; i++) {
      link.slotMap[i] = CompanionSlot(
        index: i,
        name: 'Other $i',
        secret: Uint8List(16)..[0] = 100 + i,
      );
    }
    host = FakeHost(link);
    session = MeshkeepSession(
      host: host,
      clock: clock,
      store: store,
      makeRunner: real
          ? engineRunnerFactory(clock, () => MkRng.seeded(seed: seedUi))
          : ({
              required host,
              required records,
              required invite,
              required terms,
              required senderPrefix,
              required slotName,
            }) => runner,
    );
  }

  final FakeLink link = FakeLink();
  final FakeClock clock = FakeClock();
  late final FakeHost host;
  final MemSessionStore store = MemSessionStore();
  final FakeRunner runner = FakeRunner();
  late final MeshkeepSession session;

  Future<void> up() async {
    link.connect();
    await session.init();
  }
}
