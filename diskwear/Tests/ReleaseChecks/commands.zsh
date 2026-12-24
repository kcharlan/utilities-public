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
"$cli" --version | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'
"$cli" --json | grep -q '"written":"18446744073709551619"'
[[ ! -e "$root/state" ]] || exit 1
"$cli" capture --note 'FAKE $(false)' >/dev/null
"$app" --capture > "$root/output"
[[ ! -s "$root/output" ]] || exit 1
[[ $(sqlite3 "$db" 'select count(*) from readings') == 2 ]] || exit 1
[[ $(sqlite3 "$db" 'select note from readings where id=1') == 'FAKE $(false)' ]] || exit 1
[[ $(stat -f %Lp "$db") == 600 && $(stat -f %Lp "$root/state") == 700 ]] || exit 1
if grep -r -a -q 'SYNTHETIC-SECRET' "$root/state" || grep -q -F '$(false)' "$root/state/Logs/events.jsonl"; then exit 1; fi
# A separate process owns the capture lock. Exit without explicit unlock to exercise kernel recovery.
perl -MFcntl=:flock -e 'open(my $lock,"<",$ARGV[0]) or die; flock($lock,LOCK_EX) or die; exit(system($ARGV[1],"capture") == 256 ? 0 : 1)' "$root/state/capture.lock" "$cli"
"$cli" capture >/dev/null
[[ $(sqlite3 "$db" 'select count(*) from readings') == 3 ]] || exit 1
echo 'Synthetic CLI, app entry, private storage and process lock passed.'
