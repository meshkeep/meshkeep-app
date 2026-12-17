// Meshkeep: binds the app's traffic to the depot's WiFi network on Android.
// Android sends traffic over mobile data when the joined WiFi has no
// internet, so the depot's address would be unreachable. The Kotlin side is
// `m0lte.meshkeep.DepotWifiBinder`. Other platforms need no binding.

import 'package:flutter/services.dart';

import '../../utils/platform_info.dart';

abstract class NetworkBinder {
  /// Routes the process over the WiFi network. Throws if there is none.
  Future<void> bind();

  Future<void> release();
}

class AndroidNetworkBinder implements NetworkBinder {
  AndroidNetworkBinder({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('meshkeep/depot_wifi');

  final MethodChannel _channel;

  @override
  Future<void> bind() => _channel.invokeMethod<void>('bind');

  @override
  Future<void> release() => _channel.invokeMethod<void>('release');
}

class NoNetworkBinder implements NetworkBinder {
  @override
  Future<void> bind() async {}

  @override
  Future<void> release() async {}
}

NetworkBinder platformNetworkBinder() =>
    PlatformInfo.isAndroid ? AndroidNetworkBinder() : NoNetworkBinder();
