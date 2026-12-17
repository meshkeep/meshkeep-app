// Meshkeep: the one entry into the Organiser section. The channels screen
// opens it from the Add Channel sheet.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../connector/meshcore_connector.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import '../provision/controller.dart';
import '../ui/entry.dart' show meshkeepSession;
import 'health/runner_health_source.dart';
import '../provision/links.dart';
import '../provision/provision_screen.dart';
import 'event_store.dart';
import 'organiser_controller.dart';
import 'organiser_screen.dart';
import 'plan.dart';

export 'organiser_text.dart' show OrgText;

OrganiserController? _shared;

/// The section's one controller, over the app's plan files. The web build
/// keeps plans in memory until its sealed store exists.
OrganiserController meshkeepOrganiser() => _shared ??= OrganiserController(
  store: kIsWeb ? MemEventStore() : FileEventStore(),
  clock: SystemEngineClock(),
  rng: MkRng.os(),
);

/// Tests put their own controller in place of the app's.
@visibleForTesting
void debugSetMeshkeepOrganiser(OrganiserController? c) => _shared = c;

/// Opens provisioning for one depot of a plan: its invite and area paths go
/// in, and each channel added is reported back to the plan.
Future<void> openProvisionForPlan(
  BuildContext context,
  EventPlan plan,
  int index,
  ProvisionReport report, {
  EngineClock? clock,
}) {
  final clk = clock ?? SystemEngineClock();
  final controller = ProvisionController(
    links: AppProvisionLinks(context.read<MeshCoreConnector>()),
    clock: clk,
  );
  var reported = 0;
  var reportedVersion = plan.parsed.version;
  controller.addListener(() {
    final invite = controller.invite;
    if (invite == null) return;
    final added = controller.addCount != reported;
    if (!added && invite.version == reportedVersion) return;
    reported = controller.addCount;
    reportedVersion = invite.version;
    final i = controller.info;
    unawaited(report(added ? controller.lastAdded : null, invite, {
      'at': clk.unixS,
      if (i != null)
        'info': {
          'channels': i.channels,
          'maxChannels': i.maxChannels,
          'storeState': i.storeState,
          'storeBytes': i.storeBytes,
          'storeUsed': i.storeUsed,
          'runningS': i.runningS,
          'faults': i.faults,
        },
    }));
  });
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MeshkeepProvisionScreen(
        controller: controller,
        initialInvite: plan.parsed,
        initialPaths: plan.depots[index].areaPaths,
        onShare: (t) => SharePlus.instance.share(ShareParams(text: t)),
      ),
    ),
  );
}

/// Opens the Organiser section.
Future<void> openMeshkeepOrganiser(BuildContext context) {
  final controller = meshkeepOrganiser();
  final session = meshkeepSession(context.read<MeshCoreConnector>());
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => OrganiserScreen(
        controller: controller,
        env: OrganiserEnv(
          // The session's clock: the core's observations are on it.
          clock: session.clock,
          rng: MkRng.os(),
          openProvision: openProvisionForPlan,
          healthSource: (plan) {
            final r = session.runnerFor(plan.parsed.secret);
            return r == null
                ? null
                : RunnerHealthSource(r.runner, r.sinceMonoMs);
          },
        ),
      ),
    ),
  );
}
