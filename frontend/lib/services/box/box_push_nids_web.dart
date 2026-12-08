import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// IndexedDB shared with the push service worker. Names must match
/// `DEEPLINK_DB` / `DEEPLINK_STORE` / `BOX_NIDS_KEY` / `BOX_WAKE_KEY` /
/// `NOTIFIER_CODE_KEY` in `web/web-push-sw.js` (the open below is
/// `pending_deep_link_web.dart`'s).
const String _dbName = 'fireplace-push';
const String _storeName = 'kv';
const String _nidsKey = 'box-nids';
const String _wakeKey = 'box-wake';
const String _codeKey = 'notifier-code';

/// Replaces the worker's nid → chat table (`{ <nid>: <chat id> }`).
Future<void> writeBoxPushNids(Map<String, int> table) async {
  final db = await _openDb();
  if (db == null) return;
  try {
    await _done(
      db
          .transaction(_storeName.toJS, 'readwrite')
          .objectStore(_storeName)
          .put(table.jsify(), _nidsKey.toJS),
    );
  } finally {
    db.close();
  }
}

/// Removes the table and the worker's wake-up counts: another account must
/// not be shown this one's chats (logout, account switch).
Future<void> clearBoxPushNids() async {
  final db = await _openDb();
  if (db == null) return;
  try {
    final store = db
        .transaction(_storeName.toJS, 'readwrite')
        .objectStore(_storeName);
    await _done(store.delete(_nidsKey.toJS));
    await _done(store.delete(_wakeKey.toJS));
  } on Object {
    // Nothing to remove, or the store is gone: the next write replaces it.
  } finally {
    db.close();
  }
}

/// Takes the `notifier_challenge` code the worker kept (`keepNotifierCode`):
/// the code, when it came (ms since the epoch), the endpoint it was pushed
/// to, and how many pages, and visible ones, the worker saw then. The read
/// removes it. Null when there is none or it cannot be read.
Future<({String code, int at, String endpoint, int clients, int visible})?>
takeKeptNotifierCode() async {
  final db = await _openDb();
  if (db == null) return null;
  try {
    // Usually empty, and asked every second while a code is awaited: a
    // read-only look first.
    final peek = db
        .transaction(_storeName.toJS, 'readonly')
        .objectStore(_storeName)
        .get(_codeKey.toJS);
    await _done(peek);
    if (peek.result == null) return null;
    // Both requests before any await: the transaction closes at the first
    // idle moment, and the worker may write a newer code in between.
    final store = db
        .transaction(_storeName.toJS, 'readwrite')
        .objectStore(_storeName);
    final get = store.get(_codeKey.toJS);
    await _done(store.delete(_codeKey.toJS));
    return switch (get.result.dartify()) {
      {
        'code': final String code,
        'at': final num at,
        'endpoint': final String endpoint,
        'clients': final num clients,
        'visible': final num visible,
      } =>
        (
          code: code,
          at: at.toInt(),
          endpoint: endpoint,
          clients: clients.toInt(),
          visible: visible.toInt(),
        ),
      _ => null,
    };
  } on Object {
    return null;
  } finally {
    db.close();
  }
}

Future<web.IDBDatabase?> _openDb() {
  final completer = Completer<web.IDBDatabase?>();
  try {
    final request = web.window.indexedDB.open(_dbName, 1);
    request
      ..onupgradeneeded = ((web.Event _) {
        try {
          final db = request.result as web.IDBDatabase?;
          if (db != null && !db.objectStoreNames.contains(_storeName)) {
            db.createObjectStore(_storeName);
          }
        } on Object {
          // Reported by the open failing.
        }
      }).toJS
      ..onsuccess = ((web.Event _) {
        completer.complete(request.result as web.IDBDatabase?);
      }).toJS
      ..onerror = ((web.Event _) {
        completer.complete(null);
      }).toJS;
  } on Object {
    return Future.value();
  }
  return completer.future;
}

/// Completes when [request] ends, either way (a failed write is retried by
/// the next trigger; a failed delete is retried by the next logout).
Future<void> _done(web.IDBRequest request) {
  final completer = Completer<void>();
  request
    ..onsuccess = ((web.Event _) => completer.complete()).toJS
    ..onerror = ((web.Event _) => completer.complete()).toJS;
  return completer.future;
}
