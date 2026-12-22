import AppKit
import Foundation
import Testing
import TripwireCore
import WebKit

@testable import Tripwire

@MainActor @Test func consoleReusesWindowAndUpdatesAppearance() throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-window-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  var presentations = 0
  let controller = MainWindowController(model: model, present: { _ in presentations += 1 })
  controller.show()
  let first = try #require(controller.window)
  #expect(first.contentLayoutRect.size == NSSize(width: 1060, height: 700))
  #expect(first.contentMinSize == NSSize(width: 820, height: 560))
  controller.showSettings()
  #expect(controller.window === first)
  #expect(presentations == 2)
  #expect(model.showSettings)
  controller.updateAppearance(.dark)
  #expect(first.appearance?.name == .darkAqua)
  controller.updateAppearance(.system)
  #expect(first.appearance == nil)
  first.close()
}

@MainActor @Test func statusLineReportsSchedulerAndCheckState() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-overview-state-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in }, now: { now })
  func line() -> String { CheckStatusLine(model: model, now: now).text }
  model.nextWake = nil
  #expect(line() == "Nothing scheduled")
  model.nextWake = now
  #expect(line() == "Check due")
  model.nextWake = now.addingTimeInterval(600)
  #expect(line() == "Next check in 10 minutes")
  model.activity.checkStage(.loading, page: page)
  #expect(line() == "Checking Synthetic, loading twice")
  model.activity.checkEnded(page: page)
  #expect(line() == "Next check \(ActivityCopy.relative(now.addingTimeInterval(600), now: now))")
  model.pause(page)
  #expect(line() == "Nothing scheduled")
  model.checksPaused = true
  #expect(line() == ActivityCopy.pausedLine)
}

@MainActor @Test func browserUsesInjectedStoreAndCloseRequestsOnlyOnce() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-browser-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let dataStore = WKWebsiteDataStore.nonPersistent()
  var requested: [Int64] = []
  var loaded: URL?
  let browser = BrowserWindowController(page: page, dataStore: dataStore, appearance: .dark, load: { _, request in loaded = request.url }, closed: { requested.append($0.page.id) })
  #expect(loaded == page.url)
  #expect(browser.webView.configuration.websiteDataStore === dataStore)
  #expect(browser.window.appearance?.name == .darkAqua)
  browser.window.contentView?.layoutSubtreeIfNeeded()
  #expect(browser.webView.frame.height > 400)
  browser.windowWillClose(Notification(name: NSWindow.willCloseNotification))
  #expect(requested == [page.id])
  let clearingBrowser = BrowserWindowController(page: page, dataStore: dataStore, appearance: .system, load: { _, _ in }, closed: { requested.append($0.page.id) })
  clearingBrowser.closeWithoutCheck()
  #expect(requested == [page.id])
}

@MainActor @Test func browserFitsOuterFrameAcrossDisplays() {
  let preferred = NSRect(x: 0, y: 0, width: 900, height: 680)
  let small = NSRect(x: -640, y: 40, width: 640, height: 450)
  let large = NSRect(x: 100, y: -900, width: 1200, height: 800)
  let fit = BrowserWindowController.fitted
  #expect(fit(preferred, nil, true) == preferred)
  #expect(fit(preferred, small, true) == small)
  let centered = NSRect(x: 250, y: -840, width: 900, height: 680)
  #expect(fit(preferred, large, true) == centered)
  #expect(fit(centered, large, false) == centered)
  #expect(fit(centered, small, false) == small)
  #expect(fit(small, large, false) == NSRect(x: 100, y: -550, width: 640, height: 450))
  let stranded = NSRect(x: 1000, y: -960, width: 540, height: 500)
  #expect(fit(stranded, large, false) == NSRect(x: 760, y: -900, width: 540, height: 500))
}

