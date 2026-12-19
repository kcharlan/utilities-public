import Darwin
import Foundation
import Testing

@Test func terminalNoticePreservesFullDisplayBuffer() {
    let original = Data(repeating: 0x1b, count: 65_536)
    var queue = original
    enqueueTerminalNotice("synthetic ownership denial", into: &queue)
    #expect(queue.prefix(original.count) == original)
    #expect(queue.count <= 65_536 + 4096)
    #expect(String(decoding: queue.suffix(from: original.count), as: UTF8.self).contains("synthetic ownership denial"))
}
import BrewVersionPTY
@testable import BrewVersionCore
@testable import BrewVersionTerminal

/// Reads what remains on a PTY master after its helper exited, until `read` returns 0 or an error.
func drainPTY(_ master: Int32, into output: inout Data) {
    while true {
        var pollfdValue = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pollfdValue, 1, 1000)
        if ready < 0 && errno == EINTR { continue }
        if ready <= 0 { return }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = read(master, &bytes, bytes.count)
        if n > 0 { output.append(contentsOf: bytes.prefix(n)) } else if n == 0 || errno != EINTR { return }
    }
}

/// Terminal text as the helper wrote it: CRLF as LF and no trailing whitespace.
func normalizedPTYText(_ output: Data) -> String {
    var text = String(decoding: output, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
    while let last = text.last, last.isWhitespace { text.removeLast() }
    return text
}

func runBlockingPTY<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
}

func terminalFixture_terminalChildWaitsForReleaseBeforeExecuting() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-pty-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("marker")
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf synthetic > \"$1\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(script.path), strdup(marker.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in
        bv_pty_spawn(script.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid)
    } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    #expect(fcntl(master, F_GETFD) & FD_CLOEXEC != 0)
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    let identity = try OwnedBrewRunner.captureOwnedLeader(pid)
    #expect(getsid(pid) == pid)
    #expect(!(try OwnedBrewRunner.ownedGroupSettled(leader: identity)))
    #expect(write(release, &byte, 1) == 1)
    let deadline = Date().addingTimeInterval(5)
    while try !OwnedBrewRunner.ownedGroupSettled(leader: identity), Date() < deadline { usleep(10000) }
    #expect(try OwnedBrewRunner.ownedGroupSettled(leader: identity))
    var status: Int32 = 0
    #expect(waitpid(pid, &status, 0) == pid)
    #expect(try String(contentsOf: marker, encoding: .utf8) == "synthetic")
}

func terminalFixture_terminalChildReportsExecFailureAfterRelease() throws {
    let args: [UnsafeMutablePointer<CChar>?] = [strdup("/synthetic-nonexistent-brew"), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [nil]
    defer { args.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in
        bv_pty_spawn("/synthetic-nonexistent-brew", UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid)
    } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1)
    #expect(write(release, &byte, 1) == 1)
    var reported: Int32 = 0
    #expect(read(failure, &reported, MemoryLayout<Int32>.size) == MemoryLayout<Int32>.size)
    #expect(reported == ENOENT)
    var status: Int32 = 0
    #expect(waitpid(pid, &status, 0) == pid)
}

func terminalFixture_terminalHelperRunsEverySyntheticCommandAndRecordsOutput() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("""
    #!/bin/sh
    printf 'synthetic: %s\n' "$4"
    if [ "$4" = synthetic-a ]; then
        printf '{"createdAt":0,"boot":"%s"}' "$SYNTHETIC_BOOT" > "$SYNTHETIC_PENDING"
        exit 7
    fi
    """.utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let manifest = TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-a"], ["upgrade", "--yes", "--cask", "synthetic-b"]])
    try store.writeManifest(manifest)
    let boot = try TerminalProcessProbe.bootSession()
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: boot))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("SYNTHETIC_BOOT=\(boot)"), strdup("SYNTHETIC_PENDING=\(store.directory.appendingPathComponent("pending.json").path)"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in
        bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid)
    } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1)
    #expect(write(release, &byte, 1) == 1)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    var kept = Data(), status: Int32 = 0, reaped: pid_t = 0
    let deadline = Date().addingTimeInterval(8)
    while reaped == 0 && Date() < deadline {
        var bytes = [UInt8](repeating: 0, count: 4096); let n = read(master, &bytes, bytes.count)
        if n > 0 { kept.append(contentsOf: bytes.prefix(n)) }
        reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 && n <= 0 { usleep(10000) }
    }
    if reaped == 0 { kill(pid, SIGKILL); _ = waitpid(pid, &status, 0) }
    #expect(reaped == pid)
    #expect(status == 0)
    drainPTY(master, into: &kept)
    #expect(normalizedPTYText(kept).hasSuffix("\nBrew Version: commands finished. Checking results…"))
    let records = try store.status()
    #expect(records.count == 5)
    if case .exited(let index, let code, _, _) = records.dropFirst().first { #expect(index == 0 && code == 7) }
    else { Issue.record("Missing first step exit") }
    #expect(records.last == .completed)
    let transcript = try logs.displayText(at: log)
    #expect(transcript.contains("synthetic: synthetic-a"))
    #expect(transcript.contains("synthetic: synthetic-b"))
    #expect(!transcript.contains("You can close this window"))
    let statusText = String(decoding: try Data(contentsOf: store.directory.appendingPathComponent("status.jsonl")), as: UTF8.self)
    #expect(!statusText.contains("You can close this window"))
}

func terminalFixture_terminalInteractivePromptDoesNotRecordHiddenInputAndForwardsResize() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-prompt-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\n/bin/stty -echo\nprintf 'synthetic-prompt:'\nIFS= read -r answer\n/bin/stty echo\nprintf '\\nsynthetic-size:'\n/bin/stty size\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--cask", "synthetic-app"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1)
    #expect(write(release, &byte, 1) == 1)
    let flags = fcntl(master, F_GETFL); _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
    var output = Data(), sawPrompt = false, status: Int32 = 0, reaped: pid_t = 0
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline && !sawPrompt {
        var bytes = [UInt8](repeating: 0, count: 4096); let n = read(master, &bytes, bytes.count)
        if n > 0 { output.append(contentsOf: bytes.prefix(n)); sawPrompt = String(decoding: output, as: UTF8.self).contains("synthetic-prompt:") }
        else { usleep(10000) }
    }
    #expect(sawPrompt)
    var size = winsize(ws_row: 42, ws_col: 91, ws_xpixel: 0, ws_ypixel: 0)
    #expect(ioctl(master, TIOCSWINSZ, &size) == 0)
    usleep(350000)
    let secret = "synthetic-password-never-recorded"
    let input = Data((secret + "\n").utf8)
    _ = input.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
    while reaped == 0 && Date() < deadline { reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(10000) } }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    #expect(reaped == pid && status == 0)
    let transcript = try logs.displayText(at: log)
    #expect(transcript.contains("synthetic-prompt:"))
    #expect(transcript.contains("synthetic-size:42 91"))
    #expect(!transcript.contains(secret))
}

