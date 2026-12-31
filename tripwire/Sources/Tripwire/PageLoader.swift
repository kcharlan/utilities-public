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
  static let evaluateScript: Evaluate = { view, script, callback in
    // Keep visibility history, per-navigation WeakMaps and byte checks isolated from page scripts.
    view.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
      switch result {
      case .success(let value): callback(value, nil)
      case .failure(let error): callback(nil, error)
      }
    }
  }
  init(
    dataStore: WKWebsiteDataStore, timing: LoaderTiming = LoaderTiming(),
    evaluate: @escaping Evaluate = PageLoader.evaluateScript
  ) {
    self.dataStore = dataStore
    self.timing = timing
    self.evaluate = evaluate
  }
  func makeConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    // Even a brief hidden interval can prevent a lazy image or fade-in from starting.
    // Remember it from document creation, including gaps between samples.
    configuration.userContentController.addUserScript(WKUserScript(source: """
      window.__tripwireWasHidden = document.visibilityState !== 'visible';
      document.addEventListener('visibilitychange', () => {
        if (document.visibilityState !== 'visible') window.__tripwireWasHidden = true;
      }, true);
      """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
    return configuration
  }
  // WebKit SPI. Without it, WebKit pauses any view whose window macOS reports as covered.
  private static let setDetection = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
  private static let getDetection = NSSelectorFromString("_windowOcclusionDetectionEnabled")
  static var displayAsleep: () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }

  static func keepRendering(_ view: WKWebView) {
    guard view.responds(to: setDetection), view.responds(to: getDetection) else { return }
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(view.method(for: setDetection), to: Setter.self)(view, setDetection, false)
  }

  static func canRender(_ view: WKWebView?) -> Bool {
    guard let view, let window = view.window, !displayAsleep() else { return false }
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    guard view.responds(to: setDetection), view.responds(to: getDetection),
      !unsafeBitCast(view.method(for: getDetection), to: Getter.self)(view, getDetection)
    else { return window.occlusionState.contains(.visible) }
    return window.isVisible
  }

  static func waitForVisibility(_ view: WKWebView, until limit: ContinuousClock.Instant) async -> Bool {
    while !canRender(view) {
      guard !Task.isCancelled, ContinuousClock.now < limit else { return false }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return !Task.isCancelled
  }

  func verify(_ url: URL, policy: CapturePolicy) async -> (LoadResult, RegionEvidence?) {
    let load = PageLoad(policy: policy, configuration: makeConfiguration(), timing: timing, evaluate: evaluate)
    load.live = true
    let result = await load.load(url)
    return (result, load.evidence)
  }

  /// Each call is its own load with its own window, so calls may overlap.
  func load(_ url: URL, policy: CapturePolicy = .init()) async -> LoadResult {
    await PageLoad(policy: policy, configuration: makeConfiguration(), timing: timing, evaluate: evaluate).load(url)
  }
}
struct RegionEvidence: Decodable, Equatable {
  let watches, exclusions: [String]
  let active: [Bool]

  func compare(_ other: Self, rules: RegionRules, saved: RegionRules?) throws -> [Int] {
    guard self == other, exclusions.count == rules.exclusions.count, active.count == exclusions.count,
      watches.count == rules.regionCount else {
      throw RegionValidationError.invalid("Regions or exclusions changed between loads. Review the selection.")
    }
    var available = saved?.exclusions ?? []
    var inactive = [Int]()
    for (i, row) in rules.exclusions.enumerated() {
      if let index = available.firstIndex(of: row) {
        available.remove(at: index)
        if !active[i] { inactive.append(i + 1) }
      } else if !active[i] {
        throw RegionValidationError.invalid("Exclusion \(i + 1) needs a visible match inside the selection.")
      }
    }
    return inactive
  }

  static func read(_ object: [String: Any]) -> Self? {
    guard let value = object["evidence"], let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }
}

