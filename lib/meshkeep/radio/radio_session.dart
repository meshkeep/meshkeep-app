// Meshkeep: the radio session after the stock handshake (meshkeep-spec#329,
// companion protocol). It probes the radio, sets its clock, reads the journal
// from the durable cursor, applies each event with its cursor in one durable
// step (meshkeep-spec#330), asks for a full ReportState when the journal
// cannot name the channels, and renews after each stock handshake command.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../bridge/api/provision.dart';
import '../bridge/api/radio.dart';
import '../bridge/api/store.dart';
import '../engine/clock.dart';
import '../provision/frames.dart';
import 'radio_cursor_store.dart';
import 'radio_probe.dart';
import 'radio_state.dart';

const int _opReadEvents = 0x06;
const int _pushEventKind = 0x01;

class _SentReadEvents {
  _SentReadEvents(this.journalId, this.cursor, this.hadCursor, this.listKnown);

  final int journalId;
  final int cursor;
  final bool hadCursor;
  final bool listKnown;
}

/// The outcome of one Meshkeep radio command.
class RadioCommandResult {
  const RadioCommandResult._(this.ok, this.refused, this.status);

  const RadioCommandResult.ok() : this._(true, false, statusOk);
  const RadioCommandResult.lost() : this._(false, false, null);
  const RadioCommandResult.refused(int status) : this._(false, true, status);

  final bool ok;

  /// True when the radio answered non-OK; [reason] is its status name.
  final bool refused;
  final int? status;

  String? get reason => status == null ? null : statusName(status!);
}

/// One journal event after its effects and cursor were stored durably.
class AppliedRadioEvent {
  const AppliedRadioEvent(this.sequence, this.event, this.journalId);

  final int sequence;
  final RadioEvent? event;
  final int journalId;
}

/// One radio connection's Meshkeep detection and event session.
class RadioSession extends ChangeNotifier {
  RadioSession({
    required this.link,
    required this.clock,
    RadioCursorStore? cursorStore,
  }) : cursorStore = cursorStore ?? MemoryRadioCursorStore(),
       _probe = RadioProbe(clock: clock);

  final RadioConnection link;
  final EngineClock clock;
  final RadioProbe _probe;

  RadioCursorStore cursorStore;

  final _applied = StreamController<AppliedRadioEvent>.broadcast(sync: true);
  final _gaps = StreamController<void>.broadcast(sync: true);
  final _progress = StreamController<void>.broadcast(sync: true);

  /// Journal events whose effects and cursor were durably stored, in order.
  Stream<AppliedRadioEvent> get events => _applied.stream;

  /// A GAP was reported and ReportState sent for all channels.
  Stream<void> get gaps => _gaps.stream;

  /// Connection, session and catch-up changes, for pending sends.
  Stream<void> get progress => _progress.stream;

  /// Changes each time a new HELLO/READ_EVENTS cycle starts.
  int get sessionSerial => _sessionSerial;
  int _sessionSerial = 0;

  /// True once READ_EVENTS has applied every event up to the next sequence
  /// the current session's HELLO gave.
  bool get caughtUpToHello => _caughtUp;
  bool _caughtUp = false;
  int _helloNext = 0;

  RadioState _state = const RadioState();
  RadioState get state => _state;

  /// The connected radio's public key as hex, once known.
  String? get radioKey => _radioKey ?? link.radioKey;

  /// The connected radio's name, when the link knows it.
  String? get radioName => link.radioName;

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

  // Journal stream and its durable cursor.
  RadioEventReader? _reader;
  int _journalId = 0;
  int _cursorJournalId = 0;
  int _cursor = 0;
  bool _commitBlocked = false;
  Future<void>? _eventWork;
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
  final List<Completer<void>> _opWaiters = [];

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

  /// Completes once every started probe, renewal and event commit has
  /// finished.
  Future<void> settled() async {
    for (var round = 0; round < 65536; round++) {
      final work = _eventWork;
      if (work != null) await work;
      for (var i = 0; i < 4; i++) {
        await Future<void>.value();
      }
      if (!_busy && identical(work, _eventWork)) {
        for (var i = 0; i < 8; i++) {
          await Future<void>.value();
        }
        if (!_busy && identical(work, _eventWork)) return;
      }
    }
  }

