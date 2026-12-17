// Meshkeep: sealed plan files (meshkeep-spec docs/web-console.md, Plan files).
// The plan JSON of plan.dart, sealed by the core under a passphrase. The
// passphrase is passed straight to the core, which normalises and zeroes it;
// it is never stored or logged here.

import 'dart:convert';
import 'dart:typed_data';

import '../bridge/api/error.dart';
import '../bridge/api/rng.dart';
import '../bridge/api/seal.dart' as core;
import 'plan.dart';

const String planFileExtension = 'mkplan';

/// A plan file that cannot be written or read. [message] is one line for the
/// screen.
class PlanFileException implements Exception {
  const PlanFileException(this.message);

  final String message;

  @override
  String toString() => message;
}

abstract final class PlanFileText {
  static const String exportFile = 'Export plan file';
  static const String importFile = 'Import plan file';
  static const String passphrase = 'Passphrase';
  static const String repeat = 'Repeat passphrase';
  static const String hint = '8 to 128 bytes. Anyone with the file and the passphrase can read the plan.';
  static const String mismatch = 'The passphrases differ.';
  static const String badLength = 'Passphrase must be 8 to 128 bytes.';
  static const String wrongOrDamaged = 'Wrong passphrase or damaged file.';
  static const String notPlan = 'Not a Meshkeep plan file.';
  static const String older = 'This file is older than the plan you have.';
  static const String replaceTitle = 'Replace this plan?';
  static const String replace = 'Replace';
  static const String open = 'Open';
  static const String saveFailed = 'Could not save the file.';
  static const String readFailed = 'Could not read the file.';

  static const String replacedTitle = 'Add a replaced event?';
  static const String replacedBody =
      'The organiser replaced this event under a new secret. Adding it makes a live plan that members should no longer use.';
  static const String add = 'Add';

  static String replaceBody(String name) =>
      'The file holds a plan for $name that you already have. Replacing it keeps nothing of the current plan.';
}

/// `<event-name>.mkplan`: lower case, spaces to hyphens, anything outside
/// `a-z0-9-` dropped. An empty result becomes "event".
String planFileName(String eventName) {
  final s = eventName
      .toLowerCase()
      .replaceAll(RegExp(r'\s+'), '-')
      .replaceAll(RegExp(r'[^a-z0-9-]'), '');
  return '${s.isEmpty ? 'event' : s}.$planFileExtension';
}

/// Seals and opens plan bytes. Tests replace it to lower the iteration count.
class PlanSealer {
  const PlanSealer();

  Uint8List seal(Uint8List plaintext, String passphrase, MkRng rng) =>
      core.sealPlan(plaintext: plaintext, passphrase: passphrase, rng: rng);

  Uint8List open(Uint8List file, String passphrase) =>
      core.openPlan(file: file, passphrase: passphrase);
}

PlanFileException _mapped(MkError e) {
  switch (e.code) {
    case 'BadPassphraseLength':
      return const PlanFileException(PlanFileText.badLength);
    case 'NotASealedFile':
      return const PlanFileException(PlanFileText.notPlan);
    default:
      return const PlanFileException(PlanFileText.wrongOrDamaged);
  }
}

/// The sealed file for [plan]. Replaced plans are not exported.
Uint8List sealPlanFile(
  EventPlan plan,
  String passphrase,
  MkRng rng, {
  PlanSealer sealer = const PlanSealer(),
}) {
  final plain = Uint8List.fromList(utf8.encode(jsonEncode(plan.toJson())));
  try {
    return sealer.seal(plain, passphrase, rng);
  } on MkError catch (e) {
    throw _mapped(e);
  } finally {
    plain.fillRange(0, plain.length, 0);
  }
}

/// The plan in [file]. Throws [PlanFileException] for a wrong passphrase, a
/// damaged file, or a sealed file that is not a plan.
EventPlan openPlanFile(
  Uint8List file,
  String passphrase, {
  PlanSealer sealer = const PlanSealer(),
}) {
  Uint8List plain;
  try {
    plain = sealer.open(file, passphrase);
  } on MkError catch (e) {
    throw _mapped(e);
  }
  try {
    final j = jsonDecode(utf8.decode(plain));
    if (j is! Map) throw const PlanFileException(PlanFileText.notPlan);
    final plan = EventPlan.fromJson(Map<String, Object?>.from(j));
    plan.parsed; // The invite must read.
    return plan;
  } on PlanFileException {
    rethrow;
  } on Object {
    throw const PlanFileException(PlanFileText.notPlan);
  } finally {
    plain.fillRange(0, plain.length, 0);
  }
}
