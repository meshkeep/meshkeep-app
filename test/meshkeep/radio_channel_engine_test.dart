// Meshkeep: the radio-backed channel engine (meshkeep-spec#330) on a fake
// clock and the bridge's TestRadio, through the real radio session and the
// real channel session.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/store.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_radio.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/radio/radio_channel_engine.dart';
import 'package:meshcore_open/meshkeep/radio/radio_cursor_store.dart';
import 'package:meshcore_open/meshkeep/radio/radio_session.dart';
import 'package:meshcore_open/meshkeep/radio/radio_state.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';

import 'bridge_cases.dart' as cases;
import 'support/fake_clock.dart';
import 'support/fake_radio.dart';
import 'support/flush.dart';
import 'support/ui_rig.dart'
    show FakeHost, FakeLink, FakeRunner, MemSessionStore;

// Fixed before the tests were written.
const int seedJoin = 0x5eed0334;
const int seedAway = 0x5eed0335;
const int seedCrash = 0x5eed0336;
const int seedGap = 0x5eed0337;
const int seedSecond = 0x5eed0338;
const int seedLeave = 0x5eed0339;
const int seedGate = 0x5eed033a;
const int seedNoMember = 0x5eed033b;
const int seedDrain = 0x5eed033c;

final Uint8List testInstallId = Uint8List.fromList([
  0x11,
  0x22,
  0x33,
  0x44,
  0x55,
  0x66,
  0x77,
  0x88,
]);

int appChannelHash() => channelHash(secret: cases.secret);

Uint8List radioPrefix() => Uint8List.fromList(testRadioKey.sublist(0, 4));

List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
List<int> le32(int v) => [
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

MessageId msgId(int sequence, {int digest = 0x33, int epoch = 0x0102}) =>
    MessageId(
      senderPrefix: radioPrefix(),
      senderEpoch: epoch,
      sequence: sequence,
      digest: Uint8List.fromList(List.filled(8, digest)),
    );

List<int> idBytes(MessageId id) => [
  ...id.senderPrefix,
  ...le16(id.senderEpoch),
  ...le32(id.sequence),
  ...id.digest,
];

Uint8List evQueued(
  int ch,
  MessageId id,
  List<int> ref,
  int senderTs,
  String text,
) => Uint8List.fromList([
  0x82,
  1,
  ch,
  ...idBytes(id),
  ...ref,
  ...le32(senderTs),
  ...utf8.encode(text),
]);

Uint8List evState(int ch, MessageId id, int code, [int arg = 0]) =>
    Uint8List.fromList([0x82, 2, ch, ...idBytes(id), code, arg]);

Uint8List evMessage(
  int ch,
  MessageId id,
  int senderTs,
  String text, {
  int source = 0,
  int? snrX4,
  int? rssi,
}) => Uint8List.fromList([
  0x82,
  6,
  ch,
  ...idBytes(id),
  ...le32(senderTs),
  source,
  snrX4 == null ? 0 : 1,
  (snrX4 ?? 0) & 0xff,
  (rssi ?? 0) & 0xff,
  ...utf8.encode(text),
]);

List<int> commandData(Uint8List f) {
  if (f.length < 5 || f[0] != cmdMeshkeep) return const [];
  if (f[1] == opConfigure || f[1] == 0x05) return f.sublist(5);
  return f.length > 3 ? f.sublist(3) : const [];
}

/// Takes its snapshot, then waits, so a commit can land before start returns.
class _GatedSnapshotStore extends MemoryRadioCursorStore {
  bool gateNextSnapshot = false;
  final Completer<void> snapshotTaken = Completer<void>();
  Completer<void>? _gate;

  void releaseSnapshot() {
    final g = _gate;
    _gate = null;
    if (g != null && !g.isCompleted) g.complete();
  }

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async {
    final snap = await super.loadSnapshot(radioKey: radioKey, channel: channel);
    if (gateNextSnapshot) {
      gateNextSnapshot = false;
      final g = Completer<void>();
      _gate = g;
      if (!snapshotTaken.isCompleted) snapshotTaken.complete();
      await g.future;
    }
    return snap;
  }
}

/// Writes a commit, then holds its future until the snapshot has been read,
/// so the broadcast arrives after the snapshot while the engine is loading.
class _CommitBeforeSnapshotStore extends MemoryRadioCursorStore {
  bool gate = false;
  bool _held = false;
  final Completer<void> wrote = Completer<void>();
  final Completer<void> snapshotRead = Completer<void>();
  final Completer<void> releaseCommit = Completer<void>();
  final Completer<void> releaseSnapshot = Completer<void>();

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    await super.commit(
      radioKey: radioKey,
      cursor: cursor,
      channel: channel,
      effects: effects,
    );
    if (gate && !_held && effects.isNotEmpty) {
      _held = true;
      if (!wrote.isCompleted) wrote.complete();
      await releaseCommit.future;
    }
  }

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async {
    if (!gate) {
      return super.loadSnapshot(radioKey: radioKey, channel: channel);
    }
    await wrote.future;
    final snap = await super.loadSnapshot(radioKey: radioKey, channel: channel);
    if (!snapshotRead.isCompleted) snapshotRead.complete();
    await releaseSnapshot.future;
    return snap;
  }
}

