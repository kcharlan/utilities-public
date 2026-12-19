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
    try Data().write(to: root.appendingPathComponent("upgrade-99999999T999999Z.log"))
    #expect(mkfifo(root.appendingPathComponent("upgrade-20990102T000000Z.log").path, 0o600) == 0)
    let mode = try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int
    #expect(try UpgradeLogStore(directory: root).inventory().map(\.lastPathComponent) == ["upgrade-19700101T000000Z-10.log", "upgrade-19700101T000000Z-2.log", "upgrade-19700101T000000Z.log"])
    #expect(try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int == mode)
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

@Test func terminalHandoffHasOnlyOneWinnerAndRejectsExpiredClaims() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-handoff-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    let pending = TerminalHandoffPending(createdAt: Date(timeIntervalSince1970: 100), boot: "synthetic-boot")
    try store.publish(pending)
    let owner = TerminalHandoffResolution.helper(pid: 123, seconds: 5, micros: 6)
    #expect(try store.resolve(owner, at: Date(timeIntervalSince1970: 101), boot: "synthetic-boot"))
    #expect(!(try store.resolve(.cancelled, at: Date(timeIntervalSince1970: 102), boot: "synthetic-boot")))
    #expect(try store.resolution() == owner)
    let later = root.appendingPathComponent("later")
    try FileManager.default.createDirectory(at: later, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let expired = TerminalHandoffStore(directory: later)
    try expired.publish(pending)
    #expect(!(try expired.resolve(owner, at: Date(timeIntervalSince1970: 161), boot: "synthetic-boot")))
    #expect(try expired.resolve(.cancelled, at: Date(timeIntervalSince1970: 161), boot: "synthetic-boot"))
}

@Test func terminalHandoffRejectsWrongBootInvalidIdentityAndInsecureRecords() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-handoff-invalid-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    try store.publish(TerminalHandoffPending(createdAt: Date(timeIntervalSince1970: 100), boot: "boot-a"))
    #expect(!(try store.resolve(.helper(pid: 1, seconds: 10, micros: 0), at: Date(timeIntervalSince1970: 101), boot: "boot-b")))
    #expect(!(try store.resolve(.helper(pid: 0, seconds: 10, micros: 0), at: Date(timeIntervalSince1970: 101), boot: "boot-a")))
    #expect(!(try store.resolve(.helper(pid: 1, seconds: 0, micros: 0), at: Date(timeIntervalSince1970: 101), boot: "boot-a")))
    let pending = root.appendingPathComponent("pending.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: pending.path)
    #expect(throws: (any Error).self) { try store.resolve(.cancelled, at: Date(timeIntervalSince1970: 101), boot: "boot-a") }
}

@Test func terminalHandoffRejectsInvalidWinningResolution() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-handoff-record-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("resolution.json")
    try JSONEncoder().encode(TerminalHandoffResolution.helper(pid: 0, seconds: 0, micros: 0)).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(throws: (any Error).self) { try TerminalHandoffStore(directory: root).resolution() }
}

@Test func terminalStatusAcceptsOnlyCompleteOrderedRecords() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-status-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    try store.appendStatus(.started(index: 0, pid: 12, seconds: 123, micros: 4))
    try store.appendStatus(.exited(index: 0, code: 1, from: 0, to: 5))
    #expect(try store.status() == [.started(index: 0, pid: 12, seconds: 123, micros: 4), .exited(index: 0, code: 1, from: 0, to: 5)])
    #expect(throws: (any Error).self) { try store.appendStatus(.started(index: 2, pid: 13, seconds: 124, micros: 5)) }
    let file = root.appendingPathComponent("status.jsonl")
    let writer = try FileHandle(forWritingTo: file)
    try writer.seekToEnd(); try writer.write(contentsOf: Data("{\"partial\":".utf8)); try writer.close()
    #expect(try store.status().count == 2)
}

