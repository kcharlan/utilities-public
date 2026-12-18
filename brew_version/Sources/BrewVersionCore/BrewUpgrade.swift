import Darwin
import CoreFoundation
import Foundation
import Observation

/// Simulates only the Homebrew bootstrap assignments relevant to launch guards.
public struct BrewCommandPolicy: Sendable {
    public let prefix: URL
    public let systemConfig: URL
    public init(prefix: URL, systemConfig: URL = URL(fileURLWithPath: "/etc/homebrew/brew.env")) {
        self.prefix = prefix
        self.systemConfig = systemConfig
    }
    public static func upgradeArguments(kind: PackageKind, name: PackageName) -> [String] {
        ["upgrade", "--yes", kind == .formula ? "--formula" : "--cask", name.rawValue]
    }
    public func environment(inheriting inherited: [String: String], afterUpdate: Bool, silent: Bool) throws -> [String: String] {
        try resolvedEnvironment(inheriting: inherited, afterUpdate: afterUpdate, silent: silent).child
    }
    public func effectiveEnvironment(inheriting inherited: [String: String], afterUpdate: Bool, silent: Bool) throws -> [String: String] {
        try resolvedEnvironment(inheriting: inherited, afterUpdate: afterUpdate, silent: silent).effective
    }
    public func resolvedEnvironment(inheriting inherited: [String: String], afterUpdate: Bool, silent: Bool) throws -> (child: [String: String], effective: [String: String]) {
        var child = inherited
        if afterUpdate { child["HOMEBREW_NO_AUTO_UPDATE"] = "1" }
        if silent { child["HOMEBREW_NO_SUDO"] = "1" }
        var effective = child
        try apply(systemConfig, to: &effective)
        let systemPriority = !(effective["HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY"] ?? "").isEmpty
        try apply(prefix.appendingPathComponent("etc/homebrew/brew.env"), to: &effective)
        let config: String
        if let xdg = effective["XDG_CONFIG_HOME"], !xdg.isEmpty { config = xdg + "/homebrew" }
        else if let xdg = effective["HOMEBREW_XDG_CONFIG_HOME"], !xdg.isEmpty { config = xdg + "/homebrew" }
        else if let home = effective["HOME"], !home.isEmpty { config = home + "/.homebrew" }
        else { throw BrewCommandPolicyError("HOME is unavailable for Homebrew configuration.") }
        let configPath = config.hasPrefix("/") ? config : "/" + config
        try apply(URL(fileURLWithPath: configPath).appendingPathComponent("brew.env"), to: &effective)
        if systemPriority { try apply(systemConfig, to: &effective) }
        for key in ([afterUpdate ? "HOMEBREW_NO_AUTO_UPDATE" : nil, silent ? "HOMEBREW_NO_SUDO" : nil].compactMap { $0 }) {
            let value = effective[key] ?? ""
            let enabled = !Self.rubyBlank(value)
            guard enabled else { throw BrewCommandPolicyError("Homebrew configuration disables \(key).") }
        }
        if afterUpdate {
            let force = effective["HOMEBREW_FORCE_API_AUTO_UPDATE"] ?? ""
            if !Self.rubyBlank(force) && !["false", "no", "off", "nil", "0"].contains(force.lowercased()) {
                throw BrewCommandPolicyError("Homebrew configuration forces API auto-update.")
            }
        }
        return (child, effective)
    }
    private static func rubyBlank(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { $0.properties.isWhitespace }
    }
    private func apply(_ url: URL, to values: inout [String: String]) throws {
        let data: Data
        do {
            guard let read = try BoundedRegularFile.read(url, followSymlinks: true) else { return }
            data = read
        }
        catch { throw BrewCommandPolicyError("Couldn't read Homebrew configuration: \(url.path)") }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { throw BrewCommandPolicyError("Couldn't read Homebrew configuration: \(url.path)") }
        // Bash's read loop ignores an unterminated final line and trims IFS whitespace.
        let lines = text.components(separatedBy: "\n").dropLast()
        let relevant = Set(["HOMEBREW_NO_SUDO", "HOMEBREW_NO_AUTO_UPDATE", "HOMEBREW_FORCE_API_AUTO_UPDATE", "HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY", "HOMEBREW_XDG_CONFIG_HOME", "HOMEBREW_CASK_OPTS"])
        for raw in lines {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals])
            if relevant.contains(key) { values[key] = String(line[line.index(after: equals)...]) }
        }
    }
}
public struct BrewCommandPolicyError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum UpgradeObservation: Codable, Equatable, Sendable {
    case absent, differentIdentity, identityUnverified
    case verified(version: String?)
}

public enum UpgradeOutcome: Equatable, Sendable {
    case upgraded(to: String)
    case alreadyCurrent
    case completedUnverified
    case nothingToUpgrade(String?)
    case needsPassword
    case failed(String)
    case notAttempted

    public var rowText: String {
        switch self {
        case .alreadyCurrent: return "Already up to date"
        case .upgraded(let version): return "Upgraded to \(version)"
        case .completedUnverified: return "Command finished. Version change couldn't be verified."
        case .nothingToUpgrade(let detail): return detail.map { "Nothing to upgrade: \($0)" } ?? "Nothing to upgrade"
        case .needsPassword: return "Needs your password"
        case .failed(let reason):
            if reason == "Upgrade stopped" || reason == "The Terminal run ended early" { return reason }
            return "Upgrade failed: \(reason)"
        case .notAttempted: return "Not attempted"
        }
    }

    public static func classify(started: Bool, interrupted: Bool, terminal: Bool, exitCode: Int32?, diagnostic: String?, before: UpgradeObservation, after: UpgradeObservation, noSudoRefusal: Bool = false) -> UpgradeOutcome {
        guard started else { return diagnostic.map { .failed($0) } ?? .notAttempted }
        if interrupted { return .failed("Upgrade stopped") }
        if terminal && exitCode == nil { return .failed("The Terminal run ended early") }
        if !terminal && exitCode != nil && exitCode != 0,
           noSudoRefusal || diagnostic.map(BrewCommandSupport.isNoSudoRefusal) == true { return .needsPassword }
        guard let exitCode else { return .failed(diagnostic ?? "Couldn't start Homebrew.") }
        if exitCode != 0 { return .failed(diagnostic ?? "Homebrew exited with status \(exitCode).") }
        if after == .absent { return .failed("The installation is absent.") }
        if after == .differentIdentity { return .failed("The installation has a different identity.") }
        guard case .verified(let old?) = before, case .verified(let new?) = after else { return .completedUnverified }
        return old == new ? .nothingToUpgrade(diagnostic) : .upgraded(to: new)
    }
}

public enum OwnedCommandProgress: Sendable {
    case started
    case exited(code: Int32, seconds: TimeInterval, interrupted: Bool, timedOut: Bool)
}
public protocol OwnedCommandRunning: AnyObject, Sendable {
    func interrupt()
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, progress: @escaping @Sendable (OwnedCommandProgress) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result
}
public extension OwnedCommandRunning {
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, progress: @escaping @Sendable (OwnedCommandProgress) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result {
        let start = ProcessInfo.processInfo.systemUptime
        let result = try await run(executable: executable, arguments: arguments, environment: environment, timeout: timeout, validateEnvironment: validateEnvironment, onProblem: onProblem, sink: sink)
        progress(.started)
        progress(.exited(code: result.exitCode, seconds: ProcessInfo.processInfo.systemUptime - start, interrupted: result.interrupted, timedOut: result.timedOut))
        return result
    }
}

/// Escalation stays latched after failure, and repeats KILL for late members.
public struct OwnedCancellationSchedule: Sendable {
    private let termDelay: TimeInterval
    private let killDelay: TimeInterval
    private var stage = 0
    private var disabled = false
    public init(termDelay: TimeInterval = 10, killDelay: TimeInterval = 15) { self.termDelay = termDelay; self.killDelay = killDelay }
    public mutating func disable() { disabled = true }
    public mutating func apply(elapsed: TimeInterval, members: [OwnedBrewRunner.OwnedProcessIdentity], leader: OwnedBrewRunner.OwnedProcessIdentity, signal: ([OwnedBrewRunner.OwnedProcessIdentity], OwnedBrewRunner.OwnedProcessIdentity, Int32) throws -> Void) throws {
        guard !disabled else { return }
        let wanted = elapsed >= killDelay ? 3 : elapsed >= termDelay ? 2 : 1
        guard wanted > stage || wanted == 3 else { return }
        do { try signal(members, leader, wanted == 1 ? SIGINT : wanted == 2 ? SIGTERM : SIGKILL); stage = wanted }
        catch { disabled = true; throw error }
    }
}

private struct CurrentApp: Error {
    let step: CaskStep
}

/// Owns one spawned session; the leader remains unreaped until its group is empty.
public final class OwnedBrewRunner: OwnedCommandRunning, @unchecked Sendable {
    public struct Result: Sendable {
        public let exitCode: Int32
        public let stdout: Data
        public let stderr: Data
        public let stdoutComplete: Bool
        public let stderrComplete: Bool
        public let interrupted: Bool
        public let timedOut: Bool
        public init(exitCode: Int32, stdout: Data, stderr: Data, stdoutComplete: Bool, stderrComplete: Bool, interrupted: Bool, timedOut: Bool) {
            self.exitCode = exitCode; self.stdout = stdout; self.stderr = stderr
            self.stdoutComplete = stdoutComplete; self.stderrComplete = stderrComplete
            self.interrupted = interrupted; self.timedOut = timedOut
        }
    }
    private let lock = NSLock()
    private var cancelled = false
    private var running = false
    private let termDelay: TimeInterval
    private let killDelay: TimeInterval
    private let inspect: @Sendable (OwnedProcessIdentity) throws -> [OwnedProcessIdentity]
    private let signal: @Sendable ([OwnedProcessIdentity], OwnedProcessIdentity, Int32) throws -> Void

    public init() { termDelay = 10; killDelay = 15; inspect = { try Self.ownedMembers(leader: $0) }; signal = { try Self.signalMembers($0, leader: $1, signal: $2) } }
    init(termDelay: TimeInterval, killDelay: TimeInterval, inspect: @escaping @Sendable (OwnedProcessIdentity) throws -> [OwnedProcessIdentity] = { try OwnedBrewRunner.ownedMembers(leader: $0) }, signal: @escaping @Sendable ([OwnedProcessIdentity], OwnedProcessIdentity, Int32) throws -> Void = { try OwnedBrewRunner.signalMembers($0, leader: $1, signal: $2) }) {
        self.termDelay = termDelay; self.killDelay = killDelay; self.inspect = inspect; self.signal = signal
    }
    public func interrupt() { lock.withLock { cancelled = true } }

