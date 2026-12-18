// Meshkeep: the provisioning visit as state a screen can show. One depot,
// one link, one visit: connect, claim or unlock, work, then done.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../bridge/api/error.dart';
import '../bridge/api/invite.dart';
import '../engine/clock.dart';
import '../bridge/api/provision.dart';
import 'announcements.dart';
import 'client.dart';
import 'frames.dart';
import 'links.dart';
import 'messages.dart';
import 'provisioner.dart';
import 'ws_transport.dart';

enum ProvisionStage {
  /// Pick USB or the connected radio.
  choose,

  /// Link open, depot answered; claim or unlock.
  locked,

  /// Unlocked: channels and settings.
  ready,

  /// The visit ended.
  done,

  /// Over USB, a depot whose store or core failed to start: only a reset.
  stopped,
}

class ProvisionController extends ChangeNotifier {
  ProvisionController({
    required this.links,
    required this.clock,
    RandomBytes? random,
  }) : random = random ?? secureRandomBytes;

  final ProvisionLinks links;
  final EngineClock clock;
  final RandomBytes random;

  ProvisionStage stage = ProvisionStage.choose;
  bool busy = false;

  /// The last failure or notice, one line.
  String? message;
  bool messageIsError = false;

  ProvDepotInfo? info;
  List<HeldChannel> held = const [];

  /// Over USB (the depot's own account of the link), which `DEPOT_RESET`
  /// needs.
  bool get overUsb => info?.transport == 0;

  /// The invite the organiser gave, as reissued by each op since.
  Invite? invite;

  /// The depot ID of the last channel added, and how many adds succeeded; a
  /// listener (the organiser's plan) reads these after each notification.
  Uint8List? lastAdded;
  int addCount = 0;

  /// Set by an organiser's visit: read the announcements of the depot with
  /// [focusDepot] (or the one last added) on every refresh.
  bool readAnnouncements = false;
  Uint8List? focusDepot;

  /// The focus depot's last announcements, newest first, as of the last
  /// refresh.
  List<Announcement> announcements = const [];

  /// The depot's firmware (core version) from `HELLO`.
  String? firmware;

  /// How many reads-only refreshes and removals succeeded, and the depot ID
  /// last removed; a listener reads these after each notification.
  int refreshCount = 0;
  int removeCount = 0;
  Uint8List? lastRemoved;

  /// The reissued invite's text, once an op changed it.
  String? reissuedText;

  List<String> ports = const [];

  DepotProvisioner? _prov;
  DepotClient? _client;
  ProvisionLink? _link;

  /// Opens the last USB port again, to find the depot after a reset.
  Future<ProvisionLink> Function()? _reopen;

  /// The link is the depot's access point, where `DEPOT_RESET` is refused.
  bool get overWifi => _link is WsProvisionLink;

  bool get usbAllowed =>
      links.platform == ProvisionPlatform.usbAndBle ||
      links.platform == ProvisionPlatform.usbOnly;
  bool get bleAllowed =>
      links.platform == ProvisionPlatform.usbAndBle ||
      links.platform == ProvisionPlatform.bleOnly;
  bool get repeaterBuild => _prov?.repeater ?? false;

  /// The line to show when this platform cannot do something.
  String? get platformNote {
    switch (links.platform) {
      case ProvisionPlatform.none:
        return ProvText.webNo;
      case ProvisionPlatform.bleOnly:
        return ProvText.iosNoUsb;
      case ProvisionPlatform.usbAndBle:
      case ProvisionPlatform.usbOnly:
        return null;
    }
  }

  Future<void> refreshPorts() async {
    try {
      ports = await links.ports();
    } catch (_) {
      ports = const [];
    }
    notifyListeners();
  }

  void setInvite(Invite? i) {
    invite = i;
    notifyListeners();
  }

  Future<void> connectUsb(String port) {
    _reopen = () => links.openUsb(port);
    return _connect(_reopen!, f: frameMax, handshake: true);
  }

  bool get wifiAllowed {
    final Object l = links;
    return l is WifiProvisionLinks && l.wifiAllowed;
  }

  /// The depot's access point, which the phone has joined already. The
  /// depot has no stock handshake: the first frame is `HELLO`.
  Future<void> connectWifi() {
    final Object l = links;
    if (l is! WifiProvisionLinks) return Future.value();
    _reopen = null;
    return _connect(l.openWifi, f: frameMax, handshake: false);
  }

  Future<void> connectBle() {
    _reopen = null;
    final link = links.connectedBle();
    if (link == null) {
      _note(
        links.connectedOther ? ProvText.notBle : ProvText.connectRadioFirst,
        error: true,
      );
      return Future.value();
    }
    // The smallest budget any link allows; the radio's MTU is not read here.
    return _connect(() async => link, f: frameMin, handshake: false);
  }

