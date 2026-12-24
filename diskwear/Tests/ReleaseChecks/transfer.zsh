#!/bin/zsh
set -euo pipefail
umask 077
root=$(mktemp -d "${TMPDIR%/}/diskwear-boundary.XXXXXX")
trap 'rm -rf -- "$root"' EXIT
swift package dump-package | jq -e '
  (.dependencies|length) == 0 and
  ([.targets[].name] | index("LegacyTransfer")) == null' >/dev/null
(
  cd Tools/LegacyTransfer
  TMPDIR="$root" swift package dump-package | jq -e '
    (.dependencies | length) == 1 and
    (.targets[] | select(.name == "LegacyTransfer").dependencies | length) == 1 and
    (.targets[] | select(.name == "LegacyTransfer").dependencies[0].product[0]) == "DiskWearCore"' >/dev/null
)
cp -R Package.swift Sources Tests "$root/"
cd "$root"
export TMPDIR="$root/"
[[ ! -e Tools ]] || exit 1
swift build -c release -Xswiftc -warnings-as-errors
[[ -x .build/release/diskwear && -x .build/release/DiskWearApp ]] || exit 1
if find .build/release/ -iname '*LegacyTransfer*' | grep .; then exit 1; fi
echo 'Independent products built without transfer sources.'
