#!/bin/bash
set -euo pipefail
project_dir=$(cd "$(dirname "$0")/../.." && pwd -P)
source "$project_dir/Tests/LoaderChecks/probe_paths.sh"
scratch=$(mktemp -d /tmp/tripwire-probe.XXXXXX)
trap 'test_status=$?; rm -r -- "$scratch" || test_status=1; exit "$test_status"' EXIT
scratch=$(cd "$scratch" && pwd -P)
mkdir -p "$scratch/home/Library/WebKit/bundle" "$scratch/outside"
mkdir -p "$scratch/home/Library/Path With Spaces/bundle"
probe_path_is_safe "$scratch/home/Library/WebKit/bundle"
probe_path_is_safe "$scratch/home/Library/Path With Spaces/bundle"
ln -s "$scratch/outside" "$scratch/home/Library/Path With Spaces/linked"
if probe_path_is_safe "$scratch/home/Library/Path With Spaces/linked/child"; then echo 'Accepted symlink in path with spaces' >&2; exit 1; fi
ln -s "$scratch/outside" "$scratch/home/Library/WebKit/linked"
if probe_path_is_safe "$scratch/home/Library/WebKit/linked"; then echo 'Accepted symlinked bundle' >&2; exit 1; fi
ln -s "$scratch/outside" "$scratch/home/Library/linked-parent"
if probe_path_is_safe "$scratch/home/Library/linked-parent/bundle"; then echo 'Accepted symlinked parent' >&2; exit 1; fi
ln -s "$scratch/missing" "$scratch/home/Library/WebKit/dangling"
if probe_path_is_safe "$scratch/home/Library/WebKit/dangling"; then echo 'Accepted dangling symlink' >&2; exit 1; fi
newline_dir="$scratch/home/"$'synthetic\npath'
mkdir -p "$newline_dir"
ln -s "$scratch/outside" "$newline_dir/linked"
if probe_path_is_safe "$newline_dir/linked/child"; then echo 'Accepted newline path with symlink' >&2; exit 1; fi
echo 'Loader probe path checks passed'
