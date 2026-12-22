import Foundation
import TripwireCore

enum AuthOpenResult { case opened, rejected, cancelled }

/// A single main-actor gate owns the scheduler across browser and data-store awaits.
@MainActor final class SignInCleaner {
  private let scheduler: CheckScheduler
  private let closeWindows: () -> Void
  private let clearData: () async throws -> Void
  private let preflight: () throws -> Void
  private let hasWindows: () -> Bool
  private let stateChanged: (Bool, Bool) -> Void
  private(set) var generation = 0
  var idle: Bool { !busy && !terminated }
  private var busy = false
  private var terminated = false

  init(scheduler: CheckScheduler, closeWindows: @escaping () -> Void,
       clearData: @escaping () async throws -> Void, preflight: @escaping () throws -> Void,
       hasWindows: @escaping () -> Bool = { false },
       stateChanged: @escaping (Bool, Bool) -> Void = { _, _ in }) {
    self.scheduler = scheduler
    self.closeWindows = closeWindows
    self.clearData = clearData
    self.preflight = preflight
    self.hasWindows = hasWindows
    self.stateChanged = stateChanged
  }

  func open(_ makeBrowser: () -> Void) async throws {
    guard !busy, !terminated else { return }
    if hasWindows() { generation += 1; makeBrowser(); return }
    try await access { generation += 1; try preflight(); makeBrowser() }
  }

  func open(validate: () throws -> PageRecord?, present: (PageRecord) -> Void) async throws -> AuthOpenResult {
    guard !terminated, !Task.isCancelled else { return .cancelled }
    guard !busy else { return .rejected }
    if hasWindows() {
      guard let page = try validate() else { return .rejected }
      generation += 1
      present(page)
      return .opened
    }
    var result = AuthOpenResult.cancelled
    try await access {
      guard !Task.isCancelled else { return }
      guard let page = try validate() else { result = .rejected; return }
      generation += 1
      try preflight()
      present(page)
      result = .opened
    }
    return result
  }

  func clear() async throws {
    try await access {
      generation += 1
      try preflight()
      closeWindows()
      try await clearData()
    }
  }

  private func access(_ action: () async throws -> Void) async throws {
    guard !busy, !terminated else { return }
    busy = true
    stateChanged(true, true)
    defer {
      busy = false
      windowsChanged()
    }
    await scheduler.stopAndDrain()
    guard !terminated else { return }
    try await action()
  }

  func closeAll() {
    guard !busy else { return }
    closeWindows()
    windowsChanged()
  }

  func windowsChanged() {
    guard !busy, !terminated else { return }
    stateChanged(false, hasWindows())
    if !hasWindows() { scheduler.start() }
  }

  func terminate() {
    terminated = true
    closeWindows()
  }
}