func terminalFixture_terminalInterruptEscalatesAndStopsRemainingCommands() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-interrupt-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("unexpected-second")
    let script = """
    #!/bin/sh
    if [ "$4" = synthetic-second ]; then printf unexpected > "$SYNTHETIC_MARKER"; exit 0; fi
    trap 'exit 130' INT
    /bin/sh -c 'trap "" INT TERM HUP; printf synthetic-descendant-ready; i=0; while [ "$i" -lt 25 ]; do sleep 1; i=$((i+1)); done' &
    wait
    """
    try Data(script.utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-first"], ["upgrade", "--yes", "--formula", "synthetic-second"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("SYNTHETIC_MARKER=\(marker.path)"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    let flags = fcntl(master, F_GETFL); _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
    var output = Data(), started = false
    let readyDeadline = Date().addingTimeInterval(5)
    while Date() < readyDeadline && !started {
        var bytes = [UInt8](repeating: 0, count: 4096); let n = read(master, &bytes, bytes.count)
        if n > 0 { output.append(contentsOf: bytes.prefix(n)); started = String(decoding: output, as: UTF8.self).contains("synthetic-descendant-ready") }
        else { usleep(10000) }
    }
    #expect(started)
    let interruptedAt = Date(); byte = 3; #expect(write(master, &byte, 1) == 1)
    var status: Int32 = 0, reaped: pid_t = 0
    let deadline = Date().addingTimeInterval(30)
    while reaped == 0 && Date() < deadline {
        var bytes = [UInt8](repeating: 0, count: 4096); let n = read(master, &bytes, bytes.count)
        if n > 0 { output.append(contentsOf: bytes.prefix(n)) }
        reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(20000) }
    }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    drainPTY(master, into: &output)
    #expect(reaped == pid && status == 0)
    #expect(Date().timeIntervalSince(interruptedAt) >= 15 && Date().timeIntervalSince(interruptedAt) < 22)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    let records = try store.status()
    #expect(normalizedPTYText(output).hasSuffix("\nBrew Version: upgrade run stopped. You can close this window."))
    #expect(records.last == .stopped)
    #expect(records.filter { if case .started = $0 { return true }; return false }.count == 1)
}

func terminalFixture_terminalRecoveryObservesSurvivingGroupWithoutSignalling() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-recovered-group-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-child"), marker = root.appendingPathComponent("finished")
    try Data("#!/bin/sh\nsleep 2\nprintf synthetic > \"$1\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let store = TerminalHandoffStore(directory: root), boot = try TerminalProcessProbe.bootSession(), now = Date()
    try store.writeManifest(TerminalManifest(executable: script.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: root.appendingPathComponent("log").path, arguments: [["upgrade", "--yes", "--formula", "synthetic-a"]]))
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    let current = try TerminalProcessProbe.current()
    #expect(try store.resolve(.helper(pid: current.pid, seconds: current.seconds + 1, micros: current.micros), at: now, boot: boot))
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(script.path), strdup(marker.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(script.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure); _ = waitpid(pid, nil, 0) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1)
    let child = try OwnedBrewRunner.captureOwnedLeader(pid)
    try store.appendStatus(.started(index: 0, pid: child.pid, seconds: child.seconds, micros: child.micros))
    #expect(write(release, &byte, 1) == 1)
    #expect(try store.observe(at: now, boot: boot) == .busy)
    let deadline = Date().addingTimeInterval(8)
    while Date() < deadline { if try OwnedBrewRunner.ownedGroupSettled(leader: child) { break }; usleep(10000) }
    #expect(try OwnedBrewRunner.ownedGroupSettled(leader: child))
    #expect(try String(contentsOf: marker, encoding: .utf8) == "synthetic")
    #expect(try store.observe(at: now, boot: boot) == .incomplete)
}

