// Meshkeep: the channel engine for a channel the Meshkeep radio runs
// (meshkeep-spec#330). It is the second engine behind [ChannelRunner]: the
// radio owns the outbox and member sync, its journal supplies the events,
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
import '../util/hex.dart';
import 'radio_cursor_store.dart';
import 'radio_session.dart';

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
    this.depots = const [],
  }) : _keys = ChannelKeys.fromSecret(secret: secret);

  final RadioSession radio;
  final EngineClock clock;
  final RadioCursorStore store;
  final String radioKey;
  final Uint8List secret;
  final int channelHash;

  /// This install's 8-byte ID, for telling its own sends from another phone's
  /// on the same radio. Null until sending exists.
  final Uint8List? installId;

  /// The depots pinned in the invite, for an earlier-on-depot report on GAP.
  final List<Uint8List> depots;

  final ChannelKeys _keys;
  final _view = ChannelView();
  final _events = StreamController<MemberEvent>.broadcast(sync: true);
  final List<StreamSubscription<Object?>> _subs = [];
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
    RadioHistorySnapshot snapshot;
    try {
      snapshot = await store.loadSnapshot(
        radioKey: radioKey,
        channel: channelHash,
      );
    } catch (_) {
      for (final s in _subs) {
        await s.cancel();
      }
      _subs.clear();
      _started = false;
      rethrow;
    }
    if (_disposed) return;
    for (final h in snapshot.history) {
      _replay(h);
    }
    final covered = snapshot.cursor;
    loaded = true;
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
  }

  void _replay(HistoryEntry h) {
    switch (h.kind) {
      case HistoryKind.heard:
        final payload = h.payload;
        final received = h.received;
        if (payload != null && received != null) {
          _applyHeard(payload, received, live: false);
        }
      case HistoryKind.own:
        // The client reference is not stored with the effect yet; S24 adds
        // the install ID and keeps own-send marking across a restart.
        final id = h.message;
        final ts = h.senderTs;
        final text = h.text;
        if (id != null && ts != null && text != null) {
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
    final id = installId;
    if (id == null || ref == null || id.length < 8 || ref.length < 8) {
      return false;
    }
    for (var i = 0; i < 8; i++) {
      if (ref[i] != id[i]) return false;
    }
    return true;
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
        final own = _ownRef(event.reference);
        if (own) _ownIds.add(id);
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
      case RadioEventKind.channel:
      case RadioEventKind.channelRemoved:
      case RadioEventKind.refused:
      case RadioEventKind.inviteUpdate:
      case RadioEventKind.depotState:
      case RadioEventKind.references:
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

  @override
  List<ViewItem> viewItems() => _view.items();

  @override
  MessageId? send(String text) => null;

  @override
  bool get outboxEmpty => true;

  @override
  void drainOnly() {}

  @override
  bool get isDraining => false;

  @override
  void retry(MessageId message) {}

  @override
  void discard(MessageId message) {}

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
    return id != null && _ownIds.contains(id);
  }

  @override
  Future<void> settled() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.value();
    }
  }

  void _emit(MemberEvent e) {
    if (!_disposed) _events.add(e);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _state = ChannelEngineState.stopped;
    await _events.close();
  }
}
