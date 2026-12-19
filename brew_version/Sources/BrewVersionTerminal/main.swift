import Darwin
import Foundation
import BrewVersionCore
import BrewVersionPTY

func fail(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
/// Writes one closing line to the terminal with POSIX `write(2)`. The run's result is already recorded, so a failed write is ignored.
func writeClosingLine(_ text: String, to fd: Int32) {
    signal(SIGPIPE, SIG_IGN)
    let bytes = Array(("\n" + text + "\n").utf8)
    _ = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
}
func nonblocking(_ fd: Int32) throws {
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
}

func enqueueTerminalNotice(_ text: String, into queue: inout Data) {
    // The one notice has its own bounded allowance; retain all PTY bytes in order.
    queue.append(contentsOf: ("\n" + text + "\n").utf8.prefix(4096))
}

struct TerminalStepOperations {
    var monitor = OwnedMonitorOperations()
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var collect: (pid_t, UnsafeMutablePointer<Int32>, Int32) -> pid_t = waitpid
    var append: (UpgradeLogStore, Data, URL) throws -> Range<Int> = { try $0.append($1, to: $2) }
    var status: (TerminalHandoffStore, TerminalStatusRecord, CaskStep?) throws -> Void = { try $0.appendStatus($1, evidence: $2) }

    func trailer(_ text: String, summary: String?, logs: UpgradeLogStore, log: URL) throws {
        let prefix = summary.map { "\n\($0)\n" } ?? ""
        _ = try append(logs, Data((prefix + text).utf8), log)
    }
}

func commitTerminalStep(index: Int, code: Int32, launchFailure: String?, outputStart: Int, outputEnd: Int, logs: UpgradeLogStore, log: URL, store: TerminalHandoffStore, interrupted: Bool = false, evidence: CaskStep? = nil, summary: String? = nil, operations: TerminalStepOperations = .init()) throws {
    try operations.trailer(launchFailure == nil ? "\n[exit \(code)]\n" : "\n[launch failed]\n", summary: summary, logs: logs, log: log)
    try logs.sync(log)
    if let launchFailure { try operations.status(store, .launchFailed(index: index, reason: launchFailure, from: outputStart, to: outputEnd), nil) }
    else if interrupted { try operations.status(store, .interrupted(index: index, code: code, from: outputStart, to: outputEnd), evidence) }
    else { try operations.status(store, .exited(index: index, code: code, from: outputStart, to: outputEnd), evidence) }
}

/// Returns whether the queue was stopped.
@discardableResult
func runTerminalQueue(manifest: TerminalManifest, store: TerminalHandoffStore, cancelled: () -> Bool, step: (Int, [String]) throws -> Bool) throws -> Bool {
    do {
        for (index, args) in manifest.arguments.enumerated() {
            if cancelled() { try store.appendStatus(.stopped); return true }
            if try step(index, args) { try store.appendStatus(.stopped); return true }
        }
        try store.appendStatus(.completed)
        return false
    } catch {
        try? store.appendStatus(.problem(error.localizedDescription))
        throw error
    }
}

func runStep(_ index: Int, args: [String], manifest: TerminalManifest, store: TerminalHandoffStore, logs: UpgradeLogStore, log: URL, inheritedEnvironment: [String: String]? = nil, readyWait: ((Int32) throws -> Data?)? = nil, cancellationRequested: () -> Bool = { bv_terminal_cancelled() != 0 }, afterPublication: () -> Void = {}, operations: TerminalStepOperations = .init(), displayFD: Int32 = STDOUT_FILENO,
             applications: URL = URL(fileURLWithPath: "/Applications"), inputFD: Int32 = STDIN_FILENO) throws -> Bool {
    let policy = BrewCommandPolicy(prefix: URL(fileURLWithPath: manifest.prefix), systemConfig: URL(fileURLWithPath: manifest.systemConfig))
    let inherited = BrewCommandSupport.environment(inheriting: inheritedEnvironment ?? ProcessInfo.processInfo.environment)
    let resolved = try policy.resolvedEnvironment(inheriting: inherited, afterUpdate: true, silent: false)
    let argv = ([manifest.executable] + args).map { strdup($0) } + [nil]
    let env = resolved.child.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { argv.compactMap { $0 }.forEach { free($0) }; env.compactMap { $0 }.forEach { free($0) } }
    guard argv.dropLast().allSatisfy({ $0 != nil }), env.dropLast().allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
    var master: Int32 = -1, ready: Int32 = -1, release: Int32 = -1, execError: Int32 = -1, pid: pid_t = 0
    func validateActivation() throws {
        if index == 0 {
            let own = try TerminalProcessProbe.current()
            guard try store.validateActivation(.helper(pid: own.pid, seconds: own.seconds, micros: own.micros), boot: TerminalProcessProbe.bootSession()) else { throw OwnedBrewError("Terminal handoff is no longer active.") }
        }
    }
    let context = manifest.contexts?[index]
    func sample(launching: Bool) -> CaskSample? {
        guard let context else { return nil }
        let environment = launching ? resolved.effective : try? policy.effectiveEnvironment(inheriting: inherited, afterUpdate: true, silent: false)
        return context.sample(root: URL(fileURLWithPath: manifest.prefix), applications: applications,
                        options: environment.map { $0["HOMEBREW_CASK_OPTS"] ?? "" }, launching: launching)
    }
    let before = sample(launching: true)
    if let before, let skip = context?.skip(before) {
        try validateActivation()
        if cancellationRequested() { return true }
        try store.appendStatus(.skipped(index: index), evidence: skip)
        _ = try logs.append(Data("\n\(args.last ?? ""): Already up to date\n".utf8), to: log)
        try logs.sync(log)
        return false
    }
    if args.first == "reinstall" {
        guard let before, context?.permitsReinstall(before) == true else {
            throw OwnedBrewError("Couldn’t confirm that the app is older than its Homebrew record. Reinstall stopped.")
        }
    }
    let result = argv.withUnsafeBufferPointer { a in env.withUnsafeBufferPointer { e in
        bv_pty_spawn(manifest.executable, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!), &master, &ready, &release, &execError, &pid)
    } }
    guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(master); close(ready); close(release); close(execError) }
    var byte: UInt8 = 0, queued = Data(), readyResult = 0
    if let readyWait {
        do {
            guard let waiting = try readyWait(ready) else { close(release); release = -1; _ = waitpid(pid, nil, 0); return true }
            queued = waiting; readyResult = 1
        } catch { close(release); release = -1; _ = waitpid(pid, nil, 0); throw error }
    }
    while readyResult == 0 && !cancellationRequested() {
        var fds = [pollfd(fd: ready, events: Int16(POLLIN | POLLHUP), revents: 0), pollfd(fd: inputFD, events: Int16(POLLIN | POLLHUP), revents: 0)]
        let count = poll(&fds, nfds_t(fds.count), 25)
        if count < 0 && errno != EINTR { readyResult = -1; break }
        if fds[0].revents != 0 { readyResult = read(ready, &byte, 1) == 1 ? 1 : -1 }
        if fds[1].revents & Int16(POLLIN) != 0 {
            var input = [UInt8](repeating: 0, count: 1024)
            let n = read(inputFD, &input, input.count)
            if n > 0 {
                if input.prefix(n).contains(3) { close(release); release = -1; _ = waitpid(pid, nil, 0); return true }
                if queued.count + n > 65_536 { close(release); release = -1; _ = waitpid(pid, nil, 0); throw OwnedBrewError("Too much input arrived before the Terminal child was ready.") }
                queued.append(contentsOf: input.prefix(n))
            } else if n == 0 { close(release); release = -1; _ = waitpid(pid, nil, 0); return true }
        } else if fds[1].revents & Int16(POLLHUP) != 0 { close(release); release = -1; _ = waitpid(pid, nil, 0); return true }
    }
    if cancellationRequested() { close(release); release = -1; _ = waitpid(pid, nil, 0); return true }
    guard readyResult == 1 else { close(release); release = -1; _ = waitpid(pid, nil, 0); throw OwnedBrewError("Terminal child did not become ready.") }
    let identity: OwnedBrewRunner.OwnedProcessIdentity
    do {
        identity = try OwnedBrewRunner.captureOwnedLeader(pid)
        guard getsid(pid) == pid, getpgid(pid) == pid else { throw OwnedBrewError("Terminal child did not lead its session.") }
    } catch { close(release); release = -1; _ = waitpid(pid, nil, 0); throw error }
    var outputStart = 0, outputEnd = 0
    do {
        try nonblocking(master); try nonblocking(execError)
        let header = try logs.append(Data("\n[step \(index + 1): \(args.joined(separator: " "))]\n".utf8), to: log)
        outputStart = header.upperBound; outputEnd = outputStart
        try store.appendStatus(.started(index: index, pid: pid, seconds: identity.seconds, micros: identity.micros))
        afterPublication()
        try validateActivation()
        bv_terminal_reset_size(); _ = bv_terminal_resize(master)
        if cancellationRequested() {
            close(release); release = -1; _ = waitpid(pid, nil, 0)
            try store.appendStatus(.notReleased(index: index))
            return true
        }
        guard write(release, &byte, 1) == 1 else { throw POSIXError(.EIO) }
        close(release); release = -1
    } catch { close(release); release = -1; _ = waitpid(pid, nil, 0); throw error }
    var eof = false, stopped = false, problem: (any Error)?
    var monitor = OwnedCommandMonitor(pid: pid, leader: identity, operations: operations.monitor)
    var ioFailed = false
    func stop() {
        monitor.requestCancellation(at: operations.uptime())
        stopped = true
    }
    func ioFailure(_ error: any Error) {
        monitor.requestCancellation(at: operations.uptime())
        ioFailed = true
        if problem == nil { problem = error }
    }
    var inputQueue = queued, displayQueue = Data(), displayUnavailable = false, recordingFailure = false
    var checkedExec = false, launchFailure: String?
    var lastSizeCheck: TimeInterval = 0
    while true {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSizeCheck > 0.2 { _ = bv_terminal_resize(master); lastSizeCheck = now }
        if cancellationRequested() { stop() }
        let canRead = !eof && (displayUnavailable || displayQueue.count < 65_536)
        let masterEvents: Int16 = (canRead ? Int16(POLLIN | POLLHUP) : 0) | (inputQueue.isEmpty || eof ? 0 : Int16(POLLOUT))
        let inputEvents: Int16 = inputQueue.count < 65_536 ? Int16(POLLIN | POLLHUP) : 0
        var pollfds = [pollfd(fd: masterEvents == 0 ? -1 : master, events: masterEvents, revents: 0), pollfd(fd: inputFD, events: inputEvents, revents: 0), pollfd(fd: displayQueue.isEmpty ? -1 : displayFD, events: Int16(POLLOUT), revents: 0)]
        let pollResult = poll(&pollfds, nfds_t(pollfds.count), 25)
        if pollResult < 0 && errno != EINTR { ioFailure(POSIXError(.EIO)) }
        if canRead && pollfds[0].revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
            var bytes = [UInt8](repeating: 0, count: 8192)
            var passes = 0
            while passes < 8 {
                passes += 1
                let capacity = displayUnavailable ? bytes.count : min(bytes.count, 65_536 - displayQueue.count)
                if capacity == 0 { break }
                let count = read(master, &bytes, capacity)
                if count > 0 {
                    let data = Data(bytes.prefix(count))
                    do {
                        if !recordingFailure {
                            let range = try operations.append(logs, data, log)
                            guard range.lowerBound == outputEnd else { throw OwnedBrewError("Terminal transcript changed during recording.") }
                            outputEnd = range.upperBound
                        }
                    } catch { recordingFailure = true; ioFailure(error) }
                    if !displayUnavailable { displayQueue.append(data) }
                } else if count == 0 || (count < 0 && errno == EIO) { eof = true; break }
                else if errno == EINTR { continue }
                else if errno == EAGAIN || errno == EWOULDBLOCK { break }
                else { ioFailure(POSIXError(.EIO)); eof = true; break }
            }
        }
        if !displayQueue.isEmpty && pollfds[2].revents != 0 {
            let count = displayQueue.withUnsafeBytes { Darwin.write(displayFD, $0.baseAddress, $0.count) }
            if count > 0 { displayQueue.removeFirst(count) }
            else if count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                if count == 0 || errno == EIO || errno == EPIPE { stop() }
                else { ioFailure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
                displayUnavailable = true; displayQueue.removeAll()
            }
        }
        if !checkedExec {
            var failure: Int32 = 0
            let count = read(execError, &failure, MemoryLayout<Int32>.size)
            if count == MemoryLayout<Int32>.size { let message = "Couldn't start Homebrew: \(String(cString: strerror(failure)))."; launchFailure = message; fail(message); checkedExec = true }
            else if count == 0 { checkedExec = true }
            else if count > 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) { ioFailure(POSIXError(.EIO)); checkedExec = true }
        }
        if !eof && !inputQueue.isEmpty && pollfds[0].revents & Int16(POLLOUT) != 0 {
            let count = inputQueue.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) }
            if count > 0 { inputQueue.removeFirst(count) }
            else if count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR { ioFailure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
        }
        if !canRead && pollfds[0].revents & Int16(POLLHUP) != 0 { inputQueue.removeAll() }
        if pollfds[1].revents & Int16(POLLIN) != 0 {
            var input = [UInt8](repeating: 0, count: min(4096, 65_536 - inputQueue.count))
            let count = read(inputFD, &input, input.count)
            if count > 0 {
                let data = input.prefix(count)
                if data.contains(3) { stop() }
                else { inputQueue.append(contentsOf: data) }
            } else if count == 0 { stop() }
        } else if pollfds[1].revents & Int16(POLLHUP) != 0 { stop() }
        let settled = monitor.poll(now: operations.uptime()) { error in
            if problem == nil { problem = error }
            try? operations.status(store, .notice(error.localizedDescription), nil)
            if !displayUnavailable { enqueueTerminalNotice(error.localizedDescription, into: &displayQueue) }
        }
        if settled && eof && displayQueue.isEmpty { break }
    }
    var status: Int32 = 0, collected: pid_t
    repeat { collected = operations.collect(pid, &status, 0) } while collected < 0 && errno == EINTR
    guard collected == pid else {
        let error = OwnedBrewError("Couldn't collect the Terminal child.")
        monitor.collectionFailed(error)
        if !ioFailed {
            try operations.trailer("\n[command failed: \(error.localizedDescription)]\n", summary: monitor.summary, logs: logs, log: log)
            try logs.sync(log)
        }
        throw error
    }
    if ioFailed, let problem { throw problem }
    let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    var evidence: CaskStep?
    if launchFailure == nil, let before, let after = sample(launching: false) {
        evidence = context?.command(before, after)
    }
    try commitTerminalStep(index: index, code: code, launchFailure: launchFailure, outputStart: outputStart, outputEnd: outputEnd, logs: logs, log: log, store: store, interrupted: stopped, evidence: evidence, summary: monitor.summary, operations: operations)
    if let failure = monitor.failure { throw failure }
    return stopped
}

