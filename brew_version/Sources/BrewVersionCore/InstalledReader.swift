import Darwin
import Foundation

public struct HomebrewPrefix: Sendable {
    public let root: URL
    public static func detectAll(candidates: [URL]) -> [HomebrewPrefix] {
        candidates.filter { root in
            ["Cellar", "Caskroom"].contains { isDirectory(root.appendingPathComponent($0)) }
        }.map { HomebrewPrefix(root: $0) }
    }
}

public enum InstalledSource: String, Codable, Sendable { case cellar, caskroom, appBundle, caskroomFallback }
public struct InstalledVersion: Equatable, Codable, Sendable {
    public var version: String
    public var source: InstalledSource
    // Only retain a matching Caskroom record for a confirmed older app.
    package var caskVersion: String?
    public func needsReinstall(for listing: Listing) -> Bool {
        source == .appBundle && AppVersion.needsReinstall(short: version, managed: caskVersion, listing: listing)
    }
    public var versionScheme: Int?
    public init(version: String, source: InstalledSource, versionScheme: Int? = nil) { self.version = version; self.source = source; self.versionScheme = versionScheme }
}

public struct InstalledSnapshot: Sendable {
    var versions: [PackageKind: [PackageName: InstalledVersion]] = [:]
    var captureID: UUID?
    public init() {}
    public func installed(_ name: PackageName, kind: PackageKind) -> InstalledVersion? { versions[kind]?[name] }
    public mutating func setInstalled(_ value: InstalledVersion, for name: PackageName, kind: PackageKind) { versions[kind, default: [:]][name] = value }
}

public protocol InstalledReading: Sendable {
    func snapshot(listings: [Listing]) -> InstalledSnapshot
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion?
    func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion?
    func verifiedDisplay(_ name: PackageName, kind: PackageKind, listing: Listing?) -> VerifiedInstalledDisplay
}
public enum VerifiedInstalledDisplay: Sendable {
    case installed(InstalledVersion), absent, unknown
}
public extension InstalledReading {
    func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? { nil }
    func verifiedDisplay(_ name: PackageName, kind: PackageKind, listing: Listing?) -> VerifiedInstalledDisplay {
        verifiedInstalled(name, kind: kind, listing: listing).map { .installed($0) } ?? .unknown
    }
}

public struct UpgradeInstallationEvidence: Sendable {
    public let observation: UpgradeObservation
    public let caskfile: URL?
    public let versionScheme: Int?
    public let installedInOtherPrefix: Bool
    public init(observation: UpgradeObservation, caskfile: URL? = nil, versionScheme: Int? = nil, installedInOtherPrefix: Bool = false) {
        self.observation = observation; self.caskfile = caskfile; self.versionScheme = versionScheme; self.installedInOtherPrefix = installedInOtherPrefix
    }
}

public struct InstalledReader: InstalledReading {
    private let prefixes: [HomebrewPrefix]
    private let applicationDirectories: [URL]
    private let readData: @Sendable (URL) throws -> Data
    private let tappedTaps: @Sendable () -> Set<TapName>
    public init(prefixes: [HomebrewPrefix], applicationDirectories: [URL], tappedTaps: @escaping @Sendable () -> Set<TapName> = { [] }) {
        self.init(prefixes: prefixes, applicationDirectories: applicationDirectories, readData: { try Data(contentsOf: $0) }, tappedTaps: tappedTaps)
    }
    init(prefixes: [HomebrewPrefix], applicationDirectories: [URL], readData: @escaping @Sendable (URL) throws -> Data, tappedTaps: @escaping @Sendable () -> Set<TapName> = { [] }) {
        self.prefixes = prefixes
        self.applicationDirectories = applicationDirectories
        self.readData = readData
        self.tappedTaps = tappedTaps
    }