class _FailingStore extends MemoryRadioCursorStore {
  bool failNextCommit = false;
  int failedCommits = 0;

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    if (failNextCommit) {
      failNextCommit = false;
      failedCommits++;
      throw StateError('simulated crash before cursor commit');
    }
    return super.commit(
      radioKey: radioKey,
      cursor: cursor,
      channel: channel,
      effects: effects,
    );
  }
}

class _Rig {
  _Rig({
    required int seed,
    RadioCursorStore? cursorStore,
    this.installId,
    bool joinOnInit = false,
    TestRadio? model,
    this.stockOutboxMessages = 0,
  }) : store = cursorStore ?? MemoryRadioCursorStore() {
    radio = FakeRadio(seed: seed, radio: model);
    clock = FakeClock(mono: 1000);
    sessionStore = MemSessionStore(radioStore: store);
    if (joinOnInit) sessionStore.invite = cases.inviteText;
    radioSession = RadioSession(link: radio, clock: clock, cursorStore: store);
    session = MeshkeepSession(
      host: host,
      clock: clock,
      store: sessionStore,
      makeRunner:
          ({
            required host,
            required records,
            required invite,
            required terms,
            required senderPrefix,
            required slotName,
          }) {
            stockRunnerCalls++;
            final r = FakeRunner()..outboxMessages = stockOutboxMessages;
            stockRunners.add(r);
            return r;
          },
      makeRadioRunner:
          ({
            required host,
            required radio,
            required store,
            required radioKey,
            required invite,
            required channelHash,
          }) {
            radioRunnerCalls++;
            final e = RadioChannelEngine(
              radio: radio,
              clock: clock,
              store: store,
              radioKey: radioKey,
              secret: invite.secret,
              channelHash: channelHash,
              installId: installId,
              depots: invite.depots,
            );
            engine = e;
            return e;
          },
      radio: radioSession,
    );
  }

  final FakeLink link = FakeLink();
  late final FakeHost host = FakeHost(link);
  late final FakeRadio radio;
  late final FakeClock clock;
  final RadioCursorStore store;
  final Uint8List? installId;
  final int stockOutboxMessages;
  late final MemSessionStore sessionStore;
  late final RadioSession radioSession;
  late final MeshkeepSession session;
  RadioChannelEngine? engine;
  final List<FakeRunner> stockRunners = [];
  int radioRunnerCalls = 0;
  int stockRunnerCalls = 0;

  Future<void> up() async {
    link.connect();
    radio.connect();
    await session.init();
    radio.handshake();
    await settle();
  }

  Future<void> settle() async {
    for (var k = 0; k < 4; k++) {
      for (var i = 0; i < 8; i++) {
        await flush();
      }
      await radioSession.settled();
      await engine?.settled();
      for (var i = 0; i < 8; i++) {
        await flush();
      }
    }
  }

  Future<void> reconnect() async {
    radio.disconnect();
    await flush();
    radio.key = null;
    radio.sent.clear();
    radio.connect();
    await flush();
    radio.handshake();
    await settle();
  }
}

