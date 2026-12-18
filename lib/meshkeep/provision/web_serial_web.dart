// Meshkeep: the browser's Web Serial as a [RawSerialPorts], through
// dart:js_interop only (no script is loaded, so the console's policy holds).

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'serial_link.dart';

@JS('navigator.serial')
external _Serial? get _serial;

extension type _Serial._(JSObject _) implements JSObject {
  external JSPromise<JSArray<_Port>> getPorts();
  external JSPromise<_Port> requestPort();
}

extension type _PortInfo._(JSObject _) implements JSObject {
  external int? get usbVendorId;
  external int? get usbProductId;
}

extension type _Port._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> open(JSObject options);
  external JSPromise<JSAny?> close();
  external JSPromise<JSAny?> setSignals(JSObject signals);
  external _PortInfo getInfo();
  external _Readable? get readable;
  external _Writable? get writable;
}

extension type _Readable._(JSObject _) implements JSObject {
  external _Reader getReader();
}

extension type _Reader._(JSObject _) implements JSObject {
  external JSPromise<_ReadResult> read();
  external JSPromise<JSAny?> cancel();
  external void releaseLock();
}

extension type _ReadResult._(JSObject _) implements JSObject {
  external bool get done;
  external JSUint8Array? get value;
}

extension type _Writable._(JSObject _) implements JSObject {
  external _Writer getWriter();
}

extension type _Writer._(JSObject _) implements JSObject {
  external JSPromise<JSAny?> write(JSUint8Array data);
  external JSPromise<JSAny?> close();
  external void releaseLock();
}

extension type _OpenOptions._(JSObject _) implements JSObject {
  external factory _OpenOptions({int baudRate, String flowControl});
}

extension type _Signals._(JSObject _) implements JSObject {
  external factory _Signals({bool dataTerminalReady, bool requestToSend});
}

/// The baud rate of every depot build; ignored by native USB boards.
const int _baud = 115200;

/// USB-to-UART bridge chips whose auto-reset circuit needs DTR held after
/// open, or the board resets. Native USB boards tie DTR to their reset line,
/// so it is left alone for them.
const Set<int> _uartBridges = {0x10C4, 0x1A86, 0x0403, 0x067B};

const String _chooser = 'web:request';

@JS('navigator.userActivation')
external _Activation? get _activation;

extension type _Activation._(JSObject _) implements JSObject {
  external bool get isActive;
}

/// True while a click or tap has just happened, which `requestPort` needs.
bool _gesture() => _activation?.isActive ?? true;

RawSerialPorts webSerialPorts() => _WebSerialPorts();

class _WebSerialPorts implements RawSerialPorts {
  final Map<String, _Port> _known = {};

  /// The port the chooser gave last. Opened again without a click (after a
  /// depot reset, which drops the port), the chooser entry reuses it.
  _Port? _chosen;

  @override
  bool get supported => _serial != null;

  @override
  Future<List<String>> list() async {
    final s = _serial;
    if (s == null) return const [];
    final ports = (await s.getPorts().toDart).toDart;
    _known.clear();
    final out = <String>['$_chooser - Choose a device'];
    for (var i = 0; i < ports.length; i++) {
      final key = 'web:port:${i + 1}';
      _known[key] = ports[i];
      out.add('$key - ${_describe(ports[i])}');
    }
    return out;
  }

  @override
  Future<RawSerialPort> open(String entry) async {
    final s = _serial;
    if (s == null) throw UnsupportedError('Web Serial is not available here');
    final key = entry.split(' ').first;
    var port = _known[key];
    if (port == null) {
      port = key == _chooser && !_gesture() ? _chosen : null;
      port ??= _chosen = await s.requestPort().toDart;
    }
    return _WebSerialPort.open(port);
  }

  static String _describe(_Port p) {
    final i = p.getInfo();
    final v = i.usbVendorId;
    final d = i.usbProductId;
    if (v == null || d == null) return 'Serial device';
    return 'USB ${v.toRadixString(16).padLeft(4, '0')}:'
        '${d.toRadixString(16).padLeft(4, '0')}';
  }
}

class _WebSerialPort implements RawSerialPort {
  _WebSerialPort._(this._port, this._reader, this._writer) {
    unawaited(_pump());
  }

  static Future<_WebSerialPort> open(_Port port) async {
    await port.open(_OpenOptions(baudRate: _baud, flowControl: 'none')).toDart;
    try {
      final vendor = port.getInfo().usbVendorId;
      if (vendor != null && _uartBridges.contains(vendor)) {
        try {
          await port
              .setSignals(
                _Signals(dataTerminalReady: true, requestToSend: false),
              )
              .toDart;
        } catch (_) {
          // Not every browser or device takes signals.
        }
      }
      final readable = port.readable;
      final writable = port.writable;
      if (readable == null || writable == null) {
        throw StateError('Serial port is not readable and writable');
      }
      return _WebSerialPort._(port, readable.getReader(), writable.getWriter());
    } catch (_) {
      try {
        await port.close().toDart;
      } catch (_) {}
      rethrow;
    }
  }

  final _Port _port;
  final _Reader _reader;
  final _Writer _writer;
  final _in = StreamController<Uint8List>(sync: true);
  bool _closed = false;

  @override
  Stream<Uint8List> get bytes => _in.stream;

  Future<void> _pump() async {
    try {
      while (!_closed) {
        final r = await _reader.read().toDart;
        if (r.done) break;
        final v = r.value;
        if (v == null) continue;
        final b = v.toDart;
        if (b.isNotEmpty) _in.add(Uint8List.fromList(b));
      }
    } catch (e) {
      if (!_closed) _in.addError(e);
    } finally {
      if (!_in.isClosed) unawaited(_in.close());
    }
  }

  @override
  Future<void> write(Uint8List data) => _writer.write(data.toJS).toDart;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _reader.cancel().toDart;
    } catch (_) {}
    try {
      _reader.releaseLock();
    } catch (_) {}
    try {
      _writer.releaseLock();
    } catch (_) {}
    try {
      await _port.close().toDart;
    } catch (_) {}
    if (!_in.isClosed) unawaited(_in.close());
  }
}
