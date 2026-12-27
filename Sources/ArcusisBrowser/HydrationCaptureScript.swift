// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Each registration has its own slot. Never replace or tear down another inspector's hooks.
enum HydrationCaptureScript {
  static func key(_ owner: UUID) -> String { "globalThis['__shaarTimeline_\(owner.uuidString)']" }

  static func install(_ owner: UUID, preDocument: Bool) -> String {
    #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol)) return false;
      if (\#(key(owner))) return true;
      const early = \#(preDocument) && document.readyState === 'loading';
      const clock = performance.now.bind(performance), start = clock();
      const queue = [], observers = [], seen = new WeakSet(), abort = new AbortController();
      const push = (kind, time = clock(), value = 0, request = 0) => {
        if (time < start || !Number.isFinite(time)) return;
        if (queue.length >= 512) queue.shift();
        queue.push({kind, time:time/1000, value, request});
      };
      for (const name of ['click','keydown','submit']) {
        addEventListener(name, () => push(name), {capture:true, signal:abort.signal});
      }
      addEventListener('error', e => {
        if (e.target !== window) push('networkError');
      }, {capture:true, signal:abort.signal});

      // Preserve the initial parser observations by element position, even if the framework
      // later replaces the nodes. Do not retain DOM nodes, forms or executable markup.
      const markers = new Map(), fields = ['class','id','style','title','lang','dir','role',
        'aria-label','aria-expanded','hidden','data-theme'];
      const eligible = node => node && !node.closest(
        'script,style,template,noscript,input,textarea,select,option,[contenteditable]');
      const read = node => {
        const data = {tag:node.localName.slice(0,64)};
        for (const field of fields) {
          const value = node.getAttribute(field);
          if (value !== null) data[field] = value.slice(0,160);
        }
        if (!node.childElementCount) data.text = (node.textContent || '').slice(0,240);
        return data;
      };
      const remember = node => {
        if (!document.body || !document.body.contains(node) || !eligible(node)) return;
        const path = [];
        for (let n = node; n !== document.body; n = n.parentElement) {
          if (!n.parentElement || path.length >= 32) return;
          const index = Array.prototype.indexOf.call(n.parentElement.children,n);
          if (index < 0 || index > 10000) return;
          path.unshift(index);
        }
        const key = path.join('.');
        const prior = markers.get(key);
        if (!prior) markers.set(key,{path, data:read(node)});
        else if (prior.data.text === '' && !node.childElementCount)
          prior.data.text = read(node).text;
      };
      if (early) {
        const parser = new MutationObserver(records => {
          for (const record of records) {
            for (const added of record.addedNodes) {
              if (markers.size >= 256) { parser.disconnect(); return; }
              if (added.nodeType === 1) remember(added);
              if (added.nodeType === 3 && added.parentElement) remember(added.parentElement);
            }
          }
        });
        parser.observe(document,{childList:true,subtree:true});
        observers.push(parser);
        document.addEventListener('readystatechange', () => parser.disconnect(),
          {once:true, signal:abort.signal});
      }
      const escape = value => value.replaceAll('&','&amp;').replaceAll('<','&lt;')
        .replaceAll('>','&gt;').replaceAll('"','&quot;');
      const html = (data, field) => {
        if (!data) return '';
        const tag = escape(data.tag);
        if (field === 'text') return '<'+tag+'>'+escape(data.text || '')+'</'+tag+'>';
        const attr = field !== 'tag' && data[field] !== undefined
          ? ' '+field+'="'+escape(data[field])+'"' : '';
        return '<'+tag+attr+'>';
      };
      const compare = () => {
        const rows = [];
        for (const {path,data} of markers.values()) {
          let node = document.body;
          for (const index of path) node = node?.children[index];
          if (node && !eligible(node)) continue;
          const client = node && read(node);
          for (const field of (!client || client.tag !== data.tag ? ['tag'] : [...fields,'text'])) {
            if (field === 'text' && (!Object.hasOwn(data,'text') || !Object.hasOwn(client,'text'))) continue;
            if (data[field] !== client?.[field]) {
              rows.push({path,field,server:html(data,field),client:html(client,field)});
              if (rows.length === 24) { markers.clear(); return rows; }
            }
          }
        }
        markers.clear();
        return rows;
      };

      let serial = 0;
      const request = (from,to,failed,status) => {
        const id = ++serial;
        push('networkStart',from,0,id);
        push(failed || status >= 400 ? 'networkError' : 'networkEnd',to,status || 0,id);
      };
      for (const type of ['longtask','layout-shift','event','resource']) {
        if (!globalThis.PerformanceObserver?.supportedEntryTypes.includes(type)) continue;
        const observer = new PerformanceObserver(list => {
          for (const e of list.getEntries()) {
            if (type === 'longtask') push('longTask',e.startTime,e.duration);
            if (type === 'layout-shift' && !e.hadRecentInput) push('cls',e.startTime,e.value);
            if (type === 'event' && e.interactionId && e.duration >= 200)
              push('slowInteraction',e.startTime,e.duration);
            if (type === 'resource' && !['fetch','xmlhttprequest'].includes(e.initiatorType))
              request(e.startTime,e.responseEnd,false,e.responseStatus);
          }
        });
        observer.observe({type});
        observers.push(observer);
      }
      \#(key(owner)) = {
        compare,
        drain() {
          // The existing page diagnostics keep stable row identities in their shallow snapshots.
          // Do not wrap console/fetch a second time or pass URLs, headers or key values to Swift.
          const snapshot = globalThis.__shaarBugReportV1?.snapshot();
          const warnings = [];
          for (const row of snapshot?.console || []) {
            if (seen.has(row)) continue;
            seen.add(row);
            const time = row.time-performance.timeOrigin;
            if (time < start) continue;
            const error = ['error','unhandledrejection'].includes(row.level);
            push(error ? 'exception' : 'console', time);
            if ((error || row.level === 'warn') && /hydrat|react|server/i.test(row.message))
              warnings.push(row.message.slice(0,4096));
          }
          for (const row of snapshot?.network || []) {
            if (seen.has(row)) continue;
            seen.add(row);
            if (row.end >= start) request(row.start,row.end,!!row.error || !row.status,row.status);
          }
          return {early,now:clock()/1000,events:queue.splice(0),warnings:warnings.slice(-16),
            width:innerWidth,height:innerHeight,dpr:devicePixelRatio,x:scrollX,y:scrollY};
        },
        dispose() {
          abort.abort();
          for (const observer of observers) observer.disconnect();
          markers.clear();
          queue.length = 0;
          delete \#(key(owner));
        }
      };
      return true;
    })()
    """#
  }

  static func dispose(_ owner: UUID) -> String { "\(key(owner))?.dispose(); true" }
}