@MainActor final class PageLoad: NSObject, WKNavigationDelegate {
  var live = false
  var evidence: RegionEvidence?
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
  private var previousLinks: Capture?
  private var step = 0
  private var waitingOnImage = false
  private var settleExpired = false
  private var missingIndices: [Int] = []
  private var missingFormTicks = 0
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
        // Keep the capture independent of the console. Floating above ordinary
        // windows also protects views where WebKit still detects occlusion.
        // Never activate the app or make the capture window key.
        window.canHide = false
        window.hidesOnDeactivate = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications,
                                     .ignoresCycle, .stationary]
        let view = WKWebView(
          frame: NSRect(x: 0, y: 0, width: 1280, height: 1600), configuration: configuration)
        PageLoader.keepRendering(view)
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
          // A cached document can start before AppKit has put this window on screen.
          // Wait for the window and a sleeping main display within the existing deadline.
          let limit = ContinuousClock.now + timing.navigationTimeout
          guard await PageLoader.waitForVisibility(view, until: limit) else {
            if !Task.isCancelled { self?.finish(.obscured, loadID: id) }
            return
          }
          view.load(URLRequest(url: url))
          try? await Task.sleep(until: limit, clock: .continuous)
          guard !Task.isCancelled else { return }
          self?.finish(.failed(.timeout), loadID: id)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.finish(.failed(.timeout), loadID: id) }
    }
  }
  private func finish(_ result: LoadResult, loadID expectedID: UUID? = nil) {
    guard let completion, expectedID == nil || expectedID == loadID else { return }
    let visible = PageLoader.canRender(view)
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
    if case .loaded = result, !visible { completion.resume(returning: .obscured) }
    else { completion.resume(returning: result) }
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
    previousLinks = nil
    stable = 0
    missingFormTicks = 0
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
      if (window.__tripwireWasHidden !== false || document.visibilityState !== 'visible')
        return {obscured:true};
      const step = \(step), grace = \(timing.stableTicks);
      const state = window.__tripwireSample ??= { frames: new WeakMap(), next: 0, hidden: new WeakMap() };
      let hash = 2166136261, pending = false;
      function add(value) {
        const s = JSON.stringify(value);
        for (let i = 0; i < s.length; ++i) hash = Math.imul(hash ^ s.charCodeAt(i), 16777619);
      }
      \(Countdown.settlingScript)
      if (segments) add(segments.map(settledText));
      for (const {d, root, text, images, index} of documents) {
        const view = d.defaultView, box = root.getBoundingClientRect();
        if (!state.frames.has(d)) state.frames.set(d, ++state.next);
        const layout = root === d.body ? d.documentElement : root;
        add([index, state.frames.get(d), d.URL, layout.scrollHeight, layout.scrollWidth,
             view.frameElement?.clientWidth, view.frameElement?.clientHeight, box.width, box.height, settledText(text)]);
        images: for (const e of images) {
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
          add([source, r.x - box.x, r.y - box.y, r.width, r.height, e.complete, e.naturalWidth]);
          if (!e.complete || !e.naturalWidth) pending = true;
        }
      }
    """
  }
  private static let positionRegion = """
    const positioned = Symbol.for('Tripwire.positioned');
    if (!document[positioned]) {
      const {root, frames} = watchNodes[0];
      root.scrollIntoView({behavior:'instant', block:'start', inline:'nearest'});
      for (let i = frames.length - 1; i >= 0; --i)
        frames[i].scrollIntoView({behavior:'instant', block:'nearest', inline:'nearest'});
      document[positioned] = true;
    }
    """

  private func tick(_ token: Int) {
    guard token == generation, !capturing, let view else { return }
    // The settle deadline can start extraction while this sample is in flight.
    // Until it returns, continuity through this tick is unproven.
    let priorMissingTicks = missingFormTicks
    missingFormTicks = 0
    let prefix: String, positioning: String
    switch policy.options.scrolling {
    case .fullPage:
      prefix = "window.scrollTo(0, (document.documentElement.scrollHeight - innerHeight) * \(min(step, 2)) / 2);\n"
      positioning = ""
    case .stayAtTop:
      prefix = ""
      positioning = ""
    case .selectedRegion:
      prefix = ""
      positioning = Self.positionRegion
    }
    let script = policy.options.linkRule != nil ? policy.linkScript() :
      policy.options.effectiveRegions.script(sample + "return [hash, Number(pending)];",
      search: policy.needsSearch, checking: true, beforeFiltering: positioning)
    evaluate(view, prefix + script) { [weak self] value, error in
      guard let self, token == self.generation else { return }
      let flags = value as? [String: Any] ?? [:]
      if flags["obscured"] as? Bool == true { self.finish(.obscured); return }
      let sampling = self.step > 2
      if sampling, error == nil, flags["regionError"] is String, let indices = self.missingForm(flags) {
        self.missingFormTicks = indices == self.missingIndices ? priorMissingTicks + 1 : 1
        self.missingIndices = indices
      }
      guard !self.capturing else { return }
      // All modes advance through the same warm-up, even with missing targets.
      self.step += 1
      if flags["regionError"] is String {
        self.previous = nil
        self.previousLinks = nil
        self.stable = 0
        self.scheduleTick(token)
        return
      }
      if self.policy.options.linkRule != nil {
        guard error == nil, let links = Self.decode(flags, status: self.status ?? 0, policy: self.policy) else {
          if flags["overflow"] as? Bool == true { self.captureFailure(RegionValidationError.invalid("Capture exceeds 16 MiB.")) }
          else { self.captureFailure(error) }
          return
        }
        self.stable = sampling && self.sameLinks(links) ? self.stable + 1 : 0
        self.previousLinks = links
      } else if error == nil, let values = value as? [Int], values.count == 2 {
        self.waitingOnImage = values[1] != 0
        self.stable = sampling && values[0] == self.previous ? self.stable + 1 : 0
        self.previous = values[0]
      } else {
        self.captureFailure(error)
        return
      }
      if !self.waitingOnImage && self.stable >= self.timing.stableTicks {
        self.capture(token)
      } else {
        self.scheduleTick(token)
      }
    }
  }
  private func sameLinks(_ sample: Capture) -> Bool {
    previousLinks == sample && previousLinks?.auth == sample.auth
  }
  private func capture(_ token: Int, timedOut: Bool = false) {
    guard token == generation, !capturing, let view else { return }
    capturing = true
    tickTask?.cancel()
    evaluate(
      view,
      policy.options.linkRule != nil ? policy.linkScript() : policy.options.effectiveRegions.script(sample + """
        if (!\(timedOut) && (pending || hash !== \(previous ?? 0))) return {retry:true, pending};
        \(live ? "return {...capture(),evidence};" : "return capture();")
        """, search: policy.needsSearch, checking: true, live: live,
          beforeFiltering: live ? RegionRules.picker + RegionRules.evidence : "")
    ) { [weak self] value, error in
      guard let self, token == self.generation else { return }
      let flags = value as? [String: Any] ?? [:]
      if flags["obscured"] as? Bool == true { self.finish(.obscured); return }
      let links = self.policy.options.linkRule == nil ? nil :
        Self.decode(flags, status: self.status ?? 0, policy: self.policy,
          reason: self.settleExpired ? self.settleReason : nil)
      let changedLinks = !self.settleExpired && links.map { !self.sameLinks($0) } == true
      if flags["retry"] as? Bool == true || changedLinks {
        self.waitingOnImage = flags["pending"] as? Bool == true
        self.capturing = false
        self.stable = 0
        self.previous = nil
        self.previousLinks = nil
        if self.settleExpired { self.capture(token, timedOut: true) }
        else { self.scheduleTick(token) }
        return
      }
      if let reason = flags["regionError"] as? String ??
        (flags["overflow"] as? Bool == true ? "capture exceeds 16 MiB" : nil) {
        var capture = Capture.make(status: self.status ?? 0,
          finalURL: self.view?.url?.absoluteString ?? "", documents: [], rawImages: [],
          policy: self.policy, reason: reason)
        if timedOut, flags["regionError"] is String, self.missingForm(flags) == self.missingIndices,
           self.missingFormTicks >= self.timing.stableTicks {
          capture.auth = AuthEvidence(form: true, missingTarget: true)
        }
        self.finish(.loaded(capture))
        return
      }
      guard error == nil, let capture = links ?? Self.decode(flags, status: self.status ?? 0,
        policy: self.policy, reason: self.settleExpired ? self.settleReason : nil) else {
        self.captureFailure(error)
        return
      }
      if self.live { self.evidence = RegionEvidence.read(flags) }
      self.finish(.loaded(capture))
    }
  }
  static func decode(_ object: [String: Any], status: Int, policy: CapturePolicy, reason: String? = nil) -> Capture? {
    guard let url = object["url"] as? String else { return nil }
    var capture: Capture
    if policy.options.linkRule != nil {
      guard let keys = object["keys"] as? [String],
        let links = Capture.links(status: status, finalURL: url, keys: keys,
          listText: object["listText"] as? String, policy: policy, reason: reason) else { return nil }
      capture = links
    } else {
      guard let documents = object["documents"] as? [String], let images = object["images"] as? [String] else { return nil }
      capture = Capture.make(status: status, finalURL: url, documents: documents,
        rawImages: images, policy: policy, documentRegions: object["documentRegions"] as? [Int],
        imageRegions: object["imageRegions"] as? [Int], searchSegments: object["segments"] as? [String],
        deliveryHint: DeliveryHint(object["delivery"]), reason: reason)
    }
    if capture.quality == .complete {
      capture.auth.readable = flag(object["readable"]) == true
      capture.auth.form = flag(object["form"])
      if let member = flag(object["member"]), let guest = flag(object["guest"]), !(member && guest) {
        capture.auth.control = member ? .member : guest ? .guest : .absent
      }
    }
    return capture
  }
  private static func flag(_ field: Any?) -> Bool? {
    guard let value = field as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return value.boolValue
  }
  private func missingForm(_ flags: [String: Any]) -> [Int]? {
    guard Self.flag(flags["form"]) == true else { return nil }
    if let rule = policy.options.linkRule {
      // Keep each missing step distinct through the deadline. Alternating
      // between an absent list and zero matches is not a stable signal.
      let steps = rule.scope.map(\.rawValue) + (rule.container == nil ? [] : ["list container"]) + ["matches"]
      guard let step = flags["missingLink"] as? String, let index = steps.firstIndex(of: step) else { return nil }
      return [index]
    }
    guard Self.flag(flags["missingTarget"]) == true,
          let indices = flags["missingIndices"] as? [Int], !indices.isEmpty,
          indices.allSatisfy(policy.options.effectiveRegions.watches.indices.contains)
    else { return nil }
    return indices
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