@Test func terminalHandoffRejectsRedirectedManagedParent() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-handoff-parent-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let logs = UpgradeLogStore(home: home)
    _ = try logs.reserve()
    let run = logs.directory.appendingPathComponent("synthetic-run")
    try FileManager.default.createDirectory(at: run, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let handoff = TerminalHandoffStore(logStore: logs, name: "synthetic-run")
    let parent = home.appendingPathComponent("Library/Logs/Brew Version")
    try FileManager.default.moveItem(at: parent, to: root.appendingPathComponent("original"))
    let outside = root.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: outside.appendingPathComponent("upgrades/synthetic-run"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)
    #expect(throws: (any Error).self) { try handoff.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic")) }
    #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("upgrades/synthetic-run/pending.json").path))
}

@Test func terminalHandoffRunDirectoryIsPrivateAndRemovesOnlyOwnedFiles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-handoff-create-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let handoff = try logs.createTerminalHandoff()
    #expect((try FileManager.default.attributesOfItem(atPath: handoff.directory.path)[.posixPermissions] as? Int) == 0o700)
    try handoff.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic"))
    let other = handoff.directory.appendingPathComponent("unrelated")
    try Data("synthetic".utf8).write(to: other)
    #expect(throws: (any Error).self) { try handoff.remove() }
    #expect(FileManager.default.fileExists(atPath: other.path))
    try FileManager.default.removeItem(at: other)
    try handoff.remove()
    #expect(!FileManager.default.fileExists(atPath: handoff.directory.path))
}

@Test(arguments: [true, false])
func terminalLauncherWaitsForAppVerdictAcrossRetirement(closeWindow: Bool) async throws {
    try await runBlockingPTY { try exerciseLauncher(closeWindow: closeWindow) }
}

private func exerciseLauncher(closeWindow: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-launch-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try UpgradeLogStore(directory: root).createTerminalHandoff()
    let helper = root.appendingPathComponent("synthetic helper's command")
    try Data("#!/bin/sh\nprintf ready\n".utf8).write(to: helper)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    let command = try store.writeCommand(helper: helper)
    // Exercise the generated shell and real decision file without controlling Terminal.
    let script = try String(contentsOf: command, encoding: .utf8)
        .replacingOccurrences(of: "/usr/bin/tty", with: "/bin/echo synthetic-device")
        .replacingOccurrences(of: "/usr/bin/osascript", with: "/bin/echo")
    let process = Process(), output = Pipe(), input = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script]
    process.standardOutput = output
    process.standardInput = input
    try process.run()
    defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
    func readMessage() throws -> String {
        var source = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        try #require(poll(&source, 1, 5000) == 1)
        var bytes = [UInt8](repeating: 0, count: 128)
        let count = Darwin.read(source.fd, &bytes, bytes.count)
        try #require(count > 0)
        return String(decoding: bytes.prefix(count), as: UTF8.self)
    }
    try #require(readMessage() == "ready")
    try store.retireCommand(closeWindow: closeWindow)
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    if !closeWindow {
        #expect(try readMessage().contains("Press Return"))
        #expect(process.isRunning)
    }
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    #expect(process.terminationStatus == (closeWindow ? 0 : 1))
}

@Test func terminalManifestPreservesArgumentsAndQuotesHelperPath() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-manifest-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try UpgradeLogStore(directory: root.appendingPathComponent("logs")).createTerminalHandoff()
    let manifest = TerminalManifest(executable: "/synthetic/bin/brew", prefix: "/synthetic", systemConfig: "/synthetic/brew.env", log: "/synthetic/log", arguments: [["upgrade", "--yes", "--cask", "synthetic ' name"]])
    try store.writeManifest(manifest)
    #expect(try store.readManifest() == manifest)
    let script = try store.writeCommand(helper: URL(fileURLWithPath: "/synthetic/helper's name"))
    let text = try String(contentsOf: script, encoding: .utf8)
    #expect(text.contains("'/synthetic/helper'\\''s name'"))
    #expect((try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int) == 0o700)
    #expect((try FileManager.default.attributesOfItem(atPath: store.directory.appendingPathComponent("manifest.json").path)[.posixPermissions] as? Int) == 0o600)
}

