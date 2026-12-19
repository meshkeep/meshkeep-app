// Meshkeep: the channel engine for a channel the Meshkeep radio runs
// (meshkeep-spec#330, #331). It is the second engine behind [ChannelRunner]:
// the radio owns the outbox and member sync, its journal supplies the events,
// and this engine applies them to the same history and view the stock engine
// uses, emits the same [MemberEvent]s for the channel screen, and sends the
// few commands the user asks for.

import 'dart:async';
import 'dart:typed_data';

import '../bridge/api/error.dart';
import '../bridge/api/keys.dart';
import '../bridge/api/member.dart';
import '../bridge/api/radio.dart';
import '../bridge/api/record.dart';
import '../bridge/api/store.dart';
import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import '../engine/channel_engine.dart' show ChannelEngineState;
import '../engine/channel_runner.dart';
import '../engine/clock.dart';
import '../ui/strings.dart';
import '../util/hex.dart';
import 'install_id.dart';
import 'radio_cursor_store.dart';
import 'radio_session.dart';
import 'radio_state.dart' show RadioKind;

class _Origin {
  const _Origin(this.key, this.name);

  final String key;
  final String name;
}

class _PendingSend {
  _PendingSend({
    required this.reference,
    required this.text,
    required this.radioKey,
    required this.radioName,
    required this.senderTs,
    required this.syntheticId,
    required this.sentSession,
    this.error,
  });

  factory _PendingSend.fromRecord(PendingRadioSend s) => _PendingSend(
    reference: Uint8List.fromList(s.reference),
    text: s.text,
    radioKey: s.radioKey,
    radioName: s.radioName,
    senderTs: s.senderTs,
    syntheticId: pendingSendMessageId(s.reference),
    sentSession: -1,
    error: s.error,
  )..failed = true;

  final Uint8List reference;
  final String text;
  final String radioKey;
  final String radioName;
  final int senderTs;
  final MessageId syntheticId;
  final int sentSession;
  String? error;
  bool failed = false;
  bool inflight = false;
  bool queuedSeen = false;
  bool removed = false;
  String? lastAttemptToken;

  PendingRadioSend toRecord(int channel) => PendingRadioSend(
    radioKey: radioKey,
    radioName: radioName,
    channel: channel,
    reference: reference,
    text: text,
    senderTs: senderTs,
    error: error,
  );
}

/// One Meshkeep channel run by the radio in front of the app.
class RadioChannelEngine implements ChannelRunner {
  RadioChannelEngine({
    required this.radio,
    required this.clock,
    required this.store,
    required this.radioKey,
    required this.secret,
    required this.channelHash,
    this.installId,
    this.install,
    this.depots = const [],
    this.validFrom = 0,
    this.validUntil = 0xffffffff,
  }) : _keys = ChannelKeys.fromSecret(secret: secret);

  final RadioSession radio;
  final EngineClock clock;
  final RadioCursorStore store;
  final String radioKey;
  final Uint8List secret;
  final int channelHash;

  /// This install's 8-byte ID, for telling its own sends from another phone's
  /// on the same radio. Null until the app's stored ID is loaded.
  final Uint8List? installId;

  /// The install ID and counter; tests pass one fixed, the app loads or
  /// creates the stored one.
  final InstallId? install;

  /// The depots pinned in the invite, for an earlier-on-depot report on GAP.
  final List<Uint8List> depots;

  /// The invite's validity window, judged by the phone's clock, both ends
  /// included.
  final int validFrom;
  final int validUntil;

  InstallId? _install;
  String _currentKey = '';
  final Map<String, String> _radioNames = {};
  final List<_PendingSend> _pending = [];
  final Map<MessageId, _PendingSend> _pendingBySynthetic = {};
  final Map<MessageId, _Origin> _originById = {};
  int _radioEpoch = 0;
  bool _ready = false;
  Future<void> _work = Future<void>.value();

  final ChannelKeys _keys;
  final _view = ChannelView();
  final _events = StreamController<MemberEvent>.broadcast(sync: true);
  final _notices = StreamController<String>.broadcast(sync: true);
  final List<StreamSubscription<Object?>> _subs = [];

  /// Radio error and no-reply notices for the channel screen.
  Stream<String> get notices => _notices.stream;
  final Set<MessageId> _ownIds = {};
  final Map<String, bool> _earlier = {};
  bool _gapEarlier = false;
  LongMessageDecoder? _decoder;
  ChannelEngineState _state = ChannelEngineState.stopped;
  bool _started = false;
  bool _disposed = false;

