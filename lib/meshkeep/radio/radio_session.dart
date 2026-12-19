// Meshkeep: the radio session after the stock handshake (meshkeep-spec#329,
// companion protocol). It probes the radio, sets its clock, reads the journal
// for the channels the radio holds, asks for a full ReportState when the
// journal cannot name them, and renews after each stock handshake command.
//
// S22 only learns which channels the radio holds. Applying the other events
// and storing the cursor durably belong to S23.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge/api/provision.dart';
import '../bridge/api/radio.dart';
import '../engine/clock.dart';
import '../provision/frames.dart';
import 'radio_probe.dart';
import 'radio_state.dart';

const int _opReadEvents = 0x06;
const int _pushEventKind = 0x01;

class _RadioMemo {
  _RadioMemo({
    required this.journalId,
    required this.cursor,
    required this.channels,
    required this.listKnown,
  });

  int journalId;
  int cursor;
  Map<int, String> channels;
  bool listKnown;
}

class _SentReadEvents {
  _SentReadEvents(this.journalId, this.cursor, this.hadMemo);

  final int journalId;
  final int cursor;
  final bool hadMemo;
}

/// One radio connection's Meshkeep detection and event session.
class RadioSession extends ChangeNotifier {
  RadioSession({required this.link, required this.clock})
    : _probe = RadioProbe(clock: clock);

  final RadioConnection link;
  final EngineClock clock;
  final RadioProbe _probe;

  RadioState _state = const RadioState();
  RadioState get state => _state;

  /// Steps that threw. Kept for tests and diagnostics; the session retries on
  /// the next handshake or radio change.
  int get faults => _faults;
  int _faults = 0;

  bool _started = false;
  StreamSubscription<Uint8List>? _framesSub;
  StreamSubscription<void>? _handshakeSub;
  bool _connected = false;
  int _connection = 0;
  bool _handshakePending = false;
  bool _busy = false;

  // Connection state.
  RadioKind _kind = RadioKind.unknown;
  bool _needsAppUpdate = false;
  ProvHelloReply? _hello;
  bool _channelsKnown = false;
  Map<int, String> _held = {};
  String? _radioKey;
  final Map<String, _RadioMemo> _memo = {};

  // Journal stream.
  RadioEventReader? _reader;
  int _journalId = 0;
  int _cursor = 0;
  int _reportFrom = 0;
  bool _reporting = false;
  Map<int, String> _reportBuild = {};
  Completer<void>? _reportDone;

  // The one Meshkeep exchange in flight.
  ProvClient? _client;
  ProvExchange? _activeExchange;
  Completer<ProvStep?>? _stepWaiter;
  EngineTimer? _exchangeTimer;
  bool _awaitingReadEvents = false;
  _SentReadEvents? _sentReadEvents;

  void start() {
    if (_started) return;
    _started = true;
    _connection = link.connection;
    _connected = link.isConnected;
    _framesSub = link.frames.listen(_onFrame);
    _handshakeSub = link.handshakes.listen((_) => _onHandshake());
    link.changes.addListener(_onLinkChanged);
    if (_connected && link.radioKey != null) {
      _handshakePending = true;
      _maybeWork();
    }
  }

  /// Completes once every started probe or renewal has finished.
  Future<void> settled() async {
    for (var i = 0; i < 65536 && _busy; i++) {
      await Future<void>.value();
    }
    for (var i = 0; i < 8; i++) {
      await Future<void>.value();
    }
    for (var i = 0; i < 65536 && _busy; i++) {
      await Future<void>.value();
    }
  }

  @override
  void dispose() {
    _framesSub?.cancel();
    _handshakeSub?.cancel();
    link.changes.removeListener(_onLinkChanged);
    _abortExchange();
    link.dispose();
    super.dispose();
  }

  // ---- connection and handshake triggers ----

