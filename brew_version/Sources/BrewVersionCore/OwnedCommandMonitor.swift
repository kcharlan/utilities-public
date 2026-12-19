import Darwin
import Foundation

package enum OwnedMembership: Equatable, Sendable {
    case complete([OwnedBrewRunner.OwnedProcessIdentity])
    case inconsistent(pid: pid_t, group: UInt32)
}

package struct OwnedMonitorOperations: Sendable {
    package typealias Identity = OwnedBrewRunner.OwnedProcessIdentity
    package var capture: @Sendable (pid_t) throws -> Identity = OwnedBrewRunner.captureOwnedLeader
    package var probe: @Sendable (Identity) throws -> Bool = OwnedBrewRunner.probe
    package var scan: @Sendable (Identity) throws -> OwnedMembership = { try OwnedBrewRunner.scan(leader: $0) }
    package var proof: @Sendable (Identity) throws -> Bool = { try OwnedBrewRunner.ownedProof(leader: $0) }
    package var signal: @Sendable ([Identity], Identity, Int32) throws -> Void = OwnedBrewRunner.signalMembers
    package init() {}
}

/// One instance per spawn. The caller retains the unreaped child and paces
/// polls with its own I/O loop, including after a fatal observation error.
package struct OwnedCommandMonitor {
    private enum Category: String { case leader, membership, unstable, proof, signal, collection }
    private let pid: pid_t
    private let deadline: TimeInterval?
    private let operations: OwnedMonitorOperations
    private var leader: OwnedBrewRunner.OwnedProcessIdentity?
    private var schedule: OwnedCancellationSchedule
    private var cancelAt: TimeInterval?
    private var firstMismatch: TimeInterval?
    private var consecutive = 0, discarded = 0, recovered = 0, maximum = 0
    private var last = ""
    private var category: Category?
    package private(set) var failure: (any Error)?
    package private(set) var timedOut = false

    package init(pid: pid_t, leader: OwnedBrewRunner.OwnedProcessIdentity? = nil,
                 deadline: TimeInterval? = nil, operations: OwnedMonitorOperations = .init(),
                 schedule: OwnedCancellationSchedule = .init()) {
        self.pid = pid; self.leader = leader; self.deadline = deadline
        self.operations = operations; self.schedule = schedule
    }

    package var summary: String? {
        guard category != nil || discarded > 0 else { return nil }
        let outcome = category.map { "fatal category=\($0.rawValue)" } ?? "recovered"
        return "[monitor \(outcome) leader=\(pid) discarded=\(discarded) recovered=\(recovered) max=\(maximum)\(last)]"
    }

    private mutating func fail(_ error: any Error, during operation: Category) {
        guard failure == nil else { return }
        category = operation; failure = error; schedule.disable()
    }

    package mutating func collectionFailed(_ error: any Error) { fail(error, during: .collection) }

    /// PTY service can delay the next poll after a stop or I/O failure.
    package mutating func requestCancellation(at now: TimeInterval) {
        if cancelAt == nil { cancelAt = now }
    }

    /// True only after a fresh owned proof. A due deadline gets one chance
    /// to prove settlement before it becomes a latched cancellation.
    package mutating func poll(now: TimeInterval, cancelling: Bool = false, onProblem: (any Error) -> Void) -> Bool {
        if cancelling { requestCancellation(at: now) }
        let due = deadline.map { now >= $0 } ?? false
        var operation = Category.leader
        do {
            if leader == nil { leader = try operations.capture(pid) }
            guard let leader, leader.pid == pid else { throw OwnedBrewError("Owned leader identity changed.") }
            let exited = try operations.probe(leader)
            guard exited || cancelAt != nil || due else { return false }
            operation = .membership
            switch try operations.scan(leader) {
            case .inconsistent(let member, let group):
                if failure == nil {
                    let phase = cancelAt != nil || due ? "cancelling" : "settling"
                    last = " member=\(member) expected=\(pid) observed=\(group) phase=\(phase)"
                    discarded += 1; consecutive += 1; maximum = max(maximum, consecutive)
                    if let firstMismatch, consecutive >= 3, now - firstMismatch >= 1 {
                        operation = .unstable
                        throw OwnedBrewError("Owned process group repeatedly changed during inspection.")
                    }
                    if firstMismatch == nil { firstMismatch = now }
                }
            case .complete(let members):
                if failure == nil && consecutive > 0 {
                    recovered += 1; consecutive = 0; firstMismatch = nil
                }
                if exited && members.isEmpty {
                    operation = .proof
                    if try operations.proof(leader) { return true }
                }
                latchTimeout(due: due, now: now)
                if let cancelAt, failure == nil, !members.isEmpty {
                    operation = .signal
                    try schedule.apply(elapsed: now - cancelAt, members: members, leader: leader, signal: operations.signal)
                }
                return false
            }
        } catch {
            if failure == nil {
                fail(error, during: operation)
                onProblem(error)
            }
        }
        latchTimeout(due: due, now: now)
        return false
    }

    private mutating func latchTimeout(due: Bool, now: TimeInterval) {
        guard due else { return }
        timedOut = true
        requestCancellation(at: now)
    }
}