  @override
  Stream<MemberEvent> get events => _events.stream;

  @override
  ChannelEngineState get state => _state;

  @override
  int? get slot => null;

  @override
  Future<void> start() async {
    if (_started) return;
    _started = true;
    var loaded = false;
    final bufferedEvents = <AppliedRadioEvent>[];
    var bufferedGap = false;
    _subs.add(
      radio.events.listen((e) {
        if (loaded) {
          _onRadioEvent(e);
        } else {
          bufferedEvents.add(e);
        }
      }),
    );
    _subs.add(
      radio.gaps.listen((_) {
        if (loaded) {
          _onGap();
        } else {
          bufferedGap = true;
        }
      }),
    );
    _subs.add(radio.progress.listen((_) => _onRadioChanged()));
    radio.addListener(_onRadioChanged);
    _currentKey = radioKey;
    final name = radio.radioName;
    if (name != null && name.isNotEmpty) _radioNames[_currentKey] = name;
    RadioHistorySnapshot snapshot;
    try {
      snapshot = await store.loadSnapshot(
        radioKey: _currentKey,
        channel: channelHash,
      );
      await _ensureInstall();
      await _loadPendingStore();
    } catch (_) {
      radio.removeListener(_onRadioChanged);
      for (final s in _subs) {
        await s.cancel();
      }
      _subs.clear();
      _started = false;
      rethrow;
    }
    if (_disposed) return;
    for (final h in snapshot.history) {
      _replay(h, originKey: _currentKey);
    }
    final covered = snapshot.cursor;
    loaded = true;
    _ready = true;
    for (final rec in bufferedEvents) {
      if (covered != null &&
          rec.journalId == covered.journalId &&
          rec.sequence < covered.nextSequence) {
        continue;
      }
      _onRadioEvent(rec);
    }
    if (bufferedGap) _onGap();
    _state = ChannelEngineState.running;
    _onRadioChanged();
  }

  Future<void> _ensureInstall() async {
    final given = install;
    if (given != null) {
      _install = given;
      return;
    }
    final raw = installId;
    if (raw != null) {
      _install = InstallId.memory(raw);
      return;
    }
    _install = await InstallId.loadOrCreate();
  }

  Future<void> _loadPendingStore() async {
    List<PendingRadioSend> stored;
    try {
      stored = await store.loadPendingSends(channel: channelHash);
    } catch (_) {
      return;
    }
    for (final s in stored) {
      if (s.channel != channelHash) continue;
      final id = pendingSendMessageId(s.reference);
      if (_pendingBySynthetic.containsKey(id)) continue;
      final p = _PendingSend.fromRecord(s);
      _pending.add(p);
      _pendingBySynthetic[id] = p;
    }
  }

  void _replay(HistoryEntry h, {String? originKey}) {
    final key = originKey ?? _currentKey;
    switch (h.kind) {
      case HistoryKind.heard:
        final payload = h.payload;
        final received = h.received;
        if (payload != null && received != null) {
          _applyHeard(payload, received, live: false);
        }
      case HistoryKind.own:
        final id = h.message;
        final ts = h.senderTs;
        final text = h.text;
        if (id != null && ts != null && text != null) {
          _originById[id] = _origin(key);
          final pending = _pendingForRef(h.reference);
          if (pending != null) _removePending(pending);
          if (_ownRef(h.reference)) _ownIds.add(id);
          try {
            _view.insertOwn(
              id: id,
              senderTs: ts,
              text: text,
              receivedUnixS: ts,
            );
          } on MkError {
            // A damaged entry is left out, as the stock engine leaves one.
          }
        }
      case HistoryKind.state:
        final id = h.message;
        final state = h.state;
        if (id != null && state != null) {
          _originById.putIfAbsent(id, () => _origin(key));
          try {
            _view.setState(id: id, state: state);
          } on MkError {
            // Ignore a damaged state entry.
          }
        }
      case HistoryKind.message:
        final id = h.message;
        final ts = h.senderTs;
        final text = h.text;
        if (id != null && ts != null && text != null) {
          _insertDecoded(
            id: id,
            senderTs: ts,
            text: text,
            received: h.received ?? ts,
          );
        }
    }
  }

