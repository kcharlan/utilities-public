# Lessons learned

## Keep bundle activation inside the deployment transaction

A valid signature establishes the signer, but cannot show which Git inputs
produced a bundle. Keep publication checks, the isolated build, backup and
receipt together in the root installer. Test that invoking the activation
helper alone with a valid signed candidate fails before creating a destination.

## 2026-12-10: Retire history at range boundaries before waiting

A month rollover or range change can update the chart domain while its old rows
and an in-flight selection still belong to the previous range. Clear those rows
and selection synchronously, then refresh. Read a refresh's earliest date, page,
digest and device names together so queued writes cannot split their snapshot.
A deep link still resolving at rollover needs a new request tied to its original
authority; a later selection, close, charger change or dataset reset wins.

## 2026-12-02: Bind rendered history actions to their original context

Native menu callbacks can outlive a selection and run after a new selection, a
charger change, or a history clear. Capture the rendered session, charger,
context generation and dataset at creation, validate them at activation and
dispatch, and validate the session scope again inside the queued store write.
Fence completion by the editor identity and submitted text so an earlier result
cannot clear or refocus a replacement draft. A session write already admitted
may finish for its captured session while its UI result is discarded.

## 2026-12-02: Retire superseded picker failures on accepted threshold edits

A failed picker write can share its revision and resolution with a later failed
threshold edit that returns to the same value. Comparing those properties hides
the picker warning only temporarily. Clear the matching connection's picker
failure when a threshold change is accepted in memory, including silent boundary
settles. A stale callback must not clear a replacement connection's failure.
When two ports share a profile, clear matching failures for each port whose
effective resolution changed, including when the edit came from the other port.

## 2026-12-02: Preserve disclosure tracking and whole-state settlement

An expanded disclosure header can rerender while its mouse press is tracked.
Keep its registration identity while updating its scope and action, and retire
it only with the mounted header. A later child save can also persist an earlier
child's failed draft in the same whole-state write. Recheck the earlier pending
outcome against the new save revision without retrying the write, so a group
collapse neither blocks a saved draft nor discards one still pending.

## 2026-12-02: Keep a tracked press bound to its original control

A disclosure press can outlive its weakly held header view. Falling back to
the close button when that view disappears changes the target during tracking,
so a later release can activate the retired disclosure. Preserve the original
control family and cancel when its view vanishes; test both timeout and release.

## 2026-12-02: Settle the native edit before retiring its focus session

A Settings threshold can still have its newest text in the AppKit field
editor when a window boundary arrives. Ending focus first lets a delayed
binding or focus callback race the save, and a later focus session can be
mistaken for the old one. Capture the active native text synchronously,
settle it against the current target and value, and retire the originating
session before relinquishing focus. Tests must also deliver a late callback
after a new focus session, rather than assuming callback order. The native
editor may also display an untouched old value after a shared model update;
compare it with the last delivered native text before copying it into the
draft, so a boundary does not turn stale display text into a new edit.

## 2026-10-22: Fail a compound device action toward the state the user asked for

A restart is off, a pause, then on. Its first design finished the operation
whenever a phase went unconfirmed, as plain turn-off and turn-on do. For the off
phase that meant a missed deadline or a failed publish never sent "on": a charger
slow to report (a risk the plan itself listed) could still have turned the port
off, and it then stayed off, while the outcome, which only an "on" report clears,
said only that "off" was unconfirmed. Every phase test passed because each phase
was checked on its own terms. The final review found it by asking where the
device ends up on each failure path. An unconfirmed off phase now goes straight
to the on phase without the pause and reports the unconfirmed off only once that
on phase confirms. When one step of a multi-step device action cannot be
confirmed, assume it may have happened, and steer the failure path toward the
state the user asked for, never leave the device in an intermediate state. Test
each failure path for where the device ends up, not only for the message shown.

## 2026-10-22: Inspect control states in the snapshots, not only their text

The first port-control render marked the armed button with
`.borderedProminent` and a red tint. In the offscreen snapshot window, which is
not key, macOS greyed the tint, so "Confirm turn off" looked like any other
button. The status panel is also not guaranteed to be the active window. The
armed label now sets its own red, semibold text. A first fix set `.primary` on
every unarmed label too. That overrode the disabled colour, so the paused
restart's disabled **Turn on** looked enabled. Only the armed (always enabled)
label sets a colour now. The same review found that "Off · On again in 5 s"
truncated in the row and hid the countdown, so phase text now leads the row's
secondary text. All three looked right in tests that compared strings. Each was
visible only in the rendered PNGs.

## 2026-10-22: A defensive fallback can mask the ordering a test claims

Quit must end a port operation before `MonitorController.stop()`. `stop()`
also ends any operation, as a fallback for other callers, and its disconnect
waits for that ending write. The AppDelegate termination tests therefore passed
before `applicationShouldTerminate` awaited `endPortOperation()`: the write still
preceded the disconnect. Asserting the logs alone could not show which path
performed the write. The tests now also check that the controller's system events
are still running while the ending attempt is held, and that check failed until
the delegate change. When a lower layer repeats a guarantee, assert a
precondition only the intended caller can satisfy.

