// Meshkeep: the seeded byte source the tests pass where the code takes
// randomness.

import 'dart:typed_data';

class Lcg {
  Lcg(this.state);

  int state;

  int next() {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    return state >> 16;
  }

  Uint8List bytes(int n) =>
      Uint8List.fromList([for (var i = 0; i < n; i++) next() & 0xff]);
}