    public func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval? = nil, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String] = { $0 }, onProblem: @escaping @Sendable (String) -> Void = { _ in }, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> Result {
        try await run(executable: executable, arguments: arguments, environment: environment, timeout: timeout, validateEnvironment: validateEnvironment, onProblem: onProblem, progress: { _ in }, sink: sink)
    }
    public func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, progress: @escaping @Sendable (OwnedCommandProgress) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Swift.Result { try self.runSync(executable: executable, arguments: arguments, environment: environment, timeout: timeout, validateEnvironment: validateEnvironment, onProblem: onProblem, progress: progress, sink: sink) })
            }
        }
    }

    private func runSync(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @Sendable ([String: String]) throws -> [String: String], onProblem: @Sendable (String) -> Void, progress: @Sendable (OwnedCommandProgress) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) throws -> Result {
        try lock.withLock {
            guard !running else { throw OwnedBrewError("An owned command is already running.") }
            guard !cancelled else { throw OwnedBrewError("Upgrade stopped before launch.") }
            running = true
        }
        defer { lock.withLock { running = false } }
        var outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else { throw OwnedBrewError("Couldn't create command output pipe.") }
        guard pipe(&errPipe) == 0 else { close(outPipe[0]); close(outPipe[1]); throw OwnedBrewError("Couldn't create command output pipe.") }
        defer { close(outPipe[0]); close(errPipe[0]) }
        var writersOpen = true
        defer { if writersOpen { close(outPipe[1]); close(errPipe[1]) } }
        for fd in [outPipe[0], errPipe[0]] {
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                let error = errno; throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
            }
        }
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        let actionInit = posix_spawn_file_actions_init(&actions)
        guard actionInit == 0 else { throw POSIXError(POSIXErrorCode(rawValue: actionInit) ?? .EIO) }
        let attrInit = posix_spawnattr_init(&attr)
        guard attrInit == 0 else { posix_spawn_file_actions_destroy(&actions); throw POSIXError(POSIXErrorCode(rawValue: attrInit) ?? .EIO) }
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }
        var setup = [posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0),
                     posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO),
                     posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO)]
        for fd in outPipe + errPipe { setup.append(posix_spawn_file_actions_addclose(&actions, fd)) }
        setup.append(posix_spawn_file_actions_addchdir(&actions, "/"))
        var defaults = sigset_t(), mask = sigset_t()
        sigemptyset(&defaults); sigaddset(&defaults, SIGINT); sigaddset(&defaults, SIGTERM); sigaddset(&defaults, SIGQUIT); sigaddset(&defaults, SIGPIPE)
        sigemptyset(&mask)
        setup.append(posix_spawnattr_setsigdefault(&attr, &defaults))
        setup.append(posix_spawnattr_setsigmask(&attr, &mask))
        setup.append(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)))
        if let error = setup.first(where: { $0 != 0 }) { throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO) }
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        defer { argv.compactMap { $0 }.forEach { free($0) } }
        guard argv.dropLast().allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
        let validated: [String: String]
        do { validated = try validateEnvironment(environment) }
        catch let skip as CurrentApp {
            // The check is the skip's commit point, just like the guarded spawn below.
            guard !lock.withLock({ cancelled }) else { throw OwnedBrewError("Upgrade stopped before launch.") }
            throw skip
        }
        let env = validated.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { env.compactMap { $0 }.forEach { free($0) } }
        guard env.dropLast().allSatisfy({ $0 != nil }) else { throw POSIXError(.ENOMEM) }
        var pid: pid_t = 0
        let start = ProcessInfo.processInfo.systemUptime
        let status: Int32 = lock.withLock {
            guard !cancelled else { return ECANCELED }
            return argv.withUnsafeBufferPointer { ap in env.withUnsafeBufferPointer { ep in
                posix_spawn(&pid, executable.path, &actions, &attr, UnsafeMutablePointer(mutating: ap.baseAddress!), UnsafeMutablePointer(mutating: ep.baseAddress!))
            } }
        }
        close(outPipe[1]); close(errPipe[1]); writersOpen = false
        guard status == 0 else {
            if status == ECANCELED { throw OwnedBrewError("Upgrade stopped before launch.") }
            throw OwnedBrewLaunchError(code: status)
        }
        progress(.started)
        var capture = BrewProcessCapture()
        var cancelAt: TimeInterval?, cancellation = OwnedCancellationSchedule(termDelay: termDelay, killDelay: killDelay), inspectionFailure: (any Error)?
        var timedOut = false
        var reportedSinkFailure = false
        var leaderIdentity: OwnedProcessIdentity?
        func reportInspection(_ error: any Error) {
            if inspectionFailure == nil { inspectionFailure = error; onProblem(error.localizedDescription) }
        }
        func drain() -> Bool {
            let reachedLimit = capture.drain([outPipe[0], errPipe[0]], sink: sink)
            if let failure = capture.failure {
                if !reportedSinkFailure { reportedSinkFailure = true; onProblem(failure.localizedDescription) }
                interrupt()
            }
            return reachedLimit
        }
        while true {
            _ = drain()
            if leaderIdentity == nil {
                do { leaderIdentity = try Self.captureOwnedLeader(pid) }
                catch {
                    reportInspection(OwnedBrewError("Couldn't establish the owned process identity."))
                    Thread.sleep(forTimeInterval: 0.01); continue
                }
            }
            let event: siginfo_t
            do { event = try Self.childEvent(pid) }
            catch {
                reportInspection(error)
                Thread.sleep(forTimeInterval: 0.01); continue
            }
            let members: [OwnedProcessIdentity]
            do { members = try inspect(leaderIdentity!) }
            catch {
                reportInspection(error)
                Thread.sleep(forTimeInterval: 0.01); continue
            }
            if event.si_pid == pid && members.isEmpty {
                do { if try Self.settlementProof(group: pid) { break } }
                catch { reportInspection(error) }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let timeout, now - start >= timeout { timedOut = true }
            if (lock.withLock({ cancelled }) || timedOut) && cancelAt == nil { cancelAt = now }
            if let cancelAt {
                if inspectionFailure == nil {
                    do { try cancellation.apply(elapsed: now - cancelAt, members: members, leader: leaderIdentity!, signal: signal) }
                    catch { reportInspection(error) }
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        while drain() {}
        var exitStatus: Int32 = 0
        var collected: pid_t
        repeat { collected = waitpid(pid, &exitStatus, 0) } while collected < 0 && errno == EINTR
        guard collected == pid else { throw OwnedBrewError("Couldn't collect the owned child.") }
        let code = (exitStatus & 0x7f) == 0 ? (exitStatus >> 8) & 0xff : 128 + (exitStatus & 0x7f)
        progress(.exited(code: code, seconds: ProcessInfo.processInfo.systemUptime - start, interrupted: lock.withLock { cancelled }, timedOut: timedOut))
        if let failure = capture.failure { throw failure }
        if let inspectionFailure { throw inspectionFailure }
        return Result(exitCode: code, stdout: capture.data[0], stderr: capture.data[1], stdoutComplete: capture.complete[0] && capture.eof[0], stderrComplete: capture.complete[1] && capture.eof[1], interrupted: lock.withLock { cancelled }, timedOut: timedOut)
    }

    public struct OwnedProcessIdentity: Equatable, Sendable {
        public let pid: pid_t
        public let seconds: UInt64
        public let micros: UInt64
        public init(pid: pid_t, seconds: UInt64, micros: UInt64) { self.pid = pid; self.seconds = seconds; self.micros = micros }
    }
    public enum RecordedGroupStatus: Equatable, Sendable { case live, settled, unresolved }
    /// A fresh roster must consist entirely of identities positively observed as zombies
    /// before the roster and still observed as the same zombies afterwards.
    static func settlementProof(roster: () throws -> [pid_t], zombie: (pid_t) throws -> OwnedProcessIdentity?) throws -> Bool {
        var before: [pid_t: OwnedProcessIdentity] = [:]
        for pid in try roster() where pid > 0 { if let identity = try zombie(pid) { before[pid] = identity } }
        for pid in try roster() where pid > 0 {
            guard let identity = before[pid], try zombie(pid) == identity else { return false }
        }
        return true
    }
    private static func settlementProof(group: pid_t) throws -> Bool {
        try settlementProof(roster: { try groupPIDs(group) }, zombie: { pid in
            var info = proc_bsdinfo()
            let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            if size != MemoryLayout<proc_bsdinfo>.size {
                if errno == ESRCH { return nil }
                throw OwnedBrewError("Couldn't verify process settlement.")
            }
            guard info.pbi_pgid == UInt32(group), info.pbi_status == UInt32(SZOMB),
                  info.pbi_start_tvsec != 0 || info.pbi_start_tvusec != 0 else { return nil }
            return OwnedProcessIdentity(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec)
        })
    }
    private static func childEvent(_ pid: pid_t) throws -> siginfo_t {
        var event = siginfo_t(), status: Int32
        repeat { status = waitid(P_PID, id_t(pid), &event, WEXITED | WNOHANG | WNOWAIT) } while status != 0 && errno == EINTR
        guard status == 0 else { throw OwnedBrewError("Couldn't verify the owned child.") }
        return event
    }
    public static func captureOwnedLeader(_ pid: pid_t) throws -> OwnedProcessIdentity {
        var info = proc_bsdinfo()
        guard pid > 0, (try? childEvent(pid)) != nil,
              proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
              info.pbi_pgid == UInt32(pid), info.pbi_start_tvsec != 0 || info.pbi_start_tvusec != 0 else {
            throw OwnedBrewError("Couldn't establish the owned process identity.")
        }
        return OwnedProcessIdentity(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec)
    }
    public static func ownedMembers(leader: OwnedProcessIdentity) throws -> [OwnedProcessIdentity] {
        let pid = leader.pid
        guard pid > 0 else { throw OwnedBrewError("Couldn't verify the owned leader.") }
        _ = try childEvent(pid)
        let pids = try groupPIDs(pid)
        var members: [OwnedProcessIdentity] = [], foundLeader = false
        for member in pids where member > 0 {
            var info = proc_bsdinfo()
            let length = proc_pidinfo(member, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            if length != MemoryLayout<proc_bsdinfo>.size {
                if member != pid && errno == ESRCH { continue }
                throw OwnedBrewError("Couldn't identify an owned process.")
            }
            guard info.pbi_pgid == UInt32(pid) else { throw OwnedBrewError("Owned process group changed during inspection.") }
            if member == pid {
                guard info.pbi_start_tvsec == leader.seconds, info.pbi_start_tvusec == leader.micros else { throw OwnedBrewError("Owned leader identity changed.") }
                foundLeader = true
            }
            if info.pbi_status != UInt32(SZOMB) {
                guard info.pbi_start_tvsec != 0 || info.pbi_start_tvusec != 0 else { throw OwnedBrewError("An owned process has no verifiable start identity.") }
                members.append(OwnedProcessIdentity(pid: member, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec))
            }
        }
        guard foundLeader else { throw OwnedBrewError("Owned leader is unavailable.") }
        return members
    }
    /// The direct child stays unreaped until a stable all-zombie group is proved.
    public static func ownedGroupSettled(leader: OwnedProcessIdentity) throws -> Bool {
        let event = try childEvent(leader.pid)
        guard try captureOwnedLeader(leader.pid) == leader else { throw OwnedBrewError("Owned leader identity changed.") }
        guard event.si_pid == leader.pid, try ownedMembers(leader: leader).isEmpty else { return false }
        return try settlementProof(group: leader.pid)
    }
    private static func groupPIDs(_ pid: pid_t) throws -> [pid_t] {
        var size = max(64, Int(proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pid), nil, 0)) / MemoryLayout<pid_t>.size + 32)
        var pids: [pid_t]
        while true {
            pids = [pid_t](repeating: 0, count: size)
            errno = 0
            let bytes = pids.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(pid), $0.baseAddress, Int32($0.count)) }
            if bytes == 0 && errno == 0 { return [] }
            guard bytes > 0 else { throw OwnedBrewError("Couldn't enumerate the owned process group.") }
            if Int(bytes) < size * MemoryLayout<pid_t>.size { return Array(pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size)) }
            size *= 2
            guard size < 1_000_000 else { throw OwnedBrewError("Owned process group is too large to inspect.") }
        }
    }
    /// Read-only recovery probe; it never waits for or signals the recorded process.
    public static func observeRecordedGroup(leader: OwnedProcessIdentity) -> RecordedGroupStatus {
        guard leader.pid > 0, leader.seconds != 0 || leader.micros != 0 else { return .unresolved }
        var info = proc_bsdinfo()
        let length = proc_pidinfo(leader.pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        if length == MemoryLayout<proc_bsdinfo>.size {
            if info.pbi_start_tvsec != leader.seconds || info.pbi_start_tvusec != leader.micros { return .settled }
        } else if errno != ESRCH { return .unresolved }
        guard let pids = try? groupPIDs(leader.pid) else { return .unresolved }
        for pid in pids where pid > 0 {
            var member = proc_bsdinfo()
            let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &member, Int32(MemoryLayout<proc_bsdinfo>.size))
            if size != MemoryLayout<proc_bsdinfo>.size {
                if errno == ESRCH { continue }
                return .unresolved
            }
            guard member.pbi_pgid == UInt32(leader.pid) else { return .unresolved }
            if member.pbi_status == UInt32(SZOMB) { continue }
            guard member.pbi_start_tvsec != 0 || member.pbi_start_tvusec != 0 else { return .unresolved }
            let session = getsid(pid)
            if session < 0 {
                var again = proc_bsdinfo()
                let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &again, Int32(MemoryLayout<proc_bsdinfo>.size))
                if (size == 0 && errno == ESRCH) || (size == MemoryLayout<proc_bsdinfo>.size && again.pbi_status == UInt32(SZOMB)) { continue }
                return .unresolved
            }
            if session == leader.pid { return .live }
            return .unresolved
        }
        return (try? settlementProof(group: leader.pid)) == true ? .settled : .unresolved
    }
    static func sessionProbeVanished(session: pid_t, sessionError: Int32, group: pid_t, groupError: Int32) throws -> Bool {
        if (session < 0 && sessionError != ESRCH) || (group < 0 && groupError != ESRCH) { throw OwnedBrewError("Couldn't verify the owned process session.") }
        return session < 0 || group < 0
    }
    public static func signalMembers(_ members: [OwnedProcessIdentity], leader: OwnedProcessIdentity, signal: Int32) throws {
        let group = leader.pid
        for member in members {
            guard try captureOwnedLeader(group) == leader else { throw OwnedBrewError("Owned leader identity changed before signaling.") }
            var info = proc_bsdinfo()
            let length = proc_pidinfo(member.pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            if length != MemoryLayout<proc_bsdinfo>.size {
                if kill(member.pid, 0) != 0 && errno == ESRCH { continue }
                throw OwnedBrewError("Couldn't revalidate an owned process.")
            }
            guard info.pbi_pgid == UInt32(group), info.pbi_start_tvsec == member.seconds, info.pbi_start_tvusec == member.micros else { throw OwnedBrewError("Owned process identity changed before signaling.") }
            if info.pbi_status == UInt32(SZOMB) { continue }
            let session = getsid(member.pid), sessionError = errno
            let pgid = getpgid(member.pid), groupError = errno
            if try sessionProbeVanished(session: session, sessionError: sessionError, group: pgid, groupError: groupError) {
                // Darwin can report ESRCH while proc_pidinfo still exposes an
                // exiting, not-yet-zombie process. Re-enumerate on the next pass.
                continue
            }
            guard session == group, pgid == group else { throw OwnedBrewError("Owned process session changed before signaling.") }
            var rechecked = proc_bsdinfo()
            let recheckedSize = proc_pidinfo(member.pid, PROC_PIDTBSDINFO, 1, &rechecked, Int32(MemoryLayout<proc_bsdinfo>.size))
            if recheckedSize == 0 && errno == ESRCH { continue }
            guard recheckedSize == MemoryLayout<proc_bsdinfo>.size,
                  rechecked.pbi_pgid == UInt32(group), rechecked.pbi_start_tvsec == member.seconds,
                  rechecked.pbi_start_tvusec == member.micros else { throw OwnedBrewError("Owned process identity changed before signaling.") }
            if rechecked.pbi_status == UInt32(SZOMB) { continue }
            if kill(member.pid, signal) != 0 && errno != ESRCH { throw OwnedBrewError("Couldn't signal an owned process.") }
        }
    }
}
public struct OwnedBrewError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
public struct OwnedBrewLaunchError: LocalizedError, Sendable {
    public let code: Int32
    public var errorDescription: String? { "Couldn't start Homebrew: \(String(cString: strerror(code)))." }
}

