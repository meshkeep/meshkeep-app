// Meshkeep: what the channel needs from the app's MeshCore connection, beyond
// the channel slots: the companion's identity and flood scope.


import 'package:flutter/foundation.dart';

import '../../connector/meshcore_connector.dart';
import '../../connector/meshcore_protocol.dart';
import '../../storage/region_store.dart';
import '../engine/companion_link.dart';
import '../engine/connector_link.dart';

abstract class MeshkeepHost {
  CompanionLink get link;

  /// The companion's public key, once read.
  Uint8List? get ownKey;

  /// The radio's name, for the export file name.
  String get deviceName;

  /// The scope Meshkeep floods carry, as the companion scopes its own: the
  /// app's session override if set, else the companion's default scope,
  /// else none (null). The 16-byte region key.
  Uint8List? get scopeKey;

  /// Notifies when the connection, slots or scope may have changed.
  Listenable get changes;
}

class ConnectorMeshkeepHost implements MeshkeepHost {
  ConnectorMeshkeepHost(this.connector)
    : link = ConnectorCompanionLink(connector);

  final MeshCoreConnector connector;

  @override
  final ConnectorCompanionLink link;

  @override
  Uint8List? get ownKey => connector.selfPublicKey;

  @override
  String get deviceName => connector.selfName ?? '';

  @override
  Uint8List? get scopeKey => meshkeepScopeKey(
    appRegion: connector.defaultRegion,
    explicitUnscoped: connector.supportsExplicitUnscopedFlood,
    radioDefaultKey: connector.defaultFloodScopeKey,
  );

  @override
  Listenable get changes => connector;

  void dispose() => link.dispose();
}

/// The scope Meshkeep floods carry in the field test, as the companion
/// scopes its own: the app's region if set, else the radio's default scope,
/// else none. [appRegion] is '' for none or [kUnscopedRegion] for "no
/// region", which forces unscoped only where [explicitUnscoped] (the
/// firmware can); elsewhere the radio default applies.
Uint8List? meshkeepScopeKey({
  required String appRegion,
  required bool explicitUnscoped,
  required Uint8List? radioDefaultKey,
}) {
  if (appRegion == kUnscopedRegion && explicitUnscoped) return null;
  if (appRegion.isNotEmpty && appRegion != kUnscopedRegion) {
    return floodScopeKeyForRegion(appRegion);
  }
  return radioDefaultKey;
}