The TERM-resistant credential-process test once read an empty PID under full
suite load. The script's `printf ... > marker` creates the file before
writing to it, and the test waited only for the file to exist. It now waits until
the content parses as a PID. Wait for the content a test needs, not only for the
file that will hold it.

## 2026-10-22: Make cancellation and lifecycle boundaries explicit in control plans

Disarming an armed action must consume Escape before naming cancellation or
panel dismissal. Delegate to the existing cancel owner before applying a
standalone-view fallback, and test the draft, focus and visibility transitions.
For asynchronous device controls, generation guards need a receipt-time boundary
as well: queued readings from the same connection can otherwise confirm a later
operation. Specify context-bound outcomes and pending-write disposal when a
deadline ends a lifecycle action; task cancellation alone does not drain a
continuation-based network send.

## 2026-10-21: Check dispatch and responder paths when reviewing plans

The device-details plan review excluded upstream's `sile` extraction branch and
missed cancellation overrides outside the window shortcut handler. Check
`DeviceHexDataField.extract_value` at the pinned protocol revision and search
`cancelOperation` across the maintained app before specifying these changes.
Keep persistent catalog paths explicit in GUI composition; test defaults must
remain fileless.
When specifying Core value types for other package targets, declare public
initializers: Swift's synthesized memberwise construction stays internal. Use
ordinary Core imports in decoder and naming regressions to check that boundary.

## 2026-10-21: Let decoded identities outrank protocol comments

Upstream's `b7` comment says identity support 2 gates the `bd` read. The owner's
charger reported 2 while one USB-C port carried a fully resolved `bd`/`be`
identity, so the planned "This charger can't identify connected devices."
state would have hidden real data and was dropped: decoded identities always
win, and missing ones read "Not reported by this charger". The same check
showed a charging device staying at `{0, 0}` for minutes, because some devices
never answer USB-PD Discover Identity; "Identifying…" promised progress that
never came, so the label is now "Unidentified device". An invented support-2
frame with resolved, no-device and unresolved ports pins both decisions.

## 2026-10-21: Pump hosted SwiftUI tests in short, yielding slices

A nested `RunLoop.run` inside a main-actor test does not drain the main queue,
so a 0.08 s pump blocked every other main-actor test. Under the parallel suite
the wall-clock LiveCheck timeout then failed although it passed alone. Run 5 ms
slices with `Task.yield()` between them. Yielding exposed a second interaction:
beginning to edit a field in one offscreen window ended editing in another
test's window, so hosted-field tests in different suites hold one shared lock.
Treating any field editor as panel naming also broke the retained Escape test
with an added search field; only a field inside the hosted content counts.
Hosted Escape dispatch did not reproduce the field's late value push that the
cancellation mark guards against; the model regression covers that mark, and
removing it fails that test.
Review then found that a focused SwiftUI field removed with its view (switching
the expanded row) may report no focus loss, so the editing state stayed set and
the next Escape cancelled nothing instead of dismissing. The action that removes
the field now ends editing itself; a hosted switch-then-Escape regression failed
before the fix. Every test that focuses a field, including the retained
search-field Escape test, holds the hosted-field lock.

## 2026-10-20: Draw the status item as one image; tints and titles misrender

The 0.2.0 status item set a template symbol and an attributed title on the
button. NSStatusBarButton's title cell padded that title by about 3 pt on each
side. A composed image spends 4 pt of that on a symbol–reading gap, for a net
2 pt (an 82 pt window became 80 pt). Shrinking `length` clipped the text
instead. The dimmed state used `contentTintColor` and a `secondaryLabelColor`
title; in a real macOS 27 dark menu bar both the triangle and the reading drew
black and nearly vanished.
One composed `NSImage(size:flipped:drawingHandler:)` with `imagePosition =
.imageOnly` fixes both: the button is exactly the image's width, and colours
resolve at draw time. Clear the button title before setting `imagePosition`,
because setting the title changed it back. Tests assert the button width
equals the image width and check rendered ink under all four appearances.

## 2026-10-19: Preserve a single owner of bundle activation

The root deployment CLI captures tracked release inputs and checks app/receipt
provenance; the existing shell installer owns whole-bundle staging and moves.
This keeps the retained legacy-name, failed-activation and held-reader tests on
the actual activation path. A receipt publication or scratch-cleanup failure
must recover app and receipt together, including a first installation. Never
probe this app with CLI help/version flags: they can start production work.
The private build snapshot also explicitly restores indexed file modes after
creation, so a restrictive owner umask cannot silently change build inputs.

## 2026-10-19: Check external argument contracts and installed-version scope

