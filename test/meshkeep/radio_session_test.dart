// Meshkeep: the companion radio session and the app's channel engine choice
// (meshkeep-spec#329), on a fake clock and a fake radio over the bridge's
// TestRadio.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/provision.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_radio.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_runner.dart';
import 'package:meshcore_open/meshkeep/engine/clock.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/radio/radio_session.dart';
import 'package:meshcore_open/meshkeep/radio/radio_state.dart';
import 'package:meshcore_open/meshkeep/ui/channel_screen.dart';
import 'package:meshcore_open/meshkeep/ui/host.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';

import 'bridge_cases.dart' as cases;
import 'support/fake_clock.dart';
import 'support/fake_radio.dart';
import 'support/flush.dart';
import 'support/ui_rig.dart'
    show FakeHost, FakeLink, FakeRunner, MemSessionStore;

// Fixed before the tests were written.
const int seedSession = 0x5eed032b;
const int seedNewer = 0x5eed032c;
const int seedLacks = 0x5eed032d;
const int seedFirstContact = 0x5eed032e;
const int seedRotation = 0x5eed032f;
const int seedUnknownList = 0x5eed0330;
const int seedReconnect = 0x5eed0331;
const int seedSwitch = 0x5eed0332;
const int seedDrain = 0x5eed0333;

const int opSetClock = 0x03;
const int opReportState = 0x05;

class _Rig {
  _Rig({required this.clock, required this.radio}) {
    radioSession = RadioSession(link: radio, clock: clock);
    session = MeshkeepSession(
      host: host,
      clock: clock,
      store: store,
      makeRunner: _makeRunner,
      radio: radioSession,
    );
  }

  final FakeClock clock;
  final FakeRadio radio;
  final FakeLink link = FakeLink();
  late final FakeHost host = FakeHost(link);
  final MemSessionStore store = MemSessionStore();
  late final RadioSession radioSession;
  late final MeshkeepSession session;
  int runnerCalls = 0;
  FakeRunner? runner;

  ChannelRunner _makeRunner({
    required MeshkeepHost host,
    required MeshkeepRecordStore records,
    required Invite invite,
    required InviteTerms terms,
    required Uint8List senderPrefix,
    required String slotName,
  }) {
    runnerCalls++;
    final r = FakeRunner();
    runner = r;
    return r;
  }

  Future<void> init() async {
    link.connect();
    await session.init();
  }

  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await flush();
    }
    await radioSession.settled();
    for (var i = 0; i < 8; i++) {
      await flush();
    }
  }

  Future<void> join() async {
    expect(await session.join(cases.inviteText), isTrue);
    await flush();
  }
}

