// Meshkeep: the one Meshkeep channel the app is in. Joins from an invite,
// owns the running channel, keeps the results log. The screens read this and
// call it; the core and the engine do the protocol.

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';

import '../bridge/api/invite.dart';
import '../bridge/api/keys.dart' show channelHash;
import '../bridge/api/member.dart';
import '../bridge/api/rng.dart';
import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import '../engine/channel_engine.dart';
import '../engine/channel_runner.dart';
import '../vault/vault.dart';
import '../engine/clock.dart';
import '../engine/record_store.dart';
import '../export/export_log.dart';
import '../invite/invite_preview.dart';
import '../radio/radio_channel_engine.dart';
import '../radio/radio_cursor_store.dart';
import '../radio/radio_session.dart';
import '../radio/radio_state.dart';
import 'core_version.dart';
import 'hidden_channels.dart';
import 'host.dart';
import 'message_order.dart';
import 'session_store.dart';
import 'strings.dart';

/// The longest text the channel carries.
const int maxTextBytes = 101;

/// Builds the running channel for [terms]. Tests give a fake.
typedef RunnerFactory =
    ChannelRunner Function({
      required MeshkeepHost host,
      required MeshkeepRecordStore records,
      required Invite invite,
      required InviteTerms terms,
      required Uint8List senderPrefix,
      required String slotName,
    });

/// Builds the radio-backed channel runner. Tests give a fake, or omit it to
/// keep the stock-companion path only.
typedef RadioRunnerFactory =
    ChannelRunner Function({
      required MeshkeepHost host,
      required RadioSession radio,
      required RadioCursorStore store,
      required String radioKey,
      required Invite invite,
      required int channelHash,
    });

/// `MK ` plus the event name, cut to 31 UTF-8 bytes on a character boundary.
String meshkeepSlotName(String eventName) {
  var out = 'MK ';
  var bytes = 3;
  for (final r in eventName.runes) {
    final ch = String.fromCharCode(r);
    final n = utf8.encode(ch).length;
    if (bytes + n > 31) break;
    out += ch;
    bytes += n;
  }
  return out;
}

/// An invite's terms with the flood scope the companion would use for its
/// own floods (the invite's own region is not used in the field test).
InviteTerms scopedTerms(Invite invite, Uint8List? scopeKey) {
  final t = inviteTerms(invite: invite);
  return InviteTerms(
    depots: t.depots,
    validFrom: t.validFrom,
    validUntil: t.validUntil,
    regionKey: scopeKey,
  );
}

class ExportFile {
  const ExportFile(this.name, this.content);

  final String name;
  final String content;
}

class _DetachedRadioItem {
  const _DetachedRadioItem(
    this.item,
    this.heldRadio, {
    required this.own,
    this.radioKey,
  });

  final ViewItem item;
  final String? heldRadio;
  final bool own;
  final String? radioKey;
}

ViewItem pendingViewItem(PendingRadioSend p) => ViewItem(
  kind: ViewItemKind.message,
  id: pendingSendMessageId(p.reference),
  text: p.text,
  senderTs: p.senderTs,
  received: p.senderTs,
  state: const OutboxState(
    kind: OutboxStateKind.queued,
    storedDepots: 0,
    expired: false,
  ),
);

class MeshkeepSession extends ChangeNotifier {
  MeshkeepSession({
    required this.host,
    required this.clock,
    required this.store,
    required this.makeRunner,
    this.makeRadioRunner,
    this.radio,
  });

  final MeshkeepHost host;
  final EngineClock clock;
  final MeshkeepSessionStore store;
  final RunnerFactory makeRunner;
  final RadioRunnerFactory? makeRadioRunner;

  /// The connected radio's Meshkeep detection and channel list, when this
  /// build has one. Tests without a radio keep the stock-companion path.
  final RadioSession? radio;

  bool _paused = false;
  bool _leaving = false;
  Future<void> _startDone = Future<void>.value();

  Invite? _invite;
  ChannelRunner? _runner;
  StreamSubscription<MemberEvent>? _events;
  StreamSubscription<String>? _noticeSub;
  StreamSubscription<bool>? _readiness;
  RadioCursorStore? _radioStore;
  List<PendingRadioSend> _pendingSends = const [];
  final Map<MessageId, PendingRadioSend> _pendingById = {};
  Future<void> _pendingWork = Future<void>.value();
  List<_DetachedRadioItem> _detached = const [];
  ExportLog _log = ExportLog();
  List<ViewItem> _items = const [];
  Set<String> _gaps = {};
  String? _notice;
  int? _checkedAt;
  bool _starting = false;
  // A start failed: retried on the next radio reconnect, not on every change.
  bool _startFailed = false;
  int? _runnerStartMono;
  bool _initialised = false;
  bool _runnerIsRadio = false;
  Uint8List? _scopeSent;
  String? _pendingInviteText;
  ChannelRunner? _drainRunner;
  StreamSubscription<MemberEvent>? _drainEvents;

