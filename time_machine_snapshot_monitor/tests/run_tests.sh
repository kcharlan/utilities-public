#!/bin/sh

set -u

TEST_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && /bin/pwd -P)
PROJECT_DIR=$(CDPATH= cd -- "$TEST_DIR/.." && /bin/pwd -P)
CLI="$PROJECT_DIR/bin/tm-snapshot-monitor"
LIB="$PROJECT_DIR/lib/tm_snapshot_monitor.sh"

TMP_ROOT=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/tm-snapshot-monitor-tests.XXXXXX")
remove_test_tree() {
    case "$1" in "$TMP_ROOT"|"$TMP_ROOT"/*) ;; *) return 1 ;; esac
    [ -e "$1" ] || [ -L "$1" ] || return 0
    test_remove_path=$1
    /bin/rm -r -- "${test_remove_path:?}"
}
cleanup_test_tree() {
    test_exit_code=$?
    trap - EXIT
    remove_test_tree "$TMP_ROOT" || { [ "$test_exit_code" -ne 0 ] || test_exit_code=1; }
    exit "$test_exit_code"
}
trap cleanup_test_tree EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
TMPDIR="$TMP_ROOT"
export TMPDIR
HOME="$TMP_ROOT/home"
export HOME
/bin/mkdir -p "$HOME"

repo="$TMP_ROOT/repo"
mkdir -p "$repo/tools" || exit 1
cp "$PROJECT_DIR/../tools/deployment_files.mjs" "$repo/tools/" || exit 1
cp -R "$PROJECT_DIR" "$repo/time_machine_snapshot_monitor" || exit 1
PROJECT_DIR="$repo/time_machine_snapshot_monitor"
git init -qb main "$repo" && git init -q --bare -b main "$TMP_ROOT/origin.git" &&
    git -C "$repo" remote add origin "$TMP_ROOT/origin.git" &&
    git -C "$repo" add . &&
    git -C "$repo" -c user.name=Synthetic -c user.email=fixture@example.invalid commit -qm "Synthetic monitor" &&
    git -C "$repo" push -q origin main || exit 1

PASS_COUNT=0
FAIL_COUNT=0

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    /bin/echo "ok - $1"
}

fail() {
    FAIL_COUNT=$((FAIL_COUNT + 1))
    /bin/echo "not ok - $1"
    if [ "$#" -gt 1 ]; then
        /bin/echo "  $2"
    fi
}

assert_contains() {
    name=$1
    haystack=$2
    needle=$3
    case "$haystack" in
        *"$needle"*) pass "$name" ;;
        *) fail "$name" "expected output to contain: $needle" ;;
    esac
}

assert_status() {
    name=$1
    expected=$2
    actual=$3
    if [ "$expected" -eq "$actual" ]; then
        pass "$name"
    else
        fail "$name" "expected status $expected, got $actual"
    fi
}

assert_equals() {
    name=$1
    expected=$2
    actual=$3
    if [ "$expected" = "$actual" ]; then
        pass "$name"
    else
        fail "$name" "expected [$expected], got [$actual]"
    fi
}

assert_file_exists() {
    name=$1
    file_path=$2
    if [ -f "$file_path" ]; then
        pass "$name"
    else
        fail "$name" "expected file to exist: $file_path"
    fi
}

run_cli() {
    output_file=$1
    shift
    TMSM_RUNTIME_DIR="$TMP_ROOT/runtime" "$CLI" "$@" >"$output_file" 2>&1
}

FAKE_BIN="$TMP_ROOT/fake-bin"
/bin/mkdir -p "$FAKE_BIN"

/bin/cat >"$FAKE_BIN/tmutil" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_TMUTIL_HANG_PID:-}" ]; then
    /bin/echo "$$" >"$FAKE_TMUTIL_HANG_PID"
    exec /bin/sleep 5
fi
if [ "${FAKE_TMUTIL_EXIT:-0}" -ne 0 ]; then
    exit "$FAKE_TMUTIL_EXIT"
fi
if [ -n "${FAKE_TMUTIL_OUTPUT:-}" ]; then
    /bin/cat "$FAKE_TMUTIL_OUTPUT"
else
    /usr/bin/printf 'Backup session status:\n{\n    Running = 0;\n}\n'
fi
EOF

/bin/cat >"$FAKE_BIN/mount" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_MOUNT_CALLED_FILE:-}" ]; then
    /bin/echo called >>"$FAKE_MOUNT_CALLED_FILE"
fi
if [ "${FAKE_MOUNT_EXIT:-0}" -ne 0 ]; then exit "$FAKE_MOUNT_EXIT"; fi
if [ -n "${FAKE_MOUNT_OUTPUT:-}" ]; then
    /bin/cat "$FAKE_MOUNT_OUTPUT"
fi
EOF

/bin/cat >"$FAKE_BIN/alerter" <<'EOF'
#!/bin/sh
if [ "${1:-}" = "--version" ]; then
    /usr/bin/printf '%s\n' "${FAKE_ALERTER_VERSION:-26.5}"
    exit "${FAKE_ALERTER_EXIT:-0}"
fi
if [ -n "${FAKE_ALERTER_RECORD:-}" ]; then
    /usr/bin/printf '%s\n' "$*" >>"$FAKE_ALERTER_RECORD"
fi
if [ -n "${FAKE_ALERTER_RESPONSE:-}" ]; then
    /usr/bin/printf '%s\n' "$FAKE_ALERTER_RESPONSE"
fi
exit "${FAKE_ALERTER_EXIT:-0}"
EOF

/bin/cat >"$FAKE_BIN/launchctl" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_LAUNCHCTL_RECORD:-}" ]; then
    /usr/bin/printf '%s\n' "$*" >>"$FAKE_LAUNCHCTL_RECORD"
fi
case "${1:-}" in
    bootstrap) exit "${FAKE_BOOTSTRAP_EXIT:-0}" ;;
    print) exit "${FAKE_PRINT_EXIT:-0}" ;;
    *) exit 0 ;;
esac
EOF

/bin/cat >"$FAKE_BIN/plutil" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_PLUTIL_RECORD:-}" ]; then
    /usr/bin/printf '%s\n' "$*" >>"$FAKE_PLUTIL_RECORD"
fi
exit "${FAKE_PLUTIL_EXIT:-0}"
EOF

/bin/cat >"$FAKE_BIN/diskutil" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_DISKUTIL_HANG_PID:-}" ]; then
    /bin/echo "$$" >"$FAKE_DISKUTIL_HANG_PID"
    exec /bin/sleep 5
fi
if [ -n "${FAKE_DISKUTIL_RECORD:-}" ]; then
    /usr/bin/printf '%s\n' "$*" >>"$FAKE_DISKUTIL_RECORD"
fi
exit_status=${FAKE_DISKUTIL_EXIT:-0}
if [ -n "${FAKE_DISKUTIL_FAIL_PATH:-}" ]; then
    case "$*" in *"$FAKE_DISKUTIL_FAIL_PATH"*) exit_status=1 ;; esac
fi
if [ "$exit_status" -eq 0 ] && [ "${FAKE_DISKUTIL_CLEAR_MOUNTS:-0}" -eq 1 ] && [ -n "${FAKE_MOUNT_OUTPUT:-}" ]; then
    if [ -n "${FAKE_DISKUTIL_FAIL_PATH:-}" ]; then
        /usr/bin/awk -v fail_path="$FAKE_DISKUTIL_FAIL_PATH" 'index($0, fail_path)' "$FAKE_MOUNT_OUTPUT" >"$FAKE_MOUNT_OUTPUT.tmp"
        /bin/mv "$FAKE_MOUNT_OUTPUT.tmp" "$FAKE_MOUNT_OUTPUT"
    else
        : >"$FAKE_MOUNT_OUTPUT"
    fi
fi
exit "$exit_status"
EOF

/bin/chmod 700 "$FAKE_BIN/tmutil" "$FAKE_BIN/mount" "$FAKE_BIN/alerter" "$FAKE_BIN/launchctl" "$FAKE_BIN/plutil" "$FAKE_BIN/diskutil"
TMUTIL_BIN="$FAKE_BIN/tmutil" MOUNT_BIN="$FAKE_BIN/mount" ALERTER_BIN="$FAKE_BIN/alerter" DISKUTIL_BIN="$FAKE_BIN/diskutil"
export TMUTIL_BIN MOUNT_BIN ALERTER_BIN DISKUTIL_BIN

run_function() {
    output_file=$1
    function_name=$2
    shift 2
    /usr/bin/env \
        HOME="${TMSM_TEST_HOME:-$HOME}" \
        TMSM_RUNTIME_DIR="$TMP_ROOT/runtime" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" \
        MOUNT_BIN="$FAKE_BIN/mount" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        DISKUTIL_BIN="$FAKE_BIN/diskutil" \
        "$@" \
        /bin/sh -c '. "$1"; "$2"' tm-test "$LIB" "$function_name" \
        >"$output_file" 2>&1
}

run_fake_cli() {
    output_file=$1
    tm_fixture=$2
    mount_fixture=$3
    alerter_record=$4
    mount_called_record=$5
    shift 5
    /usr/bin/env \
        HOME="${TMSM_TEST_HOME:-$HOME}" \
        TMSM_RUNTIME_DIR="$TMP_ROOT/runtime" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" \
        MOUNT_BIN="$FAKE_BIN/mount" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        DISKUTIL_BIN="$FAKE_BIN/diskutil" \
        FAKE_TMUTIL_OUTPUT="$tm_fixture" \
        FAKE_MOUNT_OUTPUT="$mount_fixture" \
        FAKE_ALERTER_RECORD="$alerter_record" \
        FAKE_MOUNT_CALLED_FILE="$mount_called_record" \
        "$CLI" "$@" >"$output_file" 2>&1
}

test_help_contract() {
    output="$TMP_ROOT/help.out"
    run_cli "$output" --help
    status=$?
    text=$(/bin/cat "$output")
    assert_status "--help exits successfully" 0 "$status"
    assert_contains "--help documents repair" "$text" "--repair"
    assert_contains "--help documents alert-only scheduling" "$text" "alert-only"
}

test_unknown_argument_contract() {
    output="$TMP_ROOT/unknown.out"
    run_cli "$output" --not-a-real-option
    status=$?
    assert_status "unsupported option exits 2" 2 "$status"
}

test_no_argument_dispatches_check() {
    output="$TMP_ROOT/default.out"
    run_cli "$output"
    status=$?
    assert_status "no arguments dispatches a successful check" 0 "$status"
}

test_tm_status_tristate() {
    idle_fixture="$TMP_ROOT/tm-idle"
    running_fixture="$TMP_ROOT/tm-running"
    missing_fixture="$TMP_ROOT/tm-missing"
    conflicting_fixture="$TMP_ROOT/tm-conflicting"

    /usr/bin/printf 'Backup session status:\n{\n    Running = 0;\n}\n' >"$idle_fixture"
    /usr/bin/printf 'Backup session status:\n{\n\tRunning = 1;\n}\n' >"$running_fixture"
    /usr/bin/printf 'Backup session status:\n{\n    Percent = 0;\n}\n' >"$missing_fixture"
    /usr/bin/printf '    Running = 0;\n    Running = 1;\n' >"$conflicting_fixture"

    output="$TMP_ROOT/status.out"
    run_function "$output" tm_status "FAKE_TMUTIL_OUTPUT=$idle_fixture"
    assert_equals "tm_status recognizes idle" "idle" "$(/bin/cat "$output")"

    run_function "$output" tm_status "FAKE_TMUTIL_OUTPUT=$running_fixture"
    assert_equals "tm_status recognizes running" "running" "$(/bin/cat "$output")"

    run_function "$output" tm_status "FAKE_TMUTIL_OUTPUT=$missing_fixture"
    assert_equals "tm_status treats missing Running as unknown" "unknown" "$(/bin/cat "$output")"

    run_function "$output" tm_status "FAKE_TMUTIL_OUTPUT=$conflicting_fixture"
    assert_equals "tm_status treats conflicting Running values as unknown" "unknown" "$(/bin/cat "$output")"

    run_function "$output" tm_status "FAKE_TMUTIL_OUTPUT=$idle_fixture" "FAKE_TMUTIL_EXIT=9"
    assert_equals "tm_status treats tmutil failure as unknown" "unknown" "$(/bin/cat "$output")"
}

test_snapshot_mount_filtering() {
    mount_fixture="$TMP_ROOT/mounts"
    /usr/bin/printf '%s\n' \
        '/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled)' \
        '/dev/disk3s5@/Backups.backupdb/Example Mac/2026-07-30-081204/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Backups.backupdb/Example Mac/2026-07-30-081204/Data (apfs, local, read-only, journaled, nobrowse)' \
        '/dev/disk3s5@/Other/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Other Snapshot/Data (apfs, local, read-only)' \
        '/dev/fake on /tmp/Volumes/com.apple.TimeMachine.localsnapshots/deceptive (apfs, local)' \
        >"$mount_fixture"

    output="$TMP_ROOT/mount-filter.out"
    empty_tm="$TMP_ROOT/empty-tm"
    : >"$empty_tm"
    run_function "$output" list_snapshot_mounts \
        "FAKE_TMUTIL_OUTPUT=$empty_tm" \
        "FAKE_MOUNT_OUTPUT=$mount_fixture"
    text=$(/bin/cat "$output")
    expected="/Volumes/com.apple.TimeMachine.localsnapshots/Backups.backupdb/Example Mac/2026-07-30-081204/Data
/Volumes/com.apple.TimeMachine.localsnapshots/Other Snapshot/Data"
    assert_equals "mount filter returns only exact snapshot-prefix mounts" "$expected" "$text"
}

test_hourly_skip_counters_and_alert_thresholds() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    running_fixture="$TMP_ROOT/counter-running"
    empty_mounts="$TMP_ROOT/counter-mounts"
    alerter_record="$TMP_ROOT/counter-alerts"
    mount_calls="$TMP_ROOT/counter-mount-calls"
    output="$TMP_ROOT/counter.out"
    /usr/bin/printf '    Running = 1;\n' >"$running_fixture"
    : >"$empty_mounts"
    : >"$alerter_record"
    : >"$mount_calls"

    count=1
    while [ "$count" -le 3 ]; do
        run_fake_cli "$output" "$running_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
        assert_status "running check $count exits successfully" 0 "$?"
        count=$((count + 1))
    done

    assert_equals "first three running checks do not alert" "" "$(/bin/cat "$alerter_record")"
    assert_equals "running checks do not inspect mounts" "" "$(/bin/cat "$mount_calls")"
    assert_equals "running counter reaches three" "3" "$(/bin/cat "$runtime/state/running_skip_count")"
    assert_equals "running checks reset status error counter" "0" "$(/bin/cat "$runtime/state/status_error_count")"

    run_fake_cli "$output" "$running_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
    assert_status "fourth running check exits successfully" 0 "$?"
    assert_contains "fourth running check alerts" "$(/bin/cat "$alerter_record")" "four hourly checks"

    before_lines=$(/usr/bin/wc -l <"$alerter_record" | /usr/bin/tr -d ' ')
    run_fake_cli "$output" "$running_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
    after_lines=$(/usr/bin/wc -l <"$alerter_record" | /usr/bin/tr -d ' ')
    assert_equals "fifth running check refreshes alert" "$((before_lines + 1))" "$after_lines"
    assert_equals "running counter reaches five" "5" "$(/bin/cat "$runtime/state/running_skip_count")"
}

test_unknown_status_counter_alerts_on_fourth_check() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    /bin/mkdir -p "$runtime/state"
    /usr/bin/printf '5\n' >"$runtime/state/running_skip_count"
    unknown_fixture="$TMP_ROOT/counter-unknown"
    empty_mounts="$TMP_ROOT/unknown-mounts"
    alerter_record="$TMP_ROOT/unknown-alerts"
    mount_calls="$TMP_ROOT/unknown-mount-calls"
    output="$TMP_ROOT/unknown.out"
    /usr/bin/printf '    Percent = 0;\n' >"$unknown_fixture"
    : >"$empty_mounts"
    : >"$alerter_record"
    : >"$mount_calls"

    count=1
    while [ "$count" -le 3 ]; do
        run_fake_cli "$output" "$unknown_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
        assert_status "unknown check $count exits successfully" 0 "$?"
        if [ "$count" -eq 1 ]; then
            assert_equals "unknown check resets running counter" "0" "$(/bin/cat "$runtime/state/running_skip_count")"
        fi
        assert_equals "unknown status counter reaches $count" "$count" "$(/bin/cat "$runtime/state/status_error_count")"
        assert_equals "unknown check $count does not alert" "" "$(/bin/cat "$alerter_record")"
        assert_equals "unknown check $count does not inspect mounts" "" "$(/bin/cat "$mount_calls")"
        count=$((count + 1))
    done

    run_fake_cli "$output" "$unknown_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
    assert_status "fourth unknown check exits successfully" 0 "$?"
    assert_equals "unknown status counter reaches four" "4" "$(/bin/cat "$runtime/state/status_error_count")"
    assert_contains "fourth unknown check alerts" "$(/bin/cat "$alerter_record")" "could not determine Time Machine status"
}

test_idle_resets_counters_and_detects_stale_mount() {
    runtime="$TMP_ROOT/runtime"
    /bin/mkdir -p "$runtime/state"
    /usr/bin/printf '7\n' >"$runtime/state/running_skip_count"
    /usr/bin/printf '3\n' >"$runtime/state/status_error_count"

    idle_fixture="$TMP_ROOT/reset-idle"
    stale_mounts="$TMP_ROOT/reset-mounts"
    alerter_record="$TMP_ROOT/reset-alerts"
    mount_calls="$TMP_ROOT/reset-mount-calls"
    output="$TMP_ROOT/reset.out"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    /usr/bin/printf '%s\n' \
        '/dev/disk3s5@/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Backups.backupdb/Example Mac/2026-07-30-081204/Data (apfs, local, read-only)' \
        >"$stale_mounts"
    : >"$alerter_record"
    : >"$mount_calls"

    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --check
    assert_status "idle stale check exits successfully" 0 "$?"
    assert_equals "idle resets running counter" "0" "$(/bin/cat "$runtime/state/running_skip_count")"
    assert_equals "idle resets status error counter" "0" "$(/bin/cat "$runtime/state/status_error_count")"
    assert_contains "idle check inspects mounts" "$(/bin/cat "$mount_calls")" "called"
    assert_contains "stale mount triggers actionable alert" "$(/bin/cat "$alerter_record")" "Attempt Repair"
}

test_log_rotation_is_bounded() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    /bin/mkdir -p "$runtime/logs" "$runtime/state"
    /usr/bin/printf 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n' \
        >"$runtime/logs/monitor.log"

    idle_fixture="$TMP_ROOT/rotate-idle"
    empty_mounts="$TMP_ROOT/rotate-mounts"
    alerter_record="$TMP_ROOT/rotate-alerts"
    mount_calls="$TMP_ROOT/rotate-mount-calls"
    output="$TMP_ROOT/rotate.out"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    : >"$empty_mounts"
    : >"$alerter_record"
    : >"$mount_calls"

    export TMSM_LOG_LIMIT_BYTES=64
    run_fake_cli "$output" "$idle_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
    status=$?
    unset TMSM_LOG_LIMIT_BYTES

    assert_status "check succeeds while rotating log" 0 "$status"
    assert_file_exists "one compressed rotation is created" "$runtime/logs/monitor.log.1.gz"
    rotated_text=$(/usr/bin/gzip -dc "$runtime/logs/monitor.log.1.gz")
    assert_contains "rotation retains previous active log" "$rotated_text" "AAAAAAAA"
    active_text=$(/bin/cat "$runtime/logs/monitor.log")
    assert_contains "active log continues with current event" "$active_text" "event=check_clean"

    /usr/bin/printf 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB\n' \
        >"$runtime/logs/monitor.log"
    export TMSM_LOG_LIMIT_BYTES=64
    run_fake_cli "$output" "$idle_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --check
    status=$?
    unset TMSM_LOG_LIMIT_BYTES
    assert_status "second rotation succeeds" 0 "$status"
    rotated_text=$(/usr/bin/gzip -dc "$runtime/logs/monitor.log.1.gz")
    assert_contains "second rotation replaces prior archive" "$rotated_text" "BBBBBBBB"
    rotation_count=$(/usr/bin/find "$runtime/logs" -maxdepth 1 -name 'monitor.log.*.gz' -type f | /usr/bin/wc -l | /usr/bin/tr -d ' ')
    assert_equals "only one compressed rotation exists" "1" "$rotation_count"
}

test_repair_safety_and_normal_unmount() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    running_fixture="$TMP_ROOT/repair-running"
    unknown_fixture="$TMP_ROOT/repair-unknown"
    idle_fixture="$TMP_ROOT/repair-idle"
    stale_mounts="$TMP_ROOT/repair-mounts"
    empty_mounts="$TMP_ROOT/repair-empty"
    alerter_record="$TMP_ROOT/repair-alerts"
    mount_calls="$TMP_ROOT/repair-mount-calls"
    diskutil_record="$TMP_ROOT/repair-diskutil"
    output="$TMP_ROOT/repair.out"
    /usr/bin/printf '    Running = 1;\n' >"$running_fixture"
    /usr/bin/printf '    Percent = 0;\n' >"$unknown_fixture"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    /usr/bin/printf '%s\n' \
        '/dev/disk3s5@/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Backups.backupdb/Example Mac/2026-07-30-081204/Data (apfs, local, read-only)' \
        >"$stale_mounts"
    : >"$empty_mounts"
    : >"$alerter_record"
    : >"$mount_calls"
    : >"$diskutil_record"

    export FAKE_DISKUTIL_RECORD="$diskutil_record"
    run_fake_cli "$output" "$running_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --repair
    assert_status "repair refuses while Time Machine runs" 3 "$?"
    assert_equals "running refusal never calls diskutil" "" "$(/bin/cat "$diskutil_record")"

    run_fake_cli "$output" "$unknown_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --repair
    assert_status "repair refuses unknown Time Machine status" 4 "$?"
    assert_equals "unknown refusal never calls diskutil" "" "$(/bin/cat "$diskutil_record")"

    run_fake_cli "$output" "$idle_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --repair
    assert_status "repair with no current mount is a no-op" 0 "$?"
    assert_equals "no-mount repair never calls diskutil" "" "$(/bin/cat "$diskutil_record")"

    export FAKE_DISKUTIL_CLEAR_MOUNTS=1
    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --repair
    success_status=$?
    unset FAKE_DISKUTIL_CLEAR_MOUNTS
    assert_status "normal unmount repair succeeds" 0 "$success_status"
    diskutil_text=$(/bin/cat "$diskutil_record")
    assert_contains "repair calls only normal unmount" "$diskutil_text" "unmount /Volumes/com.apple.TimeMachine.localsnapshots/"
    case "$diskutil_text" in
        *force*|*delete*|*sudo*) fail "repair command excludes dangerous operations" "$diskutil_text" ;;
        *) pass "repair command excludes dangerous operations" ;;
    esac

    /usr/bin/printf '%s\n' \
        '/dev/disk3s5@/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Still Mounted/Data (apfs, local, read-only)' \
        >"$stale_mounts"
    export FAKE_DISKUTIL_EXIT=1
    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --repair
    failed_status=$?
    unset FAKE_DISKUTIL_EXIT FAKE_DISKUTIL_RECORD
    assert_status "failed normal unmount returns 5" 5 "$failed_status"
}

test_partial_repair_reports_remaining_mounts() {
    remove_test_tree "$TMP_ROOT/runtime"
    idle_fixture="$TMP_ROOT/partial-idle"
    stale_mounts="$TMP_ROOT/partial-mounts"
    alerter_record="$TMP_ROOT/partial-alerts"
    mount_calls="$TMP_ROOT/partial-mount-calls"
    diskutil_record="$TMP_ROOT/partial-diskutil"
    output="$TMP_ROOT/partial.out"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    /usr/bin/printf '%s\n' \
        '/dev/fake-a on /Volumes/com.apple.TimeMachine.localsnapshots/Mount A/Data (apfs, local, read-only)' \
        '/dev/fake-b on /Volumes/com.apple.TimeMachine.localsnapshots/Mount B/Data (apfs, local, read-only)' >"$stale_mounts"
    : >"$alerter_record"
    : >"$mount_calls"
    : >"$diskutil_record"
    export FAKE_DISKUTIL_RECORD="$diskutil_record" FAKE_DISKUTIL_FAIL_PATH='Mount B' FAKE_DISKUTIL_CLEAR_MOUNTS=1
    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --repair
    partial_status=$?
    unset FAKE_DISKUTIL_RECORD FAKE_DISKUTIL_FAIL_PATH FAKE_DISKUTIL_CLEAR_MOUNTS
    assert_status "partial repair returns 5" 5 "$partial_status"
    diskutil_text=$(/bin/cat "$diskutil_record")
    assert_contains "partial repair attempts Mount A" "$diskutil_text" 'unmount /Volumes/com.apple.TimeMachine.localsnapshots/Mount A/Data'
    assert_contains "partial repair attempts Mount B" "$diskutil_text" 'unmount /Volumes/com.apple.TimeMachine.localsnapshots/Mount B/Data'
    assert_contains "partial repair reports one remaining mount" "$(/bin/cat "$output")" 'Repair incomplete: 1 mounted snapshot(s) remain.'
    case "$diskutil_text" in
        *force*) fail "partial repair never forces unmount" "$diskutil_text" ;;
        *) pass "partial repair never forces unmount" ;;
    esac
}

test_notification_action_rechecks_and_repairs() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    idle_fixture="$TMP_ROOT/action-idle"
    stale_mounts="$TMP_ROOT/action-mounts"
    alerter_record="$TMP_ROOT/action-alerts"
    mount_calls="$TMP_ROOT/action-mount-calls"
    diskutil_record="$TMP_ROOT/action-diskutil"
    output="$TMP_ROOT/action.out"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    /usr/bin/printf '%s\n' \
        '/dev/disk3s5@/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Action Test/Data (apfs, local, read-only)' \
        >"$stale_mounts"
    : >"$alerter_record"
    : >"$mount_calls"
    : >"$diskutil_record"

    export FAKE_ALERTER_RESPONSE="Attempt Repair"
    export FAKE_DISKUTIL_RECORD="$diskutil_record"
    export FAKE_DISKUTIL_CLEAR_MOUNTS=1
    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --check
    status=$?
    unset FAKE_ALERTER_RESPONSE FAKE_DISKUTIL_RECORD FAKE_DISKUTIL_CLEAR_MOUNTS

    assert_status "notification repair action completes successfully" 0 "$status"
    assert_contains "notification action invokes normal repair" "$(/bin/cat "$diskutil_record")" "unmount /Volumes/com.apple.TimeMachine.localsnapshots/Action Test/Data"
}

test_status_and_notification_self_test() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    /bin/mkdir -p "$runtime/state"
    /usr/bin/printf '2\n' >"$runtime/state/running_skip_count"
    /usr/bin/printf '0\n' >"$runtime/state/status_error_count"

    idle_fixture="$TMP_ROOT/status-idle"
    stale_mounts="$TMP_ROOT/status-mounts"
    alerter_record="$TMP_ROOT/status-alerts"
    mount_calls="$TMP_ROOT/status-mount-calls"
    output="$TMP_ROOT/status-cli.out"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    /usr/bin/printf '%s\n' \
        '/dev/disk3s5@/Data on /Volumes/com.apple.TimeMachine.localsnapshots/Status Test/Data (apfs, local, read-only)' \
        >"$stale_mounts"
    : >"$alerter_record"
    : >"$mount_calls"

    export TMSM_TEST_HOME="$TMP_ROOT/status-home"
    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --status
    status_exit=$?
    unset TMSM_TEST_HOME
    assert_status "--status exits successfully" 0 "$status_exit"
    status_text=$(/bin/cat "$output")
    assert_contains "--status reports Time Machine state" "$status_text" "Time Machine status: idle"
    assert_contains "--status reports mounted snapshot count" "$status_text" "Mounted local snapshots: 1"
    assert_contains "--status reports mounted snapshot path" "$status_text" "/Volumes/com.apple.TimeMachine.localsnapshots/Status Test/Data"
    assert_contains "--status reports running skip counter" "$status_text" "Running skip count: 2"
    assert_contains "--status prints exact repair command" "$status_text" "$TMP_ROOT/status-home/Library/Scripts/tm-snapshot-monitor --repair"

    run_fake_cli "$output" "$idle_fixture" "$stale_mounts" "$alerter_record" "$mount_calls" --test-notification
    assert_status "--test-notification exits successfully" 0 "$?"
    notification_args=$(/bin/cat "$alerter_record")
    assert_contains "test notification is clearly labeled" "$notification_args" "Time Machine Snapshot Monitor test"
    case "$notification_args" in
        *"Attempt Repair"*) fail "test notification has no repair action" "$notification_args" ;;
        *) pass "test notification has no repair action" ;;
    esac
}

test_notification_failure_records_real_status() {
    runtime="$TMP_ROOT/runtime"
    remove_test_tree "$runtime"
    idle_fixture="$TMP_ROOT/notification-failure-idle"
    empty_mounts="$TMP_ROOT/notification-failure-mounts"
    alerter_record="$TMP_ROOT/notification-failure-alerts"
    mount_calls="$TMP_ROOT/notification-failure-mount-calls"
    output="$TMP_ROOT/notification-failure.out"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    : >"$empty_mounts"
    : >"$alerter_record"
    : >"$mount_calls"

    export FAKE_ALERTER_EXIT=9
    run_fake_cli "$output" "$idle_fixture" "$empty_mounts" "$alerter_record" "$mount_calls" --test-notification
    failure_status=$?
    unset FAKE_ALERTER_EXIT

    assert_status "failed test notification returns dependency error" 6 "$failure_status"
    assert_contains "failed notification logs actual exit status" "$(/bin/cat "$runtime/logs/monitor.log")" "status=9"
}

test_dependency_failures_are_reported() {
    runtime="$TMP_ROOT/runtime"
    /bin/mkdir -p "$runtime/state"
    output="$TMP_ROOT/dependency-failure.out"
    export FAKE_MOUNT_EXIT=9
    run_cli "$output" --check
    assert_status "mount failure fails check" 6 "$?"
    run_cli "$output" --status
    assert_status "mount failure fails status" 6 "$?"
    run_cli "$output" --repair
    assert_status "mount failure refuses repair" 6 "$?"
    unset FAKE_MOUNT_EXIT
    assert_contains "mount failure is logged" "$(/bin/cat "$runtime/logs/monitor.log")" "event=mount_failed"

    /usr/bin/printf '3\n' >"$runtime/state/running_skip_count"
    running="$TMP_ROOT/dependency-running"
    /usr/bin/printf '    Running = 1;\n' >"$running"
    export FAKE_TMUTIL_OUTPUT="$running" FAKE_ALERTER_EXIT=9
    run_cli "$output" --check
    assert_status "counter notification failure fails check" 6 "$?"
    unset FAKE_TMUTIL_OUTPUT
    assert_contains "counter notification failure is logged" "$(/bin/cat "$runtime/logs/monitor.log")" "kind=running status=9"
    run_cli "$output" --repair
    assert_status "repair result notification failure fails repair" 6 "$?"
    unset FAKE_ALERTER_EXIT
    assert_contains "repair notification failure is logged" "$(/bin/cat "$runtime/logs/monitor.log")" "kind=repair status=9"

    stale="$TMP_ROOT/notification-stale"
    /usr/bin/printf '%s\n' '/dev/fake on /Volumes/com.apple.TimeMachine.localsnapshots/Synthetic/Data (apfs, local)' >"$stale"
    export FAKE_ALERTER_EXIT=9 FAKE_MOUNT_OUTPUT="$stale"
    run_cli "$output" --check
    assert_status "stale notification failure fails check" 6 "$?"
    assert_contains "stale notification failure is logged" "$(/bin/cat "$runtime/logs/monitor.log")" "kind=stale status=9"
    unset FAKE_ALERTER_EXIT FAKE_MOUNT_OUTPUT

    export FAKE_TMUTIL_EXIT=9
    run_cli "$output" --status
    assert_status "unknown status fails status command" 6 "$?"
    unset FAKE_TMUTIL_EXIT
}

test_hung_commands_are_bounded() {
    runtime="$TMP_ROOT/runtime"
    output="$TMP_ROOT/hang.out"
    pidfile="$TMP_ROOT/hang-pid"
    export TMSM_COMMAND_TIMEOUT=1 FAKE_TMUTIL_HANG_PID="$pidfile"
    started=$(/bin/date +%s)
    run_cli "$output" --repair
    result=$?
    elapsed=$(( $(/bin/date +%s) - started ))
    assert_status "hung status refuses repair" 4 "$result"
    [ "$elapsed" -lt 4 ] && pass "hung status returns promptly" || fail "hung status returns promptly" "elapsed=$elapsed"
    if /bin/kill -0 "$(/bin/cat "$pidfile")" 2>/dev/null; then
        fail "timed-out status child exits"
    else
        pass "timed-out status child exits"
    fi
    unset FAKE_TMUTIL_HANG_PID
    stale="$TMP_ROOT/hang-mounts"
    /usr/bin/printf '%s\n' '/dev/fake on /Volumes/com.apple.TimeMachine.localsnapshots/Synthetic/Data (apfs, local)' >"$stale"
    export FAKE_MOUNT_OUTPUT="$stale" FAKE_DISKUTIL_HANG_PID="$pidfile"
    started=$(/bin/date +%s)
    run_cli "$output" --repair
    result=$?
    elapsed=$(( $(/bin/date +%s) - started ))
    assert_status "hung unmount reports incomplete repair" 5 "$result"
    [ "$elapsed" -lt 4 ] && pass "hung unmount returns promptly" || fail "hung unmount returns promptly" "elapsed=$elapsed"
    if /bin/kill -0 "$(/bin/cat "$pidfile")" 2>/dev/null; then
        fail "timed-out unmount child exits"
    else
        pass "timed-out unmount child exits"
    fi
    assert_contains "hung unmount is logged" "$(/bin/cat "$runtime/logs/monitor.log")" "status=124"
    unset TMSM_COMMAND_TIMEOUT FAKE_MOUNT_OUTPUT FAKE_DISKUTIL_HANG_PID
}

test_installer_and_uninstaller_are_idempotent() {
    test_home="$TMP_ROOT/install-home"
    runtime="$test_home/Library/Application Support/TimeMachineSnapshotMonitor"
    install_dir="$test_home/Library/Scripts/time_machine_snapshot_monitor"
    backup_root="$test_home/deployment-backups"
    public_link="$test_home/Library/Scripts/tm-snapshot-monitor"
    plist="$test_home/Library/LaunchAgents/local.time-machine-snapshot-monitor.plist"
    launchctl_record="$TMP_ROOT/install-launchctl"
    plutil_record="$TMP_ROOT/install-plutil"
    alerter_record="$TMP_ROOT/install-alerter"
    idle_fixture="$TMP_ROOT/install-idle"
    empty_mounts="$TMP_ROOT/install-mounts"
    output="$TMP_ROOT/install.out"
    /bin/mkdir -p "$test_home/Library/Scripts" "$test_home/Library/LaunchAgents"
    /bin/chmod 755 "$test_home/Library/Scripts" "$test_home/Library/LaunchAgents"
    /usr/bin/printf '    Running = 0;\n' >"$idle_fixture"
    : >"$empty_mounts"
    : >"$launchctl_record"
    : >"$plutil_record"
    : >"$alerter_record"

    run_initial_install() {
    /usr/bin/env \
        TMSM_HOME="$test_home" \
        TMSM_RUNTIME_DIR="$runtime" \
        TMSM_INSTALL_DIR="$install_dir" \
        TMSM_BACKUP_ROOT="$backup_root" \
        TMSM_PUBLIC_LINK="$public_link" \
        TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        PLUTIL_BIN="$FAKE_BIN/plutil" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" \
        MOUNT_BIN="$FAKE_BIN/mount" \
        FAKE_TMUTIL_OUTPUT="$idle_fixture" \
        FAKE_MOUNT_OUTPUT="$empty_mounts" \
        FAKE_LAUNCHCTL_RECORD="$launchctl_record" \
        FAKE_PLUTIL_RECORD="$plutil_record" \
        FAKE_ALERTER_RECORD="$alerter_record" \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    }
    printf '\nSynthetic unpublished edit\n' >> "$PROJECT_DIR/README.md"
    git -C "$repo" add time_machine_snapshot_monitor/README.md || exit 1
    run_initial_install
    assert_status "installer refuses staged distribution edits" 6 "$?"
    [ ! -e "$install_dir" ] || fail "unpublished installer created destination"
    git -C "$repo" restore --staged --worktree time_machine_snapshot_monitor/README.md || exit 1
    run_initial_install
    install_status=$?
    assert_status "installer succeeds in fake home" 0 "$install_status"
    assert_file_exists \
        "installer deploys monitor command" \
        "$install_dir/bin/tm-snapshot-monitor"
    if /usr/bin/cmp -s \
        "$PROJECT_DIR/lib/tm_snapshot_monitor.sh" \
        "$install_dir/lib/tm_snapshot_monitor.sh"; then
        pass "installer deploys monitor library byte-for-byte"
    else
        fail "installer deploys monitor library byte-for-byte"
    fi
    if [ -L "$public_link" ]; then
        pass "installer creates public symlink"
    else
        fail "installer creates public symlink" "missing symlink: $public_link"
    fi
    canonical_install_dir=$(CDPATH= cd -- "$install_dir" && /bin/pwd -P)
    assert_equals \
        "public symlink targets installed command" \
        "$canonical_install_dir/bin/tm-snapshot-monitor" \
        "$(/usr/bin/readlink "$public_link")"
    assert_file_exists "installer writes LaunchAgent plist" "$plist"
    plist_text=$(/bin/cat "$plist" 2>/dev/null)
    assert_contains "LaunchAgent schedules minute 45" "$plist_text" "<integer>45</integer>"
    case "$plist_text" in
        *RunAtLoad*|*KeepAlive*|*--repair*) fail "LaunchAgent remains alert-only" "$plist_text" ;;
        *) pass "LaunchAgent remains alert-only" ;;
    esac
    assert_contains "installer bootstraps user job" "$(/bin/cat "$launchctl_record")" "bootstrap"
    scripts_mode=$(/usr/bin/stat -f '%Lp' "$test_home/Library/Scripts")
    agents_mode=$(/usr/bin/stat -f '%Lp' "$test_home/Library/LaunchAgents")
    assert_equals "installer preserves existing Scripts directory mode" "755" "$scripts_mode"
    assert_equals "installer preserves existing LaunchAgents directory mode" "755" "$agents_mode"

    /bin/mkdir -p "$backup_root/time-machine-snapshot-monitor.old-a" "$backup_root/time-machine-snapshot-monitor.old-b" "$backup_root/time-machine-snapshot-monitor.old-c" "$backup_root/unrelated"
    for old in a b c; do
        /usr/bin/printf 'invented backup\n' >"$backup_root/time-machine-snapshot-monitor.old-$old/payload"
        /usr/bin/touch -t 202001010000 "$backup_root/time-machine-snapshot-monitor.old-$old"
    done
    /bin/ln -s "$backup_root/unrelated" "$backup_root/time-machine-snapshot-monitor.link"
    /usr/bin/printf 'synthetic installed drift\n' >"$install_dir/README.md"
    /usr/bin/env \
        TMSM_HOME="$test_home" TMSM_RUNTIME_DIR="$runtime" TMSM_INSTALL_DIR="$install_dir" \
        TMSM_BACKUP_ROOT="$backup_root" TMSM_PUBLIC_LINK="$public_link" TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" LAUNCHCTL_BIN="$FAKE_BIN/launchctl" PLUTIL_BIN="$FAKE_BIN/plutil" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" MOUNT_BIN="$FAKE_BIN/mount" \
        FAKE_TMUTIL_OUTPUT="$idle_fixture" FAKE_MOUNT_OUTPUT="$empty_mounts" FAKE_PLUTIL_EXIT=1 \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    assert_status "failed setup restores prior source" 6 "$?"
    assert_contains "failed setup preserves installed drift" "$(/bin/cat "$install_dir/README.md")" "synthetic installed drift"
    for old in a b c; do
        assert_contains "failed setup preserves old backup $old" "$(/bin/cat "$backup_root/time-machine-snapshot-monitor.old-$old/payload")" "invented backup"
    done
    for empty in "$backup_root"/time-machine-snapshot-monitor.*; do
        [ -d "$empty" ] && [ ! -L "$empty" ] && /bin/rmdir "$empty" 2>/dev/null || :
    done
    /usr/bin/env \
        TMSM_HOME="$test_home" \
        TMSM_RUNTIME_DIR="$runtime" \
        TMSM_INSTALL_DIR="$install_dir" \
        TMSM_BACKUP_ROOT="$backup_root" \
        TMSM_PUBLIC_LINK="$public_link" \
        TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        PLUTIL_BIN="$FAKE_BIN/plutil" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" \
        MOUNT_BIN="$FAKE_BIN/mount" \
        FAKE_TMUTIL_OUTPUT="$idle_fixture" \
        FAKE_MOUNT_OUTPUT="$empty_mounts" \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    assert_status "installer updates a changed installed source tree" 0 "$?"
    [ ! -e "$backup_root/time-machine-snapshot-monitor.old-a" ] && [ ! -e "$backup_root/time-machine-snapshot-monitor.old-b" ] && [ -f "$backup_root/time-machine-snapshot-monitor.old-c/payload" ] && [ -L "$backup_root/time-machine-snapshot-monitor.link" ] && [ -d "$backup_root/unrelated" ] && pass "reinstall retains newest two real backups" || fail "reinstall retains newest two real backups"
    if /usr/bin/cmp -s "$PROJECT_DIR/README.md" "$install_dir/README.md"; then
        pass "installer restores repository bytes after installed drift"
    else
        fail "installer restores repository bytes after installed drift"
    fi
    backup_readme=$(
        /usr/bin/find "$backup_root" \
            -path '*/time_machine_snapshot_monitor/README.md' \
            -type f -print -quit
    )
    assert_file_exists "installer backs up changed installed source" "$backup_readme"
    assert_contains \
        "deployment backup preserves previous installed bytes" \
        "$(/bin/cat "$backup_readme")" \
        "synthetic installed drift"

    linked_root="$test_home/linked-backups"
    /bin/ln -s "$backup_root" "$linked_root"
    /bin/mkdir "$backup_root/time-machine-snapshot-monitor.extra"
    /usr/bin/printf 'invented protected\n' >"$backup_root/time-machine-snapshot-monitor.extra/payload"
    /usr/bin/printf 'synthetic second drift\n' >"$install_dir/README.md"
    before_linked=$(/bin/ls -A "$backup_root")
    /usr/bin/env \
        TMSM_HOME="$test_home" TMSM_RUNTIME_DIR="$runtime" TMSM_INSTALL_DIR="$install_dir" \
        TMSM_BACKUP_ROOT="$linked_root" TMSM_PUBLIC_LINK="$public_link" TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" LAUNCHCTL_BIN="$FAKE_BIN/launchctl" PLUTIL_BIN="$FAKE_BIN/plutil" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" MOUNT_BIN="$FAKE_BIN/mount" \
        FAKE_TMUTIL_OUTPUT="$idle_fixture" FAKE_MOUNT_OUTPUT="$empty_mounts" \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    assert_status "linked backup root refuses deployment" 6 "$?"
    assert_contains "linked root refusal identifies path" "$(/bin/cat "$output")" "linked backup path"
    assert_equals "linked root target membership is unchanged" "$before_linked" "$(/bin/ls -A "$backup_root")"
    assert_contains "linked root preserves old backup" "$(/bin/cat "$backup_root/time-machine-snapshot-monitor.old-c/payload")" "invented backup"
    assert_contains "linked root preserves target contents" "$(/bin/cat "$backup_root/time-machine-snapshot-monitor.extra/payload")" "invented protected"
    /usr/bin/env \
        TMSM_HOME="$test_home" TMSM_RUNTIME_DIR="$runtime" TMSM_INSTALL_DIR="$install_dir" \
        TMSM_BACKUP_ROOT="$linked_root/" TMSM_PUBLIC_LINK="$public_link" TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" LAUNCHCTL_BIN="$FAKE_BIN/launchctl" PLUTIL_BIN="$FAKE_BIN/plutil" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" MOUNT_BIN="$FAKE_BIN/mount" \
        FAKE_TMUTIL_OUTPUT="$idle_fixture" FAKE_MOUNT_OUTPUT="$empty_mounts" \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    assert_status "linked backup root with trailing slash refuses deployment" 6 "$?"
    assert_equals "trailing slash leaves target membership unchanged" "$before_linked" "$(/bin/ls -A "$backup_root")"

    /usr/bin/env \
        TMSM_HOME="$test_home" \
        TMSM_RUNTIME_DIR="$runtime" \
        TMSM_INSTALL_DIR="$install_dir" \
        TMSM_BACKUP_ROOT="$backup_root" \
        TMSM_PUBLIC_LINK="$public_link" \
        TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        PLUTIL_BIN="$FAKE_BIN/plutil" \
        TMUTIL_BIN="$FAKE_BIN/tmutil" \
        MOUNT_BIN="$FAKE_BIN/mount" \
        FAKE_TMUTIL_OUTPUT="$idle_fixture" \
        FAKE_MOUNT_OUTPUT="$empty_mounts" \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    assert_status "installer is safe to rerun without source drift" 0 "$?"

    marker="$runtime/logs/preserve-me"
    /usr/bin/printf 'preserve\n' >"$marker"
    /usr/bin/env \
        TMSM_HOME="$test_home" \
        TMSM_RUNTIME_DIR="$runtime" \
        TMSM_INSTALL_DIR="$install_dir" \
        TMSM_PUBLIC_LINK="$public_link" \
        TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        FAKE_LAUNCHCTL_RECORD="$launchctl_record" \
        "$PROJECT_DIR/uninstall.sh" >"$output" 2>&1
    assert_status "default uninstaller succeeds" 0 "$?"
    if [ ! -e "$plist" ] && [ ! -L "$public_link" ]; then
        pass "default uninstaller removes job and public link"
    else
        fail "default uninstaller removes job and public link"
    fi
    assert_file_exists "default uninstaller preserves runtime logs" "$marker"

    /usr/bin/env \
        TMSM_HOME="$test_home" TMSM_RUNTIME_DIR="$test_home/Library" \
        TMSM_INSTALL_DIR="$install_dir" TMSM_PUBLIC_LINK="$public_link" TMSM_PLIST_PATH="$plist" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        "$PROJECT_DIR/uninstall.sh" --purge >"$output" 2>&1
    assert_status "purge refuses unsafe runtime path" 6 "$?"
    assert_contains "unsafe purge explains refusal" "$(/bin/cat "$output")" 'Refusing unsafe purge path'
    if [ -d "$test_home/Library/Scripts" ]; then
        pass "unsafe purge preserves Scripts directory"
    else
        fail "unsafe purge preserves Scripts directory"
    fi

    /usr/bin/env \
        TMSM_HOME="$test_home" \
        TMSM_RUNTIME_DIR="$runtime" \
        TMSM_INSTALL_DIR="$install_dir" \
        TMSM_PUBLIC_LINK="$public_link" \
        TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        "$PROJECT_DIR/uninstall.sh" --purge >"$output" 2>&1
    assert_status "purging uninstaller succeeds" 0 "$?"
    if [ ! -e "$runtime" ]; then
        pass "purging uninstaller removes only runtime directory"
    else
        fail "purging uninstaller removes only runtime directory" "runtime still exists"
    fi
    assert_file_exists "purge preserves installed command" "$install_dir/bin/tm-snapshot-monitor"
}

