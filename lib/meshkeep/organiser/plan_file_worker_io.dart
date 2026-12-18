// Meshkeep: runs plan file seal and open in a fresh isolate on native.

import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../bridge/api/error.dart';
import '../bridge/frb_generated.dart';
import 'plan_sealer.dart';

Future<Uint8List> sealInBackground(
  PlanSealer sealer,
  Uint8List plaintext,
  String passphrase,
) => Isolate.run(() async {
  await MeshkeepCore.init();
  try {
    return sealer.sealNow(plaintext, passphrase);
  } on PlanFailure {
    rethrow;
  } on MkError catch (e) {
    throw PlanFailure(e.code);
  } finally {
    plaintext.fillRange(0, plaintext.length, 0);
  }
}, debugName: 'meshkeep-plan-seal');

Future<Uint8List> openInBackground(
  PlanSealer sealer,
  Uint8List file,
  String passphrase,
) => Isolate.run(() async {
  await MeshkeepCore.init();
  try {
    return sealer.openNow(file, passphrase);
  } on PlanFailure {
    rethrow;
  } on MkError catch (e) {
    throw PlanFailure(e.code);
  }
}, debugName: 'meshkeep-plan-open');