  /// The channel joined, or null.
  Invite? get invite => _invite;

  /// The connected radio's Meshkeep state, or null when no radio session is
  /// wired.
  RadioState? get radioState => radio?.state;

  /// The one-line status row for the radio, or null when there is none.
  String? get radioStatusText => radio?.state.statusText;

  /// True when the connected Meshkeep radio lacks the channel this app holds
  /// and the app can send its invite.
  bool get radioLacksHeldChannel {
    final inv = _invite;
    final r = radio;
    if (inv == null || r == null || makeRadioRunner == null) return false;
    final st = r.state;
    if (st.kind != RadioKind.meshkeep ||
        st.needsAppUpdate ||
        !st.advertisesOutboxAndSync ||
        !st.channelsKnown) {
      return false;
    }
    return !st.holds(channelHash(secret: inv.secret));
  }

  /// Sends the held invite to the connected Meshkeep radio with CONFIGURE.
  Future<bool> sendInviteToRadio() async {
    final inv = _invite;
    final r = radio;
    if (inv == null || r == null || !radioLacksHeldChannel) return false;
    final ok = await r.configureInvite(buildInvite(invite: inv));
    if (!ok) return _refuse(MkText.joinFailed);
    await r.settled();
    return true;
  }

  bool get joined => _invite != null;

  String? get eventName => _invite?.eventName;

  /// One line for the user: the last refusal or fault. Null when none.
  String? get notice => _notice;

  /// The channel in display order.
  List<ViewItem> get items => _items;

  /// Unix seconds of the last check with a depot, if any.
  int? get checkedAtUnix => _checkedAt;

  bool get running => _runner != null;

  /// Whether the channel joined is the one with [secret].
  bool isJoinedTo(Uint8List secret) {
    final inv = _invite;
    return inv != null && listEquals(inv.secret, secret);
  }

  /// The running channel runner and when it started (on [clock]), if the
  /// channel joined has [secret] and the radio is connected. For the
  /// organiser's Health tab, which reads it and never opens a second engine.
  ({ChannelRunner runner, int sinceMonoMs})? runnerFor(Uint8List secret) {
    final inv = _invite;
    final r = _runner;
    final since = _runnerStartMono;
    if (inv == null || r == null || since == null || !host.link.isReady) {
      return null;
    }
    if (!listEquals(inv.secret, secret)) return null;
    return (runner: r, sinceMonoMs: since);
  }

  /// Loads the stored invite and results log and follows the connection.
  /// Call once.
  Future<void> init() async {
    if (_initialised) return;
    _initialised = true;
    _log = ExportLog(await store.loadLog());
    final text = await store.loadInvite();
    final p = text == null ? null : previewInvite(text);
    if (p != null) {
      _invite = p.invite;
      MeshkeepHidden.hide(p.invite.secret);
    }
    final r = radio;
    if (r != null) {
      try {
        r.cursorStore = await store.openRadioStore();
      } catch (_) {
        // Keep the in-memory cursor store; the radio session still works.
      }
      _radioStore = r.cursorStore;
      r.addListener(_onRadio);
      r.start();
    }
    _readiness = host.link.readiness.listen(_onReadiness);
    host.changes.addListener(_hostChanged);
    if (host.link.isReady) _row('companion_connected');
    await _reloadPending();
    _refresh();
    notifyListeners();
    unawaited(_maybeStart());
  }

  /// Checks [text] without joining.
  InvitePreview? preview(String text) => previewInvite(text);

  /// Joins the channel in [text]. False, with [notice] set, when it does not.
  Future<bool> join(String text) async {
    final p = previewInvite(text);
    if (p == null) return _refuse(MkText.notAnInvite);
    if (_invite != null) return _refuse(MkText.alreadyJoined);
    if (!host.link.isReady || host.ownKey == null) {
      return _refuse(MkText.connectFirst);
    }
    final rs = radio?.state;
    final onMeshkeep =
        radio != null &&
        makeRadioRunner != null &&
        rs != null &&
        rs.kind == RadioKind.meshkeep &&
        !rs.needsAppUpdate &&
        rs.advertisesOutboxAndSync;
    if (onMeshkeep) {
      if (rs.channelsKnown) {
        final ok = await radio!.configureInvite(p.text);
        if (!ok) return _refuse(MkText.joinFailed);
        await radio!.settled();
      } else {
        _pendingInviteText = p.text;
      }
    } else if (pickSlot(host.link, p.invite.secret).index == null) {
      return _refuse(noFreeSlotMessage);
    }
    await store.saveInvite(p.text);
    _invite = p.invite;
    _notice = null;
    MeshkeepHidden.hide(p.invite.secret);
    notifyListeners();
    await _maybeStart();
    await _runner?.settled();
    _checkSlot();
    return true;
  }