/// Conservative structural and destination checks for both sides of a cask upgrade.
/// The caller must establish identity and validate effective destination configuration.
public struct SudoClassifier: Sendable {
    public init() {}
    public func reason(newDefinition: Data, savedDefinition: Data, receipt: Data, stagedDirectory: URL, destinations: [String: URL]) -> String? {
        guard let new = (try? JSONSerialization.jsonObject(with: newDefinition)) as? [String: Any],
              let saved = (try? JSONSerialization.jsonObject(with: savedDefinition)) as? [String: Any],
              let tab = (try? JSONSerialization.jsonObject(with: receipt)) as? [String: Any],
              Set(saved.keys).isSubset(of: ["artifacts", "version", "url_specs"]),
              let flight = tab["uninstall_flight_blocks"] as? NSNumber,
              CFGetTypeID(flight) == CFBooleanGetTypeID(), !flight.boolValue,
              let oldTokens = new["old_tokens"] as? [String], oldTokens.isEmpty,
              let newArtifacts = new["artifacts"] as? [[String: Any]],
              let installedArtifacts = tab["uninstall_artifacts"] as? [[String: Any]],
              let depends = new["depends_on"] as? [String: Any] else { return "Homebrew metadata couldn't be verified." }
        if let version = saved["version"], !(version is String) { return "The saved cask version couldn't be read." }
        if let specs = saved["url_specs"] {
            guard let fields = specs as? [String: Any], Set(fields.keys).isSubset(of: ["only_path"]),
                  fields.values.allSatisfy({ $0 is String }) else { return "The saved cask URL settings couldn't be read." }
        }
        if let casks = depends["cask"], !(casks is NSNull) {
            guard let array = casks as? [Any], array.isEmpty else { return "The cask has cask dependencies." }
        }
        let oldArtifacts: [[String: Any]]
        if installedArtifacts.isEmpty {
            guard let explicit = saved["artifacts"] as? [[String: Any]], explicit.isEmpty else { return "The installed artifacts couldn't be verified." }
            oldArtifacts = explicit
        } else {
            if let value = saved["artifacts"] {
                guard let inline = value as? [[String: Any]], installedArtifacts.allSatisfy({ receiptEntry in
                    inline.contains { entry in
                        let left = receiptEntry.filter { $0.key != "target" } as NSDictionary
                        let right = entry.filter { $0.key != "target" }
                        return left.isEqual(to: right)
                    }
                }) else { return "The installed artifacts are ambiguous." }
                oldArtifacts = installedArtifacts + inline
            } else { oldArtifacts = installedArtifacts }
        }
        let allowed: Set<String> = ["app", "suite", "binary", "manpage", "font", "stage_only", "bash_completion", "fish_completion", "zsh_completion", "uninstall", "zap", "generate_completions_from_executable"]
        let links: Set<String> = ["binary", "manpage", "bash_completion", "fish_completion", "zsh_completion"]
        let directives: Set<String> = ["quit", "signal", "login_item", "trash", "on_upgrade"]
        for list in [newArtifacts, oldArtifacts] {
            // Apps this list places, which an absolute binary or completion executable may live inside.
            let apps = list.compactMap { entry -> String? in
                guard Set(entry.keys).subtracting(["target"]) == ["app"], let args = entry["app"] as? [Any], args.count == 1,
                      let name = args.first as? String, Self.plainFileName(name) else { return nil }
                return name
            }
            for entry in list {
                let keys = Set(entry.keys).subtracting(["target"])
                guard keys.count == 1, let kind = keys.first, allowed.contains(kind) else { return "An artifact may require interactive installation." }
                if kind == "zap" {
                    // Homebrew never runs zap on upgrade, so its directives don't affect the route.
                    guard entry["target"] == nil else { return "An uninstall directive may require elevated access." }
                    continue
                }
                if kind == "uninstall" {
                    guard entry["target"] == nil, let array = entry[kind] as? [[String: Any]], !array.isEmpty,
                          array.allSatisfy({ !$0.isEmpty && Set($0.keys).isSubset(of: directives) && $0.allSatisfy { Self.validDirective($0.key, $0.value) } }) else { return "An uninstall directive may require elevated access." }
                    continue
                }
                if kind == "stage_only" {
                    guard entry["target"] == nil, let args = entry[kind] as? [Any], args.count == 1,
                          let value = args.first as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue else { return "An artifact has invalid metadata." }
                    continue
                }
                if kind == "generate_completions_from_executable" {
                    if let reason = Self.generatedCompletionsReason(entry, apps: apps, stagedDirectory: stagedDirectory, destinations: destinations) { return reason }
                    continue
                }
                guard let args = entry[kind] as? [Any], let source = args.first as? String, let base = destinations[kind] else { return "An artifact destination couldn't be verified." }
                let name: String
                var appSource: String?
                if kind == "binary" {
                    var rename: String?
                    if args.count == 2 {
                        guard let options = args[1] as? [String: Any], options.count == 1, let value = options["target"] as? String,
                              Self.plainFileName(value) else { return "An artifact destination couldn't be verified." }
                        rename = value
                    }
                    guard args.count == 1 || rename != nil, let resolved = Self.binarySource(source, apps: apps, appDirectory: destinations["app"]) else { return "An artifact destination couldn't be verified." }
                    name = rename ?? resolved.name
                    appSource = resolved.absolutePath
                } else if links.contains(kind) {
                    guard args.count == 1, Self.relativeStagedPath(source) else { return "An artifact destination couldn't be verified." }
                    name = (source as NSString).lastPathComponent
                } else {
                    guard args.count == 1, !source.isEmpty, source != ".", source != "..", source == (source as NSString).lastPathComponent else { return "An artifact destination couldn't be verified." }
                    name = source
                }
                guard let target = Self.destination(kind, name: name, base: base) else { return "A manpage section couldn't be verified." }
                if let reported = entry["target"] {
                    guard let path = reported as? String, URL(fileURLWithPath: path).standardizedFileURL.path == target.standardizedFileURL.path else { return "An artifact has a custom destination." }
                }
                if let reason = Self.destinationReason(target, link: links.contains(kind), app: kind == "app" || kind == "suite", stagedDirectory: stagedDirectory, appSource: appSource, creatingDirectory: false) { return reason }
            }
        }
        return nil
    }
    /// Checks a `generate_completions_from_executable` entry: the shape Homebrew serializes, the executable, and each output.
    private static func generatedCompletionsReason(_ entry: [String: Any], apps: [String], stagedDirectory: URL, destinations: [String: URL]) -> String? {
        let invalid = "An artifact has invalid metadata."
        guard entry["target"] == nil, let args = entry["generate_completions_from_executable"] as? [Any], args.count >= 2,
              args.dropLast().allSatisfy({ $0 is String }),
              let options = args.last as? [String: Any], Set(options.keys).isSubset(of: ["base_name", "shell_parameter_format", "shells"]),
              let shells = options["shells"] as? [String], !shells.isEmpty,
              shells.allSatisfy({ ["bash", "zsh", "fish", "pwsh"].contains($0) }) else { return invalid }
        var baseName: String?
        if let value = options["base_name"], !(value is NSNull) {
            guard let name = value as? String, plainFileName(name) else { return invalid }
            baseName = name
        }
        if let format = options["shell_parameter_format"], !(format is NSNull), !(format is String) { return invalid }
        guard let executable = args.first as? String, let source = binarySource(executable, apps: apps, appDirectory: destinations["app"]) else { return "An artifact destination couldn't be verified." }
        let name = baseName ?? source.name
        for shell in shells {
            let kind = shell + "_completion"
            guard let base = destinations[kind], let target = destination(kind, name: name, base: base) else { return "An artifact destination couldn't be verified." }
            if let reason = destinationReason(target, link: true, app: false, stagedDirectory: stagedDirectory, appSource: nil, creatingDirectory: true) { return reason }
        }
        return nil
    }
    /// The installed path for an artifact `name` of `kind` under `base`, renamed as Homebrew does; nil for an unsupported manpage section.
    private static func destination(_ kind: String, name: String, base: URL) -> URL? {
        let stem = (name as NSString).deletingPathExtension
        switch kind {
        case "manpage":
            let uncompressed = name.hasSuffix(".gz") ? String(name.dropLast(3)) : name
            let section = (uncompressed as NSString).pathExtension
            guard ["1", "2", "3", "4", "5", "6", "7", "8", "n", "l"].contains(section) else { return nil }
            return base.appendingPathComponent("man\(section)").appendingPathComponent(name)
        case "bash_completion": return base.appendingPathComponent(stem)
        case "fish_completion": return base.appendingPathComponent(name.hasSuffix(".fish") ? name : stem + ".fish")
        case "zsh_completion": return base.appendingPathComponent(name.hasPrefix("_") ? name : "_" + stem)
        case "pwsh_completion": return base.appendingPathComponent(name.hasPrefix("_") && name.hasSuffix(".ps1") ? name : "_" + stem + ".ps1")
        default: return base.appendingPathComponent(name)
        }
    }
    /// Checks that `target` can be replaced without elevated access. A link kind accepts an existing link into the
    /// stage, or, with `appSource`, one resolving to that source. `creatingDirectory` accepts a missing parent
    /// directory when its nearest existing ancestor is a writable directory. `app` marks an `app` or `suite` destination,
    /// whose removal failure may be macOS App Management rather than file permissions.
    private static func destinationReason(_ target: URL, link: Bool, app: Bool, stagedDirectory: URL, appSource: String?, creatingDirectory: Bool) -> String? {
        var directory = target.deletingLastPathComponent(), info = stat(), missing = false
        while creatingDirectory, directory.path != "/", lstat(directory.path, &info) != 0, errno == ENOENT {
            directory = directory.deletingLastPathComponent()
            missing = true
        }
        if missing {
            guard stat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return "An artifact destination isn't writable." }
        }
        guard access(directory.path, W_OK | X_OK) == 0 else { return "An artifact destination isn't writable." }
        if lstat(target.path, &info) == 0 {
            guard info.st_uid == getuid() else { return "An existing artifact has another owner." }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                guard link else { return "An existing artifact is a symbolic link." }
                let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path
                let stage = stagedDirectory.resolvingSymlinksInPath().standardizedFileURL.path
                let source = appSource.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }
                guard resolved.hasPrefix(stage + "/") || resolved == source else { return "An existing link points outside this cask." }
            } else if !link, !removableTree(target) {
                if app, let reason = appManagementReason(owner: info.st_uid, mode: info.st_mode, accessError: { access(target.path, W_OK) == 0 ? 0 : errno }) { return reason }
                return "An existing artifact can't be removed without elevated access."
            }
        } else if errno != ENOENT { return "An artifact destination couldn't be inspected." }
        return nil
    }
    /// macOS App Management denies writes to some apps with `EPERM` even when the current user owns them and holds the
    /// owner-write bit. Returns the reason naming that permission when `owner`, `mode` and `accessError` (the `errno`
    /// of a failed write `access` on the app, or 0) show exactly that; nil otherwise.
    static func appManagementReason(owner: uid_t, mode: mode_t, accessError: () -> Int32) -> String? {
        guard owner == getuid(), mode & S_IWUSR != 0, accessError() == EPERM else { return nil }
        return "macOS App Management permission is needed to replace this app. Allow Brew Version in System Settings, Privacy & Security, App Management."
    }
    /// A binary source: a relative staged path, or an absolute path strictly inside one of `apps` under `appDirectory`.
    /// Homebrew uses an absolute source as written, so it is checked raw, never standardized.
    /// Returns the source's file name and, for an absolute source, the path itself.
    private static func binarySource(_ source: String, apps: [String], appDirectory: URL?) -> (name: String, absolutePath: String?)? {
        if relativeStagedPath(source) { return ((source as NSString).lastPathComponent, nil) }
        guard source.hasPrefix("/"), plainComponents(source.dropFirst()), let appDirectory else { return nil }
        guard apps.contains(where: { source.hasPrefix(appDirectory.appendingPathComponent($0).path + "/") }) else { return nil }
        return ((source as NSString).lastPathComponent, source)
    }
    /// A non-empty path relative to the stage whose components are all non-empty and neither `.` nor `..`.
    private static func relativeStagedPath(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.hasPrefix("~") && plainComponents(Substring(path))
    }
    /// A non-empty path whose `/`-separated components are all non-empty and neither `.` nor `..`.
    private static func plainComponents(_ path: Substring) -> Bool {
        !path.isEmpty && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
    /// A single file name: non-empty, no `/`, not `.` or `..`, and not starting with `~`.
    static func plainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".." && !name.hasPrefix("~")
    }
    static func removableTree(_ root: URL) -> Bool {
        func inspect(_ url: URL) -> Bool {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == getuid() else { return false }
            if (info.st_mode & S_IFMT) == S_IFREG { return access(url.path, R_OK) == 0 }
            guard (info.st_mode & S_IFMT) == S_IFDIR else { return true }
            guard access(url.path, W_OK | X_OK) == 0,
                  let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) else { return false }
            return children.allSatisfy(inspect)
        }
        return inspect(root)
    }
    private static func validDirective(_ key: String, _ value: Any) -> Bool {
        func strings(_ value: Any) -> [String]? {
            if let string = value as? String, !string.isEmpty { return [string] }
            guard let array = value as? [String], !array.isEmpty, array.allSatisfy({ !$0.isEmpty }) else { return nil }
            return array
        }
        if key == "signal" {
            guard let pairs = value as? [[String]], !pairs.isEmpty else { return false }
            return pairs.allSatisfy { $0.count == 2 && $0.allSatisfy { !$0.isEmpty } }
        }
        guard let values = strings(value) else { return false }
        if key == "on_upgrade" { return Set(values).isSubset(of: ["quit", "signal", "login_item", "trash"]) }
        return true
    }
}

