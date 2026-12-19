// Meshkeep: one channel run in the app over a stock companion
// (meshkeep-spec#84). The core's member facade does the protocol and owns
// durability ordering; this engine feeds it what the companion hears, writes
// the records it asks for, acknowledges each once durable, and sends only
// the packets it releases. Ordinary channels and direct messages are left
// to the app.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge/api/error.dart';
import '../bridge/api/member.dart';
import '../bridge/api/rng.dart';
import '../bridge/api/store.dart';
import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import 'clock.dart';
import 'companion_link.dart';
import 'record_store.dart';

enum ChannelEngineState {
  /// Not started.
  stopped,

  /// Running.
  running,

  /// Stored state was written by a newer app; the channel does not run.
  needsNewerApp,

  /// No channel slot confirmed free on the companion: channel data queued
  /// while the app is away cannot be received. Show [noFreeSlotMessage].
  noSlot,
}

/// What the user is told in [ChannelEngineState.noSlot].
const String noFreeSlotMessage =
    'No free channel slot on the radio. Remove a channel, then join again.';

/// Where [secret] goes on [link]: the slot already holding it
/// ([holdsSecret] true), else the lowest slot that answered empty. A slot
/// that did not answer may hold someone's channel and is never chosen.
/// [index] is null when no slot can be used.
class SlotPick {
  const SlotPick(this.index, {required this.holdsSecret});

  final int? index;
  final bool holdsSecret;
}

SlotPick pickSlot(CompanionLink link, Uint8List secret) {
  for (final s in link.slots) {
    if (listEquals(s.secret, secret)) {
      return SlotPick(s.index, holdsSecret: true);
    }
  }
  final used = {
    for (final s in link.slots)
      if (!s.isFree) s.index,
    ...link.unknownSlots,
  };
  for (var i = 0; i < link.slotCount; i++) {
    if (!used.contains(i)) return SlotPick(i, holdsSecret: false);
  }
  return const SlotPick(null, holdsSecret: false);
}

/// Channel data frames kept while the core starts.
const int maxEarlyFrames = 1024;

/// Waits before retrying a failed history write; the last repeats.
const List<int> historyRetryMs = [1000, 10000, 60000, 600000];

class MeshkeepChannelEngine {
  MeshkeepChannelEngine({
    required this.link,
    required this.clock,
    required this.store,
    required this.secret,
    required this.senderPrefix,
    required this.terms,
    required this.slotName,
    required MkRng Function() rng,
    this.newMember = Member.new,
  }) : _rng = rng;

  final CompanionLink link;
  final EngineClock clock;
  final MeshkeepRecordStore store;

  /// The channel secret, 16 bytes.
  final Uint8List secret;

  /// The first 4 bytes of the companion's public key.
  final Uint8List senderPrefix;
  final InviteTerms terms;

  /// The name written to the companion's channel slot, at most 31 bytes.
  final String slotName;
  final MkRng Function() _rng;

  /// Makes the core's member. Tests give one that keeps what it made.
  final Member Function({
    required List<int> secret,
    required List<int> senderPrefix,
    required InviteTerms terms,
    required MkRng rng,
  })
  newMember;

  final _events = StreamController<MemberEvent>.broadcast(sync: true);
  final List<StreamSubscription<Object?>> _subs = [];
  Member? _member;
  EngineTimer? _timer;
  int? _timerAt;
  Future<void> _work = Future.value();
  bool _drainQueued = false;
  ChannelEngineState _state = ChannelEngineState.stopped;
  int? _slot;
  int _faults = 0;
  int _txOversize = 0;
  int? _connection;
  final Map<MessageId, OutboxState> _lastStates = {};
  MemberEvent? _pendingEvent;
  int _historyFailures = 0;
  EngineTimer? _historyTimer;
  bool _listening = false;
  bool _disposed = false;
  bool _drainOnly = false;

  /// Channel data heard before the core was started: the companion's offline
  /// queue arrives while records and history load.
  final List<Uint8List> _early = [];

  /// What the user interface is told, in the core's order.
  Stream<MemberEvent> get events => _events.stream;

