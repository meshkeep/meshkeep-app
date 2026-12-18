// Meshkeep: runs plan file seal and open off the calling isolate.

export 'plan_file_worker_io.dart'
    if (dart.library.js_interop) 'plan_file_worker_web.dart';