  /// Runs a meshkeep op once the session is idle; false on stock or failure.
  Future<bool> _sessionOp(ProvExchange Function(ProvClient) build) async {
    final resp = await _sessionOpResponse(build);
    return resp != null && resp.status == statusOk;
  }

  Future<ProvResponse?> _sessionOpResponse(
    ProvExchange Function(ProvClient) build,
  ) async {
    while (true) {
      if (!_started || !link.isConnected) return null;
      if (_kind == RadioKind.stock || _needsAppUpdate) return null;
      if (!_busy &&
          !_commitBlocked &&
          _kind == RadioKind.meshkeep &&
          _hello != null &&
          _client != null) {
        break;
      }
      await _nextOpWake();
    }
    _busy = true;
    ProvResponse? resp;
    try {
      final client = _client!;
      resp = await _runExchange(build(client));
    } catch (_) {
      resp = null;
    } finally {
      _busy = false;
      _pokeOps();
    }
    _maybeWork();
    return resp;
  }

  Future<void> _nextOpWake() {
    final c = Completer<void>();
    _opWaiters.add(c);
    return c.future;
  }

  void _pokeOps() {
    final waiters = List.of(_opWaiters);
    _opWaiters.clear();
    for (final c in waiters) {
      if (!c.isCompleted) c.complete();
    }
  }

  /// Sends CONFIGURE kind 2 with an invite.
  Future<bool> configureInvite(String text) {
    final bytes = utf8.encode(text);
    return _sessionOp((c) => c.configureInvite(text: bytes));
  }

  /// Sends CONFIGURE kind 3 removing [channel].
  Future<bool> configureRemove(int channel) =>
      _sessionOp((c) => c.configureRemove(ch: channel));

  /// Sends one core command through COMMAND.
  Future<bool> command(RadioCommand cmd) async {
    final result = await commandResult(cmd);
    return result.ok;
  }

  /// Sends one core command and keeps the radio's non-OK reply distinct
  /// from a lost reply.
  Future<RadioCommandResult> commandResult(RadioCommand cmd) async {
    final hello = _hello;
    if (hello == null) return const RadioCommandResult.lost();
    Uint8List bytes;
    try {
      bytes = encodeCommand(cmd: cmd, peerVersion: hello.commandVersion);
    } catch (_) {
      return const RadioCommandResult.lost();
    }
    final resp = await _sessionOpResponse((c) => c.command(bytes: bytes));
    if (resp == null) return const RadioCommandResult.lost();
    if (resp.status == statusOk) return const RadioCommandResult.ok();
    return RadioCommandResult.refused(resp.status);
  }

  @override
  void dispose() {
    _framesSub?.cancel();
    _handshakeSub?.cancel();
    link.changes.removeListener(_onLinkChanged);
    _abortExchange();
    _started = false;
    _pokeOps();
    _applied.close();
    _gaps.close();
    _progress.close();
    link.dispose();
    super.dispose();
  }

  void _notifyProgress() {
    if (!_started || _progress.isClosed) return;
    _progress.add(null);
  }

  void _updateCaughtUp() {
    if (_cursorJournalId == _journalId && _cursor >= _helloNext) {
      _caughtUp = true;
    }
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
    _cursorJournalId = 0;
    _cursor = 0;
    _commitBlocked = false;
    _radioKey = null;
    _client = null;
    _handshakePending = false;
    _helloNext = 0;
    _caughtUp = false;
    _sessionSerial++;
    _emit();
    _notifyProgress();
    _pokeOps();
  }

  void _onHandshake() {
    if (!link.isConnected) return;
    if (_state.kind == RadioKind.stock || _needsAppUpdate) return;
    _handshakePending = true;
    _pokeOps();
    _maybeWork();
  }

