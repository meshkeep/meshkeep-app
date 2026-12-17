// Meshkeep: provisioning a depot, as the organiser's app does it (meshkeep-spec
// docs/wire-format.md section 8, ADR 0033). The ops and their order are the
// spec's; the keys and the record come from the core through the bridge.

import 'dart:convert';
import 'dart:typed_data';

import '../bridge/api/invite.dart';
import '../bridge/api/keys.dart';
import '../bridge/api/provision.dart';
import 'announcements.dart';
import 'client.dart';
import 'frames.dart';

/// [n] random bytes from the operating system's CSPRNG in the app; a fixed
/// stream in tests.
typedef RandomBytes = Uint8List Function(int n);

/// One depot channel the depot holds.
class HeldChannel {
  const HeldChannel(this.data);

  final ProvChannelRead data;

  int get hash => data.hash;
  Uint8List get depotId => Uint8List.fromList(data.depotId);
  String get depotIdHex => hex(data.depotId);
}

/// What adding or updating a channel produced.
class AddResult {
  const AddResult({
    required this.depotId,
    required this.invite,
    required this.inviteText,
    required this.reissued,
    required this.epoch,
  });

  final Uint8List depotId;

  /// The invite with [depotId] pinned: one version higher unless it already
  /// was.
  final Invite invite;
  final String inviteText;

  /// False if the invite already pinned the depot.
  final bool reissued;

  /// The depot's store epoch for the channel.
  final int epoch;
}

