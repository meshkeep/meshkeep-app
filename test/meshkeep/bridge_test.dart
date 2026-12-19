// Meshkeep: the Rust core through the bridge, on the host VM. The library is
// the one the build hook makes; set FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR
// to the directory holding it (CI does).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/error.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/provision.dart';
import 'package:meshcore_open/meshkeep/bridge/api/radio.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';

import 'bridge_cases.dart';

List<int> _hexBytes(String s) => [
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
];

int _u32le(List<int> b, int off) =>
    b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24);

int _u16le(List<int> b, int off) => b[off] | (b[off + 1] << 8);

int _i8Hex(String s) {
  final v = int.parse(s, radix: 16);
  return v > 0x7f ? v - 0x100 : v;
}

MessageId _messageId(String s) {
  final b = _hexBytes(s);
  return MessageId(
    senderPrefix: Uint8List.fromList(b.sublist(0, 4)),
    senderEpoch: _u16le(b, 4),
    sequence: _u32le(b, 6),
    digest: Uint8List.fromList(b.sublist(10, 18)),
  );
}

Uint8List _bytes(Object? s) => Uint8List.fromList(_hexBytes(s as String));

OutboxState _outboxState(int code, int arg) {
  switch (code) {
    case 0:
      return const OutboxState(
        kind: OutboxStateKind.queued,
        storedDepots: 0,
        expired: false,
      );
    case 1:
      return const OutboxState(
        kind: OutboxStateKind.sent,
        storedDepots: 0,
        expired: false,
      );
    case 2:
      return const OutboxState(
        kind: OutboxStateKind.waiting,
        storedDepots: 0,
        expired: false,
      );
    case 3:
      return const OutboxState(
        kind: OutboxStateKind.checking,
        storedDepots: 0,
        expired: false,
      );
    case 4:
      return const OutboxState(
        kind: OutboxStateKind.held,
        storedDepots: 0,
        expired: false,
      );
    case 5:
      return OutboxState(
        kind: OutboxStateKind.stored,
        storedDepots: arg,
        expired: false,
      );
    case 6:
      return OutboxState(
        kind: OutboxStateKind.retired,
        storedDepots: 0,
        expired: arg != 0,
      );
    default:
      return const OutboxState(
        kind: OutboxStateKind.discarded,
        storedDepots: 0,
        expired: false,
      );
  }
}

Refusal _refusal(int code) {
  switch (code) {
    case 0:
      return Refusal.tooLong;
    case 1:
      return Refusal.full;
    default:
      return Refusal.streamSpent;
  }
}

ReceiveSource _source(int code) {
  switch (code) {
    case 0:
      return ReceiveSource.live;
    case 1:
      return ReceiveSource.depot;
    default:
      return ReceiveSource.companionQueue;
  }
}

DepotState _depotState(int code) {
  switch (code) {
    case 0:
      return DepotState.running;
    case 1:
      return DepotState.full;
    default:
      return DepotState.stuck;
  }
}

RadioCommandKind _commandKind(int kind) {
  switch (kind) {
    case 1:
      return RadioCommandKind.send;
    case 2:
      return RadioCommandKind.discard;
    case 3:
      return RadioCommandKind.tryAgain;
    case 4:
      return RadioCommandKind.fetchHistory;
    case 5:
      return RadioCommandKind.transmitted;
    default:
      return RadioCommandKind.reportState;
  }
}

RadioEventKind _eventKind(int kind) {
  switch (kind) {
    case 1:
      return RadioEventKind.queued;
    case 2:
      return RadioEventKind.state;
    case 3:
      return RadioEventKind.refused;
    case 4:
      return RadioEventKind.depotNotStoring;
    case 5:
      return RadioEventKind.heard;
    case 6:
      return RadioEventKind.message;
    case 7:
      return RadioEventKind.gap;
    case 8:
      return RadioEventKind.inviteUpdate;
    case 9:
      return RadioEventKind.checkedAt;
    case 10:
      return RadioEventKind.storageFault;
    case 11:
      return RadioEventKind.storageRecovered;
    case 12:
      return RadioEventKind.depotState;
    case 13:
      return RadioEventKind.depotStoring;
    case 14:
      return RadioEventKind.earlierOnDepot;
    case 15:
      return RadioEventKind.channel;
    case 16:
      return RadioEventKind.channelRemoved;
    case 17:
      return RadioEventKind.references;
    default:
      return RadioEventKind.reportDone;
  }
}

