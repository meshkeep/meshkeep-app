import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/services/map_tile_cache_service.dart';

void main() {
  testWidgets('map tile notice is plain text and loads no tiles', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MapTileKeyNotice())),
    );

    expect(find.text('Map tiles need a key in this build.'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });
}
