import SwiftUI
import Testing

@testable import DiskWearApp
@testable import DiskWearCore

@Test func launchDoesNotCapture() {
  #expect(Entry.headless([]) == nil)
  #expect(Entry.headless(["--capture", "extra"]) == 2)
  #expect(Entry.headless(["--scheduled"]) == 2)
}

@MainActor @Test func mountingCaptureViewPerformsOnlyInspection() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "diskwear-\(UUID())")
  try Access.ensureDirectory(root)
  defer { try? FileManager.default.removeItem(at: root) }
  let access = Access(root: root.appending(path: "state"))
  let collector = Collector(
    access: access,
    probe: { _ in
      Issue.record("Window startup unexpectedly probed a disk")
      throw Fault("Unexpected probe")
    })
  var refreshed = false
  let content = CaptureView(collector: collector) { refreshed = true }
  let view = NSHostingView(rootView: content)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 500, height: 350), styleMask: .borderless,
    backing: .buffered, defer: false)
  window.contentView = view
  defer { window.contentView = nil }
  view.layoutSubtreeIfNeeded()
  let deadline = ContinuousClock.now + .seconds(3)
  while !refreshed && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(refreshed)
  #expect(!FileManager.default.fileExists(atPath: access.root.path))
}
