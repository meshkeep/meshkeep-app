# Web build: sealed storage

The web build keeps every Meshkeep secret in IndexedDB, sealed under a console passphrase ([web console, secrets](https://github.com/meshkeep/meshkeep-spec/blob/main/docs/web-console.md#secrets)). Native builds are unchanged.

- `lib/meshkeep/vault/vault.dart`: the data key. First use draws 32 random bytes and stores them sealed under the passphrase (`MKPL`, bridge `seal_plan`). Unlocking opens it, once per tab. `lock()` forgets it. Records are sealed with the bridge's `seal_with_key` (`MKSK`, fresh nonce per write) and opened with `open_with_key`.
- `vault_storage.dart`: the byte store. `vault_idb_web.dart` is IndexedDB; `MemVaultStorage` is the fake the tests use.
- `sealed_event_store.dart`: the organiser's `EventStore` for the web. `sealed_session_store.dart`: the member side's invite, results log, records and history.
- `vault_screen.dart`: the passphrase screen and the gate `main.dart` puts around the app on the web. "Forgot passphrase" clears all of the origin's Meshkeep storage after a confirmation.
- `Lock` is in the Organiser app bar. A closed tab forgets the key.

Tests: `test/meshkeep/vault_test.dart` (fake storage, fixed seeds, the real core) and, in CI, `lib/meshkeep/web/vault_smoke_main.dart` in headless Chrome: set the passphrase, store a plan, reload, unlock, find it.

Not covered: upstream's own storage of ordinary MeshCore channels.

Lock stops the channel runner first, then forgets the key, and drops the organiser's plans from memory; unlock starts the runner again. The app is behind the gate while locked, so open screens and their navigation are dropped: they could not read or write anything without the key. "Forgot passphrase" also resets the joined channel and the plans held in memory.
