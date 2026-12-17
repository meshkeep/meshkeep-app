// Meshkeep: starts the Rust core once. Native builds load the library the
// build hook bundles; the web build loads the WebAssembly module that
// scripts/meshkeep/build-web-core.sh puts under web/pkg/.

export 'bridge_init_io.dart' if (dart.library.js_interop) 'bridge_init_web.dart';