@MainActor @Test(arguments: [false, true]) func browserTextDoesNotResizeWindow(preview: Bool) throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-browser-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let base = "https://example.invalid/"
  let initial = try #require(URL(string: base + String(repeating: "x", count: 4000)))
  let page = try store.addPage(name: "Synthetic", url: initial, mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let browser = BrowserWindowController(page: page, dataStore: .nonPersistent(), appearance: .system,
    load: { _, request in #expect(request.url == initial) }, closed: { _ in })
  defer { browser.closeWithoutCheck() }
  if preview { browser.enablePreview() }
  let window = browser.window
  let stack = try #require(window.contentView as? NSStackView)
  let rows = stack.arrangedSubviews.compactMap { $0 as? NSStackView }
  let buttons = rows.flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSButton }
  let labels = rows.flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSTextField }
  let address = try #require(labels.first)
  #expect(address.stringValue == initial.absoluteString)
  #expect(address.lineBreakMode == .byTruncatingMiddle)
  #expect(buttons.count == (preview ? 4 : 3))
  func check(_ expected: NSSize) {
    stack.layoutSubtreeIfNeeded()
    #expect(window.frame.size == expected)
    #expect(browser.webView.frame.width > 0 && browser.webView.frame.height > 0)
    for button in buttons {
      #expect(button.window === window && !button.isHiddenOrHasHiddenAncestor)
      #expect(button.frame.width >= button.intrinsicContentSize.width)
      #expect(button.frame.height > 0)
    }
    for label in labels {
      #expect(label.frame.width > 100)
      #expect(label.intrinsicContentSize.width == NSView.noIntrinsicMetric)
    }
  }
  let preferred = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 900, height: 650))
  check(preferred.size)
  let screen = NSScreen.main ?? NSScreen.screens.first
  browser.show(on: screen)
  let shown = BrowserWindowController.fitted(preferred, to: screen?.visibleFrame, center: true).size
  check(shown)
  let redirect = try #require(URL(string: base + String(repeating: "y", count: 15000)))
  browser.setAddress(redirect)
  #expect(address.stringValue == redirect.absoluteString)
  if preview {
    let status = try #require(labels.dropFirst().first)
    status.stringValue = String(repeating: "Synthetic preview error. ", count: 500)
    check(shown)
    #expect(status.frame.height > address.frame.height)
  }
  check(shown)
  window.setContentSize(NSSize(width: 550, height: 380))
  let resized = window.frame.size
  #expect(resized.width == 550)
  check(resized)
  browser.setAddress(URL(string: base))
  #expect(address.stringValue == base)
  check(resized)
}

