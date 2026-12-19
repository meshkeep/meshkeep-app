// Meshkeep: the durable per-radio journal cursor and the channel history it
// is committed with (meshkeep-spec#330, companion protocol, "In the app" and
// "Channels on the radio"). The cursor is the journal ID and the next
// sequence to expect, kept per radio public key; effects and cursor are
// stored in one durable step so a crash leaves both or neither.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../bridge/api/member.dart';
import '../bridge/api/store.dart';
import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import '../util/hex.dart';

/// One radio's stored cursor and cached channel list.
class RadioCursor {
  const RadioCursor({
    required this.journalId,
    required this.nextSequence,
    this.listKnown = false,
    this.channels = const {},
  });

  final int journalId;
  final int nextSequence;
  final bool listKnown;
  final Map<int, String> channels;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RadioCursor &&
          journalId == other.journalId &&
          nextSequence == other.nextSequence &&
          listKnown == other.listKnown &&
          _sameChannels(channels, other.channels);

  @override
  int get hashCode => Object.hash(
    journalId,
    nextSequence,
    listKnown,
    Object.hashAllUnordered(
      channels.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );

  static bool _sameChannels(Map<int, String> a, Map<int, String> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}

/// The cursor and the channel history committed up to it, read together.
class RadioHistorySnapshot {
  const RadioHistorySnapshot({required this.cursor, required this.history});

  final RadioCursor? cursor;
  final List<HistoryEntry> history;
}

/// A Send whose OK has not arrived, kept durably so it survives an app
/// restart and stays visible on another radio.
class PendingRadioSend {
  const PendingRadioSend({
    required this.radioKey,
    required this.radioName,
    required this.channel,
    required this.reference,
    required this.text,
    required this.senderTs,
    this.error,
  });

  final String radioKey;
  final String radioName;
  final int channel;
  final Uint8List reference;
  final String text;
  final int senderTs;

  /// The radio's non-OK status for an explicit refusal; null when the reply
  /// was lost or not yet seen.
  final String? error;

  PendingRadioSend withError(String? error) => PendingRadioSend(
    radioKey: radioKey,
    radioName: radioName,
    channel: channel,
    reference: reference,
    text: text,
    senderTs: senderTs,
    error: error,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PendingRadioSend &&
          radioKey == other.radioKey &&
          radioName == other.radioName &&
          channel == other.channel &&
          hexOf(reference) == hexOf(other.reference) &&
          text == other.text &&
          senderTs == other.senderTs &&
          error == other.error;

  @override
  int get hashCode => Object.hash(
    radioKey,
    radioName,
    channel,
    hexOf(reference),
    text,
    senderTs,
    error,
  );
}

/// The stable display identity of an unconfirmed Send.
MessageId pendingSendMessageId(Uint8List reference) {
  final digest = Uint8List(8);
  for (var i = 0; i < 8; i++) {
    digest[i] = reference[i];
  }
  return MessageId(
    senderPrefix: Uint8List.fromList([0xfe, 0xed, 0xfe, 0xed]),
    senderEpoch: 0xf00d,
    sequence:
        reference[8] |
        (reference[9] << 8) |
        (reference[10] << 16) |
        (reference[11] << 24),
    digest: digest,
  );
}

Map<String, Object?> pendingSendToJson(PendingRadioSend s) => {
  'radioKey': s.radioKey,
  'radioName': s.radioName,
  'channel': s.channel,
  'reference': hexOf(s.reference),
  'text': s.text,
  'senderTs': s.senderTs,
  if (s.error != null) 'error': s.error,
};

Uint8List _pendingBytes(PendingRadioSend s) =>
    Uint8List.fromList(utf8.encode(jsonEncode(pendingSendToJson(s))));

Uint8List _unhex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

PendingRadioSend? pendingSendFromJson(Object? json) {
  if (json is! Map) return null;
  final radioKey = json['radioKey'];
  final radioName = json['radioName'];
  final channel = json['channel'];
  final reference = json['reference'];
  final text = json['text'];
  final senderTs = json['senderTs'];
  final error = json['error'];
  if (radioKey is! String ||
      radioName is! String ||
      channel is! int ||
      reference is! String ||
      reference.length != 24 ||
      text is! String ||
      senderTs is! int) {
    return null;
  }
  try {
    return PendingRadioSend(
      radioKey: radioKey,
      radioName: radioName,
      channel: channel,
      reference: _unhex(reference),
      text: text,
      senderTs: senderTs,
      error: error is String ? error : null,
    );
  } catch (_) {
    return null;
  }
}

const int _pendingRecordClass = 249;

Uint8List _pendingRecordId(int channel, Uint8List reference) {
  final id = Uint8List(16);
  id[0] = channel;
  id.setRange(1, 13, reference);
  return id;
}

/// An own radio message kept on screen while its Meshkeep radio is absent,
/// persisted so it survives an app restart on a stock radio.
class AbsentRadioMessage {
  const AbsentRadioMessage({
    required this.id,
    required this.radioKey,
    required this.radioName,
    required this.channel,
    required this.text,
    required this.senderTs,
    required this.received,
    required this.state,
    required this.heldRadio,
    required this.own,
  });

  final MessageId id;
  final String radioKey;
  final String radioName;
  final int channel;
  final String text;
  final int senderTs;
  final int received;
  final OutboxState? state;
  final String? heldRadio;
  final bool own;

  ViewItem get item => ViewItem(
    kind: ViewItemKind.message,
    id: id,
    text: text,
    senderTs: senderTs,
    received: received,
    state: state,
  );
}

Map<String, Object?> absentMessageToJson(AbsentRadioMessage m) => {
  'id': {
    'p': hexOf(m.id.senderPrefix),
    'e': m.id.senderEpoch,
    's': m.id.sequence,
    'd': hexOf(m.id.digest),
  },
  'radioKey': m.radioKey,
  'radioName': m.radioName,
  'channel': m.channel,
  'text': m.text,
  'senderTs': m.senderTs,
  'received': m.received,
  'state': m.state == null
      ? null
      : {
          'kind': m.state!.kind.index,
          'storedDepots': m.state!.storedDepots,
          'expired': m.state!.expired,
        },
  'heldRadio': m.heldRadio,
  'own': m.own,
};

AbsentRadioMessage? absentMessageFromJson(Object? json) {
  if (json is! Map) return null;
  final id = json['id'];
  final radioKey = json['radioKey'];
  final radioName = json['radioName'];
  final channel = json['channel'];
  final text = json['text'];
  final senderTs = json['senderTs'];
  final received = json['received'];
  final state = json['state'];
  final heldRadio = json['heldRadio'];
  final own = json['own'];
  if (id is! Map ||
      radioKey is! String ||
      radioName is! String ||
      channel is! int ||
      text is! String ||
      senderTs is! int ||
      received is! int) {
    return null;
  }
  final p = id['p'];
  final e = id['e'];
  final s = id['s'];
  final d = id['d'];
  if (p is! String ||
      p.length != 8 ||
      e is! int ||
      s is! int ||
      d is! String ||
      d.length != 16) {
    return null;
  }
  OutboxState? st;
  if (state is Map) {
    final k = state['kind'];
    final depots = state['storedDepots'];
    final expired = state['expired'];
    if (k is! int ||
        k < 0 ||
        k >= OutboxStateKind.values.length ||
        depots is! int ||
        expired is! bool) {
      return null;
    }
    st = OutboxState(
      kind: OutboxStateKind.values[k],
      storedDepots: depots,
      expired: expired,
    );
  }
  try {
    return AbsentRadioMessage(
      id: MessageId(
        senderPrefix: _unhex(p),
        senderEpoch: e,
        sequence: s,
        digest: _unhex(d),
      ),
      radioKey: radioKey,
      radioName: radioName,
      channel: channel,
      text: text,
      senderTs: senderTs,
      received: received,
      state: st,
      heldRadio: heldRadio is String ? heldRadio : null,
      own: own is bool && own,
    );
  } catch (_) {
    return null;
  }
}

const int _absentRecordClass = 248;

Uint8List _absentRecordId(int channel) {
  final id = Uint8List(16);
  id[0] = channel;
  return id;
}

Uint8List _absentBytes(List<AbsentRadioMessage> list) => Uint8List.fromList(
  utf8.encode(jsonEncode([for (final m in list) absentMessageToJson(m)])),
);

List<AbsentRadioMessage> _absentFromBytes(List<int> bytes) {
  try {
    final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
    if (decoded is! List) return const [];
    return [for (final e in decoded) ?absentMessageFromJson(e)];
  } catch (_) {
    return const [];
  }
}

/// Where a radio's cursor and the channel history effects it commits with
/// live. Each write completes only once durable.
abstract class RadioCursorStore {
  /// The stored cursor for [radioKey], or null when there is none.
  Future<RadioCursor?> loadCursor(String radioKey);

  /// Stores [cursor] for [radioKey] and appends [effects] to [channel]'s
  /// history in the same durable step.
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  });

  /// The history effects stored for [channel] on [radioKey], oldest first.
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  });

  /// The cursor and [channel]'s history from one atomic snapshot.
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  });

  /// Removes [channel]'s stored history for [radioKey], keeping the cursor
  /// and other channels' history.
  Future<void> pruneHistory({required String radioKey, required int channel});

  /// Every unconfirmed Send stored for [channel], across radios, oldest
  /// first.
  Future<List<PendingRadioSend>> loadPendingSends({required int channel});

  /// Stores or replaces one unconfirmed Send.
  Future<void> savePendingSend(PendingRadioSend send);

  /// Removes one unconfirmed Send once the radio took it or it was handled.
  Future<void> removePendingSend({
    required String radioKey,
    required int channel,
    required Uint8List reference,
  });

  /// Removes every unconfirmed Send of [channel].
  Future<void> removePendingForChannel(int channel);

  /// Own messages of [channel] kept for absent radio display.
  Future<List<AbsentRadioMessage>> loadAbsentRadioMessages({
    required int channel,
  });

  /// Replaces the kept messages of [channel].
  Future<void> saveAbsentRadioMessages({
    required int channel,
    required List<AbsentRadioMessage> messages,
  });

  /// Removes every kept message of [channel].
  Future<void> removeAbsentRadioMessagesForChannel(int channel);
}

