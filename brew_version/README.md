# Brew Version

Brew Version reads current formula and cask versions from Homebrew's public API
and packages in your taps from their GitHub repositories.
The Swift `brew-version` command supports one-time lookups and watching until a
version changes. The shared core also supports the native menu bar app,
which watches chosen packages and can wait until local Homebrew can install a
release before notifying. The app can also upgrade selected installed packages.

This native macOS app is a deliberate exception to the UI Shapes defaults in
the repository's `agents.md`.

## Requirements

- macOS 27 or newer. Releases target the current major version;
  compatibility with earlier macOS versions is not promised.
- Xcode or the Command Line Tools providing Swift 6 and the macOS 27 SDK.
- Node.js for deployment tooling and release build integration tests.
- Network access to Homebrew's HTTPS public API and `raw.githubusercontent.com` for tap lookups.

The Swift package has no external dependencies. The CLI needs neither `curl`
nor `jq`. The app bundle is named `Brew Version.app`, uses the
`local.utilities.brew-version` bundle identifier and `BrewVersion` executable,
and is a menu bar app without a Dock icon. The app is not sandboxed because it
reads Homebrew installation folders and application bundles. The release
target packages and signs the CLI, app executable and nested Terminal helper; deployment uses the repository
installer.

## Build and test

From the repository root:

```sh
make -C brew_version build
make -C brew_version test
```

The test target runs the complete Swift Testing suite, including transport,
lookup, CLI parsing, output, timestamps, and watch behavior, followed by the
Node release build integration tests. Those tests build twice in private OS
temporary space, check that stale signed resources disappear, and hold old
executable file descriptors to verify their inodes and bytes survive a rebuild.
They invoke release directly rather than recursively invoking the test target.
They also check that the release plist, all three Mach-O products and the snapshot
builder require the supported macOS 27 runtime.
The integration category also runs the acceptance builder with an invented
HOME, requiring its printed private home to be a mode-0700 child of its
`TMPDIR` that keeps only the signed bundle, and checks that a failed builder
removes its whole home.
`make test` runs the suite under the repository's shared
[`tools/check_no_temp_leaks.sh`](../tools/check_no_temp_leaks.sh), with `TMPDIR`
in a private run directory inside the ignored `.build/tmp/` that the check
removes afterwards, SwiftPM's package lock files and `TemporaryDirectory.*`
folders included. The check fails if the suite, passing or failing, leaves a
Brew Version entry (a `brew-version-` name, or a lock file named after a
`brew_version` or `brew-version-*` package path) in that directory, in
`$TMPDIR` or in Foundation's per-user temporary directory
(`getconf DARWIN_USER_TEMP_DIR`). Every compile also leaves a
`TemporaryDirectory.*` holding only an empty `.keep-directory` in that per-user
directory whatever `TMPDIR` says; the check removes the run's new ones and
names any other new one it leaves. Every test and harness temporary name uses
the `brew-version-` prefix, and the integration tests put each builder
home inside their own scratch directory, which they remove: through `TMPDIR`,
or through `BREW_VERSION_HARNESS_HOME`, a new path where a builder keeps its
whole build for the caller to inspect and remove. The builders point SwiftPM's
`TMPDIR` inside that home, and the integration tests check that nothing else
lands beside it. The suite also runs the check's own self-test,
`tools/tests/test_check_no_temp_leaks.sh brew_version`, against this project's Makefile. Run one suite at a
time: a concurrent run of this project's suite can trip the check.
`make build` and `make release` run SwiftPM with `TMPDIR` in the ignored
`.build/tmp/`, so its package lock files and `TemporaryDirectory.*` folders
stay out of the caller's temporary directory; they do not sweep the per-user
markers.
Tests use synthetic responses; a live lookup is a separate acceptance check.

Render the maintained native views without reading owner state or showing windows:

```sh
make -C brew_version snapshots
```

This required visual category builds in a fresh mode-0700
`$TMPDIR/brew-version-snapshots.*` directory and prints its path and the command
that removes it. It writes twenty-four mode-0600 PNGs: `empty`, `watching`,
`other-updates`, `search-results`, `suggestions`, `error`, `settings`, `tap-watching`,
`tap-suggestions`, `upgrade-running`, `upgrade-result` and `scrolled` (a long list scrolled under its pinned header), each with
`-light.png` and `-dark.png`. The renderer checks actual painted pixels, widths,
content-hugging empty state, long-list bounds and native scroll viewports.
Inspect every PNG, then check the real popover, menus and Settings in both
appearances; offscreen rendering does not establish native input or activation.
Keep the printed images outside the repository for review. The builder keeps
only the PNGs: it removes its scratch package and fixtures when it finishes, and
its whole directory if the build fails or is interrupted. Remove the directory
once you have reviewed the images. SwiftPM's lock files and `TemporaryDirectory.*`
folders stay in that directory, and the target runs the builder under
`tools/check_no_temp_leaks.sh --sweep-only`, which removes the build's empty
per-user markers and fails if it leaves any Brew Version entry other than a
directory in either temporary directory. `make acceptance` and
`make settings-prototype` run their builders the same way.

