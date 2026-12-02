import os
from pathlib import Path
import subprocess

import pytest

PROJECT_DIR = Path(__file__).resolve().parents[1]
HELPER = PROJECT_DIR / 'tools/uv-python.sh'
REQUIREMENTS = PROJECT_DIR / 'requirements-dev.txt'
FAKE_INTERP = '/opt/homebrew/opt/python@3.14/bin/python3.14'
MISSING_INTERPRETER = 'colophon: Homebrew Python 3.14 is required (brew install python@3.14)'
CHECK_FAILURE = ("colophon: could not start Colophon's development Python offline (error above). "
                 'If uv reports packages missing from its cache, fill it once, with approval (network):')
UV_COMMAND = ['run', '--no-project', '--isolated', '--offline', '--no-python-downloads',
              '--python', FAKE_INTERP, '--with-requirements', str(REQUIREMENTS)]
REMOVED = ('VIRTUAL_ENV', 'PYTHONHOME', 'PYTHONPATH', 'PYTHONUSERBASE', 'UV_SYSTEM_PYTHON',
           'UV_BREAK_SYSTEM_PACKAGES', 'UV_PYTHON', 'PYTEST_SYNTHETIC_OPTION')

STUB = r'''#!/bin/sh
record="$(dirname -- "$0")/../record"
if [ "$1" = python ]; then
    printf '%s\0' "$@" > "$record/find.args"
    if [ -n "${STUB_FIND_STATUS:-}" ]; then
        echo 'stub uv: no interpreter found' >&2
        exit "$STUB_FIND_STATUS"
    fi
    echo '@INTERP@'
    exit 0
fi
printf '%s\0' "$@" > "$record/run.args"
/usr/bin/env > "$record/run.env"
if [ -n "${STUB_RUN_STATUS:-}" ]; then
    echo 'stub uv: package missing from cache' >&2
    exit "$STUB_RUN_STATUS"
fi
'''


@pytest.fixture
def stub(tmp_path):
    bin_dir = tmp_path / 'stub-bin'
    bin_dir.mkdir()
    (tmp_path / 'record').mkdir()
    uv = bin_dir / 'uv'
    uv.write_text(STUB.replace('@INTERP@', FAKE_INTERP), encoding='utf-8')
    uv.chmod(0o755)
    active = tmp_path / 'active-venv'
    (active / 'bin').mkdir(parents=True)
    other = tmp_path / 'other-venv'
    (other / 'bin').mkdir(parents=True)
    (other / 'pyvenv.cfg').write_text('home = /synthetic\n', encoding='utf-8')
    env = dict(os.environ)
    env.update({
        'PATH': os.pathsep.join([str(active / 'bin'), str(bin_dir), str(other / 'bin'), env['PATH']]),
        'VIRTUAL_ENV': str(active),
        'PYTHONHOME': '/synthetic/home',
        'PYTHONPATH': '/synthetic/path',
        'PYTHONUSERBASE': '/synthetic/userbase',
        'UV_SYSTEM_PYTHON': '1',
        'UV_BREAK_SYSTEM_PACKAGES': '1',
        'UV_PYTHON': '/synthetic/python',
        'PYTEST_SYNTHETIC_OPTION': 'x',
        'PYTHONDONTWRITEBYTECODE': '0',
        'UV_PYTHON_DOWNLOADS': 'automatic',
    })
    return tmp_path, env, (active / 'bin', other / 'bin')


def run_helper(env, *args, **extra):
    return subprocess.run([str(HELPER), *args], env={**env, **extra},
                          capture_output=True, text=True, check=False)


def recorded_args(tmp_path, name):
    data = (tmp_path / 'record' / name).read_text(encoding='utf-8')
    assert data.endswith('\0')
    return data[:-1].split('\0')


def recorded_env(tmp_path):
    env = {}
    for line in (tmp_path / 'record/run.env').read_text(encoding='utf-8').splitlines():
        name, sep, value = line.partition('=')
        if sep:
            env[name] = value
    return env


def assert_clean_environment(tmp_path, venv_bins):
    env = recorded_env(tmp_path)
    for name in REMOVED:
        assert name not in env, name
    assert not [name for name in env if name.startswith('PYTEST_')]
    assert env['PYTHONDONTWRITEBYTECODE'] == '1'
    assert env['UV_PYTHON_DOWNLOADS'] == 'never'
    entries = env['PATH'].split(os.pathsep)
    assert entries[0] == str(tmp_path / 'stub-bin')
    for entry in entries:
        assert Path(entry).resolve() not in {path.resolve() for path in venv_bins}
        assert not (Path(entry).parent / 'pyvenv.cfg').exists(), entry


def test_missing_interpreter_stops_before_uv_run(stub):
    tmp_path, env, _ = stub
    result = run_helper(env, 'python', '-c', 'pass', STUB_FIND_STATUS='2')
    assert result.returncode == 1
    assert result.stderr.splitlines()[-1] == MISSING_INTERPRETER
    assert recorded_args(tmp_path, 'find.args') == ['python', 'find', '--system', '--no-python-downloads', '3.14']
    assert not (tmp_path / 'record/run.args').exists()


def test_normal_call_appends_caller_arguments_unchanged(stub):
    tmp_path, env, venv_bins = stub
    caller = ['python', '-B', '-c', 'pass', 'two words', '', '$HOME', '--check']
    result = run_helper(env, *caller)
    assert result.returncode == 0, result.stderr
    assert recorded_args(tmp_path, 'run.args') == UV_COMMAND + caller
    assert_clean_environment(tmp_path, venv_bins)


def test_check_runs_interpreter_check_in_clean_environment(stub):
    tmp_path, env, venv_bins = stub
    result = run_helper(env, '--check')
    assert result.returncode == 0, result.stderr
    args = recorded_args(tmp_path, 'run.args')
    assert args[:len(UV_COMMAND)] == UV_COMMAND
    tail = args[len(UV_COMMAND):]
    assert tail[:3] == ['python', '-B', '-c']
    assert 'from dev_python import require_dev_interpreter' in tail[3]
    assert tail[4:] == [str(PROJECT_DIR / 'tools'), str(PROJECT_DIR)]
    assert_clean_environment(tmp_path, venv_bins)


def test_check_failure_prints_fill_command(stub):
    tmp_path, env, _ = stub
    result = run_helper(env, '--check', STUB_RUN_STATUS='3')
    assert result.returncode == 1
    fill = ("env -u VIRTUAL_ENV UV_PYTHON_DOWNLOADS=never uv run --no-project --isolated "
            f"--no-python-downloads --python '{FAKE_INTERP}' --with-requirements '{REQUIREMENTS}' "
            'python -B -c pass')
    assert result.stderr.splitlines() == ['stub uv: package missing from cache', CHECK_FAILURE, fill]
