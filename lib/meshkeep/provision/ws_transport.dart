// Meshkeep: the depot's own WiFi access point (spec #222). One binary
// WebSocket message per companion frame on `ws://192.168.4.1/mk`, with no
// serial header; text messages are ignored and frames over 176 bytes dropped
// (wire format, transport). This file is plain Dart so the web build can
// compile it; the socket itself comes from `ws_connect.dart`.

import 'dart:async';
import 'dart:typed_data';

import '../bridge/api/provision.dart';
import 'client.dart';

/// The depot's address on its own access point.
const String depotWifiUrl = 'ws://192.168.4.1/mk';

/// The most bytes in a frame the depot sends.
const int wsFrameLimit = 176;

/// WebSocket close code of a depot already serving its limit of clients.
const int wsCloseBusy = 1013;

/// The depot closed the WebSocket because it has no room for another.
class DepotBusyException implements Exception {
  const DepotBusyException();

  @override
  String toString() => 'DepotBusyException';
}

/// The few WebSocket calls the link needs, so tests can stand a fake in.
abstract class DepotSocket {
  /// Every message: a [String] for text, a byte list for binary. Ends when
  /// the socket closes.
  Stream<Object?> get messages;

  void sendBinary(Uint8List data);

  /// The close code the other side sent, once closed.
  int? get closeCode;

  Future<void> close();
}

/// A depot reached over its WiFi access point.
class WsProvisionLink implements ProvisionLink {
  WsProvisionLink(
    this.socket, {
    Future<void> Function()? onClose,
    Future<void> Function()? onPause,
    Future<void> Function()? onResume,
  }) : _onClose = onClose,
       _onPause = onPause,
       _onResume = onResume {
    _sub = socket.messages.listen(
      _onMessage,
      onError: (Object _) {},
      onDone: _onDone,
    );
  }

  final DepotSocket socket;
  final Future<void> Function()? _onClose;
  final Future<void> Function()? _onPause;
  final Future<void> Function()? _onResume;
  final _out = StreamController<Uint8List>.broadcast(sync: true);
  late final StreamSubscription<Object?> _sub;
  bool _closed = false;

  /// True once the depot closed the socket with [wsCloseBusy].
  bool get busy => socket.closeCode == wsCloseBusy;

  @override
  Stream<Uint8List> get frames => _out.stream;

  void _onMessage(Object? m) {
    if (m is String || m is! List<int>) return;
    if (m.isEmpty || m.length > wsFrameLimit) return;
    _out.add(m is Uint8List ? m : Uint8List.fromList(m));
  }

  /// The socket dropped: the frames stream ends, so a request waiting on a
  /// reply fails at once instead of waiting out its resends.
  void _onDone() {
    _closed = true;
    unawaited(_out.close());
  }

  @override
  Future<void> send(Uint8List frame) async {
    if (busy) throw const DepotBusyException();
    if (_closed) throw const LinkClosedException();
    socket.sendBinary(frame);
  }

  /// The depot has no stock handshake and no serial deframing.
  @override
  void setMode(ProvMode mode) {}

  /// Lets go of the network binding while the app is in the background.
  Future<void> pause() async => _closed ? null : await _onPause?.call();

  Future<void> resume() async => _closed ? null : await _onResume?.call();

  @override
  Future<void> close() async {
    _closed = true;
    unawaited(_sub.cancel());
    try {
      await socket.close();
    } finally {
      await _onClose?.call();
    }
  }
}
