import AppKit
import Foundation
import Testing

@testable import Tripwire

@MainActor private final class RecordingSource: SystemEventSource {
  var handler: (@MainActor @Sendable (SystemEvent) async -> Void)?
  func start(_ handler: @escaping @MainActor @Sendable (SystemEvent) async -> Void) { self.handler = handler }
  func stop() { handler = nil }
  func send(_ event: SystemEvent) async { await handler?(event) }
}
@MainActor private final class Recorder {
  var reports: [Bool] = []
  var wakes = 0
  func events(_ source: RecordingSource, initial: @escaping @MainActor () -> ScreenState = { ScreenState() }) -> SystemEvents {
    SystemEvents(
      sources: [source], initial: initial, wake: { self.wakes += 1 },
      availability: { self.reports.append($0) })
  }
}

@MainActor @Test func startReportsInitialAvailabilityOnce() {
  let source = RecordingSource()
  let recorder = Recorder()
  recorder.events(source).start()
  #expect(recorder.reports == [true])
  #expect(source.handler != nil)
  let locked = Recorder()
  locked.events(RecordingSource(), initial: { ScreenState(locked: true) }).start()
  #expect(locked.reports == [false])
}

@MainActor @Test func displaySleepAndWakeReportOnlyChanges() async {
  let source = RecordingSource()
  let recorder = Recorder()
  let events = recorder.events(source)
  events.start()
  await source.send(.screensSlept)
  await source.send(.screensSlept)
  #expect(recorder.reports == [true, false])
  await source.send(.screensWoke)
  await source.send(.screensWoke)
  #expect(recorder.reports == [true, false, true])
  events.stop()
}

@MainActor @Test func overlappingCausesStayUnavailableUntilEachClears() async {
  let pairs: [(SystemEvent, SystemEvent)] = [
    (.screenLocked, .screenUnlocked), (.screenSaverStarted, .screenSaverStopped),
    (.sessionResigned, .sessionActivated),
  ]
  for (begin, end) in pairs {
    let source = RecordingSource()
    let recorder = Recorder()
    let events = recorder.events(source)
    events.start()
    defer { events.stop() }
    await source.send(.screensSlept)
    await source.send(begin)
    await source.send(.screensWoke)
    #expect(recorder.reports == [true, false], "\(begin)")
    await source.send(end)
    #expect(recorder.reports == [true, false, true], "\(end)")
  }
}

@MainActor @Test func userActiveClearsEveryFlagOnce() async {
  let source = RecordingSource()
  let recorder = Recorder()
  let events = recorder.events(source)
  events.start()
  for event in [SystemEvent.screensSlept, .screenLocked, .screenSaverStarted, .sessionResigned] {
    await source.send(event)
  }
  events.userActive()
  events.userActive()
  #expect(recorder.reports == [true, false, true])
  await source.send(.screensWoke)
  await source.send(.screenUnlocked)
  #expect(recorder.reports == [true, false, true])
}

@MainActor @Test func wakeCallsWakeWithoutAvailabilityChange() async {
  let source = RecordingSource()
  let recorder = Recorder()
  let events = recorder.events(source)
  events.start()
  defer { events.stop() }
  await source.send(.wake)
  #expect(recorder.wakes == 1)
  #expect(recorder.reports == [true])
}

@MainActor private final class FakeDistributed: DistributedObserving {
  private final class Token {
    let name: Notification.Name
    let handler: @MainActor () -> Void
    init(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) {
      self.name = name
      self.handler = handler
    }
  }
  private var tokens: [Token] = []
  var names: [Notification.Name] { tokens.map(\.name) }
  func observe(_ name: Notification.Name, _ handler: @escaping @MainActor () -> Void) -> AnyObject {
    let token = Token(name, handler)
    tokens.append(token)
    return token
  }
  func remove(_ token: AnyObject) { tokens.removeAll { $0 === token } }
  func fire(_ name: Notification.Name) { for token in tokens where token.name == name { token.handler() } }
}

@MainActor private final class DeliveryRecorder { var events: [String] = [] }
@MainActor @Test func nativeEventsMapEveryNotificationAndStopRemovesThem() async {
  let workspace = NotificationCenter()
  let distributed = FakeDistributed()
  let native = NativeSystemEvents(workspace: workspace, distributed: distributed)
  let recorder = DeliveryRecorder()
  native.start { recorder.events.append("\($0)") }
  var delivered: [String] { recorder.events }
  let workspaceRows: [(Notification.Name, String)] = [
    (NSWorkspace.didWakeNotification, "wake"),
    (NSWorkspace.screensDidSleepNotification, "screensSlept"),
    (NSWorkspace.screensDidWakeNotification, "screensWoke"),
    (NSWorkspace.sessionDidResignActiveNotification, "sessionResigned"),
    (NSWorkspace.sessionDidBecomeActiveNotification, "sessionActivated"),
  ]
  let distributedRows: [(Notification.Name, String)] = [
    (Notification.Name("com.apple.screenIsLocked"), "screenLocked"),
    (Notification.Name("com.apple.screenIsUnlocked"), "screenUnlocked"),
    (Notification.Name("com.apple.screensaver.didstart"), "screenSaverStarted"),
    (Notification.Name("com.apple.screensaver.didstop"), "screenSaverStopped"),
  ]
  #expect(Set(distributed.names) == Set(distributedRows.map(\.0)))
  for (name, expected) in workspaceRows {
    workspace.post(name: name, object: nil)
    for _ in 0..<100 where delivered.last != expected { await Task.yield() }
    #expect(delivered.last == expected)
  }
  for (name, expected) in distributedRows {
    distributed.fire(name)
    for _ in 0..<100 where delivered.last != expected { await Task.yield() }
    #expect(delivered.last == expected)
  }
  #expect(delivered == (workspaceRows + distributedRows).map(\.1))
  native.stop()
  #expect(distributed.names.isEmpty)
  for (name, _) in workspaceRows { workspace.post(name: name, object: nil) }
  for _ in 0..<20 { await Task.yield() }
  #expect(delivered.count == workspaceRows.count + distributedRows.count)
}
