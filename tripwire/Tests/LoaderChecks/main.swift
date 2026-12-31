import AppKit
import Foundation
@preconcurrency import Network
import TripwireCore
import WebKit
import UserNotifications

final class FixtureServer: @unchecked Sendable {
  let listener: NWListener
  let queue = DispatchQueue(label: "synthetic.loopback")
  private let lock = NSLock()
  private var connections: [NWConnection] = []
  private var unexpected: [String] = []
  private var served: [String] = []
  private var videoStage = 0
  func advanceVideoFeed() { lock.withLock { videoStage += 1 } }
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
      case "/plain-feed":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><base href="https://FIXTURE.invalid:443/A%2Fb/">
          <div role="feed">
            <div><a href="/author">作者</a><a href="001/#abc"><time>hier</time><span id="hit">昨日</span></a></div>
            <div><a href="/author">作者</a><a href="002/"><time>hoy</time></a></div>
          </div>
          """
      case "/video-feed":
        status = "200 OK"
        type = "text/html"
        let stage = self.lock.withLock { self.videoStage }
        let rows = stage == 0 ? [1, 2] : stage == 1 ? [3, 1, 2] : [2, 3, 1]
        body = "<!doctype html><main><ol>" + rows.map { id in
          """
          <li><a href="/post/\(id)"><time>Now</time></a>
          <video width="150" height="80" preload="none" src="data:video/mp4;base64,AAAA#\(serial)"></video>
          <span>\(stage < 2 ? 0 : serial)</span>
          <blockquote><a href="/post/9\(serial)"><time>Now</time></a></blockquote></li>
          """
        }.joined() + "</ol></main>"
      case let route where route.hasPrefix("/link-feed"):
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><style>a{display:block;width:30px;height:20px}</style>
          <body>Outside label<main>Required label<span id="counter"></span></main>
          <script>
          const mode=location.search.slice(1), list=document.querySelector('main');
          const row=n=>'<article><a href="https://fixture.invalid/item/'+n+'">Go</a></article>';
          const append=n=>list.insertAdjacentHTML('beforeend',row(n));
          if (mode==='missing') list.remove();
          else if (mode==='ambiguous') list.insertAdjacentHTML('afterend','<main>Other</main>');
          else if (mode==='empty') append('bad?x');
          else if (mode==='delay') setTimeout(()=>append(1),300);
          else if (mode==='large') for(let i=0;i<501;++i) append(i);
          else if (mode==='long') append('1'.repeat(4096));
          else if (mode==='captionless') list.innerHTML='<article><a href="https://fixture.invalid/item/1"></a></article>';
          else {
            append(1); append(2);
            if (mode==='changing') {
              list.insertAdjacentHTML('beforeend','<img width=80 height=80 src="data:image/png,broken"><div style="height:2400px"></div>');
              append(3); append(3);
              setInterval(()=>document.getElementById('counter').textContent=String(performance.now()),15);
            }
            if (mode==='endless') {
              list.style.paddingTop='1800px';
              let n=2;
              window.addEventListener('scroll',()=>{
                if (scrollY+innerHeight>=document.documentElement.scrollHeight-1) append(++n);
              });
            }
          }
          </script>
          """
      case "/auth-one", "/auth-two":
        status = "302 Found"
        type = "text/html"
        extra = "Location: /auth?mode=\(path.dropFirst())\r\n"
        body = ""
      case let route where route.hasPrefix("/auth"):
        status = route == "/auth-denied" ? "401 Unauthorized" : "200 OK"
        type = "text/html"
        let password = "<input type=password autocomplete='section-synthetic current-password'>"
        let submit = "<input form=login type=submit>"
        let variants = [
          "/auth-multiple": password + "<input hidden type=password>",
          "/auth-register": password + "<input autocomplete=new-password>",
          "/auth-disabled": "<fieldset disabled>" + password + "</fieldset>",
          "/auth-hidden": "<div hidden>" + password + "</div>",
          "/auth-bare": "<input type=password>",
          "/auth-username": "<input autocomplete=username>"
        ]
        let action = route == "/auth-implicit" ? "<button form=login>Go</button>" : submit
        let guest = route == "/auth-conflict" ? "<nav><button>Log in</button></nav>" : ""
        let member = route == "/auth-framed" ? "" : "<header><a href='#' aria-label=' Log  OUT '>Go</a></header>"
        body = """
          <!doctype html><body>\(member)\(guest)<nav hidden><button>Log in</button></nav>
          <iframe srcdoc='<header><button>Sign in</button></header>'></iframe>
          <form id=login>\(variants[route] ?? password)</form>\(action)
          <main>Available</main><aside hidden>Unavailable</aside><button>Sign in</button>
          """
      case let route where route.hasPrefix("/rotating-promo?"):
        status = "200 OK"
        type = "text/html"
        body = "<!doctype html><body>Promotion</body>"
      case "/delivery", "/delivery-frame":
        status = "200 OK"
        type = "text/html"
        let frame = path == "/delivery-frame" ? "<iframe srcdoc='Deliver to: Synthetic'></iframe>" : ""
        body = "<!doctype html><nav><button>Deliver to Synthetic " + String(repeating: "0", count: 5) + "</button></nav><main>Intro</main>" + frame
      case "/picture", "/picture-frame":
        status = "200 OK"
        type = "text/html"
        body = path == "/picture" ? "<!doctype html><img width=80 height=80 src='/lazy.svg'>" :
          "<!doctype html><iframe src='/picture'></iframe>"
      case let route where route.hasPrefix("/growth?"):
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><header class=promo>Above</header><main>Start <span class=promo>Middle</span> End
          \(route.hasSuffix("edit") ? "<div>Added</div>" : "")</main>
          <footer class=promo>Below</footer><section>Other</section>
          <script>let n=0;setInterval(()=>document.querySelectorAll('.promo').forEach(e=>{
            e.textContent=String(++n); e.style.height=n+'px'
          }),30)</script>
          """
      case "/scroll-feed", "/scroll-finite":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><main><div style="height:5000px">Initial row</div></main>
          <script>
          const feed = document.querySelector('main');
          onscroll = () => {
            if (scrollY + innerHeight < document.documentElement.scrollHeight - 1) return;
            if (location.pathname === '/scroll-finite' && feed.children.length > 1) return;
            const next = document.createElement('div');
            next.style.height = '500px';
            next.textContent = 'Older row ' + feed.children.length;
            feed.append(next);
          };
          </script>
          """
      case "/scroll-anchors", "/scroll-new":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body style="margin:0"><header id="first">First</header>
          <div style="height:5000px"></div><main id="last">Last</main><div style="height:5000px"></div>
          <script>
          document[Symbol.for('Tripwire.positioned')] = true;
          new IntersectionObserver(entries => {
            if (entries.some(e => e.isIntersecting)) document.querySelector('main').textContent = 'Revealed';
          }).observe(document.querySelector('main'));
          </script>
          """
      case "/scroll-outer", "/scroll-middle", "/scroll-inner", "/scroll-reloaded":
        status = "200 OK"
        type = "text/html"
        let contents = path == "/scroll-outer" ? "<iframe id=outer src=/scroll-middle></iframe>" :
          path == "/scroll-middle" ? "<iframe id=inner src=/scroll-inner></iframe>" : "<main id=target>\(path == "/scroll-reloaded" ? "Reloaded" : "Inside")</main>"
        body = """
          <!doctype html><body id=frameBody style="margin:0">
          <div style="height:5000px"></div><section style="height:140px;overflow:auto">
          <div style="height:650px"></div>\(contents)<div style="height:650px"></div></section>
          <div style="height:5000px"></div>
          """
      case "/lazy-row":
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body><div style="height:8000px"></div>
          <script>onscroll = () => {
            if (scrollY > 0 && !document.querySelector('#row'))
              document.body.insertAdjacentHTML('beforeend', '<div id="row">Available</div>');
          };</script>
          """
      case "/trailing":
        status = "200 OK"
        type = "text/html"
        body = "<!doctype html><body><main><div>Heading</div></main></body>"
      case let route where route.hasPrefix("/slot?"):
        status = "200 OK"
        type = "text/html"
        body = """
          <!doctype html><body><main data-label="quoted ' row">
          <div>Start End</div><div class="slot" style="color:red"><b>Available</b></div>
          <section class="slot"><iframe src="/framed"></iframe></section>
          <div id="outside"></div></main><div hidden id="hidden">hidden</div>
          <script>
          const mode = location.search;
          if (mode.includes('gap')) {
            document.querySelector('main > div').innerHTML = 'Start <span class="slot"></span> End';
          }
          const slots = document.querySelectorAll('.slot');
          if (mode.includes('empty')) slots.forEach(e => e.remove());
          else {
            const fill = () => slots[0].innerHTML = '<b>Available</b><img width="60" height="60" src="/visible.svg">';
            if (mode.includes('delay')) setTimeout(fill, 90); else fill();
            if (mode.includes('rotate')) setInterval(() => {
              slots[0].innerHTML = '<b>Sponsored carousel ' + Date.now() + '</b><img width="60" height="60" src="/hang">';
              slots[1].style.height = Math.random()*500+'px';
            }, 25);
          }
          if (mode.includes('edit')) outside.innerText = 'Available';
          if (mode.includes('common')) outside.innerText = 'Independent';
          if (mode.includes('first')) outside.innerText += '\\nFirst';
          if (mode.includes('second')) outside.innerText += '\\nSecond';
          if (mode.includes('image')) setTimeout(() => outside.insertAdjacentHTML('beforeend',
            '<img width="60" height="60" src="/lazy.svg">'), 75);
          </script>
          """
      case let route where route.hasPrefix("/rows?"):
        status = "200 OK"
        type = "text/html"
        let swap = route.hasSuffix("swap")
        body = """
          <!doctype html><body><section id="first"><div>A</div><div>\(swap ? "Closed" : "Open")</div></section>
          <section><div>\(route.contains("duplicate") ? "A" : "B")</div><div>\(swap ? "Open" : "Closed")</div></section></body>
          """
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
      case "/countdown", "/ticker", "/broken", "/pending", "/hidden", "/huge":
        status = "200 OK"
        type = "text/html"
        let action = [
          "/countdown": "let i=0; setInterval(()=>{const s=String(++i%60).padStart(2,'0');label.textContent='Ends in '+i+' sec Qty 4 / Clock:12:'+s+' Updated:01:02:'+s},30)",
          // WebKit can coalesce timers across several short samples. Keep
          // the fixture changing on rendered frames as well as timer ticks.
          "/ticker": """
            let i=0;
            const advance=()=>label.textContent='Edition '+(++i);
            setInterval(advance,30);
            requestAnimationFrame(function frame(){advance();requestAnimationFrame(frame)});
            """,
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
      case let route where route.hasPrefix("/required?"):
        status = "200 OK"
        type = "text/html"
        body = route.hasSuffix("shell") ? "<!doctype html><body></body>" : "<!doctype html><body>Intro<br>A</body>"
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

// These editors need a continuously visible document to prove a selection.
// show() starts navigation immediately. Establish visibility first, as the
// capture loader does. Floating also protects the fallback without WebKit SPI.
@MainActor private func showEditor(_ browser: BrowserWindowController) async throws {
  browser.window.level = .floating
  browser.window.orderFrontRegardless()
  guard await PageLoader.waitForVisibility(browser.webView, until: .now + .seconds(4)) else {
    throw NSError(domain: "Synthetic editor window did not become visible", code: 1)
  }
  browser.show()
}

@MainActor private func reverseScrolling(_ url: URL, finite: Bool) async throws {
  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appending(path: "tripwire-reverse-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let data = WKWebsiteDataStore.nonPersistent()
  let probe = ScrollProbe()
  let loader = PageLoader(dataStore: data, timing: .init(navigationTimeout: .seconds(4),
    tick: .milliseconds(80), stableTicks: 2, settleLimit: .milliseconds(1500)), evaluate: probe.evaluate)
  let runner = CheckRunner(store: store, loader: loader, effects: CheckEffectsGroup(), now: Date.init,
    reportFailure: { _ in preconditionFailure("Unexpected check error") })
  let rules = RegionRules(watch: "main")
  let added = try store.addPage(name: "Synthetic feed", url: url, mode: .any, phrase: nil, intervalSeconds: nil,
    options: scrollPolicy(.fullPage, rules).options, at: Date())
  let top = PageDraft(name: added.name, address: url.absoluteString, mode: .any,
    phrase: "", interval: nil, regions: rules, scrolling: .stayAtTop)
  _ = try top.save(store: store, pageID: added.id, original: added, at: Date())
  guard let saved = try store.page(added.id), saved.options == scrollPolicy(.stayAtTop, rules).options,
    await runner.check(saved) == nil, let page = try store.page(added.id), probe.extractions == 2,
    page.baseline?.textLines == ["Initial row"], probe.calls.isEmpty else {
    throw NSError(domain: "Could not establish feed baseline", code: 1)
  }
  let draft = PageDraft(name: page.name, address: url.absoluteString, mode: .any,
    phrase: "", interval: nil, regions: rules, scrolling: .fullPage)
  let owner = UUID()
  var proof: RegionProof?
  func save() throws {
    _ = try draft.save(store: store, pageID: page.id, original: page, owner: owner,
      generation: 3, proof: proof, at: Date())
  }
  do { try save(); throw NSError(domain: "Unverified reverse edit", code: 1) }
  catch RegionValidationError.stale {}
  let request = RegionRequest(draft: draft, owner: owner, original: page) { edit, _ in proof = edit?.proof }
  let editor = RegionEditor(request: request, loader: loader)
  editor.runner = runner
  editor.store = store
  editor.exclusiveGeneration = { 3 }
  let browser = BrowserWindowController(page: try draft.transport(at: Date()), dataStore: data,
    appearance: .system, editor: editor, closed: { _ in })
  defer { browser.window.close() }
  try await showEditor(browser)
  for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
  guard editor.ready else { throw NSError(domain: "Reverse edit editor unavailable", code: 1) }
  editor.done()
  await editor.operation?.value
  guard try store.page(page.id) == page, probe.calls.contains("sweep"),
    (probe.rows.max() ?? 0) >= (finite ? 2 : 4) else { throw NSError(domain: "Reverse verification \(editor.message)", code: 1) }
  if finite {
    try save()
    guard let saved = try store.page(page.id), saved.options.scrolling == .fullPage, saved.baseline == nil else {
      throw NSError(domain: "Finite reverse edit did not reset", code: 1)
    }
  } else {
    guard proof == nil, editor.message == "Both loads need a successful response, complete content and no sign-in form." else {
      throw NSError(domain: "Growing feed yielded proof or wrong reason \(editor.message)", code: 1)
    }
    do { try save(); throw NSError(domain: "Failed verification allowed save", code: 1) }
    catch RegionValidationError.stale {}
    guard try store.page(page.id) == page else { throw NSError(domain: "Blocked edit changed page", code: 1) }
  }
}

private func extraction(_ script: String) -> Bool {
  script.contains("return capture();") || script.contains("return {...capture(),evidence};")
}

private func scrollPolicy(_ mode: Scrolling, _ rules: RegionRules) -> CapturePolicy {
  .init(options: WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, regions: rules, scrolling: mode)!)
}

/// Wrap native calls before evaluation, then read positions and row counts
/// without putting diagnostics in the document being sampled.
@MainActor private final class ScrollProbe {
  static let install = """
    (() => {
      const log = window.probeCalls ??= [];
      function wrap(d) {
        if (!d) return;
        if (!d.probed) {
          d.probed = true;
          const prototype = d.defaultView.Element.prototype;
          const original = prototype.scrollIntoView;
          prototype.scrollIntoView = function(...args) {
            const {behavior, block, inline} = args[0] ?? {};
            log.push([this.id || this.localName, behavior, block, inline].join('/'));
            if (window.throwOnce) { window.throwOnce = false; throw Error('Synthetic positioning error'); }
            return original.apply(this, args);
          };
          const scroll = d.defaultView.scrollTo;
          d.defaultView.scrollTo = function(...args) {
            log.push('sweep');
            return scroll.apply(this, args);
          };
        }
        for (const frame of d.querySelectorAll('iframe')) wrap(frame.contentDocument);
      }
      wrap(document);
    })();
    """
  var ticks = 0
  var extractions = 0
  var retries = 0
  var errors = [String]()
  var calls = [String]()
  var positions = [Int]()
  var rows = [Int]()
  var containers = [Int]()
  var mutation: (Int, Int) -> String = { _,_ in "" }
  var navigate: URL?
  func evaluate(_ view: WKWebView, _ script: String, _ callback: @escaping @MainActor @Sendable (Any?, Error?) -> Void) {
    let final = extraction(script)
    if final { extractions += 1 } else { ticks += 1 }
    let probe = Self.install + "\n" + mutation(ticks, extractions) + "\n" + script
    PageLoader.evaluateScript(view, probe) { result, error in
      if let flags = result as? [String: Any] {
        if flags["retry"] as? Bool == true { self.retries += 1 }
        if let message = flags["regionError"] as? String { self.errors.append(message) }
      }
      PageLoader.evaluateScript(view, """
        (() => {
          const containers = [];
          for (let d = document; d; d = d.querySelector('iframe')?.contentDocument) {
            const section = d.querySelector('section');
            if (section) containers.push(section.scrollTop);
          }
          return {calls:probeCalls.splice(0), y:Math.round(scrollY),
                  rows:document.querySelector('main')?.children.length ?? 0, containers};
        })()
        """) { value, failure in
          guard let data = value as? [String: Any], let log = data["calls"] as? [String],
            let position = data["y"] as? Int, let count = data["rows"] as? Int,
            let containers = data["containers"] as? [Int] else { callback(nil, failure); return }
          self.calls += log
          self.positions.append(position)
          self.rows.append(count)
          if self.containers.isEmpty { self.containers = containers }
          if let next = self.navigate {
            self.navigate = nil
            view.load(URLRequest(url: next))
          }
          callback(result, error)
        }
    }
  }
}

@MainActor func scrollingChecks(_ url: @escaping (String) -> URL, _ data: WKWebsiteDataStore) async throws {
  let timing = LoaderTiming(navigationTimeout: .seconds(4), tick: .milliseconds(75),
    stableTicks: 2, settleLimit: .milliseconds(1500))
  let main = RegionRules(watch: "main")
  func read(_ route: String, _ mode: Scrolling, _ rules: RegionRules, _ probe: ScrollProbe,
            complete: Bool = true) async throws -> Capture {
    let loader = PageLoader(dataStore: data, timing: timing, evaluate: probe.evaluate)
    let result = await loader.load(url(route), policy: scrollPolicy(mode, rules))
    guard case .loaded(let capture) = result, capture.quality == (complete ? .complete : .incomplete),
      probe.extractions > 0 else {
      throw NSError(domain: "\(route) \(mode) \(probe.calls) \(probe.errors) \(result)", code: 1)
    }
    return capture
  }
  let sweep = ScrollProbe(), top = ScrollProbe()
  let growing = try await read("/scroll-feed", .fullPage, main, sweep, complete: false)
  let initial = try await read("/scroll-feed", .stayAtTop, main, top)
  guard growing.incompleteReason == "page did not settle", Set(sweep.rows).count >= 4,
    Set(sweep.positions).count >= 5, sweep.rows.first == 1, sweep.calls == Array(repeating: "sweep", count: sweep.ticks),
    initial.textLines == ["Initial row"], top.calls.isEmpty, Set(top.positions) == [0], Set(top.rows) == [1]
  else { throw NSError(domain: "Feed positions \(sweep.positions), rows \(sweep.rows), top \(top.positions)", code: 1) }

  let fragment = ScrollProbe()
  let landing = try await read("/scroll-anchors#last", .stayAtTop, main, fragment)
  guard fragment.calls.isEmpty, (fragment.positions.last ?? 0) > 4900, landing.textLines == ["Revealed"]
  else { throw NSError(domain: "Fragment position changed \(fragment.positions) \(fragment.calls)", code: 1) }

  let root = "/instant/start/nearest", frame = "/instant/nearest/nearest"
  for ids in [["last", "first"], ["first", "last"]] {
    let rules = RegionRules(scope: .selectedRegions, watches: ids.map { .init(selector: "#" + $0) })
    let probe = ScrollProbe()
    let capture = try await read("/scroll-anchors", .selectedRegion, rules, probe)
    let down = ids[0] == "last"
    guard probe.calls == [ids[0] + root], capture.lineRegions == [0, 1],
      capture.textLines == (down ? ["Revealed", "First"] : ["First", "Last"]),
      (down ? (probe.positions.last ?? 0) > 4900 : probe.positions.last == 0)
    else { throw NSError(domain: "Anchor \(ids) \(probe.calls) \(probe.positions) \(capture)", code: 1) }
  }
  let delayed = ScrollProbe()
  delayed.mutation = { tick, _ in
    switch tick {
    case 1: "document.querySelector('main').id='late';"
    case 2: "document.querySelector('main').id='last'; window.throwOnce=true;"
    case 3: ""
    case 4: "document.querySelector('main').replaceWith(document.querySelector('main').cloneNode(true));"
    case 5: "document.querySelector('main').id='gone';"
    default: "document.querySelector('main').id='last';"
    }
  }
  _ = try await read("/scroll-anchors", .selectedRegion, .init(watch: "#last"), delayed)
  guard delayed.errors == ["Missing region 1.", "Synthetic positioning error", "Missing region 1."],
    delayed.calls == ["last" + root, "last" + root]
  else { throw NSError(domain: "Delayed/replaced target \(delayed.errors) \(delayed.calls)", code: 1) }

  for body in [false, true] {
    let rules = RegionRules(watch: body ? nil : "#target", frames: ["#outer", "#inner"])
    let probe = ScrollProbe()
    if !body {
      probe.mutation = { tick, _ in
        if tick == 2 {
          return "document.querySelector('iframe').contentDocument.querySelector('iframe').src='/scroll-reloaded';"
        }
        return ""
      }
    }
    let capture = try await read("/scroll-outer", .selectedRegion, rules, probe)
    guard probe.calls == [(body ? "frameBody" : "target") + root, "inner" + frame, "outer" + frame],
      capture.textLines == [body ? "Inside" : "Reloaded"], body || (probe.containers.count == 3 && probe.containers.allSatisfy { $0 > 0 })
    else { throw NSError(domain: "Frames \(probe.calls) \(probe.containers) \(capture)", code: 1) }
  }

  let retry = ScrollProbe()
  retry.mutation = { _, count in count == 1 ? "document.querySelector('header').textContent='Updated';" : "" }
  let header = RegionRules(watch: "header")
  let retried = try await read("/scroll-anchors", .selectedRegion, header, retry)
  guard retry.retries == 1, retry.extractions == 2, retry.calls == ["first" + root],
    retried.textLines == ["Updated"] else { throw NSError(domain: "Final validation \(retry.calls)", code: 1) }
  let first = ScrollProbe(), second = ScrollProbe()
  first.navigate = url("/scroll-new")
  let pair = [first, second].map { probe in
    Task { try await read("/scroll-anchors", .selectedRegion, main, probe) }
  }
  for task in pair { _ = try await task.value }
  guard first.calls == ["last" + root, "last" + root], second.calls == ["last" + root]
  else { throw NSError(domain: "Document isolation \(first.calls) \(second.calls)", code: 1) }

  for (route, selector) in [("/nested", "#missing"), ("/nested", "p"), ("/pending", "#photo"), ("/ticker", "#label")] {
    var reasons = Set<String>()
    for mode in Scrolling.allCases {
      let probe = ScrollProbe()
      let capture = try await read(route, mode, .init(watch: selector), probe, complete: false)
      guard let reason = capture.incompleteReason else {
        throw NSError(domain: "No incomplete reason for \(route) \(mode)", code: 1)
      }
      reasons.insert(reason)
      let expected = mode == .selectedRegion && route != "/nested" ? [String(selector.dropFirst()) + root] : []
      guard mode == .fullPage || probe.calls == expected
      else { throw NSError(domain: "Unexpected scroll \(route) \(probe.calls)", code: 1) }
    }
    guard reasons.count == 1 else { throw NSError(domain: "Inconsistent \(route) \(reasons)", code: 1) }
  }
}

private func articleRule() throws -> LinkRule {
  try JSONDecoder().decode(LinkRule.self, from: Data("""
    {"version":1,"scope":["main"],"rows":"article","role":"first","origin":"https://fixture.invalid",
     "path":["item",""],"index":1,"kind":"digits","ignoreQuery":false}
    """.utf8))
}

@MainActor func linkCaptureChecks(_ url: (String) -> URL) async throws {
  let data = WKWebsiteDataStore.nonPersistent()
  let timing = LoaderTiming(navigationTimeout: .seconds(4), tick: .milliseconds(65),
    stableTicks: 2, settleLimit: .milliseconds(1100))
  let rule = try articleRule()
  let base = "https://fixture.invalid/item/"
  let keys = [base+"1",base+"2"]
  func check(_ pass: Bool, _ label: String) throws {
    if !pass { throw NSError(domain: "Link capture: " + label, code: 1) }
  }
  func read(_ name: String, _ mode: Scrolling = .stayAtTop, required: String? = nil,
            evaluate: @escaping PageLoader.Evaluate = PageLoader.evaluateScript) async throws -> Capture {
    let loader = PageLoader(dataStore: data, timing: timing, evaluate: evaluate)
    let options = WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: required,
      regions: .init(watch: "#dormant"), scrolling: mode, linkRule: rule)!
    let result = await loader.load(url("/link-feed?"+name), policy: .init(options: options))
    guard case .loaded(let capture) = result else { throw NSError(domain: "Link load \(name): \(result)", code: 1) }
    return capture
  }
  let changing = try await read("changing", required: "Required label")
  try check(changing.quality == .complete && changing.linkKeys == keys + [base+"3"] &&
    changing.textLines.isEmpty && changing.imageURLs.isEmpty && Comparison.contains(changing, phrase: "Required label"),
    "volatile text, broken image and mounted offscreen link")
  let outside = try await read("delay", required: "Outside label")
  try check(outside.linkKeys == [base+"1"] && !Comparison.contains(outside, phrase: "Outside label"), "list-only search")
  let bare = try await read("captionless")
  try check(bare.auth.readable && bare.linkKeys == [base+"1"], "captionless")
  // Both redirected loads have a sign-in form. Only a stable missing list
  // or an empty inventory may preserve it as incomplete access evidence.
  let authPolicy = CapturePolicy(options: WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, scrolling: .stayAtTop, linkRule: rule)!)
  func signIn(_ mutation: String) async throws -> Capture {
    let loader = PageLoader(dataStore: data, timing: .init(navigationTimeout: .seconds(4),
      tick: .milliseconds(100), stableTicks: 2, settleLimit: .milliseconds(950)), evaluate: { view, script, callback in
        PageLoader.evaluateScript(view, mutation + "\n" + script, callback)
      })
    let result = await loader.load(url("/auth-one"), policy: authPolicy)
    guard case .loaded(let page) = result, page.finalURL == url("/auth?mode=auth-one").absoluteString,
      page.quality == .incomplete, page.auth.control == nil, page.linkKeys == nil else {
      throw NSError(domain: "Missing list after sign-in redirect: \(result)", code: 1)
    }
    return page
  }
  let missingList = "document.querySelector('main')?.remove();"
  for mutation in [missingList, ""] {
    for _ in 0..<2 {
      let page = try await signIn(mutation)
      try check(page.auth.form == true && page.auth.missingTarget,
        "sign-in evidence after redirect: \(page.incompleteReason ?? "no reason")")
    }
  }
  for mutation in [
    "document.body.insertAdjacentHTML('beforeend','<main>Another list</main>');",
    "document.querySelector('main').innerHTML='<article><a href=\"\(base)'+'1'.repeat(4096)+'\">Go</a></article>';",
    "if (document.querySelector('main')) { \(missingList) } else { document.body.insertAdjacentHTML('beforeend','<main>Empty</main>'); }"
  ] {
    let page = try await signIn(mutation)
    try check(page.auth.form == nil && !page.auth.missingTarget, "ambiguous, oversized or changing list")
  }
  for (name, reason) in [("missing","Repair selection"), ("ambiguous","Repair selection"),
                         ("empty","No matching"), ("large","500"), ("long","4096")] {
    let value = try await read(name)
    try check(value.quality == .incomplete && value.incompleteReason?.contains(reason) == true, name)
  }
  let top = try await read("endless"), sweep = try await read("endless", .fullPage)
  try check(top.linkKeys == keys && top.quality == .complete && sweep.quality == .incomplete, "scroll choice")
  var calls = 0
  let swapped = try await read("swap") { view, script, callback in
    calls += 1
    let swap = calls == 6 ? "document.querySelector('a').href='\(base)3';" : ""
    PageLoader.evaluateScript(view, swap + script, callback)
  }
  try check(calls >= 10 && swapped.linkKeys == [base+"2",base+"3"], "final extraction must restart settling")

  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)
    .appending(path: "tripwire-link-verification-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var returned: RegionRequest.Edit?
  let draft = PageDraft(name: "Synthetic", address: url("/link-feed").absoluteString, mode: .newLinks,
    phrase: "", interval: nil, scrolling: .stayAtTop)
  let request = RegionRequest(draft: draft, owner: UUID(), original: nil) { result, _ in returned = result }
  let loader = PageLoader(dataStore: data, timing: timing)
  let editor = RegionEditor(request: request, loader: loader)
  editor.store = store
  editor.runner = CheckRunner(store: store, loader: loader, effects: CheckEffectsGroup(), now: Date.init,
    reportFailure: { _ in preconditionFailure("Unexpected runner failure") })
  editor.exclusiveGeneration = { 3 }
  let browser = BrowserWindowController(page: try draft.transport(at: Date()), dataStore: data,
    appearance: .system, editor: editor, closed: { _ in })
  defer { browser.window.close() }
  try await showEditor(browser)
  for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
  editor.mode = .link
  _ = try await editor.evaluate("""
    document.querySelector('main').insertAdjacentHTML('beforeend','<article><a href="\(base)3">Go</a></article>'); ({})
    """)
  await editor.refresh()
  guard let item = editor.linkPreview.candidates.first else { throw NSError(domain: "No link candidate", code: 1) }
  editor.chooseLink(item)
  await editor.operation?.value
  try check(editor.canVerify && !editor.canFinish, "before verification: \(editor.message)")
  editor.verifyLinks()
  editor.interrupt("Synthetic cancellation")
  try check(!editor.canFinish && !editor.locked && returned == nil, "cancelled verification")
  editor.verifyLinks()
  await editor.operation?.value
  try check(editor.linkReview?.previewOnly == [base+"3"] && !editor.canFinish && returned == nil,
    "review required: \(editor.message)")
  editor.reviewedDifferences = true
  try check(editor.canFinish, "reviewed")
  editor.exclusiveGeneration = { 4 }
  try check(!editor.canFinish, "changed session")
  editor.interrupt("Synthetic session change")
  editor.verifyLinks()
  await editor.operation?.value
  try check(!editor.canFinish && editor.linkReview != nil, "session change needs new review: \(editor.message)")
  editor.reviewedDifferences = true
  _ = try await editor.evaluate("document.querySelector('a').href='\(base)4'; ({})")
  editor.done()
  await editor.operation?.value
  try check(returned == nil && !editor.canFinish && !editor.locked, "stale positive")
  _ = try await editor.evaluate("document.querySelector('a').href='\(base)1'; ({})")
  await editor.refresh()
  editor.verifyLinks()
  await editor.operation?.value
  editor.reviewedDifferences = true
  editor.done()
  await editor.operation?.value
  try check(returned?.proof?.reviewed?.production == keys && returned?.linkRule == rule, "proof: \(editor.message)")
  try check(try store.pages().isEmpty, "verification changed storage")
}