  /// Applies a Heard payload to the view. A coded piece is decoded by the
  /// app's core, as raw packets are on the stock path; the decoded message
  /// is returned when a piece completes one.
  MemberEvent? _applyHeard(
    Uint8List payload,
    int received, {
    required bool live,
  }) {
    OpenedRecord opened;
    try {
      opened = _keys.openPayload(payload: payload);
    } on MkError {
      return null;
    }
    if (!opened.readable || opened.content?.kind != ContentKind.coded) {
      try {
        _view.insertRecord(opened: opened, receivedUnixS: received);
      } on MkError {
        // Unreadable record still marks its slot where the core allows it.
      }
      return null;
    }
    try {
      _view.insertRecord(opened: opened, receivedUnixS: received);
    } on MkError {
      // The slot is marked when this core understands the header.
    }
    try {
      final dec = (_decoder ??= LongMessageDecoder.fromSecret(
        secret: secret,
      )).addPayload(payload: payload);
      if (dec == null) return null;
      _insertDecoded(
        id: dec.message,
        senderTs: dec.header.timestamp,
        text: dec.text,
        received: received,
      );
      if (!live) return null;
      return MemberEvent(
        kind: MemberEventKind.message,
        message: dec.message,
        senderTs: dec.header.timestamp,
        text: dec.text,
      );
    } on MkError {
      return null;
    }
  }

  void _insertDecoded({
    required MessageId id,
    required int senderTs,
    required String text,
    required int received,
  }) {
    try {
      _view.insertDecoded(
        header: RecordHeaderFields(
          version: 1,
          kind: 1,
          attempt: 0,
          senderPrefix: id.senderPrefix,
          senderEpoch: id.senderEpoch,
          sequence: id.sequence,
          timestamp: senderTs,
        ),
        digest: id.digest,
        text: text,
        receivedUnixS: received,
      );
    } on MkError {
      // A malformed identity is left out.
    }
  }

  bool _ownRef(Uint8List? ref) {
    final id = _install?.id ?? installId;
    if (id == null || ref == null || id.length < 8 || ref.length < 8) {
      return false;
    }
    for (var i = 0; i < 8; i++) {
      if (ref[i] != id[i]) return false;
    }
    return true;
  }

  String _shortKey(String key) => key.length > 8 ? key.substring(0, 8) : key;

  _Origin _origin(String key) => _Origin(key, _nameFor(key));

  String _nameFor(String key) {
    final cached = _radioNames[key];
    if (cached != null && cached.isNotEmpty) return cached;
    final live = radio.radioName;
    if (key == _connectedKey() && live != null && live.isNotEmpty) {
      return live;
    }
    return _shortKey(key);
  }

  String? _connectedKey() {
    if (radio.state.kind != RadioKind.meshkeep) return null;
    final key = radio.radioKey;
    if (key == null || key.isEmpty) return null;
    return key;
  }

  void _onRadioChanged() {
    if (_disposed || !_ready) return;
    final key = _connectedKey();
    if (key != null) {
      final name = radio.radioName;
      if (name != null && name.isNotEmpty) _radioNames[key] = name;
      if (key != _currentKey) {
        _currentKey = key;
        _loadRadioSnapshot(key);
        _emitRefresh();
      }
    }
    _maybeResendPending();
  }

  void _loadRadioSnapshot(String key) {
    final epoch = ++_radioEpoch;
    unawaited(
      store
          .loadSnapshot(radioKey: key, channel: channelHash)
          .then((snap) {
            if (_disposed || epoch != _radioEpoch || key != _currentKey) {
              return;
            }
            for (final h in snap.history) {
              _replay(h, originKey: key);
            }
            _emitRefresh();
          })
          .catchError((Object _) {}),
    );
  }

