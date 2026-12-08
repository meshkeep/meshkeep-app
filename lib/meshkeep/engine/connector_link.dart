// Meshkeep: the app's MeshCore connection as a [CompanionLink]. Reads the
// connector; changes nothing in it.

import 'dart:async';
import 'dart:typed_data';

import '../../connector/meshcore_connector.dart';
import 'companion_link.dart';

class ConnectorCompanionLink implements CompanionLink {
  ConnectorCompanionLink(this.connector) {
    _was = isReady;
    _wasConnected = connector.isConnected;
    connector.addListener(_changed);
  }

  final MeshCoreConnector connector;
  final _readiness = StreamController<bool>.broadcast();
  bool _was = false;
  bool _wasConnected = false;
  int _connection = 0;

  @override
  int get connection => _connection;

  @override
  Set<int> get unknownSlots => connector.unconfirmedChannelSlots;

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
  Future<void> setSlot(int index, String name, Uint8List secret) async {
    // setChannel returns quietly when not connected.
    if (!connector.isConnected) throw StateError('not connected');
    await connector.setChannel(index, name, secret);
  }

  void _changed() {
    final connected = connector.isConnected;
    if (connected && !_wasConnected) _connection++;
    _wasConnected = connected;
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
