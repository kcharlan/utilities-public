import Foundation

extension RegionRules {
  // Evaluated only in the isolated client world. A document navigation drops all handles.
  public static let picker = #"""
    const registry = window.__tripwirePicker ??= {next:1, ids:new WeakMap(), nodes:new Map()};
    const handle = e => {
      if (!registry.ids.has(e)) {
        const id = registry.next++;
        registry.ids.set(e,id);
        registry.nodes.set(id,new WeakRef(e));
      }
      return registry.ids.get(e);
    };
    const lineage = e => {
      const frames = [];
      for (let d=e.ownerDocument; d!==document;) {
        const f=d.defaultView?.frameElement;
        if (!f || f.contentDocument!==d || !f.isConnected) throw Error('Frame detached. Reselect.');
        frames.unshift(f);
        d=f.ownerDocument;
      }
      return frames;
    };
    const node = id => {
      const e=registry.nodes.get(id)?.deref();
      if (!e?.isConnected) throw Error('Element detached. Reselect.');
      lineage(e);
      return e;
    };
    const geometry = f => {
      const view=f.ownerDocument.defaultView;
      for (let p=f;p;p=p.parentElement) {
        const style=view.getComputedStyle(p), m=style.transform==='none' ? new DOMMatrixReadOnly() : new DOMMatrixReadOnly(style.transform);
        if (!m.is2D || m.b || m.c || m.a<=0 || m.d<=0 || style.rotate!=='none')
          throw Error('Cannot pick inside rotated or skewed frames.');
      }
      const r=f.getBoundingClientRect(), sx=r.width/f.offsetWidth, sy=r.height/f.offsetHeight;
      return {x:r.left+f.clientLeft*sx, y:r.top+f.clientTop*sy, sx, sy};
    };
    const rectangle = e => {
      let {left,top,right,bottom}=e.getBoundingClientRect();
      for (let v=e.ownerDocument.defaultView, child=e;;) {
        // Intersect in this document's coordinates before crossing the frame border.
        for (let p=child.parentElement;p;p=p.parentElement) {
          // The viewport below clips the scrolling element. Its box moves with the document.
          if (p===v.document.scrollingElement) continue;
          const style=v.getComputedStyle(p);
          if (style.overflowX==='visible' && style.overflowY==='visible') continue;
          const r=p.getBoundingClientRect();
          if (style.overflowX!=='visible') {
            const sx=p.offsetWidth ? r.width/p.offsetWidth : 1;
            const x=r.left+p.clientLeft*sx;
            left=Math.max(left,x); right=Math.min(right,x+p.clientWidth*sx);
          }
          if (style.overflowY!=='visible') {
            const sy=p.offsetHeight ? r.height/p.offsetHeight : 1;
            const y=r.top+p.clientTop*sy;
            top=Math.max(top,y); bottom=Math.min(bottom,y+p.clientHeight*sy);
          }
        }
        left=Math.max(left,0); top=Math.max(top,0);
        right=Math.min(right,v.innerWidth); bottom=Math.min(bottom,v.innerHeight);
        if (right<=left || bottom<=top) return [];
        if (v===window) break;
        const f=v.frameElement, {x,y,sx,sy}=geometry(f);
        left=x+sx*left; right=x+sx*right; top=y+sy*top; bottom=y+sy*bottom;
        child=f;
        v=f.ownerDocument.defaultView;
      }
      return [left/innerWidth,top/innerHeight,(right-left)/innerWidth,(bottom-top)/innerHeight];
    };
    const hit = (u,v,parentFrame) => {
      let d=document, x=u*innerWidth, y=v*innerHeight, container=null;
      for (;;) {
        const e=d.elementFromPoint(x,y);
        if (!e) throw Error('No element here.');
        if (e.localName!=='iframe') return parentFrame && container ? container : e;
        if (!e.contentDocument?.body) return e;
        let box;
        try { box=geometry(e); } catch (error) { if (parentFrame) return e; throw error; }
        container=e;
        x=(x-box.x)/box.sx; y=(y-box.y)/box.sy;
        if (x<0 || y<0 || x>=e.clientWidth || y>=e.clientHeight) return e;
        d=e.contentDocument;
      }
    };
    """#

  public static let generator = #"""
    const choose = e => {
      const d=e.ownerDocument, safe=t => /^[a-zA-Z_-]{1,64}$/.test(t);
      const order=(a,b) => a.length-b.length || (a<b?-1:a>b?1:0);
      const parts=n => {
        const tag=CSS.escape(n.localName), r=signature(n).role, choices=[];
        if (safe(n.id)) choices.push('#'+CSS.escape(n.id));
        if (rules.roles.includes(r)) choices.push(tag+'[role="'+r+'" i]');
        for (const c of [...n.classList].sort())
          if (safe(c) && !/^(active|selected|hover|focus|disabled|hidden)$/i.test(c))
            choices.push(tag+'.'+CSS.escape(c));
        return choices;
      };
      const exact=s => {
        const a=d.querySelectorAll(s);
        return a.length===1 && a[0]===e;
      };
      const own=parts(e);
      if (own[0]?.startsWith('#') && exact(own[0])) return own[0];
      const direct=own.sort(order).find(exact);
      if (direct) return direct;
      // Keep only the shortest path for each identical set of candidate nodes.
      let paths=[''];
      for (let n=e;n;n=n.parentElement) {
        const next=new Map(), unique=[];
        for (const part of [...parts(n),CSS.escape(n.localName)]) {
          for (const tail of paths) {
            const path=part+(tail?' > '+tail:'');
            const matches=[...d.querySelectorAll(path)];
            if (!matches.includes(e)) continue;
            if (matches.length===1) { unique.push(path); continue; }
            const key=matches.map(handle).join(',');
            if (!next.has(key) || order(path,next.get(key))<0) next.set(key,path);
          }
        }
        if (unique.length) return unique.sort(order)[0];
        paths=[...next.values()];
      }
      return null;
    };
    const generate = e => {
      if (!e || !shown(e,0)) throw Error('No visible parent to select.');
      const frames=lineage(e), endpoints=[...frames,e];
      const signatures=endpoints.map(signature), selectors=endpoints.map(choose);
      const safe=selectors.every(Boolean) && !signatures.some(s=>s.role==='unsupported');
      return {id:handle(e), parent:e.parentElement?handle(e.parentElement):0,
        entry:safe?{frames:selectors.slice(0,-1),selector:selectors.at(-1),signatures,global:false}:null};
    };
    """#

  public static let evidence = #"""
    const pathKey = d => d===document ? [] : lineage(d.body).map(f =>
      [[...f.ownerDocument.querySelectorAll('iframe')].indexOf(f),signature(f)]);
    const coverage=rules.exclusions.map(()=>[]), active=rules.exclusions.map(()=>false);
    for (const {i,d,matches} of exclusionNodes) {
      const path=pathKey(d);
      const byRegion=new Map();
      for (const [k,r] of roots.entries()) {
        if (r.ownerDocument!==d) continue;
        const hits=matches.filter(e=>r.contains(e)).map(e=>{
          const visible=shown(e,0);
          active[i] ||= visible;
          return JSON.stringify([signature(e),visible]);
        });
        byRegion.set(indices[k],hits.sort());
      }
      if (!byRegion.size) byRegion.set(-1,[]);
      for (const [index,hits] of byRegion)
        coverage[i].push(JSON.stringify([index,path,hits]));
    }
    const evidence={
      watches:watchNodes.map(({root,frames})=>JSON.stringify([...frames,root].map(signature))),
      exclusions:coverage.map(rows=>JSON.stringify(rows.sort())),active
    };
    """#

  public static let handles = #"""
    const handles = [
      ...watchNodes.slice(0,rules.watches.length).map(({root})=>handle(root)),
      ...rules.exclusions.map((row,i)=>{
        const found=exclusionNodes.filter(n=>n.i===i).flatMap(n=>n.matches);
        return found.length===1 ? handle(found[0]) : 0;
      })
    ];
    """#
}
