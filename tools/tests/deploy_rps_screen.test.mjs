import {assertOfflineRefusal, prepareOrigin, pushFixture} from './pushed-fixture.mjs';
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

const installer = fileURLToPath(new URL('../deploy_rps_screen.mjs', import.meta.url));
const runtime = {
  'index.html': 'synthetic picker page',
  'style.css': 'synthetic stylesheet',
  'script.js': 'synthetic game',
  'skins.js': 'synthetic registry',
  'skins/classic/skin.js': 'synthetic pack definition',
  'skins/classic/rock.png': 'synthetic sprite',
  'skins/classic/paper.PNG': 'synthetic uppercase sprite extension',
  'skins/classic/.scissors.png': 'synthetic sprite with a leading dot',
};

function write(root, name, bytes) {
  const file = path.join(root, name);
  fs.mkdirSync(path.dirname(file), {recursive: true});
  fs.writeFileSync(file, bytes);
}

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'rps-deploy-test-'));
  t.after(() => fs.rmSync(root, {recursive: true}));
  const repo = path.join(root, 'source');
  const source = path.join(repo, 'web_games', 'rps_screen');
  const webroot = path.join(root, 'webroot');
  const target = path.join(webroot, 'games', 'rps_screen');
  const backups = path.join(root, 'backups');
  fs.mkdirSync(repo);
  const git = (...args) => execFileSync('git', ['-C', repo, '-c', 'maintenance.auto=false', ...args]);
  prepareOrigin(repo);
  for (const [name, bytes] of Object.entries(runtime)) write(source, name, bytes);
  write(source, 'README.md', 'synthetic docs');
  write(source, 'tests/local.test.mjs', 'synthetic test');
  write(source, 'skins/classic/private.txt', 'synthetic excluded skin note');
  git('add', 'web_games');
  git('-c', 'user.name=Synthetic', '-c', 'user.email=synthetic@example.invalid',
    '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Add synthetic runtime');
  pushFixture(repo);
  write(source, 'skins/classic/untracked.png', 'synthetic untracked asset');
  function command(nodeArgs, args) {
    const result = spawnSync(process.execPath, [...nodeArgs, path.join(repo, 'tools', path.basename(installer)), '--repo', repo, '--webroot',
      webroot, '--backups', backups, ...args], {encoding: 'utf8', env: {...process.env,
      GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'maintenance.auto', GIT_CONFIG_VALUE_0: 'false'}});
    if (result.error) throw result.error;
    return result;
  }
  const cli = (...args) => command([], args);
  function run(...args) {
    const result = cli(...args);
    assert.equal(result.status, 0, result.stdout + result.stderr);
    return result.stdout;
  }
  return {root, repo, source, target, webroot, backups, git, command, cli, run};
}

test('checks and deploys committed game files, preserves local files, and rolls back the old copy', t => {
  const f = fixture(t);
  assert.match(f.run('--dry-run'), /8 runtime files/);
  assert.equal(fs.existsSync(f.webroot), false);
  assert.equal(fs.existsSync(f.backups), false);
  assert.notEqual(f.cli('--check').status, 0);
  write(f.target, 'index.html', 'synthetic old page');
  fs.chmodSync(path.join(f.target, 'index.html'), 0o640);
  write(f.target, 'rock.png', 'synthetic original root sprite');
  write(f.webroot, 'games/neighbor/index.html', 'synthetic neighboring game');
  const backup = f.run().match(/Recovery backup: (.+)/)[1];
  assert.equal(fs.statSync(backup).mode & 0o777, 0o700);
  assert.match(f.run('--check'), /matches/);
  assert.match(f.run(), /already matches/);
  assert.equal(fs.readdirSync(f.backups).length, 1);
  for (const [name, bytes] of Object.entries(runtime)) {
    assert.equal(fs.readFileSync(path.join(f.target, name), 'utf8'), bytes);
  }
  for (const name of ['README.md', 'tests/local.test.mjs', 'skins/classic/private.txt',
    'skins/classic/untracked.png']) {
    assert.equal(fs.existsSync(path.join(f.target, name)), false);
  }
  fs.chmodSync(path.join(f.target, 'script.js'), 0o600);
  assert.match(f.cli('--check').stderr, /script\.js/);
  write(f.source, 'index.html', 'synthetic unfinished source');
  f.run('--rollback', backup);
  assert.equal(fs.readFileSync(path.join(f.target, 'index.html'), 'utf8'), 'synthetic old page');
  assert.equal(fs.statSync(path.join(f.target, 'index.html')).mode & 0o777, 0o640);
  assert.equal(fs.existsSync(path.join(f.target, 'skins/classic/rock.png')), false);
  assert.equal(fs.readFileSync(path.join(f.target, 'rock.png'), 'utf8'), 'synthetic original root sprite');
  assert.equal(fs.readFileSync(path.join(f.webroot, 'games/neighbor/index.html'), 'utf8'), 'synthetic neighboring game');
});

