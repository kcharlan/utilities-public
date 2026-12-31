#!/bin/zsh

# zsh saves the group's original stdout close-on-exec. No child, including
# initialization and cleanup helpers, gets a descriptor to the event pipe.
human_fd=1
if [[ "${1:-}" == --events ]]; then
  human_fd=2
fi
{
set -euo pipefail
umask 077
zmodload zsh/system

REPO_ROOT="${0:A:h:h}"
SCRIPTS_DIR="${UTILITIES_SCRIPTS_DIR:-$HOME/Library/Scripts}"
LOCAL_ROOT="${UTILITIES_LOCAL_ROOT:-$HOME}"
WEBROOT_DIR="${UTILITIES_WEBROOT_DIR:-$HOME/webroot}"
failures=0

typeset -a events=(begin fleet v1 start) project_details stale_details

report_failure() {
  local kind="$1"
  shift
  case "$kind" in
    project) events+=(group project "$project" "$counters" "${project_details[@]}") ;;
    direct)
      events+=(group direct "$deployed_name" 1 detail "$deployed_name" "$source_relative" "$1")
      shift ;;
    other) events+=(group other fleet 0) ;;
    *) events+=(group unknown fleet 0) ;;
  esac
  print -ru2 -- "FAIL: $*"
  failures=$((failures + 1))
}

project_detail() {
  local LC_ALL=C reason="$1" name="$2" shown='' byte hex
  project_details+=(detail "$project" "$name" "$reason")
  for byte in "${(@s::)name}"; do
    if [[ "$byte" == [A-Za-z0-9._/-] ]]; then
      shown+="$byte"
    elif [[ -n "$byte" ]]; then
      printf -v hex '%%%02X' "'$byte"
      shown+="$hex"
    fi
  done
  print -ru2 -- "  $reason${shown:+ $shown}"
}

initialize_audit_tmp() {
  local raw_parent="${TMPDIR:-/tmp}"
  local resolved_parent candidate resolved_candidate owner existing_candidate
  local protected_dir resolved_protected_dir
  local -A preexisting_candidates

  if [[ "$raw_parent" != "/" ]]; then
    raw_parent="${raw_parent%/}"
  fi
  if ! resolved_parent="$(cd -P -- "$raw_parent" 2>/dev/null && pwd -P)"; then
    return 1
  fi
  [[ -d "$resolved_parent" && ! -L "$resolved_parent" ]] || return 1
  case "$resolved_parent" in
    /|"$HOME"|"$REPO_ROOT"|"$SCRIPTS_DIR"|"$LOCAL_ROOT")
      return 1
      ;;
  esac
  for protected_dir in "$HOME" "$REPO_ROOT" "$SCRIPTS_DIR" "$LOCAL_ROOT"; do
    if [[ -d "$protected_dir" ]] &&
        resolved_protected_dir="$(
          cd -P -- "$protected_dir" 2>/dev/null && pwd -P
        )" &&
        [[ "$resolved_parent" == "$resolved_protected_dir" ]]; then
      return 1
    fi
  done

  preexisting_candidates=()
  for existing_candidate in \
      "$resolved_parent"/utilities-deployment-audit.*(N); do
    preexisting_candidates[$existing_candidate]=1
  done
  if ! candidate="$(mktemp -d \
    "$resolved_parent/utilities-deployment-audit.XXXXXX" 2>/dev/null)"; then
    return 1
  fi
  [[ -n "$candidate" && "$candidate" != "/" && ! -L "$candidate" ]] ||
    return 1
  if ! resolved_candidate="$(cd -P -- "$candidate" 2>/dev/null && pwd -P)"; then
    return 1
  fi
  [[ "$resolved_candidate" == "$resolved_parent"/utilities-deployment-audit.* ]] ||
    return 1
  [[ "${resolved_candidate:h}" == "$resolved_parent" ]] || return 1
  [[ -z "${preexisting_candidates[$resolved_candidate]-}" ]] || return 1
  [[ -d "$resolved_candidate" && ! -L "$resolved_candidate" ]] || return 1
  if ! owner="$(stat -f '%u' "$resolved_candidate" 2>/dev/null)"; then
    return 1
  fi
  [[ "$owner" == "$EUID" ]] || return 1

  audit_tmp_parent_candidate="$resolved_parent"
  audit_tmp_candidate="$resolved_candidate"
}

cleanup_audit_tmp() {
  local saved_status=$?
  trap - EXIT HUP INT QUIT TERM
  if [[ "${sysparams[pid]}" == "${AUDIT_OWNER_PID:-}" ]] &&
      [[ -n "${AUDIT_TMP:-}" &&
        -n "${AUDIT_TMP_PARENT:-}" &&
        "$AUDIT_TMP" != "/" &&
        "$AUDIT_TMP" == "$AUDIT_TMP_PARENT"/utilities-deployment-audit.* &&
        "${AUDIT_TMP:h}" == "$AUDIT_TMP_PARENT" &&
        -d "$AUDIT_TMP" &&
        ! -L "$AUDIT_TMP" ]]; then
    local owner
    if owner="$(stat -f '%u' "$AUDIT_TMP" 2>/dev/null)" &&
        [[ "$owner" == "$EUID" ]]; then
      rm -rf -- "$AUDIT_TMP"
    fi
  fi
  return "$saved_status"
}

if ! initialize_audit_tmp; then
  print -u2 -- "FAIL: could not initialize private audit temporary directory"
  exit 1
fi
typeset -gr AUDIT_TMP_PARENT="$audit_tmp_parent_candidate"
typeset -gr AUDIT_TMP="$audit_tmp_candidate"
typeset -gr AUDIT_OWNER_PID="$sysparams[pid]"
unset audit_tmp_parent_candidate audit_tmp_candidate
trap cleanup_audit_tmp EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 131' QUIT
trap 'exit 143' TERM
audit_tmp_mode=
if ! chmod 700 "$AUDIT_TMP" 2>/dev/null ||
    ! audit_tmp_mode="$(stat -f '%Mp%Lp' "$AUDIT_TMP" 2>/dev/null)" ||
    [[ "$audit_tmp_mode" != 0700 ]]; then
  print -u2 -- "FAIL: could not initialize private audit temporary directory"
  exit 1
fi
unset audit_tmp_mode

full_mode() {
  local raw_mode
  raw_mode="$(stat -f '%Mp%Lp' "$1")" || return
  printf '%04o\n' "$((8#$raw_mode))"
}

file_size() {
  stat -f '%z' "$1"
}

compare_bytes() {
  cmp -s -- "$1" "$2"
}

copy_mappings=(
  'Calculation tools/ai-model-timeline.html|calculators/ai-model-timeline.html'
  'Calculation tools/annuity-studio.html|calculators/annuity-studio.html'
  'Calculation tools/pocket-gauge.html|calculators/pocket-gauge.html'
  'Calculation tools/drawdown.html|calculators/drawdown.html'
)

