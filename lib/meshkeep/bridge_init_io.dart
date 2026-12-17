// Meshkeep: native start of the Rust core (see bridge_init.dart).

import 'bridge/frb_generated.dart';

/// Loads the core. Safe to call more than once.
Future<void> initMeshkeepCore() async {
  if (MeshkeepCore.instance.initialized) return;
  await MeshkeepCore.init();
}
