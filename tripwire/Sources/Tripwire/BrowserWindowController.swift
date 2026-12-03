import AppKit
import WebKit
import TripwireCore

@MainActor final class BrowserWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
  let page: PageRecord
  let webView: WKWebView
  let window: NSWindow
  private let closed: (BrowserWindowController) -> Void
  private var suppressClose = false
  private let address = NSTextField(labelWithString: "")
  init(page: PageRecord, dataStore: WKWebsiteDataStore, appearance: Appearance, load: (WKWebView, URLRequest) -> Void = { $0.load($1) }, closed: @escaping (BrowserWindowController) -> Void) {
    self.page = page; self.closed = closed
    let config = WKWebViewConfiguration(); config.websiteDataStore = dataStore
    webView = WKWebView(frame: .zero, configuration: config)
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 650), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    super.init()
    window.title = "Tripwire Browser"; window.isReleasedWhenClosed = false; window.delegate = self; window.appearance = Theme.appearance(appearance)
    webView.navigationDelegate = self; webView.uiDelegate = self
    let back = NSButton(title: "Back", target: self, action: #selector(goBack))
    let forward = NSButton(title: "Forward", target: self, action: #selector(goForward))
    let reload = NSButton(title: "Reload", target: self, action: #selector(reloadPage))
    let bar = NSStackView(views: [back, forward, reload, address]); bar.orientation = .horizontal; bar.spacing = 8
    let stack = NSStackView(views: [bar, webView]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8; stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    window.contentView = stack; bar.translatesAutoresizingMaskIntoConstraints = false; webView.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20), webView.widthAnchor.constraint(equalTo: bar.widthAnchor)])
    address.stringValue = page.url.absoluteString
    load(webView, URLRequest(url: page.url))
  }
  func show() { window.center(); window.makeKeyAndOrderFront(nil) }
  func closeWithoutCheck() { suppressClose = true; window.close() }
  func windowWillClose(_ notification: Notification) { if !suppressClose { closed(self) } }
  @objc private func goBack() { webView.goBack() }
  @objc private func goForward() { webView.goForward() }
  @objc private func reloadPage() { webView.reload() }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { address.stringValue = webView.url?.absoluteString ?? "" }
  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
    guard let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { decisionHandler(.cancel); return }
    if navigationAction.targetFrame == nil { webView.load(navigationAction.request); decisionHandler(.cancel) } else { decisionHandler(.allow) }
  }
}
