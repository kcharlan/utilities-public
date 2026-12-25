# Disk Wear capture audit

## Assumptions and standards

References use the 0.1.1 source under `diskwear/Sources`. The Swift app and CLI
share a local SQLite store. A single user can initiate manual or operator
captures while a LaunchAgent wakes. Expect one writer, a small number of
startup stores and years of daily history. Keep the capture lock, bounded
child processes, existing JSON fields, and explicit approval of hardware
identity. Reject ambiguous evidence. A successful test must persist a reading
for the intended series and advance exactly one due slot.

## Findings

### 1. Correctness — startup disk rejected

**High severity · Small effort · Medium risk.** In
`DiskWearCore/Discovery.swift:71–112`, the parent guard reads only Whole.
The info plist supplies WholeDisk. Every capture path can fail before SMART.
Decode both spellings, reject contradictions and retain the internal,
physical, size and APFS ancestry checks. Exercise the same chain in
`DiskWearCore/Harness.swift:10–13`, which previously bypassed discovery.
Verify that the single parent resolves, while virtual, conflicting, missing
and ambiguous parents fail.

### 2. Correctness — stale import eligibility

**High severity · Small effort · Medium risk.** In
`DiskWearCore/Capture.swift:209–218,261–265`, a matching fingerprint and
nondecreasing counter reuse the first decision even after the date or counter
becomes eligible. Compare current link eligibility before reuse. Verify that
the newly compatible reading can link and an obsolete approval cannot.

### 3. Robustness — blocked job looks ready

**High severity · Small effort · Medium risk.** In
`DiskWearCore/Schedule.swift:247–264`, a job awaiting hardware confirmation
can look ready until its first attempt, then show a generic failure.
Check pending and unbound state before reporting readiness. Preserve
registration errors and distinguish a blocked attempt from a successful
retry. In `DiskWearCLI/CLI.swift:91–102`, offer explicit confirmation for
compatible imports. Require a fresh probe and reject absent decisions,
changed hardware or falling counters. Never infer identity from the dates.

### 4. Diagnostics — wrong failure stage

**Medium severity · Small effort · Low risk.** Metadata guards in
`DiskWearCore/Discovery.swift:89–112` omit the tool that
`DiskWearCore/Evidence.swift:64–68` uses to classify failures.
`DiskWearCore/Diagnostics.swift:75–89` reports SMART unavailable even
when it never ran. Tag metadata errors, report the skipped check, and
use readable labels in the overview, activity and schedule views. Verify
that the stored cause remains machine readable and the UI identifies
the failed startup disk check.

### 5. Correctness — inconsistent clocks while traveling

**Medium severity · Small effort · Low risk.** In
`DiskWearApp/ScheduleIndicator.swift:34–39`, the popover labels the saved
zone but formats the due date in the current zone.
`DiskWearCLI/Jobs.swift:44` displays the operator result in UTC. Use one
schedule clock for both views. Check a UTC timestamp that crosses a local
day boundary and retain the original JSON value.

## Implementation and verification order

1. Exercise discovery and failure classification with synthetic APFS and NVMe responses.
2. Test the import transition, CLI confirmation and schedule status against temporary databases.
3. Run `make -C diskwear test` for all categories and inspect the native snapshots.
4. For an authorized timer check, use the README procedure. Restore the original
   cadence even if the check fails. Keep test readings in the history.
