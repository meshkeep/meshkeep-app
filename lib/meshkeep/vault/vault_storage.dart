// Meshkeep: the byte store under the web console's vault. Values are always
// sealed before they get here. The browser's is IndexedDB (vault_idb_web.dart);
// tests use [MemVaultStorage].

import 'dart:typed_data';

abstract class VaultStorage {
  Future<Uint8List?> get(String bucket, String key);
  Future<void> put(String bucket, String key, Uint8List value);
  Future<void> delete(String bucket, String key);

  /// Applies every put and delete in [bucket] in one durable step.
  Future<void> batch(
    String bucket, {
    Map<String, Uint8List> puts = const {},
    Set<String> deletes = const {},
  });

  /// Every key and value in [bucket].
  Future<Map<String, Uint8List>> all(String bucket);

  Future<List<String>> buckets();

  /// Removes everything this app keeps.
  Future<void> clear();
}

/// In memory: the fake the tests use in place of IndexedDB.
class MemVaultStorage implements VaultStorage {
  final Map<String, Map<String, Uint8List>> _data = {};

  @override
  Future<Uint8List?> get(String bucket, String key) async {
    final v = _data[bucket]?[key];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<void> put(String bucket, String key, Uint8List value) async {
    (_data[bucket] ??= {})[key] = Uint8List.fromList(value);
  }

  @override
  Future<void> delete(String bucket, String key) async {
    _data[bucket]?.remove(key);
  }

  @override
  Future<void> batch(
    String bucket, {
    Map<String, Uint8List> puts = const {},
    Set<String> deletes = const {},
  }) async {
    final b = _data[bucket] ??= {};
    for (final k in deletes) {
      b.remove(k);
    }
    for (final e in puts.entries) {
      b[e.key] = Uint8List.fromList(e.value);
    }
  }

  @override
  Future<Map<String, Uint8List>> all(String bucket) async => {
    for (final e in (_data[bucket] ?? const <String, Uint8List>{}).entries)
      e.key: Uint8List.fromList(e.value),
  };

  @override
  Future<List<String>> buckets() async => _data.keys.toList();

  @override
  Future<void> clear() async => _data.clear();

  /// Every bucket name, key and value as stored: what a disk scan would see.
  List<List<int>> dump() => [
    for (final b in _data.entries)
      for (final r in b.value.entries) ...[
        b.key.codeUnits,
        r.key.codeUnits,
        r.value,
      ],
  ];
}