  /// Leaves the channel: clears its companion slot and forgets it. False,
  /// with [notice] set, when the radio is not connected.
  Future<bool> leave() async {
    final inv = _invite;
    if (inv == null) return true;
    if (!host.link.isReady) return _refuse(MkText.connectToLeave);
    _leaving = true;
    try {
      // A start in flight finishes first, so it cannot leave a runner behind.
      await _startDone;
      final hash = channelHash(secret: inv.secret);
      final choice = engineChoiceFor(radio?.state, hash);
      final useRadio =
          radio != null &&
          makeRadioRunner != null &&
          (_runnerIsRadio || choice == EngineChoice.radio);
      final slot = _runner?.slot ?? pickSlot(host.link, inv.secret).index;
      await _stop();
      if (useRadio) {
        final ok = await radio!.configureRemove(hash);
        if (!ok) {
          _leaving = false;
          unawaited(_maybeStart());
          return _refuse(MkText.leaveFailed);
        }
        await radio!.settled();
      } else {
        // Only the slot that holds this channel is cleared.
        try {
          for (final s in host.link.slots) {
            if (s.index == slot && listEquals(s.secret, inv.secret)) {
              await host.link.setSlot(s.index, '', Uint8List(16));
            }
          }
        } catch (_) {
          _leaving = false;
          unawaited(_maybeStart());
          return _refuse(MkText.leaveFailed);
        }
      }
      try {
        await store.clear();
      } catch (_) {
        _leaving = false;
        _startFailed = false;
        unawaited(_maybeStart());
        return _refuse(MkText.leaveFailed);
      }
      try {
        await _radioStore?.removePendingForChannel(hash);
        await _radioStore?.removeAbsentRadioMessagesForChannel(hash);
      } catch (_) {
        // Cleared with the rest of the session storage where supported.
      }
    } finally {
      _leaving = false;
    }
    _startFailed = false;
    MeshkeepHidden.show(inv.secret);
    _invite = null;
    _items = const [];
    _pendingSends = const [];
    _pendingById.clear();
    _detached = const [];
    _gaps = {};
    _checkedAt = null;
    _notice = null;
    _log = ExportLog();
    notifyListeners();
    return true;
  }

  /// Sends [text]. Returns the one-line reason when it is refused.
  String? send(String text) {
    if (text.isEmpty) return null;
    final r = _runner;
    if (r == null) {
      return _setNotice(
        host.link.isReady ? _notice ?? MkText.notRunning : MkText.connectFirst,
      );
    }
    if (utf8.encode(text).length > maxTextBytes) {
      return _setNotice(MkText.tooLong);
    }
    final inv = _invite;
    final now = clock.unixS;
    if (r is RadioChannelEngine &&
        inv != null &&
        now != null &&
        (now < inv.validFrom || now > inv.validUntil)) {
      return _setNotice(MkText.outsideWindow);
    }
    _notice = null;
    // A refusal sets the notice through its event before this returns.
    if (r.send(text) == null) return _setNotice(_notice ?? MkText.notSent);
    return null;
  }

  void retry(MessageId id) => _runner?.retry(id);

  void discard(MessageId id) => _runner?.discard(id);

  /// The state line for [item], with the radio engine's wording for an
  /// absent radio or an unconfirmed send.
  String? stateTextFor(ViewItem item) {
    final r = _runner;
    if (r is RadioChannelEngine) {
      final override = r.stateTextFor(item);
      if (override != null) return override;
    } else {
      final pending = _pendingItemFor(item);
      if (pending != null) {
        if (pending.error != null) return MkText.radioRefused(pending.error!);
        return MkText.notConfirmedByRadio(pending.radioName);
      }
      final detached = _detachedFor(item);
      if (detached != null &&
          detached.heldRadio != null &&
          _heldState(item.state)) {
        return MkText.heldOnRadio(detached.heldRadio!);
      }
    }
    final state = item.state;
    return state == null ? null : MkText.state(state);
  }

  bool isPendingSend(ViewItem item) {
    final r = _runner;
    if (r is RadioChannelEngine) return r.isPendingSend(item);
    return _pendingItemFor(item) != null;
  }

  /// True when [item] is on a Meshkeep radio that is not the connected one,
  /// and may be sent again on the current radio.
  bool canSendAgain(ViewItem item) {
    final r = _runner;
    if (r is RadioChannelEngine) return r.canSendAgain(item);
    if (r == null) return false;
    if (_pendingItemFor(item) != null) return true;
    final detached = _detachedFor(item);
    return detached != null &&
        detached.heldRadio != null &&
        _heldState(item.state);
  }

