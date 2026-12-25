import AppKit
import SwiftUI
import TripwireCore
import WebKit

@MainActor final class RegionOverlay: NSView {
  weak var editor: RegionEditor?
  weak var browser: WKWebView?
  var watched = [CGRect]()
  var ignored = [CGRect]()
  var hover: CGRect?
  var pointer: CGPoint?
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let editor, editor.locked || editor.mode != .navigate else { return nil }
    return super.hitTest(point)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
      .mouseMoved, .mouseEnteredAndExited], owner: self))
  }
  func unit(_ event: NSEvent) -> CGPoint {
    let p = convert(event.locationInWindow, from: nil)
    return .init(x: p.x / max(bounds.width, 1), y: p.y / max(bounds.height, 1))
  }
  override func mouseMoved(with event: NSEvent) { pointer = unit(event) }
  override func mouseExited(with event: NSEvent) { pointer = nil; hover = nil; needsDisplay = true }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    editor?.pick(unit(event), parentFrame: event.modifierFlags.contains(.option))
  }
  override func mouseDragged(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func scrollWheel(with event: NSEvent) {
    if editor?.locked == false { browser?.scrollWheel(with: event) }
  }
  override func cancelOperation(_ sender: Any?) { editor?.cancel() }

  func clear() { pointer = nil; watched = []; ignored = []; hover = nil; needsDisplay = true }
  func rect(_ a: [Double]) -> CGRect? {
    guard a.count == 4 else { return nil }
    return CGRect(x: a[0]*bounds.width, y: a[1]*bounds.height, width: a[2]*bounds.width, height: a[3]*bounds.height)
  }
  override func draw(_ dirtyRect: NSRect) {
    if !watched.isEmpty {
      let outside = NSBezierPath(rect: bounds)
      outside.windingRule = .evenOdd
      for rect in watched where !rect.isEmpty { outside.appendRect(rect) }
      NSColor.black.withAlphaComponent(0.24).setFill()
      outside.fill()
      NSGraphicsContext.saveGraphicsState()
      let included = NSBezierPath()
      for rect in watched where !rect.isEmpty { included.appendRect(rect) }
      included.addClip()
      let excluded = NSBezierPath()
      for rect in ignored { excluded.appendRect(rect) }
      excluded.fill()
      NSGraphicsContext.restoreGraphicsState()
    }
    func outline(_ rect: CGRect, _ color: NSColor, _ label: String) {
      color.setStroke()
      let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
      path.lineWidth = 3
      path.stroke()
      (label as NSString).draw(at: rect.origin, withAttributes: [.foregroundColor: NSColor.white,
        .backgroundColor: NSColor.black.withAlphaComponent(0.8), .font: NSFont.boldSystemFont(ofSize: 12)])
    }
    for (i, r) in watched.enumerated() where !r.isEmpty {
      outline(r, .systemGreen, editor?.pickingLinks == true ? " ✓ Link " : " ✓ Watch \(i+1) ")
    }
    for r in ignored { outline(r, .systemRed, " − Ignore ") }
    if let hover { outline(hover, .systemBlue, " + Select ") }
  }
}

struct RegionToolbar: View {
  @Bindable var editor: RegionEditor
  var body: some View {
    if editor.pickingLinks { LinkToolbar(editor: editor) }
    else { regionTools }
  }
  private var regionTools: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Picker("Action", selection: $editor.mode) {
          Text("Navigate").tag(RegionEditor.Mode.navigate)
          Text("✓ Watch").tag(RegionEditor.Mode.watch)
          Text("− Ignore").tag(RegionEditor.Mode.ignore)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 245)
        Button("Expand") { editor.refine(expand: true) }.disabled(!editor.canExpand)
        Button("Contract") { editor.refine(expand: false) }.disabled(!editor.canContract)
        Button("Undo") { editor.undo() }.disabled(editor.history.isEmpty)
        Button("Clear all") { editor.clear() }.disabled(editor.state.empty)
      }.disabled(editor.locked)
      HStack {
        Picker("Rules", selection: Binding(get: { editor.state.focus }, set: { editor.focus($0) })) {
          Text("Select a rule").tag(-1)
          ForEach(editor.state.labels.indices, id: \.self) { i in Text(editor.state.labels[i]).tag(i) }
        }.disabled(editor.locked)
        Button("Remove") { editor.remove() }.disabled(editor.state.focus < 0 || editor.locked)
        Button("Preview monitored page") { editor.preview() }.disabled(editor.locked || editor.selecting || !editor.ready)
        Button("Retry") { editor.retry() }.disabled(editor.locked)
        Button("Cancel") { editor.cancel() }.keyboardShortcut(.cancelAction)
        Button("Done") { editor.done() }.disabled(!editor.canFinish)
      }
      Text(editor.message).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading).font(.callout)
    }.controlSize(.small)
  }
}
