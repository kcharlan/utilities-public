import AppKit
import Darwin
import Foundation
import TripwireCore
import WebKit

enum LaunchCommand: Equatable {
  case app, usageError
  static let usageExitCode: Int32 = 64
  static let usage = "Usage: Tripwire\n"
  static func parse(_ arguments: [String]) -> LaunchCommand {
    let args = Array(arguments.dropFirst())
    return args.isEmpty || isSystemLaunch(args) ? .app : .usageError
  }
  private static func isSystemLaunch(_ arguments: [String]) -> Bool {
    if arguments.count == 1, arguments[0].hasPrefix("-psn_") { return true }
    var rest = arguments[...]
    while let flag = rest.popFirst() {
      guard flag.hasPrefix("-NS") || flag.hasPrefix("-Apple"), rest.popFirst() != nil else {
        return false
      }
    }
    return true
  }
}
@main struct TripwireMain {
  @MainActor static func main() {
    umask(0o077)
    guard LaunchCommand.parse(CommandLine.arguments) == .app else {
      FileHandle.standardError.write(Data(LaunchCommand.usage.utf8))
      exit(LaunchCommand.usageExitCode)
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    ApplicationMenu.install()
    let dataStore = WKWebsiteDataStore.default()
    let delegate = AppDelegate(paths: .live(), makeLoader: { PageLoader(dataStore: dataStore) }, dataStore: dataStore, presentConsole: true, login: LoginItem(), setBadge: { NSApp.dockTile.badgeLabel = $0 }, notificationService: NativeNotificationService(), memoryLevel: MemoryPressure.level)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
}
