// Meshkeep: what the channel keeps in the web build (the invite, the results
// log and the engine's records), every value sealed under the vault key.

import 'dart:convert';
import 'dart:typed_data';

import '../bridge/api/member.dart';
import '../bridge/api/store.dart';
import '../bridge/api/types.dart';
import '../engine/record_store.dart';
import '../ui/session_store.dart';
import 'vault.dart';
import 'vault_storage.dart';

const String _session = 'session';

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

Uint8List _unhex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
]);

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

class SealedSessionStore implements MeshkeepSessionStore {
  SealedSessionStore(this.vault, this.storage, {int Function()? historyKept})
    : _historyKept = historyKept ?? historyEntriesKept;

  final Vault vault;
  final VaultStorage storage;
  final int Function() _historyKept;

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
      if (b == _session || b.startsWith('rec-') || b.startsWith('hist-')) {
        for (final k in (await storage.all(b)).keys) {
          await storage.delete(b, k);
        }
      }
    }
  }

  @override
  Future<List<String>> loadLog() async {
    final t = await _text('log');
    if (t == null) return const [];
    return t.split('\n').where((l) => l.isNotEmpty).toList();
  }

  @override
  Future<void> appendLog(String line) async {
    final t = await _text('log') ?? '';
    await _put('log', '$t$line\n');
  }

  @override
  Future<MeshkeepRecordStore> openRecords(String name) async =>
      SealedRecordStore(vault, storage, name, _historyKept());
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

  String _recKey(RecordKey k) => '${k.class_}-${_hex(k.id)}';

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
      next.toString().padLeft(12, '0'),
      vault.seal(_utf8(jsonEncode(_entryJson(entry)))),
    );
    final old = next - keep;
    if (old >= 0) await storage.delete(_hist, old.toString().padLeft(12, '0'));
  }

  @override
  Future<List<HistoryEntry>> loadHistory() async {
    final all = await storage.all(_hist);
    final keys = all.keys.toList()..sort();
    return [
      for (final k in keys)
        _entryFrom(jsonDecode(utf8.decode(vault.open(all[k]!))) as Map),
    ];
  }
}

int _max(int a, int b) => a > b ? a : b;

Map<String, Object?> _entryJson(HistoryEntry e) => {
  'kind': e.kind.index,
  if (e.payload != null) 'payload': _hex(e.payload!),
  if (e.received != null) 'received': e.received,
  if (e.message != null)
    'message': {
      'prefix': _hex(e.message!.senderPrefix),
      'epoch': e.message!.senderEpoch,
      'seq': e.message!.sequence,
      'digest': _hex(e.message!.digest),
    },
  if (e.senderTs != null) 'senderTs': e.senderTs,
  if (e.text != null) 'text': e.text,
  if (e.state != null)
    'state': {
      'kind': e.state!.kind.index,
      'storedDepots': e.state!.storedDepots,
      'expired': e.state!.expired,
    },
};

HistoryEntry _entryFrom(Map j) {
  final m = j['message'] as Map?;
  final s = j['state'] as Map?;
  return HistoryEntry(
    kind: HistoryKind.values[j['kind'] as int],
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
            kind: OutboxStateKind.values[s['kind'] as int],
            storedDepots: s['storedDepots'] as int,
            expired: s['expired'] as bool,
          ),
  );
}