To run the debug command from the repository root, resolve SwiftPM's binary
directory (its layout varies by toolchain):

```sh
brew_version_bin="$(swift build --package-path brew_version --show-bin-path)"
"$brew_version_bin/brew-version" --help
```

## Command usage

```text
brew-version [OPTIONS] PACKAGE...
```

- `--formula` or `--cask` forces all names to that kind. Otherwise each name
  tries official formula first, then official cask, then a unique tap match.
- `--watch [SECONDS]` or `--watch=SECONDS` checks immediately, then repeats
  every 300 seconds by default, until any version changes.
- `--version` prints the release version. `-h` and `--help` print full help.
- Names use lowercase letters, digits and `@ + . _ -`, beginning with a letter
  or digit. Tap packages use `user/tap/name`; tap segments use lowercase letters,
  digits and `. _ -`, starting with a letter or digit. See Taps below.

One name prints only its version; several names print `name: version`.
Watch output includes local date, time, time zone, name and version on every
check. A changed version includes its initial version and exits successfully.
Output is line buffered so watch lines appear promptly through a pipe.
Lookups run in argument order and stop at the first error, preserving earlier
output. Press Ctrl-C to stop watching.

Exit codes are 0 for success (including detecting a change), 1 for a lookup
error, and 2 for invalid arguments. Watch intervals are positive whole seconds
through `4294967295`; leading zeroes are accepted. The app's minimum interval
does not apply to the CLI.

### Compatibility with the bash command

The CLI preserves the existing argument ordering and watch loop. Deliberate
changes are covered by the named regression tests:

- `RunCLITests.helpAndVersion`: adds the release version flag.
- `ArgumentsTests.table`: caps watch seconds at the representable UInt32 limit.
- `UsageTests.expectedHelp`: adds version help, removes the external dependency
  requirement and calls exit code 1 a lookup error.
- `RunCLITests.lookupWithoutDependencyTools`: removes `curl` and `jq` checks.
- Tap lookups add source-qualified names and unique bare-name fallback; ambiguous
  tap matches report sorted full names instead of choosing one.
- `TransportTests.timeoutPolicy`: uses a 10-second idle request timeout and
  30-second total resource timeout for individual lookups.

The release version comes from the tracked Info.plist through
`BrewVersionRelease.version`; a core test verifies that they agree. The popover
footer and Settings both show `BrewVersionRelease.versionLine`.

## Taps

Packages from locally added third-party taps work in search, watches, Other
updates and the CLI. Tap names normalize case and Homebrew repository prefixes;
official core/cask aliases use their ordinary short package names. A bare search
shows the official match and every matching tapped package as separate rows.
Suggestions include local tap names before any remote lookup, mark Installed
by package kind, and order installed matches first, exact short names next,
then official before tap and full-name order (up to eight rows). A query with
slashes matches full-name prefixes. Rows show the short name and tap; tooltips,
accessibility names and copied install/upgrade commands retain the full name.

Adding a bare name chooses official formula, then official cask (restricted by
the selected kind), then a unique tap match. Several tap matches produce an
ambiguity error listing their sorted full names. Use `user/tap/name` to choose
a source explicitly. A successful watch saves that resolved identity, so later
checks never silently switch sources. A failed bare add saves no watch.
Selecting a suggestion, search result or Other updates row chooses that exact
source and kind, including the final Watch lookup. If the official package
disappears, that choice never falls back to a tap.

The local index reads tapped directories and Git origin configuration as text;
tap discovery executes no git, Ruby or tap code. Only GitHub origins can be
checked. Versions come from HTTPS files at
`raw.githubusercontent.com/owner/repository/HEAD/path`. Alerts can wait for
`brew update` to make the release installable. Conditional requests use ETags; freshness remains subject to
GitHub's HTTP caching. The app rescans taps on catalog refresh and manual
refresh. Removing a tap leaves its watches with an explicit error and stops
admitting its installed receipts; it never turns them into official installs.

The text reader accepts literal versions and derives formula versions from a
literal URL/tag using the pinned Homebrew URL detector when no explicit version
exists. It reads stable/macOS and matching architecture scopes, ignores nested
resources, bottles and other non-package scopes, and never evaluates dynamic
Ruby. Unreadable explicit versions stay errors. Cask `:latest`, revision,
auto-update and app metadata retain their existing semantics.

Other updates checks installed tap packages on its catalog cadence through the
shared four-request scheduler, independently of official catalog success. It
retains previous tap listings when a source fails and reports separate counts:
“Couldn't check N tap packages.” for HTTP/network failures and
“N tap packages can't be checked.” for unsupported, missing or unreadable
sources (with singular wording for one). These rows never notify or increase
the watched amber count, but they can contribute to the optional Other updates
count. Tap notifications use “NAME VERSION is in TAP”; see
the rolling alert behavior under Saved watches and checks.

Rollback safety: official watches/cache remain under the original `watched`
and `listingCache` state keys; tap entries use `tapWatched` and
`tapListingCache`. Version 1.0.2 can still load the official entries, but ignores
the tap keys and drops them on its first save. Preserve a private state backup
before rolling back if tap watches must be restored later.

## Saved watches and checks

