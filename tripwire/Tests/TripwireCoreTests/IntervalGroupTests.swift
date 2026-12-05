import Foundation
import Testing
@testable import TripwireCore
import TripwireTestSupport

@Test func checksShareIntervalBoundaryInsteadOfDrifting() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    let first = try store.addPage(name: "First", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let second = try store.addPage(name: "Second", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let decision = CheckDecision(outcome: .unchanged(rebaseline: nil), observedLandingKey: nil, newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false)
    _ = try store.apply(decision, to: first.id, expectedRevision: 0, at: now)
    _ = try store.apply(decision, to: second.id, expectedRevision: 0, at: now.addingTimeInterval(10))
    #expect(try store.page(first.id)?.nextCheckAt == now.addingTimeInterval(3600))
    #expect(try store.page(second.id)?.nextCheckAt == now.addingTimeInterval(3600))
  }
}

@Test func intervalGroupsAndConfirmationUseStrictBoundaries() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let t = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    func add(_ name: String, _ interval: Int?) throws -> PageRecord {
      try store.addPage(name: name, url: url, mode: .any, phrase: nil, intervalSeconds: interval, at: t)
    }
    let a = try add("A", nil), b = try add("B", 3600), c = try add("C", 120)
    let unchanged = CheckDecision(outcome: .unchanged(rebaseline: nil), observedLandingKey: "synthetic", newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false)
    let pending = CheckDecision(outcome: .pending, observedLandingKey: "synthetic", newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false)
    _ = try store.apply(unchanged, to: a.id, expectedRevision: 0, at: t)
    _ = try store.apply(pending, to: b.id, expectedRevision: 0, at: t.addingTimeInterval(10))
    _ = try store.apply(unchanged, to: c.id, expectedRevision: 0, at: t.addingTimeInterval(20))
    _ = try store.apply(unchanged, to: b.id, expectedRevision: 0, at: t.addingTimeInterval(60))
    #expect(try store.page(b.id)?.nextCheckAt == t.addingTimeInterval(3600))
    #expect(try store.page(c.id)?.nextCheckAt == t.addingTimeInterval(140))
    _ = try store.apply(unchanged, to: a.id, expectedRevision: 0, at: t.addingTimeInterval(3600))
    #expect(try store.page(a.id)?.nextCheckAt == t.addingTimeInterval(7200))
    _ = try store.apply(unchanged, to: b.id, expectedRevision: 0, at: t.addingTimeInterval(10801))
    #expect(try store.page(b.id)?.nextCheckAt == t.addingTimeInterval(14400))
    try store.transaction { () throws -> Void in
      #expect(try store.nextBoundary(intervalSeconds: 3600, after: t.addingTimeInterval(-1)) == t)
      #expect(throws: (any Error).self) { try store.nextBoundary(intervalSeconds: 0, after: t) }
    }
  }
}

@Test func dueOrderUsesPositionAndDefersAlreadyCheckedPages() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let t = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    func add(_ name: String, _ due: Double, _ interval: Int?) throws -> PageRecord {
      try store.addPage(name: name, url: url, mode: .any, phrase: nil, intervalSeconds: interval, at: t.addingTimeInterval(due))
    }
    let a = try add("A", -10, 120), b = try add("B", -20, nil), c = try add("C", -30, nil)
    let paused = try add("Paused", -40, nil)
    try store.setPaused(true, pageID: paused.id, at: t)
    try store.run("UPDATE pages SET next_check_at=? WHERE id=?", [.date(t.addingTimeInterval(-40)), .int(paused.id)])
    #expect(try store.dueOrder(at: t) == [a.id, b.id, c.id])
    try store.run("UPDATE pages SET last_check_at=?,pending_since=?,pending_location_key='synthetic' WHERE id=?", [.date(t.addingTimeInterval(-25)), .date(t.addingTimeInterval(-25)), .int(a.id)])
    #expect(try store.dueOrder(at: t) == [b.id, c.id, a.id])
    #expect(try store.dueOrder(at: t, excluding: [c.id]) == [a.id, b.id])
    #expect(try store.nextCheckDate(excluding: [a.id, b.id, c.id]) == nil)
  }
}

@Test func intervalChangesPreservePausedPendingAndDuePages() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let t = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    func add(_ name: String) throws -> PageRecord { try store.addPage(name: name, url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: t) }
    let normal = try add("Normal"), paused = try add("Paused"), pending = try add("Pending"), due = try add("Due")
    let unchanged = CheckDecision(outcome: .unchanged(rebaseline: nil), observedLandingKey: "synthetic", newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false)
    let pendingDecision = CheckDecision(outcome: .pending, observedLandingKey: "synthetic", newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false)
    _ = try store.apply(unchanged, to: normal.id, expectedRevision: 0, at: t)
    _ = try store.apply(pendingDecision, to: pending.id, expectedRevision: 0, at: t)
    try store.setPaused(true, pageID: paused.id, at: t)
    try store.setDefaultInterval(120, at: t.addingTimeInterval(10))
    #expect(try store.page(normal.id)?.nextCheckAt == t.addingTimeInterval(130))
    #expect(try store.page(paused.id)?.nextCheckAt == nil)
    #expect(try store.page(pending.id)?.nextCheckAt == t.addingTimeInterval(60))
    #expect(try store.page(due.id)?.nextCheckAt == t)
  }
}

@Test func staggeredPagesConvergeAndNextRoundFollowsSidebar() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let t = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    let a = try store.addPage(name: "A", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: t)
    let b = try store.addPage(name: "B", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: t.addingTimeInterval(2))
    let c = try store.addPage(name: "C", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: t.addingTimeInterval(4))
    let unchanged = CheckDecision(outcome: .unchanged(rebaseline: nil), observedLandingKey: nil, newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false)
    for (page, offset) in [(a, 4.0), (b, 5.0), (c, 6.0)] {
      _ = try store.apply(unchanged, to: page.id, expectedRevision: 0, at: t.addingTimeInterval(offset))
      #expect(try store.page(page.id)?.nextCheckAt == t.addingTimeInterval(3604))
    }
    let boundary = t.addingTimeInterval(3604)
    #expect(try store.dueOrder(at: boundary) == [a.id, b.id, c.id])
    _ = try store.apply(unchanged, to: a.id, expectedRevision: 0, at: boundary.addingTimeInterval(3599))
    _ = try store.apply(unchanged, to: b.id, expectedRevision: 0, at: boundary.addingTimeInterval(3600))
    #expect(try store.page(a.id)?.nextCheckAt == boundary.addingTimeInterval(3600))
    #expect(try store.page(b.id)?.nextCheckAt == boundary.addingTimeInterval(7200))
  }
}

@Test func futureLookupSkipsDuePages() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    _ = try store.addPage(name: "Due", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let future = try store.addPage(name: "Future", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now.addingTimeInterval(10))
    #expect(try store.nextFuturePageID(at: now) == future.id)
    #expect(try store.nextFuturePageID(at: now, excluding: [future.id]) == nil)
  }
}
