import re
import shlex
from pathlib import Path

PROJECT_DIR = Path(__file__).resolve().parents[1]


def mkdir_targets(script):
    targets = []
    for line in (PROJECT_DIR / script).read_text().splitlines():
        if not line.lstrip().startswith('mkdir '):
            continue
        words = shlex.split(line, comments=True, posix=True)
        if words[:1] == ['mkdir']:
            targets.extend(word for word in words[1:] if not word.startswith('-'))
    return targets


def test_unit_wrapper_creates_directories_only_in_its_removed_scratch():
    # run-unit.sh's exit trap removes only $unit_scratch; anything it makes
    # elsewhere outlives the run. The suite already runs inside sandbox-exec,
    # which macOS will not nest, so the wrapper is checked by reading it.
    script = (PROJECT_DIR / 'tests/run-unit.sh').read_text()
    assert re.search(r"unit_scratch=\$\(mktemp -d /tmp/colophon-native-unit\.X+\)", script)
    assert 'rm -r -- "${unit_scratch:?}"' in script
    targets = mkdir_targets('tests/run-unit.sh')
    assert targets
    assert [t for t in targets if not t.startswith('$unit_scratch/')] == []
