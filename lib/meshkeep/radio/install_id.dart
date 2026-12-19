// Meshkeep: the install ID and counter that make up a client reference
// (meshkeep-spec#331, companion protocol "Client references"). The 8-byte ID
// comes from the OS CSPRNG once and is kept in the app's database with the
// counter, so every Send on this install gets a fresh 12-byte reference.

import 'dart:async';
import 'dart:math';

import 'dart:typed_data';

import '../../storage/history_store.dart';
import '../util/hex.dart';

/// Key under which the app's history database keeps the 12-byte install
/// record: the 8-byte ID and the 4-byte counter.
const String installIdKey = 'meshkeep_install_id';

/// Where the install record lives. The app uses the history database; tests
/// use [MemoryInstallIdStore].
abstract class InstallIdStore {
  Future<String?> read();
  Future<void> write(String value);
}

/// The app's SQLite history database, or shared preferences on the web.
class HistoryInstallIdStore implements InstallIdStore {
  const HistoryInstallIdStore();

  @override
  Future<String?> read() => HistoryStore.instance.getString(installIdKey);

  @override
  Future<void> write(String value) async {
    final ok = await HistoryStore.instance.setString(installIdKey, value);
    if (!ok) throw StateError('Could not save the install ID');
  }
}

/// In-memory store for tests.
class MemoryInstallIdStore implements InstallIdStore {
  MemoryInstallIdStore([this.value]);

  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String value) async => this.value = value;
}

/// The install ID (8 bytes) and the counter of the next client reference.
class InstallId {
  InstallId({required Uint8List id, int counter = 0, this.store})
    : id = Uint8List.fromList(id),
      counter = counter & 0xffffffff {
    if (this.id.length != 8) {
      throw ArgumentError.value(this.id.length, 'id', 'must be 8 bytes');
    }
  }

  /// The 8 random bytes from the OS.
  final Uint8List id;

  /// Incremented for every Send, to any radio.
  int counter;

  final InstallIdStore? store;
  Future<void> _saves = Future<void>.value();

  /// In memory only, for tests or when no durable store is wired.
  factory InstallId.memory(Uint8List id, {int counter = 0}) =>
      InstallId(id: id, counter: counter);

  /// Loads the stored install ID and counter, or creates them once with
  /// [randomBytes] (the OS CSPRNG by default) and stores them.
  static Future<InstallId> loadOrCreate({
    InstallIdStore? store,
    Uint8List Function(int)? randomBytes,
  }) async {
    final s = store ?? const HistoryInstallIdStore();
    try {
      final raw = await s.read();
      if (raw != null && raw.isNotEmpty) {
        final parsed = _decode(raw);
        if (parsed != null) {
          return InstallId(id: parsed.$1, counter: parsed.$2, store: s);
        }
      }
    } catch (_) {
      // A store that cannot be read starts a fresh ID; the next write tries
      // to keep it.
    }
    final make = randomBytes ?? _osRandom;
    final created = InstallId(id: make(8), counter: 0, store: s);
    try {
      await created.save();
    } catch (_) {
      // The ID still works for this run.
    }
    return created;
  }

  static Uint8List _osRandom(int n) {
    final r = Random.secure();
    return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
  }

  /// The next client reference: ID (8), then the counter (4, little-endian).
  Uint8List nextReference() {
    counter = (counter + 1) & 0xffffffff;
    final out = Uint8List(12);
    out.setRange(0, 8, id);
    out[8] = counter & 0xff;
    out[9] = (counter >> 8) & 0xff;
    out[10] = (counter >> 16) & 0xff;
    out[11] = (counter >> 24) & 0xff;
    unawaited(save().catchError((Object _) {}));
    return out;
  }

  /// Writes the current ID and counter durably to the store.
  Future<void> save() {
    final s = store;
    if (s == null) return Future<void>.value();
    final raw = _encode();
    final done = _saves.then((_) => s.write(raw));
    _saves = done.catchError((Object _) {});
    return done;
  }

  /// Completes once every scheduled save has finished.
  Future<void> flush() => _saves;

  String _encode() {
    final c = counter.toRadixString(16).padLeft(8, '0');
    return '${hexOf(id)}$c';
  }

  static (Uint8List, int)? _decode(String raw) {
    if (raw.length != 24) return null;
    try {
      final id = Uint8List.fromList([
        for (var i = 0; i < 16; i += 2)
          int.parse(raw.substring(i, i + 2), radix: 16),
      ]);
      final counter = int.parse(raw.substring(16), radix: 16);
      return (id, counter & 0xffffffff);
    } catch (_) {
      return null;
    }
  }

  bool sameId(List<int>? reference) {
    if (reference == null || reference.length < 8) return false;
    for (var i = 0; i < 8; i++) {
      if (reference[i] != id[i]) return false;
    }
    return true;
  }
}
