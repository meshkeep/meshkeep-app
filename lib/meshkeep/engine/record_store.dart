// Meshkeep: durable storage for the core's records.

import 'dart:typed_data';

import '../bridge/api/member.dart';

/// Where one channel's records live, for one radio identity. A write
/// completes only once the record is durable; that completion is what the
/// engine acknowledges to the core.
abstract class MeshkeepRecordStore {
  /// Every stored record.
  Future<Map<RecordKey, Uint8List>> loadAll();

  /// Stores [value] under [key], replacing any; an empty value deletes it.
  /// Throws if the record is not durable.
  Future<void> write(RecordKey key, Uint8List value);
}

/// A file name for [key]: class, then the id in hex.
String recordFileName(RecordKey key) =>
    '${key.class_}-${key.id.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';

/// The key [recordFileName] made, or null.
RecordKey? recordKeyFromFileName(String name) {
  final m = RegExp(r'^(\d{1,3})-([0-9a-f]{32})$').firstMatch(name);
  if (m == null) return null;
  final cls = int.parse(m[1]!);
  if (cls > 255) return null;
  final hex = m[2]!;
  return RecordKey(
    class_: cls,
    id: Uint8List.fromList([
      for (var i = 0; i < 32; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]),
  );
}