`codesign -R` reads a filename unless literal requirement source begins with `=`.
Synthetic signing must assert the actual argument, including that prefix and the
identifier/certificate constraints, rather than accepting any verification call.
Existing-app ownership validation must allow a legitimate older version; exact
current-release version checks belong to source, staged and activated bundles.
Lower-version legacy and renamed fixtures now exercise success, original-path/
inode rollback, independent recovery and held-reader bytes.

## 2026-10-19: Rename installed bundles with original-path rollback

A display-name migration needs separate destination and previous paths. Validate
the previous bundle identity/signature before displacing it, reject both names
present together, preserve an independent byte copy, and restore the original
path/inode on activation failure. Whole-bundle moves keep existing executable
readers intact. Synthetic regressions cover those guarantees without interacting
with the running process or repeating credential gates.

## 2026-10-19: Preserve decoded paths when modernizing Foundation URLs

URL.path(percentEncoded:) defaults to true, unlike the former path property.
Explicitly request false for POSIX and path-based FileManager calls; otherwise
spaces, Unicode and literal percent escapes can address different files.
Use appending(path:directoryHint:) for multi-segment REST paths and known file
types. Synthetic state/lock tests now cover spaces, percent, café and literal
%2F, held readers across atomic replacement, repeated corrupt-file quarantine
and exclusive locking. They passed before the migration: this is prevention
of a migration regression, not evidence of a pre-existing path bug.

Swift warnings-as-errors does not diagnose every announced migration. The
SDK's deprecated:100000.0/API_TO_BE_DEPRECATED markers require direct review;
supported successor APIs alone do not prove that existing APIs are obsolete.

## 2026-10-19: Compute struct properties before mutating stored arrays

Swift rejects a mutating `removeAll` closure that reads a computed property on
the same struct because the accesses overlap. Capture the computed age limit
in a local value before filtering staleness grace records. The Swift build
checks this exclusivity rule; deterministic staleness tests cover the filtering
behavior.

## 2026-10-19: Keep REST retry delays inside the normal throttle gate

A random retry backoff must still pass through the endpoint's minute limit.
Applying the random delay as a replacement for the normal request gate skipped
that limit after an HTTP 429. Wait for the retry backoff, then re-evaluate current
endpoint history and the global response gap. Hold the transport permit across
its await so overlapping actor calls cannot observe the same available slot.

## 2026-10-19: Separate login time-zone offsets from the header offset

Upstream freezes its GMT header when constructing the session, while the login
body uses the current date's UTC offset. Passing a dynamic time zone to the
header builder on every request silently changes this behavior across daylight
saving transitions. Capture a fixed-offset zone at client construction and keep
the original zone for the login body; a synthetic November-to-July test pins both.

## 2026-10-19: Follow the REST counter helper's actual minute window

The protocol summary calls endpoint history a minute, but upstream
`helpers.py:RequestCounter.last_minute` at `8a5222b` includes a two-second margin.
Keep attempts younger than 62 seconds when deciding whether ten attempts trigger
the 65-second oldest-attempt delay. A boundary regression with a 61-second-old
attempt catches using a literal 60-second window.

## 2026-10-19: Capture account generations before asynchronous cleanup

A restore that first awaited a slow MQTT close could resume after a newer
restore and replace the newer account. Change the authentication generation
before the first await and validate it after each asynchronous boundary.
Retain and await cleanup already in progress so actor reentry cannot open a
replacement link before the previous link and temporary identity are disposed.
A gated-close regression reproduces the obsolete account overwrite.

## 2026-10-19: MQTT publishes can arrive while awaiting subscription acknowledgments

A PUBLISH can be interleaved before SUBACK. Treating the next packet as the
acknowledgment incorrectly rejected a working connection. Continue decoding
publishes while waiting for the matching control packet, and gate connected
status on all acknowledged subscriptions. An interleaved-PUBLISH test pins this.

## 2026-10-19: Separate initial metadata acquisition from certificate refresh

A failed initial REST metadata fetch must not consume the once-per-recovery
certificate refresh. Retry initial acquisition through normal backoff until
metadata exists; only then can a refused MQTT handshake trigger that refresh.
Keep later reconnect backoff continuous across its first delayed attempt.
Tests cover initial REST failure followed by a refused CONNACK and successful
refresh, plus several refused connections before eventual success.

## 2026-10-19: Preserve terminal REST authentication failures across recovery layers

The REST client bounds HTTP 401/403 reauthentication and then throws
`AnkerError.http(status)`; login lockout code 100053 becomes `.retryExceeded`.
A backend classifier that recognizes only `.authorization` restarts its own
recovery loop after REST has deliberately stopped, potentially retrying stored
credentials or swallowing lockout during certificate refresh. Classify all
terminal REST representations at the shared backend boundary, emit the
session/sign-in failure and propagate the original error. A six-case regression
covers exhausted 401, exhausted 403 and lockout during both initial MQTT info
acquisition and certificate refresh, asserting exact REST/login call counts,
identity cleanup and no reconnect delay.

