# Anker Charge Monitor

Anker Charge Monitor 0.10.2 is a native macOS menu bar app for the Anker Prime
250W six-port charger (A2345). It displays charger-reported power, voltage and
current in physical C1–C4, A1–A2 order. Reported watts are authoritative; the app
does not substitute voltage × current. Inactive readings remain visible.

## Requirements and build

Use macOS 27 or newer, Xcode or Command Line Tools with Swift 6 and the macOS 27
SDK, Git, Bash and ripgrep. Deployment also requires Node.js. There are no third-party Swift dependencies or Python
runtime requirements. From `anker_charge_monitor/`:

```sh
make build
make test
make signing-preflight
make release
```

Normal compilation treats warnings as errors. `make test` runs every Swift test,
scanner regressions and release/install structure checks. The bundle gate builds
the maintained synthetic snapshot renderer once, including its macOS 27 runtime
checks, in a `PRIME_MONITOR_HARNESS_HOME` inside its own scratch directory, and
checks that a failed renderer build removes its whole home. `make test` runs the
suite under the repository's shared
[`tools/check_no_temp_leaks.sh`](../tools/check_no_temp_leaks.sh), with `TMPDIR`
in a private run directory inside the ignored `.build/tmp/` that the check
removes afterwards, SwiftPM's package lock files and `TemporaryDirectory.*`
folders included. The check fails if the suite, passing or failing, leaves an
Anker entry (a `prime-` name, or a lock file named after an
`anker_charge_monitor` or `prime-*` package path) in that directory, in
`$TMPDIR` or in Foundation's per-user temporary directory
(`getconf DARWIN_USER_TEMP_DIR`). Every compile also leaves a
`TemporaryDirectory.*` holding only an empty `.keep-directory` in that per-user
directory whatever `TMPDIR` says; the check removes the run's new ones and
names any other new one it leaves. Every test and harness temporary name uses
the `prime-` prefix. The suite also runs the check's own self-test,
`tools/tests/test_check_no_temp_leaks.sh anker_charge_monitor`, against this project's Makefile. Run one suite at a time: a
concurrent run of this project's suite can trip the check.
`make build` and `make release` run SwiftPM with `TMPDIR` in the ignored
`.build/tmp/`, so its package lock files and `TemporaryDirectory.*` folders
stay out of the caller's temporary directory; they do not sweep the per-user
markers.

To review the rendered views, run `make snapshots`. It builds in a fresh mode-0700
`$TMPDIR/prime-snapshots.*` directory and prints its path and the command that
removes it. It keeps only the PNGs: it removes its scratch package and fixtures
when it finishes, and the whole directory if the build fails or is interrupted.
SwiftPM's lock files and `TemporaryDirectory.*` folders stay in that directory;
the bundle gate checks that nothing lands beside it. The target runs the builder
under `tools/check_no_temp_leaks.sh --sweep-only`, which removes the build's
empty per-user markers and fails if it leaves any Anker entry other than a
directory in either temporary directory.
The maintained captures include History's Ports, Devices, compact Devices, month, interrupted-curve,
unselected coverage, summary-only and Split Session views in both appearances.
Remove the directory once you have reviewed the images.
Signing commands are synthetic only inside isolated release tests; these tests
cannot establish real certificate trust, vault access, physical input delivery,
cloud connectivity or login-item registration. See the
[architecture and SDK maintenance guidance](docs/architecture.md).

## Credentials and setup

