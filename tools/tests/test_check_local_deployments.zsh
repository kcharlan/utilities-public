#!/bin/zsh

set -euo pipefail

readonly TEST_SCRIPT="${0:A}"
readonly TEST_SCRIPT_DIR="${TEST_SCRIPT:h}"
readonly REPO_UNDER_TEST="${TEST_SCRIPT_DIR:h:h}"
readonly FIXTURE_NODE="$(command -v node)"
readonly AUDIT_SOURCE="$REPO_UNDER_TEST/tools/check_local_deployments.zsh"
source "$TEST_SCRIPT_DIR/cleanup_fixture.sh"

umask 077
suite_parent="${TMPDIR:-/tmp}"
suite_root="$(mktemp -d "$suite_parent/check-local-deployments-tests.XXXXXX")"
readonly SUITE_ROOT="${suite_root:A}"

cleanup_suite() {
  local saved_status=$?
  if [[ -n "${SUITE_ROOT:-}" &&
        "$SUITE_ROOT" == "${suite_parent:A}"/check-local-deployments-tests.* &&
        -d "$SUITE_ROOT" &&
        ! -L "$SUITE_ROOT" ]]; then
    remove_fixture_paths "$SUITE_ROOT"
  fi
  return "$saved_status"
}
trap cleanup_suite EXIT

fail() {
  print -u2 -- "FAIL: $*"
  exit 1
}

assert_contains() {
  local file="$1"
  local expected="$2"
  local label="${3:-$expected}"
  if ! grep -Fq -- "$expected" "$file"; then
    print -u2 -- "--- $file ---"
    sed -n '1,200p' "$file" >&2
    fail "$label: expected text not found: $expected"
  fi
}

assert_not_contains() {
  local file="$1"
  local unexpected="$2"
  local label="${3:-$unexpected}"
  if grep -Fq -- "$unexpected" "$file"; then
    fail "$label: unexpected text found: $unexpected"
  fi
}

assert_occurrences() {
  local file="$1"
  local expected="$2"
  local text="$3"
  local actual
  actual="$(grep -Fc -- "$text" "$file" || true)"
  [[ "$actual" == "$expected" ]] ||
    fail "expected $expected occurrence(s) of '$text', found $actual"
}

assert_status() {
  local expected="$1"
  local actual="$2"
  local label="${3:-command}"
  if [[ "$actual" != "$expected" ]]; then
    if [[ -f "${AUDIT_STDOUT:-}" ]]; then
      print -u2 -- "--- audit stdout ---"
      sed -n '1,200p' "$AUDIT_STDOUT" >&2
    fi
    if [[ -f "${AUDIT_STDERR:-}" ]]; then
      print -u2 -- "--- audit stderr ---"
      sed -n '1,200p' "$AUDIT_STDERR" >&2
    fi
    fail "$label: expected status $expected, found $actual"
  fi
}

# Cases are queued here and run at the end of the file, each in its own subshell.
typeset -a SUITE_CASES=()
queue_case() {
  SUITE_CASES+=("${(j: :)${(q)@}}")
}

# Fails through errexit inside a function, the path on which zsh 5.9 skips the
# EXIT trap. Only the cleanup regression test below runs it.
synthetic_failing_case() {
  write_synthetic_file "$SUITE_ROOT/synthetic-failing-case/marker" 'failing case'
  print -- 'synthetic failing case ran'
  false
}

test_failing_case_removes_suite_root() {
  local private_tmp="$SUITE_ROOT/failing-case-tmp"
  local output="$SUITE_ROOT/failing-case.out"
  local run_status=0
  mkdir -p -- "$private_tmp"
  TMPDIR="$private_tmp" CHECK_LOCAL_DEPLOYMENTS_TESTS_INJECT_FAILURE=1 \
    /bin/zsh "$TEST_SCRIPT" > "$output" 2>&1 || run_status=$?
  (( run_status != 0 )) || fail 'suite with a failing case exited 0'
  assert_contains "$output" 'synthetic failing case ran'
  assert_not_contains "$output" 'check_local_deployments tests: PASS'
  [[ -z "$(find "$private_tmp" -mindepth 1 -print -quit)" ]] ||
    fail "failing case left $(find "$private_tmp" -mindepth 1 -maxdepth 1)"
}
queue_case test_failing_case_removes_suite_root

FIXTURE_ROOT=
FIXTURE_REPO=
FIXTURE_HOME=
FIXTURE_SCRIPTS=
FIXTURE_LOCAL=
FIXTURE_TMP=
FIXTURE_ZDOTDIR=
AUDIT_STDOUT=
AUDIT_STDERR=
AUDIT_STATUS=

typeset -a COPY_MAPPINGS=(
  'abacus usage/de-abacus.py|de-abacus.py'
  'div_conv/div_conv|div_conv'
  'dloc/dloc|dloc'
  'docker/docker-disk-compact/docker-disk-compact.zsh|docker-disk-compact.zsh'
  'editdb/editdb|editdb'
  'etf_montecarlo/etf_montecarlo|etf_montecarlo'
  'expense_dock/expense_dock|expense_dock'
  'harscope/harscope|harscope'
  'jtree/jtree|jtree'
  'launchmaster/launchmaster|launchmaster'
  'media-dater/media-dater|media-dater'
  'model_ladder/model_ladder|model_ladder'
  'moneydance backup rotation/moneydance_rotate_backups.sh|moneydance_rotate_backups.sh'
  'router-log-analyzer/router_log_analyze.py|router_log_analyze.py'
  'routerview/routerview|routerview'
  'decision_ladder/decision_ladder|decision_ladder'
  'trim_last/trim_last|trim_last'
  'usage-monthly-csv/usage-monthly-csv|usage-monthly-csv'
  'worktree-helper/worktree|worktree'
  'apple-health-extract/run.sh|apple-health-extract'
)

typeset -a HOME_PROJECTS=(
  apple-health-extract
  docker
  mem_snapshots
  mls-tracker
  tax2
  transcription
  vid-compiler
  video-scenes
)

typeset -a SCRIPTS_PROJECTS=(
  time_machine_snapshot_monitor
)

write_synthetic_file() {
  local file_path="$1"
  local label="$2"
  mkdir -p -- "${file_path:h}"
  print -r -- "synthetic fixture: $label" > "$file_path"
}

