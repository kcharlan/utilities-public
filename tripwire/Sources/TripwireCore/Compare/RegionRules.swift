import Foundation

public struct RegionRules: Codable, Equatable, Sendable {
  public enum Scope: String, Codable, Sendable { case entirePage, selectedRegions }
  public struct Signature: Codable, Equatable, Sendable {
    public let localName: String
    public let role: String
    public init(localName: String, role: String) {
      self.localName = localName
      self.role = role
    }
    static let roles = ["main", "navigation", "banner", "list", "listitem", "region", "article", "group", "complementary"]
  }
  public struct Entry: Codable, Equatable, Sendable {
    public var frames: [String]
    /// nil explicitly selects a frame body.
    public var selector: String?
    public var global: Bool
    /// Manual rules never store signatures. Generated rules include every frame and the endpoint.
    public var signatures: [Signature]?
    public init(selector: String?, frames: [String] = [], global: Bool = false, signatures: [Signature]? = nil) {
      self.selector = selector
      self.frames = frames
      self.global = global
      self.signatures = signatures
    }
    func valid(exclusion: Bool) -> Bool {
      guard !global || (exclusion && frames.isEmpty && signatures == nil),
        selector != nil || (!exclusion && !frames.isEmpty),
        (frames + [selector].compactMap { $0 }).allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
      else { return false }
      guard let signatures else { return true }
      return signatures.count == frames.count + 1 &&
        signatures.dropLast().allSatisfy { $0.localName == "iframe" } &&
        (selector != nil || signatures.last?.localName == "body") &&
        signatures.allSatisfy { !$0.localName.isEmpty && ($0.role == "absent" || Signature.roles.contains($0.role)) }
    }
  }

  public var scope: Scope
  public var watches: [Entry]
  public var exclusions: [Entry]
  public var hasExplicitRoots: Bool { scope == .selectedRegions && !watches.isEmpty }
  public var regionCount: Int { hasExplicitRoots ? watches.count : 1 }
  public var isValid: Bool {
    (scope == .entirePage || !watches.isEmpty || !exclusions.isEmpty) &&
      watches.allSatisfy { $0.valid(exclusion: false) } && exclusions.allSatisfy { $0.valid(exclusion: true) }
  }
  public init(scope: Scope, watches: [Entry] = [], exclusions: [Entry] = []) {
    self.scope = scope
    self.watches = watches
    self.exclusions = exclusions
  }

  public var watch: String? { watches.first?.selector }
  public var frames: [String] { watches.first?.frames ?? [] }
  public var exclude: [String] { exclusions.compactMap(\.selector) }
  public init(watch: String? = nil, frames: [String] = [], exclude: [String] = []) {
    let explicit = watch != nil || !frames.isEmpty
    self.init(scope: explicit || !exclude.isEmpty ? .selectedRegions : .entirePage,
      watches: explicit ? [.init(selector: watch, frames: frames)] : [],
      exclusions: exclude.map { .init(selector: $0, global: true) })
  }

