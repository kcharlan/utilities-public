import AppKit
import Testing

@testable import Tripwire

@MainActor private func windowMenu(_ root: NSMenu) throws -> NSMenu {
  try #require(root.item(withTitle: "Window")?.submenu)
}

@MainActor @Test func windowMenuHasStandardWindowCommands() throws {
  let menu = try windowMenu(ApplicationMenu.make())
  let minimize = try #require(menu.item(withTitle: "Minimize"))
  #expect(minimize.action == #selector(NSWindow.performMiniaturize(_:)))
  #expect(minimize.keyEquivalent == "m")
  #expect(minimize.keyEquivalentModifierMask == [.command])
  #expect(minimize.target == nil)
  let zoom = try #require(menu.item(withTitle: "Zoom"))
  #expect(zoom.action == #selector(NSWindow.performZoom(_:)))
  #expect(zoom.keyEquivalent == "")
  #expect(zoom.target == nil)
  let show = try #require(menu.item(withTitle: "Show Tripwire"))
  #expect(show.action == #selector(AppDelegate.showTripwire(_:)))
  #expect(show.keyEquivalent == "0")
  let close = try #require(menu.item(withTitle: "Close Window"))
  #expect(close.action == #selector(NSWindow.performClose(_:)))
  #expect(close.keyEquivalent == "w")
  #expect(close.target == nil)
  #expect(
    menu.items.map { $0.isSeparatorItem ? "-" : $0.title } == [
      "Minimize", "Zoom", "-", "Show Tripwire", "Close Window",
    ])
}

@MainActor @Test func installMakesWindowMenuTheApplicationWindowsMenu() throws {
  let app = NSApplication.shared
  let previousMain = app.mainMenu
  let previousWindows = app.windowsMenu
  defer {
    app.mainMenu = previousMain
    app.windowsMenu = previousWindows
  }
  ApplicationMenu.install()
  let root = try #require(app.mainMenu)
  let menu = try windowMenu(root)
  #expect(app.windowsMenu === menu)
  #expect(root.item(withTitle: "Edit") != nil)
  #expect(root.items.first?.submenu?.item(withTitle: "Quit Tripwire") != nil)
}
