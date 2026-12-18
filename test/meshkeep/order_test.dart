// Meshkeep: channel messages are shown in the order they were sent, not the
// order they arrived.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/ui/channel_screen.dart';
import 'package:meshcore_open/meshkeep/ui/message_order.dart';

import 'bridge_cases.dart' as cases;
import 'support/fake_clock.dart' show wall0;
import 'support/ui_rig.dart';

ViewItem message(
  String text, {
  int? senderTs,
  int? received,
  int sender = 0x11,
  int epoch = 1,
  int sequence = 0,
  int digest = 0,
  OutboxState? state,
}) => ViewItem(
  kind: ViewItemKind.message,
  id: MessageId(
    senderPrefix: Uint8List.fromList([sender, 0, 0, 0]),
    senderEpoch: epoch,
    sequence: sequence,
    digest: Uint8List.fromList(List.filled(8, digest)),
  ),
  text: text,
  senderTs: senderTs,
  received: received,
  state: state,
);

List<String?> texts(List<ViewItem> items) => [for (final i in items) i.text];

void main() {
  setUpAll(() async => MeshkeepCore.init());

  group('orderBySentTime', () {
    test('late arrival slots into sent order', () {
      final items = [
        message('newer', senderTs: 300, received: 300, sequence: 1),
        message('late older', senderTs: 100, received: 1000, sequence: 2),
        message('middle', senderTs: 200, received: 400, sequence: 3),
      ];
      expect(texts(orderBySentTime(items)), ['late older', 'middle', 'newer']);
    });

    test('equal sent times keep arrival order', () {
      final items = [
        message('first', senderTs: 100, received: 100, sequence: 0),
        message('second', senderTs: 100, received: 100, sequence: 1),
        message('third', senderTs: 100, received: 100, sequence: 2),
      ];
      expect(texts(orderBySentTime(items)), ['first', 'second', 'third']);
    });

    test('equal sent times order by arrival time', () {
      final items = [
        message('arrived later', senderTs: 100, received: 200),
        message('arrived first', senderTs: 100, received: 100),
      ];
      expect(texts(orderBySentTime(items)), ['arrived first', 'arrived later']);
    });

    test('a clock more than 24 h ahead orders by arrival time', () {
      final items = [
        message('first', senderTs: 1000, received: 1000),
        message(
          'bad future clock',
          senderTs: 100000,
          received: 2000,
          digest: 2,
        ),
        message('last sent', senderTs: 3000, received: 3000, digest: 3),
      ];
      expect(texts(orderBySentTime(items)), [
        'first',
        'bad future clock',
        'last sent',
      ]);
    });

    test('exactly 24 h ahead still uses the sender time', () {
      final items = [
        message('later', senderTs: 3000, received: 3000),
        message(
          'at the limit',
          senderTs: 1000 + maxFutureSkewSeconds,
          received: 1000,
          digest: 2,
        ),
      ];
      expect(texts(orderBySentTime(items)), ['later', 'at the limit']);
    });

    test('own messages use their local send time', () {
      final items = [
        message('other late', senderTs: 1000, received: 5000),
        message(
          'mine',
          senderTs: 1500,
          received: 1500,
          sender: 0xa1,
          state: const OutboxState(
            kind: OutboxStateKind.queued,
            storedDepots: 0,
            expired: false,
          ),
        ),
        message('other later', senderTs: 2000, received: 2000, digest: 3),
      ];
      expect(texts(orderBySentTime(items)), [
        'other late',
        'mine',
        'other later',
      ]);
    });

    test('markers keep their slots while messages move', () {
      final gap = ViewItem(
        kind: ViewItemKind.gap,
        stream: StreamKey(senderPrefix: Uint8List(4), senderEpoch: 1),
        gapFrom: 1,
        gapTo: 1,
        expired: false,
      );
      final items = [
        message('newer', senderTs: 300, received: 300, sequence: 2),
        gap,
        message('older', senderTs: 100, received: 1000, sequence: 0),
      ];
      final ordered = orderBySentTime(items);
      expect(ordered[1], same(gap));
      expect(ordered[0].text, 'older');
      expect(ordered[2].text, 'newer');
    });
  });

  testWidgets('channel screen shows messages in sent order', (tester) async {
    final r = Rig();
    await r.up();
    await r.session.join(cases.inviteText);
    r.runner.items.addAll([
      message('sent second', senderTs: 200, received: 200, sequence: 1),
      message('sent first', senderTs: 100, received: 1000, sequence: 0),
    ]);
    r.runner.emit(
      const MemberEvent(kind: MemberEventKind.checkedAt, unix: wall0),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MeshkeepChannelScreen(session: r.session, share: (_) async {}),
      ),
    );
    await tester.pump();

    expect(r.session.items.map((i) => i.text), ['sent first', 'sent second']);
    final first = tester.getTopLeft(find.text('sent first')).dy;
    final second = tester.getTopLeft(find.text('sent second')).dy;
    expect(first, lessThan(second));
  });
}