  void _onRadioEvent(AppliedRadioEvent record) {
    if (_disposed) return;
    final event = record.event;
    if (event == null) return;
    switch (event.kind) {
      case RadioEventKind.storageFault:
        _emit(const MemberEvent(kind: MemberEventKind.storageFault));
        return;
      case RadioEventKind.storageRecovered:
        _emit(const MemberEvent(kind: MemberEventKind.storageRecovered));
        return;
      default:
        break;
    }
    if (event.channel != null && event.channel != channelHash) return;
    switch (event.kind) {
      case RadioEventKind.queued:
        final id = event.id;
        final ts = event.senderTs;
        final text = event.text;
        if (id == null || ts == null || text == null) return;
        final ref = event.reference;
        final pending = _pendingForRef(ref);
        if (pending != null) {
          pending.queuedSeen = true;
          _removePending(pending);
        }
        final own = _ownRef(ref);
        if (own) _ownIds.add(id);
        _originById[id] = _origin(_currentKey);
        try {
          _view.insertOwn(
            id: id,
            senderTs: ts,
            text: text,
            receivedUnixS: clock.unixS ?? ts,
          );
        } on MkError {
          // Ignore a malformed identity.
        }
        if (own) {
          _emit(
            MemberEvent(
              kind: MemberEventKind.queued,
              message: id,
              senderTs: ts,
              text: text,
            ),
          );
        } else {
          _emit(
            MemberEvent(
              kind: MemberEventKind.message,
              message: id,
              senderTs: ts,
              text: text,
            ),
          );
        }
      case RadioEventKind.state:
        final id = event.id;
        final state = event.state;
        if (id == null || state == null) return;
        _originById.putIfAbsent(id, () => _origin(_currentKey));
        try {
          _view.setState(id: id, state: state);
        } on MkError {
          // Ignore a malformed identity.
        }
        _emit(
          MemberEvent(kind: MemberEventKind.state, message: id, state: state),
        );
      case RadioEventKind.message:
        final id = event.id;
        final ts = event.senderTs;
        final text = event.text;
        if (id == null || ts == null || text == null) return;
        _insertDecoded(
          id: id,
          senderTs: ts,
          text: text,
          received: clock.unixS ?? ts,
        );
        _emit(
          MemberEvent(
            kind: MemberEventKind.message,
            message: id,
            senderTs: ts,
            text: text,
            source: event.source,
            snrX4: event.snrX4,
            rssi: event.rssi,
          ),
        );
      case RadioEventKind.refused:
        final pending = _pendingForRef(event.reference);
        if (pending != null) _removePending(pending);
        if (pending != null || _ownRef(event.reference)) {
          _emit(
            MemberEvent(kind: MemberEventKind.refused, refusal: event.reason),
          );
        }
        _emitRefresh();
      case RadioEventKind.heard:
        final payload = event.payload;
        final received = event.received;
        if (payload == null || received == null) return;
        final decoded = _applyHeard(payload, received, live: true);
        _emit(
          MemberEvent(
            kind: MemberEventKind.heard,
            payload: payload,
            received: received,
          ),
        );
        if (decoded != null) _emit(decoded);
      case RadioEventKind.gap:
        final prefix = event.senderPrefix;
        final epoch = event.epoch;
        final sequence = event.sequence;
        if (prefix == null || epoch == null || sequence == null) return;
        _emit(
          MemberEvent(
            kind: MemberEventKind.gap,
            stream: StreamKey(senderPrefix: prefix, senderEpoch: epoch),
            sequence: sequence,
          ),
        );
      case RadioEventKind.checkedAt:
        _emit(
          MemberEvent(
            kind: MemberEventKind.checkedAt,
            depot: event.depot,
            unix: event.unix,
          ),
        );
      case RadioEventKind.earlierOnDepot:
        final depot = event.depot;
        final earlier = event.earlier;
        if (depot == null || earlier == null) return;
        _gapEarlier = false;
        _earlier[hexOf(depot)] = earlier;
        _applyEarlier();
        _emit(
          MemberEvent(
            kind: MemberEventKind.earlierOnDepot,
            depot: depot,
            earlier: earlier,
          ),
        );
      case RadioEventKind.depotNotStoring:
        _emit(
          MemberEvent(
            kind: MemberEventKind.depotNotStoring,
            depot: event.depot,
          ),
        );
      case RadioEventKind.depotStoring:
        _emit(
          MemberEvent(kind: MemberEventKind.depotStoring, depot: event.depot),
        );
      case RadioEventKind.references:
        final refs = event.references;
        if (refs != null) {
          for (final r in refs) {
            if (_ownRef(r.reference)) {
              _ownIds.add(r.id);
              _originById.putIfAbsent(r.id, () => _origin(_currentKey));
            }
          }
        }
      case RadioEventKind.channel:
      case RadioEventKind.channelRemoved:
      case RadioEventKind.inviteUpdate:
      case RadioEventKind.depotState:
      case RadioEventKind.reportDone:
      case RadioEventKind.storageFault:
      case RadioEventKind.storageRecovered:
        break;
    }
  }

