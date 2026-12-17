import 'vault_storage.dart';

/// Not available outside the browser.
class IdbVaultStorage extends MemVaultStorage {
  IdbVaultStorage() {
    throw UnsupportedError('IndexedDB is only in the web build.');
  }
}