  ChannelEngineState get state => _state;

  /// The companion slot holding this channel, once set.
  int? get slot => _slot;

  /// Steps that threw. Each is left; the next input drains the core again.
  int get faults => _faults;

  /// Transmits dropped because the raw packet was longer than [mkMaxRawTx].
  int get txOversize => _txOversize;

  /// A history write has failed and is being retried; nothing more is taken
  /// from the core until it succeeds.
  bool get historyFault => _pendingEvent != null && _historyFailures > 0;

  /// The engine only finishes its own outbox: no new sends and no member
  /// sync packets.
  bool get drainOnly => _drainOnly;

  void setDrainOnly() {
    _drainOnly = true;
  }

  /// Restores the stored records and history and starts the core, then
  /// follows the companion.
  Future<void> start() async {
    if (_member != null) return;
    // Before any await: the companion drains its queue while this loads.
    if (!_listening) {
      _listening = true;
      _subs.add(link.frames.listen(_onFrame));
    }
    final m = newMember(
      secret: secret,
      senderPrefix: senderPrefix,
      terms: terms,
      rng: _rng(),
    );
    // Disposed on every way out until the engine holds it.
    var held = false;
    try {
      final records = await store.loadRecords();
      for (final e in records.entries) {
        try {
          m.restore(key: e.key, value: e.value);
        } on MkError {
          // A newer record makes start refuse; a damaged one is left out.
        }
      }
      for (final h in await store.loadHistory()) {
        switch (h.kind) {
          case HistoryKind.heard:
            m.replayHeard(payload: h.payload!, received: h.received!);
          case HistoryKind.own:
            m.replayOwn(
              message: h.message!,
              senderTs: h.senderTs!,
              text: h.text!,
              received: h.senderTs!,
            );
          case HistoryKind.state:
            _lastStates[h.message!] = h.state!;
          case HistoryKind.message:
            // Radio journal history; the stock engine does not write it.
            break;
        }
      }
      try {
        m.start(monoMs: clock.monoMs, unixS: clock.unixS);
      } on MkError catch (e) {
        if (e.code != 'UnknownVersion') rethrow;
        _state = ChannelEngineState.needsNewerApp;
        _early.clear();
        return;
      }
      _member = m;
      held = true;
    } finally {
      if (!held) m.dispose();
    }
    _state = ChannelEngineState.running;
    final early = List.of(_early);
    _early.clear();
    early.forEach(_onFrame);
    _subs.add(
      link.readiness.listen((ready) {
        if (ready) _onReady();
      }),
    );
    if (link.isReady) _onReady();
    _schedule();
  }

  /// Completes once every input so far has been handled: records written
  /// and acknowledged, released packets handed to the companion.
  Future<void> settled() async {
    Future<void> w;
    do {
      w = _work;
      await w;
    } while (!identical(w, _work));
  }

  /// Queues a text. Returns its id, or null when refused (a `refused`
  /// event says why).
  MessageId? send(String text) {
    if (_drainOnly) return null;
    return _input<MessageId?>(
      (m, mono, unix) => m.send(monoMs: mono, unixS: unix, text: text),
    );
  }

  void discard(MessageId message) => _input(
    (m, mono, unix) => m.discard(monoMs: mono, unixS: unix, message: message),
  );

  void retry(MessageId message) => _input(
    (m, mono, unix) => m.retry(monoMs: mono, unixS: unix, message: message),
  );

  void fetchOlder(Uint8List depot) {
    if (_drainOnly) return;
    _input(
      (m, mono, unix) => m.fetchOlder(monoMs: mono, unixS: unix, depot: depot),
    );
  }

  void inviteChanged(InviteTerms terms) {
    if (_drainOnly) return;
    _input(
      (m, mono, unix) =>
          m.inviteChanged(monoMs: mono, unixS: unix, terms: terms),
    );
  }

  /// The channel in display order. An own message the outbox no longer
  /// holds shows the last state history recorded for it.
  List<ViewItem> viewItems() => [
    for (final i in _member?.viewItems() ?? const <ViewItem>[])
      if (i.state == null && i.id != null && _lastStates.containsKey(i.id))
        _withState(i, _lastStates[i.id]!)
      else
        i,
  ];