@MainActor func linkPickerChecks(_ url: URL) async throws {
  var draft = PageDraft(name: "Synthetic", address: url.absoluteString, mode: .newLinks, phrase: "",
    interval: nil, regions: .init(watch: "["))
  var returned: RegionRequest.Edit?
  let request = RegionRequest(draft: draft, owner: UUID(), original: nil) { edit, _ in returned = edit }
  let data = WKWebsiteDataStore.nonPersistent()
  let loader = PageLoader(dataStore: data, timing: .init(navigationTimeout: .seconds(4),
    tick: .milliseconds(100), stableTicks: 3, settleLimit: .seconds(4)))
  let editor = RegionEditor(request: request, loader: loader)
  let browser = BrowserWindowController(page: try draft.transport(at: Date()), dataStore: data,
    appearance: .system, editor: editor, closed: { _ in })
  defer { browser.window.close() }
  try await showEditor(browser)
  for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
  func check(_ value: Bool, _ label: String) throws {
    if !value { throw NSError(domain: "Link picker \(label) \(browser.webView.frame): \(editor.message)", code: 1) }
  }
  try check(editor.ready, "loading")
  func show(_ html: String) async throws {
    editor.startLinksOver()
    let encoded = String(decoding: try JSONEncoder().encode(html), as: UTF8.self)
    _ = try await editor.evaluate("""
      document.head.innerHTML='<base href="https://FIXTURE.invalid:443/A%2Fb/">';
      document.body.innerHTML=\(encoded); ({})
      """)
    await editor.refresh()
  }
  func keyboard(_ suffix: String) async throws {
    guard let item = editor.linkPreview.candidates.first(where: { $0.key.hasSuffix(suffix) }) else {
      throw NSError(domain: "Link picker missing \(suffix): \(editor.message)", code: 1)
    }
    editor.chooseLink(item)
    await editor.operation?.value
  }
  func click(_ selector: String) async throws {
    let data = try await editor.evaluate("""
      (()=>{const r=document.querySelector('\(selector)').getBoundingClientRect();
        return {x:(r.left+r.width/2)/innerWidth,y:(r.top+r.height/2)/innerHeight}})()
      """)
    let overlay = editor.overlay
    let location = overlay.convert(NSPoint(x: (data["x"] as! Double)*overlay.bounds.width,
      y: (data["y"] as! Double)*overlay.bounds.height), to: nil)
    let event = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: browser.window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    overlay.mouseMoved(with: event)
    await editor.refresh()
    try check(overlay.hover != nil, "hover")
    let hit = browser.window.contentView?.hitTest(location)
    try check(hit === overlay, "click interception")
    hit?.mouseDown(with: event)
    try check(editor.selecting && !editor.canFinish, "pending callback")
    await editor.operation?.value
    try check(browser.webView.url == url, "unexpected navigation")
  }
  let first = """
    <a href="/author">作者</a><a href="001/#abc"><time>hier</time><span><span id="hit">昨日</span></span></a>
    """
  let other = "<a href='002/'><time>hoy</time></a>"
  let feed = """
    <main><div role="feed">
    <article>\(first)<a href="004/"><time>later</time></a>
      <blockquote>\(other)</blockquote><a href="control">share</a></article>
    <div role="article">\(other)<a href="control">share</a></div>
    <article><a href="/other/003/"><time>foreign</time></a><article>\(other)</article></article>
    <article><time>unlinked</time>\(other)</article>
    <article><ul><li>\(other)</li></ul></article>
    <li><article>\(other)</article></li>
    <article>\(other)</article>
    <article><div><a href="003/"><time>unmarked quote</time></a></div></article>
    <article hidden><a href="099/">hidden</a></article>
    <iframe sandbox srcdoc="<a href='005/'>inaccessible</a>"></iframe>
    </div></main>
    """
  try await show(feed)
  try await click("#hit")
  let prefix = "https://fixture.invalid/A%2Fb/"
  let keys = ["001/", "002/", "003/"].map { prefix + $0 }
  let rule = editor.links.rule
  try check(rule?.scope == [.main, .feed] && rule?.role == .timestamp && rule?.rows == .article &&
    editor.linkPreview.matches == keys && editor.linkPreview.skipped.count == 4, "timestamp classification")
  try check(!editor.linkPreview.candidates.contains { ["hidden","inaccessible"].contains($0.label) }, "hidden or frame")
  editor.undo()
  await editor.operation?.value
  try check(editor.links.examples.isEmpty && editor.links.rule == nil, "undo")
  try await keyboard("004/")
  try check(editor.links.examples.isEmpty && !editor.overlay.watched.isEmpty, "reject and highlight")
  try await keyboard("001/")
  try check(editor.links.rule == rule && keys.allSatisfy { rule!.matches($0) }, "keyboard parity")
  _ = try await editor.evaluate("document.querySelector('article').outerHTML=document.querySelector('article').outerHTML; ({})")
  await editor.refresh()
  try check(editor.linkPreview.matches.isEmpty && editor.message.contains("detached"), "replacement")
  func replay() async throws -> [String] {
    let action = LinkRule.matcher + "return {keys:linkInventory(\(rule!.argument)).keys};"
    return try await editor.evaluate(RegionRules().script("", beforeFiltering: action))["keys"] as! [String]
  }
  try check(try await replay() == keys, "rule replay")
  _ = try await editor.evaluate("document.querySelector('main').insertAdjacentHTML('beforeend','<div role=feed>two</div>'); ({})")
  do { _ = try await replay(); try check(false, "ambiguous feed") }
  catch RegionValidationError.invalid(let issue) { try check(issue.contains("Repair"), "scope repair") }
  try await show("<main><div role=feed><article>empty</article></div></main>")
  try check(try await replay().isEmpty, "zero matches")
  try await show("<div role=feed><div>\(first)</div><div>\(other)</div></div>")
  try await click("#hit")
  try check(editor.links.rule == nil, "structural selection needs two rows")
  try await keyboard("002/")
  try check(editor.links.rule?.rows == .children && editor.links.rule?.container == nil &&
    editor.links.rule?.scope == [.body,.feed] && editor.links.rule?.role == .timestamp, "plain feed")
  let plainRule = editor.links.rule
  // Virtual feeds can render a post age as plain text after the profile link.
  // Exercise the native click, then replay the saved rule through production extraction.
  func posts(_ age: String, arrival: Bool = false) -> String {
    """
    <main><div>
      <nav><ul><li>Navigation</li></ul></nav>
      <ul><li><div role="article"><article role="none">
        <a href="/sample">Profile</a><a id="age" href="/sample/status/101">\(age)</a>
        <a href="/sample/status/101/photo/1">Photo</a>
        <blockquote><a href="/sample/status/901">1h</a></blockquote>
        <article><a href="/sample/status/902">1h</a></article>
      </article></div></li></ul>
      <div role="listitem"><article><a href="/sample">Profile</a>
        <a style="display:contents" href="/sample/status/102"><span id="nestedAge">Dec 12</span><br>Dec 12</a>
      </article></div>
      <div><a href="/another/status/103">2h</a></div>
      <div><a href="/another/status/101">1h</a></div>
      <div><a href="/sample/status/906">See the example</a></div>
      <div role="link"><a href="/sample/status/907">1h</a></div>
      <div hidden><a href="/sample/status/904">2h</a></div>
      <a style="display:contents" href="/sample/status/908"><span hidden>1h</span></a>
      <a style="display:contents; opacity:0" href="/sample/status/909"><span>2h</span></a>
      <article><a href="/sample">Profile</a><a href="/sample/status/104"><time>3h</time></a>
        <article><a href="/sample/status/905">1h</a></article></article>
      \(arrival ? "<div><a href='/sample/status/105'>1m</a></div>" : "")
    </div></main>
    """
  }
  try await show(posts("1h"))
  try check(editor.linkPreview.candidates.contains { $0.key.hasSuffix("/sample/status/101") },
    "visible post missing from candidate menu")
  try await click("#age")
  let statusPrefix = "https://fixture.invalid/sample/status/"
  let originalPosts = ["101", "102", "104"].map { statusPrefix + $0 }
  try check(editor.canVerify && editor.linkPreview.matches == originalPosts &&
    editor.message.contains("Verify"), "plain post age selection")
  let statusRule = try JSONDecoder().decode(LinkRule.self, from: JSONEncoder().encode(editor.links.rule))
  func postOptions(_ rule: LinkRule) -> WatchOptions {
    WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
      requiredText: nil, scrolling: .stayAtTop, linkRule: rule)!
  }
  let options = postOptions(statusRule)
  func capturePosts(_ options: WatchOptions = options) async throws -> Capture {
    let policy = CapturePolicy(options: options)
    let value = try await editor.evaluate(policy.linkScript())
    guard let capture = PageLoad.decode(value, status: 200, policy: policy) else {
      throw NSError(domain: "Status link capture", code: 1)
    }
    return capture
  }
  let initial = try await capturePosts()
  try await show(posts("1h"))
  try await click("#nestedAge")
  try check(editor.links.rule == statusRule, "nested age click parity")
  try await show(posts("2h"))
  try await keyboard("/sample/status/101")
  try check(editor.links.rule == statusRule, "post age keyboard parity")
  let later = try await capturePosts()
  try check(initial.linkKeys == originalPosts && later.linkKeys == initial.linkKeys, "age changed inventory")
  try await show(posts("Dec 13", arrival: true))
  let added = try await capturePosts()
  try check(added.linkKeys == originalPosts + [statusPrefix + "105"], "new post inventory")
  _ = try await editor.evaluate("window.__tripwireWasHidden=true; ({})")
  await editor.refresh()
  try check(!editor.canVerify && editor.message.contains("Retry"), "hidden link document requires retry")
  editor.retry()
  for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
  try check(editor.ready, "post picker retry")
  try await show("""
    <main><ul><li><a href="/sample/status/101">1h</a></li>
    <li><a href="/sample/status/102">2h</a></li></ul></main>
    """)
  try await keyboard("/sample/status/101")
  do {
    let cover = coverWindow(browser.window.frame)
    defer { cover.close() }
    try check(await occluded(browser.window), "post picker did not become occluded")
    await editor.refresh()
    try check(editor.canVerify, "covered picker cannot verify")
    let listedRule = try JSONDecoder().decode(LinkRule.self, from: JSONEncoder().encode(editor.links.rule))
    try check(listedRule.rows == .statusLinks, "listed post rows")
    try check(listedRule.scope == [.main], "post scope depends on list")
    let expected = ["101", "102"].map { statusPrefix + $0 }
    try check(editor.linkPreview.matches == expected, "listed post preview")
    for sibling in ["", "<ul><li>Navigation</li></ul>"] {
      try await show("""
        <main><div><a href="/sample/status/101">1h</a></div>
        <div><a href="/sample/status/102">2h</a></div>\(sibling)</main>
        """)
      try check(try await capturePosts(postOptions(listedRule)).linkKeys == expected,
        "post replay with sibling '\(sibling)'")
    }
  }
  for part in ["[foo]", "a|b", "100%"] {
    try await show("<ul><li><a href='\(part)/1'>one</a></li><li><a href='\(part)/2'>two</a></li></ul>")
    try await keyboard("/1")
    try check(!editor.canVerify && editor.links.rule == nil && editor.message.contains("open this destination exactly"),
      "unrepresentable destination \(part)")
  }
  try await show("<main><section id=posts><div><a href='a-1'>un</a></div><div><a href='b_2'>deux</a></div></section></main>")
  try await keyboard("a-1")
  try await keyboard("b_2")
  try check(editor.links.rule?.container?.selector == "#posts" && editor.links.rule?.kind == .slug, "structural selector")
  try await show("<ul><li><a href='a/1'>one</a></li><li><a href='b/1'>two</a></li><li><a href='a/2'>three</a></li></ul>")
  try await keyboard("a/1")
  try check(editor.links.rule == nil && editor.message.contains("Multiple"), "competing templates")
  try await keyboard("a/2")
  try check(editor.links.rule?.kind == .digits && editor.linkPreview.matches.count == 2, "correction")
  try await show("""
    <ul><li><a id="spaced" href="1&nbsp;">padded</a></li><li><a href="2">two</a></li>
    <li><a href="3">three</a></li><li><a href=" &#9;#ignored">fragment</a></li></ul>
    """)
  let href = try await editor.evaluate("({href:document.querySelector('#spaced').href})")["href"] as? String
  try check(href == prefix+"1%C2%A0" && editor.linkPreview.candidates.first?.key == href &&
    editor.linkPreview.candidates.count == 3, "WebKit whitespace parity")
  try await keyboard("/2")
  try check(editor.linkPreview.matches == [prefix+"2",prefix+"3"], "nonbreaking space is path data")
  try await show("""
    <ul><li><a href='1?x'>https://fixture.invalid/1?invented=hidden</a></li>
    <li><a id="second" href='2?y' aria-label="/2?invented=aria" style="display:block;width:50px;height:20px"></a>
    row https://fixture.invalid/2?invented=context</li>
    <li><a id="duplicate" href='1?z'>C</a></li></ul>
    """)
  try await keyboard("/1")
  let labels = editor.linkPreview.candidates.flatMap { [$0.label, $0.context] } + editor.linkPreview.skipped
  try check(!labels.joined().contains("invented") && labels.contains("https://fixture.invalid/1") &&
    labels.contains("/2"), "redacted queries in labels, context and skips")
  try check(editor.links.rule == nil && editor.linkPreview.queryKeys == [prefix+"1",prefix+"2"] &&
    editor.linkPreview.collisions == 1, "query review")
  let original = editor.linkPreview
  _ = try await editor.evaluate("document.querySelector('#second').href='1?y'; ({})")
  editor.ignoreLinkQueries(original)
  await editor.operation?.value
  try check(editor.links.rule == nil && editor.linkPreview.queryKeys.isEmpty, "collapsed paths invalidate opt-in")
  _ = try await editor.evaluate("document.querySelector('#second').href='2?y'; document.querySelector('#duplicate').href='2?z'; ({})")
  editor.ignoreLinkQueries(original)
  await editor.operation?.value
  try check(editor.links.rule == nil && editor.message.contains("Review") &&
    editor.linkPreview.collisions == 1, "changed collision requires fresh consent")
  editor.ignoreLinkQueries(editor.linkPreview)
  await editor.operation?.value
  try check(editor.links.rule?.ignoreQuery == true && editor.linkPreview.matches == [prefix+"1",prefix+"2"], "query opt-in")
  editor.navigated()
  try check(editor.links.examples.isEmpty && editor.linkHistory.isEmpty && editor.links.rule == nil, "navigation reset")
  try check(returned == nil, "selection completed without verification")

  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!)
    .appending(path: "tripwire-plain-feed-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 10_000)
  var postPage = try store.addPage(name: "Synthetic posts", url: url, mode: .newLinks, phrase: nil,
    intervalSeconds: nil, options: options, at: now)
  func visitPosts(_ sample: Capture) throws {
    now.addTimeInterval(61)
    var snapshot = postPage.snapshot(noise: .init(), userNoise: .init())
    snapshot.seenLinks = try store.seenLinks(pageID: postPage.id, among: sample.linkKeys ?? [])
    let decision = CheckEvaluator.evaluate(snapshot, first: .loaded(sample), second: .loaded(sample),
      beganAt: now, failuresBeforeAlert: 3)
    guard let next = try store.apply(decision, to: postPage.id, expectedRevision: postPage.revision, at: now)
    else { throw NSError(domain: "Post check lost", code: 1) }
    postPage = next
  }
  try visitPosts(initial)
  try visitPosts(later)
  try check(postPage.baseline?.linkKeys == originalPosts && postPage.pendingLinks.isEmpty &&
    postPage.openChange == nil && postPage.consecutiveFailures == 0, "age increment must stay quiet")
  try visitPosts(added)
  try check(postPage.pendingLinks == [statusPrefix + "105"] && postPage.openChange == nil, "new post pending")
  try visitPosts(added)
  try check(postPage.openChange?.difference.addedLinks == [statusPrefix + "105"], "only new post confirmed")
  editor.store = store
  editor.runner = CheckRunner(store: store, loader: loader, effects: CheckEffectsGroup(), now: Date.init,
    reportFailure: { preconditionFailure($0) })
  editor.exclusiveGeneration = { 1 }
  browser.window.orderFrontRegardless()
  editor.retry()
  for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
  try check(editor.ready, "plain feed reload")
  editor.mode = .link
  await editor.refresh()
  try await keyboard("001/")
  try await keyboard("002/")
  try check(editor.links.rule == plainRule, "keyboard plain feed parity")
  editor.startLinksOver()
  try await click("#hit")
  try await keyboard("002/")
  let expected = Array(keys.prefix(2))
  try check(editor.links.rule == plainRule && editor.linkPreview.matches == expected && editor.canVerify,
    "plain feed sibling span")
  let visibility = try await editor.evaluate("({state:document.visibilityState,hidden:window.__tripwireWasHidden})")
  try check(visibility["hidden"] as? Bool == false, "plain feed visibility \(visibility)")
  let cover = coverWindow(browser.window.frame)
  defer { cover.close() }
  try check(await occluded(browser.window), "plain feed picker did not become occluded")
  editor.verifyLinks()
  await editor.operation?.value
  try check(editor.canFinish, "plain feed verification")
  editor.screenUnavailable()
  try check(editor.canFinish, "screen loss discarded a completed review")
  editor.done()
  await editor.operation?.value
  try check(returned?.proof?.reviewed?.production == expected && returned?.linkRule == plainRule, "plain feed proof")
  draft.linkRule = returned?.linkRule
  let id = try draft.save(store: store, pageID: nil, owner: request.owner, generation: 1, proof: returned?.proof, at: Date())
  guard let saved = try Store.open(db, mode: .readWriteExisting).page(id), saved.options.linkRule == plainRule,
        case .loaded(let capture) = await loader.load(saved.url, policy: .init(options: saved.options)) else {
    throw NSError(domain: "Plain feed reopen or capture failed", code: 1)
  }
  try check(capture.quality == .complete && capture.linkKeys == expected, "plain feed production inventory")
}

