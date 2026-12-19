import Darwin
import Foundation

struct AppVersion: Codable, Equatable, Sendable {
    let identifier: String
    let short: String
    let build: String?

    // Homebrew cask.rb AUTO_UPDATES_BAD_BUNDLE_VERSIONS (318b920).
    private static func usable(_ value: String) -> Bool {
        value != "0" && value != "0.0" && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var validFields: Bool {
        !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            Self.usable(short) && (build.map(Self.usable) ?? true)
    }

    init?(_ data: Data) {
        self.init(fields: InstalledReader.bundleFields(data) ?? [:])
    }

    static func identifier(in fields: [String: Any]) -> String? {
        guard let id = fields["CFBundleIdentifier"] as? String,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    init?(fields: [String: Any]) {
        guard let id = Self.identifier(in: fields),
              let short = fields["CFBundleShortVersionString"] as? String else { return nil }
        identifier = id
        self.short = short
        build = (fields["CFBundleVersion"] as? String).flatMap { Self.usable($0) ? $0 : nil }
        guard validFields else { return nil }
    }

    private static func numeric(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*/) != nil
    }
    static func compare(_ left: String, _ right: String) -> ComparisonResult? {
        guard numeric(left), numeric(right), left.split(separator: ".").count == right.split(separator: ".").count else { return nil }
        return VersionOrder.compare(left, right)
    }

    // Some apps encode the cask's numeric comma build as part of the short version.
    static func components(_ value: String, for listing: Listing) -> (primary: String, build: String?) {
        let parts = value.components(separatedBy: "+")
        let target = listing.version.components(separatedBy: ",")
        guard parts.count == 2, target.count == 2, numeric(parts[0]), numeric(parts[1]),
              numeric(target[1]) else { return (value, nil) }
        return (parts[0], parts[1])
    }

    static func needsReinstall(short: String, managed: String?, listing: Listing) -> Bool {
        guard listing.kind == .cask, listing.autoUpdates, listing.appNames.count == 1,
              managed == listing.version, let primary = listing.version.components(separatedBy: ",").first else { return false }
        return compare(components(short, for: listing).primary, primary) == .orderedAscending
    }

    enum Currency { case reached, behind, unknown }
    func currency(_ listing: Listing, managedAfter: String? = nil) -> Currency {
        let parts = listing.version.components(separatedBy: ",")
        let components = Self.components(short, for: listing)
        let short = components.primary
        guard Self.compare(short, parts[0]) != nil else { return .unknown }
        switch updateStatus(listing: listing, installed: .init(version: short, source: .appBundle)) {
        case .ahead: return .reached
        case .updateAvailable: return .behind
        case .upToDate: break
        default: return .unknown
        }
        if parts.count == 1 { return .reached }
        if parts.count == 2, parts[1].contains(where: { !$0.isNumber && $0 != "." && !$0.isWhitespace }),
           managedAfter == listing.version { return .reached }
        guard let build = components.build ?? build else { return .unknown }
        var reached = false
        for candidate in parts.dropFirst() {
            guard let order = Self.compare(build, candidate) else { return .unknown }
            if order != .orderedAscending { reached = true }
        }
        return reached ? .reached : .behind
    }
}

extension UpgradeObservation {
    var managedVersion: String? {
        guard case .verified(let version?) = self, !version.isEmpty else { return nil }
        return version
    }
}

package struct CaskSample: Codable, Equatable, Sendable {
    let managed: UpgradeObservation
    let app: AppVersion?
    let valid: Bool
    // Preserve identity even when no usable short version was present.
    var identifierOnly: String? = nil
    var identifier: String? { app?.identifier ?? identifierOnly }

    func current(for listing: Listing) -> Bool {
        valid && app?.currency(listing) == .reached
    }
}

/// A fresh matched definition binds one package to one receipt artifact.
/// Missing app fields permit managed fallback. Contradictions never do.
struct CaskBinding: Sendable {
    let listing: Listing
    let app: String

    init(listing: Listing, app: String) {
        self.listing = listing
        self.app = app
    }

    static func concrete(_ version: String) -> Bool {
        let primary = version.prefix { $0 != "," }.trimmingCharacters(in: .whitespacesAndNewlines)
        return !primary.isEmpty && primary != "latest"
    }

