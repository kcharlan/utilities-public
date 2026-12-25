#!/bin/zsh
set -euo pipefail
umask 077
root=$(mktemp -d "$TMPDIR/diskwear-job.XXXXXX")
trap 'rm -rf -- "$root"' EXIT
cli=.build/debug/diskwear
app=.build/debug/DiskWearApp
export DISKWEAR_TEST_ROOT="$root" DISKWEAR_TEST_ZONE=UTC DISKWEAR_TEST_NOW=0
state="$root/state"
db="$state/DiskWear.sqlite"
plist="$root/LaunchAgents/local.diskwear.capture.plist"
expect_code() {
  local want="$1" rc=0
  shift
  "$@" > "$root/stdout" 2> "$root/stderr" || rc=$?
  if [[ "$rc" != "$want" ]]; then
    echo "Expected $want, got $rc from $*" >&2
    cat "$root/stderr" >&2
    exit 1
  fi
}
job() { "$cli" schedule "$@" }
generation() { jq -r .generation "$state/Registration.json" }
cat > "$root/synthetic.json" <<'EOF'
{"smartctl":{"exit_status":0},"device":{"name":"/dev/disk999","protocol":"NVMe"},"model_name":"FAKE","serial_number":"SYNTHETIC","smart_status":{"passed":true},"nvme_smart_health_information_log":{"data_units_written":12345,"percentage_used":1,"critical_warning":0,"media_errors":0}}
EOF
for invalid in 'install --every 5h' 'install --daily --at 23:60' 'update' 'install --at 10:00' 'update --every 1h --at 10:00' 'status --json --json' 'run --daily' 'remove --force'; do
  expect_code 2 job $=invalid
done
job status --json | jq -e '.message=="Not installed"' >/dev/null
job remove >/dev/null
[[ ! -e "$state" ]] || exit 1
touch "$root/invalid"
expect_code 1 job install
rm "$root/invalid"
touch "$root/loaded"
expect_code 1 job install
[[ -f "$root/loaded" ]] || exit 1
rm "$root/loaded"
mkdir "$root/LaunchAgents"
echo foreign > "$plist"
expect_code 1 job install
grep -q foreign "$plist"
rm "$plist"
DISKWEAR_TEST_JOB_CRASH=reserved expect_code 89 job install
partial="$root/LaunchAgents/.$(jq -r .intended.generation "$state/RegistrationTransition.json").partial"
[[ -f "$partial" && ! -s "$partial" ]] || exit 1
echo 'FAKE unproven file' > "$partial"
expect_code 1 job remove
grep -Fq "$partial" "$root/stderr"
[[ $(<"$partial") == 'FAKE unproven file' && -f "$state/RegistrationTransition.json" ]] || exit 1
mv "$partial" "$root/preserved"
job remove
[[ ! -e "$state/RegistrationTransition.json" ]] || exit 1
DISKWEAR_TEST_JOB_CRASH=bootstrap expect_code 89 job install
[[ -f "$root/loaded" && -f "$plist" && ! -f "$state/Registration.json" ]] || exit 1
expect_code 1 job remove
[[ -f "$root/loaded" && ! -f "$plist" ]] || exit 1
rm "$root/loaded"
job remove
job install
gen=$(generation)
plutil -convert json -o - "$plist" | jq -e --arg g "$gen" --arg exe "$root/Fake Disk Wear.app/Contents/MacOS/DiskWearApp" '
  .Label=="local.diskwear.capture" and .RunAtLoad and
  .ProgramArguments==[$exe,"--scheduled",$g] and
  .StandardOutPath=="/dev/null" and .StandardErrorPath=="/dev/null" and
  [.StartCalendarInterval[].Minute]==[0,10,15,25,30,40,45,55] and
  all(.StartCalendarInterval[];keys==["Minute"])' >/dev/null
job install
[[ $(generation) == "$gen" ]] || exit 1
expect_code 1 job install --every 2h
job disable
job install
job update --every 2h
job repair
[[ ! -e "$plist" && ! -e "$root/loaded" ]] || exit 1
expect_code 1 job update --at 10:00
job run
"$cli" capture --note 'Fake synthetic note' >/dev/null
[[ $(sqlite3 "$db" 'select group_concat(source) from readings') == operator,manual ]] || exit 1
job enable
expect_code 0 "$app" --scheduled "$gen"
[[ ! -s "$root/stdout" && ! -s "$root/stderr" ]] || exit 1
gen=$(generation)
expect_code 0 "$app" --scheduled "$gen"
[[ ! -s "$root/stdout" && ! -s "$root/stderr" ]] || exit 1
touch "$root/failOnce"
expect_code 1 job update --every 1h
job status --json | jq -e '.enabled and .cadence.every._0==2' >/dev/null
[[ -f "$root/loaded" && $(generation) != "$gen" ]] || exit 1
for phase in unloaded withdrawn prepared published; do
  DISKWEAR_TEST_JOB_CRASH=$phase expect_code 89 job update --every 1h
  job repair
  [[ -f "$root/loaded" && -z "$(find "$root/LaunchAgents" -name '*.partial')" ]] || exit 1
