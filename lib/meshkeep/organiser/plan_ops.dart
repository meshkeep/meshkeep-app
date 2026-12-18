// Meshkeep: the console's actions on a plan (meshkeep-spec docs/web-console.md,
// Actions). Pure functions: the clock is a Unix-seconds argument and
// randomness is an MkRng, so tests drive them without a screen. Invites are
// built through the invite helpers and the core.

import 'dart:typed_data';

import '../bridge/api/invite.dart';
import '../bridge/api/rng.dart';
import '../invite/invite_builder.dart';
import '../provision/frames.dart' show hex;
import 'plan.dart';

String _depotKey(List<int> id) => hex(id);

/// A fresh plan ID from [rng]. Independent of any channel secret.
String newPlanId(MkRng rng) => hex(newChannelSecret(rng: rng).sublist(0, 8));

/// A plan for a new invite. Depots the invite already pins are Provisioned,
/// labelled by their ID.
EventPlan planFromInvite(Invite invite, String planId, int nowUnix) =>
    EventPlan(
      planId: planId,
      invite: buildInvite(invite: invite),
      depots: [
        for (final id in invite.depots)
          PlannedDepot(
            id: id,
            label: depotHex(id),
            state: DepotState.provisioned,
          ),
      ],
      createdAt: nowUnix,
      updatedAt: nowUnix,
    );

/// [plan]'s invite with only its Provisioned depots pinned: the base for a
/// reissue.
Invite pinnedInvite(EventPlan plan) {
  final i = plan.parsed;
  return Invite(
    version: i.version,
    secret: i.secret,
    validFrom: i.validFrom,
    validUntil: i.validUntil,
    depots: [
      for (final d in plan.depots)
        if (d.state == DepotState.provisioned && d.id != null) d.id!,
    ],
    region: i.region,
    eventName: i.eventName,
    espnowChannel: i.espnowChannel,
  );
}

/// Reissue: the same secret, version + 1, pinned depots = Provisioned depots.
/// [changes] may move the window or the ESP-NOW channel.
EventPlan reissuePlan(
  EventPlan plan,
  int nowUnix, {
  InviteDraft? changes,
}) {
  _editable(plan);
  final base = pinnedInvite(plan);
  final next = reissueInvite(
    base,
    changes ?? InviteDraft.fromInvite(base),
    nowUnix: nowUnix,
  );
  return applyReissued(plan, next, nowUnix);
}

/// Takes a reissued [next] (same secret, higher version) into [plan]: depots
/// it no longer pins become Retired and are listed in `retired`; IDs it pins
/// that the plan lacks are added as Provisioned.
EventPlan applyReissued(EventPlan plan, Invite next, int nowUnix) {
  _editable(plan);
  final old = plan.parsed;
  if (!inviteReplaces(newer: next, older: old)) {
    throw const InviteInvalid([
      InviteProblem(InviteField.window, 'Not a later version of this invite.'),
    ]);
  }
  final pinned = {for (final d in next.depots) _depotKey(d)};
  final retired = [...plan.retired];
  final depots = <PlannedDepot>[];
  for (final d in plan.depots) {
    final id = d.id;
    if (id != null && pinned.remove(_depotKey(id))) {
      depots.add(
        d.state == DepotState.retired
            ? d.copyWith(state: DepotState.provisioned)
            : d,
      );
      retired.removeWhere((r) => _depotKey(r) == _depotKey(id));
    } else if (id != null && d.state == DepotState.provisioned) {
      depots.add(d.copyWith(state: DepotState.retired));
      if (!retired.any((r) => _depotKey(r) == _depotKey(id))) retired.add(id);
    } else {
      depots.add(d);
    }
  }
  for (final k in pinned) {
    final id = next.depots.firstWhere((d) => _depotKey(d) == k);
    depots.add(
      PlannedDepot(
        id: id,
        label: depotHex(id),
        state: DepotState.provisioned,
      ),
    );
  }
  return plan.copyWith(
    invite: buildInvite(invite: next),
    depots: depots,
    retired: retired,
    updatedAt: nowUnix,
  );
}

