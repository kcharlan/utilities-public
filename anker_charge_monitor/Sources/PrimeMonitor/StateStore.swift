import Foundation
import Darwin
import PrimeMonitorCore

struct AppState: Codable, Equatable {
    var charger: ChargerInfo?
    var closedInterval: ClosedInterval
    var credentials: CredentialSelection? = nil
    /// Optional so state saved before 0.2.0 decodes; nil means the default size.
    var menuBarTextSize: MenuBarTextSize? = nil
    var chargeAlerts: ChargeAlertSettings? = nil
    var recordHistory: Bool? = nil
    var historyRange: HistoryRangePreference? = nil
    init(charger: ChargerInfo?, closedInterval: ClosedInterval, credentials: CredentialSelection? = nil, menuBarTextSize: MenuBarTextSize? = nil, chargeAlerts: ChargeAlertSettings? = nil, recordHistory: Bool? = nil, historyRange: HistoryRangePreference? = nil) {
        self.charger = charger; self.closedInterval = closedInterval
        self.credentials = credentials; self.menuBarTextSize = menuBarTextSize
        self.chargeAlerts = chargeAlerts
        self.recordHistory = recordHistory
        self.historyRange = historyRange
    }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        charger = try values.decodeIfPresent(ChargerInfo.self, forKey: .charger)
        closedInterval = ClosedInterval(rawValue: try values.decode(Int.self, forKey: .closedInterval)) ?? .default
        credentials = try values.decodeIfPresent(CredentialSelection.self, forKey: .credentials)
        menuBarTextSize = try values.decodeIfPresent(Int.self, forKey: .menuBarTextSize).flatMap(MenuBarTextSize.init(rawValue:))
        chargeAlerts = try? values.decodeIfPresent(ChargeAlertSettings.self, forKey: .chargeAlerts)
        recordHistory = try? values.decodeIfPresent(Bool.self, forKey: .recordHistory)
        historyRange = try? values.decodeIfPresent(HistoryRangePreference.self, forKey: .historyRange)
    }
    static let initial = AppState(charger: nil, closedInterval: .default)
}
struct StateLoad {
    let state: AppState
    let problem: String?
    let canSave: Bool
}

/// Port of BrewVersionCore/WatchState.swift, WatchStore load/save at 579ebb7.
/// Keeps corrupt-file quarantine and private atomic replacement semantics.
struct StateStore {
    let fileURL: URL
    private let write: (URL, Data) throws -> Void
    init(fileURL: URL, write: @escaping (URL, Data) throws -> Void = { try PrivateFile.replace($0, with: $1, temporaryPrefix: ".state-") }) {
        self.fileURL = fileURL; self.write = write
    }
    static var defaultFileURL: URL { FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/Prime Monitor/state.json", directoryHint: .notDirectory) }
    init() { self.init(fileURL: Self.defaultFileURL) }
    func load() -> StateLoad {
        let data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch {
            if (error as? CocoaError)?.code == .fileReadNoSuchFile { return .init(state: .initial, problem: nil, canSave: true) }
            return .init(state: .initial, problem: "Couldn't read saved state: \(error.localizedDescription)", canSave: false)
        }
        do { return .init(state: try JSONDecoder().decode(AppState.self, from: data), problem: nil, canSave: true) }
        catch {
            var quarantine = fileURL.appendingPathExtension("bad")
            while FileManager.default.fileExists(atPath: quarantine.path(percentEncoded: false)) {
                quarantine = URL(filePath: fileURL.path(percentEncoded: false) + ".bad-" + UUID().uuidString, directoryHint: .notDirectory)
            }
            do {
                try FileManager.default.moveItem(at: fileURL, to: quarantine)
                return .init(state: .initial, problem: "Unreadable saved state was set aside as \(quarantine.lastPathComponent).", canSave: true)
            } catch { return .init(state: .initial, problem: "Couldn't set aside unreadable saved state.", canSave: false) }
        }
    }
    func save(_ state: AppState) throws {
        try write(fileURL, JSONEncoder().encode(state))
    }
}

/// Private atomic replacement shared by persisted app files: a 0700 parent,
/// a same-directory 0600 temporary file and a rename, so open readers keep
/// the bytes they had. `exclusive` refuses to replace an existing file (EEXIST).
enum PrivateFile {
    enum DurablePhase: Equatable { case fileSynced, renamed, directorySynced, parentSynced, finalFileSynced }
    static func replace(_ fileURL: URL, with data: Data, temporaryPrefix: String, exclusive: Bool = false, durable: Bool = false, hook: (DurablePhase) throws -> Void = { _ in }) throws {
        let dir = try PrivateDirectory.open(fileURL.deletingLastPathComponent())
        defer { close(dir) }
        let temporary = "\(temporaryPrefix)\(UUID().uuidString).tmp"
        let fd = openat(dir, temporary, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixFailure() }
        defer { close(fd); unlinkat(dir, temporary, 0) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw posixFailure() }
                offset += count
            }
        }
        guard fchmod(fd, 0o600) == 0 else { throw posixFailure() }
        if durable {
            var actual = Data(count: data.count)
            let count = actual.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
            guard count == data.count, actual == data else { throw POSIXError(.EIO) }
            guard fcntl(fd, F_FULLFSYNC) == 0 else { throw posixFailure() }
            try hook(.fileSynced)
        }
        let moved = exclusive ? renameatx_np(dir, temporary, dir, fileURL.lastPathComponent, UInt32(RENAME_EXCL)) : renameat(dir, temporary, dir, fileURL.lastPathComponent)
        guard moved == 0 else { throw posixFailure() }
        if durable {
            try hook(.renamed)
            guard fsync(dir) == 0 else { throw posixFailure() }
            try hook(.directorySynced)
            let parent = Darwin.open(fileURL.deletingLastPathComponent().deletingLastPathComponent().path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard parent >= 0 else { throw posixFailure() }
            defer { close(parent) }
            guard fsync(parent) == 0 else { throw posixFailure() }
            try hook(.parentSynced)
            guard fcntl(fd, F_FULLFSYNC) == 0 else { throw posixFailure() }
            try hook(.finalFileSynced)
        }
    }
}