  String? sendAgainWarning(ViewItem item) {
    final r = _runner;
    if (r is RadioChannelEngine) return r.sendAgainWarning(item);
    final pending = _pendingItemFor(item);
    if (pending != null) return MkText.sendAgainWarning(pending.radioName);
    final detached = _detachedFor(item);
    if (detached != null &&
        detached.heldRadio != null &&
        _heldState(item.state)) {
      return MkText.sendAgainWarning(detached.heldRadio!);
    }
    return null;
  }

  void sendAgain(ViewItem item) {
    final r = _runner;
    if (r is RadioChannelEngine) {
      if (!r.sendAgain(item)) _setNotice(MkText.notSent);
      return;
    }
    final text = item.text;
    final pending = _pendingItemFor(item);
    final detached = _detachedFor(item);
    if (r == null ||
        text == null ||
        (pending == null &&
            (detached == null ||
                detached.heldRadio == null ||
                !_heldState(item.state)))) {
      _setNotice(MkText.notSent);
      return;
    }
    if (r.send(text) == null) {
      _setNotice(_notice ?? MkText.notSent);
      return;
    }
    if (pending != null) {
      final rs = _radioStore;
      if (rs != null) {
        _pendingWork = _pendingWork
            .then((_) async {
              try {
                await rs.removePendingSend(
                  radioKey: pending.radioKey,
                  channel: pending.channel,
                  reference: pending.reference,
                );
              } catch (_) {
                // Kept for a later write.
              }
              await _reloadPending();
            })
            .catchError((Object _) {});
      } else {
        unawaited(_reloadPending());
      }
    }
  }

  bool _heldState(OutboxState? state) =>
      state != null &&
      !state.expired &&
      state.kind != OutboxStateKind.stored &&
      state.kind != OutboxStateKind.retired &&
      state.kind != OutboxStateKind.discarded;

  PendingRadioSend? _pendingItemFor(ViewItem item) {
    final id = item.id;
    if (id == null) return null;
    return _pendingById[id];
  }

  _DetachedRadioItem? _detachedFor(ViewItem item) {
    for (final d in _detached) {
      final a = d.item.id;
      final b = item.id;
      if (a != null && b != null) {
        if (a == b) return d;
      } else if (a == null &&
          b == null &&
          d.item.text == item.text &&
          d.item.senderTs == item.senderTs) {
        return d;
      }
    }
    return null;
  }

  /// Asks every depot for older messages.
  void catchUp() {
    final inv = _invite;
    final r = _runner;
    if (inv == null || r == null) return;
    for (final d in inv.depots) {
      r.fetchOlder(d);
    }
  }

  /// Completes once every input so far has been handled.
  Future<void> settled() async {
    await _runner?.settled();
    for (var i = 0; i < 8; i++) {
      final work = _pendingWork;
      await work;
      await Future<void>.value();
      if (identical(work, _pendingWork)) return;
    }
  }

  bool isOwn(ViewItem i) {
    final r = _runner;
    if (r is RadioChannelEngine) return r.isOwn(i);
    if (_pendingItemFor(i) != null) return true;
    final detached = _detachedFor(i);
    if (detached != null) return detached.own;
    if (r != null) return r.isOwn(i);
    final key = host.ownKey;
    final id = i.id;
    if (key == null || id == null) return false;
    for (var n = 0; n < id.senderPrefix.length && n < 4; n++) {
      if (id.senderPrefix[n] != key[n]) return false;
    }
    return true;
  }

  /// The results log as a file.
  ExportFile exportFile() => ExportFile(
    exportFileName(host.deviceName, clock.unixS ?? 0),
    _log.render(coreVersion: meshkeepCoreVersion),
  );

  /// Message rows as written so far.
  List<String> get logLines => List.unmodifiable(_log.lines);

  // ---- internals ----

  bool _refuse(String line) {
    _notice = line;
    notifyListeners();
    return false;
  }

  String _setNotice(String line) {
    _notice = line;
    notifyListeners();
    return line;
  }

  /// Shows the no-slot line when the engine found no slot to use after the
  /// join was accepted, and takes it away once one is found.
  void _checkSlot() {
    final r = _runner;
    if (r == null) return;
    if (r.state == ChannelEngineState.noSlot) {
      if (_notice != noFreeSlotMessage) _setNotice(noFreeSlotMessage);
    } else if (_notice == noFreeSlotMessage) {
      _notice = null;
      notifyListeners();
    }
  }

