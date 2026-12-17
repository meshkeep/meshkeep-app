// Meshkeep: build, validate and reissue invites through the core. Pure
// functions: the clock is a Unix-seconds argument and randomness is an MkRng,
// so the organiser console (meshkeep-spec#213) and the tests drive them
// without a screen.

import 'dart:convert';
import 'dart:typed_data';

import '../bridge/api/error.dart';
import '../bridge/api/invite.dart';
import '../bridge/api/rng.dart';
import 'invite_text.dart';

const int maxInviteDepots = 8;
const int maxEventNameBytes = 32;
const int espnowChannelMin = 1;
const int espnowChannelMax = 13;

enum InviteField { eventName, window, depots, region, espnowChannel }

class InviteProblem {
  const InviteProblem(this.field, this.message);

  final InviteField field;
  final String message;

  @override
  String toString() => message;
}

/// Thrown by the builders when the draft breaks a rule.
class InviteInvalid implements Exception {
  const InviteInvalid(this.problems);

  final List<InviteProblem> problems;

  @override
  String toString() => problems.map((p) => p.message).join(' ');
}

/// What an organiser enters. Times are Unix seconds, null while unparsed.
class InviteDraft {
  const InviteDraft({
    this.eventName = '',
    this.validFrom,
    this.validUntil,
    this.depots = const [],
    this.region = '',
    this.espnowChannel,
  });

  /// The editable parts of an existing invite.
  factory InviteDraft.fromInvite(Invite i) => InviteDraft(
    eventName: i.eventName,
    validFrom: i.validFrom,
    validUntil: i.validUntil,
    depots: List.of(i.depots),
    region: i.region,
    espnowChannel: i.espnowChannel,
  );

  final String eventName;
  final int? validFrom;
  final int? validUntil;

  /// 4 bytes each.
  final List<Uint8List> depots;

  /// Empty, or `#` and 1 to 29 of `a-z`, `0-9`, `-`.
  final String region;

  /// Null or 1 is the default.
  final int? espnowChannel;
}

/// "a1b2c3d4".
String depotHex(List<int> id) =>
    id.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// A depot ID from 8 hex characters (either case, whitespace trimmed), or
/// null.
Uint8List? parseDepotHex(String text) {
  final t = text.trim();
  if (!RegExp(r'^[0-9a-fA-F]{8}$').hasMatch(t)) return null;
  return Uint8List.fromList([
    for (var i = 0; i < 8; i += 2) int.parse(t.substring(i, i + 2), radix: 16),
  ]);
}

/// Unix seconds from "yyyy-MM-dd HH:mm" read as UTC, or null.
int? parseUtc(String text) {
  final m = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$',
  ).firstMatch(text.trim());
  if (m == null) return null;
  final v = [for (var i = 1; i <= 5; i++) int.parse(m.group(i)!)];
  final d = DateTime.utc(v[0], v[1], v[2], v[3], v[4]);
  // DateTime rolls 02-31 over; refuse it.
  if (d.year != v[0] ||
      d.month != v[1] ||
      d.day != v[2] ||
      d.hour != v[3] ||
      d.minute != v[4]) {
    return null;
  }
  final s = d.millisecondsSinceEpoch ~/ 1000;
  return s < 0 || s > 0xFFFFFFFF ? null : s;
}

/// A region name for [eventName] with a random suffix, from the core.
String suggestRegion(String eventName, MkRng rng) =>
    generateRegion(eventName: eventName, rng: rng);

/// Every rule [d] breaks. [nowUnix] adds "the window has ended".
List<InviteProblem> checkDraft(InviteDraft d, {int? nowUnix}) {
  final out = <InviteProblem>[];
  final name = d.eventName.trim();
  if (name.isEmpty) {
    out.add(const InviteProblem(InviteField.eventName, InviteText.needName));
  } else if (utf8.encode(name).length > maxEventNameBytes) {
    out.add(
      const InviteProblem(InviteField.eventName, InviteText.nameTooLong),
    );
  }
  final from = d.validFrom;
  final until = d.validUntil;
  if (from == null || until == null) {
    out.add(const InviteProblem(InviteField.window, InviteText.badDate));
  } else if (until <= from) {
    out.add(const InviteProblem(InviteField.window, InviteText.endBeforeStart));
  } else if (nowUnix != null && until < nowUnix) {
    out.add(const InviteProblem(InviteField.window, InviteText.alreadyEnded));
  }
  if (d.depots.length > maxInviteDepots) {
    out.add(const InviteProblem(InviteField.depots, InviteText.tooManyDepots));
  }
  final seen = <String>{};
  for (final id in d.depots) {
    if (id.length != 4) {
      out.add(const InviteProblem(InviteField.depots, InviteText.badDepot));
    } else if (!seen.add(depotHex(id))) {
      out.add(const InviteProblem(InviteField.depots, InviteText.dupDepot));
    }
  }
  try {
    validateRegion(name: d.region);
  } on MkError {
    out.add(const InviteProblem(InviteField.region, InviteText.badRegion));
  }
  final c = d.espnowChannel;
  if (c != null && (c < espnowChannelMin || c > espnowChannelMax)) {
    out.add(const InviteProblem(InviteField.espnowChannel, InviteText.badEspnow));
  }
  return out;
}

