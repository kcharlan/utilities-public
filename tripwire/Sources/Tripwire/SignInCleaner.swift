import Foundation

@MainActor final class SignInCleaner {
  private let scheduler: CheckScheduler
  private let closeWindows: () -> Void
  private let clearData: () async throws -> Void
  private let requestChecks: () throws -> Void
  init(scheduler: CheckScheduler, closeWindows: @escaping () -> Void, clearData: @escaping () async throws -> Void, requestChecks: @escaping () throws -> Void) {
    self.scheduler = scheduler; self.closeWindows = closeWindows; self.clearData = clearData; self.requestChecks = requestChecks
  }
  func clear() async throws {
    await scheduler.stopAndDrain()
    defer { scheduler.start() }
    closeWindows()
    try await clearData()
    try requestChecks()
  }
}
