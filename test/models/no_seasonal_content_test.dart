import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/models/custom_theme.dart';
import 'package:meshcore_open/services/app_settings_service.dart';
import 'package:meshcore_open/storage/prefs_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _seasonal = ['halloween', 'thanksgiving', 'christmas', 'new_year'];

/// The upstream seasonal files. They stay in the tree, unused: nothing else
/// may import or call them.
const _dormant = [
  'lib/helpers/holiday_triggers.dart',
  'lib/widgets/holiday_animations.dart',
  'lib/models/holiday_schedule.dart',
];

void main() {
  test('no seasonal preset is offered', () {
    for (final preset in CustomTheme.presets) {
      for (final word in _seasonal) {
        expect(preset.id, isNot(contains(word)));
        expect(preset.name.toLowerCase(), isNot(contains(word)));
      }
      expect(preset.icons, isEmpty, reason: preset.name);
    }
    for (final word in _seasonal) {
      expect(
        CustomTheme.presetById('${CustomTheme.presetIdPrefix}$word'),
        isNull,
      );
    }
  });

  test('a stored seasonal theme falls back to the default theme', () async {
    for (final word in _seasonal) {
      SharedPreferences.setMockInitialValues({
        'app_settings': jsonEncode({
          'active_theme_id': '${CustomTheme.presetIdPrefix}$word',
          'holiday_auto_switch': true,
        }),
      });
      PrefsManager.reset();
      await PrefsManager.initialize();
      final service = AppSettingsService(clock: () => DateTime(2026, 12, 25));
      await service.loadSettings();
      expect(service.activeCustomTheme, isNull, reason: word);
    }
  });

  test('no seasonal asset is bundled', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    for (final word in _seasonal) {
      expect(pubspec, isNot(contains('assets/themes/$word')));
    }
  });

  test('nothing but the dormant files refers to seasonal code', () {
    final pattern = RegExp(
      r'holiday_triggers|holiday_animations|holiday_schedule|HolidayTrigger|'
      r'HolidayAnimation|activeHolidayFor|holidayPresets|startDateWatch|'
      r'holidayAutoSwitch|holidayAnimationsEnabled',
    );
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final path = entity.path.replaceAll(r'\', '/');
      if (_dormant.contains(path) || path.startsWith('lib/l10n/')) continue;
      // The settings model keeps the stored fields so old data still loads.
      if (path == 'lib/models/app_settings.dart') continue;
      // Upstream's date logic stays there, inert: no presets, never started.
      if (path == 'lib/services/app_settings_service.dart') continue;
      if (pattern.hasMatch(entity.readAsStringSync())) offenders.add(path);
    }
    expect(offenders, isEmpty);
  });
}
