// Meshkeep: what the channel screens use of a running channel. The real one
// is [EngineRunner] over the channel engine; widget tests use a fake.

import 'dart:typed_data';

import '../bridge/api/member.dart';
import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
import '../radio/radio_state.dart';
import 'channel_engine.dart';

abstract class ChannelRunner {
  /// What the core tells the interface, in its order.
  Stream<MemberEvent> get events;

  ChannelEngineState get state;

  /// The companion slot holding the channel, once set.
  int? get slot;

  Future<void> start();

  /// The channel in display order.
  List<ViewItem> viewItems();

  /// Queues a text. Returns its id, or null when refused.
  MessageId? send(String text);

  /// True when the app's own outbox holds no messages.
  bool get outboxEmpty;

  /// Limits a running engine to draining its own outbox: no new sends and
  /// no member sync packets.
  void drainOnly();

  /// True while the runner is limited to draining.
  bool get isDraining;

  void retry(MessageId message);

  /// Drops a message that is not Stored.
  void discard(MessageId message);

  /// Asks [depot] for messages older than catch-up pulled.
  void fetchOlder(Uint8List depot);

  void inviteChanged(InviteTerms terms);

  /// What the core has heard from a pinned depot; null if not pinned.
  DepotObservation? depotObservation(Uint8List depot);

  /// True when [item] is one of this phone's own sends.
  bool isOwn(ViewItem item);

  /// Completes once every input so far has been handled.
  Future<void> settled();

  Future<void> dispose();
}

/// Which side runs a Meshkeep channel on the current radio.
enum EngineChoice {
  /// The radio is not probed yet, or its channel list is not known. Start
  /// nothing yet.
  wait,

  /// The app runs its own engine over the stock companion path.
  app,

  /// The radio runs the channel itself (outbox and member sync): start no
  /// app engine, so the channel never runs twice.
  radio,

  /// The radio's event encoding is newer than the app's: show the update
  /// message and run no Meshkeep channel.
  blocked,
}

/// The engine choice for channel [channelHash] given the radio's state.
EngineChoice engineChoiceFor(RadioState? radio, int channelHash) {
  if (radio == null) return EngineChoice.app;
  switch (radio.kind) {
    case RadioKind.unknown:
      return EngineChoice.wait;
    case RadioKind.stock:
      return EngineChoice.app;
    case RadioKind.meshkeep:
      if (radio.needsAppUpdate) return EngineChoice.blocked;
      if (!radio.channelsKnown) return EngineChoice.wait;
      if (radio.advertisesOutboxAndSync && radio.holds(channelHash)) {
        return EngineChoice.radio;
      }
      return EngineChoice.app;
  }
}

class EngineRunner implements ChannelRunner {
  EngineRunner(this.engine, {this.ownKey});

  final MeshkeepChannelEngine engine;

  /// The companion's public key, whose prefix names its own sends.
  final Uint8List? ownKey;

  @override
  Stream<MemberEvent> get events => engine.events;

  @override
  ChannelEngineState get state => engine.state;

  @override
  int? get slot => engine.slot;

  @override
  Future<void> start() => engine.start();

  @override
  List<ViewItem> viewItems() => engine.viewItems();

  @override
  MessageId? send(String text) => engine.send(text);

  @override
  bool get outboxEmpty => (engine.status()?.outboxMessages ?? 0) == 0;

  @override
  void drainOnly() => engine.setDrainOnly();

  @override
  bool get isDraining => engine.drainOnly;

  @override
  void retry(MessageId message) => engine.retry(message);

  @override
  void discard(MessageId message) => engine.discard(message);

  @override
  void fetchOlder(Uint8List depot) => engine.fetchOlder(depot);

  @override
  void inviteChanged(InviteTerms terms) => engine.inviteChanged(terms);

  @override
  DepotObservation? depotObservation(Uint8List depot) =>
      engine.depotObservation(depot);

  @override
  bool isOwn(ViewItem item) {
    final key = ownKey;
    final id = item.id;
    if (key == null || id == null) return false;
    for (var n = 0; n < id.senderPrefix.length && n < 4; n++) {
      if (n >= key.length || id.senderPrefix[n] != key[n]) return false;
    }
    return true;
  }

  @override
  Future<void> settled() => engine.settled();

  @override
  Future<void> dispose() => engine.dispose();
}
