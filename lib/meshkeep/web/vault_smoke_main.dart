// Meshkeep: browser test of the console vault (the `web` job in
// .github/workflows/meshkeep-ci.yml, run by scripts/meshkeep/web-smoke.cjs
// with the reload argument). First load: set the passphrase, store a plan.
// After a reload: unlock with the passphrase, find the plan, and find nothing
// of it in clear in IndexedDB. The result is left in window.__mkSmoke as
// JSON. Not part of the app.

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';

import 'package:flutter/widgets.dart';

import '../bridge/api/rng.dart';
import '../bridge_init.dart';
import '../invite/invite_builder.dart';
import '../organiser/plan_ops.dart';
import '../vault/sealed_event_store.dart';
import '../vault/vault.dart';
import '../vault/vault_idb.dart';

const _pass = 'correct horse battery';
// 2026-01-02 00:00 and 2026-01-03 00:00 UTC.
const _from = 1767312000;
const _until = 1767398400;

void _check(Map<String, Object> out, String name, bool ok) => out[name] = ok;

Future<void> main() async {
  final out = <String, Object>{};
  try {
    await initMeshkeepCore();
    final storage = IdbVaultStorage();
    final vault = Vault(
      storage: storage,
      rng: MkRng.seeded(seed: 0x5eed0219),
      random: Random(0x5eed021a),
    );
    final store = SealedEventStore(vault, storage);
    final plan = planFromInvite(
      createInvite(
        InviteDraft(
          eventName: 'Reading Half',
          validFrom: _from,
          validUntil: _until,
        ),
        MkRng.seeded(seed: 0x5eed021b),
      ),
      '00000000000000a1',
      _from,
    );
    if (!await vault.isSet) {
      out['phase'] = 'create';
      await vault.setUp(_pass);
      await store.put(plan);
      _check(out, 'created', await store.get(plan.planId) != null);
    } else {
      out['phase'] = 'reopen';
      var wrong = false;
      try {
        await vault.unlock('wrong passphrase');
      } on VaultException {
        wrong = true;
      }
      _check(out, 'wrongRefused', wrong && !vault.unlocked);
      await vault.unlock(_pass);
      final back = await store.get(plan.planId);
      _check(out, 'planPresent', back != null && back.invite == plan.invite);
      final raw = [
        for (final v in (await storage.all('plans')).values) ...v,
      ];
      final text = latin1.decode(raw);
      _check(out, 'sealedAtRest', raw.isNotEmpty && !text.contains('MESHKEEP'));
    }
  } catch (e, s) {
    out['error'] = '$e\n$s';
  }
  out['ok'] =
      !out.containsKey('error') && out.values.every((v) => v is! bool || v);
  globalContext['__mkSmoke'] = jsonEncode(out).toJS;
  runApp(const SizedBox.shrink());
}
