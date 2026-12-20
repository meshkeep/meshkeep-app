// Meshkeep: the clocks the channel engine runs on. Injected, so tests run on
// a fake clock with no real waits.

import 'dart:async';
import 'dart:math' as math;

import 'monotonic_source.dart';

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

  /// Re-checks pending deadlines against [monoMs]. A clock whose timers
  /// advance with it needs no work.
  void recheck() {}
}

/// Milliseconds from a monotonic source that keeps counting while the phone
/// is suspended.
typedef MonotonicMsSource = int Function();

/// The phone's clocks.
class SystemEngineClock implements EngineClock {
  SystemEngineClock({MonotonicMsSource? source})
    : _source = source ?? platformMonotonicMs;

  static final Set<SystemEngineClock> _live = {};
  final MonotonicMsSource _source;
  final Set<_SystemTimer> _timers = {};

  @override
  int get monoMs => _source();

  @override
  int? get unixS => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) {
    final timer = _SystemTimer(this, atMonoMs, callback);
    _timers.add(timer);
    _live.add(this);
    timer.arm(math.max(0, atMonoMs - monoMs));
    return timer;
  }

  /// Fires pending deadlines the monotonic clock has already reached and
  /// re-arms the rest for the time left on it. A Dart timer stops while an
  /// Android phone is suspended, so call this when the app resumes or the
  /// platform clock jumps, and on radio frames while the app is in the
  /// background.
  @override
  void recheck() {
    final now = monoMs;
    final pending = _timers.toList()
      ..sort((a, b) => a.atMonoMs.compareTo(b.atMonoMs));
    for (final timer in pending) {
      if (!_timers.contains(timer)) continue;
      final remaining = timer.atMonoMs - now;
      if (remaining <= 0) {
        _drop(timer);
        timer.fireNow();
      } else {
        timer.arm(remaining);
      }
    }
  }

  void _drop(_SystemTimer timer) {
    if (!_timers.remove(timer)) return;
    if (_timers.isEmpty) _live.remove(this);
  }

  /// Re-checks every system clock, for the app's resume hook.
  static void recheckAll() {
    for (final clock in _live.toList()) {
      clock.recheck();
    }
  }
}

class _SystemTimer implements EngineTimer {
  _SystemTimer(this._clock, this.atMonoMs, this._callback);

  final SystemEngineClock _clock;
  final int atMonoMs;
  final void Function() _callback;
  Timer? _timer;

  void arm(int delayMs) {
    _timer?.cancel();
    _timer = Timer(Duration(milliseconds: delayMs), _fire);
  }

  void _fire() {
    if (!_clock._timers.contains(this)) return;
    _clock._drop(this);
    _timer = null;
    _callback();
  }

  void fireNow() {
    _timer?.cancel();
    _timer = null;
    _callback();
  }

  @override
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _clock._drop(this);
  }
}
