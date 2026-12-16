# Tripwire

Tripwire 0.1.6 watches web pages in a native macOS console. It checks until you quit; closing the window leaves it running. The Dock badge and All pages count include every open change, including changes on paused pages. Add a page with an HTTP or HTTPS address, choose whether to watch anything changing or a phrase appearing or disappearing, and optionally set a custom interval. The default is one hour. A difference must persist across checks before Tripwire opens a change; mark it seen to accept exactly the confirmed content on the card. A later edit or a return to the baseline needs fresh confirmation. Failure alerts default to three consecutive failed checks and can be acknowledged.

## The window

The header's status line always says what Tripwire is doing. During a check it shows a spinning ring and, for example, "Checking Prices, loading twice, then 3 more pages"; the count is the other pages due now. With several checks it might say "Checking 2 pages, then 3 more pages". Otherwise it reads "Next check in 10 minutes", "Check due" or "Nothing scheduled". Whenever the screen is unavailable, meaning every display is asleep, the screen is locked, the screen saver is running or your login session is not the one on screen, Tripwire starts no checks, cancels any in progress without recording them, and the status line reads "Paused while the screen is off or locked". Pages loaded with nothing on screen can miss content that only appears once drawn. Once the screen has been available for ten seconds, Tripwire runs every check that came due meanwhile. Making Tripwire the active app also counts as the screen being available. Each check loads the page twice to rule out noise, then compares. The second load starts 3 seconds after the first and overlaps it, so a value that changes every second, such as a countdown, differs between the two loads and is ignored. Up to four pages are checked at once. Settings changes that to anything from 1 to 8. Before starting each page, Tripwire reads the system's memory pressure. While macOS reports pressure it checks one page at a time.

Pages with the same effective interval share a timetable; different intervals keep their own timetables. Due pages start in sidebar order in the list, with pages checked since the earliest outstanding due time placed after waiting pages. After each completed check, the next regular check is scheduled at its group’s next boundary, strictly after it finishes. Each changed occurrence must repeat at least a minute after the earlier check finished. Tripwire makes up to two extra automatic checks between regular boundaries. If those checks find further differences, the page waits until both its next regular boundary and its confirmation delay have passed. A manual request bypasses the extra-check limit and keeps the delay. A round spanning a boundary can therefore give pages different next times. An internal check error can defer retries. Check now and Check all now request immediate checks, except that a pending difference retains its confirmation delay; signing in requests a fresh check and clears pending confirmation. Resuming a page requests a check now. Changing an interval moves a future scheduled check to the new group’s next boundary, while paused, pending and already-due pages keep their existing schedule.

The sidebar is one list in saved order, shared by the wire strip. Drag a row above or below another row to reorder it, or use Move Up, Move Down, Move to Top and Move to Bottom in the row actions or Page menu. Option-Command-Up and Option-Command-Down move the selected row; VoiceOver offers Move Up and Move Down. The row actions appear on hover or selection, and paused page names and hosts are dimmed.

The page detail shows when the page will be checked next. The sidebar and the page area are split by a divider you can drag. The sidebar is 180 to 420 points wide, the page area at least 480; the width is saved in Tripwire's database and restored when the window opens. While a page is checked, its sidebar row shows a ring on a tinted background, the next page waiting to be checked is tagged "next" (the tag hides while row actions are shown, while VoiceOver still announces it), the wire strip circles its mark with a dashed ring, and its overview row or detail view reads "Checking now." with the stage, with the previous result beneath. A page whose difference is waiting to be confirmed reads "Looks different. Confirming in 45 seconds." in amber until the confirming check. Check now is disabled for the page being checked. The ring is the only animation and stays still when Reduce Motion is on; every indicator has a spoken label.

