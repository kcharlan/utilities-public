import AppKit
import Foundation
@preconcurrency import Network
import TripwireCore
import WebKit

final class FixtureServer: @unchecked Sendable {
  let listener: NWListener
  let queue = DispatchQueue(label: "synthetic.loopback")
  private let lock = NSLock()
  private var connections: [NWConnection] = []
  private var unexpected: [String] = []
  private var served: [String] = []
  /// Port of a second loopback listener; a different port is a different origin.
  private var crossOriginPort: UInt16 = 0
  func setCrossOriginPort(_ port: UInt16) {
    lock.lock()
    crossOriginPort = port
    lock.unlock()
  }
  func servedPaths() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    return served
  }
  init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
    listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
  }
  func start() async throws -> UInt16 {
    try await withCheckedThrowingContinuation { continuation in
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          continuation.resume(returning: self.listener.port!.rawValue)
          self.listener.stateUpdateHandler = nil
        case .failed(let error):
          continuation.resume(throwing: error)
          self.listener.stateUpdateHandler = nil
        default: break
        }
      }
      listener.start(queue: queue)
    }
  }
  private func accept(_ connection: NWConnection) {
    lock.lock()
    connections.append(connection)
    lock.unlock()
    connection.start(queue: queue)
    connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
      [weak self] data, _, _, _ in
      guard let self, let data, let request = String(data: data, encoding: .utf8),
        let path = request.components(separatedBy: " ").dropFirst().first
      else {
        connection.cancel()
        return
      }
      if path == "/hang" { return }
      if path == "/refusal-hang" {
        connection.send(
          content: Data(
            "HTTP/1.1 403 Forbidden\r\nContent-Length: 100\r\nContent-Type: text/html\r\n\r\n".utf8),
          completion: .contentProcessed { _ in })
        return
      }
      if path == "/disconnect" {
        connection.cancel()
        return
      }
      self.lock.lock()
      self.served.append(path)
      let crossOrigin = "http://127.0.0.1:\(self.crossOriginPort)"
      self.lock.unlock()
      let status: String
      let type: String
      let body: String
      var extra = ""
      self.lock.lock()
      let serial = self.served.count
      self.lock.unlock()
      switch path {
      case "/sweep":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body><div id="label">AAAA</div>
          <div style="height:8000px"></div><img id="middle" width="60" height="60">
          <div style="height:8000px"></div>
          <img id="fade" width="60" height="60" style="opacity:0" src="/fade.svg">
          <img id="late" width="60" height="60" style="opacity:0" src="/transparent.svg">
          <script>
          window.__tripwireSample='page script';
          new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) middle.src='/lazy.svg' }).observe(middle);
          let started=false;
          window.onscroll=()=>{if (!started && scrollY > 12000) {
            started=true;
            setTimeout(()=>{label.textContent='BBBB';fade.style.opacity=1},110);
            setTimeout(()=>label.textContent='CCCC',245);
            setTimeout(()=>late.style.opacity=1,2000);
          }};
          </script></body>
          """
      case "/ticker", "/broken", "/pending", "/hidden", "/huge":
        status = "200 OK"
        type = "text/html"
        let action = [
          "/ticker": "let i=0;setInterval(()=>label.textContent='Edition '+(++i),30)",
          "/broken": "photo.src='/favicon.ico'",
          "/pending": "setTimeout(()=>photo.src='/hang',25)",
          "/hidden": "photo.style.opacity=0;setTimeout(()=>photo.src='/hang',25)",
          "/huge": "label.textContent='界'.repeat(5600000)"
        ][path]!
        body = "<!doctype html><body><div id='label'>Fixture</div><img id='photo' width='80' height='80'><script>\(action)</script></body>"
      case "/near-limit":
        status = "200 OK"
        type = "text/html"
        body = "<!doctype html><body>" + (1..<Capture.maxLines).map { i in
          "<div>synthetic \(i)</div>" + (i == Capture.maxLines / 2
            ? "<img width='60' height='60' src='/visible.svg'>" : "")
        }.joined() + "</body>"
      case "/concurrent":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body><div id="vis"></div><div id="raf"></div><div style="height:3000px"></div>\
          <img id="fade" width="80" height="80" src="/fade.svg" style="opacity:0;transition:opacity .2s">\
          <img loading="lazy" width="80" height="80" src="/lazy.svg"><div id="io"></div>\
          <script>const $=id=>document.getElementById(id);let frames=0;const f=()=>{frames++;requestAnimationFrame(f)};requestAnimationFrame(f);\
          setTimeout(()=>{$('raf').innerText='raf:'+(frames>=20?'active':'starved');$('vis').innerText='visibility:'+document.visibilityState},1000);\
          new IntersectionObserver(es=>{if(es.some(e=>e.isIntersecting)){$('io').innerText='io:fired';$('fade').style.opacity=1}}).observe($('fade'));</script></body>
          """
      case "/token":
        status = "200 OK"
        type = "text/html"
        extra = "Cache-Control: max-age=3600\r\n"
        body = "<!doctype html><body><p>synthetic token \(serial)</p></body>"
      case "/shell":
        status = "200 OK"
        type = "text/html"
        body =
          "<!doctype html><body><iframe width=\"600\" height=\"400\" src=\"/framed\"></iframe></body>"
      case "/framed":
        status = "200 OK"
        type = "text/html"
        body =
          "<!doctype html><body><p>synthetic framed text</p><img width=\"60\" height=\"60\" src=\"/framed.svg\"></body>"
      case "/nested":
        status = "200 OK"
        type = "text/html"
        body =
          "<!doctype html><body><p>synthetic outer start</p><iframe width=\"600\" height=\"400\" src=\"/nested-middle\"></iframe><p>synthetic outer end</p></body>"
      case "/nested-middle":
        status = "200 OK"
        type = "text/html"
        body =
          "<!doctype html><body><p>synthetic middle</p><iframe width=\"400\" height=\"200\" src=\"/nested-inner\"></iframe></body>"
      case "/nested-inner":
        status = "200 OK"
        type = "text/html"
        body = "<!doctype html><body><p>synthetic inner</p></body>"
      case "/cross":
        status = "200 OK"
        type = "text/html"
        body =
          "<!doctype html><body><p>synthetic cross host</p><iframe width=\"600\" height=\"400\" src=\"\(crossOrigin)/cross-frame\"></iframe></body>"
      case "/cross-frame":
        status = "200 OK"
        type = "text/html"
        body = "<!doctype html><body><p>synthetic cross-origin text</p></body>"
      case "/hidden-frames":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body><p>synthetic hidden host</p>\
          <iframe style="display:none" width="600" height="400" src="/hidden-frame"></iframe>\
          <iframe style="opacity:0" width="600" height="400" src="/hidden-frame"></iframe>\
          <iframe style="visibility:hidden" width="600" height="400" src="/hidden-frame"></iframe>\
          <iframe style="border:0" width="0" height="0" src="/hidden-frame"></iframe>\
          <div style="opacity:0"><iframe width="600" height="400" src="/hidden-frame"></iframe></div>\
          <iframe width="600" height="400" src="/final"></iframe></body>
          """
      case "/hidden-frame":
        status = "200 OK"
        type = "text/html"
        body = "<!doctype html><body><p>synthetic hidden frame text</p></body>"
      case "/":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body><div id="visibility"></div><img width="60" height="60" src="/visible.svg"><img width="40" height="60" src="/small.svg"><img style="opacity:0" width="60" height="60" src="/transparent.svg"><div style="opacity:0"><img width="60" height="60" src="/parent-hidden.svg"></div><div style="visibility:hidden"><img style="visibility:visible" width="60" height="60" src="/override.svg"></div><div style="height:2500px"></div><div id="lazy"></div><script>document.getElementById('visibility').innerText='visibility:'+document.visibilityState; window.onscroll=()=>document.getElementById('lazy').innerText='synthetic lazy';</script></body>
          """
      case "/visible.svg", "/small.svg", "/transparent.svg", "/parent-hidden.svg", "/override.svg",
        "/framed.svg", "/fade.svg", "/lazy.svg":
        status = "200 OK"
        type = "image/svg+xml"
        body =
          "<svg xmlns='http://www.w3.org/2000/svg' width='60' height='60'><rect width='60' height='60' fill='red'/></svg>"
      case "/replace":
        status = "200 OK"
        type = "text/html"
        body = "<script>location.replace('/final')</script>"
      case "/replace-hang":
        status = "200 OK"
        type = "text/html"
        body = "<body>synthetic<script>setTimeout(()=>location.replace('/hang'),10)</script></body>"
      case "/final":
        status = "200 OK"
        type = "text/html"
        body = "<body>synthetic final</body>"
      case "/stuck":
        status = "200 OK"
        type = "text/html"
        body = "<body>synthetic<script>setTimeout(()=>{while(true){}},10)</script></body>"
      case "/refusal":
        status = "403 Forbidden"
        type = "text/html"
        body = ""
      case "/refusal-body":
        status = "403 Forbidden"
        type = "text/html"
        body =
          "<!doctype html><body><p>synthetic refusal text</p><iframe width=\"600\" height=\"400\" src=\"/framed\"></iframe></body>"
      case "/refusal-redirect":
        status = "403 Forbidden"
        type = "text/html"
        body = "<script>location.replace('/final')</script>"
      case "/favicon.ico":
        status = "404 Not Found"
        type = "text/plain"
        body = ""
      default:
        self.lock.lock()
        self.unexpected.append(path)
        self.lock.unlock()
        status = "404 Not Found"
        type = "text/plain"
        body = ""
      }
      let bytes = Data(body.utf8)
      let head =
        "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n\(extra)Content-Length: \(bytes.count)\r\nConnection: close\r\n\r\n"
      connection.send(
        content: Data(head.utf8) + bytes, completion: .contentProcessed { _ in connection.cancel() }
      )
    }
  }
  func finish() -> [String] {
    listener.cancel()
    lock.lock()
    defer { lock.unlock() }
    connections.forEach { $0.cancel() }
    return unexpected
  }
}
@MainActor func mainCPU() throws -> Int64 {
  var info = thread_basic_info()
  var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
  let port = mach_thread_self()
  defer { mach_port_deallocate(mach_task_self_, port) }
  let capacity = Int(count)
  let result = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
      thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
    }
  }
  guard result == KERN_SUCCESS else { throw NSError(domain: "thread_info", code: Int(result)) }
  return [info.user_time, info.system_time].reduce(Int64(0)) {
    $0 + Int64($1.seconds) * 1_000_000 + Int64($1.microseconds)
  }
}