## 2026-10-19: Reserve terminal auth events for actual authentication failures

A deliberate backend disconnect previously emitted `sessionEnded`. A controller
that correctly prevents automatic retries after token rejection then treated
sleep or network loss as a terminal authentication failure and never reconnected.
Explicit disconnect now performs cleanup without an auth-status event; the
controller owns the lifecycle presentation. The same backend terminal classifier
also reports sign-in and discovery errors through Core, so the app need not
import transport error types. Capture authentication and connection generations
before awaiting and suppress obsolete results. Backend and controller regressions
cover explicit disconnect, offline wake, invalid credentials, verification,
lockout, exhausted HTTP authentication, and replacement of a pending account.

## 2026-10-19: Unify the connected event and connect-return transition

The backend emits connected status before its `connect` call returns. Starting
polling independently at both boundaries can publish twice, depending on task
scheduling. Route both through one guarded transition. A fake backend that emits
connected status and then holds the call open reproduces the duplicate reliably.
Cancelling an `AsyncStream` iterator terminates that subscription. Use a fresh,
independent subscription after invalidating old backend producers and cancelling/
awaiting its consumer; never reuse a terminated subscription for a new account.
The original lifetime-consumer workaround was insufficient because an already
queued same-user session or terminal status could cross account replacement.

## 2026-10-19: Producer generations do not protect already queued events

A backend generation guard prevents obsolete work from emitting later, but it
cannot retract events already queued in an AsyncStream. Matching user IDs is
also insufficient: two sign-ins to one account have different authentication
contexts. Use a fresh nonreplaying subscription at every sign-in/restore boundary,
including reconnect. First invalidate producers through awaited disconnect, then
cancel and await the old consumer, then subscribe before accepting the new
context. Never bridge old buffers into the new subscription. Lazy subscriptions
avoid an unused compatibility queue retaining unbounded events. Deterministic
tests retain the old delivery queue and attempt same-user session and terminal
status delivery after both replacement and sign-out/re-sign-in.

## 2026-10-19: Give selections their own pre-await generation

Account generations do not order two charger selections within that account.
Supersede the prior selection before awaiting disconnect, and validate both the
selection generation and selected charger before connecting. Otherwise selection
A can queue a connection while B is being persisted, leaving the display showing
B while monitoring A. Also ignore connection-status events during deliberate
cleanup: a queued connected event can otherwise prevent the replacement
connection from starting. Gated cleanup tests exercise both interleavings.

## Public migration: keep scanner inputs external and scope Git enumeration

Git supports project-relative enumeration in a monorepo. A scanner must inspect
both staged blobs and working files under that scope, including staged-only
findings, while excluding unrelated neighboring projects. Private owner patterns
belong outside the checkout; reject missing, blank, unreadable or linked files.
Do not replace captured data with lightly edited copies: construct test frames
from public field layouts and independently invented values before importing.

## 2026-10-19: Check symlinks in every working-file path component

A tracked file can remain in the index after its parent directory is replaced
by a symlink. Checking only the final path component follows that link into an
ignored tree. Walk the path components before opening a working file, skip
linked paths, and independently scan the original index blob. The scanner
regression suite reproduces that replacement and also covers direct symlinks.


## 2026-10-19: Distinguish unreadable ancestors from deleted working files

A shell existence test returns false for both deletion and a file hidden behind
an unsearchable parent directory. Checking only the index then accepts an older
safe blob while the current unreadable file may contain a secret. Check existing
parent search permissions before accepting an indexed deletion. Git enumeration
has a separate trap: `ls-files --others` can warn about an unreadable directory
while returning zero and omitting its files. Capture that stderr privately and
reject it rather than claiming a complete scan. Regress tracked descendants and
untracked directories with mode 000, and preserve clean results for intentional
deletions, symlinks and ignored locked trees.


## 2026-10-19: Exclude reconnect while accepting a charger selection

Giving a selection a new generation before cleanup is necessary but insufficient
if the persisted charger still names the old choice. A path-available or wake
event can reconcile that new generation with the old charger and retain an
aborted connection task forever. Keep a supersession-safe pending-selection
token that excludes reconciliation until the winning selection is installed.
Release connection slots in a defer that checks attempt ownership, so every
early return frees its own slot without clearing a successor. The regression
holds selection cleanup, sends network/wake, then checks the selected charger
connects and later system events remain usable.


## 2026-10-19: Replace REST context before exposing its fresh relay

Subscribing to REST session updates and only later replacing REST authentication
creates a relay window: a pending old login may be accepted into the fresh
backend forwarder. Prepare authentication atomically within the REST actor:
replace the old context, create the nonreplaying relay, and return an opaque
prepared-login capability. Network login then checks that capability. Assign an
ordered preparation sequence in the backend before its first await and validate
it inside REST, so an obsolete backend message arriving late cannot replace a
newer REST setup. Disconnect also advances that ordering and invalidates REST.
Tests prove the former subscribe-first window, obsolete preparation rejection,
old prepared-login rejection, and suspended-old/current-only relay behavior.