The footer shows the running version, such as "Tripwire 0.1.6 (7)", and the last check that finished since launch: its page, result (no change, changed, looks different, confirming, couldn't check, started watching or changed back) and when. Settings shows the same version line. When memory pressure has Tripwire checking one page at a time, the footer shows "One page at a time since" and the time. Click it for the reason. Tripwire also sends a notification and withdraws it when memory recovers. Within a running app, notifications about memory are at least an hour apart. If the pressure level cannot be read, the footer shows "Memory check unavailable" and checks are not slowed. While either shows, Tripwire reads the level again every minute, except while the screen is off or locked.

## Requirements and development

macOS 27 or newer and Xcode or Command Line Tools with Swift 6 and the macOS 27 SDK are required. From the repository root:

```sh
make -C tripwire build
make -C tripwire test
make -C tripwire release
make -C tripwire snapshots
```

The release bundle is `tripwire/build/release/Tripwire.app`. Release signing requires a stable existing code-signing identity; the default is `CodexBar Local`. Set `SIGN_IDENTITY` to an exact identity name or full fingerprint to select another. Ad-hoc signing is unsupported. `make -C tripwire signing-preflight` resolves the identity. Tests use synthetic pages, isolated data and service doubles. Snapshots are written to a private temporary directory and the command prints its cleanup path.

### App icon

The release step copies the tracked `Resources/AppIcon.icns` into the bundle; `Info.plist` names it with `CFBundleIconFile`. `tools/make_icon.swift` draws it with AppKit and Core Graphics: the console's wire across a dark green tile, two watching marks and a pulled magenta diamond, with the marks left out at 16 pixels. To regenerate it after changing the script, run from the repository root:

```sh
work=$(mktemp -d "${TMPDIR:-/tmp}/tripwire-icon.XXXXXX")
TMPDIR="$work/" swift tripwire/tools/make_icon.swift "$work/AppIcon.iconset" &&
  iconutil -c icns -o tripwire/Resources/AppIcon.icns "$work/AppIcon.iconset"
rm -r -- "$work"
```

## Sign-in and notifications

Open a watched page in Tripwire's browser to sign in. The browser and checks share WebKit's default website data store; Tripwire does not import another browser's cookies or store credentials itself. Settings can clear this sign-in data and request fresh checks. Tripwire requests notification permission at launch. A confirmed card update replaces its banner. Only a current change notification can open the page or mark it seen. An older banner shows the current detail instead. Failure notifications can be acknowledged. Settings offers a test notification and retry for failed posts. Open at login is controlled by macOS in Settings and starts off unless registered.

macOS removes notifications asynchronously. If removal races a new post for the same page, one banner can be lost; the console still shows the current state.

## What checks can see

The two loads of a check overlap, so each page being checked holds two web views. A heavy page can use more than 1 GB per view. Tripwire captures content when the page settles: the main document, then each visible same-origin iframe in document order, including frames nested inside those. Iframes from another origin cannot be read and are skipped, as are hidden iframes. Pages watched before 0.1.1 that contain a same-origin iframe show one "changed" alert when their baseline first gains the frame text; mark it seen to accept it. Tripwire can miss cross-origin iframes, virtual lists that discard rows, content requiring a click, and content arriving after settling. Captures retain up to 20,000 normalized nonempty lines of at most 500 characters and up to 20,000 valid HTTP(S) image URLs of at most 8,192 bytes each. Image addresses have their query and fragment removed before comparison; replacing image bytes at an unchanged address is invisible. A response with a refusal status (401, 403, 407, 429 or 5xx) is a refusal. Its text and images, including same-origin frames, are kept and compared like any page while the status stays the same; a block page whose content changes between two loads is compared on its status alone. A refusal after a readable baseline is a failure. An initial refusal becomes the baseline, and further refusals retain it rather than counting as failures. A page baselined by 0.1.0 with an empty refusal adopts the refusal text silently on its next check. A refused page with readable text says "The site answers with an error page (HTTP 403)." followed by what Tripwire alerts on; one with nothing to read says Tripwire alerts only when that changes. If a site keeps refusing Tripwire, sign in using its browser or watch another page on that site.

Tripwire compares repeated lines and images by count, independently of order. A removal must repeat on its own or alongside at least one repeated addition of the same kind. Continuous rotation can delay a real removal. Conversely a repeated addition elsewhere on the page can confirm an unrelated removal. During recovery from a refusal Tripwire compares the readable page with empty content at the refusal status, so even identical text can be a change. A return to a confirmed refusal baseline needs the same refusal content twice.

Automatic noise learning ignores values that vary between paired loads. An image present in only one of the two loads, when the other load has no image of its own, counts as on the page and is not learned. Learning can still mask a real change that arrives between loads, or text that one load misses. A value that reads the same in both loads but differs at the next check, such as a clock showing only minutes or a delivery location that varies by visit, is not learned and shows as a change. A page that serves different content to each request shows that difference on every check, and the differing lines are learned. Review and reverse learned values under Ignored lines. A manual ignore matches exact content, so slowly changing text must be ignored again for each new value. The evaluator's noise guard limits learning when too little stable content remains.

## Private state

The database and lock live in `~/Library/Application Support/Tripwire/`; the directory is mode 0700 and regular database files are mode 0600. WebKit manages cookies and website data under the user's Library. Runtime state belongs outside this public checkout.

When upgrading to schema 3, Tripwire writes one verified pre-upgrade copy beside the database. Schema 1 uses `tripwire-schema1-backup.sqlite` and schema 2 uses `tripwire-schema2-backup.sqlite`. Unconfirmed checks from older versions restart because their saved timestamps cannot identify what changed. To restore the source version, first verify that the matching copy has the expected schema version and passes SQLite `PRAGMA quick_check`. Quit Tripwire, then move the schema-3 database and any existing `-wal`, `-shm`, and `-journal` sidecars together into a private recovery directory. Copy the verified backup to the original `tripwire.sqlite` path and set its mode to 0600. Keep both recovery copies: the restored database reflects the state before the upgrade.

## Installation

The signed app installs at `/Applications/Tripwire.app` through `node tools/deploy_tripwire.mjs` or `make -C tripwire install`. See the [deployment guide](../docs/local_deployment_sync.md#tripwire-app-deployment) for dry-run, audit and rollback. The [Validation Matrix](../agents.md#validation-matrix) lists the installer lifecycle suite.
