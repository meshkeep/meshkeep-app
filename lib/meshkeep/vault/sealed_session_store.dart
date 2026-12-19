// Meshkeep: what the channel keeps in the web build (the invite, the results
// log and the engine's records), every value sealed under the vault key.

import 'dart:convert';
import 'dart:typed_data';

import '../bridge/api/member.dart';
import '../bridge/api/store.dart';
import '../bridge/api/types.dart';
import '../engine/record_store.dart';
import '../radio/radio_cursor_store.dart';
import '../ui/session_store.dart';
import '../util/hex.dart';
import 'vault.dart';
import 'vault_storage.dart';

const String _session = 'session';
const String _log = 'log';

/// A stored row's key: its number, padded so keys sort in order.
String _rowKey(int n) => n.toString().padLeft(12, '0');

Uint8List _unhex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

class SealedSessionStore implements MeshkeepSessionStore {
  SealedSessionStore(this.vault, this.storage, {int Function()? historyKept})
    : _historyKept = historyKept ?? historyEntriesKept;

  final Vault vault;
  final VaultStorage storage;
  final int Function() _historyKept;

  /// Log appends run one after another, each row under its own key.
  Future<void> _logTail = Future.value();
  int? _logNext;

  Future<String?> _text(String key) async {
    final v = await storage.get(_session, key);
    return v == null ? null : utf8.decode(vault.open(v));
  }

  Future<void> _put(String key, String text) async =>
      storage.put(_session, key, vault.seal(_utf8(text)));

  @override
  Future<String?> loadInvite() async {
    final t = (await _text('invite'))?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  @override
  Future<void> saveInvite(String text) => _put('invite', text);

  @override
  Future<void> clear() async {
    for (final b in await storage.buckets()) {
      if (b == _session ||
          b == _log ||
          b.startsWith('rec-') ||
          b.startsWith('hist-') ||
          b.startsWith('radio-')) {
        for (final k in (await storage.all(b)).keys) {
          await storage.delete(b, k);
        }
      }
    }
    _logNext = null;
  }

  /// Rows from the single value older builds kept, then one value per row.
  @override
  Future<List<String>> loadLog() async {
    final old = await _text('log');
    final rows = await storage.all(_log);
    final keys = rows.keys.toList()..sort();
    return [
      ...?old?.split('\n'),
      for (final k in keys) utf8.decode(vault.open(rows[k]!)),
    ].where((l) => l.isNotEmpty).toList();
  }

  @override
  Future<void> appendLog(String line) {
    final done = _logTail.then((_) => _appendLog(line));
    _logTail = done.catchError((Object _) {});
    return done;
  }

  Future<void> _appendLog(String line) async {
    final n =
        _logNext ??
        (await storage.all(_log)).keys.map(int.parse).fold<int>(-1, _max) + 1;
    await storage.put(_log, _rowKey(n), vault.seal(_utf8(line)));
    _logNext = n + 1;
  }

  @override
  Future<MeshkeepRecordStore> openRecords(String name) async =>
      SealedRecordStore(vault, storage, name, _historyKept());

  @override
  Future<RadioCursorStore> openRadioStore() async =>
      SealedRadioCursorStore(vault, storage, keep: _historyKept());
}

class _RadioMeta {
  const _RadioMeta(this.cursor, this.next);

  final RadioCursor? cursor;
  final Map<int, int> next;
}

/// The web store for radio cursors and history: a single cursor row updated
/// with the event's history row in one batch, and at most `keep` history rows
/// per channel, so cursor reads and commits stay constant time.
class SealedRadioCursorStore implements RadioCursorStore {
  SealedRadioCursorStore(this.vault, this.storage, {required int keep})
    : _keep = keep;

  final Vault vault;
  final VaultStorage storage;
  final int _keep;

  static const String _metaKey = 'm';
  static const String _pendingBucket = 'radio-pending';
  static const String _absentBucket = 'radio-absent';

  String _bucket(String radioKey) => 'radio-$radioKey';
  String _histPrefix(int channel) => 'h-$channel-';
  String _pendingKey(int channel, Uint8List reference) =>
      '$channel-${hexOf(reference)}';

  static Map<String, Object?> _cursorJson(RadioCursor c) => {
    'journalId': c.journalId,
    'nextSequence': c.nextSequence,
    'listKnown': c.listKnown,
    'channels': [
      for (final e in c.channels.entries) {'hash': e.key, 'name': e.value},
    ],
  };

