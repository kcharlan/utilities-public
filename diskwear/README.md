# Disk Wear

Disk Wear records local NVMe SSD health and cumulative write counters on macOS 27 or later.
Build with a Swift 6 toolchain and the macOS SDK. The app and CLI use system SQLite.
Live inspection also needs smartctl from smartmontools (for example, `brew install smartmontools`).
Probes run as the current user. No network or administrator prompt is involved.

## Build and test

From the repository root run `make -C diskwear build` and `make -C diskwear test`.
The suite uses synthetic disk metadata and SMART responses, temporary private homes,
real SQLite, bounded child processes and debug CLI and app subprocesses.
The shared temporary-file checker wraps each target. `make -C diskwear release`
builds optimized SwiftPM executables with test injection excluded.

## Usage

Use the binaries under `diskwear/.build/debug/` after a debug build.

- `diskwear` or `diskwear status [--json]` probes without creating or updating history.
  JSON reports counters as decimal strings. One NVMe data unit represents 512,000 bytes.
- `diskwear capture [--note TEXT]` records one manual reading. Quote the note for your shell.
- `diskwear --version`, `diskwear --help`, `diskwear status --help` and
  `diskwear capture --help` work without disk access.
- `DiskWearApp` opens the capture window. Opening it never records a reading.
  `DiskWearApp --capture` uses the same manual collector without a window.

Exit codes are 0 for success, 1 for operational errors or a pending decision and 2 for usage.
The first unambiguous capture starts a series. A changed drive or decreased counter pauses
collection. Review the pending fingerprint, time and counter in the window, then confirm to probe again and record the
fresh reading. Cancel leaves the decision pending. Returning drives resume their latest
series when time and writes allow. A reset starts a separate series.

## Private state and troubleshooting

The runtime root is `~/Library/Application Support/DiskWear/`. It contains
`DiskWear.sqlite`, `Settings.json`, advisory locks, `Logs/events.jsonl`, and
`ManualFailure.json` during a failure episode. Backups, Exports and staging are reserved
for later operations. Directories are mode 0700 and files 0600. Keep these files outside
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

[Implementation plan](docs/diskwear_implementation_plan.md)

The plan also describes later recovery, transfer, reporting, scheduling and interface work.
