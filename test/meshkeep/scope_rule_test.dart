// Meshkeep: the flood scope rule of the field test (ADR 0029): the app's
// region, else the companion's default flood scope, else none.

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/connector/meshcore_protocol.dart';
import 'package:meshcore_open/meshkeep/ui/host.dart';
import 'package:meshcore_open/storage/region_store.dart';

void main() {
  final radio = floodScopeKeyForRegion('eu');

  test('none: unscoped', () {
    expect(
      meshkeepScopeKey(
        appRegion: '',
        explicitUnscoped: true,
        radioDefaultKey: null,
      ),
      isNull,
    );
  });

  test('the companion default scope is used', () {
    expect(
      meshkeepScopeKey(
        appRegion: '',
        explicitUnscoped: true,
        radioDefaultKey: radio,
      ),
      radio,
    );
  });

  test('the app region wins over the companion default', () {
    expect(
      meshkeepScopeKey(
        appRegion: 'west',
        explicitUnscoped: true,
        radioDefaultKey: radio,
      ),
      floodScopeKeyForRegion('west'),
    );
  });

  test('"no region" forces unscoped where the firmware can', () {
    expect(
      meshkeepScopeKey(
        appRegion: kUnscopedRegion,
        explicitUnscoped: true,
        radioDefaultKey: radio,
      ),
      isNull,
    );
  });

  test('"no region" on older firmware leaves the radio default', () {
    expect(
      meshkeepScopeKey(
        appRegion: kUnscopedRegion,
        explicitUnscoped: false,
        radioDefaultKey: radio,
      ),
      radio,
    );
  });
}
