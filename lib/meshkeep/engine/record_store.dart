// Meshkeep: durable storage for one channel's records and message history.

import 'dart:typed_data';

import '../bridge/api/member.dart';
import '../bridge/api/store.dart';

/// Where one channel's records and history live, for one radio identity.
/// Each write completes only once it is durable; that completion is what
/// the engine acknowledges to the core.
abstract class MeshkeepRecordStore {
  /// Every stored record.
  Future<Map<RecordKey, Uint8List>> loadRecords();

  /// Stores [value] under [key], replacing any; an empty value deletes it.
  /// Throws if the record is not durable.
  Future<void> writeRecord(RecordKey key, Uint8List value);

  /// Appends one history entry. Throws if it is not durable.
  Future<void> appendHistory(HistoryEntry entry);

  /// The history, oldest first.
  Future<List<HistoryEntry>> loadHistory();
}

/// The store the app uses: a directory written by the Rust bridge, which
/// syncs each file and its directory before returning.
class BridgeRecordStore implements MeshkeepRecordStore {
  BridgeRecordStore._(this._store);

  final ChannelStore _store;

  /// Opens (and durably creates) the directory at [path]. Use one directory
  /// per radio identity and channel.
  static Future<BridgeRecordStore> open(String path) async =>
      BridgeRecordStore._(await ChannelStore.open(path: path));

  @override
  Future<Map<RecordKey, Uint8List>> loadRecords() async => {
    for (final r in await _store.loadRecords()) r.key: r.value,
  };

  @override
  Future<void> writeRecord(RecordKey key, Uint8List value) =>
      _store.writeRecord(key: key, value: value);

  @override
  Future<void> appendHistory(HistoryEntry entry) =>
      _store.appendHistory(entry: entry);

  @override
  Future<List<HistoryEntry>> loadHistory() => _store.loadHistory();

  void dispose() => _store.dispose();
}
