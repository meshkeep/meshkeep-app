// Meshkeep: detect whether the connected companion runs Meshkeep firmware
// (meshkeep-spec#329, companion protocol HELLO). The probe sends one HELLO
// after the stock handshake and waits 2 s on the injected clock; anything
// but a valid Meshkeep OK reply means stock firmware for this connection.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../connector/meshcore_connector.dart';
import '../bridge/api/provision.dart';
import '../engine/clock.dart';
import '../provision/frames.dart';
import 'radio_state.dart';

/// What the probe and session need of the radio connection. The app's
/// connector implements it through [ConnectorRadioConnection]; tests use a
/// fake radio over the bridge's test server.
abstract class RadioConnection {
  /// Every frame from the radio, in order.
  Stream<Uint8List> get frames;

  /// Sends one frame to the radio.
  Future<void> sendFrame(Uint8List frame);

  bool get isConnected;

  /// Whether the link is Bluetooth (frame budget from the negotiated MTU)
  /// or serial, TCP or review (173).
  bool get isBle;

  /// The negotiated BLE ATT MTU, or null off Bluetooth.
  int? get mtu;

  /// The radio's public key as hex once the stock handshake gave it.
  String? get radioKey;

  /// The radio's advertised name, when the link knows it.
  String? get radioName => null;

  /// Changes whenever connection state or [idle] may have changed.
  Listenable get changes;

  /// Fires after each stock handshake command the app sends.
  Stream<void> get handshakes;

  /// True when no stock command awaits a reply and no contact iteration is
  /// running.
  bool get idle;

  /// Changes each time a radio connection opens.
  int get connection;

  /// How many RESP_CODE_ERR replies the link attributed to a tracked
  /// Meshkeep HELLO.
  int get helloRejectedCount;

  /// Tells the link the probe's HELLO exchange is finished.
  void helloFinished() {}

  /// Releases listeners; a connection adapter may override.
  void dispose() {}
}

/// The Meshkeep frame budget F from the link: 173 on serial, TCP and
/// review; over BLE the negotiated ATT MTU less 3, capped at 173.
int radioFrameBudget({required bool isBle, int? mtu}) {
  if (!isBle) return radioFrameMax;
  final f = (mtu ?? 23) - 3;
  if (f > radioFrameMax) return radioFrameMax;
  return f < 0 ? 0 : f;
}

/// What a `HELLO` probe found.
enum RadioProbeOutcome { stock, meshkeep, needsUpdate }

class RadioProbeResult {
  const RadioProbeResult(this.outcome, this.frameBudget, this.hello);

  final RadioProbeOutcome outcome;

  /// F used for HELLO, 0 when F was too small to send one.
  final int frameBudget;

  /// The parsed reply, when the radio answered Meshkeep OK.
  final ProvHelloReply? hello;
}

/// Sends `HELLO` and classifies the radio. One send, one 2 s wait on the
/// injected clock; no retries.
class RadioProbe {
  RadioProbe({required this.clock, this.timeoutMs = radioHelloTimeoutMs});

  final EngineClock clock;
  final int timeoutMs;

  Future<RadioProbeResult> probe(RadioConnection link, int f) async {
    if (f < radioFrameMin) {
      return RadioProbeResult(RadioProbeOutcome.stock, f, null);
    }
    final budget = f > radioFrameMax ? radioFrameMax : f;
    final client = ProvClient(f: budget, firstTag: 1);
    final exchange = client.hello(eventVersion: appRadioEventVersion);
    final start = exchange.start();
    if (start.kind != ProvStepKind.send) {
      exchange.dispose();
      return RadioProbeResult(RadioProbeOutcome.stock, budget, null);
    }
    final frame = Uint8List.fromList(start.frame);
    final tag = frame.length > 2 ? frame[2] : 0;
    final rejectedBefore = link.helloRejectedCount;
    final done = Completer<RadioProbeResult>();
    EngineTimer? timer;
    late final StreamSubscription<Uint8List> sub;

    void finish(RadioProbeResult result) {
      if (done.isCompleted) return;
      timer?.cancel();
      timer = null;
      done.complete(result);
    }

    RadioProbeResult stock() =>
        RadioProbeResult(RadioProbeOutcome.stock, budget, null);

    sub = link.frames.listen((incoming) {
      if (incoming.isEmpty) return;
      final code = incoming[0];
      if (code == respMeshkeep) {
        if (incoming.length < 4 ||
            incoming[1] != opHello ||
            incoming[2] != tag) {
          finish(stock());
          return;
        }
        final status = incoming[3];
        if (status != statusOk) {
          finish(stock());
          return;
        }
        final reply = parseHelloReply(body: Uint8List.sublistView(incoming, 4));
        if (reply == null) {
          finish(stock());
          return;
        }
        finish(
          RadioProbeResult(
            reply.needsAppUpdate(appEventVersion: appRadioEventVersion)
                ? RadioProbeOutcome.needsUpdate
                : RadioProbeOutcome.meshkeep,
            budget,
            reply,
          ),
        );
      } else if (code == respStockErr) {
        // Only an ERR attributed to our tracked HELLO is stock firmware. An
        // ERR to the app's own stock traffic in the same window is ignored.
        if (link.helloRejectedCount > rejectedBefore) finish(stock());
      }
      // Other stock response codes are replies to the app's own traffic;
      // ignore them and let the HELLO answer or the timeout decide.
    });

    timer = clock.at(clock.monoMs + timeoutMs, () {
      if (!done.isCompleted) finish(stock());
    });

    unawaited(
      link.sendFrame(frame).catchError((Object _) {
        if (!done.isCompleted) finish(stock());
      }),
    );

    final result = await done.future;
    timer?.cancel();
    timer = null;
    await sub.cancel();
    link.helloFinished();
    exchange.dispose();
    return result;
  }
}

/// The app's connector as a [RadioConnection].
///
/// Kept here so the connector itself only gains the small hook and getters
/// the probe needs.
class ConnectorRadioConnection implements RadioConnection {
  ConnectorRadioConnection(this.connector) {
    _wasConnected = connector.isConnected;
    if (_wasConnected) _connection = 1;
    connector.addListener(_changed);
  }

  final MeshCoreConnector connector;
  int _connection = 0;
  bool _wasConnected = false;

  void _changed() {
    final connected = connector.isConnected;
    if (connected && !_wasConnected) _connection++;
    _wasConnected = connected;
  }

  @override
  void dispose() => connector.removeListener(_changed);

  @override
  Stream<Uint8List> get frames => connector.receivedFrames;

  @override
  Future<void> sendFrame(Uint8List frame) => connector.sendFrame(frame);

  @override
  bool get isConnected => connector.isConnected;

  @override
  bool get isBle =>
      connector.activeTransport == MeshCoreTransportType.bluetooth;

  @override
  int? get mtu => connector.bleMtu;

  @override
  String? get radioKey {
    final key = connector.selfPublicKey;
    if (key == null || key.isEmpty) return null;
    return connector.selfPublicKeyHex;
  }

  @override
  String? get radioName {
    final name = connector.selfName?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  @override
  Listenable get changes => connector;

  @override
  Stream<void> get handshakes => connector.stockHandshakes;

  @override
  bool get idle => connector.meshkeepRadioIdle;

  @override
  int get connection => _connection;

  @override
  int get helloRejectedCount => connector.helloRejectedCount;

  @override
  void helloFinished() => connector.helloFinished();
}
