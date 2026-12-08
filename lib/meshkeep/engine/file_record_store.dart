// Meshkeep: records as files, one per key, in a directory per channel and
// radio. Not for the web build.

import 'dart:io';
import 'dart:typed_data';

import '../bridge/api/member.dart';
import 'record_store.dart';

class FileRecordStore implements MeshkeepRecordStore {
  FileRecordStore(this.directory);

  final Directory directory;

  @override
  Future<Map<RecordKey, Uint8List>> loadAll() async {
    final out = <RecordKey, Uint8List>{};
    if (!await directory.exists()) return out;
    await for (final e in directory.list()) {
      if (e is! File) continue;
      final key = recordKeyFromFileName(e.uri.pathSegments.last);
      if (key == null) continue;
      out[key] = await e.readAsBytes();
    }
    return out;
  }

  @override
  Future<void> write(RecordKey key, Uint8List value) async {
    await directory.create(recursive: true);
    final path = '${directory.path}/${recordFileName(key)}';
    if (value.isEmpty) {
      final f = File(path);
      if (await f.exists()) await f.delete();
      return;
    }
    // Written and flushed aside, then renamed over the old one, so a power
    // cut leaves the old record or the new one.
    final tmp = File('$path.tmp');
    await tmp.writeAsBytes(value, flush: true);
    await tmp.rename(path);
  }
}