/// Returns whether the run was stopped.
func execute() throws -> Bool {
    guard CommandLine.arguments.count == 2 else { throw OwnedBrewError("Expected one private handoff directory.") }
    let run = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
    let upgrades = run.deletingLastPathComponent(), app = upgrades.deletingLastPathComponent(), logsDir = app.deletingLastPathComponent(), library = logsDir.deletingLastPathComponent(), home = library.deletingLastPathComponent()
    guard upgrades.lastPathComponent == "upgrades", app.lastPathComponent == "Brew Version", logsDir.lastPathComponent == "Logs", library.lastPathComponent == "Library" else { throw OwnedBrewError("Invalid handoff directory.") }
    let logs = UpgradeLogStore(home: home), store = TerminalHandoffStore(logStore: logs, name: run.lastPathComponent)
    let boot = try TerminalProcessProbe.bootSession(), identity = try TerminalProcessProbe.current()
    guard try store.resolve(.helper(pid: identity.pid, seconds: identity.seconds, micros: identity.micros), at: Date(), boot: boot) else { throw OwnedBrewError("Terminal handoff expired or was already claimed.") }
    do {
        guard try store.validateActivation(.helper(pid: identity.pid, seconds: identity.seconds, micros: identity.micros), boot: boot) else { throw OwnedBrewError("Terminal handoff is no longer active.") }
        let manifest = try store.readManifest(), log = URL(fileURLWithPath: manifest.log).standardizedFileURL
        guard log.deletingLastPathComponent().standardizedFileURL == logs.directory.standardizedFileURL else { throw OwnedBrewError("Invalid transcript path.") }
        guard bv_terminal_begin() == 0 else { throw OwnedBrewError("Couldn't configure Terminal.") }
        defer { bv_terminal_end() }
        let outputFlags = fcntl(STDOUT_FILENO, F_GETFL)
        guard outputFlags >= 0, fcntl(STDOUT_FILENO, F_SETFL, outputFlags | O_NONBLOCK) == 0 else { throw OwnedBrewError("Couldn't configure Terminal output.") }
        defer { _ = fcntl(STDOUT_FILENO, F_SETFL, outputFlags) }
        return try runTerminalQueue(manifest: manifest, store: store, cancelled: { bv_terminal_cancelled() != 0 }, step: { index, args in
            try runStep(index, args: args, manifest: manifest, store: store, logs: logs, log: log)
        })
    } catch {
        try? store.appendStatus(.problem(error.localizedDescription))
        throw error
    }
}
// Every `defer` in `execute()` has run, so the terminal is back in its original mode.
do {
    let stopped = try execute()
    writeClosingLine(stopped ? "Brew Version: upgrade run stopped. You can close this window." : "Brew Version: commands finished. Checking results…", to: STDOUT_FILENO)
} catch {
    fail(error.localizedDescription)
    writeClosingLine("You can close this window.", to: STDERR_FILENO)
    exit(1)
}
