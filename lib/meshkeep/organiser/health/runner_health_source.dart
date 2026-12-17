// Meshkeep: the health facts from a running channel, through the member core.

import 'dart:typed_data';

import '../../bridge/api/view.dart';
import '../../engine/channel_runner.dart';
import '../../engine/channel_engine.dart' show ChannelEngineState;
import '../../ui/strings.dart';
import 'health_model.dart';

class RunnerHealthSource implements HealthSource {
  RunnerHealthSource(this.runner, this.sinceMonoMs);

  final ChannelRunner runner;

  /// When the runner started, on the clock the observations use.
  final int sinceMonoMs;

  @override
  int? get listeningSinceMonoMs => sinceMonoMs;

  @override
  bool get hasRadio => runner.state == ChannelEngineState.running;

  @override
  DepotHeard? heard(Uint8List depot) {
    final o = runner.depotObservation(depot);
    if (o == null) return null;
    return DepotHeard(
      announceMonoMs: o.lastAnnounceMonoMs,
      epoch: o.epoch,
      oldestHeldS: o.oldestHeldS,
      zeroHop: o.heardZeroHop,
      pathKnown: o.pathKnown,
      replyMonoMs: o.lastReplyMonoMs,
    );
  }

  @override
  List<SenderHeard> senders() {
    final latest = <String, SenderHeard>{};
    for (final i in runner.viewItems()) {
      final id = i.id;
      final at = i.received;
      if (i.kind != ViewItemKind.message || id == null || at == null) continue;
      if (i.state != null) continue;
      final p = Uint8List.fromList(id.senderPrefix);
      final k = p.join(',');
      final prev = latest[k];
      if (prev == null || at > prev.receivedUnixS) {
        latest[k] = SenderHeard(prefix: p, receivedUnixS: at);
      }
    }
    return latest.values.toList();
  }

  @override
  Map<String, int> outbox() {
    final out = <String, int>{};
    for (final i in runner.viewItems()) {
      final s = i.state;
      if (s == null) continue;
      final label = MkText.state(s);
      if (label != null) out[label] = (out[label] ?? 0) + 1;
    }
    return out;
  }
}