func terminalFixture_terminalExecFailureHasNoInventedExitAndContinuesQueue() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-exec-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf 'synthetic-first\\n'\n/bin/rm -- \"$0\"\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let command = ["upgrade", "--yes", "--formula", "synthetic-a"]
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [command, command, command]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    var status: Int32 = 0, reaped: pid_t = 0
    let deadline = Date().addingTimeInterval(10)
    while reaped == 0 && Date() < deadline { reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(10000) } }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    #expect(reaped == pid && status == 0)
    let records = try store.status()
    #expect(records.count == 7 && records.last == .completed)
    if records.count == 7 {
        if case .launchFailed(let index, let reason, _, _) = records[3] { #expect(index == 1 && !reason.isEmpty) } else { Issue.record("Missing launch failure for second step") }
        if case .launchFailed(let index, let reason, _, _) = records[5] { #expect(index == 2 && !reason.isEmpty) } else { Issue.record("Queue did not continue after launch failure") }
    }
}

func terminalFixture_terminalRejectsChangedBootstrapAndStopsAfterTranscriptFailure() throws {
    for mode in ["config", "log", "status"] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-failure-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let brew = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("second")
        let script = """
        #!/bin/sh
        if [ "$4" = synthetic-second ]; then printf unexpected > "$SYNTHETIC_MARKER"; exit 0; fi
        if [ "$SYNTHETIC_MODE" = config ]; then
          /bin/mkdir -p "$XDG_CONFIG_HOME/homebrew"
          printf 'HOMEBREW_NO_AUTO_UPDATE=\\n' > "$XDG_CONFIG_HOME/homebrew/brew.env"
          printf 'synthetic-first\\n'
        elif [ "$SYNTHETIC_MODE" = log ]; then
          /bin/chmod 400 "$SYNTHETIC_LOG"
          printf 'synthetic-output-after-denial\\n'
          sleep 2
        else
          /bin/chmod 400 "$SYNTHETIC_STATUS"
          printf 'synthetic-output-before-status-denial\\n'
        fi
        """
        try Data(script.utf8).write(to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
        let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
        try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-first"], ["upgrade", "--yes", "--formula", "synthetic-second"]]))
        try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
        let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
        let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
        let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("XDG_CONFIG_HOME=\(root.appendingPathComponent("terminal-config").path)"), strdup("SYNTHETIC_MODE=\(mode)"), strdup("SYNTHETIC_LOG=\(log.path)"), strdup("SYNTHETIC_STATUS=\(store.directory.appendingPathComponent("status.jsonl").path)"), strdup("SYNTHETIC_MARKER=\(marker.path)"), nil]
        defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
        var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
        let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
        #expect(result == 0)
        guard result == 0 else { continue }
        defer { close(master); close(ready); close(release); close(failure) }
        var byte: UInt8 = 0
        #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        var kept = Data(), status: Int32 = 0, reaped: pid_t = 0
        let deadline = Date().addingTimeInterval(10)
        while reaped == 0 && Date() < deadline {
            var bytes = [UInt8](repeating: 0, count: 4096); let n = read(master, &bytes, bytes.count)
            if n > 0 { kept.append(contentsOf: bytes.prefix(n)) }
            reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 && n <= 0 { usleep(10000) }
        }
        if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
        #expect(reaped == pid && status != 0)
        drainPTY(master, into: &kept)
        if mode == "log" {
            #expect(((status >> 8) & 0xff) == 1)
            #expect(normalizedPTYText(kept).contains("You can close this window."))
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(FileManager.default.fileExists(atPath: log.path))
        if mode == "status" {
            #expect(throws: (any Error).self) { try store.status() }
        } else {
            let records = try store.status()
            if case .problem = records.last {} else { Issue.record("Expected recorded problem for \(mode)") }
            #expect(records.filter { if case .started = $0 { return true }; return false }.count == 1)
        }
    }
}

func terminalFixture_terminalBoundarySyncFailureRecordsProblemAndStopsQueue() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-boundary-sync-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let manifest = TerminalManifest(executable: "/synthetic/brew", prefix: "/synthetic", systemConfig: "/synthetic/env", log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-first"], ["upgrade", "--yes", "--formula", "synthetic-second"]])
    var failingLogs = logs
    failingLogs.synchronize = { _ in throw OwnedBrewError("synthetic sync failure") }
    var started: [Int] = []
    #expect(throws: (any Error).self) {
        try runTerminalQueue(manifest: manifest, store: store, cancelled: { false }, step: { index, _ in
            started.append(index)
            try store.appendStatus(.started(index: index, pid: 12, seconds: 123, micros: 4))
            _ = try logs.append(Data("synthetic partial output".utf8), to: log)
            try commitTerminalStep(index: index, code: 0, launchFailure: nil, outputStart: 0, outputEnd: 24, logs: failingLogs, log: log, store: store)
            return false
        })
    }
    #expect(started == [0])
    #expect(try logs.displayText(at: log).contains("synthetic partial output"))
    let records = try store.status()
    if case .problem(let problem) = records.last { #expect(problem.contains("synthetic sync failure")) } else { Issue.record("Missing sync failure") }
    #expect(records.count == 2)
}

@Test func terminalReadyDelayDoesNotPublishChildPrematurely() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-delayed-ready-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let arguments = ["upgrade", "--yes", "--formula", "synthetic-a"]
    let manifest = TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [arguments])
    let boot = try TerminalProcessProbe.bootSession(), own = try TerminalProcessProbe.current(), now = Date()
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    #expect(try store.resolve(.helper(pid: own.pid, seconds: own.seconds, micros: own.micros), at: now, boot: boot))
    let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let task = Task {
        try await runBlockingPTY {
            try runStep(0, args: arguments, manifest: manifest, store: store, logs: logs, log: log, inheritedEnvironment: ["HOME": root.path, "PATH": "/usr/bin:/bin"], readyWait: { fd in
                entered.signal(); release.wait()
                var byte: UInt8 = 0
                guard read(fd, &byte, 1) == 1 else { throw POSIXError(.EIO) }
                return Data()
            })
        }
    }
    let arrived = await withCheckedContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(returning: entered.wait(timeout: .now() + 5) == .success) }
    }
    #expect(arrived)
    #expect(try store.status().isEmpty)
    #expect(try logs.displayText(at: log).isEmpty)
    release.signal()
    _ = try await task.value
}
func terminalFixture_terminalForwardsLargeInputThroughBackpressure() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-input-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew"), received = root.appendingPathComponent("received")
    try Data("#!/bin/sh\n/bin/stty raw -echo\nprintf ready-for-synthetic-input\n/bin/dd bs=1 count=70000 of=\"$SYNTHETIC_RECEIVED\" 2>/dev/null\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-input"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("SYNTHETIC_RECEIVED=\(received.path)"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    let flags = fcntl(master, F_GETFL); _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
    var output = Data(), announced = false, sent = 0, status: Int32 = 0, reaped: pid_t = 0
    let payload = Data(repeating: 65, count: 70_000), deadline = Date().addingTimeInterval(15)
    while Date() < deadline && reaped == 0 {
        var bytes = [UInt8](repeating: 0, count: 4096); let n = read(master, &bytes, bytes.count)
        if n > 0 { output.append(contentsOf: bytes.prefix(n)); announced = String(decoding: output, as: UTF8.self).contains("ready-for-synthetic-input") }
        if announced && sent < payload.count {
            let n = payload.withUnsafeBytes { Darwin.write(master, $0.baseAddress!.advanced(by: sent), payload.count - sent) }
            if n > 0 { sent += n }
        }
        reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(1000) }
    }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    #expect(reaped == pid && status == 0)
    #expect(sent == payload.count)
    #expect(try Data(contentsOf: received) == payload)
    #expect(!(try logs.displayText(at: log)).contains(String(repeating: "A", count: 100)))
}

@Test func terminalChildWaitsForReleaseBeforeExecuting() async throws { try await runBlockingPTY { try terminalFixture_terminalChildWaitsForReleaseBeforeExecuting() } }
@Test func terminalChildReportsExecFailureAfterRelease() async throws { try await runBlockingPTY { try terminalFixture_terminalChildReportsExecFailureAfterRelease() } }
@Test func terminalHelperRunsEverySyntheticCommandAndRecordsOutput() async throws { try await runBlockingPTY { try terminalFixture_terminalHelperRunsEverySyntheticCommandAndRecordsOutput() } }
@Test func terminalInteractivePromptDoesNotRecordHiddenInputAndForwardsResize() async throws { try await runBlockingPTY { try terminalFixture_terminalInteractivePromptDoesNotRecordHiddenInputAndForwardsResize() } }
@Test func terminalInterruptEscalatesAndStopsRemainingCommands() async throws { try await runBlockingPTY { try terminalFixture_terminalInterruptEscalatesAndStopsRemainingCommands() } }
@Test func terminalRecoveryObservesSurvivingGroupWithoutSignalling() async throws { try await runBlockingPTY { try terminalFixture_terminalRecoveryObservesSurvivingGroupWithoutSignalling() } }
@Test func terminalExecFailureHasNoInventedExitAndContinuesQueue() async throws { try await runBlockingPTY { try terminalFixture_terminalExecFailureHasNoInventedExitAndContinuesQueue() } }
@Test func terminalRejectsChangedBootstrapAndStopsAfterTranscriptFailure() async throws { try await runBlockingPTY { try terminalFixture_terminalRejectsChangedBootstrapAndStopsAfterTranscriptFailure() } }
@Test func terminalBoundarySyncFailureRecordsProblemAndStopsQueue() async throws { try await runBlockingPTY { try terminalFixture_terminalBoundarySyncFailureRecordsProblemAndStopsQueue() } }
@Test func terminalForwardsLargeInputThroughBackpressure() async throws { try await runBlockingPTY { try terminalFixture_terminalForwardsLargeInputThroughBackpressure() } }