@Test func terminalProcessProbeRejectsReusedIdentity() throws {
    let identity = try TerminalProcessProbe.current()
    #expect(identity.pid == getpid())
    #expect(TerminalProcessProbe.observe(identity) == .live)
    let stale = OwnedBrewRunner.OwnedProcessIdentity(pid: identity.pid, seconds: identity.seconds + 1, micros: identity.micros)
    #expect(TerminalProcessProbe.observe(stale) == .settled)
    #expect(!(try TerminalProcessProbe.bootSession()).isEmpty)
}

@Test func terminalObserverKeepsLiveHelperBusyAndReportsIncompleteAfterExit() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-observe-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    let now = Date(), boot = "synthetic-boot"
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    let process = try TerminalProcessProbe.current()
    #expect(try store.resolve(.helper(pid: process.pid, seconds: process.seconds, micros: process.micros), at: now, boot: boot))
    #expect(try store.observe(at: now, boot: boot) == .busy)
    #expect(try store.observe(at: now, boot: "different-boot") == .incomplete)
}

@Test func terminalLaunchFailureClosesStepWithoutInventingExitCode() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-launch-failure-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    try store.appendStatus(.started(index: 0, pid: 12, seconds: 123, micros: 4))
    try store.appendStatus(.launchFailed(index: 0, reason: "synthetic launch failure", from: 10, to: 10))
    try store.appendStatus(.started(index: 1, pid: 13, seconds: 124, micros: 5))
    #expect(try store.status().count == 3)
}

@Test func terminalStatusPublishesSyncedSnapshotWithoutChangingPriorReader() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-status-snapshot-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    try store.appendStatus(.started(index: 0, pid: 12, seconds: 123, micros: 4))
    let reader = try FileHandle(forReadingFrom: root.appendingPathComponent("status.jsonl"))
    defer { try? reader.close() }
    let before = try reader.readToEnd() ?? Data()
    try store.appendStatus(.exited(index: 0, code: 0, from: 0, to: 5))
    try reader.seek(toOffset: 0)
    #expect(try reader.readToEnd() == before)
    #expect(try store.status().count == 2)
}

@Test func terminalObserverRejectsCompletionBeforeEveryManifestStep() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-status-incomplete-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root), now = Date(), boot = "synthetic"
    try store.writeManifest(TerminalManifest(executable: "/synthetic/brew", prefix: "/synthetic", systemConfig: "/synthetic/env", log: "/synthetic/log", arguments: [["upgrade", "--yes", "--formula", "synthetic-a"]]))
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    let process = try TerminalProcessProbe.current()
    #expect(try store.resolve(.helper(pid: process.pid, seconds: process.seconds + 1, micros: process.micros), at: now, boot: boot))
    try store.appendStatus(.completed)
    #expect(throws: (any Error).self) { try store.observe(at: now, boot: boot) }
}

@Test func terminalStatusFailureBeforePublicationPreservesPreviousSnapshot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-status-before-publish-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    let started = TerminalStatusRecord.started(index: 0, pid: 12, seconds: 123, micros: 4)
    try store.appendStatus(started)
    #expect(throws: (any Error).self) {
        try store.appendStatus(.exited(index: 0, code: 0, from: 0, to: 5), syncSnapshot: { _ in throw POSIXError(.EIO) })
    }
    #expect(try store.status() == [started])
}

@Test func terminalStatusRejectsWrongRecordedSessionOrGroup() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-status-identity-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    try store.appendStatus(.started(index: 0, pid: 12, seconds: 123, micros: 4))
    let file = root.appendingPathComponent("status.jsonl")
    let encoded = try Data(contentsOf: file)
    let object = try JSONSerialization.jsonObject(with: encoded)
    var raw = try #require(object as? [String: Any])
    #expect(raw["session"] as? Int == 12 && raw["group"] as? Int == 12)
    raw["group"] = 13
    try (JSONSerialization.data(withJSONObject: raw) + Data([10])).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(throws: (any Error).self) { try store.status() }
}

