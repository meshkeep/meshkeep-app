// Meshkeep: a dart:io WebSocket as a [DepotSocket].

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'ws_transport.dart';

Future<DepotSocket> connectDepotSocket(String url) async =>
    _IoDepotSocket(await WebSocket.connect(url));

class _IoDepotSocket implements DepotSocket {
  _IoDepotSocket(this._ws);

  final WebSocket _ws;

  @override
  Stream<Object?> get messages => _ws;

  @override
  void sendBinary(Uint8List data) => _ws.add(data);

  @override
  int? get closeCode => _ws.closeCode;

  @override
  Future<void> close() => _ws.close();
}