/// Whether [next] differs from [old] only by an added depot: the same channel
/// secret, event name, region, validity window and ESP-NOW channel, with every
/// depot [old] pins still pinned and exactly one new one. [next] must be a
/// later version of [old].
bool addsOnlyDepot(Invite old, Invite next) {
  if (!inviteReplaces(newer: next, older: old)) return false;
  if (next.eventName != old.eventName || next.region != old.region) {
    return false;
  }
  if (next.validFrom != old.validFrom || next.validUntil != old.validUntil) {
    return false;
  }
  if ((next.espnowChannel ?? 1) != (old.espnowChannel ?? 1)) return false;
  if (next.depots.length != old.depots.length + 1) return false;
  final oldIds = {for (final d in old.depots) _depotKey(d)};
  final nextIds = {for (final d in next.depots) _depotKey(d)};
  return nextIds.length == next.depots.length &&
      oldIds.length == old.depots.length &&
      oldIds.every(nextIds.contains);
}

/// Retire a Provisioned depot: reissue without it; it moves to Retired and
/// its ID to `retired`.
EventPlan retireDepot(EventPlan plan, int index, int nowUnix) {
  _editable(plan);
  final d = plan.depots[index];
  if (d.state != DepotState.provisioned || d.id == null) {
    throw StateError('Only a provisioned depot can be retired.');
  }
  final base = pinnedInvite(plan);
  final next = inviteWithoutDepot(base, d.id!);
  return applyReissued(plan, next, nowUnix);
}

/// New secret: the result is the old plan marked Replaced and the new plan.
/// The new plan copies labels, area paths and notes; every depot is back to
/// Planned with no ID and no visit, and the window and ESP-NOW channel carry
/// over unless [changes] moves them.
({EventPlan replaced, EventPlan created}) newSecretPlan(
  EventPlan plan,
  MkRng rng,
  int nowUnix, {
  InviteDraft? changes,
}) {
  _editable(plan);
  final next = newSecretInvite(
    plan.parsed,
    rng,
    changes: changes,
    nowUnix: nowUnix,
  );
  return _replace(plan, next, newPlanId(rng), nowUnix);
}

/// As [newSecretPlan], from a new invite [next] the form already built.
({EventPlan replaced, EventPlan created}) applyNewSecret(
  EventPlan plan,
  Invite next,
  String newId,
  int nowUnix,
) {
  _editable(plan);
  return _replace(plan, next, newId, nowUnix);
}

({EventPlan replaced, EventPlan created}) _replace(
  EventPlan plan,
  Invite next,
  String newId,
  int nowUnix,
) {
  final created = EventPlan(
    planId: newId,
    invite: buildInvite(invite: next),
    depots: [
      for (final d in plan.depots)
        if (d.state != DepotState.retired)
          PlannedDepot(
            label: d.label,
            areaPaths: d.areaPaths,
            notes: d.notes,
          ),
    ],
    createdAt: nowUnix,
    updatedAt: nowUnix,
  );
  return (
    replaced: plan.copyWith(
      replaced: true,
      replacedBy: newId,
      updatedAt: nowUnix,
    ),
    created: created,
  );
}

/// Adds a Planned depot.
EventPlan addPlannedDepot(
  EventPlan plan,
  String label,
  List<Uint8List> areaPaths,
  int nowUnix, {
  String notes = '',
}) {
  _editable(plan);
  _checkDepotFields(label, areaPaths);
  return plan.copyWith(
    depots: [
      ...plan.depots,
      PlannedDepot(label: label.trim(), areaPaths: areaPaths, notes: notes),
    ],
    updatedAt: nowUnix,
  );
}

/// Edits a depot's label, area paths and notes. A changed area path set marks
/// a Provisioned depot for a visit.
EventPlan editDepot(
  EventPlan plan,
  int index,
  int nowUnix, {
  required String label,
  required List<Uint8List> areaPaths,
  String notes = '',
}) {
  _editable(plan);
  _checkDepotFields(label, areaPaths);
  final d = plan.depots[index];
  final changed = _pathsText(d.areaPaths) != _pathsText(areaPaths);
  final depots = [...plan.depots];
  depots[index] = d.copyWith(
    label: label.trim(),
    areaPaths: areaPaths,
    notes: notes,
    visitDue: d.visitDue || (changed && d.state == DepotState.provisioned),
  );
  return plan.copyWith(depots: depots, updatedAt: nowUnix);
}