  /// What the core has heard from a pinned depot; null if not pinned or the
  /// engine is not running.
  DepotObservation? depotObservation(Uint8List depot) =>
      _member?.depotObservation(depot: depot);

  OutboxState? outboxState(MessageId message) =>
      _member?.outboxState(message: message);

  MemberStatus? status() => _member?.status();

  Future<void> dispose() async {
    // A drain still in flight must not arm a timer after this.
    _disposed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _timer?.cancel();
    _timer = null;
    _historyTimer?.cancel();
    _historyTimer = null;
    await settled();
    _member?.dispose();
    _member = null;
    _state = ChannelEngineState.stopped;
    await _events.close();
  }

  // ---- inputs ----

  T? _input<T>(T Function(Member m, int mono, int? unix) call) {
    final m = _member;
    if (m == null) return null;
    final r = call(m, clock.monoMs, clock.unixS);
    _schedule();
    return r;
  }

  void _onFrame(Uint8List f) {
    if (f.isEmpty) return;
    if (_member == null) {
      if (f[0] == mkRespChannelDataRecv && _early.length < maxEarlyFrames) {
        _early.add(Uint8List.fromList(f));
      }
      return;
    }
    switch (f[0]) {
      case mkPushLogRxData:
        if (f.length > 3) {
          final raw = Uint8List.sublistView(f, 3);
          // The signal reported with this frame goes in with this packet.
          final snr = _signed(f[1]);
          final rssi = _signed(f[2]);
          _input(
            (m, mono, unix) => m.onRxWithMeta(
              monoMs: mono,
              unixS: unix,
              raw: raw,
              snrX4: snr,
              rssi: rssi,
            ),
          );
        }
      case mkRespChannelDataRecv:
        // In drain mode companion channel data is dropped; depot
        // announcements still reach the member through the raw receive log
        // (PUSH_CODE_LOG_RX_DATA), as on stock firmware.
        if (_drainOnly) return;
        final d = ChannelDataFrame.parse(f);
        if (d == null || d.dataType != mkChannelDataType) return;
        if (_slot != null && d.slot != _slot) return;
        _input(
          (m, mono, unix) =>
              m.onChannelRecord(monoMs: mono, unixS: unix, record: d.data),
        );
    }
  }

  static int _signed(int b) => b > 127 ? b - 256 : b;

  void _onReady() {
    _enqueue(() async {
      if (!_drainOnly) await _ensureSlot();
      final m = _member;
      if (m == null) return;
      // Readiness also flips while the app re-reads its channel slots; tell
      // the core once per connection.
      if (_connection != link.connection) {
        _connection = link.connection;
        m.companionConnected(monoMs: clock.monoMs, unixS: clock.unixS);
      }
      await _drain();
    });
  }

  /// Puts the channel in a companion slot, so the companion decrypts and
  /// queues its channel data while the app is away.
  Future<void> _ensureSlot() async {
    final pick = pickSlot(link, secret);
    if (pick.holdsSecret) {
      _slot = pick.index;
      _slotFound();
      return;
    }
    final free = pick.index;
    if (free == null) {
      _slot = null;
      _state = ChannelEngineState.noSlot;
      return;
    }
    try {
      await link.setSlot(free, slotName, secret);
      _slot = free;
      _slotFound();
    } catch (_) {
      // Tried again at the next connect. A slot from an earlier connection
      // may no longer hold the channel.
      _slot = null;
    }
  }

  void _slotFound() {
    if (_state == ChannelEngineState.noSlot) {
      _state = ChannelEngineState.running;
    }
  }

  // ---- outputs ----

  void _schedule() {
    if (_drainQueued) return;
    _drainQueued = true;
    _enqueue(() {
      _drainQueued = false;
      return _drain();
    });
  }

  /// Runs [step] after the work before it. A step that throws does not stop
  /// the ones after it.
  void _enqueue(Future<void> Function() step) {
    _work = _work.then((_) => step()).catchError((Object e) {
      _faults++;
    });
  }

