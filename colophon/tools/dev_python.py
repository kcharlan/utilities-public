"""Interpreter check shared by Colophon's tests, generator and uv helper."""
import os
from pathlib import Path
import sys


def require_dev_interpreter(project_dir, *, prefix=None, base_prefix=None,
                            version_info=None, base_executable=None,
                            dont_write_bytecode=None, environ=None,
                            homebrew_root=Path('/opt/homebrew')):
    """Raise RuntimeError unless this is Colophon's uv development Python.

    Keyword arguments default to the live interpreter; tests inject values.
    """
    prefix = sys.prefix if prefix is None else prefix
    base_prefix = sys.base_prefix if base_prefix is None else base_prefix
    version_info = sys.version_info if version_info is None else version_info
    base_executable = sys._base_executable if base_executable is None else base_executable
    if dont_write_bytecode is None:
        dont_write_bytecode = sys.dont_write_bytecode
    environ = os.environ if environ is None else environ
    if prefix == base_prefix:
        raise RuntimeError('Colophon development Python must run in a virtual environment '
                           '(sys.prefix == sys.base_prefix); use tools/uv-python.sh')
    if Path(prefix).resolve() == (Path(project_dir) / '.venv').resolve():
        raise RuntimeError('Colophon development Python must not use the project .venv; '
                           'use tools/uv-python.sh')
    if tuple(version_info[:2]) != (3, 14):
        raise RuntimeError('Colophon development Python must be Python 3.14, not '
                           f'{version_info[0]}.{version_info[1]}')
    if not Path(base_executable).resolve().is_relative_to(Path(homebrew_root).resolve()):
        raise RuntimeError(f'Colophon development Python must use a Homebrew base interpreter '
                           f'under {homebrew_root}, not {base_executable}')
    if not dont_write_bytecode or environ.get('PYTHONDONTWRITEBYTECODE') != '1':
        raise RuntimeError('Colophon development Python must run with -B and '
                           'PYTHONDONTWRITEBYTECODE=1')