## 2026-10-19: Publish startup status before awaiting restore

A configured controller briefly retained `.notConfigured` after `start()` while
its restore task waited. A one-shot diagnostic read that state synchronously and
returned missing-account code 2 before connecting. Publish `.connecting` as soon
as saved secrets are loaded, while retaining state-load errors. The synthetic-frame
live-check regression catches premature exit before readings arrive.


## 2026-10-19: Display signing authority with sufficient verbosity

`codesign -dv` omits the Authority line even for a valid installed signature.
Use `codesign -dvv` to display the authority and separately run strict signature
verification. Missing display output at lower verbosity does not establish a
missing or invalid signing identity.


## 2026-10-19: Preserve state-load diagnostics without an account

When state decoding failed, `start()` replaced its diagnostic with
`.notConfigured` if no saved account existed. The one-shot mode then returned 2
instead of the required persistence-failure code 5. Retain an existing error in
that path; a corrupt synthetic state-file regression covers the distinction.


## 2026-10-19: Explicitly return failures from shell validation functions

Bash suppresses `errexit` inside a function invoked by an `if ! function` test,
including nested validation calls. A failed plist comparison could otherwise be
followed by a successful signature command and accept the activation. Return
explicitly on every failed contract check. A private test PATH mutates activated
synthetic metadata and verifies that installation fails and restores the prior
bundle.


## 2026-10-19: Keep vault adapters separate from session lifetime

Use a small asynchronous CredentialProvider for a coherent credential pair and
inject it through composition. The controller compares an opaque nonsecret
CredentialSelection; only settings/composition interpret adapter keys. The
shared MemorySessionStore knows neither 1Password arguments nor field JSON.
A later Azure adapter can reuse cache, backend and controller unchanged.
Credentials and refreshed sessions now last only for this process. Same-selection
reload fetches a candidate before replacing known-good cache; failure retains the
cache and a visible warning even across reconnect events. Item/vault/country
edits and sign-out invalidate immediately. Each retrieval needs its own ordering:
provider-context generations alone let an older same-provider read overwrite a
newer credential/session. Cancel superseded reads, reject older candidates, and
retain drain tasks so shutdown joins them without delaying the replacement read.
Synthetic tests reproduced both the stale overwrite and the blocked replacement.


## 2026-10-19: Preserve fragmented nonblocking process output

Foundation read(upToCount:) can consume partial pipe output and then throw a
Cocoa file-read error wrapping POSIX EAGAIN. Treating that error as an empty poll
silently loses bytes and intermittently rejects valid JSON. A synthetic executable
writing its JSON in two delayed fragments reproduced this deterministically.
Use supported Darwin.read on the nonblocking FileHandle descriptor to retain the
actual partial byte count; use current throwing FileHandle.close for cleanup.
One worker owns both readers, enforces the combined output bound and deadline,
terminates then kills a resistant child after a short grace period, and joins it
before resuming. Tests check that the PID is gone before timeout/cancel returns.
No raw stdout, stderr or item metadata is used in errors.

A settings-save failure also must survive successful authentication and sign-out:
otherwise a failed removal of saved provider settings looks like durable sign-out.
Keep state diagnostics separate from transient cache/retrieval diagnostics.


## 2026-10-19: Give the shared cache its complete provider selection

A replacement controller's initialization recreated its provider and cleared the
shared in-process credential/session cache, even when persisted settings still
selected the same account. A configured flag cannot distinguish accounts. Keep
an opaque CredentialSelection in the shared store: replacing a provider for the
same complete selection preserves cached credentials and refreshed session;
changed provider/item/vault/country or unspecified context invalidates them.
The REST integration must include persisted selection and the production-style
factory on both controllers. With the subsequent reader unavailable it now proves
one provider read total, no restart login, and reuse of the refreshed token. The
older test omitted selection/factory and therefore bypassed the initialization
branch where the cache was lost. Fresh-process retrieval remains independent.

Directory observations in identity tests must also distinguish an absent root
from other I/O failures. Sort successful entries, return an empty observation
only for file-read-no-such-file, and propagate other errors. Keep the independent
real SecItem negative-persistence check intact.


## 2026-10-19: Observe status-button geometry on AppKit's notification center

Injecting lifecycle notification centers does not redirect NSView's frame-change
notifications. Observe button frame changes through NotificationCenter.default,
with postsFrameChangedNotifications enabled, and unregister during teardown.
A real button-width regression caught the panel remaining at its former anchor.
Use the current frame independently for each mouse-down and mouse-up hit test.


## 2026-10-19: Gate synthetic pending reads before timeout assertions

New concurrent AppKit setup exposed a lost-release race in the pending LiveCheck
test: its 50ms sleep could finish before the provider installed its continuation.
Wait for an explicit provider-entry latch, then observe the actual timeout output
before checking that cleanup still holds the lease. Release that established
read and retain the exact timeout/no-login assertions. Wall-clock sleeps do not
prove an asynchronous operation has reached the intended boundary.


