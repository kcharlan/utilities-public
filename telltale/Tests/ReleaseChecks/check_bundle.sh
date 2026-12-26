#!/bin/bash
set -euo pipefail
# Port: anker_charge_monitor/Tests/ReleaseChecks/check_bundle.sh, 023737f (itself a port of
# BV release.test.mjs at 579ebb7).
# Adaptation: Telltale names; no legacy-name check, device-catalog resource or snapshot block
# (Task 11 moves the snapshot runtime check into check_harnesses.sh).
# Fake signing commands exist ONLY in this private test PATH;
# these are structural tests, never evidence of a trusted real signature.
root=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/telltale-bundle.XXXXXX")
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
  [ "$4" = '=identifier "local.utilities.telltale" and certificate leaf = H"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"' ] || {
  echo 'FAIL: codesign requires the exact literal =identifier/certificate requirement argument' >&2; exit 94;
 }
fi
if [[ "$*" = *--sign* ]]; then
 [[ "$*" = *'--sign AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA --timestamp=none'* ]] || exit 91
fi
if [[ "$*" = *--verify* && "${!#}" = "$TELLTALE_APPS_DIR/Telltale.app" && -e "$TELLTALE_TEST_FAILURE" && -e "$TELLTALE_TEST_ACTIVATED" ]]; then
 rm -- "${TELLTALE_TEST_FAILURE:?}" "${TELLTALE_TEST_ACTIVATED:?}"; exit 92
fi
if [[ "$*" = *--verify* && "${!#}" = "$TELLTALE_APPS_DIR/Telltale.app" && "${SYNTHETIC_FAIL_POST_ACTIVATION:-0}" = 1 && -e "$TELLTALE_TEST_ACTIVATED" ]]; then exit 92; fi
MOCK
cat > "$scratch/bin/pgrep" <<'MOCK'
#!/bin/bash
exit "${SYNTHETIC_RUNNING:-1}"
MOCK
cat > "$scratch/bin/mv" <<'MOCK'
#!/bin/bash
if [[ "${SYNTHETIC_FAIL_STAGE_MOVE:-0}" = 1 && "$1" = *'.telltale-stage-'*'/Telltale.app' ]]; then exit 91; fi
/bin/mv "$@" || exit
if [[ "$1" = *'.telltale-stage-'*'/Telltale.app' && "${!#}" = "$TELLTALE_APPS_DIR/Telltale.app" ]]; then
 touch "$TELLTALE_TEST_ACTIVATED"
fi
if [ "${!#}" = "$TELLTALE_APPS_DIR/Telltale.app" ] && [ -e "$TELLTALE_TEST_CORRUPT" ]; then
 rm -- "${TELLTALE_TEST_CORRUPT:?}"
 /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier synthetic.invalid' "${!#}/Contents/Info.plist"
fi
MOCK
chmod 700 "$scratch/bin/"*
export PATH="$scratch/bin:$PATH" SYNTHETIC_SIGN_LOG="$scratch/sign.log"
export TELLTALE_APPS_DIR="$scratch/home/Applications" TELLTALE_BACKUP_DIR="$scratch/backups" TELLTALE_TEST_FAILURE="$scratch/fail-activation"
export TELLTALE_TEST_CORRUPT="$scratch/corrupt-activation"
export TELLTALE_TEST_ACTIVATED="$scratch/activated"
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
 [ ! -e "$TELLTALE_APPS_DIR" ] && [ ! -e "$TELLTALE_BACKUP_DIR" ]