func terminalFixture_terminalInterruptResponsiveDuringBlockedOutput() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-output-pressure-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("interrupted")
    let source = root.appendingPathComponent("synthetic.c")
    let script = """
    #include <signal.h>
    #include <stdlib.h>
    #include <fcntl.h>
    #include <unistd.h>
    #include <termios.h>
    static const char *marker;
    static void stop(int unused) {
      int fd = open(marker, O_WRONLY | O_CREAT | O_TRUNC, 0600);
      if (fd >= 0) { write(fd, "synthetic", 9); close(fd); }
      _exit(130);
    }
    int main(void) {
      marker = getenv("SYNTHETIC_MARKER");
      struct sigaction action = {0}; action.sa_handler = stop; sigemptyset(&action.sa_mask);
      sigaction(SIGINT, &action, 0);
      static const char output[] = "synthetic-output-filling-the-terminal-buffer\\n";
      for (;;) write(1, output, sizeof(output) - 1);
    }
    """
    try Data(script.utf8).write(to: source)
    let compiler = Process(); compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang"); compiler.arguments = [source.path, "-o", brew.path]
    try compiler.run(); compiler.waitUntilExit(); #expect(compiler.terminationStatus == 0)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-output"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("SYNTHETIC_MARKER=\(marker.path)"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    let flags = fcntl(master, F_GETFL); _ = fcntl(master, F_SETFL, flags | O_NONBLOCK)
    let readyDeadline = Date().addingTimeInterval(5)
    while Date() < readyDeadline { if try !store.status().isEmpty { break }; usleep(10000) }
    var outputStarted = false
    while Date() < readyDeadline {
        let size = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int) ?? 0
        if size > 65_536 { outputStarted = true; break }
        usleep(10000)
    }
    #expect(outputStarted)
    usleep(300000)
    byte = 3; #expect(write(master, &byte, 1) == 1)
    let interruptDeadline = Date().addingTimeInterval(3)
    while Date() < interruptDeadline && !FileManager.default.fileExists(atPath: marker.path) { usleep(10000) }
    let responsive = FileManager.default.fileExists(atPath: marker.path)
    let beforeDrain = try store.status()
    #expect(!beforeDrain.contains { record in
        switch record { case .completed, .stopped, .problem: return true; default: return false }
    })
    var status: Int32 = 0, reaped: pid_t = 0
    let deadline = Date().addingTimeInterval(20)
    while Date() < deadline && reaped == 0 {
        var bytes = [UInt8](repeating: 0, count: 16384); _ = read(master, &bytes, bytes.count)
        reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(1000) }
    }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    #expect(responsive)
    #expect(reaped == pid && status == 0)
}
@Test func terminalInterruptResponsiveDuringBlockedOutput() async throws { try await runBlockingPTY { try terminalFixture_terminalInterruptResponsiveDuringBlockedOutput() } }

func terminalFixture_terminalRecoveryAfterActualHelperDeath() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-helper-death-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew"), started = root.appendingPathComponent("started"), finished = root.appendingPathComponent("finished")
    let script = """
    #!/bin/sh
    trap '' HUP
    printf synthetic > "$SYNTHETIC_STARTED"
    sleep 3
    printf synthetic > "$SYNTHETIC_FINISHED"
    """
    try Data(script.utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff(), boot = try TerminalProcessProbe.bootSession()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-survivor"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: boot))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("SYNTHETIC_STARTED=\(started.path)"), strdup("SYNTHETIC_FINISHED=\(finished.path)"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0, status: Int32 = 0
    #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    let startDeadline = Date().addingTimeInterval(5)
    while Date() < startDeadline && !FileManager.default.fileExists(atPath: started.path) { usleep(10000) }
    #expect(FileManager.default.fileExists(atPath: started.path))
    // This PID was returned by the test's own forkpty call, never by a sidecar.
    #expect(kill(pid, SIGKILL) == 0)
    #expect(waitpid(pid, &status, 0) == pid)
    defer {
        let cleanupDeadline = Date().addingTimeInterval(5)
        while FileManager.default.fileExists(atPath: started.path), !FileManager.default.fileExists(atPath: finished.path), Date() < cleanupDeadline { usleep(10000) }
    }
    #expect(try store.observe(boot: boot) == .busy)
    let settleDeadline = Date().addingTimeInterval(8)
    var finalState: TerminalHandoffState = .busy
    while Date() < settleDeadline {
        finalState = try store.observe(boot: boot)
        if finalState != .busy { break }
        usleep(20000)
    }
    #expect(finalState == .incomplete)
    #expect(try String(contentsOf: finished, encoding: .utf8) == "synthetic")
}
@Test func terminalRecoveryAfterActualHelperDeath() async throws { try await runBlockingPTY { try terminalFixture_terminalRecoveryAfterActualHelperDeath() } }

func terminalFixture_terminalHangupStillRecordsChildTail() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-hangup-tail-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew")
    let source = root.appendingPathComponent("synthetic.c")
    let script = """
    #include <signal.h>
    #include <unistd.h>
    static void stop(int unused) { static const char tail[] = "synthetic-tail-after-hangup"; write(1, tail, sizeof(tail)-1); _exit(130); }
    int main(void) {
      struct sigaction action = {0}; action.sa_handler = stop; sigemptyset(&action.sa_mask); sigaction(SIGINT, &action, 0);
      signal(SIGHUP, SIG_IGN);
      static const char output[] = "synthetic-output-before-hangup\\n";
      for (;;) write(1, output, sizeof(output)-1);
    }
    """
    try Data(script.utf8).write(to: source)
    let compiler = Process(); compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang"); compiler.arguments = [source.path, "-o", brew.path]
    try compiler.run(); compiler.waitUntilExit(); #expect(compiler.terminationStatus == 0)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-hangup"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0)
    guard result == 0 else { return }
    defer { if master >= 0 { close(master) }; close(ready); close(release); close(failure) }
    var byte: UInt8 = 0
    #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    var sawReady = false
    let readyDeadline = Date().addingTimeInterval(5)
    while Date() < readyDeadline && !sawReady {
        let size = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int) ?? 0
        if size > 65_536 { sawReady = true } else { usleep(10000) }
    }
    #expect(sawReady)
    close(master); master = -1
    var status: Int32 = 0, reaped: pid_t = 0
    let deadline = Date().addingTimeInterval(20)
    while reaped == 0 && Date() < deadline { reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(10000) } }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    #expect(reaped == pid)
    #expect(try logs.displayText(at: log).contains("synthetic-tail-after-hangup"))
    #expect(try store.observe(boot: TerminalProcessProbe.bootSession()) == .stopped)
}
@Test func terminalHangupStillRecordsChildTail() async throws { try await runBlockingPTY { try terminalFixture_terminalHangupStillRecordsChildTail() } }

@Test func terminalCancellationDuringPublicationDoesNotReleaseChild() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cancel-publication-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("started"), brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf started > \"$SYNTHETIC_MARKER\"\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let arguments = ["upgrade", "--yes", "--formula", "synthetic-a"]
    let manifest = TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [arguments])
    let boot = try TerminalProcessProbe.bootSession(), own = try TerminalProcessProbe.current(), now = Date()
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    #expect(try store.resolve(.helper(pid: own.pid, seconds: own.seconds, micros: own.micros), at: now, boot: boot))
    final class Flag: @unchecked Sendable { let lock = NSLock(); var value = false }
    let flag = Flag()
    let stopped = try await runBlockingPTY {
        try runStep(0, args: arguments, manifest: manifest, store: store, logs: logs, log: log, inheritedEnvironment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "SYNTHETIC_MARKER": marker.path], readyWait: { fd in
            var byte: UInt8 = 0; guard read(fd, &byte, 1) == 1 else { throw POSIXError(.EIO) }; return Data()
        }, cancellationRequested: { flag.lock.withLock { flag.value } }, afterPublication: { flag.lock.withLock { flag.value = true } })
    }
    #expect(stopped)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    #expect(try store.status().contains(.notReleased(index: 0)))
}