@MainActor func benchmark(_ url: URL, checks: Int) async throws {
  let loader = PageLoader(dataStore: .nonPersistent())
  let start = ContinuousClock.now
  let initialCPU = try mainCPU()
  let tasks = (0..<(checks * 2)).map { i in
    Task {
      if i % 2 == 1 { try await Task.sleep(for: .seconds(3)) }
      return await loader.load(url)
    }
  }
  var missing = 0
  for task in tasks {
    guard case .loaded(let page) = try await task.value else {
      missing += Capture.maxLines
      continue
    }
    missing += Capture.maxLines - 1 - Set(page.textLines).count
    if !page.imageURLs.contains(where: { $0.hasSuffix("/visible.svg") }) { missing += 1 }
  }
  let cpu = try mainCPU() - initialCPU
  let elapsed = ContinuousClock.now - start
  var usage = rusage()
  guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw NSError(domain: "getrusage", code: 1) }
  print("BENCH checks=\(checks) wall=\(elapsed) rssBytes=\(usage.ru_maxrss) mainUs=\(cpu) missing=\(missing)")
}

@MainActor func run() async throws {
  let server = try FixtureServer()
  defer {
    let unexpected = server.finish()
    if !unexpected.isEmpty {
      fputs("Unexpected routes: \(unexpected)\n", stderr)
      exit(1)
    }
  }
  let crossServer = try FixtureServer()
  defer {
    let unexpected = crossServer.finish()
    if !unexpected.isEmpty {
      fputs("Unexpected cross-origin routes: \(unexpected)\n", stderr)
      exit(1)
    }
  }
  let port = try await server.start()
  server.setCrossOriginPort(try await crossServer.start())
  func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
  if let argument = CommandLine.arguments.dropFirst().first, let checks = Int(argument), [1, 4].contains(checks) {
    return try await benchmark(url("/near-limit"), checks: checks)
  }
  let timing = LoaderTiming(
    navigationTimeout: .seconds(3), tick: .milliseconds(100), stableTicks: 2,
    settleLimit: .seconds(3))
  let dataStore = WKWebsiteDataStore.nonPersistent()
  let loader = PageLoader(dataStore: dataStore, timing: timing)
  let config = loader.makeConfiguration()
  guard config.websiteDataStore === dataStore, !config.websiteDataStore.isPersistent else {
    throw NSError(domain: "data store identity", code: 1)
  }
  let identityView = WKWebView(frame: .zero, configuration: config)
  let defaultConfig = WKWebViewConfiguration()
  defaultConfig.websiteDataStore = .nonPersistent()
  let defaultView = WKWebView(frame: .zero, configuration: defaultConfig)
  guard config.applicationNameForUserAgent == nil,
    identityView.customUserAgent == defaultView.customUserAgent
  else { throw NSError(domain: "identity", code: 1) }
  guard case .loaded(let page) = await loader.load(url("/")), page.status == 200,
    page.textLines.contains("synthetic lazy"), page.textLines.contains("visibility:visible"),
    Set(page.imageURLs)
      == Set([url("/visible.svg").absoluteString, url("/override.svg").absoluteString])
  else { throw NSError(domain: "render", code: 1) }
  print("visibility: \(page.textLines.filter { $0.hasPrefix("visibility:") })")
  func framed(_ path: String) async -> Capture? {
    let result = await loader.load(url(path))
    print("\(path): \(result)")
    if case .loaded(let capture) = result { return capture }
    return nil
  }
  guard let shell = await framed("/shell"), shell.status == 200,
    shell.textLines == ["synthetic framed text"],
    shell.imageURLs == [url("/framed.svg").absoluteString]
  else { throw NSError(domain: "same-origin iframe", code: 1) }
  guard let nested = await framed("/nested"),
    nested.textLines == [
      "synthetic outer start", "synthetic outer end", "synthetic middle", "synthetic inner",
    ]
  else { throw NSError(domain: "nested same-origin iframes", code: 1) }
  guard let cross = await framed("/cross"), cross.status == 200,
    cross.textLines == ["synthetic cross host"], crossServer.servedPaths().contains("/cross-frame")
  else { throw NSError(domain: "cross-origin iframe", code: 1) }
  guard let hidden = await framed("/hidden-frames"),
    hidden.textLines == ["synthetic hidden host", "synthetic final"]
  else { throw NSError(domain: "hidden iframes", code: 1) }
  guard case .loaded(let replacement) = await loader.load(url("/replace")),
    replacement.finalURL.hasSuffix("/final"), replacement.textLines.contains("synthetic final")
  else { throw NSError(domain: "replacement", code: 1) }
  guard case .loaded(let refusal) = await loader.load(url("/refusal")), refusal.status == 403,
    refusal.textLines.isEmpty, refusal.quality == .complete
  else { throw NSError(domain: "refusal", code: 1) }
  let failedExtraction = PageLoader(dataStore: dataStore, timing: timing,
    evaluate: { _, _, callback in callback(nil, NSError(domain: "synthetic extraction", code: 1)) })
  guard case .loaded(let fallback) = await failedExtraction.load(url("/refusal-body")),
    fallback.status == 403, fallback.quality == .statusOnly, fallback.textLines.isEmpty
  else { throw NSError(domain: "refusal extraction quality", code: 1) }
  guard let refusalBody = await framed("/refusal-body"), refusalBody.status == 403,
    refusalBody.textLines == ["synthetic refusal text", "synthetic framed text"],
    refusalBody.imageURLs == [url("/framed.svg").absoluteString]
  else { throw NSError(domain: "refusal with body", code: 1) }
  guard case .loaded(let redirected) = await loader.load(url("/refusal-redirect")),
    redirected.status == 200, redirected.finalURL.hasSuffix("/final")
  else { throw NSError(domain: "refusal replacement", code: 1) }
  let readiness = PageLoader(dataStore: dataStore, timing: LoaderTiming(
    navigationTimeout: .seconds(4), tick: .milliseconds(100), stableTicks: 2,
    settleLimit: .milliseconds(1400)))
  guard case .loaded(let sweep) = await readiness.load(url("/sweep")), sweep.quality == .complete,
    sweep.textLines == ["CCCC"], sweep.imageURLs == [url("/lazy.svg").absoluteString, url("/fade.svg").absoluteString]
  else { throw NSError(domain: "middle lazy, equal-length swap and fade", code: 1) }
  for (route, reason) in [("/ticker", "page did not settle"), ("/broken", "image did not load"),
                          ("/pending", "image did not load"), ("/huge", "capture exceeds 16 MiB")] {
    guard case .loaded(let result) = await readiness.load(url(route)),
      result.quality == .incomplete, result.incompleteReason == reason
    else { throw NSError(domain: "incomplete capture \(route)", code: 1) }
  }
  guard case .loaded(let hidden) = await readiness.load(url("/hidden")), hidden.quality == .complete,
    hidden.imageURLs.isEmpty else { throw NSError(domain: "transparent pending image", code: 1) }
  guard case .loaded(let documents) = await loader.load(url("/nested"),
    policy: .init(phrase: "end synthetic middle")),
    !Comparison.contains(documents, phrase: "end synthetic middle")
  else { throw NSError(domain: "frame boundary", code: 1) }
  // Mutate synchronously in the very evaluation that would otherwise commit the old sample.
  for unresolved in [true, false] {
    var extractions = 0
    var pollsAfterMutation = 0
    let guarded = PageLoader(dataStore: dataStore, timing: LoaderTiming(
      navigationTimeout: .seconds(4), tick: .milliseconds(100), stableTicks: 2,
      settleLimit: .milliseconds(1400)), evaluate: { view, script, callback in
        var mutation = ""
        if script.hasPrefix("window.scrollTo") {
          if extractions > 0 { pollsAfterMutation += 1 }
        } else {
          extractions += 1
          if extractions == 1 {
            mutation = unresolved
              ? "document.images[0].src='/hang';"
              : "document.querySelector('p').textContent='synthetic framed edit';"
          }
        }
        view.evaluateJavaScript(mutation + script, completionHandler: callback)
      })
    guard case .loaded(let result) = await guarded.load(url("/framed")),
      pollsAfterMutation >= 2, extractions == 2,
      unresolved ? (result.quality == .incomplete && result.incompleteReason == "image did not load")
        : (result.quality == .complete && result.textLines == ["synthetic framed edit"])
    else { throw NSError(domain: "mutation during extraction, unresolved=\(unresolved)", code: 1) }
  }
  let clock = ContinuousClock()
  let deadlineTiming = LoaderTiming(
    navigationTimeout: .seconds(1), tick: .milliseconds(100), stableTicks: 2,
    settleLimit: .seconds(5))
  let deadlineLoader = PageLoader(dataStore: dataStore, timing: deadlineTiming)
  for route in ["/hang", "/refusal-hang"] {
    let start = clock.now
    guard case .failed(.timeout) = await deadlineLoader.load(url(route)),
      clock.now - start < .seconds(4)
    else {
      throw NSError(domain: "navigation deadline \(route)", code: 1)
    }
  }
  var pollCallback: (@MainActor @Sendable (Any?, Error?) -> Void)?
  var finalCallback: (@MainActor @Sendable (Any?, Error?) -> Void)?
  var finalView: WKWebView?
  var finalScript = ""
  var finalCalls = 0
  let settleTiming = LoaderTiming(
    navigationTimeout: .seconds(5), tick: .milliseconds(100), stableTicks: 2,
    settleLimit: .seconds(1))
  let settleLoader = PageLoader(
    dataStore: dataStore, timing: settleTiming,
    evaluate: { view, script, callback in
      if script.hasPrefix("window.scrollTo") {
        pollCallback = callback
      } else {
        finalCalls += 1
        finalView = view
        finalScript = script
        finalCallback = callback
      }
    })
  let settleStart = clock.now
  let settling = Task { await settleLoader.load(url("/final")) }
  while finalCallback == nil, clock.now - settleStart < .seconds(4) {
    try await Task.sleep(for: .milliseconds(50))
  }
  guard let pollCallback, let finalCallback, let finalView else {
    throw NSError(domain: "independent settle deadline", code: 1)
  }
  pollCallback(nil, NSError(domain: "synthetic late poll", code: 1))
  try await Task.sleep(for: .milliseconds(200))
  guard finalCalls == 1 else { throw NSError(domain: "late poll", code: 1) }
  do {
    let result = try await finalView.evaluateJavaScript(finalScript)
    finalCallback(result, nil)
  } catch {
    finalCallback(nil, error)
  }
  guard case .loaded(let settled) = await settling.value,
    settled.quality == .incomplete, settled.incompleteReason == "page did not settle",
    settled.textLines.contains("synthetic final"), clock.now - settleStart < .seconds(4)
  else { throw NSError(domain: "settle capture", code: 1) }
  let refusedDeadline = PageLoader(dataStore: dataStore, timing: settleTiming,
    evaluate: { _, script, callback in
      if !script.hasPrefix("window.scrollTo") {
        callback(nil, NSError(domain: "failed after settle deadline", code: 1))
      }
    })
  guard case .loaded(let partial) = await refusedDeadline.load(url("/refusal-body")),
    partial.quality == .incomplete else { throw NSError(domain: "unsettled refusal", code: 1) }
  guard case .failed(.timeout) = await loader.load(url("/hang")) else {
    throw NSError(domain: "timeout", code: 1)
  }
  guard case .failed(.timeout) = await loader.load(url("/replace-hang")) else {
    throw NSError(domain: "replacement timeout", code: 1)
  }
  guard case .failed(.network) = await loader.load(url("/disconnect")) else {
    throw NSError(domain: "network", code: 1)
  }
  let scriptStart = clock.now
  guard case .failed(.timeout) = await loader.load(url("/stuck")),
    clock.now - scriptStart >= .seconds(5), clock.now - scriptStart < .seconds(10)
  else {
    throw NSError(domain: "script deadline", code: 1)
  }
  let cancelled = Task { await loader.load(url("/hang")) }
  try await Task.sleep(for: .milliseconds(100))
  let cancelStart = clock.now
  cancelled.cancel()
  guard case .failed = await cancelled.value, clock.now - cancelStart < .seconds(2) else {
    throw NSError(domain: "cancellation", code: 1)
  }
  guard case .loaded(let afterCancellation) = await loader.load(url("/final")),
    afterCancellation.textLines.contains("synthetic final")
  else { throw NSError(domain: "stale cancellation", code: 1) }
  for duringPoll in [true, false] {
    var held: (@MainActor @Sendable (Any?, Error?) -> Void)?
    let cancellable = PageLoader(dataStore: dataStore, timing: timing,
      evaluate: { view, script, callback in
        if duringPoll == script.hasPrefix("window.scrollTo") { held = callback }
        else { view.evaluateJavaScript(script, completionHandler: callback) }
      })
    let task = Task { await cancellable.load(url("/final")) }
    let start = clock.now
    while held == nil && clock.now - start < .seconds(3) { try await Task.sleep(for: .milliseconds(20)) }
    task.cancel()
    guard let held, case .failed(.timeout) = await task.value else {
      throw NSError(domain: "cancel script", code: 1)
    }
    held(nil, nil)
  }
  // Simultaneous loads: every hidden window renders, and paired loads get separate responses.
  let concurrentLoader = PageLoader(
    dataStore: dataStore,
    timing: LoaderTiming(
      navigationTimeout: .seconds(5), tick: .milliseconds(300), stableTicks: 3,
      settleLimit: .seconds(8)))
  let simultaneous = (0..<8).map { _ in Task { await concurrentLoader.load(url("/concurrent")) } }
  for task in simultaneous {
    let result = await task.value
    guard case .loaded(let capture) = result,
      capture.textLines.sorted() == ["io:fired", "raf:active", "visibility:visible"],
      Set(capture.imageURLs)
        == Set([url("/fade.svg").absoluteString, url("/lazy.svg").absoluteString])
    else { throw NSError(domain: "concurrent render: \(result)", code: 1) }
  }
  let pair = (0..<2).map { _ in Task { await concurrentLoader.load(url("/token")) } }
  var tokens: Set<String> = []
  for task in pair {
    guard case .loaded(let capture) = await task.value, let token = capture.textLines.first
    else { throw NSError(domain: "paired load", code: 1) }
    tokens.insert(token)
  }
  guard tokens.count == 2 else { throw NSError(domain: "paired loads shared a response", code: 1) }
  print("Synthetic loader checks passed")
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
  do {
    try await run()
    exit(0)
  } catch {
    fputs("Loader check failed: \(error)\n", stderr)
    exit(1)
  }
}
app.run()
