// Meshkeep: the Rust core through the bridge, on the host VM. The library is
// the one the build hook makes; set FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR
// to the directory holding it (CI does).

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/bridge/frb_generated.dart';

import 'bridge_cases.dart';

void main() {
  setUpAll(() async => MeshkeepCore.init());
  bridgeCases();
}
