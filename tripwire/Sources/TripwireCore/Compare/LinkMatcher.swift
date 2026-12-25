import Foundation

extension RegionRules {
  func linkCapture(_ rule: LinkRule, search: Bool, validate: String) -> String {
    """
    {
      \(LinkRule.matcher)
      const rule = \(rule.argument);
      const {keys,container,entries} = linkInventory(rule);
      if (!keys.length) return {...auth, missingLink:'matches',
        regionError:'No matching links. Check sign-in or repair selection.'};
      if (keys.length > \(LinkRule.maximumKeys)) throw Error('More than 500 matching links. Choose a narrower list.');
      const encoder = new TextEncoder();
      if (keys.some(key => encoder.encode(key).length > \(LinkRule.maximumBytes)))
        throw Error('Matching link exceeds 4096 bytes. Choose another list.');
      \(validate)
      const value = {...auth, readable:true, keys, url:location.href};
      if (\(search)) value.listText = container.innerText;
      if (encoder.encode(JSON.stringify(value)).length > 16 * 1024 * 1024) return {overflow:true};
      return value;
    }
    """
  }
}

extension LinkRule {
  public var argument: String { String(decoding: try! JSONEncoder().encode(self), as: UTF8.self) }

  /// Used inside RegionRules.script, where visibility, uniqueness and signature
  /// checks have the same meaning for the interactive and unattended documents.
  public static let matcher = #"""
    const linkLandmarks = {
      main:'main,[role="main" i]', feed:'[role="feed" i]', list:'ol,ul,[role="list" i]'
    };
    const linkRow = 'article,li,[role="article" i],[role="listitem" i]';
    const linkQuote = 'blockquote,[role="blockquote" i]';
    const linkNested = [linkRow,linkLandmarks.list,linkQuote].join(',');
    const linkKind = e => e.matches('article,[role="article" i]') ? 'article' : 'listitem';
    const linkVisible = e => e?.isConnected && e.ownerDocument===document && shown(e,0);
    const linkFind = (root, selector) => [...root.querySelectorAll(selector)].filter(linkVisible);
    const requiredLinkScope = (matches,step) => {
      const label='Repair selection: '+step;
      if (!matches.length) throw Object.assign(Error(label+' is missing.'),{missingLink:step});
      return unique(matches,label);
    };
    const linkScope = scope => {
      let root=document;
      for (const kind of scope) {
        root=requiredLinkScope(kind==='body' ? [document.body] : linkFind(root,linkLandmarks[kind]),kind);
      }
      return root;
    };
    const linkContainer = rule => {
      const scope=linkScope(rule.scope);
      if (!rule.container) return scope;
      const label='Repair selection: list container';
      const container=requiredLinkScope(document.querySelectorAll(rule.container.selector),'list container');
      verify(container,rule.container,0,label);
      if (scope===container || !scope.contains(container)) throw Error(label+' moved.');
      return container;
    };
    const linkRows = (root,kind) => {
      if (kind==='children') return [...root.children].filter(e=>linkVisible(e) && !e.matches(linkQuote));
      return linkFind(root,linkRow).filter(e=>{
        const parent=e.parentElement.closest(linkRow+','+linkQuote);
        return (!parent || !root.contains(parent)) && linkKind(e)===kind;
      });
    };
    const belongs = (row,e) => {
      if (!row.contains(e) || !linkVisible(e)) return false;
      for (let p=e;p!==row;p=p.parentElement) if (p.matches(linkNested)) return false;
      return true;
    };
    const linkRole = (row,a) => [...a.querySelectorAll('time')].some(t=>belongs(row,t)) ? 'timestamp' : 'first';
    const primaryLink = (row,role) => {
      if (role==='timestamp') {
        const t=[...row.querySelectorAll('time')].find(t=>belongs(row,t));
        const a=t?.closest('a[href]');
        return a && belongs(row,a) ? a : null;
      }
      return [row,...row.querySelectorAll('a[href]')].find(a=>a.matches('a[href]') && belongs(row,a));
    };
    const linkDestination = a => {
      const raw=a.getAttribute('href');
      // URL parsing ignores leading C0 controls and spaces. Other Unicode
      // whitespace is path data, so resolve the original attribute verbatim.
      if (!raw || /^[\x00-\x20]*(?:#|$)/.test(raw)) return null;
      let u;
      try { u=new URL(raw,document.baseURI); } catch { return null; }
      if (!['http:','https:'].includes(u.protocol) || !u.hostname || u.username || u.password) return null;
      u.hash='';
      const query=u.href.includes('?');
      u.search='';
      return {origin:u.origin,path:u.pathname.slice(1).split('/'),key:u.href,query};
    };
    const linkVariable = (value,kind) => (kind==='digits' ? /^[0-9]+$/ : /^[a-zA-Z0-9_-]+$/).test(value);
    const linkReason = (rule,d) => {
      if (!d) return 'Missing or unsupported destination';
      if (d.query && !rule.ignoreQuery) return 'Has query parameters';
      if (d.origin!==rule.origin) return 'Different origin';
      if (rule.path.length!==d.path.length || !rule.path.every((p,i)=>i===rule.index ?
        linkVariable(d.path[i],rule.kind) : p===d.path[i])) return 'Different path';
      return '';
    };
    const linkInventory = rule => {
      const container=linkContainer(rule), keys=new Set(), entries=[];
      for (const row of linkRows(container,rule.rows)) {
        const a=primaryLink(row,rule.role), d=a && linkDestination(a);
        let reason=a ? (linkRole(row,a)===rule.role ? linkReason(rule,d) : 'Different link role') : (rule.role==='timestamp' ?
          'First timestamp missing or unlinked' : 'No visible primary link');
        if (!reason && keys.has(d.key)) reason='Same destination counted once';
        if (!reason) keys.add(d.key);
        entries.push({row,a,d,reason});
      }
      return {container,entries,keys:[...keys].sort()};
    };
    """#
}
