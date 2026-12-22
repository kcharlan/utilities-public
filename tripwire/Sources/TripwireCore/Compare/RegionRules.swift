import Foundation

public struct RegionRules: Codable, Equatable, Sendable {
  public let watch: String?
  public let frames: [String]
  public let exclude: [String]

  public init(watch: String? = nil, frames: [String] = [], exclude: [String] = []) {
    self.watch = watch
    self.frames = frames
    self.exclude = exclude
  }

  // The encoded value is the only user input in these scripts.
  private var argument: String {
    String(decoding: try! JSONEncoder().encode(self), as: UTF8.self)
  }

  public var validation: String {
    """
    (rules => {
      for (const selector of [...rules.frames, rules.watch, ...rules.exclude]) {
        if (selector == null) continue;
        try { document.querySelector(selector); }
        catch { return "Invalid CSS selector: " + selector; }
      }
      if (rules.exclude.some(s => s === rules.watch || rules.frames.includes(s) ||
          ['body','html',':root','*'].includes(s.toLowerCase())))
        return 'An exclusion covers the watched region.';
      return '';
    })(\(argument))
    """
  }

  /// Resolve all selectors against the original tree. The caller samples layout,
  /// text and images synchronously while the excluded subtrees are hidden.
  public func script(_ action: String, preview: Bool = false, search: Bool = false, checking: Bool = false) -> String {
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
      const auth = {};
      if (checking) {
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
      let missingTarget = false;
      const unique = (d, selector, kind, final = false) => {
        const matches = d.querySelectorAll(selector);
        missingTarget = final && matches.length === 0;
        if (matches.length !== 1) throw Error(kind + ' matched ' + matches.length + ' elements. Expected one.');
        if (!shown(matches[0], 0)) throw Error(kind + ' is hidden.');
        return matches[0];
      };
      const excluded = new Set(), roots = [], styles = [], markers = [];
      const blocked = e => {
        for (let n = e; n; n = n.parentElement) if (excluded.has(n)) return true;
        return false;
      };
      const exclusions = d => {
        for (const selector of rules.exclude)
          for (const e of d.querySelectorAll(selector)) excluded.add(e);
      };
      const visit = (root, required) => {
        if (!root) throw Error('No readable body.');
        if (blocked(root)) {
          if (required) throw Error('An exclusion covers the watched region.');
          return;
        }
        roots.push(root);
        const elements = selector => [...(root.matches(selector) ? [root] : []), ...root.querySelectorAll(selector)];
        for (const f of elements('iframe')) {
          if (blocked(f) || !shown(f, 0)) continue;
          const inner = f.contentDocument;
          if (inner?.body) { exclusions(inner); visit(inner.body, false); }
        }
      };
      let result;
      try {
        let d = document;
        for (const selector of rules.frames) {
          exclusions(d);
          const frame = unique(d, selector, 'Frame');
          if (blocked(frame)) throw Error('A required frame is excluded.');
          if (frame.localName !== 'iframe' || !frame.contentDocument?.body)
            throw Error('Expected a readable same-origin iframe.');
          d = frame.contentDocument;
        }
        exclusions(d);
        visit(rules.watch == null ? d.body : unique(d, rules.watch, 'Watch selector', true), true);
        const gaps = [...excluded].filter(e => !blocked(e.parentElement) && roots.some(r => r.contains(e)));
        for (const e of gaps) {
          styles.push([e, e.getAttribute('style')]);
          e.style.setProperty('display', 'none', 'important');
        }
        const documents = roots.map(root => {
          const d = root.ownerDocument;
          const images = [...(root.matches('img') ? [root] : []), ...root.querySelectorAll('img')].filter(e => !blocked(e));
          return {d, root, images, text:root.innerText ?? ''};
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
          if (rules.watch != null || rules.frames.length || roots[0] !== document.body) return;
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
          const value = {...auth, documents:documents.map(x => x.text), url:location.href,
            images:documents.flatMap(x => x.images).filter(e => e.complete && e.naturalWidth && shown(e, 40))
              .map(e => e.currentSrc || e.src)};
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
        return checking ? {regionError:error.message, missingTarget, ...auth} : {regionError:error.message};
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