  void _onLinkChanged() {
    final connected = link.isConnected;
    final conn = link.connection;
    if (!connected) {
      if (_connected || conn != _connection) {
        _connected = false;
        _connection = conn;
        _resetConnection();
      }
      return;
    }
    if (!_connected || conn != _connection) {
      _connected = true;
      _connection = conn;
      _resetConnection();
      _handshakePending = link.radioKey != null;
    }
    _maybeWork();
  }

  void _resetConnection() {
    _abortExchange();
    _reader = null;
    _kind = RadioKind.unknown;
    _needsAppUpdate = false;
    _hello = null;
    _channelsKnown = false;
    _held = {};
    _reportBuild = {};
    _reporting = false;
    _journalId = 0;
    _cursor = 0;
    _radioKey = null;
    _client = null;
    _handshakePending = false;
    _emit();
  }

  void _onHandshake() {
    if (!link.isConnected) return;
    if (_state.kind == RadioKind.stock || _needsAppUpdate) return;
    _handshakePending = true;
    _maybeWork();
  }

  void _maybeWork() {
    if (_busy || !_started) return;
    if (!link.isConnected || !_handshakePending) return;
    if (_state.kind == RadioKind.stock || _needsAppUpdate) {
      _handshakePending = false;
      return;
    }
    if (!link.idle) return;
    _handshakePending = false;
    _busy = true;
    final step = _cycle().catchError((Object _) {
      _faults++;
    });
    step.whenComplete(() {
      _busy = false;
      _maybeWork();
    });
  }

  // ---- frames and exchanges ----

  void _onFrame(Uint8List frame) {
    if (frame.isEmpty) return;
    if (frame[0] == cmdMeshkeep &&
        frame.length >= 2 &&
        frame[1] == _pushEventKind) {
      _onPush(frame);
    }
    if (frame[0] == respMeshkeep) {
      if (_awaitingReadEvents &&
          frame.length >= 4 &&
          frame[1] == _opReadEvents) {
        _onReadEventsReplyFrame(frame);
      }
      final exchange = _activeExchange;
      final waiter = _stepWaiter;
      if (exchange != null && waiter != null && !waiter.isCompleted) {
        final step = exchange.onFrame(frame: frame);
        if (step.kind != ProvStepKind.wait) {
          _exchangeTimer?.cancel();
          _exchangeTimer = null;
          waiter.complete(step);
        }
      }
    }
  }

  void _abortExchange() {
    _exchangeTimer?.cancel();
    _exchangeTimer = null;
    final waiter = _stepWaiter;
    _stepWaiter = null;
    if (waiter != null && !waiter.isCompleted) waiter.complete(null);
    _activeExchange = null;
    _awaitingReadEvents = false;
    final done = _reportDone;
    _reportDone = null;
    if (done != null && !done.isCompleted) done.complete();
    _reporting = false;
  }

  Future<ProvResponse?> _runExchange(ProvExchange e) async {
    if (_activeExchange != null) {
      e.dispose();
      return null;
    }
    _activeExchange = e;
    try {
      var step = e.start();
      while (true) {
        switch (step.kind) {
          case ProvStepKind.done:
            return step.response;
          case ProvStepKind.failed:
            return null;
          case ProvStepKind.wait:
            return null;
          case ProvStepKind.send:
            final waiter = Completer<ProvStep?>();
            _stepWaiter = waiter;
            _exchangeTimer?.cancel();
            _exchangeTimer = clock.at(clock.monoMs + radioHelloTimeoutMs, () {
              if (waiter.isCompleted) return;
              waiter.complete(e.onTimeout());
            });
            final frame = Uint8List.fromList(step.frame);
            try {
              await link.sendFrame(frame);
            } catch (_) {
              _exchangeTimer?.cancel();
              _exchangeTimer = null;
              if (identical(_stepWaiter, waiter)) _stepWaiter = null;
              return null;
            }
            final next = await waiter.future;
            _exchangeTimer?.cancel();
            _exchangeTimer = null;
            if (identical(_stepWaiter, waiter)) _stepWaiter = null;
            if (next == null || next.kind == ProvStepKind.failed) return null;
            if (next.kind == ProvStepKind.done) return next.response;
            step = next;
        }
      }
    } finally {
      if (identical(_activeExchange, e)) {
        _activeExchange = null;
        _exchangeTimer?.cancel();
        _exchangeTimer = null;
        _stepWaiter = null;
      }
      e.dispose();
    }
  }

