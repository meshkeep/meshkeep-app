// Meshkeep: event plans in the web build, sealed under the vault key.

import 'dart:convert';
import 'dart:typed_data';

import '../organiser/event_store.dart';
import '../organiser/plan.dart';
import 'vault.dart';
import 'vault_storage.dart';

const String _bucket = 'plans';

class SealedEventStore implements EventStore {
  SealedEventStore(this.vault, this.storage);

  final Vault vault;
  final VaultStorage storage;

  EventPlan? _read(Uint8List sealed) {
    try {
      final plain = vault.open(sealed);
      final j = jsonDecode(utf8.decode(plain));
      if (j is! Map) return null;
      return EventPlan.fromJson(Map<String, Object?>.from(j));
    } on VaultLocked {
      rethrow;
    } on Object {
      // A record that does not open or parse is skipped, as plan files are.
      return null;
    }
  }

  @override
  Future<List<EventPlan>> list() async {
    final out = <EventPlan>[];
    for (final v in (await storage.all(_bucket)).values) {
      final p = _read(v);
      if (p != null) out.add(p);
    }
    return out;
  }

  @override
  Future<EventPlan?> get(String planId) async {
    final v = await storage.get(_bucket, planId);
    return v == null ? null : _read(v);
  }

  @override
  Future<void> put(EventPlan plan) async {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(plan.toJson())));
    try {
      await storage.put(_bucket, plan.planId, vault.seal(plain));
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  @override
  Future<void> delete(String planId) => storage.delete(_bucket, planId);
}
