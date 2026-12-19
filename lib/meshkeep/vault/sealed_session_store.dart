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
      SealedRadioCursorStore(vault, storage);
}

/// The web store for radio cursors and history: one sealed row per commit,
/// written once so the cursor and effects become durable together.
class SealedRadioCursorStore implements RadioCursorStore {
  SealedRadioCursorStore(this.vault, this.storage);

  final Vault vault;
  final VaultStorage storage;

  String _bucket(String radioKey) => 'radio-$radioKey';

  Future<List<Map<String, Object?>>> _rows(String radioKey) async {
    final all = await storage.all(_bucket(radioKey));
    final keys = all.keys.toList()..sort();
    final out = <Map<String, Object?>>[];
    for (final k in keys) {
      try {
        final j = jsonDecode(utf8.decode(vault.open(all[k]!)));
        if (j is Map) out.add(Map<String, Object?>.from(j));
      } on VaultLocked {
        rethrow;
      } on Object {
        // A damaged row is skipped, as other stores skip a damaged entry.
      }
    }
    return out;
  }

  @override
  Future<RadioCursor?> loadCursor(String radioKey) async {
    final rows = await _rows(radioKey);
    if (rows.isEmpty) return null;
    final c = rows.last['cursor'];
    if (c is! Map) return null;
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
      journalId: c['journalId'] as int,
      nextSequence: c['nextSequence'] as int,
      listKnown: c['listKnown'] as bool? ?? false,
      channels: chans,
    );
  }

  @override
  Future<void> commit({
    required String radioKey,
    required RadioCursor cursor,
    int? channel,
    List<HistoryEntry> effects = const [],
  }) async {
    final bucket = _bucket(radioKey);
    final all = await storage.all(bucket);
    final next = all.keys.map(int.parse).fold<int>(-1, _max) + 1;
    final value = {
      'cursor': {
        'journalId': cursor.journalId,
        'nextSequence': cursor.nextSequence,
        'listKnown': cursor.listKnown,
        'channels': [
          for (final e in cursor.channels.entries)
            {'hash': e.key, 'name': e.value},
        ],
      },
      'channel': ?channel,
      'effects': [for (final e in effects) _entryJson(e)],
    };
    await storage.put(
      bucket,
      _rowKey(next),
      vault.seal(_utf8(jsonEncode(value))),
    );
  }

  @override
  Future<List<HistoryEntry>> loadHistory({
    required String radioKey,
    required int channel,
  }) async {
    final out = <HistoryEntry>[];
    for (final row in await _rows(radioKey)) {
      if (row['channel'] != channel) continue;
      final effects = row['effects'];
      if (effects is! List) continue;
      for (final e in effects) {
        if (e is! Map) continue;
        final entry = _entryFrom(Map<String, Object?>.from(e));
        if (entry != null) out.add(entry);
      }
    }
    return out;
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