/// A new invite version for the same channel: [depots] and the ESP-NOW
/// channel as given, everything else kept.
Invite reissueInvite(
  Invite i, {
  List<Uint8List>? depots,
  bool setEspNow = false,
  int? espnowChannel,
}) {
  if (i.version >= 0xFFFF) {
    throw const ProvisionException(ProvisionFailure.badReply);
  }
  return Invite(
    version: i.version + 1,
    secret: i.secret,
    validFrom: i.validFrom,
    validUntil: i.validUntil,
    depots: depots ?? i.depots,
    region: i.region,
    eventName: i.eventName,
    espnowChannel: setEspNow
        ? (espnowChannel == 1 ? null : espnowChannel)
        : i.espnowChannel,
  );
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

extension DepotInfoX on ProvDepotInfo {
  /// False for a depot without ESP-NOW, which reports both settings as 0.
  bool get hasEspNow => espnow != 0 || espnowChannel != 0;
}

class DepotProvisioner {
  DepotProvisioner({required this.client, required this.random});

  final DepotClient client;
  final RandomBytes random;

  /// True once the stock handshake showed a depot built on the repeater.
  bool repeater = false;

  /// What `HELLO` said, once the depot answered it.
  ProvHelloReply? hello;

  /// Wrong passwords in a row, for the "try again" hint.
  int denied = 0;

  /// Starts a visit: the stock handshake when [handshake] (a serial port),
  /// then `HELLO` and `DEPOT_INFO`.
  Future<ProvDepotInfo> open({required bool handshake}) async {
    client.start();
    if (handshake) {
      final r = await client.stock(
        provDeviceQueryFrame(),
        (f) => buildFromHandshake(frame: f) != null,
      );
      final mode = r == null ? null : buildFromHandshake(frame: r);
      if (mode == null) {
        throw const ProvisionException(ProvisionFailure.noAnswer);
      }
      repeater = mode == ProvMode.repeater;
      client.link.setMode(mode);
      if (!repeater) {
        // A companion build starts its session with APP_START. One send: a
        // depot that does not answer it still takes HELLO.
        await client.stock(
          provAppStartFrame(appName: 'Meshkeep'),
          (f) => f.isNotEmpty && f[0] == respStockSelfInfo,
          attempts: 1,
        );
      }
    }
    final reply = await client.run(client.core.hello(eventVersion: 1));
    // The core's reading of HELLO (wire format section 8).
    final outcome = helloOutcome(repeater: repeater, reply: reply);
    switch (outcome.kind) {
      case ProvHelloKind.depot:
        hello = parseHelloReply(body: reply.body);
      case ProvHelloKind.stoppedDepot:
        throw ProvisionException(
          ProvisionFailure.stoppedDepot,
          status: reply.status,
          op: opHello,
        );
      case ProvHelloKind.noDepotRole:
        throw const ProvisionException(ProvisionFailure.notDepot, op: opHello);
      case ProvHelloKind.unreadable:
        throw const ProvisionException(ProvisionFailure.badReply, op: opHello);
      case ProvHelloKind.refused:
        await _ok(opHello, reply);
    }
    return info();
  }

  Future<ProvDepotInfo> info() async {
    final r = await _ok(opDepotInfo, await client.run(client.core.depotInfo()));
    final d = parseDepotInfo(body: r.body);
    if (d == null) {
      throw const ProvisionException(
        ProvisionFailure.badReply,
        op: opDepotInfo,
      );
    }
    return d;
  }

  static bool passwordFits(String p) {
    final n = utf8.encode(p).length;
    return n >= passwordMin && n <= passwordMax;
  }

  /// Claims an unclaimed depot with [password]; the session is then unlocked.
  Future<void> claim(String password) async {
    _checkPassword(password);
    final bytes = utf8.encode(password);
    try {
      await _ok(
        opSetPassword,
        await client.run(client.core.setPassword(password: bytes)),
      );
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
    denied = 0;
  }

  /// Unlocks the session. A wrong password is `DENIED`, and so is a depot
  /// holding off guesses.
  Future<void> unlock(String password) async {
    final bytes = utf8.encode(password);
    final ProvResponse r;
    try {
      r = await client.run(client.core.unlock(password: bytes));
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
    if (r.status == statusDenied) denied++;
    await _ok(opUnlock, r);
    denied = 0;
  }

  void _checkPassword(String p) {
    if (!passwordFits(p)) throw ArgumentError('password length');
  }

  /// The last announcements of the channel at slot [index], newest first.
  Future<List<Announcement>> announcements(int index) async {
    final r = await _ok(
      opDepotAnnouncements,
      await client.run(client.core.depotAnnouncements(index: index)),
    );
    final a = parseAnnouncements(r.body);
    if (a == null) {
      throw const ProvisionException(
        ProvisionFailure.badReply,
        op: opDepotAnnouncements,
      );
    }
    return a.entries;
  }

  /// Every depot channel, in slot order.
  Future<List<HeldChannel>> channels() async {
    final out = <HeldChannel>[];
    var count = 1;
    for (var i = 0; i < count; i++) {
      final r = await _ok(
        opDepotChannel,
        await client.run(client.core.depotChannel(index: i)),
      );
      final c = parseChannelReply(body: r.body);
      if (c == null) {
        throw const ProvisionException(
          ProvisionFailure.badReply,
          op: opDepotChannel,
        );
      }
      count = c.channels;
      final ch = c.entry;
      if (ch != null) out.add(HeldChannel(ch));
    }
    return out;
  }

  Future<ProvResponse> _addRecord(List<int> record) =>
      client.run(client.core.configureDepotChannel(record: record));

  /// Adds the channel of [invite] to the depot, or replaces its area paths
  /// if the depot holds it. [areaPaths] are `path_len || path`, at most 8.
  ///
  /// Follows the spec's order: read every channel; reuse a depot ID the
  /// invite pins, or one an earlier attempt left under the channel's hash
  /// (probed by sending its record: `MK_ERR_INPUT` means another channel);
  /// else draw a new one. Then check the digest the depot reports.
  Future<AddResult> add(
    Invite invite, {
    List<Uint8List> areaPaths = const [],
  }) async {
    if (areaPaths.length > maxAreaPaths) {
      throw ArgumentError('at most $maxAreaPaths area paths');
    }
    final hash = channelHash(secret: invite.secret);
    final held = await channels();
    bool pinned(List<int> d) => invite.depots.any((p) => _same(p, d));
    Uint8List record(Uint8List d) =>
        depotRecord(secret: invite.secret, depotId: d, areaPaths: areaPaths);

    Uint8List? d;
    final sameHash = [
      for (final h in held)
        if (h.hash == hash) h,
    ];
    for (final h in sameHash) {
      if (pinned(h.depotId)) {
        d = h.depotId;
        break;
      }
    }
    if (d == null) {
      for (final h in sameHash) {
        final r = await _addRecord(record(h.depotId));
        if (r.status == statusOk) {
          d = h.depotId;
          break;
        }
        if (r.status != statusErrInput) await _ok(opConfigure, r);
      }
    }
    if (d == null) {
      for (var i = 0; i < 32 && d == null; i++) {
        final n = random(4);
        if (!pinned(n) && !held.any((h) => _same(h.depotId, n))) d = n;
      }
      if (d == null) {
        throw const ProvisionException(ProvisionFailure.badReply);
      }
    }
    final rec = record(d);
    await _ok(opConfigure, await _addRecord(rec));

    final now = await channels();
    HeldChannel? mine;
    for (final h in now) {
      if (_same(h.depotId, d)) mine = h;
    }
    final want = depotRecordDigest(record: rec);
    if (mine == null ||
        !_same(mine.data.digest, want) ||
        mine.data.pathCount != areaPaths.length) {
      throw const ProvisionException(
        ProvisionFailure.badReply,
        op: opDepotChannel,
      );
    }
    final already = pinned(d);
    final next = already ? invite : inviteWithDepot(invite: invite, depotId: d);
    return AddResult(
      depotId: d,
      invite: next,
      inviteText: buildInvite(invite: next),
      reissued: !already,
      epoch: mine.data.epoch,
    );
  }

  /// Removes the channel under [depotId]; also done if it is not held. With
  /// [invite], returns it reissued without the depot (null if it did not
  /// pin it).
  Future<Invite?> remove(Uint8List depotId, {Invite? invite}) async {
    await _ok(
      opConfigure,
      await client.run(client.core.configureDepotRemove(depotId: depotId)),
    );
    if (invite == null || !invite.depots.any((p) => _same(p, depotId))) {
      return null;
    }
    return reissueInvite(
      invite,
      depots: [
        for (final p in invite.depots)
          if (!_same(p, depotId)) p,
      ],
    );
  }

  /// Sets ESP-NOW on or off and its channel (1 to 13). Returns [invite]
  /// reissued with the channel if it changed there; the settings are read
  /// back from `DEPOT_INFO`.
  Future<Invite?> setEspNow({
    required bool on,
    required int channel,
    Invite? invite,
  }) async {
    if (channel < 1 || channel > 13) throw ArgumentError('channel');
    await _ok(
      opDepotSettings,
      await client.run(
        client.core.depotSettings(espnow: on ? 1 : 0, channel: channel),
      ),
    );
    final back = await info();
    if ((back.espnow != 0) != on || back.espnowChannel != channel) {
      throw const ProvisionException(
        ProvisionFailure.badReply,
        op: opDepotSettings,
      );
    }
    if (invite == null || (invite.espnowChannel ?? 1) == channel) return null;
    return reissueInvite(invite, setEspNow: true, espnowChannel: channel);
  }

  /// Wipes every channel, the password and the store. Over USB only; on a
  /// stopped depot, without a session. The depot erases and reboots, so no
  /// `HELLO` follows. Returns [ProvResetKind.wiped] or
  /// [ProvResetKind.inProgress] as the core reads the answer; a refusal is
  /// thrown.
  Future<ProvResetKind> reset() async {
    ProvResponse? r;
    try {
      r = await client.run(client.core.depotReset());
    } on ProvisionException catch (e) {
      if (e.failure != ProvisionFailure.noAnswer) rethrow;
    } catch (_) {
      // The link dropped: native USB goes away at the reboot.
    }
    final o = resetOutcome(reply: r);
    if (o.kind == ProvResetKind.refused) {
      throw ProvisionException(
        ProvisionFailure.status,
        status: o.status,
        op: opDepotReset,
      );
    }
    return o.kind;
  }

  /// Ends the visit with `HELLO`, which drops the unlock. Call it before
  /// reporting the work done.
  Future<void> finish() async {
    await _ok(opHello, await client.run(client.core.hello(eventVersion: 1)));
  }

  Future<ProvResponse> _ok(int op, ProvResponse r) async {
    if (r.status == statusUnknownOp && op == opHello) {
      throw ProvisionException(
        ProvisionFailure.notDepot,
        status: r.status,
        op: op,
      );
    }
    if (r.status != statusOk) {
      throw ProvisionException(
        ProvisionFailure.status,
        status: r.status,
        op: op,
      );
    }
    return r;
  }
}

/// The text form of an invite.
String buildInviteText(Invite i) => buildInvite(invite: i);