@Test func terminalCompetingHelperClaimsHaveOneWinner() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-handoff-race-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root), now = Date(), lock = NSLock()
    try store.publish(TerminalHandoffPending(createdAt: now, boot: "synthetic"))
    final class Results: @unchecked Sendable { var wins = 0; var errors = 0 }
    let results = Results()
    DispatchQueue.concurrentPerform(iterations: 16) { index in
        do {
            let won = try store.resolve(.helper(pid: Int32(index + 1), seconds: 1, micros: 0), at: now, boot: "synthetic")
            if won { lock.withLock { results.wins += 1 } }
        } catch { lock.withLock { results.errors += 1 } }
    }
    #expect(results.wins == 1 && results.errors == 0)
    #expect(try store.resolution() != nil)
}

@Test func terminalObserverReadsFinalStatusAfterHelperSettles() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-observer-race-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root), now = Date(), boot = "synthetic-boot"
    try store.writeManifest(TerminalManifest(executable: "/synthetic/brew", prefix: "/synthetic", systemConfig: "/synthetic/env", log: "/synthetic/log", arguments: [["upgrade", "--yes", "--formula", "synthetic-a"]]))
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    #expect(try store.resolve(.helper(pid: 12, seconds: 100, micros: 1), at: now, boot: boot))
    let snapshot = try store.snapshot(at: now, boot: boot, helperProbe: { _ in
        try store.appendStatus(.started(index: 0, pid: 13, seconds: 101, micros: 2))
        return .settled
    }, groupProbe: { _ in .live })
    #expect(snapshot.state == .busy)
    #expect(snapshot.records == [.started(index: 0, pid: 13, seconds: 101, micros: 2)])
}

@Test func oldBootHandoffIgnoresCorruptResolutionAndStatus() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-oldboot-corrupt-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic-old-boot"))
    for name in ["resolution.json", "status.jsonl", "manifest.json"] {
        let file = root.appendingPathComponent(name)
        try Data("synthetic invalid".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    #expect(try store.observe(boot: "synthetic-new-boot") == .incomplete)
    #expect(throws: (any Error).self) { try store.observe(boot: "synthetic-old-boot") }
}

@Test func cancelledHandoffRetiresBeforePausedContenderCanActivate() async throws {
    try await runBlockingPTY { try cancelledHandoffRetiresFixture() }
}
private func cancelledHandoffRetiresFixture() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-retire-race-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), store = try logs.createTerminalHandoff()
    let now = Date(), boot = "synthetic-boot", contender = TerminalHandoffResolution.helper(pid: 42, seconds: 10, micros: 1)
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    #expect(try store.resolve(.cancelled, at: now, boot: boot))
    let retiring = DispatchSemaphore(value: 0), allowRetire = DispatchSemaphore(value: 0), retired = DispatchSemaphore(value: 0), linking = DispatchSemaphore(value: 0), allowLink = DispatchSemaphore(value: 0)
    let done = DispatchGroup()
    final class State: @unchecked Sendable { let lock = NSLock(); var won = false }
    let state = State()
    done.enter(); DispatchQueue.global().async {
        defer { retired.signal(); done.leave() }
        try? store.remove(beforeRetire: { retiring.signal(); allowRetire.wait() })
    }
    #expect(retiring.wait(timeout: .now() + 5) == .success)
    done.enter(); DispatchQueue.global().async {
        defer { done.leave() }
        let won = (try? store.resolve(contender, at: now, boot: boot, beforeLink: { linking.signal(); allowLink.wait() })) ?? false
        state.lock.withLock { state.won = won }
    }
    #expect(linking.wait(timeout: .now() + 5) == .success)
    allowRetire.signal(); #expect(retired.wait(timeout: .now() + 5) == .success); allowLink.signal()
    #expect(done.wait(timeout: .now() + 5) == .success)
    #expect(!state.lock.withLock { state.won })
    let canActivate = (try? store.validateActivation(contender, at: now, boot: boot)) ?? false
    #expect(!canActivate)
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
    _ = try logs.terminalHandoffs()
    #expect(!(try FileManager.default.contentsOfDirectory(atPath: logs.directory.path)).contains { $0.hasPrefix(".retired-") })
}

