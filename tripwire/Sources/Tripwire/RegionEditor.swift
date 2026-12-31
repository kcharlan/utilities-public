import AppKit
import SwiftUI
import TripwireCore
import WebKit

struct RegionSelection {
  struct Hit: Decodable {
    let id, parent: Int
    let entry: RegionRules.Entry?
  }
  var rules: RegionRules
  var handles: [Int]
  var stacks: [[Int]]
  var provisional: Hit?
  var ignoring = false
  var focus = -1
  var deletion = false
  var empty: Bool { rules.empty && provisional == nil }
  var canFinish: Bool { provisional == nil && (deletion || !rules.empty) }
  var labels: [String] {
    func label(_ row: RegionRules.Entry) -> String {
      (row.frames + [row.selector ?? "Frame body"]).joined(separator: " → ")
    }
    var names = rules.watches.map { "✓ Watch " + label($0) } + rules.exclusions.map { "− Ignore " + label($0) }
    if provisional != nil { names.append("⚠ No safe selector") }
    return names
  }
  init(_ rules: RegionRules) {
    self.rules = rules
    let n = rules.watches.count + rules.exclusions.count
    handles = Array(repeating: 0, count: n)
    stacks = Array(repeating: [], count: n)
  }
  mutating func forgetDocument() {
    let intent = deletion
    self = Self(rules)
    deletion = intent
  }
  mutating func remove() {
    guard labels.indices.contains(focus) else { return }
    if focus == handles.count { provisional = nil }
    else {
      if focus < rules.watches.count { rules.watches.remove(at: focus) }
      else { rules.exclusions.remove(at: focus - rules.watches.count) }
      handles.remove(at: focus)
      stacks.remove(at: focus)
    }
    focus = -1
    deletion = empty
  }
  mutating func add(_ hit: Hit, ignore: Bool) {
    deletion = false
    ignoring = ignore
    guard let entry = hit.entry else { provisional = hit; focus = handles.count; return }
    provisional = nil
    focus = ignore ? handles.count : rules.watches.count
    handles.insert(hit.id, at: focus)
    stacks.insert([], at: focus)
    if ignore { rules.exclusions.append(entry) } else { rules.watches.append(entry) }
  }
  mutating func replace(_ hit: Hit, expand: Bool) throws {
    guard let entry = hit.entry else {
      throw RegionValidationError.invalid("No safe selector for that element. Reselect or use Advanced.")
    }
    if focus == handles.count { add(hit, ignore: ignoring); return }
    if focus < rules.watches.count { rules.watches[focus] = entry }
    else { rules.exclusions[focus - rules.watches.count] = entry }
    if expand { stacks[focus].append(handles[focus]) }
    else { stacks[focus].removeLast() }
    handles[focus] = hit.id
  }
}

@MainActor @Observable final class RegionEditor {
  enum Mode { case navigate, watch, ignore, link }
  var pickingLinks: Bool { request.draft.mode == .newLinks }
  var links = LinkSelection()
  var linkHistory = [LinkSelection]()
  var linkPreview = LinkPreview()
  private var rejectedLink: Int?
  private var linkSession = UUID()
  struct LinkReview {
    let preview: Capture
    let inputs: RegionProof.ReviewedLinks
    let access: RegionProof.Access?
    let warning: Bool
    var previewOnly: [String] { Set(inputs.preview).subtracting(inputs.production).sorted() }
    var productionOnly: [String] { Set(inputs.production).subtracting(inputs.preview).sorted() }
  }
  private(set) var linkReview: LinkReview?
  var reviewedDifferences = false
  var canVerify: Bool {
    pickingLinks && mode == .link && !locked && !selecting && ready && request.active &&
      links.rule != nil && links.rule == linkPreview.rule && !links.examples.isEmpty &&
      !linkPreview.matches.isEmpty && rejectedLink == nil
  }
  weak var browser: BrowserWindowController?
  let request: RegionRequest
  let overlay = RegionOverlay()
  let loader: PageLoader
  var store: Store?
  var runner: CheckRunner?
  var exclusiveGeneration: () -> Int? = { nil }
  var mode = Mode.navigate {
    didSet {
      overlay.pointer = nil
      overlay.hover = nil
      if pickingLinks && mode == .navigate { overlay.clear() }
      if mode != .navigate { browser?.window.makeFirstResponder(overlay) }
      selecting = false
      sequence += 1
    }
  }
  var state: RegionSelection
  var history = [RegionSelection]()
  var locked = false
  var ready = false
  var status = 0
  var message = "Navigate to the content, then choose Watch or Ignore. Option-click to ignore a frame itself."
  var canExpand = false
  var canContract = false
  var operation: Task<Void, Never>?
  private var ticker: Task<Void, Never>?
  private var sequence = 0
  private var document = 0
  private var recordedGeneration: Int?
  private(set) var selecting = false
  var canFinish: Bool {
    guard request.active, !selecting else { return false }
    if !pickingLinks { return !locked && state.canFinish }
    guard let linkReview, locked, recordedGeneration == exclusiveGeneration() else { return false }
    return reviewedDifferences || linkReview.inputs.preview == linkReview.inputs.production
  }
  var optionDown: () -> Bool = { NSEvent.modifierFlags.contains(.option) }
  private var targetingFrame: Bool { mode == .ignore && optionDown() }

