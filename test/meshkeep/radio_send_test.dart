// Meshkeep: sending through a Meshkeep radio (meshkeep-spec#331): client
// references, the resend rule, Try again and discard, switching radios and
// reinstall behaviour, on a fake clock with the bridge's TestRadio.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/radio.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_radio.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/radio/install_id.dart';
import 'package:meshcore_open/meshkeep/radio/radio_channel_engine.dart';
import 'package:meshcore_open/meshkeep/radio/radio_cursor_store.dart';
import 'package:meshcore_open/meshkeep/radio/radio_session.dart';
import 'package:meshcore_open/meshkeep/radio/radio_state.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';
import 'package:meshcore_open/meshkeep/ui/strings.dart';

import 'bridge_cases.dart' as cases;
import 'support/fake_clock.dart';
import 'support/fake_radio.dart';
import 'support/flush.dart';
import 'support/ui_rig.dart'
    show FakeHost, FakeLink, FakeRunner, MemSessionStore;

// Fixed before the tests were written.
const int seedSend = 0x5eed0401;
const int seedDrop = 0x5eed0402;
const int seedQueuedSeen = 0x5eed0403;
const int seedReboot = 0x5eed0404;
const int seedReinstallOld = 0x5eed0405;
const int seedReinstallNew = 0x5eed0406;
const int seedSecondPhone = 0x5eed0407;
const int seedSwitch = 0x5eed0408;
const int seedHeldAway = 0x5eed0409;
const int seedRetry = 0x5eed040a;
const int seedDiscard = 0x5eed040b;
const int seedInstall = 0x5eed040c;
const int seedRestartPending = 0x5eed040d;
const int seedSwitchStock = 0x5eed040e;
const int seedSwitchLack = 0x5eed040f;
const int seedErrors = 0x5eed0410;
const int seedPendingDiscard = 0x5eed0411;
const int seedStockWindow = 0x5eed0412;
const int seedDuplicate = 0x5eed0413;
const int seedHeldStock = 0x5eed0414;
const int seedRestartQueued = 0x5eed0415;
const int seedHeldRestart = 0x5eed0416;
const int seedStaleHeld = 0x5eed0417;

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
final Uint8List otherInstallId = Uint8List.fromList([
  0x91,
  0x92,
  0x93,
  0x94,
  0x95,
  0x96,
  0x97,
  0x98,
]);
final String testRadioKey2Hex =
    'a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf';

int appChannelHash() => channelHash(secret: cases.secret);

