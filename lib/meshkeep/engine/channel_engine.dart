// Meshkeep: one channel run in the app over a stock companion
// (meshkeep-spec#84). The core's member facade does the protocol and owns
// durability ordering; this engine feeds it what the companion hears, writes
// the records it asks for, acknowledges each once durable, and sends only
// the packets it releases. Ordinary channels and direct messages are left
// to the app.

import 'dart:async';
import 'dart:typed_data';

import '../bridge/api/error.dart';
import '../bridge/api/member.dart';
import '../bridge/api/rng.dart';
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

  /// No free channel slot on the companion: channel data queued while the
  /// app is away cannot be received.
  noSlot,
}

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

  final _events = StreamController<MemberEvent>.broadcast(sync: true);
  final List<StreamSubscription<Object?>> _subs = [];
  Member? _member;
  EngineTimer? _timer;
  int? _timerAt;
  Future<void> _work = Future.value();
  bool _drainQueued = false;
  ChannelEngineState _state = ChannelEngineState.stopped;
  int? _slot;
  int _txOversize = 0;
  int _faults = 0;

  /// What the user interface is told, in the core's order.
  Stream<MemberEvent> get events => _events.stream;

  ChannelEngineState get state => _state;

  /// The companion slot holding this channel, once set.
  int? get slot => _slot;

  /// Packets the core released that `CMD_SEND_RAW_PACKET` cannot carry.
  int get txOversize => _txOversize;

  /// Steps that threw. Each is left; the next input drains the core again.
  int get faults => _faults;

  /// Restores the stored records and starts the core, then follows the
  /// companion.
  Future<void> start() async {
    if (_member != null) return;
    final m = Member(
      secret: secret,
      senderPrefix: senderPrefix,
      terms: terms,
      rng: _rng(),
    );
    final records = await store.loadAll();
    for (final e in records.entries) {
      try {
        m.restore(key: e.key, value: e.value);
      } on MkError {
        // A newer record makes start refuse; a damaged one is left out.
      }
    }
    try {
      m.start(monoMs: clock.monoMs, unixS: clock.unixS);
    } on MkError catch (e) {
      if (e.code == 'UnknownVersion') {
        _state = ChannelEngineState.needsNewerApp;
        m.dispose();
        return;
      }
      m.dispose();
      rethrow;
    }
    _member = m;
    _state = ChannelEngineState.running;
    _subs.add(link.frames.listen(_onFrame));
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
  MessageId? send(String text) => _input<MessageId?>(
    (m, mono, unix) => m.send(monoMs: mono, unixS: unix, text: text),
  );

  void discard(MessageId message) => _input(
    (m, mono, unix) => m.discard(monoMs: mono, unixS: unix, message: message),
  );

  void retry(MessageId message) => _input(
    (m, mono, unix) => m.retry(monoMs: mono, unixS: unix, message: message),
  );

  void fetchOlder(Uint8List depot) => _input(
    (m, mono, unix) => m.fetchOlder(monoMs: mono, unixS: unix, depot: depot),
  );

  void inviteChanged(InviteTerms terms) => _input(
    (m, mono, unix) => m.inviteChanged(monoMs: mono, unixS: unix, terms: terms),
  );

  /// The channel in display order.
  List<ViewItem> viewItems() => _member?.viewItems() ?? const [];

  OutboxState? outboxState(MessageId message) =>
      _member?.outboxState(message: message);

  MemberStatus? status() => _member?.status();

  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _timer?.cancel();
    _timer = null;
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
    switch (f[0]) {
      case mkPushLogRxData:
        if (f.length > 3) {
          final raw = Uint8List.sublistView(f, 3);
          _input(
            (m, mono, unix) => m.onRx(monoMs: mono, unixS: unix, raw: raw),
          );
        }
      case mkRespChannelDataRecv:
        final d = ChannelDataFrame.parse(f);
        if (d == null || d.dataType != mkChannelDataType) return;
        if (_slot != null && d.slot != _slot) return;
        _input(
          (m, mono, unix) =>
              m.onChannelRecord(monoMs: mono, unixS: unix, record: d.data),
        );
    }
  }

  void _onReady() {
    _enqueue(() async {
      await _ensureSlot();
      final m = _member;
      if (m == null) return;
      m.companionConnected(monoMs: clock.monoMs, unixS: clock.unixS);
      await _drain();
    });
  }

  /// Puts the channel in a companion slot, so the companion decrypts and
  /// queues its channel data while the app is away.
  Future<void> _ensureSlot() async {
    for (final s in link.slots) {
      if (_same(s.secret, secret)) {
        _slot = s.index;
        return;
      }
    }
    // Slots not listed, or listed empty, are free.
    final used = {
      for (final s in link.slots)
        if (!s.isFree) s.index,
    };
    int? free;
    for (var i = 0; i < link.slotCount; i++) {
      if (!used.contains(i)) {
        free = i;
        break;
      }
    }
    if (free == null) {
      _slot = null;
      _state = ChannelEngineState.noSlot;
      return;
    }
    try {
      await link.setSlot(free, slotName, secret);
      _slot = free;
      if (_state == ChannelEngineState.noSlot) {
        _state = ChannelEngineState.running;
      }
    } catch (_) {
      // Tried again at the next connect.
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

  /// Drains the core: events out, records written and acknowledged in
  /// order, then every packet it releases to the companion.
  Future<void> _drain() async {
    final m = _member;
    if (m == null) return;
    while (true) {
      final o = m.pollOutput();
      if (o == null) break;
      switch (o.kind) {
        case MemberOutputKind.event:
          _events.add(o.event!);
        case MemberOutputKind.persist:
          var ok = true;
          try {
            await store.write(o.key!, Uint8List.fromList(o.value!));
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

  void _arm(Member m) {
    final at = m.nextDeadline();
    if (at == _timerAt) return;
    _timer?.cancel();
    _timer = null;
    _timerAt = at;
    if (at == null) return;
    _timer = clock.at(at, () {
      _timer = null;
      _timerAt = null;
      _input((m, mono, unix) => m.tick(monoMs: mono, unixS: unix));
    });
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