  init(request: RegionRequest, loader: PageLoader) {
    self.request = request
    self.loader = loader
    state = RegionSelection(request.draft.mode == .newLinks ? .init() : request.draft.regions)
    links.rule = request.savedLinkRule
    overlay.editor = self
  }
  func install(_ browser: BrowserWindowController, stack: NSStackView) {
    self.browser = browser
    let bar = NSHostingView(rootView: RegionToolbar(editor: self))
    bar.sizingOptions = [.intrinsicContentSize]
    stack.insertArrangedSubview(bar, at: 1)
    let web = browser.webView
    overlay.browser = web
    stack.addSubview(overlay, positioned: .above, relativeTo: web)
    overlay.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([bar.widthAnchor.constraint(equalTo: web.widthAnchor),
      overlay.topAnchor.constraint(equalTo: web.topAnchor), overlay.bottomAnchor.constraint(equalTo: web.bottomAnchor),
      overlay.leadingAnchor.constraint(equalTo: web.leadingAnchor), overlay.trailingAnchor.constraint(equalTo: web.trailingAnchor)])
    request.close = { [weak browser] in browser?.window.close() }
    ticker = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(150))
        guard let self, request.active else { break }
        if locked && recordedGeneration != exclusiveGeneration() { interrupt("Browser session changed. Retry verification.") }
        if ready && !locked && !selecting { await refresh() }
      }
    }
  }
  func retry() {
    guard let browser, !locked else { return }
    navigated()
    browser.webView.stopLoading()
    operation = Task { [weak self] in
      let visible = await PageLoader.waitForVisibility(browser.webView, until: .now + LoaderTiming().navigationTimeout)
      guard let self, request.active, !Task.isCancelled else { return }
      guard visible else { message = "Window hidden. Bring it forward and choose Retry."; return }
      browser.webView.load(URLRequest(url: browser.page.url, cachePolicy: .reloadIgnoringLocalCacheData))
    }
  }
  func navigated() {
    document += 1
    mode = .navigate
    ready = false
    status = 0
    history.removeAll()
    resetLinks()
    state.forgetDocument()
    overlay.clear()
    interrupt("Loading…")
  }
  func loaded() {
    ready = true
    if pickingLinks { message = LinkPreview.prompt; return }
    message = "Choose Watch or Ignore. Option-click to ignore a frame itself."
  }
  func screenUnavailable() {
    guard locked, linkReview == nil else { return }
    interrupt("Screen turned off or locked. Verify again.")
  }
  func interrupt(_ reason: String) {
    linkReview = nil
    reviewedDifferences = false
    sequence += 1
    operation?.cancel()
    operation = nil
    locked = false
    selecting = false
    canExpand = false
    canContract = false
    message = reason
  }
  func stop() {
    ticker?.cancel()
    resetLinks()
    interrupt("")
    overlay.removeFromSuperview()
    browser?.webView.stopLoading()
    request.finish()
  }
  func cancel() { request.cancel() }

  @MainActor private final class ResultBox {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
  }

  func evaluate(_ script: String) async throws -> [String: Any] {
    guard let web = browser?.webView, ready, request.active else { throw CancellationError() }
    let token = document
    let box: ResultBox = try await withCheckedThrowingContinuation { continuation in
      PageLoader.evaluateScript(web, script) { object, error in
        if let result = object as? [String: Any] { continuation.resume(returning: ResultBox(result)) }
        else { continuation.resume(throwing: error ?? RegionValidationError.invalid("Could not read page.")) }
      }
    }
    let value = box.value
    try Task.checkCancellation()
    guard token == document, request.active else { throw CancellationError() }
    if value["obscured"] as? Bool == true { throw RegionValidationError.invalid("Document was hidden. Choose Retry.") }
    if let issue = value["regionError"] as? String { throw RegionValidationError.invalid(issue) }
    return value
  }

  private func inspect(_ state: RegionSelection, _ action: String) async throws -> [String: Any] {
    try await evaluate(state.rules.script("", live: true,
      beforeFiltering: RegionRules.picker + RegionRules.handles + action))
  }
  func refresh() async {
    if pickingLinks {
      guard mode == .link else { return }
      await inspectLinks(links, sequence, pick: nil, change: false)
      return
    }
    let number = sequence
    let point = overlay.pointer
    let frame = targetingFrame
    let hover = point.map { "rectangle(hit(\($0.x),\($0.y),\(frame)))" } ?? "[]"
    let i = state.focus
    let focused = state.handles.indices.contains(i) ? state.handles[i] : state.provisional?.id ?? 0
    let child = state.stacks.indices.contains(i) ? state.stacks[i].last ?? 0 : 0
    do {
      let data = try await inspect(state, """
        const focused=\(focused), i=\(i);
        let expand=false, contract=false;
        if (focused && i>=0 && (handles[i]===focused || i===handles.length)) {
          const e=node(focused);
          expand=!!e.parentElement;
          contract=\(child)>0 && node(\(child)).parentElement===e;
        }
        return {hidden:window.__tripwireWasHidden===true,watched:watchNodes.map(n=>rectangle(n.root)),ignored:[...excluded].map(rectangle),
          hover:\(hover), expand, contract, handles};
        """)
      guard number == sequence else { return }
      if data["hidden"] as? Bool == true && browser?.window.isVisible == true {
        message = "Document was hidden. Choose Retry before verification."
      }
      canExpand = data["expand"] as? Bool == true
      canContract = data["contract"] as? Bool == true
      overlay.watched = (data["watched"] as? [[Double]] ?? []).map { overlay.rect($0) ?? .zero }
      overlay.ignored = (data["ignored"] as? [[Double]] ?? []).compactMap(overlay.rect)
      overlay.hover = point == overlay.pointer && frame == targetingFrame ? overlay.rect(data["hover"] as? [Double] ?? []) : nil
      overlay.needsDisplay = true
      if let handles = data["handles"] as? [Int], handles != state.handles {
        let entries = state.rules.watches + state.rules.exclusions
        for j in handles.indices where state.handles[j] == 0 && entries[j].signatures != nil && handles[j] != 0 {
          state.handles[j] = handles[j]
        }
        for j in handles.indices where state.handles[j] != 0 && handles[j] != state.handles[j] {
          message = "A selected element was replaced. Remove and reselect it or use Advanced."
        }
      }
    } catch {
      guard number == sequence, !(error is CancellationError) else { return }
      canExpand = false
      canContract = false
      overlay.clear()
      message = error.localizedDescription
    }
  }
  func focus(_ i: Int) {
    guard !locked else { return }
    sequence += 1
    selecting = false
    state.focus = i
    canExpand = false
    canContract = false
  }
  private func apply(_ next: RegionSelection) {
    history.append(state)
    state = next
    focus(next.focus)
    message = next.deletion ? RegionRules.deletion : next.provisional != nil ?
      "No safe selector. Expand to an immediate parent or remove this hit." : next.rules.summary
  }
  func undo() {
    if pickingLinks {
      guard !locked, !selecting, let prior = linkHistory.popLast() else { return }
      updateLinks(prior, remember: false)
      return
    }
    guard !locked, let prior = history.popLast() else { return }
    state = prior
    focus(prior.focus)
    message = prior.deletion ? RegionRules.deletion : prior.rules.summary
  }
  func clear() {
    var next = RegionSelection(.init(scope: .selectedRegions))
    next.deletion = true
    apply(next)
  }
  func remove() { var next = state; next.remove(); apply(next) }

  func pick(_ p: CGPoint, parentFrame: Bool) {
    guard mode != .navigate, !locked, ready, state.provisional == nil else { return }
    if pickingLinks {
      guard mode == .link else { return }
      pickLink("{anchor:anchorAt(\(p.x),\(p.y))}")
      return
    }
    select("hit(\(p.x),\(p.y),\(parentFrame && mode == .ignore))", expand: nil)
  }
  func refine(expand: Bool) {
    guard !locked, expand ? canExpand : canContract else { return }
    let i = state.focus
    let id = i == state.handles.count ? state.provisional!.id : state.handles[i]
    let child = expand ? 0 : state.stacks[i].last!
    select("""
      (() => {
        const original=node(\(id));
        if (\(i)<handles.length && handles[\(i)]!==\(id)) throw Error('Reselect the original element.');
        if (\(expand)) return original.parentElement;
        if (node(\(child)).parentElement!==original) throw Error('The child moved. Reselect.');
        return node(\(child));
      })()
      """, expand: expand)
  }
  private func select(_ expression: String, expand: Bool?) {
    sequence += 1
    let number = sequence
    selecting = true
    canExpand = false
    canContract = false
    operation?.cancel()
    operation = Task {
      defer { if number == sequence { selecting = false } }
      do {
        let result = try await inspect(state, RegionRules.generator + "return generate(\(expression));")
        guard sequence == number else { return }
        let hit = try JSONDecoder().decode(RegionSelection.Hit.self, from: JSONSerialization.data(withJSONObject: result))
        var next = state
        if let expand { try next.replace(hit, expand: expand) }
        else { next.add(hit, ignore: mode == .ignore) }
        if hit.entry != nil {
          let test = try await inspect(next, "return {handles};")
          guard let ids = test["handles"] as? [Int], ids.indices.contains(next.focus), ids[next.focus] == hit.id,
            zip(next.handles, ids).allSatisfy({ $0 == 0 || $0 == $1 }) else {
            throw RegionValidationError.invalid("The element moved. Try again.")
          }
        }
        guard sequence == number else { return }
        selecting = false
        apply(next)
      } catch {
        if number == sequence { message = error.localizedDescription }
      }
    }
  }
}

