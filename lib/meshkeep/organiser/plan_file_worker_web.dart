// Meshkeep: runs plan file seal and open in a web worker served from our own
// origin. The worker loads the wasm core itself; nothing runs on the page's
// main thread. The console CSP allows the worker script, its importScripts of
// pkg/meshkeep_bridge.js and WebAssembly compilation ('wasm-unsafe-eval').

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'plan_sealer.dart';

Future<Uint8List> sealInBackground(
  PlanSealer sealer,
  Uint8List plaintext,
  String passphrase,
) => _run(sealer, 'seal', 'plaintext', plaintext, passphrase);

Future<Uint8List> openInBackground(
  PlanSealer sealer,
  Uint8List file,
  String passphrase,
) => _run(sealer, 'open', 'file', file, passphrase);

Future<Uint8List> _run(
  PlanSealer sealer,
  String op,
  String field,
  Uint8List bytes,
  String passphrase,
) {
  // Custom sealers are native test hooks, not part of the app's web path.
  if (sealer.runtimeType != PlanSealer) {
    return Future.microtask(
      () => op == 'seal'
          ? sealer.sealNow(bytes, passphrase)
          : sealer.openNow(bytes, passphrase),
    );
  }
  final completer = Completer<Uint8List>();
  late final web.Worker worker;
  try {
    final base = Uri.parse(web.document.baseURI);
    final script = base.resolve('meshkeep_plan_worker.js').toString();
    worker = web.Worker(script.toJS);
  } on Object {
    return Future.error(const PlanFailure('Worker'));
  }

  void stop() {
    worker.terminate();
  }

  worker.onmessage = ((web.MessageEvent event) {
    stop();
    if (completer.isCompleted) return;
    final reply = event.data! as JSObject;
    final ok = (reply['ok'] as JSBoolean).toDart;
    if (ok) {
      final data = reply['data'] as JSUint8Array;
      completer.complete(Uint8List.fromList(data.toDart));
    } else {
      final code = (reply['code'] as JSString).toDart;
      completer.completeError(PlanFailure(code));
    }
  }).toJS;
  worker.onmessageerror = ((web.Event _) {
    stop();
    if (!completer.isCompleted) {
      completer.completeError(const PlanFailure('Worker'));
    }
  }).toJS;
  worker.onerror = ((web.Event _) {
    stop();
    if (!completer.isCompleted) {
      completer.completeError(const PlanFailure('Worker'));
    }
  }).toJS;

  final message = JSObject()
    ..['op'] = op.toJS
    ..['passphrase'] = passphrase.toJS
    ..[field] = bytes.toJS;
  try {
    worker.postMessage(message);
  } on Object {
    stop();
    if (!completer.isCompleted) {
      completer.completeError(const PlanFailure('Worker'));
    }
  }
  return completer.future;
}
