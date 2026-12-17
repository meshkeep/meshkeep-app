// Meshkeep: web start of the Rust core (see bridge_init.dart).
//
// web/index.html loads pkg/meshkeep_bridge.js, which defines the global
// wasm_bindgen. The stock flutter_rust_bridge web loader would add that script
// itself and then run `new Function(...)`, which a Content-Security-Policy
// without 'unsafe-eval' blocks. Here the module is started directly, so only
// 'wasm-unsafe-eval' is needed.

import 'dart:js_interop_unsafe';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_web.dart';

import 'bridge/frb_generated.dart';
import 'core_status.dart';

const _global = 'wasm_bindgen';
const _module = 'pkg/meshkeep_bridge_bg.wasm';

/// Loads the core. Safe to call more than once.
Future<void> initMeshkeepCore() async {
  try {
    await _init();
  } finally {
    markMeshkeepCoreSettled();
  }
}

Future<void> _init() async {
  if (MeshkeepCore.instance.initialized) return;
  final start = globalContext[_global];
  if (!start.isA<JSFunction>()) {
    throw StateError('pkg/meshkeep_bridge.js is not loaded');
  }
  final args = {'module_or_path': _module}.jsify();
  final done = (start as JSFunction).callAsFunction(null, args);
  await (done as JSPromise).toDart;
  await MeshkeepCore.init(
    // The analyzer picks the native ExternalLibrary here.
    // ignore: argument_type_not_assignable
    externalLibrary: const ExternalLibrary(
      debugInfo: 'moduleRoot=pkg/meshkeep_bridge',
      wasmBindgenName: _global,
    ),
  );
}
