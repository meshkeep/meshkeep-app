// Meshkeep: the platform monotonic clock on native builds (see clock.dart).
//
// Android and iOS use clock_gettime directly through FFI so monoMs stays a
// synchronous getter. CLOCK_BOOTTIME is the same kernel clock as Android's
// SystemClock.elapsedRealtime; CLOCK_MONOTONIC_RAW on Darwin counts through
// suspend. Desktop keeps the Dart stopwatch, which on Linux desktop reads
// CLOCK_MONOTONIC and stops in suspend.

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// Milliseconds on a monotonic clock that keeps counting while the phone is
/// suspended.
int platformMonotonicMs() {
  if (Platform.isAndroid) {
    return (_android ??= _PosixClock(7, uses64BitTime: _is64Bit)).ms;
  }
  if (Platform.isIOS) {
    return (_ios ??= _PosixClock(4, uses64BitTime: _is64Bit)).ms;
  }
  return _desktop.elapsedMilliseconds;
}

final Stopwatch _desktop = Stopwatch()..start();
_PosixClock? _android;
_PosixClock? _ios;

bool get _is64Bit => sizeOf<IntPtr>() == 8;

final class _Timespec64 extends Struct {
  @Int64() external int tvSec;
  @Int64() external int tvNsec;
}

final class _Timespec32 extends Struct {
  @Int32() external int tvSec;
  @Int32() external int tvNsec;
}

typedef _ClockGettimeC = Int32 Function(Int32, Pointer<Void>);
typedef _ClockGettime = int Function(int, Pointer<Void>);

class _PosixClock {
  _PosixClock(this._clockId, {required bool uses64BitTime})
    : _uses64BitTime = uses64BitTime,
      _timespec = (uses64BitTime
              ? calloc<_Timespec64>().cast<Void>()
              : calloc<_Timespec32>().cast<Void>()) {
    final lib = Platform.isAndroid
        ? DynamicLibrary.open('libc.so')
        : DynamicLibrary.process();
    _gettime = lib.lookupFunction<_ClockGettimeC, _ClockGettime>(
      'clock_gettime',
    );
  }

  final int _clockId;
  final bool _uses64BitTime;
  final Pointer<Void> _timespec;
  late final _ClockGettime _gettime;

  int get ms {
    final r = _gettime(_clockId, _timespec);
    if (r != 0) throw StateError('clock_gettime failed: $r');
    if (_uses64BitTime) {
      final ts = _timespec.cast<_Timespec64>().ref;
      return ts.tvSec * 1000 + ts.tvNsec ~/ 1000000;
    }
    final ts = _timespec.cast<_Timespec32>().ref;
    return ts.tvSec * 1000 + ts.tvNsec ~/ 1000000;
  }
}
