// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum InspectorStreamScript {
  // Both registrations share one fetch wrapper, so removing either one never restores
  // a stale wrapper over the other one or over a subsequent page-installed replacement.
  public static func bootstrap(origin: String, owner: UUID, slot: String, script: String) -> String
  {
    #"""
    (() => {
      if (globalThis !== top || location.origin !== \#(JavaScriptLiteral.string(origin))) return false;
      const key = '__shaarAPI_\#(owner.uuidString)', slot = '\#(slot)';
      let hub = globalThis[key];
      if (hub?.[slot+'API']) return true;
      if (!hub) {
        const original = globalThis.fetch;
        const fetch = function(...args) {
          const start = performance.now();
          const pending = hub.mock?.(...args) ?? original.apply(this,args);
          if (hub.stream) {
            const capture = hub.stream;
            pending.then(result => capture(result,start)).catch(() => {});
          }
          return pending;
        };
        hub = {release() {
          if (hub.mock || hub.stream) return;
          if (globalThis.fetch === fetch) globalThis.fetch = original;
          if (globalThis[key] === hub) delete globalThis[key];
        }};
        Object.defineProperty(globalThis,key,{configurable:true,value:hub});
        globalThis.fetch = fetch;
      }
      let live = true;
      const restores = [];
      const wrap = (obj,key,make) => {
        const original = obj[key], replacement = make(original);
        obj[key] = replacement;
        restores.push(() => { if (obj[key] === replacement) obj[key] = original; });
      };
      const api = {dispose() {
        if (!live) return;
        live = false;
        for (const restore of restores.reverse()) restore();
        delete hub[slot];
        delete hub[slot+'API'];
        hub.release();
      }};
      try {
        \#(script)
        hub[slot+'API'] = api;
        return true;
      } catch { api.dispose(); return false; }
    })()
    """#
  }

  public static func install(origin: String, owner: UUID) -> String {
    bootstrap(origin: origin, owner: owner, slot: "stream", script: capture)
  }

  private static let capture = #"""
    const queues = new Map(), encoder = new TextEncoder();
    const limit = 2 * 1024 * 1024;
    let sequence = 0;
    const startStream = (kind,url,start) => {
      const id = ++sequence;
      const queue = {frames:[],bytes:0,stop() {}};
      if (queues.size >= 12) {
        const oldest = queues.keys().next().value;
        queues.get(oldest).stop();
        queues.delete(oldest);
      }
      queues.set(id,queue);
      queue.push = (raw, sent=false) => {
        if (!live || !queues.has(id) || raw.length > limit) return;
        const size = encoder.encode(raw).length;
        if (size > limit) return;
        queue.frames.push({id,kind,url:url.slice(0,2048),ms:performance.now()-start,raw,sent,size});
        queue.bytes += size;
        while (queue.frames.length > 500 || queue.bytes > limit) queue.bytes -= queue.frames.shift().size;
      };
      return queue;
    };
    api.read = () => {
      const batch = [];
      let bytes = 0;
      // Drain a share of each queue so a busy socket cannot starve later streams.
      const share = 262144 / Math.max(1,queues.size);
      for (const queue of queues.values()) {
        bytes = 0;
        while (queue.frames.length && bytes < share) {
          const item = queue.frames.shift();
          queue.bytes -= item.size;
          batch.push(item);
          bytes += item.size + item.url.length + 128;
        }
      }
      return batch;
    };
    restores.push(() => { for (const queue of queues.values()) queue.stop(); queues.clear(); });

    hub.stream = async (response,start) => {
      if (!live || !response.body) return;
      const type = response.headers.get('content-type')?.split(';')[0].trim().toLowerCase();
      const sse = type === 'text/event-stream';
      if (!sse && type !== 'application/x-ndjson') return;
      const reader = response.clone().body.getReader();
      const decoder = new TextDecoder();
      const queue = startStream(sse ? 'SSE' : 'NDJSON',response.url,start);
      queue.stop = () => reader.cancel().catch(() => {});
      let pending = '', dropping = false, cr = false;
      const separator = sse ? '\n\n' : '\n';
      try {
        while (live) {
          const {value,done} = await reader.read();
          let text = decoder.decode(value,{stream:!done});
          if (cr && text.startsWith('\n')) text = text.slice(1);
          cr = text.endsWith('\r');
          pending += text.replace(/\r\n?/g,'\n');
          let end;
          while ((end = pending.indexOf(separator)) !== -1) {
            if (!dropping && end) queue.push(pending.slice(0,end));
            dropping = false;
            pending = pending.slice(end + separator.length);
          }
          if (pending.length > limit) { dropping = true; pending = pending.slice(-1); }
          if (done) { if (pending && !dropping) queue.push(pending); break; }
        }
      } finally { queue.stop = () => {}; reader.releaseLock(); }
    };

    const binary = (queue,data,sent) => {
      if (data.byteLength > 1500000) return;
      const bytes = ArrayBuffer.isView(data)
        ? new Uint8Array(data.buffer,data.byteOffset,data.byteLength) : new Uint8Array(data);
      let text = '';
      for (let i=0; i<bytes.length; i+=8192) text += String.fromCharCode(...bytes.subarray(i,i+8192));
      queue.push('base64:'+btoa(text),sent);
    };
    const message = (queue,data,sent) => {
      if (typeof data === 'string') queue.push(data,sent);
      else if (typeof Blob !== 'undefined' && data instanceof Blob) {
        if (data.size > 1500000 || queue.pending) return;
        queue.pending = true;
        data.arrayBuffer().then(value => binary(queue,value,sent)).catch(() => {})
          .finally(() => { queue.pending = false; });
      } else if (data instanceof ArrayBuffer || ArrayBuffer.isView(data)) binary(queue,data,sent);
    };
    for (const name of ['EventSource','WebSocket']) {
      if (typeof globalThis[name] !== 'function') continue;
      wrap(globalThis,name,original => new Proxy(original,{
        construct(target,args,ctor) {
          const start = performance.now(), socket = Reflect.construct(target,args,ctor);
          if (!live) return socket;
          const queue = startStream(name,socket.url,start);
          const onMessage = event => message(queue,event.data,false);
          const types = new Set(['message']);
          const add = socket.addEventListener, send = socket.send;
          add.call(socket,'message',onMessage);
          if (name === 'WebSocket') {
            socket.send = transmit;
          } else {
            socket.addEventListener = listen;
          }
          function transmit(data) {
            const result = send.call(this,data);
            message(queue,data,true);
            return result;
          }
          function listen(type,...rest) {
            if (this === socket && !types.has(type) && type !== 'open' && type !== 'error') {
              types.add(type);
              add.call(this,type,onMessage);
            }
            return add.call(this,type,...rest);
          }
          queue.stop = () => {
            for (const type of types) socket.removeEventListener(type,onMessage);
            if (socket.send === transmit) delete socket.send;
            if (socket.addEventListener === listen) delete socket.addEventListener;
          };
          return socket;
        }
      }));
    }
    """#
}
