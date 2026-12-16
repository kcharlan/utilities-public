import Foundation
import Testing
@testable import Tripwire
@testable import TripwireCore

// Each token is one pair. A slash separates different loads, a dash means heading alone.
// Lowercase symbols are images. "seen" acts on the previous card.
private struct Scenario: Sendable, CustomStringConvertible {
  let description: String
  let visits: [String]
  var mode: WatchMode = .any
  var expected: [String]?
  var outside = false
  var configured = false
  init(_ name: String, _ script: String, _ cards: String? = nil, mode: WatchMode = .any) {
    description = name
    visits = script.split(separator: " ").map(String.init)
    expected = cards?.split(separator: " ").map(String.init)
    self.mode = mode
  }
  static let evidence = [
    Scenario("differentEvidence", "- A B B", "- - - B"),
    Scenario("rotatingReplacement", "X A B C", "- - - -"),
    Scenario("independentAddition", "- AX AY AY", "- - A AY"),
    Scenario("mixedReplacement", "XZ AB AC AD", "- - A:XZ A:XZ"),
    Scenario("mixedPermuted", "ZX BY YC DY", "- - Y:XZ Y:XZ"),
    Scenario("ambiguousDeletion", "X B C - -", "- - - - :X"),
    Scenario("ambiguousPermuted", "A Z Y - -", "- - - - :A"),
    Scenario("pureRemoval", "X - -", "- - :X"),
    Scenario("duplicateCount", "X XXX XX", "- - X"),
    Scenario("seenDuringReplacement", "- A A B seen B B", "- - A A - - B:A"),
    Scenario("falseReversion", "- A A - A", "- - A A A"),
    Scenario("trueReversion", "- A A - -", "- - A A -")
  ]
  static let paired = [
    Scenario("split", "- -/A A A"), Scenario("splitReverse", "- A/- A A"),
    Scenario("omission", "ab ab/a ab/a"), Scenario("omissionReverse", "ab a/ab a/ab"),
    Scenario("phrase", "- -/A -/A A A", "- - - - appeared", mode: .textAppears),
    Scenario("phraseReverse", "- A/- A/- A A", "- - - - appeared", mode: .textAppears),
    Scenario("phraseGone", "A A/- A/- - -", "- - - - disappeared", mode: .textDisappears),
    Scenario("phraseGoneReverse", "A -/A -/A - -", "- - - - disappeared", mode: .textDisappears),
    Scenario("splitRemoval", "A A/- - -"), Scenario("splitDuplicate", "A AA/A AA AA"),
    Scenario("failure", "- A ! A A"), Scenario("shell", "A ~ ~ A A"),
    Scenario("incompleteInventory", "ab a a ab ab", "- - - - -")
  ]
  static let noisy = [
    Scenario("slotSplit", "- -/a -/a"), Scenario("slotReverse", "- a/- a/-"),
    Scenario("slotRotating", "- a/b c/d e/f"), Scenario("slotVisits", "- a b c"),
    Scenario("slotStable", "- a a"), Scenario("slotReturns", "a - - a a"),
    Scenario("slotText", "- B B"), Scenario("slotTextImage", "- Bb Bb"),
    Scenario("slotLateImage", "g ag/b cg/d eg/f"),
    Scenario("slotPhrase", "- A A", mode: .textAppears),
    Scenario("timerSplit", "9 8/7 6/5 4/3"), Scenario("timerVisits", "9 8 7 6"),
    Scenario("timerStable", "9 8 8 7 7"), Scenario("timerAndQuantity", "9 8/7 6/5 4/3")
  ].flatMap { original in
    var edited = original
    edited.outside = true
    return [original, edited]
  }
  static let configuredCases = (paired + noisy).filter {
    $0.description == "shell" || $0.description.hasPrefix("slot")
  }.map { original in
    var scenario = original
    scenario.configured = true
    return scenario
  }
}

