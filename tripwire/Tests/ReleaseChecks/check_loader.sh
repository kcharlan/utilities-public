#!/bin/bash
set -euo pipefail
project_dir=$(cd "$(dirname "$0")/../.." && pwd -P)
source "$project_dir/Tests/LoaderChecks/probe_paths.sh"
real_home=$HOME
scratch=$(mktemp -d /tmp/tripwire-loader.XXXXXX)
scratch=$(cd "$scratch" && pwd -P)
trap 'status=$?; rm -r -- "$scratch" || status=1; exit "$status"' EXIT
mkdir -p "$scratch/package/Sources/TripwireCore" "$scratch/package/Sources/Loader" "$scratch/home" "$scratch/tmp" "$scratch/protected" "$scratch/Loader.app/Contents/MacOS"
cp -R "$project_dir/Sources/TripwireCore/." "$scratch/package/Sources/TripwireCore/"
for source in "$project_dir"/Sources/Tripwire/*.swift; do
  case "${source##*/}" in TripwireMain.swift|AppDelegate.swift|ApplicationMenu.swift) continue ;; esac
  cp "$source" "$scratch/package/Sources/Loader/"
done
cp "$project_dir/Tests/LoaderChecks/main.swift" "$scratch/package/Sources/Loader/"
cat > "$scratch/package/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Loader", platforms: [.macOS("27.0")], targets: [.target(name: "TripwireCore"), .executableTarget(name: "Loader", dependencies: ["TripwireCore"])], swiftLanguageModes: [.v6])
SWIFT
HOME="$scratch/home" TMPDIR="$scratch/tmp" swift build --package-path "$scratch/package" -Xswiftc -warnings-as-errors
binary=$(HOME="$scratch/home" TMPDIR="$scratch/tmp" swift build --package-path "$scratch/package" --show-bin-path)
cp "$binary/Loader" "$scratch/Loader.app/Contents/MacOS/Loader"
cat > "$scratch/Loader.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Loader</string><key>CFBundleIdentifier</key><string>com.example.tripwire.loader-check</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
profile="$project_dir/Tests/LoaderChecks/sandbox.sb"
/usr/bin/sandbox-exec -D "SCRATCH=$scratch" -D "PROTECTED=$scratch/protected" -f "$profile" /usr/bin/touch "$scratch/allowed-probe"
if /usr/bin/sandbox-exec -D "SCRATCH=$scratch" -D "PROTECTED=$scratch/protected" -f "$profile" /usr/bin/touch "$scratch/protected/probe" 2>/dev/null; then
  echo 'Sandbox failed to deny protected write' >&2; exit 1
fi
snapshot() {
  for base in "$real_home/Library/WebKit/com.example.tripwire.loader-check" "$real_home/Library/Caches/com.example.tripwire.loader-check" "$real_home/Library/HTTPStorages/com.example.tripwire.loader-check"; do
    printf '%s\n' "${base#"$real_home/"}"
    if ! probe_path_is_safe "$base"; then
      echo 'Loader metadata path contains a symlink' >&2
      return 1
    fi
    if [ -e "$base" ]; then
      (cd "$base" && find . -exec stat -f '%N %m %c %z %p' {} \; | LC_ALL=C sort)
    fi
  done
}
snapshot > "$scratch/before"
status=0
/usr/bin/sandbox-exec -D "SCRATCH=$scratch" -D "PROTECTED=$scratch/protected" -f "$profile" env HOME="$scratch/home" TMPDIR="$scratch/tmp" "$scratch/Loader.app/Contents/MacOS/Loader" "$@" || status=$?
snapshot > "$scratch/after"
cmp "$scratch/before" "$scratch/after" || status=1
exit "$status"
