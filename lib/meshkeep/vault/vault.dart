// Meshkeep: the web console's vault (meshkeep-spec docs/web-console.md,
// Secrets). A random 32-byte data key is kept sealed under the console
// passphrase, exactly as a plan file is. Every stored record is then sealed
// under that key (`MKSK`, fresh nonce per write). The key lives in memory
// only; [lock] forgets it.

import 'dart:math';

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge/api/error.dart';
import '../bridge/api/rng.dart';
import '../bridge/api/seal.dart' as core;
import 'vault_storage.dart';

abstract final class VaultText {
  static const String wrong = 'Wrong passphrase.';
  static const String badLength = 'Passphrase must be 8 to 128 bytes.';
  static const String mismatch = 'The passphrases differ.';
  static const String forgotBody =
      'Clears every event on this browser. Exported plan files still open.';
}

/// Why a vault call failed. [message] is one line for the screen.
class VaultException implements Exception {
  const VaultException(this.message);

  final String message;

  @override
  String toString() => message;
}

class VaultLocked implements Exception {
  const VaultLocked();

  @override
  String toString() => 'The vault is locked.';
}

const String _meta = 'vault';
const String _keyRecord = 'key';

class Vault extends ChangeNotifier {
  Vault({required this.storage, required MkRng rng, required Random random})
    : _rng = rng,
      _random = random;

  final VaultStorage storage;
  final MkRng _rng;
  final Random _random;
  Uint8List? _key;

  bool get unlocked => _key != null;

  /// Whether a passphrase has been set on this browser.
  Future<bool> get isSet async => await storage.get(_meta, _keyRecord) != null;

  /// First use: draws the data key and stores it sealed under [passphrase].
  /// Leaves the vault unlocked.
  Future<void> setUp(String passphrase) async {
    final key = Uint8List.fromList([
      for (var i = 0; i < 32; i++) _random.nextInt(256),
    ]);
    try {
      final sealed = core.sealPlan(
        plaintext: key,
        passphrase: passphrase,
        rng: _rng,
      );
      await storage.put(_meta, _keyRecord, sealed);
    } on MkError catch (e) {
      key.fillRange(0, key.length, 0);
      throw VaultException(
        e.code == 'BadPassphraseLength' ? VaultText.badLength : VaultText.wrong,
      );
    } on Object {
      key.fillRange(0, key.length, 0);
      rethrow;
    }
    _key = key;
    notifyListeners();
  }

  /// Opens the data key with [passphrase]. A wrong passphrase, a bad length
  /// and a damaged key all throw the same [VaultException].
  Future<void> unlock(String passphrase) async {
    final sealed = await storage.get(_meta, _keyRecord);
    if (sealed == null) throw const VaultException(VaultText.wrong);
    try {
      _key = core.openPlan(file: sealed, passphrase: passphrase);
    } on MkError {
      throw const VaultException(VaultText.wrong);
    }
    notifyListeners();
  }

  /// Run, in order, before the key is forgotten: stop whatever writes.
  final List<Future<void> Function()> beforeLock = [];

  /// Run after the storage is cleared: drop whatever is held in memory.
  final List<FutureOr<void> Function()> afterForgot = [];

  /// Forgets the key, once [beforeLock] has finished. Stored records stay,
  /// sealed.
  Future<void> lock() async {
    if (_key == null) return;
    for (final f in List.of(beforeLock)) {
      await f();
    }
    final k = _key;
    if (k == null) return;
    k.fillRange(0, k.length, 0);
    _key = null;
    notifyListeners();
  }

  /// Clears everything this app stores for the origin, and locks.
  Future<void> forgot() async {
    await lock();
    await storage.clear();
    for (final f in List.of(afterForgot)) {
      await f();
    }
    notifyListeners();
  }

  Uint8List seal(Uint8List plain) {
    final k = _key;
    if (k == null) throw const VaultLocked();
    return core.sealWithKey(plaintext: plain, key: k, rng: _rng);
  }

  /// Throws [VaultLocked], or an [MkError] for a record that does not open.
  Uint8List open(Uint8List sealed) {
    final k = _key;
    if (k == null) throw const VaultLocked();
    return core.openWithKey(sealed: sealed, key: k);
  }
}
