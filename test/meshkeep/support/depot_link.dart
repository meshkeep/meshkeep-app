// Meshkeep: a fake depot link for the provisioning and visit tests, over the
// core's [TestDepot], and the firmware simulation some tests put around it.

import 'dart:async';
import 'dart:typed_data';

import 'package:meshcore_open/meshkeep/bridge/api/provision.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_depot.dart';
import 'package:meshcore_open/meshkeep/provision/client.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';

/// The firmware around a [TestDepot] at `DEPOT_RESET`, shared by every link
/// opened to it: the erase that answers nothing, the reboot, and a depot
/// whose store failed. Counted in frames the app sends, not in time.
class FirmwareSim {
  /// Drop the `DEPOT_RESET` answer (lost on the way, or sent after the app
  /// gave up).
  bool dropResetOk = false;

  /// Frames ignored after the reset answer while the depot erases; then it
  /// reboots.
  int eraseFrames = 0;
  int _silent = 0;
  bool _erasing = false;

  /// Store or core failed: `HELLO` and other ops are `UNKNOWN_OP`;
  /// `DEPOT_RESET` is answered [stoppedResetStatus], and with `OK` the depot
  /// starts normally after.
  bool stopped = false;
  int stoppedResetStatus = 0;

  /// The stopped depot fails to start again after its reset.
  bool staysStopped = false;

  /// The ops of every Meshkeep frame the app sent, in order.
  final List<int> ops = [];
}

/// A link to a [TestDepot]. In repeater mode the depot's frames come with
/// CLI echo, `  -> ` replies and log lines around them, through the byte
/// deframer.
class DepotLink implements ProvisionLink {
  DepotLink(
    this.depot, {
    this.transport = 0,
    this.repeater = false,
    this.sim,
  });

  final TestDepot depot;
  final int transport;
  final bool repeater;
  final FirmwareSim? sim;
  final _out = StreamController<Uint8List>.broadcast(sync: true);
  final ProvDeframer _deframer = ProvDeframer(mode: ProvMode.probe);
  final List<Uint8List> sent = [];

  /// Drops the reply to the next frame this takes, once; the depot has
  /// acted on it.
  bool Function(Uint8List frame)? dropOnce;

  /// The same, but the app sees line noise in place of the reply.
  bool Function(Uint8List frame)? garbleOnce;

  /// Drops every reply.
  bool dropAll = false;
  bool closed = false;

  /// The ops of every Meshkeep frame sent on this link, in order.
  Iterable<int> get ops => [
    for (final f in sent)
      if (f[0] == cmdMeshkeep && f.length > 1) f[1],
  ];

  @override
  Stream<Uint8List> get frames => _out.stream;

  @override
  void setMode(ProvMode m) => _deframer.setMode(mode: m);

  @override
  Future<void> close() async => closed = true;

  @override
  Future<void> send(Uint8List frame) async {
    sent.add(Uint8List.fromList(frame));
    final sim = this.sim;
    if (sim != null) {
      if (frame[0] == 0xD0 && frame.length > 1) sim.ops.add(frame[1]);
      if (sim._erasing) {
        if (sim._silent > 0) {
          sim._silent--;
          return;
        }
        sim._erasing = false;
        depot.rebootAfterWipe(espnow: true);
      }
      if (sim.stopped && frame[0] == 0xD0 && frame.length >= 3) {
        var status = statusUnknownOp;
        if (frame[1] == opDepotReset) {
          status = sim.stoppedResetStatus;
          if (status == statusOk) sim.stopped = sim.staysStopped;
        }
        _emit([0x50, frame[1], frame[2], status]);
        return;
      }
    }
    if (frame[0] == cmdStockDeviceQuery) {
      _emit(repeater ? [respStockErr, 1] : [respStockDeviceInfo, 3, 0, 0]);
      return;
    }
    if (frame[0] == 1) {
      // CMD_APP_START: a companion build answers SELF_INFO.
      if (!repeater) _emit([respStockSelfInfo, 0, 0]);
      return;
    }
    final replies = depot.rx(transport: transport, frame: frame);
    for (final r in replies) {
      if (sim != null &&
          r.length >= 4 &&
          r[0] == 0x50 &&
          r[1] == opDepotReset &&
          r[3] == statusOk) {
        // The firmware: answer (or lose the answer), erase, reboot.
        sim._erasing = true;
        sim._silent = sim.eraseFrames;
        if (sim.dropResetOk) continue;
      }
      if (dropAll) continue;
      if (dropOnce != null && dropOnce!(frame)) {
        dropOnce = null;
        continue;
      }
      if (garbleOnce != null && garbleOnce!(frame)) {
        garbleOnce = null;
        _bytes([0x3e, 0xff, 0x01, 0x50]);
        continue;
      }
      _emit(r);
    }
  }

  void _emit(List<int> payload) {
    if (!repeater) {
      _out.add(Uint8List.fromList(payload));
      return;
    }
    final noise = 'mkdepot> status\r\n  -> ok\r\n[log] tick > 5\r\n'.codeUnits;
    final falseFrame = [0x3e, 0x05, 0x00, 0x68, 0x65, 0x6c, 0x6c, 0x6f];
    _bytes([
      ...noise,
      ...falseFrame,
      0x3e,
      payload.length & 0xff,
      payload.length >> 8,
      ...payload,
      ...'  -> \r\n'.codeUnits,
    ]);
  }

  void _bytes(List<int> b) {
    _deframer.push(bytes: b);
    for (var f = _deframer.nextFrame(); f != null; f = _deframer.nextFrame()) {
      _out.add(f);
    }
  }
}
