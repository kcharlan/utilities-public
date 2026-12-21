# Architecture

`PrimeMonitorCore` owns ports, reported readings, presentation formatting, cadence,
staleness, backoff and backend contracts. `AnkerCloud` owns REST/login crypto,
throttling, MQTT framing and transient TLS identity composition. `PrimeMonitor`
composes the live backend with native AppKit menu/panel/Settings hosting and a
provider-neutral credential boundary. The first adapter invokes the 1Password
CLI through bounded asynchronous subprocess handling.

`MonitorController` owns authentication, connection and charger-selection
generations. It rejects obsolete async results and renews event subscriptions at
account boundaries so queued old events cannot cross into a new session. Polling
has one guarded connected transition. Sleep/network recovery cleans up before
reconnecting; terminal authentication failure requires explicit sign-in.

## Port control

`PortOperation`
(Core) is a clock-free state machine for one turn-off, turn-on or restart: it
takes `requested`, publish results, snapshots with their receive marks, ticks,
disconnection, reconnection fences and ending reasons, and returns publish,
status-request and finish actions. A restart whose off phase misses its
confirmation deadline or fails to publish does not finish there: it enters the on
phase at once, without the pause, so the port is not left off, and reports
`offNotConfirmed` if that on phase confirms (the on-phase failure otherwise). A
`reconnected` event is ignored unless the operation is suspended. `MonitorController` owns the one running
operation (`portOperation`) and the last unconfirmed result (`portOutcome`), so
closing the panel changes nothing. It refuses a second operation, and any while
disconnected or stale (`portControlBlock`). It executes publishes through
`ChargerBackend.setPortSwitch` and issues operation status requests beside
normal polling, which the staleness tracker still records. The 1 s
`scheduleTick` drives operation time. Link loss suspends the operation; each
reconnection reads `commandFence()` to resume it and to move the outcome's
clearing boundary onto the new connection. Publish results are accepted only
for the same operation, account, selection and connection generations. A write
that fails with `ChargerBackendError.linkClosed` is a link loss, not a publish
failure: the backend also reports the loss as a status, in either order. If that
status already arrived, the result is obsolete; otherwise the controller waits for
it and reports the publish as failed only if none follows within the confirmation
deadline. Any other write error fails the phase at once.