extension OwnedBrewRunner {
    private static func detail(_ pid: pid_t) throws -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.size
        let length = proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, Int32(size))
        let code = errno
        if length <= 0 && code == ESRCH { return nil }
        guard length == size else { throw OwnedBrewError("Couldn't identify an owned process.") }
        return info
    }

    private static func identity(_ pid: pid_t, _ info: proc_bsdinfo) throws -> OwnedProcessIdentity {
        guard info.pbi_pid == UInt32(pid), info.pbi_start_tvsec != 0 || info.pbi_start_tvusec != 0 else {
            throw OwnedBrewError("An owned process has no verifiable identity.")
        }
        return OwnedProcessIdentity(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec)
    }

    private static func validatedLeader(_ pid: pid_t, _ info: proc_bsdinfo?) throws -> OwnedProcessIdentity {
        guard let info, info.pbi_pgid == UInt32(pid) else { throw OwnedBrewError("Owned leader is unavailable.") }
        return try identity(pid, info)
    }

    private static func observeLeader(_ pid: pid_t) throws -> (identity: OwnedProcessIdentity, exited: Bool) {
        guard pid > 0 else { throw OwnedBrewError("Couldn't verify the owned leader.") }
        let event = try childEvent(pid)
        guard event.si_pid == 0 || event.si_pid == pid else { throw OwnedBrewError("Unexpected owned child.") }
        return (try validatedLeader(pid, detail(pid)), event.si_pid == pid)
    }

    public static func captureOwnedLeader(_ pid: pid_t) throws -> OwnedProcessIdentity {
        try observeLeader(pid).identity
    }

    static func probe(_ leader: OwnedProcessIdentity) throws -> Bool {
        let observed = try observeLeader(leader.pid)
        guard observed.identity == leader else { throw OwnedBrewError("Owned leader identity changed.") }
        return observed.exited
    }

    static func scan(leader: OwnedProcessIdentity, roster: (() throws -> [pid_t])? = nil,
                     read: (pid_t) throws -> proc_bsdinfo? = detail) throws -> OwnedMembership {
        let group = leader.pid
        let pids = try roster?() ?? groupPIDs(group)
        guard pids.contains(group), let info = try read(group), try validatedLeader(group, info) == leader else {
            throw OwnedBrewError("Owned leader is unavailable or changed.")
        }
        var members = info.pbi_status == UInt32(SZOMB) ? [] : [leader]
        var mismatch: OwnedMembership?
        for pid in pids where pid > 0 && pid != group {
            guard let info = try read(pid) else { continue }
            guard info.pbi_pid == UInt32(pid) else { throw OwnedBrewError("Unexpected owned process.") }
            let live = info.pbi_status == UInt32(SZOMB) ? nil : try identity(pid, info)
            if info.pbi_pgid != UInt32(group) {
                mismatch = .inconsistent(pid: pid, group: info.pbi_pgid)
            } else if let live { members.append(live) }
        }
        return mismatch ?? .complete(members)
    }

    static func ownedProof(leader: OwnedProcessIdentity, roster: (() throws -> [pid_t])? = nil,
                           read: (pid_t) throws -> proc_bsdinfo? = detail) throws -> Bool {
        let group = leader.pid
        func zombie(_ pid: pid_t) throws -> OwnedProcessIdentity? {
            let info = try read(pid)
            if pid == group {
                guard try validatedLeader(group, info) == leader, info?.pbi_status == UInt32(SZOMB) else {
                    throw OwnedBrewError("Owned leader changed during settlement.")
                }
                return leader
            }
            guard let info, info.pbi_pgid == UInt32(group), info.pbi_status == UInt32(SZOMB),
                  info.pbi_start_tvsec != 0 || info.pbi_start_tvusec != 0 else { return nil }
            return try identity(pid, info)
        }
        return try settlementProof(roster: {
            let pids = try roster?() ?? groupPIDs(group)
            guard pids.contains(group) else { throw OwnedBrewError("Owned leader missing during settlement.") }
            _ = try zombie(group)
            return pids
        }, zombie: zombie)
    }

    public static func ownedMembers(leader: OwnedProcessIdentity) throws -> [OwnedProcessIdentity] {
        _ = try probe(leader)
        guard case .complete(let members) = try scan(leader: leader) else {
            throw OwnedBrewError("Owned process group changed during inspection.")
        }
        return members
    }

    public static func ownedGroupSettled(leader: OwnedProcessIdentity) throws -> Bool {
        guard try probe(leader), case .complete(let members) = try scan(leader: leader), members.isEmpty else { return false }
        return try ownedProof(leader: leader)
    }
}