@MainActor func regionDone(_ server: FixtureServer, port: UInt16) async throws {
  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appending(path: "tripwire-editor-done-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let previousRequests = server.servedPaths().count
  let draft = PageDraft(name: "Synthetic", address: "http://127.0.0.1:\(port)/delivery", mode: .textAppears,
    phrase: "Absent", interval: nil, regions: .init(watch: "main"), scrolling: .selectedRegion)
  let owner = UUID()
  var returned: RegionRequest.Edit?
  var completions = 0
  let request = RegionRequest(draft: draft, owner: owner, original: nil) { edit, _ in
    returned = edit
    completions += 1
  }
  let data = WKWebsiteDataStore.nonPersistent()
  let fresh = ScrollProbe()
  let loader = PageLoader(dataStore: data, timing: .init(navigationTimeout: .seconds(4), tick: .milliseconds(70),
    stableTicks: 2, settleLimit: .seconds(3)), evaluate: fresh.evaluate)
  let editor = RegionEditor(request: request, loader: loader)
  editor.runner = CheckRunner(store: store, loader: loader, effects: CheckEffectsGroup(), now: Date.init,
    reportFailure: { _ in preconditionFailure("Unexpected check failure") })
  editor.store = store
  editor.exclusiveGeneration = { 9 }
  let browser = BrowserWindowController(page: try draft.transport(at: Date()), dataStore: data,
    appearance: .system, editor: editor, closed: { _ in })
  defer { browser.window.close() }
  func loaded() async throws {
    for _ in 0..<200 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
    guard editor.ready, editor.status == 200 else { throw NSError(domain: "Editor not ready: \(editor.message)", code: 1) }
  }
  try await showEditor(browser)
  try await loaded()
  _ = try await editor.evaluate("window.__tripwireWasHidden=true;({})")
  editor.done()
  await editor.operation?.value
  guard editor.message.contains("Retry") && returned == nil else { throw NSError(domain: "Hidden editor yielded proof or omitted Retry", code: 1) }
  editor.retry()
  try await loaded()
  editor.done()
  let cancelled = editor.operation
  guard editor.locked && !browser.webView.acceptsFirstResponder else { throw NSError(domain: "Verification failed to lock picking", code: 1) }
  let originalURL = browser.webView.url
  browser.webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/final")!))
  await cancelled?.value
  guard browser.webView.url == originalURL, editor.message.contains("Navigation interrupted") else {
    throw NSError(domain: "Main frame navigation escaped verification lock: \(editor.message)", code: 1)
  }
  guard !editor.locked && completions == 0 else { throw NSError(domain: "Navigation did not cancel verification", code: 1) }
  editor.retry()
  try await loaded()
  editor.done()
  let interrupted = editor.operation
  editor.screenUnavailable()
  await interrupted?.value
  guard !editor.locked, returned == nil, completions == 0,
    editor.message == "Screen turned off or locked. Verify again." else {
    throw NSError(domain: "Verification survived losing the screen: \(editor.message)", code: 1)
  }
  let cover = coverWindow(browser.window.frame)
  defer { cover.close() }
  guard await occluded(browser.window) else { throw NSError(domain: "Region picker did not become occluded", code: 1) }
  let beforeRotation = server.servedPaths().count
  fresh.calls.removeAll()
  _ = try await editor.evaluate(ScrollProbe.install + "\n({})")
  editor.done()
  let validating = editor.operation
  _ = try await editor.evaluate("""
    (() => {
      const frame=document.createElement('iframe');
      let serial=0;
      const rotate=()=>{frame.src='/rotating-promo?turn='+serial++;};
      rotate();
      document.body.appendChild(frame);
      window.setInterval(rotate,60);
      return {};
    })()
    """)
  await validating?.value
  guard server.servedPaths().dropFirst(beforeRotation).filter({ $0.hasPrefix("/rotating-promo?") }).count >= 2 else {
    throw NSError(domain: "Expected rotating frame loads during validation: \(editor.message)", code: 1)
  }
  let interactive: [String]? = await withCheckedContinuation { continuation in
    PageLoader.evaluateScript(browser.webView, "window.probeCalls") { value, _ in
      continuation.resume(returning: value as? [String])
    }
  }
  guard interactive == [], fresh.calls == ["main/instant/start/nearest"] else {
    throw NSError(domain: "Editor calls \(String(describing: interactive)), verification calls \(fresh.calls)", code: 1)
  }
  guard let proof = returned?.proof else { throw NSError(domain: "Editor proof missing: \(editor.message)", code: 1) }
  guard completions == 1 && proof.generation == 9 && proof.owner == owner else { throw NSError(domain: "Wrong owner or duplicate completion", code: 1) }
  guard try store.pages().isEmpty else { throw NSError(domain: "Editor wrote before Save", code: 1) }
  guard server.servedPaths().dropFirst(previousRequests).filter({ $0 == "/delivery" }).count >= 4 else { throw NSError(domain: "Expected a separate verification load", code: 1) }
  _ = try draft.save(store: store, pageID: nil, owner: owner, generation: 9, proof: proof, at: Date())
  guard try store.pages().count == 1 else { throw NSError(domain: "Verified Save failed", code: 1) }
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

@MainActor func slotAndAvailability(_ url: (String) -> URL, _ dataStore: WKWebsiteDataStore) async throws {
  let loader = PageLoader(dataStore: dataStore, timing: .init(navigationTimeout: .seconds(4),
    tick: .milliseconds(75), stableTicks: 2, settleLimit: .milliseconds(1100)))
  let slot = RegionRules(watch: #"[data-label="quoted ' row"]"#, exclude: [".slot", ".slot b", ".missing"])
  func options(_ rules: RegionRules) -> WatchOptions {
    WatchOptions(ignoredPageQueryNames: ["mode"], retainedImageQueryNames: [], requiredText: nil, regions: rules)!
  }
  func read(_ route: String, _ rules: RegionRules, phrase: String = "Available") async throws -> Capture {
    let result = await loader.load(url(route), policy: .init(options: options(rules), phrase: phrase))
    guard case .loaded(let capture) = result, capture.quality == .complete else {
      throw NSError(domain: "region \(route) \(result)", code: 1)
    }
    return capture
  }
  let limited = RegionRules(watch: "main", exclude: ["header", "form"])
  let one = try await read("/auth-one", limited)
  let two = try await read("/auth-two", limited)
  guard one.auth.form == true, one.auth.control == .member, one.textLines == ["Available"],
        two.auth.form == true, one.finalURL != two.finalURL else { throw NSError(domain: "auth flags", code: 1) }
  var snapshot = PageSnapshot(addressKey: PageAddress.locationKey(url("/auth-one")), mode: .any)
  func decision(_ first: Capture, _ second: Capture) -> CheckOutcome {
    CheckEvaluator.evaluate(snapshot, first: .loaded(first), second: .loaded(second),
      beganAt: Date(), failuresBeforeAlert: 1).outcome
  }
  guard case .failed = decision(one, two) else { throw NSError(domain: "different destinations", code: 1) }
  snapshot.options = options(limited)
  guard decision(one, two) == .signInRequired(.form) else { throw NSError(domain: "ignored queries", code: 1) }
  for variant in ["multiple", "register", "disabled", "hidden", "bare", "username", "implicit"] {
    let capture = try await read("/auth-" + variant, limited)
    guard capture.auth.form == false else { throw NSError(domain: variant, code: 1) }
  }
  let framed = try await read("/auth-framed", limited)
  let accountConflict = try await read("/auth-conflict", limited)
  guard framed.auth.control == .absent, accountConflict.auth.control == nil else { throw NSError(domain: "account", code: 1) }
  for route in ["/auth", "/auth-conflict"] {
    let rules = RegionRules(watch: "#missing")
    let policy = CapturePolicy(options: options(rules))
    guard case .loaded(let missing) = await loader.load(url(route), policy: policy),
          missing.quality == .incomplete, missing.auth.missingTarget, missing.auth.form == true,
          missing.auth.control == nil else { throw NSError(domain: "stable missing target " + route, code: 1) }
    snapshot.addressKey = PageAddress.locationKey(url(route))
    snapshot.options = options(rules)
    snapshot.auth.learned = .member
    snapshot.cookieLoss = false
    guard case .failed = decision(missing, missing) else { throw NSError(domain: "missing evidence", code: 1) }
    snapshot.cookieLoss = true
    guard decision(missing, missing) == .signInRequired(.form) else { throw NSError(domain: "cookie loss", code: 1) }
  }
  for rules in [RegionRules(watch: "aside"), .init(watch: "button"), .init(watch: "main", exclude: ["main"]),
                .init(watch: "#missing", frames: ["#absent"])] {
    guard case .loaded(let failed) = await loader.load(url("/auth"), policy: .init(options: options(rules))),
          failed.quality == .incomplete, failed.auth.form == nil else { throw NSError(domain: "invalid auth region", code: 1) }
  }
  // Five ticks establish two post-sweep matches. Hold the sixth until
  // extraction starts, or until after extraction when no sample is available.
  for delayedForm: Bool? in [false, true, nil] {
    var streakTicks = 0
    var delayedSample: (@MainActor () -> Void)?
    let gapLoader = PageLoader(dataStore: dataStore, timing: .init(navigationTimeout: .seconds(4),
      tick: .milliseconds(50), stableTicks: 2, settleLimit: .seconds(2)),
      evaluate: { _, script, callback in
        if script.hasPrefix("window.scrollTo") {
          streakTicks += 1
          if streakTicks == 6 {
            delayedSample = {
              callback(["regionError": "Synthetic", "missingTarget": true, "missingIndices": [0], "form": delayedForm ?? false], nil)
            }
            return
          }
        } else if delayedForm != nil {
          delayedSample?()
        }
        callback(["regionError": "Synthetic", "missingTarget": true, "missingIndices": [0], "form": true], nil)
      })
    let result = await gapLoader.load(url("/auth"), policy: .init(options: options(.init(watch: "#missing"))))
    if delayedForm == nil { delayedSample?() }
    let qualifies = delayedForm == true
    guard case .loaded(let page) = result, page.quality == .incomplete, streakTicks == 6,
          page.auth.form == (qualifies ? true : nil), page.auth.missingTarget == qualifies else {
      let sample = delayedForm.map { String($0) } ?? "unavailable"
      throw NSError(domain: "late form sample \(sample), expected evidence: \(qualifies), ticks: \(streakTicks), result: \(result)", code: 1)
    }
  }
  var changingTicks = 0
  let changing = PageLoader(dataStore: dataStore, timing: .init(navigationTimeout: .seconds(4),
    tick: .milliseconds(50), stableTicks: 2, settleLimit: .milliseconds(950)),
    evaluate: { _, _, callback in
      changingTicks += 1
      callback(["regionError": "Synthetic", "missingTarget": true, "missingIndices": [changingTicks % 2], "form": true], nil)
    })
  let absent = RegionRules(scope: .selectedRegions, watches: [.init(selector: "#a"), .init(selector: "#b")])
  guard case .loaded(let interrupted) = await changing.load(url("/auth"), policy: .init(options: options(absent))),
        interrupted.quality == .incomplete, changingTicks > 5, !interrupted.auth.missingTarget
  else { throw NSError(domain: "changing set of missing targets", code: 1) }
  for interrupted in [false, true] {
    var ticks = 0
    let short = PageLoader(dataStore: dataStore, timing: .init(navigationTimeout: .seconds(4),
      tick: .milliseconds(50), stableTicks: interrupted ? 2 : 100, settleLimit: .seconds(2)),
      evaluate: { view, script, callback in
        if script.hasPrefix("window.scrollTo") {
          ticks += 1
          if interrupted && ticks.isMultiple(of: 2) {
            callback(["regionError": "Synthetic", "missingTarget": true, "missingIndices": [0], "form": false], nil)
            return
          }
        }
        PageLoader.evaluateScript(view, script, callback)
      })
    let result = await short.load(url("/auth"), policy: .init(options: options(.init(watch: "#missing"))))
    guard case .loaded(let partial) = result,
          ticks >= 5, partial.auth.form == nil, partial.quality == .incomplete else {
      throw NSError(domain: "interrupted form streak \(interrupted), ticks \(ticks), \(result)", code: 1)
    }
  }
  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appending(path: "tripwire-slots-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  func sequence(_ base: Capture, _ pairs: [(Capture, Capture)], _ rules: RegionRules,
                phrase: Bool = false, seen: Bool = false) throws -> PageRecord {
    var page = try store.addPage(name: "Synthetic", url: URL(string: base.finalURL)!,
      mode: phrase ? .textAppears : .any, phrase: phrase ? "Available" : nil,
      intervalSeconds: nil, options: options(rules), at: now)
    for (index, pair) in ([(base, base)] + pairs).enumerated() {
      now.addTimeInterval(61)
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
        first: .loaded(pair.0), second: .loaded(pair.1), beganAt: now, failuresBeforeAlert: 3)
      guard decision.newNoise == Noise(),
        let saved = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now),
        saved.consecutiveFailures == 0 else { throw NSError(domain: "slot \(decision)", code: 1) }
      page = saved
      if seen && index == 2 {
        guard let change = page.openChange, !change.difference.removedImages.isEmpty else {
          throw NSError(domain: "missing ad removal", code: 1)
        }
        try store.markSeen(pageID: page.id, changeID: change.id, revision: change.revision, at: now)
        page = try store.page(page.id)!
      }
    }
    return page
  }
  let required = WatchOptions(ignoredPageQueryNames: ["mode"], retainedImageQueryNames: [], requiredText: "Intro")!
  var protectedPage = try store.addPage(name: "Synthetic", url: url("/required?mode=full"),
    mode: .any, phrase: nil, intervalSeconds: nil, options: required, at: now)
  for (mode, failures) in [("full", 0), ("shell", 1), ("shell", 2), ("full", 0)] {
    now = protectedPage.nextCheckAt!
    let route = url("/required?mode=" + mode)
    let first = await loader.load(route, policy: .init(options: required))
    let second = await loader.load(route, policy: .init(options: required))
    let decision = CheckEvaluator.evaluate(protectedPage.snapshot(noise: Noise(), userNoise: Noise()),
      first: first, second: second, beganAt: now, failuresBeforeAlert: 3)
    guard let saved = try store.apply(decision, to: protectedPage.id, expectedRevision: protectedPage.revision, at: now),
      saved.consecutiveFailures == failures, saved.openChange == nil, saved.baseline?.textLines == ["Intro", "A"]
    else { throw NSError(domain: "required label \(decision)", code: 1) }
    protectedPage = saved
  }
  let preview = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400),
    configuration: loader.makeConfiguration())
  let destination = "Deliver to Synthetic " + String(repeating: "0", count: 5)
  let route = url("/delivery")
  async let firstVisit = loader.load(route)
  async let secondVisit = loader.load(route)
  guard case .loaded(let firstDelivery) = await firstVisit,
        case .loaded(let secondDelivery) = await secondVisit,
        firstDelivery.hasDeliveryProof, secondDelivery.hasDeliveryProof,
        firstDelivery.textLines == [destination, "Intro"], firstDelivery == secondDelivery else {
    throw NSError(domain: "concurrent delivery captures", code: 1)
  }
  let conflict = try await read("/delivery-frame", .init())
  guard conflict.textLines == [destination, "Intro", "Deliver to: Synthetic"], !conflict.hasDeliveryProof else {
    throw NSError(domain: "malformed delivery label in frame", code: 1)
  }
  let pickerTest = RegionRules.picker + RegionRules.generator + """
    const target = document.querySelector('iframe').contentDocument.querySelector('a');
    const r = rectangle(target);
    if (!r.length || hit(r[0]+r[2]/2,r[1]+r[3]/2,false)!==target) throw Error('Scaled hit missed.');
    const row=generate(target);
    if (row.entry.selector!=='a.good' || row.entry.frames[0]!=='#outer') throw Error('Unsafe selector.');
    target.className='hidden unstable123';
    target.setAttribute('role','invalid');
    if (generate(target).entry) throw Error('Unsupported endpoint.');
    target.remove();
    try { node(row.id); } catch { return true; }
    return false;
    """
  preview.pageZoom = 1.25
  let picked = try await preview.evaluateJavaScript("""
    (() => {
      document.body.innerHTML='<div style="height:140px"></div><iframe id="outer" style="width:250px;height:120px;border:6px solid;transform:scale(.8)"></iframe><div style="height:900px"></div>';
      const child=document.querySelector('iframe').contentDocument;
      child.body.innerHTML='<div style="height:80px"></div><a class="active good bad123">Row</a><div style="height:900px"></div>';
      window.scrollTo(0,100);
      child.defaultView.scrollTo(0,60);
      return \(RegionRules().script("", beforeFiltering: pickerTest));
    })()
    """)
  guard picked as? Bool == true else { throw NSError(domain: "Picker geometry: \(picked ?? "missing")", code: 1) }
  preview.pageZoom = 1
  let mixed = RegionRules(scope: .selectedRegions, watches: [.init(selector: "main"), .init(selector: "aside")],
    exclusions: [.init(selector: ".promo", global: true)])
  let sampleScript = mixed.script("return {...capture(),evidence};", live: true,
    beforeFiltering: RegionRules.picker + RegionRules.evidence)
  let evidenceCheck = try await preview.evaluateJavaScript("""
    (() => {
      document.body.innerHTML='<main>List<div class="promo">Offer</div></main><aside>Other</aside>';
      const read=()=>\(sampleScript);
      const first=read();
      document.querySelector('aside').append(document.querySelector('.promo'));
      document.querySelector('main').append(" edit");
      const second=read();
      return first.documents[0]==='List' && second.documents[0]==='List edit' &&
        first.evidence.exclusions[0]!==second.evidence.exclusions[0] &&
        !second.documents.join('').includes('Offer') && !document.body.querySelector('[style]');
    })()
    """)
  guard evidenceCheck as? Bool == true else { throw NSError(domain: "Shifted exclusion evidence", code: 1) }
  let checked = try await preview.evaluateJavaScript("""
    (() => {
      const label = '\(destination)';
      let n = 0;
      const check = (html, expected, fail = false) => {
        n++;
        document.body.innerHTML = html;
        const button = document.querySelector('button');
        if (fail) button.append = function(node) { this.appendChild(node); throw Error('synthetic'); };
        const before = document.body.innerHTML, text = document.body.innerText;
        const result = \(RegionRules(exclude: [".gap"]).script("return capture();", search: true));
        if (!!result.delivery !== expected || result.documents?.[0] === undefined ||
            document.body.innerHTML !== before || document.body.innerText !== text)
          throw Error('Delivery fixture ' + n + ' proof ' + !!result.delivery + ' error ' + result.regionError +
            ' html ' + (document.body.innerHTML === before) + ' text ' + (document.body.innerText === text) +
            ' style ' + document.querySelector('.gap')?.getAttribute('style'));
        return true;
      };
      const button = '<button>' + label + '</button>';
      return check('<nav>' + button + '</nav>', true) &&
        check('<header><a href="#">Other<br>' + label + '</a></header>', true) &&
        check('<div role="banner"><span role="button">' + label + '</span></div>', true) &&
        check('<header>Prefix ' + button + '</header><main>' + label + '</main>', false) &&
        check('<nav>' + button + '</nav>', false, true) &&
        check('<main><nav>' + button + '</nav></main>', false) &&
        check('<div role="main "><nav>' + button + '</nav></div>', false) &&
        check('<nav><div role="list group">' + button + '</div></nav>', false) &&
        check('<nav><span role="link group">' + button + '</span></nav>', false) &&
        check('<nav><button>' + label + '<span role=" button "></span></button></nav>', false) &&
        check('<nav><button role="link button">' + label + '</button></nav>', false) &&
        check('<nav role="navigation group">' + button + '</nav>', false) &&
        check('<div role="navigation banner">' + button + '</div>', false) &&
        check('<nav><button>' + label + '<span class="gap">Other</span></button></nav>', false) &&
        check('<nav><button style="overflow:hidden;width:10px;white-space:nowrap">' + label + '</button></nav>', false) &&
        check('<nav><span role="link">' + button + '</span></nav>', false) &&
        check('<nav>' + button + button + '</nav>', false) &&
        check('<nav>' + button + '<button>Deliver to: Synthetic</button></nav>', false) &&
        check('<nav>' + '<div>'.repeat(32) + button + '</div>'.repeat(32) + '</nav>', false);
    })()
    """)
  guard checked as? Bool == true else { throw NSError(domain: "delivery origin and restoration", code: 1) }
  let limit = try await preview.evaluateJavaScript("""
    (() => {
      document.body.innerHTML = '<nav><button>\(destination)</button></nav><main>x</main>';
      const read = () => \(RegionRules().script("return capture();"));
      const {delivery, ...base} = read();
      if (!delivery) return false;
      const available = 16 * 1024 * 1024 - new TextEncoder().encode(JSON.stringify(base)).length;
      const main = document.querySelector('main');
      main.textContent = 'x'.repeat(available + 1);
      const full = read();
      if (!full.documents || full.delivery) return false;
      main.append('x');
      return read().overflow === true;
    })()
    """)
  guard limit as? Bool == true else { throw NSError(domain: "optional delivery hint at capture limit", code: 1) }
  let previewResult = try await preview.evaluateJavaScript("""
    document.body.innerHTML = '<main>Before <span class="slot" style="color:red">Promo</span> After</main>';
    const target = document.querySelector('.slot');
    const report = \(RegionRules(watch: "main", exclude: [".slot"]).script("return capture();", preview: true, search: true));
    [report.included, report.excluded, report.documents[0] === 'Before After' ? 1 : 0,
     target.getAttribute('style') === 'color:red' ? 1 : 0, target.getAnimations().length,
     document.querySelector('main').getAnimations().length, document.body.innerText.includes('Promo') ? 1 : 0]
    """)
  guard previewResult as? [Int] == [1, 1, 1, 1, 1, 1, 1] else {
    throw NSError(domain: "preview matches, highlights and restoration", code: 1)
  }
  // Alternate the trailing slot on every poll including the atomic capture.
  // A timer could alias the polling interval and accidentally let the page settle.
  let trailingRules = RegionRules(watch: "main", exclude: [".slot"])
  let before = try await read("/trailing", trailingRules)
  var polls = 0
  let rotating = PageLoader(dataStore: dataStore, timing: .init(navigationTimeout: .seconds(4),
    tick: .milliseconds(75), stableTicks: 2, settleLimit: .milliseconds(1100)), evaluate: { view, script, callback in
      polls += 1
      let mutation = """
        (() => {
          const main = document.querySelector('main'), slot = main.querySelector('.slot');
          if (slot) slot.remove();
          if (\(polls) === 3) main.insertAdjacentHTML('beforeend', '<div>Available</div>');
          if (!slot) main.insertAdjacentHTML('beforeend', '<div class="slot">Sponsored</div>');
        })();
        """
      PageLoader.evaluateScript(view, mutation + script, callback)
    })
  let trailing = await rotating.load(url("/trailing"),
    policy: .init(options: options(trailingRules), phrase: "Available"))
  let lazy = await loader.load(url("/lazy-row"), policy: .init(options: options(.init(watch: "#row"))))
  guard case .loaded(let row) = lazy, row.quality == .complete, row.textLines == ["Available"],
    case .loaded(let edited) = trailing, edited.quality == .complete, polls >= 5,
    Comparison.contains(edited, phrase: "Available")
  else { throw NSError(domain: "lazy target \(lazy), trailing slot \(trailing)", code: 1) }
  let confirmed = try sequence(before, [(edited, edited), (edited, edited)], trailingRules)
  guard confirmed.openChange?.difference.addedLines == ["Available"] else {
    throw NSError(domain: "missing edit alongside trailing slot", code: 1)
  }
  let timer = try await read("/countdown", .init(), phrase: "sec Qty 4")
  guard timer.textLines.first?.hasPrefix("Ends in ") == true,
        Comparison.contains(timer, phrase: "sec Qty 4")
  else { throw NSError(domain: "timer settling or raw search", code: 1) }
  let baseline = try await read("/slot?mode=filled", slot)
  let gap = try await read("/slot?mode=gap", slot, phrase: "Start End")
  guard baseline.textLines == ["Start End"], baseline.imageURLs.isEmpty,
    !Comparison.contains(gap, phrase: "Start End"), !Comparison.contains(baseline, phrase: "Available")
  else { throw NSError(domain: "excluded text or frame", code: 1) }
  let unmarked = try await read("/slot?mode=filled", .init())
  for edit in ["", "-edit"] {
    func capture(_ mode: String) async throws -> Capture { try await read("/slot?mode=" + mode + edit, slot) }
    let empty = try await capture("empty"), full = try await capture("delay")
    let churn = try await capture("rotate"), image = try await capture("rotate-image")
    let expected = edit.isEmpty ? [] : ["Available"]
    for pair in [(empty, full), (full, empty), (churn, full), (full, full), (churn, churn)] {
      for phrase in [false, true] {
        let page = try sequence(baseline, [pair, pair], slot, phrase: phrase)
        guard (page.openChange == nil) == edit.isEmpty,
          phrase || (page.openChange?.difference.addedLines ?? []) == expected,
          page.openChange?.difference.addedImages.isEmpty != false
        else { throw NSError(domain: "excluded churn \(edit)", code: 1) }
      }
    }
    let genuine = try sequence(baseline, [(churn, image), (image, churn)], slot)
    guard genuine.openChange?.difference.addedImages == [url("/lazy.svg").absoluteString],
      genuine.openChange?.difference.addedLines == expected
    else { throw NSError(domain: "genuine image", code: 1) }
    let first = try await read("/slot?mode=empty-first" + (edit.isEmpty ? "" : "-common"), .init())
    let second = try await read("/slot?mode=empty-second" + (edit.isEmpty ? "" : "-common"), .init())
    let rotated = try sequence(unmarked, [(first, first), (second, second)], .init())
    guard (rotated.openChange?.difference.removedLines.isEmpty == false) == !edit.isEmpty
    else { throw NSError(domain: "common addition and rotating replacement \(edit): \(first.textLines), \(second.textLines), \(String(describing: rotated.openChange))", code: 1) }
    for rules in [slot, RegionRules()] {
      let absent = try await read("/slot?mode=empty" + edit, rules)
      let back = try await read("/slot?mode=filled" + edit, rules)
      let base = rules == slot ? baseline : unmarked
      let removed = [(absent, absent), (absent, absent)]
      let restored = removed + [(back, back), (back, back)]
      let deletion = try sequence(base, removed, rules)
      let returned = try sequence(base, restored, rules)
      guard (deletion.openChange?.difference.removedImages.isEmpty == false) == (rules != slot),
        (returned.openChange == nil) == edit.isEmpty,
        returned.openChange?.difference.removedImages.isEmpty != false
      else { throw NSError(domain: "slot restoration \(edit)", code: 1) }
      if rules != slot {
        let fresh = try sequence(base, restored, rules, seen: true)
        guard fresh.openChange?.difference.addedImages == base.imageURLs else {
          throw NSError(domain: "ad addition after acknowledgement", code: 1)
        }
      }
    }
  }
  for rules in [RegionRules(), RegionRules(watch: "#first")] {
    let old = try await read("/rows?mode=original", rules), swap = try await read("/rows?mode=swap", rules)
    let page = try sequence(old, [(swap, swap), (swap, swap)], rules)
    guard rules.watch == nil ? page.openChange == nil : page.openChange?.difference.addedLines == ["Closed"]
    else { throw NSError(domain: "row swap", code: 1) }
  }
  let duplicate = try await read("/rows?mode=duplicate", .init(watch: "#first"))
  let moved = try await read("/rows?mode=duplicate-swap", .init(watch: "#first"))
  guard duplicate.textLines == ["A", "Open"], moved.textLines == ["A", "Closed"] else {
    throw NSError(domain: "duplicate labels", code: 1)
  }
  let growing = RegionRules(scope: .selectedRegions, watches: [.init(selector: "section"), .init(selector: "main")],
    exclusions: [.init(selector: ".promo"), .init(selector: ".promo")])
  let original = try await read("/growth?mode=base", growing, phrase: "Start End")
  let growth = try await read("/growth?mode=edit", growing, phrase: "Other Start")
  let change = try sequence(original, [(growth, growth), (growth, growth)], growing)
  guard original.textLines == ["Other", "Start End"], original.lineRegions == [0, 1],
    !Comparison.contains(original, phrase: "Start End"), !Comparison.contains(growth, phrase: "Other Start"),
    change.openChange?.difference.addedLines == ["Added"], change.openChange?.difference.rowRegions == [1]
  else { throw NSError(domain: "regional growth and search gaps", code: 1) }
  let nestedRules = RegionRules(scope: .selectedRegions, watches: [
    .init(selector: "p", frames: ["iframe", "iframe"]), .init(selector: "p:first-of-type")],
    exclusions: [.init(selector: "p:last-of-type"), .init(selector: ".optional", frames: ["#missing"])])
  let nested = try await read("/nested", nestedRules)
  guard nested.lineRegions == [0, 1], nested.textLines == ["synthetic inner", "synthetic outer start"]
  else { throw NSError(domain: "scoped exclusions", code: 1) }
  for (route, rules) in [("/picture", RegionRules(watch: "img")), ("/picture", .init(exclude: [".missing"])),
                         ("/picture-frame", .init(frames: ["iframe"]))] {
    let picture = try await read(route, rules)
    guard picture.auth.readable, picture.textLines.isEmpty, picture.imageURLs.count == 1
    else { throw NSError(domain: "image-only probe", code: 1) }
  }
  let inner = try await read("/nested", .init(watch: "p", frames: ["iframe", "iframe"]))
  guard inner.textLines == ["synthetic inner"] else { throw NSError(domain: "frame path", code: 1) }
  for (route, rules) in [
    ("/nested", RegionRules(scope: .selectedRegions, watches: [.init(selector: "body"), .init(selector: "p", frames: ["iframe"])])),
    ("/nested", .init(scope: .selectedRegions, watches: [.init(selector: "iframe"), .init(selector: "iframe")])),
    ("/nested", .init(scope: .selectedRegions, watches: [.init(selector: "iframe", signatures: [.init(localName: "iframe", role: "group")])])),
    ("/nested", .init(scope: .selectedRegions, exclusions: [.init(selector: "p", signatures: [.init(localName: "p", role: "absent")])])),
    ("/nested", RegionRules(watch: "p")), ("/nested", .init(frames: ["iframe"], exclude: ["body"])),
    ("/cross", .init(frames: ["iframe"])), ("/slot?mode=filled", .init(watch: "#hidden")),
    ("/nested", .init(watch: "#missing")), ("/nested", .init(exclude: ["body"])), ("/nested", .init(watch: "["))] {
    let result = await loader.load(url(route), policy: .init(options: options(rules)))
    guard case .loaded(let invalid) = result,
      invalid.quality == .incomplete, invalid.incompleteReason != nil
    else { throw NSError(domain: "invalid region \(route) \(rules): \(result)", code: 1) }
  }
}

