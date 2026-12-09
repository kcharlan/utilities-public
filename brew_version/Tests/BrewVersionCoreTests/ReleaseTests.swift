import Foundation
import Testing
@testable import BrewVersionCore

struct ReleaseTests {
    @Test func infoPlistMatchesRelease() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(BrewVersionRelease.version == "1.6.1")
        #expect(plist["CFBundleVersion"] as? String == "19")
        #expect(plist["NSAppleEventsUsageDescription"] as? String == "Homebrew asks an app to quit before it upgrades it.")
        #expect(plist["CFBundleShortVersionString"] as? String == BrewVersionRelease.version)
        #expect(BrewVersionRelease.versionLine == "Brew Version \(BrewVersionRelease.version)")
        #expect(plist["CFBundleIdentifier"] as? String == "local.utilities.brew-version")
        #expect(plist["CFBundleExecutable"] as? String == "BrewVersion")
        #expect(plist["LSUIElement"] as? Bool == true)
        #expect(plist["LSMinimumSystemVersion"] as? String == "27.0")
    }
}
