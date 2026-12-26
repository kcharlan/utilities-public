#!/bin/bash
set -euo pipefail
# Port: telltale/Tests/ReleaseChecks/check_bundle.sh; Tripwire identity, without font fixtures.
# Added: the app icon and its property-list key in the release bundle.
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
if [ "$#" -gt 3 ] && [ "$1" = --verify ]; then
 [ "$#" = 5 ] && [ "$2" = --strict ] && [ "$3" = -R ] &&
  [ "$4" = '=identifier "local.utilities.tripwire" and certificate leaf = H"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"' ] || {
  echo 'FAIL: codesign requires the exact literal =identifier/certificate requirement argument' >&2; exit 94;
 }
fi
if [[ "$*" = *--sign* ]]; then
 [[ "$*" = *'--sign AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA --timestamp=none'* ]] || exit 91
fi
if [[ "$*" = *--verify* && "${!#}" = "$TRIPWIRE_APPS_DIR/Tripwire.app" && -e "$TRIPWIRE_TEST_FAILURE" && -e "$TRIPWIRE_TEST_ACTIVATED" ]]; then
 rm -- "${TRIPWIRE_TEST_FAILURE:?}" "${TRIPWIRE_TEST_ACTIVATED:?}"; exit 92
fi
if [[ "$*" = *--verify* && "${!#}" = "$TRIPWIRE_APPS_DIR/Tripwire.app" && "${SYNTHETIC_FAIL_POST_ACTIVATION:-0}" = 1 && -e "$TRIPWIRE_TEST_ACTIVATED" ]]; then exit 92; fi
MOCK
cat > "$scratch/bin/pgrep" <<'MOCK'
#!/bin/bash
exit "${SYNTHETIC_RUNNING:-1}"
MOCK
cat > "$scratch/bin/mv" <<'MOCK'
#!/bin/bash
if [[ "${SYNTHETIC_FAIL_STAGE_MOVE:-0}" = 1 && "$1" = *'.tripwire-stage-'*'/Tripwire.app' ]]; then exit 91; fi
if [[ "${SYNTHETIC_FAIL_REJECT_MOVE:-0}" = 1 && "${!#}" = *'/rejected-app' ]]; then exit 91; fi
if [[ "${SYNTHETIC_FAIL_RESTORE_MOVE:-0}" = 1 && "$1" = *'/displaced-app' ]]; then exit 91; fi
/bin/mv "$@" || exit
if [[ "$1" = *'.tripwire-stage-'*'/Tripwire.app' && "${!#}" = "$TRIPWIRE_APPS_DIR/Tripwire.app" ]]; then
 touch "$TRIPWIRE_TEST_ACTIVATED"
fi
if [ "${!#}" = "$TRIPWIRE_APPS_DIR/Tripwire.app" ] && [ -e "$TRIPWIRE_TEST_CORRUPT" ]; then
 rm -- "${TRIPWIRE_TEST_CORRUPT:?}"
 /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier synthetic.invalid' "${!#}/Contents/Info.plist"
fi
MOCK
chmod 700 "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" SYNTHETIC_SIGN_LOG="$scratch/sign.log"
export TRIPWIRE_APPS_DIR="$scratch/home/Applications" TRIPWIRE_BACKUP_DIR="$scratch/backups" TRIPWIRE_TEST_FAILURE="$scratch/fail-activation"
export TRIPWIRE_TEST_CORRUPT="$scratch/corrupt-activation"
export TRIPWIRE_TEST_ACTIVATED="$scratch/activated"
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
 if env "$mode=1" tools/install.sh absent.app > "$scratch/pre-install.log" 2>&1; then echo 'FAIL: invalid install preflight accepted'; exit 1; fi
 # Prove rejection came from the resolver, not from the absent source bundle.
 case "$mode" in
  SYNTHETIC_SECURITY_FAILURE) rg -q '^Cannot query code-signing identities;' "$scratch/pre-install.log" ;;
  *) rg -q '^Signing identity missing or ambiguous\.' "$scratch/pre-install.log" ;;
 esac
 [ ! -e "$TRIPWIRE_APPS_DIR" ]
 [ ! -e "$TRIPWIRE_BACKUP_DIR" ]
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
[ "$(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$app/Contents/Info.plist")" = false ]
# The bundle carries the tracked icon under the name its property list declares.
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$app/Contents/Info.plist")" = 'AppIcon' ]
cmp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
/usr/bin/plutil -extract NSAppTransportSecurity json -o - "$app/Contents/Info.plist" |
 jq -e '. == {"NSAllowsArbitraryLoadsInWebContent": true}' >/dev/null