@MainActor func checkVisibility(_ url: URL, _ dataStore: WKWebsiteDataStore, _ timing: LoaderTiming, _ mode: Scrolling) async throws {
  // Hide a real capture window between samples, or just as extraction starts.
  for (duringSweep, missing) in [(true, false), (false, false), (true, true)] {
    var interrupted = false
    var sawHidden = false
    var restoredVisible = false
    var lastVisibility = "not sampled"
    let loader = PageLoader(dataStore: dataStore, timing: timing, evaluate: { view, script, callback in
      guard !interrupted, extraction(script) != duringSweep,
        let window = view.window else { PageLoader.evaluateScript(view, script, callback); return }
      interrupted = true
      window.orderOut(nil)
      Task { @MainActor in
        @MainActor func waitFor(_ state: String) async -> Bool {
          for _ in 0..<40 {
            lastVisibility = (try? await view.evaluateJavaScript("document.visibilityState")) as? String ?? "unavailable"
            if lastVisibility == state { return true }
            try? await Task.sleep(for: .milliseconds(20))
          }
          return false
        }
        sawHidden = await waitFor("hidden")
        if duringSweep {
          window.orderFrontRegardless()
          restoredVisible = await waitFor("visible")
          guard restoredVisible else { callback(nil, nil); return }
        }
        PageLoader.evaluateScript(view, script, callback)
      }
    })
    let rules = missing ? RegionRules(watch: "#missing") :
      (mode == .selectedRegion ? .init(watch: "body") : .init())
    let result = await loader.load(url, policy: scrollPolicy(mode, rules))
    let stage = duringSweep ? "sampling" : "extraction"
    let details = "\(mode) \(stage), missing=\(missing), interrupted=\(interrupted), hidden=\(sawHidden), restored=\(duringSweep ? String(restoredVisible) : "not requested"), last=\(lastVisibility)"
    guard interrupted, sawHidden, !duringSweep || restoredVisible else {
      throw NSError(domain: "Visibility fixture failed: \(details), result=\(result)", code: 1)
    }
    guard result == .obscured else { throw NSError(domain: "Expected obscured: \(details), got \(result)", code: 1) }
    print("Visibility fixture passed: \(details)")
  }
}

