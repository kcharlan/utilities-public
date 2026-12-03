import Foundation
import CoreFoundation
import Testing
@testable import TripwireCore

@Test func releasePlistMatchesSourceIdentity() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let data = try Data(contentsOf: root.appending(path: "Resources/Info.plist"))
  let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  #expect(plist["CFBundleName"] as? String == TripwireRelease.displayName)
  #expect(plist["CFBundleIdentifier"] as? String == TripwireRelease.bundleIdentifier)
  #expect(plist["CFBundleShortVersionString"] as? String == TripwireRelease.version)
  #expect(plist["CFBundleVersion"] as? String == TripwireRelease.build)
  #expect(plist["CFBundleIconFile"] as? String == "AppIcon")
  #expect(plist["LSUIElement"] as? Bool == false)
  let transport = try #require(plist["NSAppTransportSecurity"] as? [String: Any])
  #expect(Set(transport.keys) == ["NSAllowsArbitraryLoadsInWebContent"])
  let webContent = try #require(transport["NSAllowsArbitraryLoadsInWebContent"])
  #expect(CFGetTypeID(webContent as CFTypeRef) == CFBooleanGetTypeID())
  #expect(webContent as? Bool == true)
}