func terminalFixture_terminalControlCBypassesFullInputQueue(useTermination: Bool = false) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-full-input-stop-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appendingPathComponent("home"); try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let brew = root.appendingPathComponent("synthetic-brew"), source = root.appendingPathComponent("synthetic.c"), marker = root.appendingPathComponent("interrupted")
    let script = """
    #include <signal.h>
    #include <stdlib.h>
    #include <fcntl.h>
    #include <unistd.h>
    static const char *marker;
    static void stop(int unused) { int fd = open(marker, O_WRONLY | O_CREAT, 0600); if (fd >= 0) { write(fd, "synthetic", 9); close(fd); } _exit(130); }
    #include <termios.h>
    int main(void) { struct termios tty; tcgetattr(0, &tty); cfmakeraw(&tty); tcsetattr(0, TCSANOW, &tty); marker = getenv("SYNTHETIC_MARKER"); struct sigaction action = {0}; action.sa_handler = stop; sigemptyset(&action.sa_mask); sigaction(SIGINT, &action, 0); write(1, "synthetic-ready", 15); for (int i=0; i<15; ++i) sleep(1); return 0; }
    """
    try Data(script.utf8).write(to: source)
    let compiler = Process(); compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang"); compiler.arguments = [source.path, "-o", brew.path]
    try compiler.run(); compiler.waitUntilExit(); #expect(compiler.terminationStatus == 0)
    let logs = UpgradeLogStore(home: home), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-no-input"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let binary = Bundle.module.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BrewVersionTerminal")
    let args: [UnsafeMutablePointer<CChar>?] = [strdup(binary.path), strdup(store.directory.path), nil]
    let env: [UnsafeMutablePointer<CChar>?] = [strdup("HOME=\(home.path)"), strdup("PATH=/usr/bin:/bin"), strdup("SYNTHETIC_MARKER=\(marker.path)"), nil]
    defer { args.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, failure: Int32 = -1, pid: pid_t = 0
    let result = args.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in bv_pty_spawn(binary.path, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &failure, &pid) } }
    #expect(result == 0); guard result == 0 else { return }
    defer { close(master); close(ready); close(release); close(failure) }
    var byte: UInt8 = 0; #expect(read(ready, &byte, 1) == 1); #expect(write(release, &byte, 1) == 1)
    _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
    var output = Data(), sawReady = false
    let readyDeadline = Date().addingTimeInterval(5)
    while Date() < readyDeadline && !sawReady {
        var bytes = [UInt8](repeating: 0, count: 1024); let n = read(master, &bytes, bytes.count)
        if n > 0 { output.append(contentsOf: bytes.prefix(n)); sawReady = String(decoding: output, as: UTF8.self).contains("synthetic-ready") } else { usleep(10000) }
    }
    #expect(sawReady)
    let payload = Data(repeating: 65, count: 67_000), fillDeadline = Date().addingTimeInterval(5)
    var sent = 0
    while Date() < fillDeadline && sent < payload.count {
        let n = payload.withUnsafeBytes { Darwin.write(master, $0.baseAddress!.advanced(by: sent), $0.count - sent) }
        if n > 0 { sent += n } else if errno == EAGAIN { usleep(1000) } else if errno != EINTR { break }
    }
    #expect(sent == payload.count)
    usleep(300000)
    byte = 3
    let interruptDeadline = Date().addingTimeInterval(3)
    var sentInterrupt = useTermination && kill(pid, SIGTERM) == 0
    while !useTermination && Date() < interruptDeadline && !sentInterrupt {
        if write(master, &byte, 1) == 1 { sentInterrupt = true } else { usleep(1000) }
    }
    while Date() < interruptDeadline && !FileManager.default.fileExists(atPath: marker.path) { usleep(10000) }
    let responsive = FileManager.default.fileExists(atPath: marker.path)
    if !responsive { kill(pid, SIGTERM) }
    var status: Int32 = 0, reaped: pid_t = 0
    let exitDeadline = Date().addingTimeInterval(20)
    while reaped == 0 && Date() < exitDeadline {
        var discard = [UInt8](repeating: 0, count: 4096); _ = read(master, &discard, discard.count)
        reaped = waitpid(pid, &status, WNOHANG); if reaped == 0 { usleep(10000) }
    }
    if reaped == 0 { kill(pid, SIGTERM); _ = waitpid(pid, &status, 0) }
    #expect(reaped == pid)
    #expect(sentInterrupt && responsive)
}
@Test func terminalControlCBypassesFullInputQueue() async throws { try await runBlockingPTY { try terminalFixture_terminalControlCBypassesFullInputQueue() } }
@Test func terminalTerminationBypassesFullInputQueue() async throws { try await runBlockingPTY { try terminalFixture_terminalControlCBypassesFullInputQueue(useTermination: true) } }

@Test func terminalPublishesOwnershipDenialBeforeChildSettles() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-denied-busy-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    let release = root.appendingPathComponent("synthetic-release")
    try Data("#!/bin/sh\nwhile [ ! -e \"$HOME/synthetic-release\" ]; do sleep 0.05; done\nprintf synthetic-tail-after-denial\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let arguments = ["upgrade", "--yes", "--formula", "synthetic-a"]
    let manifest = TerminalManifest(executable: brew.path, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path, arguments: [arguments])
    try store.writeManifest(manifest)
    let boot = try TerminalProcessProbe.bootSession(), own = try TerminalProcessProbe.current(), now = Date()
    try store.publish(TerminalHandoffPending(createdAt: now, boot: boot))
    #expect(try store.resolve(.helper(pid: own.pid, seconds: own.seconds, micros: own.micros), at: now, boot: boot))
    final class Once: @unchecked Sendable { let lock = NSLock(); var denied = false }
    let once = Once()
    var display: [Int32] = [0, 0]
    guard pipe(&display) == 0 else { throw POSIXError(.EIO) }
    defer { close(display[0]); close(display[1]) }
    _ = fcntl(display[0], F_SETFL, O_NONBLOCK)
    let displayWrite = display[1]
    let task = Task {
        try await runBlockingPTY {
            var operations = TerminalStepOperations()
            operations.monitor.probe = { leader in
                let first = once.lock.withLock { if once.denied { return false }; once.denied = true; return true }
                if first { throw OwnedBrewError("synthetic inspection denied") }
                return try OwnedBrewRunner.probe(leader)
            }
            let input = Pipe()
            defer { try? input.fileHandleForWriting.close() }
            return try runStep(0, args: arguments, manifest: manifest, store: store, logs: logs, log: log, inheritedEnvironment: ["HOME": root.path, "PATH": "/usr/bin:/bin"], operations: operations, displayFD: displayWrite, inputFD: input.fileHandleForReading.fileDescriptor)
        }
    }
    var notice = false
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline && !notice {
        notice = (try store.status()).contains { if case .notice = $0 { return true }; return false }
        if !notice { try await Task.sleep(for: .milliseconds(10)) }
    }
    #expect(notice)
    #expect(try store.observe(boot: boot) == .busy)
    var output = Data()
    let outputDeadline = Date().addingTimeInterval(5)
    while Date() < outputDeadline && !String(decoding: output, as: UTF8.self).contains("synthetic inspection denied") {
        var bytes = [UInt8](repeating: 0, count: 1024)
        let count = read(display[0], &bytes, bytes.count)
        if count > 0 { output.append(contentsOf: bytes.prefix(count)) }
        else { try await Task.sleep(for: .milliseconds(10)) }
    }
    #expect(String(decoding: output, as: UTF8.self).contains("synthetic inspection denied"))
    try Data().write(to: release)
    do { _ = try await task.value; Issue.record("Expected inspection denial") } catch {}
    #expect(try logs.displayText(at: log).contains("synthetic-tail-after-denial"))
    #expect(try store.status().contains { if case .exited(index: 0, code: 0, from: _, to: _) = $0 { true } else { false } })
    #expect(try logs.displayText(at: log).contains("[monitor fatal category=leader "))
}

