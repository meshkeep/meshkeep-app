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
    _source = connector.receivedFrames.listen(_onFrame);
  }

  final MeshCoreConnector connector;
  final _readiness = StreamController<bool>.broadcast();
  bool _was = false;
  bool _wasConnected = false;
  int _connection = 0;

  // The connector drains the companion's offline queue as soon as its
  // channels load, before the engine listens. Channel data heard with no
  // listener is held and given to the first one.
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final List<Uint8List> _held = [];
  late final StreamSubscription<Uint8List> _source;

  @override
  int get connection => _connection;

  @override
  Set<int> get unknownSlots => connector.unconfirmedChannelSlots;

  @override
  Stream<Uint8List> get frames => _framesStream;

  late final Stream<Uint8List> _framesStream = Stream.multi((out) {
    // A new listener gets what was held, then everything live.
    final held = List.of(_held);
    _held.clear();
    held.forEach(out.add);
    final sub = _frames.stream.listen(out.add);
    out.onCancel = sub.cancel;
  }, isBroadcast: true);

  void _onFrame(Uint8List f) {
    if (_frames.hasListener) {
      _frames.add(f);
    } else if (f.isNotEmpty &&
        f[0] == mkRespChannelDataRecv &&
        _held.length < maxHeldFrames) {
      _held.add(Uint8List.fromList(f));
    }
  }

  /// Channel data frames held while nothing listens.
  static const int maxHeldFrames = 1024;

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
    _source.cancel();
    _frames.close();
    _readiness.close();
  }
}