done
job status --json | jq -e '.cadence.every._0==2' >/dev/null
DISKWEAR_TEST_JOB_CRASH=confirmed expect_code 89 job update --every 1h
job repair
job status --json | jq -e '.cadence.every._0==1' >/dev/null
gen=$(generation)
rm "$root/loaded"
job status --json | jq -e '.color=="red"' >/dev/null
touch "$root/denied"
job status --json | jq -e '.color=="yellow" and .message=="Approval required"' >/dev/null
rm "$root/denied"
touch "$root/loaded"
export DISKWEAR_TEST_NOW=3600
DISKWEAR_TEST_JOB_CRASH=claimed expect_code 89 "$app" --scheduled "$gen"
DISKWEAR_TEST_JOB_CRASH=captured expect_code 89 "$app" --scheduled "$gen"
"$app" --scheduled "$gen"
"$app" --scheduled "$gen"
[[ $(sqlite3 "$db" 'select count(*) from readings where source="automatic"') == 1 ]] || exit 1
job status --json | jq -e '.color=="green" and .lastSuccess!=null' >/dev/null
export DISKWEAR_TEST_NOW=7200
perl -MFcntl=:flock -e 'open(my $lock,"<",$ARGV[0]) or die; flock($lock,LOCK_EX) or die; exit(system($ARGV[1],"schedule","remove")==256 && system($ARGV[2],"--scheduled",$ARGV[3])==256 ? 0 : 1)' "$state/capture.lock" "$cli" "$app" "$gen"
mv "$state/Schedule.json" "$root/broken"
echo broken > "$state/Schedule.json"
expect_code 1 job remove
"$cli" capture >/dev/null
mv "$root/broken" "$state/Schedule.json"
touch "$root/substitute"
expect_code 1 job remove
expect_code 1 "$app" --scheduled "$gen"
rm "$root/substitute"
touch "$root/unknown"
expect_code 1 job repair
rm "$root/unknown"
mv "$state/Registration.json" "$root/saved"
expect_code 1 job repair
expect_code 1 "$app" --scheduled "$gen"
"$cli" capture >/dev/null
mv "$root/saved" "$state/Registration.json"
cp "$state/Registration.json" "$root/saved"
jq '.generation="00000000-0000-0000-0000-000000000000"' "$root/saved" > "$state/Registration.json"
expect_code 1 job disable
mv "$root/saved" "$state/Registration.json"
mv "$plist" "$root/saved"
cp "$root/saved" "$plist"
expect_code 1 job remove
rm "$plist"
expect_code 1 job repair
[[ -f "$root/loaded" ]] || exit 1
rm "$root/loaded"
job repair
job remove
job remove
[[ ! -e "$plist" && ! -e "$root/loaded" && ! -e "$state/Registration.json" ]] || exit 1
# A failed automatic claim can use host state alone. Repeated processes never replay it.
job install --every 1h
gen=$(generation)
export DISKWEAR_TEST_NOW=10800
mv "$db" "$root/saved.sqlite"
ln -s "$root/saved.sqlite" "$db"
expect_code 1 "$app" --scheduled "$gen"
job status --json | jq -e '.failures.automatic.count==1 and .failures.automatic.disposition=="claimed"' >/dev/null
expect_code 1 "$app" --scheduled "$gen"
[[ $(find "$root" -name 'attempt-failure-*' | wc -l) -eq 1 ]] || exit 1
rm "$db"
mv "$root/saved.sqlite" "$db"
export DISKWEAR_TEST_NOW=14400
"$app" --scheduled "$gen"
[[ $(sqlite3 "$db" "select count(*) from events where category='failure'") == 1 ]] || exit 1
[[ $(find "$root" -name 'attempt-failure-*' | wc -l) -eq 1 ]] || exit 1
# The host cursor still names the old slot when this process exits.
"$cli" config set notifications.gap true >/dev/null
export DISKWEAR_TEST_NOW=21600
before=$(sqlite3 "$db" "select count(*) from events where category='gap'")
DISKWEAR_TEST_JOB_CRASH=gapsCommitted expect_code 89 "$app" --scheduled "$gen"
job repair
job status --json | jq -e '.nextDue=="1970-01-01T06:00:00Z"' >/dev/null
"$app" --scheduled "$(generation)"
[[ $(sqlite3 "$db" "select count(*) from events where category='gap'") -eq $((before+1)) ]] || exit 1
[[ $(find "$root" -name 'attempt-gap-*' | wc -l) -eq 1 ]] || exit 1
for entry in --manual --operator; do
  before=$(find "$root" -name 'attempt-failure-*' | wc -l)
  mv "$root/synthetic.json" "$root/unavailable"
  expect_code 1 "$app" "$entry"
  mv "$root/unavailable" "$root/synthetic.json"
  DISKWEAR_TEST_JOB_CRASH=captured expect_code 89 "$app" "$entry"
  mv "$root/synthetic.json" "$root/unavailable"
  expect_code 1 "$app" "$entry"
  [[ $(find "$root" -name 'attempt-failure-*' | wc -l) -eq $((before+2)) ]] || exit 1
  mv "$root/unavailable" "$root/synthetic.json"
done
job remove
echo 'Synthetic launchctl, signed identity, job transitions, callbacks and concurrent exclusion passed.'