extension RegionEditor {
  private func resetLinks() {
    linkSession = UUID()
    links = LinkSelection(rule: request.savedLinkRule)
    linkHistory.removeAll()
    linkPreview = .init()
    rejectedLink = nil
  }

  func startLinksOver() {
    guard pickingLinks, !locked else { return }
    interrupt(LinkPreview.prompt)
    resetLinks()
    links = .init()
    overlay.clear()
    mode = .link
  }

  func chooseLink(_ candidate: LinkPreview.Candidate) {
    guard candidate.session == linkSession.uuidString, linkPreview.candidates.contains(candidate) else { return }
    let key = String(decoding: try! JSONEncoder().encode(candidate.key), as: UTF8.self)
    pickLink("{anchor:node(\(candidate.id)),key:\(key)}")
  }

  func chooseCurrentMatch(_ key: String) {
    guard links.rule != nil, links.rule == request.savedLinkRule, linkPreview.matches.contains(key),
      let item = linkPreview.primary.first(where: { $0.key == key }) else { return }
    updateLinks(.init(rule: links.rule, examples: [item]))
  }

  private func pickLink(_ expression: String) {
    guard mode == .link, !selecting, !locked, ready, request.active else { return }
    var next = links
    if next.examples.count >= 2 { next = .init() }
    next.rule = nil
    updateLinks(next, pick: expression)
  }