The app core persists chosen watches, release acknowledgements, skipped releases,
check interval and conditional listing cache in `state.json` under
`~/Library/Application Support/Brew Version/`. The directory is private (0700)
and the file is private (0600). Changed state writes atomically before the
visible state changes; notifications follow a successful save. A failed save
keeps the previous state and can be retried. Closing an already acknowledged
popover or choosing the current setting does not write. Saved conditional
listing entries are limited to watched names; removing a watch evicts its cache.

Invalid saved state is moved to `state.json.bad` before starting fresh. Existing
recovery files are preserved with unique suffixes. A read error leaves the state
in place; a read or quarantine failure disables checking and mutations until a
load retry succeeds.

Watches default to every 30 minutes, with presets from 10 minutes to 6 hours
and whole-minute custom intervals from 10 minutes to 24 hours. A first lookup
sets a baseline without notifying. Installed updates stay amber unless skipped;
new releases for uninstalled packages stay amber across polls and restarts until
the popover closes. Checks use at most four concurrent lookups and retain settings and
watch changes made while the network is busy. A check with any unreachable lookup
does not advance the last successful check. Automatic failures retry no sooner
than the chosen interval; reconnect retries an unreachable check promptly.
Failed saves retain that interval floor across reconnects; manual checks can
retry immediately. A saved check or catalog time later than the current clock
counts as due. The next-check footer uses these same scheduler deadlines,
including failed attempts and saves. While offline it describes the reconnect
deadline instead: reconnect can bypass an unreachable request's delay, but
cannot bypass a failed save's interval floor.

Unacknowledged updates share one rolling notification. The first update sounds;
later updates replace it silently, newest first, with updates from the same check
ordered by name. A newer version of a listed package moves it to the front.
Several-package bodies use short names, including for taps. macOS may truncate
a long body, but the title retains the count.
Clicking the alert opens the popover and acknowledges the list; dismissing it
with the X clears the list and leaves the popover closed. Opening the popover,
or closing it after an update arrived, also clears the list.
Skip, stop watching and upgrading remove affected entries without reposting;
removing the last entry removes the delivered alert.
Undo restores a watch without relisting it. Amber state remains independent.
The list survives restart and is reconciled quietly; launch removes a rolling
alert with no saved list behind it. If the system no longer lists
the alert at a later check, the next update starts a fresh list; denied notifications,
disabled Notification Center listing and failed posts keep the list for retry.
Retry posts the current list and preserves the first alert's sound until a post
succeeds. A five-second grace period after a successful post, including a retry,
prevents a delayed delivered-notification listing from being mistaken for a clear.
An acknowledgement that cannot be saved leaves the list and alert intact.
Launch removes older delivered alerts and test notifications. The saved schema is
unchanged: older state without the alert list loads, and unknown entry keys are
ignored (`stateWithoutAlertListLoads`, `entryDecodingIgnoresUnknownKeys`).

## Catalog and Other updates

The optional catalog client reads Homebrew's formula and cask bulk lists for
prefix search suggestions and installed, unwatched updates. Only admitted
Homebrew core/cask and currently tapped installations appear; these updates never notify or affect
the watched update count. An optional count beside the mug follows the Other updates
list. Self-updating casks retain their installed-version
source, including the fallback to Homebrew's records. Like `brew outdated`,
Other updates hides a self-updating cask whose installed version comes only
from that fallback, because Homebrew's record is often older than the app
itself. Settings **Include self-updating apps** (off by default, like
`brew outdated --greedy`) lists them too; the section notes how many are hidden.
A self-updating cask whose app version can be read still appears when behind.

Formula versions compare the upstream version first and the numeric keg revision
second, matching Homebrew's package version semantics. A higher Homebrew
`version_scheme` marks any different installed version outdated; a lower
scheme never does. Legacy Caskroom version
folders without an install receipt count as installed. An existing unreadable,
malformed or untapped-source receipt still excludes the cask, and version
folder symlinks are excluded. Formula kegs require a core or currently tapped
receipt. Casks with receipts require the official cask tap or a currently tapped
source; legacy receipt-free casks remain official. Receipt provenance separates
official and tap identities even when their short names collide.
Receipt `source.tap` is Homebrew's canonical tap name, not a typed or directory
alias. Admission folds case but never strips another repository prefix or
reassigns a removed source to another tapped repository. Tap membership is
captured once for each snapshot or point read.

At startup, callers await `WatchController.hydrateCatalog()` to restore cached
suggestions and Other updates even when a network refresh is not due. This API
is async so reading and decoding bulk cache data runs away from the main actor.
`scheduledTick()` independently starts watched checks and catalog refreshes.
The catalog refreshes once at every launch, then on its own Other updates
interval (Settings: 30 minutes to 24 hours, default 1 hour), separate from the
watched interval because each refresh downloads Homebrew's full lists (about
7 MB compressed). The popover's refresh button also refreshes the catalog when
it is more than 10 minutes old, bypassing the path monitor's offline gate.
Failed automatic attempts retry no sooner than every 10 minutes, without
changing the last successful catalog timestamp. The Other updates header shows
when the list was last updated, that it is updating, or why the last refresh
failed while the previous list stays visible. Disabling Other updates clears
only that section; prefix suggestions still hydrate and refresh on the same
cadence. Installation snapshots run away from the main actor, admit each receipt
once, and are reused when filtering watches or changing unrelated settings.
Overlapping refresh callers share a capture and at most one replacement for
new metadata; further missing names use targeted reads. Search and Watch read
only their result names and do not rescan the full installation or recompute
Other updates. Manual Check now attempts HTTP even when the path monitor reports
offline; automatic checks retain that gate. Reconnect retries unreachable rows
after mixed successful/failed checks too.

