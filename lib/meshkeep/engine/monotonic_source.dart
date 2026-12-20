// Meshkeep: the platform monotonic clock for SystemEngineClock (clock.dart).
// Native and web builds use different sources.

export 'monotonic_source_io.dart'
    if (dart.library.js_interop) 'monotonic_source_web.dart';