  Future<void> _connect(
    Future<ProvisionLink> Function() open, {
    required int f,
    required bool handshake,
  }) => _run(() async {
    // A link left from an earlier visit goes first, with its binding.
    await _closeLink();
    final link = await open();
    _link = link;
    final client = DepotClient(link: link, clock: clock, f: f);
    _client = client;
    final prov = DepotProvisioner(client: client, random: random);
    _prov = prov;
    try {
      info = await prov.open(handshake: handshake);
      firmware = prov.hello?.coreVersion.join('.');
    } catch (e) {
      if (e is! ProvisionException ||
          e.failure != ProvisionFailure.stoppedDepot) {
        // Every other failure lets go of the link and any WiFi binding. A
        // depot at its limit closes at once: say so rather than time out.
        final busy = link is WsProvisionLink && link.busy;
        await _closeLink();
        if (busy) throw const DepotBusyException();
        rethrow;
      }
      // Keep the link: the user may reset it.
      info = null;
      held = const [];
      stage = ProvisionStage.stopped;
      _note(ProvText.stopped, error: true);
      return;
    }
    stage = info!.unlocked ? ProvisionStage.ready : ProvisionStage.locked;
    if (info!.unlocked) await _refresh();
    message = null;
  }, onFail: _closeLink);

  Future<void> claim(String password, {String? confirm}) {
    if (!DepotProvisioner.passwordFits(password)) {
      _note(ProvText.passwordRule, error: true);
      notifyListeners();
      return Future.value();
    }
    if (confirm != null && confirm != password) {
      _note(ProvText.passwordsDiffer, error: true);
      notifyListeners();
      return Future.value();
    }
    return _claim(password);
  }

  Future<void> _claim(String password) => _run(() async {
    await _prov!.claim(password);
    await _refresh();
    stage = ProvisionStage.ready;
    message = null;
  });

  Future<void> unlock(String password) => _run(() async {
    await _prov!.unlock(password);
    await _refresh();
    stage = ProvisionStage.ready;
    message = null;
  });

  Future<void> _refresh() async {
    info = await _prov!.info();
    held = await _prov!.channels();
    await _readAnnouncements();
  }

  Future<void> _readAnnouncements() async {
    announcements = const [];
    final id = lastAdded ?? focusDepot;
    if (!readAnnouncements || id == null) return;
    final i = held.indexWhere(
      (h) => h.depotIdHex == hex(id),
    );
    if (i < 0) return;
    try {
      announcements = await _prov!.announcements(i);
    } on ProvisionException {
      // Firmware without the op: the visit is recorded without them.
    }
  }

  /// A visit that only reads: depot info, channels and announcements.
  Future<void> refreshVisit() => _run(() async {
    await _refresh();
    refreshCount++;
    _note(ProvText.visitRead);
  });

  /// Adds the channel of the current invite, or replaces its area paths.
  /// [pathLines] are hex, one `path_len || path` per line.
  Future<void> add(String pathLines) => _run(() async {
    final i = invite;
    if (i == null) {
      _note(ProvText.notInvite, error: true);
      return;
    }
    final paths = <Uint8List>[];
    for (final line in pathLines.split('\n')) {
      if (line.trim().isEmpty) continue;
      final p = parseAreaPath(line);
      if (p == null) {
        _note(ProvText.badPath, error: true);
        return;
      }
      paths.add(p);
    }
    if (paths.length > maxAreaPaths) {
      _note(ProvText.tooManyPaths, error: true);
      return;
    }
    final r = await _prov!.add(i, areaPaths: paths);
    invite = r.invite;
    lastAdded = r.depotId;
    addCount++;
    if (r.reissued) reissuedText = r.inviteText;
    await _refresh();
    _note(ProvText.added);
  });

  Future<void> remove(Uint8List depotId) => _run(() async {
    final next = await _prov!.remove(depotId, invite: invite);
    if (next != null) {
      invite = next;
      reissuedText = buildInviteText(next);
    }
    lastRemoved = depotId;
    removeCount++;
    await _refresh();
    _note(ProvText.removed);
  });

  Future<void> setEspNow({required bool on, required int channel}) =>
      _run(() async {
        final next = await _prov!.setEspNow(
          on: on,
          channel: channel,
          invite: invite,
        );
        if (next != null) {
          invite = next;
          reissuedText = buildInviteText(next);
        }
        await _refresh();
        _note(ProvText.settingsSaved);
      });

