import SwiftUI
import TripwireCore
import WebKit

struct LinkSelection: Codable, Equatable {
  struct Example: Codable, Equatable {
    let id: Int
    let key: String
  }
  var rule: LinkRule?
  var examples = [Example]()
}

struct LinkPreview: Decodable, Equatable {
  static let prompt = "Click the date or time on a post you want to follow."
  struct Candidate: Decodable, Equatable, Identifiable {
    let id: Int
    let label, context, key, session: String
  }
  var candidates = [Candidate]()
  var examples = [LinkSelection.Example]()
  var watched = [[Double]]()
  var hover = [Double]()
  var rule, queryRule: LinkRule?
  var matches = [String]()
  var primary = [LinkSelection.Example]()
  var skipped = [String]()
  var queryKeys = [String]()
  var collisionKeys = [String]()
  var collisions: Int { collisionKeys.count }
  var rejected: Int?
  var message = prompt
}

struct LinkToolbar: View {
  @Bindable var editor: RegionEditor
  var body: some View {
    let preview = editor.linkPreview
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Picker("Action", selection: $editor.mode) {
          Text("Navigate").tag(RegionEditor.Mode.navigate)
          Text("Pick a link").tag(RegionEditor.Mode.link)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 175).disabled(editor.locked)
        Button("Undo") { editor.undo() }.disabled(editor.locked || editor.linkHistory.isEmpty || editor.selecting)
        Button("Start over") { editor.startLinksOver() }.disabled(editor.locked)
        Button("Retry") { editor.retry() }.disabled(editor.locked)
        Button("Verify") { editor.verifyLinks() }.disabled(!editor.canVerify)
        Button("Done") { editor.done() }.disabled(!editor.canFinish)
        Button("Cancel") { editor.cancel() }.keyboardShortcut(.cancelAction)
      }
      Text(verbatim: editor.message).lineLimit(2)
      if let review = editor.linkReview {
        HStack {
          Button("Edit selection") { editor.interrupt(LinkPreview.prompt) }
          if review.inputs.preview != review.inputs.production {
            Toggle("I reviewed the differences", isOn: $editor.reviewedDifferences)
          }
        }
        ScrollView {
          LazyVStack(alignment: .leading) {
            ForEach(review.previewOnly, id: \.self) { Text(verbatim: "Preview only · " + $0) }
            ForEach(review.productionOnly, id: \.self) { Text(verbatim: "Checks only · " + $0) }
            Text("Both fresh loads (\(review.inputs.production.count))").bold()
            ForEach(review.inputs.production, id: \.self) { Text(verbatim: $0) }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      } else if editor.mode == .link {
        HStack {
          Menu("Pick another example") {
            ForEach(preview.candidates) { item in
              Button { editor.chooseLink(item) } label: {
                Text(verbatim: [item.label, item.key, item.context].joined(separator: " · "))
              }
            }
          }.disabled(editor.selecting || preview.candidates.isEmpty).frame(width: 175)
          Button("Change list") { editor.startLinksOver() }
          if preview.rule != nil && preview.rule == editor.request.savedLinkRule {
            Menu("Use current match") {
              ForEach(preview.matches, id: \.self) { key in
                Button { editor.chooseCurrentMatch(key) } label: { Text(verbatim: key) }
              }
            }.frame(width: 160)
          }
          if !preview.queryKeys.isEmpty {
            Button("Ignore query parameters") { editor.ignoreLinkQueries(preview) }.disabled(editor.selecting)
          }
        }.disabled(editor.locked)
        if let rule = preview.rule ?? preview.queryRule {
          Text(verbatim: rule.summary).lineLimit(2)
          ScrollView {
            LazyVStack(alignment: .leading) {
              Text("Will match (\(preview.matches.count))").bold()
              ForEach(preview.matches, id: \.self) { Text(verbatim: $0) }
              if !preview.queryKeys.isEmpty {
                Text("Ignoring queries would merge \(preview.collisions) duplicate links. Each path below counts once.").bold()
                ForEach(preview.queryKeys, id: \.self) { key in
                  let count = preview.collisionKeys.filter { $0 == key }.count
                  Text(verbatim: key + (count == 0 ? "" : " · \(count + 1) links"))
                }
              }
              Text("Skipped (\(preview.skipped.count))").bold()
              ForEach(preview.skipped.indices, id: \.self) { Text(verbatim: preview.skipped[$0]) }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.frame(height: 80)
          Text("Unmarked quotes can look like original entries. If a quote matches incorrectly, this list isn’t supported.")
        }
      }
    }.font(.callout).controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: editor.mode == .link ? 220 : 52, alignment: .topLeading)
  }
}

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