  private enum Keys: CodingKey { case version, scope, watch, frames, exclude }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    let invalid = DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid region definition"))
    if c.contains(.version) || c.contains(.scope) {
      guard try c.decode(Int.self, forKey: .version) == 1, !c.contains(.frames) else { throw invalid }
      try self.init(scope: c.decode(Scope.self, forKey: .scope), watches: c.decode([Entry].self, forKey: .watch),
        exclusions: c.decode([Entry].self, forKey: .exclude))
    } else {
      try self.init(watch: c.decodeIfPresent(String.self, forKey: .watch),
        frames: c.decodeIfPresent([String].self, forKey: .frames) ?? [],
        exclude: c.decodeIfPresent([String].self, forKey: .exclude) ?? [])
    }
    guard isValid else { throw invalid }
  }

  public func encode(to encoder: Encoder) throws {
    guard isValid else {
      throw EncodingError.invalidValue(self, .init(codingPath: encoder.codingPath, debugDescription: "Invalid region definition"))
    }
    var c = encoder.container(keyedBy: Keys.self)
    if self == RegionRules(watch: watch, frames: frames, exclude: exclude) {
      try c.encodeIfPresent(watch, forKey: .watch)
      try c.encode(frames, forKey: .frames)
      try c.encode(exclude, forKey: .exclude)
    } else {
      try c.encode(1, forKey: .version)
      try c.encode(scope, forKey: .scope)
      try c.encode(watches, forKey: .watch)
      try c.encode(exclusions, forKey: .exclude)
    }
  }

  private var argument: String {
    struct Input: Encodable {
      var watches, exclusions: [Entry]
      let roles = Signature.roles
    }
    return String(decoding: try! JSONEncoder().encode(Input(watches: watches, exclusions: exclusions)), as: UTF8.self)
  }

  private var syntax: String {
    """
    for (const [index, row] of [...rules.watches, ...rules.exclusions].entries()) {
      const label = index < rules.watches.length ? 'Region ' + (index + 1) :
        'Exclusion ' + (index - rules.watches.length + 1);
      for (const selector of [...row.frames, row.selector]) {
        if (selector == null) continue;
        try { document.querySelector(selector); }
        catch { return label + ' has an invalid CSS selector.'; }
      }
    }
    for (const [i, x] of rules.exclusions.entries()) {
      if (['body','html',':root','*'].includes(x.selector?.toLowerCase()) || rules.watches.some(w =>
        (x.global || JSON.stringify(x.frames) === JSON.stringify(w.frames)) && x.selector === w.selector ||
        w.frames.some((frame, i) => frame === x.selector &&
          (x.global || JSON.stringify(x.frames) === JSON.stringify(w.frames.slice(0, i))))))
        return 'Exclusion ' + (i + 1) + ' covers the watched region.';
    }
    return '';
    """
  }

  public var validation: String { "(rules => { \(syntax) })(\(argument))" }

  /// Resolve all selectors against the original tree. The caller samples layout,
  /// text and images synchronously while the excluded subtrees are hidden.
  public func script(_ action: String, preview: Bool = false, search: Bool = false, checking: Bool = false,
                     live: Bool = false, beforeFiltering: String = "", linkRule: LinkRule? = nil) -> String {
    """
    (rules => {
      const shown = (e, minimum) => {
        const view = e.ownerDocument.defaultView, r = e.getBoundingClientRect();
        if (r.width <= minimum || r.height <= minimum || view.getComputedStyle(e).visibility !== 'visible') return false;
        for (let n = e; n; n = n.parentElement) {
          const s = view.getComputedStyle(n);
          if (s.display === 'none' || Number(s.opacity) === 0) return false;
        }
        return true;
      };
      const checking = \(checking && !preview);
      if (checking && (window.__tripwireWasHidden !== false || document.visibilityState !== 'visible'))
        return {obscured:true};
      const acceptedImage = e => e.complete && e.naturalWidth && shown(e, 40);
      const readable = d => {
        if (!d.body) return false;
        return (shown(d.body, 0) && !!d.body.innerText.trim()) ||
          [...d.images].some(acceptedImage) || [...d.querySelectorAll('iframe')].some(f =>
            shown(f, 0) && f.contentDocument && readable(f.contentDocument));
      };
      const auth = {};
      if (checking) {
        if (\(linkRule == nil)) {
          try { auth.readable = readable(document); } catch { auth.readable = false; }
        }
        try {
          const enabled = e => !e.matches(':disabled') && shown(e, 0);
          const token = (e, name) => e.getAttribute('autocomplete')?.toLowerCase().split(/\\s+/).includes(name);
          auth.form = [...document.forms].some(form => {
            const fields = [...form.elements];
            const passwords = fields.filter(e => e.matches('input[type=password i]'));
            return passwords.length === 1 && enabled(passwords[0]) && token(passwords[0], 'current-password') &&
              !fields.some(e => token(e, 'new-password')) &&
              fields.some(e => e.matches('button[type=submit i],input[type=submit i]') && enabled(e));
          });
          let member = false, guest = false;
          const collapse = s => (s ?? '').trim().replace(/\\s+/g, ' ').toLowerCase();
          for (const e of document.querySelectorAll('header :is(a[href],button),nav :is(a[href],button),[role=banner i] :is(a[href],button)')) {
            if (!shown(e, 0)) continue;
            const name = collapse(e.getAttribute('aria-label')) || collapse(e.innerText);
            member ||= name === 'sign out' || name === 'log out';
            guest ||= name === 'sign in' || name === 'log in';
          }
          auth.member = member;
          auth.guest = guest;
        } catch { /* Missing flags remain unknown. */ }
      }
      const missing = [], excluded = new Set(), roots = [], indices = [], styles = [], markers = [];
      const watchNodes = [], exclusionNodes = [], requiredFrames = [];
      const live = \(live);
      const signature = e => {
        const role = e.getAttribute('role')?.trim().toLowerCase();
        return {localName:e.localName, role:role == null ? 'absent' :
          rules.roles.includes(role) ? role : 'unsupported'};
      };
      const verify = (e, row, index, label) => {
        const expected = row.signatures?.[index], actual = signature(e);
        if (expected && (expected.localName !== actual.localName || expected.role !== actual.role))
          throw Error(label + ' changed element or role. Reselect it.');
      };
      const blocked = e => {
        for (let n = e; n; n = n.parentElement) if (excluded.has(n)) return true;
        return false;
      };
      const unique = (matches, label) => {
        if (matches.length !== 1) throw Error(label + ' matched ' + matches.length + ' elements. Expected one.');
        if (!shown(matches[0], 0)) throw Error(label + ' is hidden.');
        return matches[0];
      };
      const path = (row, label, optional) => {
        let d = document;
        const frames = [];
        for (const [i, selector] of row.frames.entries()) {
          const step = label + ' frame ' + (i + 1), matches = d.querySelectorAll(selector);
          if (!matches.length && optional && !live) return null;
          const f = unique(matches, step);
          if (f.localName !== 'iframe' || !f.contentDocument?.body)
            throw Error(step + ' requires a readable same-origin iframe.');
          verify(f, row, i, step);
          frames.push(f);
          if (!optional) requiredFrames.push([f, step]);
          d = f.contentDocument;
        }
        return {d, frames};
      };
      const exclude = (row, i, d, frames) => {
        const label = 'Exclusion ' + (i + 1);
        const matches = [...d.querySelectorAll(row.selector)];
        if (row.signatures && matches.length > 1) throw Error(label + ' is ambiguous.');
        for (const e of matches) {
          if (e === d.body || e === d.documentElement) throw Error(label + ' covers the whole document.');
          verify(e, row, frames.length, label);
          excluded.add(e);
        }
        exclusionNodes.push({i, d, frames, matches});
      };
      const visited = new Set();
      const globals = d => {
        if (visited.has(d)) return;
        visited.add(d);
        rules.exclusions.forEach((row, i) => { if (row.global) exclude(row, i, d, []); });
      };
      const visit = (root, index) => {
        roots.push(root);
        indices.push(index);
        const frames = [...(root.matches('iframe') ? [root] : []), ...root.querySelectorAll('iframe')];
        for (const f of frames) {
          if (blocked(f) || !shown(f, 0)) continue;
          const inner = f.contentDocument;
          if (inner?.body) { globals(inner); visit(inner.body, index); }
        }
      };
      let result;
      try {
        const invalid = (() => { \(syntax) })();
        if (invalid) throw Error(invalid);
        if (!document.body) throw Error('No readable body.');
        \(linkRule.map { linkCapture($0, search: search, validate: beforeFiltering) } ?? "")
        globals(document);
        for (const [i, row] of rules.exclusions.entries()) {
          if (row.global) continue;
          const dest = path(row, 'Exclusion ' + (i + 1), true);
          if (dest) exclude(row, i, dest.d, dest.frames);
        }
        for (const [i, row] of rules.watches.entries()) {
          const label = 'Region ' + (i + 1);
          const {d, frames} = path(row, label, false);
          for (const f of frames) globals(f.contentDocument);
          const matches = row.selector == null ? [d.body] : d.querySelectorAll(row.selector);
          if (!matches.length) { missing.push(i); continue; }
          const root = unique(matches, label);
          verify(root, row, frames.length, label);
          if (root.localName === 'iframe' && !root.contentDocument?.body)
            throw Error(label + ' requires a readable same-origin iframe.');
          if (blocked(root)) throw Error(label + ' is excluded.');
          for (const other of watchNodes) {
            if (root.contains(other.root) || other.root.contains(root) ||
                frames.some(f => other.root.contains(f)) || other.frames.some(f => root.contains(f)))
              throw Error(label + ' overlaps region ' + (other.i + 1) + '.');
          }
          watchNodes.push({root, frames, i});
        }
        for (const [frame, label] of requiredFrames)
          if (blocked(frame)) throw Error(label + ' is excluded.');
        if (!rules.watches.length) watchNodes.push({root:document.body, frames:[], i:0});
        for (const {root, i} of watchNodes) visit(root, i);
        if (missing.length) return {regionError:'Missing region ' + missing.map(i => i + 1).join(', ') + '.',
          ...(checking ? {...auth, missingTarget:true, missingIndices:missing} : {})};
        \(linkRule == nil ? beforeFiltering : "")
        const gaps = [...excluded].filter(e => !blocked(e.parentElement) && roots.some(r => r.contains(e)));
        for (const e of gaps) {
          styles.push([e, e.getAttribute('style')]);
          e.style.setProperty('display', 'none', 'important');
        }
        const documents = roots.map((root, k) => {
          const d = root.ownerDocument;
          const images = [...(root.matches('img') ? [root] : []), ...root.querySelectorAll('img')].filter(e => !blocked(e));
          return {d, root, images, index:indices[k], text:root.innerText ?? ''};
        });
        let segments;
        if (\(search) && gaps.length) {
          // Keep comparison lines independent of slot presence. Only searches
          // need a hard boundary, including for exclusions between inline runs.
          const boundary = '\(UUID().uuidString.filter(\.isNumber))';
          for (const e of gaps) {
            const marker = e.ownerDocument.createTextNode(boundary);
            markers.push(marker);
            e.before(marker);
          }
          // Leading and trailing exclusions never separate two searchable runs.
          // Use the ordinary text for those documents even as slots come and go.
          const runs = documents.map(({root, text}) => {
            const parts = (root.innerText ?? '').split(boundary).filter(part => part.trim());
            return parts.length > 1 ? parts.map(part => part.trim()) : [text];
          });
          if (runs.some(parts => parts.length > 1)) segments = runs.flat();
          for (const marker of markers) marker.remove();
          markers.length = 0;
        }
        // A matching body line alone says nothing about which element supplied it.
        const deliveryHint = () => {
          if (rules.watches.length || roots[0] !== document.body) return;
          const body = document.body, original = documents[0].text;
          const breaks = /\\r\\n|[\\n\\r\\v\\f\\u0085\\u2028\\u2029]/g;
          const label = line => /^\\s*Deliver(?:ing)?\\s+to(?:[\\s\\p{P}]|$)/u.test(line);
          if (!original.split(breaks).some(label)) return;
          const selector = 'a[href],button,[role~="link" i],[role~="button" i]';
          const landmark = 'header,nav,[role~="banner" i],[role~="navigation" i]';
          const content = 'main,article,ul,ol,li,dl,aside,[role~="main" i],[role~="article" i],' +
            '[role~="list" i],[role~="listitem" i],[role~="complementary" i]';
          const role = e => e.getAttribute('role')?.trim().toLowerCase();
          const candidates = [...body.querySelectorAll(selector)].filter(e =>
            e.closest(landmark) && !e.closest(content) && !blocked(e) && shown(e, 0) &&
            e.innerText.split(breaks).some(label));
          if (candidates.length !== 1) return;
          const control = candidates[0];
          if (control.hasAttribute('role') && !['link', 'button'].includes(role(control))) return;
          if (control.parentElement?.closest(selector) || control.querySelector(selector + ',' + content)
              || gaps.some(e => control.contains(e))) return;
          const path = [];
          const clipped = e => {
            const s = getComputedStyle(e);
            return s.clipPath !== 'none' || s.clip !== 'auto' ||
              (s.overflowX !== 'visible' && e.scrollWidth > e.clientWidth) ||
              (s.overflowY !== 'visible' && e.scrollHeight > e.clientHeight);
          };
          if ([...control.querySelectorAll('*')].some(clipped)) return;
          for (let n = control; n !== body; n = n.parentElement) {
            if (!n || path.length >= 32 || clipped(n)) return;
            let index = 1;
            for (let other = n.previousElementSibling; other; other = other.previousElementSibling)
              if (other.localName === n.localName) index++;
            const isLandmark = n.matches(landmark);
            if (isLandmark && n.hasAttribute('role') && !['banner', 'navigation'].includes(role(n))) return;
            const kind = isLandmark ? (role(n) || n.localName) : '';
            path.unshift(n.localName + ':' + index + ':' + kind);
          }
          const nonce = '\(UUID().uuidString.filter(\.isNumber))' + Math.random().toString().slice(2);
          const start = document.createTextNode(nonce + '1'), end = document.createTextNode(nonce + '2');
          let marked;
          try {
            control.prepend(start);
            control.append(end);
            marked = body.innerText;
          } finally {
            start.remove();
            end.remove();
          }
          if (body.innerText !== original) return;
          const first = marked.indexOf(start.data), last = marked.indexOf(end.data);
          if (first < 0 || last < first + start.length || marked.lastIndexOf(start.data) !== first ||
              marked.lastIndexOf(end.data) !== last) return;
          const restored = marked.slice(0, first) + marked.slice(first + start.length, last) +
            marked.slice(last + end.length);
          if (restored !== original) return;
          let offset = 0, index = 0;
          for (const match of restored.matchAll(breaks)) {
            const line = restored.slice(offset, match.index);
            if (label(line)) break;
            offset = match.index + match[0].length;
            index++;
          }
          const line = restored.split(breaks)[index];
          if (label(line) && offset + line.search(/\\S/) >= first &&
              offset + line.trimEnd().length <= last - start.length) return {line, index, path};
        };
        const capture = () => {
          const value = {...auth, documents:documents.map(x => x.text), url:location.href, images:[]};
          if (rules.watches.length > 1) { value.documentRegions = indices; value.imageRegions = []; }
          for (const {images, index} of documents) {
            for (const e of images.filter(acceptedImage)) {
              value.images.push(e.currentSrc || e.src);
              value.imageRegions?.push(index);
            }
          }
          if (segments) value.segments = segments;
          if (new TextEncoder().encode(JSON.stringify(value)).length > 16 * 1024 * 1024) return {overflow:true};
          try {
            const delivery = deliveryHint();
            if (delivery && new TextEncoder().encode(JSON.stringify({...value, delivery})).length <= 16 * 1024 * 1024)
              value.delivery = delivery;
          } catch { /* An optional hint must never prevent a complete capture. */ }
          return value;
        };
        result = (() => { \(action) })();
      } catch (error) {
        if (checking && error.missingLink)
          return {regionError:error.message, ...auth, missingLink:error.missingLink};
        return checking ? {regionError:error.message, ...auth} : {regionError:error.message};
      } finally {
        for (const marker of markers) marker.remove();
        for (const [e, style] of styles) {
          // WebKit can otherwise serialize a deferred CSSOM edit as style="" after removal.
          e.getAttribute('style');
          if (style === null) e.removeAttribute('style'); else e.setAttribute('style', style);
        }
      }
      if (\(preview)) {
        const highlight = (e, color) => {
          const frame = {outline:'3px solid ' + color, outlineOffset:'-3px'};
          e.animate([frame, frame], 8000);
        };
        for (const root of roots) highlight(root, 'limegreen');
        const matches = [...excluded].filter(e => roots.some(r => r.contains(e)));
        for (const e of matches) highlight(e, 'magenta');
        result.included = roots.length;
        result.excluded = matches.length;
      }
      return result;
    })(\(argument))
    """
  }
}
