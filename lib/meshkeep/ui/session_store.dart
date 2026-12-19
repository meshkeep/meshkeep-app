// Meshkeep: what the channel keeps on the phone: the invite, the results log
// and the engine's records.

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../engine/record_store.dart';
import '../radio/radio_cursor_store.dart';

abstract class MeshkeepSessionStore {
  Future<String?> loadInvite();
  Future<void> saveInvite(String text);

  /// Removes the invite and everything kept for the channel.
  Future<void> clear();

  Future<List<String>> loadLog();
  Future<void> appendLog(String line);

  /// The engine's store for one radio and channel; [name] is
  /// `<radio key hex>-<channel hash hex>`.
  Future<MeshkeepRecordStore> openRecords(String name);

  /// The store for radio cursors and the history committed with them.
  Future<RadioCursorStore> openRadioStore();
}

/// Files under the app's support directory, `meshkeep/`.
class FileSessionStore implements MeshkeepSessionStore {
  FileSessionStore([Future<Directory> Function()? base])
    : _base = base ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _base;

  Future<Directory> _dir() async {
    final b = await _base();
    final d = Directory('${b.path}/meshkeep');
    await d.create(recursive: true);
    return d;
  }

  Future<File> _file(String name) async => File('${(await _dir()).path}/$name');

  @override
  Future<String?> loadInvite() async {
    final f = await _file('invite.txt');
    if (!await f.exists()) return null;
    final t = (await f.readAsString()).trim();
    return t.isEmpty ? null : t;
  }

  @override
  Future<void> saveInvite(String text) async {
    await (await _file('invite.txt')).writeAsString(text, flush: true);
  }

  @override
  Future<void> clear() async {
    final d = await _dir();
    if (await d.exists()) await d.delete(recursive: true);
  }

  @override
  Future<List<String>> loadLog() async {
    final f = await _file('log.csv');
    if (!await f.exists()) return const [];
    return (await f.readAsLines()).where((l) => l.isNotEmpty).toList();
  }

  @override
  Future<void> appendLog(String line) async {
    await (await _file(
      'log.csv',
    )).writeAsString('$line\n', mode: FileMode.append, flush: true);
  }

  @override
  Future<MeshkeepRecordStore> openRecords(String name) async =>
      BridgeRecordStore.open('${(await _dir()).path}/records-$name');

  @override
  Future<RadioCursorStore> openRadioStore() async =>
      BridgeRadioCursorStore('${(await _dir()).path}/radio');
}