  static RadioCursor? _cursorFromJson(Object? c) {
    if (c is! Map) return null;
    final j = c['journalId'];
    final n = c['nextSequence'];
    if (j is! int || n is! int) return null;
    final chans = <int, String>{};
    final list = c['channels'];
    if (list is List) {
      for (final e in list) {
        if (e is Map && e['hash'] is int && e['name'] is String) {
          chans[e['hash'] as int] = e['name'] as String;
        }
      }
    }
    return RadioCursor(
      journalId: j,
      nextSequence: n,
      listKnown: c['listKnown'] as bool? ?? false,
      channels: chans,
    );
  }

  _RadioMeta _metaFromRaw(Uint8List? raw) {
    if (raw == null) return const _RadioMeta(null, {});
    try {
      final j = jsonDecode(utf8.decode(vault.open(raw)));
      if (j is! Map) return const _RadioMeta(null, {});
      final next = <int, int>{};
      final n = j['next'];
      if (n is Map) {
        for (final e in n.entries) {
          final ch = int.tryParse('${e.key}');
          if (ch != null && e.value is int) next[ch] = e.value as int;
        }
      }
      return _RadioMeta(_cursorFromJson(j['cursor']), next);
    } on VaultLocked {
      rethrow;
    } on Object {
      // A damaged row is skipped, as other stores skip a damaged entry.
      return const _RadioMeta(null, {});
    }
  }

  Future<_RadioMeta> _readMeta(String bucket) async =>
      _metaFromRaw(await storage.get(bucket, _metaKey));

  @override
  Future<RadioCursor?> loadCursor(String radioKey) async =>
      (await _readMeta(_bucket(radioKey))).cursor;

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    final bucket = _bucket(radioKey);
    final meta = await _readMeta(bucket);
    final next = Map<int, int>.of(meta.next);
    final puts = <String, Uint8List>{};
    final deletes = <String>{};
    if (effects.isNotEmpty && channel != null && _keep > 0) {
      final n = next[channel] ?? 0;
      next[channel] = n + 1;
      puts['${_histPrefix(channel)}${_rowKey(n)}'] = vault.seal(
        _utf8(jsonEncode([for (final e in effects) _entryJson(e)])),
      );
      if (n >= _keep) {
        deletes.add('${_histPrefix(channel)}${_rowKey(n - _keep)}');
      }
    }
    puts[_metaKey] = vault.seal(
      _utf8(
        jsonEncode({
          'cursor': _cursorJson(cursor),
          'next': {for (final e in next.entries) '${e.key}': e.value},
        }),
      ),
    );
    await storage.batch(bucket, puts: puts, deletes: deletes);
  }

  RadioHistorySnapshot _snapshotFromRows(
    Map<String, Uint8List> rows,
    int channel,
  ) {
    final meta = _metaFromRaw(rows[_metaKey]);
    final prefix = _histPrefix(channel);
    final keys = rows.keys.where((k) => k.startsWith(prefix)).toList()..sort();
    final out = <HistoryEntry>[];
    for (final k in keys) {
      try {
        final j = jsonDecode(utf8.decode(vault.open(rows[k]!)));
        if (j is! List) continue;
        for (final e in j) {
          if (e is! Map) continue;
          final entry = _entryFrom(Map<String, Object?>.from(e));
          if (entry != null) out.add(entry);
        }
      } on VaultLocked {
        rethrow;
      } on Object {
        continue;
      }
    }
    if (out.length > _keep) out.removeRange(0, out.length - _keep);
    return RadioHistorySnapshot(cursor: meta.cursor, history: out);
  }

