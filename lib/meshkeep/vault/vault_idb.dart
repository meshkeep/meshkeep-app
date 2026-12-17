// Meshkeep: the browser's IndexedDB under the vault. Other builds have none.

export 'vault_idb_stub.dart' if (dart.library.js_interop) 'vault_idb_web.dart';
