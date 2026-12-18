// Meshkeep: how the app reaches a depot. USB serial through its own port, so
// the app's radio connection is left alone; Bluetooth through the radio the
// app is already connected to, which is paired with a passkey by the system.

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import '../../connector/meshcore_connector.dart';
import '../../services/usb_serial_service.dart';
import '../../utils/platform_info.dart';
import '../bridge/api/provision.dart';
import 'client.dart';
import 'depot_wifi.dart';
import 'serial_link.dart';
import 'web_serial.dart';
import 'ws_connect.dart';
import 'ws_transport.dart';

/// What the phone or computer can do ([platforms](
/// https://github.com/meshkeep/meshkeep-spec/blob/main/docs/wire-format.md#platforms)).
enum ProvisionPlatform {
  /// USB serial and Bluetooth: Android, Windows, macOS, Linux.
  usbAndBle,

  /// Bluetooth only: iOS.
  bleOnly,

  /// USB serial only: the web build in a browser with Web Serial.
  usbOnly,

  /// Neither: the web build in any other browser.
  none,
}

ProvisionPlatform currentProvisionPlatform() {
  if (PlatformInfo.isWeb) {
    return webSerialPorts().supported
        ? ProvisionPlatform.usbOnly
        : ProvisionPlatform.none;
  }
  if (PlatformInfo.isIOS) return ProvisionPlatform.bleOnly;
  return ProvisionPlatform.usbAndBle;
}

/// The ways to open a link. The app's own is [AppProvisionLinks]; tests
/// give their own.
abstract class ProvisionLinks {
  ProvisionPlatform get platform;

  Future<List<String>> ports();

  Future<ProvisionLink> openUsb(String port);

  /// The radio the app is connected to over Bluetooth, or null.
  ProvisionLink? connectedBle();

  /// True if the app is connected to a radio, but not over Bluetooth.
  bool get connectedOther;
}

/// Links over the depot's own WiFi access point. Kept apart from
/// [ProvisionLinks] so other implementations need not know about it.
abstract class WifiProvisionLinks {
  /// False in the web build.
  bool get wifiAllowed;

  /// Opens the depot's WebSocket. The phone has joined its network already.
  Future<ProvisionLink> openWifi();
}

/// Bytes for the id of a depot, from the system CSPRNG.
Uint8List secureRandomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

class AppProvisionLinks implements ProvisionLinks, WifiProvisionLinks {
  AppProvisionLinks(this.connector, {NetworkBinder? binder})
    : _binder = binder ?? platformNetworkBinder();

  final MeshCoreConnector connector;
  final NetworkBinder _binder;

  @override
  bool get wifiAllowed => !PlatformInfo.isWeb;

  @override
  Future<ProvisionLink> openWifi() => openDepotWifi(
    binder: _binder,
    connect: () => connectDepotSocket(depotWifiUrl),
  );

  @override
  ProvisionPlatform get platform => currentProvisionPlatform();

  /// Web Serial in the browser; the app's own serial service elsewhere.
  final RawSerialPorts _web = webSerialPorts();

  @override
  Future<List<String>> ports() =>
      PlatformInfo.isWeb ? _web.list() : UsbSerialService().listPorts();

  @override
  Future<ProvisionLink> openUsb(String port) async {
    if (PlatformInfo.isWeb) {
      return SerialProvisionLink(await _web.open(port));
    }
    final service = UsbSerialService();
    await service.connect(portName: port);
    return UsbProvisionLink(service);
  }

  @override
  ProvisionLink? connectedBle() =>
      connector.isConnected &&
          connector.activeTransport == MeshCoreTransportType.bluetooth
      ? ConnectorProvisionLink(connector)
      : null;

  @override
  bool get connectedOther =>
      connector.isConnected &&
      connector.activeTransport != MeshCoreTransportType.bluetooth;
}

/// Binds the network, connects, and releases the binding on any failure or
/// when the link closes.
Future<ProvisionLink> openDepotWifi({
  required NetworkBinder binder,
  required Future<DepotSocket> Function() connect,
}) async {
  await binder.bind();
  try {
    return WsProvisionLink(
      await connect(),
      onClose: binder.release,
      onPause: binder.release,
      onResume: binder.bind,
    );
  } catch (_) {
    await binder.release();
    rethrow;
  }
}

/// A serial port. The service has cut the bytes into frames; the core's
/// deframer applies the build's rules to them: before the handshake only its
/// two answers, then on a repeater build only Meshkeep and error frames of 2
/// to 176 bytes (its CLI text and log lines are dropped).
class UsbProvisionLink implements ProvisionLink {
  UsbProvisionLink(this.service) {
    _frames = service.frameStream.expand((f) {
      _deframer.push(bytes: [0x3e, f.length & 0xff, f.length >> 8, ...f]);
      final out = <Uint8List>[];
      for (
        var x = _deframer.nextFrame();
        x != null;
        x = _deframer.nextFrame()
      ) {
        out.add(x);
      }
      return out;
    });
  }

  final UsbSerialService service;
  final ProvDeframer _deframer = ProvDeframer(mode: ProvMode.probe);
  late final Stream<Uint8List> _frames;

  @override
  Stream<Uint8List> get frames => _frames;

  @override
  Future<void> send(Uint8List frame) => service.write(frame);

  @override
  void setMode(ProvMode mode) => _deframer.setMode(mode: mode);

  @override
  Future<void> close() => service.disconnect();
}

/// The app's connection to a Bluetooth radio. Left connected on close.
class ConnectorProvisionLink implements ProvisionLink {
  ConnectorProvisionLink(this.connector);

  final MeshCoreConnector connector;

  @override
  Stream<Uint8List> get frames => connector.receivedFrames;

  @override
  Future<void> send(Uint8List frame) => connector.sendFrame(frame);

  @override
  void setMode(ProvMode mode) {}

  @override
  Future<void> close() async {}
}
