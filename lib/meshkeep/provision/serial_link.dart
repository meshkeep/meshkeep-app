// Meshkeep: a serial port as a provisioning link, on raw bytes. The browser's
// Web Serial port gives a stream of bytes with no framing, so this adds the
// companion header to what goes out (`<`, 2-byte little-endian length) and
// hands what comes in to the core's deframer, which applies the build's rules:
// before the handshake only its two answers, then on a repeater build only
// Meshkeep and error frames of 2 to 176 bytes (wire format, transport). Plain
// Dart, so tests run it on a fake port; the browser's port is in
// `web_serial_web.dart`.

import 'dart:async';
import 'dart:typed_data';

import '../bridge/api/provision.dart';
import 'client.dart';

/// Most bytes a frame to the depot may carry (the companion's frame size).
const int serialTxMax = 172;

/// A serial port that carries bytes.
abstract class RawSerialPort {
  /// Bytes from the device, in order, in chunks of any size. Ends when the
  /// port closes or the device goes; an error ends it too.
  Stream<Uint8List> get bytes;

  Future<void> write(Uint8List data);

  Future<void> close();
}

/// The serial ports a browser can offer, and a way to open one.
abstract class RawSerialPorts {
  /// False where the browser has no Web Serial.
  bool get supported;

  /// Entries for the port list: one that opens the browser's chooser, then
  /// any port the user allowed before.
  Future<List<String>> list();

  /// Opens the port an entry of [list] names; the chooser entry shows the
  /// browser's list and needs a click or tap to have just happened.
  Future<RawSerialPort> open(String entry);
}

/// A depot on a serial port.
class SerialProvisionLink implements ProvisionLink {
  SerialProvisionLink(this.port) {
    _sub = port.bytes.listen(
      _onBytes,
      onError: (Object _) => _end(),
      onDone: _end,
    );
  }

  final RawSerialPort port;
  final ProvDeframer _deframer = ProvDeframer(mode: ProvMode.probe);
  final _out = StreamController<Uint8List>.broadcast(sync: true);
  late final StreamSubscription<Uint8List> _sub;
  bool _closed = false;

  @override
  Stream<Uint8List> get frames => _out.stream;

  void _onBytes(Uint8List chunk) {
    if (_closed) return;
    _deframer.push(bytes: chunk);
    for (var f = _deframer.nextFrame(); f != null; f = _deframer.nextFrame()) {
      _out.add(f);
    }
  }

  /// The port is gone: the frames stream ends, so a request waiting on a
  /// reply fails at once instead of waiting out its resends.
  void _end() {
    if (_closed) return;
    _closed = true;
    unawaited(_out.close());
  }

  @override
  Future<void> send(Uint8List frame) async {
    if (_closed) throw const LinkClosedException();
    if (frame.length > serialTxMax) {
      throw ArgumentError.value(frame.length, 'frame.length', 'over 172 bytes');
    }
    final packet = Uint8List(3 + frame.length)
      ..[0] = 0x3c
      ..[1] = frame.length & 0xff
      ..[2] = frame.length >> 8
      ..setRange(3, 3 + frame.length, frame);
    await port.write(packet);
  }

  @override
  void setMode(ProvMode mode) => _deframer.setMode(mode: mode);

  @override
  Future<void> close() async {
    _closed = true;
    unawaited(_sub.cancel());
    unawaited(_out.close());
    await port.close();
  }
}
