// Meshkeep: the clocks the channel engine runs on. Injected, so tests run on
// a fake clock with no real waits.

import 'dart:async';
import 'dart:math' as math;

/// A pending call from [EngineClock.at].
abstract class EngineTimer {
  void cancel();
}

/// Monotonic time for the core's timers, the wall clock for its validity
/// window, and a way to be called back at a monotonic time.
abstract class EngineClock {
  /// Milliseconds since an arbitrary start; never goes backwards.
  int get monoMs;

  /// Unix seconds, or null when the wall clock is not known.
  int? get unixS;

  /// Calls [callback] once [monoMs] reaches [atMonoMs].
  EngineTimer at(int atMonoMs, void Function() callback);
}

/// The phone's clocks.
class SystemEngineClock implements EngineClock {
  SystemEngineClock() : _watch = Stopwatch()..start();

  final Stopwatch _watch;

  @override
  int get monoMs => _watch.elapsedMilliseconds;

  @override
  int? get unixS => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) => _SystemTimer(
    Timer(Duration(milliseconds: math.max(0, atMonoMs - monoMs)), callback),
  );
}

class _SystemTimer implements EngineTimer {
  _SystemTimer(this._timer);

  final Timer _timer;

  @override
  void cancel() => _timer.cancel();
}