/// In-memory [RadioCursorStore]: the fallback when no durable home is wired,
/// and the shape the tests fake.
class MemoryRadioCursorStore implements RadioCursorStore {
  final Map<String, RadioCursor> _cursors = {};
  final Map<String, Map<int, List<HistoryEntry>>> _history = {};
  final Map<String, PendingRadioSend> _pending = {};
  final Map<int, List<AbsentRadioMessage>> _absent = {};

  String _pendingKey(String radioKey, int channel, List<int> reference) =>
      '$radioKey:$channel:${hexOf(reference)}';

  @override
  Future<RadioCursor?> loadCursor(String radioKey) async => _cursors[radioKey];

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    if (channel != null && effects.isNotEmpty) {
      _history
          .putIfAbsent(radioKey, () => {})
          .putIfAbsent(channel, () => [])
          .addAll(effects);
    }
    _cursors[radioKey] = cursor;
  }

  @override
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  }) async => List.of(_history[radioKey]?[channel] ?? const []);

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async => RadioHistorySnapshot(
    cursor: _cursors[radioKey],
    history: List.of(_history[radioKey]?[channel] ?? const []),
  );

  @override
  Future<void> pruneHistory({
    required String radioKey,
    required int channel,
  }) async {
    _history[radioKey]?.remove(channel);
    _pending.removeWhere(
      (_, s) => s.radioKey == radioKey && s.channel == channel,
    );
  }

  @override
  Future<List<PendingRadioSend>> loadPendingSends({
    required int channel,
  }) async {
    final out = [
      for (final s in _pending.values)
        if (s.channel == channel) s,
    ];
    out.sort((a, b) => a.senderTs.compareTo(b.senderTs));
    return out;
  }

  @override
  Future<void> savePendingSend(PendingRadioSend send) async {
    _pending[_pendingKey(send.radioKey, send.channel, send.reference)] = send;
  }

  @override
  Future<void> removePendingSend({
    required String radioKey,
    required int channel,
    required Uint8List reference,
  }) async {
    _pending.remove(_pendingKey(radioKey, channel, reference));
  }

  @override
  Future<void> removePendingForChannel(int channel) async {
    _pending.removeWhere((_, s) => s.channel == channel);
  }

  @override
  Future<List<AbsentRadioMessage>> loadAbsentRadioMessages({
    required int channel,
  }) async => List.of(_absent[channel] ?? const []);

  @override
  Future<void> saveAbsentRadioMessages({
    required int channel,
    required List<AbsentRadioMessage> messages,
  }) async {
    _absent[channel] = List.of(messages);
  }

  @override
  Future<void> removeAbsentRadioMessagesForChannel(int channel) async {
    _absent.remove(channel);
  }
}