  func ignoreLinkQueries(_ reviewed: LinkPreview) {
    guard mode == .link, reviewed.queryKeys.count >= 2, reviewed.queryRule != nil,
      reviewed.examples == links.examples, reviewed.candidates.first?.session == linkSession.uuidString else { return }
    updateLinks(links, reviewed: reviewed)
  }

  private func updateLinks(_ next: LinkSelection, pick: String? = nil, remember: Bool = true,
                           reviewed: LinkPreview? = nil) {
    guard !locked, !selecting, ready, request.active else { return }
    sequence += 1
    let number = sequence
    selecting = true
    operation?.cancel()
    rejectedLink = nil
    operation = Task {
      defer { if number == sequence { selecting = false } }
      await inspectLinks(next, number, pick: pick, change: true, remember: remember, reviewed: reviewed)
    }
  }

  private func inspectLinks(_ next: LinkSelection, _ number: Int, pick: String?, change: Bool,
                            remember: Bool = true, reviewed: LinkPreview? = nil) async {
    let hover = overlay.pointer.map { "anchorAt(\($0.x),\($0.y))" } ?? "null"
    do {
      let input = String(decoding: try JSONEncoder().encode(next), as: UTF8.self)
      let action = RegionRules.generator + LinkRule.matcher + RegionRules.linkPicker + """
        if (window.__tripwireWasHidden!==false || document.visibilityState!=='visible') return {obscured:true};
        const result=inspectLinks(\(input),\(pick ?? "null"),\(hover),'\(linkSession.uuidString)');
        if (\(reviewed != nil) && result.queryRule) {
          // Read both views in one turn so a page change cannot intervene.
          const accepted={examples:result.examples,rule:result.queryRule};
          result.accepted=inspectLinks(accepted,null,\(hover),'\(linkSession.uuidString)');
        }
        if (\(rejectedLink ?? 0)) result.watched=[rectangle(node(\(rejectedLink ?? 0)))];
        return result;
        """
      let data = try await inspect(state, action)
      guard sequence == number, request.active else { return }
      func decode(_ value: Any) throws -> LinkPreview {
        do { return try JSONDecoder().decode(LinkPreview.self, from: JSONSerialization.data(withJSONObject: value)) }
        catch DecodingError.dataCorrupted(let context) where context.codingPath.last?.stringValue == "rule"
            || context.codingPath.last?.stringValue == "queryRule" {
          throw RegionValidationError.invalid("Tripwire can’t open this destination exactly. Choose another link.")
        }
      }
      var answer = try decode(data)
      if let reviewed {
        guard answer.queryRule == reviewed.queryRule, answer.queryKeys == reviewed.queryKeys,
          answer.collisionKeys == reviewed.collisionKeys, let accepted = data["accepted"] else {
          linkPreview = answer
          overlay.clear()
          message = "The list changed. Review the destinations and duplicates again."
          return
        }
        answer = try decode(accepted)
      }
      if let rule = answer.rule, !answer.matches.allSatisfy(rule.matches) {
        throw RegionValidationError.invalid("Unsupported destination. Choose another example.")
      }
      if change {
        if let id = answer.rejected { rejectedLink = id }
        else {
          // A replacement between hit testing and the native callback must not
          // silently bind the pick to a new row at the same screen position.
          if pick != nil {
            let ids = answer.examples.map(\.id)
            let check = try await inspect(state, LinkRule.matcher + RegionRules.linkPicker + """
              return {keys:\(ids).map(id=>{
                const a=node(id);
                return selectableLink(a) ? linkDestination(a)?.key : null;
              })};
              """)
            guard sequence == number, request.active else { return }
            guard check["keys"] as? [String] == answer.examples.map(\.key) else {
              throw RegionValidationError.invalid("Example moved. Reselect it.")
            }
          }
          if remember { linkHistory.append(links) }
          links = .init(rule: answer.rule, examples: answer.examples)
        }
        message = answer.message
      }
      if answer != linkPreview { linkPreview = answer }
      overlay.watched = answer.watched.compactMap(overlay.rect)
      overlay.hover = overlay.rect(answer.hover)
      overlay.needsDisplay = true
    } catch {
      guard number == sequence, !(error is CancellationError) else { return }
      overlay.clear()
      linkPreview = .init()
      message = error.localizedDescription
    }
  }