# Keep an open reader of the prior executable: release must replace, not truncate.
printf 'synthetic prior executable\n' > "$scratch/prior"
rm -- "${exe:?}"; cp "$scratch/prior" "$exe"; chmod 755 "$exe"
printf 'stale\n' > "$app/Contents/Resources/synthetic-stale.txt"
exec 9< "$exe"
old_inode=$(stat -f %i "$exe")
make release >> "$scratch/release.log" 2>&1
[ ! -e "$app/Contents/Resources/synthetic-stale.txt" ]
cmp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
[ "$(stat -f %i "$exe")" != "$old_inode" ]
cat <&9 > "$scratch/held"; cmp "$scratch/prior" "$scratch/held"; exec 9<&-
# A string with the same printed value must not satisfy the boolean contract.
cp -Rp "$app" "$scratch/string-activation.app"
/usr/bin/plutil -replace LSUIElement -string false "$scratch/string-activation.app/Contents/Info.plist"
if tools/install.sh "$scratch/string-activation.app" > "$scratch/string-activation.log" 2>&1; then echo "FAIL: string activation accepted"; exit 1; fi
[ ! -e "$TRIPWIRE_APPS_DIR" ]
[ ! -e "$TRIPWIRE_BACKUP_DIR" ]
# Successful activation, failed activation recovery, and notice preserve old readers.
if tools/install.sh "$app" > "$scratch/direct.log" 2>&1; then echo 'FAIL: direct bundle installation accepted'; exit 1; fi
rg -q 'Use node tools/deploy_tripwire.mjs' "$scratch/direct.log"
[ ! -e "$TRIPWIRE_APPS_DIR" ]
[ ! -e "$TRIPWIRE_BACKUP_DIR" ]
export TRIPWIRE_TRANSACTION_BACKUP="$scratch/transaction"
mkdir "$TRIPWIRE_TRANSACTION_BACKUP"
printf '{}\n' > "$TRIPWIRE_TRANSACTION_BACKUP/state.json"
# A leftover transaction directory must not turn this helper back into a CLI.
if tools/install.sh "$app" > "$scratch/replay.log" 2>&1; then echo 'FAIL: standalone backup replay accepted'; exit 1; fi
rg -q 'Use node tools/deploy_tripwire.mjs' "$scratch/replay.log"
[ ! -e "$TRIPWIRE_APPS_DIR" ]
cat > "$scratch/bin/activate" <<'SH'
#!/bin/bash
source tools/install.sh "$1"
SH
chmod 755 "$scratch/bin/activate"
"$scratch/bin/activate" "$app" > "$scratch/install.log"
if [ -e "$TRIPWIRE_TEST_ACTIVATED" ] || [ -L "$TRIPWIRE_TEST_ACTIVATED" ]; then rm -- "${TRIPWIRE_TEST_ACTIVATED:?}"; fi
installed="$TRIPWIRE_APPS_DIR/Tripwire.app"
printf 'prior installed executable\n' > "$scratch/installed-prior"
installed_exe="$installed/Contents/MacOS/Tripwire"
rm -- "${installed_exe:?}"; cp "$scratch/installed-prior" "$installed_exe"; chmod 755 "$installed_exe"
exec 8< "$installed/Contents/MacOS/Tripwire"
prior_inode=$(stat -f %i "$installed")
if SYNTHETIC_FAIL_STAGE_MOVE=1 "$scratch/bin/activate" "$app" > "$scratch/move-fail.log" 2>&1; then echo 'FAIL: failed activation move accepted'; exit 1; fi
[ "$(stat -f %i "$installed")" = "$prior_inode" ]
cmp "$scratch/installed-prior" "$installed_exe"
touch "$TRIPWIRE_TEST_FAILURE"
if "$scratch/bin/activate" "$app" > "$scratch/recover.log" 2>&1; then echo 'FAIL: activation failure accepted'; exit 1; fi
rg -q 'previous app restored' "$scratch/recover.log"
cmp "$scratch/installed-prior" "$installed/Contents/MacOS/Tripwire"
touch "$TRIPWIRE_TEST_CORRUPT"
if "$scratch/bin/activate" "$app" > "$scratch/corrupt.log" 2>&1; then echo 'FAIL: corrupt activation metadata accepted'; exit 1; fi
cmp "$scratch/installed-prior" "$installed/Contents/MacOS/Tripwire"
SYNTHETIC_RUNNING=0 "$scratch/bin/activate" "$app" > "$scratch/running.log"
rg -q 'Quit and reopen Tripwire' "$scratch/running.log"
cmp "$exe" "$installed/Contents/MacOS/Tripwire"
cat <&8 > "$scratch/held-installed"; cmp "$scratch/installed-prior" "$scratch/held-installed"; exec 8<&-
[ -z "$(find "$TRIPWIRE_APPS_DIR" -name '.tripwire-stage-*' -print)" ]
prior_inode=$(stat -f %i "$installed")
# Failed recovery moves preserve both bundles and name the failed operation.
for failure in REJECT RESTORE; do
 if [ -e "$TRIPWIRE_TEST_ACTIVATED" ]; then rm -- "${TRIPWIRE_TEST_ACTIVATED:?}"; fi
 if env "SYNTHETIC_FAIL_${failure}_MOVE=1" SYNTHETIC_FAIL_POST_ACTIVATION=1 "$scratch/bin/activate" "$app" > "$scratch/rename-fail.log" 2>&1; then echo 'FAIL: failed recovery move accepted'; exit 1; fi
 stage=$(find "$TRIPWIRE_APPS_DIR" -maxdepth 1 -name '.tripwire-stage-*' -type d -print)
 [ -n "$stage" ]
 [ "$(stat -f %i "$stage/displaced-app")" = "$prior_inode" ]
 if [ "$failure" = REJECT ]; then
  rg -q 'Cannot displace rejected app; preserve' "$scratch/rename-fail.log"
  [ -d "$installed" ]
  rm -r -- "${installed:?}"
 else
  rg -q 'Cannot restore previous app; preserve' "$scratch/rename-fail.log"
  [ ! -e "$installed" ]
  [ -d "$stage/rejected-app" ]
 fi
 mv "$stage/displaced-app" "$installed"
 rm -r -- "${stage:?}"