done
# Make command-line variables require $$ for a literal dollar.
make signing-preflight SIGN_IDENTITY='Custom $$ ` Identity' > "$scratch/custom.log" 2>&1
make release > "$scratch/release.log" 2>&1
# Ruling R28: the release build's SwiftPM files went to a removed run directory under .build/tmp/,
# not to the caller's TMPDIR.
[ -z "$(ls -A .build/tmp)" ] || { echo 'FAIL: release left .build/tmp entries'; ls -A .build/tmp; exit 1; }
[ -z "$(ls -A "$TMPDIR")" ] || { echo 'FAIL: release wrote to the caller TMPDIR'; ls -A "$TMPDIR"; exit 1; }
app='build/release/Telltale.app'
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$app/Contents/Info.plist")" = 'Telltale' ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$app/Contents/Info.plist")" = 'Telltale' ]
exe="$app/Contents/MacOS/Telltale"
vtool -show-build "$exe" | rg -q '\bminos 27\.0\b'
[ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")" = '27.0' ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" = 'local.utilities.telltale' ]
# The bundled readout fonts and their license, byte for byte, and nothing else in Fonts.
check_fonts() {
 for font in Resources/Fonts/*.ttf Resources/Fonts/OFL.txt; do cmp "$font" "$app/Contents/Resources/Fonts/${font##*/}"; done
 [ "$(ls "$app/Contents/Resources/Fonts" | wc -l | tr -d ' ')" = 3 ]
}
check_fonts
# Keep an open reader of the prior executable: release must replace, not truncate.
printf 'synthetic prior executable\n' > "$scratch/prior"
rm -- "${exe:?}"; cp "$scratch/prior" "$exe"; chmod 755 "$exe"
printf 'stale\n' > "$app/Contents/Resources/synthetic-stale.txt"
exec 9< "$exe"
old_inode=$(stat -f %i "$exe")
make release >> "$scratch/release.log" 2>&1
[ ! -e "$app/Contents/Resources/synthetic-stale.txt" ]
check_fonts
[ "$(stat -f %i "$exe")" != "$old_inode" ]
cat <&9 > "$scratch/held"; cmp "$scratch/prior" "$scratch/held"; exec 9<&-
# Successful activation, failed activation recovery, and notice preserve old readers.
if tools/install.sh "$app" > "$scratch/direct.log" 2>&1; then echo 'FAIL: direct bundle installation accepted'; exit 1; fi
rg -q 'Use node tools/deploy_telltale.mjs' "$scratch/direct.log"
[ ! -e "$TELLTALE_APPS_DIR" ]
[ ! -e "$TELLTALE_BACKUP_DIR" ]
export TELLTALE_TRANSACTION_BACKUP="$scratch/transaction"
mkdir "$TELLTALE_TRANSACTION_BACKUP"
printf '{}\n' > "$TELLTALE_TRANSACTION_BACKUP/state.json"
# A leftover transaction directory must not turn this helper back into a CLI.
if tools/install.sh "$app" > "$scratch/replay.log" 2>&1; then echo 'FAIL: standalone backup replay accepted'; exit 1; fi
rg -q 'Use node tools/deploy_telltale.mjs' "$scratch/replay.log"
[ ! -e "$TELLTALE_APPS_DIR" ]
cat > "$scratch/bin/activate" <<'SH'
#!/bin/bash
source tools/install.sh "$1"
SH
chmod 755 "$scratch/bin/activate"
"$scratch/bin/activate" "$app" > "$scratch/install.log"
if [ -e "$TELLTALE_TEST_ACTIVATED" ] || [ -L "$TELLTALE_TEST_ACTIVATED" ]; then rm -- "${TELLTALE_TEST_ACTIVATED:?}"; fi
installed="$TELLTALE_APPS_DIR/Telltale.app"
printf 'prior installed executable\n' > "$scratch/installed-prior"
installed_exe="$installed/Contents/MacOS/Telltale"
rm -- "${installed_exe:?}"; cp "$scratch/installed-prior" "$installed_exe"; chmod 755 "$installed_exe"
exec 8< "$installed/Contents/MacOS/Telltale"
prior_inode=$(stat -f %i "$installed")
if SYNTHETIC_FAIL_STAGE_MOVE=1 "$scratch/bin/activate" "$app" > "$scratch/move-fail.log" 2>&1; then echo 'FAIL: failed activation move accepted'; exit 1; fi
[ "$(stat -f %i "$installed")" = "$prior_inode" ]
cmp "$scratch/installed-prior" "$installed_exe"
touch "$TELLTALE_TEST_FAILURE"
if "$scratch/bin/activate" "$app" > "$scratch/recover.log" 2>&1; then echo 'FAIL: activation failure accepted'; exit 1; fi
rg -q 'previous app restored' "$scratch/recover.log"
cmp "$scratch/installed-prior" "$installed/Contents/MacOS/Telltale"
touch "$TELLTALE_TEST_CORRUPT"
if "$scratch/bin/activate" "$app" > "$scratch/corrupt.log" 2>&1; then echo 'FAIL: corrupt activation metadata accepted'; exit 1; fi
cmp "$scratch/installed-prior" "$installed/Contents/MacOS/Telltale"
SYNTHETIC_RUNNING=0 "$scratch/bin/activate" "$app" > "$scratch/running.log"
rg -q 'Quit and reopen Telltale' "$scratch/running.log"
cmp "$exe" "$installed/Contents/MacOS/Telltale"
cat <&8 > "$scratch/held-installed"; cmp "$scratch/installed-prior" "$scratch/held-installed"; exec 8<&-
[ -z "$(find "$TELLTALE_APPS_DIR" -name '.telltale-stage-*' -print)" ]
# The injected function records a synthetic failure without attempting OS removal.
if [ -e "$TELLTALE_TEST_ACTIVATED" ]; then rm -- "${TELLTALE_TEST_ACTIVATED:?}"; fi
prior_inode=$(stat -f %i "$installed")
: > "$scratch/remove-attempts"
export REMOVE_ATTEMPTS="$scratch/remove-attempts"
if ( rm() { printf 'attempt\n' >> "$REMOVE_ATTEMPTS"; return 91; }; export -f rm
     SYNTHETIC_FAIL_POST_ACTIVATION=1 "$scratch/bin/activate" "$app" > "$scratch/remove-fail.log" 2>&1
); then echo 'FAIL: target cleanup failure accepted'; exit 1; fi
[ "$(wc -l < "$REMOVE_ATTEMPTS" | tr -d ' ')" = 1 ]
rg -q 'Activation cleanup failed; preserve' "$scratch/remove-fail.log"
stage=$(find "$TELLTALE_APPS_DIR" -maxdepth 1 -name '.telltale-stage-*' -type d -print)
[ -n "$stage" ] && [ "$(stat -f %i "$stage/displaced-app")" = "$prior_inode" ]
rm -r -- "${installed:?}"
mv "$stage/displaced-app" "$installed"
rm -r -- "${stage:?}"
: > "$scratch/remove-attempts"
if ( rm() { printf 'attempt\n' >> "$REMOVE_ATTEMPTS"; return 91; }; export -f rm
     "$scratch/bin/activate" "$app" > "$scratch/stage-fail.log" 2>&1
); then echo 'FAIL: stage cleanup failure accepted'; exit 1; fi
[ "$(wc -l < "$REMOVE_ATTEMPTS" | tr -d ' ')" = 1 ]
rg -q 'Cannot remove stage:' "$scratch/stage-fail.log"
cmp "$exe" "$installed_exe"
stage=$(find "$TELLTALE_APPS_DIR" -maxdepth 1 -name '.telltale-stage-*' -type d -print)
[ -n "$stage" ]
rm -r -- "${stage:?}"
rg -q -- '--force --sign AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA --timestamp=none' "$SYNTHETIC_SIGN_LOG"
rg -q -- '--verify --strict' "$SYNTHETIC_SIGN_LOG"
echo 'bundle/install structural checks passed (synthetic signing only)'