  private func draft() throws -> PageRecord {
    var draft = request.draft
    if pickingLinks {
      draft.linkRule = links.rule
      return try draft.preview(at: Date())
    }
    draft.regions = state.rules.empty ? .init() : state.rules
    return try draft.preview(at: Date())
  }
  func preview() {
    guard let browser, !locked, !selecting else { return }
    if pickingLinks { return }
    operation?.cancel()
    operation = Task {
      do {
        let page = try draft()
        let policy = CapturePolicy(options: page.options, phrase: page.phrase)
        let value = try await evaluate(page.options.effectiveRegions.script(BrowserWindowController.previewAction,
          search: policy.needsSearch, live: true, beforeFiltering: BrowserWindowController.previewGeometry))
        guard let capture = PageLoad.decode(value, status: status, policy: policy) else {
          throw RegionValidationError.invalid("Unreadable page or capture too large.")
        }
        await browser.showPreview(capture, policy, value)
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
  }

  private func interactiveLinks(_ policy: CapturePolicy) async throws -> Capture {
    let examples = String(decoding: try JSONEncoder().encode(links.examples), as: UTF8.self)
    let script = policy.linkScript(validate: RegionRules.picker + """
      for (const pick of \(examples)) {
        const anchor = node(pick.id);
        if (!entries.some(e => e.a === anchor && e.d?.key === pick.key &&
            linkRole(e.row,anchor,rule.rows) === rule.role && !linkReason(rule,e.d)))
          throw Error('Example changed. Reselect it.');
      }
      """)
    let value = try await evaluate(script)
    guard PageLoader.canRender(browser?.webView),
      let capture = PageLoad.decode(value, status: status, policy: policy) else {
      throw RegionValidationError.invalid("Window hidden or capture exceeds 16 MiB. Choose Retry.")
    }
    return capture
  }

  func verifyLinks() {
    guard canVerify else { return }
    guard let generation = exclusiveGeneration(), let store, let runner else {
      message = "Close other Tripwire browsers and wait for sign-in operations to finish."
      return
    }
    recordedGeneration = generation
    reviewedDifferences = false
    sequence += 1
    locked = true
    message = "Checking the selection against two fresh loads…"
    operation = Task {
      do {
        let page = try draft()
        let policy = CapturePolicy(options: page.options)
        let saved = try request.original.flatMap { try store.page($0.id) }
        let access = RegionProof(owner: request.owner, generation: generation, draft: page, saved: saved, store: store).access
        let before = await runner.sample(page.url)
        try Task.checkCancellation()
        let preview = try await interactiveLinks(policy)
        guard preview.linkKeys == linkPreview.matches else {
          throw RegionValidationError.invalid("The preview changed. Review it and verify again.")
        }
        let pair = await runner.loadTwice(page.url, policy: policy)
        try Task.checkCancellation()
        guard case let .loaded(first) = pair.0, case let .loaded(second) = pair.1 else {
          throw RegionValidationError.invalid("Fresh load failed or was obscured. Choose Retry.")
        }
        let after = await runner.sample(page.url)
        try Task.checkCancellation()
        let lost = before.flatMap { a in after.map { b in access?.cookies?.isSubset(of: a.union(b)) == false } } ?? false
        let examples = Set(links.examples.map(\.key))
        let possible = try page.validateRegions(preview, first, saved: saved, cookieLoss: lost, interactiveExamples: examples)
        let warning = try page.validateRegions(first, second, saved: saved, cookieLoss: lost)
        let inputs = RegionProof.ReviewedLinks(examples: examples, preview: preview.linkKeys ?? [],
          production: first.linkKeys ?? [])
        let review = LinkReview(preview: preview, inputs: inputs, access: access, warning: possible || warning)
        try await recheck(review, page: page, generation: generation, store: store)
        linkReview = review
        message = "Both fresh loads agree. Review the matches, then choose Done." +
          (review.warning ? " Possible sign-in required." : "")
      } catch { if !Task.isCancelled { interrupt(error.localizedDescription) } }
    }
  }

  private func recheck(_ review: LinkReview, page: PageRecord, generation: Int, store: Store) async throws {
    let current = try await interactiveLinks(CapturePolicy(options: page.options))
    let saved = try request.original.flatMap { try store.page($0.id) }
    guard exclusiveGeneration() == generation, request.active, current == review.preview,
      current.auth == review.preview.auth, review.access == RegionProof(owner: request.owner,
        generation: generation, draft: page, saved: saved, store: store).access else {
      throw RegionValidationError.invalid("Page or browser session changed. Verify again.")
    }
  }

  private func finishLinks() {
    guard let review = linkReview, let generation = recordedGeneration, let store else { return }
    linkReview = nil
    operation = Task {
      do {
        let page = try draft()
        try await recheck(review, page: page, generation: generation, store: store)
        let saved = try request.original.flatMap { try store.page($0.id) }
        let proof = RegionProof(owner: request.owner, generation: generation, draft: page, saved: saved,
          store: store, reviewed: review.inputs)
        request.finish(.init(rules: request.draft.regions, proof: proof,
          message: "Verified. Save to apply." + (review.warning ? " Possible sign-in required." : ""),
          linkRule: page.options.linkRule))
        browser?.window.close()
      } catch { if !Task.isCancelled { interrupt(error.localizedDescription) } }
    }
  }

  func done() {
    guard canFinish else { return }
    if pickingLinks { finishLinks(); return }
    if state.empty {
      request.finish(.init(rules: .init(), proof: nil, message: RegionRules.deletion))
      browser?.window.close()
      return
    }
    guard let generation = exclusiveGeneration() else {
      message = "Close other Tripwire browsers and wait for sign-in operations to finish."
      return
    }
    guard ready, let store, let runner, let browser else { message = "Wait for loading or choose Retry."; return }
    recordedGeneration = generation
    operation?.cancel()
    sequence += 1
    selecting = false
    locked = true
    browser.window.makeFirstResponder(overlay)
    message = "Verifying the selection against a fresh load…"
    operation = Task {
      do {
        let page = try draft()
        let policy = CapturePolicy(options: page.options, phrase: page.phrase)
        let saved = try request.original.flatMap { try store.page($0.id) }
        let proof = RegionProof(owner: request.owner, generation: generation, draft: page, saved: saved, store: store)
        let before = await runner.sample(page.url)
        try Task.checkCancellation()
        guard PageLoader.canRender(browser.webView) else {
          throw RegionValidationError.invalid("Window hidden. Choose Retry.")
        }
        let value = try await evaluate(state.rules.script("return {...capture(), evidence, handles};",
          search: policy.needsSearch, checking: true, live: true,
          beforeFiltering: RegionRules.picker + RegionRules.handles + RegionRules.evidence))
        guard let first = PageLoad.decode(value, status: status, policy: policy),
          let left = RegionEvidence.read(value), let handles = value["handles"] as? [Int],
          zip(state.handles, handles).allSatisfy({ $0 == 0 || $0 == $1 }) else {
          throw RegionValidationError.invalid("Unreadable or replaced element. Reselect it.")
        }
        let (result, evidence) = await loader.verify(page.url, policy: policy)
        try Task.checkCancellation()
        let after = await runner.sample(page.url)
        try Task.checkCancellation()
        guard case let .loaded(second) = result, let evidence else {
          if case let .loaded(capture) = result, let reason = capture.incompleteReason {
            throw RegionValidationError.invalid(reason)
          }
          throw RegionValidationError.invalid("Fresh load failed or was obscured. Choose Retry.")
        }
        let lost = before.flatMap { a in after.map { b in
          proof.access?.cookies?.isSubset(of: a.union(b)) == false
        }} ?? false
        let warning = try page.validateRegions(first, second, saved: saved, cookieLoss: lost)
        let inactive = try left.compare(evidence, rules: state.rules, saved: saved?.url == page.url ? saved?.options.regions : nil)
        let check = try await inspect(state, "return {handles,hidden:window.__tripwireWasHidden!==false,url:location.href};")
        guard check["hidden"] as? Bool == false, check["url"] as? String == first.finalURL,
          PageLoader.canRender(browser.webView), let finalHandles = check["handles"] as? [Int],
          zip(state.rules.watches + state.rules.exclusions, zip(handles, finalHandles)).allSatisfy({
            $0.signatures == nil || $1.0 == $1.1
          }) else {
          throw RegionValidationError.invalid("Page changed or was hidden. Choose Retry.")
        }
        let current = try request.original.flatMap { try store.page($0.id) }
        guard exclusiveGeneration() == generation, proof == RegionProof(owner: request.owner,
          generation: generation, draft: page, saved: current, store: store) else { throw RegionValidationError.stale }
        var note = "Verified. Save to apply."
        if warning { note += " Possible sign-in required." }
        if !inactive.isEmpty { note += " Inactive exclusions: " + inactive.map(String.init).joined(separator: ", ") }
        request.finish(.init(rules: state.rules, proof: proof, message: note))
        browser.window.close()
      } catch {
        if !Task.isCancelled { interrupt(error.localizedDescription) }
      }
    }
  }
}