List<int> le16(int v) => [v & 0xff, (v >> 8) & 0xff];
List<int> le32(int v) => [
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

List<int> idBytes(MessageId id) => [
  ...id.senderPrefix,
  ...le16(id.senderEpoch),
  ...le32(id.sequence),
  ...id.digest,
];

Uint8List evState(int ch, MessageId id, int code, [int arg = 0]) =>
    Uint8List.fromList([0x82, 2, ch, ...idBytes(id), code, arg]);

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

MessageId msgId(int sequence, {int digest = 0x33, int epoch = 0x0102}) =>
    MessageId(
      senderPrefix: Uint8List.fromList([0x60, 0x61, 0x62, 0x63]),
      senderEpoch: epoch,
      sequence: sequence,
      digest: Uint8List.fromList(List.filled(8, digest)),
    );

List<int> commandData(Uint8List f) {
  if (f.length < 5 || f[0] != cmdMeshkeep) return const [];
  if (f[1] == opConfigure || f[1] == 0x05) return f.sublist(5);
  return f.length > 3 ? f.sublist(3) : const [];
}

class _Rig {
  _Rig({
    required int seed,
    Uint8List? installId,
    this.radioName,
    RadioCursorStore? cursorStore,
    TestRadio? model,
    bool joinOnInit = true,
    String? radioKey,
  }) : store = cursorStore ?? MemoryRadioCursorStore(),
       installId = installId ?? testInstallId {
    radio = FakeRadio(
      seed: seed,
      radio:
          model ??
          (TestRadio(seed: seed)
            ..addChannel(hash: appChannelHash(), name: 'Reading Half')),
      key: radioKey,
      name: radioName,
    );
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
            final runner = FakeRunner();
            stockRunners.add(runner);
            return runner;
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
              installId: this.installId,
              depots: invite.depots,
              validFrom: invite.validFrom,
              validUntil: invite.validUntil,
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
  final Uint8List installId;
  final String? radioName;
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
    radio.key ??= testRadioKeyHex;
    radio.sent.clear();
    radio.connect();
    await flush();
    radio.handshake();
    await settle();
  }

  List<List<int>> commandDataFrames() => [
    for (final f in radio.framesForOp(0x05))
      if (commandData(f).length >= 2) commandData(f),
  ];

  List<List<int>> sends() => [
    for (final d in commandDataFrames())
      if (d[0] == 0x82 && d[1] == 1) d,
  ];

  List<List<int>> tryAgains() => [
    for (final d in commandDataFrames())
      if (d[0] == 0x82 && d[1] == 3) d,
  ];

  List<List<int>> discards() => [
    for (final d in commandDataFrames())
      if (d[0] == 0x82 && d[1] == 2) d,
  ];
}

List<ViewItem> messagesOf(RadioChannelEngine e, String text) => [
  for (final i in e.viewItems())
    if (i.kind == ViewItemKind.message && i.text == text) i,
];

List<int> refOfSend(List<int> data) => data.sublist(3, 15);
String textOfSend(List<int> data) => utf8.decode(data.sublist(15));
int counterOf(List<int> ref) =>
    ref[8] | (ref[9] << 8) | (ref[10] << 16) | (ref[11] << 24);

Future<void> _waitForSend(_Rig r) async {
  for (var i = 0; i < 1000 && r.sends().isEmpty; i++) {
    await flush();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => MeshkeepCore.init());

  test(
    'install ID is made once from injected bytes and its counter persists',
    () async {
      final store = MemoryInstallIdStore();
      final made = await InstallId.loadOrCreate(
        store: store,
        randomBytes: (_) => Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
      );
      expect(made.id, [1, 2, 3, 4, 5, 6, 7, 8]);
      final first = made.nextReference();
      expect(first.sublist(0, 8), [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(counterOf(first), 1);
      expect(counterOf(made.nextReference()), 2);
      await made.flush();

      final again = await InstallId.loadOrCreate(
        store: store,
        randomBytes: (_) => throw StateError('must not draw a new ID'),
      );
      expect(again.id, made.id);
      expect(again.counter, 2);
      expect(counterOf(again.nextReference()), 3);

      final reinstalled = await InstallId.loadOrCreate(
        store: MemoryInstallIdStore(),
        randomBytes: (_) => Uint8List.fromList([9, 8, 7, 6, 5, 4, 3, 2]),
      );
      expect(reinstalled.id, [9, 8, 7, 6, 5, 4, 3, 2]);
    },
  );

  test(
    'send carries the install ID and counter and shows from Queued',
    () async {
      final r = _Rig(seed: seedSend);
      await r.up();
      expect(r.engine, isNotNull);
      r.radio.sent.clear();

      expect(r.session.send('Checkpoint 4 clear'), isNull);
      await r.settle();

      final sends = r.sends();
      expect(sends, hasLength(1));
      final data = sends.single;
      expect(data[0], 0x82);
      expect(data[1], 1);
      expect(data[2], appChannelHash());
      final ref = refOfSend(data);
      expect(ref.sublist(0, 8), testInstallId);
      expect(counterOf(ref), 1);
      expect(textOfSend(data), 'Checkpoint 4 clear');

      final items = messagesOf(r.engine!, 'Checkpoint 4 clear');
      expect(items, hasLength(1));
      expect(r.engine!.isOwn(items.single), isTrue);
      expect(r.session.isOwn(items.single), isTrue);
      expect(items.single.state!.kind, OutboxStateKind.queued);
      expect(
        r.session.logLines.where((l) => l.contains(',sent,queued,')),
        hasLength(1),
      );

      r.session.send('Second');
      await r.settle();
      final refs = r.sends().map(refOfSend).toList();
      expect(counterOf(refs[0]), 1);
      expect(counterOf(refs[1]), 2);
      expect(refs[1].sublist(0, 8), testInstallId);
    },
  );

  test(
    'link drops after Send before OK: resends same reference to same radio',
    () async {
      final r = _Rig(seed: seedDrop, radioName: 'X');
      await r.up();
      r.radio.sent.clear();
      r.radio.dropNextMeshkeep = true;

      r.session.send('Lost on the link');
      await _waitForSend(r);
      expect(r.sends(), hasLength(1));
      final firstRef = refOfSend(r.sends().single);

      r.radio.disconnect();
      await flush();
      await r.settle();

      final pending = messagesOf(r.engine!, 'Lost on the link').single;
      expect(r.engine!.stateTextFor(pending), 'Not confirmed by radio X');

      r.radio.sent.clear();
      r.radio.connect();
      await flush();
      r.radio.handshake();
      await r.settle();

      final sends = r.sends();
      expect(sends, hasLength(1), reason: 'one resend after catch-up');
      final resent = sends.single;
      expect(refOfSend(resent), firstRef);
      expect(textOfSend(resent), 'Lost on the link');
      final items = messagesOf(r.engine!, 'Lost on the link');
      expect(items, hasLength(1));
      expect(items.single.id, isNot(pending.id));
      expect(r.engine!.isOwn(items.single), isTrue);
      expect(items.single.state!.kind, OutboxStateKind.queued);
    },
  );

  test('a Queued event seen while catching up prevents a resend', () async {
    final r = _Rig(seed: seedQueuedSeen);
    await r.up();
    r.radio.sent.clear();
    // The radio takes the Send and journals Queued, but the link drops
    // before the reply reaches the app.
    r.radio.holdCommandFrames = true;
    r.session.send('Reply lost');
    await _waitForSend(r);
    final firstRef = refOfSend(r.sends().single);
    r.radio.disconnect();
    await flush();
    r.radio.heldFrames.clear();
    r.radio.holdCommandFrames = false;
    await r.settle();

    final pending = messagesOf(r.engine!, 'Reply lost').single;
    expect(
      r.engine!.stateTextFor(pending),
      isNotNull,
      reason: 'shown as not confirmed while disconnected',
    );
    r.radio.sent.clear();
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();

    expect(r.sends(), isEmpty, reason: 'Queued shown for the reference');
    final items = messagesOf(r.engine!, 'Reply lost');
    expect(items, hasLength(1));
    expect(items.single.state!.kind, OutboxStateKind.queued);
    expect(counterOf(firstRef), 1);
  });

  test('radio reboots mid-Send: resends once and queues one message', () async {
    final r = _Rig(seed: seedReboot);
    await r.up();
    r.radio.sent.clear();
    r.radio.dropNextMeshkeep = true;
    r.session.send('Across a reboot');
    await _waitForSend(r);
    final firstRef = refOfSend(r.sends().single);
    r.radio.disconnect();
    await flush();
    await r.settle();

    // The reboot loses the record before it was durable: a fresh radio with
    // the same key and an empty outbox.
    r.radio.radio = TestRadio(seed: seedReboot)
      ..addChannel(hash: appChannelHash(), name: 'Reading Half');
    r.radio.sent.clear();
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();

    final sends = r.sends();
    expect(sends, hasLength(1));
    expect(refOfSend(sends.single), firstRef);
    expect(messagesOf(r.engine!, 'Across a reboot'), hasLength(1));
  });

  test(
    'a reinstall with a new install ID shows queued messages as the radio\'s',
    () async {
      final first = _Rig(seed: seedReinstallOld);
      await first.up();
      first.session.send('From the old install');
      await first.settle();
      expect(messagesOf(first.engine!, 'From the old install'), hasLength(1));
      expect(
        first.engine!.isOwn(
          messagesOf(first.engine!, 'From the old install').single,
        ),
        isTrue,
      );

      final second = _Rig(
        seed: seedReinstallNew,
        installId: otherInstallId,
        model: first.radio.radio,
      );
      await second.up();
      final items = messagesOf(second.engine!, 'From the old install');
      expect(items, hasLength(1));
      expect(second.engine!.isOwn(items.single), isFalse);
      expect(second.session.isOwn(items.single), isFalse);
      expect(
        second.session.logLines.where((l) => l.contains(',sent,')),
        isEmpty,
      );
      expect(second.sends(), isEmpty, reason: 'never resends old references');
    },
  );

  test('a second phone\'s messages match only its own install ID', () async {
    final radio = TestRadio(seed: seedSecondPhone)
      ..addChannel(hash: appChannelHash(), name: 'Reading Half');
    final first = _Rig(seed: seedSecondPhone, model: radio);
    await first.up();
    first.session.send('From phone A');
    await first.settle();

    final second = _Rig(
      seed: seedSecondPhone + 1,
      installId: otherInstallId,
      model: radio,
    );
    await second.up();
    second.session.send('From phone B');
    await second.settle();

    final fromA = messagesOf(second.engine!, 'From phone A');
    final fromB = messagesOf(second.engine!, 'From phone B');
    expect(fromA, hasLength(1));
    expect(fromB, hasLength(1));
    expect(second.engine!.isOwn(fromA.single), isFalse);
    expect(second.engine!.isOwn(fromB.single), isTrue);

    await first.reconnect();
    final a2 = messagesOf(first.engine!, 'From phone A').single;
    final b2 = messagesOf(first.engine!, 'From phone B').single;
    expect(first.engine!.isOwn(a2), isTrue);
    expect(first.engine!.isOwn(b2), isFalse);
  });

  test(
    'moving to another radio before OK shows not confirmed and sends again only on ask',
    () async {
      final r = _Rig(seed: seedSwitch, radioName: 'X');
      await r.up();
      expect(r.engine, isNotNull);
      r.radio.sent.clear();
      r.radio.dropNextMeshkeep = true;
      r.session.send('Before the move');
      await _waitForSend(r);
      final oldRef = refOfSend(r.sends().single);

      // Move to radio Y, which also holds the channel, before OK.
      r.radio.disconnect();
      await flush();
      r.radio.key = testRadioKey2Hex;
      r.radio.name = 'Y';
      r.radio.radio = TestRadio(seed: seedSwitch + 1)
        ..addChannel(hash: appChannelHash(), name: 'Reading Half');
      r.radio.sent.clear();
      r.radio.connect();
      await flush();
      r.radio.handshake();
      await r.settle();

      expect(r.radioSession.radioKey, testRadioKey2Hex);
      final item = messagesOf(r.engine!, 'Before the move').single;
      expect(r.engine!.stateTextFor(item), 'Not confirmed by radio X');
      expect(r.session.stateTextFor(item), 'Not confirmed by radio X');
      expect(r.engine!.canSendAgain(item), isTrue);
      expect(
        r.engine!.sendAgainWarning(item),
        'Radio X may also send this message if it comes back. '
        'Send it again on this radio?',
      );
      expect(r.sends(), isEmpty, reason: 'no automatic resend to radio Y');

      expect(r.engine!.sendAgain(item), isTrue);
      await r.settle();
      final sends = r.sends();
      expect(sends, hasLength(1), reason: 'manual send-again sends on Y');
      final newRef = refOfSend(sends.single);
      expect(newRef.sublist(0, 8), testInstallId);
      expect(newRef, isNot(oldRef));
      expect(counterOf(newRef), 2);
      final shown = messagesOf(r.engine!, 'Before the move');
      expect(shown, hasLength(1));
      expect(shown.single.state!.kind, OutboxStateKind.queued);
    },
  );

  test('messages held on an absent radio show Held on radio X', () async {
    final r = _Rig(seed: seedHeldAway, radioName: 'X');
    await r.up();
    r.session.send('Held on X');
    r.session.send('Stored on X');
    await r.settle();
    final storedId = messagesOf(r.engine!, 'Stored on X').single.id!;
    r.radio.radio.appendEvent(event: evState(appChannelHash(), storedId, 5, 1));
    r.radio.handshake();
    await r.settle();
    final held = messagesOf(r.engine!, 'Held on X').single;
    expect(r.engine!.stateTextFor(held), isNull);

    // Move to Y, which holds the channel.
    r.radio.disconnect();
    await flush();
    r.radio.key = testRadioKey2Hex;
    r.radio.name = 'Y';
    r.radio.radio = TestRadio(seed: seedHeldAway + 1)
      ..addChannel(hash: appChannelHash(), name: 'Reading Half');
    r.radio.sent.clear();
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();

    final absent = messagesOf(r.engine!, 'Held on X').single;
    expect(r.engine!.stateTextFor(absent), 'Held on radio X');
    expect(r.session.stateTextFor(absent), 'Held on radio X');
    expect(r.engine!.canSendAgain(absent), isTrue);
    final storedAbsent = messagesOf(r.engine!, 'Stored on X').single;
    expect(r.session.stateTextFor(storedAbsent), 'Stored (1)');
    expect(r.engine!.canSendAgain(storedAbsent), isFalse);
    expect(r.sends(), isEmpty);

    r.radio.sent.clear();
    r.engine!.sendAgain(absent);
    await r.settle();
    expect(r.sends(), hasLength(1));
    expect(textOfSend(r.sends().single), 'Held on X');
  });

  test(
    'own send marking survives an app restart from stored history',
    () async {
      final store = MemoryRadioCursorStore();
      final first = _Rig(seed: seedInstall + 1, cursorStore: store);
      await first.up();
      first.session.send('Mine across restart');
      await first.settle();
      final id = messagesOf(first.engine!, 'Mine across restart').single.id;
      first.radio.disconnect();
      await flush();

      final second = _Rig(
        seed: seedInstall + 2,
        cursorStore: store,
        model: first.radio.radio,
      );
      await second.up();
      final item = messagesOf(second.engine!, 'Mine across restart').single;
      expect(item.id, id);
      expect(second.engine!.isOwn(item), isTrue);
      expect(second.session.isOwn(item), isTrue);
    },
  );

  test(
    'sending is refused outside the validity window by the phone clock',
    () async {
      final r = _Rig(seed: seedInstall + 3);
      await r.up();
      final invite = parseInvite(text: cases.inviteText);
      r.clock.wall = invite.validUntil + 1;
      r.radio.sent.clear();

      expect(r.session.send('Too late'), MkText.outsideWindow);
      expect(r.engine!.send('Too late'), isNull);
      await r.settle();
      expect(r.sends(), isEmpty);

      r.clock.wall = invite.validFrom - 1;
      expect(r.session.send('Too early'), MkText.outsideWindow);
      await r.settle();
      expect(r.sends(), isEmpty);

      r.clock.wall = invite.validFrom;
      expect(r.session.send('Just right'), isNull);
      await r.settle();
      expect(r.sends(), hasLength(1));
    },
  );

  test('Try again sends TryAgain and the state follows the radio', () async {
    final r = _Rig(seed: seedRetry);
    await r.up();
    r.session.send('Retry me');
    await r.settle();
    final id = messagesOf(r.engine!, 'Retry me').single.id!;

    r.radio.radio.appendEvent(event: evState(appChannelHash(), id, 4));
    r.radio.sent.clear();
    r.radio.handshake();
    await r.settle();
    expect(
      messagesOf(r.engine!, 'Retry me').single.state!.kind,
      OutboxStateKind.held,
    );

    r.radio.sent.clear();
    r.session.retry(id);
    await r.settle();
    final tries = r.tryAgains();
    expect(tries, hasLength(1));
    expect(tries.single[2], appChannelHash());
    expect(tries.single.sublist(3), idBytes(id));
    expect(
      messagesOf(r.engine!, 'Retry me').single.state!.kind,
      OutboxStateKind.waiting,
    );
  });

  test('discard sends Discard and the state becomes discarded', () async {
    final r = _Rig(seed: seedDiscard);
    await r.up();
    r.session.send('Discard me');
    await r.settle();
    final id = messagesOf(r.engine!, 'Discard me').single.id!;

    r.radio.sent.clear();
    r.session.discard(id);
    await r.settle();
    final discards = r.discards();
    expect(discards, hasLength(1));
    expect(discards.single[2], appChannelHash());
    expect(discards.single.sublist(3), idBytes(id));
    expect(
      messagesOf(r.engine!, 'Discard me').single.state!.kind,
      OutboxStateKind.discarded,
    );
  });

  test(
    'an unconfirmed send survives an app restart and resends once',
    () async {
      final store = MemoryRadioCursorStore();
      final radio = TestRadio(seed: seedRestartPending)
        ..addChannel(hash: appChannelHash(), name: 'Reading Half');
      final first = _Rig(
        seed: seedRestartPending,
        cursorStore: store,
        model: radio,
        radioName: 'X',
      );
      await first.up();
      first.radio.sent.clear();
      first.radio.dropNextMeshkeep = true;
      first.session.send('Restart pending');
      await _waitForSend(first);
      final ref = refOfSend(first.sends().single);
      final saved = await store.loadPendingSends(channel: appChannelHash());
      expect(saved, hasLength(1));
      expect(saved.single.text, 'Restart pending');
      expect(saved.single.radioName, 'X');
      first.radio.disconnect();
      await flush();
      await first.radioSession.settled();

      final second = _Rig(
        seed: seedRestartPending + 1,
        cursorStore: store,
        model: radio,
        radioName: 'X',
      );
      await second.up();
      await second.settle();
      expect(second.sends(), hasLength(1));
      expect(refOfSend(second.sends().single), ref);
      expect(messagesOf(second.engine!, 'Restart pending'), hasLength(1));
      expect(await store.loadPendingSends(channel: appChannelHash()), isEmpty);
    },
  );

  test('a restart after the radio took the Send does not resend it', () async {
    final store = MemoryRadioCursorStore();
    final radio = TestRadio(seed: seedRestartQueued)
      ..addChannel(hash: appChannelHash(), name: 'Reading Half');
    final first = _Rig(
      seed: seedRestartQueued,
      cursorStore: store,
      model: radio,
      radioName: 'X',
    );
    await first.up();
    first.radio.sent.clear();
    first.radio.holdCommandFrames = true;
    first.session.send('Taken before restart');
    await _waitForSend(first);
    expect(
      await store.loadPendingSends(channel: appChannelHash()),
      hasLength(1),
    );
    first.radio.disconnect();
    await flush();
    first.radio.heldFrames.clear();
    await first.radioSession.settled();

    final second = _Rig(
      seed: seedRestartQueued + 1,
      cursorStore: store,
      model: radio,
      radioName: 'X',
    );
    await second.up();
    await second.settle();
    expect(second.sends(), isEmpty, reason: 'Queued arrived on catch-up');
    expect(messagesOf(second.engine!, 'Taken before restart'), hasLength(1));
    expect(await store.loadPendingSends(channel: appChannelHash()), isEmpty);
  });

  test(
    'an unconfirmed send stays visible and can be sent again on a stock radio',
    () async {
      final r = _Rig(seed: seedSwitchStock, radioName: 'X');
      await r.up();
      r.radio.sent.clear();
      r.radio.dropNextMeshkeep = true;
      r.session.send('To the stock radio');
      await _waitForSend(r);

      r.radio.disconnect();
      await flush();
      r.radio.dropNextMeshkeep = false;
      r.radio.stockMode = true;
      r.radio.key = testRadioKey2Hex;
      r.radio.name = 'Stock';
      r.radio.sent.clear();
      r.radio.connect();
      await flush();
      r.radio.handshake();
      await r.settle();

      expect(r.stockRunners, hasLength(1));
      final item = r.session.items
          .where((i) => i.text == 'To the stock radio')
          .single;
      expect(r.session.stateTextFor(item), 'Not confirmed by radio X');
      expect(r.session.isOwn(item), isTrue);
      expect(r.session.isPendingSend(item), isTrue);
      expect(r.session.canSendAgain(item), isTrue);
      expect(
        r.session.sendAgainWarning(item),
        'Radio X may also send this message if it comes back. '
        'Send it again on this radio?',
      );
      expect(r.sends(), isEmpty);

      r.session.sendAgain(item);
      await r.settle();
      expect(r.stockRunners.single.sentTexts, ['To the stock radio']);
      expect(
        await r.store.loadPendingSends(channel: appChannelHash()),
        isEmpty,
      );
    },
  );

  test(
    'an unconfirmed send stays visible on a Meshkeep radio without the channel',
    () async {
      final r = _Rig(seed: seedSwitchLack, radioName: 'X');
      await r.up();
      r.radio.sent.clear();
      r.radio.dropNextMeshkeep = true;
      r.session.send('No channel here');
      await _waitForSend(r);

      r.radio.disconnect();
      await flush();
      r.radio.key = testRadioKey2Hex;
      r.radio.name = 'NoChannel';
      r.radio.radio = TestRadio(seed: seedSwitchLack + 1);
      r.radio.sent.clear();
      r.radio.connect();
      await flush();
      r.radio.handshake();
      await r.settle();

      expect(r.radioSession.state.kind, RadioKind.meshkeep);
      expect(r.radioSession.state.channelsKnown, isTrue);
      expect(r.radioSession.state.holds(appChannelHash()), isFalse);
      expect(r.session.running, isTrue);
      final item = r.session.items
          .where((i) => i.text == 'No channel here')
          .single;
      expect(r.session.stateTextFor(item), 'Not confirmed by radio X');
      expect(r.session.canSendAgain(item), isTrue);
      expect(r.sends(), isEmpty);
    },
  );

  test('messages held on radio X stay visible on a stock radio', () async {
    final r = _Rig(seed: seedHeldStock, radioName: 'X');
    await r.up();
    r.session.send('Held to the stock radio');
    await r.settle();

    r.radio.disconnect();
    await flush();
    r.radio.stockMode = true;
    r.radio.key = testRadioKey2Hex;
    r.radio.name = 'Stock';
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();

    final item = r.session.items
        .where((i) => i.text == 'Held to the stock radio')
        .single;
    expect(r.session.stateTextFor(item), 'Held on radio X');
    expect(r.session.isOwn(item), isTrue);
    expect(r.session.canSendAgain(item), isTrue);
    r.session.sendAgain(item);
    await r.settle();
    expect(r.stockRunners.single.sentTexts, ['Held to the stock radio']);
  });

  test('held lines survive an app restart on a stock radio', () async {
    final store = MemoryRadioCursorStore();
    final first = _Rig(
      seed: seedHeldRestart,
      cursorStore: store,
      radioName: 'X',
    );
    await first.up();
    first.session.send('Held across restart on stock');
    await first.settle();

    first.radio.disconnect();
    await flush();
    first.radio.stockMode = true;
    first.radio.key = testRadioKey2Hex;
    first.radio.name = 'Stock';
    first.radio.connect();
    await flush();
    first.radio.handshake();
    await first.settle();
    final before = first.session.items
        .where((i) => i.text == 'Held across restart on stock')
        .single;
    expect(first.session.stateTextFor(before), 'Held on radio X');
    expect(first.session.isOwn(before), isTrue);
    first.radio.disconnect();
    await flush();
    await first.session.settled();

    final second = _Rig(seed: seedHeldRestart + 1, cursorStore: store);
    second.radio.stockMode = true;
    await second.up();
    expect(second.stockRunners, hasLength(1));
    final after = second.session.items
        .where((i) => i.text == 'Held across restart on stock')
        .single;
    expect(second.session.stateTextFor(after), 'Held on radio X');
    expect(second.session.isOwn(after), isTrue);
    expect(second.session.canSendAgain(after), isTrue);
  });

  test('reading radio X again clears its held entry after Stored', () async {
    final store = MemoryRadioCursorStore();
    final xModel = TestRadio(seed: seedStaleHeld)
      ..addChannel(hash: appChannelHash(), name: 'Reading Half');
    final first = _Rig(
      seed: seedStaleHeld,
      cursorStore: store,
      model: xModel,
      radioName: 'X',
    );
    await first.up();
    first.session.send('Stores on return');
    await first.settle();

    // Move to stock radio: X's message is saved as held.
    first.radio.disconnect();
    await flush();
    first.radio.stockMode = true;
    first.radio.key = testRadioKey2Hex;
    first.radio.name = 'Stock';
    first.radio.connect();
    await flush();
    first.radio.handshake();
    await first.settle();
    expect(
      (await store.loadAbsentRadioMessages(
        channel: appChannelHash(),
      )).where((m) => m.text == 'Stores on return'),
      hasLength(1),
    );

    // Go back to X; X reports the message Stored.
    final id = messagesOf(first.engine!, 'Stores on return').single.id;
    first.radio.disconnect();
    await flush();
    first.radio.stockMode = false;
    first.radio.key = testRadioKeyHex;
    first.radio.name = 'X';
    first.radio.radio = xModel;
    first.radio.sent.clear();
    first.radio.connect();
    await flush();
    first.radio.handshake();
    await first.settle();
    xModel.appendEvent(event: evState(appChannelHash(), id!, 5, 1));
    first.radio.handshake();
    await first.settle();
    expect(
      (await store.loadAbsentRadioMessages(
        channel: appChannelHash(),
      )).where((m) => m.text == 'Stores on return'),
      isEmpty,
    );
    first.radio.disconnect();
    await flush();
    await first.session.settled();

    // Restart the app on a stock radio: no held line and no Send again.
    final second = _Rig(seed: seedStaleHeld + 1, cursorStore: store);
    second.radio.stockMode = true;
    await second.up();
    final items = second.session.items
        .where((i) => i.text == 'Stores on return')
        .toList();
    for (final i in items) {
      expect(second.session.stateTextFor(i), isNot('Held on radio X'));
      expect(second.session.canSendAgain(i), isFalse);
    }
    expect(items.where((i) => second.session.canSendAgain(i)), isEmpty);
  });

  test('radio error replies show their reason and do not resend', () async {
    final r = _Rig(seed: seedErrors, radioName: 'X');
    await r.up();
    r.radio.sent.clear();
    r.radio.refuseCommandStatus = statusErrInput;
    expect(r.session.send('Rejected'), isNull);
    await r.settle();
    expect(r.session.notice, 'Radio error: MK_ERR_INPUT');
    final rejected = r.session.items.where((i) => i.text == 'Rejected').single;
    expect(r.session.stateTextFor(rejected), 'Radio refused: MK_ERR_INPUT');
    final saved = await r.store.loadPendingSends(channel: appChannelHash());
    expect(saved, hasLength(1));
    expect(saved.single.error, 'MK_ERR_INPUT');

    r.radio.refuseCommandStatus = null;
    await r.reconnect();
    expect(r.sends(), isEmpty, reason: 'a refused send is not resent');
    final still = r.session.items.where((i) => i.text == 'Rejected').single;
    expect(r.session.stateTextFor(still), 'Radio refused: MK_ERR_INPUT');
  });

  test(
    'rejected Try again and discard show the reason and keep state',
    () async {
      final r = _Rig(seed: seedErrors + 1);
      await r.up();
      r.session.send('Known message');
      await r.settle();
      final id = messagesOf(r.engine!, 'Known message').single.id!;
      r.radio.radio.appendEvent(event: evState(appChannelHash(), id, 4));
      r.radio.handshake();
      await r.settle();
      expect(
        messagesOf(r.engine!, 'Known message').single.state!.kind,
        OutboxStateKind.held,
      );

      r.radio.refuseCommandStatus = statusErrInput;
      r.session.retry(id);
      await r.settle();
      expect(r.session.notice, 'Radio error: MK_ERR_INPUT');
      expect(
        messagesOf(r.engine!, 'Known message').single.state!.kind,
        OutboxStateKind.held,
      );

      r.session.discard(id);
      await r.settle();
      expect(r.session.notice, 'Radio error: MK_ERR_INPUT');
      expect(
        messagesOf(r.engine!, 'Known message').single.state!.kind,
        OutboxStateKind.held,
      );

      r.radio.refuseCommandStatus = null;
      r.session.discard(id);
      await r.settle();
      expect(
        messagesOf(r.engine!, 'Known message').single.state!.kind,
        OutboxStateKind.discarded,
      );
    },
  );

  test('an unconfirmed send is not discarded locally', () async {
    final r = _Rig(seed: seedPendingDiscard, radioName: 'X');
    await r.up();
    r.radio.sent.clear();
    r.radio.dropNextMeshkeep = true;
    r.session.send('Keep pending');
    await _waitForSend(r);
    r.radio.disconnect();
    await flush();
    await r.settle();

    final item = messagesOf(r.engine!, 'Keep pending').single;
    expect(r.session.isPendingSend(item), isTrue);
    r.engine!.discard(item.id!);
    await r.settle();
    expect(messagesOf(r.engine!, 'Keep pending'), hasLength(1));
    expect(
      await r.store.loadPendingSends(channel: appChannelHash()),
      hasLength(1),
    );
  });

  test('stock-radio sends are not blocked by the event window', () async {
    final r = _Rig(seed: seedStockWindow);
    r.radio.stockMode = true;
    await r.up();
    expect(r.stockRunners, hasLength(1));
    final invite = parseInvite(text: cases.inviteText);
    r.clock.wall = invite.validUntil + 1;
    r.radio.sent.clear();

    expect(r.session.send('Stock outside window'), isNull);
    expect(r.stockRunners.single.sentTexts, ['Stock outside window']);
  });

  test('the radio duplicate reference check queues one message', () async {
    final r = _Rig(seed: seedDuplicate, radioName: 'X');
    await r.up();
    r.session.send('Duplicate');
    await r.settle();
    final ref = refOfSend(r.sends().single);

    // A reconnect leaves the radio's durable message and reference in place.
    r.radio.disconnect();
    await flush();
    r.radio.sent.clear();
    r.radio.connect();
    await flush();
    r.radio.handshake();
    await r.settle();
    expect(messagesOf(r.engine!, 'Duplicate'), hasLength(1));

    Future<void> rawSend() async {
      final cmd = encodeCommand(
        cmd: RadioCommand(
          kind: RadioCommandKind.send,
          channel: appChannelHash(),
          reference: Uint8List.fromList(ref),
          text: 'Duplicate',
        ),
        peerVersion: 0x82,
      );
      final frame = Uint8List.fromList([cmdMeshkeep, 0x05, 0x66, 0, 1, ...cmd]);
      r.radio.radio.rx(transport: 1, frame: frame);
    }

    await rawSend();
    await rawSend();
    r.radio.handshake();
    await r.settle();
    expect(messagesOf(r.engine!, 'Duplicate'), hasLength(1));
  });
}
