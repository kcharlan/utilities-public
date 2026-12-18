import Foundation

/// Presentation only. Keep ReleaseID and Homebrew comparisons lossless.
public struct VersionPresentation {
    struct Parts {
        let raw: String
        let primary: String
        let suffix: String?
        let format: String?
        let count: Int

        init(_ raw: String, kind: PackageKind) {
            self.raw = raw
            let fields = kind == .cask ? raw.components(separatedBy: ",") : [raw]
            count = fields.count
            guard count > 1,
                  fields[0].wholeMatch(of: /[vV]?[0-9]+(?:\.[0-9]+)*(?:[-+_a-zA-Z][a-zA-Z0-9._+-]*)?/) != nil,
                  fields.dropFirst().allSatisfy({ $0.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._+-]*/) != nil })
            else {
                primary = raw
                suffix = nil
                format = count > 1 ? "unrecognized" : nil
                return
            }
            primary = fields[0]
            suffix = fields.dropFirst().joined(separator: ",")
            format = count > 2 ? "multiple" : fields[1].allSatisfy(\.isNumber) ? "numeric-suffix" : "text-suffix"
        }
    }

    let current: Parts
    let previous: Parts?
    public let change: String?
    public var available: String { change ?? current.primary }
    public var old: String? { change == nil ? previous?.primary : nil }
    public var detail: String {
        previous.map { "\($0.raw) → \(current.raw)" } ?? current.raw
    }

    public init(_ listing: Listing, previous raw: String? = nil) {
        self.init(version: ReleaseID(listing).displayVersion, kind: listing.kind, previous: raw)
    }

    public init(version: String, kind: PackageKind, previous raw: String?) {
        let next = Parts(version, kind: kind)
        let prior = raw.map { Parts($0, kind: kind) }
        current = next
        previous = prior
        guard let prior, prior.raw != next.raw, prior.primary == next.primary else {
            change = nil
            return
        }
        // A length budget for a single row, independent of the suffix's meaning.
        if let from = prior.suffix, let to = next.suffix, from.count + to.count <= 16 {
            change = "\(next.primary) (\(from) → \(to))"
        } else {
            change = "\(next.primary) · Release changed"
        }
    }
}

extension UpgradeRun {
    // Format a copy so upgrade evidence and event logs keep the verified version.
    public func displayedOutcome(for target: UpgradeTarget) -> UpgradeOutcome? {
        let outcome = outcomes[target.id]
        guard case .upgraded(let version) = outcome, case .verified(let before) = target.baseline else { return outcome }
        // App decisions already carry the observed short version and any build-only increase.
        if decisionReasons[target.id] == "app-version" || decisionReasons[target.id] == "app-build" { return outcome }
        let previous = steps[target.id]?.cask?.before.managed.managedVersion ?? before
        let display = VersionPresentation(version: version, kind: target.id.kind, previous: previous)
        return .upgraded(to: display.available)
    }

    public var displayedSummary: String {
        UpgradeSummary.format(targets.map { ($0.id.name, displayedOutcome(for: $0) ?? .notAttempted) }, problem: problem)
    }
}

/// Session-local diagnostics, fed only from watched and installed packages.
struct VersionDiagnostics {
    private var formats: [PackageName: Set<String>] = [:]
    private var changes: [PackageName: String] = [:]

    mutating func observe(_ listing: Listing, previous: String?, log: any EventLogging) {
        guard listing.kind == .cask else { return }
        let name = listing.name
        let display = VersionPresentation(listing, previous: previous)
        var seen = Set<String>()
        for part in [display.current, display.previous].compactMap({ $0 }) {
            guard let format = part.format else { continue }
            let key = "\(format)-\(part.count)"
            guard seen.insert(key).inserted else { continue }
            guard formats[name]?.contains(key) != true else { continue }
            log.record(part.suffix == nil ? "version.unrecognized" : "version.compacted",
                       ["name": .string(name.rawValue), "kind": "cask", "raw": .string(part.raw),
                        "display": .string(part.primary), "components": .int(part.count), "format": .string(format)])
        }
        formats[name] = seen.isEmpty ? nil : seen
        if let previous, let change = display.change, changes[name] != display.detail {
            changes[name] = display.detail
            log.record("version.disambiguated", ["name": .string(name.rawValue), "previous": .string(previous),
                       "available": .string(listing.version), "display": .string(change), "reason": "identical-primary-version"])
        }
    }
}
