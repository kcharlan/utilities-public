import SwiftUI
import TripwireCore
import WebKit

struct RegionPreview: View {
  let capture: Capture
  let policy: CapturePolicy
  var thumbnails = [Int: NSImage]()
  var close: () -> Void
  enum Row: Hashable { case line(Int), image(Int) }
  func rows(in region: Int) -> [Row] {
    let lines = capture.textLines.indices.filter { (capture.lineRegions?[$0] ?? 0) == region }
    let images = capture.imageURLs.indices.filter { (capture.imageRegions?[$0] ?? 0) == region }
    return lines.map(Row.line) + images.map(Row.image)
  }
  static func counts(_ rows: [Row]) -> String {
    let lines = rows.filter { if case .line = $0 { return true }; return false }.count
    let images = rows.count - lines
    return "\(lines) \(lines == 1 ? "line" : "lines") · \(images) \(images == 1 ? "image" : "images")"
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Monitored page").font(.title2.bold())
      Text("Tripwire compares text and image addresses, never pixels. Lines are clipped after 500 characters. Unloaded images can be missing. Content can differ at check time.")
      if let reason = capture.incompleteReason { Text(reason).foregroundStyle(Theme.warning) }
      if let phrase = policy.phrase { Text(Comparison.contains(capture, phrase: phrase) ? "Phrase found" : "Phrase absent") }
      if let required = policy.options.requiredText {
        Text(Comparison.contains(capture, phrase: required) ? "Required text found" : "Required text missing")
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(0..<policy.options.effectiveRegions.regionCount, id: \.self) { i in
            let rows = rows(in: i)
            Text("Region \(i + 1) · \(Self.counts(rows))").font(.headline)
            if rows.isEmpty {
              Text("No usable content. Expand, wait for content or choose another region.").foregroundStyle(Theme.warning)
            }
            ForEach(rows, id: \.self) { row in
              switch row {
              case .line(let j):
                Text(verbatim: capture.textLines[j])
              case .image(let j):
                HStack {
                  if let image = thumbnails[j] { Image(nsImage: image).resizable().scaledToFit().frame(width: 72, height: 54) }
                  Text(verbatim: capture.imageURLs[j])
                }
              }
            }
            Divider()
          }
        }.textSelection(.enabled)
      }
      Button("Close", action: close).keyboardShortcut(.cancelAction)
    }.padding(20).frame(width: 510, height: 450)
  }
}

extension BrowserWindowController {
  static let previewGeometry = RegionRules.picker + """
    const originalRects=new Map();
    for (const root of roots) {
      const images=root.matches('img')?[root]:root.querySelectorAll('img');
      for (const e of images) if (!blocked(e) && acceptedImage(e)) {
        try { originalRects.set(e, rectangle(e)); } catch { /* No thumbnail for transformed frames. */ }
      }
    }
    """
  static let previewAction = """
    const result=capture();
    result.rects=documents.flatMap(doc=>doc.images.filter(acceptedImage).map(e=>{
      return originalRects.get(e) ?? [];
    }));
    return result;
    """
  func showPreview(_ capture: Capture, _ policy: CapturePolicy, _ object: [String: Any]) async {
    let rects = object["rects"] as? [[Double]] ?? []
    let raw = object["images"] as? [String] ?? []
    var thumbnails = [Int: NSImage]()
    let size = webView.bounds.size
    if rects.contains(where: { !$0.isEmpty }), let image = try? await webView.takeSnapshot(configuration: nil) {
      var j = 0
      for (i, url) in raw.enumerated() where j < capture.imageURLs.count && i < rects.count {
        guard !Capture.make(status: 200, finalURL: capture.finalURL, documents: [""], rawImages: [url],
          policy: .init(options: WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: Array(policy.options.retainedImageQueryNames), requiredText: nil)!)).imageURLs.isEmpty else { continue }
        defer { j += 1 }
        let r = rects[i]
        guard r.count == 4 else { continue }
        let rect = CGRect(x: r[0]*size.width, y: (1-r[1]-r[3])*size.height, width: r[2]*size.width, height: r[3]*size.height)
        let scaled = CGSize(width: 100, height: min(100, 100*rect.height/max(rect.width, 1)))
        thumbnails[j] = NSImage(size: scaled, flipped: false) { bounds in
          image.draw(in: bounds, from: rect, operation: .copy, fraction: 1)
          return true
        }
      }
    }
    guard !Task.isCancelled, window.isVisible, window.attachedSheet == nil else { return }
    let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
    sheet.isReleasedWhenClosed = false
    sheet.contentView = NSHostingView(rootView: RegionPreview(capture: capture, policy: policy,
      thumbnails: thumbnails) { [weak sheet] in
        if let sheet { sheet.sheetParent?.endSheet(sheet) }
      })
    sheet.setContentSize(NSSize(width: 510, height: 450))
    window.beginSheet(sheet, completionHandler: nil)
  }
}