The catalog cache lives under `~/Library/Caches/Brew Version/`. Its
`catalog.json` snapshot contains a versioned pair of slim Listing indexes and
their ETags, replaced atomically only after both responses validate. The JSON
envelope starts with a fixed `brew-version-catalog-v2` format marker, checked
with a bounded read before the remaining file is allocated or decoded. Legacy
raw/base64 envelopes and earlier unmarked slim indexes are ignored without
reading their payloads. They refetch once without old ETags and are replaced
on the next successful refresh; saved watches are unaffected.
Unknown API metadata is discarded during typed decoding away from the main
actor. A partial, invalid, empty or failed download retains the previous pair
as stale content. A list with fewer than half the previous usable item count
is also rejected. If both lists validate but disk persistence fails, the new
pair and ETags remain available in memory, with a visible cache-write warning;
successful fetch cadence still advances. A 304 response reuses the decoded
listings; without a valid index, the client retries unconditionally. Each client
reads its disk cache once. The slim cache, typed decoding and bounded format
admission exist to keep idle memory well under the 150 MB target: 1.0.0
measured about 46–70 MiB idle, with a higher transient peak during a cold
catalog download.
The bulk transport uses a 10-second idle timeout and a 120-second total timeout.
Catalog timestamps and the visibility/collapse settings use the same atomic
state-save boundary as watches, retaining committed values when saving fails.

## Menu bar app

### Alerts wait for brew

By default a new watched release appears as an announced row with a hollow ring
while the app waits for Homebrew to list it. It has no amber count, notification,
or copy command yet; Skip remains available. The app runs `brew update`, then
asks `brew info` for candidates. Once brew lists the same or a newer release,
the usual update and notification rules apply. A confirmation problem appears
under the last check and the app keeps waiting.

In Settings, **Alert only when brew can install** controls this gate. If
Homebrew is not found, the control is disabled and alerts use website data.
**While waiting, check every** sets the recheck interval, default and minimum
10 minutes; the regular check interval is used if it is faster. Other updates
continues to show website data. The command-line tool also uses website data.

Rolling back to 1.2.4 discards the new pending-release fields, so an announced
release may alert under the older website-only behavior. The 1.3.0 build ignores
the Other updates indicator setting when reading state and drops it when saving; after
that save, upgrading again defaults the setting to off. The 1.4.0 dot release
uses the same setting key and default, so its saved choice carries between it
and 1.5.0.

Build the signed app and CLI with `make -C brew_version release` from the
repository root. Products are `brew_version/build/release/Brew Version.app`
and `brew_version/build/release/brew-version`. Signing is local ad hoc signing;
the bundle includes Homebrew's license notice. Open the app to get a mug in
the menu bar. Initial launch stays quiet, including at login; opening the running
app again shows its popover. With no counts, the menu bar shows a bare mug. An
amber chip beside the mug counts watched updates,
matching the amber dots on their rows. An optional grey second count shows the number
of entries in Other updates; both counts can appear together, and the watched
count is independent of the setting. Counts above 99 display as 99+. Opening
or closing the popover does not dismiss the Other updates count. The accessibility label reports
watched updates and, when enabled, the number of other updates. The mug outline
and Other updates count follow the menu bar's light or dark appearance. The
status item fits its image, widening for the visible counts.

The popover shows the last check, refresh, and a search field. Search accepts
space-separated names, rejects invalid names, and suggests catalog prefixes.
Lookups wait about 300 ms after typing and retain the previous results until
the current lookup completes. Return during that wait watches the selected
result of the current query; editing again cancels that pending intent.
Select a result with the arrow keys or click; Return watches it, and Command-C
copies its version. Only explicitly watched packages can notify. The first
watch requests notification permission if the OS has not already decided it.
The rolling alert and acknowledgement rules are described in Saved watches and checks.
Selecting a catalog suggestion preserves its formula/cask kind through lookup
and Watch. An explicit suggestion kind also controls its version lookup when
the same name is already watched with another kind; the saved watch stays as
chosen. Automatic search uses an existing watch's known kind. Editing clears
the suggestion choice. Suggestions and results share a content-sized scrolling
region bounded by the popover height, keeping the search field and footer
reachable. Arrow selection scrolls the selected result into view.

### Compound cask versions

Rows, upgrade results and notifications show the primary cask version when Homebrew
supplies a recognizable numeric version followed by comma-separated details.
This also applies to third-party casks. For example, `2.1,9999999999999999`
appears as `2.1`. Hover over the version or use VoiceOver for the complete
value, including both sides of a displayed update. Command-C in search and
the CLI still return the full Homebrew version.