test('rejects dirty and staged runtime changes, unsafe destinations, and linked game folders', t => {
  const f = fixture(t);
  write(f.source, 'index.html', 'synthetic dirty page');
  assert.match(f.cli('--dry-run').stderr, /index/);
  f.git('add', 'web_games/rps_screen/index.html');
  assert.match(f.cli().stderr, /committed main/);
  f.git('restore', '--staged', '--worktree', 'web_games/rps_screen/index.html');
  f.git('switch', '-qc', 'synthetic-feature');
  assert.match(f.cli().stderr, /main/);
  f.git('switch', '-q', 'main');
  assert.match(f.cli('--backups', path.join(f.webroot, 'backups')).stderr, /outside webroot/);
  fs.mkdirSync(path.dirname(f.target), {recursive: true});
  fs.symlinkSync(f.repo, f.target);
  assert.match(f.cli().stderr, /symlink/);
  assert.equal(fs.existsSync(f.backups), false);
});

test('restores changed files without rewriting an untouched file whose publication failed', t => {
  const f = fixture(t);
  write(f.target, 'index.html', 'synthetic old page');
  write(f.target, 'script.js', 'synthetic old script');
  write(f.target, 'style.css', 'synthetic old styles');
  const hook = path.join(f.root, 'fail-rename.mjs');
  fs.writeFileSync(hook, [
    "import fs from 'node:fs';",
    'const rename = fs.renameSync;',
    'fs.renameSync = (source, destination) => {',
    "  if (destination.endsWith('/style.css')) throw Error('synthetic publish failure');",
    '  return rename(source, destination);',
    '};',
  ].join('\n'));
  const result = f.command(['--import', hook], []);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /synthetic publish failure/);
  assert.match(result.stderr, /Recovery backup:/);
  assert.doesNotMatch(result.stderr, /restoration failed/);
  assert.equal(fs.readFileSync(path.join(f.target, 'index.html'), 'utf8'), 'synthetic old page');
  assert.equal(fs.readFileSync(path.join(f.target, 'script.js'), 'utf8'), 'synthetic old script');
  assert.equal(fs.readFileSync(path.join(f.target, 'style.css'), 'utf8'), 'synthetic old styles');
  assert.equal(fs.existsSync(path.join(f.target, 'skins.js')), false);
});

test('continues restoring later files after one recovery write fails', t => {
  const f = fixture(t);
  write(f.target, 'index.html', 'synthetic old page');
  write(f.target, 'script.js', 'synthetic old script');
  write(f.target, 'style.css', 'synthetic old styles');
  const hook = path.join(f.root, 'fail-activation-and-recovery.mjs');
  fs.writeFileSync(hook, [
    "import fs from 'node:fs';",
    'const rename = fs.renameSync;',
    'fs.renameSync = (source, destination) => {',
    "  if (destination.endsWith('/index.html')) throw Error('synthetic activation failure');",
    "  if (destination.endsWith('/script.js') && fs.readFileSync(source, 'utf8') === 'synthetic old script') {",
    "    throw Error('synthetic recovery failure');",
    '  }',
    '  return rename(source, destination);',
    '};',
  ].join('\n'));
  const result = f.command(['--import', hook], []);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /synthetic activation failure/);
  assert.match(result.stderr, /restoration failed: script\.js: synthetic recovery failure/);
  assert.match(result.stderr, /Recovery backup:/);
  assert.equal(fs.readFileSync(path.join(f.target, 'index.html'), 'utf8'), 'synthetic old page');
  assert.equal(fs.readFileSync(path.join(f.target, 'style.css'), 'utf8'), 'synthetic old styles');
  assert.equal(fs.existsSync(path.join(f.target, 'skins.js')), false);
});

test('rps_screen permits offline preview but refuses offline publication', t => {
  const f = fixture(t);
  assertOfflineRefusal({repo:f.repo, home:f.root, run:f.cli});
});
