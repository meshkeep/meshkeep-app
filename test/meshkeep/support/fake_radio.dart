// Meshkeep: a fake radio over the bridge's TestRadio for the S22 probe and
// session tests. Frames go out synchronously; the radio's replies and event
// pushes come back on the frames stream.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:meshcore_open/meshkeep/bridge/api/test_radio.dart';
import 'package:meshcore_open/meshkeep/provision/frames.dart';
import 'package:meshcore_open/meshkeep/radio/radio_probe.dart';

final Uint8List testRadioKey = Uint8List.fromList(
  List<int>.generate(32, (i) => 0x60 + i),
);

const String testRadioKeyHex =
    '606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f';

/// A Meshkeep radio the probe and session can drive. It extends [ChangeNotifier]
/// because it is the [RadioConnection.changes] source.
class FakeRadio extends ChangeNotifier implements RadioConnection {
  FakeRadio({
    required this.seed,
    int? mtu = 176,
    bool isBle = true,
    this.key,
    this.name,
    TestRadio? radio,
  }) : _mtu = mtu,
       _isBle = isBle,
       radio = radio ?? TestRadio(seed: seed);

  final int seed;
  TestRadio radio;
  String? key;
  String? name;
  int? _mtu;
  bool _isBle;

  bool connected = false;
  int _connection = 0;

  /// Set by tests to hold `HELLO` off while a contact iteration runs.
  bool contactsRunning = false;

  /// Set by tests to hold `HELLO` off while a stock command awaits its
  /// reply.
  bool stockPending = false;

  /// A stock companion: answers every Meshkeep frame with `RESP_CODE_ERR`.
  bool stockMode = false;

  /// Drops every reply.
  bool silent = false;

  /// Queues the radio's output until [releaseFrames].
  bool holdFrames = false;

  /// Queues the output of a `COMMAND` (op 0x05) frame until
  /// [releaseFrames], while other ops answer at once.
  bool holdCommandFrames = false;

  /// Rewrites every frame from the radio before delivery.
  Uint8List Function(Uint8List frame)? transformOut;

  /// Drops the next Meshkeep command frame before the radio sees it, as a
  /// send lost on the link before dispatch.
  bool dropNextMeshkeep = false;

  /// Answers COMMAND frames with this non-OK status instead of running them.
  int? refuseCommandStatus;

  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _handshakes = StreamController<void>.broadcast(sync: true);
  final List<Uint8List> heldFrames = [];
  final List<Uint8List> sent = [];
  int _helloRejectedCount = 0;

  @override
  int get helloRejectedCount => _helloRejectedCount;

  @override
  void helloFinished() {}

  /// Delivers a frame from the radio that did not come from a command the
  /// probe sent, such as a reply to the app's own stock traffic.
  void injectFrame(List<int> frame) => _emit(Uint8List.fromList(frame));

  /// The ops of every Meshkeep frame sent, in order.
  List<int> get ops => [
    for (final f in sent)
      if (f.isNotEmpty && f[0] == cmdMeshkeep && f.length > 1) f[1],
  ];

  List<Uint8List> framesForOp(int op) => [
    for (final f in sent)
      if (f.isNotEmpty && f[0] == cmdMeshkeep && f.length > 1 && f[1] == op) f,
  ];

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Stream<void> get handshakes => _handshakes.stream;

  @override
  bool get isConnected => connected;

  @override
  bool get isBle => _isBle;

  @override
  int? get mtu => _mtu;

  @override
  String? get radioKey => key;

  @override
  String? get radioName => name;

  @override
  Listenable get changes => this;

  @override
  bool get idle => connected && !contactsRunning && !stockPending;

  @override
  int get connection => _connection;

  set mtu(int? v) {
    _mtu = v;
    notifyListeners();
  }

  set isBle(bool v) {
    _isBle = v;
    notifyListeners();
  }

  void setContactsRunning(bool v) {
    contactsRunning = v;
    notifyListeners();
  }

  void setStockPending(bool v) {
    stockPending = v;
    notifyListeners();
  }

  void connect() {
    if (connected) return;
    connected = true;
    _connection++;
    notifyListeners();
  }

  void disconnect() {
    if (!connected) return;
    connected = false;
    notifyListeners();
  }

  /// The app sent a stock handshake command; the radio's Meshkeep session
  /// ends and the radio session must renew.
  void handshake() {
    if (!connected) return;
    key ??= testRadioKeyHex;
    radio.rx(transport: _isBle ? 1 : 0, frame: [cmdStockDeviceQuery]);
    _handshakes.add(null);
  }

  void releaseFrames() {
    holdFrames = false;
    holdCommandFrames = false;
    final held = List.of(heldFrames);
    heldFrames.clear();
    for (final f in held) {
      _emit(f);
    }
  }

  void _emit(Uint8List frame) {
    _frames.add(Uint8List.fromList(frame));
  }

  @override
  Future<void> sendFrame(Uint8List frame) async {
    if (!connected) throw StateError('not connected');
    sent.add(Uint8List.fromList(frame));
    if (silent) return;
    if (frame.isEmpty) return;
    if (frame[0] != cmdMeshkeep) return;
    if (dropNextMeshkeep) {
      dropNextMeshkeep = false;
      return;
    }
    final refused = refuseCommandStatus;
    if (refused != null && frame.length > 1 && frame[1] == 0x05) {
      final reply = Uint8List.fromList([
        respMeshkeep,
        0x05,
        frame.length > 2 ? frame[2] : 0,
        refused,
      ]);
      if (holdCommandFrames) {
        heldFrames.add(reply);
      } else {
        _emit(reply);
      }
      return;
    }
    if (stockMode) {
      if (frame.length > 1 && frame[1] == opHello) {
        _helloRejectedCount++;
      }
      final err = Uint8List.fromList([respStockErr, 2]);
      if (holdFrames) {
        heldFrames.add(err);
      } else {
        _emit(err);
      }
      return;
    }
    final out = radio.rx(transport: _isBle ? 1 : 0, frame: frame);
    for (final raw in out) {
      var f = raw;
      final transform = transformOut;
      if (transform != null) f = transform(raw);
      final hold =
          holdFrames ||
          (holdCommandFrames && frame.length > 1 && frame[1] == 0x05);
      if (hold) {
        heldFrames.add(f);
      } else {
        _emit(f);
      }
    }
  }

  void addChannel(int hash, String name) =>
      radio.addChannel(hash: hash, name: name);
  void joinChannel(int hash, String name) =>
      radio.joinChannel(hash: hash, name: name);
  void leaveChannel(int hash) => radio.leaveChannel(hash: hash);
  void resetJournal() => radio.resetJournal();
  int? unixNow() => radio.unixNow();
  int journalId() => radio.journalId();
  int firstSequence() => radio.firstSequence();
  int nextSequence() => radio.nextSequence();

  void setRadioConfig({
    required int capabilities,
    required int eventVersion,
    required int commandVersion,
  }) => radio.setConfig(
    capabilities: capabilities,
    eventVersion: eventVersion,
    commandVersion: commandVersion,
  );

  @override
  void dispose() {
    _frames.close();
    _handshakes.close();
    super.dispose();
  }
}
