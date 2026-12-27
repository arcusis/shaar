// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

enum DeveloperRenderThrashScript {
  static let dispose = "globalThis.__shaarVitalsV1?.dispose(); true"
  static let sample = "globalThis.__shaarVitalsV1?.sample()"

  /// The bootstrap also runs before documentElement exists. Defer painting until the first
  /// native sample and never collect page text, selectors or component names.
  static func install(heatmap: Bool) -> String {
    #"""
    (() => {
      if (window !== top || !/^https?:$/.test(location.protocol)) return false;
      const enabled = \#(heatmap);
      if (globalThis.__shaarVitalsV1) return globalThis.__shaarVitalsV1.configure(enabled);
      const observers = [], interactions = new Map(), hot = new Map();
      let lcp = null, cls = null, shifts = 0, tasks = null, session = 0, first = 0, last = 0;
      let minID = Infinity, maxID = 0;
      function observe(type, receive, options = {}) {
        if (!globalThis.PerformanceObserver?.supportedEntryTypes.includes(type)) return false;
        const observer = new PerformanceObserver(list => {
          for (const entry of list.getEntries()) receive(entry);
        });
        observer.observe({type, buffered: true, ...options});
        observers.push(observer);
        return true;
      }
      if (observe('longtask', () => tasks++)) tasks = 0;
      observe('largest-contentful-paint', e => { lcp = e.startTime; });
      if (observe('layout-shift', e => {
        if (e.hadRecentInput) return;
        shifts++;
        if (!session || e.startTime - last >= 1000 || e.startTime - first >= 5000) {
          session = 0;
          first = e.startTime;
        }
        last = e.startTime;
        session += e.value;
        cls = Math.max(cls, session);
      })) cls = 0;
      observe('event', e => {
        if (!e.interactionId) return;
        minID = Math.min(minID, e.interactionId);
        maxID = Math.max(maxID, e.interactionId);
        interactions.set(e.interactionId, Math.max(interactions.get(e.interactionId) || 0, e.duration));
        if (interactions.size > 200) {
          let shortest = Infinity, key;
          for (const [id, duration] of interactions) {
            if (duration < shortest) { shortest = duration; key = id; }
          }
          interactions.delete(key);
        }
      }, {durationThreshold: 16});

      let heat = false, layer = null, restore = null, mutations = 0, commits = 0;
      function mark(node) {
        if (!heat || !node) return;
        const element = node.nodeType === 1 ? node : node.parentElement;
        if (element && (hot.size < 128 || hot.has(element))) {
          hot.set(element, (hot.get(element) || 0) + 1);
        }
      }
      const changes = new MutationObserver(records => {
        for (const record of records) {
          if (record.target === layer || record.addedNodes[0] === layer ||
              record.removedNodes[0] === layer) continue;
          mutations++;
          mark(record.target);
        }
      });
      changes.observe(document, {subtree:true, attributes:true, childList:true, characterData:true});
      observers.push(changes);

      // React DevTools may arrive after the bootstrap. Preserve the hook's receiver and result.
      function attach() {
        if (restore || !heat) return;
        try {
          const hook = globalThis.__REACT_DEVTOOLS_GLOBAL_HOOK__;
          const original = hook?.onCommitFiberRoot;
          if (typeof original !== 'function') return;
          function wrapped(...args) {
            if (heat) {
              commits++;
              try { mark(args[1]?.containerInfo); } catch {}
            }
            return Reflect.apply(original, this, args);
          }
          hook.onCommitFiberRoot = wrapped;
          restore = () => {
            if (hook.onCommitFiberRoot === wrapped) hook.onCommitFiberRoot = original;
          };
        } catch {}
      }
      function configure(value) {
        heat = value;
        if (heat) attach();
        else {
          try { restore?.(); } catch {}
          restore = null;
          layer?.remove();
          layer = null;
          hot.clear();
        }
        return true;
      }
      function paint(seconds) {
        if (!heat || !document.documentElement) return;
        attach();
        if (!layer && !hot.size) return;
        if (!layer) {
          layer = document.createElement('canvas');
          layer.setAttribute('aria-hidden', 'true');
          layer.style.cssText = 'position:fixed!important;inset:0!important;pointer-events:none!important;z-index:2147483647!important;width:100vw!important;height:100vh!important';
        }
        if (!layer.isConnected) document.documentElement.appendChild(layer);
        if (layer.width !== innerWidth) layer.width = innerWidth;
        if (layer.height !== innerHeight) layer.height = innerHeight;
        const ctx = layer.getContext('2d');
        if (!ctx) return;
        ctx.clearRect(0, 0, innerWidth, innerHeight);
        for (const [element, count] of hot) {
          if (!element.isConnected || count < 2) continue;
          const box = element.getBoundingClientRect();
          ctx.fillStyle = count / seconds >= 20 ? '#ff3b304d' : '#ff950033';
          ctx.fillRect(box.x, box.y, box.width, box.height);
        }
      }
      let frames = 0, since = performance.now(), raf;
      function tick() { frames++; raf = requestAnimationFrame(tick); }
      raf = requestAnimationFrame(tick);
      function sample() {
        const now = performance.now(), seconds = (now - since) / 1000;
        const sorted = [...interactions.values()].sort((a,b) => b - a);
        const count = performance.interactionCount ?? ((maxID - minID) / 7 + 1);
        const inp = sorted.length ? sorted[Math.min(sorted.length - 1, Math.floor(count / 50))] : null;
        const ready = seconds >= 0.25 && !document.hidden;
        const result = {timeOrigin:performance.timeOrigin, lcp, cls, inp, tasks, commits,
          shifts:cls === null ? null : shifts, fps:ready ? frames / seconds : null,
          mutations:ready ? Math.round(mutations / seconds) : null};
        if (ready) paint(seconds);
        hot.clear();
        frames = mutations = commits = 0;
        since = now;
        return result;
      }
      function dispose() {
        removeEventListener('pagehide', dispose);
        for (const observer of observers) observer.disconnect();
        cancelAnimationFrame(raf);
        configure(false);
        delete globalThis.__shaarVitalsV1;
      }
      globalThis.__shaarVitalsV1 = {configure, sample, dispose};
      addEventListener('pagehide', dispose);
      return configure(enabled);
    })()
    """#
  }
}
