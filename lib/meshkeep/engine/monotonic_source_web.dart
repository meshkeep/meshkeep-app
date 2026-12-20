// Meshkeep: the browser's monotonic clock (see clock.dart).

import 'package:web/web.dart' as web;

/// Milliseconds on the browser's monotonic clock.
int platformMonotonicMs() => web.window.performance.now().floor();
