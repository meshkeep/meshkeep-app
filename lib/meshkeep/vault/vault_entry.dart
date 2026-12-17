// Meshkeep: the web build's one vault, over IndexedDB. Other builds have none.

import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../bridge/api/rng.dart';
import '../core_status.dart';
import 'vault.dart';
import 'vault_idb.dart';
import 'vault_screen.dart';

Vault? _shared;

/// The web build's vault. Call only when [kIsWeb] and the core is ready.
Vault meshkeepVault() => _shared ??= Vault(
  storage: IdbVaultStorage(),
  rng: MkRng.os(),
  random: Random.secure(),
);

/// Tests put their own vault in place of the app's.
@visibleForTesting
void debugSetMeshkeepVault(Vault? v) => _shared = v;

/// Web: [child] only once the passphrase is entered. Elsewhere, [child].
Widget meshkeepVaultGate(Widget? child) {
  final c = child ?? const SizedBox.shrink();
  if (!kIsWeb || !meshkeepCoreReady) return c;
  return VaultGate(vault: meshkeepVault(), child: c);
}
