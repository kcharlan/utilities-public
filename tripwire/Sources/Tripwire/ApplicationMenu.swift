// Port: brew_version/Sources/BrewVersion/ApplicationMenu.swift, ApplicationMenu, fbd3e03.
// Adaptation: Tripwire's display name and console menu items.
import AppKit
import TripwireCore

/// NSApplication.run does not install SwiftUI App's standard command menus.
@MainActor enum ApplicationMenu {
  static func install() {
    let menu = make()
    NSApp.mainMenu = menu
    NSApp.windowsMenu = menu.item(withTitle: "Window")?.submenu
  }
  static func make() -> NSMenu {
    let root = NSMenu()
    let name = TripwireRelease.displayName
    let app = NSMenuItem(title: name, action: nil, keyEquivalent: "")
    let appMenu = NSMenu(title: name)
    appMenu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    app.submenu = appMenu
    root.addItem(app)
    let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "Edit")
    let undo = editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    undo.keyEquivalentModifierMask = [.command]
    let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
    redo.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(
      withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    edit.submenu = editMenu
    root.addItem(edit)
    let page = NSMenuItem(title: "Page", action: nil, keyEquivalent: "")
    let pageMenu = NSMenu(title: "Page")
    let up = pageMenu.addItem(withTitle: "Move Up", action: #selector(AppDelegate.moveUp(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
    up.keyEquivalentModifierMask = [.command, .option]
    let down = pageMenu.addItem(withTitle: "Move Down", action: #selector(AppDelegate.moveDown(_:)), keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))
    down.keyEquivalentModifierMask = [.command, .option]
    pageMenu.addItem(withTitle: "Move to Top", action: #selector(AppDelegate.moveToTop(_:)), keyEquivalent: "")
    pageMenu.addItem(withTitle: "Move to Bottom", action: #selector(AppDelegate.moveToBottom(_:)), keyEquivalent: "")
    page.submenu = pageMenu
    root.addItem(page)
    let window = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(
      withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windowMenu.addItem(.separator())
    windowMenu.addItem(withTitle: "Show Tripwire", action: #selector(AppDelegate.showTripwire(_:)), keyEquivalent: "0")
    windowMenu.addItem(
      withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    window.submenu = windowMenu
    root.addItem(window)
    return root
  }
}
