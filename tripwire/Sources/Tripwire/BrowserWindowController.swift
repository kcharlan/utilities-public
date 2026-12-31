import AppKit
import WebKit
import TripwireCore

private final class PickingWebView: WKWebView {
  weak var editor: RegionEditor?
  override var acceptsFirstResponder: Bool {
    if let editor, editor.mode != .navigate || editor.locked { return false }
    return super.acceptsFirstResponder
  }
}

private final class BrowserLabel: NSTextField {
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: super.intrinsicContentSize.height)
  }
}

@MainActor final class BrowserWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
  let editor: RegionEditor?
  let page: PageRecord
  let webView: WKWebView
  let window: NSWindow
  private let closed: (BrowserWindowController) -> Void
  private var suppressClose = false
  private let address = BrowserLabel(labelWithString: "")
  private let previewStatus = BrowserLabel(wrappingLabelWithString: "")
  private var adjustingFrame = false
  private var transitioning = false
  private var currentNavigation: WKNavigation?
  private var observing = false
  init(page: PageRecord, dataStore: WKWebsiteDataStore, appearance: Appearance, editor: RegionEditor? = nil, load: (WKWebView, URLRequest) -> Void = { $0.load($1) }, closed: @escaping (BrowserWindowController) -> Void) {
    self.page = page; self.closed = closed
    self.editor = editor
    let config = editor?.loader.makeConfiguration() ?? WKWebViewConfiguration(); config.websiteDataStore = dataStore
    if let editor {
      let picker = PickingWebView(frame: .zero, configuration: config)
      PageLoader.keepRendering(picker)
      picker.editor = editor
      webView = picker
    } else { webView = WKWebView(frame: .zero, configuration: config) }
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    super.init()
    window.title = "Tripwire Browser"; window.isReleasedWhenClosed = false; window.delegate = self; window.appearance = Theme.appearance(appearance)
    webView.navigationDelegate = self; webView.uiDelegate = self
    address.usesSingleLineMode = true
    address.lineBreakMode = .byTruncatingMiddle
    previewStatus.maximumNumberOfLines = 4
    for label in [address, previewStatus] {
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    let back = NSButton(title: "Back", target: self, action: #selector(goBack))
    let forward = NSButton(title: "Forward", target: self, action: #selector(goForward))
    let reload = NSButton(title: "Reload", target: self, action: #selector(reloadPage))
    let bar = NSStackView(views: [back, forward, reload, address]); bar.orientation = .horizontal; bar.spacing = 8
    let stack = NSStackView(views: [bar, webView]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8; stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    window.contentView = stack; bar.translatesAutoresizingMaskIntoConstraints = false; webView.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20), webView.widthAnchor.constraint(equalTo: bar.widthAnchor)])
    setAddress(page.url)
    if let editor {
      window.title = editor.pickingLinks ? "Choose links" : "Edit regions"
      window.contentMinSize = NSSize(width: 665, height: 390)
      editor.install(self, stack: stack)
    } else { load(webView, URLRequest(url: page.url)) }
  }
  func setAddress(_ url: URL?) { address.stringValue = url?.absoluteString ?? "" }
  func enablePreview() {
    guard let stack = window.contentView as? NSStackView else { return }
    window.title = "Tripwire Preview"
    let button = NSButton(title: "Run Preview", target: self, action: #selector(preview))
    let row = NSStackView(views: [button, previewStatus])
    stack.insertArrangedSubview(row, at: 1)
    row.widthAnchor.constraint(equalTo: webView.widthAnchor).isActive = true
    previewStatus.stringValue = "Run after loading. Green includes content. Magenta excludes it."
  }

  @objc private func preview() {
    let policy = CapturePolicy(options: page.options, phrase: page.phrase)
    let script = policy.options.effectiveRegions.script(Self.previewAction, preview: true, search: policy.needsSearch, beforeFiltering: Self.previewGeometry)
    webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
      guard let self else { return }
      do {
        let value = try result.get() as? [String: Any]
        guard let lines = value?["documents"] as? [String], let images = value?["images"] as? [String],
          let url = value?["url"] as? String, let included = value?["included"] as? Int,
          let excluded = value?["excluded"] as? Int
        else {
          previewStatus.stringValue = value?["regionError"] as? String ??
            (value?["overflow"] as? Bool == true ? "Capture exceeds 16 MiB." : "No readable page.")
          return
        }
        let capture = Capture.make(status: 200, finalURL: url, documents: lines, rawImages: images,
          policy: policy, documentRegions: value?["documentRegions"] as? [Int],
          imageRegions: value?["imageRegions"] as? [Int], searchSegments: value?["segments"] as? [String])
        var summary = "\(included) included (green), \(excluded) excluded (magenta). \(capture.textLines.count) lines, \(capture.imageURLs.count) images."
        if let required = page.options.requiredText, !Comparison.contains(capture, phrase: required) {
          summary += " Required text missing."
        }
        if let phrase = page.phrase {
          summary += Comparison.contains(capture, phrase: phrase) ? " Phrase found." : " Phrase missing."
        }
        previewStatus.stringValue = capture.incompleteReason ?? summary
        if let value { Task { await self.showPreview(capture, policy, value) } }
      } catch { previewStatus.stringValue = error.localizedDescription }
    }
  }
  static func fitted(_ frame: NSRect, to visible: NSRect?, center: Bool) -> NSRect {
    guard let visible else { return frame }
    var result = frame
    result.size.width = min(frame.width, visible.width)
    result.size.height = min(frame.height, visible.height)
    result.origin.x = center ? visible.midX - result.width / 2
      : min(max(frame.minX, visible.minX), visible.maxX - result.width)
    result.origin.y = center ? visible.midY - result.height / 2
      : min(max(frame.minY, visible.minY), visible.maxY - result.height)
    return result
  }

  func show(on screen: NSScreen? = nil) {
    window.contentView?.layoutSubtreeIfNeeded()
    fit(on: screen, center: true)
    window.makeKeyAndOrderFront(nil)
    editor?.retry()
    observing = true
    NotificationCenter.default.addObserver(self, selector: #selector(windowDidChangeScreen(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  private func fit(on screen: NSScreen?, center: Bool) {
    guard !adjustingFrame, !transitioning, !window.styleMask.contains(.fullScreen),
      !window.inLiveResize else { return }
    let screens = NSScreen.screens
    let target = screen.flatMap { screens.contains($0) ? $0 : nil } ?? NSScreen.main ?? screens.first
    let frame = Self.fitted(window.frame, to: target?.visibleFrame, center: center)
    guard frame != window.frame else { return }
    adjustingFrame = true
    defer { adjustingFrame = false }
    window.setFrame(frame, display: true)
  }

  private func refit() {
    if observing { fit(on: window.screen, center: false) }
  }
  func windowDidChangeScreen(_ notification: Notification) { refit() }
  func windowDidEndLiveResize(_ notification: Notification) { refit() }
  func windowWillEnterFullScreen(_ notification: Notification) { transitioning = true }
  func windowWillExitFullScreen(_ notification: Notification) { transitioning = true }
  func windowDidEnterFullScreen(_ notification: Notification) { transitioning = false }
  func windowDidExitFullScreen(_ notification: Notification) { transitioning = false; refit() }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) { transitioning = false; refit() }
  func windowDidFailToExitFullScreen(_ window: NSWindow) { transitioning = false }
  func closeWithoutCheck() { suppressClose = true; window.close() }
  func windowWillClose(_ notification: Notification) {
    if let sheet = window.attachedSheet { window.endSheet(sheet) }
    editor?.stop()
    if editor != nil { webView.navigationDelegate = nil; webView.uiDelegate = nil }
    observing = false
    NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
    if !suppressClose { closed(self) }
  }
  @objc private func goBack() { guard editor?.locked != true else { return }; webView.goBack() }
  @objc private func goForward() { guard editor?.locked != true else { return }; webView.goForward() }
  @objc private func reloadPage() { guard editor?.locked != true else { return }; webView.reload() }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    currentNavigation = navigation
    editor?.navigated()
  }
  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
               decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
    if response.isForMainFrame { editor?.status = (response.response as? HTTPURLResponse)?.statusCode ?? 0 }
    decisionHandler(.allow)
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    guard navigation === currentNavigation else { return }
    editor?.interrupt("Navigation failed. Choose Retry.")
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard navigation === currentNavigation else { return }
    editor?.interrupt("Loading failed. Choose Retry.")
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard editor == nil || navigation === currentNavigation else { return }
    setAddress(webView.url)
    editor?.loaded()
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    editor?.navigated()
    editor?.message = "Page unavailable. Choose Retry."
  }
  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
    // A nil target opens a new window, which this browser normally routes into its main frame.
    if editor?.locked == true, navigationAction.targetFrame?.isMainFrame != false {
      editor?.interrupt("Navigation interrupted verification. Retry.")
      decisionHandler(.cancel)
      return
    }
    guard let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { decisionHandler(.cancel); return }
    if navigationAction.targetFrame == nil { webView.load(navigationAction.request); decisionHandler(.cancel) } else { decisionHandler(.allow) }
  }
}
