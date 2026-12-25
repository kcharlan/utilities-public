#!/bin/zsh
set -euo pipefail
umask 077
root=$(mktemp -d "$TMPDIR/diskwear-reports.XXXXXX")
trap 'rm -rf -- "$root"' EXIT
export DISKWEAR_TEST_ROOT="$root" TZ=UTC PLAYWRIGHT_BROWSERS_PATH="$root/browsers"
export PYTHONDONTWRITEBYTECODE=1
.venv/bin/python -m playwright install chromium
cli=.build/debug/diskwear
for command in 'history --raw --weekly' 'history --from 2100-02-29' 'history --until 2020-01-01 --from 2021-01-01' 'history --last 0' 'history --last 1 --last 2' 'events --type fake' 'wear --daily' 'export csv --json' 'export html --series invalid'; do
  rc=0
  "$cli" ${=command} >/dev/null 2>&1 || rc=$?
  [[ $rc == 2 ]] || exit 1
done
[[ ! -e "$root/state" ]] || exit 1
cat > "$root/synthetic.json" <<'EOF'
{"smartctl":{"exit_status":0},"device":{"name":"/dev/disk999","protocol":"NVMe"},"model_name":"FAKE","serial_number":"SYNTHETIC","smart_status":{"passed":true},"nvme_smart_health_information_log":{"data_units_written":100,"percentage_used":1,"critical_warning":0,"media_errors":0}}
EOF
"$cli" capture >/dev/null
sqlite3 "$root/state/DiskWear.sqlite" <<'SQL'
UPDATE readings SET instant=82800;
INSERT INTO readings(series,instant,offset,source,written,percentageUsed,mediaErrors,warning,passed,alerts,note)
SELECT active,90000,0,'FAKE','200',1,'0',0,1,0,'  =FAKE <script>alert(1)</script>' FROM metadata;
INSERT INTO readings(series,instant,offset,source,written,percentageUsed,mediaErrors,warning,passed,alerts,note)
SELECT active,93600,0,'FAKE','300',3,'0',0,0,0,'FAKE included' FROM metadata;
INSERT INTO series VALUES('00000000-0000-0000-0000-000000000000',NULL,2,'UTC','import');
INSERT INTO boundaries SELECT 'FAKE-START',id,'10' FROM series WHERE opening=2;
INSERT INTO boundaries SELECT 'FAKE-END',id,'30' FROM series WHERE opening=2;
INSERT INTO intervals SELECT 'FAKE-INTERVAL',id,1,'FAKE','date','1968-01-01','1969-12-31','FAKE-START','FAKE-END','FAKE-SAVED','FAKE legacy',NULL,'FAKE' FROM series WHERE opening=2;
SQL
"$cli" wear --json | jq -e 'length==2 and .[1].deltaUnits=="200"' >/dev/null
"$cli" events --type warning --json | jq -e 'length==1 and .[0].liveChange' >/dev/null
"$cli" history --series all --last 2 --json | jq -e 'map(.id)==["2","3"]' >/dev/null
json=$("$cli" export json)
jq -e '.scope=="all" and (.rows|length)==4 and .rows[0].reading.original.results=="FAKE-SAVED" and .rows[2].reading.telemetry.passed and (.events|length)>0' "$json" >/dev/null
jq -e '.query.mode=="intervals" and (.rows|length)==3 and .rows[0].spans[0].kind=="legacy"' "$("$cli" export json --intervals)" >/dev/null
"$cli" export csv --output "$root" >/dev/null
default=$("$cli" export html --series all)
filtered=$("$cli" export html --daily --from 1970-01-02 --until 1970-01-02)
sqlite3 "$root/state/DiskWear.sqlite" <<'SQL'
INSERT INTO devices VALUES('FAKE-DRIVE','FAKE-FINGERPRINT','FAKE MODEL','12345');
UPDATE series SET device='FAKE-DRIVE' WHERE opening=2;
UPDATE boundaries SET units='1000010' WHERE id='FAKE-END';
INSERT INTO readings(series,instant,offset,source,written,percentageUsed,mediaErrors,warning,passed,alerts,note)
SELECT id,80000,0,'FAKE','1000110',1,'0',0,1,0,'FAKE bridge' FROM series WHERE opening=2;
INSERT INTO readings(series,instant,offset,source,written,percentageUsed,mediaErrors,warning,passed,alerts)
SELECT active,93600,0,'FAKE','320',3,'0',0,0,0 FROM metadata;
INSERT INTO readings(series,instant,offset,source,written,percentageUsed,mediaErrors,warning,passed,alerts)
SELECT active,97200,0,'FAKE','420',3,'0',0,0,0 FROM metadata;
INSERT INTO events(id,series,instant,category,evidence) SELECT 'FAKE-GAP',active,92000,'gap','FAKE missing' FROM metadata;
SQL
csv=$("$cli" export csv --series all)
breaks=$("$cli" export html --daily)
linked=$("$cli" export html --series all --intervals)
PYTHONPATH=.. .venv/bin/python Tests/Browser/check.py "$csv" "$default" "$filtered" "$breaks" "$linked"
