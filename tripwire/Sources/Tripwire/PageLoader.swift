import AppKit
import Foundation
import TripwireCore
import WebKit

@MainActor protocol PageLoading: Sendable {
  func load(_ url: URL) async -> LoadResult
  func load(_ url: URL, options: WatchOptions) async -> LoadResult
}
extension PageLoading {
  func load(_ url: URL, options: WatchOptions) async -> LoadResult { await load(url) }
}
struct LoaderTiming: Sendable {
  var navigationTimeout: Duration = .seconds(30)
  var tick: Duration = .seconds(1)
  var stableTicks = 3
  var settleLimit: Duration = .seconds(40)
}
@MainActor final class PageLoader: PageLoading {
  typealias Evaluate = (WKWebView, String, @escaping @MainActor @Sendable (Any?, Error?) -> Void) -> Void
  private let dataStore: WKWebsiteDataStore
  private let timing: LoaderTiming
  private let evaluate: Evaluate
  init(
    dataStore: WKWebsiteDataStore, timing: LoaderTiming = LoaderTiming(),
    evaluate: @escaping Evaluate = { view, script, callback in
      view.evaluateJavaScript(script, completionHandler: callback)
    }
  ) {
    self.dataStore = dataStore
    self.timing = timing
    self.evaluate = evaluate
  }
  func makeConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    return configuration
  }
  /// Each call is its own load with its own window, so calls may overlap.
  func load(_ url: URL) async -> LoadResult {
    await load(url, options: .init())
  }
  func load(_ url: URL, options: WatchOptions) async -> LoadResult {
    await PageLoad(options: options, configuration: makeConfiguration(), timing: timing, evaluate: evaluate).load(url)
  }
}
@MainActor private final class PageLoad: NSObject, WKNavigationDelegate {
  private let options: WatchOptions
  private let configuration: WKWebViewConfiguration
  private let timing: LoaderTiming
  private let evaluate: PageLoader.Evaluate
  private var window: NSWindow?
  private var view: WKWebView?
  private var completion: CheckedContinuation<LoadResult, Never>?
  private var deadline: Task<Void, Never>?
  private var navigationDeadline: Task<Void, Never>?
  private var tickTask: Task<Void, Never>?
  private var settleTask: Task<Void, Never>?
  private var generation = 0
  private var loadID: UUID?
  private var currentNavigation: WKNavigation?
  private var status: Int?
  private var responseURL: URL?
  private var previous: [Int]?
  private var stable = 0
  private var capturing = false
  private var finishedNavigation = false
  init(
    options: WatchOptions, configuration: WKWebViewConfiguration, timing: LoaderTiming, evaluate: @escaping PageLoader.Evaluate
  ) {
    self.options = options
    self.configuration = configuration
    self.timing = timing
    self.evaluate = evaluate
  }
  func load(_ url: URL) async -> LoadResult {
    guard completion == nil else { return .failed(.network("A load is already in progress")) }
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        completion = continuation
        loadID = id
        guard !Task.isCancelled else {
          finish(.failed(.timeout))
          return
        }
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 1600)
        let window = NSWindow(
          contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        let view = WKWebView(
          frame: NSRect(x: 0, y: 0, width: 1280, height: 1600), configuration: configuration)
        view.navigationDelegate = self
        window.contentView = view
        self.window = window
        self.view = view
        status = nil
        responseURL = nil
        generation += 1
        window.orderFrontRegardless()
        deadline = Task { [weak self, timing] in
          try? await Task.sleep(for: timing.navigationTimeout + timing.settleLimit)
          guard !Task.isCancelled else { return }
          self?.finishAtDeadline(id)
        }
        navigationDeadline = Task { [weak self, timing] in
          try? await Task.sleep(for: timing.navigationTimeout)
          guard !Task.isCancelled else { return }
          self?.finish(.failed(.timeout), loadID: id)
        }
        view.load(URLRequest(url: url))
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.finish(.failed(.timeout), loadID: id) }
    }
  }
  private func finish(_ result: LoadResult, loadID expectedID: UUID? = nil) {
    guard let completion, expectedID == nil || expectedID == loadID else { return }
    self.completion = nil
    loadID = nil
    generation += 1
    currentNavigation = nil
    deadline?.cancel()
    navigationDeadline?.cancel()
    tickTask?.cancel()
    settleTask?.cancel()
    deadline = nil
    navigationDeadline = nil
    tickTask = nil
    settleTask = nil
    view?.stopLoading()
    view?.navigationDelegate = nil
    view = nil
    window?.close()
    window = nil
    completion.resume(returning: result)
  }
  private func finishAtDeadline(_ id: UUID) {
    guard id == loadID else { return }
    if finishedNavigation, let status, CheckEvaluator.refusalStatuses.contains(status),
      let url = view?.url ?? responseURL
    {
      finish(
        .loaded(
          Capture.make(status: status, finalURL: url.absoluteString, rawText: "", rawImages: [], quality: .statusOnly)),
        loadID: id)
    } else {
      finish(.failed(.timeout), loadID: id)
    }
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    guard webView === view, completion != nil else { return }
    generation += 1
    currentNavigation = navigation
    status = nil
    responseURL = nil
    tickTask?.cancel()
    settleTask?.cancel()
    capturing = false
    finishedNavigation = false
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    if webView === view, navigationResponse.isForMainFrame,
      let response = navigationResponse.response as? HTTPURLResponse
    {
      status = response.statusCode
      responseURL = response.url
    }
    decisionHandler(.allow)
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard webView === view, completion != nil, navigation === currentNavigation else { return }
    navigationDeadline?.cancel()
    navigationDeadline = nil
    finishedNavigation = true
    previous = nil
    stable = 0
    let token = generation
    settleTask = Task { [weak self, timing] in
      try? await Task.sleep(for: timing.settleLimit)
      guard !Task.isCancelled else { return }
      self?.capture(token)
    }
    scheduleTick(token)
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    fail(webView, navigation, error)
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) { fail(webView, navigation, error) }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === view else { return }
    finish(.failed(.network("Web content process terminated")))
  }
  private func fail(_ webView: WKWebView, _ navigation: WKNavigation?, _ error: Error) {
    guard webView === view, navigation === currentNavigation else { return }
    finish(.failed(.network(error.localizedDescription)))
  }
  /// Declares `shown(element, minimum)` and `readable(document)` for the settle and capture
  /// scripts. `shown` is the rendered-visibility rule: a box larger than `minimum` CSS pixels,
  /// computed visibility `visible`, and no `display: none` or zero opacity on the element or an
  /// ancestor in its own document. `readable` returns the document followed, in document order,
  /// by each shown iframe's same-origin document and its own frames. A cross-origin frame has no
  /// readable `contentDocument` and is skipped.
  private static let readableDocuments = """
    const shown = (e, minimum) => { const view = e.ownerDocument.defaultView, r = e.getBoundingClientRect();
      if (r.width <= minimum || r.height <= minimum || view.getComputedStyle(e).visibility !== 'visible') return false;
      for (let n = e; n; n = n.parentElement) { const s = view.getComputedStyle(n); if (s.display === 'none' || Number(s.opacity) === 0) return false; }
      return true; };
    const readable = d => [d, ...Array.from(d.querySelectorAll('iframe')).flatMap(f => {
      if (!shown(f, 0)) return [];
      let inner = null;
      try { inner = f.contentDocument; } catch (_) { return []; }
      return inner && inner.body ? readable(inner) : []; })];
    """
  private func scheduleTick(_ token: Int) {
    tickTask = Task { [weak self, timing] in
      try? await Task.sleep(for: timing.tick)
      guard !Task.isCancelled else { return }
      self?.tick(token)
    }
  }
  private func tick(_ token: Int) {
    guard token == generation, !capturing, let view else { return }
    evaluate(
      view,
      """
      window.scrollTo(0, document.documentElement.scrollHeight);
      (() => { \(Self.readableDocuments)
        return [document.documentElement.scrollHeight, readable(document).reduce((n, d) => n + d.body.innerText.length, 0)]; })()
      """
    ) { [weak self] value, error in
      guard let self, token == self.generation, !self.capturing else { return }
      guard error == nil, let values = value as? [Int], values.count == 2 else {
        self.captureFailure(error)
        return
      }
      self.stable = values == self.previous ? self.stable + 1 : 0
      self.previous = values
      if self.stable >= self.timing.stableTicks {
        self.capture(token)
      } else {
        self.scheduleTick(token)
      }
    }
  }
  private func capture(_ token: Int) {
    guard token == generation, !capturing, let view else { return }
    capturing = true
    tickTask?.cancel()
    settleTask?.cancel()
    evaluate(
      view,
      """
      (() => { if (!document.body) throw new Error('No readable body'); \(Self.readableDocuments)
        const documents = readable(document);
        return {text:documents.map(d => d.body.innerText).join('\\n'), url:location.href,
          images:documents.flatMap(d => Array.from(d.images)).filter(e => e.complete && e.naturalWidth && shown(e, 40)).map(e=>e.currentSrc || e.src)}; })()
      """
    ) { [weak self] value, error in
      guard let self, token == self.generation else { return }
      guard error == nil, let object = value as? [String: Any],
        let text = object["text"] as? String,
        let url = object["url"] as? String, let images = object["images"] as? [String]
      else {
        self.captureFailure(error)
        return
      }
      self.finish(
        .loaded(
          Capture.make(status: self.status ?? 0, finalURL: url, rawText: text, rawImages: images, options: self.options)))
    }
  }
  private func captureFailure(_ error: Error?) {
    if let status, CheckEvaluator.refusalStatuses.contains(status), let url = view?.url ?? responseURL {
      finish(
        .loaded(
          Capture.make(status: status, finalURL: url.absoluteString, rawText: "", rawImages: [], quality: .statusOnly)))
    } else {
      finish(.failed(.network(error?.localizedDescription ?? "No readable page")))
    }
  }
}
