// Meshkeep: plan file sealing and opening. The default sealer runs the core
// off the calling isolate on native and in a web worker on web; tests
// replace it to lower the iteration count and fix the seed.

import 'dart:typed_data';

import '../bridge/api/error.dart';
import '../bridge/api/rng.dart';
import '../bridge/api/seal.dart' as core;
import 'plan_file_worker.dart' as worker;

/// A core error code from a plan worker, mapped to a plan file message by
/// the caller.
class PlanFailure implements Exception {
  const PlanFailure(this.code);

  final String code;
}

/// Seals and opens plan bytes. Tests replace it to lower the iteration count.
class PlanSealer {
  const PlanSealer({this.seed});

  /// The fixed RNG seed for tests. Null uses the operating system's CSPRNG.
  final int? seed;

  /// A fresh RNG for one seal.
  MkRng makeRng() => seed == null ? MkRng.os() : MkRng.seeded(seed: seed!);

  /// Seals [plaintext] off the calling isolate on native, in a web worker on
  /// web.
  Future<Uint8List> seal(Uint8List plaintext, String passphrase) =>
      worker.sealInBackground(this, plaintext, passphrase);

  /// Opens [file] off the calling isolate on native, in a web worker on web.
  Future<Uint8List> open(Uint8List file, String passphrase) =>
      worker.openInBackground(this, file, passphrase);

  /// Seals [plaintext] on the calling isolate. Tests override this to lower
  /// the iteration count.
  Uint8List sealNow(Uint8List plaintext, String passphrase) {
    try {
      return core.sealPlan(
        plaintext: plaintext,
        passphrase: passphrase,
        rng: makeRng(),
      );
    } on MkError catch (e) {
      throw PlanFailure(e.code);
    }
  }

  /// Opens [file] on the calling isolate. Tests override this to lower the
  /// iteration count.
  Uint8List openNow(Uint8List file, String passphrase) {
    try {
      return core.openPlan(file: file, passphrase: passphrase);
    } on MkError catch (e) {
      throw PlanFailure(e.code);
    }
  }
}
