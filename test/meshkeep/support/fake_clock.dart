// Meshkeep: the fake clocks the tests share. Time moves only when a test
// moves it; nothing here waits.

import 'dart:async';

import 'package:meshcore_open/meshkeep/engine/clock.dart';

/// 2026-01-01 20:40 UTC, the wall time the engine and provisioning tests start
/// from.
const wall0 = 1767300000;

class FakeTimer implements EngineTimer {
  FakeTimer(this.at, this.callback);

  final int at;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;
}

/// A monotonic clock that fires its timers in time order as [advance] moves
/// it on.
///
/// The wall time is, in order of precedence: [wall] when set (it does not move
/// with [mono]); else [unixAtOrigin] plus the seconds since [monoOrigin].
/// The defaults give `wall0 + mono ~/ 1000`.
class FakeClock implements EngineClock {
  FakeClock({
    this.mono = 1000,
    this.unixAtOrigin = wall0,
    this.monoOrigin = 0,
  });

  /// A clock whose wall time stays at [wall] until a test sets it again.
  FakeClock.wall(int fixed)
    : wall = fixed,
      mono = 1000,
      unixAtOrigin = wall0,
      monoOrigin = 0;

  int mono;
  int? wall;
  final int unixAtOrigin;
  final int monoOrigin;
  final List<FakeTimer> timers = [];

  @override
  int get monoMs => mono;

  @override
  int? get unixS => wall ?? unixAtOrigin + (mono - monoOrigin) ~/ 1000;

  /// [unixS], for a clock that always has a wall time.
  int get unix => unixS!;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) {
    final t = FakeTimer(atMonoMs, callback);
    timers.add(t);
    return t;
  }

  @override
  void recheck() {}

  /// Moves time on, firing each timer as its time comes.
  void advance(int ms) {
    final end = mono + ms;
    while (true) {
      final due = timers.where((t) => !t.cancelled && t.at <= end).toList()
        ..sort((a, b) => a.at.compareTo(b.at));
      if (due.isEmpty) break;
      final t = due.first;
      timers.remove(t);
      if (t.at > mono) mono = t.at;
      t.callback();
    }
    mono = end;
  }
}

/// A wall time that only a test moves, with no monotonic time and no timers.
class FixedClock implements EngineClock {
  FixedClock(this.now);

  int now;

  @override
  int get monoMs => 0;

  @override
  int? get unixS => now;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) =>
      throw UnimplementedError();

  @override
  void recheck() {}
}

class InertTimer implements EngineTimer {
  @override
  void cancel() {}
}

/// A clock for code that sets timeouts nobody expects to fire: time stays at
/// zero and every timer is inert.
class InertClock implements EngineClock {
  @override
  int get monoMs => 0;

  @override
  int? get unixS => wall0;

  @override
  EngineTimer at(int atMonoMs, void Function() callback) => InertTimer();

  @override
  void recheck() {}
}

/// Every timeout passes at once.
class InstantClock extends InertClock {
  @override
  EngineTimer at(int atMonoMs, void Function() callback) {
    scheduleMicrotask(callback);
    return InertTimer();
  }
}