    static func validApp(_ name: String) -> Bool {
        SudoClassifier.plainFileName(name) && name.hasSuffix(".app") && name.count > 4 &&
            name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    static func artifact(_ data: Data, key: String, applications: URL) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entries = object[key] as? [[String: Any]] else { return nil }
        let apps = entries.filter { $0["app"] != nil }
        guard apps.count == 1, let entry = apps.first, Set(entry.keys).isSubset(of: ["app", "target"]),
              let args = entry["app"] as? [String], args.count == 1, let name = args.first,
              validApp(name) else { return nil }
        if let target = entry["target"] {
            guard target as? String == applications.appendingPathComponent(name).path else { return nil }
        }
        return name
    }

    init?(target: UpgradeTarget, definition: Data, prefix: HomebrewPrefix, applications: URL,
          options: String, observation: UpgradeInstallationEvidence) {
        guard target.id.kind == .cask, target.baseline.managedVersion != nil,
              observation.observation == target.baseline, observation.caskfile != nil, observation.caskfile == target.caskfile,
              let name = Self.artifact(definition, key: "artifacts", applications: applications),
              let fresh = try? Listing.decode(definition, kind: .cask, name: target.id.name),
              fresh.autoUpdates, fresh.appNames == [name] else { return nil }
        guard Self.concrete(fresh.version) else { return nil }
        listing = fresh
        app = name
        guard matches(prefix, applications: applications, options: options) else { return nil }
    }

    private func matches(_ prefix: HomebrewPrefix, applications: URL, options: String) -> Bool {
        let metadata = prefix.root.appendingPathComponent("Caskroom/\(listing.name.shortName)/.metadata")
        do {
            let receipt = try CaskPreflight.readRegular(metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
            let config = try CaskPreflight.readOptionalRegular(metadata.appendingPathComponent("config.json"))
            return Self.artifact(receipt, key: "uninstall_artifacts", applications: applications) == app &&
                CaskConfiguration.reason(saved: config, options: options, defaults: ["appdir": applications.path]) == nil
        } catch { return false }
    }

    // Pin every parent during the read. A directory moved out of the expected
    // location can still be read through its descriptor, but cannot prove currency.
    private func readBundle(_ applications: URL, beforeRead: () throws -> Void) throws -> Data? {
        func directory(_ name: String, at parent: Int32, read: (Int32) throws -> Data?) throws -> Data? {
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { close(fd) }
            let data = try read(fd)
            var opened = stat(), current = stat()
            guard fstat(fd, &opened) == 0, fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == opened.st_dev, current.st_ino == opened.st_ino else { throw POSIXError(.ESTALE) }
            return data
        }
        return try directory(applications.path, at: AT_FDCWD) { root in
            try directory(app, at: root) { bundle in
                try directory("Contents", at: bundle) { contents in
                    try beforeRead()
                    do { return try BoundedRegularFile.read("Info.plist", relativeTo: contents, followSymlinks: false) }
                    catch let error as POSIXError where error.code == .ELOOP { throw error }
                    catch { return nil }
                }
            }
        }
    }

    func sample(prefix: HomebrewPrefix, applications: URL, options: String, admission: UpgradeTarget?,
                matchesAdmission: (UpgradeInstallationEvidence) -> Bool = { _ in true },
                beforePlistRead: () throws -> Void = {}, observe: (PackageID) -> UpgradeInstallationEvidence) -> CaskSample {
        let id = PackageID(kind: .cask, name: listing.name)
        let first = observe(id)
        func invalid(_ managed: UpgradeObservation) -> CaskSample { .init(managed: managed, app: nil, valid: false) }
        guard first.observation.managedVersion != nil, first.caskfile != nil, matchesAdmission(first),
              admission.map({ $0.baseline == first.observation && $0.caskfile == first.caskfile }) ?? true,
              matches(prefix, applications: applications, options: options) else { return invalid(first.observation) }
        let data: Data?
        do { data = try readBundle(applications, beforeRead: beforePlistRead) }
        catch { return invalid(first.observation) }
        let fields = data.flatMap(InstalledReader.bundleFields) ?? [:]
        let version = AppVersion(fields: fields)
        let last = observe(id)
        guard last.observation == first.observation, last.caskfile == first.caskfile else { return invalid(.identityUnverified) }
        return .init(managed: first.observation, app: version, valid: true,
                     identifierOnly: version == nil ? AppVersion.identifier(in: fields) : nil)
    }
}

package struct CaskStep: Codable, Equatable, Sendable {
    let listing: Listing
    let before: CaskSample
    let after: CaskSample?
    let skipped: Bool

    var valid: Bool {
        guard before.valid, let after, after.valid else { return false }
        if let old = before.identifier, let new = after.identifier { return old == new }
        return true
    }
}

struct UpgradeDecision {
    let outcome: UpgradeOutcome
    let reason: String