@Test func terminalHandoffCreationRollsBackOnlyNewDirectoryOnOpenOrModeFailure() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-create-rollback-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), retained = try logs.reserve()
    #expect(throws: (any Error).self) { try logs.createTerminalHandoff(openNew: { _, _ in errno = EACCES; return -1 }, setMode: { _ in 0 }) }
    #expect(throws: (any Error).self) { try logs.createTerminalHandoff(openNew: { parent, name in openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }, setMode: { _ in errno = EACCES; return -1 }) }
    #expect(try logs.terminalHandoffs().isEmpty)
    #expect(FileManager.default.fileExists(atPath: retained.path))
}

@Test func interruptedExitPublishesAsOneSyncedRecord() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-interrupted-record-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    let started = TerminalStatusRecord.started(index: 0, pid: 12, seconds: 10, micros: 1)
    let interrupted = TerminalStatusRecord.interrupted(index: 0, code: 130, from: 0, to: 7)
    try store.appendStatus(started)
    #expect(throws: (any Error).self) { try store.appendStatus(interrupted, syncSnapshot: { _ in throw POSIXError(.EIO) }) }
    #expect(try store.status() == [started])
    try store.appendStatus(interrupted)
    #expect(try store.status() == [started, interrupted])
}

@Test func retiredCleanupFailureDoesNotKeepActiveHandoff() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-retired-cleanup-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer {
        let logs = root.appendingPathComponent("logs")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? [] where name.hasPrefix(".retired-") {
            _ = chmod(logs.appendingPathComponent(name).path, 0o700)
        }
        try? FileManager.default.removeItem(at: root)
    }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), store = try logs.createTerminalHandoff()
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic"))
    try store.remove(beforeRetire: { _ = chmod(store.directory.path, 0o500) })
    #expect(try logs.terminalHandoffs().isEmpty)
    let names = try FileManager.default.contentsOfDirectory(atPath: logs.directory.path)
    let retired = try #require(names.first { $0.hasPrefix(".retired-") })
    #expect(chmod(logs.directory.appendingPathComponent(retired).path, 0o700) == 0)
    _ = try logs.terminalHandoffs()
    #expect(!(try FileManager.default.contentsOfDirectory(atPath: logs.directory.path)).contains(retired))
}