RadioCommand _commandFromVector(Map<String, dynamic> i) {
  return RadioCommand(
    kind: _commandKind(i['command_kind'] as int),
    channel: i['channel'] == null
        ? null
        : int.parse(i['channel'] as String, radix: 16),
    reference: i['reference'] == null ? null : _bytes(i['reference']),
    text: i['text'] as String?,
    id: i['id'] == null ? null : _messageId(i['id'] as String),
    depot: i['depot'] == null ? null : _bytes(i['depot']),
    handle: i['handle'] as int?,
    all: i['all'] as bool?,
  );
}

RadioEvent _eventFromVector(Map<String, dynamic> i) {
  final kind = _eventKind(i['event_kind'] as int);
  final eventKind = i['event_kind'] as int;
  final hasRx = (i['has_rx'] as int?) ?? 0;
  return RadioEvent(
    kind: kind,
    channel: i['channel'] == null
        ? null
        : int.parse(i['channel'] as String, radix: 16),
    id: i['id'] == null ? null : _messageId(i['id'] as String),
    reference: i['reference'] == null ? null : _bytes(i['reference']),
    senderTs: i['sender_ts'] as int?,
    text: eventKind == 15 ? null : i['text'] as String?,
    state: eventKind == 2
        ? _outboxState(i['state'] as int, i['arg'] as int)
        : null,
    reason: i['reason'] == null ? null : _refusal(i['reason'] as int),
    depot: i['depot'] == null ? null : _bytes(i['depot']),
    received: i['received'] as int?,
    payload: i['payload'] == null ? null : _bytes(i['payload']),
    source: i['source'] == null ? null : _source(i['source'] as int),
    snrX4: hasRx != 0 ? _i8Hex(i['snr_x4'] as String) : null,
    rssi: hasRx != 0 ? _i8Hex(i['rssi'] as String) : null,
    senderPrefix: i['sender_prefix'] == null
        ? null
        : _bytes(i['sender_prefix']),
    epoch: i['epoch'] as int?,
    sequence: i['sequence'] as int?,
    inviteVersion: eventKind == 8
        ? i['version'] as int?
        : i['invite_version'] as int?,
    validFrom: i['valid_from'] as int?,
    validUntil: i['valid_until'] as int?,
    depots: i['depots'] == null
        ? null
        : (i['depots'] as List).map(_bytes).toList(),
    unix: i['unix'] as int?,
    depotState: i['state'] == null || eventKind != 12
        ? null
        : _depotState(i['state'] as int),
    earlier: i['earlier'] as bool?,
    name: eventKind == 15 ? i['name'] as String : null,
    references: i['references'] == null
        ? null
        : (i['references'] as List)
              .cast<Map<String, dynamic>>()
              .map(
                (r) => RadioReference(
                  reference: _bytes(r['reference']),
                  id: _messageId(r['id'] as String),
                ),
              )
              .toList(),
    all: i['all'] as bool?,
  );
}

List<int> _eventFrame(int seq, int part, int parts, List<int> data) => [
  0xd0,
  0x01,
  seq & 0xff,
  (seq >> 8) & 0xff,
  (seq >> 16) & 0xff,
  (seq >> 24) & 0xff,
  part,
  parts,
  ...data,
];

