// Meshkeep: what the app knows about the connected radio's Meshkeep support
// for the companion firmware slice S22 (meshkeep-spec#329). The radio probe
// and session fill it; the channel engine choice and one status row read it.

import '../bridge/api/provision.dart';

/// Highest protocol version the app speaks.
const int radioProtocolVersion = 1;

/// Highest core event encoding the app reads, format 2.
const int appRadioEventVersion = 0x82;

/// Frame budget limits of the companion sub-protocol.
const int radioFrameMin = 64;
const int radioFrameMax = 173;

/// How long `HELLO` waits for its answer, on the injected clock.
const int radioHelloTimeoutMs = 2000;

/// Capability bit 0: the radio runs the outbox.
const int radioCapOutbox = 1 << 0;

/// Capability bit 1: the radio runs member sync.
const int radioCapMemberSync = 1 << 1;

/// The line shown on a radio whose event encoding is newer than the app's.
const String radioNeedsAppUpdateText =
    "Update the app to use this radio's Meshkeep features.";

/// What the connected radio is, for this connection.
enum RadioKind {
  /// Not probed yet, or disconnected.
  unknown,

  /// Stock companion firmware, or a connection that takes the stock path.
  stock,

  /// Meshkeep firmware answered `HELLO`.
  meshkeep,
}

/// The radio's Meshkeep state for the current connection.
class RadioState {
  const RadioState({
    this.kind = RadioKind.unknown,
    this.needsAppUpdate = false,
    this.hello,
    this.channelsKnown = false,
    this.channels = const {},
  });

  final RadioKind kind;

  /// The radio writes events at a version above [appRadioEventVersion].
  final bool needsAppUpdate;

  /// The `HELLO` reply, once a Meshkeep radio answered.
  final ProvHelloReply? hello;

  /// The radio's held channels are known for this connection.
  final bool channelsKnown;

  /// The channels the radio holds, by hash, with their names.
  final Map<int, String> channels;

  /// True when the radio advertises both the outbox and member sync.
  bool get advertisesOutboxAndSync {
    final h = hello;
    if (h == null) return false;
    const both = radioCapOutbox | radioCapMemberSync;
    return (h.capabilities & both) == both;
  }

  /// True when the radio holds channel [hash].
  bool holds(int hash) => channels.containsKey(hash);

  /// The one-line status for the Meshkeep screen, or null while disconnected
  /// or not yet probed.
  String? get statusText {
    switch (kind) {
      case RadioKind.unknown:
        return null;
      case RadioKind.stock:
        return 'Stock radio';
      case RadioKind.meshkeep:
        if (needsAppUpdate) return radioNeedsAppUpdateText;
        if (!channelsKnown) return 'Meshkeep radio';
        final n = channels.length;
        if (n == 0) return 'Meshkeep radio: no channels';
        return 'Meshkeep radio: $n channel${n == 1 ? '' : 's'}';
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RadioState &&
          kind == other.kind &&
          needsAppUpdate == other.needsAppUpdate &&
          hello == other.hello &&
          channelsKnown == other.channelsKnown &&
          _sameChannels(channels, other.channels);

  static bool _sameChannels(Map<int, String> a, Map<int, String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    kind,
    needsAppUpdate,
    hello,
    channelsKnown,
    Object.hashAllUnordered(
      channels.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );
}
