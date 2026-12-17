// Meshkeep: the app's own startup path loads the Rust core. Runs the real
// `main()` (not a test harness init), so a missing init call in main fails
// here. Run with: flutter test integration_test/meshkeep_startup_test.dart -d linux

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meshcore_open/main.dart' as app;
import 'package:meshcore_open/meshkeep/bridge/api/invite.dart';
import 'package:meshcore_open/meshkeep/core_status.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('main loads the Rust core', (tester) async {
    expect(meshkeepCoreReady, isFalse);
    unawaited(app.main());
    // The core is the first thing main awaits.
    for (var i = 0; i < 50 && !meshkeepCoreReady; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(meshkeepCoreReady, isTrue);
    expect(() => parseInvite(text: 'MESHKEEP:AAAA'), throwsA(isA<Object>()));
  });
}
