#!/bin/bash
set -euo pipefail
# Port: telltale/Tests/ReleaseChecks/check_harnesses.sh; snapshot-only synthetic harness.
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)tripwire-harnesses.XXXXXX")
chmod 700 "$scratch"
trap 'code=$?; if [ "$code" != 0 ]; then tail -20 "$scratch"/*.log 2>/dev/null || true; fi; rm -r -- "${scratch:?}" || { [ "$code" -ne 0 ] || code=1; }; exit "$code"' EXIT
cd "$root"
export TRIPWIRE_HARNESS_ROOT="$scratch"
(umask 022; make snapshots) > "$scratch/snapshots.log" 2>&1
grep -E '\.png |^Validated|^Snapshot executable|^Private snapshots' "$scratch/snapshots.log"
binary=$(sed -n 's/^Snapshot executable: //p' "$scratch/snapshots.log")
[ -x "$binary" ]
case "$binary" in "$scratch"/*|"$(cd "$scratch" && pwd -P)"/*) ;; *) echo "FAIL: snapshot build outside scratch"; exit 1 ;; esac
echo 'Synthetic snapshot harness checks passed'
