import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/models/app_settings.dart';
import 'package:meshcore_open/services/map_tile_cache_service.dart';

void main() {
  test('default map source is OpenStreetMap and needs no key', () {
    final settings = AppSettings();
    expect(MapRasterSourceCatalog.fromSettings(settings).isStadia, isFalse);
    expect(MapRasterSourcePreset.fromSettings(settings).needsKey, isFalse);
  });

  test('a stored Stadia source falls back to OpenStreetMap with no key', () {
    final settings = AppSettings(mapRasterSourceId: 'outdoors');
    expect(
      MapRasterSourcePreset.fromSettings(settings),
      MapRasterSourcePreset.osmAuto,
    );
    expect(MapRasterSourceCatalog.fromSettings(settings).isStadia, isFalse);
  });

  test('a stored Stadia source is kept when a key is set', () {
    final settings = AppSettings(
      mapRasterSourceId: 'outdoors',
      mapTileApiKey: 'k',
    );
    expect(
      MapRasterSourcePreset.fromSettings(settings),
      MapRasterSourcePreset.outdoors,
    );
    expect(MapRasterSourceCatalog.fromSettings(settings).isStadia, isTrue);
  });
}
