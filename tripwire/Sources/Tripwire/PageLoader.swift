import AppKit
import Foundation
import TripwireCore
import WebKit

@MainActor protocol PageLoading: Sendable {
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult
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
      // Keep per-navigation WeakMaps and the bridge byte check independent of page scripts.
      view.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
        switch result {
        case .success(let value): callback(value, nil)
        case .failure(let error): callback(nil, error)
        }
      }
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
  func load(_ url: URL, policy: CapturePolicy = .init()) async -> LoadResult {
    await PageLoad(policy: policy, configuration: makeConfiguration(), timing: timing, evaluate: evaluate).load(url)
  }
}
@MainActor private final class PageLoad: NSObject, WKNavigationDelegate {
  private let policy: CapturePolicy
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
  private var previous: Int?
  private var step = 0
  private var waitingOnImage = false
  private var settleExpired = false
  private var stable = 0
  private var capturing = false
  private var finishedNavigation = false
  init(
    policy: CapturePolicy, configuration: WKWebViewConfiguration, timing: LoaderTiming, evaluate: @escaping PageLoader.Evaluate
  ) {
    self.policy = policy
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
    if settleExpired, finishedNavigation, let partial = incompleteCapture() {
      finish(.loaded(partial), loadID: id)
    } else if finishedNavigation, let status, CheckEvaluator.refusalStatuses.contains(status),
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
    step = 0
    waitingOnImage = false
    settleExpired = false
    previous = nil
    stable = 0
    let token = generation
    settleTask = Task { [weak self, timing] in
      try? await Task.sleep(for: timing.settleLimit)
      guard !Task.isCancelled else { return }
      self?.settleExpired = true
      self?.capture(token, timedOut: true)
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
  // Reuse the exact sampling inputs during extraction. A prior callback alone
  // cannot establish readiness for a document that may since have changed.
  private var sample: String {
    """
      const step = \(step), grace = \(timing.stableTicks);
      const state = window.__tripwireSample ??= { frames: new WeakMap(), next: 0, hidden: new WeakMap() };
      let hash = 2166136261, pending = false;
      function add(value) {
        const s = JSON.stringify(value);
        for (let i = 0; i < s.length; ++i) hash = Math.imul(hash ^ s.charCodeAt(i), 16777619);
      }
      const documents = readable(document);
      for (const d of documents) {
        const view = d.defaultView, root = d.documentElement;
        if (!state.frames.has(d)) state.frames.set(d, ++state.next);
        add([state.frames.get(d), d.URL, root.scrollHeight, root.scrollWidth,
             view.frameElement?.getBoundingClientRect(), d.body.innerText]);
        images: for (const e of d.images) {
          const source = e.currentSrc || e.getAttribute('src') || e.getAttribute('srcset');
          if (!source || view.getComputedStyle(e).visibility !== 'visible') continue;
          const r = e.getBoundingClientRect();
          if ([r.width, r.height].some(n => n > 0 && n <= 40)) continue;
          let hidden = !r.width || !r.height;
          for (let n = e; n; n = n.parentElement) {
            const style = view.getComputedStyle(n);
            if (style.display === 'none') continue images;
            if (!Number(style.opacity)) hidden = true;
          }
          if (hidden) {
            if (!state.hidden.has(e)) state.hidden.set(e, Math.max(2, step));
            if (step - state.hidden.get(e) < grace) pending = true;
            continue;
          }
          state.hidden.delete(e);
          add([source, r.x, r.y, r.width, r.height, e.complete, e.naturalWidth]);
          if (!e.complete || !e.naturalWidth) pending = true;
        }
      }
    """
  }
  private func tick(_ token: Int) {
    guard token == generation, !capturing, let view else { return }
    evaluate(
      view,
      """
      window.scrollTo(0, (document.documentElement.scrollHeight - innerHeight) * \(min(step, 2)) / 2);
      (() => { \(Self.readableDocuments)
        \(sample)
        return [hash, Number(pending)]; })()
      """
    ) { [weak self] value, error in
      guard let self, token == self.generation, !self.capturing else { return }
      guard error == nil, let values = value as? [Int], values.count == 2 else {
        self.captureFailure(error)
        return
      }
      self.waitingOnImage = values[1] != 0
      self.stable = self.step > 2 && values[0] == self.previous ? self.stable + 1 : 0
      self.previous = values[0]
      self.step += 1
      if !self.waitingOnImage && self.stable >= self.timing.stableTicks {
        self.capture(token)
      } else {
        self.scheduleTick(token)
      }
    }
  }
  private func capture(_ token: Int, timedOut: Bool = false) {
    guard token == generation, !capturing, let view else { return }
    capturing = true
    tickTask?.cancel()
    evaluate(
      view,
      """
      (() => { if (!document.body) throw new Error('No readable body'); \(Self.readableDocuments)
        \(sample)
        if (!\(timedOut) && (pending || hash !== \(previous ?? 0))) return {retry:true, pending};
        const result = {documents:documents.map(d => d.body.innerText), url:location.href,
          images:documents.flatMap(d => Array.from(d.images)).filter(e => e.complete && e.naturalWidth && shown(e, 40)).map(e=>e.currentSrc || e.src)};
        if (new TextEncoder().encode(JSON.stringify(result)).length > 16 * 1024 * 1024) return {overflow:true};
        return result; })()
      """
    ) { [weak self] value, error in
      guard let self, token == self.generation else { return }
      if let retry = value as? [String: Bool], retry["retry"] == true {
        self.waitingOnImage = retry["pending"] == true
        self.capturing = false
        self.stable = 0
        self.previous = nil
        if self.settleExpired { self.capture(token, timedOut: true) }
        else { self.scheduleTick(token) }
        return
      }
      if (value as? [String: Bool])?["overflow"] == true {
        self.finish(.loaded(Capture.make(status: self.status ?? 0,
          finalURL: self.view?.url?.absoluteString ?? "", documents: [], rawImages: [],
          policy: self.policy, reason: "capture exceeds 16 MiB")))
        return
      }
      guard error == nil, let object = value as? [String: Any],
        let documents = object["documents"] as? [String],
        let url = object["url"] as? String, let images = object["images"] as? [String]
      else {
        self.captureFailure(error)
        return
      }
      self.finish(
        .loaded(
          Capture.make(status: self.status ?? 0, finalURL: url, documents: documents,
            rawImages: images, policy: self.policy,
            reason: self.settleExpired ? self.settleReason : nil)))
    }
  }
  private var settleReason: String { waitingOnImage ? "image did not load" : "page did not settle" }
  private func incompleteCapture() -> Capture? {
    guard let status, CheckEvaluator.refusalStatuses.contains(status), let url = view?.url ?? responseURL
    else { return nil }
    return Capture.make(status: status, finalURL: url.absoluteString, documents: [], rawImages: [],
      policy: policy, reason: settleReason)
  }
  private func captureFailure(_ error: Error?) {
    if settleExpired, let partial = incompleteCapture() {
      finish(.loaded(partial))
      return
    }
    if let status, CheckEvaluator.refusalStatuses.contains(status), let url = view?.url ?? responseURL {
      finish(
        .loaded(
          Capture.make(status: status, finalURL: url.absoluteString, rawText: "", rawImages: [], quality: .statusOnly)))
    } else {
      finish(.failed(.network(error?.localizedDescription ?? "No readable page")))
    }
  }
}
