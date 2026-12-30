// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A single evaluation per read or mutation. No handles, injected globals or connections
/// survive a request. All page-supplied names travel as JSON data.
public enum InspectorStorageCockpitScript {
  public static let pageSize = 50

  public struct Request: Encodable {
    public let operation: String
    public var name: String?
    public var store: String?
    public var offset: Int
    public var item: String?

    public init(
      operation: String,
      name: String? = nil,
      store: String? = nil,
      offset: Int = 0,
      item: String? = nil
    ) {
      self.operation = operation
      self.name = name
      self.store = store
      self.offset = offset
      self.item = item
    }
  }

  public static func expression(_ request: Request, origin: String, document: Double?) throws
    -> String
  {
    let encoder = JSONEncoder()
    let input = String(decoding: try encoder.encode(request), as: UTF8.self)
    let expected = String(decoding: try encoder.encode(origin), as: UTF8.self)
    let stamp = String(decoding: try encoder.encode(document), as: UTF8.self)
    return #"""
      (async (q, origin, stamp, limit) => {
        const document = performance.timeOrigin;
        if (location.origin !== origin || (stamp !== null && stamp !== document))
          return JSON.stringify({error:'changed'});
        const result = {document, names:[], workers:[], rows:[], more:false};
        const bounded = (s, n) => s.length <= n ? s : s.slice(0, n-1).replace(/[\uD800-\uDBFF]$/, '') + '…';
        function names(list) {
          result.limited = list.length > 200;
          for (const name of list.slice(0, 200)) {
            if (typeof name === 'string' && name.length <= 4096) result.names.push(name);
            else result.limited = true;
          }
        }

        // Bound traversal before serialization, including cycles and structured-clone types.
        function preview(value, size) {
          const seen = new WeakSet();
          let budget = size, nodes = 128;
          function visit(v, depth) {
            if (--nodes < 0 || budget <= 0 || depth > 6) return '…';
            if (typeof v === 'string') {
              const s = bounded(v, budget);
              budget -= s.length;
              return s;
            }
            if (typeof v === 'bigint') return String(v) + 'n';
            if (v === undefined) return 'undefined';
            if (!v || typeof v !== 'object') return v;
            if (seen.has(v)) return '…';
            seen.add(v);
            if (v instanceof Date) return v.toJSON();
            if (ArrayBuffer.isView(v) || v instanceof ArrayBuffer)
              return v.constructor.name + '(' + v.byteLength + ')';
            if (v instanceof Map || v instanceof Set) return v.constructor.name + '(' + v.size + ')';
            if (typeof Blob !== 'undefined' && v instanceof Blob) return 'Blob(' + v.size + ')';
            const out = Array.isArray(v) ? [] : Object.create(null);
            for (const key in v) {
              if (!Object.hasOwn(v, key)) continue;
              if (nodes <= 0 || key.length >= budget) {
                if (Array.isArray(out)) out.push('…'); else out['…'] = '…';
                break;
              }
              budget -= key.length;
              out[key] = visit(v[key], depth+1);
            }
            return out;
          }
          return bounded(JSON.stringify(visit(value, 0)), size);
        }

        function databaseRequest(request) {
          return new Promise((resolve, reject) => {
            let blocked = false;
            request.onblocked = () => { blocked = true; reject('blocked'); };
            // A vanished database must never be recreated by inspection.
            request.onupgradeneeded = () => request.transaction.abort();
            request.onerror = () => reject(request.error);
            request.onsuccess = () => {
              if (blocked) request.result?.close();
              else resolve(request.result);
            };
          });
        }
        async function readDatabase() {
          const db = await databaseRequest(indexedDB.open(q.name));
          try {
            if (q.operation === 'stores') return names(Array.from(db.objectStoreNames));
            const clear = q.operation === 'clearStore';
            await new Promise((resolve, reject) => {
              const tx = db.transaction(q.store, clear ? 'readwrite' : 'readonly');
              tx.oncomplete = () => resolve();
              tx.onabort = () => reject(tx.error);
              const store = tx.objectStore(q.store);
              if (clear) { store.clear(); return; }
              let skip = q.offset;
              const request = store.openCursor();
              request.onsuccess = () => {
                const cursor = request.result;
                if (!cursor) return;
                if (skip) { cursor.advance(skip); skip = 0; return; }
                if (result.rows.length === limit) { result.more = true; return; }
                try {
                  result.rows.push({key:preview(cursor.key, 512), preview:preview(cursor.value, 2048)});
                  cursor.continue();
                } catch (error) { reject(error); }
              };
            });
          } finally { db.close(); }
        }

        async function services() {
          const groups = await Promise.allSettled([
            (async () => names(await caches.keys()))(),
            (async () => {
              const registrations = await navigator.serviceWorker.getRegistrations();
              if (registrations.length > 200) result.workersLimited = true;
              for (const r of registrations.slice(0, 200)) {
                if (r.scope.length > 8192) { result.workersLimited = true; continue; }
                const worker = {scope:r.scope};
                for (const state of ['installing','waiting','active']) {
                  if (r[state]) worker[state] = bounded(r[state].scriptURL, 8192);
                }
                result.workers.push(worker);
              }
            })()
          ]);
          result.cachesUnavailable = groups[0].status === 'rejected';
          result.workersUnavailable = groups[1].status === 'rejected';
        }
        async function entries() {
          if (!await caches.has(q.name)) throw 'changed';
          const cache = await caches.open(q.name);
          const keys = await cache.keys();
          if (q.operation === 'deleteEntry') {
            const matches = keys.filter(k => k.url === q.item);
            if (matches.length !== 1 || !await cache.delete(matches[0])) throw 'changed';
            return;
          }
          const end = q.offset + limit;
          result.more = keys.length > end;
          result.rows = await Promise.all(keys.slice(q.offset, end).map(async request => {
            const response = await cache.match(request);
            if (!response) throw 'changed';
            let headers = request.method + ' · ' + response.status + ' ' + response.statusText;
            for (const [key, value] of response.headers) {
              if (headers.length >= 2048) break;
              headers += '\n' + key + ': ' + bounded(value, 2048);
            }
            const url = request.url;
            const unique = keys.findIndex(k => k.url === url) === keys.findLastIndex(k => k.url === url);
            return {key:bounded(url, 8192), preview:bounded(headers, 2048),
                    deletable:unique && url.length <= 8192};
          }));
        }

        // Try every category and every item even when a different operation fails.
        async function clearOrigin() {
          async function all(items, remove) {
            const outcomes = await Promise.allSettled(items.map(async item => remove(item)));
            if (outcomes.some(o => o.reason === 'blocked')) throw 'blocked';
            if (outcomes.some(o => o.status === 'rejected' || o.value === false)) throw 'partial';
          }
          await all([
            () => localStorage.clear(), () => sessionStorage.clear(),
            async () => all(await indexedDB.databases(), db => databaseRequest(indexedDB.deleteDatabase(db.name))),
            async () => all(await caches.keys(), name => caches.delete(name)),
            async () => all(await navigator.serviceWorker.getRegistrations(), r => r.unregister())
          ], operation => operation());
        }

        try {
          switch (q.operation) {
            case 'databases': names((await indexedDB.databases()).map(db => db.name)); break;
            case 'stores': case 'records': case 'clearStore': await readDatabase(); break;
            case 'deleteDatabase': await databaseRequest(indexedDB.deleteDatabase(q.name)); break;
            case 'services': await services(); break;
            case 'entries': case 'deleteEntry': await entries(); break;
            case 'deleteCache': if (!await caches.delete(q.name)) throw 'changed'; break;
            case 'update': case 'skipWaiting': case 'unregister': {
              const registrations = await navigator.serviceWorker.getRegistrations();
              const registration = registrations.find(r => r.scope === q.item);
              if (!registration) throw 'changed';
              if (q.operation === 'update') await registration.update();
              if (q.operation === 'unregister' && !await registration.unregister()) throw 'changed';
              if (q.operation === 'skipWaiting') {
                if (!registration.waiting) throw 'changed';
                registration.waiting.postMessage({type:'SKIP_WAITING'});
              }
              break;
            }
            case 'clearOrigin': await clearOrigin(); break;
            default: throw 'unknown';
          }
          const json = JSON.stringify(result);
          return json.length <= 1048576 ? json : JSON.stringify({error:'limit'});
        } catch (error) {
          return JSON.stringify({error:['changed','blocked','partial'].includes(error) ? error : 'failed'});
        }
      })(\#(input), \#(expected), \#(stamp), \#(pageSize))
      """#
  }
}