public enum CaskInfoMatcher {
    /// Returns only unambiguous requested records with mutually consistent identity fields.
    public static func match(_ data: Data, requested: [PackageName], complete: Bool) -> [PackageName: Data] {
        guard complete, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = root["casks"] as? [[String: Any]] else { return [:] }
        var matched: [PackageName: Data] = [:], invalid = Set<PackageName>()
        let targets = Set(requested)
        func candidates(_ item: [String: Any]) -> Set<PackageName> {
            var implicated: Set<PackageName> = []
            if let token = item["token"] as? String {
                let sameToken = targets.filter { $0.shortName == token }
                if let rawTap = item["tap"] as? String, let tap = TapName(canonical: rawTap) {
                    let narrowed = sameToken.filter { ($0.tap?.description ?? "homebrew/cask") == tap.description }
                    implicated.formUnion(narrowed.isEmpty ? sameToken : narrowed)
                } else {
                    implicated.formUnion(sameToken)
                }
            }
            if let full = item["full_token"] as? String { implicated.formUnion(targets.filter { $0.rawValue == full }) }
            return implicated
        }
        for item in items {
            guard let token = item["token"] as? String,
                  let rawTap = item["tap"] as? String, let tap = TapName(canonical: rawTap),
                  let full = item["full_token"] as? String else {
                let affected = candidates(item)
                guard !affected.isEmpty else { return [:] }
                invalid.formUnion(affected)
                continue
            }
            let name: PackageName?
            if tap.description == "homebrew/cask" { name = PackageName(token) }
            else if tap.isOfficial { name = nil }
            else { name = PackageName(tap: tap, shortName: token) }
            guard let name, full == name.rawValue, name.shortName == token else {
                let affected = candidates(item)
                guard !affected.isEmpty else { return [:] }
                invalid.formUnion(affected)
                continue
            }
            guard targets.contains(name) else { continue }
            if matched[name] != nil { invalid.insert(name); continue }
            guard let encoded = try? JSONSerialization.data(withJSONObject: item) else { invalid.insert(name); continue }
            matched[name] = encoded
        }
        for name in invalid { matched.removeValue(forKey: name) }
        return matched
    }
}

public enum UpgradeSummary {
    public static func format(_ results: [(PackageName, UpgradeOutcome)], problem: String?) -> String {
        if let problem { return problem }
        let upgraded = results.filter { if case .upgraded = $0.1 { true } else { false } }.count
        if results.count == 1, case .upgraded(let version) = results[0].1 { return "Upgraded \(results[0].0.rawValue) to \(version)." }
        if results.count == 1, results[0].1 == .alreadyCurrent { return "\(results[0].0.rawValue) is already up to date." }
        var pieces = ["Upgraded \(upgraded) of \(results.count)."]
        let failed = results.filter { if case .failed = $0.1 { true } else { false } }.count
        let password = results.filter { if case .needsPassword = $0.1 { true } else { false } }.count
        let unverified = results.filter { if case .completedUnverified = $0.1 { true } else { false } }.count
        let unchanged = results.filter { if case .nothingToUpgrade = $0.1 { true } else { $0.1 == .alreadyCurrent } }.count
        let unattempted = results.filter { if case .notAttempted = $0.1 { true } else { false } }.count
        if failed > 0 { pieces.append("\(failed) failed.") }
        if password > 0 { pieces.append("\(password) \(password == 1 ? "needs" : "need") your password.") }
        if unverified > 0 { pieces.append("\(unverified) unverified.") }
        if unchanged > 0 { pieces.append("\(unchanged) unchanged.") }
        if unattempted > 0 { pieces.append("\(unattempted) not attempted.") }
        return pieces.joined(separator: " ")
    }
}