## 2026-10-19: Keep literal vault item names through observed Settings edits

Settings observation can echo a just-saved credential selection while the user
is still typing. Rehydrating the input on every echo removed a space before the
next word, turning "Synthetic Login" into "SyntheticLogin". Preserve the current
draft when its selection already matches the controller. A different saved
selection still updates item, vault and country. Item names also remain literal
through persistence and view reappearance, including leading/trailing spaces;
trim only to reject an all-whitespace name, as OnePasswordProvider already does.
Focused regressions reproduced both the typing loss and persisted-name loss
before the fixes. Edits still synchronously invalidate the old cache context.


## 2026-10-19: Render maintained views within a private temporary boundary

The final source-copy snapshot executable compiles actual Core/app sources with
fake backend/provider, process-memory cache, inert SystemEvents/manual scheduler
and fake LoginService. No installed app, real vault, owner settings or login
registration is needed. Resolved path-component containment avoids the trailing
directory slash retained by modern URL.path(percentEncoded:). Pixel checks sample
every pixel for the tiny icon-only menu image, rather than sparsely sampling away
the bolt's antialiasing; panel/Settings captures retain sampled pixel checks.
Rendering both appearances exposed a redundant serial row after the native
picker began showing the serial as secondary text; remove the duplicate row.
The 460x600 reused Settings viewport scrolls to Updates/General while its version
and protocol footer stay visible. Existing owned-panel size/visibility/lifecycle
assertions were retained unchanged. Synthetic renders do not establish native
MenuBarAgent physical clicks, actual Spaces or the user's login registration.


## 2026-10-19: Observe time when displaying retained-reading age

Calling Date() inside a SwiftUI body does not create a redraw dependency. After
network loss, an error or session-ended, snapshot/status/staleness can all settle.
The existing one-second tick then assigns the same Equatable stale Bool, which
Observation does not notify, so the displayed retained-reading age freezes.
Publish displayTime from the injected clock in the existing updateStale/tick
path and use it in the actual panel header. Keep one scheduler owner and the
existing request cadence. A regression observes the maintained PanelView.body,
holds snapshot/status/stale unchanged and advances that existing manual clock:
all four stale/network/error/session-ended cases failed with zero invalidations
before the fix, then passed with advancing2min→3min labels and no extra polling.

## 2026-10-19: Share observed display time with status-button metadata

The panel's observed time dependency also belongs in StatusObservation. Its
separate unobserved now closure let actual status-button tooltip, accessibility
label and accessibility help retain an old age after readings/status/staleness
settled. Remove that duplicate clock and read controller.displayTime inside the
maintained observation. This reuses the injected controller clock and existing
tick, with no new timer or network owner. A real-button regression holds the
retained state unchanged in stale/network/error/session-ended cases and advances
the existing manual clock: tooltip plus both AX strings must move2min→3min,
while request counts retain the established cadence. It failed in all four cases
before the fix and passed afterward.
## Transient identity checks must prove behavior

Use SecKeyCreateWithData, SecCertificateCreateWithData and SecIdentityCreate to
compose a memory-only TLS identity. A floating RSA key may report isPermanent
true in copied attributes even though the public API never persists it. Verify
nonpersistence using an independent persistent-reference lookup; verify key
compatibility by signing a synthetic challenge and checking its certificate
public key. Do not require raw private-key export. Retain the identity until the
link and timers finish, then release it before retry/disconnect completes.

## Preserve reported scaled integers

Keep signed voltage/current/power wire integers through decoding and sum reported
power fields. Display hundredths of watts and thousandths of volts and amps.
Do not infer inactivity from zero reported watts or erase idle current.

## 2026-10-19: Compare like-typed operands inside #expect

`#expect(doubleValue == font.pointSize)` reported `13.0 == 13.0` as false,
although the same comparison is true outside the macro. Convert both operands to
one type (CGFloat for AppKit metrics) before `#expect`. New persisted settings
stay optional in AppState: synthesized decoding rejects a missing non-optional
key, and the store would then quarantine the user's whole saved state.

## 2026-10-28: Harness builders must remove what they create

The snapshot gate kept a roughly 100 MB `prime-snapshots.*` home in `$TMPDIR` on
every `make test`, and test rigs that cleaned up only in `finish()` leaked a
directory whenever a test threw first. A builder run by the suite now builds in a
caller-owned home inside the caller's trap-removed scratch; a manual run keeps only
its PNGs and prints how to remove them. Rigs also remove their directory in
`deinit`. Foundation's `temporaryDirectory` ignores `$TMPDIR` on macOS and uses the
per-user directory, so a leak check must watch both. `check_tmpdir.sh` wraps the
suite and fails on any new `prime-` entry; keep every temporary name on that prefix.
Its first full run caught the scanner suite leaking a patterns file on every run:
the trap removed `$work`, then `rm -f "$work/../x.patterns"` could not resolve the
path and failed silently. Name a sibling of a scratch directory by its real
parent, never through the scratch directory itself.