@MainActor @Test func nativePickerInterceptsControlsAndRejectsDetachedTargets() async throws {
  _ = NSApplication.shared
  let draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid", mode: .any, phrase: "",
    interval: nil, regions: .init(scope: .selectedRegions))
  var completions = 0
  let request = RegionRequest(draft: draft, owner: UUID(), original: nil) { result, _ in
    #expect(result == nil)
    completions += 1
  }
  let data = WKWebsiteDataStore.nonPersistent()
  let editor = RegionEditor(request: request, loader: PageLoader(dataStore: data))
  let controller = BrowserWindowController(page: try draft.transport(at: Date()), dataStore: data,
    appearance: .system, editor: editor, load: { _, _ in Issue.record("Premature request") }, closed: { _ in })
  let web = controller.webView
  let overlay = editor.overlay
  defer { controller.window.close() }
  controller.window.contentView?.layoutSubtreeIfNeeded()
  #expect(overlay.frame.size == web.frame.size && web.frame.height > 100)
  web.loadHTMLString("""
    <!doctype html><style>body {margin:0} a,button {display:block;width:200px;height:50px}</style>
    <main id="list"><a id="item" href="#bad" onclick="document.title='activated'">Row</a></main>
    <form onsubmit="document.title='submitted';return false"><button id="submit">Send</button></form>
    <section id="group"><span role="unsupported">unsafe</span></section>
    """, baseURL: URL(string: draft.address))
  for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
  try #require(editor.ready, "\(editor.message)")
  editor.mode = .watch
  func click(_ y: CGFloat) async throws {
    let point = overlay.convert(NSPoint(x: 14, y: y), to: nil)
    let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
      modifierFlags: [], timestamp: 0, windowNumber: controller.window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 1))
    let hit = controller.window.contentView?.hitTest(point)
    try #require(hit === overlay)
    hit?.mouseDown(with: down)
    try #require(editor.selecting && !editor.canFinish)
    editor.done()
    #expect(editor.selecting && request.active && !editor.locked)
    await editor.operation?.value
  }
  try await click(20)
  try #require(editor.state.rules.watch == "#item", "\(editor.message)")
  await editor.refresh()
  try #require(editor.canExpand)
  editor.refine(expand: true)
  await editor.operation?.value
  #expect(editor.state.rules.watch == "#list")
  await editor.refresh()
  try #require(editor.canContract)
  editor.refine(expand: false)
  await editor.operation?.value
  #expect(editor.state.rules.watch == "#item")
  editor.clear()
  #expect(editor.state.deletion)
  try await click(20)
  #expect(!editor.state.deletion && editor.state.rules.watch == "#item")
  try await click(70)
  #expect(editor.state.rules.watches.count == 2)
  let value = try await editor.evaluate("({title:document.title,hash:location.hash,body:document.body.innerText})")
  #expect(value["title"] as? String == "" && value["hash"] as? String == "")
  let raw = try #require(value["body"] as? String)
  #expect(raw.split(whereSeparator: \.isWhitespace) == ["Row", "Send", "unsafe"])
  #expect(!web.acceptsFirstResponder)
  _ = try await editor.evaluate("document.querySelector('button').outerHTML='<button id=submit>Other</button>';({})")
  await editor.refresh()
  #expect(!editor.canExpand && !editor.canContract)
  editor.remove()
  editor.clear()
  #expect(editor.state.deletion)
  editor.undo()
  #expect(!editor.state.deletion && editor.state.rules.watch == "#item")
  let unsafe = try await editor.evaluate("({y:document.querySelector('span').getBoundingClientRect().top})")
  let y = try #require(unsafe["y"] as? Double)
  try await click(y + 3)
  #expect(editor.state.provisional != nil && !editor.state.canFinish)
  _ = try await editor.evaluate("document.querySelector('section').setAttribute('role','unsupported');({})")
  let prior = editor.state
  let history = editor.history.count
  await editor.refresh()
  try #require(editor.canExpand)
  editor.refine(expand: true)
  editor.done()
  await editor.operation?.value
  #expect(editor.state.rules == prior.rules && editor.state.stacks == prior.stacks)
  #expect(editor.state.provisional?.id == prior.provisional?.id && editor.history.count == history)
  #expect(!editor.state.canFinish && request.active)
  _ = try await editor.evaluate("document.querySelector('section').removeAttribute('role');({})")
  await editor.refresh()
  try #require(editor.canExpand)
  editor.refine(expand: true)
  await editor.operation?.value
  #expect(editor.state.rules.watches.last?.selector == "#group")
  editor.remove()
  let geometry = try await editor.evaluate("""
    (() => {
      document.body.innerHTML='<iframe style="transform:scale(.8);border:6px solid" id="outer"></iframe>';
      const inner=document.querySelector('iframe').contentDocument;
      inner.body.innerHTML='<a class="active good bad123">Row</a>';
      return \(RegionRules().script("", beforeFiltering: RegionRules.picker + RegionRules.generator + """
        const e=document.querySelector('iframe').contentDocument.querySelector('a');
        const r=rectangle(e);
        return {matches:hit(r[0]+r[2]/2,r[1]+r[3]/2,false)===e,selector:generate(e).entry.selector};
        """));
    })()
    """)
  #expect(geometry["matches"] as? Bool == true && geometry["selector"] as? String == "a.good")
  editor.clear()
  editor.mode = .ignore
  let nested = try await editor.evaluate("""
    (() => {
      const d=document.querySelector('iframe').contentDocument;
      d.body.innerHTML='<iframe id="inside" style="width:160px;height:70px"></iframe>';
      d.querySelector('iframe').contentDocument.body.innerHTML='<b>small</b>';
      return \(RegionRules().script("", beforeFiltering: RegionRules.picker + """
        const inner=document.querySelector('iframe').contentDocument.querySelector('iframe');
        const small=rectangle(inner.contentDocument.querySelector('b'));
        return {target:small,frame:rectangle(inner)};
        """));
    })()
    """)
  let target = try #require(overlay.rect(nested["target"] as? [Double] ?? []))
  let frame = try #require(overlay.rect(nested["frame"] as? [Double] ?? []))
  let stationary = CGPoint(x: target.midX / overlay.bounds.width, y: target.midY / overlay.bounds.height)
  overlay.pointer = stationary
  editor.optionDown = { false }
  await editor.refresh()
  #expect(overlay.hover == target)
  editor.optionDown = { true }
  await editor.refresh()
  #expect(overlay.hover == frame && target != frame)
  editor.pick(stationary, parentFrame: true)
  await editor.operation?.value
  #expect(editor.state.rules.exclusions.first?.frames == ["#outer"])
  #expect(editor.state.rules.exclusions.first?.selector == "#inside")
  editor.undo()
  editor.undo()
  editor.mode = .watch
  for overflow in ["auto", "scroll"] {
    let root = try await editor.evaluate("""
      (() => {
        document.documentElement.style.overflow='\(overflow)';
        document.body.innerHTML='<div style="height:300vh"></div><main style="height:40px">Visible</main><div style="height:200vh"></div>';
        const target=document.querySelector('main');
        window.scrollTo(0,target.offsetTop-25);
        const result=\(RegionRules(watch: "main").script("", beforeFiltering: RegionRules.picker + """
          const box=rectangle(watchNodes[0].root);
          return {standards:document.compatMode==='CSS1Compat' && document.scrollingElement===document.documentElement,
            scrolled:window.scrollY>innerHeight, top:target.getBoundingClientRect().top,
            pixels:box.map((x,i)=>Math.round(x*(i%2?innerHeight:innerWidth)))};
          """));
        window.scrollTo(0,0);
        document.documentElement.style.overflow='';
        return result;
      })()
      """)
    #expect(root["standards"] as? Bool == true && root["scrolled"] as? Bool == true)
    #expect(root["top"] as? Double == 25)
    let pixels = root["pixels"] as? [Int] ?? []
    #expect(pixels.count == 4 && pixels[1] == 25 && pixels[3] == 40, "\(overflow): \(pixels)")
  }
  let clipping = try await editor.evaluate("""
    (() => {
      document.body.innerHTML='<div id="box" style="margin-top:120px;width:250px;height:90px;border:5px solid;overflow:auto"><iframe style="display:block;border:0;width:200px;height:200px"></iframe><div style="height:300px"></div></div>';
      const doc=document.querySelector('iframe').contentDocument;
      doc.body.style.margin='0';
      doc.body.innerHTML='<div id="inner" style="height:70px;overflow:auto;border:3px solid"><div id="row" style="height:100px">Slot</div><div style="height:300px"></div></div>';
      return \(RegionRules().script("", beforeFiltering: RegionRules.picker + """
        const row=doc.querySelector('#row'), inner=doc.querySelector('#inner'), box=document.querySelector('#box');
        const pixels=()=>rectangle(row).map((x,i)=>Math.round(x*(i%2?innerHeight:innerWidth)));
        inner.scrollTop=50;
        const partial=pixels();
        box.scrollTop=23;
        const nested=pixels();
        box.scrollTop=60;
        const outside=pixels();
        box.scrollTop=0;
        inner.scrollTop=120;
        return {partial,nested,outside,hidden:pixels()};
        """));
    })()
    """)
  #expect((clipping["partial"] as? [Int])?.last == 50)
  #expect((clipping["nested"] as? [Int])?.last == 30)
  #expect((clipping["outside"] as? [Int]) == [])
  #expect((clipping["hidden"] as? [Int]) == [])
  let twoRoots = RegionRules(scope: .selectedRegions,
    watches: [.init(selector: ".valid, .alternative"), .init(selector: "aside")])
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, regions: twoRoots))
  let policy = CapturePolicy(options: options)
  let sample = twoRoots.script(BrowserWindowController.previewAction,
    live: true, beforeFiltering: BrowserWindowController.previewGeometry)
  for html in ["", "<canvas></canvas>", "<div style=background:red;height:80px></div>",
               "<img width=10 height=10 src=data:,synthetic>"] {
    let data = try await editor.evaluate("""
      document.body.innerHTML='<main class="valid">Actual</main><aside style="height:90px">\(html)</aside>';
      \(sample)
      """)
    let capture = try #require(PageLoad.decode(data, status: 200, policy: policy))
    #expect(capture.emptyRegions(2) == [1] && capture.textLines == ["Actual"])
  }
  _ = try await editor.evaluate("document.querySelector('aside').innerText='Previously present';({})")
  let present = try await editor.evaluate(sample)
  #expect(PageLoad.decode(present, status: 200, policy: policy)?.emptyRegions(2) == [])
  _ = try await editor.evaluate("document.querySelector('aside').innerText='';({})")
  let removed = try await editor.evaluate(sample)
  #expect(PageLoad.decode(removed, status: 200, policy: policy)?.emptyRegions(2) == [1])
  _ = try await editor.evaluate("document.querySelector('aside').className='alternative';({})")
  await #expect(throws: RegionValidationError.self) { _ = try await editor.evaluate(sample) }
  editor.navigated()
  #expect(editor.mode == .navigate && editor.state.handles == [0] && editor.state.focus == -1)
  editor.ready = true
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-escape-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  editor.store = store
  editor.runner = CheckRunner(store: store, loader: editor.loader, effects: CheckEffectsGroup(), now: Date.init,
    reportFailure: { _ in Issue.record("Unexpected check") })
  editor.exclusiveGeneration = { 1 }
  editor.done()
  let pending = editor.operation
  try #require(editor.locked)
  let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: controller.window.windowNumber, context: nil, characters: "\u{1b}",
    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
  overlay.interpretKeyEvents([escape])
  await pending?.value
  #expect(!editor.locked && !request.active && completions == 1)
  controller.closeWithoutCheck()
  #expect(completions == 1)
}

@MainActor @Test func excludedInteriorsAreDimmedLikeUnwatchedSpace() throws {
  let overlay = RegionOverlay(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
  overlay.watched = [NSRect(x: 20, y: 20, width: 260, height: 160)]
  overlay.ignored = [NSRect(x: 120, y: 50, width: 100, height: 100)]
  let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0))
  let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  NSColor.white.setFill()
  overlay.bounds.fill()
  overlay.draw(overlay.bounds)
  context.flushGraphics()
  let outside = try #require(bitmap.colorAt(x: 5, y: 100))
  let included = try #require(bitmap.colorAt(x: 75, y: 100))
  let excluded = try #require(bitmap.colorAt(x: 170, y: 100))
  #expect(outside.redComponent < included.redComponent)
  #expect(excluded.redComponent == outside.redComponent)
}