  void _maybeWork() {
    if (_busy || !_started) return;
    if (!link.isConnected || !_handshakePending) {
      _pokeOps();
      return;
    }
    if (_state.kind == RadioKind.stock || _needsAppUpdate) {
      _handshakePending = false;
      _pokeOps();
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
      _pokeOps();
      _maybeWork();
    });
  }

  // ---- frames and exchanges ----

  void _onFrame(Uint8List frame) {
    // The background service keeps the link up with no resume callback, so a
    // frame catches up deadlines that fell during suspend.
    clock.recheck();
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
    _commitBlocked = false;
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
    _helloNext = hello.nextSequence;
    _caughtUp = false;
    _sessionSerial++;
    _client = ProvClient(f: result.frameBudget, firstTag: 1);
    _notifyProgress();

    if (!renewal) {
      final unix = clock.unixS;
      if (unix != null && unix > 0) {
        await _clientExchange((c) => c.setClock(unix: unix));
      }
    }

    RadioCursor? stored;
    if (key != null) {
      try {
        stored = await cursorStore.loadCursor(key);
      } catch (_) {
        stored = null;
      }
    }
    if (stored != null) {
      _held = Map.of(stored.channels);
      _channelsKnown = stored.listKnown;
      _cursorJournalId = stored.journalId;
      _cursor = stored.nextSequence;
    } else {
      _held = {};
      _channelsKnown = false;
      _cursorJournalId = hello.journalId;
      _cursor = 0;
    }
    final journalId = stored?.journalId ?? 0;
    final cursor = stored?.nextSequence ?? 0;
    _reader = RadioEventReader(next: cursor);
    _emit();

    _awaitingReadEvents = true;
    _sentReadEvents = _SentReadEvents(
      journalId,
      cursor,
      stored != null,
      stored?.listKnown ?? false,
    );
    final resp = await _clientExchange(
      (c) => c.readEvents(journalId: journalId, cursor: cursor),
    );
    _awaitingReadEvents = false;
    _sentReadEvents = null;
    if (resp == null) {
      _reader = null;
      _client = null;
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
        _client = null;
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
          _client = null;
          _emit();
        }
        return;
      }
      final done = _reportDone;
      if (_reporting && done != null) await done.future;
    }
    _pokeOps();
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
    if (status == statusOk && (sent?.hadCursor ?? false)) {
      _cursorJournalId = sent!.journalId;
      _cursor = sent.cursor;
      _held = Map.of(_held);
      _channelsKnown = sent.listKnown;
      _emit();
      if (_channelsKnown) {
        _updateCaughtUp();
        _notifyProgress();
        return;
      }
    } else {
      // GAP, or no stored cursor: the journal cannot be trusted to name
      // every channel, so ask for a full ReportState and collect up to
      // ReportDone. A new journal, or a cursor above its next sequence,
      // starts the applied cursor afresh; events already at or below the old
      // cursor for the same journal are skipped.
      if (sent == null ||
          sent.journalId != _journalId ||
          sent.cursor > parsed.nextSequence) {
        _cursor = 0;
      }
      _cursorJournalId = _journalId;
    }
    _channelsKnown = false;
    _held = {};
    _reportBuild = {};
    _reporting = true;
    _reportFrom = parsed.nextSequence;
    final done = _reportDone;
    if (done == null || done.isCompleted) {
      _reportDone = Completer<void>();
    }
    if (status != statusOk) _gaps.add(null);
    _emit();
    _updateCaughtUp();
    _notifyProgress();
  }

  void _onPush(Uint8List frame) {
    if (_commitBlocked) return;
    final reader = _reader;
    if (reader == null) return;
    final record = reader.onFrame(frame: frame);
    if (record == null) return;
    final prev = _eventWork;
    final next =
        (prev == null
                ? Future<void>.value()
                : prev.then((_) => Future<void>.value()))
            .then((_) => _processRecord(record))
            .catchError((Object _) {
              _faults++;
            });
    _eventWork = next;
  }

  List<HistoryEntry> _eventEffects(RadioEvent e) {
    switch (e.kind) {
      case RadioEventKind.queued:
        final id = e.id;
        final ts = e.senderTs;
        final text = e.text;
        if (id == null || ts == null || text == null) return const [];
        return [
          HistoryEntry(
            kind: HistoryKind.own,
            message: id,
            senderTs: ts,
            text: text,
            reference: e.reference,
          ),
        ];
      case RadioEventKind.state:
        final id = e.id;
        final state = e.state;
        if (id == null || state == null) return const [];
        return [
          HistoryEntry(kind: HistoryKind.state, message: id, state: state),
        ];
      case RadioEventKind.message:
        final id = e.id;
        final ts = e.senderTs;
        final text = e.text;
        if (id == null || ts == null || text == null) return const [];
        return [
          HistoryEntry(
            kind: HistoryKind.message,
            message: id,
            senderTs: ts,
            text: text,
            received: clock.unixS ?? ts,
          ),
        ];
      case RadioEventKind.heard:
        final payload = e.payload;
        final received = e.received;
        if (payload == null || received == null) return const [];
        return [
          HistoryEntry(
            kind: HistoryKind.heard,
            payload: payload,
            received: received,
          ),
        ];
      default:
        return const [];
    }
  }

  Future<void> _processRecord(RadioEventRecord record) async {
    if (_commitBlocked) return;
    final seq = record.sequence;
    RadioEvent? event;
    try {
      event = decodeEvent(bytes: record.bytes);
    } catch (_) {
      event = null;
    }
    final journalId = _journalId;
    if (_cursorJournalId == journalId && seq < _cursor) {
      return;
    }
    var nextHeld = Map<int, String>.of(_held);
    var nextReportBuild = Map<int, String>.of(_reportBuild);
    var nextReporting = _reporting;
    var nextChannelsKnown = _channelsKnown;
    var completedReport = false;
    if (event != null) {
      switch (event.kind) {
        case RadioEventKind.channel:
          final ch = event.channel;
          if (ch != null) {
            final name = event.name ?? '';
            if (nextReporting) {
              if (seq >= _reportFrom) nextReportBuild[ch] = name;
            } else {
              nextHeld[ch] = name;
            }
          }
        case RadioEventKind.channelRemoved:
          final ch = event.channel;
          if (ch != null) {
            if (nextReporting) {
              if (seq >= _reportFrom) nextReportBuild.remove(ch);
            } else {
              nextHeld.remove(ch);
            }
          }
        case RadioEventKind.reportDone:
          if (nextReporting && seq >= _reportFrom) {
            nextReporting = false;
            nextChannelsKnown = true;
            nextHeld = Map.of(nextReportBuild);
            completedReport = true;
          }
        default:
          break;
      }
    }
    final effects = event == null
        ? const <HistoryEntry>[]
        : _eventEffects(event);
    final key = _radioKey;
    final nextSeq = seq + 1;
    if (key != null) {
      try {
        await cursorStore.commit(
          radioKey: key,
          cursor: RadioCursor(
            journalId: journalId,
            nextSequence: nextSeq,
            listKnown: nextChannelsKnown,
            channels: Map.unmodifiable(nextHeld),
          ),
          channel: effects.isEmpty ? null : event?.channel,
          effects: effects,
        );
      } catch (_) {
        _faults++;
        _commitBlocked = true;
        _reader = null;
        _client = null;
        _reporting = false;
        _reportBuild = {};
        final done = _reportDone;
        _reportDone = null;
        if (done != null && !done.isCompleted) done.complete();
        _emit();
        return;
      }
    }
    if (_commitBlocked) return;
    if (event != null &&
        event.kind == RadioEventKind.channelRemoved &&
        event.channel != null &&
        key != null) {
      try {
        await cursorStore.pruneHistory(radioKey: key, channel: event.channel!);
      } catch (_) {
        _faults++;
      }
    }
    _cursorJournalId = journalId;
    _cursor = nextSeq;
    _held = nextHeld;
    _reportBuild = nextReportBuild;
    _reporting = nextReporting;
    _channelsKnown = nextChannelsKnown;
    if (completedReport) {
      final done = _reportDone;
      _reportDone = null;
      if (done != null && !done.isCompleted) done.complete();
    }
    _applied.add(AppliedRadioEvent(seq, event, journalId));
    _emit();
    final wasCaughtUp = _caughtUp;
    _updateCaughtUp();
    if (_caughtUp != wasCaughtUp) _notifyProgress();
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
    _commitBlocked = false;
    _caughtUp = false;
    _emit();
    _notifyProgress();
    _pokeOps();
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
    _commitBlocked = false;
    _caughtUp = false;
    _emit();
    _notifyProgress();
    _pokeOps();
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
