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
import 'package:meshcore_open/meshkeep/bridge/api/keys.dart';
import 'package:meshcore_open/meshkeep/bridge/api/record.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/engine/channel_engine.dart';
import 'package:meshcore_open/meshkeep/engine/companion_link.dart';
import 'package:meshcore_open/meshkeep/export/export_log.dart';
import 'package:meshcore_open/meshkeep/ui/channel_screen.dart';
import 'package:meshcore_open/meshkeep/ui/core_version.dart';
import 'package:meshcore_open/meshkeep/ui/hidden_channels.dart';
import 'package:meshcore_open/meshkeep/ui/join_screen.dart';
import 'package:meshcore_open/meshkeep/ui/session.dart';
import 'package:meshcore_open/meshkeep/ui/strings.dart';
import 'package:meshcore_open/models/channel.dart';

import 'bridge_cases.dart' as cases;
import 'support/fake_clock.dart' show wall0;
import 'support/flush.dart';
import 'support/ui_rig.dart';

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
      expect(find.text(MkText.noDepotInInvite), findsNothing);

      r.runner.setState(0, OutboxStateKind.sent);
      await tester.pump();
      expect(find.text('Sent'), findsOneWidget);

      r.runner.setState(0, OutboxStateKind.stored, stored: 1);
      await tester.pump();
      expect(find.text('Stored (1)'), findsOneWidget);
      expect(find.text('Queued'), findsNothing);
    });

    testWidgets('an invite that pins no depot shows a hint by the state', (
      tester,
    ) async {
      final r = Rig();
      await r.up();
      final inv = parseInvite(text: cases.inviteText);
      final noDepot = Invite(
        version: inv.version,
        secret: inv.secret,
        validFrom: inv.validFrom,
        validUntil: inv.validUntil,
        depots: const [],
        region: inv.region,
        eventName: inv.eventName,
        espnowChannel: inv.espnowChannel,
      );
      await r.session.join(buildInvite(invite: noDepot));
      await tester.pumpWidget(screen(r));
      await tester.enterText(find.byType(TextField), 'Water at 12');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(find.text('Queued'), findsOneWidget);
      expect(find.text(MkText.noDepotInInvite), findsOneWidget);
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

    testWidgets('Discard asks first, then drops the message', (tester) async {
      final r = await joined();
      await tester.pumpWidget(screen(r));
      r.session.send('x');
      r.runner.setState(0, OutboxStateKind.held);
      await tester.pump();
      await tester.tap(find.text(MkText.discard));
      await tester.pumpAndSettle();
      expect(find.text(MkText.discardConfirm), findsOneWidget);
      await tester.tap(find.text(MkText.cancel));
      await tester.pumpAndSettle();
      expect(r.runner.discarded, isEmpty);
      await tester.tap(find.text(MkText.discard));
      await tester.pumpAndSettle();
      await tester.tap(find.text(MkText.discard).last);
      await tester.pumpAndSettle();
      expect(r.runner.discarded, [r.runner.id(0)]);
    });

    testWidgets('Discard is offered in every unstored state', (tester) async {
      for (final k in [
        OutboxStateKind.queued,
        OutboxStateKind.sent,
        OutboxStateKind.checking,
        OutboxStateKind.waiting,
        OutboxStateKind.held,
      ]) {
        final r = await joined();
        await tester.pumpWidget(screen(r));
        r.session.send('x');
        r.runner.setState(0, k);
        await tester.pump();
        expect(find.text(MkText.discard), findsOneWidget, reason: '$k');
      }
    });

    testWidgets('a Stored message has no Discard', (tester) async {
      final r = await joined();
      await tester.pumpWidget(screen(r));
      r.session.send('x');
      r.runner.setState(0, OutboxStateKind.stored, stored: 1);
      await tester.pump();
      expect(find.text(MkText.discard), findsNothing);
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
          const MemberEvent(kind: MemberEventKind.checkedAt, unix: wall0),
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
        find.text(MkText.checkedAt(formatLocalHhmm(wall0))),
        findsOneWidget,
      );
      expect(
        r.session.logLines.where((l) => l.contains(',gap,')),
        hasLength(1),
      );
      expect(
        r.session.logLines.where((l) => l.contains(',gap_filled,')),
        hasLength(1),
      );
    });

    testWidgets('the earlier-on-depot line follows its event', (tester) async {
      final r = await joined();
      await tester.pumpWidget(screen(r));
      await tester.pump();
      expect(find.text(MkText.earlierOnDepot), findsNothing);

      r.runner.items.add(const ViewItem(kind: ViewItemKind.earlierOnDepot));
      r.runner.emit(
        MemberEvent(
          kind: MemberEventKind.earlierOnDepot,
          depot: Uint8List(4),
          earlier: true,
        ),
      );
      await tester.pump();
      expect(find.text(MkText.earlierOnDepot), findsOneWidget);

      r.runner.items.clear();
      r.runner.emit(
        MemberEvent(
          kind: MemberEventKind.earlierOnDepot,
          depot: Uint8List(4),
          earlier: false,
        ),
      );
      await tester.pump();
      expect(find.text(MkText.earlierOnDepot), findsNothing);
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
          senderTs: wall0 - 600,
          text: 'Medic needed at the bridge',
          source: ReceiveSource.depot,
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
      expect(rows[4][6], 'depot');
      expect(rows[4][7], isEmpty);
      expect(rows[4][8], isEmpty);
      expect(f.content, isNot(contains('Casualty')));
      expect(f.content, isNot(contains('Medic')));
      expect(f.content, isNot(contains(hexOf(cases.secret))));
      expect(r.store.log, hasLength(rows.length));
    });

    test('the core version matches the pinned commit', () {
      final cargo = _readCargo();
      expect(cargo, contains('rev = "$meshkeepCoreRev"'));
      expect(
        meshkeepCoreVersion,
        'meshkeep-core ${meshkeepCoreRev.substring(0, 7)}',
      );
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

    test(
      'the slot is hidden from ordinary channels; leave clears it',
      () async {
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
        expect(
          r.link.setChannelFrames.last,
          buildSetChannelFrame(1, '', Uint8List(16)),
        );
        expect(r.link.slotMap[1]!.name, isEmpty);
        expect(r.link.slotMap[0]!.name, 'Public');
        expect(r.session.joined, isFalse);
        expect(r.store.cleared, isTrue);
        final after = [
          for (final s in r.link.slots)
            Channel(index: s.index, name: s.name, psk: s.secret),
        ];
        expect(meshkeepVisibleChannels(after), hasLength(after.length));
      },
    );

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

  group('received source, real engine', () {
    /// A text from another member as the radio hears it: a flood.
    Uint8List record(int sequence, String text, int sender) {
      final keys = ChannelKeys.fromSecret(secret: cases.secret);
      return keys.buildRecord(
        header: RecordHeaderFields(
          version: 1,
          kind: 1,
          attempt: 0,
          senderPrefix: Uint8List.fromList([sender, 0x22, 0x33, 0x44]),
          senderEpoch: 0x0102,
          sequence: sequence,
          timestamp: wall0,
        ),
        content: RecordContent.ofText(text: text),
      );
    }

    Uint8List heard(int sequence, String text, {int sender = 0x11}) {
      final keys = ChannelKeys.fromSecret(secret: cases.secret);
      final rec = record(sequence, text, sender);
      return Uint8List.fromList([0x19, 0x40, ...keys.seal(record: rec)]);
    }

    /// The companion's channel data frame for a text, from its queue.
    List<int> queued(int slot, int sequence, String text) {
      final rec = record(sequence, text, 0x11);
      return [
        mkRespChannelDataRecv, 24, 0, 0, slot, 2, //
        mkChannelDataType & 0xff, mkChannelDataType >> 8, rec.length,
        ...rec,
      ];
    }

    Future<Rig> joined() async {
      final r = Rig(real: true);
      await r.up();
      await r.session.join(cases.inviteText);
      await r.session.settled();
      return r;
    }

    List<List<String>> received(Rig r) => [
      for (final l in r.session.logLines)
        if (l.contains(',received,')) l.split(','),
    ];

    test('a flood heard on air is live with its own SNR and RSSI', () async {
      final r = await joined();
      // SNR byte 24 is 6.00 dB, RSSI byte 0xb0 is -80 dBm.
      r.link.hear(heard(0, 'live one'));
      await r.session.settled();
      // A later, unrelated packet must not change the first row.
      r.link.push([
        mkPushLogRxData, 0xf0, 0xa0, //
        ...heard(1, 'live two'),
      ]);
      await r.session.settled();
      final rows = received(r);
      expect(rows, hasLength(2));
      expect(rows[0][6], 'live');
      expect(rows[0][7], '6.00');
      expect(rows[0][8], '-80');
      expect(rows[1][6], 'live');
      expect(rows[1][7], '-4.00');
      expect(rows[1][8], '-96');
    });

    test(
      'channel data from the companion is logged as that, no signal',
      () async {
        final r = await joined();
        r.link.hear(heard(0, 'heard on air first', sender: 0x55));
        await r.session.settled();
        r.link.push(queued(r.link.slotMap.entries.last.key, 0, 'queued'));
        await r.session.settled();
        final rows = received(r);
        expect(rows, hasLength(2));
        expect(rows[1][6], 'companion_queue');
        expect(rows[1][7], isEmpty);
        expect(rows[1][8], isEmpty);
      },
    );
  });

  group('no slot after join', () {
    test('the engine finding none shows the line', () async {
      final r = Rig(real: true);
      await r.up();
      // The join check sees a free slot 1; by the time the engine reads the
      // slots every one is taken.
      var full = false;
      r.store.onSaveInvite = () => full = true;
      r.link.slotsOverride = () => !full
          ? null
          : [
              for (var i = 0; i < 8; i++)
                CompanionSlot(
                  index: i,
                  name: 'Other $i',
                  secret: Uint8List(16)..[0] = 100 + i,
                ),
            ];
      expect(await r.session.join(cases.inviteText), isTrue);
      expect(r.session.notice, noFreeSlotMessage);
      expect(r.link.setChannelFrames, isEmpty);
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

  group('faults (meshkeep-spec#259)', () {
    Widget screen(Rig r) => MaterialApp(
      home: MeshkeepChannelScreen(session: r.session, share: (_) async {}),
    );

    testWidgets('a send with no channel running keeps the text', (
      tester,
    ) async {
      final r = Rig();
      r.runner.startError = StateError('store');
      await r.up();
      // The failed start cancels a stream subscription, which completes on
      // the real event loop. No time passes.
      await tester.runAsync(() => r.session.join(cases.inviteText));
      expect(r.session.running, isFalse);
      await tester.pumpWidget(screen(r));
      await tester.enterText(find.byType(TextField), 'Water at 12');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(r.runner.sentTexts, isEmpty);
      expect(find.text('Water at 12'), findsOneWidget);
      expect(find.text(MkText.startFailed), findsOneWidget);
    });

    testWidgets('a send the engine refuses keeps the text', (tester) async {
      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      r.runner.refuse = Refusal.full;
      await tester.pumpWidget(screen(r));
      await tester.enterText(find.byType(TextField), 'Water at 12');
      await tester.tap(find.byIcon(Icons.send));
      await tester.pump();
      expect(find.text('Water at 12'), findsOneWidget);
      expect(find.text(MkText.outboxFull), findsOneWidget);
    });

    test('a start that throws shows a line; a later start works', () async {
      final r = Rig();
      r.runner.startError = StateError('store');
      await r.up();
      await r.session.join(cases.inviteText);
      expect(r.session.running, isFalse);
      expect(r.session.notice, MkText.startFailed);
      expect(r.runner.disposals, 1);

      // A connector update does not retry; a radio reconnect does.
      r.host.notifier.notifyListeners();
      await flush();
      expect(r.runner.startCalls, 1);
      expect(r.session.running, isFalse);

      r.link.disconnect();
      r.link.connect();
      await r.session.settled();
      await flush();
      expect(r.runner.startCalls, 2);
      expect(r.session.running, isTrue);
      expect(r.session.notice, isNull);
    });

    test('a store that will not clear keeps the channel running', () async {
      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      final secret = r.session.invite!.secret;
      r.link.slotMap[1] = CompanionSlot(index: 1, name: 'MK', secret: secret);
      r.store.clearError = StateError('disk');
      expect(await r.session.leave(), isFalse);
      expect(r.session.notice, MkText.leaveFailed);
      expect(r.session.joined, isTrue);
      await flush();
      expect(r.session.running, isTrue);
    });

    test('stored state from a newer app shows its line', () async {
      final r = Rig();
      r.runner.state = ChannelEngineState.needsNewerApp;
      await r.up();
      await r.session.join(cases.inviteText);
      expect(r.session.notice, MkText.needsNewerApp);
    });

    test('a leave during a start leaves no runner', () async {
      final r = Rig();
      r.store.invite = cases.inviteText;
      final gate = Completer<void>();
      r.store.openGate = gate;
      await r.up();
      final left = r.session.leave();
      await flush();
      gate.complete();
      expect(await left, isTrue);
      await flush();
      expect(r.session.joined, isFalse);
      expect(r.session.running, isFalse);
    });

    test('a change while the slot clears starts nothing', () async {
      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      final secret = r.session.invite!.secret;
      r.link.slotMap[1] = CompanionSlot(index: 1, name: 'MK', secret: secret);
      final gate = Completer<void>();
      r.link.setSlotGate = gate;
      final left = r.session.leave();
      await flush();
      r.host.notifier.notifyListeners();
      await flush();
      gate.complete();
      expect(await left, isTrue);
      expect(r.session.running, isFalse);
      expect(r.runner.startCalls, 1);
    });

    test('a slot that will not clear keeps the channel', () async {
      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      final secret = r.session.invite!.secret;
      r.link.slotMap[1] = CompanionSlot(index: 1, name: 'MK', secret: secret);
      r.link.setSlotError = StateError('timeout');
      expect(await r.session.leave(), isFalse);
      expect(r.session.notice, MkText.leaveFailed);
      expect(r.session.joined, isTrue);
      expect(r.store.invite, cases.inviteText);
      expect(r.store.cleared, isFalse);
      await flush();
      expect(r.session.running, isTrue);
    });

    testWidgets('a join that throws gives the button back', (tester) async {
      final r = Rig();
      await r.up();
      r.store.onSaveInvite = () => throw StateError('disk');
      await tester.pumpWidget(
        MaterialApp(home: MeshkeepJoinScreen(session: r.session)),
      );
      await tester.enterText(find.byType(TextField), cases.inviteText);
      await tester.pump();
      await tester.tap(find.text(MkText.join));
      await tester.pump();
      expect(find.text(MkText.joinFailed), findsOneWidget);
      final button = tester.widget<FilledButton>(find.byType(FilledButton));
      expect(button.onPressed, isNotNull);
    });
  });
}

String _readCargo() => File('rust/Cargo.toml').readAsStringSync();
