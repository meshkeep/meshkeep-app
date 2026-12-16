// Meshkeep: the visual identity (docs/brand/app-identity.md in meshkeep-spec).

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/theme/theme_icons.dart';
import 'package:meshcore_open/theme/mesh_theme.dart';

void main() {
  test('light scheme is plum on a plum-tinted surface', () {
    final t = MeshTheme.light();
    expect(t.colorScheme.primary, const Color(0xFF36283D));
    expect(t.colorScheme.primaryContainer, const Color(0xFFFFB39B));
    expect(t.colorScheme.surface, const Color(0xFFFBF8FB));
    expect(t.colorScheme.tertiary, const Color(0xFF2E6A65));
  });

  test('dark scheme is peach on plum-black', () {
    final t = MeshTheme.dark();
    expect(t.colorScheme.primary, const Color(0xFFFFB39B));
    expect(t.colorScheme.onPrimary, const Color(0xFF36283D));
    expect(t.colorScheme.surface, const Color(0xFF1A1320));
    expect(t.colorScheme.tertiary, const Color(0xFF8FD3CA));
  });

  test('own bubbles differ by mode', () {
    final light = MeshTheme.light().extension<MeshBubbleTheme>()!;
    final dark = MeshTheme.dark().extension<MeshBubbleTheme>()!;
    expect(light.me, const Color(0xFFFFB39B));
    expect(light.meInk, const Color(0xFF36283D));
    expect(dark.me, const Color(0xFF55384A));
    expect(dark.meBorder, const Color(0xFF8E6470));
    expect(dark.meInk, const Color(0xFFFFDBCF));
  });

  test('all three theme extensions are registered in both modes', () {
    for (final t in [MeshTheme.light(), MeshTheme.dark()]) {
      expect(t.extension<MeshBubbleTheme>(), isNotNull);
      expect(t.extension<MeshIconTheme>(), isNotNull);
      expect(t.extension<MeshMapTheme>(), isNotNull);
    }
  });

  test('text is IBM Plex Sans at the larger sizes, with ripple ink', () {
    final t = MeshTheme.light();
    expect(MeshFonts.sans, 'IBM Plex Sans');
    expect(t.textTheme.bodyLarge?.fontSize, 18);
    expect(t.textTheme.bodyMedium?.fontSize, 16);
    expect(t.textTheme.labelMedium?.fontSize, 14);
    expect(t.splashFactory, InkRipple.splashFactory);
    expect(t.visualDensity, VisualDensity.standard);
  });

  test('IBM Plex Sans is bundled with its licence', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('family: IBM Plex Sans'));
    for (final f in ['Regular', 'Italic', 'Medium', 'SemiBold']) {
      expect(File('assets/fonts/IBMPlexSans-$f.ttf').existsSync(), isTrue);
      expect(pubspec, contains('assets/fonts/IBMPlexSans-$f.ttf'));
    }
    expect(
      File('assets/fonts/IBMPlexSans-OFL.txt').readAsStringSync(),
      contains('SIL OPEN FONT LICENSE Version 1.1'),
    );
  });
}