  void _onGap() {
    if (_disposed) return;
    _gapEarlier = true;
    _applyEarlier();
    if (depots.isEmpty) {
      _emit(
        const MemberEvent(kind: MemberEventKind.earlierOnDepot, earlier: true),
      );
      return;
    }
    for (final d in depots) {
      _emit(
        MemberEvent(
          kind: MemberEventKind.earlierOnDepot,
          depot: d,
          earlier: true,
        ),
      );
    }
  }

  void _applyEarlier() {
    _view.setEarlierOnDepot(
      earlier: _gapEarlier || _earlier.values.any((v) => v),
    );
  }

  // ---- sending and client references ----

  _PendingSend? _pendingForRef(List<int>? ref) {
    if (ref == null || ref.length < 12) return null;
    for (final p in _pending) {
      if (p.removed) continue;
      var same = true;
      for (var i = 0; i < 12; i++) {
        if (p.reference[i] != ref[i]) {
          same = false;
          break;
        }
      }
      if (same) return p;
    }
    return null;
  }

  MessageId? _startSend(String text) {
    if (_disposed || _state != ChannelEngineState.running) return null;
    final now = clock.unixS;
    if (now != null && (now < validFrom || now > validUntil)) return null;
    final key = _connectedKey();
    if (key == null) return null;
    final id = _install;
    if (id == null) return null;
    final reference = id.nextReference();
    final pending = _PendingSend(
      reference: reference,
      text: text,
      radioKey: key,
      radioName: _nameFor(key),
      senderTs: clock.unixS ?? 0,
      syntheticId: pendingSendMessageId(reference),
      sentSession: radio.sessionSerial,
    );
    _pending.add(pending);
    _pendingBySynthetic[pending.syntheticId] = pending;
    _trackSend(pending);
    return pending.syntheticId;
  }

  void _trackSend(_PendingSend pending) {
    _enqueueWork(() => _sendPending(pending));
  }

  Future<void> _savePending(_PendingSend pending) async {
    try {
      await store.savePendingSend(pending.toRecord(channelHash));
    } catch (_) {
      // The in-memory send still goes ahead.
    }
  }

  Future<void> _sendPending(_PendingSend pending) async {
    if (_disposed || pending.removed) return;
    pending.inflight = true;
    await _savePending(pending);
    final id = _install;
    if (id != null) {
      try {
        await id.flush();
      } catch (_) {
        // The reference is still fresh for this run.
      }
    }
    if (_disposed || pending.removed) {
      pending.inflight = false;
      return;
    }
    final result = await radio
        .commandResult(
          RadioCommand(
            kind: RadioCommandKind.send,
            channel: channelHash,
            reference: pending.reference,
            text: pending.text,
          ),
        )
        .catchError((Object _) => const RadioCommandResult.lost());
    pending.inflight = false;
    if (_disposed || pending.removed) return;
    await _applySendResult(pending, result, notify: true);
  }

  Future<void> _applySendResult(
    _PendingSend pending,
    RadioCommandResult result, {
    required bool notify,
  }) async {
    if (result.ok) {
      _removePending(pending);
      _emitRefresh();
      return;
    }
    pending.failed = true;
    if (result.refused) {
      pending.error = result.reason ?? 'error';
      await _savePending(pending);
      _emitNotice(MkText.radioError(pending.error!));
      _emitRefresh();
      return;
    }
    if (notify) _maybeResendPending();
    _emitRefresh();
  }

  void _removePending(_PendingSend pending) {
    if (pending.removed) return;
    pending.removed = true;
    _pending.remove(pending);
    _pendingBySynthetic.remove(pending.syntheticId);
    _enqueueWork(() async {
      try {
        await store.removePendingSend(
          radioKey: pending.radioKey,
          channel: channelHash,
          reference: pending.reference,
        );
      } catch (_) {
        // Left for a later successful write.
      }
      _emitRefresh();
    });
  }

  List<int> _keyBytes(String hexKey) {
    if (hexKey.length != 64) return const [];
    final out = <int>[];
    for (var i = 0; i < 64; i += 2) {
      final n = int.tryParse(hexKey.substring(i, i + 2), radix: 16);
      if (n == null) return const [];
      out.add(n);
    }
    return out;
  }