## 2026-10-28: A provider timeout must not race child startup in tests

`timeoutAndCancellationJoinTERMResistantChild` gave its TERM-resistant child a
0.5s provider timeout and failed about one full suite run in five, including on
clean `HEAD`: under the parallel suite, the freshly written script sometimes had
not reported its PID before the timeout killed it (`CredentialFailure.timedOut`).
The cancel case now uses a 60s timeout, so only cancellation can end it, and the
timeout case uses 2s, with 5s to wait for the PID. Give any timing test a margin
well above process startup on a loaded machine.

## 2026-10-28: The prefix check passed while the toolchain leaked

`check_tmpdir.sh` matched only `prime-` names, so `make test` passed while it left about 21 entries
in temporary space: SwiftPM lock files named after the package path (`..._anker_charge_monitor_
.build.lock`, `..._prime-snapshots.XXXXXX_package_.build.lock`), empty `TemporaryDirectory.*`
folders and one marker per compile in the Darwin user temp dir. The suite and `make snapshots` now
run under the repository's `tools/check_no_temp_leaks.sh`, and the snapshot builder points
SwiftPM's `TMPDIR` inside its home. See the root `docs/lessons_learned.md` entry of the same date.

## 2026-11-01: Preserve recovery state across short connections and read failures

A successful MQTT handshake can be followed immediately by another drop. Keep
reconnect backoff across those short connections, reset it after a stable minute
or an explicit lifecycle reset, and exercise repeated drops. Distinguish a state
file read error from invalid decoded bytes: only the latter can be quarantined;
the former must preserve the original path and block saving until recovery.

MQTT's per-read limit does not bound a fragmented packet or asynchronous queues.
Bound declared packet size and both stream and inbox, fail and close on overflow,
and test the full path through reconnect rather than silently dropping packets.
Decoded-event subscribers also need a finite queue and an explicit terminal
overflow. Retire only the stalled subscriber, invalidate command confirmation
state and subscribe again without resetting the backend's reconnect backoff.

## 2026-11-02: Preserve selections across unknown saved enum values

An older release may encounter enum values saved by a newer release. Decode the
integer first and fall back per field, keeping the charger and credential
selection; malformed values and invalid charger shapes still quarantine. Pin
historical state shapes as literal JSON so encoder changes cannot mask a break.

## 2026-12-01: Keep save warnings separate from live status

A settings write can fail while connection events continue. Capturing and later
restoring the prior connection status masks those events; keep the save warning
independent and retry through the shared state writer. A field removed by a mode
change can also deliver focus loss later, so bind its commit to the field's current
generation and invalidate it at the mode transition.

## 2026-12-01: Decode rules by discriminator and retain live status

Decode a saved rule's discriminator before its rule-specific fields: malformed
irrelevant custom data must not undo an explicit Off rule. A failed settings
write must keep its warning separate from connection status, so later connection
changes remain visible while persistence can be retried.

## 2026-12-01: Bound reconciliation after asynchronous authorization

An unchanged snapshot arriving during permission lookup must not restart that
lookup indefinitely. Reconcile the latest desired content after the lookup and
fence each suspended system read against invalidation before starting the next.
Buffer a notification click that arrives during startup cleanup until its panel
presenter exists, and discard it on quit.

## 2026-12-01: Do not save untouched alert drafts

Focus loss and Return can occur without an edit. Saving a clean Custom threshold
on those paths can promote a temporary rule after late identification, even
though the user did not choose to save a device profile. Skip unchanged drafts,
clear obsolete validation when the original text is restored, and retain edited
failed drafts so they can be retried.

A delayed picker selection also needs the rendered connection and device identity:
otherwise it can write a replacement device's rule after the row has changed.

### 2026-12-02: Remove a directory URL's trailing slash before O_NOFOLLOW

A Foundation directory URL can render with a trailing slash. Passing that path
straight to `open` allows the kernel to traverse a final directory symlink before
`O_NOFOLLOW` applies. Strip the trailing slash, open the immediate directory with
`O_DIRECTORY | O_NOFOLLOW`, and check ownership on the returned descriptor before
changing its mode or opening children. The synthetic gate and private replacement
tests cover a linked directory and verify its target remains unchanged.

### 2026-12-02: Wait for the synthetic request before replying

A fixed number of task yields does not prove that the monitor has installed its
network handler or subscribed to backend events. Under a busy full suite, a
fixture reply sent too early can be dropped and a live-check test times out.
Prepare fixture data before the deadline, emit the network event when the handler
is installed, and have the synthetic backend reply to its actual request. Keep the exact readout and exit-code
assertions, and guard indexed output so a timeout reports a failure instead of
crashing the whole test process.

### 2026-12-02: Preserve Date precision through history storage

