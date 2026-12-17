// Meshkeep: what the channel screens use of a running channel. The real one
// is [EngineRunner] over the channel engine; widget tests use a fake.

import 'dart:typed_data';

import '../bridge/api/member.dart';
import '../bridge/api/types.dart';
import '../bridge/api/view.dart';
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

  void retry(MessageId message);

  /// Drops a message that is not Stored.
  void discard(MessageId message);

  /// Asks [depot] for messages older than catch-up pulled.
  void fetchOlder(Uint8List depot);

  void inviteChanged(InviteTerms terms);

  /// What the core has heard from a pinned depot; null if not pinned.
  DepotObservation? depotObservation(Uint8List depot);

  /// Completes once every input so far has been handled.
  Future<void> settled();

  Future<void> dispose();
}

class EngineRunner implements ChannelRunner {
  EngineRunner(this.engine);

  final MeshkeepChannelEngine engine;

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
  Future<void> settled() => engine.settled();

  @override
  Future<void> dispose() => engine.dispose();
}