build_model_zipapp() {
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/model.zip"
  local target="$FIXTURE_SCRIPTS/model-sentinel"
  local source_hash

  remove_fixture_paths "$staging"
  mkdir -p -- "$staging/model_sentinel"
  cp -p -- "$FIXTURE_REPO/model_sentinel/__main__.py" "$staging/__main__.py"
  cp -p -- "$FIXTURE_REPO"/model_sentinel/model_sentinel/*.py \
    "$staging/model_sentinel/"
  source_hash="$(
    cd "$staging"
    find . -type f \
      ! -path './model_sentinel/_packaged_build.py' \
      -exec shasum -a 256 {} \; \
      | LC_ALL=C sort \
      | shasum -a 256 \
      | awk '{print $1}'
  )"
  cat > "$staging/model_sentinel/_packaged_build.py" <<EOF
BUILD_KIND = "standalone"
BUILD_REVISION = "unknown"
BUILD_SOURCE_HASH = "$source_hash"
BUILD_TIME_UTC = "2026-01-02T03:04:05Z"
EOF
  (
    cd "$staging"
    zip -q -X "$archive" __main__.py model_sentinel/ model_sentinel/*.py
  )
  printf '#!/usr/bin/env python3\n' > "$target"
  /bin/cat "$archive" >> "$target"
  zip -q -A "$target"
  chmod 755 "$target"
}

build_installer_style_model_zipapp() {
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/model.zip"
  local target="$FIXTURE_SCRIPTS/model-sentinel"
  local source_hash

  remove_fixture_paths "$staging" "$archive"
  mkdir -p -- "$staging/model_sentinel"
  cp -p -- "$FIXTURE_REPO/model_sentinel/__main__.py" "$staging/__main__.py"
  cp -p -- "$FIXTURE_REPO"/model_sentinel/model_sentinel/*.py \
    "$staging/model_sentinel/"
  cp -R -- \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/browse" \
    "$staging/model_sentinel/browse"
  source_hash="$(
    cd "$staging"
    find . -type f \
      ! -path './model_sentinel/_packaged_build.py' \
      -exec shasum -a 256 {} \; \
      | LC_ALL=C sort \
      | shasum -a 256 \
      | awk '{print $1}'
  )"
  cat > "$staging/model_sentinel/_packaged_build.py" <<EOF
BUILD_KIND = "standalone"
BUILD_REVISION = "unknown"
BUILD_SOURCE_HASH = "$source_hash"
BUILD_TIME_UTC = "2026-01-02T03:04:05Z"
EOF
  (
    cd "$staging"
    zip -q -X -r "$archive" __main__.py model_sentinel/
  )
  install_fixture_archive "$archive"
}

install_fixture_archive() {
  local archive="$1"
  local target="$FIXTURE_SCRIPTS/model-sentinel"
  printf '#!/usr/bin/env python3\n' > "$target"
  /bin/cat "$archive" >> "$target"
  zip -q -A "$target"
  chmod 755 "$target"
}

new_fixture() {
  # Unique without a counter, which would restart in each case's subshell.
  FIXTURE_ROOT="$(mktemp -d "$SUITE_ROOT/fixture-XXXXXX")"
  FIXTURE_REPO="$FIXTURE_ROOT/repo"
  FIXTURE_HOME="$FIXTURE_ROOT/home"
  FIXTURE_SCRIPTS="$FIXTURE_HOME/Library/Scripts"
  FIXTURE_LOCAL="$FIXTURE_HOME"
  FIXTURE_TMP="$FIXTURE_ROOT/tmp"
  FIXTURE_ZDOTDIR="$FIXTURE_ROOT/zdot"
  AUDIT_STDOUT="$FIXTURE_ROOT/audit.stdout"
  AUDIT_STDERR="$FIXTURE_ROOT/audit.stderr"
  AUDIT_STATUS=

  mkdir -p -- \
    "$FIXTURE_REPO/tools" \
    "$FIXTURE_SCRIPTS" \
    "$FIXTURE_TMP" \
    "$FIXTURE_ZDOTDIR" \
    "$FIXTURE_HOME/.config" \
    "$FIXTURE_HOME/.local/state"
  cp -p -- "$REPO_UNDER_TEST"/tools/{fleet_report,sync_collector_support}.mjs "$FIXTURE_REPO/tools/"
  local collector="$FIXTURE_REPO/docker/llm_collector"
  write_synthetic_file "$collector/README.md" "collector documentation"
  write_synthetic_file "$collector/migrate.sh" "inert migration payload"
  write_synthetic_file "$collector/collector/collector.py" "collector source"
  chmod 644 "$collector/README.md" "$collector/collector/collector.py"
  chmod 755 "$collector/migrate.sh"
  cp -p -- "$AUDIT_SOURCE" "$FIXTURE_REPO/tools/check_local_deployments.zsh"
  cp -p -- "$REPO_UNDER_TEST/tools/deployment_copies.json" "$REPO_UNDER_TEST/tools/deploy_copies.mjs" "$FIXTURE_REPO/tools/"
  cp -p -- "$REPO_UNDER_TEST/tools/deploy_colophon.mjs" "$REPO_UNDER_TEST/tools/deploy_storage_monitor.mjs" "$REPO_UNDER_TEST/tools/deploy_brew_version.mjs" "$REPO_UNDER_TEST/tools/deployment_files.mjs" "$FIXTURE_REPO/tools/"
  cp -p -- "$REPO_UNDER_TEST/tools/deploy_anker_charge_monitor.mjs" "$FIXTURE_REPO/tools/"
  cp -p -- "$REPO_UNDER_TEST/tools/deploy_telltale.mjs" "$REPO_UNDER_TEST/tools/deploy_tripwire.mjs" "$REPO_UNDER_TEST/tools/check_no_temp_leaks.sh" "$FIXTURE_REPO/tools/"
  cp -p -- "$REPO_UNDER_TEST/tools/transaction.mjs" "$REPO_UNDER_TEST/tools/macos_app_deployment.mjs" "$FIXTURE_REPO/tools/"
  local native_input
  cp -p -- "$REPO_UNDER_TEST/tools/deploy_diskwear.mjs" "$FIXTURE_REPO/tools/"
  for native_input in Package.swift Makefile Sources/synthetic.swift Packaging/{resolve_signing_identity.sh,icon.swift,inventory.zsh,package.zsh} Tests/{CoreTests,AppTests,CLITests}/synthetic.swift; do
    write_synthetic_file "$FIXTURE_REPO/diskwear/$native_input" "invented Disk Wear $native_input"
    chmod 644 "$FIXTURE_REPO/diskwear/$native_input"
  done
  mkdir -p "$FIXTURE_REPO/diskwear/Resources"
  cp -p "$REPO_UNDER_TEST/diskwear/Resources/Info.plist" "$FIXTURE_REPO/diskwear/Resources/Info.plist"
  for native_input in Makefile src/main.c assets/MANIFEST tools/embed.pl vendor/yyjson/yyjson.c vendor/yyjson/yyjson.h vendor/zstd/zstd.h vendor/zstd/decompress/zstd_decompress.c; do
    write_synthetic_file "$FIXTURE_REPO/colophon/$native_input" "native $native_input"
    chmod 644 "$FIXTURE_REPO/colophon/$native_input"
  done

  write_synthetic_file "$FIXTURE_REPO/storage_monitor/storage_monitor" $'invented launcher\nWALKER_PROTOCOL = 1'
  chmod 755 "$FIXTURE_REPO/storage_monitor/storage_monitor"
  write_synthetic_file "$FIXTURE_REPO/storage_monitor/native/Makefile" 'invented native makefile'
  write_synthetic_file "$FIXTURE_REPO/storage_monitor/native/src/storage_monitor_walk.c" $'invented native source\n#define SMW_PROTOCOL 1'
  chmod 644 "$FIXTURE_REPO/storage_monitor/native/Makefile" "$FIXTURE_REPO/storage_monitor/native/src/storage_monitor_walk.c"

  for native_input in Package.swift Makefile Sources/synthetic.swift Tests/BrewVersionCLITests/Fixtures/expected-help.txt; do
    write_synthetic_file "$FIXTURE_REPO/brew_version/$native_input" "invented brew $native_input"
    chmod 644 "$FIXTURE_REPO/brew_version/$native_input"
  done
  mkdir -p "$FIXTURE_REPO/brew_version/Resources"
  cp "$REPO_UNDER_TEST/brew_version/Resources/Info.plist" "$FIXTURE_REPO/brew_version/Resources/Info.plist"
  chmod 644 "$FIXTURE_REPO/brew_version/Resources/Info.plist"

  for native_input in Package.swift Makefile Sources/synthetic.swift tools/install.sh tools/resolve_signing_identity.sh; do
    write_synthetic_file "$FIXTURE_REPO/anker_charge_monitor/$native_input" "invented anker $native_input"
    chmod 644 "$FIXTURE_REPO/anker_charge_monitor/$native_input"
  done
  mkdir -p "$FIXTURE_REPO/anker_charge_monitor/Resources"
  cp "$REPO_UNDER_TEST/anker_charge_monitor/Resources/Info.plist" "$FIXTURE_REPO/anker_charge_monitor/Resources/Info.plist"
  chmod 644 "$FIXTURE_REPO/anker_charge_monitor/Resources/Info.plist"

  for native_input in Package.swift Makefile Sources/synthetic.swift tools/install.sh tools/resolve_signing_identity.sh Resources/Fonts/BarlowSemiCondensed-Medium.ttf Resources/Fonts/BarlowSemiCondensed-Regular.ttf Resources/Fonts/OFL.txt; do
    write_synthetic_file "$FIXTURE_REPO/telltale/$native_input" "invented telltale $native_input"
    chmod 644 "$FIXTURE_REPO/telltale/$native_input"
  done
  cp "$REPO_UNDER_TEST/telltale/Resources/Info.plist" "$FIXTURE_REPO/telltale/Resources/Info.plist"
  chmod 644 "$FIXTURE_REPO/telltale/Resources/Info.plist"

  for native_input in Package.swift Makefile Sources/synthetic.swift tools/install.sh tools/resolve_signing_identity.sh Resources/AppIcon.icns; do
    write_synthetic_file "$FIXTURE_REPO/tripwire/$native_input" "invented tripwire $native_input"
    chmod 644 "$FIXTURE_REPO/tripwire/$native_input"
  done
  mkdir -p "$FIXTURE_REPO/tripwire/Resources"
  cp "$REPO_UNDER_TEST/tripwire/Resources/Info.plist" "$FIXTURE_REPO/tripwire/Resources/Info.plist"
  chmod 644 "$FIXTURE_REPO/tripwire/Resources/Info.plist"

  local mapping source_relative deployed_name source_file deployed_file
  for mapping in "${COPY_MAPPINGS[@]}"; do
    source_relative="${mapping%%|*}"
    deployed_name="${mapping#*|}"
    source_file="$FIXTURE_REPO/$source_relative"
    deployed_file="$FIXTURE_SCRIPTS/$deployed_name"
    write_synthetic_file "$source_file" "$source_relative"
    chmod 755 "$source_file"
    cp -p -- "$source_file" "$deployed_file"
  done

  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/__main__.py" \
    "model sentinel entrypoint"
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/__init__.py" \
    "model sentinel package"
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/audit.py" \
    "model sentinel audit module"
  build_model_zipapp

  local project placeholder
  for project in "${HOME_PROJECTS[@]}"; do
    placeholder="$FIXTURE_REPO/$project/synthetic-placeholder.txt"
    write_synthetic_file "$placeholder" "$project placeholder"
    mkdir -p -- "$FIXTURE_LOCAL/$project"
    cp -p -- "$placeholder" "$FIXTURE_LOCAL/$project/synthetic-placeholder.txt"
  done

  for project in "${SCRIPTS_PROJECTS[@]}"; do
    placeholder="$FIXTURE_REPO/$project/bin/tm-snapshot-monitor"
    write_synthetic_file "$placeholder" "$project launcher"
    chmod 755 "$placeholder"
    mkdir -p -- "$FIXTURE_SCRIPTS/$project/bin"
    cp -p -- "$placeholder" "$FIXTURE_SCRIPTS/$project/bin/tm-snapshot-monitor"
  done
  ln -s \
    "$FIXTURE_SCRIPTS/time_machine_snapshot_monitor/bin/tm-snapshot-monitor" \
    "$FIXTURE_SCRIPTS/tm-snapshot-monitor"

  write_synthetic_file \
    "$FIXTURE_LOCAL/docker/webserver/.env" \
    "SYNTHETIC_WEB_SECRET=not-a-secret"
  write_synthetic_file \
    "$FIXTURE_HOME/.config/llm_collector/secret.env" \
    "SYNTHETIC_COLLECTOR_SECRET=not-a-secret"
  write_synthetic_file \
    "$FIXTURE_LOCAL/docker/n8n-poc/.env" \
    "SYNTHETIC_N8N_SECRET=not-a-secret"
  chmod 600 \
    "$FIXTURE_LOCAL/docker/webserver/.env" \
    "$FIXTURE_HOME/.config/llm_collector/secret.env" \
    "$FIXTURE_LOCAL/docker/n8n-poc/.env"
  mkdir -p -- "$FIXTURE_HOME/.local/state/n8n-poc"
  chmod 700 "$FIXTURE_HOME/.local/state/n8n-poc"

  mkdir -p "$FIXTURE_ROOT/node bin"
  ln -s "$FIXTURE_NODE" "$FIXTURE_ROOT/node bin/node"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/static-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"
  local calculator_page
  for calculator_page in ai-model-timeline.html annuity-studio.html pocket-gauge.html drawdown.html; do
    write_synthetic_file "$FIXTURE_REPO/Calculation tools/$calculator_page" "invented $calculator_page"
    cp -p -- "$FIXTURE_REPO/Calculation tools/$calculator_page" "$FIXTURE_HOME/invented web root/calculators/$calculator_page"
  done

  git -C "$FIXTURE_REPO" init -q -b main
  git -C "$FIXTURE_REPO" config user.name "Synthetic Audit Tester"
  git -C "$FIXTURE_REPO" config user.email "audit-tester@example.invalid"
  git -C "$FIXTURE_REPO" add .
  git -C "$FIXTURE_REPO" commit -qm "synthetic passing baseline"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/native-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/storage-monitor-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"

  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/brew-version-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/anker-charge-monitor-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/telltale-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/tripwire-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"
  "$FIXTURE_NODE" "$REPO_UNDER_TEST/tools/tests/diskwear-deployment-fixture.mjs" "$FIXTURE_REPO" "$FIXTURE_HOME"

  local tracked_file
  for project in "${HOME_PROJECTS[@]}"; do
    while IFS= read -r -d '' tracked_file; do
      mkdir -p -- "$FIXTURE_LOCAL/${tracked_file:h}"
      cp -p -- "$FIXTURE_REPO/$tracked_file" "$FIXTURE_LOCAL/$tracked_file"
    done < <(git -C "$FIXTURE_REPO" ls-files -z -- "$project")
  done
}

run_audit() {
  local shim_dir="${1:-}"
  local -a invocation=(/bin/zsh -f "$FIXTURE_REPO/tools/check_local_deployments.zsh")
  if (( $# )); then shift; fi
  case "${1:-}" in
    --report) shift; invocation=(node tools/fleet_report.mjs --target synthetic -- "$@") ;;
    --events) invocation+=(--events) ;;
    --bad-output) invocation=(/bin/zsh -fc 'exec "$@" 1</dev/null' fixture "${invocation[@]}" --events) ;;
    --pipe) invocation=(node "$FIXTURE_ROOT/pipe.mjs" "${invocation[@]}" --events) ;;
  esac
  local fixture_path="$FIXTURE_ROOT/node bin:/usr/bin:/bin:/usr/sbin:/sbin"
  if [[ -n "$shim_dir" ]]; then
    fixture_path="$shim_dir:$fixture_path"
  fi

  local resolved
  resolved="$(env -i \
    HOME="$FIXTURE_HOME" \
    PATH="$fixture_path" \
    LC_ALL=C \
    GIT_CONFIG_NOSYSTEM=1 \
    GIT_CONFIG_GLOBAL=/dev/null \
    GIT_OPTIONAL_LOCKS=0 \
    /usr/bin/git -C "$FIXTURE_REPO" rev-parse --show-toplevel)" ||
    fail "fixture repository could not be resolved"
  [[ "${resolved:A}" == "${FIXTURE_REPO:A}" ]] ||
    fail "fixture repository resolved to an unexpected path"

  if (
    cd "$FIXTURE_REPO"
    env -i \
      HOME="$FIXTURE_HOME" \
      XDG_CONFIG_HOME="$FIXTURE_HOME/.config" \
      UTILITIES_APPS_DIR="$FIXTURE_HOME/Applications" \
      TMPDIR="$FIXTURE_TMP" \
      PATH="$fixture_path" \
      LC_ALL=C \
      ZDOTDIR="$FIXTURE_ZDOTDIR" \
      CDPATH= \
      ENV= \
      ZIPOPT= \
      ZIPINFOOPT= \
      UNZIPOPT= \
      GIT_CONFIG_NOSYSTEM=1 \
      GIT_CONFIG_GLOBAL=/dev/null \
      GIT_OPTIONAL_LOCKS=0 \
      UTILITIES_SCRIPTS_DIR="$FIXTURE_SCRIPTS" \
      UTILITIES_LOCAL_ROOT="$FIXTURE_LOCAL" \
      UTILITIES_WEBROOT_DIR="$FIXTURE_HOME/invented web root" \
      PROPAGATE_DEPLOY_ROOT="$FIXTURE_LOCAL/docker" \
      "${invocation[@]}"
  ) > "$AUDIT_STDOUT" 2> "$AUDIT_STDERR"; then
    AUDIT_STATUS=0
  else
    AUDIT_STATUS=$?
  fi
}

snapshot_fixture() {
  local output="$1"
  (
    cd "$FIXTURE_ROOT"
    {
      print -r -- "index $(git -C "$FIXTURE_REPO" ls-files --stage -z | shasum -a 256)"
      find repo home -mindepth 1 \
        ! -path 'repo/.git/*' \
        ! -path 'repo/.git' \
        -print0 |
        sort -z |
        while IFS= read -r -d '' object_path; do
          local type mode digest="-"
          if [[ -L "$object_path" ]]; then
            type=symlink
            digest="$(readlink "$object_path" | shasum -a 256)"
          elif [[ -f "$object_path" ]]; then
            type=file
            digest="$(shasum -a 256 "$object_path" | awk '{print $1}')"
          elif [[ -d "$object_path" ]]; then
            type=directory
          else
            type=other
          fi
          mode="$(stat -f '%Mp%Lp' "$object_path")"
          print -r -- "$type $mode $digest $object_path"
        done
    } > "$output"
  )
}

assert_fixture_unchanged() {
  local before="$1"
  local after="$2"
  cmp -s "$before" "$after" ||
    fail "audit mutated fixture source, deployment, or index state"
}

test_passing_baseline() {
  new_fixture
  local before="$FIXTURE_ROOT/before.snapshot"
  local after="$FIXTURE_ROOT/after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"

  assert_status 0 "$AUDIT_STATUS" "passing baseline"
  assert_occurrences "$AUDIT_STDOUT" 1 "OK: backtest static deployment"
  local mapping deployed_name
  for mapping in "${COPY_MAPPINGS[@]}"; do
    deployed_name="${mapping#*|}"
    assert_contains "$AUDIT_STDOUT" "OK: $deployed_name"
  done
  assert_occurrences "$AUDIT_STDOUT" 1 "OK: model-sentinel zipapp"
  local project
  for project in "${HOME_PROJECTS[@]}"; do
    assert_contains "$AUDIT_STDOUT" "OK: ~/$project tracked files"
  done
  for project in "${SCRIPTS_PROJECTS[@]}"; do
    assert_contains \
      "$AUDIT_STDOUT" \
      "OK: ~/Library/Scripts/$project tracked files"
  done
  assert_contains "$AUDIT_STDOUT" "OK: tm-snapshot-monitor command link"
  assert_contains "$AUDIT_STDOUT" "Local deployment audit: PASS"
  assert_not_contains "$AUDIT_STDOUT" "SYNTHETIC_WEB_SECRET"
  assert_not_contains "$AUDIT_STDERR" "SYNTHETIC_WEB_SECRET"
  assert_fixture_unchanged "$before" "$after"
}

test_scripts_project_and_command_link_drift() {
  new_fixture
  print -r -- "synthetic deployment drift" \
    > "$FIXTURE_SCRIPTS/time_machine_snapshot_monitor/bin/tm-snapshot-monitor"
  rm -- "$FIXTURE_SCRIPTS/tm-snapshot-monitor"
  ln -s "$FIXTURE_ROOT/unrelated-command" \
    "$FIXTURE_SCRIPTS/tm-snapshot-monitor"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "scripts project and command link drift"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: time_machine_snapshot_monitor deployment drift"
  assert_contains "$AUDIT_STDERR" "byte differences: 1"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: tm-snapshot-monitor command link target differs"
  assert_not_contains \
    "$AUDIT_STDOUT" \
    "OK: ~/Library/Scripts/time_machine_snapshot_monitor tracked files"
  assert_not_contains "$AUDIT_STDOUT" "OK: tm-snapshot-monitor command link"
}

test_missing_direct_copy() {
  new_fixture
  rm -- "$FIXTURE_SCRIPTS/de-abacus.py"
  local before="$FIXTURE_ROOT/before.snapshot"
  local after="$FIXTURE_ROOT/after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"

  assert_status 1 "$AUDIT_STATUS" "missing direct copy"
  assert_contains "$AUDIT_STDERR" "FAIL: de-abacus.py is missing"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
  assert_fixture_unchanged "$before" "$after"
}

test_project_byte_drift() {
  new_fixture
  print -r -- "synthetic deployment drift" \
    > "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  local before="$FIXTURE_ROOT/before.snapshot"
  local after="$FIXTURE_ROOT/after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"

  assert_status 1 "$AUDIT_STATUS" "project byte drift"
  assert_contains "$AUDIT_STDERR" "FAIL: tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "missing files: 0"
  assert_contains "$AUDIT_STDERR" "byte differences: 1"
  assert_contains "$AUDIT_STDERR" "mode differences: 0"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
  assert_fixture_unchanged "$before" "$after"
}

test_matching_unstaged_source_and_copy_fails() {
  new_fixture
  print -r -- 'synthetic modified bytes' > "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  cp "$FIXTURE_REPO/tax2/synthetic-placeholder.txt" "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'unstaged matching source and deployment'
  assert_contains "$AUDIT_STDERR" 'source-state failures: 1'
}

test_normalized_worktree_bytes_do_not_match_index() {
  new_fixture
  print -r -- 'tax2/synthetic-placeholder.txt text eol=lf' > "$FIXTURE_REPO/.gitattributes"
  printf 'synthetic normalized\n' > "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  git -C "$FIXTURE_REPO" add .gitattributes tax2/synthetic-placeholder.txt
  git -C "$FIXTURE_REPO" commit -qm 'set synthetic line normalization'
  printf 'synthetic normalized\r\n' > "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  cp "$FIXTURE_REPO/tax2/synthetic-placeholder.txt" "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'normalized worktree bytes differ from index'
  assert_contains "$AUDIT_STDERR" 'source-state failures: 1'
}

test_project_without_index_files_fails() {
  new_fixture
  git -C "$FIXTURE_REPO" rm -q -- tax2/synthetic-placeholder.txt
  git -C "$FIXTURE_REPO" commit -qm 'remove synthetic project source'
  rm -- "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'project without index files'
  assert_not_contains "$AUDIT_STDOUT" 'OK: ~/tax2 tracked files'
}

test_direct_mode_drift() {
  new_fixture
  chmod 744 "$FIXTURE_SCRIPTS/de-abacus.py"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "direct mode drift"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: de-abacus.py mode differs: source 0755, deployed 0744"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
}

test_direct_special_mode_drift() {
  local source_mode deployed_mode
  for source_mode deployed_mode in 4755 0755 2600 0600 1700 0700; do
    new_fixture
    chmod "$source_mode" "$FIXTURE_REPO/abacus usage/de-abacus.py"
    chmod "$deployed_mode" "$FIXTURE_SCRIPTS/de-abacus.py"
    run_audit

    assert_status 1 "$AUDIT_STATUS" "direct special-bit mode drift"
    assert_contains \
      "$AUDIT_STDERR" \
      "FAIL: de-abacus.py mode differs: source $source_mode, deployed $deployed_mode"
    assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
  done
}

test_project_mode_drift() {
  new_fixture
  chmod 755 "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  chmod 744 "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "project mode drift"
  assert_contains "$AUDIT_STDERR" "tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "missing files: 0"
  assert_contains "$AUDIT_STDERR" "byte differences: 0"
  assert_contains "$AUDIT_STDERR" "mode differences: 1"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
}

test_project_byte_and_mode_dimensions() {
  new_fixture
  print -r -- "synthetic byte and mode drift" \
    > "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  chmod 744 "$FIXTURE_LOCAL/tax2/synthetic-placeholder.txt"
  chmod 755 "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "project byte and mode drift"
  assert_contains "$AUDIT_STDERR" "tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "missing files: 0"
  assert_contains "$AUDIT_STDERR" "byte differences: 1"
  assert_contains "$AUDIT_STDERR" "mode differences: 1"
}

test_direct_symlink_rejected() {
  new_fixture
  rm -- "$FIXTURE_SCRIPTS/de-abacus.py"
  ln -s "$FIXTURE_REPO/abacus usage/de-abacus.py" \
    "$FIXTURE_SCRIPTS/de-abacus.py"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "direct deployment symlink"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: de-abacus.py has unsupported deployment type"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
}

test_direct_nonregular_types_rejected() {
  local object_kind
  for object_kind in directory dangling-symlink fifo; do
    new_fixture
    rm -- "$FIXTURE_SCRIPTS/de-abacus.py"
    case "$object_kind" in
      directory)
        mkdir "$FIXTURE_SCRIPTS/de-abacus.py"
        ;;
      dangling-symlink)
        ln -s "$FIXTURE_ROOT/does-not-exist" "$FIXTURE_SCRIPTS/de-abacus.py"
        ;;
      fifo)
        mkfifo "$FIXTURE_SCRIPTS/de-abacus.py"
        ;;
    esac
    run_audit

    assert_status 1 "$AUDIT_STATUS" "direct deployment $object_kind"
    assert_contains \
      "$AUDIT_STDERR" \
      "FAIL: de-abacus.py has unsupported deployment type"
    assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
  done
}

test_model_owner_execute_required() {
  new_fixture
  chmod 0011 "$FIXTURE_SCRIPTS/model-sentinel"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "model sentinel owner execute"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: model-sentinel zipapp owner execute bit is not set (mode 0011)"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_owner_executable_modes() {
  local executable_mode
  for executable_mode in 0100 0111; do
    new_fixture
    chmod "$executable_mode" "$FIXTURE_SCRIPTS/model-sentinel"
    run_audit

    assert_status 1 "$AUDIT_STATUS" "unreadable model sentinel mode $executable_mode"
    assert_contains \
      "$AUDIT_STDERR" \
      "FAIL: model-sentinel zipapp is not readable by the audit process"
    assert_not_contains \
      "$AUDIT_STDERR" \
      "model-sentinel zipapp owner execute bit is not set"
    assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
  done

  for executable_mode in 0700 0755; do
    new_fixture
    chmod "$executable_mode" "$FIXTURE_SCRIPTS/model-sentinel"
    run_audit

    assert_status 0 "$AUDIT_STATUS" "model sentinel mode $executable_mode"
    assert_occurrences "$AUDIT_STDOUT" 1 "OK: model-sentinel zipapp"
  done
}

test_compare_operational_error() {
  new_fixture
  local shim_dir="$FIXTURE_ROOT/shims"
  mkdir -p -- "$shim_dir"
  {
    print '#!/bin/zsh'
    print 'if [[ "$*" == *de-abacus.py* ]]; then'
    print '  exit 2'
    print 'fi'
    print 'exec /usr/bin/cmp "$@"'
  } > "$shim_dir/cmp"
  chmod 755 "$shim_dir/cmp"
  run_audit "$shim_dir"

  assert_status 1 "$AUDIT_STATUS" "comparison operational error"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: de-abacus.py byte comparison failed"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
  assert_contains "$AUDIT_STDOUT" "OK: div_conv"
  assert_contains "$AUDIT_STDERR" "Local deployment audit failed:"
}

test_stat_operational_error() {
  new_fixture
  local shim_dir="$FIXTURE_ROOT/shims"
  mkdir -p -- "$shim_dir"
  {
    print '#!/bin/zsh'
    print 'if [[ "$*" == *de-abacus.py* ]]; then'
    print '  exit 2'
    print 'fi'
    print 'exec /usr/bin/stat "$@"'
  } > "$shim_dir/stat"
  chmod 755 "$shim_dir/stat"
  run_audit "$shim_dir"

  assert_status 1 "$AUDIT_STATUS" "stat operational error"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: de-abacus.py source mode inspection failed"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: de-abacus.py deployed mode inspection failed"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
  assert_contains "$AUDIT_STDOUT" "OK: div_conv"
  assert_contains "$AUDIT_STDERR" "Local deployment audit failed:"
}

test_protected_modes_and_types() {
  new_fixture
  chmod 2600 "$FIXTURE_LOCAL/docker/webserver/.env"
  chmod 1700 "$FIXTURE_HOME/.local/state/n8n-poc"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "protected special modes"
  assert_contains \
    "$AUDIT_STDERR" \
    "private config is not mode 0600: docker/webserver/.env (mode 2600)"
  assert_contains \
    "$AUDIT_STDERR" \
    "n8n state directory is missing or not mode 0700 (mode 1700)"

  new_fixture
  local private_target="$FIXTURE_ROOT/private-target"
  write_synthetic_file "$private_target" "synthetic private target"
  chmod 600 "$private_target"
  rm "$FIXTURE_LOCAL/docker/webserver/.env"
  ln -s "$private_target" "$FIXTURE_LOCAL/docker/webserver/.env"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "protected config symlink"
  assert_contains \
    "$AUDIT_STDERR" \
    "required private config has unsupported type: docker/webserver/.env"

  new_fixture
  local state_target="$FIXTURE_ROOT/state-target"
  mkdir "$state_target"
  chmod 700 "$state_target"
  rmdir "$FIXTURE_HOME/.local/state/n8n-poc"
  ln -s "$state_target" "$FIXTURE_HOME/.local/state/n8n-poc"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "protected state symlink"
  assert_contains "$AUDIT_STDERR" "n8n state path has unsupported type"
}

test_hostile_mktemp_targets_rejected() {
  local target_kind fixed_target
  for target_kind in root repository deployment existing symlink; do
    new_fixture
    case "$target_kind" in
      root)
        fixed_target=/
        ;;
      repository)
        fixed_target="$FIXTURE_REPO"
        ;;
      deployment)
        fixed_target="$FIXTURE_HOME"
        ;;
      existing)
        fixed_target="$FIXTURE_TMP/utilities-deployment-audit.PREEXISTING"
        mkdir "$fixed_target"
        print -r -- "pre-existing content must remain" \
          > "$fixed_target/pre-existing-marker"
        ;;
      symlink)
        mkdir "$FIXTURE_ROOT/unrelated"
        fixed_target="$FIXTURE_ROOT/temp-symlink"
        ln -s "$FIXTURE_ROOT/unrelated" "$fixed_target"
        ;;
    esac
    local marker="$FIXTURE_ROOT/unrelated-marker"
    print -r -- "must remain" > "$marker"
    local shim_dir="$FIXTURE_ROOT/shims"
    mkdir -p "$shim_dir"
    {
      print '#!/bin/zsh'
      printf "print -r -- %q\n" "$fixed_target"
    } > "$shim_dir/mktemp"
    chmod 755 "$shim_dir/mktemp"

    run_audit "$shim_dir"
    assert_status 1 "$AUDIT_STATUS" "hostile mktemp target $target_kind"
    assert_contains \
      "$AUDIT_STDERR" \
      "FAIL: could not initialize private audit temporary directory"
    assert_contains "$marker" "must remain"
    [[ -e "$fixed_target" || -L "$fixed_target" ]] ||
      fail "hostile mktemp target was removed: $target_kind"
  done
}

test_tmp_cleanup_after_chmod_failure() {
  new_fixture
  local shim_dir="$FIXTURE_ROOT/shims"
  mkdir -p "$shim_dir"
  {
    print '#!/bin/zsh'
    print 'if [[ "$*" == *utilities-deployment-audit.* ]]; then'
    print '  exit 2'
    print 'fi'
    print 'exec /bin/chmod "$@"'
  } > "$shim_dir/chmod"
  chmod 755 "$shim_dir/chmod"
  run_audit "$shim_dir"

  assert_status 1 "$AUDIT_STATUS" "audit temporary chmod failure"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: could not initialize private audit temporary directory"
  if find "$FIXTURE_TMP" -mindepth 1 -print -quit | grep -q .; then
    fail "audit temporary directory remained after chmod failure"
  fi
}

test_untracked_project_source_ignored() {
  new_fixture
  write_synthetic_file \
    "$FIXTURE_REPO/tax2/untracked-local.txt" \
    "untracked project source"
  run_audit

  assert_status 0 "$AUDIT_STATUS" "untracked project source"
  assert_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
}

test_staged_project_addition_audited() {
  new_fixture
  write_synthetic_file \
    "$FIXTURE_REPO/tax2/staged-addition.txt" \
    "staged project addition"
  git -C "$FIXTURE_REPO" add tax2/staged-addition.txt
  run_audit

  assert_status 1 "$AUDIT_STATUS" "staged project addition"
  assert_contains "$AUDIT_STDERR" "tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "missing files: 1"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
}

test_direct_source_requires_index_membership() {
  new_fixture
  local source="$FIXTURE_REPO/abacus usage/de-abacus.py"
  local saved="$FIXTURE_ROOT/de-abacus.source"
  cp -p "$source" "$saved"
  git -C "$FIXTURE_REPO" rm -q "abacus usage/de-abacus.py"
  git -C "$FIXTURE_REPO" commit -qm "remove synthetic direct source"
  mkdir -p "${source:h}"
  cp -p "$saved" "$source"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "unindexed direct source"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: de-abacus.py source is not a supported stage-0 index file"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
}

test_untracked_model_module_excluded() {
  new_fixture
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/untracked.py" \
    "untracked model module"
  print -r -- "model_sentinel/model_sentinel/untracked.py" \
    > "$FIXTURE_REPO/.gitignore"
  git -C "$FIXTURE_REPO" add .gitignore
  git -C "$FIXTURE_REPO" commit -qm "ignore synthetic model module"
  run_audit

  assert_status 0 "$AUDIT_STATUS" "untracked model module"
  assert_occurrences "$AUDIT_STDOUT" 1 "OK: model-sentinel zipapp"
}

test_staged_model_module_audited() {
  new_fixture
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/staged_module.py" \
    "staged model module"
  git -C "$FIXTURE_REPO" add \
    model_sentinel/model_sentinel/staged_module.py
  run_audit

  assert_status 1 "$AUDIT_STATUS" "staged model module"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel module staged_module.py is missing from the archive"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_missing_tracked_sources_fail() {
  new_fixture
  rm "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  rm "$FIXTURE_REPO/model_sentinel/model_sentinel/audit.py"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "missing tracked working-tree sources"
  assert_contains "$AUDIT_STDERR" "tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "source-state failures: 1"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel module audit.py source is missing or unsupported"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_staged_project_deletion_fails_source_state() {
  new_fixture
  git -C "$FIXTURE_REPO" rm -q tax2/synthetic-placeholder.txt
  run_audit

  assert_status 1 "$AUDIT_STATUS" "staged project deletion"
  assert_contains "$AUDIT_STDERR" "tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "source-state failures: 1"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 0"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
}

test_staged_root_gitignore_deletion_fails_history_coverage() {
  new_fixture
  print -r -- "*.synthetic-local" > "$FIXTURE_REPO/.gitignore"
  git -C "$FIXTURE_REPO" add .gitignore
  git -C "$FIXTURE_REPO" commit -qm "add synthetic root ignore"
  git -C "$FIXTURE_REPO" rm -q .gitignore
  run_audit

  assert_status 1 "$AUDIT_STATUS" "staged root gitignore deletion"
  assert_contains \
    "$AUDIT_STDERR" \
    "tracked repository .gitignore source state is incomplete"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/docker tracked files"
}

test_tracked_source_symlink_rejected() {
  new_fixture
  local target="$FIXTURE_ROOT/synthetic-source-target"
  write_synthetic_file "$target" "source symlink target"
  rm "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  ln -s "$target" "$FIXTURE_REPO/tax2/synthetic-placeholder.txt"
  git -C "$FIXTURE_REPO" add tax2/synthetic-placeholder.txt
  run_audit

  assert_status 1 "$AUDIT_STATUS" "tracked source symlink"
  assert_contains "$AUDIT_STDERR" "tax2 deployment drift"
  assert_contains "$AUDIT_STDERR" "source-state failures: 1"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
}

test_git_index_collection_failure_suppresses_dependent_ok() {
  new_fixture
  local shim_dir="$FIXTURE_ROOT/shims"
  mkdir -p "$shim_dir"
  {
    print '#!/bin/zsh'
    print 'if [[ "$*" == *"ls-files --stage"* ]]; then'
    print '  exit 128'
    print 'fi'
    print 'exec /usr/bin/git "$@"'
  } > "$shim_dir/git"
  chmod 755 "$shim_dir/git"
  run_audit "$shim_dir"

  assert_status 1 "$AUDIT_STATUS" "Git index collection failure"
  assert_contains \
    "$AUDIT_STDERR" \
    "FAIL: validated Git index snapshot collection failed"
  assert_not_contains "$AUDIT_STDOUT" "OK: de-abacus.py"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
  assert_not_contains "$AUDIT_STDOUT" "OK: ~/tax2 tracked files"
  assert_contains \
    "$AUDIT_STDOUT" \
    "Local-only legacy launchers (not compared):"
  assert_contains "$AUDIT_STDERR" "Local deployment audit failed:"
}

commit_project_file() {
  local relative="$1"
  local label="$2"
  write_synthetic_file "$FIXTURE_REPO/$relative" "$label"
  mkdir -p "$FIXTURE_LOCAL/${relative:h}"
  cp -p "$FIXTURE_REPO/$relative" "$FIXTURE_LOCAL/$relative"
  git -C "$FIXTURE_REPO" add "$relative"
  git -C "$FIXTURE_REPO" commit -qm "add $label"
}

delete_project_source() {
  local relative="$1"
  git -C "$FIXTURE_REPO" rm -q "$relative"
  git -C "$FIXTURE_REPO" commit -qm "delete synthetic project source"
}

test_genuine_stale_project_file() {
  new_fixture
  local relative="docker/docs/retired-synthetic.md"
  commit_project_file "$relative" "retired synthetic documentation"
  delete_project_source "$relative"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "genuine stale project file"
  assert_contains "$AUDIT_STDERR" "docker deployment drift"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
  assert_not_contains "$AUDIT_STDOUT" "$relative"
  # Human diagnostics now include the repository name. Keep private roots out.
  assert_contains "$AUDIT_STDERR" "stale $relative"
  grep -Fvx "  stale $relative" "$AUDIT_STDERR" > "$FIXTURE_ROOT/aggregate"
  assert_not_contains "$FIXTURE_ROOT/aggregate" "$relative"
  assert_not_contains "$AUDIT_STDERR" "$FIXTURE_LOCAL/$relative"
  assert_not_contains "$AUDIT_STDERR" "$FIXTURE_REPO/$relative"
}

test_deleted_and_absent_is_not_stale() {
  new_fixture
  local relative="docker/docs/removed-everywhere.md"
  commit_project_file "$relative" "removed synthetic documentation"
  delete_project_source "$relative"
  rm "$FIXTURE_LOCAL/$relative"
  run_audit

  assert_status 0 "$AUDIT_STATUS" "deleted and absent project file"
  assert_contains "$AUDIT_STDOUT" "OK: ~/docker tracked files"
}

test_tracked_gitignore_suppresses_intentional_local_transition() {
  new_fixture
  local relative="docker/output/generated-synthetic.json"
  commit_project_file "$relative" "generated synthetic output"
  git -C "$FIXTURE_REPO" rm -q "$relative"
  print -r -- "/output/generated-synthetic.json" \
    > "$FIXTURE_REPO/docker/.gitignore"
  git -C "$FIXTURE_REPO" add docker/.gitignore
  git -C "$FIXTURE_REPO" commit -qm "make synthetic output local-only"
  cp -p \
    "$FIXTURE_REPO/docker/.gitignore" \
    "$FIXTURE_LOCAL/docker/.gitignore"
  run_audit

  assert_status 0 "$AUDIT_STATUS" "intentional local transition"
  assert_contains "$AUDIT_STDOUT" "OK: ~/docker tracked files"
}

test_untracked_same_path_does_not_hide_stale_file() {
  new_fixture
  local relative="docker/docs/untracked-collision.md"
  commit_project_file "$relative" "untracked collision source"
  delete_project_source "$relative"
  write_synthetic_file "$FIXTURE_REPO/$relative" "untracked replacement"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "untracked same-path collision"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
}

test_indexed_readd_suppresses_historical_deletion() {
  new_fixture
  local relative="docker/docs/readded-synthetic.md"
  commit_project_file "$relative" "initial re-add source"
  delete_project_source "$relative"
  write_synthetic_file "$FIXTURE_REPO/$relative" "current indexed re-add"
  git -C "$FIXTURE_REPO" add "$relative"
  cp -p "$FIXTURE_REPO/$relative" "$FIXTURE_LOCAL/$relative"
  run_audit

  assert_status 0 "$AUDIT_STATUS" "indexed source re-add"
  assert_contains "$AUDIT_STDOUT" "OK: ~/docker tracked files"
}

test_duplicate_deletion_history_counts_once() {
  new_fixture
  local relative="docker/docs/deleted-twice.md"
  commit_project_file "$relative" "first delete source"
  delete_project_source "$relative"
  write_synthetic_file "$FIXTURE_REPO/$relative" "second delete source"
  git -C "$FIXTURE_REPO" add "$relative"
  git -C "$FIXTURE_REPO" commit -qm "re-add synthetic source"
  git -C "$FIXTURE_REPO" rm -q "$relative"
  git -C "$FIXTURE_REPO" commit -qm "delete synthetic source again"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "duplicate deletion history"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
  assert_not_contains "$AUDIT_STDERR" "stale formerly tracked files: 2"
}

test_rename_origin_is_stale() {
  new_fixture
  local old_relative="docker/docs/old-synthetic-name.md"
  local new_relative="docker/docs/new-synthetic-name.md"
  commit_project_file "$old_relative" "renamed synthetic source"
  mkdir -p "$FIXTURE_REPO/${new_relative:h}"
  git -C "$FIXTURE_REPO" mv "$old_relative" "$new_relative"
  git -C "$FIXTURE_REPO" commit -qm "rename synthetic source"
  cp -p "$FIXTURE_REPO/$new_relative" "$FIXTURE_LOCAL/$new_relative"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "rename-origin stale path"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
}

test_ignore_negation_does_not_hide_stale_file() {
  new_fixture
  local relative="docker/docs/negated-synthetic.md"
  commit_project_file "$relative" "negated ignore source"
  git -C "$FIXTURE_REPO" rm -q "$relative"
  {
    print -r -- "docker/docs/*.md"
    print -r -- "!docker/docs/negated-synthetic.md"
  } > "$FIXTURE_REPO/.gitignore"
  git -C "$FIXTURE_REPO" add .gitignore
  git -C "$FIXTURE_REPO" commit -qm "re-include synthetic stale path"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "winning ignore negation"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
}

test_untracked_ignore_sources_are_not_authoritative() {
  local ignore_kind
  for ignore_kind in nested info global; do
    new_fixture
    local relative="docker/docs/non-authoritative-$ignore_kind.md"
    commit_project_file "$relative" "non-authoritative ignore source"
    delete_project_source "$relative"
    case "$ignore_kind" in
      nested)
        mkdir -p "$FIXTURE_REPO/docker/docs"
        print -r -- "non-authoritative-nested.md" \
          > "$FIXTURE_REPO/docker/docs/.gitignore"
        ;;
      info)
        print -r -- "$relative" \
          >> "$FIXTURE_REPO/.git/info/exclude"
        ;;
      global)
        local global_ignore="$FIXTURE_HOME/global-ignore"
        print -r -- "$relative" > "$global_ignore"
        git -C "$FIXTURE_REPO" config core.excludesFile "$global_ignore"
        ;;
    esac
    run_audit

    assert_status 1 "$AUDIT_STATUS" "non-authoritative $ignore_kind ignore"
    assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
  done
}

test_side_branch_only_deletion_is_excluded() {
  new_fixture
  local main_branch
  main_branch="$(git -C "$FIXTURE_REPO" symbolic-ref --short HEAD)"
  git -C "$FIXTURE_REPO" switch -q -c synthetic-side-branch
  local relative="docker/docs/side-branch-only.md"
  commit_project_file "$relative" "side branch only source"
  delete_project_source "$relative"
  git -C "$FIXTURE_REPO" switch -q "$main_branch"
  run_audit

  assert_status 0 "$AUDIT_STATUS" "side-branch-only deletion"
  assert_contains "$AUDIT_STDOUT" "OK: ~/docker tracked files"
}

test_stale_pathname_with_spaces_is_not_printed() {
  new_fixture
  local relative="docker/docs/retired synthetic name.md"
  commit_project_file "$relative" "spaced stale pathname"
  delete_project_source "$relative"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "stale pathname with spaces"
  assert_contains "$AUDIT_STDERR" "stale formerly tracked files: 1"
  assert_not_contains "$AUDIT_STDOUT" "$relative"
  assert_not_contains "$AUDIT_STDERR" "$relative"
}

test_shallow_history_fails_coverage() {
  new_fixture
  local source_repo="$FIXTURE_REPO"
  local shallow_repo="$FIXTURE_ROOT/shallow-repo"
  git clone -q --depth=1 "file://$source_repo" "$shallow_repo"
  FIXTURE_REPO="$shallow_repo"
  AUDIT_STDOUT="$FIXTURE_ROOT/shallow-audit.stdout"
  AUDIT_STDERR="$FIXTURE_ROOT/shallow-audit.stderr"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "shallow Git history"
  assert_contains "$AUDIT_STDERR" "shallow Git history"
  assert_contains "$AUDIT_STDERR" "stale-file audit is incomplete"
  assert_not_contains "$AUDIT_STDOUT" "Local deployment audit: PASS"
}

test_model_archive_rejects_untracked_extra_module() {
  new_fixture
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/extra.py" \
    "untracked extra archive module"
  build_model_zipapp
  run_audit

  assert_status 1 "$AUDIT_STATUS" "untracked extra archive module"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive contains unexpected entries"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_accepts_installer_layout() {
  new_fixture
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/browse/__init__.py" \
    "tracked browse package"
  write_synthetic_file \
    "$FIXTURE_REPO/model_sentinel/model_sentinel/browse/assets/index.html" \
    "tracked browse asset"
  git -C "$FIXTURE_REPO" add \
    model_sentinel/model_sentinel/browse/__init__.py \
    model_sentinel/model_sentinel/browse/assets/index.html
  git -C "$FIXTURE_REPO" commit -qm "add synthetic browse package"
  build_installer_style_model_zipapp
  run_audit

  assert_status 0 "$AUDIT_STATUS" "installer-style model archive"
  assert_occurrences "$AUDIT_STDOUT" 1 "OK: model-sentinel zipapp"
}

test_model_archive_detects_nested_asset_drift() {
  new_fixture
  local asset="$FIXTURE_REPO/model_sentinel/model_sentinel/browse/assets/index.html"
  write_synthetic_file "$asset" "tracked browse asset"
  git -C "$FIXTURE_REPO" add \
    model_sentinel/model_sentinel/browse/assets/index.html
  git -C "$FIXTURE_REPO" commit -qm "add synthetic browse asset"
  build_installer_style_model_zipapp
  local changed="$FIXTURE_ROOT/changed-browse-asset"
  /usr/bin/tr 's' 'S' < "$asset" > "$changed"
  mv "$changed" "$asset"
  git -C "$FIXTURE_REPO" add model_sentinel/model_sentinel/browse/assets/index.html
  run_audit

  assert_status 1 "$AUDIT_STATUS" "nested model asset drift"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel package entry model_sentinel/browse/assets/index.html is stale"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_invalid_packaged_provenance() {
  new_fixture
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/model-invalid-provenance.zip"
  cat > "$staging/model_sentinel/_packaged_build.py" <<'EOF'
BUILD_KIND = "standalone"
BUILD_REVISION = "unknown"
BUILD_SOURCE_HASH = "0000000000000000000000000000000000000000000000000000000000000000"
BUILD_TIME_UTC = "2026-01-02T03:04:05Z"
EOF
  (
    cd "$staging"
    zip -q -X -r "$archive" __main__.py model_sentinel/
  )
  install_fixture_archive "$archive"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "invalid packaged provenance"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel packaged build provenance is invalid"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_modified_revision() {
  new_fixture
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/model-modified-revision.zip"
  sed 's/^BUILD_REVISION = .*/BUILD_REVISION = "0123456789ab+modified"/' \
    "$staging/model_sentinel/_packaged_build.py" > "$FIXTURE_ROOT/build-info"
  mv "$FIXTURE_ROOT/build-info" "$staging/model_sentinel/_packaged_build.py"
  (cd "$staging" && zip -q -X -r "$archive" __main__.py model_sentinel/)
  install_fixture_archive "$archive"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'modified packaged revision'
  assert_contains "$AUDIT_STDERR" 'model-sentinel packaged build provenance is invalid'
}

