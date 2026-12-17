// Meshkeep: the web console's start page. A build made with
// --dart-define=MESHKEEP_CONSOLE=true opens on the Organiser section, with the
// app and core version in a footer (meshkeep-spec docs/web-console.md, Hosting).

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../ui/core_version.dart';
import 'organiser_entry.dart';

/// True in the console build.
const bool meshkeepConsole = bool.fromEnvironment('MESHKEEP_CONSOLE');

/// The Organiser section with a version footer. The console's home route.
class ConsoleHome extends StatefulWidget {
  const ConsoleHome({super.key});

  @override
  State<ConsoleHome> createState() => _ConsoleHomeState();
}

class _ConsoleHomeState extends State<ConsoleHome> {
  late final Future<String> _app = PackageInfo.fromPlatform().then(
    (i) => 'Meshkeep ${i.version}',
  );

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    return Column(
      children: [
        Expanded(child: meshkeepOrganiserScreen(context)),
        Material(
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
              child: FutureBuilder<String>(
                future: _app,
                builder: (_, s) => Text(
                  '${s.data ?? 'Meshkeep'} | $meshkeepCoreVersion',
                  key: const Key('console-footer'),
                  style: style,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