test_installer_refuses_unrelated_public_file() {
    test_home="$TMP_ROOT/refuse-home"
    runtime="$test_home/Library/Application Support/TimeMachineSnapshotMonitor"
    install_dir="$test_home/Library/Scripts/time_machine_snapshot_monitor"
    public_link="$test_home/Library/Scripts/tm-snapshot-monitor"
    plist="$test_home/Library/LaunchAgents/local.time-machine-snapshot-monitor.plist"
    output="$TMP_ROOT/refuse.out"
    /bin/mkdir -p "$test_home/Library/Scripts" "$test_home/Library/LaunchAgents"
    /usr/bin/printf 'do not overwrite\n' >"$public_link"

    /usr/bin/env \
        TMSM_HOME="$test_home" \
        TMSM_RUNTIME_DIR="$runtime" \
        TMSM_INSTALL_DIR="$install_dir" \
        TMSM_PUBLIC_LINK="$public_link" \
        TMSM_PLIST_PATH="$plist" \
        ALERTER_BIN="$FAKE_BIN/alerter" \
        LAUNCHCTL_BIN="$FAKE_BIN/launchctl" \
        PLUTIL_BIN="$FAKE_BIN/plutil" \
        "$PROJECT_DIR/install.sh" >"$output" 2>&1
    assert_status "installer refuses unrelated public file" 6 "$?"
    assert_equals "installer preserves unrelated public file" "do not overwrite" "$(/bin/cat "$public_link")"
}

test_help_contract
test_unknown_argument_contract
test_no_argument_dispatches_check
test_tm_status_tristate
test_snapshot_mount_filtering
test_hourly_skip_counters_and_alert_thresholds
test_unknown_status_counter_alerts_on_fourth_check
test_idle_resets_counters_and_detects_stale_mount
test_log_rotation_is_bounded
test_repair_safety_and_normal_unmount
test_partial_repair_reports_remaining_mounts
test_notification_action_rechecks_and_repairs
test_status_and_notification_self_test
test_notification_failure_records_real_status
test_dependency_failures_are_reported
test_hung_commands_are_bounded
test_installer_and_uninstaller_are_idempotent
test_installer_refuses_unrelated_public_file

/bin/echo "1..$((PASS_COUNT + FAIL_COUNT))"
/bin/echo "# pass=$PASS_COUNT fail=$FAIL_COUNT"

if [ "$FAIL_COUNT" -ne 0 ]; then
    exit 1
fi
