from pathlib import Path
import sys

PROJECT_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT_DIR / 'tools'))
from dev_python import require_dev_interpreter  # noqa: E402

import pytest  # noqa: E402
from helpers import NativeRun  # noqa: E402


def pytest_configure(config):
    require_dev_interpreter(PROJECT_DIR)

@pytest.fixture
def native(tmp_path):
    return NativeRun(tmp_path)

@pytest.fixture
def native_page(native):
    native.session()
    result = native.build()
    assert result.returncode == 0, result.stderr
    return native.page