  void _onRadio() {
    final inv = _invite;
    if (inv != null) {
      final choice = engineChoiceFor(
        radio?.state,
        channelHash(secret: inv.secret),
      );
      // A newer radio runs no app engine. A radio that holds the channel
      // starts no new app engine; an app engine already running from a stock
      // connection stops when its outbox is empty, else it only drains that
      // outbox and drops member sync and new sends.
      if (choice == EngineChoice.blocked) {
        if (_runner != null && !_starting) unawaited(_stopRunner());
      } else if (choice == EngineChoice.app && _runnerIsRadio && !_starting) {
        _captureDetached();
        unawaited(_stopRunner());
      } else if (choice == EngineChoice.radio &&
          _runner != null &&
          !_runnerIsRadio &&
          !_starting) {
        final r = _runner!;
        if (r.outboxEmpty) {
          unawaited(_stopRunner());
        } else {
          r.drainOnly();
        }
      }
    }
    notifyListeners();
    final inv2 = _invite;
    if (inv2 != null && !_startFailed && !_paused && !_leaving) {
      final rs2 = radio?.state;
      if (_pendingInviteText != null &&
          rs2 != null &&
          rs2.kind == RadioKind.meshkeep &&
          rs2.channelsKnown &&
          !rs2.needsAppUpdate &&
          !_starting) {
        unawaited(_sendPendingInvite());
        return;
      }
      final choice = engineChoiceFor(rs2, channelHash(secret: inv2.secret));
      if (choice == EngineChoice.app ||
          (choice == EngineChoice.radio &&
              makeRadioRunner != null &&
              !_runnerIsRadio &&
              _runner == null)) {
        unawaited(_maybeStart());
      }
    }
  }

  Future<void> _sendPendingInvite() async {
    final text = _pendingInviteText;
    if (text == null || radio == null || _leaving) return;
    _pendingInviteText = null;
    final ok = await radio!.configureInvite(text);
    if (!ok) {
      _notice = MkText.joinFailed;
      notifyListeners();
      return;
    }
    await radio!.settled();
    if (_invite != null && !_paused && !_leaving) unawaited(_maybeStart());
  }

  Future<void> _stopRunner() async {
    await _stop();
    notifyListeners();
    if (_invite != null && !_startFailed && !_paused && !_leaving) {
      unawaited(_maybeStart());
    }
  }

  void _hostChanged() {
    if (!_startFailed) unawaited(_maybeStart());
    _checkSlot();
    final r = _runner;
    final inv = _invite;
    if (r == null || inv == null) return;
    final k = host.scopeKey;
    if (!listEquals(k, _scopeSent)) {
      _scopeSent = k;
      r.inviteChanged(scopedTerms(inv, k));
    }
  }

  void _onReadiness(bool ready) {
    _row(ready ? 'companion_connected' : 'companion_disconnected');
    if (ready) _startFailed = false;
    unawaited(_maybeStart());
  }

  Future<void> _maybeStart() async {
    final inv = _invite;
    final key = host.ownKey;
    if (inv == null || _runner != null || _starting || _paused || _leaving) {
      return;
    }
    if (key == null || !host.link.isReady) return;
    final hash = channelHash(secret: inv.secret);
    final choice = engineChoiceFor(radio?.state, hash);
    final startRadio = choice == EngineChoice.radio && makeRadioRunner != null;
    final startApp = choice == EngineChoice.app;
    if (!startRadio && !startApp) return;
    _starting = true;
    final done = Completer<void>();
    _startDone = done.future;
    try {
      if (startRadio) {
        final rad = radio!;
        final r = makeRadioRunner!(
          host: host,
          radio: rad,
          store: rad.cursorStore,
          radioKey: rad.radioKey ?? hexOf(key),
          invite: inv,
          channelHash: hash,
        );
        _events = r.events.listen(_onEvent);
        if (r is RadioChannelEngine) {
          _noticeSub = r.notices.listen(_setNotice);
        }
        _runner = r;
        _runnerIsRadio = true;
        _runnerStartMono = clock.monoMs;
        await r.start();
        await r.settled();
        if (engineChoiceFor(radio?.state, hash) != EngineChoice.radio &&
            radio != null &&
            _runner == r) {
          await _stop();
          notifyListeners();
          return;
        }
        if (_notice == MkText.startFailed) _notice = null;
        _syncRadioDetached();
        _refresh();
        notifyListeners();
        await _maybeStartDrain(inv, key);
        return;
      }
      final name =
          '${hexOf(key.sublist(0, 4))}-'
          '${hexOf(inv.secret.sublist(0, 4))}';
      final records = await store.openRecords(name);
      // Locked while the records opened: nothing may start.
      if (_paused) return;
      if (engineChoiceFor(radio?.state, hash) != EngineChoice.app) return;
      _scopeSent = host.scopeKey;
      final r = makeRunner(
        host: host,
        records: records,
        invite: inv,
        terms: scopedTerms(inv, _scopeSent),
        senderPrefix: Uint8List.fromList(key.sublist(0, 4)),
        slotName: meshkeepSlotName(inv.eventName),
      );
      _events = r.events.listen(_onEvent);
      _runner = r;
      _runnerIsRadio = false;
      _runnerStartMono = clock.monoMs;
      await r.start();
      await r.settled();
      if (engineChoiceFor(radio?.state, hash) != EngineChoice.app &&
          radio != null &&
          _runner == r) {
        await _stop();
        notifyListeners();
        return;
      }
      if (r.state == ChannelEngineState.needsNewerApp) {
        _notice = MkText.needsNewerApp;
      } else if (_notice == MkText.startFailed) {
        _notice = null;
      }
      _checkSlot();
      await _reloadPending();
      _refresh();
      notifyListeners();
    } catch (_) {
      // Tried again at the next radio reconnect.
      _startFailed = true;
      await _stop();
      _setNotice(MkText.startFailed);
    } finally {
      _starting = false;
      done.complete();
    }
  }

