import Foundation
import Testing
@testable import BrewVersionCore

@Test func upgradeLogsReservePrivateUniqueFilesAndKeepActiveLogs() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-upgrade-log-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = UpgradeLogStore(directory: root, retained: 2)
    let date = Date(timeIntervalSince1970: 0)
    let first = try store.reserve(at: date)
    let second = try store.reserve(at: date)
    #expect(first.lastPathComponent == "upgrade-19700101T000000Z.log")
    #expect(second.lastPathComponent == "upgrade-19700101T000000Z-1.log")
    #expect((try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int) == 0o700)
    #expect((try FileManager.default.attributesOfItem(atPath: first.path)[.posixPermissions] as? Int) == 0o600)
    let unrelated = root.appendingPathComponent("unrelated.log")
    try Data().write(to: unrelated)
    let third = try store.reserve(at: date, protecting: [first])
    #expect(FileManager.default.fileExists(atPath: first.path))
    #expect(FileManager.default.fileExists(atPath: third.path))
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
}

@Test func upgradeLogViewerBoundsAndCleansOutputWithoutChangingFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-upgrade-view-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = UpgradeLogStore(directory: root)
    let file = try store.reserve(at: Date(timeIntervalSince1970: 0))
    let bytes = Data((String(repeating: "x", count: 210_000) + "\n\u{1b}[31mred\u{1b}[0m\rblue\u{8}!\r\n").utf8)
    try bytes.write(to: file)
    let text = try store.displayText(at: file)
    #expect(text.hasPrefix("Earlier output is in the file.\n"))
    #expect(text.hasSuffix("blu!\n"))
    #expect(!text.contains("\u{1b}"))
    #expect(try Data(contentsOf: file) == bytes)
}

@Test func upgradeLogPruningIgnoresSymlinksAndSortsNumericSuffixes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-sort-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let target = root.appendingPathComponent("outside")
    try Data("synthetic".utf8).write(to: target)
    let link = root.appendingPathComponent("upgrade-20990101T000000Z.log")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    for suffix in ["", "-2", "-10"] {
        try Data().write(to: root.appendingPathComponent("upgrade-19700101T000000Z\(suffix).log"))
    }
    try UpgradeLogStore(directory: root, retained: 2).prune()
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("upgrade-19700101T000000Z.log").path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("upgrade-19700101T000000Z-2.log").path))
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("upgrade-19700101T000000Z-10.log").path))
    #expect(try Data(contentsOf: target) == Data("synthetic".utf8))
    #expect(throws: (any Error).self) { try UpgradeLogStore(directory: root).displayText(at: link) }
}

@Test func upgradeLogViewerRejectsFIFOWithoutBlocking() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-fifo-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let fifo = root.appendingPathComponent("fifo")
    #expect(mkfifo(fifo.path, 0o600) == 0)
    #expect(throws: (any Error).self) { try UpgradeLogStore(directory: root).displayText(at: fifo) }
}

@Test func invalidLogTimestampCannotDisplaceValidLog() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-date-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let valid = root.appendingPathComponent("upgrade-20261208T120000Z.log")
    let invalid = root.appendingPathComponent("upgrade-99999999T999999Z.log")
    try Data().write(to: valid)
    try Data().write(to: invalid)
    try UpgradeLogStore(directory: root, retained: 1).prune()
    #expect(FileManager.default.fileExists(atPath: valid.path))
    #expect(FileManager.default.fileExists(atPath: invalid.path))
}

@Test func upgradeDiagnosticIsBoundedToStepRange() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-range-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = UpgradeLogStore(directory: root)
    let file = try store.reserve(at: Date(timeIntervalSince1970: 0))
    let bytes = Data(("before\n" + String(repeating: "a", count: 70_000) + "\nError: synthetic failure\n" + "after\n").utf8)
    try bytes.write(to: file)
    let text = try store.diagnostic(at: file, range: 7..<(bytes.count - 6))
    #expect(text.utf8.count <= 65_536)
    #expect(text.hasSuffix("Error: synthetic failure\n"))
    #expect(!text.contains("before") && !text.contains("after"))
}

@Test func upgradeLogAppendReturnsExactByteRangeAndRejectsSymlink() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-write-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = UpgradeLogStore(directory: root)
    let file = try store.reserve(at: Date(timeIntervalSince1970: 0))
    #expect(try store.append(Data("header\n".utf8), to: file) == 0..<7)
    #expect(try store.append(Data("synthetic\n".utf8), to: file) == 7..<17)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(throws: (any Error).self) { try store.append(Data("bad".utf8), to: link) }
    #expect(try Data(contentsOf: file) == Data("header\nsynthetic\n".utf8))
}

@Test func upgradeViewerRemovesC1AndDeviceControlSequences() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-controls-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = UpgradeLogStore(directory: root), file = try store.reserve(at: Date(timeIntervalSince1970: 0))
    let raw = "\u{9b}31mred\u{9b}0m\u{1b}Psynthetic hidden\u{1b}\\\u{7f}\n"
    try Data(raw.utf8).write(to: file)
    #expect(try store.displayText(at: file) == "red\n")
}

@Test func upgradeLogRetentionKeepsNewestFivePlusOlderActiveRun() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-retention-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = UpgradeLogStore(directory: root)
    let first = try store.reserve(at: Date(timeIntervalSince1970: 0))
    var newer: [URL] = []
    for second in 1...7 { newer.append(try store.reserve(at: Date(timeIntervalSince1970: Double(second)), protecting: [first])) }
    #expect(FileManager.default.fileExists(atPath: first.path))
    #expect(newer.suffix(5).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    #expect(newer.prefix(2).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
}

@Test func startupPruneRejectsStoreSymlinkWithoutTouchingTarget() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-store-link-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let outside = root.appendingPathComponent("outside"), link = root.appendingPathComponent("store")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let victim = outside.appendingPathComponent("upgrade-19700101T000000Z.log")
    try Data("synthetic".utf8).write(to: victim)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    #expect(throws: (any Error).self) { try UpgradeLogStore(directory: link, retained: 0).prune() }
    #expect(try Data(contentsOf: victim) == Data("synthetic".utf8))
}

@Test func startupPruneRejectsSymlinkedManagedParent() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-parent-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home"), logs = home.appendingPathComponent("Library/Logs"), outside = root.appendingPathComponent("outside"), upgrades = outside.appendingPathComponent("upgrades")
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: upgrades, withIntermediateDirectories: true)
    let victim = upgrades.appendingPathComponent("upgrade-19700101T000000Z.log")
    try Data("synthetic".utf8).write(to: victim)
    try FileManager.default.createSymbolicLink(at: logs.appendingPathComponent("Brew Version"), withDestinationURL: outside)
    #expect(throws: (any Error).self) { try UpgradeLogStore(home: home).prune() }
    #expect(try Data(contentsOf: victim) == Data("synthetic".utf8))
}

@Test func upgradeLogAcceptsResolvedHomeAnchorAlias() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-home-alias-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home"), alias = root.appendingPathComponent("home-alias")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: home)
    let file = try UpgradeLogStore(home: alias).reserve(at: Date(timeIntervalSince1970: 0))
    #expect(FileManager.default.fileExists(atPath: file.path))
}