    public func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        let taps = tappedTaps()
        for prefix in prefixes {
            guard let installation = admittedVersion(name, kind: kind, prefix: prefix, taps: taps),
                  installation.name == name else { continue }
            return resolvedVersion(installation.version, prefix: prefix, versionScheme: installation.versionScheme, kind: kind, listing: listing)
        }
        return nil
    }

    /// The returned display value comes from the same strict receipt read that
    /// proves its identity. Preserve ordinary prefix precedence, including a
    /// legacy first installation that cannot be verified for persistence.
    public func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        if case .installed(let value) = verifiedDisplay(name, kind: kind, listing: listing) { return value }
        return nil
    }

    public func verifiedDisplay(_ name: PackageName, kind: PackageKind, listing: Listing?) -> VerifiedInstalledDisplay {
        let taps = tappedTaps()
        guard !prefixes.isEmpty else { return .unknown }
        for prefix in prefixes {
            if let status = upgradeRackStatus(name, kind: kind, prefix: prefix) {
                if status == .absent { continue }
                return .unknown
            }
            guard let ordinary = admittedVersion(name, kind: kind, prefix: prefix, taps: taps) else { return .unknown }
            guard let verified = admittedVersion(name, kind: kind, prefix: prefix, taps: taps, requireReceipt: true),
                  verified.name == ordinary.name, verified.version == ordinary.version,
                  verified.versionScheme == ordinary.versionScheme else { return .unknown }
            guard verified.name == name else { continue }
            let display = resolvedVersion(verified.version, prefix: prefix, versionScheme: verified.versionScheme, kind: kind, listing: listing)
            if kind == .cask && display.source != .appBundle {
                let evidence = upgradeObservation(name, kind: kind, prefix: prefix)
                guard case .verified(let managed?) = evidence.observation, evidence.caskfile != nil,
                      isDirectory(prefix.root.appendingPathComponent("Caskroom").appendingPathComponent(name.shortName).appendingPathComponent(managed)) else { return .unknown }
                return .installed(resolvedVersion(managed, prefix: prefix, versionScheme: nil, kind: kind, listing: listing))
            }
            return .installed(display)
        }
        return .absent
    }

    public func upgradeObservation(_ name: PackageName, kind: PackageKind, prefix: HomebrewPrefix) -> UpgradeInstallationEvidence {
        func evidence(_ observation: UpgradeObservation, _ file: URL? = nil, _ scheme: Int? = nil) -> UpgradeInstallationEvidence {
            UpgradeInstallationEvidence(observation: observation, caskfile: file, versionScheme: scheme)
        }
        if let status = upgradeRackStatus(name, kind: kind, prefix: prefix) { return evidence(status) }
        let rack = prefix.root.appendingPathComponent(kind == .formula ? "Cellar" : "Caskroom").appendingPathComponent(name.shortName)
        // Ordinary watch display admits legacy casks without receipts; upgrades do not.
        guard let admitted = admittedVersion(name, kind: kind, prefix: prefix, taps: tappedTaps(), requireReceipt: true) else { return evidence(.identityUnverified) }
        guard admitted.name == name else { return evidence(.differentIdentity) }
        if kind == .formula { return evidence(.verified(version: admitted.version), nil, admitted.versionScheme) }
        let metadata = rack.appendingPathComponent(".metadata")
        var metadataInfo = stat()
        guard lstat(metadata.path, &metadataInfo) == 0, (metadataInfo.st_mode & S_IFMT) == S_IFDIR,
              metadata.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == rack.resolvingSymlinksInPath().standardizedFileURL.path else { return evidence(.identityUnverified) }
        var candidates: [URL] = []
        for version in directories(metadata) {
            guard let entries = try? FileManager.default.contentsOfDirectory(at: version, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { return evidence(.verified(version: nil)) }
            candidates.append(contentsOf: entries)
        }
        guard let lastName = candidates.map(\.lastPathComponent).max() else { return evidence(.verified(version: nil)) }
        let winners = candidates.filter { $0.lastPathComponent == lastName }
        guard winners.count == 1, let timestamped = winners.first, isDirectory(timestamped) else { return evidence(.verified(version: nil)) }
        let casks = timestamped.appendingPathComponent("Casks")
        let file = ["json", "internal.json", "rb"].map { casks.appendingPathComponent("\(name.shortName).\($0)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let file else { return evidence(.verified(version: nil)) }
        var fileInfo = stat()
        guard lstat(file.path, &fileInfo) == 0, (fileInfo.st_mode & S_IFMT) == S_IFREG,
              file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(metadata.resolvingSymlinksInPath().standardizedFileURL.path + "/") else { return evidence(.verified(version: nil)) }
        return evidence(.verified(version: timestamped.deletingLastPathComponent().lastPathComponent), file)
    }

    private func upgradeRackStatus(_ name: PackageName, kind: PackageKind, prefix: HomebrewPrefix) -> UpgradeObservation? {
        let container = prefix.root.appendingPathComponent(kind == .formula ? "Cellar" : "Caskroom")
        let rack = container.appendingPathComponent(name.shortName)
        let rootPath = prefix.root.resolvingSymlinksInPath().standardizedFileURL.path
        let containerPath = container.resolvingSymlinksInPath().standardizedFileURL.path
        guard containerPath.hasPrefix(rootPath == "/" ? "/" : rootPath + "/") else { return .identityUnverified }
        var rackInfo = stat()
        if lstat(rack.path, &rackInfo) != 0 {
            return errno == ENOENT ? .absent : .identityUnverified
        }
        guard (rackInfo.st_mode & S_IFMT) == S_IFDIR, !isSymbolicLink(rack),
              rack.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == containerPath else { return .identityUnverified }
        return nil
    }

    static func bundleFields(_ data: Data) -> [String: Any]? {
        try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    private func resolvedVersion(_ version: String, prefix: HomebrewPrefix, versionScheme: Int?, kind: PackageKind, listing: Listing?) -> InstalledVersion {
        if kind == .formula { return .init(version: version, source: .cellar, versionScheme: versionScheme) }
        if let listing, listing.autoUpdates {
            let managed = version
            for directory in applicationDirectories {
                for app in listing.appNames where app == (app as NSString).lastPathComponent && app.hasSuffix(".app") {
                    let plist = directory.appendingPathComponent(app).appendingPathComponent("Contents/Info.plist")
                    if let data = try? readData(plist),
                       let object = Self.bundleFields(data),
                       let version = object["CFBundleShortVersionString"] as? String,
                       !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        var installed = InstalledVersion(version: version, source: .appBundle)
                        if AppVersion(fields: object) != nil,
                           AppVersion.needsReinstall(short: version, managed: managed, listing: listing),
                           upgradeObservation(listing.name, kind: kind, prefix: prefix).observation.managedVersion == managed {
                            installed.caskVersion = managed
                        }
                        return installed
                    }
                }
            }
            return .init(version: version, source: .caskroomFallback)
        }
        return .init(version: version, source: .caskroom)
    }

    public func installedPackages() -> [(name: PackageName, kind: PackageKind)] {
        snapshot(listings: []).versions.flatMap { kind, versions in versions.keys.map { ($0, kind) } }
    }

    /// Admit each rack once, retaining its selected version and provenance for
    /// both watch evaluation and Other updates. No second receipt pass is needed.
    public func snapshot(listings: [Listing]) -> InstalledSnapshot {
        let taps = tappedTaps()
        var byKind: [PackageKind: [PackageName: Listing]] = [:]
        for listing in listings { byKind[listing.kind, default: [:]][listing.name] = listing }
        var result = InstalledSnapshot()
        for prefix in prefixes {
            for kind in [PackageKind.formula, .cask] {
                for rack in directories(prefix.root.appendingPathComponent(kind == .formula ? "Cellar" : "Caskroom")) {
                    guard let shortName = PackageName(rack.lastPathComponent),
                          let installation = admittedVersion(shortName, kind: kind, prefix: prefix, taps: taps),
                          result.versions[kind]?[installation.name] == nil else { continue }
                    let name = installation.name
                    result.versions[kind, default: [:]][name] = resolvedVersion(installation.version, prefix: prefix, versionScheme: installation.versionScheme, kind: kind, listing: byKind[kind]?[name])
                }
            }
        }
        return result
    }

    // Receipt layout/source writer verified in Homebrew at
    // 3073d6a8c34f71da054b000cfdbb62594a07c969:
    // Tab.for_keg (tab/tab.rb), Cask::Tab.for_cask (cask/tab.rb),
    // Cask::Metadata#metadata_main_container_path and AbstractTab.create (tab.rb).
    // Legacy casks may lack a receipt; explicit invalid provenance is still rejected.
    // AbstractTab.create stores canonical Tap#name. Only case is folded;
    // typed/directory prefix aliases cannot establish receipt provenance.
    // Formulas always require a receipt. Both read paths use the receipt's
    // admitted identity, so a tap rack can never satisfy an official watch.
    private func admittedVersion(_ name: PackageName, kind: PackageKind, prefix: HomebrewPrefix, taps: Set<TapName>, requireReceipt: Bool = false) -> (name: PackageName, version: String, versionScheme: Int?)? {
        let shortName = name.shortName
        let rack = prefix.root.appendingPathComponent(kind == .formula ? "Cellar" : "Caskroom").appendingPathComponent(shortName)
        guard isDirectory(rack) else { return nil }
        let versions = directories(rack).filter { !isSymbolicLink($0) }
        let selected: URL?
        if kind == .formula {
            let opt = prefix.root.appendingPathComponent("opt").appendingPathComponent(shortName)
            let resolved = opt.resolvingSymlinksInPath().standardizedFileURL
            if isSymbolicLink(opt), isDirectory(resolved),
               resolved.deletingLastPathComponent() == rack.resolvingSymlinksInPath().standardizedFileURL {
                selected = resolved
            } else { selected = highest(versions, kind: kind) }
        } else { selected = highest(versions, kind: kind) }
        guard let selected else { return nil }
        let receiptDirectory = kind == .formula ? selected : rack.appendingPathComponent(".metadata")
        let receipt = receiptDirectory.appendingPathComponent("INSTALL_RECEIPT.json")
        let data: Data
        do {
            if requireReceipt {
                if kind == .cask {
                    var info = stat()
                    guard lstat(receiptDirectory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                          receiptDirectory.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent() == rack.resolvingSymlinksInPath().standardizedFileURL else { return nil }
                }
                guard let checked = try BoundedRegularFile.read(receipt, followSymlinks: false) else { return nil }
                data = checked
            } else { data = try readData(receipt) }
        }
        catch {
            if !requireReceipt, kind == .cask, (error as? CocoaError)?.code == .fileReadNoSuchFile,
               !isSymbolicLink(receipt), let officialName = PackageName(shortName) {
                return (officialName, selected.lastPathComponent, nil)
            }
            return nil
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let source = object["source"] as? [String: Any],
              let rawTap = source["tap"] as? String,
              let tap = TapName(canonical: rawTap.lowercased()) else { return nil }
        let admittedName: PackageName?
        if tap.isOfficial {
            guard tap.description == (kind == .formula ? "homebrew/core" : "homebrew/cask") else { return nil }
            admittedName = PackageName(shortName)
        } else {
            guard taps.contains(tap) else { return nil }
            // AbstractTab.create writes Tap#name, already canonical. Never
            // reinterpret a removed source as a different currently tapped one.
            admittedName = PackageName(tap: tap, shortName: shortName)
        }
        guard let admittedName else { return nil }
        return (admittedName, selected.lastPathComponent, (source["versions"] as? [String: Any])?["version_scheme"] as? Int)
    }
    private func highest(_ versions: [URL], kind: PackageKind) -> URL? {
        // Stable filename order makes equal or asymmetric upstream comparisons deterministic.
        versions.reduce(nil) { best, candidate in
            guard let best else { return candidate }
            let comparison = kind == .formula
                ? FormulaVersion(keg: candidate.lastPathComponent).compare(FormulaVersion(keg: best.lastPathComponent))
                : VersionOrder.compare(candidate.lastPathComponent, best.lastPathComponent)
            return comparison == .orderedDescending ? candidate : best
        }
    }
}

private func isDirectory(_ url: URL) -> Bool {
    var directory: ObjCBool = false
    return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
}
private func isSymbolicLink(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
}
private func directories(_ url: URL) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles)) ?? [])
        .filter(isDirectory).sorted { $0.lastPathComponent < $1.lastPathComponent }
}