  void _maybeResendPending() {
    if (_disposed || !_ready) return;
    final connected = _connectedKey();
    if (connected == null) return;
    final sentToBytes = _keyBytes(connected);
    if (sentToBytes.length != 32) return;
    final caughtUp = radio.caughtUpToHello;
    final hello = radio.state.hello;
    final token =
        '${radio.sessionSerial}:${hello?.journalId}:${hello?.nextSequence}';
    for (final pending in List.of(_pending)) {
      if (pending.removed || pending.inflight || pending.queuedSeen) continue;
      if (pending.error != null) continue;
      if (pending.sentSession == radio.sessionSerial) continue;
      if (pending.lastAttemptToken == token) continue;
      final sentTo = _keyBytes(pending.radioKey);
      if (sentTo.length != 32) continue;
      bool may;
      try {
        may = radioMayResend(
          sentTo: sentTo,
          connected: sentToBytes,
          caughtUp: caughtUp,
          queuedSeen: pending.queuedSeen,
        );
      } catch (_) {
        may = false;
      }
      if (!may) continue;
      pending.lastAttemptToken = token;
      _enqueueWork(() => _resendPending(pending));
    }
  }

  Future<void> _resendPending(_PendingSend pending) async {
    if (_disposed || pending.removed || pending.inflight) return;
    pending.inflight = true;
    final result = await radio
        .commandResult(
          RadioCommand(
            kind: RadioCommandKind.send,
            channel: channelHash,
            reference: pending.reference,
            text: pending.text,
          ),
        )
        .catchError((Object _) => const RadioCommandResult.lost());
    pending.inflight = false;
    if (_disposed || pending.removed) return;
    await _applySendResult(pending, result, notify: false);
  }

  bool _showPending(_PendingSend p) {
    if (p.removed || p.queuedSeen) return false;
    if (p.failed) return true;
    return _connectedKey() != p.radioKey;
  }

  ViewItem _pendingItem(_PendingSend p) => ViewItem(
    kind: ViewItemKind.message,
    id: p.syntheticId,
    text: p.text,
    senderTs: p.senderTs,
    received: p.senderTs,
    state: const OutboxState(
      kind: OutboxStateKind.queued,
      storedDepots: 0,
      expired: false,
    ),
  );

  /// The state line an item should show instead of the chip's default, for
  /// a send not confirmed by its radio or a message on an absent radio.
  String? stateTextFor(ViewItem item) {
    final id = item.id;
    if (id == null) return null;
    final pending = _pendingBySynthetic[id];
    if (pending != null && _showPending(pending)) {
      if (pending.error != null) return MkText.radioRefused(pending.error!);
      return MkText.notConfirmedByRadio(pending.radioName);
    }
    final state = item.state;
    final origin = _originById[id];
    if (state == null || origin == null) return null;
    if (state.expired ||
        state.kind == OutboxStateKind.stored ||
        state.kind == OutboxStateKind.retired ||
        state.kind == OutboxStateKind.discarded) {
      return null;
    }
    final current = _connectedKey();
    if (current != null && current == origin.key) return null;
    return MkText.heldOnRadio(origin.name);
  }

  /// The radio name for a manual send-again warning, or null when [item]
  /// cannot be sent again on the current radio.
  String? sendAgainRadio(ViewItem item) {
    final id = item.id;
    if (id == null || !isOwn(item)) return null;
    final pending = _pendingBySynthetic[id];
    if (pending != null && _showPending(pending)) {
      final current = _connectedKey();
      if (current == null || current == pending.radioKey) return null;
      return pending.radioName;
    }
    final state = item.state;
    final origin = _originById[id];
    if (origin == null || state == null || state.expired) return null;
    if (state.kind == OutboxStateKind.stored ||
        state.kind == OutboxStateKind.retired ||
        state.kind == OutboxStateKind.discarded) {
      return null;
    }
    final current = _connectedKey();
    if (current == null || current != origin.key) {
      return _connectedKey() == null ? null : origin.name;
    }
    return null;
  }

  bool canSendAgain(ViewItem item) => sendAgainRadio(item) != null;

  String? sendAgainWarning(ViewItem item) {
    final radioName = sendAgainRadio(item);
    if (radioName == null) return null;
    return MkText.sendAgainWarning(radioName);
  }

  /// Sends [item]'s text as a new message on the current radio.
  bool sendAgain(ViewItem item) {
    final text = item.text;
    if (text == null || sendAgainRadio(item) == null) return false;
    final id = item.id;
    final pending = id == null ? null : _pendingBySynthetic[id];
    final sent = _startSend(text);
    if (sent == null) return false;
    if (pending != null) _removePending(pending);
    return true;
  }

