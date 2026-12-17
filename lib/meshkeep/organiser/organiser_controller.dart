// Meshkeep: the Organiser section's state. Holds the plans in memory over an
// [EventStore], applies the actions of plan_ops.dart and writes each result.

import 'package:flutter/foundation.dart';

import '../bridge/api/invite.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import 'event_store.dart';
import 'plan.dart';
import 'plan_file.dart' show PlanFileException, PlanFileText;
import 'plan_ops.dart';

class OrganiserController extends ChangeNotifier {
  OrganiserController({
    required this.store,
    required this.clock,
    required this.rng,
  });

  final EventStore store;
  final EngineClock clock;
  final MkRng rng;

  List<EventPlan> _plans = const [];
  bool loaded = false;

  /// Newest first; replaced plans sink below live ones.
  List<EventPlan> get plans => _plans;

  EventPlan? byId(String? id) {
    for (final p in _plans) {
      if (p.planId == id) return p;
    }
    return null;
  }

  int get _now => clock.unixS ?? 0;

  /// Drops the plans held in memory (the web console locks or is cleared).
  void reset() {
    _plans = const [];
    loaded = false;
    notifyListeners();
  }

  Future<void> load() async {
    final all = await store.list();
    all.sort((a, b) {
      if (a.replaced != b.replaced) return a.replaced ? 1 : -1;
      final c = b.createdAt.compareTo(a.createdAt);
      return c != 0 ? c : a.planId.compareTo(b.planId);
    });
    _plans = all;
    loaded = true;
    notifyListeners();
  }

  Future<void> _put(EventPlan p) async {
    await store.put(p);
    await load();
  }

  /// A plan for a new invite from the create form. Returns its ID. The plan
  /// pins no depots: a depot is Provisioned only after a provisioning visit
  /// confirms it, so any ID in [invite] is dropped.
  Future<String> create(Invite invite) => _add(
    Invite(
      version: invite.version,
      secret: invite.secret,
      validFrom: invite.validFrom,
      validUntil: invite.validUntil,
      depots: const [],
      region: invite.region,
      eventName: invite.eventName,
      espnowChannel: invite.espnowChannel,
    ),
  );

  Future<String> _add(Invite invite) async {
    final p = planFromInvite(invite, newPlanId(rng), _now);
    await _put(p);
    return p.planId;
  }

  /// A plan for an invite pasted in, for an event made elsewhere. Its pinned
  /// depots were provisioned there (by mkhost or another console), so they
  /// are Provisioned. An event that already has a live plan opens it, taking
  /// the invite in when its version is higher.
  Future<String> adopt(Invite invite) async {
    for (final p in _plans) {
      if (p.replaced || !listEquals(p.parsed.secret, invite.secret)) continue;
      if (inviteReplaces(newer: invite, older: p.parsed)) {
        await _put(applyReissued(p, invite, _now));
      }
      return p.planId;
    }
    return _add(invite);
  }

  /// Takes in the plan of an opened plan file. A plan with the same channel
  /// secret is replaced only after [confirmReplace] says yes, and not at all
  /// when the file's invite version is lower (throws [PlanFileException]).
  /// A secret held only by a Replaced plan is added after [confirmAddReplaced]. Otherwise the plan is added. Returns the ID of the plan to show, or null
  /// when the replacement was declined.
  Future<String?> importPlan(
    EventPlan file,
    Future<bool> Function(EventPlan existing) confirmReplace,
    Future<bool> Function() confirmAddReplaced,
  ) async {
    final invite = file.parsed;
    for (final p in _plans) {
      if (p.replaced || !listEquals(p.parsed.secret, invite.secret)) continue;
      if (invite.version < p.parsed.version) {
        throw const PlanFileException(PlanFileText.older);
      }
      if (!await confirmReplace(p)) return null;
      await _put(_fromFile(file, p.planId, p.createdAt));
      return p.planId;
    }
    if (_plans.any((p) => listEquals(p.parsed.secret, invite.secret)) &&
        !await confirmAddReplaced()) {
      return null;
    }
    final id = newPlanId(rng);
    await _put(_fromFile(file, id, _now));
    return id;
  }

  EventPlan _fromFile(EventPlan file, String planId, int createdAt) =>
      EventPlan(
        planId: planId,
        invite: file.invite,
        depots: file.depots,
        retired: file.retired,
        createdAt: createdAt,
        updatedAt: _now,
        extra: file.extra,
      );

  /// The reissue form issued [invite]. A new secret makes a new plan and
  /// marks [plan] Replaced; otherwise [plan] takes the new version. Returns
  /// the ID of the plan to show.
  Future<String> issued(EventPlan plan, Invite invite) async {
    final same = listEquals(invite.secret, plan.parsed.secret);
    if (same) {
      await _put(applyReissued(plan, invite, _now));
      return plan.planId;
    }
    final r = applyNewSecret(plan, invite, newPlanId(rng), _now);
    await store.put(r.created);
    await _put(r.replaced);
    return r.created.planId;
  }

  Future<void> retire(EventPlan plan, int index) =>
      _put(retireDepot(plan, index, _now));

  Future<void> addDepot(
    EventPlan plan,
    String label,
    List<Uint8List> paths,
    String notes,
  ) => _put(addPlannedDepot(plan, label, paths, _now, notes: notes));

  Future<void> edit(
    EventPlan plan,
    int index, {
    required String label,
    required List<Uint8List> paths,
    required String notes,
  }) => _put(
    editDepot(plan, index, _now, label: label, areaPaths: paths, notes: notes),
  );

  Future<void> removePlanned(EventPlan plan, int index) =>
      _put(removePlannedDepot(plan, index, _now));

  // Made on first use, so it belongs to the caller's zone (tests run on fake
  // async).
  Future<void>? _queue;

  /// A provisioning visit changed the plan: it added the event's channel to
  /// the depot at [index] ([depotId] set), or removed it, changed the invite
  /// or only read the depot (null). Reads the plan afresh, and runs one report
  /// at a time; a report for an invite with another channel secret is
  /// dropped. A visit that names a depot ([visit] `depotId`) is stored on the
  /// entry at [index] when that is the depot's ID.
  Future<void> provisioned(
    String planId,
    int index,
    Uint8List? depotId,
    Invite invite,
    Map<String, Object?> visit,
  ) {
    final run = (_queue ??= Future<void>.value()).then((_) async {
      final plan = await store.get(planId);
      // A visit for another event's invite says nothing about this plan.
      if (plan == null || !listEquals(invite.secret, plan.parsed.secret)) {
        return;
      }
      var next = plan;
      if (!plan.replaced) {
        if (depotId == null) {
          next = recordInvite(next, invite, _now);
        } else if (index < next.depots.length) {
          next = recordProvisioned(next, index, depotId, invite, visit, _now);
        }
      }
      if (depotId == null && index < next.depots.length) {
        final d = next.depots[index];
        if (d.id != null && visit['depotId'] == d.idHex) {
          next = visit['removed'] == true
              ? markRemoved(next, index, visit, _now)
              : recordVisit(next, index, visit, _now);
        }
      }
      if (!identical(next, plan)) await _put(next);
    });
    _queue = run.catchError((_) {});
    return run;
  }

  Future<void> deleteReplaced(EventPlan plan) async {
    if (!plan.replaced) return;
    await store.delete(plan.planId);
    await load();
  }
}