manifest="$REPO_ROOT/tools/deployment_copies.json"
snapshot="$AUDIT_TMP/manifest.json"
inventory="$AUDIT_TMP/manifest.fields"
verify_inventory() {
  node - "$snapshot" "$inventory" <<'NODE'
const fs = require('node:fs');
const {scripts, projects} = JSON.parse(fs.readFileSync(process.argv[2]));
const expected = [scripts.length, projects.length,
  ...scripts.map(item => item.source + '|' + (item.target ?? item.name)),
  ...projects.map(item => item.name), 'end', ''];
if (!fs.readFileSync(process.argv[3]).equals(Buffer.from(expected.join('\0')))) process.exit(1);
NODE
}
if [[ -L "$manifest" || ! -f "$manifest" ]] ||
   [[ -L "$REPO_ROOT/tools/deploy_copies.mjs" || ! -f "$REPO_ROOT/tools/deploy_copies.mjs" ]] ||
   ! git -C "$REPO_ROOT" diff --quiet HEAD -- tools/deployment_copies.json tools/deploy_copies.mjs ||
   ! git -C "$REPO_ROOT" ls-files --error-unmatch -- tools/deployment_copies.json tools/deploy_copies.mjs >/dev/null 2>&1 ||
   ! /bin/cat "$manifest" > "$snapshot" ||
   ! jq -e '
     def component: type == "string" and (test("[^[:space:]]")) and . != "." and . != ".." and (test("[/\\\\|[:cntrl:]]")|not);
     def rel: type == "string" and (split("/") | length > 0 and all(.[]; component));
     type == "object" and (keys == ["projects", "scripts"]) and
     (.scripts|type == "array") and (.projects|type == "array") and
     ((.scripts|length) + (.projects|length) > 0) and
     all(.scripts[]; ((keys - ["name","source","target","smoke"])|length == 0) and (.name|component) and (.source|rel) and (if has("target") then (.target|component) else true end) and (if has("smoke") then (.smoke|type == "array" and length > 0 and all(.[]; type == "string" and length > 0)) else true end)) and
     all(.projects[]; ((keys - ["name","entrypoint","smoke"])|length == 0) and (.name|component) and (if has("entrypoint") then (.entrypoint|rel) else true end) and (if has("smoke") then has("entrypoint") and (.smoke|type == "array" and length > 0 and all(.[]; type == "string" and length > 0)) else true end)) and
     ([.scripts[].name, .projects[].name] | length == (unique|length)) and
     ([.scripts[] | .target // .name] | length == (unique|length))
   ' "$snapshot" >/dev/null 2>&1 ||
   ! jq -j '((.scripts|length), (.projects|length),
             (.scripts[] | .source + "|" + (.target // .name)),
             .projects[].name, "end") | tostring + "\u0000"' "$snapshot" > "$inventory" ||
   ! verify_inventory 2>/dev/null; then
  print -u2 -- "FAIL: deployment copy manifest is unreadable, invalid, or modified"
  exit 1
fi
home_projects=(docker)
{
  IFS= read -r -d '' script_count
  IFS= read -r -d '' project_count
  repeat "$script_count"; do
    IFS= read -r -d '' mapping
    copy_mappings+=("$mapping")
  done
  repeat "$project_count"; do
    IFS= read -r -d '' project
    home_projects+=("$project")
  done
} < "$inventory"

scripts_projects=(
  time_machine_snapshot_monitor
)

all_projects=(
  "${home_projects[@]}"
  "${scripts_projects[@]}"
)

project_deployment_root() {
  local project="$1"
  case "$project" in
    time_machine_snapshot_monitor)
      print -r -- "$SCRIPTS_DIR"
      ;;
    *)
      print -r -- "$LOCAL_ROOT"
      ;;
  esac
}

project_deployment_label() {
  local project="$1"
  case "$project" in
    time_machine_snapshot_monitor)
      print -r -- "~/Library/Scripts/$project"
      ;;
    *)
      print -r -- "~/$project"
      ;;
  esac
}

run_git_capture() {
  local label="$1"
  local output_file="$2"
  shift 2
  local error_file="$AUDIT_TMP/git-command.stderr"

  if /usr/bin/env -i \
    HOME="$HOME" \
    PATH="$PATH" \
    LC_ALL=C \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null \
    GIT_OPTIONAL_LOCKS=0 \
    git -C "$REPO_ROOT" "$@" \
    > "$output_file" 2> "$error_file"; then
    case "${output_file:t}" in
      index-snapshot|pending-deletions|history-*)
        if node - "$output_file" 2>> "$error_file" <<'NODE'
const bytes = require('node:fs').readFileSync(process.argv[2]);
if (bytes.length ? bytes.at(-1) !== 0 : process.argv[2].endsWith('/index-snapshot')) process.exit(1);
NODE
        then
          return 0
        fi ;;
      *) return 0 ;;
    esac
  fi
  : > "$output_file"
  # Individual hash failures also reach the owning check via source_state_invalid.
  # Only ignore files affect shared history coverage.
  if [[ "$1" == hash-object && "${@[-1]:t}" != .gitignore ]]; then
    report_failure other "$label"
  else
    report_failure unknown "$label"
  fi
  return 1
}

