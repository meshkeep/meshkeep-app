// Meshkeep: the vault's bytes in IndexedDB, one object store keyed by
// "<bucket>/<key>". Writes complete when the transaction does.

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'vault_storage.dart';

const String _store = 'records';

class IdbVaultStorage implements VaultStorage {
  IdbVaultStorage([this.name = 'meshkeep-vault']);

  final String name;
  Future<web.IDBDatabase>? _db;

  Future<web.IDBDatabase> _open() => _db ??= () {
    final c = Completer<web.IDBDatabase>();
    final req = web.window.indexedDB.open(name, 1);
    req.onupgradeneeded = ((web.Event _) {
      (req.result as web.IDBDatabase).createObjectStore(_store);
    }).toJS;
    req.onsuccess = ((web.Event _) {
      c.complete(req.result as web.IDBDatabase);
    }).toJS;
    req.onerror = ((web.Event _) {
      c.completeError(StateError('IndexedDB did not open.'));
    }).toJS;
    return c.future;
  }();

  Future<JSAny?> _read(
    web.IDBRequest Function(web.IDBObjectStore s) make,
  ) async {
    final db = await _open();
    final tx = db.transaction(_store.toJS, 'readonly');
    final req = make(tx.objectStore(_store));
    final c = Completer<JSAny?>();
    req.onsuccess = ((web.Event _) => c.complete(req.result)).toJS;
    req.onerror = ((web.Event _) {
      c.completeError(StateError('IndexedDB read failed.'));
    }).toJS;
    return c.future;
  }

  Future<void> _write(void Function(web.IDBObjectStore s) act) async {
    final db = await _open();
    final tx = db.transaction(_store.toJS, 'readwrite');
    final c = Completer<void>();
    tx.oncomplete = ((web.Event _) => c.complete()).toJS;
    void fail(web.Event _) => c.isCompleted
        ? null
        : c.completeError(StateError('IndexedDB write failed.'));
    tx.onerror = fail.toJS;
    tx.onabort = fail.toJS;
    act(tx.objectStore(_store));
    return c.future;
  }

  static String _k(String bucket, String key) => '$bucket/$key';

  @override
  Future<Uint8List?> get(String bucket, String key) async {
    final r = await _read((s) => s.get(_k(bucket, key).toJS));
    return r == null ? null : (r as JSUint8Array).toDart;
  }

  @override
  Future<void> put(String bucket, String key, Uint8List value) =>
      _write((s) => s.put(value.toJS, _k(bucket, key).toJS));

  @override
  Future<void> delete(String bucket, String key) =>
      _write((s) => s.delete(_k(bucket, key).toJS));

  @override
  Future<void> batch(
    String bucket, {
    Map<String, Uint8List> puts = const {},
    Set<String> deletes = const {},
  }) => _write((s) {
    for (final k in deletes) {
      s.delete(_k(bucket, k).toJS);
    }
    for (final e in puts.entries) {
      s.put(e.value.toJS, _k(bucket, e.key).toJS);
    }
  });

  /// Walks a cursor over [range] in one readonly transaction, so keys and
  /// values always come from the same snapshot.
  Future<void> _scan(
    JSAny? range,
    void Function(web.IDBCursor c) each, {
    bool values = true,
  }) async {
    final db = await _open();
    final tx = db.transaction(_store.toJS, 'readonly');
    final s = tx.objectStore(_store);
    final req = values ? s.openCursor(range) : s.openKeyCursor(range);
    final c = Completer<void>();
    req.onsuccess = ((web.Event _) {
      final cur = req.result as web.IDBCursor?;
      if (cur == null) {
        c.complete();
        return;
      }
      each(cur);
      cur.continue_();
    }).toJS;
    req.onerror = ((web.Event _) {
      c.completeError(StateError('IndexedDB read failed.'));
    }).toJS;
    return c.future;
  }

  @override
  Future<Map<String, Uint8List>> all(String bucket) async {
    final p = '$bucket/';
    final out = <String, Uint8List>{};
    await _scan(web.IDBKeyRange.bound(p.toJS, '$p\uffff'.toJS), (c) {
      final k = (c.key! as JSString).toDart;
      out[k.substring(p.length)] =
          ((c as web.IDBCursorWithValue).value! as JSUint8Array).toDart;
    });
    return out;
  }

  @override
  Future<List<String>> buckets() async {
    final out = <String>{};
    await _scan(null, (c) {
      final k = (c.key! as JSString).toDart;
      out.add(k.substring(0, k.indexOf('/')));
    }, values: false);
    return out.toList();
  }

  @override
  Future<void> clear() => _write((s) => s.clear());
}
