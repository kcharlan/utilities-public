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
  public func script(_ action: String, preview: Bool = false, search: Bool = false) -> String {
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
      const unique = (d, selector, kind) => {
        const matches = d.querySelectorAll(selector);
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
        visit(rules.watch == null ? d.body : unique(d, rules.watch, 'Watch selector'), true);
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
        const capture = () => {
          const value = {documents:documents.map(x => x.text), url:location.href,
            images:documents.flatMap(x => x.images).filter(e => e.complete && e.naturalWidth && shown(e, 40))
              .map(e => e.currentSrc || e.src)};
          if (segments) value.segments = segments;
          if (new TextEncoder().encode(JSON.stringify(value)).length > 16 * 1024 * 1024) return {overflow:true};
          return value;
        };
        result = (() => { \(action) })();
      } catch (error) {
        return {regionError:error.message};
      } finally {
        for (const marker of markers) marker.remove();
        for (const [e, style] of styles)
          if (style === null) e.removeAttribute('style'); else e.setAttribute('style', style);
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