// Keep independent SQLite setups from queuing at once on the app's main actor.
@MainActor @Test(.serialized, arguments: Scenario.evidence + Scenario.paired + Scenario.noisy + Scenario.configuredCases)
private func accuracyScript(_ scenario: Scenario) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-accuracy-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let origin = Date(timeIntervalSince1970: 1000)
  var time = origin
  let url = try #require(URL(string: "https://example.invalid"))
  let exclude = scenario.configured && scenario.description.hasPrefix("slot")
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: scenario.configured && !exclude ? "Intro" : nil,
    regions: RegionRules(exclude: exclude ? [".slot"] : [])))
  var page = try store.addPage(name: "Synthetic", url: url, mode: scenario.mode,
    phrase: scenario.mode == .any ? nil : "A", intervalSeconds: nil, options: options, at: time)
  let loader = ScriptedLoader([])
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = CheckEffectsGroup()
  let recorder = Effects()
  effects.add(recorder)
  let notifications = NotificationEffects(store: store, notifier: notifier)
  effects.add(notifications)
  var badge: String?
  let model = try PagesModel(store: store, kick: {}, setBadge: { badge = $0 })
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { Issue.record("\($0)") })
  var cards: [String] = []
  var episodes: [String] = []
  for (index, visit) in scenario.visits.enumerated() {
    let previous = service.requests.count
    if visit == "seen" {
      let card = try #require(page.openChange)
      try store.markSeen(pageID: page.id, changeID: card.id, revision: card.revision, at: time)
      notifications.changed(before: page, after: try store.page(page.id))
      await notifier.drain()
    } else {
      time = try #require(page.nextCheckAt)
      let loads = visit.split(separator: "/")
      loader.results = [loads[0], loads.last!].map { symbols in
        if symbols == "!" { return .failed(.timeout) }
        var lines = ["Intro"]
        var images: [String] = []
        for symbol in symbols where symbol != "-" {
          // Mirror post-extraction inventories. Loopback tests exercise DOM filtering.
          if exclude && symbol != "g" { continue }
          if symbol == "~" { lines = [] }
          else if symbol.isLowercase { images.append("https://example.invalid/\(symbol)") }
          else if symbol.isNumber {
            let quantity = scenario.description == "timerAndQuantity" ? " Qty \(index > 0 && scenario.outside ? 1 : 2)" : ""
            lines.append("Time remaining: 00:00:0\(symbol)\(quantity)")
          }
          else { lines.append(String(symbol)) }
        }
        if scenario.outside && scenario.description != "timerAndQuantity" && index > 0 { lines.append(scenario.mode == .any ? "Stock" : "A") }
        return .loaded(.make(status: 200, finalURL: url.absoluteString,
          documents: [lines.joined(separator: "\n")], rawImages: images,
          policy: .init(options: page.options, phrase: page.phrase),
          reason: scenario.description == "incompleteInventory" && symbols == "a" ? "image did not load" : nil))
      }
      try #require(await runner.check(page))
      await notifier.drain()
    }
    page = try #require(try store.page(page.id))
    try model.reload()
    #expect(badge == (page.openChange == nil ? nil : "1"))
    #expect(service.delivered.count == (page.openChange == nil ? 0 : 1))
    if let card = page.openChange, card.episode != episodes.last { episodes.append(card.episode) }
    let d = page.openChange?.difference
    let plus = (d?.addedLines.sorted().joined() ?? "") + (d?.addedImages.compactMap(\.last).map(String.init).joined() ?? "")
    let minus = (d?.removedLines.sorted().joined() ?? "") + (d?.removedImages.compactMap(\.last).map(String.init).joined() ?? "")
    let card = d == nil ? "-" : (d?.phrase?.rawValue ?? plus + (minus.isEmpty ? "" : ":" + minus))
    cards.append(card)
    if scenario.description == "seenDuringReplacement" && visit == "seen" {
      #expect(page.baseline?.textLines == ["Intro", "A"])
    }
    if ProcessInfo.processInfo.environment["TRIPWIRE_MEASURE"] != nil {
      let result = visit == "seen" ? visit : String(describing: recorder.decisions.last!.outcome).prefix(while: { $0 != "(" }).description
      print("TRACE|\(scenario.configured ? "configured-" : "")\(scenario.description)\(scenario.outside ? "+edit" : "")|\(index)|\(Int(time.timeIntervalSince(origin)))|\(visit)|\(result)|\(card)|\(service.requests.count - previous)|\(page.openChange?.episode ?? "-")")
    }
  }
  if exclude || scenario.description.hasPrefix("timer") && scenario.description != "timerAndQuantity" {
    let edit = scenario.mode == .any ? "Stock" : "appeared"
    #expect(cards == cards.indices.map { scenario.outside && $0 >= 2 ? edit : "-" })
    #expect(service.requests.count == (scenario.outside ? 1 : 0))
  }
  if scenario.configured && !exclude {
    #expect(cards.allSatisfy { $0 == "-" })
    #expect(recorder.decisions.filter { if case .failed = $0.outcome { true } else { false } }.count == 2)
  }
  if scenario.description == "timerAndQuantity" {
    let changed = "Time remaining: 00:00:05 Qty 1:Time remaining: 00:00:09 Qty 2"
    #expect(cards == (scenario.outside ? ["-", "-", changed, changed] : ["-", "-", "-", "-"]))
    #expect(service.requests.count == (scenario.outside ? 1 : 0))
  }
  if let expected = scenario.expected {
    #expect(cards == expected)
    #expect(service.requests.compactMap { $0.content.userInfo["episode"] as? String } == episodes)
    #expect(episodes.count == expected.indices.filter {
      expected[$0] != "-" && ($0 == 0 || expected[$0] != expected[$0 - 1])
    }.count)
  }
}