If only the suffix changes, the row can show `2.1 (41 → 42)`. When the two
suffixes exceed 16 characters in total or one is absent, it shows
`2.1 · Release changed`. Empty components and unsupported formats stay
visible in full. This formatting leaves formula revisions, saved releases,
skips and update decisions unchanged. A self-updating app's short bundle
version still compares against the first component, while Caskroom records
compare against the complete cask version.

### Watching packages

Watching sorts installable updates first, then announced releases, then names. Amber rows offer an upgrade command
for installed packages or an install command for packages not installed, plus a
skip action. Eligible installed watched rows can also run **Upgrade**. A row's context
menu and its hover ellipsis menu contain **Stop watching NAME**. Selecting a row
and pressing Delete also removes it. Removal deletes its saved watch state;
**Undo** restores it for five seconds. Closing the popover acknowledges unseen
releases of packages that are not installed.

Each watch is an individually named accessibility group, **Watching NAME**,
with its child actions retained. Its default accessibility action selects the
row and gives it the same native editing focus as clicking it; selected state
is exposed to assistive technology. Delete in search continues editing text.

If Undo cannot save, its recovery entry stays available until restoration
succeeds. Retry Undo after correcting the save problem; further Stop watching
actions stay disabled so they cannot replace that entry. Watching the same
package from search or Other updates retries the saved restoration, preserving
its acknowledgements and skipped version. The recovery line stays visible
while searching too. The usual five-second expiry applies before a failure.

**Other updates** lists installed, unwatched updates on this Mac using website
data. Its optional menu bar count never sends notifications.
Use Watch to move an item to Watching. Click its header to collapse the list,
or turn it off in Settings. Below the header, the section shows when the list
was last updated; set how often it refreshes in Settings. The footer's watch
interval menu accepts the presets or a whole number of minutes from 10 through
1,440; the footer shows the next check. Below them, the footer shows the app
version (hover it for the build number) beside the Settings gear and Quit.
**Custom…** opens Settings with its minutes field focused; enter a value and
press Return or Apply. Invalid input remains editable with inline validation.
The popover uses a 340-point layout that hugs short content; only the package
list scrolls when needed. Its scroll bar travels in the popover's right margin, so
it never covers counts, chevrons or row actions, and the "Watching" and "Other
updates" headers stay pinned while their own rows scroll beneath them. Hover or select a watch to reveal its icon actions.
The Settings gear activates a reused AppKit-owned window containing the version,
interval, Other updates toggle, menu bar count toggle, Other updates interval, Include self-updating
apps and Open at login, including the service's status
and registration errors. The login status refreshes whenever that window becomes
key; required approval offers **Open Login Items Settings**. Notification
authorization and posting failures appear in both Settings and the popover,
with **Retry notifications** after correcting the reported problem. Settings
also offers **Send test notification**, which sends a clearly labeled test
through the same notification service without changing any watches. Allow
notifications if macOS asks, look for the banner or Notification Center entry,
then click it and confirm that the popover opens. A submitted request alone
does not establish delivery. Turn Open at login off before quitting a temporary
build-folder copy.

The app composes its state and cache paths under the current user's home:
`~/Library/Application Support/Brew Version/state.json` and
`~/Library/Caches/Brew Version/`. Removing the app leaves both folders; delete
them by hand if the saved watches and catalog are no longer wanted.
Persistence problems appear in the popover; a blocked load disables mutations
and refresh until Retry succeeds. A recovered quarantine warning is distinct
from a failed save; only the latter calls for retrying the failed action.

### Upgrading packages

**Upgrade all** selects installed amber watched packages and current Other
updates, including Other updates when the section is collapsed. Disabled Other
updates contribute no targets. Skipped, announced, current and uninstalled
watched packages are excluded. The run orders formulae before casks and sorts
each kind by name. An eligible watched row also offers **Upgrade** and the same
action in its context menu. Homebrew can change dependencies, remove old
versions, quit an app and run package-defined installation steps. The first
detected executable Homebrew installation owns the run. Packages installed
only in another prefix receive an error.

The app updates Homebrew first, then checks cask definitions. When an admitted
cask requires Terminal, the entire ordered run goes to Terminal. Silent upgrades
use Homebrew's no-sudo mode. Terminal runs accept input in Terminal. Close that
window to stop them. **Stop** interrupts silent package work. Quit waits for an
in-flight silent command to settle and abandons the remaining queue. It waits for
a pending Terminal handoff to be claimed or expire. A claimed Terminal run remains
controlled in Terminal. **Try again** repeats still-installed targets when an
attempt failed before package work. **Run in Terminal** retries still-installed
casks that failed or refused without a password.

**Reinstall an older app.** Homebrew can record the current cask release while
keeping an older app, for example when it adopts an existing installation.
A normal upgrade can then exit successfully without replacing anything.
For a self-updating cask with one app, Brew Version offers **Reinstall** on
the watched or Other updates row when the full Homebrew record matches the
listing and the app's comparable numeric version is older. A numeric build
such as `8.7.2+3` is recognized for a listing such as `8.7.6,4`.
**Upgrade all** excludes these rows. Check now to refresh older saved rows.