  /// Starts a drain-only stock-path runner beside the radio runner when this
  /// channel's stock records still hold queued messages (#338).
  Future<void> _maybeStartDrain(Invite inv, Uint8List key) async {
    if (_paused || _leaving || _drainRunner != null) return;
    final name =
        '${hexOf(key.sublist(0, 4))}-${hexOf(inv.secret.sublist(0, 4))}';
    try {
      final records = await store.openRecords(name);
      final saved = await records.loadRecords();
      if (!saved.keys.any((k) => k.class_ == 2)) return;
      if (_paused ||
          _leaving ||
          _runner == null ||
          !_runnerIsRadio ||
          _drainRunner != null) {
        return;
      }
      final scope = host.scopeKey;
      _scopeSent = scope;
      final r = makeRunner(
        host: host,
        records: records,
        invite: inv,
        terms: scopedTerms(inv, scope),
        senderPrefix: Uint8List.fromList(key.sublist(0, 4)),
        slotName: meshkeepSlotName(inv.eventName),
      );
      r.drainOnly();
      _drainRunner = r;
      _drainEvents = r.events.listen(_onDrainEvent);
      await r.start();
      await r.settled();
      if (_drainRunner == r && r.outboxEmpty) await _stopDrain();
    } catch (_) {
      // Tried again at the next radio reconnect.
    }
  }

  void _onDrainEvent(MemberEvent e) {
    _onEvent(e);
    final r = _drainRunner;
    if (r != null && r.outboxEmpty) unawaited(_stopDrain());
  }

  Future<void> _stopDrain() async {
    final r = _drainRunner;
    final sub = _drainEvents;
    _drainRunner = null;
    _drainEvents = null;
    await sub?.cancel();
    await r?.dispose();
  }

  /// Web build: stops the channel runner before the vault forgets its key,
  /// so nothing writes while locked, and starts it again on unlock.
  void bindVault(Vault vault) {
    vault.beforeLock.add(() async {
      _paused = true;
      // A start in flight finishes first, so it cannot leave a runner behind.
      await _startDone;
      await _stop();
      notifyListeners();
    });
    // The store was cleared: forget the channel held in memory too.
    vault.afterForgot.add(() {
      final inv = _invite;
      if (inv != null) {
        final hash = channelHash(secret: inv.secret);
        unawaited(
          (_radioStore?.removeAbsentRadioMessagesForChannel(hash) ??
                  Future<void>.value())
              .catchError((Object _) {}),
        );
      }
      _invite = null;
      _items = const [];
      _pendingSends = const [];
      _pendingById.clear();
      _detached = const [];
      _gaps = {};
      _checkedAt = null;
      _notice = null;
      _log = ExportLog();
      notifyListeners();
    });
    vault.addListener(() {
      if (_paused && vault.unlocked) {
        _paused = false;
        _startFailed = false;
        _schedulePendingReload();
        unawaited(_maybeStart());
      }
    });
  }

  Future<void> _stop() async {
    final r = _runner;
    _runner = null;
    _runnerIsRadio = false;
    _runnerStartMono = null;
    await _events?.cancel();
    _events = null;
    await _noticeSub?.cancel();
    _noticeSub = null;
    await r?.dispose();
    await _stopDrain();
    _refresh();
    _schedulePendingReload();
  }

  void _captureDetached() {
    final r = _runner;
    if (r is! RadioChannelEngine) return;
    _syncFromEngine(r);
    _persistDetached();
    _refresh();
  }

  /// Updates the kept absent-radio items from the running radio engine: new
  /// own messages (including state changes) replace its entry, and items the
  /// radio no longer says it holds are dropped.
  void _syncRadioDetached() {
    final r = _runner;
    if (r is! RadioChannelEngine) return;
    _syncFromEngine(r);
    _persistDetached();
  }

