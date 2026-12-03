#!/bin/bash
set -euo pipefail
# Port: anker_charge_monitor/tools/install.sh, 4f965e8.
# Adaptation: Tripwire names; no legacy app name, so no legacy-name migration branch.
# App activation owner. The root deployer supplies its independently verified
# transaction backup and publishes the provenance receipt after this returns.
# Rename whole bundles; never truncate a running executable or quit/relaunch it.
source_app=${1:?Usage: tools/install.sh BUNDLE}
expected_plist=${TRIPWIRE_EXPECTED_PLIST:-"$(cd "$(dirname "$0")/.." && pwd)/Resources/Info.plist"}
apps=${TRIPWIRE_APPS_DIR:-/Applications}
target="$apps/Tripwire.app"
validate() {
    local bundle=$1
    [ -d "$bundle" ] && [ ! -L "$bundle" ] || return 1
    [ -z "$(find "$bundle" -type l -print)" ] || { echo 'App contains symlinks' >&2; return 1; }
    [ -z "$(find "$bundle" ! -type d ! -type f -print)" ] || return 1
    [ -x "$bundle/Contents/MacOS/Tripwire" ] || return 1
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist")" = local.utilities.tripwire ] || return 1
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$bundle/Contents/Info.plist")" = Tripwire ] || return 1
    [ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$bundle/Contents/Info.plist")" = 27.0 ] || return 1
    [ "$(/usr/bin/plutil -extract LSUIElement raw -expect bool -o - "$bundle/Contents/Info.plist")" = false ] || return 1
    codesign --verify --strict -R "=identifier \"local.utilities.tripwire\" and certificate leaf = H\"$identity\"" "$bundle"
}
validate_release() {
    validate "$1" || return
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$1/Contents/Info.plist")" = "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$expected_plist")" ] || return
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$1/Contents/Info.plist")" = "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$expected_plist")" ] || return
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$1/Contents/Info.plist")" = "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$expected_plist")" ]
}
# Direct invocation retains the same mandatory signing preflight as make install.
identity=$("$(dirname "$0")/resolve_signing_identity.sh" "${SIGN_IDENTITY-CodexBar Local}")
validate_release "$source_app"
mkdir -p "$apps"
[ ! -L "$apps" ] && [ ! -L "$target" ] || { echo 'Refusing linked installation paths' >&2; exit 1; }
previous="$target"
# Validate ownership/signature before displacement; an older release may upgrade.
if [ -e "$previous" ]; then validate "$previous"; fi
backup_root=${TRIPWIRE_BACKUP_DIR:-"$HOME/.utilities-deploy-backups/tripwire"}
if [ -n "${TRIPWIRE_TRANSACTION_BACKUP:-}" ]; then
    backup=$TRIPWIRE_TRANSACTION_BACKUP
    [ -d "$backup" ] && [ ! -L "$backup" ] || exit 1
else
    mkdir -p "$backup_root"; chmod 700 "$backup_root"
    backup=$(mktemp -d "$backup_root/copy.XXXXXX")
    chmod 700 "$backup"
fi
stage=$(mktemp -d "$apps/.tripwire-stage-XXXXXX")
chmod 700 "$stage"
preserve_stage=0
cleanup() {
    local incoming=$?
    trap - EXIT
    if [ "$preserve_stage" = 0 ] && { [ -e "$stage" ] || [ -L "$stage" ]; }; then
        rm -r -- "${stage:?}" || { printf 'Cannot remove stage: %s\n' "$stage" >&2; [ "$incoming" -ne 0 ] || incoming=1; }
    fi
    exit "$incoming"
}
trap cleanup EXIT
cp -Rp "$source_app" "$stage/Tripwire.app"
diff -rq "$source_app" "$stage/Tripwire.app" >/dev/null
validate_release "$stage/Tripwire.app"
had_previous=0
if [ -e "$previous" ]; then
    if [ -z "${TRIPWIRE_TRANSACTION_BACKUP:-}" ]; then
        cp -Rp "$previous" "$backup/$(basename "$previous")"
        diff -rq "$previous" "$backup/$(basename "$previous")" >/dev/null
    fi
    had_previous=1
fi
printf 'Recovery backup: %s\n' "$backup"
# Failure restores the displaced original (retaining its inode) and keeps the
# independent verified byte backup available if recovery itself fails.
activate() {
    if [ "$had_previous" = 1 ]; then mv "$previous" "$stage/displaced-app" || return; fi
    mv "$stage/Tripwire.app" "$target" || return
    validate_release "$target" || return
}
if ! activate; then
    if [ -e "$stage/displaced-app" ] || [ "$had_previous" = 0 ]; then
        if { [ -e "$target" ] || [ -L "$target" ]; } && ! mv "$target" "$stage/rejected-app"; then
            preserve_stage=1
            printf 'Cannot displace rejected app; preserve %s and %s\n' "$stage" "$backup" >&2; exit 1
        fi
        if [ -e "$stage/displaced-app" ] && ! mv "$stage/displaced-app" "$previous"; then
            preserve_stage=1
            printf 'Cannot restore previous app; preserve %s and %s\n' "$stage" "$backup" >&2; exit 1
        fi
    fi
    echo 'Activation failed; previous app restored (or absent installation preserved).' >&2
    exit 1
fi
printf 'Tripwire installed; recovery backup: %s\n' "$backup"
if pgrep -f 'Tripwire.app/Contents/MacOS/Tripwire' >/dev/null; then
    echo 'Quit and reopen Tripwire when convenient to use the installed release; the current process remains running.'
fi
