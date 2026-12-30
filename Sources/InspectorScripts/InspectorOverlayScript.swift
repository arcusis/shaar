// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

public enum InspectorOverlayScript {
  // The existing picker owns the closed shadow root and tears it down on stop.
  public static let install = #"""
    (()=>{
      const api=globalThis.__shaarInspectorV2;
      if(!api)return false;
      if(globalThis.__shaarVisuals?.api===api)return true;
      const layers=new Map(), abort=new AbortController();
      const svg=(tag,attrs,parent)=>{
        const node=document.createElementNS('http://www.w3.org/2000/svg',tag);
        for(const [key,value] of Object.entries(attrs))node.setAttribute(key,String(value));
        parent.append(node);return node;
      };
      const label=(parent,x,y,value,color='#b91c1c')=>{
        const w=14+String(value).length*7;
        x=Math.max(w/2,Math.min(innerWidth-w/2,x));
        y=Math.max(10,Math.min(innerHeight-10,y));
        svg('rect',{x:x-w/2,y:y-9,width:w,height:18,rx:5,fill:color},parent);
        const text=svg('text',{x,y:y+4,'text-anchor':'middle',fill:'white',
          direction:'ltr','font-family':'monospace','font-size':12},parent);
        text.textContent=value;
      };
      const box=(root,r,color='#ef233c')=>svg('rect',{x:r.x,y:r.y,width:r.w,height:r.h,
        stroke:color,'stroke-width':2,fill:'none'},root);
      const selector=el=>(el.localName+(el.id?'#'+CSS.escape(el.id):
        Array.from(el.classList).slice(0,2).map(c=>'.'+CSS.escape(c)).join(''))).slice(0,256);
      const visible=el=>el.getClientRects().length && getComputedStyle(el).visibility==='visible';
      const scan=(layer)=>{
        const {kind,items}=layer, width=document.documentElement.clientWidth;
        const all=document.getElementsByTagName('*');
        layer.limited=all.length>5000;
        const radios=new Map();
        for(let i=0;i<Math.min(5000,all.length);i++){
          const el=all[i];
          if(el.hasAttribute('data-shaar-inspector'))continue;
          if(kind==='overflow'){
            const r=el.getBoundingClientRect();
            const x=r.left+scrollX;
            if(x>=0 && x+r.width<=width || !r.width || !visible(el))continue;
            let clipped=false;
            for(let p=el.parentElement;p&&p!==document.documentElement;p=p.parentElement){
              if(getComputedStyle(p).overflowX!=='visible'){clipped=true;break;}
            }
            if(!clipped&&getComputedStyle(el).position!=='fixed')items.push({el});
            if(items.length===101)break;
          }else{
            let tab=el.tabIndex;
            if(tab<0 && el.isContentEditable && !el.parentElement?.isContentEditable && !el.hasAttribute('tabindex'))tab=0;
            if(!(tab>=0)||el.matches(':disabled')||el.closest('[inert]')||!visible(el))continue;
            const modal=el.closest('dialog:modal,[aria-modal="true" i]');
            const trap=!!el.closest('[aria-hidden="true" i],[data-focus-guard],[data-focus-trap]') ||
              !!modal && modal.querySelectorAll('button,input,select,textarea,a[href],[tabindex]').length<=1;
            const item={el,tab,trap};
            if(el.type==='radio'&&el.name){
              const group=el.form||document;
              if(!radios.has(group))radios.set(group,new Map());
              const names=radios.get(group),previous=names.get(el.name);
              if(previous&&!el.checked)continue;
              if(previous)items.splice(items.indexOf(previous),1);
              names.set(el.name,item);
            }
            items.push(item);
          }
        }
        if(kind==='focus')items.sort((a,b)=>(a.tab||Infinity)-(b.tab||Infinity));
        if(items.length>100){layer.limited=true;items.length=100;}
      };
      const stacking=layer=>{
        const target=api.element();
        if(!target)return;
        for(let el=target.parentElement;el&&layer.items.length<100;el=el.parentElement){
          const s=getComputedStyle(el);
          const reason=s.transform!=='none'?'transform':Number(s.opacity)<1?'opacity':
            s.isolation==='isolate'?'isolation':s.filter!=='none'?'filter':
            ['fixed','sticky'].includes(s.position)?s.position:
            s.position!=='static'&&s.zIndex!=='auto'?'z-index':null;
          if(reason)layer.items.push({el,reason});
        }
      };
      let pointer=null,option=false,frame=0,rulerFrame=0;
      const measure=layer=>{
        const start=api.element();
        if(!option||!pointer||!start?.isConnected||!api.read().selection?.locked)return;
        const hovered=document.elementFromPoint(pointer.x,pointer.y);
        if(!hovered||hovered===start)return;
        const a=api.rectFor(start),b=api.rectFor(hovered),root=layer.root;
        box(root,a);box(root,b);
        // Dimension each pair of corresponding edges on its own line. The
        // dashed extensions keep the origin visible for disjoint rectangles.
        const left=Math.max(28,Math.min(a.x,b.x)-24),right=Math.min(innerWidth-28,Math.max(a.x+a.w,b.x+b.w)+24);
        const top=Math.max(12,Math.min(a.y,b.y)-16),bottom=Math.min(innerHeight-12,Math.max(a.y+a.h,b.y+b.h)+16);
        const edges=[[left,a.y,left,b.y],[a.x+a.w,top,b.x+b.w,top],
          [right,a.y+a.h,right,b.y+b.h],[a.x,bottom,b.x,bottom]];
        const guide=(x1,y1,x2,y2)=>svg('line',{x1,y1,x2,y2,stroke:'#ef233c','stroke-dasharray':'3 2'},root);
        for(const r of [a,b]){
          guide(left,r.y,r.x,r.y);guide(r.x+r.w,top,r.x+r.w,r.y);
          guide(right,r.y+r.h,r.x+r.w,r.y+r.h);guide(r.x,bottom,r.x,r.y+r.h);
        }
        const values=edges.map(([x1,y1,x2,y2])=>{
          svg('line',{x1,y1,x2,y2,stroke:'#ef233c','stroke-width':1.5},root);
          return Math.round(Math.hypot(x1-x2,y1-y2))+'px';
        });
        edges.forEach(([x1,y1,x2,y2],i)=>label(root,(x1+x2)/2,(y1+y2)/2,values[i]));
        layer.rows.push({selector:selector(hovered),detail:values.join('  ')});
      };
      const paint=layer=>{
        const {kind,root,items}=layer;
        layer.rows=[];root.replaceChildren();
        if(kind==='distance'){measure(layer);return;}
        if(kind==='stack'){
          items.length=0;
          layer.target=api.read().selection?.locked?api.element():null;
          if(layer.target)stacking(layer);
        }
        const path=kind==='focus'?svg('path',{stroke:'#4263eb','stroke-width':2,fill:'none',
          'stroke-dasharray':'5 3'},root):null;
        let d='';
        for(const item of items){
          const {el,tab,reason}=item;
          if(!el.isConnected)continue;
          const r=api.rectFor(el),row={selector:selector(el),detail:''};
          if(kind==='overflow'){
            const x=r.x+scrollX;
            const extra=Math.ceil(Math.max(-x,x+r.w-document.documentElement.clientWidth));
            if(extra<=0)continue;
            row.detail='+'+extra+'px';box(root,r);
            if(r.y+r.h>=0&&r.y<innerHeight)label(root,x<0?r.x+28:r.x+r.w-28,r.y+10,row.detail);
          }else if(kind==='stack'){
            row.detail=reason;box(root,r,'#d97706');
            label(root,r.x+50,r.y+10,reason,'#92400e');
          }else{
            const n=layer.rows.length+1,x=r.x+r.w/2,y=r.y+r.h/2;
            row.trap=item.trap||!!item.ignored;
            row.detail=String(n)+(tab>0?' · tabIndex='+tab:'');
            d+=(d?' L':'M')+x+' '+y;
            if(y>=0&&y<innerHeight&&x>=0&&x<innerWidth)
              label(root,x,y,String(n)+(row.trap||tab>0?'!':''),row.trap||tab>0?'#b91c1c':'#2842af');
          }
          layer.rows.push(row);
        }
        if(path)path.setAttribute('d',d);
      };
      const refresh=()=>{
        if(!frame)frame=requestAnimationFrame(()=>{frame=0;for(const layer of layers.values())paint(layer);});
      };
      const listen=(name,handler)=>window.addEventListener(name,handler,{signal:abort.signal,capture:true,passive:true});
      listen('scroll',refresh);listen('resize',refresh);
      const ruler=()=>{if(layers.has('distance'))paint(layers.get('distance'));};
      listen('pointermove',e=>{
        if(!layers.has('distance'))return;
        pointer={x:e.clientX,y:e.clientY};
        if(!option&&!e.altKey)return;
        option=e.altKey;
        if(!rulerFrame)rulerFrame=requestAnimationFrame(()=>{rulerFrame=0;ruler();});
      });
      listen('keydown',e=>{if(e.key==='Alt'){option=true;ruler();}});
      listen('keyup',e=>{if(!e.altKey){option=false;ruler();}});
      listen('blur',()=>{option=false;ruler();});
      listen('pointerout',e=>{if(!e.relatedTarget){pointer=null;ruler();}});
      // Observe cancelled Tab navigation without moving focus or consuming keys.
      listen('keydown',e=>{
        const layer=layers.get('focus');
        if(e.key!=='Tab'||!layer)return;
        const from=document.activeElement;
        requestAnimationFrame(()=>{
          if(layers.get('focus')!==layer||!e.defaultPrevented||document.activeElement!==from)return;
          const item=layer.items.find(item=>item.el===from);
          if(item){item.trap=true;paint(layer);}
        });
      });
      const report=()=>{
        const stack=layers.get('stack');
        if(stack&&stack.target!==(api.read().selection?.locked?api.element():null))paint(stack);
        return Array.from(layers.values(),({kind,rows,limited})=>({kind,rows,limited}));
      };
      const set=(kind,on)=>{
        layers.get(kind)?.root.remove();layers.delete(kind);
        if(on){
          const root=document.createElementNS('http://www.w3.org/2000/svg','svg');
          root.style.cssText='position:fixed;inset:0;width:100%;height:100%;pointer-events:none;overflow:hidden';
          root.setAttribute('aria-hidden','true');
          const layer={kind,root,items:[],limited:false};
          if(kind==='overflow'||kind==='focus')scan(layer);
          paint(layer);api.addOverlay(root);layers.set(kind,layer);
        }
        return report();
      };
      const focusNodes=()=>layers.get('focus')?.items.map(item=>item.el)||[];
      const mark=indices=>{
        const layer=layers.get('focus');
        if(layer){for(const i of indices)if(layer.items[i])layer.items[i].ignored=true;paint(layer);}
        return report();
      };
      api.onStop(()=>{
        abort.abort();cancelAnimationFrame(frame);cancelAnimationFrame(rulerFrame);
        for(const layer of layers.values())layer.root.remove();
        layers.clear();if(globalThis.__shaarVisuals?.api===api)delete globalThis.__shaarVisuals;
      });
      globalThis.__shaarVisuals={api,set,report,focusNodes,mark};
      return true;
    })()
    """#
}
