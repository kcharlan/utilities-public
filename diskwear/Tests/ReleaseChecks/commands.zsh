#!/bin/zsh
set -euo pipefail
umask 077
root=$(mktemp -d "${TMPDIR%/}/diskwear-commands.XXXXXX")
trap 'rm -rf -- "$root"' EXIT
export DISKWEAR_TEST_ROOT="$root"
cli=.build/debug/diskwear
app=.build/debug/DiskWearApp
db="$root/state/DiskWear.sqlite"
cat > "$root/synthetic.json" <<'EOF'
{"smartctl":{"exit_status":0},"device":{"name":"/dev/disk999","protocol":"NVMe"},"model_name":"FAKE","serial_number":"SYNTHETIC-SECRET","smart_status":{"passed":true},"nvme_smart_health_information_log":{"data_units_written":18446744073709551619,"percentage_used":1,"critical_warning":0,"media_errors":0}}
EOF
"$cli" --help | grep -q capture
"$cli" open
ln -s "$PWD/$cli" "$root/linked-command"
"$root/linked-command" open
"$cli" --version | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'
"$cli" --json | grep -q '"written":"18446744073709551619"'
"$cli" status | grep -q '18,446,744,073,709,551,619 write units'
"$cli" history --series all --json | jq -e 'length == 0' >/dev/null
[[ ! -e "$root/state" ]] || exit 1
for command in verify storage 'backup --list' 'compact --dry-run' 'cleanup --dry-run' 'config list' 'doctor --verbose' logs; do
  "$cli" ${=command} --json | jq -e . >/dev/null
done
for command in 'backup --list --prune' 'logs --last 0' 'logs --level fake' 'logs --from 2023-02-29' 'logs --until 2020-01-01 --from 2021-01-01' 'config set logging.level debug --duration 169h' 'compact --dry-run --dry-run'; do
  rc=0
  "$cli" ${=command} >/dev/null 2>&1 || rc=$?
  [[ $rc == 2 ]] || exit 1
done
[[ ! -e "$root/state" ]] || exit 1
"$cli" capture --note 'FAKE $(false)' >/dev/null
"$app" --capture > "$root/output"
"$cli" history --last 1 --raw --json | jq -e 'length == 1 and .[0].id == "2"' >/dev/null
[[ ! -s "$root/output" ]] || exit 1
[[ $(sqlite3 "$db" 'select count(*) from readings') == 2 ]] || exit 1
[[ $(sqlite3 "$db" 'select note from readings where id=1') == 'FAKE $(false)' ]] || exit 1
[[ $(stat -f %Lp "$db") == 600 && $(stat -f %Lp "$root/state") == 700 ]] || exit 1
if grep -r -a -q 'SYNTHETIC-SECRET' "$root/state" || grep -q -F '$(false)' "$root/state/Logs/events.jsonl"; then exit 1; fi
# A separate process owns the capture lock. Exit without explicit unlock to exercise kernel recovery.
perl -MFcntl=:flock -e 'open(my $lock,"<",$ARGV[0]) or die; flock($lock,LOCK_EX) or die; exit(system($ARGV[1],"capture") == 256 ? 0 : 1)' "$root/state/capture.lock" "$cli" 2>"$root/busy"
[[ $(<"$root/busy") == 'Disk Wear is busy.' ]] || { cat "$root/busy" >&2; exit 1; }
"$cli" capture >/dev/null
[[ $(sqlite3 "$db" 'select count(*) from readings') == 3 ]] || exit 1
echo 'Synthetic CLI, app entry, private storage and process lock passed.'
"$cli" backup --verify-all --json | jq -e '.files|length==1' >/dev/null
saved=$("$cli" backup)
"$cli" verify "$saved" | grep -q 'readings 3'
"$cli" restore "$saved" --dry-run | grep -q SHA-256
before=$(shasum -a 256 "$db")
rc=0
"$cli" restore "$saved" </dev/null >/dev/null 2>&1 || rc=$?
[[ $rc == 1 && $(shasum -a 256 "$db") == "$before" ]] || exit 1
"$cli" config set logging.level debug --duration 2h >/dev/null
[[ $("$cli" config get logging.level) == debug ]] || exit 1
"$cli" logs --last 1 --json | jq -e 'length==1' >/dev/null
archive=$("$cli" diagnostics export)
unzip -tqq "$archive"
if unzip -p "$archive" | grep -E 'SYNTHETIC-SECRET|false\)|/dev/disk|DiskWear.sqlite'; then exit 1; fi
"$cli" config set logging.fileMiB 1 >/dev/null
"$cli" logs --follow --last 1 > "$root/follow" &
follower=$!
trap 'kill -TERM "$follower" 2>/dev/null || true; wait "$follower" 2>/dev/null || true; rm -rf -- "$root"' EXIT
for i in {1..100}; do [[ -s "$root/follow" ]] && break; sleep 0.05; done
[[ -s "$root/follow" ]] || exit 1
perl -e 'print "\n" x 1048576' >> "$root/state/Logs/events.jsonl"
"$cli" config set storage.warningMiB off >/dev/null
for i in {1..100}; do grep -q storage.warningMiB "$root/follow" && break; sleep 0.05; done
grep -q storage.warningMiB "$root/follow"
[[ $(find "$root/state/Logs" -name '*.gz' | wc -l) -gt 0 ]] || exit 1
kill -INT "$follower"
wait "$follower"
trap 'rm -rf -- "$root"' EXIT
echo 'Recovery CLI preserved history, verified snapshots and diagnostics, and stopped follow cleanly.'
# Abrupt exits skip Swift catch/defer and force the next process to reconcile from disk.
for phase in beforeReservation reserved created registered midSnapshot snapshot beforeRename published verifyFinal; do
  export DISKWEAR_TEST_ROOT="$root/crash-$phase"
  mkdir "$DISKWEAR_TEST_ROOT"
  cp "$root/synthetic.json" "$DISKWEAR_TEST_ROOT/synthetic.json"
  state="$DISKWEAR_TEST_ROOT/state"
  automatic="$state/Backups/Automatic"
  for attempt in 1 2; do
    rc=0
    DISKWEAR_TEST_CRASH_PHASE="$phase" "$cli" capture >/dev/null || rc=$?
    [[ $rc == 88 ]] || exit 1
    [[ $(find "$automatic" -type f | wc -l) -le 1 ]] || exit 1
    if [[ $phase == created ]]; then
      # Simulate explicit owner resolution of the unregistered empty file.
      partial=$(jq -r .automatic.partial "$state/Recovery.json")
      [[ $partial == .*\.partial && $partial != */* && -f "$automatic/$partial" && ! -s "$automatic/$partial" ]] || exit 1
      rm -- "$automatic/$partial"
    fi
    if [[ $phase == published ]]; then phase=verifyFinal; fi
  done
  "$cli" capture >/dev/null
  "$cli" backup --verify-all --json | jq -e '.files|length==1' >/dev/null
  [[ $(sqlite3 "$state/DiskWear.sqlite" 'select count(*) from readings') == 3 ]] || exit 1
  [[ $(find "$automatic" -type f | wc -l) -eq 1 ]] || exit 1
done
echo 'Repeated abrupt exits left no lost history, duplicate backups or unexpected removals.'