**Reinstall** runs `brew reinstall --cask` for that one app in Terminal.
Homebrew may quit and replace the app. Brew Version checks the current
definition and installed record again. The Terminal helper skips an app that
has caught up and stops if it cannot verify the mismatch. A successful command
still needs an observed app update. To retry, use the row again.

**When a helper changes process groups.** Silent and Terminal upgrades check
the command itself while it runs. When it exits or cancellation starts, Brew
Version checks the group for remaining work. If a helper moved between those
checks, Brew Version discards the snapshot and checks again without rerunning
the command. The next package waits for the group to settle and output to drain.

Three or more consecutive inconsistent snapshots spanning at least a second,
or a failure to verify ownership, stops the queue. Brew Version reports the
problem immediately, stops sending signals and stays busy until it can verify
that the group has settled. The private log summarizes discarded snapshots
and monitoring failures. A collected exit still counts toward the package
result when recording succeeds.

**Self-updating apps.** For both silent and Terminal upgrades, Brew Version checks the app just
before its turn when fresh Homebrew metadata and the selected installation's
receipt identify one matching app in `/Applications`. A current or newer app
shows **Already up to date**. Its command is skipped and Homebrew's record
stays as it was. **Try again** leaves completed skips out of the retry.

If the command runs, Brew Version compares the app's short version and build
before and after it. A successful upgrade reports the observed change, even
when the app updated itself. If the app still trails the target, a changed
Homebrew record alone leaves the result unverified. Missing bundle fields
can instead require a comparison of the verified Homebrew records. Watches
and Other updates refresh after the queue settles. A newer website listing
can still show an available update.

Terminal can open even when every app has already caught up. The helper
checks each app independently, including after the menu bar app quits.
It receives the app and receipt identity and target version only when
Homebrew's cask options were empty at the metadata check. Nonempty options
in Terminal invalidate that evidence, so the helper runs the command and
cannot verify success from that app. A retry in Terminal gets fresh metadata.

The private handoff records skipped packages and command observations.
Older helpers ignore the extra context and report ordinary command results.
Older apps cannot read a skipped step. Before switching back to an older
build, let the matching app finish and retire any outstanding handoffs.
On relaunch the app refreshes installed state without replaying results.

**What runs without Terminal.** Formulae always upgrade silently. A cask does
when both its new definition and its installed definition only place apps and
app suites, fonts, command-line tools, manual pages and shell completions (including
completions generated from the cask's own command) in Homebrew's default
directories, and otherwise only quit or signal the app, remove its login item
or move files to the Trash; when those destinations are writable and anything
already there belongs to the current user; and when the cask has no cask
dependencies, was not renamed, and no saved cask setting or
`HOMEBREW_CASK_OPTS` changes a destination. A cask's zap steps never matter,
because Homebrew does not run them on upgrade. Installers, packages, scripts,
any other artifact and anything the app cannot read send the run to Terminal,
and the strip names the package and the reason. `SudoClassifier` and
`CaskPreflight` in `Sources/BrewVersionCore/BrewUpgrade.swift` hold the exact
rules.

macOS protects some apps in `/Applications` with App Management. Until Brew
Version is allowed under System Settings, Privacy & Security, App Management,
those apps upgrade in Terminal and the strip says so. macOS does not prompt for
this on its own, so add Brew Version there with the + button. If the permission
is lost mid-upgrade, the row shows brew's own App Management message and offers
**Run in Terminal**.

**Show output** opens the private per-run log. Settings also provides **Show
upgrade output**. The newest five logs are retained under `~/Library/Logs/Brew
Version/upgrades`, with active runs protected. They can contain package names
and Homebrew output. Silent commands inherit the app's launch environment.
Terminal uses its own inherited shell environment. Homebrew's configuration is
checked for conflicting overrides before commands run. After the commands finish,
the launcher waits up to 15 seconds for the app to check the results. It closes
its own single-tab Terminal window when every package upgraded or was already
current and the log is intact. Failed, interrupted or unverified runs, logging
errors and missing results leave the session open. Press Return to end it.
If the app quits before checking the results, the window stays open too.
The launcher uses Terminal's scripting interface to identify its own session
by device and recheck the window ID and a unique tab title after the shell exits.
It skips automatic closure if scripting is unavailable or the window is shared.

The synthetic acceptance app offers **Upgrades succeed**, **Next upgrade fails**,
**Next upgrade needs password** and **Next run needs Terminal**. Its invented
inventory, logs and simulated Terminal state stay in its private home. Optional
native checks can exercise row actions, the output window, Stop, retry and
Terminal handoff with explicitly authorized real packages.

### Settings and native acceptance gates

AppKit owns the application delegate, status item, the popover's panel and the
Settings window; SwiftUI supplies their content. On macOS 27 the system's
MenuBarAgent hosts the status item. A press on the closed item starts its
expanded-interface session, whose begin shows the popover in an owned panel;
the session's end hides it at once, without animation. A press on the item
while the popover is open reaches neither the app nor the session, so a global
mouse monitor recognizes that press and closes the popover. Escape, Settings
and clicks elsewhere hide it and cancel the session. Pressing the icon of a
popover opened from Finder or a notification closes it. While the item is
hidden or not yet placed, the popover opens at the top right of the menu-bar
screen. The Settings window
is retained after closing, and the gear activates the app and brings that same
window forward. Both reused windows move to the current desktop Space when shown,
and the panel also appears over a full-screen app.

The panel replaced an `NSPopover` deliberately: an anchored popover joins the
expanded-interface session as a second owner, and its own transient dismissal
raced the forwarded clicks, so repeated presses were swallowed or reopened it.
Keep one owner of open/close. The root lessons file records the observed event
order and the panel's single sizing contract (root pinned to the window's
content layout guide) under its 2026-10-17 Brew Version entries in
[`docs/lessons_learned.md`](../docs/lessons_learned.md).

