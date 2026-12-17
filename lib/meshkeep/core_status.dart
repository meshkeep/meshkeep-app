// Meshkeep: whether the Rust core loaded. Every Meshkeep entry point checks
// this, so a build whose core failed to load shows no Meshkeep UI and never
// reaches a call that would throw.

import 'dart:async';

import 'bridge/frb_generated.dart';

bool get meshkeepCoreReady => MeshkeepCore.instance.initialized;

final Completer<void> _settled = Completer<void>();

/// Completes when the first attempt to load the core has ended, whether or
/// not it loaded; [meshkeepCoreReady] says which.
Future<void> get meshkeepCoreSettled => _settled.future;

/// Called by initMeshkeepCore when an attempt ends.
void markMeshkeepCoreSettled() {
  if (!_settled.isCompleted) _settled.complete();
}
