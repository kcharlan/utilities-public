from pathlib import Path

import pytest

from dev_python import require_dev_interpreter

PROJECT_DIR = Path(__file__).resolve().parents[1]


@pytest.fixture
def accepted(tmp_path):
    brew = tmp_path / 'homebrew'
    (brew / 'bin').mkdir(parents=True)
    return {
        'project_dir': tmp_path / 'colophon',
        'prefix': str(tmp_path / 'uv-env'),
        'base_prefix': str(brew / 'Frameworks/Python.framework/Versions/3.14'),
        'version_info': (3, 14, 0, 'final', 0),
        'base_executable': str(brew / 'bin/python3.14'),
        'dont_write_bytecode': True,
        'environ': {'PYTHONDONTWRITEBYTECODE': '1'},
        'homebrew_root': brew,
    }


def check(values, **changes):
    values = {**values, **changes}
    require_dev_interpreter(values.pop('project_dir'), **values)


def test_accepts_uv_environment_on_homebrew_python(accepted):
    check(accepted)


def test_rejects_interpreter_outside_virtual_environment(accepted):
    with pytest.raises(RuntimeError, match=r'virtual environment \(sys\.prefix == sys\.base_prefix\)'):
        check(accepted, prefix=accepted['base_prefix'])


def test_rejects_project_venv(accepted):
    with pytest.raises(RuntimeError, match=r'must not use the project \.venv'):
        check(accepted, prefix=str(accepted['project_dir'] / '.venv'))


def test_rejects_project_venv_reached_through_symlink(accepted, tmp_path):
    real_env = tmp_path / 'elsewhere-env'
    real_env.mkdir()
    accepted['project_dir'].mkdir()
    (accepted['project_dir'] / '.venv').symlink_to(real_env)
    with pytest.raises(RuntimeError, match=r'must not use the project \.venv'):
        check(accepted, prefix=str(real_env))


def test_rejects_other_python_version(accepted):
    with pytest.raises(RuntimeError, match=r'must be Python 3\.14, not 3\.13'):
        check(accepted, version_info=(3, 13, 9, 'final', 0))


def test_rejects_base_interpreter_outside_homebrew(accepted, tmp_path):
    with pytest.raises(RuntimeError, match=r'must use a Homebrew base interpreter'):
        check(accepted, base_executable=str(tmp_path / 'elsewhere/python3.14'))


def test_rejects_homebrew_link_resolving_outside_homebrew(accepted, tmp_path):
    link = accepted['homebrew_root'] / 'bin/python3.14'
    link.symlink_to(tmp_path / 'elsewhere/python3.14')
    with pytest.raises(RuntimeError, match=r'must use a Homebrew base interpreter'):
        check(accepted, base_executable=str(link))


@pytest.mark.parametrize('changes', [
    {'dont_write_bytecode': False},
    {'environ': {}},
    {'environ': {'PYTHONDONTWRITEBYTECODE': '0'}},
], ids=['without-B', 'variable-unset', 'variable-zero'])
def test_rejects_bytecode_writes(accepted, changes):
    with pytest.raises(RuntimeError, match=r'must run with -B and PYTHONDONTWRITEBYTECODE=1'):
        check(accepted, **changes)


def test_real_test_interpreter_passes():
    require_dev_interpreter(PROJECT_DIR)
