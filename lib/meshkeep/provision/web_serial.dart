// Meshkeep: Web Serial exists in the web build only, and only in browsers
// that have `navigator.serial` (Chrome, Edge).
export 'web_serial_stub.dart'
    if (dart.library.js_interop) 'web_serial_web.dart';