@MainActor private final class FixtureNotifications: NotificationService {
  var requests = [UNNotificationRequest]()
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws { requests.append(request) }
  func remove(identifiers: [String]) {}
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() {}
}

@MainActor private func videoOnlyLinkWhileMinimized(_ route: (String) -> URL, _ server: FixtureServer) async throws {
  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appending(path: "tripwire-video-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let data = WKWebsiteDataStore.nonPersistent()
  let timing = LoaderTiming(navigationTimeout: .seconds(5), tick: .milliseconds(100), stableTicks: 3, settleLimit: .seconds(5))
  let seed = [route("/post/1").absoluteString, route("/post/2").absoluteString]
  let arrival = route("/post/3").absoluteString
  var now = Date(timeIntervalSince1970: 10000)
  func fail(_ reason: String) -> NSError { NSError(domain: "Video-only link: " + reason, code: 1) }
  func configure() async throws -> Int64 {
    let store = try Store.open(db, mode: .readWrite)
    var draft = PageDraft(name: "Synthetic video", address: route("/video-feed").absoluteString,
      mode: .newLinks, phrase: "", interval: 600, scrolling: .stayAtTop)
    var edit: RegionRequest.Edit?
    let request = RegionRequest(draft: draft, owner: UUID(), original: nil) { value, _ in edit = value }
    let loader = PageLoader(dataStore: data, timing: timing)
    let editor = RegionEditor(request: request, loader: loader)
    editor.store = store
    editor.runner = CheckRunner(store: store, loader: loader, effects: CheckEffectsGroup(),
      now: Date.init, reportFailure: { preconditionFailure($0) })
    editor.exclusiveGeneration = { 1 }
    let browser = BrowserWindowController(page: try draft.transport(at: now), dataStore: data,
      appearance: .system, editor: editor, closed: { _ in })
    defer { browser.window.close() }
    try await showEditor(browser)
    for _ in 0..<250 where !editor.ready { try await Task.sleep(for: .milliseconds(20)) }
    editor.mode = .link
    await editor.refresh()
    guard let example = editor.linkPreview.candidates.first(where: { $0.key == seed[0] }) else { throw fail(editor.message) }
    editor.chooseLink(example)
    await editor.operation?.value
    guard editor.linkPreview.matches == seed && editor.canVerify else { throw fail("Preview: \(editor.message)") }
    editor.verifyLinks()
    await editor.operation?.value
    guard editor.canFinish else { throw fail("Verify: \(editor.message)") }
    editor.done()
    await editor.operation?.value
    guard let edit, let rule = edit.linkRule, rule.role == .timestamp, rule.rows == .listitem,
          edit.proof?.reviewed?.production == seed else { throw fail("Done: \(editor.message)") }
    draft.linkRule = rule
    return try draft.save(store: store, pageID: nil, owner: request.owner, generation: 1, proof: edit.proof, at: now)
  }
  let id = try await configure()
  let console = NSWindow(contentRect: NSRect(x: 70, y: 70, width: 160, height: 80),
    styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
  console.isReleasedWhenClosed = false
  console.alphaValue = 0
  console.ignoresMouseEvents = true
  console.orderFrontRegardless()
  defer { console.close() }
  console.miniaturize(nil)
  for _ in 0..<100 where !console.isMiniaturized { try await Task.sleep(for: .milliseconds(20)) }
  let service = FixtureNotifications()
  func scheduled() async throws -> PageRecord {
    let store = try Store.open(db, mode: .readWriteExisting)
    guard let before = try store.page(id), let due = before.nextCheckAt, console.isMiniaturized, !NSApp.isActive
    else { throw fail("No due check, active app or restored console") }
    now = due
    var safe = true, views = Set<ObjectIdentifier>()
    let loader = PageLoader(dataStore: data, timing: timing, evaluate: { view, script, callback in
      views.insert(ObjectIdentifier(view))
      safe = safe && console.isMiniaturized && !NSApp.isActive && view.window?.isKeyWindow == false
        && view.window?.alphaValue == 0 && view.window?.ignoresMouseEvents == true
      PageLoader.evaluateScript(view, script, callback)
    })
    let notifier = UserNotifier(service: service)
    let effects = NotificationEffects(store: store, notifier: notifier)
    let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { now },
      reportFailure: { preconditionFailure($0) })
    let scheduler = CheckScheduler(store: store, runner: runner, now: { now }, reportFailure: { preconditionFailure($0) })
    scheduler.start()
    for _ in 0..<700 where scheduler.nextWake == nil {
      safe = safe && console.isMiniaturized && !NSApp.isActive && NSApp.keyWindow == nil
      try await Task.sleep(for: .milliseconds(20))
    }
    await scheduler.stopAndDrain()
    await notifier.drain()
    guard safe, views.count == 2, let page = try store.page(id), page.lastCheckAt == now,
          page.consecutiveFailures == 0, page.revision > before.revision
    else { throw fail("Check at \(now): safe=\(safe), views=\(views.count)") }
    return page
  }
  let first = try await scheduled()
  guard first.baseline?.linkKeys == seed, first.linkInventory?.keys == seed, first.openChange == nil,
        first.pendingLinks.isEmpty, service.requests.isEmpty else { throw fail("Seed") }
  server.advanceVideoFeed()
  let pending = try await scheduled()
  guard pending.pendingLinks == [arrival], pending.openChange == nil, pending.linkInventory?.keys == seed + [arrival],
        pending.nextCheckAt == now.addingTimeInterval(60), service.requests.isEmpty else { throw fail("Pending") }
  let confirmed = try await scheduled()
  let store = try Store.open(db, mode: .readWriteExisting)
  guard let card = confirmed.openChange, card.difference.addedLinks == [arrival], card.capture?.linkKeys == [arrival],
        confirmed.pendingLinks.isEmpty, let head = try store.noticeHead(id, channel: "change"), head.accepted,
        head.episode == card.episode, service.requests.count == 1, let request = service.requests.first,
        request.identifier == head.id, request.content.categoryIdentifier == "tripwire.links",
        request.content.title == "Synthetic video changed", request.content.body == "1 link added. Click to review in Tripwire.",
        request.content.userInfo["pageID"] as? Int64 == id, request.content.userInfo["episode"] as? String == card.episode
  else { throw fail("Card or notice") }
  try store.markSeen(pageID: id, changeID: card.id, revision: card.revision, at: now)
  server.advanceVideoFeed()
  for _ in 0..<2 {
    let quiet = try await scheduled()
    guard quiet.linkInventory?.keys == seed + [arrival], quiet.pendingLinks.isEmpty, quiet.openChange == nil,
          try store.noticeHeads().isEmpty, service.requests.count == 1 else { throw fail("Reordered feed") }
  }
  print("Video-only arrival passed: verified picker, minimized scheduler, confirmation, notice and quiet restart")
}

@MainActor private func coverWindow(_ frame: NSRect) -> NSWindow {
  let cover = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
  cover.isReleasedWhenClosed = false
  cover.ignoresMouseEvents = true
  cover.isOpaque = true
  cover.backgroundColor = .black
  cover.level = .init(rawValue: NSWindow.Level.floating.rawValue + 1)
  cover.orderFrontRegardless()
  return cover
}

@MainActor private func occluded(_ window: NSWindow) async -> Bool {
  let limit = ContinuousClock.now + .seconds(2)
  while window.occlusionState.contains(.visible), ContinuousClock.now < limit {
    try? await Task.sleep(for: .milliseconds(20))
  }
  return window.isVisible && !window.occlusionState.contains(.visible)
}

private let backgroundTiming = LoaderTiming(navigationTimeout: .seconds(5), tick: .milliseconds(300),
  stableTicks: 3, settleLimit: .seconds(8))

private func backgroundContent(_ capture: Capture, _ route: (String) -> URL) -> Bool {
  capture.textLines.sorted() == ["io:fired", "raf:active", "visibility:visible"] &&
    Set(capture.imageURLs) == Set([route("/fade.svg").absoluteString, route("/lazy.svg").absoluteString])
}

@MainActor private func coveredCapture(_ route: (String) -> URL) async throws {
  guard let screen = NSScreen.screens.min(by: { $0.frame.minX < $1.frame.minX }) else {
    throw NSError(domain: "Missing screen", code: 1)
  }
  let corner = NSRect(origin: screen.frame.origin, size: NSSize(width: 80, height: 80))
  let data = WKWebsiteDataStore.nonPersistent()
  var cover: NSWindow?
  defer { cover?.close() }
  var observed = false
  let loader = PageLoader(dataStore: data, timing: backgroundTiming, evaluate: { view, script, callback in
    guard cover == nil, let window = view.window else {
      return PageLoader.evaluateScript(view, script, callback)
    }
    window.setFrameOrigin(NSPoint(x: corner.maxX - window.frame.width, y: corner.maxY - window.frame.height))
    cover = coverWindow(corner)
    Task { @MainActor in
      observed = await occluded(window)
      PageLoader.evaluateScript(view, script, callback)
    }
  })
  let url = route("/concurrent")
  let result = await loader.load(url)
  guard observed else { throw NSError(domain: "Capture did not become occluded", code: 1) }
  guard case .loaded(let capture) = result, capture.quality == .complete, backgroundContent(capture, route) else {
    throw NSError(domain: "Covered capture rejected or incomplete: \(result)", code: 1)
  }

  let window = NSWindow(contentRect: corner, styleMask: .borderless, backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  window.level = .floating
  window.ignoresMouseEvents = true
  let configuration = WKWebViewConfiguration()
  configuration.websiteDataStore = data
  let view = WKWebView(frame: .zero, configuration: configuration)
  window.contentView = view
  window.orderFrontRegardless()
  guard await occluded(window), !PageLoader.canRender(view) else {
    throw NSError(domain: "Covered fallback must reject rendering", code: 1)
  }
  PageLoader.keepRendering(view)
  guard PageLoader.canRender(view) else { throw NSError(domain: "Covered view cannot render", code: 1) }
  window.orderOut(nil)
  guard !PageLoader.canRender(view) else { throw NSError(domain: "Ordered-out view can render", code: 1) }

  let original = PageLoader.displayAsleep
  defer { PageLoader.displayAsleep = original }
  PageLoader.displayAsleep = { true }
  let sleeping = PageLoader(dataStore: data, timing: .init(navigationTimeout: .milliseconds(150)))
  guard case .obscured = await sleeping.load(url) else {
    throw NSError(domain: "Sleeping display did not interrupt capture", code: 1)
  }
}

/// Exercise the real window server. Hiding the app must leave WebKit rendering
/// while ordering out the capture window itself must still fail checkVisibility.
@MainActor private func checkBackground(_ route: (String) -> URL, _ dataStore: WKWebsiteDataStore, links: Bool = false) async throws {
  let url = route(links ? "/link-feed" : "/concurrent")
  let options = links ? try WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, scrolling: .stayAtTop, linkRule: articleRule())! : WatchOptions()
  // AppKit normally moves a titled window back onto a display.
  final class TestConsole: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  }
  let console = TestConsole(contentRect: NSRect(x: 70, y: 70, width: 160, height: 80),
    styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
  console.isReleasedWhenClosed = false
  console.alphaValue = 0
  console.ignoresMouseEvents = true
  console.orderFrontRegardless()
  defer {
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    console.close()
  }
  let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"]!).appending(path: "tripwire-background-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let timing = backgroundTiming
  enum Scenario: CaseIterable { case inactive, offscreen, minimizing, minimized, hiding, hidden, interrupted }
  for scenario in Scenario.allCases {
    if scenario == .offscreen {
      let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
      console.setFrameOrigin(NSPoint(x: left - console.frame.width - 100, y: 70))
    }
    if scenario == .minimizing { console.center() }
    var started = false
    var safeWindows = true
    var extractions = 0
    var views: [WKWebView] = []
    let loader = PageLoader(dataStore: dataStore, timing: timing, evaluate: { view, script, callback in
      if !views.contains(view) { views.append(view) }
      guard let surface = view.window else { preconditionFailure("Detached WebKit view") }
      safeWindows = safeWindows && !NSApp.isActive && !surface.isKeyWindow && surface.alphaValue == 0
        && surface.ignoresMouseEvents && surface.level.rawValue > NSWindow.Level.normal.rawValue
      if !started {
        started = true
        if scenario == .minimizing { console.miniaturize(nil) }
        if scenario == .hiding { NSApp.hide(nil) }
        if scenario == .interrupted { surface.orderOut(nil) }
      }
      if extraction(script) { extractions += 1 }
      // The interrupted pair contains a destination that must never enter history.
      let poison = links && scenario == .interrupted && views.count <= 2
        ? "document.querySelector('a').href='https://fixture.invalid/item/99';" : ""
      PageLoader.evaluateScript(view, poison + script, callback)
    })
    let page = try store.addPage(name: "Synthetic \(scenario)", url: url, mode: links ? .newLinks : .any,
      phrase: nil, intervalSeconds: nil, options: options, at: Date())
    let runner = CheckRunner(store: store, loader: loader, effects: CheckEffectsGroup(), now: Date.init,
      reportFailure: { _ in preconditionFailure("Unexpected background check error") })
    let deferral = await runner.check(page)
    let state: Bool
    switch scenario {
    case .inactive: state = console.isVisible && !NSApp.isActive
    case .offscreen: state = console.isVisible && !NSScreen.screens.contains { $0.frame.intersects(console.frame) }
    case .minimizing, .minimized: state = console.isMiniaturized
    case .hiding, .hidden, .interrupted: state = NSApp.isHidden && !console.isVisible
    }
    if links {
      let keys = ["https://fixture.invalid/item/1", "https://fixture.invalid/item/2"]
      guard state, safeWindows, deferral == nil, views.count == (scenario == .interrupted ? 4 : 2),
            let saved = try store.page(page.id), saved.linkInventory?.keys == keys,
            saved.baseline?.linkKeys == keys, saved.pendingLinks.isEmpty, saved.openChange == nil,
            try store.seenLinks(pageID: page.id, among: keys + ["https://fixture.invalid/item/99"]) == Set(keys)
      else { throw NSError(domain: "Background links \(scenario): \(views.count) views", code: 1) }
      print("Background links \(scenario) passed")
      continue
    }
    // One intact companion from the discarded pair, then both fresh loads.
    guard state, safeWindows, deferral == nil, extractions >= (scenario == .interrupted ? 3 : 2),
      let capture = try store.page(page.id)?.baseline,
      backgroundContent(capture, route)
    else {
      throw NSError(domain: "Background \(scenario): state=\(state), safeWindows=\(safeWindows), extractions=\(extractions), deferred=\(String(describing: deferral))", code: 1)
    }
    print("Background \(scenario) passed: visible, animation, intersection and both images")
  }
  if links { return }
  // Use the app's sampling cadence while hidden. A changing page must
  // still time out, while a feed that grows only on scroll must settle.
  let hidden = PageLoader(dataStore: dataStore, timing: LoaderTiming(settleLimit: .seconds(9)))
  let top = scrollPolicy(.stayAtTop, .init(watch: "main"))
  guard NSApp.isHidden else { throw NSError(domain: "Stay at top started while visible", code: 1) }
  let initial = await hidden.load(route("/scroll-feed"), policy: top)
  guard case .loaded(let feed) = initial, feed.quality == .complete, feed.textLines == ["Initial row"]
  else { throw NSError(domain: "Hidden Stay at top feed: \(initial)", code: 1) }
  let changing = await hidden.load(route("/ticker"), policy: scrollPolicy(.stayAtTop, .init()))
  guard case .loaded(let ticker) = changing, ticker.quality == .incomplete,
    ticker.incompleteReason == "page did not settle", NSApp.isHidden, !NSApp.isActive
  else { throw NSError(domain: "Hidden Stay at top ticker: \(changing), hidden=\(NSApp.isHidden), active=\(NSApp.isActive)", code: 1) }
  print("Background Stay at top passed: initial feed row captured, changing page rejected")
}

@MainActor func run() async throws {
  umask(0o077)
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
  if CommandLine.arguments.dropFirst().first == "video" {
    try await videoOnlyLinkWhileMinimized(url, server)
    return try await checkBackground(url, .nonPersistent(), links: true)
  }
  if CommandLine.arguments.dropFirst().first == "covered" { return try await coveredCapture(url) }
  if CommandLine.arguments.dropFirst().first == "regions" { return try await regionDone(server, port: port) }
  if CommandLine.arguments.dropFirst().first == "links" {
    try await linkCaptureChecks(url)
    return try await linkPickerChecks(url("/plain-feed"))
  }
  if let argument = CommandLine.arguments.dropFirst().first, let checks = Int(argument), [1, 4].contains(checks) {
    return try await benchmark(url("/near-limit"), checks: checks)
  }
  let timing = LoaderTiming(
    navigationTimeout: .seconds(3), tick: .milliseconds(100), stableTicks: 2,
    settleLimit: .seconds(3))
  let dataStore = WKWebsiteDataStore.nonPersistent()
  let loader = PageLoader(dataStore: dataStore, timing: timing)
  try await scrollingChecks(url, dataStore)
  for mode in Scrolling.allCases { try await checkVisibility(url("/framed"), dataStore, timing, mode) }
  try await coveredCapture(url)
  try await slotAndAvailability(url, dataStore)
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
  guard case .loaded(let denied) = await failedExtraction.load(url("/auth-denied")),
        denied.status == 401, denied.quality == .statusOnly, denied.auth.form == nil
  else { throw NSError(domain: "unauthorized extraction", code: 1) }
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
    let outcome = await readiness.load(url(route))
    guard case .loaded(let result) = outcome,
      result.quality == .incomplete, result.incompleteReason == reason
    else {
      let detail: String
      if case .loaded(let capture) = outcome {
        detail = "\(capture.quality) · \(capture.incompleteReason ?? "no reason") · \(capture.textLines.first?.prefix(40) ?? "")"
      } else { detail = "\(outcome)" }
      throw NSError(domain: "incomplete capture \(route), expected \(reason), got \(detail)", code: 1)
    }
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
        PageLoader.evaluateScript(view, mutation + script, callback)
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
  PageLoader.evaluateScript(finalView, finalScript, finalCallback)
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
  guard case .loaded(let deniedPartial) = await refusedDeadline.load(url("/auth-denied")),
        deniedPartial.quality == .incomplete, deniedPartial.auth.form == nil
  else { throw NSError(domain: "unsettled unauthorized", code: 1) }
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
  for mode in Scrolling.allCases {
    for duringPoll in [true, false] {
      var held: (@MainActor @Sendable (Any?, Error?) -> Void)?
      let cancellable = PageLoader(dataStore: dataStore, timing: timing,
        evaluate: { view, script, callback in
          if duringPoll != extraction(script) { held = callback }
          else { PageLoader.evaluateScript(view, script, callback) }
        })
      let rules = mode == .selectedRegion ? RegionRules(watch: "body") : .init()
      let task = Task { await cancellable.load(url("/final"), policy: scrollPolicy(mode, rules)) }
      let start = clock.now
      while held == nil && clock.now - start < .seconds(3) { try await Task.sleep(for: .milliseconds(20)) }
      task.cancel()
      let result = await task.value
      guard let held, case .failed(.timeout) = result else {
        throw NSError(domain: "cancel script \(mode) poll=\(duringPoll) held=\(held != nil): \(result)", code: 1)
      }
      held(nil, nil)
    }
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
    let result = await task.value
    guard case .loaded(let capture) = result, let token = capture.textLines.first
    else { throw NSError(domain: "paired load: \(result)", code: 1) }
    tokens.insert(token)
  }
  guard tokens.count == 2 else { throw NSError(domain: "paired loads shared a response", code: 1) }
  // Opening and closing a key window affects AppKit activation and WebKit timer throttling.
  // Exercise it after the capture-window-only timing cases.
  try await checkBackground(url, dataStore)
  try await videoOnlyLinkWhileMinimized(url, server)
  try await checkBackground(url, dataStore, links: true)
  try await regionDone(server, port: port)
  try await linkCaptureChecks(url)
  try await linkPickerChecks(url("/plain-feed"))
  try await reverseScrolling(url("/scroll-feed"), finite: false)
  try await reverseScrolling(url("/scroll-finite"), finite: true)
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
