// Meshkeep: the WebSocket to a depot exists on native builds only.
export 'ws_connect_stub.dart' if (dart.library.io) 'ws_connect_io.dart';