/// The native store: one `ChannelStore` directory per radio public key,
/// with the cursor and history effects committed as one log entry.
class BridgeRadioCursorStore implements RadioCursorStore {
  BridgeRadioCursorStore(this._basePath);

  final String _basePath;
  final Map<String, Future<ChannelStore>> _stores = {};
  Future<ChannelStore>? _pendingStore;
  Future<ChannelStore>? _absentStore;

  Future<ChannelStore> _store(String radioKey) => _stores.putIfAbsent(
    radioKey,
    () => ChannelStore.open(path: '$_basePath/$radioKey'),
  );

  Future<ChannelStore> get _pending =>
      _pendingStore ??= ChannelStore.open(path: '$_basePath-pending');

  Future<ChannelStore> get _absent =>
      _absentStore ??= ChannelStore.open(path: '$_basePath-absent');

  static RadioCursor _cursor(RadioCursorRecord rec) => RadioCursor(
    journalId: rec.journalId,
    nextSequence: rec.nextSequence,
    listKnown: rec.listKnown,
    channels: {for (final c in rec.channels) c.hash: c.name},
  );

  @override
  Future<RadioCursor?> loadCursor(String radioKey) async {
    final rec = await (await _store(radioKey)).loadRadioCursor();
    return rec == null ? null : _cursor(rec);
  }

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    final store = await _store(radioKey);
    await store.commitRadio(
      cursor: RadioCursorRecord(
        journalId: cursor.journalId,
        nextSequence: cursor.nextSequence,
        listKnown: cursor.listKnown,
        channels: [
          for (final e in cursor.channels.entries)
            RadioChannelRecord(hash: e.key, name: e.value),
        ],
      ),
      channel: channel,
      effects: effects,
    );
  }

  @override
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  }) async => (await _store(radioKey)).loadRadioHistory(channel: channel);

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async {
    final snap = await (await _store(
      radioKey,
    )).loadRadioSnapshot(channel: channel);
    return RadioHistorySnapshot(
      cursor: snap.cursor == null ? null : _cursor(snap.cursor!),
      history: snap.history,
    );
  }

  @override
  Future<void> pruneHistory({
    required String radioKey,
    required int channel,
  }) async {
    await (await _store(radioKey)).pruneRadioChannel(channel: channel);
    final store = await _pending;
    final records = await store.loadRecords();
    for (final r in records) {
      if (r.key.class_ != _pendingRecordClass || r.key.id[0] != channel) {
        continue;
      }
      final s = pendingSendFromJson(
        jsonDecode(utf8.decode(r.value, allowMalformed: true)),
      );
      if (s != null && s.radioKey == radioKey) {
        await store.writeRecord(key: r.key, value: Uint8List(0));
      }
    }
  }

  @override
  Future<List<PendingRadioSend>> loadPendingSends({
    required int channel,
  }) async {
    final store = await _pending;
    final out = <PendingRadioSend>[];
    for (final r in await store.loadRecords()) {
      if (r.key.class_ != _pendingRecordClass || r.key.id[0] != channel) {
        continue;
      }
      try {
        final s = pendingSendFromJson(
          jsonDecode(utf8.decode(r.value, allowMalformed: true)),
        );
        if (s != null && s.channel == channel) out.add(s);
      } catch (_) {
        // A damaged pending record is left out.
      }
    }
    out.sort((a, b) => a.senderTs.compareTo(b.senderTs));
    return out;
  }

  @override
  Future<void> savePendingSend(PendingRadioSend send) async {
    final store = await _pending;
    await store.writeRecord(
      key: RecordKey(
        class_: _pendingRecordClass,
        id: _pendingRecordId(send.channel, send.reference),
      ),
      value: _pendingBytes(send),
    );
  }

  @override
  Future<void> removePendingSend({
    required String radioKey,
    required int channel,
    required Uint8List reference,
  }) async {
    final store = await _pending;
    await store.writeRecord(
      key: RecordKey(
        class_: _pendingRecordClass,
        id: _pendingRecordId(channel, reference),
      ),
      value: Uint8List(0),
    );
  }

  @override
  Future<void> removePendingForChannel(int channel) async {
    final store = await _pending;
    for (final r in await store.loadRecords()) {
      if (r.key.class_ == _pendingRecordClass && r.key.id[0] == channel) {
        await store.writeRecord(key: r.key, value: Uint8List(0));
      }
    }
  }

  @override
  Future<List<AbsentRadioMessage>> loadAbsentRadioMessages({
    required int channel,
  }) async {
    final store = await _absent;
    for (final r in await store.loadRecords()) {
      if (r.key.class_ == _absentRecordClass && r.key.id[0] == channel) {
        return _absentFromBytes(r.value);
      }
    }
    return const [];
  }

  @override
  Future<void> saveAbsentRadioMessages({
    required int channel,
    required List<AbsentRadioMessage> messages,
  }) async {
    final store = await _absent;
    await store.writeRecord(
      key: RecordKey(class_: _absentRecordClass, id: _absentRecordId(channel)),
      value: messages.isEmpty ? Uint8List(0) : _absentBytes(messages),
    );
  }

  @override
  Future<void> removeAbsentRadioMessagesForChannel(int channel) async {
    final store = await _absent;
    await store.writeRecord(
      key: RecordKey(class_: _absentRecordClass, id: _absentRecordId(channel)),
      value: Uint8List(0),
    );
  }
}
