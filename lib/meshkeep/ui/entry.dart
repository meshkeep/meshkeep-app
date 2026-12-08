// Meshkeep: the entry in the channels list, and the session the app shares.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../connector/meshcore_connector.dart';
import '../bridge/api/rng.dart';
import '../engine/clock.dart';
import 'channel_screen.dart';
import 'host.dart';
import 'join_screen.dart';
import 'scan_screen.dart';
import 'session.dart';
import 'session_store.dart';
import 'strings.dart';

MeshkeepSession? _shared;

/// The app's one session, made on first use over [connector].
MeshkeepSession meshkeepSession(MeshCoreConnector connector) {
  var s = _shared;
  if (s == null) {
    final clock = SystemEngineClock();
    s = MeshkeepSession(
      host: ConnectorMeshkeepHost(connector),
      clock: clock,
      store: FileSessionStore(),
      makeRunner: engineRunnerFactory(clock, MkRng.os),
    );
    _shared = s;
    s.init();
  }
  return s;
}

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

/// The Meshkeep entry at the top of the channels list: the channel under its
/// event name, or a way to join one.
class MeshkeepEntry extends StatelessWidget {
  const MeshkeepEntry({super.key});

  @override
  Widget build(BuildContext context) {
    final s = meshkeepSession(context.read<MeshCoreConnector>());
    return MeshkeepEntryView(session: s, share: shareExport, scanner: scanInvite);
  }
}

class MeshkeepEntryView extends StatelessWidget {
  const MeshkeepEntryView({
    super.key,
    required this.session,
    required this.share,
    this.scanner,
  });

  final MeshkeepSession session;
  final ExportShare share;
  final InviteScanner? scanner;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final joined = session.joined;
        return ListTile(
          leading: const Icon(Icons.hub_outlined),
          title: Text(joined ? session.eventName! : MkText.entryJoin),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => joined
                  ? MeshkeepChannelScreen(session: session, share: share)
                  : MeshkeepJoinScreen(session: session, scanner: scanner),
            ),
          ),
        );
      },
    );
  }
}
