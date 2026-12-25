import Dispatch
import Foundation
import SQLite3
import Testing
import TripwireTestSupport

@testable import TripwireCore

@Test func completedLinkChecksAndScopeEditsInvalidateConcurrentPairs() throws {
  try withScratchDirectory { home in
    let database = TripwirePaths(home: home).database
    let store = try Store.open(database, mode: .readWrite)
    let other = try Store.open(database, mode: .readWriteExisting)
    let url = try #require(URL(string: "https://fixture.invalid/feed"))
    let now = Date()
    let page = try store.addPage(name: "Synthetic", url: url, mode: .newLinks, phrase: nil, intervalSeconds: nil,
      options: syntheticLinkOptions(), at: now)
    let sample = try syntheticLinkCapture([1], page.options)
    let check = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
      first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 2)
    let seeded = try #require(try other.apply(check, to: page.id, expectedRevision: page.revision, at: now))
    #expect(seeded.revision == page.revision + 1)
    #expect(try store.apply(check, to: page.id, expectedRevision: page.revision, at: now) == nil)
    try other.updatePage(pageID: page.id, name: page.name, url: url, mode: .any, phrase: nil, intervalSeconds: nil,
      options: .init(), original: seeded, confirmLinkReset: true, at: now)
    #expect(try store.apply(check, to: page.id, expectedRevision: seeded.revision, at: now) == nil)
    #expect(try store.page(page.id)?.linkInventory == nil)
    #expect(try store.seenLinks(pageID: page.id, among: syntheticLinks([1])).isEmpty)
  }
}

private final class ScheduleRace: @unchecked Sendable {
  let ready = DispatchSemaphore(value: 0)
  let go = DispatchSemaphore(value: 0)
  let update = DispatchSemaphore(value: 0)
  var error: (any Error)?
}
private enum ScheduleRaceError: Error, Equatable { case gateTimedOut, syntheticTransaction }

@Test func requestCheckRespectsConcurrentPauseAndConfirmation() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    let store = try Store.open(paths.database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    func runRace(pause: Bool, failTransaction: Bool = false) throws {
      let page = try store.addPage(
        name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
      let race = ScheduleRace()
      let worker = DispatchGroup()
      DispatchQueue.global().async(group: worker) {
        do {
          let requester = try Store.open(paths.database, mode: .readWrite)
          let context = Unmanaged.passUnretained(race).toOpaque()
          sqlite3_trace_v2(
            requester.db, UInt32(SQLITE_TRACE_STMT),
            { _, context, statement, _ in
              guard let context, let statement else { return 0 }
              let sql = sqlite3_sql(OpaquePointer(statement)).map { String(cString: $0) } ?? ""
              if sql.hasPrefix("UPDATE pages SET next_check_at") {
                Unmanaged<ScheduleRace>.fromOpaque(context).takeUnretainedValue().update.signal()
              }
              return 0
            }, context)
          race.ready.signal()
          guard race.go.wait(timeout: .now() + 10) == .success else {
            throw ScheduleRaceError.gateTimedOut
          }
          try requester.requestCheck(pageID: page.id, at: now)
        } catch {
          race.error = error
          race.ready.signal()
        }
      }
      // This defer runs after a failed transaction unwinds and releases its SQLite lock.
      defer {
        race.go.signal()
        worker.wait()
      }
      try #require(race.ready.wait(timeout: .now() + 5) == .success)
      try store.transaction {
        if failTransaction { throw ScheduleRaceError.syntheticTransaction }
        if pause {
          try store.setPaused(true, pageID: page.id, at: now)
        } else {
          try store.run(
            "UPDATE pages SET pending_since=?,pending_location_key=?,next_check_at=? WHERE id=?",
            [.date(now), .text("synthetic"), .date(now.addingTimeInterval(60)), .int(page.id)])
        }
        race.go.signal()
        try #require(race.update.wait(timeout: .now() + 5) == .success)
      }
      try #require(worker.wait(timeout: .now() + 10) == .success)
      if let error = race.error { throw error }
      let result = try #require(try store.page(page.id))
      if pause {
        #expect(result.paused && result.nextCheckAt == nil)
      } else {
        #expect(result.pendingSince == now && result.nextCheckAt == now.addingTimeInterval(60))
      }
    }
    for pause in [true, false] { try runRace(pause: pause) }
    #expect(throws: ScheduleRaceError.syntheticTransaction) {
      try runRace(pause: true, failTransaction: true)
    }
  }
}
