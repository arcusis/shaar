// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import InspectorScripts

enum LocalhostMockScript {
  static func install(origin: String, rules: [LocalhostMockRule], owner: UUID) throws -> String {
    let active = rules.filter { $0.enabled && $0.originScope == origin && $0.valid }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let json = String(decoding: try encoder.encode(active), as: UTF8.self)
    let patterns = String(
      decoding: try JSONEncoder().encode(active.map(\.expression)), as: UTF8.self)
    let script = #"""
      const rules = JSON.parse(\#(JavaScriptLiteral.string(json)));
      const patterns = \#(patterns).map(pattern => new RegExp(pattern));
      let hits = 0;
      const match = (url, method) => {
        if (!live) return;
        const index = rules.findIndex((r,i) =>
          (r.method === 'ANY' || r.method === method.toUpperCase()) && patterns[i].test(url));
        if (index < 0) return;
        hits++;
        return rules[index];
      };
      const delay = r => r.latencyMs + Math.floor(Math.random() * (r.jitterMs + 1));
      const body = r => [204,205,304].includes(r.statusCode) ? null :
        r.fault === 'truncatedBody' ? r.bodyJSON.slice(0, Math.floor(r.bodyJSON.length / 2)) : r.bodyJSON;
      hub.mock = (input, init) => {
        let rule, signal;
        try {
          const req = input instanceof Request ? input : null;
          const url = new URL(req ? req.url : input, document.baseURI);
          signal = init?.signal ?? req?.signal;
          rule = match(url.href, init?.method ?? req?.method ?? 'GET');
        } catch { return; }
        if (!rule) return;
        return new Promise((resolve,reject) => {
          let timer;
          const abort = () => {
            clearTimeout(timer);
            reject(signal.reason ?? new DOMException('Aborted','AbortError'));
          };
          if (signal?.aborted) return abort();
          signal?.addEventListener('abort',abort,{once:true});
          timer = setTimeout(() => {
            signal?.removeEventListener('abort',abort);
            if (rule.fault === 'networkError') return reject(new TypeError('Failed to fetch'));
            if (rule.fault === 'timeout') return reject(new DOMException('Timed out','TimeoutError'));
            try { resolve(new Response(body(rule), {status:rule.statusCode, headers:rule.headers})); }
            catch (error) { reject(error); }
          }, delay(rule));
        });
      };

      const proto = XMLHttpRequest.prototype, requests = new WeakMap();
      const cleanup = xhr => {
        const state = requests.get(xhr);
        if (!state) return;
        clearTimeout(state.timer);
        for (const key of state.keys) delete xhr[key];
        requests.delete(xhr);
      };
      wrap(proto,'open',original => function(method,url,async=true,...rest) {
        cleanup(this);
        const result = original.call(this,method,url,async,...rest);
        if (live) requests.set(this,{method,url:new URL(url,document.baseURI).href,async,keys:[]});
        return result;
      });
      wrap(proto,'abort',original => function() {
        const state = requests.get(this);
        if (!state?.pending) return original.call(this);
        clearTimeout(state.timer);
        state.finish('abort');
        if (requests.get(this) === state) cleanup(this);
      });
      wrap(proto,'send',original => function(...args) {
        const state = requests.get(this);
        if (!live || !state) return original.apply(this,args);
        if (state.pending || state.done) throw new DOMException('Already sent','InvalidStateError');
        const r = match(state.url,state.method);
        if (!r) return original.apply(this,args);
        const event = name => this.dispatchEvent(new ProgressEvent(name));
        const set = (key,value) => {
          Object.defineProperty(this,key,{configurable:true,value});
          state.keys.push(key);
        };
        state.pending = true;
        state.finish = kind => {
          if (!state.pending) return;
          state.pending = false;
          state.done = true;
          const ok = kind === 'load', text = ok ? body(r) ?? '' : '';
          const headers = new Headers(ok ? r.headers : {});
          set('status',ok ? r.statusCode : 0);
          set('statusText','');
          set('responseURL',ok ? state.url : '');
          set('getResponseHeader',name => headers.get(name));
          set('getAllResponseHeaders',() => Array.from(headers,([k,v]) => k+': '+v+'\r\n').join(''));
          let value = ok ? text : null;
          if (this.responseType === 'json') {
            try { value = JSON.parse(text); } catch { value = null; }
          } else if (ok && this.responseType === 'arraybuffer') value = new TextEncoder().encode(text).buffer;
          else if (ok && this.responseType === 'blob') value = new Blob([text]);
          set('responseText',text);
          set('response',value);
          set('readyState',4);
          event('readystatechange');
          event(kind);
          event('loadend');
        };
        const wait = delay(r), timedOut = this.timeout > 0 && wait >= this.timeout;
        const kind = timedOut || r.fault === 'timeout' ? 'timeout' :
          r.fault === 'networkError' ? 'error' : 'load';
        if (!state.async) return state.finish(kind);
        state.timer = setTimeout(() => state.finish(kind),timedOut ? this.timeout : wait);
        event('loadstart');
      });
      api.read = () => { const count = hits; hits = 0; return count; };
      """#
    return InspectorStreamScript.bootstrap(
      origin: origin, owner: owner, slot: "mock", script: script)
  }
}