# Probe all components before testing leaf types. Echo each name to bind
# ordered results to the exact request, including non-UTF-8 Git path bytes.
typeset -A metadata
probe_paths() {
  local request="$AUDIT_TMP/paths.in" response="$AUDIT_TMP/paths.out"
  local candidate reply state tail
  local -A batch
  (( $# )) || return 0
  for candidate in "$@"; do metadata[$candidate]=operational; done
  printf '%s\0' "$@" > "$request" || return 0
  node - "$request" > "$response" 2>/dev/null <<'NODE' || return 0
const fs = require('node:fs');
const input = fs.readFileSync(process.argv[2]);
function probe(name) {
  // A missing prefix cannot establish absence through an ambiguous suffix.
  if (name[0] !== 47 || /\/\.{0,2}(\/|$)/.test(name.toString('latin1'))) return 'operational';
  for (let i = 1; i <= name.length; i++) {
    if (i !== name.length && name[i] !== 47) continue;
    const prefix = name.subarray(0, i);
    let stat;
    try { stat = fs.lstatSync(prefix); }
    catch (error) { return error.code === 'ENOENT' ? 'missing' : 'operational'; }
    if (i === name.length) return 'present';
    if (!stat.isDirectory()) {
      // Same two system aliases as deployment_files.inspectAncestors.
      if (process.platform !== 'darwin' || !['/tmp', '/var'].includes(prefix.toString('latin1')) ||
          !fs.statSync(prefix).isDirectory()) return 'operational';
    }
  }
  return 'operational';
}
for (let start = 0; start < input.length;) {
  const end = input.indexOf(0, start);
  if (end <= start) process.exit(1);
  const name = input.subarray(start, end);
  process.stdout.write(name);
  process.stdout.write('\0' + probe(name) + '\0');
  start = end + 1;
}
process.stdout.write('end\0');
NODE
  {
    for candidate in "$@"; do
      IFS= read -r -d '' reply && [[ "$reply" == "$candidate" ]] || return 0
      IFS= read -r -d '' state && [[ "$state" == (present|missing|operational) ]] || return 0
      batch[$candidate]="$state"
    done
    IFS= read -r -d '' reply && [[ "$reply" == end ]] || return 0
    if IFS= read -r -d '' tail || [[ -n "$tail" ]]; then return 0; fi
  } < "$response"
  for candidate in "$@"; do metadata[$candidate]="${batch[$candidate]}"; done
}

run_zipinfo_capture() {
  local output_file="$1"
  shift
  local error_file="$AUDIT_TMP/zipinfo-command.stderr"

  /usr/bin/env -i \
    HOME="$HOME" \
    PATH="$PATH" \
    LC_ALL=C \
    ZIPOPT= \
    ZIPINFOOPT= \
    UNZIPOPT= \
    zipinfo "$@" \
    </dev/null > "$output_file" 2> "$error_file"
}

stream_archive_entry() {
  setopt localoptions pipefail
  local archive_file="$1"
  local entry_name="$2"
  local byte_limit="$3"
  local output_file="$4"
  local unzip_error="$AUDIT_TMP/unzip-command.stderr"
  local sink_error="$AUDIT_TMP/archive-sink.stderr"
  local -a stream_statuses

  /usr/bin/env -i \
    HOME="$HOME" \
    PATH="$PATH" \
    LC_ALL=C \
    ZIPOPT= \
    ZIPINFOOPT= \
    UNZIPOPT= \
    unzip -p "$archive_file" "$entry_name" \
    </dev/null 2> "$unzip_error" |
    /usr/bin/head -c "$byte_limit" \
      > "$output_file" 2> "$sink_error"
  stream_statuses=("${pipestatus[@]}")
  (( ${#stream_statuses[@]} == 2 &&
      stream_statuses[1] == 0 &&
      stream_statuses[2] == 0 ))
}

typeset -a direct_source_paths audited_scopes index_paths
typeset -a invalid_index_paths pending_deletion_paths model_source_paths
typeset -A index_membership index_modes index_oids
typeset -A invalid_index_membership source_state_invalid pending_deletions
typeset -A stale_counts stale_history_operational_errors

for mapping in "${copy_mappings[@]}"; do
  direct_source_paths+=("${mapping%%|*}")
done
# Flat runtime source only. Market history is external and not redistributable;
# the helper checks the installed data pair for presence, never against a dataset.
typeset -a static_source_paths=(
  'Calculation tools/backtest/DATA_SOURCES.md'
  'Calculation tools/backtest/app.js'
  'Calculation tools/backtest/charts.js'
  'Calculation tools/backtest/csv.js'
  'Calculation tools/backtest/engine.js'
  'Calculation tools/backtest/format.js'
  'Calculation tools/backtest/index.html'
  'Calculation tools/backtest/lifestyle.js'
  'Calculation tools/backtest/stats.js'
  'Calculation tools/backtest/views.js'
  'tools/check_static_deployments.mjs'
)
audited_scopes=(
  "${static_source_paths[@]}"
  "${direct_source_paths[@]}"
  model_sentinel/__main__.py
  model_sentinel/model_sentinel
  brew_version
  tools/deploy_brew_version.mjs
  anker_charge_monitor
  tools/deploy_anker_charge_monitor.mjs
  telltale
  tools/deploy_telltale.mjs
  tripwire
  tools/deploy_tripwire.mjs
  diskwear
  tools/deploy_diskwear.mjs
  tools/macos_app_deployment.mjs
  tools/check_no_temp_leaks.sh
  colophon
  tools/deploy_colophon.mjs
  storage_monitor
  tools/deploy_storage_monitor.mjs
  tools/deployment_files.mjs
  tools/transaction.mjs
  tools/deploy_copies.mjs
  tools/deployment_copies.json
  ':(glob)**/.gitignore'
  "${all_projects[@]}"
)

git_snapshot_ok=true
git_head_ok=true
git_top_file="$AUDIT_TMP/git-top-level"
if run_git_capture \
  "repository top-level resolution failed" \
  "$git_top_file" \
  rev-parse --show-toplevel; then
  resolved_git_top=
  IFS= read -r resolved_git_top < "$git_top_file" || true
  if [[ -z "$resolved_git_top" || "${resolved_git_top:A}" != "$REPO_ROOT" ]]; then
    report_failure unknown "repository top-level does not match the audit source root"
    git_snapshot_ok=false
  fi
else
  git_snapshot_ok=false
fi

git_head_file="$AUDIT_TMP/git-head"
if [[ "$git_snapshot_ok" == true ]]; then
  if ! run_git_capture \
    "committed baseline required for deployment audit" \
    "$git_head_file" \
    rev-parse --verify HEAD; then
    git_snapshot_ok=false
    git_head_ok=false
  fi
else
  git_head_ok=false
fi

index_snapshot="$AUDIT_TMP/index-snapshot"
if [[ "$git_snapshot_ok" == true ]]; then
  if run_git_capture \
    "validated Git index snapshot collection failed" \
    "$index_snapshot" \
    ls-files --stage --sparse -z -- "${audited_scopes[@]}"; then
    while IFS= read -r -d '' index_record; do
      if [[ "$index_record" != *$'\t'* ]]; then
        report_failure unknown "validated Git index snapshot is malformed"
        git_snapshot_ok=false
        break
      fi
      index_metadata="${index_record%%$'\t'*}"
      index_pathname="${index_record#*$'\t'}"
      index_mode_value="${index_metadata%% *}"
      index_remainder="${index_metadata#* }"
      index_oid_value="${index_remainder%% *}"
      index_stage_value="${index_remainder##* }"
      if [[ -z "$index_pathname" ||
            "$index_mode_value" != <-> ||
            "$index_stage_value" != <-> ||
            -z "$index_oid_value" ||
            "$index_oid_value" == *[^0-9a-f]* ]]; then
        report_failure unknown "validated Git index snapshot is malformed"
        git_snapshot_ok=false
        break
      fi
      if [[ "$index_stage_value" != 0 ||
            ( "$index_mode_value" != 100644 &&
              "$index_mode_value" != 100755 ) ]]; then
        if [[ -z "${invalid_index_membership[$index_pathname]-}" ]]; then
          invalid_index_membership[$index_pathname]=1
          invalid_index_paths+=("$index_pathname")
        fi
        continue
      fi
      index_membership[$index_pathname]=1
      index_modes[$index_pathname]="$index_mode_value"
      index_oids[$index_pathname]="$index_oid_value"
      index_paths+=("$index_pathname")
    done < "$index_snapshot"
  else
    git_snapshot_ok=false
  fi
fi

if [[ "$git_snapshot_ok" == true ]]; then
  for indexed_path in "${index_paths[@]}"; do
    indexed_source="$REPO_ROOT/$indexed_path"
    if [[ -L "$indexed_source" || ! -f "$indexed_source" ]]; then
      source_state_invalid[$indexed_path]=1
    elif ! run_git_capture "source hash failed" "$AUDIT_TMP/source-oid" hash-object --no-filters -- "$indexed_path" ||
         [[ "$(<"$AUDIT_TMP/source-oid")" != "${index_oids[$indexed_path]}" ]]; then
      source_state_invalid[$indexed_path]=1
    fi
  done
fi

pending_snapshot="$AUDIT_TMP/pending-deletions"
if [[ "$git_snapshot_ok" == true && "$git_head_ok" == true ]]; then
  if run_git_capture \
    "pending source deletion collection failed" \
    "$pending_snapshot" \
    diff --cached --no-renames --diff-filter=D --name-only -z \
    HEAD -- "${audited_scopes[@]}"; then
    while IFS= read -r -d '' pending_path; do
      if [[ -z "$pending_path" ]]; then
        report_failure unknown "pending source deletion collection is malformed"
        git_snapshot_ok=false
        break
      fi
      if [[ -z "${pending_deletions[$pending_path]-}" ]]; then
        pending_deletions[$pending_path]=1
        pending_deletion_paths+=("$pending_path")
      fi
    done < "$pending_snapshot"
  else
    git_snapshot_ok=false
  fi
fi

# Use the same validated index inventory as the original fleet checks.
static_source_ok=true
if [[ "$git_snapshot_ok" != true || "$git_head_ok" != true ]]; then
  static_source_ok=false
fi
for required_static_path in "${static_source_paths[@]}"; do
  if [[ -z "${index_membership[$required_static_path]-}" ||
        -n "${invalid_index_membership[$required_static_path]-}" ||
        -n "${source_state_invalid[$required_static_path]-}" ||
        -n "${pending_deletions[$required_static_path]-}" ||
        ! -f "$REPO_ROOT/$required_static_path" || -L "$REPO_ROOT/$required_static_path" ]]; then
    static_source_ok=false
  fi
 done
if [[ "$static_source_ok" != true ]]; then
  report_failure other "backtest static source inventory unverified"
else
  static_inventory="$AUDIT_TMP/static-source-inventory"
  for required_static_path in "${static_source_paths[@]}"; do
    printf '%s\t%s\0' "${index_modes[$required_static_path]}" "$required_static_path"
  done > "$static_inventory"
  static_stdout="$AUDIT_TMP/static.stdout"
  static_stderr="$AUDIT_TMP/static.stderr"
  if node "$REPO_ROOT/tools/check_static_deployments.mjs" --source-inventory "$static_inventory" > "$static_stdout" 2> "$static_stderr"; then
    if [[ ! -s "$static_stderr" && "$(stat -f '%z' "$static_stdout")" == 31 &&
          "$(/usr/bin/head -c 256 "$static_stdout")" == 'OK: backtest static deployment' ]]; then
      print -- 'OK: backtest static deployment'
    else
      report_failure other "backtest static child protocol unverified"
    fi
  else
    # The helper prints one fixed reason (no paths or data); anything else stays generic.
    static_reason=
    IFS= read -r static_reason < "$static_stderr" || true
    if [[ "$(stat -f '%z' "$static_stderr")" == $(( ${#static_reason} + 1 )) && ${#static_reason} -le 80 &&
          "$static_reason" =~ '^backtest [a-z ]+$' ]]; then
      report_failure other "backtest static audit unverified: $static_reason"
    else
      report_failure other "backtest static audit unverified"
    fi
  fi
fi

gitignore_source_state_ok=true
for ignore_state_path in \
    "${invalid_index_paths[@]}" \
    "${(k)source_state_invalid[@]}" \
    "${pending_deletion_paths[@]}"; do
  if [[ "$ignore_state_path" == .gitignore ||
        "$ignore_state_path" == */.gitignore ]]; then
    gitignore_source_state_ok=false
    break
  fi
done
if [[ "$gitignore_source_state_ok" != true ]]; then
  report_failure unknown "tracked repository .gitignore source state is incomplete"
fi

stale_history_available="$gitignore_source_state_ok"
shallow_file="$AUDIT_TMP/git-shallow"
if [[ "$git_snapshot_ok" == true && "$git_head_ok" == true ]]; then
  if run_git_capture \
    "shallow-history detection failed" \
    "$shallow_file" \
    rev-parse --is-shallow-repository; then
    shallow_value=
    IFS= read -r shallow_value < "$shallow_file" || true
    if [[ "$shallow_value" == true ]]; then
      report_failure unknown \
        "shallow Git history detected; stale-file audit is incomplete"
      stale_history_available=false
    elif [[ "$shallow_value" != false ]]; then
      report_failure unknown "shallow-history detection returned an invalid result"
      stale_history_available=false
    fi
  else
    stale_history_available=false
  fi
else
  stale_history_available=false
fi

check_repository_ignore() {
  local candidate="$1"
  local input_file="$2"
  local output_file="$3"
  local error_file="$AUDIT_TMP/check-ignore.stderr"

  print -rn -- "$candidate"$'\0' > "$input_file"
  if /usr/bin/env -i \
    HOME="$HOME" \
    PATH="$PATH" \
    LC_ALL=C \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null \
    GIT_OPTIONAL_LOCKS=0 \
    git -C "$REPO_ROOT" \
      -c core.excludesFile=/dev/null \
      check-ignore --no-index -z -v --stdin \
      < "$input_file" > "$output_file" 2> "$error_file"; then
    return 0
  else
    local ignore_status=$?
  fi
  if (( ignore_status == 1 )); then
    : > "$output_file"
    return 1
  fi
  : > "$output_file"
  return "$ignore_status"
}

if [[ "$stale_history_available" == true ]]; then
  history_number=0
  for project in "${all_projects[@]}"; do
    stale_counts[$project]=0
    stale_history_operational_errors[$project]=0
    project_root="$(project_deployment_root "$project")"
    history_number=$((history_number + 1))
    history_file="$AUDIT_TMP/history-$history_number"
    if ! run_git_capture \
      "$project stale-file history collection failed" \
      "$history_file" \
      log --first-parent --diff-merges=first-parent --no-renames \
      --diff-filter=D --format= --name-only -z HEAD -- "$project"; then
      stale_history_operational_errors[$project]=1
      stale_details+=("$project" operational '')
      continue
    fi

    typeset -A project_deleted_paths
    project_deleted_paths=()
    while IFS= read -r -d '' deleted_path; do
      [[ -n "$deleted_path" ]] || continue
      project_deleted_paths[$deleted_path]=1
    done < "$history_file"

    stale_candidates=()
    for deleted_path in "${(k)project_deleted_paths[@]}"; do
      if [[ -z "${pending_deletions[$deleted_path]-}" && -z "${index_membership[$deleted_path]-}" ]]; then
        stale_candidates+=("$project_root/$deleted_path")
      fi
    done
    probe_paths "${stale_candidates[@]}"
    history_candidate_number=0
    for deleted_path in "${(k)project_deleted_paths[@]}"; do
      if [[ -n "${pending_deletions[$deleted_path]-}" ||
            -n "${index_membership[$deleted_path]-}" ]]; then
        continue
      fi

      deployed_candidate="$project_root/$deleted_path"
      if [[ "${metadata[$deployed_candidate]}" == operational ]]; then
        stale_history_operational_errors[$project]=$((stale_history_operational_errors[$project] + 1))
        stale_details+=("$project" operational "$deleted_path")
        continue
      fi
      ignore_candidate="$deleted_path"
      if [[ ! -L "$deployed_candidate" && -d "$deployed_candidate" ]]; then
        ignore_candidate="$deleted_path/"
      fi
      history_candidate_number=$((history_candidate_number + 1))
      ignore_input="$AUDIT_TMP/ignore-$history_number-$history_candidate_number.in"
      ignore_output="$AUDIT_TMP/ignore-$history_number-$history_candidate_number.out"

      ignored_by_repository=false
      if check_repository_ignore \
        "$ignore_candidate" \
        "$ignore_input" \
        "$ignore_output"; then
        typeset -a ignore_fields
        ignore_fields=()
        while IFS= read -r -d '' ignore_field; do
          ignore_fields+=("$ignore_field")
        done < "$ignore_output"
        if (( ${#ignore_fields[@]} != 4 )); then
          report_failure unknown "$project ignore classification output is malformed"
          stale_details+=("$project" operational "$deleted_path")
          stale_history_operational_errors[$project]=$((stale_history_operational_errors[$project] + 1))
          continue
        fi
        ignore_source="${ignore_fields[1]}"
        ignore_pattern="${ignore_fields[3]}"
        ignore_returned="${ignore_fields[4]}"
        if [[ "$ignore_returned" != "$ignore_candidate" ]]; then
          report_failure unknown "$project ignore classification pathname mismatch"
          stale_details+=("$project" operational "$deleted_path")
          stale_history_operational_errors[$project]=$((stale_history_operational_errors[$project] + 1))
          continue
        fi
        if [[ -n "$ignore_source" &&
              "$ignore_source" != /* &&
              "$ignore_source" != ../* &&
              "$ignore_source" == *.gitignore &&
              -n "${index_membership[$ignore_source]-}" &&
              "$ignore_pattern" != '!'* ]]; then
          ignored_by_repository=true
        fi
      else
        ignore_status=$?
        if (( ignore_status > 1 )); then
          report_failure unknown "$project ignore classification command failed"
          stale_details+=("$project" operational "$deleted_path")
          stale_history_operational_errors[$project]=$((stale_history_operational_errors[$project] + 1))
          continue
        fi
      fi

      if [[ "$ignored_by_repository" == true ]]; then
        continue
      fi
      if [[ "${metadata[$deployed_candidate]}" == present ]]; then
        stale_details+=("$project" stale "$deleted_path")
        stale_counts[$project]=$((stale_counts[$project] + 1))
      fi
    done
  done
else
  for project in "${all_projects[@]}"; do
    stale_counts[$project]=0
    stale_history_operational_errors[$project]=1
    stale_details+=("$project" operational '')
  done
fi

audit_native_deployment() {
  local scope="$1" installer="$2" inventory="$AUDIT_TMP/$3"
  local output="$AUDIT_TMP/$4" label="$5" drift_message="$6"
  shift 6
  local -a required_inputs=("$@")
  local -A required_membership
  local source_ok=true source_path required
  local success="OK: $label deployment"
  local -i success_bytes="$(LC_ALL=C printf '%s\n' "$success" | LC_ALL=C wc -c)"
  : > "$inventory"
  if [[ "$git_snapshot_ok" != true || "$git_head_ok" != true ]]; then
    source_ok=false
  fi
  for required in "${required_inputs[@]}"; do
    required_membership[$required]=1
    if [[ -z "${index_membership[$required]-}" ||
          -n "${source_state_invalid[$required]-}" ]]; then
      source_ok=false
    fi
  done
  for source_path in "${invalid_index_paths[@]}" "${pending_deletion_paths[@]}"; do
    if [[ "$source_path" == "$scope"/* || -n "${required_membership[$source_path]-}" ]]; then
      source_ok=false
    fi
  done
  for source_path in "${index_paths[@]}"; do
    if [[ "$source_path" == "$scope"/* || -n "${required_membership[$source_path]-}" ]]; then
      [[ -z "${source_state_invalid[$source_path]-}" ]] || source_ok=false
      printf '%s\t%s\0' "${index_modes[$source_path]}" "$source_path" >> "$inventory"
    fi
  done
  if [[ "$source_ok" != true ]]; then
    report_failure other "$label source inventory unverified"
  elif node "$REPO_ROOT/$installer" --audit --repo "$REPO_ROOT" --scripts-dir "$SCRIPTS_DIR" --source-inventory "$inventory" > "$output.stdout" 2> "$output.stderr"; then
    if [[ ! -s "$output.stderr" && "$(stat -f '%z' "$output.stdout")" == "$success_bytes" && "$(cat "$output.stdout")" == "$success" ]]; then
      print -r -- "$success"
    else
      report_failure other "$label child protocol unverified"
    fi
  else
    local reason=""
    IFS= read -r reason < "$output.stderr" || true
    report_failure other "$drift_message${reason:+: $reason}"
  fi
}

audit_native_deployment colophon tools/deploy_colophon.mjs \
  native-source-inventory native 'colophon native' \
  'colophon native deployment unverified (source, binary or receipt drift)' \
  colophon/Makefile tools/deploy_colophon.mjs tools/deployment_files.mjs tools/transaction.mjs

audit_native_deployment brew_version tools/deploy_brew_version.mjs \
  brew-version-source-inventory brew 'brew-version native' \
  'brew-version native deployment unverified (source, command, app or receipt drift)' \
  brew_version/Package.swift brew_version/Makefile brew_version/Resources/Info.plist \
  brew_version/Tests/BrewVersionCLITests/Fixtures/expected-help.txt \
  tools/deploy_brew_version.mjs tools/deployment_files.mjs tools/transaction.mjs

audit_native_deployment storage_monitor tools/deploy_storage_monitor.mjs \
  storage-monitor-source-inventory storage storage_monitor \
  'storage_monitor deployment unverified (source, launcher, walker or receipt drift)' \
  storage_monitor/storage_monitor storage_monitor/native/Makefile \
  tools/deploy_storage_monitor.mjs tools/deployment_files.mjs tools/transaction.mjs

audit_native_deployment anker_charge_monitor tools/deploy_anker_charge_monitor.mjs \
  anker-charge-monitor-source-inventory anker 'anker-charge-monitor native' \
  'anker-charge-monitor native deployment unverified (source, app or receipt drift)' \
  anker_charge_monitor/Package.swift anker_charge_monitor/Makefile \
  anker_charge_monitor/Resources/Info.plist anker_charge_monitor/tools/install.sh \
  anker_charge_monitor/tools/resolve_signing_identity.sh \
  tools/deploy_anker_charge_monitor.mjs tools/deploy_brew_version.mjs tools/deployment_files.mjs tools/transaction.mjs tools/macos_app_deployment.mjs

audit_native_deployment telltale tools/deploy_telltale.mjs \
  telltale-source-inventory telltale 'telltale native' \
  'telltale native deployment unverified (source, app or receipt drift)' \
  telltale/Package.swift telltale/Makefile telltale/Resources/Info.plist \
  telltale/Resources/Fonts/BarlowSemiCondensed-Medium.ttf \
  telltale/Resources/Fonts/BarlowSemiCondensed-Regular.ttf telltale/Resources/Fonts/OFL.txt \
  telltale/tools/install.sh telltale/tools/resolve_signing_identity.sh \
  tools/deploy_telltale.mjs tools/deploy_brew_version.mjs tools/deployment_files.mjs tools/transaction.mjs tools/check_no_temp_leaks.sh tools/macos_app_deployment.mjs

audit_native_deployment diskwear tools/deploy_diskwear.mjs \
  diskwear-source-inventory diskwear 'diskwear native' \
  'diskwear native deployment unverified (source, pair, link or receipt drift)' \
  diskwear/Package.swift diskwear/Makefile diskwear/Resources/Info.plist \
  diskwear/Packaging/icon.swift diskwear/Packaging/package.zsh diskwear/Packaging/inventory.zsh \
  diskwear/Packaging/resolve_signing_identity.sh tools/check_no_temp_leaks.sh \
  tools/deploy_diskwear.mjs tools/deploy_brew_version.mjs tools/deployment_files.mjs tools/transaction.mjs

audit_native_deployment tripwire tools/deploy_tripwire.mjs \
  tripwire-source-inventory tripwire 'tripwire native' \
  'tripwire native deployment unverified (source, app or receipt drift)' \
  tripwire/Package.swift tripwire/Makefile tripwire/Resources/Info.plist \
  tripwire/Resources/AppIcon.icns \
  tripwire/tools/install.sh tripwire/tools/resolve_signing_identity.sh \
  tools/deploy_tripwire.mjs tools/deploy_brew_version.mjs tools/deployment_files.mjs tools/transaction.mjs tools/check_no_temp_leaks.sh tools/macos_app_deployment.mjs

direct_destination() {
  REPLY="$SCRIPTS_DIR/$1"
  if [[ "$1" == calculators/* ]]; then REPLY="$WEBROOT_DIR/$1"; fi
}
candidates=("$SCRIPTS_DIR/model-sentinel")
for mapping in "${copy_mappings[@]}"; do
  direct_destination "${mapping#*|}"
  candidates+=("$REPLY")
done
probe_paths "${candidates[@]}"

for mapping in "${copy_mappings[@]}"; do
  source_relative="${mapping%%|*}"
  deployed_name="${mapping#*|}"
  source_file="$REPO_ROOT/$source_relative"
  direct_destination "$deployed_name"
  deployed_file="$REPLY"
  artifact_ok=true

  if [[ "$git_snapshot_ok" != true ]]; then
    continue
  elif [[ -n "${pending_deletions[$source_relative]-}" ]]; then
    report_failure direct source \
      "$deployed_name source is pending deletion: $source_relative"
    continue
  elif [[ -n "${invalid_index_membership[$source_relative]-}" ||
          -z "${index_membership[$source_relative]-}" ]]; then
    report_failure direct source \
      "$deployed_name source is not a supported stage-0 index file: $source_relative"
    continue
  elif [[ -n "${source_state_invalid[$source_relative]-}" ]]; then
    report_failure direct source \
      "$deployed_name source is missing or unsupported: $source_relative"
    continue
  elif [[ "${metadata[$deployed_file]}" == operational ]]; then
    report_failure direct operational "$deployed_name metadata inspection failed"
    artifact_ok=false
  elif [[ "${metadata[$deployed_file]}" == missing ]]; then
    report_failure direct missing "$deployed_name is missing"
    artifact_ok=false
  elif [[ -L "$deployed_file" || ! -f "$deployed_file" ]]; then
    report_failure direct type \
      "$deployed_name has unsupported deployment type (expected regular non-symlink file)"
    artifact_ok=false
  else
    if compare_bytes "$source_file" "$deployed_file"; then
      :
    else
      comparison_status=$?
      if (( comparison_status == 1 )); then
        report_failure direct bytes "$deployed_name bytes differ from $source_relative"
      else
        report_failure direct operational "$deployed_name byte comparison failed"
      fi
      artifact_ok=false
    fi

    source_mode=
    deployed_mode=
    if ! source_mode="$(full_mode "$source_file" 2>/dev/null)"; then
      report_failure direct operational "$deployed_name source mode inspection failed"
      artifact_ok=false
    fi
    if ! deployed_mode="$(full_mode "$deployed_file" 2>/dev/null)"; then
      report_failure direct operational "$deployed_name deployed mode inspection failed"
      artifact_ok=false
    fi
    if [[ -n "$source_mode" &&
          -n "$deployed_mode" &&
          "$source_mode" != "$deployed_mode" ]]; then
      report_failure direct mode \
        "$deployed_name mode differs: source $source_mode, deployed $deployed_mode"
      artifact_ok=false
    fi
  fi

  if [[ "$artifact_ok" == true ]]; then
    print -r -- "OK: $deployed_name"
  fi
done

model_zipapp="$SCRIPTS_DIR/model-sentinel"
model_zipapp_ok=true
model_can_inspect=false
model_source_ok=true
if [[ "$git_snapshot_ok" != true ]]; then
  model_zipapp_ok=false
  model_source_ok=false
elif [[ -n "${pending_deletions[model_sentinel/__main__.py]-}" ]]; then
  report_failure other "model-sentinel __main__.py source is pending deletion"
  model_zipapp_ok=false
  model_source_ok=false
elif [[ -n "${invalid_index_membership[model_sentinel/__main__.py]-}" ||
        -z "${index_membership[model_sentinel/__main__.py]-}" ]]; then
  report_failure other \
    "model-sentinel __main__.py is not a supported stage-0 index file"
  model_zipapp_ok=false
  model_source_ok=false
elif [[ -n "${source_state_invalid[model_sentinel/__main__.py]-}" ]]; then
  report_failure other "model-sentinel __main__.py source is missing or unsupported"
  model_zipapp_ok=false
  model_source_ok=false
fi

if [[ "$git_snapshot_ok" == true ]]; then
  for indexed_path in "${index_paths[@]}"; do
    if [[ "$indexed_path" == model_sentinel/model_sentinel/* ]]; then
      model_relative="${indexed_path#model_sentinel/model_sentinel/}"
      if [[ "$model_relative" == _packaged_build.py ]]; then
        report_failure other \
          "model-sentinel generated build metadata path must not be tracked"
        model_zipapp_ok=false
        model_source_ok=false
        continue
      fi
      if [[ "$model_relative" == */* &&
            "$model_relative" != browse/* ]]; then
        report_failure other \
          "model-sentinel package contains an unsupported nested source path"
        model_zipapp_ok=false
        model_source_ok=false
        continue
      fi
      if [[ "$model_relative" != */* ]]; then
        model_stem="${model_relative%.py}"
        if [[ "$model_relative" != *.py ||
              -z "$model_stem" ||
              "${model_stem[1]}" != [A-Za-z_] ||
              "$model_stem" == *[^A-Za-z0-9_]* ]]; then
          report_failure other \
            "model-sentinel module has unsupported source pathname"
          model_zipapp_ok=false
          model_source_ok=false
          continue
        fi
      fi
      model_source_paths+=("$indexed_path")
      if [[ -n "${source_state_invalid[$indexed_path]-}" ]]; then
        if [[ "$model_relative" == */* ]]; then
          report_failure other \
            "model-sentinel package entry $model_relative source is missing or unsupported"
        else
          report_failure other \
            "model-sentinel module $model_relative source is missing or unsupported"
        fi
        model_zipapp_ok=false
        model_source_ok=false
      fi
    fi
  done
  for invalid_path in "${invalid_index_paths[@]}"; do
    if [[ "$invalid_path" == model_sentinel/model_sentinel/* ]]; then
      report_failure other \
        "model-sentinel module ${invalid_path:t} has unsupported index type or stage"
      model_zipapp_ok=false
      model_source_ok=false
    fi
  done
  for pending_path in "${pending_deletion_paths[@]}"; do
    if [[ "$pending_path" == model_sentinel/model_sentinel/* ]]; then
      report_failure other \
        "model-sentinel package source is pending deletion"
      model_zipapp_ok=false
      model_source_ok=false
    fi
  done
fi

if [[ "${metadata[$model_zipapp]}" == operational ]]; then
  report_failure other "model-sentinel zipapp metadata inspection failed"
  model_zipapp_ok=false
elif [[ "${metadata[$model_zipapp]}" == missing ]]; then
  report_failure other "model-sentinel zipapp is missing"
  model_zipapp_ok=false
elif [[ -L "$model_zipapp" || ! -f "$model_zipapp" ]]; then
  report_failure other \
    "model-sentinel zipapp has unsupported deployment type (expected regular non-symlink file)"
  model_zipapp_ok=false
else
  if [[ -r "$model_zipapp" ]]; then
    model_can_inspect=true
  else
    report_failure other "model-sentinel zipapp is not readable by the audit process"
    model_zipapp_ok=false
  fi
  model_mode=
  if ! model_mode="$(full_mode "$model_zipapp" 2>/dev/null)"; then
    report_failure other "model-sentinel zipapp mode inspection failed"
    model_zipapp_ok=false
  else
    if (( (8#$model_mode & 8#0100) == 0 )); then
      report_failure other \
        "model-sentinel zipapp owner execute bit is not set (mode $model_mode)"
      model_zipapp_ok=false
    fi
    if [[ ! -x "$model_zipapp" ]]; then
      report_failure other "model-sentinel zipapp is not executable by the audit process"
      model_zipapp_ok=false
    fi
  fi
fi

if [[ "$model_can_inspect" == true ]]; then
  model_preamble_expected="$AUDIT_TMP/model-preamble-expected"
  model_preamble_actual="$AUDIT_TMP/model-preamble-actual"
  printf '#!/usr/bin/env python3\nPK\003\004' > "$model_preamble_expected"
  if ! /usr/bin/head -c 27 "$model_zipapp" \
      > "$model_preamble_actual" 2> "$AUDIT_TMP/model-preamble.stderr" ||
      ! compare_bytes "$model_preamble_expected" "$model_preamble_actual"; then
    report_failure other "model-sentinel zipapp has an invalid executable preamble"
    model_zipapp_ok=false
  fi

  model_inventory_ok="$model_source_ok"
  typeset -a expected_archive_entries expected_regular_entries
  typeset -A expected_archive_sources expected_archive_types
  typeset -A expected_archive_sizes archive_inventory_counts
  expected_archive_entries=(__main__.py model_sentinel/)
  expected_regular_entries=(__main__.py)
  expected_archive_sources[__main__.py]=model_sentinel/__main__.py
  expected_archive_types[__main__.py]=file
  expected_archive_types[model_sentinel/]=directory
  expected_archive_sizes[model_sentinel/]=0

  for model_source_path in "${model_source_paths[@]}"; do
    model_relative="${model_source_path#model_sentinel/model_sentinel/}"
    archive_entry="model_sentinel/$model_relative"
    expected_archive_entries+=("$archive_entry")
    expected_regular_entries+=("$archive_entry")
    expected_archive_sources[$archive_entry]="$model_source_path"
    expected_archive_types[$archive_entry]=file

    archive_parent="${archive_entry:h}/"
    while [[ "$archive_parent" != model_sentinel/ ]]; do
      if [[ -z "${expected_archive_types[$archive_parent]-}" ]]; then
        expected_archive_entries+=("$archive_parent")
        expected_archive_types[$archive_parent]=directory
        expected_archive_sizes[$archive_parent]=0
      fi
      archive_parent="${${archive_parent%/}:h}/"
    done
  done

  generated_build_entry=model_sentinel/_packaged_build.py
  expected_archive_entries+=("$generated_build_entry")
  expected_regular_entries+=("$generated_build_entry")
  expected_archive_types[$generated_build_entry]=generated

  expected_total_size=0
  if [[ "$model_source_ok" == true ]]; then
    for archive_entry in "${expected_regular_entries[@]}"; do
      if [[ "$archive_entry" == "$generated_build_entry" ]]; then
        continue
      fi
      archive_source="$REPO_ROOT/${expected_archive_sources[$archive_entry]}"
      archive_source_size=
      if ! archive_source_size="$(file_size "$archive_source" 2>/dev/null)" ||
          [[ "$archive_source_size" != <-> ]]; then
        report_failure other "model-sentinel source size inspection failed"
        model_zipapp_ok=false
        model_inventory_ok=false
        continue
      fi
      expected_archive_sizes[$archive_entry]="$archive_source_size"
      expected_total_size=$((expected_total_size + archive_source_size))
    done

    model_hash_stage="$AUDIT_TMP/model-source-hash"
    if ! mkdir -p -- "$model_hash_stage"; then
      report_failure other "model-sentinel source hash staging failed"
      model_zipapp_ok=false
      model_inventory_ok=false
    else
      for archive_entry in "${expected_regular_entries[@]}"; do
        if [[ "$archive_entry" == "$generated_build_entry" ]]; then
          continue
        fi
        hash_target="$model_hash_stage/$archive_entry"
        if ! mkdir -p -- "${hash_target:h}" ||
            ! cp -p -- \
              "$REPO_ROOT/${expected_archive_sources[$archive_entry]}" \
              "$hash_target"; then
          report_failure other "model-sentinel source hash staging failed"
          model_zipapp_ok=false
          model_inventory_ok=false
          break
        fi
      done
    fi
    model_source_hash=
    if [[ "$model_inventory_ok" == true ]]; then
      model_source_hash="$(
        cd "$model_hash_stage" || exit 1
        find . -type f \
          ! -path './model_sentinel/_packaged_build.py' \
          -exec shasum -a 256 {} \; \
          | LC_ALL=C sort \
          | shasum -a 256 \
          | awk '{print $1}'
      )" || true
      if [[ "$model_source_hash" == *[^0-9a-f]* ||
            ${#model_source_hash} != 64 ]]; then
        report_failure other "model-sentinel source hash calculation failed"
        model_zipapp_ok=false
        model_inventory_ok=false
      fi
    fi
  fi

  inventory_list="$AUDIT_TMP/model-inventory.list"
  if ! run_zipinfo_capture "$inventory_list" -1 "$model_zipapp"; then
    report_failure other "model-sentinel archive inventory could not be read"
    model_zipapp_ok=false
    model_inventory_ok=false
  else
    inventory_unexpected=false
    while IFS= read -r inventory_entry ||
        [[ -n "$inventory_entry" ]]; do
      if [[ -z "${expected_archive_types[$inventory_entry]-}" ]]; then
        inventory_unexpected=true
        continue
      fi
      archive_inventory_counts[$inventory_entry]=$(( ${archive_inventory_counts[$inventory_entry]:-0} + 1 ))
    done < "$inventory_list"

    if [[ "$inventory_unexpected" == true ]]; then
      report_failure other "model-sentinel archive contains unexpected entries"
      model_zipapp_ok=false
      model_inventory_ok=false
    fi
    for archive_entry in "${expected_archive_entries[@]}"; do
      inventory_count="${archive_inventory_counts[$archive_entry]:-0}"
      if (( inventory_count == 0 )); then
        if [[ "$archive_entry" == __main__.py ]]; then
          report_failure other "model-sentinel __main__.py is missing from the archive"
        elif [[ "$archive_entry" == model_sentinel/ ]]; then
          report_failure other "model-sentinel package directory entry is missing"
        else
          report_failure other \
            "model-sentinel module ${archive_entry:t} is missing from the archive"
        fi
        model_zipapp_ok=false
        model_inventory_ok=false
      elif (( inventory_count != 1 )); then
        report_failure other "model-sentinel archive contains duplicate entries"
        model_zipapp_ok=false
        model_inventory_ok=false
      fi
    done
  fi

  advertised_total_size=0
  if [[ "$model_inventory_ok" == true ]]; then
    archive_detail_number=0
    for archive_entry in "${expected_archive_entries[@]}"; do
      archive_detail_number=$((archive_detail_number + 1))
      detail_file="$AUDIT_TMP/model-detail-$archive_detail_number"
      verbose_file="$AUDIT_TMP/model-verbose-$archive_detail_number"
      if ! run_zipinfo_capture \
        "$detail_file" -l "$model_zipapp" "$archive_entry"; then
        report_failure other "model-sentinel archive entry metadata could not be read"
        model_zipapp_ok=false
        model_inventory_ok=false
        continue
      fi

      detail_records=0
      detail_permissions=
      advertised_size=
      while IFS= read -r detail_line ||
          [[ -n "$detail_line" ]]; do
        if [[ "$detail_line" == [-d]* ]]; then
          detail_fields=(${=detail_line})
          if (( ${#detail_fields[@]} < 10 )); then
            detail_records=99
            break
          fi
          detail_records=$((detail_records + 1))
          detail_permissions="${detail_fields[1]}"
          advertised_size="${detail_fields[4]}"
        fi
      done < "$detail_file"
      expected_type="${expected_archive_types[$archive_entry]}"
      expected_size="${expected_archive_sizes[$archive_entry]-}"
      if (( detail_records != 1 )) ||
          [[ "$advertised_size" != <-> ]] ||
          { [[ "$expected_type" == file || "$expected_type" == generated ]] &&
            [[ "${detail_permissions[1]}" != - ]]; } ||
          { [[ "$expected_type" == directory ]] &&
            [[ "${detail_permissions[1]}" != d ]]; } ||
          { [[ "$expected_type" != generated ]] &&
            [[ "$advertised_size" != "$expected_size" ]]; } ||
          { [[ "$expected_type" == generated ]] &&
            (( advertised_size < 1 || advertised_size > 512 )); }; then
        report_failure other "model-sentinel archive entry type or size is invalid"
        model_zipapp_ok=false
        model_inventory_ok=false
        continue
      fi
      if [[ "$expected_type" == generated ]]; then
        expected_archive_sizes[$archive_entry]="$advertised_size"
        expected_total_size=$((expected_total_size + advertised_size))
      fi
      advertised_total_size=$((advertised_total_size + advertised_size))

      if ! run_zipinfo_capture \
        "$verbose_file" -v "$model_zipapp" "$archive_entry"; then
        report_failure other "model-sentinel archive security metadata could not be read"
        model_zipapp_ok=false
        model_inventory_ok=false
        continue
      fi
      security_count="$(grep -Fc \
        'file security status:                           not encrypted' \
        "$verbose_file" || true)"
      if [[ "$security_count" != 1 ]]; then
        report_failure other "model-sentinel archive entry encryption state is invalid"
        model_zipapp_ok=false
        model_inventory_ok=false
      fi
    done
    if (( advertised_total_size != expected_total_size )); then
      report_failure other "model-sentinel archive total advertised size is invalid"
      model_zipapp_ok=false
      model_inventory_ok=false
    fi
  fi

  if [[ "$model_inventory_ok" == true ]]; then
    stream_number=0
    for archive_entry in "${expected_regular_entries[@]}"; do
      stream_number=$((stream_number + 1))
      expected_size="${expected_archive_sizes[$archive_entry]}"
      streamed_file="$AUDIT_TMP/model-entry-$stream_number"
      if ! stream_archive_entry \
        "$model_zipapp" \
        "$archive_entry" \
        "$((expected_size + 1))" \
        "$streamed_file"; then
        report_failure other "model-sentinel archive entry streaming failed"
        model_zipapp_ok=false
        continue
      fi
      streamed_size=
      if ! streamed_size="$(file_size "$streamed_file" 2>/dev/null)" ||
          [[ "$streamed_size" != "$expected_size" ]]; then
        report_failure other "model-sentinel archive entry streamed size is invalid"
        model_zipapp_ok=false
        continue
      fi
      if [[ "$archive_entry" == "$generated_build_entry" ]]; then
        metadata_line_count="$(wc -l < "$streamed_file" | tr -d ' ')"
        metadata_kind_count="$(grep -Ec \
          '^BUILD_KIND = "standalone"$' "$streamed_file" || true)"
        metadata_revision_count="$(grep -Ec \
          '^BUILD_REVISION = "([0-9a-f]{12}|unknown)"$' \
          "$streamed_file" || true)"
        metadata_hash_count="$(grep -Fxc \
          "BUILD_SOURCE_HASH = \"$model_source_hash\"" \
          "$streamed_file" || true)"
        metadata_time_count="$(grep -Ec \
          '^BUILD_TIME_UTC = "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"$' \
          "$streamed_file" || true)"
        if [[ "$metadata_line_count" != 4 ||
              "$metadata_kind_count" != 1 ||
              "$metadata_revision_count" != 1 ||
              "$metadata_hash_count" != 1 ||
              "$metadata_time_count" != 1 ]]; then
          report_failure other "model-sentinel packaged build provenance is invalid"
          model_zipapp_ok=false
        fi
        continue
      fi
      archive_source="$REPO_ROOT/${expected_archive_sources[$archive_entry]}"
      if compare_bytes "$archive_source" "$streamed_file"; then
        :
      else
        comparison_status=$?
        if [[ "$archive_entry" == __main__.py ]]; then
          artifact_label="model-sentinel __main__.py"
        elif [[ "${archive_entry#model_sentinel/}" != */* ]]; then
          artifact_label="model-sentinel module ${archive_entry:t}"
        else
          artifact_label="model-sentinel package entry $archive_entry"
        fi
        if (( comparison_status == 1 )); then
          report_failure other "$artifact_label is stale"
        else
          report_failure other "$artifact_label comparison failed"
        fi
        model_zipapp_ok=false
      fi
    done
  fi
fi
if [[ "$model_zipapp_ok" == true ]]; then
  print -- "OK: model-sentinel zipapp"
fi

for project in "${all_projects[@]}"; do
  project_root="$(project_deployment_root "$project")"
  project_label="$(project_deployment_label "$project")"
  project_details=()
  for owner reason name in "${stale_details[@]}"; do
    if [[ "$owner" == "$project" ]]; then project_detail "$reason" "$name"; fi
  done
  project_missing=0
  project_type_failures=0
  project_byte_differences=0
  project_mode_differences=0
  project_stale="${stale_counts[$project]:-0}"
  project_source_state_failures=0
  project_index_count=0
  project_operational_errors="${stale_history_operational_errors[$project]:-0}"

  if [[ "$git_snapshot_ok" != true ]]; then
    if (( project_operational_errors == 0 )); then
      project_operational_errors=1
      project_detail operational ''
    fi
  else
    candidates=()
    for tracked_file in "${index_paths[@]}"; do
      if [[ "$tracked_file" == "$project"/* ]]; then candidates+=("$project_root/$tracked_file"); fi
    done
    probe_paths "${candidates[@]}"
    for tracked_file in "${index_paths[@]}"; do
      if [[ "$tracked_file" != "$project"/* ]]; then
        continue
      fi
      project_index_count=$((project_index_count + 1))
      source_file="$REPO_ROOT/$tracked_file"
      if [[ -n "${source_state_invalid[$tracked_file]-}" ]]; then
        project_source_state_failures=$((project_source_state_failures + 1))
        project_detail source "$tracked_file"
        continue
      fi
      deployed_file="$project_root/$tracked_file"
      if [[ "${metadata[$deployed_file]}" == operational ]]; then
        project_operational_errors=$((project_operational_errors + 1))
        project_detail operational "$tracked_file"
        continue
      elif [[ "${metadata[$deployed_file]}" == missing ]]; then
        project_missing=$((project_missing + 1))
        project_detail missing "$tracked_file"
        continue
      fi
      if [[ -L "$deployed_file" || ! -f "$deployed_file" ]]; then
        project_type_failures=$((project_type_failures + 1))
        project_detail type "$tracked_file"
        continue
      fi

      if compare_bytes "$source_file" "$deployed_file"; then
        :
      else
        comparison_status=$?
        if (( comparison_status == 1 )); then
          project_byte_differences=$((project_byte_differences + 1))
          project_detail bytes "$tracked_file"
        else
          project_operational_errors=$((project_operational_errors + 1))
          project_detail operational "$tracked_file"
        fi
      fi

      source_mode=
      deployed_mode=
      if ! source_mode="$(full_mode "$source_file" 2>/dev/null)"; then
        project_operational_errors=$((project_operational_errors + 1))
        project_detail operational "$tracked_file"
      fi
      if ! deployed_mode="$(full_mode "$deployed_file" 2>/dev/null)"; then
        project_operational_errors=$((project_operational_errors + 1))
        project_detail operational "$tracked_file"
      fi
      if [[ -n "$source_mode" &&
            -n "$deployed_mode" &&
            "$source_mode" != "$deployed_mode" ]]; then
        project_mode_differences=$((project_mode_differences + 1))
        project_detail mode "$tracked_file"
      fi
    done

    for invalid_path in "${invalid_index_paths[@]}"; do
      if [[ "$invalid_path" == "$project"/* ]]; then
        project_source_state_failures=$((project_source_state_failures + 1))
        project_detail source "$invalid_path"
      fi
    done
    for pending_path in "${pending_deletion_paths[@]}"; do
      if [[ "$pending_path" == "$project"/* ]]; then
        project_source_state_failures=$((project_source_state_failures + 1))
        project_detail source "$pending_path"
      fi
    done
    if (( project_index_count == 0 && project_source_state_failures == 0 )); then
      project_source_state_failures=1
      project_detail source ''
    fi
  fi

  if (( project_missing ||
        project_type_failures ||
        project_byte_differences ||
        project_mode_differences ||
        project_stale ||
        project_source_state_failures ||
        project_operational_errors )); then
    counters="$project_missing,$project_type_failures,$project_byte_differences,$project_mode_differences,$project_stale,$project_source_state_failures,$project_operational_errors"
    report_failure project \
      "$project deployment drift (missing files: $project_missing, deployment-type failures: $project_type_failures, byte differences: $project_byte_differences, mode differences: $project_mode_differences, stale formerly tracked files: $project_stale, source-state failures: $project_source_state_failures, operational errors: $project_operational_errors)"
  else
    print -r -- "OK: $project_label tracked files"
  fi
done

monitor_command_link="$SCRIPTS_DIR/tm-snapshot-monitor"
monitor_command_target="$SCRIPTS_DIR/time_machine_snapshot_monitor/bin/tm-snapshot-monitor"
monitor_link_ok=true
probe_paths "$monitor_command_link"
if [[ "$git_snapshot_ok" != true ]]; then
  monitor_link_ok=false
elif [[ "${metadata[$monitor_command_link]}" == operational ]]; then
  report_failure other "tm-snapshot-monitor command link metadata inspection failed"
  monitor_link_ok=false
elif [[ "${metadata[$monitor_command_link]}" == missing ]]; then
  report_failure other "tm-snapshot-monitor command link is missing"
  monitor_link_ok=false
elif [[ ! -L "$monitor_command_link" ]]; then
  report_failure other "tm-snapshot-monitor command link is not a symlink"
  monitor_link_ok=false
else
  monitor_actual_target=
  if ! monitor_actual_target="$(readlink "$monitor_command_link" 2>/dev/null)"; then
    report_failure other "tm-snapshot-monitor command link could not be read"
    monitor_link_ok=false
  elif [[ "$monitor_actual_target" != "$monitor_command_target" ]]; then
    report_failure other "tm-snapshot-monitor command link target differs"
    monitor_link_ok=false
  fi
fi
if [[ "$monitor_link_ok" == true ]]; then
  print -- "OK: tm-snapshot-monitor command link"
fi

private_files=(
  "$LOCAL_ROOT/docker/webserver/.env"
  "$LOCAL_ROOT/.config/llm_collector/secret.env"
  "$LOCAL_ROOT/docker/n8n-poc/.env"
)
probe_paths "${private_files[@]}" "$LOCAL_ROOT/.local/state/n8n-poc"
for private_file in "${private_files[@]}"; do
  private_label="${private_file#$LOCAL_ROOT/}"
  if [[ "${metadata[$private_file]}" == operational ]]; then
    report_failure other "required private config metadata inspection failed: $private_label"
  elif [[ "${metadata[$private_file]}" == missing ]]; then
    report_failure other "required private config is missing: $private_label"
  elif [[ -L "$private_file" || ! -f "$private_file" ]]; then
    report_failure other \
      "required private config has unsupported type: $private_label"
  else
    private_mode=
    if ! private_mode="$(full_mode "$private_file" 2>/dev/null)"; then
      report_failure other "private config mode inspection failed: $private_label"
    elif [[ "$private_mode" != 0600 ]]; then
      report_failure other \
        "private config is not mode 0600: $private_label (mode $private_mode)"
    fi
  fi
done

n8n_state="$LOCAL_ROOT/.local/state/n8n-poc"
if [[ "${metadata[$n8n_state]}" == operational ]]; then
  report_failure other "n8n state directory metadata inspection failed"
elif [[ "${metadata[$n8n_state]}" == missing ]]; then
  report_failure other "n8n state directory is missing or not mode 0700"
elif [[ -L "$n8n_state" || ! -d "$n8n_state" ]]; then
  report_failure other "n8n state path has unsupported type"
else
  n8n_mode=
  if ! n8n_mode="$(full_mode "$n8n_state" 2>/dev/null)"; then
    report_failure other "n8n state directory mode inspection failed"
  elif [[ "$n8n_mode" != 0700 ]]; then
    report_failure other "n8n state directory is missing or not mode 0700 (mode $n8n_mode)"
  fi
fi

print -- "Local-only legacy launchers (not compared): fid_div_conv, van_div_conv"

if (( failures )); then
  print -u2 -- "Local deployment audit failed: $failures issue(s)."
else
  print -- "Local deployment audit: PASS"
fi
cleanup_audit_tmp
} >&$human_fd

if (( human_fd == 2 )); then
  events+=(end fleet "$failures" complete)
  # Unlike zsh printf, syswrite reports descriptor and write errors.
  builtin syswrite "${(pj:\0:)events}"$'\0' || exit 1
fi
(( failures == 0 ))