private enum MonitorCase: String, CaseIterable, Codable {
    case recovered, denied, refusedNotice, recording, append, sync, closing, collection, deniedCollection, stop, signal
    case delayedStop
    var controlC: Bool { self == .stop || self == .signal }
    var cancelling: Bool { controlC || self == .delayedStop }
    var collectFails: Bool { self == .collection || self == .deniedCollection }
    var deniedProbe: Bool { !cancelling && self != .recovered && self != .collection }
    var expectedError: String? {
        switch self {
        case .recovered, .stop, .delayedStop: nil
        case .collection, .deniedCollection: "Couldn't collect the Terminal child."
        case .signal, .append, .sync, .closing: "synthetic \(rawValue)"
        default: "synthetic inspection"
        }
    }
}

// All callbacks execute synchronously on the isolated PTY thread.
private final class MonitorTrace: @unchecked Sendable {
    var probes = 0, scans = 0, proofs = 0, signals = 0, trailers = 0, syncs = 0
    var exited = false, recordingFailed = false
}

private func monitoredQueue(root: URL, name: String, mode: MonitorCase) throws {
    let logs = UpgradeLogStore(home: root), store = TerminalHandoffStore(logStore: logs, name: name)
    let manifest = try store.readManifest(), log = URL(fileURLWithPath: manifest.log)
    let own = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
    try #require(try store.resolve(.helper(pid: own.pid, seconds: own.seconds, micros: own.micros), at: Date(), boot: boot))
    let input = Pipe(), output = Pipe(), trace = MonitorTrace()
    defer { try? input.fileHandleForWriting.close() }
    let gate = root.appendingPathComponent("release")
    var operations = TerminalStepOperations()
    var stopRequested = false, clock: TimeInterval = 0
    if mode == .delayedStop {
        operations.uptime = {
            // Simulate eleven seconds of PTY service between observing Stop and scanning.
            defer { if stopRequested { clock = 11 } }
            return clock
        }
    }
    operations.monitor.probe = { leader in
        trace.probes += 1
        trace.exited = try OwnedBrewRunner.probe(leader)
        if trace.probes == 1 {
            #expect(!trace.exited)
            #expect(try store.observe(boot: boot) == .busy)
            if mode.deniedProbe { throw OwnedBrewError("synthetic inspection") }
        }
        if mode.controlC && trace.scans == 0 && FileManager.default.fileExists(atPath: root.appendingPathComponent("ready").path) {
            try input.fileHandleForWriting.write(contentsOf: Data([3]))
        }
        if trace.probes == 3 && !mode.cancelling {
            #expect(trace.scans == 0)
            try Data().write(to: gate)
        }
        return trace.exited
    }
    operations.monitor.scan = { leader in
        trace.scans += 1
        #expect(trace.exited || mode.cancelling || trace.recordingFailed)
        if trace.scans <= 2 && (mode == .recovered || mode.controlC) {
            #expect(trace.proofs == 0 && trace.signals == 0)
            return .inconsistent(pid: 42, group: 43)
        }
        return try OwnedBrewRunner.scan(leader: leader)
    }
    operations.monitor.proof = { leader in
        trace.proofs += 1
        if trace.proofs <= 3 {
            #expect(try store.observe(boot: boot) == .busy)
            #expect(try store.status().filter { if case .started = $0 { true } else { false } }.count == 2)
            return false
        }
        return try OwnedBrewRunner.ownedProof(leader: leader)
    }
    operations.monitor.signal = { members, leader, signal in
        trace.signals += 1
        if mode == .delayedStop {
            #expect(trace.scans == 1 && signal == SIGTERM)
        } else {
            #expect(mode.cancelling && trace.scans >= 3)
        }
        if mode == .signal {
            try Data().write(to: gate)
            throw OwnedBrewError("synthetic signal")
        }
        try OwnedBrewRunner.signalMembers(members, leader: leader, signal: signal)
    }
    if mode.collectFails {
        operations.collect = { pid, status, flags in
            let result = waitpid(pid, status, flags)
            if result != pid { return result }
            errno = ECHILD
            return -1
        }
    }
    operations.append = { logs, bytes, url in
        if String(decoding: bytes, as: UTF8.self).contains("[monitor ") {
            trace.trailers += 1
            if mode == .append { throw OwnedBrewError("synthetic append") }
        } else if mode == .recording {
            trace.recordingFailed = true
            throw OwnedBrewError("synthetic recording")
        }
        return try logs.append(bytes, to: url)
    }
    operations.status = { store, record, evidence in
        if case .notice = record {
            if mode == .refusedNotice { throw OwnedBrewError("synthetic notice") }
        } else {
            #expect(trace.syncs == 1 && trace.proofs > 3)
            if mode == .closing { throw OwnedBrewError("synthetic closing") }
        }
        try store.appendStatus(record, evidence: evidence)
    }
    var middleLogs = logs
    middleLogs.synchronize = { fd in
        trace.syncs += 1
        if mode == .sync { throw OwnedBrewError("synthetic sync") }
        try logs.synchronize(fd)
    }
    do {
        try runTerminalQueue(manifest: manifest, store: store, cancelled: { false }) { index, args in
            if index == 2 {
                #expect(trace.proofs > 3 && trace.syncs == 1)
                #expect(try logs.displayText(at: log).contains("synthetic-tail"))
            }
            return try runStep(index, args: args, manifest: manifest, store: store, logs: index == 1 ? middleLogs : logs,
                               log: log, inheritedEnvironment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
                               cancellationRequested: {
                if index == 1 && mode == .delayedStop {
                    stopRequested = FileManager.default.fileExists(atPath: root.appendingPathComponent("ready").path)
                }
                return stopRequested
            },
                               operations: index == 1 ? operations : .init(), displayFD: output.fileHandleForWriting.fileDescriptor,
                               applications: root.appendingPathComponent("Applications"), inputFD: input.fileHandleForReading.fileDescriptor)
        }
        #expect(mode.expectedError == nil)
    } catch {
        fail(error.localizedDescription)
        #expect(error.localizedDescription == mode.expectedError)
    }
    try output.fileHandleForWriting.close()
    let display = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
    #expect(display.contains("synthetic inspection") == mode.deniedProbe)
    #expect(!display.contains("Couldn't collect"))
    #expect(trace.trailers == ([.recording, .delayedStop].contains(mode) ? 0 : 1))
    #expect(trace.syncs == ([.recording, .append].contains(mode) ? 0 : 1))
    #expect(trace.signals == (mode.cancelling ? 1 : 0))
}