  /// Wipes the depot. The caller has confirmed. If the answer is lost or
  /// the depot goes quiet while it erases, or the depot had failed to start,
  /// waits for it to come back (about 90 s) and checks it is blank.
  Future<void> reset() => _run(() async {
    // A stopped depot may fail to start again: confirm it even after OK.
    final wasStopped = stage == ProvisionStage.stopped;
    final outcome = await _prov!.reset();
    await _closeLink();
    stage = ProvisionStage.choose;
    if (outcome == ProvResetKind.wiped && !wasStopped) {
      _note(ProvText.resetOk);
      return;
    }
    _note(ProvText.resetWaiting);
    notifyListeners();
    final back = await _awaitReset();
    _note(back ?? ProvText.resetOk, error: back != null);
  });

  /// Reconnects after a reset in progress. Null once the depot is back and
  /// blank, else the line to show.
  Future<String?> _awaitReset() async {
    final reopen = _reopen;
    if (reopen == null) return ProvText.resetUnconfirmed;
    // The link I/O is here; the bounds and the reading of each answer are
    // the core's (through the bridge).
    final tries = resetReconnectTries();
    final interval = resetReconnectIntervalMs();
    for (var i = 0; i < tries; i++) {
      await _sleep(interval);
      ProvisionLink? link;
      DepotClient? client;
      try {
        link = await reopen();
        client = DepotClient(link: link, clock: clock);
        final prov = DepotProvisioner(client: client, random: random);
        final ProvDepotInfo got;
        try {
          got = await prov.open(handshake: true);
        } on ProvisionException catch (e) {
          if (e.failure == ProvisionFailure.stoppedDepot) {
            return ProvText.resetStillStopped;
          }
          // Still erasing or restarting, or DEPOT_INFO was lost: again.
          continue;
        }
        try {
          // Drops nothing on a blank depot; its answer does not decide.
          await prov.finish();
        } catch (_) {}
        return resetConfirmed(info: got) ? null : ProvText.resetUnconfirmed;
      } catch (_) {
        continue;
      } finally {
        await client?.close();
        await link?.close();
      }
    }
    return ProvText.resetUnconfirmed;
  }

  Future<void> _sleep(int ms) {
    final done = Completer<void>();
    clock.at(clock.monoMs + ms, done.complete);
    return done.future;
  }

  /// Ends the visit with `HELLO`, then closes the link.
  Future<void> finish() => _run(() async {
    await _prov!.finish();
    await _closeLink();
    stage = ProvisionStage.done;
    _note(ProvText.doneNote);
  });

  /// The user left. Ends the visit if one is open, without reporting.
  Future<void> abandon() async {
    if (_prov != null && stage == ProvisionStage.ready && !busy) {
      try {
        await _prov!.finish();
      } catch (_) {}
    }
    await _closeLink();
  }

  /// The app went to the background or came back. The WiFi binding is let
  /// go while away and taken again on return.
  Future<void> appPaused() async {
    final l = _link;
    if (l is WsProvisionLink) await l.pause();
  }

  Future<void> appResumed() async {
    final l = _link;
    if (l is! WsProvisionLink) return;
    try {
      await l.resume();
    } catch (_) {
      // No WiFi to bind to: the link is no use. Let go of it.
      await _closeLink();
      stage = ProvisionStage.choose;
      _note(ProvText.unreachable, error: true);
      notifyListeners();
    }
  }

  Future<void> _closeLink() async {
    await _client?.close();
    await _link?.close();
    _client = null;
    _link = null;
    _prov = null;
  }

  bool _disposed = false;

  /// An op still running when the screen closed finishes quietly.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Shows [text] as a failure, for something the screen's owner did with
  /// the visit's result.
  void showError(String text) {
    _note(text, error: true);
    notifyListeners();
  }

  void _note(String text, {bool error = false}) {
    message = text;
    messageIsError = error;
  }

  Future<void> _run(
    Future<void> Function() body, {
    Future<void> Function()? onFail,
  }) async {
    if (busy) return;
    busy = true;
    notifyListeners();
    try {
      await body();
    } on ProvisionException catch (e) {
      _note(ProvText.failure(e, denied: _prov?.denied ?? 0), error: true);
      await onFail?.call();
    } on DepotBusyException {
      _note(ProvText.depotBusy, error: true);
      await onFail?.call();
    } on MkError {
      _note(
        ProvText.failure(const ProvisionException(ProvisionFailure.badReply)),
        error: true,
      );
    } on ArgumentError {
      _note(
        ProvText.failure(
          const ProvisionException(
            ProvisionFailure.status,
            status: statusBadFrame,
          ),
        ),
        error: true,
      );
    } catch (_) {
      _note(ProvText.unreachable, error: true);
      await onFail?.call();
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