  Future<ProvResponse?> _clientExchange(
    ProvExchange Function(ProvClient) build,
  ) {
    final client = _client;
    if (client == null) return Future.value(null);
    return _runExchange(build(client));
  }

  // ---- the session cycle ----

  Future<void> _cycle() async {
    final key = link.radioKey;
    final f = radioFrameBudget(isBle: link.isBle, mtu: link.mtu);
    if (f < radioFrameMin) {
      _setStock();
      return;
    }
    final renewal = _state.kind == RadioKind.meshkeep && _hello != null;
    _reader = null;
    final result = await _probe.probe(link, f);
    switch (result.outcome) {
      case RadioProbeOutcome.stock:
        _setStock();
        return;
      case RadioProbeOutcome.needsUpdate:
        _setNeedsUpdate(result.hello!);
        return;
      case RadioProbeOutcome.meshkeep:
        break;
    }
    final hello = result.hello!;
    _kind = RadioKind.meshkeep;
    _needsAppUpdate = false;
    _hello = hello;
    _radioKey = key;
    _journalId = hello.journalId;
    _client = ProvClient(f: result.frameBudget, firstTag: 1);

    if (!renewal) {
      final unix = clock.unixS;
      if (unix != null && unix > 0) {
        await _clientExchange((c) => c.setClock(unix: unix));
      }
    }

    final memo = key == null ? null : _memo[key];
    final journalId = memo?.journalId ?? 0;
    final cursor = memo?.cursor ?? 0;
    if (memo != null) {
      _held = Map.of(memo.channels);
      if (!renewal) _channelsKnown = false;
    } else if (!renewal) {
      _held = {};
      _channelsKnown = false;
    }
    _cursor = cursor;
    _reader = RadioEventReader(next: cursor);
    _emit();

    _awaitingReadEvents = true;
    _sentReadEvents = _SentReadEvents(journalId, cursor, memo != null);
    final resp = await _clientExchange(
      (c) => c.readEvents(journalId: journalId, cursor: cursor),
    );
    _awaitingReadEvents = false;
    _sentReadEvents = null;
    if (resp == null) {
      _reader = null;
      _reporting = false;
      _reportDone = null;
      _held = {};
      _channelsKnown = false;
      _emit();
      return;
    }
    final parsed = parseReadEventsReply(body: resp.body);
    if (parsed == null ||
        (resp.status != statusOk && resp.status != statusGap)) {
      _setStock();
      return;
    }
    _journalId = hello.journalId;
    if (_reporting) {
      Uint8List command;
      try {
        command = encodeCommand(
          cmd: const RadioCommand(
            kind: RadioCommandKind.reportState,
            all: true,
          ),
          peerVersion: hello.commandVersion,
        );
      } catch (_) {
        _reporting = false;
        _reportBuild = {};
        final done = _reportDone;
        _reportDone = null;
        if (done != null && !done.isCompleted) done.complete();
        _reader = null;
        _emit();
        return;
      }
      final report = await _clientExchange((c) => c.command(bytes: command));
      if (report == null || report.status != statusOk) {
        if (_reporting) {
          _reporting = false;
          _reportBuild = {};
          final done = _reportDone;
          _reportDone = null;
          if (done != null && !done.isCompleted) done.complete();
          _reader = null;
          _emit();
        }
        return;
      }
      final done = _reportDone;
      if (_reporting && done != null) await done.future;
    }
    _client = null;
  }