test_model_archive_rejects_deleted_index_module() {
  new_fixture
  git -C "$FIXTURE_REPO" rm -q \
    model_sentinel/model_sentinel/audit.py
  git -C "$FIXTURE_REPO" commit -qm "delete synthetic model module"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "deleted module remains in archive"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive contains unexpected entries"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_requires_exact_preamble() {
  new_fixture
  local zipapp="$FIXTURE_SCRIPTS/model-sentinel"
  local remainder="$FIXTURE_ROOT/model-remainder"
  /usr/bin/tail -c +2 "$zipapp" > "$remainder"
  printf '?' > "$zipapp"
  /bin/cat "$remainder" >> "$zipapp"
  chmod 755 "$zipapp"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "incorrect model zipapp preamble"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel zipapp has an invalid executable preamble"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_content_mismatches() {
  new_fixture
  local source="$FIXTURE_REPO/model_sentinel/__main__.py"
  local changed="$FIXTURE_ROOT/changed-entrypoint"
  /usr/bin/tr 's' 'S' < "$source" > "$changed"
  mv "$changed" "$source"
  git -C "$FIXTURE_REPO" add model_sentinel/__main__.py
  run_audit
  assert_status 1 "$AUDIT_STATUS" "model entrypoint content mismatch"
  assert_contains "$AUDIT_STDERR" "model-sentinel __main__.py is stale"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"

  new_fixture
  source="$FIXTURE_REPO/model_sentinel/model_sentinel/audit.py"
  changed="$FIXTURE_ROOT/changed-module"
  /usr/bin/tr 's' 'S' < "$source" > "$changed"
  mv "$changed" "$source"
  git -C "$FIXTURE_REPO" add model_sentinel/model_sentinel/audit.py
  run_audit
  assert_status 1 "$AUDIT_STATUS" "model module content mismatch"
  assert_contains "$AUDIT_STDERR" "model-sentinel module audit.py is stale"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_duplicate_entry() {
  new_fixture
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/duplicate.zip"
  (
    cd "$staging"
    /usr/bin/tar --no-recursion -acf "$archive" \
      __main__.py \
      model_sentinel/ \
      model_sentinel/__init__.py \
      model_sentinel/audit.py \
      model_sentinel/_packaged_build.py \
      __main__.py
  )
  install_fixture_archive "$archive"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "duplicate archive entry"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive contains duplicate entries"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_traversal_entry_without_writes() {
  new_fixture
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/traversal.zip"
  local outside="$FIXTURE_ROOT/escape"
  print -r -- "must not be written" > "$outside"
  (
    cd "$staging"
    zip -q -X "$archive" \
      __main__.py \
      model_sentinel/ \
      model_sentinel/*.py \
      ../escape
  )
  install_fixture_archive "$archive"
  local before_digest
  before_digest="$(shasum -a 256 "$outside")"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "archive traversal entry"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive contains unexpected entries"
  [[ "$(shasum -a 256 "$outside")" == "$before_digest" ]] ||
    fail "archive traversal test changed an external file"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_expected_symlink_entry() {
  new_fixture
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/symlink.zip"
  rm "$staging/model_sentinel/audit.py"
  ln -s __init__.py "$staging/model_sentinel/audit.py"
  (
    cd "$staging"
    zip -q -X -y "$archive" \
      __main__.py \
      model_sentinel/ \
      model_sentinel/*.py
  )
  install_fixture_archive "$archive"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "archive symlink entry"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive entry type or size is invalid"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_encrypted_entries() {
  new_fixture
  local staging="$FIXTURE_ROOT/model-staging"
  local archive="$FIXTURE_ROOT/encrypted.zip"
  (
    cd "$staging"
    zip -q -X -P conspicuously-synthetic-password "$archive" \
      __main__.py \
      model_sentinel/ \
      model_sentinel/*.py
  )
  install_fixture_archive "$archive"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "encrypted archive entries"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive entry encryption state is invalid"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_rejects_truncation() {
  new_fixture
  local zipapp="$FIXTURE_SCRIPTS/model-sentinel"
  local truncated="$FIXTURE_ROOT/truncated"
  local current_size
  current_size="$(stat -f '%z' "$zipapp")"
  /usr/bin/head -c "$((current_size - 12))" "$zipapp" > "$truncated"
  mv "$truncated" "$zipapp"
  chmod 755 "$zipapp"
  run_audit

  assert_status 1 "$AUDIT_STATUS" "truncated archive"
  assert_contains "$AUDIT_STDERR" "model-sentinel archive inventory could not be read"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
}

test_model_archive_bounds_streamed_output() {
  new_fixture
  local shim_dir="$FIXTURE_ROOT/shims"
  mkdir -p "$shim_dir"
  {
    print '#!/bin/zsh'
    printf 'fixture_repo=%q\n' "$FIXTURE_REPO"
    print 'entry="${3:-}"'
    print 'if [[ "$entry" == __main__.py ]]; then'
    print '  /bin/cat "$fixture_repo/model_sentinel/__main__.py"'
    print 'else'
    print '  /bin/cat "$fixture_repo/model_sentinel/model_sentinel/${entry:t}"'
    print 'fi'
    print "printf 'X'"
  } > "$shim_dir/unzip"
  chmod 755 "$shim_dir/unzip"
  run_audit "$shim_dir"

  assert_status 1 "$AUDIT_STATUS" "archive decompression overrun"
  assert_contains \
    "$AUDIT_STDERR" \
    "model-sentinel archive entry streamed size is invalid"
  assert_not_contains "$AUDIT_STDOUT" "OK: model-sentinel zipapp"
  if find "$FIXTURE_TMP" -mindepth 1 -print -quit | grep -q .; then
    fail "bounded archive stream left audit temporary files behind"
  fi
}

queue_case test_passing_baseline
queue_case test_scripts_project_and_command_link_drift
queue_case test_missing_direct_copy
queue_case test_project_byte_drift
queue_case test_project_without_index_files_fails
queue_case test_matching_unstaged_source_and_copy_fails
queue_case test_normalized_worktree_bytes_do_not_match_index
queue_case test_direct_mode_drift
queue_case test_direct_special_mode_drift
queue_case test_project_mode_drift
queue_case test_project_byte_and_mode_dimensions
queue_case test_direct_symlink_rejected
queue_case test_direct_nonregular_types_rejected
queue_case test_model_owner_execute_required
queue_case test_model_owner_executable_modes
queue_case test_compare_operational_error
queue_case test_stat_operational_error
queue_case test_protected_modes_and_types
queue_case test_hostile_mktemp_targets_rejected
queue_case test_tmp_cleanup_after_chmod_failure
queue_case test_untracked_project_source_ignored
queue_case test_staged_project_addition_audited
queue_case test_direct_source_requires_index_membership
queue_case test_untracked_model_module_excluded
queue_case test_staged_model_module_audited
queue_case test_missing_tracked_sources_fail
queue_case test_staged_project_deletion_fails_source_state
queue_case test_staged_root_gitignore_deletion_fails_history_coverage
queue_case test_tracked_source_symlink_rejected
queue_case test_git_index_collection_failure_suppresses_dependent_ok
queue_case test_genuine_stale_project_file
queue_case test_deleted_and_absent_is_not_stale
queue_case test_tracked_gitignore_suppresses_intentional_local_transition
queue_case test_untracked_same_path_does_not_hide_stale_file
queue_case test_indexed_readd_suppresses_historical_deletion
queue_case test_duplicate_deletion_history_counts_once
queue_case test_rename_origin_is_stale
queue_case test_ignore_negation_does_not_hide_stale_file
queue_case test_untracked_ignore_sources_are_not_authoritative
queue_case test_side_branch_only_deletion_is_excluded
queue_case test_stale_pathname_with_spaces_is_not_printed
queue_case test_shallow_history_fails_coverage
queue_case test_model_archive_rejects_untracked_extra_module
queue_case test_model_archive_accepts_installer_layout
queue_case test_model_archive_detects_nested_asset_drift
queue_case test_model_archive_rejects_invalid_packaged_provenance
queue_case test_model_archive_rejects_modified_revision
queue_case test_model_archive_rejects_deleted_index_module
queue_case test_model_archive_requires_exact_preamble
queue_case test_model_archive_content_mismatches
queue_case test_model_archive_rejects_duplicate_entry
queue_case test_model_archive_rejects_traversal_entry_without_writes
queue_case test_model_archive_rejects_expected_symlink_entry
queue_case test_model_archive_rejects_encrypted_entries
queue_case test_model_archive_rejects_truncation
queue_case test_model_archive_bounds_streamed_output


# The retired receipt, AST closure and strict native metadata assertions belonged
# only to the withdrawn deployment framework. Keep ordinary drift/index checks.
test_backtest_drift() {
  new_fixture
  print 'invented drift' >> "$FIXTURE_HOME/invented web root/calculators/backtest/app.js"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'backtest byte drift'
  assert_contains "$AUDIT_STDERR" 'FAIL: backtest static audit unverified: backtest installed code differs from source'
}
# Market history is not redistributable and never acquired by the audit, which
# runs without MARKET_ATLAS_DATA_HOME; a missing installed data pair is flagged by name.
test_backtest_missing_data() {
  new_fixture
  mv -- "$FIXTURE_HOME/invented web root/calculators/backtest/market-data.csv" "$FIXTURE_ROOT/moved market data"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'backtest missing market data'
  assert_contains "$AUDIT_STDERR" 'FAIL: backtest static audit unverified: backtest market data missing or empty in deployment'
}
test_backtest_source_inventory() {
  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached 'Calculation tools/backtest/app.js'
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'backtest removed index source'
  assert_contains "$AUDIT_STDERR" 'FAIL: backtest static source inventory unverified'
}
queue_case test_backtest_drift
queue_case test_backtest_missing_data
queue_case test_backtest_source_inventory

test_calculator_page_deployment() {
  local page="$1"

  new_fixture
  run_audit
  assert_status 0 "$AUDIT_STATUS" "$page passing baseline"
  assert_contains "$AUDIT_STDOUT" "OK: calculators/$page"

  new_fixture
  print 'invented drift' >> "$FIXTURE_HOME/invented web root/calculators/$page"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "$page byte drift"
  assert_contains "$AUDIT_STDERR" "$page bytes differ"

  new_fixture
  chmod 644 "$FIXTURE_HOME/invented web root/calculators/$page"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "$page mode drift"
  assert_contains "$AUDIT_STDERR" "$page mode differs"

  new_fixture
  rm -- "$FIXTURE_HOME/invented web root/calculators/$page"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "missing $page"
  assert_contains "$AUDIT_STDERR" "$page is missing"

  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached "Calculation tools/$page"
  run_audit
  assert_status 1 "$AUDIT_STATUS" "unindexed $page source"
  assert_contains "$AUDIT_STDERR" "$page source is pending deletion"
}
queue_case test_calculator_page_deployment ai-model-timeline.html
queue_case test_calculator_page_deployment annuity-studio.html
queue_case test_calculator_page_deployment pocket-gauge.html
queue_case test_calculator_page_deployment drawdown.html

test_native_colophon_deployment() {
  new_fixture
  local before="$FIXTURE_ROOT/native-before.snapshot"
  local after="$FIXTURE_ROOT/native-after.snapshot"
  write_synthetic_file "$FIXTURE_HOME/.utilities-deploy-backups/colophon-native/synthetic-saved/state.json" 'synthetic backup state'
  write_synthetic_file "$FIXTURE_HOME/.colophon/synthetic-local-state" 'synthetic runtime state'
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"
  assert_status 0 "$AUDIT_STATUS" 'native passing baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: colophon native deployment'
  assert_fixture_unchanged "$before" "$after"
  print 'synthetic binary drift' >> "$FIXTURE_SCRIPTS/colophon"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'native binary drift'
  assert_contains "$AUDIT_STDERR" 'colophon native deployment unverified'

  new_fixture
  print 'synthetic source drift' >> "$FIXTURE_REPO/colophon/src/main.c"
  git -C "$FIXTURE_REPO" add colophon/src/main.c
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'native source drift'
  assert_contains "$AUDIT_STDERR" 'colophon native deployment unverified'

  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached colophon/src/main.c
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'native source removed from index'
  assert_contains "$AUDIT_STDERR" 'colophon native source inventory unverified'

  new_fixture
  git -C "$FIXTURE_REPO" mv colophon colophon-native
  git -C "$FIXTURE_REPO" commit -qm 'synthetic legacy-only source'
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'legacy-only native source is rejected'
  assert_contains "$AUDIT_STDERR" 'colophon native source inventory unverified'
  assert_not_contains "$AUDIT_STDOUT" 'OK: colophon native deployment'

  new_fixture
  rm -- "$FIXTURE_REPO/colophon/assets/MANIFEST"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'missing canonical native input'
  assert_contains "$AUDIT_STDERR" 'colophon native source inventory unverified'
}
queue_case test_native_colophon_deployment

test_native_brew_version_deployment() {
  new_fixture
  local before="$FIXTURE_ROOT/brew-before.snapshot" after="$FIXTURE_ROOT/brew-after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"
  assert_status 0 "$AUDIT_STATUS" 'brew native passing baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: brew-version native deployment'
  assert_fixture_unchanged "$before" "$after"

  new_fixture
  print 'synthetic artifact drift' >> "$FIXTURE_HOME/Library/Scripts/brew-version"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'brew artifact bytes drift'
  assert_contains "$AUDIT_STDERR" 'brew-version native deployment unverified'
  new_fixture
  print 'synthetic drift' >> "$FIXTURE_REPO/brew_version/Sources/synthetic.swift"
  git -C "$FIXTURE_REPO" add brew_version/Sources/synthetic.swift
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'brew source drift'
  assert_contains "$AUDIT_STDERR" 'brew-version native deployment unverified'
  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached brew_version/Package.swift
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'brew source removed from index'
  assert_contains "$AUDIT_STDERR" 'brew-version native source inventory unverified'
  new_fixture
  rm "$FIXTURE_REPO/brew_version/Resources/Info.plist"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'brew required source missing'
  assert_contains "$AUDIT_STDERR" 'brew-version native source inventory unverified'
  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached brew_version/Tests/BrewVersionCLITests/Fixtures/expected-help.txt
  git -C "$FIXTURE_REPO" commit -qm 'Omit synthetic required help input'
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'brew required help missing'
  assert_contains "$AUDIT_STDERR" 'brew-version native source inventory unverified'
  assert_not_contains "$AUDIT_STDERR" 'brew-version native deployment unverified'
}
queue_case test_native_brew_version_deployment

test_storage_monitor_deployment() {
  new_fixture
  local before="$FIXTURE_ROOT/storage-before.snapshot"
  local after="$FIXTURE_ROOT/storage-after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"
  assert_status 0 "$AUDIT_STATUS" 'storage monitor passing baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: storage_monitor deployment'
  assert_fixture_unchanged "$before" "$after"

  new_fixture
  print 'synthetic artifact drift' >> "$FIXTURE_SCRIPTS/storage_monitor_walk"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'storage monitor storage_monitor_walk drift'
  assert_contains "$AUDIT_STDERR" 'storage_monitor deployment unverified (source, launcher, walker or receipt drift)'

  new_fixture
  print 'synthetic native source drift' >> "$FIXTURE_REPO/storage_monitor/native/src/storage_monitor_walk.c"
  git -C "$FIXTURE_REPO" add storage_monitor/native/src/storage_monitor_walk.c
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'storage monitor native source drift'
  assert_contains "$AUDIT_STDERR" 'storage_monitor deployment unverified (source, launcher, walker or receipt drift)'

  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached storage_monitor/native/src/storage_monitor_walk.c
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'storage monitor native source removed from index'
  assert_contains "$AUDIT_STDERR" 'storage_monitor source inventory unverified'

  local response
  for response in \
    "process.stdout.write('OK: storage_monitor deployment')" \
    "process.stdout.write('OK: storage_monitor deployment\\n\\n')" \
    "console.log('OK: storage_monitor deployment'); console.error('synthetic warning')"; do
    new_fixture
    print -r -- "$response" > "$FIXTURE_REPO/tools/deploy_storage_monitor.mjs"
    git -C "$FIXTURE_REPO" add tools/deploy_storage_monitor.mjs
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'storage monitor malformed child success'
    assert_contains "$AUDIT_STDERR" 'storage_monitor child protocol unverified'
    assert_not_contains "$AUDIT_STDOUT" 'OK: storage_monitor deployment'
  done
}
queue_case test_storage_monitor_deployment

test_native_required_installers() {
  local mapping installer label
  for mapping in \
    'tools/deploy_colophon.mjs|colophon native' \
    'tools/deploy_storage_monitor.mjs|storage_monitor' \
    'tools/deploy_brew_version.mjs|brew-version native' \
    'tools/deploy_diskwear.mjs|diskwear native' \
    'tools/deploy_anker_charge_monitor.mjs|anker-charge-monitor native' \
    'tools/deploy_telltale.mjs|telltale native' \
    'tools/deploy_tripwire.mjs|tripwire native'; do
    new_fixture
    installer="${mapping%%|*}"
    label="${mapping#*|}"
    git -C "$FIXTURE_REPO" rm -q --cached "$installer"
    run_audit
    assert_status 1 "$AUDIT_STATUS" "$label installer removed from index"
    assert_contains "$AUDIT_STDERR" "$label source inventory unverified"
    assert_not_contains "$AUDIT_STDOUT" "OK: $label deployment"
  done
}
queue_case test_native_required_installers

test_telltale_leak_checker_required() {
  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached tools/check_no_temp_leaks.sh
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'Telltale checker removed from index'
  assert_contains "$AUDIT_STDERR" 'telltale native source inventory unverified'
  assert_not_contains "$AUDIT_STDOUT" 'OK: telltale native deployment'
  assert_contains "$AUDIT_STDERR" 'tripwire native source inventory unverified'
  assert_not_contains "$AUDIT_STDOUT" 'OK: tripwire native deployment'
  assert_contains "$AUDIT_STDERR" 'diskwear native source inventory unverified'
}
queue_case test_telltale_leak_checker_required

test_native_transaction_helper_required() {
  local label
  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached tools/transaction.mjs
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'transaction helper removed from index'
  for label in 'colophon native' 'storage_monitor' 'brew-version native' 'anker-charge-monitor native' 'telltale native' 'tripwire native' 'diskwear native'; do
    assert_contains "$AUDIT_STDERR" "$label source inventory unverified"
    assert_not_contains "$AUDIT_STDOUT" "OK: $label deployment"
  done
}
queue_case test_native_transaction_helper_required

test_native_shared_app_helper_required() {
  local label
  new_fixture
  git -C "$FIXTURE_REPO" rm -q --cached tools/macos_app_deployment.mjs
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'shared app helper removed from index'
  for label in 'anker-charge-monitor native' 'telltale native' 'tripwire native'; do
    assert_contains "$AUDIT_STDERR" "$label source inventory unverified"
    assert_not_contains "$AUDIT_STDOUT" "OK: $label deployment"
  done
  for label in 'colophon native' 'storage_monitor' 'brew-version native'; do
    assert_not_contains "$AUDIT_STDERR" "$label source inventory unverified"
  done
}
queue_case test_native_shared_app_helper_required

test_native_anker_charge_monitor_deployment() {
  local source response
  new_fixture
  local before="$FIXTURE_ROOT/anker-before.snapshot" after="$FIXTURE_ROOT/anker-after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"
  assert_status 0 "$AUDIT_STATUS" 'synthetic anker baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: anker-charge-monitor native deployment'
  assert_fixture_unchanged "$before" "$after"
  new_fixture
  print 'synthetic drift' >> "$FIXTURE_HOME/Applications/Anker Charge Monitor.app/Contents/MacOS/PrimeMonitor"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'anker artifact drift'
  assert_contains "$AUDIT_STDERR" 'anker-charge-monitor native deployment unverified'
  for source in anker_charge_monitor/Sources/synthetic.swift anker_charge_monitor/tools/install.sh tools/deploy_anker_charge_monitor.mjs; do
    new_fixture
    git -C "$FIXTURE_REPO" rm -q --cached "$source"
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'anker source deletion'
    assert_contains "$AUDIT_STDERR" 'anker-charge-monitor native source inventory unverified'
  done
  new_fixture
  print 'synthetic staged drift' >> "$FIXTURE_REPO/anker_charge_monitor/Sources/synthetic.swift"
  git -C "$FIXTURE_REPO" add anker_charge_monitor/Sources/synthetic.swift
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'anker staged source drift'
  assert_contains "$AUDIT_STDERR" 'App source drift; redeploy with node tools/deploy_anker_charge_monitor.mjs'
  assert_contains "$AUDIT_STDERR" 'anker-charge-monitor native deployment unverified'
  assert_not_contains "$AUDIT_STDOUT" 'OK: anker-charge-monitor native deployment'
  for response in \
    "process.stdout.write('OK: anker-charge-monitor native deployment')" \
    "console.log('OK: anker-charge-monitor native deployment'); console.error('synthetic warning')" \
    "process.stdout.write('OK: anker-charge-monitor native deployment\\n\\n')"; do
    new_fixture
    print -r -- "$response" > "$FIXTURE_REPO/tools/deploy_anker_charge_monitor.mjs"
    git -C "$FIXTURE_REPO" add tools/deploy_anker_charge_monitor.mjs
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'anker malformed child success'
    assert_contains "$AUDIT_STDERR" 'anker-charge-monitor native child protocol unverified'
  done
  new_fixture
  print -r -- "process.exitCode=1" > "$FIXTURE_REPO/tools/deploy_anker_charge_monitor.mjs"
  git -C "$FIXTURE_REPO" add tools/deploy_anker_charge_monitor.mjs
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'anker silent installer failure'
  [[ "$(grep -F -- 'FAIL: anker-charge-monitor native deployment' "$AUDIT_STDERR")" == 'FAIL: anker-charge-monitor native deployment unverified (source, app or receipt drift)' ]] || fail 'anker silent installer failure: expected the bare drift message'
  # An installer reason is printed verbatim: backslash sequences are not expanded as escapes.
  new_fixture
  print -r -- 'process.stderr.write(String.raw`synthetic reason a\tb\nc\\d %s`+"\n");process.exitCode=1' > "$FIXTURE_REPO/tools/deploy_anker_charge_monitor.mjs"
  git -C "$FIXTURE_REPO" add tools/deploy_anker_charge_monitor.mjs
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'anker installer reason with backslashes'
  [[ "$(grep -F -- 'FAIL: anker-charge-monitor native deployment' "$AUDIT_STDERR")" == 'FAIL: anker-charge-monitor native deployment unverified (source, app or receipt drift): synthetic reason a\tb\nc\\d %s' ]] || fail 'anker installer reason: expected the reason printed verbatim on one line'
}
queue_case test_native_anker_charge_monitor_deployment

# Port: test_native_anker_charge_monitor_deployment above, plus a required font input.
test_native_telltale_deployment() {
  local source response
  new_fixture
  local before="$FIXTURE_ROOT/telltale-before.snapshot" after="$FIXTURE_ROOT/telltale-after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"
  assert_status 0 "$AUDIT_STATUS" 'synthetic telltale baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: telltale native deployment'
  assert_fixture_unchanged "$before" "$after"
  new_fixture
  print 'synthetic drift' >> "$FIXTURE_HOME/Applications/Telltale.app/Contents/MacOS/Telltale"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'telltale artifact drift'
  assert_contains "$AUDIT_STDERR" 'telltale native deployment unverified'
  for source in telltale/Sources/synthetic.swift telltale/tools/install.sh telltale/Resources/Fonts/OFL.txt tools/deploy_telltale.mjs; do
    new_fixture
    git -C "$FIXTURE_REPO" rm -q --cached "$source"
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'telltale source deletion'
    assert_contains "$AUDIT_STDERR" 'telltale native source inventory unverified'
  done
  new_fixture
  print 'synthetic staged drift' >> "$FIXTURE_REPO/telltale/Sources/synthetic.swift"
  git -C "$FIXTURE_REPO" add telltale/Sources/synthetic.swift
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'telltale staged source drift'
  assert_contains "$AUDIT_STDERR" 'App source drift; redeploy with node tools/deploy_telltale.mjs'
  assert_contains "$AUDIT_STDERR" 'telltale native deployment unverified'
  assert_not_contains "$AUDIT_STDOUT" 'OK: telltale native deployment'
  for response in \
    "process.stdout.write('OK: telltale native deployment')" \
    "console.log('OK: telltale native deployment'); console.error('synthetic warning')" \
    "process.stdout.write('OK: telltale native deployment\\n\\n')"; do
    new_fixture
    print -r -- "$response" > "$FIXTURE_REPO/tools/deploy_telltale.mjs"
    git -C "$FIXTURE_REPO" add tools/deploy_telltale.mjs
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'telltale malformed child success'
    assert_contains "$AUDIT_STDERR" 'telltale native child protocol unverified'
  done
}
queue_case test_native_telltale_deployment

test_native_diskwear_deployment() {
  new_fixture
  snapshot_fixture "$FIXTURE_ROOT/before"
  run_audit
  snapshot_fixture "$FIXTURE_ROOT/after"
  assert_status 0 "$AUDIT_STATUS" 'synthetic Disk Wear baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: diskwear native deployment'
  cmp "$FIXTURE_ROOT/before" "$FIXTURE_ROOT/after" || fail 'Disk Wear audit wrote state'
  local metadata="$FIXTURE_HOME/Applications/Disk Wear/.DS_Store"
  print -r -- 'synthetic folder view' > "$metadata"
  run_audit
  assert_status 0 "$AUDIT_STATUS" 'Disk Wear Finder metadata'
  assert_contains "$AUDIT_STDOUT" 'OK: diskwear native deployment'
  [[ "$(cat "$metadata")" == 'synthetic folder view' ]] || fail 'Fleet audit changed Finder metadata'
  rm "$FIXTURE_SCRIPTS/diskwear"
  ln -s 'synthetic-foreign' "$FIXTURE_SCRIPTS/diskwear"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'Disk Wear link drift'
  assert_contains "$AUDIT_STDERR" 'diskwear native deployment unverified'
  git -C "$FIXTURE_REPO" rm -q --cached diskwear/Packaging/package.zsh
  run_audit
  assert_contains "$AUDIT_STDERR" 'diskwear native source inventory unverified'
}
queue_case test_native_diskwear_deployment

test_native_tripwire_deployment() {
  local source response
  new_fixture
  local before="$FIXTURE_ROOT/tripwire-before.snapshot" after="$FIXTURE_ROOT/tripwire-after.snapshot"
  snapshot_fixture "$before"
  run_audit
  snapshot_fixture "$after"
  assert_status 0 "$AUDIT_STATUS" 'synthetic tripwire baseline'
  assert_contains "$AUDIT_STDOUT" 'OK: tripwire native deployment'
  assert_fixture_unchanged "$before" "$after"
  new_fixture
  print 'synthetic drift' >> "$FIXTURE_HOME/Applications/Tripwire.app/Contents/MacOS/Tripwire"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'tripwire artifact drift'
  assert_contains "$AUDIT_STDERR" 'tripwire native deployment unverified'
  for source in tripwire/Sources/synthetic.swift tripwire/tools/install.sh tripwire/Resources/AppIcon.icns tools/deploy_tripwire.mjs; do
    new_fixture
    git -C "$FIXTURE_REPO" rm -q --cached "$source"
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'tripwire source deletion'
    assert_contains "$AUDIT_STDERR" 'tripwire native source inventory unverified'
  done
  new_fixture
  print 'synthetic staged drift' >> "$FIXTURE_REPO/tripwire/Sources/synthetic.swift"
  git -C "$FIXTURE_REPO" add tripwire/Sources/synthetic.swift
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'tripwire staged source drift'
  assert_contains "$AUDIT_STDERR" 'App source drift; redeploy with node tools/deploy_tripwire.mjs'
  assert_contains "$AUDIT_STDERR" 'tripwire native deployment unverified'
  assert_not_contains "$AUDIT_STDOUT" 'OK: tripwire native deployment'
  for response in \
    "process.stdout.write('OK: tripwire native deployment')" \
    "console.log('OK: tripwire native deployment'); console.error('synthetic warning')" \
    "process.stdout.write('OK: tripwire native deployment\\n\\n')"; do
    new_fixture
    print -r -- "$response" > "$FIXTURE_REPO/tools/deploy_tripwire.mjs"
    git -C "$FIXTURE_REPO" add tools/deploy_tripwire.mjs
    run_audit
    assert_status 1 "$AUDIT_STATUS" 'tripwire malformed child success'
    assert_contains "$AUDIT_STDERR" 'tripwire native child protocol unverified'
  done
}
queue_case test_native_tripwire_deployment

test_copy_manifest_and_lifecycle() {
  new_fixture
  print 'synthetic wrapper drift' >> "$FIXTURE_SCRIPTS/apple-health-extract"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'wrapper drift'
  assert_contains "$AUDIT_STDERR" 'apple-health-extract bytes differ'

  new_fixture
  print '{invalid' > "$FIXTURE_REPO/tools/deployment_copies.json"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'modified manifest'
  assert_contains "$AUDIT_STDERR" 'deployment copy manifest is unreadable, invalid, or modified'
  git -C "$FIXTURE_REPO" add tools/deployment_copies.json
  git -C "$FIXTURE_REPO" commit -qm 'synthetic malformed manifest'
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'malformed committed manifest'
  assert_contains "$AUDIT_STDERR" 'deployment copy manifest is unreadable, invalid, or modified'

  new_fixture
  jq '(.scripts[], .projects[]) |= del(.smoke, .entrypoint)' "$FIXTURE_REPO/tools/deployment_copies.json" > "$FIXTURE_ROOT/manifest.json"
  cp "$FIXTURE_ROOT/manifest.json" "$FIXTURE_REPO/tools/deployment_copies.json"
  print 'synthetic updated source' >> "$FIXTURE_REPO/div_conv/div_conv"
  git -C "$FIXTURE_REPO" add .
  git -C "$FIXTURE_REPO" commit -qm 'synthetic update'
  git init -q --bare -b main "$FIXTURE_ROOT/origin.git"
  git -C "$FIXTURE_REPO" remote add origin "$FIXTURE_ROOT/origin.git"
  git -C "$FIXTURE_REPO" push -q origin main
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'source update is drift'
  HOME="$FIXTURE_HOME" "$FIXTURE_NODE" "$FIXTURE_REPO/tools/deploy_copies.mjs" --repo "$FIXTURE_REPO" --scripts-dir "$FIXTURE_SCRIPTS" --local-root "$FIXTURE_LOCAL" --only div_conv > "$FIXTURE_ROOT/deploy.stdout" 2> "$FIXTURE_ROOT/deploy.stderr" || {
    cat "$FIXTURE_ROOT/deploy.stderr" >&2
    fail 'copy deployer lifecycle'
  }
  run_audit
  assert_status 0 "$AUDIT_STATUS" 'deployed source audit'
}
queue_case test_copy_manifest_and_lifecycle


check_events() {
  "$FIXTURE_NODE" --input-type=module - "$FIXTURE_REPO" "$AUDIT_STDOUT" "$AUDIT_STATUS" <<'NODE'
import fs from 'node:fs';
import assert from 'node:assert/strict';
const [root, file, code] = process.argv.slice(2);
const {observation} = await import(root + '/tools/fleet_report.mjs');
const bytes = fs.readFileSync(file);
observation(bytes, Number(code));
assert.doesNotMatch(bytes.toString('latin1'), /SECRET|not-a-secret|FORGED/);
NODE
  tr '\0' '|' < "$AUDIT_STDOUT" > "$FIXTURE_ROOT/records"
  [[ -z "$(find "$FIXTURE_TMP" -mindepth 1 -print -quit)" ]] || fail 'scratch leaked'
}

test_fleet_groups() {
  new_fixture
  local retired=$'docker/retired %\t\n\303\251'
  commit_project_file "$retired" retired
  delete_project_source "$retired"
  print wrong >> "$FIXTURE_LOCAL/docker/synthetic-placeholder.txt"
  chmod 755 "$FIXTURE_LOCAL/docker/synthetic-placeholder.txt"
  rm "$FIXTURE_LOCAL/docker/llm_collector/README.md" "$FIXTURE_SCRIPTS/div_conv"
  mkdir "$FIXTURE_LOCAL/docker/llm_collector/README.md"
  rm "$FIXTURE_LOCAL/docker/llm_collector/migrate.sh"
  chmod 644 "$FIXTURE_LOCAL/docker/webserver/.env"
  print wrong >> "$FIXTURE_HOME/invented web root/calculators/backtest/app.js"
  print wrong >> "$FIXTURE_HOME/Applications/Tripwire.app/Contents/MacOS/Tripwire"
  run_audit '' --events
  assert_status 1 "$AUDIT_STATUS"
  check_events
  assert_contains "$AUDIT_STDERR" 'stale docker/retired%20%25%09%0A%C3%A9'
  assert_contains "$FIXTURE_ROOT/records" 'group|direct|div_conv|1|detail|div_conv|div_conv/div_conv|missing|'
  assert_contains "$FIXTURE_ROOT/records" 'group|project|docker|1,1,1,1,1,0,0|'
  assert_contains "$FIXTURE_ROOT/records" 'end|fleet|5|complete|'
  assert_contains "$AUDIT_STDERR" 'tripwire native deployment unverified'
  assert_contains "$AUDIT_STDERR" 'backtest static audit unverified'
  assert_contains "$AUDIT_STDERR" 'private config is not mode 0600'
}

test_fleet_operational() {
  new_fixture
  commit_project_file docker/hidden/former retired
  delete_project_source docker/hidden/former
  chmod 000 "$FIXTURE_LOCAL/docker/hidden" "$FIXTURE_LOCAL/docker/llm_collector"
  run_audit '' --events
  chmod 700 "$FIXTURE_LOCAL/docker/hidden" "$FIXTURE_LOCAL/docker/llm_collector"
  assert_status 1 "$AUDIT_STATUS"
  check_events
  assert_contains "$FIXTURE_ROOT/records" 'group|project|docker|0,0,0,0,0,0,4|'
  assert_contains "$FIXTURE_ROOT/records" 'docker/hidden/former|operational|'
  assert_contains "$FIXTURE_ROOT/records" 'docker/llm_collector/README.md|operational|'
  mv "$FIXTURE_SCRIPTS" "$FIXTURE_HOME/unsafe"
  ln -s "$FIXTURE_HOME/unsafe" "$FIXTURE_SCRIPTS"
  run_audit
  assert_status 1 "$AUDIT_STATUS"
  assert_contains "$AUDIT_STDERR" 'div_conv metadata inspection failed'
  assert_contains "$AUDIT_STDERR" 'model-sentinel zipapp metadata inspection failed'
  assert_contains "$AUDIT_STDERR" 'tm-snapshot-monitor command link metadata inspection failed'
}

test_fleet_ambiguous_ancestor() {
  new_fixture
  FIXTURE_SCRIPTS="$FIXTURE_HOME/Library/absent/../Scripts"
  run_audit
  assert_status 1 "$AUDIT_STATUS" 'ambiguous scripts root'
  assert_contains "$AUDIT_STDERR" 'div_conv metadata inspection failed'
  assert_not_contains "$AUDIT_STDERR" 'div_conv is missing'
  run_audit '' --events
  assert_status 1 "$AUDIT_STATUS" 'ambiguous scripts root events'
  check_events
  assert_contains "$FIXTURE_ROOT/records" 'detail|div_conv|div_conv/div_conv|operational|'
  assert_contains "$FIXTURE_ROOT/records" 'group|project|time_machine_snapshot_monitor|0,0,0,0,0,0,1|'
  assert_not_contains "$FIXTURE_ROOT/records" '|missing|'
}
queue_case test_fleet_ambiguous_ancestor

test_fleet_quit() {
  new_fixture
  local shim="$FIXTURE_ROOT/shims"
  mkdir "$shim"
  cat > "$shim/chmod" <<'SH'
#!/bin/zsh
kill -QUIT "$PPID"
exec /bin/chmod "$@"
SH
  chmod 755 "$shim/chmod"
  run_audit "$shim" --events
  assert_status 131 "$AUDIT_STATUS" 'audit QUIT'
  [[ ! -s "$AUDIT_STDOUT" ]] || fail 'interrupted audit emitted events'
  [[ -z "$(find "$FIXTURE_TMP" -mindepth 1 -print -quit)" ]] || fail 'QUIT leaked scratch'
}
queue_case test_fleet_quit

test_fleet_hash_failures() {
  new_fixture
  local shim="$FIXTURE_ROOT/shims"
  mkdir "$shim"
  cat > "$shim/git" <<'SH'
#!/bin/zsh
if [[ "$3" == hash-object ]] && grep -Fxq -- "${@[-1]}" "$0:h/fail"; then
  exit 1
fi
exec /usr/bin/git "$@"
SH
  chmod 755 "$shim/git"
  print tripwire/Makefile > "$shim/fail"
  print wrong >> "$FIXTURE_LOCAL/docker/synthetic-placeholder.txt"
  run_audit "$shim" --events
  assert_status 1 "$AUDIT_STATUS" 'native hash failure'
  check_events
  assert_contains "$AUDIT_STDERR" 'tripwire native source inventory unverified'
  assert_contains "$FIXTURE_ROOT/records" 'group|other|fleet|0|group|other|fleet|0|'
  assert_contains "$FIXTURE_ROOT/records" 'end|fleet|3|complete|'
  run_audit "$shim" --report /usr/bin/true
  assert_status 1 "$AUDIT_STATUS" 'native failure with Docker drift'
  assert_contains "$AUDIT_STDOUT" 'after audit exit 1 unclassified 2'
  assert_contains "$AUDIT_STDOUT" 'project docker docker/synthetic-placeholder.txt bytes'

  print -l div_conv/div_conv docker/synthetic-placeholder.txt > "$shim/fail"
  run_audit "$shim" --events
  assert_status 1 "$AUDIT_STATUS" 'file source hash failures'
  check_events
  assert_contains "$FIXTURE_ROOT/records" 'detail|div_conv|div_conv/div_conv|source|'
  assert_contains "$FIXTURE_ROOT/records" 'detail|docker|docker/synthetic-placeholder.txt|source|'
  assert_contains "$FIXTURE_ROOT/records" 'end|fleet|4|complete|'

  commit_project_file .gitignore '*.synthetic-local'
  print .gitignore > "$shim/fail"
  run_audit "$shim" --events
  assert_status 1 "$AUDIT_STATUS" 'ignore hash failure'
  check_events
  assert_contains "$FIXTURE_ROOT/records" 'group|unknown|fleet|0|group|unknown|fleet|0|'
}
queue_case test_fleet_hash_failures

test_fleet_inventory() {
  new_fixture
  local shim="$FIXTURE_ROOT/shims" manifest="$FIXTURE_REPO/tools/deployment_copies.json" mode
  mkdir "$shim"
  cat > "$shim/git" <<'SH'
#!/bin/zsh
case "$(<"$0:h/mode"):$*" in
  index:*'ls-files --stage'*|pending:*'diff --cached'*|history:*'log --first-parent'*' -- docker')
    /usr/bin/git "$@" && printf unterminated ;;
  empty:*'ls-files --stage'*) exit 0 ;;
  *) exec /usr/bin/git "$@" ;;
esac
SH
  chmod 755 "$shim/git"
  for mode in index empty pending history; do
    print "$mode" > "$shim/mode"
    run_audit "$shim" --events
    assert_status 1 "$AUDIT_STATUS" "$mode truncation"
    check_events
    assert_contains "$FIXTURE_ROOT/records" 'group|unknown|fleet|0|'
    assert_not_contains "$AUDIT_STDERR" 'OK: ~/docker tracked files'
    if [[ "$mode" != history ]]; then
      assert_not_contains "$AUDIT_STDERR" 'OK: div_conv'
    fi
  done
  rm "$shim/git"
  cat > "$shim/jq" <<'SH'
#!/bin/zsh
if [[ "$1" == -j ]]; then
  case "$(<"$0:h/mode")" in
    fail) exit 1 ;;
    drop) /usr/bin/jq 'del(.scripts[0])' "$3" | /usr/bin/jq -j "$2"; exit $? ;;
  esac
fi
exec /usr/bin/jq "$@"
SH
  chmod 755 "$shim/jq"
  for mode in fail drop; do
    print "$mode" > "$shim/mode"
    run_audit "$shim" --events
    assert_status 1 "$AUDIT_STATUS" "$mode extraction"
    assert_contains "$AUDIT_STDERR" 'deployment copy manifest is unreadable'
    [[ ! -s "$AUDIT_STDOUT" ]] || fail 'manifest error emitted events'
  done
  cp "$manifest" "$FIXTURE_ROOT/original"
  for mode in scripts projects; do
    jq ".$mode = []" "$FIXTURE_ROOT/original" > "$manifest"
    git -C "$FIXTURE_REPO" commit -qm "synthetic empty $mode" -- tools/deployment_copies.json
    run_audit '' --events
    assert_status 0 "$AUDIT_STATUS" "empty $mode"
    check_events
    assert_contains "$AUDIT_STDERR" 'OK: ~/docker tracked files'
    assert_contains "$AUDIT_STDERR" 'OK: calculators/drawdown.html'
  done
}
queue_case test_fleet_groups
queue_case test_fleet_operational
queue_case test_fleet_inventory


test_fleet_channel() {
  new_fixture
  local shim="$FIXTURE_ROOT/shims"
  mkdir "$shim"
  cat > "$shim/rm" <<'SH'
#!/bin/zsh
print -rn -- $'FORGED\0fleet\00\0complete\0'
/bin/sleep 15 &!
print "$!" > "$0:h/sleeper"
exec /bin/rm "$@"
SH
  chmod 755 "$shim/rm"
  cat > "$FIXTURE_ROOT/pipe.mjs" <<'NODE'
import {spawn} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
const child = spawn(process.argv[2], process.argv.slice(3), {stdio: ['ignore','pipe','inherit']});
child.stdout.pipe(process.stdout);
let timer;
child.on('exit', code => {
  process.exitCode = code;
  timer = setTimeout(() => {
    console.error('event descriptor inherited by sleeper');
    process.exitCode = 1;
    child.stdout.destroy();
  }, 2000);
});
child.on('close', () => {
  clearTimeout(timer);
  const sleeper = fs.readFileSync(path.join(import.meta.dirname, 'shims/sleeper'), 'utf8');
  process.kill(Number(sleeper), 'SIGTERM');
});
NODE
  run_audit "$shim" --pipe
  assert_status 0 "$AUDIT_STATUS" 'event pipe cleanup'
  assert_contains "$AUDIT_STDERR" FORGED
  check_events
  run_audit '' --bad-output
  assert_status 1 "$AUDIT_STATUS" 'failed event write'
  assert_contains "$AUDIT_STDERR" 'Local deployment audit: PASS'
}
queue_case test_fleet_channel

test_collector_fleet_report() {
  new_fixture
  git init -q --bare -b main "$FIXTURE_ROOT/origin.git"
  git -C "$FIXTURE_REPO" remote add origin "$FIXTURE_ROOT/origin.git"
  git -C "$FIXTURE_REPO" push -q origin main
  run_audit
  assert_status 0 "$AUDIT_STATUS" 'collector baseline'
  local copy="$FIXTURE_LOCAL/docker/llm_collector"
  local docs='project docker docker/llm_collector/README.md bytes'
  local script='project docker docker/llm_collector/migrate.sh mode'
  print synthetic >> "$copy/README.md"
  chmod 644 "$copy/migrate.sh"
  run_audit '' --report /usr/bin/true
  assert_status 1 "$AUDIT_STATUS" 'unrelated success'
  assert_contains "$AUDIT_STDOUT" 'command synthetic exit 0'
  assert_contains "$AUDIT_STDOUT" 'after audit exit 1 unclassified 0'
  assert_contains "$AUDIT_STDOUT" 'both audits'
  assert_contains "$AUDIT_STDOUT" "$docs"
  assert_contains "$AUDIT_STDOUT" "$script"
  assert_contains "$AUDIT_STDOUT" 'before only (none)'
  assert_contains "$AUDIT_STDOUT" 'after only (none)'
  run_audit '' --report node tools/sync_collector_support.mjs
  assert_status 0 "$AUDIT_STATUS" 'collector support sync'
  assert_contains "$AUDIT_STDOUT" 'both audits (none)'
  assert_contains "$AUDIT_STDOUT" 'after only (none)'
  assert_contains "$AUDIT_STDOUT" "$docs"
  assert_contains "$AUDIT_STDOUT" "$script"
  run_audit '' --report node tools/sync_collector_support.mjs
  assert_status 0 "$AUDIT_STATUS" 'collector support repeat'
  assert_contains "$AUDIT_STDOUT" 'both audits (none)'
  assert_contains "$AUDIT_STDOUT" 'after only (none)'
  assert_contains "$AUDIT_STDOUT" 'before only (none)'
  print synthetic >> "$copy/README.md"
  run_audit '' --report /bin/zsh -fc 'cp -p docker/llm_collector/README.md "$HOME/docker/llm_collector/README.md" && chmod 644 "$HOME/docker/llm_collector/migrate.sh"'
  assert_status 1 "$AUDIT_STATUS" 'swapped failures'
  grep -A1 '^after only$' "$AUDIT_STDOUT" | grep -Fq "$script" || fail 'missing after-only script'
  grep -A1 '^before only$' "$AUDIT_STDOUT" | grep -Fq "$docs" || fail 'missing before-only documentation'
}
queue_case test_collector_fleet_report

if [[ -n "${CHECK_LOCAL_DEPLOYMENTS_TESTS_INJECT_FAILURE:-}" ]]; then
  SUITE_CASES=(synthetic_failing_case)
fi
# Each case runs in a subshell so a failure stops the suite here, at top level,
# where the EXIT trap still removes the suite root.
for suite_case in "${SUITE_CASES[@]}"; do
  ( ${(Q)${(z)suite_case}} )
done

print -- "check_local_deployments tests: PASS"
