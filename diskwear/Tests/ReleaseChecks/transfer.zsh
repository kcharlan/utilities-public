#!/bin/zsh
set -euo pipefail
umask 077
root=$(mktemp -d "${TMPDIR%/}/diskwear-boundary.XXXXXX")
trap 'rm -rf -- "$root"' EXIT
mkdir "$root/fake"
cat > "$root/fake/security" <<'SH'
#!/bin/zsh
echo 'Matching identities'
echo '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Synthetic Signing"'
echo '  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Synthetic Signing"'
echo 'Valid identities only'
SH
chmod +x "$root/fake/security"
for selection in "Synthetic Signing" "Absent"; do
  if PATH="$root/fake:$PATH" bash Packaging/resolve_signing_identity.sh "$selection" 2>"$root/error"; then
    echo "Accepted ambiguous or absent signing identity." >&2; exit 1
  fi
  grep -q 'missing or ambiguous' "$root/error"
done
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
cp -R Package.swift Sources Tests Resources "$root/"
cp -R Packaging "$root/"
cd "$root"
export TMPDIR="$root/"
[[ ! -e Tools ]] || exit 1
swift build -c release -Xswiftc -warnings-as-errors
zsh Packaging/package.zsh "$root/synthetic" - synthetic
touch "$root/synthetic/LegacyTransfer"
if zsh Packaging/inventory.zsh "$root/synthetic" synthetic >/dev/null 2>&1; then
  echo "Accepted foreign release content." >&2; exit 1
fi
[[ -x .build/release/diskwear && -x .build/release/DiskWearApp ]] || exit 1
if find .build/release/ -iname '*LegacyTransfer*' | grep .; then exit 1; fi
echo 'Independent products built without transfer sources.'