    init(_ outcome: UpgradeOutcome, _ reason: String) {
        self.outcome = outcome
        self.reason = reason
    }

    static func decide(target: UpgradeTarget, step: UpgradeStepEvidence, final: UpgradeInstallationEvidence, terminal: Bool) -> Self {
        func classify(_ before: UpgradeObservation, _ after: UpgradeObservation) -> UpgradeOutcome {
            .classify(started: step.started, interrupted: step.interrupted || step.timedOut, terminal: terminal,
                      exitCode: step.exitCode, diagnostic: step.diagnostic, before: before, after: after, noSudoRefusal: step.noSudoRefusal)
        }
        if step.cask?.skipped == true { return Self(.alreadyCurrent, "current-at-launch") }
        let managed = classify(target.baseline, final.observation)
        guard let cask = step.cask else { return Self(managed, "managed") }
        switch managed {
        case .failed, .needsPassword, .notAttempted: return Self(managed, "command-or-identity-failure")
        default: break
        }
        guard final.observation.managedVersion != nil, final.caskfile != nil else {
            return Self(.completedUnverified, "missing-final-proof")
        }
        guard let after = cask.after else { return Self(.completedUnverified, "missing-return-proof") }
        let fallback = classify(cask.before.managed, after.managed)
        if case .failed = fallback { return Self(fallback, "step-identity-failure") }
        guard cask.valid, cask.before.managed.managedVersion != nil, after.managed.managedVersion != nil else { return Self(.completedUnverified, "invalid-evidence") }
        if let app = after.app, app.currency(cask.listing, managedAfter: after.managed.managedVersion) != .reached {
            return Self(.completedUnverified, "target-unverified")
        }
        guard let old = cask.before.app, let new = after.app else { return Self(fallback, "managed-fallback") }
        switch AppVersion.compare(AppVersion.components(old.short, for: cask.listing).primary,
                                  AppVersion.components(new.short, for: cask.listing).primary) {
        case .orderedAscending: return Self(.upgraded(to: new.short), "app-version")
        case .orderedDescending, nil: return Self(.completedUnverified, "app-progress-unverified")
        case .orderedSame: break
        }
        if let left = old.build, let right = new.build, let order = AppVersion.compare(left, right) {
            switch order {
            case .orderedAscending: return Self(.upgraded(to: "\(new.short) (build \(right))"), "app-build")
            case .orderedDescending: return Self(.completedUnverified, "build-decreased")
            case .orderedSame: break
            }
        } else if old.build != new.build { return Self(.completedUnverified, "build-incomparable") }
        return Self(.alreadyCurrent, "app-unchanged")
    }
}

extension UpgradeStepEvidence {
    func logFields() -> [String: LogValue] {
        guard let cask else { return [:] }
        var fields: [String: LogValue] = ["targetVersion": .string(cask.listing.version)]
        for (key, sample) in [("Before", cask.before), ("After", cask.after)] {
            guard let sample else { continue }
            if let version = sample.managed.managedVersion { fields["managed" + key] = .string(version) }
            if let app = sample.app { fields["short" + key] = .string(app.short) }
            if let build = sample.app?.build { fields["build" + key] = .string(build) }
        }
        if started, exitCode == 0, !interrupted, !timedOut, cask.valid,
           let old = cask.before.app, old == cask.after?.app, cask.before.managed != cask.after?.managed {
            fields["managedOnly"] = .bool(true)
        }
        return fields
    }
}

extension UpgradeRun {
    func project(_ target: UpgradeTarget, step: UpgradeStepEvidence, final: UpgradeInstallationEvidence, terminal: Bool) {
        let decision = UpgradeDecision.decide(target: target, step: step, final: final, terminal: terminal)
        // Reinstall cannot be proved by a receipt change alone.
        if isReinstall, case .upgraded = decision.outcome,
           step.cask?.after?.app == nil || final.observation.managedVersion != target.listing.version {
            outcomes[target.id] = .completedUnverified
            decisionReasons[target.id] = "reinstall-unverified"
            return
        }
        outcomes[target.id] = decision.outcome
        decisionReasons[target.id] = decision.reason
    }
}
