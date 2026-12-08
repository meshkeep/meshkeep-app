// Meshkeep: the app's MeshCore connection as a [CompanionLink]. Reads the
// connector; changes nothing in it.

import 'dart:async';
import 'dart:typed_data';

import '../../connector/meshcore_connector.dart';
import 'companion_link.dart';

class ConnectorCompanionLink implements CompanionLink {
  ConnectorCompanionLink(this.connector) {
    _was = isReady;
    connector.addListener(_changed);
  }

  final MeshCoreConnector connector;
  final _readiness = StreamController<bool>.broadcast();
  bool _was = false;

  @override
  Stream<Uint8List> get frames => connector.receivedFrames;

  @override
  Stream<bool> get readiness => _readiness.stream;

  @override
  bool get isReady =>
      connector.isConnected &&
      connector.selfPublicKey != null &&
      connector.hasLoadedChannels &&
      !connector.isLoadingChannels;

  @override
  List<CompanionSlot> get slots => [
    for (final c in connector.channels)
      CompanionSlot(index: c.index, name: c.name, secret: c.psk),
  ];

  @override
  int get slotCount => connector.maxChannels;

  @override
  Future<void> sendFrame(Uint8List frame) => connector.sendFrame(frame);

  @override
  Future<void> setSlot(int index, String name, Uint8List secret) =>
      connector.setChannel(index, name, secret);

  void _changed() {
    final now = isReady;
    if (now == _was) return;
    _was = now;
    _readiness.add(now);
  }

  void dispose() {
    connector.removeListener(_changed);
    _readiness.close();
  }
}