  @override
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  }) async {
    final rows = await storage.all(_bucket(radioKey));
    return _snapshotFromRows(rows, channel).history;
  }

  @override
  Future<RadioHistorySnapshot> loadSnapshot({
    required String radioKey,
    required int channel,
  }) async {
    final rows = await storage.all(_bucket(radioKey));
    return _snapshotFromRows(rows, channel);
  }

  @override
  Future<void> pruneHistory({
    required String radioKey,
    required int channel,
  }) async {
    final bucket = _bucket(radioKey);
    final rows = await storage.all(bucket);
    final prefix = _histPrefix(channel);
    final deletes = rows.keys.where((k) => k.startsWith(prefix)).toSet();
    final meta = _metaFromRaw(rows[_metaKey]);
    final next = Map<int, int>.of(meta.next)..remove(channel);
    final puts = <String, Uint8List>{
      _metaKey: vault.seal(
        _utf8(
          jsonEncode({
            'cursor': meta.cursor == null ? null : _cursorJson(meta.cursor!),
            'next': {for (final e in next.entries) '${e.key}': e.value},
          }),
        ),
      ),
    };
    if (deletes.isEmpty &&
        !meta.next.containsKey(channel) &&
        rows.containsKey(_metaKey)) {
      return;
    }
    await storage.batch(bucket, puts: puts, deletes: deletes);
    final pendingRows = await storage.all(_pendingBucket);
    for (final e in pendingRows.entries) {
      try {
        final p = pendingSendFromJson(
          jsonDecode(utf8.decode(vault.open(e.value))),
        );
        if (p != null && p.channel == channel && p.radioKey == radioKey) {
          await storage.delete(_pendingBucket, e.key);
        }
      } on Object {
        continue;
      }
    }
  }

  @override
  Future<List<PendingRadioSend>> loadPendingSends({
    required int channel,
  }) async {
    final rows = await storage.all(_pendingBucket);
    final out = <PendingRadioSend>[];
    final prefix = '$channel-';
    for (final e in rows.entries) {
      if (!e.key.startsWith(prefix)) continue;
      try {
        final p = pendingSendFromJson(
          jsonDecode(utf8.decode(vault.open(e.value))),
        );
        if (p != null && p.channel == channel) out.add(p);
      } on VaultLocked {
        rethrow;
      } on Object {
        continue;
      }
    }
    out.sort((a, b) => a.senderTs.compareTo(b.senderTs));
    return out;
  }

  @override
  Future<void> savePendingSend(PendingRadioSend send) async {
    await storage.put(
      _pendingBucket,
      _pendingKey(send.channel, send.reference),
      vault.seal(_utf8(jsonEncode(pendingSendToJson(send)))),
    );
  }

  @override
  Future<void> removePendingSend({
    required String radioKey,
    required int channel,
    required Uint8List reference,
  }) async {
    await storage.delete(_pendingBucket, _pendingKey(channel, reference));
  }

  @override
  Future<void> removePendingForChannel(int channel) async {
    final rows = await storage.all(_pendingBucket);
    final prefix = '$channel-';
    for (final k in rows.keys.where((k) => k.startsWith(prefix))) {
      await storage.delete(_pendingBucket, k);
    }
  }

  @override
  Future<List<AbsentRadioMessage>> loadAbsentRadioMessages({
    required int channel,
  }) async {
    final raw = await storage.get(_absentBucket, '$channel');
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(utf8.decode(vault.open(raw)));
      if (decoded is! List) return const [];
      return [for (final e in decoded) ?absentMessageFromJson(e)];
    } on VaultLocked {
      rethrow;
    } on Object {
      return const [];
    }
  }

  @override
  Future<void> saveAbsentRadioMessages({
    required int channel,
    required List<AbsentRadioMessage> messages,
  }) async {
    if (messages.isEmpty) {
      await storage.delete(_absentBucket, '$channel');
      return;
    }
    await storage.put(
      _absentBucket,
      '$channel',
      vault.seal(
        _utf8(jsonEncode([for (final m in messages) absentMessageToJson(m)])),
      ),
    );
  }

  @override
  Future<void> removeAbsentRadioMessagesForChannel(int channel) async {
    await storage.delete(_absentBucket, '$channel');
  }
}

/// One channel's records and history: a sealed value per record, and one per
/// history entry under an increasing number.
class SealedRecordStore implements MeshkeepRecordStore {
  SealedRecordStore(this.vault, this.storage, String name, this.keep)
    : _rec = 'rec-$name',
      _hist = 'hist-$name';

  final Vault vault;
  final VaultStorage storage;
  final int keep;
  final String _rec;
  final String _hist;
  int? _next;

  String _recKey(RecordKey k) => '${k.class_}-${hexOf(k.id)}';

  @override
  Future<Map<RecordKey, Uint8List>> loadRecords() async {
    final out = <RecordKey, Uint8List>{};
    for (final e in (await storage.all(_rec)).entries) {
      final parts = e.key.split('-');
      out[RecordKey(class_: int.parse(parts[0]), id: _unhex(parts[1]))] = vault
          .open(e.value);
    }
    return out;
  }

