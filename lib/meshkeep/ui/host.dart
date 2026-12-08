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
  Uint8List? get scopeKey {
    final app = connector.defaultRegion;
    // "No region" forces unscoped only where the firmware can; elsewhere the
    // radio's default applies to the companion's own floods too.
    if (app == kUnscopedRegion && connector.supportsExplicitUnscopedFlood) {
      return null;
    }
    if (app.isNotEmpty && app != kUnscopedRegion) {
      return floodScopeKeyForRegion(app);
    }
    return connector.defaultFloodScopeKey;
  }

  @override
  Listenable get changes => connector;

  void dispose() => link.dispose();
}
