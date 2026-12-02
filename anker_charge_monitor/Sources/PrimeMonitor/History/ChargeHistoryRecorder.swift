import Foundation
import Observation
import PrimeMonitorCore

private actor ChargeHistoryWorker {
    private let makeStore: @Sendable () throws -> HistoryStore
    private let beforeApply: @Sendable (ChargeHistoryEvent) throws -> Void
    private var store: HistoryStore?
    private var segmenter = HistorySegmenter()
    private var recording = true
    init(makeStore: @escaping @Sendable () throws -> HistoryStore, beforeApply: @escaping @Sendable (ChargeHistoryEvent) throws -> Void) { self.makeStore = makeStore; self.beforeApply = beforeApply }
    func open(recording: Bool) throws { store = try makeStore(); self.recording = recording }
    func apply(_ event: ChargeHistoryEvent) throws -> Bool {
        guard let store else { throw HistoryStoreError.unavailable }
        try beforeApply(event)
        switch event {
        case .snapshot(let charger, let at, let gap, let ports):
            guard recording else { return false }
            var wroteReading = false
            try store.apply(segmenter: &segmenter) {
                let actions = $0.receive(charger: charger, at: at, gapLimit: gap, ports: ports)
                wroteReading = actions.contains { if case .open = $0 { return true }; if case .append = $0 { return true }; return false }
                return actions
            }
            return wroteReading
        case .interruption: try store.apply(segmenter: &segmenter) { $0.interrupt() }
        case .reset: try store.apply(segmenter: &segmenter) { $0.reset() }
        case .recording(let enabled):
            if !enabled { try store.apply(segmenter: &segmenter) { $0.recordingOff() } }
            recording = enabled
        }
        return false
    }
    func clear() throws -> Bool {
        guard let store else { throw HistoryStoreError.unavailable }
        try store.clearAll(segmenter: &segmenter)
        do { try store.compact(); return true } catch { return false }
    }
    func read<T: Sendable>(_ body: @Sendable (HistoryStore) throws -> T) throws -> T {
        guard let store else { throw HistoryStoreError.unavailable }
        return try body(store)
    }
    func mutate<T: Sendable>(_ body: @Sendable (HistoryStore) throws -> T) throws -> T {
        guard let store else { throw HistoryStoreError.unavailable }
        return try body(store)
    }
    func close() { store = nil }
}

