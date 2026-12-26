import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('../../', import.meta.url));
function git(repo, ...args) {
  return execFileSync('git', ['-C', repo, '-c', 'maintenance.auto=false', '-c', 'gc.auto=0', '-c', 'user.name=Synthetic',
    '-c', 'user.email=fixture@example.invalid', '-c', 'commit.gpgsign=false', ...args],
  {encoding: 'utf8', stdio: 'pipe'});
}

// Every push in these tests goes to a private, local bare repository.
export function prepareOrigin(repo, extra = []) {
  const dir = fs.realpathSync(repo);
  if (!dir.startsWith(fs.realpathSync(os.tmpdir()) + '/') || fs.existsSync(path.join(dir, '.git'))) {
    throw Error('Expected a new temporary fixture');
  }
  git(repo, 'init', '-qb', 'main');
  git(repo, 'init', '-q', '--bare', '-b', 'main', '.git/synthetic-origin');
  git(repo, '--git-dir=.git/synthetic-origin', 'config', 'maintenance.auto', 'false');
  git(repo, 'remote', 'add', 'origin', path.join(dir, '.git/synthetic-origin'));
  const modules = fs.readdirSync(path.join(root, 'tools'))
    .filter(name => /^(deploy.*|.*_deployment|transaction)\.mjs$/.test(name))
    .map(name => 'tools/' + name);
  for (const file of [...modules, ...extra]) {
    const target = path.join(repo, file);
    fs.mkdirSync(path.dirname(target), {recursive: true});
    fs.copyFileSync(path.join(root, file), target);
  }
  git(repo, 'add', '--', ...modules, ...extra);
}
export function pushFixture(repo) {
  git(repo, '-c', 'protocol.allow=never', '-c', 'protocol.file.allow=always',
    'push', '-q', 'origin', 'main');
}
export function publishFixture(repo) {
  git(repo, 'commit', '-qm', 'Publish synthetic fixture');
  pushFixture(repo);
}

// Exercise each CLI with the exact same staged tree and no reachable origin.
export function assertOfflineRefusal({repo, run, home}) {
  git(repo, 'remote', 'remove', 'origin');
  const state = () => fs.existsSync(home) ? fs.readdirSync(home, {recursive:true}).sort() : null;
  const before = state();
  const preview = run('--dry-run');
  assert.equal(preview.status, 0, preview.stderr);
  const result = run();
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Cannot verify live origin\/main/);
  assert.deepEqual(state(), before);
}