List<int> _le32(int v) => [
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

void _radioTests() {
  group('radio commands and events', () {
    final vectors =
        (jsonDecode(File('rust/tests/vectors/api.json').readAsStringSync())
                as List)
            .cast<Map<String, dynamic>>();

    test('encodes every command against the core vectors', () {
      final commands = vectors
          .where((v) => (v['id'] as String).startsWith('api-command-'))
          .toList();
      expect(commands, hasLength(6));
      for (final v in commands) {
        final inputs = v['inputs'] as Map<String, dynamic>;
        final outputs = v['outputs'] as Map<String, dynamic>;
        final got = encodeCommand(
          cmd: _commandFromVector(inputs),
          peerVersion: inputs['format'] as int,
        );
        expect(hex(got), outputs['bytes'], reason: v['id'] as String);
      }
    });

    test('decodes every event against the core vectors', () {
      final events = vectors
          .where((v) => (v['id'] as String).startsWith('api-event-'))
          .toList();
      expect(events, hasLength(32));
      for (final v in events) {
        final inputs = v['inputs'] as Map<String, dynamic>;
        final outputs = v['outputs'] as Map<String, dynamic>;
        final got = decodeEvent(
          bytes: Uint8List.fromList(_hexBytes(outputs['bytes'] as String)),
        );
        expect(got, isNotNull, reason: v['id'] as String);
        expect(got, _eventFromVector(inputs), reason: v['id'] as String);
      }
    });

    test('skips an unknown event kind and rejects bad bytes', () {
      expect(decodeEvent(bytes: [0x82, 0x63]), isNull);
      expect(
        () => decodeEvent(bytes: [0x82]),
        throwsA(isA<MkError>().having((e) => e.code, 'code', 'Truncated')),
      );
      expect(
        () => decodeEvent(bytes: [0x83, 0x01]),
        throwsA(isA<MkError>().having((e) => e.code, 'code', 'UnknownVersion')),
      );
    });
  });

  group('radio client', () {
    test('ProvClient frames the member ops', () {
      final client = ProvClient(f: 173, firstTag: 7);
      Map<String, dynamic> start(ProvExchange e) {
        final s = e.start();
        expect(s.kind, ProvStepKind.send);
        return {'frame': s.frame};
      }

      expect(start(client.status())['frame'], [0xd0, 0x02, 7]);
      expect(start(client.setClock(unix: 1800000000))['frame'], [
        0xd0,
        0x03,
        11,
        0x00,
        0xd2,
        0x49,
        0x6b,
      ]);
      expect(start(client.configureInvite(text: [0x4d, 0x45]))['frame'], [
        0xd0,
        0x04,
        15,
        0,
        1,
        0x02,
        0x4d,
        0x45,
      ]);
      expect(start(client.configureRemove(ch: 0xbe))['frame'], [
        0xd0,
        0x04,
        19,
        0,
        1,
        0x03,
        0xbe,
      ]);
      final command = encodeCommand(
        cmd: RadioCommand(
          kind: RadioCommandKind.send,
          channel: 0xbe,
          reference: Uint8List(12),
          text: 'hi',
        ),
        peerVersion: 0x82,
      );
      expect(start(client.command(bytes: command))['frame'], [
        0xd0,
        0x05,
        23,
        0,
        1,
        ...command,
      ]);
      expect(
        start(
          client.readEvents(journalId: 0x01020304, cursor: 0x05060708),
        )['frame'],
        [0xd0, 0x06, 27, 0x04, 0x03, 0x02, 0x01, 0x08, 0x07, 0x06, 0x05],
      );
    });

    test('a non-idempotent command reports LostReply on timeout', () {
      final client = ProvClient(f: 173, firstTag: 1);
      final command = encodeCommand(
        cmd: RadioCommand(
          kind: RadioCommandKind.discard,
          channel: 0xbe,
          id: _messageId('a1a2a3a43412050000001011121314151617'),
        ),
        peerVersion: 0x82,
      );
      final exchange = client.command(bytes: command);
      expect(exchange.start().kind, ProvStepKind.send);
      final step = exchange.onTimeout();
      expect(step.kind, ProvStepKind.failed);
      expect(step.failure, ProvFailure.lostReply);
    });

    test('a Send with a non-zero reference is resent on timeout', () {
      final client = ProvClient(f: 173, firstTag: 1);
      final command = encodeCommand(
        cmd: RadioCommand(
          kind: RadioCommandKind.send,
          channel: 0xbe,
          reference: Uint8List.fromList(List.filled(12, 0x21)),
          text: 'hi',
        ),
        peerVersion: 0x82,
      );
      final exchange = client.command(bytes: command);
      final first = exchange.start();
      expect(first.kind, ProvStepKind.send);
      final second = exchange.onTimeout();
      expect(second.kind, ProvStepKind.send);
      expect(second.frame, first.frame);
    });

    test('HELLO reply says when the app needs an update', () {
      final body = List<int>.filled(40, 0);
      body[0] = 0x4d;
      body[1] = 0x4b;
      body[2] = 1;
      body[22] = 0x83;
      final hello = parseHelloReply(body: body)!;
      expect(hello.needsAppUpdate(appEventVersion: 0x82), isTrue);
      expect(hello.needsAppUpdate(appEventVersion: 0x83), isFalse);
    });

    test('parses STATUS and READ_EVENTS replies', () {
      final b = BytesBuilder();
      b.addByte(1);
      b.add([0x34, 0x12]);
      for (final v in [
        0x11223344,
        0x55667788,
        0x99aabbcc,
        0xddeeff00,
        0x01020304,
        0x05060708,
        0x090a0b0c,
        0x0d0e0f10,
      ]) {
        b.add(_le32(v));
      }
      b.add(_le32(0xfffffff9));
      b.addByte(3);
      final body = b.toBytes();
      expect(body, hasLength(40));
      final status = parseStatusReply(body: body)!;
      expect(status.storeState, 1);
      expect(status.storeEpoch, 0x1234);
      expect(status.heldPackets, 0x11223344);
      expect(status.oldestHeldS, 0x55667788);
      expect(status.outboxMessages, 0x99aabbcc);
      expect(status.rxTaken, 0xddeeff00);
      expect(status.rxIgnored, 0x01020304);
      expect(status.heapBudget, 0x05060708);
      expect(status.heapUsed, 0x090a0b0c);
      expect(status.heapPeak, 0x0d0e0f10);
      expect(status.lastError, -7);
      expect(status.faults, 3);
      expect(parseStatusReply(body: [0]), isNull);

      final reply = parseReadEventsReply(
        body: [..._le32(0x01020304), ..._le32(0x05060708)],
      );
      expect(
        reply,
        const ProvReadEventsReply(
          firstSequence: 0x01020304,
          nextSequence: 0x05060708,
        ),
      );
      expect(parseReadEventsReply(body: [1, 2, 3]), isNull);
    });

    test('the reader reassembles 1, 7 and 19 parts', () {
      for (final count in [1, 7, 19]) {
        final reader = RadioEventReader(next: 10);
        final data = List.generate(count * 3, (i) => i & 0xff);
        RadioEventRecord? got;
        for (var part = 0; part < count; part++) {
          final chunk = data.sublist(part * 3, part * 3 + 3);
          final r = reader.onFrame(frame: _eventFrame(10, part, count, chunk));
          if (part + 1 < count) {
            expect(r, isNull);
          } else {
            got = r;
          }
        }
        expect(got, isNotNull);
        expect(got!.sequence, 10);
        expect(got.bytes, data);
        expect(reader.nextSequence(), 11);
      }
    });

    test('the reader survives a duplicate, drops a torn event and resyncs', () {
      final reader = RadioEventReader(next: 0);
      expect(reader.onFrame(frame: _eventFrame(0, 0, 1, [1]))!.sequence, 0);
      // Cursor is 1; sequence 1 in three parts with a repeated part 1.
      expect(reader.onFrame(frame: _eventFrame(1, 0, 3, [2])), isNull);
      expect(reader.onFrame(frame: _eventFrame(1, 1, 3, [3])), isNull);
      expect(reader.onFrame(frame: _eventFrame(1, 1, 3, [3])), isNull);
      final done = reader.onFrame(frame: _eventFrame(1, 2, 3, [4]));
      expect(done!.sequence, 1);
      expect(done.bytes, [2, 3, 4]);

      // Part 1 with no part 0: needs a resync.
      final torn = RadioEventReader(next: 0);
      expect(torn.onFrame(frame: _eventFrame(0, 1, 2, [1])), isNull);
      expect(torn.needsResync(), isTrue);
      torn.restart(
        status: 0,
        reply: const ProvReadEventsReply(firstSequence: 0, nextSequence: 0),
      );
      expect(torn.needsResync(), isFalse);
      expect(torn.onFrame(frame: _eventFrame(0, 0, 1, [9]))!.bytes, [9]);

      // A later sequence is never skipped: GAP restarts at the first.
      final ahead = RadioEventReader(next: 5);
      expect(ahead.onFrame(frame: _eventFrame(7, 0, 1, [7])), isNull);
      expect(ahead.needsResync(), isTrue);
      ahead.restart(
        status: 2,
        reply: const ProvReadEventsReply(firstSequence: 3, nextSequence: 8),
      );
      expect(ahead.nextSequence(), 3);
      expect(ahead.onFrame(frame: _eventFrame(3, 0, 1, [3]))!.sequence, 3);

      // A repeated part 0 restarts the event.
      final restart = RadioEventReader(next: 0);
      expect(restart.onFrame(frame: _eventFrame(0, 0, 2, [1])), isNull);
      expect(restart.onFrame(frame: _eventFrame(0, 0, 1, [5]))!.bytes, [5]);
      restart.reset(next: 9);
      expect(restart.nextSequence(), 9);
    });

    test('radioMayResend truth table and argument checks', () {
      final a = List<int>.filled(32, 1);
      final b = List<int>.filled(32, 2);
      for (final same in [true, false]) {
        for (final caught in [true, false]) {
          for (final queued in [true, false]) {
            expect(
              radioMayResend(
                sentTo: same ? a : b,
                connected: a,
                caughtUp: caught,
                queuedSeen: queued,
              ),
              same && caught && !queued,
            );
          }
        }
      }
      expect(
        () => radioMayResend(
          sentTo: [1],
          connected: a,
          caughtUp: true,
          queuedSeen: false,
        ),
        throwsA(isA<MkError>()),
      );
    });
  });
}

void main() {
  setUpAll(() async => MeshkeepCore.init());
  bridgeCases();
  _radioTests();
}