Install the [1Password CLI](https://developer.1password.com/docs/cli/get-started/)
(`op`) at `/opt/homebrew/bin/op` or `/usr/local/bin/op`. Open and unlock 1Password
and enable **Settings → Developer → Integrate with 1Password CLI**. Create a
Login item with standard username and password fields. In Settings, enter the
editable item name (initial default **Anker**), an optional vault name or ID to
disambiguate duplicate names, and your country code. Select **Sign In using
1Password / Retry**, approve the normal authorization request, reload chargers
and select the supported A2345. If you rename the item, update the setting.

Credentials and refreshed Anker sessions stay in process memory, including when
1Password closes. Quitting clears this cache, so each fresh process retrieves
credentials and signs in again. **Reload Credentials** fetches password rotations;
a failed reload retains the working cache and shows a recoverable error.
Changing item, vault or country invalidates the prior cache immediately.
**Sign Out** clears memory and saved provider configuration without changing the
1Password item. Resolve any displayed settings-save failure before assuming
sign-out will survive restart.

For retrieval failures, open/unlock 1Password, verify integration and Retry.
If prompted on macOS 27, approve **System Settings → Privacy & Security → Files &
Folders → Anker Charge Monitor → Data shared by 1Password**. See
[1Password integration troubleshooting](https://www.1password.dev/cli/app-integration).
No permission or authorization checks are bypassed. Historical Keychain items
are never automatically read, migrated or deleted.

## Operation and state

Opening the status panel requests readings immediately and every five seconds.
The panel footer shows the app version; hover it for the build number.
Settings controls closed-panel cadence, charger selection, menu bar text size
and launch at login. Text size runs from 10 pt to the standard 13 pt menu bar
size; the icon scales with it, and a change applies to the status item at once.
The icon and reading are drawn as one image, so the item carries only the menu
bar's own spacing. Stale data and errors dim the icon and retained reading to
grey in light and dark menu bars while data age continues advancing;
a session-ended error offers Sign In Again. A new setup opens Settings.

Each port row shows its connected USB-C device label beside the readings;
hovering shows the full text of a shortened label. A
reported port fault turns the row's label red with a warning triangle and "Fault
reported"; the charger reports one fault bit for both USB-A ports, shown as
"USB-A fault" on each. A charger over-temperature report appears as a red
warning above the rows. A port whose switch the charger reports off shows "Off" in its row, and the two
USB-A ports share one switch, so both show it. Click a row, or press Space or Return on it, to expand
it; one row is expanded at a time and it stays expanded as readings update. The
expanded row shows the fault state, raw fault bits and **Port switch** (On, Off or the
not-reported wording) and, for an identified
USB-C device, a **Name this device** field, the brand class (or "Unknown class
N"), the hexadecimal USB IDs and the device model code. Values the charger did
not report read "Not reported by this charger". The charger's identity-support
value is not used to hide identities: a charger reporting 2 has still
identified devices. The port controls follow these lines (see "Port control").

Press Return or move focus away to save a name; closing the panel, expanding
another row or quitting the app also saves it, and a blank name removes it.
Escape abandons the edit and keeps the panel open, and also discards a typed name
left after a failed save when the field is no longer focused; a second Escape
closes the panel. If a save fails, the typed name and an inline error stay, the
edited row stays expanded, and the name remains available for retry after the
panel is reopened. It is kept in memory only: a save that still fails when you
quit does not stop quitting, and the name is lost. A problem in `devices.json` is
shown once, as a warning below the rows naming the failing entry.

## Charging alerts

Settings controls the default threshold, hold duration and each connected
device’s Default, Custom or Off rule. Device alert rules lists connected ports
first and other saved devices by name. Expand a row to edit its rule. Saved
devices can be edited or forgotten while unplugged. Threshold edits save on
Return, focus loss, collapse, closing Settings or quitting. Invalid or pending
edits block collapse. Closing and quitting still proceed: an invalid draft
reverts to the current value, and a pending in-memory value remains available
for retry while the app is running. Escape restores the current value. The row
badge distinguishes a saved rule from a write still pending. Identified devices save a profile by USB
vendor and product IDs, so identical models share it across ports. Unidentified
devices use an in-memory rule until unplugged. A plug-in rule takes precedence
over a saved profile, then the global default applies. If a device identifies
itself later, a saved profile replaces its plug-in rule; otherwise the plug-in
rule stays until unplugged and can be saved for the device. An empty port uses
the default. Temporary rules survive reading gaps, including sleep and network
loss, and clear at session or charger reset. Legacy port rules
are dropped on upgrade. A completed port appears green in the panel and menu
bar; expand a row to see its rule and completion time. Opening the panel
acknowledges current
completions. A low reading at launch must complete the hold, but is quietly
acknowledged as the initial baseline.

When notifications are enabled, new completions appear in one rolling
notification. A new list sounds; additions to a still-represented list are
silent, and removals or name changes update it passively. Enabling notifications
posts an existing list silently. Opening the panel acknowledges its current
completions; dismissing or clearing a delivered notification acknowledges only
the episodes it represented. The marks remain until charging resumes or the
device disconnects. The notification setting affects delivery, not detection.

Settings offers **Send test notification** even when automatic notifications are
off, and **Retry notifications** when delivery fails. On launch the app removes
its delivered notifications before monitoring; quitting invalidates pending
rolling work. A request already handed to macOS may still arrive after quitting
and is cleaned up at the next launch.

A port counts as connected when it reports an identity, active reading or
positive power, unless its switch is reported off. A switched-off port retains
its remembered device and rule, but clears its alert. Unplugging during
switch-off is recognized only after a later empty report. A fully charged USB-A
or unreported USB-C device can look empty. Alert tracking recognizes a swap only
after an observed disconnect or a changed device key. The [history rule](#charging-history)
doesn't reset alerts or plug-in rules. If an unidentified device is
replaced between readings, an identified replacement with no saved profile can
inherit the prior device's plug-in rule.

## Port control

The expanded row also turns the port's power off and on. The buttons follow
the switch state the charger reports: a port reported on offers **Restart** and
**Turn off**, one reported off offers **Turn on**, and a port whose switch was not
reported offers all three. A1 and A2 share one switch, so their buttons read
**Restart USB-A ports**, **Turn off USB-A ports** and **Turn on USB-A ports** and act
on both. Never turn off the port that powers this Mac: the app cannot tell which
port that is.

Turn on acts at once. Turn off and Restart cut power, so the first click only arms
them: the button becomes **Confirm turn off** or **Confirm restart** and a caption
names the port, the power it is supplying and the connected device. A second
click of the same button within 5 seconds acts. The action disarms when that time
passes, when you click any other action or change the expanded row, when the panel
closes, when controls become unavailable, and when the account, charger or
connection changes. Escape also disarms it; that Escape does nothing else, so a
name being typed stays as it is and the panel stays open, and the next Escape
behaves as described above.

One operation runs at a time. While it runs, the other ports' controls are
disabled with "Another port is changing."; controls also read "Reconnect to
control ports." while disconnected and "Readings are stale." when readings are
stale. The changing port shows its phase in its row and expanded detail:
"Turning off…", "On again in N s" during a restart's 5-second pause, and
"Turning on…". The charger sends no acknowledgment of a command, so the app
requests status after each command and treats only a later report of the wanted
switch state as confirmation; a restart's pause starts from the report that the
port is off. A confirmed change simply clears the phase text. A change that is
not confirmed within 10 seconds is reported above the rows, prefixed with the
name of the charger it was sent to, with a **Dismiss** button; the in-app
[wording](docs/architecture.md#port-control-messages) lists each message.
A restart whose "off" is not confirmed, because no report arrives in time or the
command fails, does not stop there: it sends "on" at once, without the pause, so
the port is not left off. If that "on" is confirmed, the restart still reports
"Couldn't confirm {port} turned off." because the off-and-on cycle was never
confirmed; if it is not, the "on" failure is reported instead.
That result stays after sign-out or a charger change and is never shown on another
charger's rows. Dismiss, a new operation or a later matching report from the same
charger clears it. Phase changes and results are announced to VoiceOver.

Closing the panel does not interrupt an operation. Sleep, network loss or a
dropped connection pauses it, and it resumes from its phase after reconnecting:
a restart's pause keeps its original end, a restart that was turning on sends
"on" again, and otherwise the app only requests status again. Quitting, signing out,
choosing a charger, editing the credential settings, Retry, Reload Credentials
and Sign In Again end it. Ending a restart attempts one "on" command over the
existing connection if it is still up and signed in; sleep, network loss, an
ended session or a failed sign-in skips it. The whole attempt is bounded to 3 seconds. A sent command
is not confirmation, so a restart ended this way reports that the port may still
be off. Ending a plain
turn-off does not turn the port back on. Check the device itself after any
reported result.

The Anker app may not show a change made here right away. Owner reports in
[anker-solix-api discussion #252](https://github.com/thomluther/anker-solix-api/discussions/252)
describe it receiving the switch states when it opens its connection to the
charger, such as when its device page opens. That is an observation, not a
guarantee: confirm a change on the device and in this panel.

Only nonsecret provider configuration, charger selection, cadence, charging
alert settings (including device profiles), the history recording preference, the durable History range, and menu bar text size are saved in
`state.json` under
`~/Library/Application Support/Prime Monitor/`, beside `instance.lock`.
An unrecognised interval or text size falls back to the default without discarding the saved charger or credentials settings.
The process lock prevents concurrent instances. The executable, Swift products
and modules retain `PrimeMonitor`; the bundle identifier remains
`local.utilities.prime-monitor`. These internal names preserve settings across
the display-name change. They do not promise continuity of 1Password/TCC grants.
MQTT private identities use transient Security objects rather than disk files.

Names for connected USB-C devices live in `devices.json` in the same directory.
When it is absent, the app copies its bundled `device_catalog.json` there: the
brand classes named by the protocol authority, with empty `vendors` and
`devices`. Existing content is never replaced, and deleting the file restores the
bundled names on the next check. The file is schema `1` with `brands` (decimal
class keys), `vendors` (four hexadecimal digits) and `devices` (`VID:PID`)
objects, either hex letter case. Names are strings of 1–64 characters after
trimming; two spellings of one key are rejected. `source` and other top-level
keys are kept. A label uses the device name, then the brand class, then the
vendor, then the uppercase hexadecimal `VID:PID`. A device that has not reported
its identity is labelled "Unidentified device"; some devices never answer, so
that label can persist while the device charges. Decimal brand keys with leading
zeroes are rejected.
While the panel is open the app checks the file every second and decodes it
when its device, inode, size or modification time changes, so editor saves apply
without a restart. An invalid file is left untouched: the last loaded names stay
in use, the panel reports the failing entry and naming is refused until the file
is fixed. Saving a name rereads and validates the file immediately before
writing, matches entries by their decoded key, removes the entry for a blank name
and writes sorted, pretty-printed JSON by private atomic replacement. It is not a
lock shared with editors, so don't save the file in an editor during an in-app
naming write.

Launch at login uses the native service and reports registration failures and
approval requirements. Synthetic tests exercise its adapter contract. Confirm
actual registration, system approval and logout/reboot behavior on the installed
app separately; offline coverage does not establish those outcomes.

## Charging history

The GUI records charging history locally in `history.sqlite` beside `state.json`.
Settings can turn recording off or clear all history and named devices after
confirmation. Turning it off closes current sessions; existing history remains.
Clearing leaves the recording preference unchanged. Back up or restore the database
only while the app is stopped. If Settings reports that history files need
attention, stop the app and move the database, any `-journal`, `-wal` and
`-shm` files, and any unexpected `.history-init-*` entries together to a private
backup before reopening to start fresh. The app preserves ambiguous files for
recovery.

Sessions follow observed port presence and identity. Switch-off, sleep, lost
connections and missed writes interrupt the curve; an observed unplug, long gap,
monitoring reset or recording toggle can end a session. Polling cadence follows
the open-panel and closed-panel intervals described above, using
[`PollPolicy.interval(panelOpen:closed:asleep:)`](Sources/PrimeMonitorCore/PollPolicy.swift).
History cannot infer charging during gaps or identify an unreported replacement.
Unlike [charging alerts](#charging-alerts), History can mark a **Possible device change**
on a USB-C port. On an unidentified connection, consecutive readings from 0 to
0.50 W must span at least five minutes. If the very next reading reaches 10 W
and reports the first device identity, that reading starts a new session.
Every interval must have uninterrupted coverage. No saved name or profile is
needed. A device that identifies late as it resumes charging can produce a
false split. A rise in power alone leaves the session intact. This rule applies
only to new observations. See [architecture](docs/architecture.md#identity-and-persistence)
for how History handles interruptions.

History keeps whole closed curves for up to 30 days, subject to
a two-million-reading cap, and closed summaries for 400 days. Long open sessions
are split to bound their stored readings. Device labels are local and shared across
chargers; a matching identified device may reuse a previous manual assignment.

Use the History button in the panel to browse the selected charger's sessions
by port or named device. The Range menu offers the last 24 hours, the last 7 days,
the current month so far, earlier months with history, and all kept history. Rolling
ranges and all kept history show every overlapping session. A month shows sessions
that started in it, so monthly totals do not count a session twice. A session still
running from the previous month appears under the rolling ranges, not the new month.
The timeline clips marks to the visible range. The keyboard-selectable list and timeline
share a selection. Create a name from a selected session, assign an existing name
or None, and rename, merge or delete names from Devices. Merge and delete affect
the shared names across chargers. Enter commits a name and Escape discards its draft.

### Split a session

If two devices shared one port between readings, select the completed session
in **Ports** or **Devices** and choose **Split Session**. The full curve must
still be available, with at least two readings. Sessions linked by the recording
length limit are excluded. Finish any name edit first.

Click the curve or use the left and right arrow keys to choose the **first
reading of the later session**. Older and Newer move through long curves and
clear the selection. Each page starts with one point for context. Check the
times and watts on either side. A cut that would immediately expire the earlier
curve is unavailable. If the session has a USB ID, choose which part keeps it.
Manual names and an explicit None stay on the earlier part. Automatic and
guessed names follow the ID. Only a manual name paired with its USB ID can
teach the app to reuse that name.

Cancel or press Escape to leave the session unchanged. **Confirm Split** saves
both parts permanently. There is no undo or session merge. Every reading is
kept once, and the interval between parts contributes no energy. Each part
ages independently and can be split again while eligible.

### Port history and estimates

Expand a port to see its current charging curve, estimated energy and recent
sessions. The curve and charging bands describe observed time; interrupted
readings are marked and do not contribute estimated energy. Choose an existing
device name from the menu or open History to create one. An earlier-session row
tries to open that session; if it is unavailable or not in any range,
the browser opens on its port. The port's History button opens that port's history.

Estimated energy integrates reported power over observed intervals; interrupted
intervals are excluded and shown as gaps rather than inferred charging. A retained
curve may display only a bounded recent preview. When a curve expires or is evicted,
the stored session summary remains until its own retention limit. Peak, weighted
percentiles and charging bands appear once the session has enough readings and
observed time. The bar and labels show total observed time in each phase in
the usual charging order — **Full speed**, **Tapering**, then **Holding full**.
Gaps are excluded.

## Signing and installation

Release builds require an existing usable code-signing identity. The default
selection is **CodexBar Local**; other machines may need
`make release SIGN_IDENTITY='Your Exact Identity'` or a full 40-hex fingerprint.
Make values require `$$` for a literal dollar. The shared resolver rejects missing
or ambiguous identities before compilation/installation and never falls back to
ad-hoc signing. It uses `security find-identity -p codesigning`, since a usable
self-signed identity need not appear in the valid-only list. Signing uses
`--timestamp=none` and strict verification. Local signature integrity does not
establish Developer ID, notarization, Gatekeeper trust or entitlement grants.

`make release` creates `build/release/Anker Charge Monitor.app`. Consult the
[repository deployment guide](../docs/local_deployment_sync.md) for the maintained
installation workflow. After validation and merge to main, `make install` (or
`make deploy`) calls the root deployment CLI, which builds only the admitted
inputs verified against live `origin/main` in private scratch and installs at
`/Applications/Anker Charge Monitor.app`. It never falls back to `~/Applications`.
Use `SIGN_IDENTITY='Your Exact Identity' make install` to override signing.
From the repository root:

```sh
node tools/deploy_anker_charge_monitor.mjs --dry-run
node tools/deploy_anker_charge_monitor.mjs
node tools/deploy_anker_charge_monitor.mjs --audit
node tools/deploy_anker_charge_monitor.mjs --rollback /private/path/to/copy-backup
```

The mode-0600 receipt is `~/Library/Scripts/.anker-charge-monitor-native.json`;
independent recovery copies remain under
`~/.utilities-deploy-backups/anker-charge-monitor/`. Audit checks source,
receipt, complete bundle bytes/modes and metadata without executing the app.
It does not contact the vault or cloud. The local installer validates source, staged and active
versions and identity, preserves recovery copies, and never stops or relaunches
a running process. A copy that is already running keeps the previous
version until a normal quit/reopen; that restart clears the RAM cache and
requires normal credential retrieval/authorization again. Preserve the runtime
state directory. An old copy in `~/Applications` is retired separately, with a
private backup, only after the canonical installed release is verified.
Launch the `/Applications` copy and confirm Settings → Launch at login reports
the real system registration/approval state. Moving an app does not establish
that its login registration or 1Password grants follow the new path.

The installed executable at
`/Applications/Anker Charge Monitor.app/Contents/MacOS/PrimeMonitor` supports
`--live-check` (`make live-check`): with the GUI quit, it retrieves
the configured account, prints one fresh reading and awaits cleanup before exit.
The reading includes decoded fault bits, identity support, USB-C device
identities, port switch states and raw detail payloads, with unavailable values marked.
Exit codes are 0 success, 2 missing account/charger, 3 timeout, 4 concurrent
instance, and 5 startup/persistence/backend failure. This contacts the real vault
and service; it is a separate operator acceptance check, outside `make test`.
Its reading output is private and must remain outside the repository.

### Physical and installed acceptance

MQTT accepts packets with a remaining length up to 256 KiB. Its incoming stream
and processing inbox each hold at most 32 packets; exceeding either limit closes
the connection and retries with backoff. This leaves room for a base64-encoded
maximum-length device frame and its envelope while bounding queued data.
Each decoded-event subscriber holds at most 128 events. An overflow ends that
subscription with an error and closes the affected connection; the app starts a
fresh subscription while the backend reconnects, without reusing old confirmations.

Synthetic protocol and panel tests do not establish physical charger behavior or
installed-app interaction. The 2026-10-21 owner observation recorded in
[lessons](docs/lessons_learned.md#2026-10-21-let-decoded-identities-outrank-protocol-comments)
established that decoded identity can coexist with support value 2 and that an
unresolved device can remain unidentified; it does not establish every physical
or installed acceptance check. The status of the complete checks below is unknown.
Live checks and installation require separate authorization.

With the GUI quit, use the installed `--live-check` above to compare decoded and
raw detail fields with the [protocol reference](docs/anker_protocol_reference.md#62-detail-fields),
including an attached device and an empty USB-C port. Do not induce faults. In a
separately authorized real-charger check, use a device whose power can be observed,
never the port powering this Mac: check turn off, turn on, restart, the shared
USB-A pair, and quitting during a restart. Confirm power on the device as well as
the panel; a sent command alone does not establish restoration. Independently
switch a USB-C port off and on in the Anker app and use `--live-check` after each
change to compare its reported switch state with the other ports. After a separately
authorized installation, check off/on, identity labels, naming across quit and
reopen, live catalog edits and physical keyboard and mouse interaction. Verify
source, installed metadata, panel footer and Settings versions agree.

## Privacy and development

Never put owner patterns, real frames, readings, charging history, account identifiers, private
logs or configuration in this public checkout, including ignored paths. From
this project directory run:

```sh
tools/check_secrets.sh
# Optional private external file:
ANKER_CHARGE_MONITOR_SECRETS_FILE=/private/path/secrets-patterns tools/check_secrets.sh
```

The default pattern path is `~/.config/anker-charge-monitor/secrets-patterns`.
Provision it privately with one real owner literal per line, mode 0600. Do not use
blank lines, placeholders or generic protocol names. Missing, unreadable, empty,
blank-containing or linked patterns fail closed with exit 2. A match exits 1;
success prints only `clean` and exits 0. Diagnostics are redacted. The scanner
covers this project's tracked working files, nonignored untracked files, staged
blobs (including deleted working files) and pathnames, without following links
or entering ignored trees. Run from the project directory to scope the monorepo;
neighboring projects are intentionally excluded. It cannot prove that all owner
identifiers were supplied.

All protocol fixtures are conspicuously synthetic. See [fixture provenance](Tests/AnkerCloudTests/Fixtures/README.md),
[protocol reference](docs/anker_protocol_reference.md) and [lessons](docs/lessons_learned.md).

## Attribution

Protocol port: [thomluther/anker-solix-api](https://github.com/thomluther/anker-solix-api)
at `8a5222bebad7bb56b99b17ae5e86c2750b94ec83`, notably `mqttmap.py:_A2345_0a00`,
`mqtttypes.py`, `session.py`, `mqtt.py` and `errors.py`. Fault, temperature and
connected-device detail fields follow `9e72894181aef868e7b3ed0ba05bd322d54bb5d7`
(`mqttmap.py:_A2345_0a00` keys `a3`, `b7`, `bd`, `be`, the `aa` to `ae` port switches and
`mqtttypes.py:DeviceHexDataField.extract_value`), as does the `0207` port switch
command (`mqttcmdmap.py:CMD_USB_PORT_SWITCH` and `mqtt.py:generate_mqtt_command`). Its applicable
[MIT license and copyright notice](docs/anker-solix-api-LICENSE.txt) are retained.
The public server key is a protocol constant, not an owner credential.
App/menu/plist/release and snapshot structure derive from `brew_version` at
`579ebb7`; local installer staging/recovery derives from
`tools/deploy_brew_version.mjs` at that revision. No upstream clone, authentication
cache, private capture or development environment is distributed here.

## Shared code with Brew Version

These attributed adaptations are maintained separately. When either side changes,
compare the copies and carry over applicable fixes or record why they differ; update
a port comment's commit when it takes changes from its source. Release, installer
and snapshot structure provenance is recorded in [Attribution](#attribution).
Paths below are repository-relative and commits identify the comparison source.
The Homebrew-specific upgrade interface and process handling have no Anker
counterpart because this app focuses on monitoring charging devices. Brew
Version's JSON Lines event log, including the `app.launch` and `app.quit`
records in its `AppDelegate.swift`, has no Anker counterpart because this app
keeps no event log.

| Brew Version source and responsibility | Anker adaptation | Commit |
| --- | --- | --- |
| `brew_version/Sources/BrewVersion/BrewVersionApp.swift` main composition; `AppDelegate.swift` lifecycle | `PrimeMonitorApp.swift`, `AppDelegate.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersion/ApplicationMenu.swift` menu; `SystemEvents.swift` native events | `ApplicationMenu.swift`, `SystemEvents.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersion/StatusItemController.swift`, `StatusPanel.swift`, `SettingsWindowController.swift`, `SettingsView.swift` hosting and warning | corresponding app files, `PanelView.swift`, `InlineWarning.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersion/OtherUpdatesSection.swift` OtherUpdatesHeader | `PanelView.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersion/NativeActions.swift` StatusObservation | `StatusPresentation.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersion/NativeActions.swift` StatusIcon | `StatusPresentation.swift` StatusImage | `5e1e6422` (comparison source) |
| `brew_version/Sources/BrewVersion/LoginItem.swift` login adapter | `LoginItem.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersionCore/WatchState.swift` WatchStore load/save | `StateStore.swift` | `579ebb7` |
| `brew_version/Sources/BrewVersion/UserNotifier.swift` NotificationService and UserNotifier | `ChargeAlertNotifier.swift` | `640dab8d` |
| `brew_version/Tests/BrewVersionAppTests/NativeActionsTests.swift` notification service cases | `ChargeAlertNotifierTests.swift` | `7fdeef94` |
| `brew_version/Tests/BrewVersionAppTests/NativeActionsTests.swift` login and Settings cases; `StatusPanelTests.swift` panel cases | `LoginItemTests.swift`, `SettingsWindowTests.swift`, `StatusPanelTests.swift` | `579ebb7` |
| `brew_version/Tests/Snapshots/Snapshots.swift` render; `Tests/Snapshots/build.sh` builder; `Tests/ReleaseChecks/release.test.mjs` bundle cases | corresponding snapshot sources and `check_bundle.sh` | `579ebb7` |

## Shared code with Telltale

These adaptations are maintained separately. Compare the copies and carry over
applicable fixes when either side changes.

| Telltale source | Anker adaptation | Commit |
| --- | --- | --- |
| `telltale/Sources/TelltaleCore/Store/Store.swift` SQLite primitives | `Sources/PrimeMonitor/History/SQLite.swift` | `328b8ef5` |