@Test(arguments: MonitorCase.allCases) @MainActor
private func terminalMonitoredQueue(_ mode: MonitorCase) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-monitor-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try TerminalCaskFixture(root: root, current: false)
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data(#"""
    #!/bin/sh
    case "$1" in
      info) echo '{"casks":[{"token":"synthetic-app","full_token":"synthetic-app","tap":"homebrew/cask","auto_updates":true,"version":"2","artifacts":[{"app":["Synthetic.app"]}]}]}' ;;
      upgrade)
        echo "$4" >> "$HOME/launches"
        if [ "$4" = synthetic-app ]; then
          touch "$HOME/ready"
          n=0
          while [ ! -f "$HOME/release" ] && [ "$n" -lt 250 ]; do sleep 0.02; n=$((n+1)); done
          printf synthetic-tail
          exit 7
        fi
        printf "$4" ;;
    esac
    """#.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let logs = UpgradeLogStore(home: root), prefix = HomebrewPrefix(root: root)
    let reader = InstalledReader(prefixes: [prefix], applicationDirectories: [])
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: prefix, logStore: logs, applications: root.appendingPathComponent("Applications"),
                                    environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let name = command.deletingLastPathComponent().lastPathComponent
        let result = try await #require(processExitsWith: .success, observing: [\.standardErrorContent]) { [name = name as String, root = root as URL, mode = mode as MonitorCase] in
            try await runBlockingPTY { try monitoredQueue(root: root, name: name, mode: mode) }
        }
        if let error = mode.expectedError { #expect(String(decoding: result.standardErrorContent, as: UTF8.self).contains(error)) }
    }, observe: { reader.upgradeObservation($0.name, kind: $0.kind, prefix: prefix) })
    func formula(_ name: String) -> UpgradeTarget {
        UpgradeTarget(listing: Listing(name: PackageName(name)!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    }
    let first = formula("synthetic-first"), last = formula("synthetic-last")
    let run = try await upgrader.beginRun(scope: .all, targets: [first, fixture.target, last])
    _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    try await upgrader.terminalProgress(run)
    let store = try #require(logs.terminalHandoffs().first)
    let records = try store.status()
    let launches = try String(contentsOf: root.appendingPathComponent("launches"), encoding: .utf8)
    #expect(launches == "synthetic-first\nsynthetic-app\n" + (mode == .recovered ? "synthetic-last\n" : ""))
    #expect(run.problem == mode.expectedError)
    #expect(records.last == (mode.expectedError.map(TerminalStatusRecord.problem) ?? (mode.cancelling ? .stopped : .completed)))
    #expect(records.filter { if case .notice = $0 { true } else { false } }.count == ((mode.deniedProbe && mode != .refusedNotice) || mode == .signal ? 1 : 0))
    let log = try #require(run.logURL), text = try logs.displayText(at: log)
    let step = try #require(run.steps[fixture.target.id])
    #expect(run.steps[first.id]?.exitCode == 0)
    #expect(run.steps[last.id]?.exitCode == (mode == .recovered ? 0 : nil))
    if mode == .recovered {
        #expect(run.terminalState == .completed)
        #expect(text.contains("discarded=2 recovered=1 max=2 member=42 expected="))
        #expect(text.contains("observed=43 phase=settling]"))
    }
    if mode.collectFails {
        #expect(text.contains("[command failed: Couldn't collect the Terminal child.]"))
        #expect(text.contains(mode == .collection ? "fatal category=collection" : "fatal category=leader"))
        #expect(!text.contains("[exit 7]"))
    }
    if mode.controlC { #expect(text.contains("phase=cancelling]")) }
    if mode == .signal { #expect(text.contains("fatal category=signal")) }
    if mode.collectFails || [.recording, .append, .sync, .closing].contains(mode) {
        #expect(step.started && step.exitCode == nil && step.outputRange == nil)
        #expect(UpgradeOutcome.classify(started: step.started, interrupted: step.interrupted, terminal: true, exitCode: step.exitCode,
                                        diagnostic: step.diagnostic, before: .verified(version: "1"), after: .verified(version: "1")) == .failed("The Terminal run ended early"))
    } else {
        #expect(step.cask?.before.valid == true, "Before: \(String(describing: step.cask?.before)). Transcript: \(text)")
        #expect(step.interrupted == mode.cancelling)
        if mode != .stop && mode != .delayedStop {
            let range = try #require(step.outputRange)
            #expect(step.exitCode == 7)
            #expect(try Data(contentsOf: log).subdata(in: range) == Data("synthetic-tail".utf8))
            #expect(!((step.diagnostic ?? "").contains("[monitor")))
        }
    }
    try await upgrader.finishTerminal(run)
}

enum SyntheticHelperMode: Codable, CaseIterable {
    case ordinary, options, cancelled, unreleased, interrupted, execFailure, appendFailure, syncFailure, inactive
}

// Isolate forkpty from the concurrent suite's open command pipes. The
// helper must reconstruct everything from the same files as a real launch.
func runSyntheticCaskHelper(store: TerminalHandoffStore, root: URL, mode: SyntheticHelperMode = .ordinary, expectRefusal: Bool = false) async throws {
    let name = store.directory.lastPathComponent
    _ = try await #require(processExitsWith: .success) { [name = name as String, root = root as URL, mode = mode as SyntheticHelperMode, expectRefusal = expectRefusal as Bool] in
        let persisted = TerminalHandoffStore(logStore: UpgradeLogStore(home: root), name: name)
        let expectFailure = expectRefusal || [.syncFailure, .appendFailure, .inactive].contains(mode)
        do {
            try runCaskQueue(store: persisted, root: root, mode: mode)
        } catch {
            guard expectFailure else { throw error }
            return
        }
        if expectFailure { throw OwnedBrewError("Expected a synthetic helper failure.") }
    }
}

private func runCaskQueue(store: TerminalHandoffStore, root: URL, mode: SyntheticHelperMode) throws {
    let boot = try TerminalProcessProbe.bootSession(), own = try TerminalProcessProbe.current()
    let identity = OwnedBrewRunner.OwnedProcessIdentity(pid: own.pid, seconds: own.seconds + (mode == .inactive ? 1 : 0), micros: own.micros)
    try #require(try store.resolve(.helper(pid: identity.pid, seconds: identity.seconds, micros: identity.micros), at: Date(), boot: boot))
    let manifest = try store.readManifest(), log = URL(fileURLWithPath: manifest.log)
    var logs = UpgradeLogStore(home: root)
    if mode == .syncFailure { logs.synchronize = { _ in throw POSIXError(.EIO) } }
    if mode == .appendFailure { try FileManager.default.removeItem(at: log) }
    let input = Pipe(), output = try FileHandle(forWritingTo: URL(fileURLWithPath: "/dev/null"))
    defer { try? output.close() }
    defer { try? input.fileHandleForWriting.close() }
    var environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
    if mode == .options { environment["HOMEBREW_CASK_OPTS"] = "--language=synthetic" }
    try runTerminalQueue(manifest: manifest, store: store, cancelled: { false }) { index, args in
        var published = false, checks = 0
        return try runStep(index, args: args, manifest: manifest, store: store, logs: logs, log: log,
                           inheritedEnvironment: environment, cancellationRequested: {
            if published { checks += 1 }
            return mode == .cancelled || (mode == .unreleased && published) || (mode == .interrupted && checks > 1)
        }, afterPublication: { published = true }, displayFD: output.fileDescriptor,
                           applications: root.appendingPathComponent("Applications"), inputFD: input.fileHandleForReading.fileDescriptor)
    }
}

struct TerminalCaskFixture {
    let root: URL
    let target: UpgradeTarget
    let context: TerminalCaskContext
    let arguments = ["upgrade", "--yes", "--cask", "synthetic-app"]

    init(root: URL, current: Bool = true, managed: String = "1") throws {
        self.root = root
        let rack = root.appendingPathComponent("Caskroom/synthetic-app")
        let metadata = rack.appendingPathComponent(".metadata")
        let file = metadata.appendingPathComponent("\(managed)/0001/Casks/synthetic-app.json")
        let contents = root.appendingPathComponent("Applications/Synthetic.app/Contents")
        for directory in [file.deletingLastPathComponent(), rack.appendingPathComponent(managed), contents] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: file)
        try Data(#"{"source":{"tap":"homebrew/cask"},"uninstall_artifacts":[{"app":["Synthetic.app"]}]}"#.utf8)
            .write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "example.synthetic", "CFBundleShortVersionString": current ? "2" : "1"],
                                           format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let listing = Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2", autoUpdates: true, appNames: ["Synthetic.app"])
        let prefix = HomebrewPrefix(root: root)
        let reader = InstalledReader(prefixes: [prefix], applicationDirectories: [])
        let evidence = reader.upgradeObservation(listing.name, kind: .cask, prefix: prefix)
        target = UpgradeTarget(listing: listing, baseline: evidence.observation, caskfile: evidence.caskfile)
        context = TerminalCaskContext(binding: CaskBinding(listing: listing, app: "Synthetic.app"), target: target)!
    }

    func manifest(log: URL, executable: String = "/usr/bin/true", count: Int = 1) -> TerminalManifest {
        TerminalManifest(executable: executable, prefix: root.path, systemConfig: root.appendingPathComponent("missing").path, log: log.path,
                         arguments: Array(repeating: arguments, count: count), contexts: Array(repeating: context, count: count))
    }
}

@Test(arguments: SyntheticHelperMode.allCases) func terminalCaskQueue(_ mode: SyntheticHelperMode) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-helper-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try TerminalCaskFixture(root: root, current: ![.unreleased, .interrupted, .execFailure].contains(mode))
    let logs = UpgradeLogStore(home: root), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let boot = try TerminalProcessProbe.bootSession()
    try store.writeManifest(fixture.manifest(log: log, executable: mode == .execFailure ? root.appendingPathComponent("missing").path : "/usr/bin/true", count: 2))
    try store.publish(.init(createdAt: Date(), boot: boot))
    try await runSyntheticCaskHelper(store: store, root: root, mode: mode)
    let snapshot = try store.snapshot(boot: boot)
    let records = snapshot.records
    switch mode {
    case .ordinary:
        #expect(snapshot.evidence[0]?.before.valid == true, "\(String(describing: snapshot.evidence[0]))")
        #expect(records == [.skipped(index: 0), .skipped(index: 1), .completed])
        #expect(snapshot.evidence.count == 2)
    case .cancelled: #expect(records == [.stopped])
    case .unreleased:
        #expect(records.suffix(2) == [.notReleased(index: 0), .stopped])
        #expect(snapshot.evidence.isEmpty)
    case .execFailure:
        #expect(records.filter { if case .launchFailed = $0 { true } else { false } }.count == 2)
        #expect(snapshot.evidence.isEmpty)
    case .interrupted:
        #expect(records.last == .stopped && snapshot.evidence.count == 1)
        #expect(records.contains { if case .interrupted = $0 { true } else { false } })
    case .options:
        #expect(snapshot.evidence.count == 2 && snapshot.evidence.values.allSatisfy { !$0.valid && !$0.skipped })
    case .appendFailure, .syncFailure, .inactive:
        #expect(snapshot.state == .incomplete)
        #expect(snapshot.evidence.count == (mode == .inactive ? 0 : 1))
        guard case .problem = records.last else { Issue.record("Missing problem"); return }
    }
}

private func runSyntheticOwner(root: URL, name: String, log: URL) async throws {
    _ = try await #require(processExitsWith: .success) { [root = root as URL, name = name as String, log = log as URL] in
        let logs = UpgradeLogStore(home: root), store = TerminalHandoffStore(logStore: logs, name: name)
        let fixture = try TerminalCaskFixture(root: root, current: false)
        let boot = try TerminalProcessProbe.bootSession()
        try store.writeManifest(fixture.manifest(log: log, executable: root.appendingPathComponent("synthetic-brew").path, count: 2))
        try store.publish(.init(createdAt: Date(), boot: boot))
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < deadline {
            if case .helper(let pid, _, _) = try store.resolution(), pid != getpid(),
               case .started = try store.status().first, try store.observe(boot: boot) == .busy {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw OwnedBrewError("Synthetic owner never observed a live helper and its first child.")
    }
}

@Test func terminalCaskHelperOutlivesItsOwner() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owner-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(home: root), log = try logs.reserve(), store = try logs.createTerminalHandoff()
    let boot = try TerminalProcessProbe.bootSession()
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data(#"""
    #!/bin/sh
    set -e
    cd "$HOME"
    n=0
    until [ -e owner-gone ]; do
      n=$((n+1))
      [ "$n" -lt 400 ] || exit 71
      sleep 0.05
    done
    cp current Applications/Synthetic.app/Contents/Info.plist
    """#.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "example.synthetic", "CFBundleShortVersionString": "2"],
                                       format: .xml, options: 0).write(to: root.appendingPathComponent("current"))

    async let owner: Void = runSyntheticOwner(root: root, name: store.directory.lastPathComponent, log: log)
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while try !store.hasPending(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(try store.hasPending())
    async let helper: Void = runSyntheticCaskHelper(store: store, root: root)
    try await owner
    let during = try store.snapshot(boot: boot)
    #expect(during.state == .busy && during.records.count == 1 && during.evidence.isEmpty)
    try Data().write(to: root.appendingPathComponent("owner-gone"))
    try await helper

    let reopened = TerminalHandoffStore(logStore: logs, name: store.directory.lastPathComponent)
    let final = try reopened.snapshot(boot: boot)
    try #require(final.state == .completed && final.records.count == 4)
    guard case .exited(0, 0, _, _) = final.records[1] else { Issue.record("Expected settled first command"); return }
    #expect(final.records.suffix(2) == [.skipped(index: 1), .completed])
    #expect(final.evidence[0]?.before.app?.short == "1")
    #expect(final.evidence[0]?.after?.app?.short == "2")
    #expect(final.evidence[1]?.before.app?.short == "2")
    #expect(final.evidence[1]?.skipped == true)
    #expect(try reopened.snapshot(boot: boot).evidence == final.evidence)
}