  @override
  List<ViewItem> viewItems() {
    final base = _view.items();
    final extras = <ViewItem>[
      for (final p in _pending)
        if (_showPending(p)) _pendingItem(p),
    ];
    if (extras.isEmpty) return base;
    return [...base, ...extras];
  }

  @override
  MessageId? send(String text) => _startSend(text);

  @override
  bool get outboxEmpty => _pending.isEmpty;

  @override
  void drainOnly() {}

  @override
  bool get isDraining => false;

  /// True for an item that is an unconfirmed Send with no radio message id.
  bool isPendingSend(ViewItem item) {
    final id = item.id;
    return id != null && _pendingBySynthetic.containsKey(id);
  }

  /// The name of the radio that holds [item], for messages kept when the
  /// engine is stopped on a radio switch.
  String? heldRadioFor(ViewItem item) {
    final origin = _heldOrigin(item);
    return origin?.name;
  }

  /// The public key hex of the radio that holds [item].
  String? heldRadioKeyFor(ViewItem item) => _heldOrigin(item)?.key;

  /// The public key hex of the radio that queued own [item], even when its
  /// state is now Stored or discarded.
  String? originRadioKeyFor(ViewItem item) {
    final id = item.id;
    if (id == null || !isOwn(item)) return null;
    return _originById[id]?.key;
  }

  _Origin? _heldOrigin(ViewItem item) {
    final id = item.id;
    if (id == null || !isOwn(item)) return null;
    final state = item.state;
    if (state == null ||
        state.expired ||
        state.kind == OutboxStateKind.stored ||
        state.kind == OutboxStateKind.retired ||
        state.kind == OutboxStateKind.discarded) {
      return null;
    }
    return _originById[id];
  }

  Future<void> _commandForMessage(
    RadioCommandKind kind,
    MessageId message,
  ) async {
    final result = await radio
        .commandResult(
          RadioCommand(kind: kind, channel: channelHash, id: message),
        )
        .catchError((Object _) => const RadioCommandResult.lost());
    if (result.ok) return;
    if (result.refused) {
      _emitNotice(MkText.radioError(result.reason ?? 'error'));
    } else {
      _emitNotice(MkText.radioNoReply);
    }
  }

  @override
  void retry(MessageId message) {
    final pending = _pendingBySynthetic[message];
    if (pending != null) {
      return;
    }
    final origin = _originById[message];
    final current = _connectedKey();
    if (origin != null && (current == null || current != origin.key)) {
      return;
    }
    _enqueueWork(() => _commandForMessage(RadioCommandKind.tryAgain, message));
  }

  @override
  void discard(MessageId message) {
    final pending = _pendingBySynthetic[message];
    if (pending != null) {
      // An unconfirmed send has no message identity to discard on the radio;
      // it is not offered for discard until Queued names it.
      return;
    }
    final origin = _originById[message];
    final current = _connectedKey();
    if (origin != null && (current == null || current != origin.key)) return;
    _enqueueWork(() => _commandForMessage(RadioCommandKind.discard, message));
  }

  @override
  void fetchOlder(Uint8List depot) {
    unawaited(
      radio.command(
        RadioCommand(
          kind: RadioCommandKind.fetchHistory,
          channel: channelHash,
          depot: depot,
        ),
      ),
    );
  }

  @override
  void inviteChanged(InviteTerms terms) {}

  @override
  DepotObservation? depotObservation(Uint8List depot) => null;

  @override
  bool isOwn(ViewItem item) {
    final id = item.id;
    return id != null &&
        (_ownIds.contains(id) || _pendingBySynthetic.containsKey(id));
  }

  void _enqueueWork(Future<void> Function() step) {
    _work = _work.then((_) => step()).catchError((Object _) {});
  }

  @override
  Future<void> settled() async {
    for (var round = 0; round < 64; round++) {
      final work = _work;
      await work;
      for (var i = 0; i < 8; i++) {
        await Future<void>.value();
      }
      if (identical(work, _work)) return;
    }
  }

  void _emit(MemberEvent e) {
    if (!_disposed) _events.add(e);
  }

  void _emitNotice(String text) {
    if (!_disposed) _notices.add(text);
  }

  /// Asks the session to refresh its view without logging a row.
  void _emitRefresh() {
    _emit(const MemberEvent(kind: MemberEventKind.inviteUpdate));
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    radio.removeListener(_onRadioChanged);
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _state = ChannelEngineState.stopped;
    await _notices.close();
    await _events.close();
  }
}
