// Meshkeep: the one entry into depot provisioning. The channels screen opens
// it from the Add Channel sheet.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../connector/meshcore_connector.dart';
import '../engine/clock.dart';
import 'controller.dart';
import 'links.dart';
import 'provision_screen.dart';

export 'messages.dart' show ProvText;

/// Opens the provisioning screen over the app's own connection.
Future<void> openMeshkeepProvision(BuildContext context) {
  final controller = ProvisionController(
    links: AppProvisionLinks(context.read<MeshCoreConnector>()),
    clock: SystemEngineClock(),
  );
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => MeshkeepProvisionScreen(
        controller: controller,
        onShare: (t) => SharePlus.instance.share(ShareParams(text: t)),
      ),
    ),
  );
}
