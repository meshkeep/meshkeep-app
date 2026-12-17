// Meshkeep: one request at a time to a depot. The frames, chunking, resend
// and restart rules are the core's `proto::client` (through the bridge); this
// writes each frame the exchange asks for and tells it when the 2 s reply
// timeout passes, on the injected clock. Every depot write is idempotent, so
// a resend after a lost reply changes nothing.

import 'dart:async';
import 'dart:typed_data';

import '../bridge/api/provision.dart';
import '../engine/clock.dart';
import 'frames.dart';

/// The depot's side of a serial or BLE link, as the client uses it.
abstract class ProvisionLink {
  /// Every frame from the depot, in order.
  Stream<Uint8List> get frames;

  /// Sends one frame to the depot.
  Future<void> send(Uint8List frame);

  /// Tells the link what the stock handshake showed, where it deframes
  /// serial bytes itself.
  void setMode(ProvMode mode) {}

  Future<void> close();
}

/// Why an operation failed.
enum ProvisionFailure {
  /// No answer after every resend.
  noAnswer,

  /// The depot answered with a status that stopped the op.
  status,

  /// A frame the client could not read, or a confirmation that did not match.
  badReply,

  /// The radio answered, but does not run the depot role.
  notDepot,

  /// A depot built on the repeater whose store or core failed to start: it
  /// answers `HELLO` with `UNKNOWN_OP` and takes only `DEPOT_RESET`, sent
  /// without a session (wire format section 8).
  stoppedDepot,
}

class ProvisionException implements Exception {
  const ProvisionException(this.failure, {this.status, this.op});

  final ProvisionFailure failure;

  /// The depot's status, for [ProvisionFailure.status].
  final int? status;
  final int? op;

  @override
  String toString() =>
      'ProvisionException($failure${status == null ? '' : ', ${statusName(status!)}'})';
}

/// The link's frames stream ended: the depot is gone.
class LinkClosedException implements Exception {
  const LinkClosedException();

  @override
  String toString() => 'LinkClosedException';
}

class DepotClient {
  DepotClient({
    required this.link,
    required this.clock,
    this.f = frameMax,
    this.timeoutMs = 2000,
  }) : assert(f >= frameMin && f <= frameMax),
       core = ProvClient(f: f, firstTag: 1);

  final ProvisionLink link;
  final EngineClock clock;

  /// The frame budget sent in `HELLO`.
  final int f;
  final int timeoutMs;

  /// Builds the exchanges [run] drives.
  final ProvClient core;

  final List<Uint8List> _inbox = [];
  bool _ended = false;
  Completer<void>? _wake;
  StreamSubscription<Uint8List>? _sub;

  void start() {
    _sub ??= link.frames.listen(
      (frame) {
        _inbox.add(frame);
        _poke();
      },
      // A transport error is not an answer: the request times out.
      onError: (Object _) {},
      onDone: () {
        _ended = true;
        _poke();
      },
    );
  }

  Future<void> close() async {
    // Not awaited: the subscription is on a broadcast stream and cancels at
    // once; waiting on it can stall a test's fake async.
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  void _poke() {
    final w = _wake;
    _wake = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<void> _wait() {
    final w = Completer<void>();
    _wake = w;
    return w.future;
  }

  /// Sends a stock handshake frame and returns the first stock frame
  /// [accept] takes, resending after each timeout up to [attempts] sends.
  /// Null on no answer.
  Future<Uint8List?> stock(
    Uint8List request,
    bool Function(Uint8List frame) accept, {
    int attempts = 4,
  }) async {
    for (var i = 0; i < attempts; i++) {
      await link.send(request);
      var timedOut = false;
      final timer = clock.at(clock.monoMs + timeoutMs, () {
        timedOut = true;
        _poke();
      });
      try {
        while (true) {
          if (_inbox.isNotEmpty) {
            final f = _inbox.removeAt(0);
            if (accept(f)) return f;
            continue;
          }
          if (_ended) throw const LinkClosedException();
          if (timedOut) break;
          await _wait();
        }
      } finally {
        timer.cancel();
      }
    }
    return null;
  }

  /// Runs an exchange to its reply. A status other than [statusOk] is
  /// returned, not thrown, so the caller can name it. The exchange is
  /// disposed, which wipes any password it held.
  Future<ProvResponse> run(ProvExchange e) async {
    _inbox.clear();
    try {
      var step = e.start();
      while (true) {
        switch (step.kind) {
          case ProvStepKind.send:
            final frame = Uint8List.fromList(step.frame);
            step.frame.fillRange(0, step.frame.length, 0);
            try {
              await link.send(frame);
            } finally {
              frame.fillRange(0, frame.length, 0);
            }
            step = await _await(e);
          case ProvStepKind.done:
            return step.response!;
          case ProvStepKind.failed:
            throw ProvisionException(
              step.failure == ProvFailure.noReply
                  ? ProvisionFailure.noAnswer
                  : ProvisionFailure.badReply,
            );
          case ProvStepKind.wait:
            step = await _await(e);
        }
      }
    } finally {
      e.dispose();
    }
  }

  /// Feeds frames to [e] until it asks for something other than waiting,
  /// or the reply timeout passes.
  Future<ProvStep> _await(ProvExchange e) async {
    var timedOut = false;
    final timer = clock.at(clock.monoMs + timeoutMs, () {
      timedOut = true;
      _poke();
    });
    try {
      while (true) {
        if (_inbox.isNotEmpty) {
          final f = _inbox.removeAt(0);
          // A stock radio, or a repeater build, answers a command it does
          // not know with `RESP_CODE_ERR`.
          if (f.isNotEmpty && f[0] == respStockErr) {
            throw const ProvisionException(ProvisionFailure.notDepot);
          }
          final s = e.onFrame(frame: f);
          if (s.kind != ProvStepKind.wait) return s;
          continue;
        }
        if (_ended) throw const LinkClosedException();
        if (timedOut) return e.onTimeout();
        await _wait();
      }
    } finally {
      timer.cancel();
    }
  }
}
