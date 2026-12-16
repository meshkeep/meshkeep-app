// Meshkeep: one request at a time to a depot, with the 2 s reply timeout and
// resend. Every depot write is idempotent, so a resend after a lost reply
// changes nothing (meshkeep-spec docs/wire-format.md, "Sequences").

import 'dart:async';
import 'dart:typed_data';

import '../engine/clock.dart';
import 'frames.dart';

/// The depot's side of a serial or BLE link, as the client uses it.
abstract class ProvisionLink {
  /// Every frame from the depot, in order.
  Stream<Uint8List> get frames;

  /// Sends one frame to the depot.
  Future<void> send(Uint8List frame);

  /// Switches the deframing to a repeater build's rules, where the link has
  /// any.
  void setRepeater(bool repeater) {}

  Future<void> close();
}

/// Why an operation failed.
enum ProvisionFailure {
  /// No answer after every resend.
  noAnswer,

  /// The depot answered with a status that stopped the op.
  status,

  /// A frame the client could not read.
  badReply,

  /// The radio answered, but does not run the depot role.
  notDepot,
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

class DepotClient {
  DepotClient({
    required this.link,
    required this.clock,
    this.f = frameMax,
    this.timeoutMs = 2000,
    this.attempts = 4,
  }) : assert(f >= frameMin && f <= frameMax);

  final ProvisionLink link;
  final EngineClock clock;

  /// The frame budget sent in `HELLO`.
  final int f;
  final int timeoutMs;

  /// Sends of one request before giving up.
  final int attempts;

  int _tag = 0;
  StreamSubscription<Uint8List>? _sub;
  final _replies = StreamController<MkReply>.broadcast(sync: true);
  final _stock = StreamController<Uint8List>.broadcast(sync: true);

  void start() {
    _sub ??= link.frames.listen((frame) {
      final r = MkReply.parse(frame);
      if (r != null) {
        _replies.add(r);
      } else {
        _stock.add(frame);
      }
      // A transport error is not an answer: the request times out.
    }, onError: (Object _) {});
  }

  Future<void> close() async {
    // Not awaited: the subscription is on a broadcast stream and cancels at
    // once; waiting on it can stall a test's fake async.
    final sub = _sub;
    _sub = null;
    if (sub != null) unawaited(sub.cancel());
  }

  int _nextTag() {
    _tag = _tag % 255 + 1;
    return _tag;
  }

  /// The first stock frame [accept] takes within the timeout, for the stock
  /// handshake. Null on no answer.
  Future<Uint8List?> stock(
    Uint8List request,
    bool Function(Uint8List frame) accept,
  ) async {
    for (var i = 0; i < attempts; i++) {
      final c = Completer<Uint8List?>();
      final sub = _stock.stream.listen((f) {
        if (!c.isCompleted && accept(f)) c.complete(f);
      });
      final timer = clock.at(clock.monoMs + timeoutMs, () {
        if (!c.isCompleted) c.complete(null);
      });
      try {
        await link.send(request);
        final r = await c.future;
        if (r != null) return r;
      } finally {
        timer.cancel();
        unawaited(sub.cancel());
      }
    }
    return null;
  }

  /// Sends an op and returns its reply. A status other than [statusOk] is
  /// returned, not thrown, so the caller can name it.
  Future<MkReply> request(int op, [List<int> body = const []]) =>
      _run(op, (tag) => [buildCommand(op, tag, body)]);

  /// Sends a chunked op in parts and returns the last part's reply.
  Future<MkReply> requestChunked(int op, List<int> data) =>
      _run(op, (tag) => buildChunked(op, tag, data, f));

  Future<MkReply> _run(int op, List<Uint8List> Function(int tag) frames) async {
    for (var attempt = 0; attempt < attempts; attempt++) {
      final tag = _nextTag();
      final parts = frames(tag);
      MkReply? last;
      var lost = false;
      for (var i = 0; i < parts.length; i++) {
        final r = await _exchange(op, tag, parts[i]);
        if (r == null) {
          lost = true;
          break;
        }
        last = r;
        final more = i + 1 < parts.length;
        if (more && r.status != statusContinue) break;
      }
      if (lost) continue;
      // A transfer the depot lost track of starts again.
      if (last!.status == statusBadSequence && attempt + 1 < attempts) continue;
      return last;
    }
    throw ProvisionException(ProvisionFailure.noAnswer, op: op);
  }

  /// One frame and its reply, or null on timeout.
  Future<MkReply?> _exchange(int op, int tag, Uint8List frame) async {
    final c = Completer<MkReply?>();
    final sub = _replies.stream.listen((r) {
      if (r.op == op && r.tag == tag && !c.isCompleted) c.complete(r);
    });
    // A stock radio, or a repeater build, answers an op it does not know
    // with `RESP_CODE_ERR`.
    final stockSub = _stock.stream.listen((f) {
      if (f.isNotEmpty && f[0] == respStockErr && !c.isCompleted) {
        c.complete(MkReply(op, tag, statusUnknownOp, Uint8List(0)));
      }
    });
    final timer = clock.at(clock.monoMs + timeoutMs, () {
      if (!c.isCompleted) c.complete(null);
    });
    try {
      await link.send(frame);
      return await c.future;
    } finally {
      timer.cancel();
      unawaited(sub.cancel());
      unawaited(stockSub.cancel());
    }
  }
}
