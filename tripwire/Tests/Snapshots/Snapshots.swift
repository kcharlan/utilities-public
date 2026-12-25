import AppKit
import Darwin
import SwiftUI
import TripwireCore

@main struct Snapshots {
  static let deliveryScenes = ["preview", "learned", "suspended", "stopped"]
  static let narrowScenes = ["overview-narrow", "changed-narrow", "auth-narrow", "auth-warning"]
  static let linkScenes = ["links-setup", "links-preview", "links-repair", "links-pending", "links-confirmed", "links-overview"]
  static let scenes = linkScenes + deliveryScenes + narrowScenes + ["overview", "quiet", "empty", "changed", "failing", "refused", "text", "editor", "scroll-editor", "fallback-editor", "scroll-detail", "region-editor", "region-preview", "region-toolbar", "settings", "interrupted", "interrupted-detail", "checking", "checking-detail", "paused-detail", "scheduled-detail", "memory-slowed", "memory-unreadable"]
  @MainActor static func main() throws {
    umask(0o077)
    _ = NSApplication.shared
    guard CommandLine.arguments.count == 2 else { fatalError("Expected private output directory") }
    let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
    let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
    guard home.resolvingSymlinksInPath().path.hasPrefix(temporary.path + "/"),
      (try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { fatalError("Snapshots require a private OS temporary home") }
    for scene in scenes {
      var backgrounds: [String] = []
      for dark in [false, true] {
        let fixture = home.appendingPathComponent("fixture-\(scene)-\(dark)", isDirectory: true)
        let model = try SyntheticPages.make(home: fixture)
        guard let changedPage = model.pages.first(where: { $0.name == "Synthetic change" }), changedPage.openChange != nil, changedPage.consecutiveFailures > 0,
          let pausedPage = model.pages.first(where: { $0.name == "Synthetic pause" }), pausedPage.paused, pausedPage.consecutiveFailures > 0,
          model.pages.contains(where: { $0.name == "Failing" && $0.status == .couldntCheck && $0.failureDetail == "incomplete page, image did not load" }),
          model.pages.contains(where: { $0.name == "Refused" && $0.status == .refused }),
          model.pages.contains(where: { $0.name == "Text" && $0.mode == .textAppears }) else { fatalError("Synthetic scene fixtures are incomplete") }
        if scene.hasPrefix("auth-") {
          model.openAuthBrowser = { _, _, _ in .opened }
          model.openBrowser = { _ in }
          if scene == "auth-warning" {
            model.pages = model.pages.filter { ["Refused", "Text", "Synthetic pause"].contains($0.name) }
          }
          for index in model.pages.indices {
            if model.pages[index].name == "Text" { model.pages[index].auth.possible = true }
            else { model.pages[index].auth.episode = AuthEpisode(.unauthorized) }
          }
        }
        if scene.hasPrefix("memory-") {
          try SyntheticPages.startCheck(on: [], stage: .loading, in: model)
          guard let fixture = model.pages.first(where: { $0.name == "Confirming" }) else { fatalError("Missing finished fixture") }
          try model.store.deletePage(pageID: fixture.id)
          try model.reload()
          model.memory = scene == "memory-slowed" ? .slowed(since: Date()) : .unreadable
          guard ActivityCopy.memoryChip(model.memory) != nil, model.activity.lastFinished != nil else { fatalError("Memory fixture is incomplete") }
        }
        if scene == "empty" { for page in model.pages { try model.store.deletePage(pageID: page.id) }; try model.reload() }
        if scene == "quiet" {
          for page in model.pages where page.name != "Text" { try model.store.deletePage(pageID: page.id) }
          try model.reload()
        }
        if scene.hasPrefix("interrupted") {
          let retry = Date().addingTimeInterval(300)
          model.pages = model.pages.filter { ["Synthetic change", "Text"].contains($0.name) }
          for page in model.pages {
            model.activity.backoff.deferCheck(page.id, reason: .obscured, until: retry)
          }
          model.nextWake = retry
          if scene == "interrupted-detail" { model.selection = changedPage.id }
          let overview = OverviewView(model: model, now: Date())
          guard overview.warningPages.map(\.name) == ["Text"], overview.changePages == [changedPage],
            model.activity.interruption(for: changedPage, now: Date()) != nil else {
            fatalError("Interrupted scenes must retain the open change and show the other page's warning")
          }
        }
        if scene.hasPrefix("checking") {
          // Fewer cards so the checked and confirming rows fit above the fold.
          if scene == "checking" { for page in model.pages where ["Synthetic change", "Synthetic pause"].contains(page.name) { try model.store.deletePage(pageID: page.id) }; try model.reload() }
          let names = scene == "checking" ? ["Text", "Refused"] : ["Refused"]
          try SyntheticPages.startCheck(on: names, stage: scene == "checking" ? .loading : .comparing, in: model)
          if scene == "checking-detail" { model.selection = model.pages.first(where: { $0.name == "Refused" })?.id }
          guard model.activity.checks.map(\.name) == names, model.activity.queued > 0, let next = model.activity.nextPageID, !model.activity.isChecking(next),
            model.pages.contains(where: { ActivityCopy.confirming($0, now: Date()) != nil }), model.activity.lastFinished != nil else { fatalError("Check activity fixture is incomplete") }
        }
        if ["changed", "failing", "refused", "text"].contains(scene) {
          let name = scene == "changed" ? "Synthetic change" : scene.capitalized
          guard let page = model.pages.first(where: { $0.name == name }) else { fatalError("Missing fixture for \(scene)") }
          model.selection = page.id
        }
        if scene == "paused-detail" || scene == "scheduled-detail" {
          if scene == "scheduled-detail" {
            _ = try model.store.addPage(name: "Scheduled", url: URL(string: "https://example.invalid/scheduled")!, mode: .any, phrase: nil, intervalSeconds: nil, at: Date().addingTimeInterval(1800))
            try model.reload()
          }
          let name = scene == "paused-detail" ? "Synthetic pause" : "Scheduled"
          guard let page = model.pages.first(where: { $0.name == name }) else { fatalError("Missing fixture for \(scene)") }
          if scene == "scheduled-detail" {
            guard let due = page.nextCheckAt, due > Date() else { fatalError("Scheduled detail must have a future check") }
          }
          model.selection = page.id
        }
        let root: AnyView
        if scene == "links-setup" {
          root = AnyView(PageEditorView(model: model, page: nil, presentation: .init(
            name: "Synthetic updates", address: "https://fixture.invalid/feed", mode: .newLinks)))
        } else if linkScenes.contains(scene) {
          let page = try SyntheticPages.linkPage(scene, model: model)
          if scene == "links-preview" {
            let draft = PageDraft(name: page.name, address: page.url.absoluteString, mode: .newLinks, phrase: "",
              interval: nil, scrolling: .stayAtTop)
            let request = RegionRequest(draft: draft, owner: UUID(), original: nil) { _,_ in }
            let editor = RegionEditor(request: request, loader: PageLoader(dataStore: .nonPersistent()))
            editor.ready = true
            editor.mode = .link
            editor.message = "Check the highlighted entries, then choose Verify."
            let keys = page.linkInventory!.keys
            editor.links = .init(rule: page.options.linkRule, examples: [.init(id: 1, key: keys[0])])
            editor.linkPreview = .init(candidates: [.init(id: 1, label: "Now", context: "Synthetic row", key: keys[0], session: "")],
              rule: page.options.linkRule, matches: keys, skipped: ["Quoted link · nested row"])
            precondition(editor.canVerify && !editor.canFinish)
            root = AnyView(LinkToolbar(editor: editor).padding(10).background(Theme.card).foregroundStyle(Theme.ink))
          } else {
            if scene != "links-overview" { model.selection = page.id }
            root = AnyView(MainContent(model: model))
          }
        } else if scene == "editor" { root = AnyView(PageEditorView(model: model, page: nil, initialError: "Enter a full HTTP or HTTPS address without a username or password.")) }
        else if scene == "scroll-editor" {
          root = AnyView(PageEditorView(model: model, page: nil, presentation: .init(scrolling: .stayAtTop, advanced: true)))
        }
        else if scene == "fallback-editor" {
          guard changedPage.options.regions == .init() else { fatalError("Expected an entire page") }
          root = AnyView(PageEditorView(model: model, page: changedPage, presentation: .init(scrolling: .selectedRegion)))
        }
        else if scene == "scroll-detail" {
          let page = try model.store.addPage(name: "Synthetic feed", url: URL(string: "https://fixture.invalid/updates")!,
            mode: .any, phrase: nil, intervalSeconds: nil, options: WatchOptions(ignoredPageQueryNames: [],
              retainedImageQueryNames: [], requiredText: nil, regions: .init(watch: "#feed"), scrolling: .selectedRegion)!, at: Date())
          try model.reload()
          model.selection = page.id
          root = AnyView(MainView(model: model))
        }
        else if scene.hasPrefix("region-") {
          let rules = RegionRules(scope: .selectedRegions, watches: [.init(selector: "#catalog"), .init(selector: "#updates")],
            exclusions: [.init(selector: ".promotion")])
          let draft = PageDraft(name: "Synthetic list", address: "https://fixture.invalid", mode: .textAppears,
            phrase: "Added", interval: nil, regions: rules)
          let page = try draft.preview(at: Date())
          let policy = CapturePolicy(options: page.options, phrase: page.phrase)
          if scene == "region-editor" {
            root = AnyView(PageEditorView(model: model, page: page))
          } else if scene == "region-toolbar" {
            let request = RegionRequest(draft: draft, owner: UUID(), original: page) { _,_ in }
            let editor = RegionEditor(request: request, loader: PageLoader(dataStore: .nonPersistent()))
            editor.state.focus = 0
            editor.mode = .watch
            editor.ready = true
            root = AnyView(RegionToolbar(editor: editor).padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.card).foregroundStyle(Theme.ink))
          } else {
            let capture = Capture.make(status: 200, finalURL: draft.address, documents: ["Added synthetic entry", ""],
              rawImages: ["https://fixture.invalid/placeholder"], policy: policy, documentRegions: [0, 1], imageRegions: [0])
            root = AnyView(RegionPreview(capture: capture, policy: policy, close: {}).background(Theme.card).foregroundStyle(Theme.ink))
          }
        }
        else if scene == "settings" { root = AnyView(SettingsView(model: model)) }
        else if deliveryScenes.contains(scene) {
          let page = try SyntheticPages.delivery(scene, model: model)
          if scene == "preview" {
            let card = page.openChange!
            let source = LineRuleSource.card(key: card.difference.addedLines[0], id: card.id, revision: card.revision)
            root = AnyView(SimilarLinesView(model: model, draft: .init(page: page, noise: [], source: source))
              .background(Theme.card).foregroundStyle(Theme.ink))
          } else {
            root = AnyView(ScrollView {
              PageDetailView(model: model, page: page, now: Date(), showIgnored: true).padding(24)
            }.background(Theme.card).foregroundStyle(Theme.ink))
          }
        }
        else if narrowScenes.contains(scene) {
          root = AnyView(ScrollView {
            VStack(alignment: .leading) {
              if scene == "auth-narrow", let page = model.pages.first(where: { $0.id == changedPage.id }) {
                PageDetailView(model: model, page: page, now: Date())
              }
              else if scene == "changed-narrow" { PageDetailView(model: model, page: changedPage, now: Date()) }
              else { OverviewView(model: model, now: Date()) }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
          }.background(Theme.card).foregroundStyle(Theme.ink))
        }
        else { root = AnyView(MainView(model: model)) }
        let size = scene == "links-setup" ? NSSize(width: 520, height: 620) :
          scene == "links-preview" ? NSSize(width: 665, height: 240) :
          linkScenes.contains(scene) ? NSSize(width: 480, height: 920) :
          narrowScenes.contains(scene) ? NSSize(width: 480, height: 700) :
          scene == "region-toolbar" ? NSSize(width: 665, height: 110) : scene == "region-preview" ? NSSize(width: 510, height: 450) :
          scene == "preview" ? NSSize(width: 540, height: 520) : scene.hasSuffix("editor") ? NSSize(width: 520, height: 510) : scene == "settings" ? NSSize(width: 500, height: 540) : NSSize(width: 1060, height: 700)
        let path = home.appendingPathComponent("\(scene)-\(dark ? "dark" : "light").png")
        backgrounds.append(try render(root, size: size, dark: dark, path: path))
      }
      guard backgrounds[0] != backgrounds[1] else { fatalError("Appearance backgrounds identical for \(scene)") }
    }
    let pngs = try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil).filter { $0.pathExtension == "png" }
    guard pngs.count == scenes.count * 2 else { fatalError("Snapshot matrix incomplete") }
    print("Validated \(pngs.count) maintained snapshots in light and dark appearances")
  }
  @MainActor static func render(_ root: AnyView, size: NSSize, dark: Bool, path: URL) throws -> String {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let view = NSHostingView(rootView: root.environment(\.colorScheme, dark ? .dark : .light))
    view.appearance = appearance; view.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = appearance; window.contentView = view
    for _ in 0..<8 { view.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
    window.displayIfNeeded(); view.display()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("Cannot allocate bitmap") }
    appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
    var colors = Set<String>()
    var opaque = 0
    var sampled = 0
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 8) {
      for x in stride(from: 0, to: bitmap.pixelsWide, by: 8) {
        sampled += 1
        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent >= 0.99 { opaque += 1; colors.insert("\(Int(color.redComponent * 255)),\(Int(color.greenComponent * 255)),\(Int(color.blueComponent * 255))") }
      }
    }
    guard opaque > sampled / 2, colors.count > 12, let data = bitmap.representation(using: .png, properties: [:]),
      let background = bitmap.colorAt(x: 10, y: 10)?.usingColorSpace(.deviceRGB) else { fatalError("Snapshot has insufficient visible pixels: \(path.lastPathComponent)") }
    try data.write(to: path); try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    print("\(path.path) (\(Int(size.width)) × \(Int(size.height)) pt; \(colors.count) colors)")
    window.contentView = nil
    return "\(Int(background.redComponent * 255)),\(Int(background.greenComponent * 255)),\(Int(background.blueComponent * 255))"
  }
}