  /// Drains the core in order: each history event made durable before it
  /// is passed on and before the next output is taken, each record written
  /// and acknowledged, then every packet it releases to the companion.
  Future<void> _drain() async {
    final m = _member;
    if (m == null) return;
    while (true) {
      final pending = _pendingEvent;
      if (pending != null) {
        if (!await _recordHistory(pending)) {
          _retryHistory();
          _arm(m);
          return;
        }
        _pendingEvent = null;
        _historyFailures = 0;
        if (_member == null) return;
        _passOn(pending);
        continue;
      }
      final o = m.pollOutput();
      if (o == null) break;
      switch (o.kind) {
        case MemberOutputKind.event:
          _pendingEvent = o.event!;
        case MemberOutputKind.persist:
          var ok = true;
          try {
            await store.writeRecord(o.key!, Uint8List.fromList(o.value!));
          } catch (_) {
            ok = false;
          }
          if (_member == null) return;
          m.persistDone(monoMs: clock.monoMs, unixS: clock.unixS, ok: ok);
      }
    }
    while (link.isReady) {
      final tx = m.pollTransmit(monoMs: clock.monoMs, unixS: clock.unixS);
      if (tx == null) break;
      if (_drainOnly && tx.handle == null) {
        // Member sync packets: dropped, only the app's own outbox drains.
        continue;
      }
      if (tx.raw.length > mkMaxRawTx) {
        _txOversize++;
        continue;
      }
      try {
        await link.sendFrame(buildSendRawPacketFrame(tx.raw));
      } catch (_) {
        // The link went. The outbox recovers by its own timers.
        break;
      }
      if (_member == null) return;
    }
    _arm(m);
  }

  /// Writes the history entry an event carries, if any. False if the write
  /// failed.
  Future<bool> _recordHistory(MemberEvent e) async {
    final entry = switch (e.kind) {
      MemberEventKind.heard => HistoryEntry(
        kind: HistoryKind.heard,
        payload: e.payload,
        received: e.received,
      ),
      MemberEventKind.queued => HistoryEntry(
        kind: HistoryKind.own,
        message: e.message,
        senderTs: e.senderTs,
        text: e.text,
      ),
      MemberEventKind.state => HistoryEntry(
        kind: HistoryKind.state,
        message: e.message,
        state: e.state,
      ),
      _ => null,
    };
    if (entry == null) return true;
    try {
      await store.appendHistory(entry);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _passOn(MemberEvent e) {
    if (e.kind == MemberEventKind.state) {
      _lastStates[e.message!] = e.state!;
    }
    _events.add(e);
  }

  void _retryHistory() {
    if (_disposed) return;
    final wait =
        historyRetryMs[_historyFailures < historyRetryMs.length
            ? _historyFailures
            : historyRetryMs.length - 1];
    _historyFailures++;
    _historyTimer?.cancel();
    _historyTimer = clock.at(clock.monoMs + wait, () {
      _historyTimer = null;
      _schedule();
    });
  }

  void _arm(Member m) {
    if (_disposed) return;
    final at = m.nextDeadline();
    if (at == _timerAt) return;
    _timer?.cancel();
    _timer = null;
    _timerAt = at;
    if (at == null) return;
    // Transmits are polled after every call and when the link becomes ready
    // (_drain); the deadline is only for the core's timers.
    _timer = clock.at(at, () {
      _timer = null;
      _timerAt = null;
      _input((m, mono, unix) => m.tick(monoMs: mono, unixS: unix));
    });
  }

  static ViewItem _withState(ViewItem i, OutboxState state) => ViewItem(
    kind: i.kind,
    label: i.label,
    id: i.id,
    text: i.text,
    senderTs: i.senderTs,
    received: i.received,
    state: state,
    conflictA: i.conflictA,
    conflictB: i.conflictB,
    stream: i.stream,
    gapFrom: i.gapFrom,
    gapTo: i.gapTo,
    expired: i.expired,
    sequence: i.sequence,
  );
}