  void _syncFromEngine(RadioChannelEngine r) {
    final currentKey = radio?.radioKey;
    final kept = <_DetachedRadioItem>[];
    for (final item in r.viewItems()) {
      if (item.kind != ViewItemKind.message) continue;
      if (r.isPendingSend(item)) continue;
      final own = r.isOwn(item);
      final held = r.heldRadioFor(item);
      kept.add(
        _DetachedRadioItem(
          item,
          held,
          own: own,
          radioKey: own ? r.originRadioKeyFor(item) : null,
        ),
      );
    }
    final merged = <_DetachedRadioItem>[
      for (final old in _detached)
        if ((currentKey == null || old.radioKey != currentKey) &&
            !kept.any((n) => _sameDetached(old.item, n.item)))
          old,
      ...kept,
    ];
    _detached = merged;
  }

  void _persistDetached() {
    final inv = _invite;
    final rs = _radioStore;
    if (inv == null || rs == null) return;
    final hash = channelHash(secret: inv.secret);
    final messages = <AbsentRadioMessage>[
      for (final d in _detached)
        if (d.own && d.heldRadio != null && d.item.text != null)
          AbsentRadioMessage(
            id:
                d.item.id ??
                MessageId(
                  senderPrefix: Uint8List(4),
                  senderEpoch: 0,
                  sequence: 0,
                  digest: Uint8List(8),
                ),
            radioKey: d.radioKey ?? d.heldRadio!,
            radioName: d.heldRadio!,
            channel: hash,
            text: d.item.text!,
            senderTs: d.item.senderTs ?? 0,
            received: d.item.received ?? d.item.senderTs ?? 0,
            state: d.item.state,
            heldRadio: d.heldRadio,
            own: d.own,
          ),
    ];
    _pendingWork = _pendingWork
        .then(
          (_) => rs.saveAbsentRadioMessages(channel: hash, messages: messages),
        )
        .catchError((Object _) {});
  }

  bool _sameDetached(ViewItem a, ViewItem b) {
    final ai = a.id;
    final bi = b.id;
    if (ai != null && bi != null) return ai == bi;
    return a.text == b.text && a.senderTs == b.senderTs;
  }

  Future<void> _reloadPending() async {
    final inv = _invite;
    final rs = _radioStore;
    if (inv == null || rs == null) {
      _pendingSends = const [];
      _pendingById.clear();
      _refresh();
      notifyListeners();
      return;
    }
    final hash = channelHash(secret: inv.secret);
    List<PendingRadioSend> list;
    List<AbsentRadioMessage> absent;
    try {
      list = await rs.loadPendingSends(channel: hash);
    } catch (_) {
      list = const [];
    }
    try {
      absent = await rs.loadAbsentRadioMessages(channel: hash);
    } catch (_) {
      absent = const [];
    }
    if (_invite == null || !listEquals(_invite!.secret, inv.secret)) return;
    list = [
      for (final s in list)
        if (s.channel == hash) s,
    ]..sort((a, b) => a.senderTs.compareTo(b.senderTs));
    _pendingSends = List.unmodifiable(list);
    _pendingById
      ..clear()
      ..addEntries(
        list.map((s) => MapEntry(pendingSendMessageId(s.reference), s)),
      );
    final merged = <_DetachedRadioItem>[
      for (final m in absent)
        if (m.channel == hash)
          _DetachedRadioItem(
            m.item,
            m.heldRadio,
            own: m.own,
            radioKey: m.radioKey,
          ),
      for (final d in _detached)
        if (!absent.any(
          (m) => m.channel == hash && _sameDetached(m.item, d.item),
        ))
          d,
    ];
    _detached = merged;
    _refresh();
    notifyListeners();
  }

  void _schedulePendingReload() {
    _pendingWork = _pendingWork
        .then((_) => _reloadPending())
        .catchError((Object _) {});
  }

  void _onEvent(MemberEvent e) {
    switch (e.kind) {
      case MemberEventKind.queued:
        _row('sent', message: e.message, state: 'queued', depots: 0);
      case MemberEventKind.state:
        final s = e.state!;
        _row(
          'state',
          message: e.message,
          state: s.expired ? 'expired' : s.kind.name,
          depots: s.storedDepots,
        );
        _syncRadioDetached();
      case MemberEventKind.message:
        // The source and the signal come from the core, for this message.
        final live = e.source == ReceiveSource.live;
        _row(
          'received',
          message: e.message,
          how: switch (e.source) {
            ReceiveSource.live => 'live',
            ReceiveSource.depot => 'depot',
            ReceiveSource.companionQueue => 'companion_queue',
            null => '',
          },
          snr: live && e.snrX4 != null ? e.snrX4! / 4 : null,
          rssi: live ? e.rssi : null,
        );
      case MemberEventKind.gap:
        if (e.stream != null && e.sequence != null) {
          _row('gap', idText: streamSequenceText(e.stream!, e.sequence!));
        }
      case MemberEventKind.refused:
        _notice = switch (e.refusal) {
          Refusal.tooLong => MkText.tooLong,
          Refusal.full => MkText.outboxFull,
          Refusal.streamSpent => MkText.streamSpent,
          null => _notice,
        };
      case MemberEventKind.checkedAt:
        _checkedAt = e.unix ?? _checkedAt;
      case MemberEventKind.depotNotStoring:
        if (e.depot != null) {
          _notice = MkText.depotNotStoring(hexOf(e.depot!));
        }
      case MemberEventKind.depotStoring:
        if (e.depot != null &&
            _notice == MkText.depotNotStoring(hexOf(e.depot!))) {
          _notice = null;
        }
      case MemberEventKind.storageFault:
        _notice = MkText.storageFault;
      case MemberEventKind.storageRecovered:
        _notice = null;
      case MemberEventKind.earlierOnDepot:
      // The line comes with the view items, refreshed below.
      case MemberEventKind.heard:
      case MemberEventKind.inviteUpdate:
        break;
    }
    _refresh();
    notifyListeners();
    _stopIfDrained();
  }