@MainActor @Observable final class ChargeHistoryRecorder {
    private enum Command {
        case open(Bool), event(ChargeHistoryEvent), clear, finish
        case mutation(run: @MainActor () async -> Void, fail: @MainActor () -> Void)
        case read(run: @MainActor () async -> Void, fail: @MainActor () -> Void)
    }
    private let worker: ChargeHistoryWorker
    private var commands: [Command] = []
    private var pump: Task<Void, Never>?
    private var writeRevision = 0
    private var barrierFailed = false
    private var snapshotCount = 0
    private var overflowing = false
    private(set) var available = false
    private(set) var revision = 0
    private(set) var datasetGeneration = 0
    private(set) var warning: String?
    private(set) var clearing = false
    private(set) var compactionProblem: String?
    private(set) var isFinishing = false
    private var finished = false
    private var finishWaiters: [CheckedContinuation<Void, Never>] = []
    init(makeStore: @escaping @Sendable () throws -> HistoryStore, beforeApply: @escaping @Sendable (ChargeHistoryEvent) throws -> Void = { _ in }) { worker = ChargeHistoryWorker(makeStore: makeStore, beforeApply: beforeApply) }
    func start(recording: Bool) { guard !isFinishing else { return }; enqueue(.open(recording)) }
    func receive(_ event: ChargeHistoryEvent) {
        guard !isFinishing else { return }
        if case .snapshot = event {
            if snapshotCount >= HistoryPolicy.pendingSnapshotLimit || overflowing {
                if !overflowing { overflowing = true; if available || warning == nil { warning = "Couldn't save charging history." }; enqueue(.event(.interruption)) }
                else {
                    // A fresh dropped point is also a retry signal when the
                    // bounded backlog is stalled behind a failed barrier.
                    writeRevision += 1
                    if pump == nil { pump = Task { await run() } }
                }
                return
            }
            snapshotCount += 1
        }
        enqueue(.event(event))
    }
    func clear() { guard !isFinishing, available, !clearing else { return }; clearing = true; enqueue(.clear) }
    private func enqueue(_ command: Command) {
        if case .read = command { } else { writeRevision += 1 }
        commands.append(command)
        if pump == nil { pump = Task { await run() } }
    }
    private func run() async {
        var retriedBarrier = false
        while !commands.isEmpty {
            let firstWrite = commands.firstIndex { if case .read = $0 { return false }; return true }
            let index: Int
            if let firstWrite, case .finish = commands[firstWrite], firstWrite > 0 { index = 0 }
            else { index = firstWrite ?? 0 }
            let command = commands.remove(at: index)
            switch command {
            case .open(let recording):
                do { try await worker.open(recording: recording); available = true }
                catch { available = false; warning = Self.openWarning(error) }
            case .event(let event):
                if case .snapshot = event { snapshotCount -= 1 }
                guard available else { continue }
                do {
                    let recorded = try await worker.apply(event)
                    revision &+= 1
                    if recorded && !overflowing { warning = nil }
                    retriedBarrier = false; barrierFailed = false
                } catch {
                    warning = "Couldn't save charging history."
                    if case .snapshot = event { commands.insert(.event(.interruption), at: 0) }
                    else {
                        let finishingAtFailure = isFinishing
                        let failedBefore = barrierFailed
                        barrierFailed = true
                        commands.insert(command, at: 0)
                        if !(isFinishing && failedBefore), !retriedBarrier && commands.count > 1 { retriedBarrier = true; continue }
                        // Retain all writes in order, but allow read-only access to
                        // committed rows while the barrier cannot be persisted.
                        let blockedAt = writeRevision
                        while let index = commands.firstIndex(where: { if case .read = $0 { return true }; return false }) {
                            if case .read(let run, _) = commands.remove(at: index) { await run() }
                            if writeRevision != blockedAt { break }
                        }
                        if isFinishing && finishingAtFailure {
                            clearing = false
                            for pending in commands {
                                if case .mutation(_, let fail) = pending { fail() }
                                if case .read(_, let fail) = pending { fail() }
                            }
                            commands = [.finish]
                            continue
                        }
                        if writeRevision != blockedAt { retriedBarrier = false; continue }
                        pump = nil; return
                    }
                }
                if overflowing && snapshotCount == 0 { overflowing = false }
            case .clear:
                do { let compacted = try await worker.clear(); revision &+= 1; datasetGeneration &+= 1; compactionProblem = compacted ? nil : "History was cleared. Couldn't reclaim database space." }
                catch { warning = "Couldn't save charging history." }
                clearing = false
            case .mutation(let run, _): await run()
            case .read(let run, _): await run()
            case .finish:
                await worker.close(); available = false; finished = true
                let waiters = finishWaiters; finishWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }
        pump = nil
    }
    func idle() async { await pump?.value }
    func mutate<T: Sendable>(_ body: @escaping @Sendable (HistoryStore) throws -> T) async throws -> T {
        guard !isFinishing, available, !clearing else { throw HistoryStoreError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            enqueue(.mutation(run: { [worker] in
                do {
                    let value = try await worker.mutate(body)
                    self.revision &+= 1
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }, fail: { continuation.resume(throwing: HistoryStoreError.unavailable) }))
        }
    }
    func read<T: Sendable>(_ body: @escaping @Sendable (HistoryStore) throws -> T) async throws -> T {
        guard !isFinishing else { throw HistoryStoreError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            enqueue(.read(run: { [worker] in
                do { continuation.resume(returning: try await worker.read(body)) }
                catch { continuation.resume(throwing: error) }
            }, fail: { continuation.resume(throwing: HistoryStoreError.unavailable) }))
        }
    }
    func beginFinish() {
        guard !isFinishing else { return }
        isFinishing = true; enqueue(.finish)
    }
    func finish() async {
        beginFinish()
        guard !finished else { return }
        await withCheckedContinuation { finishWaiters.append($0) }
    }
    private static func openWarning(_ error: Error) -> String {
        switch error as? HistoryStoreError {
        case .newerVersion: "This history was saved by a newer version of Anker Charge Monitor."
        case .ambiguousArtifacts: "Charging history files need attention. Keep them together and see the README for recovery steps."
        default: "Charging history is unavailable. Reopen the app to try again."
        }
    }
}
