// Port: brew_version/Sources/BrewVersion/SystemEvents.swift, SystemEvents and NativeSystemEvents, fbd3e03.
// Adaptation: wake and screen availability. A wake prompts the scheduler to recompute due checks;
// screen availability (displays asleep, screen locked, screen saver, session off the console)
// decides whether checks may run, because captures taken while nothing is on screen miss content.
import AppKit
import Foundation

public enum SystemEvent: Sendable {
  case wake
  case screensSlept, screensWoke
  case screenLocked, screenUnlocked
  case screenSaverStarted, screenSaverStopped
  case sessionResigned, sessionActivated
}
/// Whether anyone can see the screen. Any set flag makes the screen unavailable.
public struct ScreenState: Equatable, Sendable {
  public var displaysAsleep = false
  public var locked = false
  public var screenSaver = false
  public var sessionAway = false
  public init(
    displaysAsleep: Bool = false, locked: Bool = false, screenSaver: Bool = false,
    sessionAway: Bool = false
  ) {
    self.displaysAsleep = displaysAsleep
    self.locked = locked
    self.screenSaver = screenSaver
    self.sessionAway = sessionAway
  }
  public var available: Bool { !displaysAsleep && !locked && !screenSaver && !sessionAway }
}
@MainActor public protocol SystemEventSource: AnyObject {
  func start(_ handler: @escaping @MainActor @Sendable (SystemEvent) async -> Void)
  func stop()
}
@MainActor public final class SystemEvents {
  private let sources: [any SystemEventSource]
  private let initial: @MainActor () -> ScreenState
  private let wake: @MainActor () async -> Void
  private let availability: @MainActor (Bool) -> Void
  private var state = ScreenState()
  public init(
    sources: [any SystemEventSource], initial: @escaping @MainActor () -> ScreenState = { ScreenState() },
    wake: @escaping @MainActor () async -> Void, availability: @escaping @MainActor (Bool) -> Void
  ) {
    self.sources = sources
    self.initial = initial
    self.wake = wake
    self.availability = availability
  }
  public convenience init(
    wake: @escaping @MainActor () async -> Void, availability: @escaping @MainActor (Bool) -> Void
  ) {
    self.init(
      sources: [NativeSystemEvents()], initial: NativeScreenState.current, wake: wake,
      availability: availability)
  }
  public func start() {
    state = initial()
    availability(state.available)
    for source in sources { source.start { [weak self] in await self?.receive($0) } }
  }
  public func stop() { for source in sources { source.stop() } }
  /// The user is using Tripwire, so the screen is available; clears a missed notification.
  public func userActive() { update { $0 = ScreenState() } }
  private func receive(_ event: SystemEvent) async {
    switch event {
    case .wake: await wake()
    case .screensSlept: update { $0.displaysAsleep = true }
    case .screensWoke: update { $0.displaysAsleep = false }
    case .screenLocked: update { $0.locked = true }
    case .screenUnlocked: update { $0.locked = false }
    case .screenSaverStarted: update { $0.screenSaver = true }
    case .screenSaverStopped: update { $0.screenSaver = false }
    case .sessionResigned: update { $0.sessionAway = true }
    case .sessionActivated: update { $0.sessionAway = false }
    }
  }
  private func update(_ change: (inout ScreenState) -> Void) {
    let before = state.available
    change(&state)
    if state.available != before { availability(state.available) }
  }
}
/// Lock and console state at launch. Displays are assumed awake and the screen saver off; their
/// notifications correct that.
enum NativeScreenState {
  static func current() -> ScreenState {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return ScreenState() }
    let locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
    let onConsole = session[kCGSessionOnConsoleKey] as? Bool ?? true
    return ScreenState(locked: locked, sessionAway: !onConsole)
  }
}
@MainActor protocol DistributedObserving: AnyObject {
  func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> AnyObject
  func remove(_ token: AnyObject)
}
/// Distributed notifications delivered immediately: a Dock app that is rarely active would
/// otherwise receive them only once it is activated.
@MainActor final class NativeDistributedObserving: DistributedObserving {
  @MainActor private final class Target: NSObject {
    let handler: @MainActor () -> Void
    init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
    @objc func fire(_ notification: Notification) { handler() }
  }
  func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> AnyObject {
    let target = Target(handler)
    DistributedNotificationCenter.default().addObserver(
      target, selector: #selector(Target.fire(_:)), name: name, object: nil,
      suspensionBehavior: .deliverImmediately)
    return target
  }
  func remove(_ token: AnyObject) { DistributedNotificationCenter.default().removeObserver(token) }
}
@MainActor final class NativeSystemEvents: SystemEventSource {
  private static let workspaceEvents: [(Notification.Name, SystemEvent)] = [
    (NSWorkspace.didWakeNotification, .wake),
    (NSWorkspace.screensDidSleepNotification, .screensSlept),
    (NSWorkspace.screensDidWakeNotification, .screensWoke),
    (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
    (NSWorkspace.sessionDidBecomeActiveNotification, .sessionActivated),
  ]
  /// Undocumented but in common use.
  private static let distributedEvents: [(Notification.Name, SystemEvent)] = [
    (Notification.Name("com.apple.screenIsLocked"), .screenLocked),
    (Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked),
    (Notification.Name("com.apple.screensaver.didstart"), .screenSaverStarted),
    (Notification.Name("com.apple.screensaver.didstop"), .screenSaverStopped),
  ]
  private let workspace: NotificationCenter
  private let distributed: any DistributedObserving
  private var observers: [any NSObjectProtocol] = []
  private var tokens: [AnyObject] = []
  init(
    workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
    distributed: any DistributedObserving = NativeDistributedObserving()
  ) {
    self.workspace = workspace
    self.distributed = distributed
  }
  func start(_ handler: @escaping @MainActor @Sendable (SystemEvent) async -> Void) {
    stop()
    observers = Self.workspaceEvents.map { name, event in
      workspace.addObserver(forName: name, object: nil, queue: nil) { _ in
        Task { @MainActor in await handler(event) }
      }
    }
    tokens = Self.distributedEvents.map { name, event in
      distributed.observe(name) { Task { await handler(event) } }
    }
  }
  func stop() {
    for observer in observers { workspace.removeObserver(observer) }
    for token in tokens { distributed.remove(token) }
    observers = []
    tokens = []
  }
}
