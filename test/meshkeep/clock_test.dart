// Meshkeep: the system clock reads a platform monotonic source that keeps
// counting while the phone is suspended (meshkeep-spec#363).

import 'package:flutter_test/flutter_test.dart';
import 'package:meshcore_open/meshkeep/engine/clock.dart';

void main() {
  test('a suspend gap advances the member clock', () {
    var platformMs = 123456;
    final clock = SystemEngineClock(source: () => platformMs);
    expect(clock.monoMs, 123456);

    // No Dart time passes during suspend; the platform source does.
    platformMs += 2 * 60 * 60 * 1000;
    expect(clock.monoMs, 123456 + 2 * 60 * 60 * 1000);
  });

  testWidgets('a deadline past a suspend gap fires once on resume', (
    tester,
  ) async {
    var platformMs = 123456;
    final clock = SystemEngineClock(source: () => platformMs);
    var fired = 0;
    clock.at(platformMs + 60 * 1000, () => fired++);

    // The phone suspends past the deadline; no Dart timer runs.
    platformMs += 2 * 60 * 60 * 1000;
    expect(fired, 0);

    // The app resumes.
    SystemEngineClock.recheckAll();
    expect(fired, 1);

    // The armed Dart timer was cancelled, so it cannot fire a second time.
    await tester.pump(const Duration(hours: 3));
    expect(fired, 1);
  });

  testWidgets('a pending deadline is re-armed for the time left on resume', (
    tester,
  ) async {
    var platformMs = 123456;
    final clock = SystemEngineClock(source: () => platformMs);
    var fired = 0;
    clock.at(platformMs + 10 * 60 * 1000, () => fired++);

    // Half the wait passes in suspend; Dart time does not move.
    platformMs += 5 * 60 * 1000;
    SystemEngineClock.recheckAll();
    expect(fired, 0);

    // It is due in five minutes, not ten.
    await tester.pump(const Duration(minutes: 4, seconds: 59));
    expect(fired, 0);
    await tester.pump(const Duration(seconds: 1));
    expect(fired, 1);

    await tester.pump(const Duration(hours: 1));
    expect(fired, 1);
  });

  testWidgets('a cancelled deadline is not fired by recheckAll', (
    tester,
  ) async {
    var platformMs = 123456;
    final clock = SystemEngineClock(source: () => platformMs);
    var fired = 0;
    clock.at(platformMs + 60 * 1000, () => fired++).cancel();

    platformMs += 2 * 60 * 60 * 1000;
    SystemEngineClock.recheckAll();
    expect(fired, 0);

    await tester.pump(const Duration(hours: 3));
    expect(fired, 0);
  });
}
