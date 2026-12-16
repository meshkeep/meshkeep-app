// Meshkeep: renders the channel screen in light and dark to PNG files, which
// CI uploads as the `brand-screens` artifact. Locally they land in
// build/screenshots, or in $SCREENSHOT_DIR.

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/api/member.dart';
import 'package:meshcore_open/meshkeep/bridge/api/types.dart';
import 'package:meshcore_open/meshkeep/bridge/api/view.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';
import 'package:meshcore_open/meshkeep/ui/channel_screen.dart';
import 'package:meshcore_open/meshkeep/ui/hidden_channels.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';

import 'bridge_cases.dart' as cases;
import 'engine_test.dart' as e;
import 'ui_test.dart' show Rig;

Future<void> _loadFont(String family, List<String> paths) async {
  final loader = FontLoader(family);
  var any = false;
  for (final p in paths) {
    final f = File(p);
    if (f.existsSync()) {
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      any = true;
    }
  }
  if (any) await loader.load();
}

/// The Material Icons font from the Flutter SDK, so icons are not boxes.
String? _materialIcons() {
  const tail = 'artifacts/material_fonts/MaterialIcons-Regular.otf';
  final roots = <String>[];
  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null) roots.add('$env/bin/cache');
  var d = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 8; i++) {
    roots.add('${d.path}/cache');
    roots.add(d.path);
    d = d.parent;
  }
  for (final r in roots) {
    if (File('$r/$tail').existsSync()) return '$r/$tail';
  }
  return null;
}

void main() {
  setUpAll(() async {
    await MeshkeepCore.init();
    await _loadFont('IBM Plex Sans', [
      'assets/fonts/IBMPlexSans-Regular.ttf',
      'assets/fonts/IBMPlexSans-Italic.ttf',
      'assets/fonts/IBMPlexSans-Medium.ttf',
      'assets/fonts/IBMPlexSans-SemiBold.ttf',
    ]);
    final icons = _materialIcons();
    if (icons != null) await _loadFont('MaterialIcons', [icons]);
  });
  setUp(MeshkeepHidden.clear);

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets('channel screen, ${mode.name}', (tester) async {
      tester.view.physicalSize = const Size(824, 1830);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      final r = Rig();
      await r.up();
      await r.session.join(cases.inviteText);
      ViewItem own(int n, String text, OutboxStateKind k, {int stored = 0}) =>
          ViewItem(
            kind: ViewItemKind.message,
            id: r.runner.id(n),
            text: text,
            state: OutboxState(kind: k, storedDepots: stored, expired: false),
          );
      final other = MessageId(
        senderPrefix: Uint8List.fromList([0x11, 0x22, 0x33, 0x44]),
        senderEpoch: 1,
        sequence: 0,
        digest: Uint8List(8),
      );
      r.runner.items.addAll([
        ViewItem(
          kind: ViewItemKind.message,
          id: other,
          label: 'Checkpoint 4',
          text: 'Runner 212 through, all well',
        ),
        own(0, 'Water needed at the bridge', OutboxStateKind.stored, stored: 2),
        own(1, 'Medic to checkpoint 6', OutboxStateKind.sent),
        own(2, 'Road closed at the ford', OutboxStateKind.waiting),
        own(3, 'Two more marshals to the finish', OutboxStateKind.held),
        own(4, 'Cones are down at 7', OutboxStateKind.queued),
        ViewItem(
          kind: ViewItemKind.message,
          id: r.runner.id(5),
          text: 'Spare radio at the start',
          state: const OutboxState(
            kind: OutboxStateKind.held,
            storedDepots: 0,
            expired: true,
          ),
        ),
      ]);
      r.runner.emit(
        const MemberEvent(kind: MemberEventKind.checkedAt, unix: e.wall0),
      );

      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: MeshTheme.light(),
            darkTheme: MeshTheme.dark(),
            themeMode: mode,
            home: MeshkeepChannelScreen(
              session: r.session,
              share: (_) async {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Stored (2)'), findsOneWidget);
      expect(find.text('No depot in reach'), findsOneWidget);

      final dir = Directory(
        Platform.environment['SCREENSHOT_DIR'] ?? 'build/screenshots',
      )..createSync(recursive: true);
      final file = File('${dir.path}/channel-${mode.name}.png');
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        await file.writeAsBytes(png!.buffer.asUint8List());
      });
      expect(file.lengthSync(), greaterThan(10000));
    });
  }
}
