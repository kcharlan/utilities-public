# Disk Wear

Disk Wear records local NVMe SSD health and cumulative write counters on macOS 27 or later.
Build with a Swift 6 toolchain and the macOS SDK. The app and CLI use system SQLite.
Live inspection also needs smartctl from smartmontools (for example, `brew install smartmontools`).
Probes run as the current user. No network or administrator prompt is involved.

## Build and test

From the repository root run `make -C diskwear build` and `make -C diskwear test`.
The suite uses synthetic disk metadata and SMART responses, temporary private homes,
real SQLite, bounded child processes and debug CLI and app subprocesses.
The shared temporary-file checker wraps each target. For the signed 0.1.6 pair,
run `make -C diskwear signing-preflight release`. The default signing identity is
`CodexBar Local`. Set `SIGN_IDENTITY` to the exact existing identity name or full
40-hex fingerprint if the default is missing or ambiguous. Ad-hoc signing is
refused for releases. Keep `diskwear/build/release/Disk Wear.app` and
`diskwear/build/release/diskwear` together. The build checks strict signatures,
bundle version, CLI help and version, allowed inventory and lookup through a
symlink. Run `zsh diskwear/Packaging/inventory.zsh diskwear/build/release`
to repeat these checks without opening the app.

Run `make -C diskwear snapshots` to inspect the fourteen synthetic native window
renders. Remove only the printed temporary directory after review. The full
suite runs the same window checks without keeping screenshots.
Use `make -C diskwear test-recovery` for the focused recovery and log suites plus
subprocess checks. These tests use synthetic inputs, independent temporary homes,
real SQLite databases and the system gzip and ZIP readers.
Run `make -C diskwear test-transfer` for synthetic transfer, correction, rollback,
and workbook checks. It also builds both optimized products from a disposable
source tree without the one-time utility. The full suite includes these checks.

Reporting tests use an ignored Python environment. Create it only if absent with
`/opt/homebrew/bin/python3 -m venv diskwear/.venv`, then run
`diskwear/.venv/bin/python -m pip install -r diskwear/Tests/Browser/requirements.txt`.
Run `make -C diskwear test-reports` for the reporting, CLI and browser checks.
Both this target and the full suite download Chromium into a private temporary
directory, then test generated files offline and remove the browser with the fixture.

## Install and update

From the repository root, run `node tools/deploy_diskwear.mjs --dry-run` to
check the indexed inputs and destination ownership. With Node.js and the
build prerequisites above, `make -C diskwear install` on merged main builds
the signed pair in isolation. The installer places both products in
`~/Applications/Disk Wear/` and links `~/Library/Scripts/diskwear` to the
CLI there. Keep that folder together. Add `~/Library/Scripts` to your PATH
if needed. The installer neither opens the app nor registers a job.