Each phase requests status after its write and accepts the wanted switch state
only after that request starts, with a receive time no earlier than the request
and a receive sequence beyond the write receipt on the same connection. A fresh
nonmatching report does not fail the phase early; the latest one determines the
failure at the deadline. The protocol has no request correlation, and buffered
reports can pass both fences: see [protocol reference §7](anker_protocol_reference.md#7-port-switch-command).
The policy requests confirmation every second, allows 10 seconds for a reply,
holds a confirmed-off restart for 5 seconds, and arms confirmation for 5 seconds.
During a same-process reconnect, a turning-off or plain operation resumes status
confirmation without resending; a paused restart keeps its original end time,
and a turning-on restart resends on. A suspended deadline does not run.

Sign-out, charger selection, credential edits, Retry, Reload Credentials, sign-in
and quit end the operation synchronously at entry, before they invalidate
anything. A restart's ending "on" write is issued to the backend while its old
connection is still current, after any in-flight switch write, in one task that
becomes `cleanup`. No link is captured: ordering comes from that task running
before the caller's disconnect (which awaits `cleanup`), and so before any
replacement connection, plus the backend's own context check on the write.
Overlapping endings share the task. `PortControlPolicy.exitAttemptTimeout`, on
the injected scheduler, bounds the attempt: the write gets the budget less
`MonitorController.portEndingDrainReserve`, and on expiry the controller calls
`abortCommands()`, which revokes the context and drains pending sends within the
reserve. A drain that outlasts the reserve is still awaited, since bytes already
written cannot be recalled and a replacement must not start first. If no
context change replaced the connection, it then reconnects through the
ordinary disconnect path. Terminal authentication statuses end the operation
without a write. `AppDelegate` awaits `endPortOperation()` before
`MonitorController.stop()`. The outcome survives these context changes. Dismiss,
a new operation, or fresh matching evidence from its own account and charger
clears it.

The ending write budget includes abort and drain. `AnkerCloudBackend.abortCommands`
revokes its command context; `NWMQTTLink.close` resolves pending sends and ignores
late callbacks. Operations and outcomes are memory-only; after relaunch, controls
derive their state from new reports.

## Port control messages

`PanelView` presents the following text; outcomes carry the original charger
label and remain separate from another charger's rows.

| Where | Text |
| --- | --- |
| Row / detail switch state | `Off`; `Port switch`: `On`, `Off`, or `Not reported by this charger` |
| Buttons | `Restart`, `Turn off`, `Turn on`; USB-A: `Restart USB-A ports`, `Turn off USB-A ports`, `Turn on USB-A ports` |
| Armed buttons | `Confirm restart`, `Confirm turn off` |
| Armed caption | `{port or A1 and A2} is supplying {power} to {device label or a connected device}.` |
| Phase | `Turning off…`, `On again in {n} s`, `Turning on…` |
| Unavailable | `Another port is changing.`, `Reconnect to control ports.`, `Readings are stale.` |
| Off unconfirmed | `Couldn't confirm {target} turned off.` |
| On unconfirmed, fresh off report | `{target} is still off. Turn it on to restore power.` |
| On unconfirmed, no fresh off report | `Couldn't confirm {target} turned on.` |
| Restart ended without confirmed restoration | `{target} may still be off. Check the charger and turn the port on if needed.` |
| Outcome context and dismissal | `{original charger label}: {outcome}`; `Dismiss` |

## Identity and persistence

The GUI owns one history recorder after acquiring its instance lease. Its FIFO
pump sends accepted snapshots and control events to a serial worker that owns
the SQLite store and segmenter; the controller supplies tracker-derived port
identity and link interruptions independently of alert notifications. Shutdown
drains the recorder and closes its database before releasing the lease. The
live-check path does not construct the recorder or open a history database.

### Possible device changes in history

Each open, unidentified USB-C session tracks the first stored reading in its
current run of 0–50 centiwatts. Each new interval must pass HistoryStats.interval
using the incoming cadence. A switch-off, interruption, rejected interval or
duplicate timestamp clears that evidence. A stored low reading can seed a new
run immediately after a gap. A discarded duplicate can still identify the
session but cannot seed a run. A rollover starts from its own stored sample.

After connection and switch checks, HistorySegmenter tests the next sample
before in-place identification or reading-limit rollover. If the low readings
span at least 300 seconds and the next reading reaches 1,000 centiwatts with
the first tracker key, it closes the old session with suspectedSwap and opens
a new one with that key, the incoming threshold and the same tracker connection.
There is no predecessor, break marker or energy across the cut. Any other
power above the ceiling or below zero ends the run. Alert state is unchanged.

HistoryStore applies both actions together, including ordinary label learning
on open. A failed write discards the candidate segmenter and interrupts the
committed one. No evidence survives a reset or restart.

### Manual history splits

HistoryBrowserModel owns one editor for the rendered session, charger, dataset
and browser context. Each indexed page covers up to 1,024 selectable readings
counted back from the newest end. The preceding point supplies context for the
first cut. Editor and request identities fence delayed reads. Confirmation
consumes the displayed cut and USB choice before queuing a recorder mutation.

Inside BEGIN IMMEDIATE, HistoryStore checks the raw USB key, rollover links,
retained rows and endpoints against a fresh charger-scoped capture. One clock
sample governs both retention cutoffs even between pruning passes. The later
part gets a new connection and session ID and the original close reason. The
earlier part keeps its IDs and ends with manualSplit. The suffix moves by exact
reference-date timestamp. A rejected crossing interval becomes two uncovered
edges and the new first sample loses its after-break flag. Both summaries are
recomputed from their own rows, excluding the crossing interval. Any failed
row-count check or write rolls back the whole edit.

An explicit assignment stays with the earlier session, including its original
manual timestamp. An inferred assignment follows the selected USB placement.
The other part starts untouched. Neither half runs assignment learning during
the edit. A successful mutation advances the normal recorder revision so the
panel and browser can discard stale summaries and curves.

### Charging alerts

`MonitorController` owns the in-memory `ChargeAlertTracker` and feeds each
accepted snapshot after port-operation handling. It resets the tracker whenever
readings are discarded and on stop. An open panel acknowledges episodes before
the synchronous change callback runs. The callback identifies snapshots,
resets, notification toggles, Off transitions and separate acknowledgements;
its receiver reads the current state synchronously. Alert settings persist in
`state.json`, including device profiles keyed by USB vendor and product IDs.
The tracker remembers presence and per-plug-in rules across reading gaps,
retaining them while a switch is reported off; an observed disconnect, a
different identified key, or a session/charger reset clears them. Plug-in
rules, episodes and acknowledgement remain in memory.

Settings lists connected ports and saved profiles not represented by those
ports. The controller owns saved-rule eligibility and per-key generations.
Captured controls reject a target after it connects, is removed, or changes
between Custom and Off. The last successfully persisted profile map is kept
separately from in-memory settings for save-status badges. A failed whole-state
write leaves the in-memory rule and warning intact until a later successful save.
Disclosure boundaries settle registered editors in display order before hiding
them and retire their mounts on successful collapse.

`ChargeAlertNotifications` stages the controller's raw eligible episodes at each
callback and serializes clear checks, classification, authorization and posting.
The native `ChargeAlertNotifier` owns UserNotifications, separate diagnostic and
rolling recovery slots, and generation-fenced error results. Each delivered request
contains the publication, generation and represented episode tokens; dismissal and
clear acknowledgement are scoped to those tokens. The GUI delegate installs this
composition after lease acquisition and delivered-notification cleanup, before
starting the controller. Snapshot renders and live-check omit the native service.

`MemorySessionStore` retains credentials and renewed service sessions only in
RAM. `StateStore` persists nonsecret configuration using private modes and atomic
replacement (`PrivateFile.replace`). `AppInstanceGate` holds an exclusive process lease. No backend,
credential provider or shell redesign is required for the repository migration.

`DeviceCatalog` (Core) validates the device-name JSON document by hand and
resolves port labels. `DeviceCatalogStore` owns `devices.json`: seeding from
the bundled catalog, signature-checked reload, retained last-good catalog with
a recoverable problem, and read/validate/write naming through the same private
replacement as `StateStore`. File access sits behind `DeviceCatalogFiles`.
Only the GUI branch of `PrimeMonitorApp.main` creates the persistent store
(beside `StateStore().fileURL`, seeded from `Bundle.main`) and injects it
through `AppDelegate`, `StatusItemController`, `StatusContent` and `PanelView`;
live-check never creates it. An omitted dependency is the memory-only
`DeviceCatalogStore()`, which has no file URL, seed, file access or timer, so
tests and snapshot fixtures cannot reach the owner's runtime file.
`StatusItemController` pairs the store's `panelOpened`/`panelClosed` with the
monitor's, which bounds the one-second reload loop to panel visibility.
Brand keys are canonical decimal UInt16 values without leading zeroes and exclude
the absence sentinel. Missing or malformed detail fields stay unknown independently;
raw present payloads remain available for diagnostics. Decoded USB-C identity wins
over the identity-support flag, and the zero identity is unidentified rather than
a promise that identification will finish. See [detail fields](anker_protocol_reference.md#62-detail-fields).
Reload compares device, inode, size and nanosecond modification time, including
the signature of an invalid attempted load; edits preserving all four are outside
the reload guarantee. The store validates current content again before a naming
write and preserves unknown top-level keys.

`PortDetailState`, owned by `StatusItemController` and passed through
`StatusContent` to `PanelView`, holds the one expanded port row, the naming draft
bound to its charger, port and device key, editing state and the last naming
failure, so they survive snapshot replacement and panel closing. Return, focus
loss, closing and row switching all save through `DeviceCatalogStore.setName`.
Escape has one owner action, `StatusItemController.cancel`, reached from
`StatusPanel.performKeyEquivalent`, `StatusPanel.cancelOperation`,
`StatusHostingController.cancelOperation` and the naming field's
`onExitCommand`; none forwards the command to another. An armed port action
comes first: disarming it consumes the Escape and returns, leaving naming,
focus and the panel unchanged. While a field in the
hosted content is editing, it cancels the edit (marking cancellation before
clearing focus); it also discards a shown draft left by a failed save when the
field is not focused; otherwise it dismisses the panel. A field removed by a row
or snapshot change ends editing without saving, and `AppDelegate` settles a
pending draft through the same save path before termination.

`PortDetailState` also holds the one armed port action (target, action, expiry
and the `MonitorController.portControlGenerations` it was armed under: account,
charger selection, connection and backend link). `armedAction(in:available:)`
treats an expired, unavailable or superseded action as disarmed, so the
confirming click (`press`) rechecks the context before `PanelView` dispatches
`turnPort` or `restartPort`; the shown panel also clears it when availability or
the context changes. Row changes and `StatusItemController.hidePanel` disarm.
A standalone `PanelView` has no cancel owner, so its `cancelNaming` disarms
before cancelling the edit. `PanelView` derives the buttons from the reported
switch, shows the running operation's phase on the target's rows and detail,
the block reason elsewhere, and the controller's outcome above the empty and
readings branches with its original charger label. It posts phase changes and
outcomes as accessibility announcements, keyed so the pause countdown is
announced once.

The expanded status-item session owns a nonactivating panel, with native Escape,
outside-dismissal and Settings window behavior. Synthetic tests and offscreen
renders exercise maintained sources; physical click/Space behavior and system
login registration require installed-app observation.

The status item shows one image drawn by `StatusImage`: the symbol, a 4 pt gap
and the reading. A button title would add NSStatusBarButton title-cell insets
(about 3 pt per side). Colours resolve in the image's drawing handler, under
the menu bar's real appearance; the macOS 27 menu bar draws tinted template
images and tinted titles black on a dark bar.

## Security and SDK maintenance

`TLSIdentity` composes connection-owned, memory-only Security objects with
`SecKeyCreateWithData`, `SecCertificateCreateWithData` and `SecIdentityCreate`.
It does not persist PEM files or create a Keychain. Identity tests exercise
certificate equality, private-key signatures, mismatched keys, malformed PEM
and independent persistence checks. Credentials use `CredentialProvider` and
`MemorySessionStore`; historical Keychain items are never automatically read or
deleted. The protocol's MD5 and CBC operations are compatibility requirements.

Filesystem code uses `URL(filePath:directoryHint:)`,
`appending(path:directoryHint:)` and `path(percentEncoded: false)` so POSIX calls
receive decoded paths. Snapshot containment compares resolved path components:
directory URLs can retain a trailing slash. Keep the space, percent, Unicode,
literal `%2F`, atomic replacement and locking regressions when changing paths.

The credential subprocess reader uses nonblocking `Darwin.read` to preserve
fragmented output; Foundation's filling read can consume a fragment before
throwing `EAGAIN`. One worker owns output bounds, timeout/cancellation,
termination and child reaping. Cleanup and synthetic certificate generation use
throwing FileHandle APIs. The synthetic certificate helper depends on the
installed `/usr/bin/openssl` command; no Python generator is required.

The October 2026 review used Xcode 27.0, the macOS 27.0 SDK and Swift 6.4.
Normal build, test and release compilation treats warnings as errors, but the
review also found future-sentinel deprecations that do not produce compiler
warnings. Recheck SDK declarations when updating the toolchain; that review is
not a promise of future support. The snapshot builder and bundle checks verify
the renderer's minimum OS and SDK against macOS 27.

The app uses the macOS 27 expanded status-item session, an owned nonactivating
panel, `NSApplication.activate()` and `SMAppService` for login registration.
Network.framework callbacks and NotificationCenter block observers were
supported in the inspected SDK; the availability of newer APIs alone did not
require replacing them. The panel uses semantic `.popover` material, and Reduce
Motion bypasses animation. Synthetic tests and source-copy rendering do not
establish real signing trust, installed GUI authorization, login registration,
vault access or physical charger behavior; the README documents those checks.
