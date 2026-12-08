// Meshkeep: the companion slot holding the Meshkeep channel is not an
// ordinary channel. MeshCore Open lists every slot it reads; this keeps that
// one out of the list, so nobody sends group text into it.

import 'dart:typed_data';

import '../../models/channel.dart';

abstract final class MeshkeepHidden {
  static final Set<String> _secrets = {};

  static void hide(Uint8List secret) => _secrets.add(_key(secret));

  static void show(Uint8List secret) => _secrets.remove(_key(secret));

  static void clear() => _secrets.clear();

  static bool isHidden(Channel c) => _secrets.contains(_key(c.psk));

  static String _key(Uint8List b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
}

/// [channels] without the Meshkeep channel's slot.
List<Channel> meshkeepVisibleChannels(List<Channel> channels) => [
  for (final c in channels)
    if (!MeshkeepHidden.isHidden(c)) c,
];