public struct PackageID: Hashable, Sendable {
    public let kind: PackageKind
    public let name: PackageName
    public init(kind: PackageKind, name: PackageName) { self.kind = kind; self.name = name }
}
public enum UpgradeScope: Equatable, Sendable {
    case all
    case package(PackageID)
    case retry(UUID)
}
public struct UpgradeTarget: Sendable {
    public let listing: Listing
    public let baseline: UpgradeObservation
    public let caskfile: URL?
    public let versionScheme: Int?
    public var id: PackageID { PackageID(kind: listing.kind, name: listing.name) }
    public var isAdmitted: Bool {
        guard case .verified(let version) = baseline else { return false }
        if listing.kind == .cask { return caskfile != nil }
        return version.map { !$0.isEmpty } ?? false
    }
    public init(listing: Listing, baseline: UpgradeObservation, caskfile: URL? = nil, versionScheme: Int? = nil) {
        self.listing = listing; self.baseline = baseline; self.caskfile = caskfile; self.versionScheme = versionScheme
    }
}
public enum UpgradePhase: Equatable, Sendable { case preparing, running, inTerminal, finished }
public enum UpgradeRoute: Equatable, Sendable {
    case silent
    case terminal(package: PackageID?, reason: String?)
}
public struct UpgradeStepEvidence: Sendable {
    public let started: Bool
    public let exitCode: Int32?
    public let seconds: TimeInterval?
    public let outputRange: Range<Int>?
    public let interrupted: Bool
    public let timedOut: Bool
    public let diagnostic: String?
    var cask: CaskStep?
    public let noSudoRefusal: Bool
    public init(started: Bool, exitCode: Int32?, seconds: TimeInterval?, outputRange: Range<Int>?, interrupted: Bool, timedOut: Bool, diagnostic: String?, noSudoRefusal: Bool = false) {
        self.started = started; self.exitCode = exitCode; self.seconds = seconds; self.outputRange = outputRange
        self.interrupted = interrupted; self.timedOut = timedOut; self.diagnostic = diagnostic; self.noSudoRefusal = noSudoRefusal
    }
}
@Observable @MainActor public final class UpgradeRun {
    public let id: UUID
    public let scope: UpgradeScope
    public private(set) var targets: [UpgradeTarget]
    private var admissionInstalled = false
    public func installAdmission(_ admitted: [UpgradeTarget]) {
        precondition(!admissionInstalled && phase == .preparing && logURL == nil)
        precondition(admitted.map(\.id) == targets.map(\.id))
        targets = admitted
        admissionInstalled = true
    }
    public let startedAt: Date
    var cancelled = false
    public var phase: UpgradePhase = .preparing
    public var route: UpgradeRoute?
    public var outcomes: [PackageID: UpgradeOutcome]
    public var steps: [PackageID: UpgradeStepEvidence] = [:]
    var decisionReasons: [PackageID: String] = [:]
    public var preparationRetry: Bool { problem != nil && steps.values.allSatisfy { $0.cask?.skipped == true } }
    public var currentIndex: Int?
    public var problem: String?
    public var logURL: URL?
    public var terminalState: TerminalHandoffState?
    public init(scope: UpgradeScope, targets: [UpgradeTarget], startedAt: Date = Date()) {
        id = UUID(); self.scope = scope; self.targets = targets; self.startedAt = startedAt
        outcomes = Dictionary(targets.map { ($0.id, UpgradeOutcome.notAttempted) }, uniquingKeysWith: { first, _ in first })
    }
}
@MainActor public protocol TerminalRecovering: AnyObject {
    func recoverTerminalHandoffs() async throws -> [TerminalRecovery]
    func terminalRecoveryProgress(_ recovery: TerminalRecovery) async throws -> TerminalRecovery
    func finishTerminalRecovery(_ recovery: TerminalRecovery) async throws
}
@MainActor public protocol BrewUpgrading: TerminalRecovering {
    func observe(_ id: PackageID) async -> UpgradeInstallationEvidence
    func beginRun(_ run: UpgradeRun) async throws
    func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence
    func route(_ run: UpgradeRun) async throws -> UpgradeRoute
    func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence
    func interrupt(_ run: UpgradeRun)
    func finishRun(_ run: UpgradeRun) throws
    func startInTerminal(_ run: UpgradeRun) async throws
    func terminalProgress(_ run: UpgradeRun) async throws
    func finishTerminal(_ run: UpgradeRun) async throws
}
public extension TerminalRecovering {
    func recoverTerminalHandoffs() async throws -> [TerminalRecovery] { [] }
    func terminalRecoveryProgress(_ recovery: TerminalRecovery) async throws -> TerminalRecovery { recovery }
    func finishTerminalRecovery(_ recovery: TerminalRecovery) async throws {}
}

@MainActor public final class LiveTerminalRecovery: TerminalRecovering {
    private let logStore: UpgradeLogStore
    public init(logStore: UpgradeLogStore) { self.logStore = logStore }
    public func recoverTerminalHandoffs() async throws -> [TerminalRecovery] {
        var found: [TerminalRecovery] = []
        for store in try logStore.terminalHandoffs() {
            do {
                if try !store.hasPending(), try store.resolution() == nil { try store.remove(); continue }
                if try store.hasUnclaimedMalformedPending(), try store.cancelMalformedPending() { try store.remove(); continue }
            } catch {
                found.append(TerminalRecovery(name: store.directory.lastPathComponent, logURL: nil, state: .unresolved, problem: error.localizedDescription))
                continue
            }
            found.append(await recovery(store))
        }
        if !found.contains(where: { $0.logURL == nil && [.pending, .busy, .unresolved].contains($0.state) }) {
            do { try logStore.prune(protecting: Set(found.compactMap(\.logURL))) }
            catch { NSLog("Brew Version upgrade log retention failed: %@", error.localizedDescription) }
        }
        return found
    }
    private func recovery(_ store: TerminalHandoffStore) async -> TerminalRecovery {
        let name = store.directory.lastPathComponent
        do {
            let boot = try TerminalProcessProbe.bootSession()
            if try store.pendingBoot() != boot {
                let log = try? store.readManifest().log
                let url = log.map { URL(fileURLWithPath: $0).standardizedFileURL }.flatMap { $0.deletingLastPathComponent().standardizedFileURL == logStore.directory.standardizedFileURL ? $0 : nil }
                return TerminalRecovery(name: name, logURL: url, state: .incomplete)
            }
            let manifest = try store.readManifest()
            let log = URL(fileURLWithPath: manifest.log).standardizedFileURL
            guard log.deletingLastPathComponent().standardizedFileURL == logStore.directory.standardizedFileURL else { throw OwnedBrewError("Invalid recovered transcript path.") }
            return TerminalRecovery(name: name, logURL: log, state: try store.observe(boot: boot))
        } catch { return TerminalRecovery(name: name, logURL: nil, state: .unresolved, problem: error.localizedDescription) }
    }
    public func terminalRecoveryProgress(_ recovered: TerminalRecovery) async throws -> TerminalRecovery {
        await recovery(TerminalHandoffStore(logStore: logStore, name: recovered.name))
    }
    public func finishTerminalRecovery(_ recovered: TerminalRecovery) async throws {
        let current = try await terminalRecoveryProgress(recovered)
        guard ![TerminalHandoffState.pending, .busy, .unresolved].contains(current.state) else { throw OwnedBrewError("The Terminal handoff is still active.") }
        try TerminalHandoffStore(logStore: logStore, name: current.name).remove()
    }
}

@MainActor public final class LiveBrewUpgrader: BrewUpgrading {
    private let executable: URL
    private let prefix: HomebrewPrefix
    private let logStore: UpgradeLogStore
    private let environmentProvider: @Sendable () -> [String: String]
    private let policy: BrewCommandPolicy
    private var installedElsewhere: (@Sendable (PackageID) -> Bool)?
    private let readObservation: @Sendable (PackageID) -> UpgradeInstallationEvidence
    private let runnerFactory: @Sendable () -> any OwnedCommandRunning
    private var runners: [UUID: any OwnedCommandRunning] = [:]
    private var activeRuns: [UUID: UpgradeRun] = [:]
    private var prepared: Set<UUID> = []
    private var approvedRoutes: [UUID: UpgradeRoute] = [:]
    private var bindings: [UUID: [PackageID: CaskBinding]] = [:]
    private var approvedCasks: [UUID: [PackageID: Data]] = [:]
    private var approvedCaskOptions: [UUID: String] = [:]
    private var inFlight: Set<UUID> = []
    private var activeSteps: [UUID: UUID] = [:]
    private var terminals: [UUID: TerminalHandoffStore] = [:]
    private let terminalOpener: (@MainActor @Sendable (URL) async throws -> Void)?
    private let terminalHelper: URL
    private let applications: URL

