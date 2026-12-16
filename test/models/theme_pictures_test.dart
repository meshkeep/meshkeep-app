
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koni_jxl_flutter/koni_jxl_flutter.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/models/chat_background.dart';
import 'package:meshcore_open/models/custom_theme.dart';
import 'package:meshcore_open/theme/theme_icons.dart';

void main() {
  test('map marker slots cover every node type', () {
    expect(mapMarkerSlotForNodeType(advTypeChat), ThemeIconSlot.mapChat);
    expect(
      mapMarkerSlotForNodeType(advTypeRepeater),
      ThemeIconSlot.mapRepeater,
    );
    expect(mapMarkerSlotForNodeType(advTypeRoom), ThemeIconSlot.mapRoom);
    expect(mapMarkerSlotForNodeType(advTypeSensor), ThemeIconSlot.mapSensor);
    expect(mapMarkerSlotForNodeType(99), isNull);
    expect(ThemeIconSlot.values.where((s) => s.isMapMarker).map((s) => s.key), [
      'map_chat',
      'map_repeater',
      'map_room',
      'map_sensor',
      'map_self',
    ]);
  });

  test('list avatars and map markers share a node type icon', () {
    const marker = ThemeIconOverride.icon('castle');
    const theme = MeshIconTheme({'map_repeater': marker});
    expect(theme[ThemeIconSlot.repeater], marker);
    expect(theme[ThemeIconSlot.mapRepeater], marker);
    expect(theme[ThemeIconSlot.room], isNull);

    // A slot's own setting wins over its partner's.
    const own = ThemeIconOverride.icon('home');
    const both = MeshIconTheme({'map_room': marker, 'room': own});
    expect(both[ThemeIconSlot.room], own);
    expect(both[ThemeIconSlot.mapRoom], marker);

    for (final slot in ThemeIconSlot.values) {
      expect(slot.partner?.partner ?? slot, slot, reason: slot.key);
    }
  });

  test('pictures and named icons resolve to the right provider', () {
    expect(themePictureOf(null), isNull);
    expect(themePictureOf(const ThemeIconOverride.icon('park')), isNull);
    expect(
      themePictureOf(
        const ThemeIconOverride.asset('assets/themes/x/map_chat.jxl'),
      ),
      isA<JxlImageProvider>(),
    );
  });

  test('asset references survive JSON and share codes', () {
    const theme = CustomTheme(
      id: 'custom_x',
      name: 'X',
      background: Color(0xFF101820),
      accent: Color(0xFF2090F0),
      icons: {'map': ThemeIconOverride.asset('assets/themes/x/map.jxl')},
      chatBackground: ChatBackground.asset('assets/themes/x/background.jxl'),
    );
    expect(CustomTheme.fromJson(theme.toJson()), theme);
    final copy = CustomTheme.fromShareCode(theme.toShareCode(), newId: 'x')!;
    expect(copy.chatBackground, theme.chatBackground);
    expect(copy.icons, theme.icons);
  });

  test('shared codes cannot point outside the theme assets', () {
    for (final bad in [
      'assets/images/logo.png',
      'assets/themes/../fonts/Inter.ttf',
      'assets/themes/x/background.png',
      '/etc/passwd',
    ]) {
      expect(isThemeAssetPath(bad), isFalse, reason: bad);
      expect(ThemeIconOverride.fromJson({'asset': bad}), isNull);
      expect(ChatBackground.fromJson({'asset': bad}), isNull);
    }
  });
}