Before replacing or rolling back a scheduled installation, note the cadence
and enabled state and use the old signed CLI to run `diskwear schedule remove`.
Even a disabled job records the old executable's file identity. Resolve any
ownership conflict [before proceeding](#automatic-collection). Quit the app
and avoid concurrent schedule changes during installation. Afterward, run
`node tools/deploy_diskwear.mjs --audit`, `~/Library/Scripts/diskwear --version`
and `~/Library/Scripts/diskwear open --help`. Reinstall a wanted schedule
with its previous cadence and disable it again if necessary. Reinstallation
uses the current time zone and starts a fresh schedule.

See [Disk Wear installation and rollback](../docs/local_deployment_sync.md#disk-wear-installation-and-rollback)
for recovery and verification. Run `node --test tools/tests/deploy_diskwear.test.mjs`
for the synthetic lifecycle and `zsh tools/tests/test_check_local_deployments.zsh`
for the fleet audit fixtures.

## Usage

Use the signed command beside the app. Run `diskwear open` to open or focus
the window. `diskwear open --help` shows the validated sibling path when
available. If opening fails, restore the matching pair together. A symbolic
link to the command may live elsewhere.

Use Command-1 through Command-5 for Overview, History, Events, Wear and
Settings. Command-R reloads private records. Opening the window reads saved
observations. **Refresh drive** checks live SMART health without recording.
**Capture** records a reading with an optional note. A clock warning identifies
a reading older than a day. The schedule indicator in every view opens job
details and controls. Its color describes automatic collection separately
from the SMART verdict. A nonzero NVMe warning mask or smartctl alert
is shown even when SMART reports a passing verdict. After Run now, a pending
decision appears under Collection and a failure remains visible in the window.

In History, choose a period or type one or both date bounds, then **Apply
range**. Choose All to include unbound imports or select a specific series.
Automatic grouping uses observations through seven days, days through 90
days, weeks through a year, months through five years and quarters after
that. Override Group for a different resolution. Select an event marker
or use the marker menu for its evidence. The adjacent rates compare the
latest span with the previous one. Move the pointer over the chart, drag, or
focus the plot and use the left and right arrows. The shaded band and solid
line with two endpoints mark the selected interval. The matching readout
shows the interval’s first and last endpoints in the report time zone.
Same-day measurements share one date. Hover over the range to see the
full timestamps. Imported intervals keep their inclusive dates.
The History range also scopes Events and Wear. Overview
keeps its activity and recent events on the active series even when you
browse another series or all series in History. With no active binding,
Overview can show the unbound history. **Show events** keeps that same
scope. Opening Events from the sidebar uses the History selection again.
After a time zone change, reload to refresh the date range and reporting
zone. New captures and backups use the current zone. Earlier series and
installed schedules retain their original analysis and schedule zones.

Expand a row for its series and ID plus lifetime write units when available.
Identifiers also appear in search results and multi-series views.
Counts in the app, CLI and HTML use commas for thousands. Search accepts write
counters with or without commas. JSON and CSV numeric fields keep plain digits.
Search matches whole result rows. Sorting, chart and export use the matching
rows, including all pages. Review the range, grouping and count before
confirming export. Expand a row to inspect its intervals and edit an observation.
For imported writes, choose the opening or closing boundary. For a measured
instant enter Unix seconds. Supply a reason, preview neighbors and confirm.
Choose an earlier revision in the same editor to revert it with a new reason.
If history changes, reload and repeat the action.

Settings uses the CLI configuration keys. General controls `general.start`
(`overview` or `history`), `general.appearance` (`system`, `light`, `dark`),
`general.period` (`7d`, `30d`, `90d`, `1y`, `5y`, `all`) and `general.units`
(`GB` or `TB`). Defaults are overview, system, 1y and GB. Collection accepts
`collection.device` (auto or a validated root candidate) and
`collection.smartctl` (auto or an absolute executable path). Select Save for
each changed key. Use Backups or Storage to review a fresh restore, compact,
prune or cleanup preview before confirming. Cancel leaves the data untouched.
For malformed settings, reveal the file and recover a valid private copy.
Keep a newer version intact and open it with a compatible app.

### Optional Alfred shortcut

Keep the existing workflow unchanged. In a separate workflow add an Alfred
Run Script action using the absolute path to the paired command, for example
`"/absolute/path/to/diskwear" open`. Use the private transfer preview's keyword
and hotkey bindings as a reference. Choose unused alternatives while the
original bindings remain active. No workbook is needed to open the app.

### Command examples

Run `diskwear --help` for a command overview. Use `diskwear config --help` for
the full key list, `diskwear history --help` for filters and grouping, and
`diskwear schedule --help` for timing options. Schedule status displays times
in the schedule's time zone. The JSON output keeps UTC timestamps.

- `diskwear` or `diskwear status [--json]` probes without creating or updating history.
  JSON reports counters as decimal strings. One NVMe data unit represents 512,000 bytes.
- `diskwear capture [--note TEXT]` records one manual reading. Quote the note for your shell.
- `diskwear capture --link-import ID` confirms a compatible pending import.
  Run `diskwear capture` first and use the command it prints. The token
  expires when the decision or database revision changes.
  Only link if the workbook describes this startup SSD.
  The command probes again and requires the same drive, a later calendar date
  than the last imported interval and a counter that has not gone backwards.
  To keep the histories separate, use the app’s drive review instead.
- `diskwear history [--raw] [--series ID|all] [--last N] [--json]` reads effective
  observations in chronological order. The default is the active series, or
  all series when none is selected. JSON includes original interval evidence.
- `diskwear --version`, `diskwear --help`, `diskwear status --help` and
  `diskwear capture --help` work without disk access.
- `DiskWearApp` opens the capture window. Opening it never records a reading.
  `DiskWearApp --capture` uses the same manual collector without a window.

Exit codes are 0 for success, 1 for operational errors or a pending decision and 2 for usage.
The first unambiguous capture starts a series. A changed drive or decreased counter pauses
collection. Review the pending fingerprint, time and counter in the window, then confirm to probe again and record the
fresh reading. Cancel leaves the decision pending. Returning drives resume their latest
series when time and writes allow. A reset starts a separate series.

## Automatic collection

Use the signed Disk Wear.app and its sibling diskwear for capture and scheduling.
The CLI dispatches manual and operator captures through the app without opening
a window. The debug test harness supplies a synthetic app identity and launchd
service. Run `make -C diskwear test-schedule` for those isolated checks.

```sh
diskwear schedule status --json
diskwear schedule install
diskwear schedule update --daily --at 22:10
diskwear schedule update --at 23:55
diskwear schedule update --every 4h
diskwear schedule run
diskwear schedule disable
diskwear schedule enable
diskwear schedule repair
diskwear schedule remove
```

Install defaults to daily at 23:55, or accepts `--daily --at HH:mm` or
`--every Nh` for 1, 2, 3, 4, 6, 8 or 12 hours. An hourly cadence starts at
local midnight and repeats at multiples of N. The installation time zone
stays fixed during travel. A skipped time moves to the first valid instant.
A repeated time uses the first occurrence. Coincident slots count once.

Install, enable and a new cadence begin with the next future slot. Repeating
install with the same cadence preserves disablement. Use update to change
cadence. Updating a disabled job leaves it disabled. Disable unloads the job
and removes the startup file. Enable recreates it. Remove clears registration
and leaves history intact. Run now records an operator reading even when
disabled. Neither it nor manual capture satisfies a scheduled slot.

To test the timer itself on an enabled daily job, first check the schedule
zone and original time. Resolve any drive confirmation shown by status.
Use `schedule update --at HH:mm` to select a time a few minutes ahead in
that zone. After the due time, check for a new automatic reading in history,
a Recorded result and a last success at or after the due time. Restore the
original time with the same command and check the next due time. Each time
change starts a fresh schedule, so the test reading stays in history while
the restored schedule awaits its first success.

The user GUI LaunchAgent `local.diskwear.capture` wakes at login and each
quarter hour, plus the corresponding minute offsets for a daily schedule.
Actual wake times can vary. After sleep or a shutdown only the latest due
slot can record a reading, at the actual capture time. Older slots become
gaps. With `config set collection.catchUp false`, a wake more than 15 minutes
late records a gap too. The default is true. One retry is allowed on the next
eligible wake before the following slot. A crash consumes an attempt. The app
checks for a committed reading before retrying. Restoring older history does
not rewind the host schedule.

### Status and recovery

Use `schedule status` or the app's collection indicator separately from SSD
health. Yellow means deliberately disabled, awaiting first success or awaiting
approval in System Settings → General → Login Items & Extensions. Green means
collecting or healthy waiting. Red identifies a missing job, ownership or
configuration conflict, required drive confirmation, failure, missed slot or overdue work. Operator results
are separate. An automatic success resolves missed or failed status.

The app checks the main executable's signature, bundle identity and location,
the startup file under `~/Library/LaunchAgents/`, and a private receipt for a
successful bootstrap and confirmed presence. A loaded label alone never
establishes ownership. Repair reapplies the saved configuration while keeping
due progress. A missing startup file with a loaded service requires signing
out and back in before repair or removal. An interrupted bootstrap can leave
an uncertain service. Retry repair to withdraw only the proven startup file,
then sign out and back in if requested. If interrupted registration names
a partial file whose ownership cannot be proven, preserve the file outside
LaunchAgents and retry the command. Restore the original trusted app if
it moved or changed. For lost or damaged evidence, restore matching
Schedule.json, Registration.json and startup files from a trusted system
backup and check again after login. Do not bypass a conflict with a second
job. Manual capture remains available. A busy result means another capture,
replacement or schedule change owns the lock.

### Notifications

Open the app to grant notification permission. Configure future alerts with
`config set notifications.KEY true` or `false`. Defaults are on for
`wear` changes after baseline, newly active `warning` bits or entry into failed
SMART, `media` error increases and the first `failure` in each episode.
Manual, operator and automatic failures have independent episodes ending on
success in the same mode. Defaults are off for `note`, `spare`, `device`,
`counter`, `anomaly` and `gap`. Multiple missed slots produce one notice per
wake. Delivery is claimed durably before submission. Permission refusal,
submission failure or interruption after the claim consumes the attempt.
Reopening, corrections, restoration and historical recomputation never resend.
If SQLite is unavailable, the latest failure in each mode stays in host
state until it can be reconciled. If both stores fail, the command returns 1.

## History, activity and exports

```sh
diskwear history --daily --from 2000-02-28 --until 2000-03-01
diskwear history --intervals --last 10 --series all --json
diskwear events --type warning --from 2000-01-01
diskwear wear --until 2000-12-31
diskwear export html --quarterly
diskwear export csv --intervals --output "$PRIVATE_REPORT_DIRECTORY"
diskwear export json
```

All four commands accept `--series ID|all`, `--from YYYY-MM-DD` and
`--until YYYY-MM-DD`. Omit either bound to leave that side open. Dates include
the entire final day in the reporting time zone, even across daylight saving.
An imported date stays a calendar label. Raw history selects observations by
instant and imports by end label. Intervals include overlapping spans with
their actual prior observation, even when it falls outside the filter.
History orders by end time or period start, then series and row ID. `--last N`
keeps the final N rows across that combined result. The queries accept `--json`.

Choose one of `--raw`, `--intervals`, `--daily`, `--weekly` (Monday start),
`--monthly`, `--quarterly` or `--yearly` for history and export. History and
JSON export default to raw. CSV and HTML default to intervals. JSON export
defaults to all series, including unbound imports. Other queries default to the
selected series, or all if none is selected. Events and raw JSON include host
failures once when the series option is omitted or set to all.

Each NVMe unit is 512,000 bytes. GB and TB use decimal powers. Measured GB/day
uses the exact write delta over elapsed seconds scaled to 86,400 seconds.
Exact calendar totals count only whole spans inside the query and period. A midnight
close can finish the previous period. **Unallocated** lists a crossing span
once at its closing period or last intersecting period, with its full delta.
Equal instants have no rate. **Partial**, **gap** and **unmeasured boundary** identify missing
coverage. **Unknown** means no eligible total. Legacy rates use inclusive days
and retain the saved results. **Overlap** means days shared by legacy spans
count once in the rate denominator.

**Estimated** marks calendar rows where an imported interval crosses a
period or filter boundary. Disk Wear spreads that interval’s delta evenly
over its inclusive calendar days. Each period receives the difference
between rounded cumulative shares at its boundaries. This preserves the
original total even when the units do not divide evenly. The rate divides
the imported units by the number of distinct covered days, including
whole intervals in the same period. Days without coverage stay unknown.
For timed readings that cross a period or filter boundary, Disk Wear splits
the write delta by elapsed time. For example, a reading at 23:55 followed by
another at 23:55 the next day normally assigns five minutes to the first
date and 23 hours 55 minutes to the second. The split uses actual elapsed
seconds across clock changes and missed nights. Rounded shares sum to the
recorded delta. A period with a split shows an estimated total and rate
over the covered time. There is no extrapolation beyond the latest reading.
The next capture fills in any remaining time up to that capture.

When a drive is linked, the bridge to its first capture has an exact counter
difference but no recorded start time. Disk Wear estimates it from the end
of the last imported day through the first capture. Each full local day gets
equal weight. The last day counts only up to the recorded time. The chart
shows this estimate as a separate dashed line. A calendar row containing
this estimate combines its share with any imported writes and complete live
intervals, dividing by their combined covered days. The measured rate remains
visible separately. With no positive time between those boundaries, the
interval retains the counter difference without inventing a rate.

The original interval and exact totals stay intact. JSON exposes the
estimated import subtotal as `estimatedImport`. CSV keeps the exact columns
and adds estimated import units, GB/day and covered days. The estimate
already includes any whole imported intervals in the period, so do not add
it to the legacy subtotal. JSON reports the separate linked share as
`estimatedBridge`. CSV includes estimated bridge units, GB/day and days.
In raw and interval reports the bridge units refer to the original delta.
JSON records only the crossing shares of timed readings in `estimatedLive`.
CSV adds the live shares and the combined calendar units and GB/day.
The original interval remains available in the closing row for inspection.
Its full delta is already represented by the shares and must not be added again.

Observed activity groups measured spans by closing time and weights by elapsed
duration. Midnight belongs to the preceding day. Legacy rates appear as separate
spans. In HTML, follow the orange marks to the event evidence below the table.
Keep reports private. Exports contain notes and may contain original import
cells. JSON includes provenance, telemetry, exact counters, revisions, events
and coverage. CSV protects spreadsheet formulas. HTML needs no network or scripts.
Files default to Exports. Specify an existing directory with `--output`.
Repeated names receive a suffix.

Filter events with `--type wear|warning|media|spare|gap|device|counter|note|anomaly|failure`.
Wear starts with the first observed percentage and marks decreases and skipped
levels. Changes to SMART verdicts and masks, media error increases and spare
drops use the preceding observed value. Corrections recompute the effective
timeline. Anomaly detection uses the series' original analysis zone and the full
history, independent of report filters. It requires 18–30 eligible elapsed hours
per closing day. Missed dates and spans through interruptions are excluded.
The defaults compare against at least 14 valid days in the preceding 30 days
and require a difference of at least 20 GB/day, strictly above twice the median
or below half of it. A zero median permits positive high deviations only.

Use `config set` with `anomaly.windowDays` (1–365), `anomaly.minimumDays`
(1 through the window), `anomaly.high` (above 1), `anomaly.low` (between 0 and 1)
and `anomaly.minimumGB` (nonnegative). Lower the minimum sample count before
shortening the window below it.

## One-time private transfer

The Swift package under `Tools/LegacyTransfer` depends on DiskWearCore. The
shipping products have no dependency on the package, spreadsheet files or
Alfred. No installation of Excel is required. Run this procedure from the
repository root in a private terminal. The reports contain original cells,
notes and bindings. Keep the reports outside the checkout and out of logs.

1. Run the synthetic tests above. Leave the workbook closed and unchanged.
2. Run `umask 077`, then `report=$(mktemp -d "${TMPDIR%/}/private-transfer.XXXXXX")`.
   Run `make -C diskwear transfer-preview >"$report/preview" 2>"$report/preview-errors"`.
   Stop on failure. Review the mapping, saved results and evidence privately.
3. Set `digest=$(awk '$1 == "SHA-256" { print $2 }' "$report/preview")`.
   Run `EXPECTED_DIGEST="$digest" make -C diskwear transfer >"$report/result" 2>"$report/errors"`.
   Only the exact current digest is accepted. Stop on any refusal. Inspect the
   private result and remove the temporary reports when finished.
4. Use `diskwear history --series all --json` privately to browse the unbound
   dates. The next capture pauses. Open the app to confirm a fresh observation.
   Link only when the observation is later in the original analysis time zone
   and its counter reaches the final endpoint. Starting a separate series keeps
   imported data available through `--series all`.

The utility reads the active Alfred preference pointer and the single enabled
Disk Wear workflow's home-relative Open File target. It reads known ZIP members
in place, with a 1 MiB output limit per member. It requires the tracker header,
Excel 1900 calendar, saved results and expected formula references. Dates stay
date-only even when the note contains local times. Explicit wear survives note
edits. Wear events distinguish imported crossing bounds and TB qualifiers
from the row-end counters used to compare observations.

A matching receipt makes a repeat a no-op, even after adding live readings.
Changed inputs, existing history or a different receipt stop the transfer.
Recovery verifies each row and the source digest before and after switching.
An initialized empty database gets a maintenance safety snapshot. See Backups
and recovery below for interruptions. There is no background synchronization.

The core correction API previews neighboring effective rows before applying a
reasoned edit or revert. Notes, measured instants, date labels and cumulative
write units are editable. Editing a shared boundary changes both adjacent
deltas. A stale preview or broken date, counter or linked sequence is refused.
Reverting appends a new revision. Original evidence remains available.

## Private state and troubleshooting

The runtime root is `~/Library/Application Support/DiskWear/`. It contains
`DiskWear.sqlite`, `Settings.json`, advisory locks, `Logs/events.jsonl`, and
`ManualFailure.json` during a failure episode. `Recovery.json` tracks active publications,
verified copies and replacement operations. `Logs.json` tracks rotation and error counts.
Directories are mode 0700 and files 0600. Keep these files outside
the repository and avoid changing them while Disk Wear is running. The window shows the
last manual failure time, cause and episode count even when SQLite is unavailable.
Reopening or focusing the window refreshes the evidence. The private device
fingerprint is derived from the model and serial. The serial is discarded after hashing.

The version 1 settings file starts with `device` and `smartctl` set to `auto` and
`catchUp` true. Automatic search checks `/opt/homebrew/bin/smartctl` then
`/usr/local/bin/smartctl`. For an alternate installation use its absolute executable
path. If root discovery lists multiple whole disks, inspect the candidates and set
`device` to the intended listed identifier. Repair invalid settings explicitly.
If busy, wait for the current capture to finish. Never delete lock files to clear a lock.
The process releases its lock on exit. A missing state lock, unsafe permissions, an
unsupported schema, incomplete probe evidence or a backwards clock stops collection.

## Backups and recovery

Run `diskwear backup` for a timestamped manual copy under `Backups/Manual`. Use
`--output DIRECTORY` for another existing destination. Each snapshot is built with
SQLite VACUUM INTO in memory, then written into a private reserved file on the
destination volume. Plan for memory proportional to the database and at least
twice its size in available storage. A collision gets a suffix. No output is overwritten.
The measurement database includes notes, device fingerprints and readings. Keep
backups private. Machine settings, operational state and scheduling stay on the host.

- `diskwear backup --list` and `diskwear backup --verify-all` check the current
  automatic and safety inventory plus completed default manual backups. Both
  continue after failures and return 1 when the inventory is incomplete.
- `diskwear verify` checks live history. `diskwear verify FILE` independently checks
  a standalone owner-only backup, including one from an earlier location.
  SQLite integrity, foreign keys, schema, series, counter order and active
  event evidence are checked.
  A new snapshot also has to match its source revision and counts. The default
  verification setting adds a canonical content comparison.
- `diskwear restore FILE --dry-run` compares the selected backup with local history.
  Review the series, revision, last observations and SHA-256. Repeat without
  `--dry-run` and type `yes` at the fresh terminal prompt to replace live history.
  A changed source or stale approval requires a fresh preview. An absent live
  database needs no safety copy. A restored series can retain the prior binding
  only when both series and device match. Otherwise confirm the next observation.
- `diskwear compact --dry-run` reports free pages. A confirmed compact verifies
  logical equality and reports both file sizes. With no free pages it does nothing.

The app supports schema 2 and upgrades schema 1 on normal startup or mutation.
Newer schemas are refused. Restore first saves existing history under
`Backups/Restore`. Compact, schema changes and transfer use `Backups/Maintenance`.
An existing database stays in place if the required safety copy fails.
Disk Wear records replacement intent before staging, switches atomically, reopens
and validates, and marks the operation committed before dropping rollback bytes.
Reopen the app normally after an interruption. An uncommitted switch rolls back
and committed cleanup resumes. If identities are uncertain, preserve both paths
named by the error. Reconnect the original volume or restore its original directory
before retrying. Avoid deleting partial files, recovery records or locks by name.
Queries, dry runs and declined confirmations leave pending work untouched.

## Maintenance and space

Use `diskwear config list`, `diskwear config get KEY` and
`diskwear config set KEY VALUE`. Query commands accept `--json`.

| Setting | Default and accepted values |
| --- | --- |
| `backup.enabled`, `backup.changedOnly`, `backup.verify` | Each defaults to `true`. Set to `false` to turn off. |
| `backup.frequency` | `daily` or `weekly` with Monday as the first day |
| `backup.location` | `Backups` or an existing absolute directory. A private DiskWear subdirectory is created there. |
| `backup.retention.daily`, `.weekly`, `.monthly`, `.restore`, `.maintenance` | 7, 4, 12, 3 and 2 respectively. Each accepts 1 through 365. |
| `storage.warningMiB`, `storage.temporaryHours` | 250 and 24. Use positive integers or `off` for the warning. |
| `logging.level` | `info`, `warning`, `error`, `debug` or `trace`. Verbose levels revert after 24 hours. Use `--duration 2h` for example, from 1 through 168 hours. |
| `logging.days`, `logging.fileMiB`, `logging.totalMiB` | 30, 2 and 20. Positive integers with total at least twice the file size. |

On startup and after database changes Disk Wear saves at most one automatic copy
per local period in Automatic. It skips unchanged history by default. Failed attempts
wait at least an hour before an eligible retry. A disconnected automatic destination
leaves local collection and safety copies available. Resolve an outstanding publication
before changing locations. A previous root stays unmanaged.

Retention keeps the union of the newest verified automatic copy in each retained
day, week and month. Safety copies rotate separately. Shortening a limit applies
on successful rotation or explicit cleanup. `diskwear backup --prune --dry-run`
shows backup paths, exclusions, sizes and reasons. `diskwear cleanup --dry-run`
also considers expired logs and abandoned registered output staging. Repeat
without `--dry-run` for a fresh preview and terminal confirmation. Manual backups,
completed exports and diagnostic archives are never pruned. At most 32 user output
partials can be outstanding. Resolve blocked cleanup before resuming rotation.

`diskwear storage` reports unique allocated bytes for history, operational files,
logs, staging and active managed backups, including relocated storage. Unavailable
volumes make the total a lower bound. Warnings at 90% and 100% cause no deletions.

## Diagnostics

`diskwear doctor [--verbose]` reports discovery, SMART access, identity, database,
space, permissions, backups and schedule separately. `diskwear logs` accepts
`--last N`, `--level LEVEL`, `--component NAME`, inclusive local date bounds
`--from YYYY-MM-DD` and `--until YYYY-MM-DD`, and `--follow` until Control-C.
Logs use UTC JSON Lines and rotate to gzip. Repeated errors are counted for five
minutes and summarized on the next eligible write. Failure evidence is separate
from the rotating logs.

`diskwear diagnostics export [--output DIRECTORY]` writes a verified ZIP under
Exports by default. It includes recent allowlisted logs, safe maintenance settings,
version, database statistics and doctor results. Raw child output, user notes,
configured paths, serials and private device identifiers are excluded.

[Implementation plan](docs/diskwear_implementation_plan.md)
