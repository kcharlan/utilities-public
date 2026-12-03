#!/bin/bash
set -euo pipefail
# Port: telltale/Tests/ReleaseChecks/check_bundle.sh (itself an Anker and Brew Version port).
# Adaptation: Tripwire identity and no fonts or installer assertions.
# Fake signing commands exist ONLY in this private test PATH;
# these are structural tests, never evidence of a trusted real signature.
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/tripwire-bundle.XXXXXX")
chmod 700 "$scratch"
trap 'code=$?; if [ "$code" != 0 ]; then tail -20 "$scratch"/*.log 2>/dev/null || true; fi; rm -r -- "${scratch:?}" || { [ "$code" -ne 0 ] || code=1; }; exit "$code"' EXIT
mkdir -p "$scratch/project" "$scratch/tools" "$scratch/bin" "$scratch/home" "$scratch/tmp"
# Ruling R28: SwiftPM's per-package lock files and every other temporary file of this run stay in
# the scratch, which the trap removes.
export TMPDIR="$scratch/tmp"
for item in Package.swift Makefile Sources Resources tools Tests; do cp -Rp "$root/$item" "$scratch/project/"; done
cp "$root/../tools/check_no_temp_leaks.sh" "$scratch/tools/"
cat > "$scratch/bin/security" <<'MOCK'
#!/bin/bash
[ "${SYNTHETIC_SECURITY_FAILURE:-0}" = 0 ] || exit 89
[ "$*" = 'find-identity -p codesigning' ] || exit 90
[ "${SYNTHETIC_NO_IDENTITY:-0}" = 0 ] || exit 0
cat <<'IDENTITIES'
Policy: Code Signing
  Matching identities
  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "CodexBar Local" (CSSMERR_TP_NOT_TRUSTED)
  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Custom $ ` Identity"
  3) CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC "CodexBar Local Extra"
     3 identities found
IDENTITIES
if [ "${SYNTHETIC_AMBIGUOUS:-0}" = 1 ]; then
 printf '  4) DDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDDD "CodexBar Local"\n'
fi
printf '  Valid identities only\n'
if [ "${SYNTHETIC_TRUSTED:-0}" = 1 ]; then
 printf '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "CodexBar Local"\n     1 valid identities found\n'
else
 printf '     0 valid identities found\n'
fi
MOCK
cat > "$scratch/bin/codesign" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" >> "$SYNTHETIC_SIGN_LOG"
if [[ "$*" = *--sign* ]]; then
 [[ "$*" = *'--sign AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA --timestamp=none'* ]] || exit 91
fi
MOCK
chmod 700 "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" SYNTHETIC_SIGN_LOG="$scratch/sign.log"
cd "$scratch/project"
if SYNTHETIC_NO_IDENTITY=1 make release > "$scratch/missing.log" 2>&1; then echo 'FAIL: missing identity accepted'; exit 1; fi
rg -q 'SIGN_IDENTITY' "$scratch/missing.log"
[ ! -d .build ]
# Resolver boundary cases catch valid-only filtering, partial matches, ambiguity,
# command failure, shell interpolation and unsupported ad-hoc selection.
[ "$(tools/resolve_signing_identity.sh 'CodexBar Local')" = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA ]
[ "$(SYNTHETIC_TRUSTED=1 tools/resolve_signing_identity.sh 'CodexBar Local')" = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA ]
[ "$(tools/resolve_signing_identity.sh 'Custom $ ` Identity')" = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB ]
[ "$(tools/resolve_signing_identity.sh bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb)" = BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB ]
for selection in 'CodexBar' 'Local' 'AAAAAAAA' '-' ''; do
 if tools/resolve_signing_identity.sh "$selection" > "$scratch/rejected.log" 2>&1; then echo 'FAIL: invalid selection accepted'; exit 1; fi
done
if SYNTHETIC_AMBIGUOUS=1 tools/resolve_signing_identity.sh 'CodexBar Local' > "$scratch/ambiguous.log" 2>&1; then echo 'FAIL: ambiguous identity accepted'; exit 1; fi
if SYNTHETIC_SECURITY_FAILURE=1 tools/resolve_signing_identity.sh 'CodexBar Local' > "$scratch/security-failure.log" 2>&1; then echo 'FAIL: security failure accepted'; exit 1; fi
for mode in SYNTHETIC_NO_IDENTITY SYNTHETIC_AMBIGUOUS SYNTHETIC_SECURITY_FAILURE; do
 if env "$mode=1" make release > "$scratch/pre-build.log" 2>&1; then echo 'FAIL: invalid release preflight accepted'; exit 1; fi
 [ ! -d .build ]
done
# Make command-line variables require $$ for a literal dollar.
make signing-preflight SIGN_IDENTITY='Custom $$ ` Identity' > "$scratch/custom.log" 2>&1
make release > "$scratch/release.log" 2>&1
# Ruling R28: the release build's SwiftPM files went to a removed run directory under .build/tmp/,
# not to the caller's TMPDIR.
[ -z "$(ls -A .build/tmp)" ] || { echo 'FAIL: release left .build/tmp entries'; ls -A .build/tmp; exit 1; }
[ -z "$(ls -A "$TMPDIR")" ] || { echo 'FAIL: release wrote to the caller TMPDIR'; ls -A "$TMPDIR"; exit 1; }
app='build/release/Tripwire.app'
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app/Contents/Info.plist")" = 'Tripwire' ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$app/Contents/Info.plist")" = 'Tripwire' ]
exe="$app/Contents/MacOS/Tripwire"
vtool -show-build "$exe" | rg -q '\bminos 27\.0\b'
[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")" = '27.0' ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = 'local.utilities.tripwire' ]
# Keep an open reader of the prior executable: release must replace, not truncate.
printf 'synthetic prior executable\n' > "$scratch/prior"
rm -- "${exe:?}"; cp "$scratch/prior" "$exe"; chmod 755 "$exe"
printf 'stale\n' > "$app/Contents/Resources/synthetic-stale.txt"
exec 9< "$exe"
old_inode=$(stat -f %i "$exe")
make release >> "$scratch/release.log" 2>&1
[ ! -e "$app/Contents/Resources/synthetic-stale.txt" ]
[ "$(stat -f %i "$exe")" != "$old_inode" ]
cat <&9 > "$scratch/held"; cmp "$scratch/prior" "$scratch/held"; exec 9<&-
[ "$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$app/Contents/Info.plist")" = false ]
rg -q -- '--force --sign AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA --timestamp=none' "$SYNTHETIC_SIGN_LOG"
rg -q -- '--verify --strict' "$SYNTHETIC_SIGN_LOG"
echo 'bundle structural checks passed (synthetic signing only)'
