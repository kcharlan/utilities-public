import AppKit
import Foundation
import Testing
import TripwireCore

@testable import Tripwire

@MainActor private final class NoLoad: PageLoading {
  func load(_ url: URL) async -> LoadResult { .failed(.timeout) }
}
@MainActor @Test func delegateGateAndTermination() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-delegate-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  var quit = 0
  let make = {
    AppDelegate(
      paths: paths, makeLoader: { NoLoad() }, eventSources: [], beginActivity: { NSObject() },
      endActivity: { _ in }, quit: { quit += 1 },
      reportFailure: { _ in Issue.record("Unexpected failure") })
  }
  let first = make()
  let second = make()
  first.applicationDidFinishLaunching(Notification(name: .init("test")))
  #expect(FileManager.default.fileExists(atPath: paths.database.path))
  second.applicationDidFinishLaunching(Notification(name: .init("test")))
  #expect(quit == 1)
  first.applicationWillTerminate(Notification(name: .init("test")))
  let lease = try AppInstanceGate.acquire(at: paths.appLock)
  lease.release()
}

@MainActor @Test func gateRejectsUnsafeLockWithoutChangingIt() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-gate-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  try paths.prepareDirectory()
  FileManager.default.createFile(atPath: paths.appLock.path, contents: Data("synthetic".utf8))
  try FileManager.default.setAttributes(
    [.posixPermissions: 0o644], ofItemAtPath: paths.appLock.path)
  #expect(throws: (any Error).self) { try AppInstanceGate.acquire(at: paths.appLock) }
  let attributes = try FileManager.default.attributesOfItem(atPath: paths.appLock.path)
  #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o644)
  #expect(try Data(contentsOf: paths.appLock) == Data("synthetic".utf8))
}
