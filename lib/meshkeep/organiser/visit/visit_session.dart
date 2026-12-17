// Meshkeep: a depot visit opened from the plan. Gives the provisioning
// controller the plan's depot to focus on and reports each thing the visit did
// back to the plan: a channel added, a channel removed, an invite reissued or
// a read-only refresh, each with what the depot returned.

import 'dart:async';
import '../../bridge/api/provision.dart';
import '../../engine/clock.dart';
import '../../provision/controller.dart';
import '../../provision/frames.dart' show hex;
import '../../provision/messages.dart' show ProvText;
import '../../provision/plan_visit.dart';
import '../organiser_screen.dart' show ProvisionReport;
import '../plan.dart';
import '../plan_ops.dart' show eventOver;
import 'visit.dart';

/// What a visit to the plan's depot at [index] needs to know about it.
PlanVisit planVisitOf(EventPlan plan, int index, int? nowUnix) {
  final d = plan.depots[index];
  return PlanVisit(
    depotId: d.id,
    canRemoveAfter:
        d.id != null &&
        d.state != DepotState.planned &&
        eventOver(plan, nowUnix),
    expectedDigest: planPathsDigest(plan.parsed.secret, d.areaPaths),
  );
}

/// Starts [controller] on the depot at [index] of [plan] and reports to
/// [report] after each op that changed the plan or read the depot.
void attachVisit(
  ProvisionController controller,
  EventPlan plan,
  int index,
  EngineClock clock,
  ProvisionReport report,
) {
  final depot = plan.depots[index];
  final expected = planPathsDigest(plan.parsed.secret, depot.areaPaths);
  controller.readAnnouncements = true;
  controller.focusDepot = depot.id;
  var added = 0;
  var removed = 0;
  var refreshed = 0;
  var version = plan.parsed.version;
  controller.addListener(() {
    final invite = controller.invite;
    if (invite == null) return;
    final newAdd = controller.addCount != added;
    final lastRemoved = controller.lastRemoved;
    final newRemove = controller.removeCount != removed;
    final ours =
        newRemove &&
        lastRemoved != null &&
        depot.id != null &&
        hex(lastRemoved) == depot.idHex;
    final newRefresh = controller.refreshCount != refreshed;
    final newInvite = invite.version != version;
    if (!newAdd && !newRemove && !newRefresh && !newInvite) return;
    added = controller.addCount;
    removed = controller.removeCount;
    refreshed = controller.refreshCount;
    version = invite.version;
    final id = newAdd ? controller.lastAdded : depot.id;
    final held = controller.held;
    ProvChannelRead? channel;
    if (id != null && !ours) {
      for (final h in held) {
        if (hex(h.depotId) == hex(id)) channel = h.data;
      }
    }
    final visit = buildVisit(
      atUnixS: clock.unixS,
      firmware: controller.firmware,
      info: controller.info,
      depotId: id,
      channel: channel,
      announcements: ours ? const [] : controller.announcements,
      expectedDigest: expected,
      removed: ours,
    );
    // A report that fails to save loses what the visit did: say so on the
    // provisioning screen.
    unawaited(
      Future.sync(
        () => report(newAdd ? controller.lastAdded : null, invite, visit),
      ).catchError((Object _) => controller.showError(ProvText.planNotSaved)),
    );
  });
}