The minimum supported runtime is macOS 27, matching the acceptance host.
Automated tests, offscreen layout and signatures establish no native input
result. Two gates have never been observed natively and rely on automated
coverage only: the status item's update count through VoiceOver (waived by the
owner for 1.0.0) and the login item's approval-required state (not reachable
on the acceptance host).

Record each current-system check separately:

- Mug, amber update count, optional Other updates count and accessibility state. Press the status item
  repeatedly, slowly and quickly; every press must open or close the popover
  exactly once, with the whole popover, including header and footer, on-screen.
  Reopen the app from Finder, or click a notification, then press the icon once:
  the popover must close. Click outside the popover, then press the icon once:
  it must open. Run these with the menu bar manager running; while it hides the
  item, Finder reopening places the popover at the top right. One miss fails.
- First-open and reopen search focus; arrows, Return, Command-C; Return while
  lookup is pending; explicitly choose the cask for a colliding name.
- Click a watched row and press Delete with default keyboard navigation; Undo
  must restore its saved state. Verify each named accessibility group can be
  selected independently, retains its child actions and announces selection.
  Delete in the search field must edit text. Offscreen responder tests do not
  establish the live accessibility tree or physical mouse gesture.
- Long multi-token results scroll to both ends while input/footer stay reachable.
- Current interval has a native checkmark, including a custom current value;
  opening its menu preserves the popover. Custom opens Settings with the minutes
  field focused and no popover sheet. Invalid input remains editable; valid
  Apply/Return persists the interval. Command-W closes Settings normally.
- Settings opens, activates, comes forward, closes and reopens as the same
  window, while the status item remains usable.
- Other updates Watch and fallback source note; turning Other updates off
  preserves suggestions. Watched fallback rows also show their source note.
- Tap rows show short name plus tap with full-name help/accessibility; verify
  official and tap collisions, installed formula/cask suggestions, Return,
  Command-C, full-name install/upgrade commands, untapped errors, and both
  exact tap failure status lines with recovery in the synthetic harness.
- Use Settings **Send test notification** to verify permission, visible delivery
  and a click opening the popover in the production app. Authorization denial
  and posting errors are visible and retryable.
- Login registration and any required approval; status refresh on window key;
  Open Login Items Settings action. Record the actual status/error without
  assuming that the signing method determines the result.
- Light and dark appearances; turn Open at login off, quit both temporary
  apps and the release, and verify that no login registration remains.

Launching `build/release/Brew Version.app` directly is supported for testing.
The installer is a separate deployment check; it does not repair popover layout.
After rebuilding, quit the running copy and open the new build to test its code.
Enabling Open at login on a temporary build registers that bundle location;
disable it there before switching to the installed copy, then enable it from
the installed app if desired. Logout/reboot acceptance can be recorded later;
persisting the switch across Settings reopens establishes only its current state.

`make -C brew_version acceptance` is a required automated validation category.
It builds a separately identified, signed synthetic bundle in a fresh private
`$TMPDIR/brew-version-acceptance.*` home and prints its path and the command that
removes it. The home keeps only the bundle and its synthetic state; the builder
removes its scratch package when it finishes, and the whole home if the build
fails or is interrupted. It copies the maintained production UI/notifier/core sources into a
scratch Swift package, replacing only the application entry and services.
It also runs a synthetic service test without launching a GUI. The harness
uses no owner state, inventory, application folders or live HTTP requests.
The harness immediately opens the maintained popover. Search for
`synthetic-formula` and press Return to establish its baseline.
Use **Brew holds releases**, then **Advance release and check**, to see an
announced row; **Brew lists releases** advances the clock and checks again so
the release becomes installable. The default is that brew lists releases.
**Advance release and check** changes its listing and checks again. **Other updates**
contains `synthetic-installed`, from a private invented Homebrew receipt, and
`synthetic-fallback`, an invented legacy self-updating cask whose app is absent.
Watch that cask to check its fallback note in both sections. Search
`synthetic-shared` and select the cask suggestion: its version is `4.0-synthetic`,
while the formula is `3.0-synthetic`. `synthetic-cask` is another watchable cask;
add two watches to exercise click/Delete/Undo without real inventory.
The synthetic notification service records no live system notifications. Use a
separately authorized native check for actual notification delivery and clicks.

