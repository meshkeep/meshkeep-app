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
}
