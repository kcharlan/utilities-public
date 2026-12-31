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

  /// Run in the same isolated world as picker, generator and LinkRule.matcher.
  public static let linkPicker = #"""
    const anchorAt = (u,v) => {
      const e=document.elementFromPoint(u*innerWidth,v*innerHeight);
      return e && !e.matches('iframe,frame') && linkVisible(e) ? e.closest('a[href]') : null;
    };
    // Visible text can repeat a destination, including its private query.
    const shortLabel = e => (e?.innerText || e?.getAttribute('aria-label') || '')
      .replace(/\?[^\s]+/g,'').trim().replace(/\s+/g,' ').slice(0,140);
    const pickScope = picks => {
      const mains=linkFind(document,linkLandmarks.main), includes=e=>picks.every(a=>e.contains(a));
      const scope=[mains.length===1 && includes(mains[0]) ? 'main' : 'body'];
      if (picks.every(statusLink)) return scope;
      const root=linkScope(scope);
      let deepest=root;
      for (const kind of ['feed','list']) {
        const matches=linkFind(root,linkLandmarks[kind]);
        if (matches.length===1 && includes(matches[0]) && deepest.contains(matches[0]) &&
            !matches[0].parentElement.closest(linkRow)) {
          deepest=matches[0];
          scope[1]=kind;
        }
      }
      return scope;
    };
    const linkTemplate = (x,y) => {
      if (!x || !y || x.origin!==y.origin || x.path.length!==y.path.length) return null;
      const path=x.path.slice(), index=path.findIndex((p,i)=>p!==y.path[i]);
      if (index<0 || !path.every((p,i)=>i===index || p===y.path[i])) return null;
      const values=[path[index],y.path[index]];
      if (!values.every(v=>linkVariable(v,'slug'))) return null;
      const kind=values.every(v=>linkVariable(v,'digits')) ? 'digits' : 'slug';
      path[index]='';
      return {origin:x.origin,path,index,kind};
    };
    const linkPreview = (rule,result) => {
      const {entries,keys}=linkInventory(rule);
      result.matches=keys;
      result.watched=[];
      result.skipped=[];
      for (const {row,a,d,reason} of entries) {
        if (!reason) {
          result.watched.push(rectangle(rule.rows==='statusLinks' ? postTarget(a) : row));
          result.primary.push({id:handle(a),key:d.key});
        }
        else result.skipped.push([reason,d?.key,shortLabel(row)].filter(Boolean).join(' · '));
      }
      if (!keys.length) result.message='No matches. Repair selection or choose another example.';
      if (!rule.ignoreQuery && entries.some(e=>e.d?.query && !linkReason({...rule,ignoreQuery:true},e.d))) {
        const queryRule={...rule,ignoreQuery:true};
        const merged=linkInventory(queryRule);
        if (merged.keys.length<2) return;
        result.queryRule=queryRule;
        result.queryKeys=merged.keys;
        result.collisionKeys=merged.entries.filter(e=>e.reason==='Same destination counted once').map(e=>e.d.key).sort();
      }
    };
    const inspectLinks = (state,pick,hover,session) => {
      const result={examples:state.examples,rule:state.rule,matches:[],primary:[],watched:[],skipped:[],hover:[],candidates:[],
        queryKeys:[], collisionKeys:[], message:'Click the date or time on a post you want to follow.'};
      if (selectableLink(hover)) result.hover=rectangle(postTarget(hover) || hover);
      for (const a of document.querySelectorAll('a[href]')) {
        if (!selectableLink(a)) continue;
        const d=linkDestination(a);
        if (!d) continue;
        const context=outerRow(a) || a.parentElement;
        result.candidates.push({id:handle(a),session,key:d.key,label:shortLabel(a),context:shortLabel(context)});
      }
      const picks=state.examples.map(p=>{
        const a=node(p.id);
        if (!selectableLink(a) || linkDestination(a)?.key!==p.key)
          throw Error('Example changed. Start over and reselect.');
        return a;
      });
      if (!pick && state.rule) {
        linkPreview(state.rule,result);
        if (picks.length) {
          const entries=linkInventory(state.rule).entries;
          if (!picks.every(a=>entries.some(e=>e.a===a && linkRole(e.row,a,state.rule.rows)===state.rule.role && !linkReason(state.rule,e.d))))
            throw Error('Example is no longer primary. Start over and reselect.');
        }
        return result;
      }
      if (pick) {
        const a=pick.anchor;
        if (!selectableLink(a) || !linkDestination(a) || (pick.key && pick.key!==linkDestination(a).key))
          throw Error('Select a visible link in the top page.');
        picks.push(a);
      }
      if (!picks.length) return result;
      const scope=pickScope(picks), root=linkScope(scope);
      const outer=picks.map(outerRow);
      let rows,container=null,base=root;
      if (picks.every(statusLink)) {
        rows='statusLinks';
      } else if (outer.some(Boolean)) {
        rows=linkKind(outer.find(Boolean));
        if (outer.some(e=>!e || linkKind(e)!==rows)) throw Error('Choose entries of the same kind.');
      } else {
        rows='children';
        if (picks.length===1) {
          result.examples=[{id:handle(picks[0]),key:linkDestination(picks[0]).key}];
          result.message='Pick another example in a different row to identify the list.';
          return result;
        }
        base=picks[0].parentElement;
        while (base && !picks.every(a=>base.contains(a))) base=base.parentElement;
        if (!base || !root.contains(base)) throw Error('Choose two entries in one list.');
        if (base!==root) {
          container=generate(base).entry;
          if (!container) throw Error('No safe unique list container. Change list.');
        }
      }
      const all=linkRows(base,rows), selected=picks.map(a=>all.find(row=>row.contains(a)));
      if (selected.some(r=>!r) || new Set(selected).size!==picks.length)
        throw Error('Pick a different entry in the same list.');
      const role=linkRole(selected[0],picks[0],rows);
      for (const [i,a] of picks.entries()) {
        const primary=primaryLink(selected[i],role,rows);
        if (primary!==a || linkRole(selected[i],a,rows)!==role) {
          result.watched=primary ? [rectangle(primary)] : [];
          result.message=role==='timestamp' ? 'Choose the first visible timestamp. It must be linked.' :
            'Choose the first visible link in the row.';
          result.rejected=primary ? handle(primary) : 0;
          return result;
        }
      }
      const first=linkDestination(picks[0]), candidates=new Map(), queried=new Map();
      for (const row of all) {
        if (row===selected[0] || (selected.length>1 && !selected.includes(row))) continue;
        const a=primaryLink(row,role,rows);
        if (!a || linkRole(row,a,rows)!==role) continue;
        const second=linkDestination(a), template=linkTemplate(first,second);
        if (!template || (rows==='statusLinks' && template.index!==2)) continue;
        const bank=first.query || second.query ? queried : candidates;
        bank.set(JSON.stringify(template),template);
      }
      const choices=candidates.size ? candidates : queried;
      if (picks.length>1 && !choices.size) throw Error('Choose two destinations that differ in one path segment.');
      result.examples=picks.map(a=>({id:handle(a),key:linkDestination(a).key}));
      result.rule=null;
      if (choices.size!==1) {
        result.message=choices.size ? 'Multiple patterns fit. Pick another example from a different entry.' :
          'No unique pattern. Pick another example or change list.';
        return result;
      }
      const proposal={version:1,scope,rows,container,role,...choices.values().next().value,ignoreQuery:false};
      if (candidates.size) result.rule=proposal;
      linkPreview(proposal,result);
      if (result.rule && result.matches.length) result.message='Review the matching links, then choose Verify.';
      if (!result.rule) result.message='Review the destinations before ignoring query parameters.';
      return result;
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
