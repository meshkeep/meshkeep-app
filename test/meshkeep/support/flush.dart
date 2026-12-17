// Meshkeep: lets queued microtasks run with no real time passing.

/// Runs the microtasks queued so far; no real time passes.
Future<void> flush() async {
  for (var i = 0; i < 256; i++) {
    await Future<void>.value();
  }
}
