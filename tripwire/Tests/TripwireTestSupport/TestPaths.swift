// Port: telltale/Tests/TelltaleTestSupport/TestPaths.swift, packageRoot and synthetic paths.
import Foundation
import TripwireCore

public enum TestPaths {
  public static let packageRoot: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  public static func synthetic(home: URL) -> TripwirePaths { TripwirePaths(home: home) }
}