Foundation's `Date` uses its reference-date interval internally. Converting one
endpoint through Unix seconds can round away a fraction that the other endpoint
still has, changing whether an interval exactly at the polling gap limit counts.
Persist and query every history timestamp in the same reference-date representation,
and compare incremental energy and coverage against the closed summary at the
exact boundary. Run age pruning in the same transaction before a mutation learns
from retained history, so expired manual assignments cannot train new labels.

### 2026-12-02: Reveal both field and disclosure in hosted tests

Adding a section below Settings rules changes the scroll range: scrolling an
editor into view can leave its disclosure header clipped. For native interaction
tests, search the bounded viewport range for a position where the editor and
registered header are both visible, then retain the real hit test and event
tracking assertions. A fixed bottom offset couples the test to unrelated sections.

### 2026-12-02: Keep failed history barriers ahead of confirmed controls

A failed persistence barrier must retain later controls, including a confirmed
clear, in FIFO order. Reads can inspect committed data while that barrier is
blocked, but later writes cannot bypass it. Seal new admissions before queuing
one terminal close, and join that close from every shutdown caller so a second
pump cannot race the database lifetime.
An overloaded recorder still needs a retry signal from a later dropped point;
otherwise a full queue can never wake after storage recovers. Between bounded
reads, check new write admissions before serving another page, and distinguish
a finish admitted during a read from a final retry already attempted.

### 2026-12-02: Fence window requests and restore rejected editor focus

A History deep link can still be waiting for the store when its window closes.
Invalidate the browser request as well as its selected row at close, so the late
result cannot reopen the editor. Return can also end AppKit field editing before
an asynchronous name write reports failure. Keep the rejected draft and restore
its field focus; the hosted-field regression drives real Return, retry and Escape.
After a device mutation commits, a later display-read failure must not report
that committed mutation as failed. A shutdown-during-refresh regression verifies
both the success result and the durable synthetic device after reopening.

### 2026-12-02: Keep analysis lifetime and presentation authority distinct

Canceling a view's wait does not stop an analysis already executing elsewhere.
Keep its single job until it actually finishes, coalesce later selections, and
never publish a live result over a subsequently closed summary. A deep link also
needs a fresh page and capture check after asynchronous work, including the latest
display time and dataset generation. A native alert's presentation binding can
clear before its callback; retain a separate, single-use authority that is revoked
on cancel or context change and consumed synchronously before dispatching a write.
History's own visible-window clock must advance even when monitoring has stopped.
Editor drafts need their own browser-context fence even when no session is selected.
An explicit list or chart selection must synchronously retire an older deep link,
including its fallback. A view's asynchronous charger observation can lag the
monitor itself; verify the authoritative charger both at a captured action and
again when its queued work begins.

### 2026-12-02: Observe history availability in a panel refresh key

The panel can mount while the recorder is still opening its store. A read at
that point fails, and opening the store does not increment its data revision.
Include recorder availability in the observed refresh key so the same expanded
port is read again when opening finishes. A synthetic regression holds revision
constant and checks that the key changes when the recorder becomes available.

### 2026-12-02: Scope queued session assignments to their charger

A session ID can remain captured while a charger changes. Validate the session
against the charger captured at admission on the store worker before changing
its assignment. A correctly scoped write that already entered the queue may
finish for its original session, but its completion must not update the new
charger's presentation. Synthetic tests cover both the rejected mismatched
session and a held write that completes after a charger change.

### 2026-12-02: Fence panel history before asynchronous refresh

An expanded row can render cached history before its replacement task runs.
Tie displayed sessions and their actions to the port, charger and dataset that
produced them, and check the live panel generation for callbacks. Keep the
port-only History action available during store failure with its own captured
charger and live-panel check. A regression invokes old actions before starting
the replacement refresh. A separate hosted native accessibility test verifies
that the chart's textual equivalent includes its figures and distinguishes
uncovered edges from interrupted intervals, including minimum-gated statistics.

### 2026-12-10: Keep History range save failures separate from connection status

A failed range preference write must leave the chosen in-memory range and the
connection status intact, so session recovery stays available. Show the failure
in History, and clear that warning when any full state save succeeds.

### Keep split navigation limits independent of a pending save

Disabled reading buttons during a write do not mean the selected cut reached
either endpoint. Derive limits from the page and selected index, and suppress
announcements during submission. A hosted test sends arrow key equivalents
and holds the save inside the transaction to check the delivered text.

A split keeps the original UUID for the earlier session. Clear a previous
split error when opening a fresh editor and wait for an actual refreshed
curve before checking its last point. A missing preview proves nothing
about the new endpoint.

### Discarded samples can still invalidate a possible device change

An equal-time reading cannot extend a curve, but it can contradict a low-power
run. Clear the run before handling a first identity, even if no database action
results. A synthetic trace duplicates the last low timestamp at both low and
high power, with and without a key. It then waits another five minutes before
the next low sample so a discarded reading that accidentally seeded a fresh
run would cause a false split.