done
# The injected function records a synthetic failure without attempting OS removal.
if [ -e "$TRIPWIRE_TEST_ACTIVATED" ]; then rm -- "${TRIPWIRE_TEST_ACTIVATED:?}"; fi
prior_inode=$(stat -f %i "$installed")
: > "$scratch/remove-attempts"
export REMOVE_ATTEMPTS="$scratch/remove-attempts"
if ( rm() { printf 'attempt\n' >> "$REMOVE_ATTEMPTS"; return 91; }; export -f rm
     SYNTHETIC_FAIL_POST_ACTIVATION=1 "$scratch/bin/activate" "$app" > "$scratch/remove-fail.log" 2>&1
); then echo 'FAIL: target cleanup failure accepted'; exit 1; fi
[ "$(wc -l < "$REMOVE_ATTEMPTS" | tr -d ' ')" = 1 ]
rg -q 'Cannot remove stage:' "$scratch/remove-fail.log"
stage=$(find "$TRIPWIRE_APPS_DIR" -maxdepth 1 -name '.tripwire-stage-*' -type d -print)
[ -n "$stage" ]
[ "$(stat -f %i "$installed")" = "$prior_inode" ]
[ -d "$stage/rejected-app" ]
rm -r -- "${stage:?}"
: > "$scratch/remove-attempts"
if ( rm() { printf 'attempt\n' >> "$REMOVE_ATTEMPTS"; return 91; }; export -f rm
     "$scratch/bin/activate" "$app" > "$scratch/stage-fail.log" 2>&1
); then echo 'FAIL: stage cleanup failure accepted'; exit 1; fi
[ "$(wc -l < "$REMOVE_ATTEMPTS" | tr -d ' ')" = 1 ]
rg -q 'Cannot remove stage:' "$scratch/stage-fail.log"
cmp "$exe" "$installed_exe"
stage=$(find "$TRIPWIRE_APPS_DIR" -maxdepth 1 -name '.tripwire-stage-*' -type d -print)
[ -n "$stage" ]
rm -r -- "${stage:?}"
rg -q -- '--force --sign AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA --timestamp=none' "$SYNTHETIC_SIGN_LOG"
rg -q -- '--verify --strict' "$SYNTHETIC_SIGN_LOG"
echo 'bundle/install structural checks passed (synthetic signing only)'
