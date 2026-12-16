import Foundation
import Testing
@testable import BrewVersionCore

struct VersionPresentationTests {
    @Test func compactOnlyRecognizedCasks() {
        for raw in ["2.1", "2.1-beta.3", "2.1+synthetic", "latest", ",123", "2.1,", "2.1,,3", "unknown,3", "2.1,not valid"] {
            #expect(VersionPresentation(watchListing(raw, kind: .cask)).available == raw)
        }
        for raw in ["2.1,9999999999999999", "2.1,deadbeef", "2.1,3,synthetic", "2.1,4.0"] {
            let listing = Listing(name: PackageName("synthetic-owner/synthetic-tap/synthetic-app")!, kind: .cask, version: raw)
            let display = VersionPresentation(listing, previous: "2.0,42")
            #expect(display.available == "2.1")
            #expect(display.old == "2.0")
            #expect(display.detail == "2.0,42 → \(raw)")
            #expect(ReleaseID(listing).displayVersion == raw)
        }
        #expect(VersionPresentation(watchListing("2.1,42", revision: 3)).available == "2.1,42_3")
    }

    @Test func suffixUpdatesRetainIdentityAndDistinguishAlerts() throws {
        let old = watchListing("2.1,41", kind: .cask)
        let next = watchListing("2.1,42", kind: .cask)
        var entry = baseline(old)
        entry.skippedRelease = ReleaseID(old)
        let (updated, alert) = evaluate(entry, listing: next, installed: .init(version: old.version, source: .caskroom))
        #expect(updated.isAmber)
        #expect(updated.notifiedRelease == ReleaseID(next))
        #expect(alert?.title.contains("2.1 (41 → 42)") == true)
        #expect(!brewCovers(old, announced: next))
        let long = watchListing("2.1,9999999999999999", kind: .cask)
        var first = evaluate(baseline(old), listing: long, installed: nil).0
        first.alertPendingSince = Date()
        #expect(notice(for: first)?.title.contains("2.1 · Release changed") == true)
        let other = Listing(name: PackageName("synthetic-other")!, kind: .cask, version: "3.0,synthetic")
        let second = WatchEntry(name: other.name, lastListing: other, installed: .init(version: "2.0,1", source: .caskroom), alertPendingSince: Date())
        let digest = try #require(alertDigest(for: [first, second]))
        #expect(digest.body.contains("2.1 · Release changed"))
        #expect(digest.body.contains("synthetic-other 3.0"))
        #expect(!digest.body.contains("3.0,synthetic"))
        #expect(notice(for: second)?.body == "You have 2.0.")
    }

    @Test func diagnosticsFollowFormatsAndDistinctChanges() {
        let log = GateEventRecorder()
        var diagnostics = VersionDiagnostics()
        for raw in ["2.1,42", "2.1,42", "2.1,43", "3.0,synthetic", "3.0,", "3.0,"] {
            diagnostics.observe(watchListing(raw, kind: .cask), previous: "2.1,41", log: log)
        }
        #expect(log.recorded == ["version.compacted", "version.disambiguated", "version.disambiguated",
                                 "version.compacted", "version.unrecognized"])
    }
}
