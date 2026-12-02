#!/bin/sh
# Run a command in Colophon's development Python: an offline uv environment
# built from requirements-dev.txt on Homebrew Python 3.14. POSIX sh because it
# must run before any Python exists. `--check` verifies the environment.
set -eu
project_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
requirements="$project_dir/requirements-dev.txt"

# Mirror clean_environment() in tools/run_project_tests.py, plus UV_PYTHON.
venv_bin=
if [ -n "${VIRTUAL_ENV:-}" ]; then
    venv_bin=$(CDPATH= cd -- "$VIRTUAL_ENV/bin" 2>/dev/null && pwd -P) || venv_bin=
fi
unset VIRTUAL_ENV PYTHONHOME PYTHONPATH PYTHONUSERBASE UV_SYSTEM_PYTHON UV_BREAK_SYSTEM_PACKAGES UV_PYTHON
for name in $(env | sed -n 's/^\(PYTEST_[A-Za-z0-9_]*\)=.*/\1/p'); do
    unset "$name"
done
clean_path=
old_ifs=$IFS
IFS=:
set -f
for entry in ${PATH:-}; do
    [ -n "$entry" ] || continue
    if resolved=$(CDPATH= cd -- "$entry" 2>/dev/null && pwd -P); then
        if [ -n "$venv_bin" ] && [ "$resolved" = "$venv_bin" ]; then continue; fi
        case $resolved in
        */bin) if [ -f "${resolved%/bin}/pyvenv.cfg" ]; then continue; fi ;;
        esac
    fi
    clean_path=${clean_path:+$clean_path:}$entry
done
set +f
IFS=$old_ifs
PATH=$clean_path
UV_PYTHON_DOWNLOADS=never
PYTHONDONTWRITEBYTECODE=1
export PATH UV_PYTHON_DOWNLOADS PYTHONDONTWRITEBYTECODE

if ! interp=$(uv python find --system --no-python-downloads 3.14); then
    echo 'colophon: Homebrew Python 3.14 is required (brew install python@3.14)' >&2
    exit 1
fi

if [ "$#" -eq 1 ] && [ "$1" = --check ]; then
    check='import sys
sys.path.insert(0, sys.argv[1])
from dev_python import require_dev_interpreter
require_dev_interpreter(sys.argv[2])'
    if uv run --no-project --isolated --offline --no-python-downloads --python "$interp" --with-requirements "$requirements" \
        python -B -c "$check" "$project_dir/tools" "$project_dir"; then
        exit 0
    fi
    echo 'colophon: could not start Colophon'"'"'s development Python offline (error above). If uv reports packages missing from its cache, fill it once, with approval (network):' >&2
    printf '%s\n' "env -u VIRTUAL_ENV UV_PYTHON_DOWNLOADS=never uv run --no-project --isolated --no-python-downloads --python '$interp' --with-requirements '$requirements' python -B -c pass" >&2
    exit 1
fi

exec uv run --no-project --isolated --offline --no-python-downloads --python "$interp" --with-requirements "$project_dir/requirements-dev.txt" "$@"
