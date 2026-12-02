import Foundation
import PrimeMonitorCore

struct AppState: Codable, Equatable {
    var charger: ChargerInfo?
    var closedInterval: ClosedInterval
    var credentials: CredentialSelection? = nil
    /// Optional so state saved before 0.2.0 decodes; nil means the default size.
    var menuBarTextSize: MenuBarTextSize? = nil
    var chargeAlerts: ChargeAlertSettings? = nil
    init(charger: ChargerInfo?, closedInterval: ClosedInterval, credentials: CredentialSelection? = nil, menuBarTextSize: MenuBarTextSize? = nil, chargeAlerts: ChargeAlertSettings? = nil) {
        self.charger = charger; self.closedInterval = closedInterval
        self.credentials = credentials; self.menuBarTextSize = menuBarTextSize
        self.chargeAlerts = chargeAlerts
    }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        charger = try values.decodeIfPresent(ChargerInfo.self, forKey: .charger)
        closedInterval = ClosedInterval(rawValue: try values.decode(Int.self, forKey: .closedInterval)) ?? .default
        credentials = try values.decodeIfPresent(CredentialSelection.self, forKey: .credentials)
        menuBarTextSize = try values.decodeIfPresent(Int.self, forKey: .menuBarTextSize).flatMap(MenuBarTextSize.init(rawValue:))
        chargeAlerts = try? values.decodeIfPresent(ChargeAlertSettings.self, forKey: .chargeAlerts)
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
    init() {
        self.init(fileURL: FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/Prime Monitor/state.json", directoryHint: .notDirectory))
    }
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
    static func replace(_ fileURL: URL, with data: Data, temporaryPrefix: String, exclusive: Bool = false) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path(percentEncoded: false))
        let temporary = directory.appending(path: "\(temporaryPrefix)\(UUID().uuidString).tmp", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path(percentEncoded: false), contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path(percentEncoded: false))
        let source = temporary.path(percentEncoded: false), destination = fileURL.path(percentEncoded: false)
        let moved = exclusive ? renamex_np(source, destination, UInt32(RENAME_EXCL)) : rename(source, destination)
        guard moved == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
