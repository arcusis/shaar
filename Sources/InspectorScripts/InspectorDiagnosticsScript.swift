// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

public enum InspectorDiagnosticsScript {
  public static let install = #"""
    (()=>{
      if(window!==top||!/^https?:$/.test(location.protocol))return false;
      const owner='__SHAAR_DIAGNOSTICS_OWNER__';
      if(globalThis.__shaarBugReportV1?.owner===owner&&!globalThis.__shaarBugReportV1.stopped)return true;
      globalThis.__shaarBugReportV1?.dispose();
      let stopped=false;
      const startedAt=performance.timeOrigin+performance.now();
      const trim=(v,n=2048)=>String(v??'').slice(0,n);
      const resource=e=>({url:trim(e.name),start:e.startTime,duration:e.duration,transfer:e.transferSize||0,encoded:e.encodedBodySize||0,decoded:e.decodedBodySize||0,status:e.responseStatus||0,initiator:e.initiatorType||e.entryType});
      const tech=()=>{const rows=[],names=new Set();const add=(name,version,source)=>{if(names.has(name)||rows.length>=20)return;names.add(name);rows.push({name,version:typeof version==='string'?trim(version,64):null,source});};
        if(globalThis.React?.version)add('React',React.version,'Runtime version');if(globalThis.Vue?.version)add('Vue',Vue.version,'Runtime version');
        if(globalThis.__NEXT_DATA__)add('Next.js',null,'Page bootstrap data');if(globalThis.__NUXT__)add('Nuxt',null,'Page bootstrap data');
        if(globalThis.__svelte?.v instanceof Set)add('Svelte',[...__svelte.v].join(', '),'Runtime major-version marker');
        if(globalThis.jQuery?.fn?.jquery)add('jQuery',jQuery.fn.jquery,'Runtime version');
        const angular=document.querySelector('[ng-version]');if(angular)add('Angular',angular.getAttribute('ng-version'),'DOM version marker');
        const generator=document.querySelector('meta[name="generator"]')?.content;if(generator)add(trim(generator,100),null,'Claimed generator metadata');
        let scanned=0;for(const node of document.querySelectorAll('*')){if(++scanned>1500)break;const keys=Object.keys(node);if(keys.some(key=>key.startsWith('__reactFiber$')||key.startsWith('__reactContainer$')))add('React',null,'DOM runtime marker');const vue=node.__vueParentComponent;if(vue)add('Vue',vue.appContext?.app?.version,'Component runtime marker');if(node.__svelte_meta)add('Svelte',null,'Development source marker');}
        return rows;
      };
      const area=kind=>{if(!['local','session'].includes(kind))throw Error('Unknown storage area.');return kind==='local'?localStorage:sessionStorage;};
      const storage=kind=>{try{const store=area(kind),items=[];let limited=store.length>200;for(let i=0;i<Math.min(store.length,200);i++){const key=store.key(i);if(key===null)continue;if(key.length>4096){limited=true;continue;}const value=store.getItem(key)||'';items.push({key:trim(key,4096),preview:trim(value,256),length:value.length});}return {items,truncated:limited};}catch{return {error:'Storage is not available in this document.'};}};
      const readStorage=(kind,key)=>{try{const value=area(kind).getItem(key);if(value!==null&&value.length>262144)return {error:'Value exceeds the 256K-character editor limit.'};return {value};}catch{return {error:'Storage could not be read.'};}};
      const writeStorage=(kind,key,value)=>{try{if(typeof key!=='string'||key.length>4096||value!==null&&(typeof value!=='string'||value.length>262144))return {error:'Storage key or value exceeds the editor limit.'};const store=area(kind);if(value===null)store.removeItem(key);else store.setItem(key,value);return {ok:true};}catch{return {error:'Storage could not be changed; it may be restricted or full.'};}};
      const api={owner,get stopped(){return stopped;},tech,storage,readStorage,writeStorage,
        snapshot(){return {url:location.href,title:document.title,startedAt,timeOrigin:performance.timeOrigin,
          viewport:{width:innerWidth,height:innerHeight,devicePixelRatio,hidden:document.hidden},
          resources:[...performance.getEntriesByType('navigation'),...performance.getEntriesByType('resource')].slice(-1001).map(resource)};},
        dispose(){stopped=true;if(globalThis.__shaarBugReportV1===api)delete globalThis.__shaarBugReportV1;}};
      globalThis.__shaarBugReportV1=api;return true;
    })()
    """#
  public static func dispose(owner: String) -> String {
    let literal = JavaScriptLiteral.string(owner)
    // Vitals can already be disabled when the panel closes. Clean up any remaining
    // observers with their collector, without touching a newly opened panel.
    return """
      (()=>{
        const api=globalThis.__shaarBugReportV1;
        if(api?.owner===\(literal)){
          api.dispose();
          globalThis.__shaarPerformanceV1?.dispose();
        }
        return true;
      })()
      """
  }

}
