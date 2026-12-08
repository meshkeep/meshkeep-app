// Meshkeep: the Rust core through the bridge, inside the desktop app.
// Run with: flutter test integration_test/meshkeep_bridge_test.dart -d linux

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';

import '../test/meshkeep/bridge_cases.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => MeshkeepCore.init());
  bridgeCases();
}