Invite _make(
  InviteDraft d, {
  required int version,
  required List<int> secret,
  required String eventName,
  required String region,
}) => Invite(
  version: version,
  secret: Uint8List.fromList(secret),
  validFrom: d.validFrom!,
  validUntil: d.validUntil!,
  depots: [for (final id in d.depots) Uint8List.fromList(id)],
  region: region,
  eventName: eventName,
  // Channel 1 is the default and is not encoded.
  espnowChannel: d.espnowChannel == 1 ? null : d.espnowChannel,
);

/// Checks that the core accepts [i], and returns it.
Invite _checked(Invite i) {
  try {
    buildInvite(invite: i);
  } on MkError catch (e) {
    throw InviteInvalid([InviteProblem(InviteField.region, e.detail)]);
  }
  return i;
}

/// A new event's invite: version 1 and a fresh secret from [rng]. An empty
/// region stays empty: floods go unscoped, since repeaters without the region
/// would drop them ([suggestRegion] makes one on request).
Invite createInvite(InviteDraft d, MkRng rng, {int? nowUnix}) {
  final problems = checkDraft(d, nowUnix: nowUnix);
  if (problems.isNotEmpty) throw InviteInvalid(problems);
  final name = d.eventName.trim();
  return _checked(
    _make(
      d,
      version: 1,
      secret: newChannelSecret(rng: rng),
      eventName: name,
      region: d.region,
    ),
  );
}

/// The next version of [old] for the same secret, with [changes] to the
/// window, depots and ESP-NOW channel. The name and region stay: members
/// hold them, and an update never carries them.
Invite reissueInvite(Invite old, InviteDraft changes, {int? nowUnix}) {
  final merged = InviteDraft(
    eventName: old.eventName,
    validFrom: changes.validFrom,
    validUntil: changes.validUntil,
    depots: changes.depots,
    region: old.region,
    espnowChannel: changes.espnowChannel,
  );
  final problems = checkDraft(merged, nowUnix: nowUnix);
  if (old.version >= 0xFFFF) {
    problems.add(
      const InviteProblem(InviteField.window, InviteText.versionMax),
    );
  }
  if (problems.isNotEmpty) throw InviteInvalid(problems);
  return _checked(
    _make(
      merged,
      version: old.version + 1,
      secret: old.secret,
      eventName: old.eventName,
      region: old.region,
    ),
  );
}

/// [old] closed and replaced: version 1 under a new secret from [rng], with
/// no depots. A depot ID names one depot channel, whose keys come from the
/// secret and the ID, so the old IDs would pin depots that do not hold the new
/// channel; depots join by reissue once provisioned. The old secret still
/// opens the old channel, which nobody uses any more.
Invite newSecretInvite(
  Invite old,
  MkRng rng, {
  InviteDraft? changes,
  int? nowUnix,
}) {
  final d = changes ?? InviteDraft.fromInvite(old);
  final merged = InviteDraft(
    eventName: old.eventName,
    validFrom: d.validFrom,
    validUntil: d.validUntil,
    depots: const [],
    region: old.region,
    espnowChannel: d.espnowChannel,
  );
  final problems = checkDraft(merged, nowUnix: nowUnix);
  if (problems.isNotEmpty) throw InviteInvalid(problems);
  return _checked(
    _make(
      merged,
      version: 1,
      secret: newChannelSecret(rng: rng),
      eventName: old.eventName,
      region: old.region,
    ),
  );
}

/// [i] with [id] appended to its depots and the version raised by one; what
/// the core's `with_depot` does. Throws [InviteInvalid] for a listed depot or
/// a ninth.
Invite inviteWithDepot(Invite i, Uint8List id) => reissueInvite(
  i,
  InviteDraft(
    validFrom: i.validFrom,
    validUntil: i.validUntil,
    depots: [...i.depots, id],
    espnowChannel: i.espnowChannel,
  ),
);

/// [i] with [id] removed and the version raised by one.
Invite inviteWithoutDepot(Invite i, Uint8List id) => reissueInvite(
  i,
  InviteDraft(
    validFrom: i.validFrom,
    validUntil: i.validUntil,
    depots: [
      for (final d in i.depots)
        if (depotHex(d) != depotHex(id)) d,
    ],
    espnowChannel: i.espnowChannel,
  ),
);
