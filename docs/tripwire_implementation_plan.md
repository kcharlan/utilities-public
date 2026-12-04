# Tripwire implementation plan

Tripwire watches web pages from a native macOS console. Use the
[interactive mockup](../tripwire/docs/mockups/tripwire_mockup.html) for the console's
presentation and [Telltale](../telltale/README.md) for the app structure. Mockup controls
and sample data belong to the prototype.

## 1. Background the design rests on

Use rendered captures because pages can load their contents through JavaScript and raw
markup can change on a repeat visit. Phrase watches cover pages whose surrounding
content rotates. Use one generic loader with WebKit's default identity and treat
refusals as specified in [The check decision](#54-the-check-decision-comparecheckevaluatorswift).
The exploratory spike was discarded. Use synthetic fixtures for verification.

## 2. Decisions

- **Platform**. Use [Telltale's package](../telltale/Package.swift) for the tools version,
   platform minimum and language mode. Use AppKit lifecycle and SwiftUI content.
- **App lifecycle**. Use a regular Dock app (`LSUIElement = false`, activation
  policy `.regular`) with a single writer process. Keep checking until Quit.
  Show the console at every launch, including login. Open at login starts off.
  The app has no collector or CLI mode.
- **Checking defaults**. Use anything-change for new pages, one hour for
  `defaultIntervalSeconds` and 3 for `failuresBeforeAlert`. Use custom intervals
  from [Interval](#51-interval-intervalswift) with no presets or jitter.
- **Browser identity and data**. Use WebKit's default user agent
  (`customUserAgent` and `applicationNameForUserAgent` unset). The sign-in
  window and loader share the live app's `WKWebsiteDataStore.default()`. WebKit
  manages its own cookies and site data under the user Library. Tripwire has
  no credential store and never imports another browser's cookies.
- **Private database**. Use `~/Library/Application Support/Tripwire/tripwire.sqlite`
  in a mode-0700 directory with mode-0600 regular files. Set `umask(0o077)` at
  launch for the database, sidecars and instance lock. Guard the single writer
  before opening the database.
- **Console**. Group pages as specified in [Console window](#task-3-console-window).
  Leave manual reordering, import, export and an acceptance app out of this release.
- **Release identity**. Version 0.1.3, build 4 (`TripwireRelease.version` and `.build`), identifier `local.utilities.tripwire`. The bundle icon is `Resources/AppIcon.icns`, drawn by `tools/make_icon.swift`.

## 3. Layout

```
tripwire/
  Package.swift  Makefile  README.md  .gitignore
  Resources/Info.plist  Resources/AppIcon.icns
  docs/mockups/tripwire_mockup.html          (exists)
  tools/install.sh  tools/resolve_signing_identity.sh  tools/make_icon.swift
  Sources/TripwireCore/                      (no AppKit, WebKit or SwiftUI imports)
    Release.swift  Paths.swift  Interval.swift  Records.swift  Copy.swift  Settings.swift
    Compare/Capture.swift  Compare/Comparison.swift  Compare/CheckEvaluator.swift
    Store/Schema.swift  Store/Store.swift  Store/Store+Pages.swift  Store/Store+Checks.swift
  Sources/Tripwire/
    TripwireMain.swift  AppDelegate.swift  AppInstanceGate.swift  ApplicationMenu.swift
    SystemEvents.swift  PageLoader.swift  CheckRunner.swift  CheckScheduler.swift
    UserNotifier.swift  LoginItem.swift  Theme.swift
    PagesModel.swift  MainWindowController.swift  MainView.swift  SidebarView.swift
    OverviewView.swift  WireStripView.swift  PageDetailView.swift  PageEditorView.swift
    SettingsView.swift  BrowserWindowController.swift
  Tests/TripwireTestSupport/   Tests/TripwireCoreTests/   Tests/TripwireAppTests/
  Tests/ReleaseChecks/         Tests/Snapshots/
tools/deploy_tripwire.mjs
tools/tests/deploy_tripwire.test.mjs  tools/tests/tripwire-deployment-fixture.mjs
```

Use the Telltale manifest's equivalent target dependencies, with
`TripwireTestSupport` depending on `TripwireCore` and no collector or package dependencies.
Add targets when their task introduces sources. Follow
[Verify plan ports by test identity and injected boundaries](lessons_learned.md#2026-10-27-verify-plan-ports-by-test-identity-and-injected-boundaries)
for port headers and test mappings.

## 4. Data model

`Sources/TripwireCore/Store/Schema.swift`, `currentVersion = 1`. Times are REAL Unix seconds.
`capture` and `difference` columns hold JSON encodings of `Capture` and `Difference`.

```sql
CREATE TABLE pages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    mode TEXT NOT NULL,                       -- WatchMode raw value
    phrase TEXT,                              -- NULL when mode = 'any'
    interval_seconds INTEGER,                 -- NULL = use the default setting
    paused INTEGER NOT NULL DEFAULT 0,
    revision INTEGER NOT NULL DEFAULT 0,      -- bumped by edits that invalidate a running check
    created_at REAL NOT NULL,
    last_check_at REAL,
    next_check_at REAL,                       -- NULL only while paused
    pending_since REAL,                       -- a difference awaiting confirmation
    pending_location_key TEXT,
    automatic_noise_location_key TEXT,
    consecutive_failures INTEGER NOT NULL DEFAULT 0,
    failure_kind TEXT,                        -- FailureKind raw value
    failure_detail TEXT,
    failure_episode_id TEXT,
    failure_acknowledged INTEGER NOT NULL DEFAULT 0,
    failure_notified INTEGER NOT NULL DEFAULT 0,
    CHECK ((pending_since IS NULL) = (pending_location_key IS NULL))
);
CREATE TABLE baselines (
    page_id INTEGER PRIMARY KEY REFERENCES pages(id) ON DELETE CASCADE,
    captured_at REAL NOT NULL,
    capture TEXT NOT NULL
);
CREATE TABLE noise (
    page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,                       -- 'text' | 'image'
    value TEXT NOT NULL,
    source TEXT NOT NULL,                     -- 'auto' | 'user'
    added_at REAL NOT NULL,
    PRIMARY KEY (page_id, kind, value)
);
CREATE TABLE changes (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
    detected_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    capture TEXT,                             -- the latest differing page; NULL once closed
    captured_at REAL,                         -- timestamp of that capture
    difference TEXT NOT NULL,
    closed_at REAL,                           -- NULL while open
    resolution TEXT                           -- 'seen' | 'reverted' | 'ignored' | 'reset'
);
CREATE UNIQUE INDEX idx_changes_open ON changes (page_id) WHERE closed_at IS NULL;
CREATE TABLE events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
    at REAL NOT NULL,
    text TEXT NOT NULL
);
CREATE INDEX idx_events_page_at ON events (page_id, at);
CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
```

The partial unique index allows at most one open change per page. `events` is the detail
view's History, pruned to the newest 200 rows per page when a row is added.

In `Settings.swift`, port `SettingKey` and `Appearance` from
[Telltale's Settings](../telltale/Sources/TelltaleCore/Settings.swift). Declare
`defaultIntervalSeconds` and `failuresBeforeAlert` as integer keys using the checking
defaults above, and `appearance` as an `Appearance` key.

Port `open`, `transaction`, `value`, `set`, their SQLite helpers and `StoreError` from
[Telltale's Store](../telltale/Sources/TelltaleCore/Store/Store.swift). Keep the read-only
and creating-writer modes, with Tripwire's directory mode, schema and error labels.

## 5. Core types and rules

### 5.1 Interval (`Interval.swift`)

```swift
public enum IntervalUnit: String, CaseIterable, Sendable { case minutes, hours, days }
public struct Interval: Equatable, Sendable {
    public let seconds: Int
    public static let range = 60...(365 * 86_400)
    public init?(count: Int, unit: IntervalUnit)      // nil outside range or count < 1
    public init?(seconds: Int)                         // nil outside range or not a whole minute
    public var parts: (count: Int, unit: IntervalUnit) // the largest unit that divides evenly
    public var phrase: String
}
```

`phrase` uses the mockup's `fmt` wording. Check for overflow before multiplying the count
by the unit. Use `IntervalTests` for the worked cases.

### 5.2 Capture (`Compare/Capture.swift`)

```swift
public enum WatchMode: String, Codable, Sendable { case any, textDisappears, textAppears }
public struct Capture: Codable, Equatable, Sendable {
    public static let maxLines = 20_000
    public static let maxLineLength = 500
    public static let maxImageURLBytes = 8_192
    public let status: Int            // main-frame HTTP status; 0 when the response had none
    public let finalURL: String       // the address the page ended on
    public let textLines: [String]
    public let imageURLs: [String]
    public static func make(status: Int, finalURL: String, rawText: String, rawImages: [String]) -> Capture
    public var locationKey: String
    public var isRefusal: Bool        // status is in CheckEvaluator.refusalStatuses
}
public enum PageAddress {
    public static func validate(_ text: String) -> URL?
    public static func locationKey(_ url: URL) -> String
}
public enum LoadFailure: Equatable, Sendable { case network(String), timeout }
public enum LoadResult: Equatable, Sendable { case loaded(Capture), failed(LoadFailure) }
```

`make` normalizes text: split on newlines; in each line collapse every run of whitespace to
one space and trim; drop empty lines; truncate each line to `maxLineLength`; keep the first
`maxLines`. For images, parse the resolved address, accept HTTP(S), strip query and
fragment, and omit an unparseable address or one whose normalized UTF-8 length exceeds
`maxImageURLBytes`. Then apply the array cap. Arrays keep page order. A refusal
capture is normalized like any other and keeps its text and images (since 0.1.1).

`PageAddress.validate` trims input and requires an absolute HTTP(S) URL with a nonempty
host and no userinfo. For landing keys, lowercase the host and remove one trailing slash
from the percent-encoded path. Use one shared scheme marker for HTTP and HTTPS at their
respective default ports. For a nondefault port, include the lowercased scheme and port.
Preserve the percent-encoded query, including query order, and omit the fragment. Apply
the same key to the entered URL and `Capture.finalURL`. The first baseline may use a
stable redirect destination. A later query-only redirect can change that landing.
Store and open the entered address with its query intact. See `CaptureTests` for
worked cases.

### 5.3 Comparison (`Compare/Comparison.swift`)

```swift
public struct Noise: Equatable, Sendable {
    public var text: Set<String>; public var images: Set<String>
}
public enum PhraseFlip: String, Codable, Sendable { case disappeared, appeared }
public struct Difference: Codable, Equatable, Sendable {
    public var addedLines: [String], removedLines: [String]
    public var addedImages: [String], removedImages: [String]
    public var statusBefore: Int?, statusAfter: Int?     // nil when the status is unchanged
    public var phrase: PhraseFlip?                        // set only in the text modes
    public var watchedText: String?                       // set with phrase
    public var isEmpty: Bool
    public var summary: String
}
public enum Comparison {
    public static func noise(between a: Capture, and b: Capture) -> Noise
    public static func difference(from baseline: Capture, to current: Capture, noise: Noise) -> Difference
    public static func contains(_ capture: Capture, phrase: String) -> Bool
}
```

- `noise(between:and:)` returns every text line whose number of occurrences differs between
  the two captures, and image addresses whose counts differ only when each capture has images
  the other lacks (a swap). Images only one load has are an omission, not variation, and are
  not learned.
- `restoringOmittedImages(from:into:)` returns the second capture with the first capture's
  extra images appended (capped at `Capture.maxLines`) when the second only omitted images,
  that is, it has none the first lacks and the first has some it lacks. Otherwise it returns
  the second capture unchanged.
- `difference` skips values in `noise`. For each other value, a higher count in `current`
  puts it in the added list once per extra occurrence, and a lower count puts it in the
  removed list once per missing occurrence. Added values keep the order of first appearance
  in `current`, removed values that of `baseline`. The status fields are set when the
  statuses differ.
- `contains` joins `textLines` with single spaces and compares case-insensitively after
  applying the same whitespace collapse and trim to the phrase. It does not apply noise.
- `isEmpty` is true when there are no changed fields. Build `summary` in the order
  text, images, status, watched phrase, separating nonempty parts with ", ".
  For each content kind use "<count> <singular or plural noun> added" or
  "<count> <singular or plural noun> removed". When both counts are nonzero,
  use the noun in the added part only. The status part is
  "status changed from <before> to <after>". The phrase part is
  "“<watchedText>” is no longer on the page" or "“<watchedText>” is now on the page".
  Capitalize the first letter of the sentence without modifying a quoted phrase.
  Put worked strings in `ComparisonTests`.

### 5.4 The check decision (`Compare/CheckEvaluator.swift`)

A pure function. The runner supplies the loads and the store applies the decision.

```swift
public struct PageSnapshot: Sendable {
    public var addressKey: String                // PageAddress.locationKey of the entered address
    public var mode: WatchMode; public var phrase: String?
    public var baseline: Capture?; public var noise: Noise; public var userNoise: Noise
    public var automaticNoiseLocationKey: String?
    public var openChange: Difference?           // nil when no change is open
    public var pendingSince: Date?
    public var pendingLocationKey: String?
    public var consecutiveFailures: Int
    public var failureAcknowledged: Bool; public var failureNotified: Bool
}
public enum FailureKind: String, Sendable { case network, timeout, unstable, redirected, http }
public enum RebaseReason: Equatable, Sendable { case returnedToAddress, firstReadableText, refusalText }
public enum CheckOutcome: Equatable, Sendable {
    case baselineCaptured(Capture)               // first baseline
    case rebased(Capture, RebaseReason)
    case refusalContinues(Capture)                // refresh an existing refusal baseline
    case unchanged(rebaseline: Capture?)         // non-nil: a text mode re-armed silently
    case pending                                 // differs; confirm after confirmationDelay
    case awaitingConfirmation                    // differs before the confirmation is due
    case changed(Capture, Difference)            // confirmed new change
    case changeUpdated(Capture, Difference)      // open change, different content than before
    case stillChanged(Capture)                   // refresh the capture without changing the displayed difference
    case reverted                                // open change, page matches the baseline again
    case failed(kind: FailureKind, detail: String)
}
public struct CheckDecision: Equatable, Sendable {
    public var outcome: CheckOutcome
    public var observedLandingKey: String?       // set for a nonfailed outcome
    public var newNoise: Noise                   // to add with source 'auto'
    public var postFailureAlert: Bool
    public var postRecoveryNotice: Bool
}
public enum CheckEvaluator {
    public static let confirmationDelay: TimeInterval = 60
    public static let refusalStatuses: Set<Int> = Set([401, 403, 407, 429]).union(500...599)
    public static let noiseGuardMinimumLines = 4
    public static let automaticNoiseLimit = 5_000
    public static func evaluate(_ page: PageSnapshot, first: LoadResult, second: LoadResult?, beganAt: Date,
                                failuresBeforeAlert: Int) -> CheckDecision
}
```

`second` is nil exactly when `first` failed. Apply the rules in order. Finish with the
bookkeeping appropriate to the outcome.

- **Load failure.** If either load failed, return `.failed` with kind `.network`
  (detail is the error text) or `.timeout` (empty detail).
- **Disagreeing loads.** Let `a` and `b` be the loaded captures, with `b` current.
  Different landing keys or statuses give `.failed(.unstable, "")`.
- **Landing and refusal.** Given a baseline, a different landing key other than
  `page.addressKey` gives `.failed(.redirected, b.finalURL)`. A refusal after a readable
  baseline gives `.failed(.http, String(b.status))`. The noise guard below applies to
  refusals too. After it, with no baseline a refusal gives `.baselineCaptured(b)`. A
  refusal after a refusal baseline with another status or landing gives
  `.refusalContinues(b)`. A refusal with content, after a refusal baseline of the same
  status and landing that has no lines and no images (captured before 0.1.1), gives
  `.rebased(b, .refusalText)` silently. Otherwise a refusal after a same-status,
  same-landing refusal baseline is compared like a readable page. When a refused page becomes readable,
  an anything-change watch compares it with an empty capture (every line is new) and follows
  ordinary difference and confirmation, while a
  text watch prepares `.rebased(b, .firstReadableText)`. A readable page returning
  from a readable redirected baseline to its entered address prepares
  `.rebased(b, .returnedToAddress)`.
- **Omitted images.** After the stability checks (same location key and status), let `b` be
  `Comparison.restoringOmittedImages(from: a, into: second)`. Every comparison, baseline
  and redirect check below uses `b`; learning uses the raw pair, and the observed landing key
  comes from the raw second load.
- **Noise guard.** Use `page.noise` when `b.locationKey == page.automaticNoiseLocationKey`
  and `page.userNoise` otherwise. Take the baseline's text set as the reference
  only when the baseline is from this landing and is readable with a readable `b`, or is a
  refusal with text and the same status as a refusing `b`. Otherwise use the union of both new
  captures' text sets. Subtract the selected noise from the reference. Compute the
  candidate from `Comparison.noise(between: a, and: <raw second load>)` minus the same selected noise.
  If the reference meets
  `noiseGuardMinimumLines` and `reference.intersection(candidate.text).count * 2 > reference.count`,
  return `.failed(.unstable, "")`, except when both loads are refusals: then treat
  both as empty (status and final URL kept) and return `.baselineCaptured` of that empty
  capture with no baseline or `.refusalContinues` of it otherwise, so a block page with
  rotating content is compared on its status alone. Otherwise learn the candidate as `newNoise` and
  use the selected noise plus `newNoise` as `noise` for the current comparison.
  After the guard, return `.baselineCaptured(b)` for a first baseline or the
  prepared `.rebased` outcome when applicable. Otherwise compare.
- **Difference.**
   - mode `any`: `d = Comparison.difference(from: baseline, to: b, noise: noise)`;
     `differs = !d.isEmpty`; `reArm = false`.
   - text modes: `was = contains(baseline, phrase)`, `now = contains(b, phrase)`.
     `textDisappears`: `differs = was && !now`, `d.phrase = .disappeared`, `reArm = !was && now`.
     `textAppears`: `differs = !was && now`, `d.phrase = .appeared`, `reArm = was && !now`.
     Set `d.watchedText` from the trimmed configured phrase. Leave the line, image and
     status fields empty in text modes.
- **Outcome.**
   - open change, `!differs` → `.reverted`
   - open change, `d == page.openChange` → `.stillChanged(b)`
   - open change, otherwise → `.changeUpdated(b, d)`
   - no open change, `!differs` → `.unchanged(rebaseline: reArm ? b : nil)`
   - no open change, `differs`, no pending confirmation from this landing → `.pending`
   - no open change, `differs`, `beganAt < pendingSince + confirmationDelay` →
     `.awaitingConfirmation`
   - no open change, `differs`, `beganAt >= pendingSince + confirmationDelay` →
     `.changed(b, d)`

**Failure bookkeeping.** Leave `observedLandingKey` nil. `newNoise` is empty and
`postRecoveryNotice` is false.
`postFailureAlert` is true when `page.consecutiveFailures + 1 >= failuresBeforeAlert`,
`!page.failureNotified` and `!page.failureAcknowledged`.

**Success bookkeeping.** Set `observedLandingKey` to `b.locationKey` and
use empty `newNoise` if the outcome skipped the noise guard.
`postFailureAlert` is false. `postRecoveryNotice` is true when
`page.consecutiveFailures > 0` and (`page.failureNotified` or `page.failureAcknowledged`).

### 5.5 Applying a decision and user actions (`Store/Store+Checks.swift`, `Store+Pages.swift`)

```swift
/// Return the post-write record, or nil without writes when the revision no longer applies.
public func apply(_ decision: CheckDecision, to pageID: Int64, expectedRevision: Int, at now: Date) throws -> PageRecord?
```

Use one transaction, including the returned record. Reject deleted or paused pages and
revision mismatches. `interval` is the resolved current interval.
Every schedule write keeps `next_check_at` NULL while paused. Read dates and settings
from the stored page in this transaction. When saving a capture, store `now` alongside it.
Treat `pending_since` and `pending_location_key` as a pair. Clearing one clears both.

| Outcome | Writes |
|---|---|
| every outcome | set `last_check_at = now` |
| every outcome with `observedLandingKey` | if the key differs from `automatic_noise_location_key`, remove old automatic noise and store the new location key; append learned rows and trim the oldest automatic rows to `automaticNoiseLimit` |
| `baselineCaptured` | insert the baseline; event "Started watching"; `next = now + interval` |
| `rebased` | replace the baseline; close an open change with `'reset'`; clear pending confirmation; record "Now loads at its own address. Started fresh" for `.returnedToAddress` or "Started watching readable text" for `.firstReadableText` or "Now reads the page's text" for `.refusalText`; `next = now + interval` |
| `refusalContinues` | replace the refusal baseline if the landing or status changed; close any open change with `'reverted'` and record "Page unavailable again" if closed; clear pending confirmation; `next = now + interval` |
| `unchanged` | `pending_since = NULL`; replace the baseline when `rebaseline` is set; `next = now + interval` |
| `pending` | set `pending_since = now` and `pending_location_key = observedLandingKey`; `next = now + confirmationDelay` |
| `awaitingConfirmation` | preserve `pending_since`; `next = pending_since + confirmationDelay` |
| `changed` | insert the open change with detection and update dates set to `now`; clear `pending_since`; event "Changed: <summary>"; `next = now + interval` |
| `changeUpdated` | update the open change's capture, difference and `updated_at`; `next = now + interval` |
| `stillChanged` | replace the open change's capture and leave its displayed timestamps as they were; `next = now + interval` |
| `reverted` | close the change with `'reverted'`; event "Changed back"; `next = now + interval` |
| `failed` | increment `consecutive_failures`; set kind and detail; clear `pending_since`; set `failure_notified` when `postFailureAlert`; when the count becomes 1, set `failure_episode_id` to a fresh UUID and record "Couldn't check: <failure sentence>"; `next = now + interval` |
| every outcome except `failed` | when `consecutive_failures > 0`: record "Can be checked again"; zero the count; clear kind, detail, episode id, acknowledged and notified |

Do not trim user noise. Insert candidates in kind and value order and use SQLite insertion
order to break age ties. A value evicted by the cap can affect subsequent checks.
Closing a change sets `closed_at` and its resolution, clears its capture and capture time, then prunes closed
changes to the newest 50 for that page, breaking ties by id.

User actions, each one transaction. When a state-changing action invalidates a check, bump
`revision` for each affected page. A discarded check leaves the new schedule alone.

- `addPage(name:url:mode:phrase:intervalSeconds:at:)`: `next_check_at = now`.
- `updatePage(...)`: save all edited fields. An address, mode or phrase change bumps
  `revision`, deletes the baseline, closes the open change with `'reset'`, clears pending
  confirmation and makes the page due. An address change also clears the failure fields,
  noise and its location key. With a same-address mode or phrase edit, retain the
  failure episode and noise.
  This immediate schedule takes precedence over an interval change in the same edit.
  An interval-only schedule change applies when unpaused, outside confirmation and
  before the existing due time: set `next_check_at = COALESCE(last_check_at, now) + newInterval`.
  A name edit needs no additional write.
- `deletePage(pageID:)`: cascade.
- `markSeen(pageID:at:)`: promote the open change's most recent capture and its
  capture time to the baseline, bump `revision`, close with `'seen'` and record
  "Marked as seen". No-op without an open change. `markAllSeen(at:)` does this
  for open changes including those on paused pages.
- `ignore(value:kind:pageID:at:)`: for an anything-change watch with an open card
  containing this value, promote or insert the row as `'user'`, bump `revision` and
  recompute the difference against the latest stored capture. Use the evaluator’s
  landing-based noise selection rule for that capture. Close an empty difference
  with `'ignored'`; otherwise update the card without a notification. A stale row action
  or a text-mode request is a no-op.
- `stopIgnoring(value:kind:pageID:at:)` and `clearAutoNoise(pageID:at:)`: delete the
  selected noise rows. After an actual deletion, bump `revision`, clear pending
  confirmation and request a new check. Keep the open card until a fresh check can compare
  against the edited noise. These values are eligible for future automatic learning.
- `resetBaseline(pageID:at:)`: bump `revision`, delete the baseline, automatic
  noise and its location key, close an open change with `'reset'`, clear pending confirmation and
  request a check. Record "Started fresh".
- `acknowledgeFailure(pageID:at:)`: for an active, unacknowledged episode, bump
  `revision`, set `failure_acknowledged = 1` and record "Acknowledged".
- `setPaused(_:pageID:at:)`: on a state change, bump `revision` and clear pending
  confirmation. Pausing clears the due date. Resuming makes the page due. Events
  "Paused" and "Resumed".
- `requestCheck(pageID:at:)`, `requestCheckAll(at:)`: for unpaused pages set
  `next_check_at = max(now, pending_since + confirmationDelay)` when confirmation is
  pending, and `now` otherwise. An ordinary request during a running check can
  coalesce with that check.
- `requestCheckAfterSignIn(pageID:at:)`: for an existing unpaused page, bump
  `revision`, clear pending confirmation and make it due. Discard any result
  started before sign-in closed. Apply the ordinary evaluator outcomes to the
  replacement check and the current open change, if any.
- `setDefaultInterval(_:at:)`: store the setting and apply the interval-only schedule
  rule in `updatePage` to each page using the default.
- `nextDuePage(at:excluding:) -> PageRecord?`: the unpaused and unexcluded page with the
  smallest `next_check_at <= now`; break ties by page id.
- `nextCheckDate(excluding:) -> Date?`: the smallest `next_check_at` among unpaused pages
  not in `excluding`.
- `page(_:)`, `pages()`, `noise(pageID:)`, `events(pageID:)`.

### 5.6 Records for the interface (`Records.swift`)

```swift
public struct PageRecord: Equatable, Sendable, Identifiable {
    public var id: Int64; public var name: String; public var url: URL
    public var mode: WatchMode; public var phrase: String?
    public var intervalSeconds: Int?; public var paused: Bool; public var revision: Int
    public var createdAt: Date; public var lastCheckAt: Date?; public var nextCheckAt: Date?
    public var pendingSince: Date?; public var pendingLocationKey: String?
    public var automaticNoiseLocationKey: String?
    public var consecutiveFailures: Int; public var failureKind: FailureKind?
    public var failureDetail: String?; public var failureEpisodeID: UUID?
    public var failureAcknowledged: Bool; public var failureNotified: Bool
    public var baseline: Capture?; public var baselineAt: Date?
    public var openChange: OpenChange?
    public var status: PageStatus
    public func snapshot(noise: Noise, userNoise: Noise) -> PageSnapshot
}
public struct OpenChange: Equatable, Sendable {
    public var id: Int64; public var detectedAt: Date; public var updatedAt: Date
    public var difference: Difference
}
public enum PageStatus: Equatable, Sendable { case paused, changed, couldntCheck, refused, starting, watching }
```

`status` is the first that applies: paused; changed (an open change); couldn't check
(a failure episode); starting (no baseline); refused (a refusal baseline); watching.
Change and failure indicators are independent of this grouping status. Show the
current failure sentence as soon as the first check fails, including in the detail
view for a changed or paused page with a retained episode. Keep an existing open
change actionable while paused.

## 6. Tasks

Work in task order. At each task run the complete `make -C tripwire test` for targets
introduced so far. Follow [agents.md](../agents.md) for the Bash assertion guard, test
scope and synthetic fixture policy. Stage the intended Bash scripts so the guard sees
them and stage the intended changed and new build inputs before any Git-index dry run.
Inject paths and services for tests. Use a nonpersistent WebKit data store and keep
network access limited to the synthetic loopback fixture described under **Loader checks**.

### Task 1: Package, store and comparison engine (`TripwireCore`)

Create the package with `TripwireCore`, `TripwireTestSupport` and `TripwireCoreTests`.

Create the core files in [Layout](#3-layout). Port `build`, `test`, `test-suite`
and `clean` from [Telltale's Makefile](../telltale/Makefile) with
`TEMP_NAMES := (^|_)tripwire[-_]`. Use Telltale's `.gitignore`,
`Tests/TelltaleTestSupport/{ScratchDirectory,TestPaths}.swift` and
`Tests/ReleaseChecks/{check_test_isolation,test_check_test_isolation,test_make_temp_wiring}.sh`
as the source for Tripwire's equivalents.

- `Release.swift`: `TripwireRelease` with `version`, `displayName` and
  `bundleIdentifier` from the release identity.
- `Paths.swift`: `TripwirePaths(home:)` exposes `appSupport`, `database` and
  `appLock` (`app.lock` beside the database) and resolves the live location in
  `static func live()`. Share private-directory creation and validation between
  the gate and the store. Reject an existing runtime directory, lock, database, or
  existing SQLite sidecar on wrong ownership, unexpected type, symlink or a
  permission mismatch with [Private database](#2-decisions). Require a single
  directory entry for each leaf file (`st_nlink == 1`). Validate the directory
  before acquiring the gate, check the acquired lock descriptor with `fstat`,
  and validate SQLite paths before opening them. Follow `AppInstanceGate.acquire`
  for opening the lock, validating its mode without changing permissions.
  Leave a rejected entry intact and report which path needs attention.
- `Copy.swift`: hold the copy in [Reference details](#7-reference-details) and
  use the event and summary text specified with their core behavior.
- `check_test_isolation.sh` forbids these patterns under `Tests/`: `TripwirePaths\.live\(\)`,
  `homeDirectoryForCurrentUser`, `NSHomeDirectory\(`, `~/Library`, `"/Users/`,
  `\bLoginItem\(\s*\)`, `SMAppService`, `UserDefaults\.standard`,
  `WKWebsiteDataStore\.default\(\)`, `UNUserNotificationCenter\.current\(\)`,
  `NSWorkspace\.shared\.open` and `URLSession`. `test_check_test_isolation.sh` proves each
  pattern in the script is caught and that a clean tree passes, as Telltale's does.

Tests (`Tests/TripwireCoreTests/`):

- `IntervalTests`: exercise [Interval](#51-interval-intervalswift), including
  boundaries, multiplication overflow and unit selection.
- `CaptureTests` and `PageAddressTests`: exercise [Capture](#52-capture-comparecaptureswift)
  with each normalization class, the text and image limits, a refusal and invalid input.
  Cover default-port upgrades and slash redirects alongside query-distinct landings.
- `ComparisonTests`: exercise [Comparison](#53-comparison-comparecomparisonswift),
  including reordered bags, repeated values and worked summary strings.
- `CheckEvaluatorTests`: assert the branches in
  [The check decision](#54-the-check-decision-comparecheckevaluatorswift), including
  before/at the confirmation deadline, unchanged and different refusals, refusal at
  the entered address after a readable redirect, a readable recovery in each watch
  mode, learning and guarding on rebase, and notification bookkeeping. Include new-only
  noise with little intersection with the baseline. Test recovery that changes landing
  during confirmation and show the first differing result on the new landing needs
  its own confirmation.
- `StoreTests`: reopen the database, check the schema, defaults and settings round
  trip, reject a higher `user_version` and check directory, main file and sidecar
  permissions under the launch umask. Exercise unsafe existing paths, including
  same-owner hard links, without modifying either name or its contents.
- `StoreChecksTests`: exercise the writes, scheduling, retention and user actions
  in [Applying a decision](#55-applying-a-decision-and-user-actions-storestorechecksswift-storepagesswift).
  Include permission-safe fixtures, delete cascade, unique open changes, a combined
  address and interval edit, a reset while paused, manual check during confirmation,
  refreshed capture promotion, and rejection of a stale revision after noise edits.
  Seed automatic and user noise at a redirected landing. Exercise a same-landing refusal,
  a refusal that moves the baseline to the entered address, a readable recovery that
  starts confirmation there and an unsuccessful landing change. Assert which noise the
  evaluator uses and which rows and location key the transaction retains.

Task check: `make -C tripwire build` exits successfully.

### Task 2: App shell, page loader and scheduler

Add the `Tripwire` executable target and `TripwireAppTests`. After this task the app runs
with no window: it opens the store, checks due pages and writes results.

- `TripwireMain.swift`: `@main`. Apply the storage umask first. Port the
  `LaunchCommand.parse` system-launch branch and its private matcher from
  [TelltaleMain.swift](../telltale/Sources/Telltale/TelltaleMain.swift). Return a launch
  decision for system launches. For invalid arguments print usage to standard error
  and exit with `LaunchCommand.usageExitCode` (64) before constructing live dependencies.
  A launch sets the activation
  policy, installs the menu, sets up the delegate and runs the app.
- Port [AppInstanceGate](../telltale/Sources/Telltale/AppInstanceGate.swift)
  with the private-path rules above, and port
  [SystemEvents](../telltale/Sources/Telltale/SystemEvents.swift).
- `ApplicationMenu.swift`: port `ApplicationMenu.install` from
  [Telltale's menu](../telltale/Sources/Telltale/ApplicationMenu.swift). Add
  "Settings…" (Command-comma) above Quit and "Show Tripwire" (Command-0) in the
  Window menu, after the standard Minimize (Command-M), Zoom and a separator, and make that
  menu `NSApp.windowsMenu`. Keep Close Window. Connect the closures when the console is available.
- `PageLoader.swift`:

  ```swift
  @MainActor protocol PageLoading { func load(_ url: URL) async -> LoadResult }
  struct LoaderTiming: Sendable {
      var navigationTimeout: Duration = .seconds(30)
      var tick: Duration = .seconds(1)
      var stableTicks = 3
      var settleLimit: Duration = .seconds(40)
  }
  @MainActor final class PageLoader: NSObject, PageLoading, WKNavigationDelegate {
      init(dataStore: WKWebsiteDataStore, timing: LoaderTiming = LoaderTiming())
      func makeConfiguration() -> WKWebViewConfiguration      // the seam the identity test reads
  }
  ```

  Each `load` makes a fresh `WKWebView` (1280 × 1600) from `makeConfiguration()` inside a
  borderless `NSWindow` at origin (−10000, −10000) with `isReleasedWhenClosed = false`,
  `ignoresMouseEvents = true`, `isExcludedFromWindowsMenu = true` and
  `collectionBehavior = [.transient, .ignoresCycle, .stationary]`, ordered with
  `orderFrontRegardless()`. Use the browser identity in [Decisions](#2-decisions).

  Sequence: load the request and wait for `didFinish`. `didFail` and
  `didFailProvisionalNavigation` give `.failed(.network(error.localizedDescription))`; no
  finish within `navigationTimeout` gives `.failed(.timeout)`. Record the main-frame
  `HTTPURLResponse.statusCode` in `decidePolicyFor navigationResponse`, which always allows.
  Handle `webViewWebContentProcessDidTerminate` as a network failure. Then every
  `tick` run `window.scrollTo(0, document.documentElement.scrollHeight)` and read
  `document.documentElement.scrollHeight` and the total `body.innerText` length of the readable
  documents; stop when both are unchanged for `stableTicks` consecutive ticks or `settleLimit`
  has passed. The readable documents are the main document followed, in document order, by
  each visible iframe's same-origin `contentDocument` and, recursively, its own frames. Skip a
  cross-origin frame (no readable `contentDocument`) and an iframe hidden by the image rule
  below (zero size, hidden computed visibility, `display: none` or zero opacity on itself or
  an ancestor). Then read in one script the readable documents' `body.innerText` joined in
  that order, `location.href`, and the resolved source (`currentSrc || src`) of each loaded
  image in those documents whose rendered width and height exceed 40 CSS pixels. Reject an
  image with no successful load, no rendered box, a hidden computed visibility, or zero
  effective opacity from itself or an ancestor. Include rendered images above the current
  viewport.

  Keep the latest main-frame status and capture from that same document. A new main-frame
  navigation supersedes the previous finish and restarts settling within the original
  load deadline. Treat a missing readable DOM or failed JavaScript evaluation as a
  network failure unless the final response is a refusal. Capture a refusal from its
  response metadata even when its body is empty. Bound navigation and settling together
  by the sum of their configured limits. Use independent timeout and cancellation
  completion so an unanswered navigation or JavaScript callback cannot hold cleanup.
  Resolve the load once and ignore callbacks from discarded navigation or load
  generations. On completion, stop loading, release the delegate and close the window.
- `CheckRunner.swift`:

  ```swift
  @MainActor protocol CheckEffects: AnyObject {
      func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision)
  }
  @MainActor final class CheckEffectsGroup: CheckEffects { func add(_ member: any CheckEffects) }
  @MainActor final class CheckRunner {
      init(store: Store, loader: any PageLoading, effects: any CheckEffects,
           now: @escaping () -> Date, reportFailure: @escaping (String) -> Void)
      /// False when the store failed; the scheduler then backs the page off.
      func check(_ page: PageRecord) async -> Bool
  }
  ```

  `check` reads the page's noise and records `beganAt` before awaiting a load. It obtains
  the loads described in [The check decision](#54-the-check-decision-comparecheckevaluatorswift),
  reads the current `failuresBeforeAlert` setting, and evaluates the original snapshot.
  Pass `now()` at application time and the original revision to `store.apply`. Report
  effects only for an applied result. Cancellation returns without applying or reporting
  effects. A thrown store error is passed to an injected `reportFailure` and `check`
  returns false.

  `CheckEffectsGroup` forwards in registration order. The delegate owns the
  model and notifier effects and registers them after creating the runner. Use
  weak references where needed to keep scheduler kick closures from retaining
  the composition.
- `CheckScheduler.swift`: `@MainActor final class CheckScheduler` with `start()`, `stop()`
  and `kick()`. One task loops: while `store.nextDuePage(at: now(), excluding: backedOff)`
  returns a page, `await runner.check(page)`; if that returns false, keep the page's id in an
  in-memory back-off set for 5 minutes. Then wait until the earlier of
  `store.nextCheckDate(excluding: backedOff)` and the next back-off expiry, or a `kick()`.
  If either store query throws, pass the error to `reportFailure` and wait one
  back-off interval or until a `kick()`. Check for cancellation before each due-page
  query and immediately after an awaited check. Exit the loop when cancelled, even
  if the same page remains due without a write.
  Inject the clock, wait and store queries for tests. Publish current checking
  state and the effective next wake date after each scheduling change, for the console.
  A kick wakes a waiter or leaves a wake signal for the next wait. Expire back-offs
  before the next due-page query. Stop
  cancels any wait or load, and a restart waits for the old loop to finish before running
  another. Recompute due work after a wake, with one check per overdue page.
  Suspension: `setAvailable(_:)` takes the screen's availability. Unavailable suspends at
  once: it cancels an in-progress check by restarting the loop, or wakes the waiter when idle.
  A suspended loop publishes no next wake and parks until woken, running no checks. Available
  again starts a resume task that sleeps `resumeDelay` (`CheckScheduler.defaultResumeDelay`,
  10 s, injectable) and then clears the suspension, kicks and publishes, so windows are
  visible again first. Any availability change cancels a pending resume. `stateChanged`
  reports `(checking, nextWake, paused)`.
- `AppDelegate.swift`: inject paths, the loader factory, event sources, activity
  begin/end, and `quit`/`reportFailure` closures. Follow the lifecycle seams in
  [Telltale's AppDelegate](../telltale/Sources/Telltale/AppDelegate.swift). On launch:
  acquire the instance gate (quit if
  another instance holds it); open the store read-write; build the effects group, runner and
  scheduler (passing `checkResumeDelay`, default `CheckScheduler.defaultResumeDelay`); start
  `SystemEvents` so a wake calls `scheduler.kick()` and availability changes call
  `scheduler.setAvailable(_:)`; set `scheduler.stateChanged` to update `PagesModel.nextWake`
  and `checksPaused`; start the scheduler;
  begin a `ProcessInfo` activity with `.userInitiatedAllowingIdleSystemSleep`, held until
  termination, so App Nap doesn't delay checks. On a gate or store error, report the
  failure and quit without starting the scheduler.
  `applicationShouldTerminateAfterLastWindowClosed` returns false.
  `applicationDidBecomeActive` refreshes the login state and calls `events.userActive()`.
  On terminate: stop the scheduler and events, end the activity, release the gate.
- `SystemEvents.swift`: `SystemEvent` covers wake, screens slept/woke, screen locked/unlocked,
  screen saver started/stopped and session resigned/activated. `ScreenState` holds
  `displaysAsleep`, `locked`, `screenSaver` and `sessionAway`; `available` is true when none
  is set. `SystemEvents(sources:initial:wake:availability:)` seeds its state from `initial` on
  `start()` (native: `CGSessionCopyCurrentDictionary` for locked and off-console; displays
  assumed awake, screen saver off) and reports availability, then calls `availability` only
  when `available` changes. `userActive()` resets the state to available, clearing a missed
  notification. `NativeSystemEvents` observes the workspace wake, screens sleep/wake and
  session resign/become-active notifications, plus the distributed `com.apple.screenIsLocked`,
  `screenIsUnlocked`, `screensaver.didstart` and `screensaver.didstop` notifications with
  `.deliverImmediately`, because a Dock app that is rarely active would otherwise receive
  them only on activation. `PagesModel.checksPaused` makes `ActivityCopy.statusLine` return
  `ActivityCopy.pausedLine` ("Paused while the screen is off or locked") when no check is
  running.

Tests (`Tests/TripwireAppTests/`):

- `CheckRunnerTests`: with a scripted `PageLoading` double: the second load is skipped after
  a failed first; applied state and effects match [Applying a decision](#55-applying-a-decision-and-user-actions-storestorechecksswift-storepagesswift);
  edits to page or noise, closing sign-in during a load, and cancellation during a
  load produce no stale write or effect. After sign-in, cover pending confirmation
  for a new change and a silent update to an existing open change.
  Verify a store error returns false.
- `CheckSchedulerTests`: due pages run in `next_check_at` order without overlap; a `kick()`
  during a wait runs a newly due page; paused pages never run; an overdue page runs once; a
  page whose check returned false is not retried until its back-off expires while other pages
  still run, and while it is the only due page the scheduler asks for one wait, of the
  back-off's length, instead of looping. Inject a failing due-page or next-date query
  and verify it sleeps after reporting; test kicks before and during a wait, and
  cancel/restart during a load.
- `AppDelegateTests`: a second instance quits; launch with a scratch home creates the
  database; terminate releases the gate. Port the shape of Telltale's `AppDelegateTests` and
  `AppInstanceGateTests`.
- `LaunchArgumentTests`: exercise the parser directly for system and invalid arguments,
  porting the system cases in `LaunchCommandTests` in
  [NotificationCheckTests.swift](../telltale/Tests/TelltaleAppTests/NotificationCheckTests.swift).
  Use the invalid-argument executable smoke below to check stderr and exit status.

**Loader checks.** Run a standalone synthetic AppKit renderer through
`Tests/ReleaseChecks/check_loader.sh`. Build the maintained core and `PageLoader.swift`
in a scratch SwiftPM package with `Tests/LoaderChecks/main.swift`, following the
scratch pattern of [Telltale's snapshot builder](../telltale/Tests/Snapshots/build.sh).
Keep fixture assets in that directory. Serve them from an ephemeral `NWListener`
bound only to 127.0.0.1. Fail on unexpected routes and use no external URLs, requests
or live services. Teardown cancels the listener and its connections as well as the
loader, then removes only the harness scratch.

Run the renderer with a private scratch home and temp directory, `.nonPersistent()`
and no production app lifecycle. Use a local test sandbox profile denying writes to the
real home, based on [Colophon's test wrapper](../colophon/tests/run-pytest.sh) and
[test profile](../colophon/tests/sandbox.sb). Permit required OS services and fixture
loopback. Verify the write-denial profile against a synthetic protected path.
Launch the test executable from a scratch bundle with the identifier
`com.example.tripwire.loader-check`. Before and after, compare recursive relative
paths and modification metadata within dedicated trees for that identifier under
the real Library's WebKit, Caches and HTTPStorages directories. Read metadata only.
Writes by WebKit helpers outside the monitored paths remain unverified.
Fail the loader gate if the renderer cannot navigate under isolation, if the
sandbox probe fails or if a write outside scratch is attributed to the test.

Assert rendered text, images (visible, hidden and size boundary), same-origin iframe text
and images (a shell page, nested frames, a skipped cross-origin frame on a second loopback
port and skipped hidden frames), scrolling lazy content, real main-frame HTTP status, a
scripted replacement navigation, refusal with an empty body, refusal with a body and a
same-origin iframe (text kept), network failure, navigation and script deadlines, cancellation, and
the browser identity in [Decisions](#2-decisions). A fixture writes
`document.visibilityState` into rendered text for the visibility assertion. If
the off-screen fixture reports hidden, try the main screen origin
with `alphaValue = 0`. Keep the transparent placement only if it reports visible.
If both report hidden, retain the off-screen placement and its observed visibility
expectation, and document the hidden-rendering limitation in the README. Any other
unexpected result fails the relevant assertion.

Task check: after `make -C tripwire build`, run
`tripwire/.build/debug/Tripwire --bogus` from the repository root. Expect the
invalid-argument behavior specified for `TripwireMain`.

### Task 3: Console window

Use the mockup for presentation and the following rules for behavior and native
controls. Use system fonts and omit the mockup's instructional toasts and simulated
desktop elements. Read [Lessons for the ports](#74-lessons-for-the-ports).

- `Theme.swift`: implement the appearance mapping of
  [Telltale's Theme](../telltale/Sources/Telltale/Theme.swift) using the app palette
  in the mockup's `:root` styles. Match the system is the default. Apply appearance
  to each Tripwire-owned window, including the sign-in browser, and update open windows
  on save. A system match clears the window override.
- `PagesModel.swift`: make the observable model main-actor isolated. Load saved
  records, settings and scheduler state before presenting the console. Use the
  store's user actions and reload when they commit; kick the scheduler on schedule
  changes. Register the model as a check-effects member. Inject default-browser
  opening (live: `NSWorkspace.shared.open`). After deletion, clear a selection for
  that page back to All pages.
- `MainWindowController.swift`: port
  [DashboardWindowController](../telltale/Sources/Telltale/DashboardWindowController.swift)
  for window reuse and presentation. Use a 1060 × 700 initial content size and
  an 820 × 560 minimum. Keep the regular activation policy. Wire Reopen and
  Show Tripwire to the console. Settings opens its sheet on the console, from the
  menu or toolbar. Use the mockup's toolbar and column layout for `MainView.swift`, with the header
  status line and a footer (since 0.1.2). `MainSplitController.swift` hosts the sidebar
  and page area in an `NSSplitViewController` with a draggable divider in `Theme.line`:
  sidebar 180 to 420 points, page area at least 480. It saves the rounded sidebar width
  in the store as `SettingKey.sidebarWidth` (default 210) and restores it, clamped,
  whenever the view appears. The footer shows `AppVersion.text()`, "Tripwire
  <version> (<build>)" from the running bundle's Info.plist (falling back to
  `TripwireRelease`), and "Last finished: <page>, <result>, <relative time>" from
  `Copy.checkResult`; Settings shows the same version line.
- `SidebarView.swift`: follow the mockup's `side()` and `.mark` styles. Group by
  [PageStatus](#56-records-for-the-interface-recordsswift) in the mockup group order,
  with refusal in Couldn't check and starting in Watching. Sort within a group by
  creation id. Use an amber mark for refused and a hollow mark for watching or
  starting text watches. Announce primary status and any independent failure in
  accessibility labels. Show a separate amber failure mark when the primary mark
  is changed or paused and a failure episode is present. Context menu actions are
  Open page, Check now while active, Mark as seen for an open change, Pause or Resume,
  Edit… and Delete…. Select on click and open the selected editor on double click.
- `WireStripView.swift`: follow the mockup's `strip()` with focusable native
  buttons in sidebar order and the same independent failure indicator as the sidebar.
  Omit labels above 12 pages; keep accessible page names.
- `OverviewView.swift`: follow the mockup's `overview()` with a single card per
  open change, including paused pages. Keep the first eight visible difference rows
  and an "and <count> more" row when needed. If that page is also failing, put its
  failure sentence, amber failure mark and actions on the same card. Show a separate
  warning card only for an unpaused, unacknowledged failure without a change card. Use the other rows
  for remaining pages, with the same independent failure indicator as the sidebar
  and the failure sentence when the primary status is paused. Show "Mark all as seen"
  for more than one open change and an
  "Add page" button in the empty state. Update relative time each minute. Use the
  scheduler's effective next date, including a back-off expiry, for the next-check
  label in the header status line ([check activity](#check-activity-since-012)); the
  overview has no line of its own. Show "Paste the address of a page to start
  watching." under the empty state.
- `PageDetailView.swift`: use the mockup's `detail()`, with the
  [status copy](#71-status-and-failure-sentences-copyswift) and independent failure
  indicator. Check now is available while active. Mark as seen follows the
  open change and Acknowledge follows an unacknowledged failure. List entries from
  `Difference`, including its status and phrase when present. Use "Ignore this line"
  on text/image rows only. Add "Ignored lines" with a count and disclosure, "Stop
  ignoring" per value, and "Stop ignoring all automatic ones". Add "Lands on" when
  the baseline's landing differs from the entered address. Add "Open in Tripwire's
  browser" and "Start fresh from the page as it is now". Order stored events newest
  first, using the event id to break ties. Use a `confirmationDialog` with
  `presenting:` for Delete.
- `PageEditorView.swift`: use the mockup's `#sheet` form. Apply
  `PageAddress.validate`, `Interval` and trimmed nonempty name and text-mode phrase.
  Keep the mockup's inline errors except use "Enter a full HTTP or HTTPS address
  without a username or password." for address errors. Generate the out-of-range
  message from the lower and upper bounds of `Interval.range`. Display the current
  default next to Default. Clear the edited field's error as input changes.
- `SettingsView.swift`: use the mockup's `#ssheet` form. Share interval validation
  with the page editor and require a positive integer for the failure threshold.
  Save validated settings and the default reschedule in one store transaction.
  Add "Clear sign-in data" with a confirmation. Call an injected async action that
  suspends scheduling, cancels and drains the current load, closes sign-in windows
  without their close-triggered checks, and removes website data from the shared
  store. Disable new sign-in windows while clearing. Resume scheduling on completion,
  requesting checks via the store's normal request rules. Report an error from
  the injected action and resume scheduling if it fails.
- `BrowserWindowController.swift`: use the shared data store and browser identity.
  Provide a titled, resizable window with Back, Forward, Reload and a read-only address.
  Load HTTP(S) popup links in the same view; allow in-view WebKit sign-in navigation
  and decline attempts to launch external schemes. On ordinary close call
  `requestCheckAfterSignIn` for the originating page and kick the scheduler.

Port the maintained-source renderer and the snapshot checks from
[Telltale's builder](../telltale/Tests/Snapshots/build.sh) and
[check_harnesses.sh](../telltale/Tests/ReleaseChecks/check_harnesses.sh). Exclude
`TripwireMain.swift` and `AppDelegate.swift`. Allow `WebKit` in the import guard.
Seed a scratch store with `Tests/Snapshots/SyntheticPages.swift` instead of copying
the acceptance data or fonts. Set `TRIPWIRE_HARNESS_ROOT` for the harness, keep the
snapshot runtime and scratch checks, and omit the acceptance targets. Port
`snapshots` from [Telltale's Makefile](../telltale/Makefile).
Derive the expected PNGs from the scene and appearance matrix in `Snapshots.swift`.
Render the overview with a changed-and-failing page and a paused page with a retained
failure. Show their independent marks on the sidebar, wire and overview. Also render
quiet and empty overviews, changed, failing, refused and text-mode detail views,
the editor with an error, and Settings. Since 0.1.2 also render a check in progress on
the overview, with a "next" page and a page confirming, and one on a detail view; every
main-window scene shows the footer. Check visible pixels and distinct light
and dark appearances.

#### Check activity (since 0.1.2)

`CheckActivity.swift` holds an observable `CheckActivity` that the model owns and the
app composition injects: it is the runner's weak `activity` reporter
(`CheckActivityReporting`) and a check-effects member, so the core imports no AppKit.
The runner reports `firstLoad`, then `secondLoad` only when the first load loaded,
then `comparing`, and `checkEnded` from a `defer`, so the activity clears however the
check ends (finished, discarded, cancelled or failing on the store). Each stage
records the page id and name, the count of other unpaused pages due now
(`Store.dueCount(at:excluding:)`) and the next scheduled page other than this one
(`Store.nextScheduledPageID(excluding:)`), whether due or not; `reload` recounts them.
A finished check records its page, `Copy.checkResult` and time for the footer. A page
with `pending_since` set, unpaused and scheduled, is confirming until `next_check_at`.

`ActivityCopy` holds the sentences:
- header: "Checking <name>, first load of 2 | second load of 2 | comparing", then
  ", then <n> more page(s)" when others are due; idle "Next check <relative>",
  "Check due" or "Nothing scheduled";
- rows and detail while checking: "Checking now. Loading the page." | "Reading the page
  a second time to rule out noise." | "Comparing with what you last saw.", with the
  previous sentence beneath as "Last result: …";
- confirming, in `Theme.warning`: "Looks different. Confirming in <n> seconds.", in
  minutes from 90 seconds, "Confirming now." once due, refreshed every 5 seconds.

`ActivityViews.swift` draws the ring (the only animation, still under Reduce Motion),
the header line, the footer and `PageStatusText`. The checked sidebar row shows the ring
in place of its mark on `Theme.addedBackground`; the next page carries a "next" tag;
the wire strip circles the checked mark with a dashed `Theme.wire` ring. Check now is
disabled for the page being checked. Accessibility labels add the checking or
confirming sentence, and "checked next". `CheckActivityTests` covers the runner's stage
order, clearing after a store failure and a discarded result, the queue, every
sentence, the footer, the version text and the split view's limits, restore and clamp.

The console differs from the mockup in these ways, which the mockup does not show:
the header status line replaces the overview's next-check line; the sidebar divider
is draggable and saved; there is a footer with the version and last finished check;
and check activity (ring, "next" tag, dashed wire ring, checking and confirming
sentences) is drawn as described above.

Tests: `PagesModelTests` covers startup, state and scheduling from store actions,
and [status copy](#71-status-and-failure-sentences-copyswift). `MainWindowTests`
covers reuse, Reopen, sizes and appearance updates to the console and sign-in
browser. `SidebarTests` covers grouping and the edit gesture.
`SidebarTests` and `WireStripTests` assert the independent failure mark and its
accessibility label in the combined and paused cases. `OverviewTests` covers the
changed-and-failing card, the quiet paused failure row, and the scheduler states.
`PageEditorTests` exercises the field validation and the write through to the store.
`SettingsViewTests` covers saving settings and sign-in clearing, including a check
in flight. `PageDetailTests` covers the failure and change actions and deletion
after SwiftUI clears the confirmation binding.

Task check: `make -C tripwire snapshots` emits a PNG for each declared scene and
appearance. Inspect the PNGs beside the mockup and remove that invocation's scratch.

### Task 4: Notifications, Dock badge, login item and the signed bundle

- Port the authorization, native adapters and foreground presentation of
  [Telltale's UserNotifier](../telltale/Sources/Telltale/UserNotifier.swift). Register the
  [notification categories](#72-notifications) before requesting permission at launch.
  Set its native center delegate through the app composition so tests can supply a double.
- Keep retry entries per request identifier for the running app. Retry through a button
  next to the notifier error in Settings. Store the episode identity with each request
  and revalidate that its episode is current before posting or retrying. Serialize
  submissions of posts, replacements and removals for the same identifier. When invalidated,
  discard retry entries and request removal of pending and delivered copies. If invalidation
  arrived during an awaited post, request removal of that obsolete copy before submitting
  any later generation. Native removals are asynchronous and can race a later post; a banner
  can consequently be lost, while the console retains the current state.
- Obtain notification effects from persisted transitions. Use the runner's records for
  checks and the model's pre- and post-action records for user mutations. Post a change when a new
  open row is committed and remove its request when that row closes or is deleted.
  Updates to the same open row remain silent. A new failure episode invalidates any
  recovery from the previous episode. Post a failure or recovery when the evaluator
  sets its flag, using the episode from the after or before record respectively.
  Acknowledging, deleting or changing the address invalidates that failure request.
  A recovery supersedes the failure by posting with the same request identifier, relying on
  the system's replacement behavior rather than requesting a separate removal. Keep a
  retryable recovery current only until the next failure, address change or deletion.
- Resolve responses against current records. For a change's default click or Open page,
  call the ordinary open action. Mark as seen and Acknowledge run only if the supplied
  episode still matches the corresponding open change or failure. Default clicks on
  failure and recovery select the page in the console. Ignore responses for missing pages.
- Bind the Dock badge to the number of open changes (including paused pages), with
  no badge at zero. Use the same count for All pages and initialize it on the first
  model load. Inject the badge setter (live: `NSApp.dockTile.badgeLabel`).
- Port `LoginService`, its native implementation and the toggle behavior of
  [Telltale's LoginItem](../telltale/Sources/Telltale/LoginItem.swift). Omit
  first-launch and preferences persistence. Settings uses the actual service state
  for "Open at login", refreshes it when the console becomes key, and uses the
  adapter's status and approval actions. The service decides registration
  eligibility. Add "Send a test notification".
- Port [Telltale's Info.plist](../telltale/Resources/Info.plist) with Tripwire's
  identity and activation contract from [Decisions](#2-decisions). Port the signing
  resolver and release targets from [Telltale's Makefile](../telltale/Makefile) without
  the bundled fonts. The bundle is `build/release/Tripwire.app`.
- Port the resolver and release assertions from
  [check_bundle.sh](../telltale/Tests/ReleaseChecks/check_bundle.sh). Defer any
  assertions that call `install.sh` to the installer task. Port the Info.plist
  consistency check into `TripwireCoreTests/ReleaseTests.swift`.
- Write `tripwire/README.md` with requirements, build and test commands, checking and
  console behavior, sign-in, notifications, private state locations, signing and the
  [README limits](#73-limits-to-state-in-the-readme). Add Tripwire to the equivalent
  entries in [agents.md](../agents.md) and the macOS and system utilities table in
  [projects.md](projects.md).

Tests: `UserNotifierTests` covers the requests, response routing, replacement,
authorization and retry. Include closing a queued change, invalidation while a post
is in flight, a stale response after a new episode and recovery retry followed by a
new failure. `CheckEffectsTests` exercises the persisted transitions.
`BadgeTests` covers the initial reload and a paused open change.
Port `requiresApproval` from
[LoginItemTests.swift](../telltale/Tests/TelltaleAppTests/LoginItemTests.swift).
Adapt its direct on/off tests to assert calls, resulting status and errors through
the injected login service. Omit assertions specific to Telltale's first-launch,
preference-write and collector installed-copy policies.
Extend `SettingsViewTests` for these controls.

Task check: `make -C tripwire release` produces a bundle that
`codesign --verify --strict tripwire/build/release/Tripwire.app` accepts, and
`/usr/libexec/PlistBuddy -c 'Print :LSUIElement' tripwire/build/release/Tripwire.app/Contents/Info.plist`
prints the boolean in [App lifecycle](#2-decisions).

### Task 5: Deployer and fleet audit registration

- In `validate` in [macos_app_deployment.mjs](../tools/macos_app_deployment.mjs),
  set the `wanted.LSUIElement` value to `contract.LSUIElement`.
- Port [deploy_telltale.mjs](../tools/deploy_telltale.mjs) to
  `tools/deploy_tripwire.mjs`, substituting Tripwire names and dropping font inputs.
  Declare the expected contract independently from the plist being validated, using
  the activation and identity in [Decisions](#2-decisions).
- Port [Telltale's install script](../telltale/tools/install.sh) with Tripwire's
  names, `TRIPWIRE_` prefix and activation contract. Port the Makefile installer
  target and add the installer cases deferred in the signed-bundle task.
- Port [deploy_telltale.test.mjs](../tools/tests/deploy_telltale.test.mjs)
  and [telltale-deployment-fixture.mjs](../tools/tests/telltale-deployment-fixture.mjs)
  to Tripwire. Omit font and collector-specific assertions and fixtures. Test
  rejection of a built bundle with the opposite activation contract before activation.
- In [check_local_deployments.zsh](../tools/check_local_deployments.zsh), extend
  `audited_scopes` and add the equivalent of Telltale's `audit_native_deployment`
  call with Tripwire's `requiredInputs`, using its own scratch inventory and
  output names and the label `tripwire native`.
- In [test_check_local_deployments.zsh](../tools/tests/test_check_local_deployments.zsh),
  port Telltale's `new_fixture` inputs and fixture invocation and its
  `test_native_telltale_deployment` case without fonts. Include Tripwire in
  the missing-installer, transaction-helper, shared-app-helper and temp-leak-checker
  scenarios. Follow the existing case registrations.
- Document Tripwire using [the Telltale deployment section](local_deployment_sync.md#telltale-app-deployment)
  as a model. Link the new README and guide to the Validation Matrix in
  [agents.md](../agents.md) for the installer-suite command, and add the Tripwire
  installer suite to that command.

Task checks from the repository root, except where the project guide gives a working directory:

- Run the [Static deployment/fleet audit tooling](../agents.md#validation-matrix)
  entry, including the added Tripwire installer suite. For Market Atlas use
  [Complete acceptance](../Calculation%20tools/backtest/tests/README.md#complete-acceptance)
  and its prerequisites. If required historical data, browser or compiler prerequisites
  are absent, run the available synthetic checks and report the exact missing prerequisite.
- Run `make -C telltale test` and `make -C anker_charge_monitor test` for the
  shared-helper consumers and `tools/tests/test_check_no_temp_leaks.sh` for the
  installer scratch workflow.
- Run `node tools/deploy_tripwire.mjs --dry-run` with staged build inputs. Expect
  the dry-run success path in `main` of the shared helper.

## 7. Reference details

### 7.1 Status and failure sentences (`Copy.swift`)

| Status | Sentence |
|---|---|
| changed | "Changed <relative time>" |
| watching, mode any | "No change. Checked <relative time>" |
| watching, text disappears, phrase present | "Still says “<phrase>”. Checked <relative time>" |
| watching, text disappears, phrase absent | "“<phrase>” isn't on the page. Checked <relative time>" |
| watching, text appears, phrase absent | "Doesn't say “<phrase>” yet. Checked <relative time>" |
| watching, text appears, phrase present | "Already says “<phrase>”. Checked <relative time>" |
| starting | "First check pending" |
| refused | When the baseline has text, "The site answers with an error page (HTTP <status>)." followed by "Tripwire reads it and alerts when it changes or the page loads normally." for anything-change, or the watching sentence for the phrase state for text modes. When it has none, in every mode: "The site answers HTTP <status> with nothing to read. Tripwire alerts when that changes; a site that keeps refusing Tripwire will not." |
| couldn't check | "Couldn't check <n> times in a row (<failure sentence>)." ("on the last try" for a single failure) then " Acknowledged." when it is |
| paused | "Paused" |

Since 0.1.2 the detail view shows no separate refusal explanation; the status sentence
carries it.

Failure sentences by `FailureKind`: `network` "<system error text>"; `timeout` "timed out";
`unstable` "the page loaded differently twice in a row"; `redirected` "the page sent
Tripwire to <address>; it may need sign-in"; `http` "the site answered HTTP <status>".

### 7.2 Notifications

| Notification | Identifier | Title | Body | Category |
|---|---|---|---|---|
| change | `change-<pageID>` | "<name> changed" | "<difference summary>. Click to open the page." | `tripwire.change` |
| failure alert | `failure-<pageID>` | "Couldn't check <name>" | "<n> checks in a row failed: <failure sentence>" | `tripwire.failure` |
| recovery | `failure-<pageID>` | "<name> can be checked again" | none | none |
| test | `test` | "Tripwire test notification" | "Notifications are working." | none |

Each page notification has thread identifier `page-<pageID>` and carries the page id
and episode id in `userInfo`. A change uses its `changes.id`; a failure and its
recovery use `failure_episode_id`. Register `tripwire.change` with `open` ("Open page")
and `seen` ("Mark as seen"), and `tripwire.failure` with `acknowledge` ("Acknowledge").

### 7.3 Limits to state in the README

- Describe what the [loader](#task-2-app-shell-page-loader-and-scheduler) can read:
  content in the main document and its visible same-origin iframes at capture time.
  Cross-origin iframes are not read. Cross-origin iframes, virtual lists that discard rows,
  pages that wait for a click, and content arriving after settling can be missed. Pages
  watched before same-origin iframes were read show one change when their baseline gains
  the frame text.
- Describe the [capture limits](#52-capture-comparecaptureswift) and
  [comparison rules](#53-comparison-comparecomparisonswift). Explain that replacing
  image bytes at a stable address is invisible to this comparison.
- Describe the [refusal behavior and its explanation](#71-status-and-failure-sentences-copyswift).
- Explain that automatic noise learning ignores values that vary between paired loads,
  but not an image only one load has when the other has no image of its own of that kind;
  that counts as on the page. Learning can still mask a real change that arrives between
  loads, or text that one load misses. Point to "Ignored lines" for reviewing and
  reversing it. An exact manual ignore has to be repeated for
  slowly changing values with new text. Refer to the evaluator for the noise guard.

### 7.4 Lessons for the ports

- [Preserve Close Window when owning native application menus](lessons_learned.md#2026-10-17-preserve-close-window-when-owning-native-application-menus)
- [A SwiftUI alert clears its binding before a confirm task runs](lessons_learned.md#2026-10-28-a-swiftui-alert-clears-its-binding-before-a-confirm-task-runs)
- [Never pin NSApp.appearance, and make “follow the system” nil all the way up](lessons_learned.md#2026-10-28-never-pin-nsappappearance-and-make-follow-the-system-nil-all-the-way-up)
- [Own a menu bar app's Settings window explicitly](lessons_learned.md#2026-10-17-own-a-menu-bar-apps-settings-window-explicitly)
- [Reused AppKit windows keep their original Space](lessons_learned.md#2026-10-17-reused-appkit-windows-keep-their-original-space)
- [Give an AppKit-owned grouped Form a real content area](lessons_learned.md#2026-10-17-give-an-appkit-owned-grouped-form-a-real-content-area)