/// Removes a Planned depot (one with no ID yet).
EventPlan removePlannedDepot(EventPlan plan, int index, int nowUnix) {
  _editable(plan);
  if (plan.depots[index].state != DepotState.planned) {
    throw StateError('Only a planned depot can be removed.');
  }
  return plan.copyWith(
    depots: [...plan.depots]..removeAt(index),
    updatedAt: nowUnix,
  );
}

/// A provisioning visit added the channel to the depot at [index]: it now has
/// [depotId], the invite may be reissued with it pinned, and [visit] is its
/// last visit. A depot that already has another ID keeps it (the visit was to
/// a different depot), as does one whose [depotId] belongs to another entry;
/// the invite change is still taken.
EventPlan recordProvisioned(
  EventPlan plan,
  int index,
  Uint8List depotId,
  Invite invite,
  Map<String, Object?> visit,
  int nowUnix,
) {
  _editable(plan);
  final cur = plan.depots[index];
  final other = plan.depots.indexed.any(
    (e) => e.$1 != index && e.$2.id != null && _depotKey(e.$2.id!) == _depotKey(depotId),
  );
  var next = plan;
  if (!other && (cur.id == null || _depotKey(cur.id!) == _depotKey(depotId))) {
    final depots = [...plan.depots];
    depots[index] = cur.copyWith(
      id: depotId,
      state: DepotState.provisioned,
      lastVisit: visit,
      visitDue: false,
    );
    next = plan.copyWith(depots: depots, updatedAt: nowUnix);
  }
  return recordInvite(next, invite, nowUnix);
}

/// A visit read the depot at [index] and stored what it returned. Allowed on a
/// replaced plan too: it records what the depot reported, not an edit.
EventPlan recordVisit(
  EventPlan plan,
  int index,
  Map<String, Object?> visit,
  int nowUnix,
) {
  final depots = [...plan.depots];
  depots[index] = depots[index].copyWith(lastVisit: visit);
  return plan.copyWith(depots: depots, updatedAt: nowUnix);
}

/// A visit removed this event's channel from the depot at [index]: the entry
/// is Retired, its ID is no longer one a visit must clear, and [visit] is its
/// last visit. Allowed on a replaced plan.
EventPlan markRemoved(
  EventPlan plan,
  int index,
  Map<String, Object?> visit,
  int nowUnix,
) {
  final d = plan.depots[index];
  final depots = [...plan.depots];
  depots[index] = d.copyWith(
    state: DepotState.retired,
    lastVisit: visit,
    visitDue: false,
  );
  return plan.copyWith(
    depots: depots,
    retired: [
      for (final r in plan.retired)
        if (d.id == null || _depotKey(r) != _depotKey(d.id!)) r,
    ],
    updatedAt: nowUnix,
  );
}

/// The event is over: the validity window has ended, or the plan was replaced.
bool eventOver(EventPlan plan, int? nowUnix) =>
    plan.replaced || (nowUnix != null && nowUnix > plan.parsed.validUntil);

/// Takes an invite a provisioning visit reissued (a removal or an ESP-NOW
/// change) when it is a later version of the plan's.
EventPlan recordInvite(EventPlan plan, Invite invite, int nowUnix) {
  _editable(plan);
  if (!inviteReplaces(newer: invite, older: plan.parsed)) return plan;
  return applyReissued(plan, invite, nowUnix);
}

void _editable(EventPlan plan) {
  if (plan.replaced) throw StateError('A replaced plan is read-only.');
}

void _checkDepotFields(String label, List<Uint8List> areaPaths) {
  if (!labelFits(label)) throw ArgumentError('label');
  if (!pathsFit(areaPaths)) throw ArgumentError('areaPaths');
}

String _pathsText(List<Uint8List> p) => p.map(hex).join(',');
