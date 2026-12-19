// Meshkeep: the entry in the channels list, and the session the app shares.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../connector/meshcore_connector.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import '../radio/radio_probe.dart';
import '../radio/radio_session.dart';
import '../vault/sealed_session_store.dart';
import '../vault/vault_entry.dart';
import '../core_status.dart';
import 'channel_screen.dart';
import 'host.dart';
import 'join_screen.dart';
import 'scan_screen.dart';
import 'session.dart';
import 'session_store.dart';

MeshkeepSession? _shared;

/// The app's one session, made on first use over [connector].
MeshkeepSession meshkeepSession(MeshCoreConnector connector) {
  var s = _shared;
  if (s == null) {
    final clock = SystemEngineClock();
    final radioLink = ConnectorRadioConnection(connector);
    s = MeshkeepSession(
      host: ConnectorMeshkeepHost(connector),
      clock: clock,
      store: kIsWeb
          ? SealedSessionStore(meshkeepVault(), meshkeepVault().storage)
          : FileSessionStore(),
      makeRunner: engineRunnerFactory(clock, MkRng.os),
      makeRadioRunner: radioRunnerFactory(clock),
      radio: RadioSession(link: radioLink, clock: clock),
    );
    if (kIsWeb) s.bindVault(meshkeepVault());
    _shared = s;
    s.init();
  }
  return s;
}

/// Tests put their own session in place of the app's.
@visibleForTesting
void debugSetMeshkeepSession(MeshkeepSession? s) => _shared = s;

Future<void> shareExport(ExportFile f) {
  final file = XFile.fromData(
    Uint8List.fromList(utf8.encode(f.content)),
    name: f.name,
    mimeType: 'text/csv',
  );
  return SharePlus.instance.share(
    ShareParams(files: [file], fileNameOverrides: [f.name]),
  );
}

/// Whether a code read by the app's QR scanner is a Meshkeep invite this
/// build can join. The scanner then hands it to [openMeshkeepJoin].
bool meshkeepHandlesScan(String data) =>
    meshkeepCoreReady && isMeshkeepInvite(data);

/// Opens the join flow, optionally with an invite already read. [replace]
/// swaps the current route (the QR scanner) for it.
Future<void> openMeshkeepJoin(
  BuildContext context, {
  String? invite,
  bool replace = false,
}) {
  if (!meshkeepCoreReady) return Future<void>.value();
  final session = meshkeepSession(context.read<MeshCoreConnector>());
  final route = MaterialPageRoute<void>(
    builder: (_) => MeshkeepJoinScreen(
      session: session,
      scanner: scanInvite,
      initialInvite: invite,
    ),
  );
  final nav = Navigator.of(context);
  return replace ? nav.pushReplacement(route) : nav.push<void>(route);
}

/// The channel under its event name at the top of the channels list, once
/// joined. Joining starts from the Add Channel sheet.
class MeshkeepEntry extends StatelessWidget {
  const MeshkeepEntry({super.key});

  @override
  Widget build(BuildContext context) {
    if (!meshkeepCoreReady) return const SizedBox.shrink();
    final s = meshkeepSession(context.read<MeshCoreConnector>());
    return MeshkeepEntryView(session: s, share: shareExport);
  }
}

class MeshkeepEntryView extends StatelessWidget {
  const MeshkeepEntryView({
    super.key,
    required this.session,
    required this.share,
  });

  final MeshkeepSession session;
  final ExportShare share;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        if (!session.joined) return const SizedBox.shrink();
        // One compact line at any text scale: it shares the channels
        // screen's column with the list.
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1,
          child: InkWell(
            onTap: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    MeshkeepChannelScreen(session: session, share: share),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  const Icon(Icons.hub_outlined, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      session.eventName!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 20),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