int appChannelHash() => channelHash(secret: cases.secret);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => MeshkeepCore.init());

  test('Meshkeep radio is detected, clock set and session renewed on a '
      'mid-connection handshake', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedSession)..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(rig.radioSession.state.kind, RadioKind.meshkeep);
    expect(rig.radioSession.state.channelsKnown, isTrue);
    expect(rig.radioSession.state.needsAppUpdate, isFalse);
    expect(radio.unixNow(), clock.unixS);
    final first = List.of(radio.ops);
    expect(first.take(4), [opHello, opSetClock, 0x06, opReportState]);
    expect(radio.framesForOp(0x06), hasLength(1));
    final read = radio.framesForOp(0x06).single;
    // READ_EVENTS with journal 0 and cursor 0 on first contact.
    expect(read.sublist(3), [0, 0, 0, 0, 0, 0, 0, 0]);

    // A stock handshake command ends the radio's Meshkeep session.
    radio.sent.clear();
    radio.handshake();
    await rig.settle();

    expect(radio.ops, [opHello, 0x06]);
    expect(rig.radioSession.state.kind, RadioKind.meshkeep);
    expect(rig.radioSession.state.channelsKnown, isTrue);
    final renewed = radio.framesForOp(0x06).single;
    expect(renewed.sublist(3, 7), [
      radio.journalId() & 0xff,
      (radio.journalId() >> 8) & 0xff,
      (radio.journalId() >> 16) & 0xff,
      (radio.journalId() >> 24) & 0xff,
    ]);
    final cursor =
        renewed[7] |
        (renewed[8] << 8) |
        (renewed[9] << 16) |
        (renewed[10] << 24);
    expect(cursor, radio.nextSequence());
  });

  test('each radio frame re-checks deadlines on the system clock', () async {
    var platformMs = 1000;
    final clock = SystemEngineClock(source: () => platformMs);
    final radio = FakeRadio(seed: seedSession)..connect();
    final radioSession = RadioSession(link: radio, clock: clock);
    radioSession.start();
    var fired = 0;
    clock.at(platformMs + 60 * 1000, () => fired++);

    // A background wake for a radio frame passes the deadline with no resume.
    platformMs += 2 * 60 * 60 * 1000;
    expect(fired, 0);
    radio.injectFrame([respStockErr, 2]);
    expect(fired, 1);

    radioSession.dispose();
  });

  test('no HELLO goes out while a contact iteration runs', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedSession)..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.setContactsRunning(true);
    radio.handshake();

    clock.advance(5000);
    await flush();
    expect(radio.ops, isEmpty);
    expect(rig.radioSession.state.kind, RadioKind.unknown);

    radio.setContactsRunning(false);
    await rig.settle();
    expect(radio.ops.first, opHello);
    expect(rig.radioSession.state.kind, RadioKind.meshkeep);
  });

  test('no HELLO goes out while a stock command awaits its reply', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedSession)..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.setStockPending(true);
    radio.handshake();
    await flush();
    expect(radio.ops, isEmpty);

    radio.setStockPending(false);
    await rig.settle();
    expect(radio.ops.first, opHello);
  });

  test(
    'a stock radio takes the stock path and starts the app engine',
    () async {
      final clock = FakeClock(mono: 1000);
      final radio = FakeRadio(seed: seedSession)
        ..stockMode = true
        ..connect();
      final rig = _Rig(clock: clock, radio: radio);
      await rig.init();
      radio.handshake();
      await rig.settle();

      expect(rig.radioSession.state.kind, RadioKind.stock);
      expect(rig.radioSession.state.needsAppUpdate, isFalse);
      expect(radio.ops, [opHello]);

      await rig.join();
      await flush();
      expect(rig.runnerCalls, 1);
      expect(rig.runner!.startCalls, 1);
      expect(rig.session.running, isTrue);

      // Stock is for the rest of the connection: another handshake sends no
      // HELLO.
      radio.sent.clear();
      radio.handshake();
      await rig.settle();
      expect(radio.ops, isEmpty);
    },
  );

  test('F 60 forces the stock path through the session', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedSession)
      ..isBle = true
      ..mtu = 63
      ..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(rig.radioSession.state.kind, RadioKind.stock);
    expect(radio.sent, isEmpty);
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 1);
    expect(rig.session.running, isTrue);
  });

  test(
    'a stock radio engine stops when a Meshkeep radio holds the channel and the outbox is empty',
    () async {
      final clock = FakeClock(mono: 1000);
      final radio = FakeRadio(seed: seedSwitch)
        ..stockMode = true
        ..connect();
      final rig = _Rig(clock: clock, radio: radio);
      await rig.init();
      radio.handshake();
      await rig.settle();
      expect(rig.radioSession.state.kind, RadioKind.stock);
      await rig.join();
      await flush();
      expect(rig.runnerCalls, 1);
      expect(rig.session.running, isTrue);

      // The app now connects to a Meshkeep radio that holds the channel.
      radio.disconnect();
      await flush();
      radio.stockMode = false;
      radio.addChannel(appChannelHash(), 'Reading Half');
      radio.key = null;
      radio.sent.clear();
      radio.connect();
      await flush();
      radio.handshake();
      await rig.settle();
      for (var i = 0; i < 8; i++) {
        await flush();
      }

      expect(rig.radioSession.state.kind, RadioKind.meshkeep);
      expect(rig.radioSession.state.holds(appChannelHash()), isTrue);
      expect(rig.session.running, isFalse);
      expect(rig.runner!.disposals, 1);
    },
  );

  test(
    'a stock radio engine with an outbox only drains on a Meshkeep radio holding the channel',
    () async {
      final clock = FakeClock(mono: 1000);
      final radio = FakeRadio(seed: seedDrain)
        ..stockMode = true
        ..connect();
      final rig = _Rig(clock: clock, radio: radio);
      await rig.init();
      radio.handshake();
      await rig.settle();
      await rig.join();
      await flush();
      expect(rig.session.running, isTrue);
      rig.runner!.outboxMessages = 2;

      radio.disconnect();
      await flush();
      radio.stockMode = false;
      radio.addChannel(appChannelHash(), 'Reading Half');
      radio.key = null;
      radio.sent.clear();
      radio.connect();
      await flush();
      radio.handshake();
      await rig.settle();
      for (var i = 0; i < 8; i++) {
        await flush();
      }

      expect(rig.session.running, isTrue);
      expect(rig.runner!.disposals, 0);
      expect(rig.runner!.drainOnlyCalls, 1);
      expect(rig.session.send('new message'), isNotNull);
      expect(rig.runner!.sentTexts, isEmpty);
    },
  );

  test('a channel the radio holds starts no app engine', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedSession)..connect();
    radio.addChannel(appChannelHash(), 'Reading Half');
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(rig.radioSession.state.channelsKnown, isTrue);
    expect(rig.radioSession.state.holds(appChannelHash()), isTrue);
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 0);
    expect(rig.session.running, isFalse);
  });

  test('a channel the radio lacks starts the app engine', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedLacks)..connect();
    radio.addChannel(0x99, 'Other');
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(rig.radioSession.state.channelsKnown, isTrue);
    expect(rig.radioSession.state.holds(appChannelHash()), isFalse);
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 1);
    expect(rig.runner!.startCalls, 1);
    expect(rig.session.running, isTrue);
  });

  test('a held channel without both radio capabilities starts the app '
      'engine', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(
      seed: seedLacks,
      radio: TestRadio.withConfig(
        seed: seedLacks,
        capabilities: 1,
        eventVersion: 0x82,
        commandVersion: 0x82,
      ),
    )..connect();
    radio.addChannel(appChannelHash(), 'Reading Half');
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(rig.radioSession.state.advertisesOutboxAndSync, isFalse);
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 1);
    expect(rig.session.running, isTrue);
  });

  test('first contact with a journal that no longer holds the join sends '
      'ReportState and learns the channel', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedFirstContact)..connect();
    radio.addChannel(appChannelHash(), 'Reading Half');
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(radio.ops, contains(opReportState));
    expect(rig.radioSession.state.channelsKnown, isTrue);
    expect(rig.radioSession.state.channels[appChannelHash()], 'Reading Half');
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 0);
    expect(rig.session.running, isFalse);
  });

  test(
    'reconnect with the cursor accepted restores the list without ReportState',
    () async {
      final clock = FakeClock(mono: 1000);
      final radio = FakeRadio(seed: seedReconnect)..connect();
      radio.joinChannel(appChannelHash(), 'Reading Half');
      final rig = _Rig(clock: clock, radio: radio);
      await rig.init();
      radio.handshake();
      await rig.settle();
      expect(radio.ops, contains(opReportState));
      expect(rig.radioSession.state.holds(appChannelHash()), isTrue);

      radio.disconnect();
      await flush();
      radio.key = null;
      radio.sent.clear();
      radio.connect();
      await flush();
      radio.handshake();
      await rig.settle();

      expect(radio.ops, [opHello, opSetClock, 0x06]);
      final read = radio.framesForOp(0x06).single;
      final id = read[3] | (read[4] << 8) | (read[5] << 16) | (read[6] << 24);
      final cursor =
          read[7] | (read[8] << 8) | (read[9] << 16) | (read[10] << 24);
      expect(id, radio.journalId());
      expect(cursor, radio.nextSequence());
      expect(rig.radioSession.state.channelsKnown, isTrue);
      expect(rig.radioSession.state.holds(appChannelHash()), isTrue);
      await rig.join();
      await flush();
      expect(rig.runnerCalls, 0);
    },
  );

  test(
    'GAP after rotation sends ReportState and learns the channel again',
    () async {
      final clock = FakeClock(mono: 1000);
      final radio = FakeRadio(seed: seedRotation)..connect();
      radio.joinChannel(appChannelHash(), 'Reading Half');
      final rig = _Rig(clock: clock, radio: radio);
      await rig.init();
      radio.handshake();
      await rig.settle();
      expect(rig.radioSession.state.holds(appChannelHash()), isTrue);
      expect(rig.radioSession.state.channelsKnown, isTrue);

      // The journal rotates out the join: a new ID and no events.
      radio.disconnect();
      await flush();
      radio.resetJournal();
      radio.key = null;
      radio.sent.clear();
      radio.connect();
      await flush();
      radio.handshake();
      await rig.settle();

      expect(radio.ops.take(3), [opHello, opSetClock, 0x06]);
      expect(radio.ops, contains(opReportState));
      expect(rig.radioSession.state.channelsKnown, isTrue);
      expect(rig.radioSession.state.channels[appChannelHash()], 'Reading Half');
      await rig.join();
      await flush();
      expect(rig.runnerCalls, 0);
      expect(rig.session.running, isFalse);
    },
  );

  test('no engine starts before the channel list is known', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(seed: seedUnknownList)
      ..holdCommandFrames = true
      ..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    for (var i = 0; i < 32; i++) {
      await flush();
    }

    expect(rig.radioSession.state.kind, RadioKind.meshkeep);
    expect(rig.radioSession.state.channelsKnown, isFalse);
    expect(radio.ops, contains(opReportState));
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 0);
    expect(rig.session.running, isFalse);

    radio.releaseFrames();
    await rig.settle();
    expect(rig.radioSession.state.channelsKnown, isTrue);
    await flush();
    expect(rig.runnerCalls, 1);
    expect(rig.session.running, isTrue);
  });

  test('a newer event version shows the message and starts nothing', () async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(
      seed: seedNewer,
      radio: TestRadio.withConfig(
        seed: seedNewer,
        capabilities: 3,
        eventVersion: 0x83,
        commandVersion: 0x82,
      ),
    )..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await rig.init();
    radio.handshake();
    await rig.settle();

    expect(rig.radioSession.state.kind, RadioKind.meshkeep);
    expect(rig.radioSession.state.needsAppUpdate, isTrue);
    expect(radio.ops, [opHello]);
    expect(
      rig.session.radioStatusText,
      "Update the app to use this radio's Meshkeep features.",
    );
    await rig.join();
    await flush();
    expect(rig.runnerCalls, 0);
    expect(rig.session.running, isFalse);
  });

  testWidgets('the status row shows the update message', (tester) async {
    final clock = FakeClock(mono: 1000);
    final radio = FakeRadio(
      seed: seedNewer,
      radio: TestRadio.withConfig(
        seed: seedNewer,
        capabilities: 3,
        eventVersion: 0x83,
        commandVersion: 0x82,
      ),
    )..connect();
    final rig = _Rig(clock: clock, radio: radio);
    await tester.runAsync(() async {
      await rig.init();
      radio.handshake();
      await rig.settle();
      await rig.join();
    });
    expect(rig.radioSession.state.kind, RadioKind.meshkeep);
    expect(rig.radioSession.state.needsAppUpdate, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: MeshkeepChannelScreen(session: rig.session, share: (_) async {}),
      ),
    );
    await tester.pump();
    expect(
      find.text("Update the app to use this radio's Meshkeep features."),
      findsOneWidget,
    );
    expect(find.byKey(const Key('meshkeep-radio-status')), findsOneWidget);
    expect(rig.runnerCalls, 0);
  });

  test('engine choice follows the radio state', () {
    const stock = RadioState(kind: RadioKind.stock);
    const unknown = RadioState();
    final knownLacks = RadioState(
      kind: RadioKind.meshkeep,
      channelsKnown: true,
      channels: const {0x10: 'Other'},
      hello: ProvHelloReply(
        protocol: 1,
        abiVersion: 9,
        coreVersion: Uint16List.fromList([0, 0, 0]),
        capabilities: 3,
        commandVersion: 0x82,
        eventVersion: 0x82,
        maxTransfer: 1024,
        roles: 1,
        faults: 0,
        clock: 0,
        journalId: 1,
        firstSequence: 0,
        nextSequence: 0,
        depot: false,
      ),
    );
    final holds = RadioState(
      kind: RadioKind.meshkeep,
      channelsKnown: true,
      channels: const {0xa3: 'Reading Half'},
      hello: knownLacks.hello,
    );
    final blocked = RadioState(
      kind: RadioKind.meshkeep,
      needsAppUpdate: true,
      channelsKnown: true,
      channels: const {0xa3: 'Reading Half'},
      hello: knownLacks.hello,
    );
    expect(engineChoiceFor(null, 0xa3), EngineChoice.app);
    expect(engineChoiceFor(stock, 0xa3), EngineChoice.app);
    expect(engineChoiceFor(unknown, 0xa3), EngineChoice.wait);
    expect(engineChoiceFor(knownLacks, 0xa3), EngineChoice.app);
    expect(engineChoiceFor(holds, 0xa3), EngineChoice.radio);
    expect(engineChoiceFor(holds, 0x10), EngineChoice.app);
    expect(engineChoiceFor(blocked, 0xa3), EngineChoice.blocked);
  });
}
