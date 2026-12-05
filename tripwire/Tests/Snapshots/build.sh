#!/bin/zsh
set -euo pipefail
# Port: telltale/Tests/Snapshots/build.sh. Render maintained Tripwire sources with synthetic state.
project_dir="$(cd -- "$(dirname -- "$0")/../.." && pwd)"
root="${TRIPWIRE_HARNESS_ROOT:-${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}}"
[[ -d "$root" ]] || { print -u2 -- "TRIPWIRE_HARNESS_ROOT is not a directory: $root"; exit 2; }
root="$(cd -- "$root" && pwd -P)"
temporary_root="$(cd -- "$(getconf DARWIN_USER_TEMP_DIR)" && pwd -P)"
case "$root" in "$temporary_root"|"$temporary_root"/*) ;; *) print -u2 'Snapshot root must be in the OS temporary directory'; exit 2 ;; esac
snapshot_home="$(mktemp -d "${root%/}/tripwire-snapshots.XXXXXX")"
trap 'code=$?; if (( code != 0 )); then rm -r -- "$snapshot_home"; fi' EXIT
chmod 700 "$snapshot_home"
package_dir="$snapshot_home/package"
mkdir -p "$package_dir/Sources/TripwireCore" "$package_dir/Sources/Snapshots" "$snapshot_home/tmp"
cp -R "$project_dir/Sources/TripwireCore/." "$package_dir/Sources/TripwireCore/"
for source in "$project_dir"/Sources/Tripwire/*.swift; do
  case "${source:t}" in TripwireMain.swift|AppDelegate.swift|ApplicationMenu.swift) continue ;; esac
  cp "$source" "$package_dir/Sources/Snapshots/"
done
if rg -n '^import ' "$package_dir/Sources" | rg -v 'import (Foundation|AppKit|SwiftUI|Observation|UniformTypeIdentifiers|Darwin|SQLite3|CryptoKit|WebKit|ServiceManagement|UserNotifications|TripwireCore)$'; then
  print -u2 'Unsupported import in maintained snapshot sources'; exit 1
fi
cp "$project_dir/Tests/Snapshots/Snapshots.swift" "$project_dir/Tests/Snapshots/SyntheticPages.swift" "$package_dir/Sources/Snapshots/"
cat > "$package_dir/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Snapshots", platforms: [.macOS("27.0")], targets: [.target(name: "TripwireCore"), .executableTarget(name: "Snapshots", dependencies: ["TripwireCore"])], swiftLanguageModes: [.v6])
SWIFT
TMPDIR="$snapshot_home/tmp" swift build --package-path "$package_dir" -c release --product Snapshots -Xswiftc -warnings-as-errors
binary_dir="$(TMPDIR="$snapshot_home/tmp" swift build --package-path "$package_dir" -c release --show-bin-path)"
"$binary_dir/Snapshots" "$snapshot_home"
trap - EXIT
print -r -- "Snapshot executable: $binary_dir/Snapshots"
print -r -- "Private snapshots: $snapshot_home"
print -r -- "Remove with: rm -r -- ${(q)snapshot_home}"