List<ViewItem> messagesOf(RadioChannelEngine e, String text) => [
  for (final i in e.viewItems())
    if (i.kind == ViewItemKind.message && i.text == text) i,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => MeshkeepCore.init());

  test(
    'join sends CONFIGURE and shows the channel from the Channel event',
    () async {
      final r = _Rig(seed: seedJoin);
      await r.up();
      expect(r.radioSession.state.channelsKnown, isTrue);
      expect(r.radioSession.state.holds(appChannelHash()), isFalse);

      r.radio.sent.clear();
      expect(await r.session.join(cases.inviteText), isTrue);
      await r.settle();

      final frames = r.radio.framesForOp(opConfigure);
      expect(frames, isNotEmpty);
      final data = commandData(frames.last);
      expect(data.first, 2, reason: 'CONFIGURE kind 2');
      expect(utf8.decode(data.sublist(1)), cases.inviteText);

      expect(r.radioSession.state.holds(appChannelHash()), isTrue);
      expect(r.radioSession.state.channels[appChannelHash()], 'Reading Half');
      expect(r.engine, isNotNull);
      expect(r.engine!.state, ChannelEngineState.running);
      expect(r.session.running, isTrue);
      expect(r.session.eventName, 'Reading Half');
      expect(r.stockRunnerCalls, 0);
    },
  );

  test(
    'a message received while the app was away appears once on reconnect',
    () async {
      final r = _Rig(seed: seedAway, joinOnInit: true);
      r.radio.addChannel(appChannelHash(), 'Reading Half');
      await r.up();
      expect(r.engine, isNotNull);
      expect(r.engine!.viewItems(), isEmpty);

      r.radio.disconnect();
      await flush();
      final id = msgId(1);
      r.radio.radio.appendEvent(
        event: evMessage(
          appChannelHash(),
          id,
          wall0 + 60,
          'Water at 12',
          source: 2,
        ),
      );

      r.radio.key = null;
      r.radio.sent.clear();
      r.radio.connect();
      await flush();
      r.radio.handshake();
      await r.settle();

      final items = messagesOf(r.engine!, 'Water at 12');
      expect(items, hasLength(1));
      expect(
        r.session.items.where((i) => i.text == 'Water at 12'),
        hasLength(1),
      );
      final received = r.session.logLines.where(
        (l) => l.contains(',received,'),
      );
      expect(received, hasLength(1));
      final cursor = await r.store.loadCursor(testRadioKeyHex);
      expect(cursor!.journalId, r.radio.journalId());
      expect(cursor.nextSequence, r.radio.nextSequence());
    },
  );

  test('a failed commit applies nothing twice after reconnect', () async {
    final store = _FailingStore();
    final r = _Rig(seed: seedCrash, cursorStore: store, joinOnInit: true);
    r.radio.addChannel(appChannelHash(), 'Reading Half');
    await r.up();
    expect(r.engine, isNotNull);
    final before = await store.loadCursor(testRadioKeyHex);

    r.radio.disconnect();
    await flush();
    final id = msgId(2);
    r.radio.radio.appendEvent(
      event: evMessage(appChannelHash(), id, wall0 + 120, 'River path clear'),
    );
    store.failNextCommit = true;
    r.radio.key = null;
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();

    expect(store.failedCommits, 1);
    expect(messagesOf(r.engine!, 'River path clear'), isEmpty);
    expect(r.session.items, isEmpty);
    expect(r.session.logLines.where((l) => l.contains(',received,')), isEmpty);
    final afterFail = await store.loadCursor(testRadioKeyHex);
    expect(afterFail, before);

    await r.reconnect();
    final items = messagesOf(r.engine!, 'River path clear');
    expect(items, hasLength(1));
    expect(
      r.session.items.where((i) => i.text == 'River path clear'),
      hasLength(1),
    );
    expect(
      r.session.logLines.where((l) => l.contains(',received,')),
      hasLength(1),
    );
    expect(
      await store.loadHistory(
        radioKey: testRadioKeyHex,
        channel: appChannelHash(),
      ),
      hasLength(1),
    );
  });

  test(
    'GAP sends ReportState, shows the earlier row and FetchHistory on ask',
    () async {
      final r = _Rig(seed: seedGap, joinOnInit: true);
      r.radio.addChannel(appChannelHash(), 'Reading Half');
      await r.up();
      expect(r.engine, isNotNull);

      r.radio.disconnect();
      await flush();
      r.radio.resetJournal();
      r.radio.key = null;
      r.radio.sent.clear();
      r.radio.connect();
      await flush();
      r.radio.handshake();
      await r.settle();

      expect(r.radio.ops, contains(0x05));
      final commands = r.radio
          .framesForOp(0x05)
          .map(commandData)
          .where((d) => d.length >= 2)
          .toList();
      expect(
        commands.any((d) => d[0] == 0x82 && d[1] == 6 && d[2] == 1),
        isTrue,
        reason: 'ReportState all',
      );
      expect(
        r.engine!.viewItems().where(
          (i) => i.kind == ViewItemKind.earlierOnDepot,
        ),
        isNotEmpty,
      );
      expect(
        r.session.items.where((i) => i.kind == ViewItemKind.earlierOnDepot),
        isNotEmpty,
      );
      expect(r.radioSession.state.channelsKnown, isTrue);
      expect(r.radioSession.state.holds(appChannelHash()), isTrue);

      r.radio.sent.clear();
      r.session.catchUp();
      await r.settle();
      final fetches = r.radio
          .framesForOp(0x05)
          .map(commandData)
          .where((d) => d.length >= 7 && d[0] == 0x82 && d[1] == 4)
          .toList();
      expect(fetches, hasLength(2));
      final invite = parseInvite(text: cases.inviteText);
      final depots = invite.depots.map((d) => d.toList()).toList();
      expect(fetches.map((d) => d.sublist(3, 7).toList()), containsAll(depots));
      expect(fetches.every((d) => d[2] == appChannelHash()), isTrue);
    },
  );

  test('another phone\'s messages on the radio show as the radio\'s', () async {
    final r = _Rig(
      seed: seedSecond,
      joinOnInit: true,
      installId: testInstallId,
    );
    r.radio.addChannel(appChannelHash(), 'Reading Half');
    await r.up();
    expect(r.engine, isNotNull);

    r.radio.disconnect();
    await flush();
    final otherId = msgId(3);
    final otherRef = <int>[
      0xee, 0xee, 0xee, 0xee, 0x04, 0x05, 0x06, 0x07, //
      1, 0, 0, 0,
    ];
    r.radio.radio.appendEvent(
      event: evQueued(
        appChannelHash(),
        otherId,
        otherRef,
        wall0 + 200,
        'From another phone',
      ),
    );
    r.radio.radio.appendEvent(event: evState(appChannelHash(), otherId, 5, 1));
    r.radio.key = null;
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();

    final items = messagesOf(r.engine!, 'From another phone');
    expect(items, hasLength(1));
    expect(r.engine!.isOwn(items.single), isFalse);
    expect(r.session.isOwn(items.single), isFalse);

    r.radio.disconnect();
    await flush();
    final mineId = msgId(4, digest: 0x44);
    final mineRef = <int>[...testInstallId, 1, 0, 0, 0];
    r.radio.radio.appendEvent(
      event: evQueued(
        appChannelHash(),
        mineId,
        mineRef,
        wall0 + 240,
        'From this install',
      ),
    );
    r.radio.key = null;
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();
    final mine = messagesOf(r.engine!, 'From this install');
    expect(mine, hasLength(1));
    expect(r.engine!.isOwn(mine.single), isTrue);
    expect(r.session.isOwn(mine.single), isTrue);
  });

  test('an app restart replays the journal from the durable cursor', () async {
    final store = MemoryRadioCursorStore();
    final first = _Rig(seed: seedCrash, cursorStore: store, joinOnInit: true);
    first.radio.addChannel(appChannelHash(), 'Reading Half');
    await first.up();
    expect(first.engine, isNotNull);

    first.radio.disconnect();
    await flush();
    final id = msgId(5);
    first.radio.radio.appendEvent(
      event: evMessage(
        appChannelHash(),
        id,
        wall0 + 300,
        'Across a restart',
        source: 2,
      ),
    );

    final second = _Rig(
      seed: seedCrash + 1,
      cursorStore: store,
      joinOnInit: true,
      model: first.radio.radio,
    );
    await second.up();

    expect(messagesOf(second.engine!, 'Across a restart'), hasLength(1));
    expect(
      second.session.items.where((i) => i.text == 'Across a restart'),
      hasLength(1),
    );
    expect(
      second.session.logLines.where((l) => l.contains(',received,')),
      hasLength(1),
    );
  });

  test('a radio lacking the held channel offers to send its invite', () async {
    final r = _Rig(seed: seedAway + 1, joinOnInit: true);
    await r.up();
    expect(r.radioSession.state.channelsKnown, isTrue);
    expect(r.radioSession.state.holds(appChannelHash()), isFalse);
    expect(r.session.radioLacksHeldChannel, isTrue);

    expect(await r.session.sendInviteToRadio(), isTrue);
    await r.settle();
    final frames = r.radio.framesForOp(opConfigure);
    expect(frames, isNotEmpty);
    expect(commandData(frames.last).first, 2);
    expect(r.radioSession.state.holds(appChannelHash()), isTrue);
    expect(r.engine, isNotNull);
    expect(r.session.running, isTrue);
  });

  test(
    'leave sends CONFIGURE kind 3 for the channel hash and prunes history',
    () async {
      final r = _Rig(seed: seedLeave);
      await r.up();
      expect(await r.session.join(cases.inviteText), isTrue);
      await r.settle();
      expect(r.radioSession.state.holds(appChannelHash()), isTrue);
      expect(r.engine, isNotNull);
      final cursor = await r.store.loadCursor(testRadioKeyHex);
      await r.store.commit(
        radioKey: testRadioKeyHex,
        cursor: cursor!,
        channel: appChannelHash(),
        effects: [
          HistoryEntry(
            kind: HistoryKind.message,
            message: msgId(9),
            senderTs: wall0,
            received: wall0,
            text: 'to prune',
          ),
        ],
      );
      expect(
        await r.store.loadHistory(
          radioKey: testRadioKeyHex,
          channel: appChannelHash(),
        ),
        hasLength(1),
      );

      r.radio.sent.clear();
      expect(await r.session.leave(), isTrue);
      await r.settle();

      final frames = r.radio.framesForOp(opConfigure);
      expect(frames, isNotEmpty);
      final data = commandData(frames.last);
      expect(data, [3, appChannelHash()]);
      expect(r.radioSession.state.holds(appChannelHash()), isFalse);
      expect(r.session.joined, isFalse);
      expect(r.session.running, isFalse);
      expect(
        await r.store.loadHistory(
          radioKey: testRadioKeyHex,
          channel: appChannelHash(),
        ),
        isEmpty,
      );
    },
  );

  test(
    'an event covered by the history snapshot is skipped as a live event',
    () async {
      const seed = seedCrash + 2;
      final store = _CommitBeforeSnapshotStore();
      final first = _Rig(seed: seed, cursorStore: store, joinOnInit: true);
      first.radio.addChannel(appChannelHash(), 'Reading Half');
      await first.up();
      expect(first.engine, isNotNull);

      first.radio.disconnect();
      await flush();
      first.radio.radio.appendEvent(
        event: evMessage(
          appChannelHash(),
          msgId(7),
          wall0 + 420,
          'Covered once',
          source: 2,
        ),
      );

      store.gate = true;
      final second = _Rig(
        seed: seed + 1,
        cursorStore: store,
        joinOnInit: true,
        model: first.radio.radio,
      );
      final up = second.up();
      for (var i = 0; i < 1000 && !store.snapshotRead.isCompleted; i++) {
        await flush();
      }
      expect(store.snapshotRead.isCompleted, isTrue);
      expect(second.engine, isNotNull);
      final liveEvents = <MemberEvent>[];
      final sub = second.engine!.events.listen(liveEvents.add);
      store.releaseCommit.complete();
      for (var i = 0; i < 32; i++) {
        await flush();
      }
      store.releaseSnapshot.complete();
      await up;
      await second.settle();
      await sub.cancel();

      expect(messagesOf(second.engine!, 'Covered once'), hasLength(1));
      expect(
        second.session.items.where((i) => i.text == 'Covered once'),
        hasLength(1),
      );
      expect(
        liveEvents.where((e) => e.kind == MemberEventKind.message),
        isEmpty,
      );
      expect(
        second.session.logLines.where((l) => l.contains(',received,')),
        isEmpty,
      );
    },
  );

  test(
    'a message committed during engine start is shown and logged once',
    () async {
      final store = _GatedSnapshotStore();
      final first = _Rig(seed: seedGate, cursorStore: store, joinOnInit: true);
      first.radio.addChannel(appChannelHash(), 'Reading Half');
      await first.up();
      expect(first.engine, isNotNull);

      first.radio.disconnect();
      await flush();
      final id = msgId(6);
      first.radio.radio.appendEvent(
        event: evMessage(
          appChannelHash(),
          id,
          wall0 + 360,
          'During start',
          source: 2,
        ),
      );

      store.gateNextSnapshot = true;
      final second = _Rig(
        seed: seedGate + 1,
        cursorStore: store,
        joinOnInit: true,
        model: first.radio.radio,
      );
      final up = second.up();
      for (var i = 0; i < 1000 && !store.snapshotTaken.isCompleted; i++) {
        await flush();
      }
      expect(store.snapshotTaken.isCompleted, isTrue);
      for (var i = 0; i < 1000; i++) {
        final c = await store.loadCursor(testRadioKeyHex);
        if (c != null && c.nextSequence == second.radio.nextSequence()) break;
        await flush();
      }
      final cursor = await store.loadCursor(testRadioKeyHex);
      expect(cursor!.nextSequence, second.radio.nextSequence());
      store.releaseSnapshot();
      await up;
      await second.settle();

      expect(messagesOf(second.engine!, 'During start'), hasLength(1));
      expect(
        second.session.items.where((i) => i.text == 'During start'),
        hasLength(1),
      );
      expect(
        second.session.logLines.where((l) => l.contains(',received,')),
        hasLength(1),
      );
    },
  );

  test(
    'a Meshkeep radio without member capabilities uses the stock slot on join and leave',
    () async {
      final model = TestRadio.withConfig(
        seed: seedNoMember,
        capabilities: 1,
        eventVersion: 0x82,
        commandVersion: 0x82,
      );
      final r = _Rig(seed: seedNoMember, model: model);
      await r.up();
      expect(r.radioSession.state.kind, RadioKind.meshkeep);
      expect(r.radioSession.state.advertisesOutboxAndSync, isFalse);

      expect(await r.session.join(cases.inviteText), isTrue);
      await r.settle();
      expect(r.radio.framesForOp(opConfigure), isEmpty);
      expect(r.stockRunnerCalls, 1);
      expect(r.session.running, isTrue);

      final secret = parseInvite(text: cases.inviteText).secret;
      r.link.slotMap[1] = CompanionSlot(
        index: 1,
        name: 'MK Reading Half',
        secret: secret,
      );
      r.radio.sent.clear();
      expect(await r.session.leave(), isTrue);
      await r.settle();
      expect(r.radio.framesForOp(opConfigure), isEmpty);
      expect(r.link.slotMap[1]!.name, isEmpty);
      expect(r.link.slotMap[1]!.secret, Uint8List(16));
      expect(r.session.joined, isFalse);
    },
  );

  test(
    'a radio-held channel starts a drain-only runner when stock outbox records exist',
    () async {
      final r = _Rig(seed: seedDrain, joinOnInit: true, stockOutboxMessages: 1);
      r.sessionStore.records.records[RecordKey(class_: 2, id: Uint8List(16))] =
          Uint8List.fromList([1]);
      r.radio.addChannel(appChannelHash(), 'Reading Half');
      await r.up();
      await r.settle();

      expect(r.engine, isNotNull);
      expect(r.engine!.state, ChannelEngineState.running);
      expect(r.stockRunners, hasLength(1));
      final drain = r.stockRunners.single;
      expect(drain.draining, isTrue);
      expect(drain.startCalls, 1);
      expect(drain.disposals, 0);

      drain.outboxMessages = 0;
      drain.emit(const MemberEvent(kind: MemberEventKind.storageRecovered));
      for (var i = 0; i < 16; i++) {
        await flush();
      }
      expect(drain.disposals, 1);
      expect(r.session.running, isTrue);
      expect(r.engine!.state, ChannelEngineState.running);
    },
  );

  test('GAP earlier events carry the invite depots', () async {
    final r = _Rig(seed: seedGap + 2, joinOnInit: true);
    r.radio.addChannel(appChannelHash(), 'Reading Half');
    await r.up();
    final earlier = <MemberEvent>[];
    final sub = r.engine!.events.listen((e) {
      if (e.kind == MemberEventKind.earlierOnDepot) earlier.add(e);
    });
    r.radio.disconnect();
    await flush();
    r.radio.resetJournal();
    r.radio.key = null;
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();
    await sub.cancel();
    final depots = parseInvite(text: cases.inviteText).depots;
    expect(earlier, isNotEmpty);
    expect(
      earlier.every((e) => e.depot != null && e.depot!.length == 4),
      isTrue,
    );
    expect(earlier.map((e) => e.depot!), containsAll(depots));
    expect(earlier.any((e) => e.depot!.every((b) => b == 0)), isFalse);
  });
}
