#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)tripwire-snapshot-test.XXXXXX")
outside=$(mktemp -d /tmp/tripwire-snapshot-outside.XXXXXX)
trap 'rm -r -- "$scratch" "$outside"' EXIT
mkdir "$scratch/bin"
cat > "$scratch/bin/swift" <<'SCRIPT'
#!/bin/sh
touch "$TRIPWIRE_TEST_MARKER"
exit 42
SCRIPT
chmod +x "$scratch/bin/swift"
export TRIPWIRE_TEST_MARKER="$scratch/swift-called"
if env -u TMPDIR -u TRIPWIRE_HARNESS_ROOT PATH="$scratch/bin:$PATH" "$root/Tests/Snapshots/build.sh" > "$scratch/default.log" 2>&1; then
  echo 'FAIL: fake default build unexpectedly succeeded' >&2; exit 1
fi
if [ ! -f "$TRIPWIRE_TEST_MARKER" ]; then echo 'FAIL: default root rejected before build' >&2; exit 1; fi
if TRIPWIRE_HARNESS_ROOT="$outside" "$root/Tests/Snapshots/build.sh" > "$scratch/outside.log" 2>&1; then
  echo 'FAIL: accepted snapshot root outside the OS temporary directory' >&2; exit 1
fi
if [ -n "$(ls -A "$outside")" ]; then echo 'FAIL: wrote outside the OS temporary directory' >&2; exit 1; fi
if TRIPWIRE_HARNESS_ROOT="$scratch" PATH="$scratch/bin:$PATH" "$root/Tests/Snapshots/build.sh" > "$scratch/failure.log" 2>&1; then
  echo 'FAIL: fake build unexpectedly succeeded' >&2; exit 1
fi
if compgen -G "$scratch/tripwire-snapshots.*" > /dev/null; then
  echo 'FAIL: failed snapshot build left scratch behind' >&2; exit 1
fi
echo 'Snapshot root and failure cleanup checks passed'