  /// Stops a draining runner once its outbox is empty and the radio holds
  /// the channel.
  void _stopIfDrained() {
    final inv = _invite;
    final r = _runner;
    final rad = radio;
    if (inv == null || r == null || rad == null) return;
    if (_runnerIsRadio) return;
    if (!r.isDraining || !r.outboxEmpty) return;
    if (engineChoiceFor(rad.state, channelHash(secret: inv.secret)) !=
        EngineChoice.radio) {
      return;
    }
    unawaited(_stopRunner());
  }

  /// Takes the view from the runner and logs each gap that has gone.
  void _refresh() {
    final r = _runner;
    final items = <ViewItem>[...?r?.viewItems()];
    if (r is! RadioChannelEngine) {
      final inv = _invite;
      final hash = inv == null ? null : channelHash(secret: inv.secret);
      for (final p in _pendingSends) {
        if (hash == null || p.channel != hash) continue;
        items.add(pendingViewItem(p));
      }
      for (final d in _detached) {
        final dup = d.item.id != null && items.any((i) => i.id == d.item.id);
        if (!dup) items.add(d.item);
      }
    }
    _items = orderBySentTime(items);
    final now = <String>{};
    for (final i in _items) {
      final s = i.stream;
      final from = i.gapFrom;
      final to = i.gapTo;
      if (i.kind != ViewItemKind.gap ||
          s == null ||
          from == null ||
          to == null) {
        continue;
      }
      for (var q = from; q <= to && q - from < 1000; q++) {
        now.add(streamSequenceText(s, q));
      }
    }
    for (final g in _gaps.difference(now)) {
      _row('gap_filled', idText: g);
    }
    _gaps = now;
  }

  void _row(
    String event, {
    MessageId? message,
    String? idText,
    String? state,
    int? depots,
    String? how,
    double? snr,
    int? rssi,
  }) {
    final line = _log.add(
      unixS: clock.unixS,
      monoMs: clock.monoMs,
      event: event,
      message: message,
      messageId: idText,
      state: state,
      depotCount: depots,
      howReceived: how,
      snr: snr,
      rssi: rssi,
    );
    unawaited(
      store.appendLog(line).catchError((Object _) {
        // The row stays in memory and in the next export.
      }),
    );
  }

  @override
  void dispose() {
    _readiness?.cancel();
    _events?.cancel();
    _noticeSub?.cancel();
    host.changes.removeListener(_hostChanged);
    radio?.removeListener(_onRadio);
    radio?.dispose();
    unawaited(_runner?.dispose());
    _drainEvents?.cancel();
    unawaited(_drainRunner?.dispose());
    super.dispose();
  }
}

typedef MkRngMaker = MkRng Function();

/// The runner the app uses: the channel engine over the companion link.
RunnerFactory engineRunnerFactory(EngineClock clock, MkRngMaker rng) =>
    ({
      required host,
      required records,
      required invite,
      required terms,
      required senderPrefix,
      required slotName,
    }) => EngineRunner(
      MeshkeepChannelEngine(
        link: host.link,
        clock: clock,
        store: records,
        secret: invite.secret,
        senderPrefix: senderPrefix,
        terms: terms,
        slotName: slotName,
        rng: rng,
      ),
      ownKey: host.ownKey,
    );

/// The runner for a channel a Meshkeep radio runs.
RadioRunnerFactory radioRunnerFactory(EngineClock clock) =>
    ({
      required host,
      required radio,
      required store,
      required radioKey,
      required invite,
      required channelHash,
    }) => RadioChannelEngine(
      radio: radio,
      clock: clock,
      store: store,
      radioKey: radioKey,
      secret: invite.secret,
      channelHash: channelHash,
      depots: invite.depots,
      validFrom: invite.validFrom,
      validUntil: invite.validUntil,
    );
