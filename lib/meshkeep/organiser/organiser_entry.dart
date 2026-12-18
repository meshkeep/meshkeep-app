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
import '../vault/sealed_event_store.dart';
import '../vault/vault_entry.dart';
import 'event_store.dart';
import 'organiser_controller.dart';
import 'organiser_screen.dart';
import 'plan.dart';
import 'visit/area_path_editor.dart';
import 'visit/visit_session.dart';

export 'organiser_text.dart' show OrgText;

OrganiserController? _shared;

/// The section's one controller, over the app's plan files. The web build
/// keeps them in IndexedDB, sealed under the console passphrase.
OrganiserController meshkeepOrganiser() {
  final existing = _shared;
  if (existing != null) return existing;
  final c = OrganiserController(
    store: kIsWeb
        ? SealedEventStore(meshkeepVault(), meshkeepVault().storage)
        : FileEventStore(),
    clock: SystemEngineClock(),
    rng: MkRng.os(),
  );
  if (kIsWeb) {
    // Plans do not stay in memory while locked or after the store is cleared.
    meshkeepVault().beforeLock.add(() async => c.reset());
    meshkeepVault().afterForgot.add(c.reset);
  }
  return _shared = c;
}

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
  attachVisit(controller, plan, index, clk, report);
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MeshkeepProvisionScreen(
        controller: controller,
        initialInvite: plan.parsed,
        initialPaths: plan.depots[index].areaPaths,
        visit: planVisitOf(plan, index, clk.unixS),
        onShare: (t) => SharePlus.instance.share(ShareParams(text: t)),
      ),
    ),
  );
}

/// The Organiser section's screen, wired to the app's controller and session.
Widget meshkeepOrganiserScreen(BuildContext context) {
  final controller = meshkeepOrganiser();
  final connector = context.read<MeshCoreConnector>();
  final session = meshkeepSession(connector);
  return OrganiserScreen(
    controller: controller,
    env: OrganiserEnv(
      // The session's clock: the core's observations are on it.
      clock: session.clock,
      rng: MkRng.os(),
      openProvision: openProvisionForPlan,
      repeaters: () => repeaterChoices(connector.allContactsUnfiltered),
      onLock: kIsWeb ? () => unawaited(meshkeepVault().lock()) : null,
      session: session,
      healthSource: (plan) {
        final r = session.runnerFor(plan.parsed.secret);
        return r == null
            ? null
            : RunnerHealthSource(r.runner, r.sinceMonoMs);
      },
    ),
  );
}

/// Opens the Organiser section.
Future<void> openMeshkeepOrganiser(BuildContext context) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(builder: meshkeepOrganiserScreen),
  );
}