The macOS 27 synthetic probe on 2026-10-30 observed that identifier replacement
raises a banner even when silent, delivered-list queries lag posts, and a clear
in Notification Center reported the default action indistinguishably from a
body click. Removing the delivered identifier after posting removed the replacement;
the X reported a dismiss action. Long bodies truncated while titles stayed whole.
Delivered alerts survived app relaunch and could be acted on after wake. The
ad hoc signed probe was not retained; the owner performed the clicks and reported
the sounds. The probe did not establish behavior after a Mac restart, with Notification
Center listing disabled, or whether its authorization carries to a differently
signed harness. It did not run the harness from its default temporary home.
These historical observations are not a result of the synthetic harness.

**Light** and **Dark** are harness appearance controls. **Delay next lookup** holds the next individual
synthetic lookup for two seconds, so type and press Return while it is pending.
**Test posting failure** injects one
harness-only service error through the maintained notifier. Require its error
in the popover and Settings; **Retry notifications** must deliver the synthetic
retry notice and clear the error. The production app has
no simulation environment switch. Quit the harness,
turn its login toggle off, and remove only its printed fresh home when finished.

The native search checklist also includes a large query: enter
`synthetic-formula synthetic-installed synthetic-01 synthetic-02 synthetic-03 synthetic-04 synthetic-05 synthetic-06 synthetic-07 synthetic-08 synthetic-09 synthetic-10 synthetic-11 synthetic-12 synthetic-13 synthetic-14 synthetic-15 synthetic-16 synthetic-17 synthetic-18 synthetic-19 synthetic-20`.
The harness returns invented not-found rows for the numbered names. Arrow to
the last row and back to the first; require each selection to stay visible,
the input and footer to remain reachable, and Return/Command-C on the first
row to watch/copy the expected synthetic formula. Record actual input and
visibility observations separately from the offscreen layout test.

Synthetic tap acceptance: search `synthetic-tool` or the full
`synthetic-owner/synthetic-tap/synthetic-tool`; check Installed, tap labeling,
full-name copied upgrade command and watch identity. `synthetic-app` supplies a
tap cask (version `7.8`) and its `--cask` command; `synthetic-shared` collides
with the official formula/cask. **Tap failures** injects one HTTP failure and
one unreadable formula into the installed tap refresh; require both exact
singular status lines. **Restore tap responses** clears both counts. These
controls advance only the synthetic clock beyond the refresh floor. **Remove
tap** parks the synthetic repository outside the tapped tree; a watched tap
package must show the exact untapped error. **Restore tap** returns it. These
controls extend the original synthetic cases; none exists in production.

For the minimal Settings-only gate, run
`make -C brew_version settings-prototype`; it prints a separately signed
prototype path in another fresh private home. It opens the exact maintained
AppKit-owned Settings window at launch, using the same synthetic composition.
Both builders share their source-copy/build/signing implementation; the
prototype has no separate discarded Settings scene.

## Deployment

Use the [Native Brew Version deployment guide](../docs/local_deployment_sync.md#native-brew-version-deployment)
for deploy, dry-run, read-only audit, rollback and fleet-audit commands. The
installer builds admitted tracked inputs, installs the signed CLI and app as
one release, and preserves watches and catalog state. It never opens or quits
the app. Quit and reopen an already running app after deployment.

## Event log

The app writes a local JSON Lines event log at
`~/Library/Logs/Brew Version/events.jsonl`. Each line is a JSON object with a
UTC timestamp (`t`), event name, and relevant fields. It includes package names,
versions, HTTP validators, and error details; nothing is sent elsewhere. Upgrade
runs emit `upgrade.start`, `upgrade.route`, `upgrade.step`, and `upgrade.end`;
`app.launch` records upgrader availability. Every quit request records
`app.quit` with `trigger` (`system` for a quit Apple Event such as logout,
restart, shutdown, Dock Quit or `osascript`; `keyboard` for ⌘Q; `click` for the
popover's power button or a menu click; otherwise `other`), `upgradeWaiting`
(whether quitting waits for an upgrade to settle) and `uptimeSeconds` since
launch, so a log that ends without `app.quit` before the next `app.launch`
points to a crash or forced kill rather than a quit. Files
rotate at about 2 MB with two archives, for a ceiling of about 6 MB. Settings
provides **Show log in Finder**. For example, read recent events with:

```sh
jq . "$HOME/Library/Logs/Brew Version/events.jsonl"
```

Each `upgrade.step` includes a decision reason. For a matched self-updating
app, the event includes the target version and available short versions,
builds and managed versions before and after the command. `managedOnly`
marks a changed Homebrew version with identical readable app versions.
A skipped step has no exit code or duration.

For watched and installed casks, `version.compacted` records recognized
compound formats and `version.unrecognized` records formats left intact.
Each includes the package, raw value, displayed value, format and component
count. The app remembers formats per package for the session and logs a
newly encountered format when it appears. `version.disambiguated` records
a distinct before-and-after pair with matching primary versions. Repeated
checks of the same pair and view redraws produce no additional entries.
An app's short bundle version alone provides no evidence of a suffix change.

Removing the app leaves the log folder; delete it manually when no longer needed.

## Copies in Anker Charge Monitor

When changing a Brew Version original, follow the [copy maintenance rule and inventory](../anker_charge_monitor/README.md#shared-code-with-brew-version) in Anker Charge Monitor.