@Test func failedPendingSyncNeverPublishesPartialRecord() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-pending-sync-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TerminalHandoffStore(directory: root)
    #expect(throws: (any Error).self) {
        try store.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic"), syncPending: { _ in throw POSIXError(.EIO) })
    }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("pending.json").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    var calls = 0
    #expect(throws: (any Error).self) {
        try store.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic"), syncPending: nil, writePending: { fd, bytes, count in
            calls += 1
            if calls == 1 { return Darwin.write(fd, bytes, min(count, 1)) }
            errno = EIO; return -1
        })
    }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("pending.json").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func terminalCaskManifestAndStatusBoundaries() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-extension-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try TerminalCaskFixture(root: root)
    let logs = UpgradeLogStore(home: root), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let manifest = fixture.manifest(log: log)
    let sample = fixture.context.sample(root: root, applications: root.appendingPathComponent("Applications"), options: "", launching: true)
    let skip = try #require(fixture.context.skip(sample))
    let command = fixture.context.command(sample, sample)
    let changed = root.appendingPathComponent("Caskroom/synthetic-app/.metadata/1/0002")
    try FileManager.default.moveItem(at: changed.deletingLastPathComponent().appendingPathComponent("0001"), to: changed)
    for launching in [true, false] {
        let replaced = fixture.context.sample(root: root, applications: root.appendingPathComponent("Applications"), options: "", launching: launching)
        #expect(replaced.valid == !launching)
    }
    func modified(_ args: [[String]], _ contexts: [TerminalCaskContext?]?) -> TerminalManifest {
        TerminalManifest(executable: manifest.executable, prefix: root.path, systemConfig: manifest.systemConfig, log: log.path,
                         arguments: args, contexts: contexts)
    }
    let repair = fixture.context.reinstallArguments
    // This receipt trails the target. Even a matching name cannot authorize repair.
    #expect(throws: (any Error).self) { try store.writeManifest(modified([repair], manifest.contexts)) }
    #expect(throws: (any Error).self) { try store.writeManifest(modified([repair], nil)) }
    #expect(throws: (any Error).self) { try store.writeManifest(modified(manifest.arguments, [])) }
    for args in [["upgrade", "--yes", "--formula", "synthetic-app"], ["upgrade", "--yes", "--cask", "synthetic-other"]] {
        #expect(throws: (any Error).self) { try store.writeManifest(modified([args], manifest.contexts)) }
    }
    let encoded = try JSONEncoder().encode(manifest)
    for key in ["timestamp", "managed", "filename", "app", "targetVersion"] {
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var contexts = try #require(json["contexts"] as? [[String: Any]])
        contexts[0][key] = "../synthetic.app"
        json["contexts"] = contexts
        let malformed = try JSONDecoder().decode(TerminalManifest.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: (any Error).self) { try store.writeManifest(malformed) }
    }
    let base = modified(manifest.arguments, nil)
    let limit = 1_048_576 - (try JSONEncoder().encode(base)).count
    func padded(_ n: Int) -> TerminalManifest {
        fixture.manifest(log: log, executable: manifest.executable + String(repeating: "x", count: n))
    }
    #expect(throws: (any Error).self) { try store.writeManifest(padded(limit + 1)) }
    try store.writeManifest(padded(limit))
    #expect(try store.readManifest().contexts == nil)
    #expect(throws: (any Error).self) { try store.appendStatus(.skipped(index: 0), evidence: skip) }
    let extended = try logs.createTerminalHandoff()
    try extended.writeManifest(manifest)
    #expect(throws: (any Error).self) { try extended.appendStatus(.skipped(index: 0)) }
    #expect(throws: (any Error).self) { try extended.appendStatus(.skipped(index: 0), evidence: command) }
    #expect(throws: (any Error).self) { try extended.appendStatus(.skipped(index: 0), evidence: skip, syncSnapshot: { _ in throw POSIXError(.EIO) }) }
    #expect(try extended.status().isEmpty)
    let invalid = CaskStep(listing: skip.listing, before: .init(managed: .verified(version: "3"), app: sample.app, valid: true), after: nil, skipped: true)
    #expect(throws: (any Error).self) { try extended.appendStatus(.skipped(index: 0), evidence: invalid) }
    var conflicting = sample
    conflicting.identifierOnly = "example.other"
    #expect(throws: (any Error).self) { try extended.appendStatus(.skipped(index: 0), evidence: fixture.context.skip(conflicting)) }
    try extended.appendStatus(.skipped(index: 0), evidence: skip)
    #expect(throws: (any Error).self) { try extended.appendStatus(.skipped(index: 1), evidence: skip) }
    let legacy = try logs.createTerminalHandoff()
    try legacy.writeManifest(manifest)
    try legacy.appendStatus(.started(index: 0, pid: 12, seconds: 101, micros: 4))
    let exit = TerminalStatusRecord.exited(index: 0, code: 0, from: 0, to: 0)
    #expect(throws: (any Error).self) { try legacy.appendStatus(.skipped(index: 0), evidence: skip) }
    #expect(throws: (any Error).self) { try legacy.appendStatus(exit, evidence: skip) }
    #expect(throws: (any Error).self) { try legacy.appendStatus(exit, evidence: command, syncSnapshot: { _ in throw POSIXError(.EIO) }) }
    try legacy.appendStatus(exit)
    #expect(try legacy.status().last == exit)
    let status = extended.directory.appendingPathComponent("status.jsonl")
    let data = try Data(contentsOf: status)
    try data.dropLast(2).write(to: status)
    #expect(try extended.status().isEmpty)
    try (data.dropLast(2) + Data([10])).write(to: status)
    #expect(throws: (any Error).self) { try extended.status() }
}
