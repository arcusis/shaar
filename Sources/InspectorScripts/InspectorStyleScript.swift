// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

public enum InspectorStyleScript {
  public static let install = #"""
    (()=>{
      const inspect=globalThis.__shaarInspectorV2;if(!inspect)return false;
      globalThis.__shaarInspectorStyles?.stop();
      const listeners=new Set(),documents=new WeakMap();let lastMeasure=null,stopped=false;
      const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
      svg.style.cssText='position:fixed;inset:0;width:100%;height:100%;pointer-events:none;overflow:hidden;';inspect.addOverlay(svg);
      const live=node=>{try{return !!(node?.isConnected&&node.ownerDocument.defaultView?.document===node.ownerDocument);}catch{return false;}};
      const selected=id=>{const state=inspect.read();const node=inspect.element();return state.selection?.id===id&&state.selection.locked&&live(node)?node:null;};
      const rect=node=>{const r=node.getBoundingClientRect();let x=r.x,y=r.y,w=r.width,h=r.height;
        for(let win=node.ownerDocument.defaultView;win!==window;){const f=win.frameElement;if(!f)break;const b=f.getBoundingClientRect(),sx=b.width/(f.offsetWidth||b.width||1),sy=b.height/(f.offsetHeight||b.height||1);x=b.left+(x+f.clientLeft)*sx;y=b.top+(y+f.clientTop)*sy;w*=sx;h*=sy;win=f.ownerDocument.defaultView;}return {x,y,w,h};};
      const hit=(win,x,y,depth=0)=>{const el=win.document.elementFromPoint(x,y);if(el?.localName==='iframe'&&depth<8){try{const f=el.getBoundingClientRect(),child=el.contentWindow;void child.document;return hit(child,(x-f.x)/(f.width/(el.offsetWidth||f.width||1))-el.clientLeft,(y-f.y)/(f.height/(el.offsetHeight||f.height||1))-el.clientTop,depth+1)||el;}catch{}}return el;};
      const line=(x1,y1,x2,y2)=>{const el=document.createElementNS(svg.namespaceURI,'line');for(const [k,v] of Object.entries({x1,y1,x2,y2,stroke:'#ed4b82','stroke-width':1}))el.setAttribute(k,v);svg.append(el);
        const width=Math.max(0,Math.hypot(x2-x1,y2-y1)),text=document.createElementNS(svg.namespaceURI,'text');text.textContent=Math.round(width*100)/100+' px';text.setAttribute('x',(x1+x2)/2+4);text.setAttribute('y',(y1+y2)/2-4);text.setAttribute('fill','#ed4b82');text.setAttribute('stroke','Canvas');text.setAttribute('stroke-width','3');text.setAttribute('paint-order','stroke');text.style.font='11px ui-monospace,monospace';svg.append(text);return width;};
      const clear=()=>{svg.replaceChildren();lastMeasure=null;};
      const measure=e=>{if(!e.altKey){clear();return;}const state=inspect.read(),current=inspect.element();if(!state.selection?.locked||!live(current))return;
        const doc=e.view?.document||e.target?.ownerDocument||document;let x=e.clientX,y=e.clientY;
        for(let win=doc.defaultView;win&&win!==window;){const f=win.frameElement;if(!f)break;const b=f.getBoundingClientRect();x=b.x+(x+f.clientLeft)*b.width/(f.offsetWidth||b.width||1);y=b.y+(y+f.clientTop)*b.height/(f.offsetHeight||b.height||1);win=f.ownerDocument.defaultView;}
        const other=hit(window,x,y);if(!live(other)||other===current){clear();return;}
        const a=rect(current),b=rect(other);clear();const outline=document.createElementNS(svg.namespaceURI,'rect');for(const [k,v] of Object.entries({x:b.x,y:b.y,width:b.w,height:b.h,fill:'none',stroke:'#ed4b82','stroke-dasharray':'3 2'}))outline.setAttribute(k,v);svg.append(outline);
        const ax=a.x+a.w/2,ay=a.y+a.h/2,bx=b.x+b.w/2,by=b.y+b.h/2;
        const horizontal=a.x+a.w<=b.x?[a.x+a.w,b.x]:b.x+b.w<=a.x?[b.x+b.w,a.x]:[a.x,b.x];
        const vertical=a.y+a.h<=b.y?[a.y+a.h,b.y]:b.y+b.h<=a.y?[b.y+b.h,a.y]:[a.y,b.y];
        const dx=line(horizontal[0],Math.max(4,Math.min(ay,by)),horizontal[1],Math.max(4,Math.min(ay,by))),dy=line(Math.max(4,Math.min(ax,bx)),vertical[0],Math.max(4,Math.min(ax,bx)),vertical[1]);lastMeasure={horizontal:dx,vertical:dy};
      };
      const release=e=>{if(e.key==='Alt'||!e.altKey)clear();};
      const scan=()=>{const liveWindows=new Set();const visit=(win,depth=0)=>{if(depth>8||liveWindows.size>=128)return;try{const doc=win.document;liveWindows.add(win);if(!listeners.has(win)||documents.get(win)!==doc){listeners.add(win);documents.set(win,doc);win.addEventListener('pointermove',measure,true);win.addEventListener('keyup',release,true);win.addEventListener('blur',clear);win.addEventListener('load',scan,true);}for(let i=0;i<win.frames.length;i++)visit(win.frames[i],depth+1);}catch{}};visit(window);
        for(const win of listeners){if(!liveWindows.has(win)){try{win.removeEventListener('pointermove',measure,true);win.removeEventListener('keyup',release,true);win.removeEventListener('blur',clear);win.removeEventListener('load',scan,true);}catch{}listeners.delete(win);}}};scan();
      // Keep the first declaration block even when its individual undo steps roll off.
      let sessions=new WeakMap();
      const session=node=>{
        if(!sessions.has(node))sessions.set(node,{history:[],muted:[],blocks:new Map()});
        return sessions.get(node);
      };
      const current=()=>{const id=inspect.read().selection?.id;return id&&selected(id);};
      const conflict={error:'Page styles changed after this edit. Undo would overwrite them.'};
      const read=target=>target.getAttribute?target.getAttribute('style'):target.style.cssText;
      const restore=(target,text)=>{
        if(!target.getAttribute)target.style.cssText=text;
        else if(text===null)target.removeAttribute('style');
        else target.setAttribute('style',text);
      };
      const unchanged=block=>{
        const {target,sheet,selector}=block;
        if(target.getAttribute?!live(target):!target.parentStyleSheet||target.selectorText!==selector)return false;
        if(sheet&&(!sheet.ownerNode?.isConnected||![...sheet.cssRules].includes(target)))return false;
        return read(target)===block.latest;
      };
      const remember=(state,target,before,change)=>{
        const {history,blocks}=state,after=read(target);
        let block=blocks.get(target);
        if(!block){
          block={target,before,selector:target.selectorText||'element.style',sheet:change.sheet,properties:new Set()};
          blocks.set(target,block);
        }
        if(change.property)block.properties.add(change.property);
        block.latest=after;
        history.push({...change,block,before,after});
        if(history.length>50)history.shift();
      };
      const declaration=(style,name)=>{
        const value=style.getPropertyValue(name);
        return value+(value&&style.getPropertyPriority(name)?' !important':'');
      };
      const diff=()=>{
        const node=current(),rows=[];if(stopped||!node)return rows;
        const start=document.createElement('i').style,end=document.createElement('i').style;
        for(const {before,latest,selector,properties} of session(node).blocks.values()){
          if(before===latest)continue;
          start.cssText=before||'';end.cssText=latest||'';
          for(const property of properties){
            const before=declaration(start,property),after=declaration(end,property);
            if(before!==after)rows.push({selector,property,before,after,kind:!before?'added':!after?'removed':'changed'});
          }
        }
        return rows;
      };
      const stop=()=>{stopped=true;clear();svg.remove();sessions=new WeakMap();for(const win of listeners){try{win.removeEventListener('pointermove',measure,true);win.removeEventListener('keyup',release,true);win.removeEventListener('blur',clear);win.removeEventListener('load',scan,true);}catch{}}listeners.clear();};inspect.onStop(stop);
      const rememberMuted=(muted,row)=>{const index=muted.findIndex(item=>item.property===row.property&&!!item.inline===!!row.inline&&(row.inline||item.selector===row.selector));if(index>=0)muted[index]=row;else muted.push(row);};
      const findMuted=(muted,selector,property,matchText,inline)=>{if(inline)return muted.find(item=>item.inline&&item.property===property)||null;const exact=muted.find(item=>!item.inline&&item.selector===selector&&item.property===property&&item.matchText===matchText);if(exact)return exact;const loose=muted.filter(item=>!item.inline&&item.selector===selector&&item.property===property);return loose.length===1?loose[0]:null;};
      const propertyName=value=>typeof value==='string'&&value.length>0&&value.length<=128&&/^--[\w-]+$|^-?[a-z][\w-]*$/i.test(value);
      const declarationError=(property,value,priority)=>{
        if(!propertyName(property)||typeof value!=='string'||value.length>4096||value.includes('\0')||!['','important'].includes(priority))return {error:'Invalid CSS declaration.'};
        if(value&&!CSS.supports(property,value))return {error:'Chromium does not support this CSS value.'};
        return null;
      };
      const normalized=text=>{const scratch=document.createElement('i').style;scratch.cssText=String(text||'');return scratch.cssText;};
      const eachSheet=visit=>{const seen=new Set();const walk=(sheet,depth=0)=>{if(!sheet||depth>16||seen.has(sheet))return;seen.add(sheet);let rows;try{rows=sheet.cssRules;}catch{return;}
        for(const rule of rows){visit(rule);if(rule.styleSheet)walk(rule.styleSheet,depth+1);else if(rule.cssRules)walk(rule,depth+1);}};
        for(const win of listeners){try{const doc=win.document;for(let i=0;i<Math.min(128,doc.styleSheets.length);i++)walk(doc.styleSheets[i]);const adopted=doc.adoptedStyleSheets||[];for(let i=0;i<Math.min(32,adopted.length);i++)walk(adopted[i]);}catch{}}};
      const findRule=(selector,matchText)=>{if(typeof selector!=='string'||selector.length>2048||typeof matchText!=='string'||matchText.length>65536)return null;const wanted=normalized(matchText);const found=[];
        eachSheet(rule=>{if(found.length>1||!rule.selectorText||!rule.style)return;if(rule.selectorText===selector&&normalized(rule.style.cssText)===wanted)found.push(rule);});
        return found.length===1?found[0]:null;};
      const apply=(node,target,property,value,priority,track)=>{
        const state=session(node),block=state.blocks.get(target);
        if(block&&!unchanged(block))return conflict;
        if(!property.startsWith('--'))property=property.toLowerCase();
        const before=read(target);
        if(value)target.style.setProperty(property,value,priority);else target.style.removeProperty(property);
        if(before!==read(target))remember(state,target,before,{property,track,kind:target===node?'inline':'rule',rule:target===node?null:target});
        return {ok:true,depth:state.history.length,matchText:target.style.cssText};
      };
      const edit=(id,property,value,priority,track)=>{const node=selected(id);if(stopped||!node)return {error:'Lock an element before editing.'};
        return declarationError(property,value,priority)||apply(node,node,property,value,priority,track);};
      const editRule=(id,selector,matchText,property,value,priority,previous,track)=>{const node=selected(id);if(stopped||!node)return {error:'Lock an element before editing.'};
        const rejected=declarationError(property,value,priority);if(rejected)return rejected;
        const rename=typeof previous==='string'&&previous.length>0&&previous!==property;
        if(rename&&!propertyName(previous))return {error:'Invalid CSS declaration.'};
        const rule=findRule(selector,matchText);if(!rule)return {error:'This rule cannot be edited from the page.'};
        if(rename){const removed=apply(node,rule,previous,'','');if(!removed.ok)return removed;}
        return apply(node,rule,property,value,priority,track);};
      const addRule=(id,selector)=>{const node=selected(id);if(stopped||!node)return {error:'Lock an element before editing.'};
        if(typeof selector!=='string'||selector.length<1||selector.length>512||/[{};]|\/\*|\*\//.test(selector))return {error:'Invalid selector.'};
        let style=document.getElementById('shaar-inspector-rules');
        if(!style){style=document.createElement('style');style.id='shaar-inspector-rules';(document.head||document.documentElement).append(style);}
        const sheet=style.sheet;if(!sheet)return {error:'This rule cannot be edited from the page.'};
        let index;try{index=sheet.insertRule(selector+'{}',sheet.cssRules.length);}catch{return {error:'Invalid selector.'};}
        remember(session(node),sheet.cssRules[index],'',{kind:'insert',sheet});return {ok:true,depth:session(node).history.length};};
      const dropMuted=(muted,inline,selector,property)=>{const index=muted.findIndex(item=>item.property===property&&!!item.inline===inline&&(inline||item.selector===selector));if(index>=0)muted.splice(index,1);};
      const finishToggle=(muted,change)=>{if(change.track?.action==='mute')dropMuted(muted,change.kind==='inline',change.rule?.selectorText,change.property);
        else if(change.track?.action==='unmute')rememberMuted(muted,change.kind==='inline'?{inline:true,property:change.property,value:change.track.value,priority:change.track.priority}:{selector:change.rule.selectorText,property:change.property,value:change.track.value,priority:change.track.priority,matchText:change.rule.style.cssText});};
      const setEnabled=(id,selector,matchText,property,enabled)=>{
        if(!propertyName(property))return {error:'Invalid CSS declaration.'};
        const node=selected(id);if(stopped||!node)return {error:'Lock an element before editing.'};
        const {muted}=session(node);
        if(selector==='element.style'){
          if(enabled){const row=findMuted(muted,selector,property,matchText,true);if(!row)return {error:'This rule cannot be edited from the page.'};
            const result=edit(id,property,row.value,row.priority,{action:'unmute',value:row.value,priority:row.priority});if(result.ok)dropMuted(muted,true,'',property);return result;}
          const value=node.style.getPropertyValue(property),priority=node.style.getPropertyPriority(property);
          if(!value)return {error:'This rule cannot be edited from the page.'};
          const result=edit(id,property,'','',{action:'mute'});if(result.ok)rememberMuted(muted,{inline:true,property,value,priority});return result;}
        if(enabled){const row=findMuted(muted,selector,property,matchText,false);if(!row)return {error:'This rule cannot be edited from the page.'};
          const result=editRule(id,selector,row.matchText||matchText,property,row.value,row.priority,'',{action:'unmute',value:row.value,priority:row.priority});
          if(result.ok)dropMuted(muted,false,selector,property);return result;}
        const rule=findRule(selector,matchText);if(!rule)return {error:'This rule cannot be edited from the page.'};
        const value=rule.style.getPropertyValue(property),priority=rule.style.getPropertyPriority(property);
        if(!value)return {error:'This rule cannot be edited from the page.'};
        const result=editRule(id,selector,matchText,property,'','','',{action:'mute'});
        if(result.ok)rememberMuted(muted,{selector,property,value,priority,matchText:result.matchText});return result;};
      const removeInserted=({sheet,target})=>sheet.deleteRule([...sheet.cssRules].indexOf(target));
      const undo=(id=inspect.read().selection?.id)=>{
        const node=selected(id);if(stopped||!node)return {error:'Lock an element before editing.'};
        const {history,muted,blocks}=session(node),change=history.at(-1);
        if(!change)return {error:'No edits to undo.'};
        const {block,before,after}=change;
        if(block.latest!==after||!unchanged(block))return conflict;
        if(change.kind==='insert'){removeInserted(block);blocks.delete(block.target);}
        else{
          restore(block.target,before);block.latest=before;finishToggle(muted,change);
          if(!block.sheet&&before===block.before&&!history.slice(0,-1).some(item=>item.block===block))blocks.delete(block.target);
        }
        history.pop();return {ok:true,depth:history.length};
      };
      const revert=(id=inspect.read().selection?.id)=>{
        const node=selected(id);if(stopped||!node)return {error:'Lock an element before editing.'};
        const {blocks}=session(node);
        // Preflight every block before writing any of them. An index can now refer to a different rule.
        for(const block of blocks.values())if(!unchanged(block))return conflict;
        for(const block of blocks.values()){
          if(block.sheet)removeInserted(block);else restore(block.target,block.before);
        }
        sessions.delete(node);return {ok:true,depth:0};
      };
      const sourceFor=(selector,text)=>{const scratch=document.createElement('i').style;scratch.cssText=text;const normalized=scratch.cssText;if(!normalized)return null;
        const matches=new Set(),seen=new Set();let visited=0;
        const rules=(sheet,url,depth=0)=>{if(depth>16||seen.has(sheet)||visited>=12000)return;seen.add(sheet);let rows;try{rows=sheet.cssRules;}catch{return;}
          for(const rule of rows){if(++visited>12000)break;if(rule.selectorText===selector&&rule.style?.cssText===normalized)matches.add(url);
            if(rule.styleSheet)rules(rule.styleSheet,rule.styleSheet.href||url,depth+1);
            else if(rule.cssRules)rules(rule,url,depth+1);
          }};
        for(const win of listeners){try{const doc=win.document;for(let i=0;i<Math.min(128,doc.styleSheets.length);i++){const sheet=doc.styleSheets[i];rules(sheet,sheet.href||(sheet.ownerNode?.localName==='style'?doc.URL+'#style-'+(i+1):''));}}catch{}}
        return matches.size===1?[...matches][0]||null:null;};
      globalThis.__shaarInspectorStyles={sourceFor,stop,edit,editRule,addRule,setEnabled,undo,diff,revert,undoDepth:()=>sessions.get(current())?.history.length||0,
        mutedRows:()=>(sessions.get(current())?.muted||[]).map(row=>({selector:row.inline?'element.style':row.selector,property:row.property,value:row.value+(row.priority==='important'?' !important':''),matchText:row.matchText||''})),
        measurement:()=>lastMeasure,
        clip:id=>{const node=selected(id);if(!node)return null;const r=rect(node);return {x:r.x+scrollX,y:r.y+scrollY,width:r.w,height:r.h,scale:2,devicePixelRatio};},
        sources:()=>{const out=[];let size=0;const seen=new Set();const visit=(doc,depth=0)=>{if(depth>8||seen.has(doc)||seen.size>=128)return;seen.add(doc);
          for(let i=0;i<Math.min(128,doc.styleSheets.length)&&out.length<128;i++){const sheet=doc.styleSheets[i],text=sheet.ownerNode?.localName==='style'?sheet.ownerNode.textContent:null;if(text&&text.length<=2097152&&size+text.length<=8388608){size+=text.length;out.push({text,url:doc.URL+'#style-'+(i+1)});}}
          for(const frame of doc.querySelectorAll('iframe')){try{if(frame.contentDocument)visit(frame.contentDocument,depth+1);}catch{}}};visit(document);return out;}};
      return true;
    })()
    """#
}
