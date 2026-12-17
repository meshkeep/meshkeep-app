// Meshkeep: whether the Rust core loaded. Every Meshkeep entry point checks
// this, so a build whose core failed to load shows no Meshkeep UI and never
// reaches a call that would throw.

import 'bridge/frb_generated.dart';

bool get meshkeepCoreReady => MeshkeepCore.instance.initialized;