  void _onReadEventsReplyFrame(Uint8List frame) {
    if (frame.length < 4) return;
    final status = frame[3];
    final parsed = parseReadEventsReply(body: Uint8List.sublistView(frame, 4));
    if (parsed == null) return;
    final reader = _reader;
    if (reader == null) return;
    reader.restart(status: status, reply: parsed);
    final sent = _sentReadEvents;
    if (status == statusOk && (sent?.hadMemo ?? false)) {
      final key = _radioKey;
      final memo = key == null ? null : _memo[key];
      if (memo != null) {
        _held = Map.of(_held);
        _channelsKnown = memo.listKnown;
        _emit();
      }
      return;
    }
    // GAP, or no stored cursor: the journal cannot be trusted to name every
    // channel, so ask for a full ReportState and collect up to ReportDone.
    _channelsKnown = false;
    _held = {};
    _reportBuild = {};
    _reporting = true;
    _reportFrom = parsed.nextSequence;
    final done = _reportDone;
    if (done == null || done.isCompleted) {
      _reportDone = Completer<void>();
    }
    _emit();
  }

  void _onPush(Uint8List frame) {
    final reader = _reader;
    if (reader == null) return;
    final record = reader.onFrame(frame: frame);
    if (record == null) return;
    _handleEventRecord(record);
  }

  void _handleEventRecord(RadioEventRecord record) {
    final seq = record.sequence;
    _cursor = seq + 1;
    RadioEvent? event;
    try {
      event = decodeEvent(bytes: record.bytes);
    } catch (_) {
      event = null;
    }
    if (event != null) {
      switch (event.kind) {
        case RadioEventKind.channel:
          final ch = event.channel;
          if (ch != null) {
            final name = event.name ?? '';
            if (_reporting) {
              if (seq >= _reportFrom) _reportBuild[ch] = name;
            } else {
              _held = Map.of(_held)..[ch] = name;
            }
          }
        case RadioEventKind.channelRemoved:
          final ch = event.channel;
          if (ch != null) {
            if (_reporting) {
              if (seq >= _reportFrom) _reportBuild.remove(ch);
            } else {
              _held = Map.of(_held)..remove(ch);
            }
          }
        case RadioEventKind.reportDone:
          if (_reporting && seq >= _reportFrom) {
            _reporting = false;
            _channelsKnown = true;
            _held = Map.of(_reportBuild);
            _storeMemo();
            final done = _reportDone;
            _reportDone = null;
            if (done != null && !done.isCompleted) done.complete();
            _emit();
          }
        default:
          break;
      }
    }
    if (!_reporting && _channelsKnown) {
      _storeMemo();
      _emit();
    }
  }

  void _storeMemo() {
    final key = _radioKey;
    if (key == null) return;
    _memo[key] = _RadioMemo(
      journalId: _journalId,
      cursor: _cursor,
      channels: Map.of(_held),
      listKnown: true,
    );
  }

  void _setStock() {
    _reader = null;
    _client = null;
    _kind = RadioKind.stock;
    _needsAppUpdate = false;
    _hello = null;
    _channelsKnown = false;
    _held = {};
    _reportBuild = {};
    _reporting = false;
    _reportDone = null;
    _emit();
  }

  void _setNeedsUpdate(ProvHelloReply hello) {
    _reader = null;
    _client = null;
    _kind = RadioKind.meshkeep;
    _needsAppUpdate = true;
    _hello = hello;
    _channelsKnown = false;
    _held = {};
    _reportBuild = {};
    _reporting = false;
    _reportDone = null;
    _emit();
  }

  void _emit() {
    final next = RadioState(
      kind: _kind,
      needsAppUpdate: _needsAppUpdate,
      hello: _hello,
      channelsKnown: _channelsKnown,
      channels: Map.unmodifiable(Map.of(_held)),
    );
    if (next == _state) return;
    _state = next;
    notifyListeners();
  }
}