  @override
  Future<void> writeRecord(RecordKey key, Uint8List value) async {
    if (value.isEmpty) {
      await storage.delete(_rec, _recKey(key));
    } else {
      await storage.put(_rec, _recKey(key), vault.seal(value));
    }
  }

  @override
  Future<void> appendHistory(HistoryEntry entry) async {
    final next =
        _next ??
        ((await storage.all(_hist)).keys.map(int.parse).fold<int>(-1, _max) +
            1);
    _next = next + 1;
    await storage.put(
      _hist,
      _rowKey(next),
      vault.seal(_utf8(jsonEncode(_entryJson(entry)))),
    );
    final old = next - keep;
    if (old >= 0) await storage.delete(_hist, _rowKey(old));
  }

  /// Entries that do not open or parse, or come from a newer build, are
  /// skipped, as the native store does.
  @override
  Future<List<HistoryEntry>> loadHistory() async {
    final all = await storage.all(_hist);
    final keys = all.keys.toList()..sort();
    final out = <HistoryEntry>[];
    for (final k in keys) {
      final HistoryEntry? e;
      try {
        e = _entryFrom(jsonDecode(utf8.decode(vault.open(all[k]!))) as Map);
      } on Object {
        continue;
      }
      if (e != null) out.add(e);
    }
    return out;
  }
}

int _max(int a, int b) => a > b ? a : b;

// Stored codes, fixed: reordering the Dart enums must not change them. They
// are the enum indexes earlier builds stored, and the codes the native store
// uses for states.
const Map<HistoryKind, int> _kindCode = {
  HistoryKind.heard: 0,
  HistoryKind.own: 1,
  HistoryKind.state: 2,
  HistoryKind.message: 3,
};

const Map<OutboxStateKind, int> _stateCode = {
  OutboxStateKind.queued: 0,
  OutboxStateKind.sent: 1,
  OutboxStateKind.waiting: 2,
  OutboxStateKind.checking: 3,
  OutboxStateKind.held: 4,
  OutboxStateKind.stored: 5,
  OutboxStateKind.retired: 6,
  OutboxStateKind.discarded: 7,
};

K? _byCode<K>(Map<K, int> codes, Object? code) {
  for (final e in codes.entries) {
    if (e.value == code) return e.key;
  }
  return null;
}

Map<String, Object?> _entryJson(HistoryEntry e) => {
  'kind': _kindCode[e.kind],
  if (e.payload != null) 'payload': hexOf(e.payload!),
  if (e.received != null) 'received': e.received,
  if (e.message != null)
    'message': {
      'prefix': hexOf(e.message!.senderPrefix),
      'epoch': e.message!.senderEpoch,
      'seq': e.message!.sequence,
      'digest': hexOf(e.message!.digest),
    },
  if (e.senderTs != null) 'senderTs': e.senderTs,
  if (e.reference != null) 'reference': hexOf(e.reference!),
  if (e.text != null) 'text': e.text,
  if (e.state != null)
    'state': {
      'kind': _stateCode[e.state!.kind],
      'storedDepots': e.state!.storedDepots,
      'expired': e.state!.expired,
    },
};

/// The entry, or null when it holds a code this build does not know.
HistoryEntry? _entryFrom(Map j) {
  final m = j['message'] as Map?;
  final s = j['state'] as Map?;
  final kind = _byCode(_kindCode, j['kind']);
  final state = s == null ? null : _byCode(_stateCode, s['kind']);
  if (kind == null || (s != null && state == null)) return null;
  return HistoryEntry(
    kind: kind,
    payload: j['payload'] == null ? null : _unhex(j['payload'] as String),
    received: j['received'] as int?,
    message: m == null
        ? null
        : MessageId(
            senderPrefix: _unhex(m['prefix'] as String),
            senderEpoch: m['epoch'] as int,
            sequence: m['seq'] as int,
            digest: _unhex(m['digest'] as String),
          ),
    senderTs: j['senderTs'] as int?,
    reference: j['reference'] == null ? null : _unhex(j['reference'] as String),
    text: j['text'] as String?,
    state: s == null
        ? null
        : OutboxState(
            kind: state!,
            storedDepots: s['storedDepots'] as int,
            expired: s['expired'] as bool,
          ),
  );
}
