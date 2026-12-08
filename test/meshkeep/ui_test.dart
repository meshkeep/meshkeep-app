// Meshkeep: the channel screens and session (meshkeep-spec#99), over a fake
// companion, a fake clock and either the real engine or a fake runner.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/rng.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/channel_runner.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/engine/record_store.dart';
import 'package:meshcore_open/meshkeep/export/export_log.dart';
import 'package:meshcore_open/meshkeep/ui/channel_screen.dart';
import 'package:meshcore_open/meshkeep/ui/core_version.dart';
import 'package:meshcore_open/meshkeep/ui/hidden_channels.dart';
import 'package:meshcore_open/meshkeep/ui/host.dart';
import 'package:meshcore_open/meshkeep/ui/join_screen.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';
import 'package:meshcore_open/meshkeep/ui/session_store.dart';
import 'package:meshcore_open/meshkeep/ui/strings.dart';
import 'package:meshcore_open/models/channel.dart';

import 'bridge_cases.dart' as cases;
import 'engine_test.dart' as e;

// Fixed before the tests were written.
const seedUi = 0x5eed0099;

final Uint8List testOwnKey = Uint8List.fromList([
  ...e.ownPrefix,
  ...List.filled(28, 7),
]);

/// A companion that records the real `CMD_SET_CHANNEL` frames.
class FakeLink extends e.FakeCompanion {
  @override
  Future<void> setSlot(int index, String name, Uint8List secret) async {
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
  String? invite;
  final List<String> log = [];
  final e.MemoryStore records = e.MemoryStore();
  bool cleared = false;

  @override
  Future<String?> loadInvite() async => invite;

  @override
  Future<void> saveInvite(String text) async => invite = text;

  @override
  Future<void> clear() async {
    invite = null;
    log.clear();
    cleared = true;
  }

  @override
  Future<List<String>> loadLog() async => List.of(log);

  @override
  Future<void> appendLog(String line) async => log.add(line);

  @override
  Future<MeshkeepRecordStore> openRecords(String name) async => records;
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
  ChannelEngineState get state => ChannelEngineState.running;

  @override
  int? get slot => 1;

  @override
  RxInfo? get lastRx => null;

  @override
  Future<void> start() async {}

  @override
  List<ViewItem> viewItems() => List.of(items);

  MessageId id(int n) => MessageId(
    senderPrefix: e.ownPrefix,
    senderEpoch: e.epoch,
    sequence: n,
    digest: Uint8List(8),
  );

  @override
  MessageId? send(String text) {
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
        senderTs: e.wall0,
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

  @override
  void fetchOlder(Uint8List depot) {
    fetched.add(depot);
    onFetch?.call();
  }

  @override
  void inviteChanged(InviteTerms terms) {}

  @override
  Future<void> settled() async {}

  @override
  Future<void> dispose() async {}
}

class Rig {
  Rig({bool real = false, int occupied = 1}) {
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
  final e.FakeClock clock = e.FakeClock();
  late final FakeHost host;
  final MemSessionStore store = MemSessionStore();
  final FakeRunner runner = FakeRunner();
  late final MeshkeepSession session;

  Future<void> up() async {
    link.connect();
    await session.init();
  }
}

String textOf(Invite i) => buildInvite(invite: i);

Invite unscopedInvite() {
  final i = parseInvite(text: cases.inviteText);
  return Invite(
    version: i.version,
    secret: i.secret,
    validFrom: i.validFrom,
    validUntil: i.validUntil,
    depots: i.depots,
    region: '',
    eventName: i.eventName,
  );
}

Widget app(Widget Function(BuildContext) open) => MaterialApp(
  home: Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () => Navigator.of(
            context,
          ).push<void>(MaterialPageRoute(builder: open)),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

void main() {
  setUpAll(() async => MeshkeepCore.init());
  setUp(MeshkeepHidden.clear);

  group('join', () {
    testWidgets('from a pasted invite shows the event, then joins', (
      tester,
    ) async {
      final r = Rig();
      await r.up();
      await tester.pumpWidget(
        app((_) => MeshkeepJoinScreen(session: r.session)),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Reading Half'), findsNothing);
      await tester.enterText(find.byType(TextField), cases.inviteText);
      await tester.pump();
      expect(find.text('Reading Half'), findsOneWidget);
      expect(
        find.text('Valid 2026-01-01 00:00 to 2026-01-08 00:00 UTC'),
        findsOneWidget,
      );

      await tester.tap(find.text(MkText.join));
      await tester.pumpAndSettle();
      expect(r.session.joined, isTrue);
      expect(r.store.invite, cases.inviteText);
      expect(find.byType(MeshkeepJoinScreen), findsNothing);
    });

    testWidgets('with every slot taken is refused with one line', (
      tester,
    ) async {
      final r = Rig(occupied: 8);
      await r.up();
      await tester.pumpWidget(
        app((_) => MeshkeepJoinScreen(session: r.session)),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), cases.inviteText);
      await tester.pump();
      await tester.tap(find.text(MkText.join));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'No free channel slot on the radio. Remove a channel, then join again.',
        ),
        findsOneWidget,
      );
      expect(r.session.joined, isFalse);
      expect(r.store.invite, isNull);
      expect(r.link.sent, isEmpty);
    });

    testWidgets('text that is not an invite cannot be joined', (tester) async {
      final r = Rig();
      await r.up();
      await tester.pumpWidget(
        MaterialApp(home: MeshkeepJoinScreen(session: r.session)),
      );
      await tester.enterText(find.byType(TextField), 'MESHKEEP:AAAA');
      await tester.pump();
      expect(find.text(MkText.notAnInvite), findsOneWidget);
      await tester.tap(find.text(MkText.join));
      await tester.pump();
      expect(r.session.joined, isFalse);
    });
  });

  group('channel screen', () {
    Future<Rig> joined() async {
      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      return r;
    }

    Widget screen(Rig r) => MaterialApp(
      home: MeshkeepChannelScreen(session: r.session, share: (_) async {}),
    );

    testWidgets('a send shows Queued, then Sent, then Stored (1)', (
      tester,
    ) async {
      final r = await joined();
      await tester.pumpWidget(screen(r));
      expect(find.text('Reading Half'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Water at 12');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(r.runner.sentTexts, ['Water at 12']);
      expect(find.text('Water at 12'), findsOneWidget);
      expect(find.text('Queued'), findsOneWidget);

      r.runner.setState(0, OutboxStateKind.sent);
      await tester.pump();
      expect(find.text('Sent'), findsOneWidget);

      r.runner.setState(0, OutboxStateKind.stored, stored: 1);
      await tester.pump();
      expect(find.text('Stored (1)'), findsOneWidget);
      expect(find.text('Queued'), findsNothing);
    });

    testWidgets('No depot in reach offers Try again', (tester) async {
      final r = await joined();
      await tester.pumpWidget(screen(r));
      r.session.send('x');
      r.runner.setState(0, OutboxStateKind.held);
      await tester.pump();
      expect(find.text('No depot in reach'), findsOneWidget);
      expect(find.text(MkText.tryAgain), findsOneWidget);
    });

    testWidgets('a gap marker is replaced on catch-up', (tester) async {
      final r = await joined();
      final stream = StreamKey(senderPrefix: Uint8List(4), senderEpoch: 5);
      ViewItem msg(int n, String t) => ViewItem(
        kind: ViewItemKind.message,
        id: MessageId(
          senderPrefix: Uint8List(4),
          senderEpoch: 5,
          sequence: n,
          digest: Uint8List(8),
        ),
        text: t,
      );
      r.runner.items.addAll([
        msg(0, 'first'),
        ViewItem(
          kind: ViewItemKind.gap,
          stream: stream,
          gapFrom: 1,
          gapTo: 1,
          expired: false,
        ),
        msg(2, 'third'),
      ]);
      r.runner.emit(
        MemberEvent(kind: MemberEventKind.gap, stream: stream, sequence: 1),
      );
      await tester.pumpWidget(screen(r));
      await tester.pump();
      expect(find.text(MkText.missing), findsOneWidget);

      r.runner.onFetch = () {
        r.runner.items
          ..clear()
          ..addAll([msg(0, 'first'), msg(1, 'second'), msg(2, 'third')]);
        r.runner.emit(
          const MemberEvent(kind: MemberEventKind.checkedAt, unix: e.wall0),
        );
      };
      await tester.tap(find.byType(PopupMenuButton<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text(MkText.catchUp));
      await tester.pumpAndSettle();

      expect(r.runner.fetched, hasLength(2));
      expect(find.text(MkText.missing), findsNothing);
      expect(find.text('second'), findsOneWidget);
      expect(
        find.text(MkText.checkedAt(formatLocalHhmm(e.wall0))),
        findsOneWidget,
      );
      expect(r.session.logLines.where((l) => l.contains(',gap,')), hasLength(1));
      expect(
        r.session.logLines.where((l) => l.contains(',gap_filled,')),
        hasLength(1),
      );
    });

    testWidgets('text over 101 bytes is refused', (tester) async {
      final r = await joined();
      await tester.pumpWidget(screen(r));
      await tester.enterText(find.byType(TextField), 'a' * 102);
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(find.text(MkText.tooLong), findsOneWidget);
      expect(r.runner.sentTexts, isEmpty);

      await tester.enterText(find.byType(TextField), 'a' * 101);
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(r.runner.sentTexts, ['a' * 101]);
      expect(find.text(MkText.tooLong), findsNothing);
    });
  });

  group('export', () {
    test('has the columns and no message text', () async {
      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      r.session.send('Casualty at checkpoint 4');
      r.runner.setState(0, OutboxStateKind.sent);
      r.runner.setState(0, OutboxStateKind.stored, stored: 2);
      r.runner.emit(
        MemberEvent(
          kind: MemberEventKind.message,
          message: MessageId(
            senderPrefix: Uint8List.fromList([0x11, 0x22, 0x33, 0x44]),
            senderEpoch: 0x0102,
            sequence: 3,
            digest: Uint8List(8),
          ),
          senderTs: e.wall0 - 600,
          text: 'Medic needed at the bridge',
        ),
      );
      r.link.disconnect();
      r.link.connect();

      final f = r.session.exportFile();
      expect(f.name, 'meshkeep-log-Radio1-2026-01-01.csv');
      final lines = f.content.trimRight().split('\n');
      expect(lines[0], '# $meshkeepCoreVersion');
      expect(lines[1], exportColumns.join(','));
      expect(exportColumns, [
        'wall_time_utc',
        'mono_ms',
        'message_id',
        'event',
        'state',
        'depot_count',
        'how_received',
        'snr_db',
        'rssi_dbm',
      ]);
      final rows = lines.skip(2).map((l) => l.split(',')).toList();
      expect(rows.every((c) => c.length == exportColumns.length), isTrue);
      expect(rows.map((c) => c[3]), [
        'companion_connected',
        'sent',
        'state',
        'state',
        'received',
        'companion_disconnected',
        'companion_connected',
      ]);
      expect(rows[0][0], '2026-01-01T20:40:01Z');
      expect(rows[1][2], 'a1b2c3d4-257-0');
      expect(rows[3][4], 'stored');
      expect(rows[3][5], '2');
      expect(rows[4][6], 'catch-up');
      expect(f.content, isNot(contains('Casualty')));
      expect(f.content, isNot(contains('Medic')));
      expect(f.content, isNot(contains(hexOf(cases.secret))));
      expect(r.store.log, hasLength(rows.length));
    });

    test('the core version matches the pinned commit', () {
      final cargo = _readCargo();
      expect(cargo, contains('rev = "$meshkeepCoreRev"'));
      expect(meshkeepCoreVersion, 'meshkeep-core ${meshkeepCoreRev.substring(0, 7)}');
    });
  });

  group('companion slot, real engine', () {
    Future<Rig> real({int occupied = 1}) async {
      final r = Rig(real: true, occupied: occupied);
      await r.up();
      return r;
    }

    test('join writes the channel to the first free slot', () async {
      final r = await real();
      expect(await r.session.join(cases.inviteText), isTrue);
      await r.session.settled();
      expect(r.link.setChannelFrames, [
        buildSetChannelFrame(1, 'MK Reading Half', cases.secret),
      ]);
      expect(r.link.setChannelFrames.single[1], 1);
    });

    test('with every slot taken, no frame is sent', () async {
      final r = await real(occupied: 8);
      expect(await r.session.join(cases.inviteText), isFalse);
      await r.session.settled();
      expect(r.session.notice, noFreeSlotMessage);
      expect(
        noFreeSlotMessage,
        'No free channel slot on the radio. Remove a channel, then join again.',
      );
      expect(r.link.sent, isEmpty);
      expect(r.session.joined, isFalse);
    });

    test('a slot that did not answer is not used', () async {
      final r = Rig(real: true);
      r.link.unknown = {1, 2, 3, 4, 5, 6, 7};
      await r.up();
      expect(await r.session.join(cases.inviteText), isFalse);
      expect(r.link.sent, isEmpty);
    });

    test('the slot is hidden from ordinary channels; leave clears it', () async {
      final r = await real();
      await r.session.join(cases.inviteText);
      await r.session.settled();
      final slots = [
        for (final s in r.link.slots)
          Channel(index: s.index, name: s.name, psk: s.secret),
      ];
      expect(slots.map((c) => c.name), ['Public', 'MK Reading Half']);
      expect(meshkeepVisibleChannels(slots).map((c) => c.name), ['Public']);

      expect(await r.session.leave(), isTrue);
      expect(r.link.setChannelFrames.last, buildSetChannelFrame(1, '', Uint8List(16)));
      expect(r.link.slotMap[1]!.name, isEmpty);
      expect(r.link.slotMap[0]!.name, 'Public');
      expect(r.session.joined, isFalse);
      expect(r.store.cleared, isTrue);
      final after = [
        for (final s in r.link.slots)
          Channel(index: s.index, name: s.name, psk: s.secret),
      ];
      expect(meshkeepVisibleChannels(after), hasLength(after.length));
    });

    test('leave needs the radio and leaves a slot it does not own', () async {
      final r = await real();
      await r.session.join(cases.inviteText);
      await r.session.settled();
      r.link.disconnect();
      expect(await r.session.leave(), isFalse);
      expect(r.session.notice, MkText.connectToLeave);
      expect(r.session.joined, isTrue);
    });

    test('a long event name is cut to 31 bytes', () {
      expect(meshkeepSlotName('Reading Half'), 'MK Reading Half');
      final n = meshkeepSlotName('x' * 40);
      expect(n.length, 31);
      expect(n, startsWith('MK '));
      // Multi-byte characters are never split.
      final m = meshkeepSlotName('\u00e9' * 40);
      expect(m.codeUnits.length, 3 + 14);
    });
  });

  group('scope', () {
    Future<Uint8List> sentFlood(Uint8List? scope) async {
      final r = Rig(real: true);
      r.host.scopeKey = scope;
      await r.up();
      expect(await r.session.join(textOf(unscopedInvite())), isTrue);
      await r.session.settled();
      r.session.send('Checkpoint 4 clear');
      await r.session.settled();
      expect(r.link.floods, hasLength(1));
      return r.link.floods.single;
    }

    test('a default scope on the companion gives a transport code', () async {
      final key = floodScopeKeyForRegion('#reading-half-k3f9');
      final raw = await sentFlood(key);
      expect(raw[0] & 0x03, 0);
      final payload = Uint8List.sublistView(raw, 6);
      final code = floodTransportCode(
        scopeKey: key,
        payloadType: (raw[0] >> 2) & 0x0f,
        payload: payload,
      );
      expect(raw.sublist(1, 3), code);
    });

    test('with no scope the flood is unscoped', () async {
      final raw = await sentFlood(null);
      expect(raw[0] & 0x03, 1);
    });
  });
}

String _readCargo() => File('rust/Cargo.toml').readAsStringSync();