    public init(executable: URL, prefix: HomebrewPrefix, logStore: UpgradeLogStore, applications: URL = URL(fileURLWithPath: "/Applications"), environment: [String: String]? = nil, environmentProvider: (@Sendable () -> [String: String])? = nil, systemConfig: URL = URL(fileURLWithPath: "/etc/homebrew/brew.env"), runnerFactory: @escaping @Sendable () -> any OwnedCommandRunning = { OwnedBrewRunner() }, terminalOpener: (@MainActor @Sendable (URL) async throws -> Void)? = nil, terminalHelper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/BrewVersionTerminal"), observe: @escaping @Sendable (PackageID) -> UpgradeInstallationEvidence) {
        self.executable = executable; self.prefix = prefix; self.logStore = logStore; self.applications = applications
        self.terminalOpener = terminalOpener; self.terminalHelper = terminalHelper
        self.environmentProvider = environmentProvider ?? { environment ?? ProcessInfo.processInfo.environment }
        self.policy = BrewCommandPolicy(prefix: prefix.root, systemConfig: systemConfig); self.readObservation = observe; self.runnerFactory = runnerFactory
    }
    public static func live(prefixes: [HomebrewPrefix], home: URL, reader: InstalledReader, terminalOpener: (@MainActor @Sendable (URL) async throws -> Void)? = nil) -> LiveBrewUpgrader? {
        guard let executable = BrewCommandSupport.executable(in: prefixes),
              let prefix = prefixes.first(where: { $0.root.appendingPathComponent("bin/brew") == executable }) else { return nil }
        let upgrader = LiveBrewUpgrader(executable: executable, prefix: prefix, logStore: UpgradeLogStore(home: home), terminalOpener: terminalOpener) { id in
            reader.upgradeObservation(id.name, kind: id.kind, prefix: prefix)
        }
        upgrader.installedElsewhere = { id in
            prefixes.filter { $0.root.resolvingSymlinksInPath().standardizedFileURL != prefix.root.resolvingSymlinksInPath().standardizedFileURL }.contains { other in
                if case .verified = reader.upgradeObservation(id.name, kind: id.kind, prefix: other).observation { return true }
                return false
            }
        }
        return upgrader
    }
    public func observe(_ id: PackageID) async -> UpgradeInstallationEvidence {
        // Only admission, before beginRun, needs the other-installation diagnostic.
        let read = readObservation, elsewhere = activeRuns.isEmpty ? installedElsewhere : nil
        return await Task.detached {
            let selected = read(id)
            guard let elsewhere, selected.observation == .absent || selected.observation == .differentIdentity else { return selected }
            return UpgradeInstallationEvidence(observation: selected.observation, installedInOtherPrefix: elsewhere(id))
        }.value
    }
    public func beginRun(scope: UpgradeScope, targets: [UpgradeTarget]) async throws -> UpgradeRun {
        let run = UpgradeRun(scope: scope, targets: targets)
        try await beginRun(run)
        return run
    }
    public func beginRun(_ run: UpgradeRun) async throws {
        guard runners[run.id] == nil else { throw OwnedBrewError("This upgrade run has already begun.") }
        guard try logStore.terminalHandoffs().isEmpty else { throw OwnedBrewError("A Terminal handoff must be reconciled before starting another upgrade.") }
        let protected = Set(activeRuns.values.filter { $0.phase != .finished }.compactMap(\.logURL))
        let url = try logStore.reserve(at: run.startedAt, protecting: protected)
        let ids = run.targets.map { "\($0.id.kind.rawValue):\($0.id.name.rawValue)" }.joined(separator: ", ")
        _ = try logStore.append(Data("Brew Version \(BrewVersionRelease.version)\nStarted: \(ISO8601DateFormatter().string(from: run.startedAt))\nTargets: \(ids)\n".utf8), to: url)
        try logStore.sync(url)
        run.logURL = url; runners[run.id] = runnerFactory(); activeRuns[run.id] = run
    }
    public func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence {
        prepared.remove(run.id); approvedRoutes.removeValue(forKey: run.id); bindings.removeValue(forKey: run.id); approvedCasks.removeValue(forKey: run.id); approvedCaskOptions.removeValue(forKey: run.id)
        guard run.targets.contains(where: \.isAdmitted) else { throw OwnedBrewError("No target installation could be verified.") }
        let result = try await step(["update"], run: run, afterUpdate: false, timeout: 180).evidence
        guard runners[run.id] != nil else { throw OwnedBrewError("This upgrade run is no longer active.") }
        if result.started && result.exitCode == 0 && !result.interrupted && !result.timedOut { prepared.insert(run.id) }
        return result
    }
    private func prepareCasks(_ casks: [UpgradeTarget], run: UpgradeRun) async throws -> [PackageName: Data] {
        let result = try await step(["info", "--json=v2", "--cask"] + casks.map { $0.id.name.rawValue }, run: run, afterUpdate: true, timeout: 60)
        guard prepared.contains(run.id), !result.evidence.interrupted else { throw OwnedBrewError("Upgrade stopped.") }
        guard inFlight.insert(run.id).inserted else { throw OwnedBrewError("An upgrade command is already running.") }
        defer { inFlight.remove(run.id) }
        let options = result.effectiveEnvironment?["HOMEBREW_CASK_OPTS"] ?? ""
        let read = readObservation, selected = prefix, apps = applications
        let (matches, preparedBindings) = await Task.detached {
            var bindings: [PackageID: CaskBinding] = [:]
            var matches: [PackageName: Data] = [:]
            if result.evidence.started, result.evidence.exitCode == 0, !result.evidence.timedOut, let output = result.output {
                matches = CaskInfoMatcher.match(output.stdout, requested: casks.map { $0.id.name }, complete: output.stdoutComplete)
                for target in casks {
                    guard let record = matches[target.id.name] else { continue }
                    bindings[target.id] = CaskBinding(target: target, definition: record, prefix: selected, applications: apps,
                                                      options: options, observation: read(target.id))
                }
            }
            return (matches, bindings)
        }.value
        guard prepared.contains(run.id), runners[run.id] != nil else { throw OwnedBrewError("Upgrade stopped.") }
        bindings[run.id] = preparedBindings
        approvedCaskOptions[run.id] = options
        return matches
    }
    public func route(_ run: UpgradeRun) async throws -> UpgradeRoute {
        guard runners[run.id] != nil, prepared.contains(run.id) else { throw OwnedBrewError("Homebrew preparation hasn't succeeded.") }
        let casks = run.targets.filter { $0.id.kind == .cask && $0.isAdmitted }
        if !casks.isEmpty {
            let matches = try await prepareCasks(casks, run: run)
            guard inFlight.insert(run.id).inserted else { throw OwnedBrewError("An upgrade command is already running.") }
            defer { inFlight.remove(run.id) }
            let commandPolicy = policy, environment = environmentProvider, read = readObservation, selectedPrefix = prefix, apps = applications
            let infoOptions = approvedCaskOptions[run.id] ?? ""
            let checked = try await Task.detached { () throws -> (UpgradeRoute, [PackageID: Data]) in
                let effective = try commandPolicy.effectiveEnvironment(inheriting: BrewCommandSupport.environment(inheriting: environment()), afterUpdate: true, silent: true)
                let options = effective["HOMEBREW_CASK_OPTS"] ?? ""
                if options != infoOptions { return (.terminal(package: casks[0].id, reason: "Homebrew cask options changed during preflight."), [:]) }
                var verified: [PackageID: Data] = [:]
                for candidate in casks {
                    guard let definition = matches[candidate.id.name] else { return (.terminal(package: candidate.id, reason: "Homebrew cask metadata couldn't be verified."), [:]) }
                    if let reason = CaskPreflight.reason(target: candidate, definition: definition, prefix: selectedPrefix, applications: apps, effectiveEnvironment: effective, observation: read(candidate.id)) {
                        return (.terminal(package: candidate.id, reason: reason), [:])
                    }
                    verified[candidate.id] = definition
                }
                return (.silent, verified)
            }.value
            guard prepared.contains(run.id), runners[run.id] != nil else { throw OwnedBrewError("Upgrade stopped.") }
            run.route = checked.0; approvedRoutes[run.id] = checked.0; approvedCasks[run.id] = checked.1
            return checked.0
        }
        run.route = .silent; approvedRoutes[run.id] = .silent; return .silent
    }
    public func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence {
        guard let selected = run.targets.first(where: { $0.id == target.id }), selected.isAdmitted,
              case .verified(let version?) = selected.baseline, !version.isEmpty else { throw OwnedBrewError("The target installation couldn't be verified.") }
        guard prepared.contains(run.id), approvedRoutes[run.id] == .silent else { throw OwnedBrewError("The run isn't approved for silent execution.") }
        run.phase = .running
        let evidence: UpgradeStepEvidence
        let definition = approvedCasks[run.id]?[selected.id], options = approvedCaskOptions[run.id], observer = readObservation, selectedPrefix = prefix, apps = applications
        if selected.id.kind == .cask && definition == nil { throw OwnedBrewError("The cask hasn't passed preflight.") }
        do { evidence = try await step(BrewCommandPolicy.upgradeArguments(kind: selected.id.kind, name: selected.id.name), run: run, afterUpdate: true, timeout: nil, targetID: selected.id, binding: bindings[run.id]?[selected.id], admission: selected, extraValidation: { effective in
            if definition != nil && options != (effective["HOMEBREW_CASK_OPTS"] ?? "") { throw BrewCommandPolicyError("Homebrew cask options changed after preflight.") }
            if let definition, let reason = CaskPreflight.reason(target: selected, definition: definition, prefix: selectedPrefix, applications: apps, effectiveEnvironment: effective, observation: observer(selected.id)) {
                throw BrewCommandPolicyError(reason)
            }
        }).evidence }
        catch {
            prepared.remove(run.id); approvedRoutes.removeValue(forKey: run.id)
            run.problem = error.localizedDescription
            throw error
        }
        guard runners[run.id] != nil else { throw OwnedBrewError("This upgrade run is no longer active.") }
        run.steps[selected.id] = evidence
        return evidence
    }
    public func interrupt(_ run: UpgradeRun) { prepared.remove(run.id); approvedRoutes.removeValue(forKey: run.id); bindings.removeValue(forKey: run.id); approvedCasks.removeValue(forKey: run.id); approvedCaskOptions.removeValue(forKey: run.id); runners[run.id]?.interrupt() }
    public func finishRun(_ run: UpgradeRun) throws {
        guard !inFlight.contains(run.id) else { throw OwnedBrewError("The upgrade command is still running.") }
        guard terminals[run.id] == nil else { throw OwnedBrewError("The Terminal handoff is still active.") }
        prepared.remove(run.id); approvedRoutes.removeValue(forKey: run.id); bindings.removeValue(forKey: run.id); approvedCasks.removeValue(forKey: run.id); approvedCaskOptions.removeValue(forKey: run.id)
        runners.removeValue(forKey: run.id); activeRuns.removeValue(forKey: run.id)
        run.phase = .finished
    }
    public func startInTerminal(_ run: UpgradeRun) async throws {
        guard runners[run.id] != nil, prepared.contains(run.id), terminals[run.id] == nil, let log = run.logURL else { throw OwnedBrewError("This run isn't ready for Terminal.") }
        let targets = run.targets.filter(\.isAdmitted)
        guard !targets.isEmpty else { throw OwnedBrewError("No target installation could be verified.") }
        guard let terminalOpener else { throw OwnedBrewError("Terminal isn't available.") }
        let casks = targets.filter { $0.id.kind == .cask }
        if !casks.isEmpty, bindings[run.id] == nil {
            // A forced retry bypasses routing, but still needs fresh definitions.
            _ = try await prepareCasks(casks, run: run)
        }
        guard !run.cancelled else { return }
        let contexts = targets.map { target -> TerminalCaskContext? in
            guard approvedCaskOptions[run.id] == "", let binding = bindings[run.id]?[target.id] else { return nil }
            return TerminalCaskContext(binding: binding, target: target)
        }
        let store = try logStore.createTerminalHandoff()
        var retired = false
        do {
            let manifest = TerminalManifest(executable: executable.path, prefix: prefix.root.path, systemConfig: policy.systemConfig.path, log: log.path, arguments: targets.map { BrewCommandPolicy.upgradeArguments(kind: $0.id.kind, name: $0.id.name) },
                                            contexts: contexts.contains { $0 != nil } ? contexts : nil)
            try store.writeManifest(manifest)
            let command = try store.writeCommand(helper: terminalHelper)
            let boot = try TerminalProcessProbe.bootSession()
            try store.publish(TerminalHandoffPending(createdAt: Date(), boot: boot))
            terminals[run.id] = store; run.phase = .inTerminal; run.terminalState = .pending
            do { try await terminalOpener(command) }
            catch {
                let openError = error
                do {
                    if try store.resolve(.cancelled, at: Date(), boot: boot) {
                        run.terminalState = .cancelled; terminals.removeValue(forKey: run.id); retired = true; try? store.remove()
                        throw openError
                    }
                    try await terminalProgress(run)
                } catch {
                    if retired { throw error }
                    run.terminalState = .unresolved
                    run.problem = "Couldn't open Terminal or verify the handoff: \(openError.localizedDescription); \(error.localizedDescription)"
                }
            }
        } catch {
            if terminals[run.id] == nil && !retired { try? store.remove() }
            throw error
        }
    }
    public func terminalProgress(_ run: UpgradeRun) async throws {
        guard let store = terminals[run.id], let log = run.logURL else { throw OwnedBrewError("No Terminal handoff is active.") }
        let snapshot = try store.snapshot(boot: TerminalProcessProbe.bootSession())
        let records = snapshot.records, targets = run.targets.filter(\.isAdmitted)
        for (index, step) in snapshot.evidence {
            guard targets.indices.contains(index), targets[index].id.kind == .cask,
                  targets[index].id.name == step.listing.name,
                  bindings[run.id]?[targets[index].id]?.listing.version == step.listing.version,
                  bindings[run.id]?[targets[index].id]?.app == step.listing.appNames.first else {
                throw OwnedBrewError("Terminal evidence doesn't match the admitted package.")
            }
        }
        run.terminalState = snapshot.state
        func diagnostic(_ range: Range<Int>) -> String? {
            do { return BrewCommandSupport.diagnosticLine(try logStore.diagnostic(at: log, range: range)) }
            catch { if run.problem == nil { run.problem = "Couldn't read the upgrade log: \(error.localizedDescription)" }; return nil }
        }
        for record in records {
            switch record {
            case .skipped(let index):
                guard targets.indices.contains(index), let cask = snapshot.evidence[index] else { throw OwnedBrewError("Invalid Terminal skip.") }
                let target = targets[index]
                var step = UpgradeStepEvidence(started: false, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
                step.cask = cask
                run.currentIndex = run.targets.firstIndex { $0.id == target.id }
                run.steps[target.id] = step
                run.project(target, step: step, final: .init(observation: target.baseline), terminal: true)
            case .started(let index, _, _, _):
                guard targets.indices.contains(index) else { throw OwnedBrewError("Invalid Terminal step index.") }
                let id = targets[index].id
                run.currentIndex = run.targets.firstIndex { $0.id == id }
                run.steps[id] = UpgradeStepEvidence(started: true, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
            case .exited(let index, let code, let from, let to):
                guard targets.indices.contains(index) else { throw OwnedBrewError("Invalid Terminal step index.") }
                let id = targets[index].id
                let line = diagnostic(from..<to)
                run.steps[id] = UpgradeStepEvidence(started: true, exitCode: code, seconds: nil, outputRange: from..<to, interrupted: false, timedOut: false, diagnostic: line)
                run.steps[id]?.cask = snapshot.evidence[index]
            case .launchFailed(let index, let reason, let from, let to):
                guard targets.indices.contains(index) else { throw OwnedBrewError("Invalid Terminal step index.") }
                run.steps[targets[index].id] = UpgradeStepEvidence(started: false, exitCode: nil, seconds: nil, outputRange: from..<to, interrupted: false, timedOut: false, diagnostic: reason)
            case .notReleased(let index):
                guard targets.indices.contains(index) else { throw OwnedBrewError("Invalid Terminal step index.") }
                run.steps.removeValue(forKey: targets[index].id)
            case .interrupted(let index, let code, let from, let to):
                guard targets.indices.contains(index) else { throw OwnedBrewError("Invalid interrupted Terminal step.") }
                let line = diagnostic(from..<to)
                run.steps[targets[index].id] = UpgradeStepEvidence(started: true, exitCode: code, seconds: nil, outputRange: from..<to, interrupted: true, timedOut: false, diagnostic: line)
                run.steps[targets[index].id]?.cask = snapshot.evidence[index]
            case .stopped: break
            case .problem(let message), .notice(let message): run.problem = message
            case .completed: break
            }
        }
    }
    public func finishTerminal(_ run: UpgradeRun) async throws {
        try await terminalProgress(run)
        guard let state = run.terminalState, state != .pending, state != .busy, state != .unresolved, let store = terminals.removeValue(forKey: run.id) else { throw OwnedBrewError("The Terminal handoff is still active.") }
        if state == .cancelled && run.problem == nil { run.problem = "Terminal launch timed out before the upgrade started." }
        if state == .incomplete && run.problem == nil { run.problem = "The Terminal run ended early." }
        try finishRun(run)
        try? store.remove()
    }
    public func recoverTerminalHandoffs() async throws -> [TerminalRecovery] {
        try await LiveTerminalRecovery(logStore: logStore).recoverTerminalHandoffs()
    }
    public func terminalRecoveryProgress(_ recovered: TerminalRecovery) async throws -> TerminalRecovery {
        try await LiveTerminalRecovery(logStore: logStore).terminalRecoveryProgress(recovered)
    }
    public func finishTerminalRecovery(_ recovered: TerminalRecovery) async throws {
        try await LiveTerminalRecovery(logStore: logStore).finishTerminalRecovery(recovered)
    }

    private final class OutputBoundary: @unchecked Sendable {
        private let lock = NSLock()
        private var start = 0, end = 0
        func begin(_ position: Int) { lock.withLock { start = position; end = position } }
        func update(_ position: Int) { lock.withLock { end = position } }
        var range: Range<Int> { lock.withLock { start..<end } }
    }
    private final class LaunchEnvironment: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String: String]?
        func set(_ value: [String: String]) { lock.withLock { stored = value } }
        var value: [String: String]? { lock.withLock { stored } }
    }
    private final class StepProgress: @unchecked Sendable {
        private let lock = NSLock()
        private var launch: CaskSample?
        func setLaunch(_ value: CaskSample) { lock.withLock { launch = value } }
        var before: CaskSample? { lock.withLock { launch } }
        private var started = false
        private var exitCode: Int32?
        private var seconds: TimeInterval?
        private var interrupted = false, timedOut = false
        func record(_ event: OwnedCommandProgress) {
            lock.withLock {
                switch event {
                case .started: started = true
                case .exited(let code, let elapsed, let stopped, let timeout):
                    started = true; exitCode = code; seconds = elapsed; interrupted = stopped; timedOut = timeout
                }
            }
        }
        func evidence(diagnostic: String? = nil) -> UpgradeStepEvidence? {
            lock.withLock {
                guard started else { return nil }
                return UpgradeStepEvidence(started: true, exitCode: exitCode, seconds: seconds, outputRange: nil, interrupted: interrupted, timedOut: timedOut, diagnostic: diagnostic)
            }
        }
    }
    private func step(_ arguments: [String], run: UpgradeRun, afterUpdate: Bool, timeout: TimeInterval?, targetID: PackageID? = nil, binding: CaskBinding? = nil, admission: UpgradeTarget? = nil, extraValidation: (@Sendable ([String: String]) throws -> Void)? = nil) async throws -> (evidence: UpgradeStepEvidence, output: OwnedBrewRunner.Result?, effectiveEnvironment: [String: String]?) {
        guard let runner = runners[run.id], let url = run.logURL else { throw OwnedBrewError("This upgrade run is no longer active.") }
        guard inFlight.insert(run.id).inserted else { throw OwnedBrewError("An upgrade command is already running.") }
        let stepID = UUID()
        activeSteps[run.id] = stepID
        defer { activeSteps.removeValue(forKey: run.id); inFlight.remove(run.id) }
        let header = Data("\n$ brew \(arguments.joined(separator: " "))\n".utf8)
        let boundary = OutputBoundary(), store = logStore, launchEnvironment = LaunchEnvironment(), progress = StepProgress()
        let start = ProcessInfo.processInfo.systemUptime
        let commandPolicy = policy, inheritedEnvironment = environmentProvider
        let selected = prefix, apps = applications, read = readObservation
        func settle(_ step: UpgradeStepEvidence) async -> UpgradeStepEvidence {
            guard let targetID else { return step }
            var settled = step
            if let binding {
                let before = progress.before ?? CaskSample(managed: .identityUnverified, app: nil, valid: false)
                var after: CaskSample?
                if step.started, step.exitCode == 0, !step.interrupted, !step.timedOut {
                    let options = launchEnvironment.value?["HOMEBREW_CASK_OPTS"] ?? ""
                    after = await Task.detached {
                        let sample = binding.sample(prefix: selected, applications: apps, options: options, admission: nil, observe: read)
                        guard let effective = try? commandPolicy.effectiveEnvironment(inheriting: BrewCommandSupport.environment(inheriting: inheritedEnvironment()), afterUpdate: true, silent: true),
                              (effective["HOMEBREW_CASK_OPTS"] ?? "") == options else {
                            return CaskSample(managed: sample.managed, app: nil, valid: false)
                        }
                        return sample
                    }.value
                }
                settled.cask = CaskStep(listing: binding.listing, before: before, after: after, skipped: false)
            }
            run.steps[targetID] = settled
            return settled
        }
        let result: OwnedBrewRunner.Result
        do {
            result = try await runner.run(executable: executable, arguments: arguments, environment: [:], timeout: timeout, validateEnvironment: { _ in
                let resolved = try commandPolicy.resolvedEnvironment(inheriting: BrewCommandSupport.environment(inheriting: inheritedEnvironment()), afterUpdate: afterUpdate, silent: true)
                try extraValidation?(resolved.effective)
                if let binding {
                    let before = binding.sample(prefix: selected, applications: apps, options: resolved.effective["HOMEBREW_CASK_OPTS"] ?? "",
                                                admission: admission, observe: read)
                    if before.current(for: binding.listing) {
                        throw CurrentApp(step: CaskStep(listing: binding.listing, before: before, after: nil, skipped: true))
                    }
                    progress.setLaunch(before)
                }
                boundary.begin(try store.append(header, to: url).upperBound)
                launchEnvironment.set(resolved.effective)
                return resolved.child
            }, onProblem: { [weak self, weak run] message in
                Task { @MainActor in
                    guard let self, let run, self.runners[run.id] === runner else { return }
                    run.problem = message
                    self.prepared.remove(run.id); self.approvedRoutes.removeValue(forKey: run.id)
                }
            }, progress: { [weak self, weak run] event in
                progress.record(event)
                Task { @MainActor in
                    guard let self, let run, let targetID, self.activeSteps[run.id] == stepID, let evidence = progress.evidence() else { return }
                    run.steps[targetID] = evidence
                }
            }, sink: { _, bytes in
                let range = try store.append(bytes, to: url); boundary.update(range.upperBound)
            })
        } catch let skip as CurrentApp {
            guard let targetID else { throw skip }
            var evidence = UpgradeStepEvidence(started: false, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
            evidence.cask = skip.step
            run.steps[targetID] = evidence
            _ = try store.append(Data("\n\(targetID.name.rawValue): Already up to date\n".utf8), to: url)
            try store.sync(url)
            return (evidence, nil, nil)
        } catch let failure as OwnedBrewLaunchError {
            let message = failure.localizedDescription
            _ = try logStore.append(Data("[\(message)]\n".utf8), to: url)
            try logStore.sync(url)
            return (UpgradeStepEvidence(started: false, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: message), nil, launchEnvironment.value)
        } catch {
            let original = error
            if let evidence = progress.evidence(diagnostic: original.localizedDescription) { _ = await settle(evidence) }
            _ = try logStore.append(Data("[command failed: \(original.localizedDescription)]\n".utf8), to: url)
            try logStore.sync(url)
            throw original
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let range = boundary.range
        let settled = await settle(UpgradeStepEvidence(started: true, exitCode: result.exitCode, seconds: elapsed, outputRange: range, interrupted: result.interrupted, timedOut: result.timedOut, diagnostic: nil))
        _ = try logStore.append(Data("\n[exit \(result.exitCode)\(result.timedOut ? ", timed out" : "")]\n".utf8), to: url)
        try logStore.sync(url)
        let text = try logStore.diagnostic(at: url, range: range)
        let diagnostic = BrewCommandSupport.diagnosticLine(text)
        var evidence = UpgradeStepEvidence(started: true, exitCode: result.exitCode, seconds: elapsed, outputRange: range, interrupted: result.interrupted, timedOut: result.timedOut, diagnostic: diagnostic, noSudoRefusal: BrewCommandSupport.isNoSudoRefusal(text))
        evidence.cask = settled.cask
        return (evidence, result, launchEnvironment.value)
    }
}

public enum CaskConfiguration {
    public static func reason(saved: Data?, options: String, defaults: [String: String]) -> String? {
        if let saved {
            guard let object = (try? JSONSerialization.jsonObject(with: saved)) as? [String: Any],
                  Set(object.keys).isSubset(of: ["default", "env", "explicit"]) else { return "The saved cask configuration couldn't be read." }
            var effective: [String: String] = [:]
            for section in ["default", "env", "explicit"] {
                guard let value = object[section] else { continue }
                guard let fields = value as? [String: Any] else { return "The saved cask configuration couldn't be read." }
                for (key, fallback) in defaults {
                    if let value = fields[key] {
                        guard let path = value as? String else { return "A saved cask destination couldn't be verified." }
                        effective[key] = path
                    } else if effective[key] == nil { effective[key] = fallback }
                }
            }
            for (key, fallback) in defaults where effective[key] != nil && URL(fileURLWithPath: effective[key]!).standardizedFileURL.path != URL(fileURLWithPath: fallback).standardizedFileURL.path {
                return "The saved cask configuration changes \(key)."
            }
        }
        guard let words = shellWords(options) else { return "HOMEBREW_CASK_OPTS couldn't be parsed." }
        var index = 0
        while index < words.count {
            let word = words[index]
            if ["--no-binaries", "--binaries", "--require-sha"].contains(word) { index += 1; continue }
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let flag = String(parts[0])
            guard flag.hasPrefix("--") else { return "HOMEBREW_CASK_OPTS contains an unsupported option." }
            let key = String(flag.dropFirst(2))
            var value: String
            if parts.count == 2 { value = String(parts[1]) }
            else {
                index += 1
                guard index < words.count else { return "HOMEBREW_CASK_OPTS has a missing value." }
                value = words[index]
            }
            if key == "language" { guard !value.isEmpty else { return "HOMEBREW_CASK_OPTS has a missing language." }; index += 1; continue }
            let knownDirectories: Set<String> = ["appdir", "appimagedir", "keyboard-layoutdir", "colorpickerdir", "prefpanedir", "qlplugindir", "mdimporterdir", "dictionarydir", "fontdir", "servicedir", "input-methoddir", "internet-plugindir", "audio-unit-plugindir", "vst-plugindir", "vst3-plugindir", "screen-saverdir"]
            if defaults[key] == nil && knownDirectories.contains(key) { index += 1; continue }
            guard let expected = defaults[key], value.hasPrefix("/"),
                  URL(fileURLWithPath: value).standardizedFileURL.path == URL(fileURLWithPath: expected).standardizedFileURL.path else { return "HOMEBREW_CASK_OPTS changes \(key)." }
            index += 1
        }
        return nil
    }
    private static func shellWords(_ text: String) -> [String]? {
        var result: [String] = [], word = "", quote: Character?, escaped = false, started = false
        for char in text {
            if escaped {
                if quote == "\"" && !["\"", "\\", "$", "`", "\n"].contains(char) { word.append("\\") }
                if char != "\n" { word.append(char) }
                started = true; escaped = false; continue
            }
            if char == "\\" && quote != "'" { escaped = true; started = true; continue }
            if let current = quote {
                if char == current { quote = nil } else { word.append(char) }
                started = true; continue
            }
            if char == "'" || char == "\"" { quote = char; started = true; continue }
            if [" ", "\t", "\n", "\r", "\u{0b}", "\u{0c}"].contains(char) { if started { result.append(word); word = ""; started = false }; continue }
            word.append(char); started = true
        }
        guard quote == nil, !escaped else { return nil }
        if started { result.append(word) }
        return result
    }
}

public enum CaskPreflight {
    public static func reason(target: UpgradeTarget, definition: Data, prefix: HomebrewPrefix, applications: URL = URL(fileURLWithPath: "/Applications"), effectiveEnvironment: [String: String], observation: UpgradeInstallationEvidence) -> String? {
        guard case .verified(let baseline?) = target.baseline,
              case .verified(let current?) = observation.observation, baseline == current,
              let selected = observation.caskfile, let frozen = target.caskfile,
              selected.resolvingSymlinksInPath().standardizedFileURL == frozen.resolvingSymlinksInPath().standardizedFileURL,
              selected.lastPathComponent == "\(target.id.name.shortName).json",
              baseline == (baseline as NSString).lastPathComponent, baseline != ".", baseline != ".." else {
            return "The installed caskfile or managed version couldn't be verified."
        }
        let rack = prefix.root.appendingPathComponent("Caskroom").appendingPathComponent(target.id.name.shortName)
        let realRack = rack.resolvingSymlinksInPath().standardizedFileURL.path
        guard selected.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(realRack + "/.metadata/") else { return "The saved caskfile is outside the selected installation." }
        let stage = rack.appendingPathComponent(baseline)
        var stageInfo = stat()
        guard lstat(stage.path, &stageInfo) == 0, (stageInfo.st_mode & S_IFMT) == S_IFDIR,
              stage.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == realRack else { return "The installed cask stage couldn't be verified." }
        guard access(rack.path, W_OK | X_OK) == 0, SudoClassifier.removableTree(stage) else { return "The installed cask stage can't be removed without elevated access." }
        let metadata = rack.appendingPathComponent(".metadata")
        guard let saved = try? readRegular(selected), let receipt = try? readRegular(metadata.appendingPathComponent("INSTALL_RECEIPT.json")) else { return "The installed cask metadata couldn't be read." }
        guard let savedObject = (try? JSONSerialization.jsonObject(with: saved)) as? [String: Any] else { return "The installed cask metadata couldn't be read." }
        if let version = savedObject["version"] {
            guard let version = version as? String, version == baseline else { return "The saved cask version conflicts with the selected installation." }
        }
        let configURL = metadata.appendingPathComponent("config.json")
        let config: Data?
        do { config = try readOptionalRegular(configURL) }
        catch { return "The saved cask configuration couldn't be read." }
        guard let rawHome = effectiveEnvironment["HOME"], !rawHome.isEmpty else { return "The Homebrew home directory couldn't be verified." }
        let home = rawHome.hasPrefix("/") ? rawHome : "/" + rawHome
        let defaults = ["appdir": applications.path, "fontdir": URL(fileURLWithPath: home).appendingPathComponent("Library/Fonts").path]
        let definitions = [definition, saved, receipt].compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        var kinds: Set<String> = []
        for object in definitions {
            for key in ["artifacts", "uninstall_artifacts"] {
                if let entries = object[key] as? [[String: Any]] { for entry in entries { kinds.formUnion(entry.keys) } }
            }
        }
        var applicable: [String: String] = [:]
        if kinds.contains("app") || kinds.contains("suite") { applicable["appdir"] = defaults["appdir"] }
        if kinds.contains("font") { applicable["fontdir"] = defaults["fontdir"] }
        if let reason = CaskConfiguration.reason(saved: config, options: effectiveEnvironment["HOMEBREW_CASK_OPTS"] ?? "", defaults: applicable) { return reason }
        let destinations: [String: URL] = [
            "app": URL(fileURLWithPath: defaults["appdir"]!), "suite": URL(fileURLWithPath: defaults["appdir"]!),
            "font": URL(fileURLWithPath: defaults["fontdir"]!), "binary": prefix.root.appendingPathComponent("bin"),
            "manpage": prefix.root.appendingPathComponent("share/man"),
            "bash_completion": prefix.root.appendingPathComponent("etc/bash_completion.d"),
            "fish_completion": prefix.root.appendingPathComponent("share/fish/vendor_completions.d"),
            "zsh_completion": prefix.root.appendingPathComponent("share/zsh/site-functions"),
            "pwsh_completion": prefix.root.appendingPathComponent("share/pwsh/completions")
        ]
        return SudoClassifier().reason(newDefinition: definition, savedDefinition: saved, receipt: receipt, stagedDirectory: stage, destinations: destinations)
    }
    static func readOptionalRegular(_ url: URL) throws -> Data? {
        try BoundedRegularFile.read(url, followSymlinks: false)
    }
    static func readRegular(_ url: URL) throws -> Data {
        guard let data = try BoundedRegularFile.read(url, followSymlinks: false) else { throw POSIXError(.ENOENT) }
        return data
    }
}

enum BoundedRegularFile {
    static func read(_ url: URL, followSymlinks: Bool) throws -> Data? {
        try read(url.path, relativeTo: AT_FDCWD, followSymlinks: followSymlinks)
    }
    static func read(_ path: String, relativeTo directory: Int32, followSymlinks: Bool) throws -> Data? {
        let fd = openat(directory, path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (followSymlinks ? 0 : O_NOFOLLOW))
        if fd < 0 {
            if errno == ENOENT {
                var link = stat()
                if fstatat(directory, path, &link, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT { return nil }
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        var initial = stat()
        guard fstat(fd, &initial) == 0, (initial.st_mode & S_IFMT) == S_IFREG,
              initial.st_size >= 0, initial.st_size <= 1_048_576 else { throw POSIXError(.EINVAL) }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16384)
        while data.count < Int(initial.st_size) {
            let count = Darwin.read(fd, &buffer, min(buffer.count, Int(initial.st_size) - data.count))
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw POSIXError(.EIO) }
            data.append(contentsOf: buffer.prefix(count))
        }
        var final = stat()
        guard fstat(fd, &final) == 0, final.st_size == initial.st_size,
              final.st_dev == initial.st_dev, final.st_ino == initial.st_ino,
              final.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec, final.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
              final.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec, final.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else { throw POSIXError(.EIO) }
        return data
    }
}
