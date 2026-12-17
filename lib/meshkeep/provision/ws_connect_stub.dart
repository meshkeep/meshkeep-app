// Meshkeep: the web build has no depot WiFi transport.

import 'ws_transport.dart';

Future<DepotSocket> connectDepotSocket(String url) =>
    Future.error(UnsupportedError('depot WiFi is not available on the web'));
