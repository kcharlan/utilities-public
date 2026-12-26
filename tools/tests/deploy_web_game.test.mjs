import {assertOfflineRefusal, prepareOrigin, pushFixture} from './pushed-fixture.mjs';
import assert from 'node:assert/strict';
import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {fileURLToPath} from 'node:url';

const installer = fileURLToPath(new URL('../deploy_web_game.mjs', import.meta.url));
const games = ['gorilla', 'multibody_sim'];

function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'web-game-deploy-test-'));
  t.after(() => fs.rmSync(root, {recursive: true}));
  const repo = path.join(root, 'source');
  const webroot = path.join(root, 'webroot');
  const gamePath = (game, name) => path.join(webroot, 'games', game, name);
  const backupRoot = path.join(root, 'backups');
  const backupPath = game => path.join(backupRoot, game);
  const git = (...args) => execFileSync('git', ['-C', repo, '-c', 'maintenance.auto=false', ...args]);
  function write(file, bytes) {
    fs.mkdirSync(path.dirname(file), {recursive: true});
    fs.writeFileSync(file, bytes);
  }
  fs.mkdirSync(repo);
  prepareOrigin(repo);
  for (const game of games) {
    const dir = path.join(repo, 'web_games', game);
    write(path.join(dir, 'index.html'), 'synthetic current ' + game);
    write(path.join(dir, 'README.md'), 'synthetic docs');
    write(path.join(dir, 'sample.json'), '{"synthetic":true}');
  }
  function commit() {
    git('add', 'web_games');
    git('-c', 'user.name=Synthetic', '-c', 'user.email=synthetic@example.invalid',
      '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Update synthetic game pages');
    pushFixture(repo);
  }
  commit();

  function cli(game, ...args) {
    const result = spawnSync(process.execPath, [fs.realpathSync(path.join(repo,"tools",path.basename(installer))), game, '--repo', repo, '--webroot', webroot,
      '--backup-root', backupRoot, ...args], {encoding: 'utf8', env: {...process.env,
      GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'maintenance.auto', GIT_CONFIG_VALUE_0: 'false'}});
    if (result.error) throw result.error;
    return result;
  }
  function run(game, ...args) {
    const result = cli(game, ...args);
    assert.equal(result.status, 0, result.stdout + result.stderr);
    return result.stdout;
  }
  return {repo, webroot, gamePath, backupPath, write, cli, run, git, commit};
}

const legionary = 'the_last_legionary';
const shortcut = 'Outpost Nine.html';
const notice = 'assets/capital/parts/License.txt';
const runtime = [
  'index.html', shortcut, 'game.js', 'style.css', 'victory.css', 'title.woff2', 'ui.woff2',
  'cover.png', 'arena.png', 'orbit.png', 'bridge.png', 'blockade.png',
  'duelist.png', 'bruiser.png', 'phantom.png', 'warden.png',
  'CREDITS.txt', 'three-license.txt', 'barlow-license.txt', 'rajdhani-license.txt',
  'assets/faces/LeePerrySmith_License.txt', notice,
];
const excluded = ['README.md', 'src/main.js', 'preview.jpg', 'assets/capital/parts/extra.txt'];

function multiFile(t) {
  const f = fixture(t);
  const source = name => path.join(f.repo, 'web_games', legionary, name);
  const target = name => f.gamePath(legionary, name);
  for (const name of [...runtime, ...excluded]) {
    f.write(source(name), name === 'game.js' ? Buffer.alloc(2 ** 21, 65) : 'synthetic ' + name);
    fs.chmodSync(source(name), 0o644);
  }
  f.commit();
  return {...f, source, target};
}

test('selector lists every choice in help and unknown game errors', t => {
  const f = fixture(t);
  for (const help of [f.run('--help'), f.run(legionary, '--help')]) {
    assert.match(help, /<gorilla\|multibody_sim\|the_last_legionary>.*--backup-root/);
  }
  assert.match(f.cli('unknown').stderr, /Unknown game.*gorilla.*multibody_sim.*the_last_legionary/);
  assert.equal(fs.existsSync(f.webroot), false);
});

test('multi-file install detects drift and restores changed and absent files without touching neighbors', t => {
  const f = multiFile(t);
  const backups = f.backupPath(legionary);
  assert.match(f.run(legionary, '--dry-run'), /22 runtime files would change/);
  assert.equal(fs.existsSync(f.webroot), false);
  assert.equal(fs.existsSync(backups), false);
  const sibling = f.gamePath('gorilla', 'index.html');
  f.write(sibling, 'synthetic sibling');
  f.write(f.target('local.txt'), 'synthetic local');
  const first = f.run(legionary).match(/Recovery backup: (.+)/)[1];
  assert.equal(path.dirname(first), fs.realpathSync(backups));
  for (const name of runtime) {
    assert.ok(fs.readFileSync(f.source(name)).equals(fs.readFileSync(f.target(name))), name);
    assert.equal(fs.statSync(f.target(name)).mode & 0o777, 0o644);
  }
  for (const name of excluded) assert.equal(fs.existsSync(f.target(name)), false);
  assert.match(f.run(legionary), /already matches/);
  assert.deepEqual(fs.readdirSync(backups), [path.basename(first)]);
  f.write(f.target(shortcut), 'synthetic previous');
  fs.chmodSync(f.target(shortcut), 0o640);
  fs.unlinkSync(f.target(notice));
  const drift = f.cli(legionary, '--check');
  assert.notEqual(drift.status, 0);
  assert.match(drift.stderr, /runtime differs: .*Outpost Nine.html.*assets\/capital\/parts\/License.txt/);
  const backup = f.run(legionary).match(/Recovery backup: (.+)/)[1];
  assert.equal(path.dirname(backup), fs.realpathSync(backups));
  assert.match(f.run(legionary, '--check'), /matches committed source/);
  const wrong = f.cli('gorilla', '--rollback', backup);
  assert.notEqual(wrong.status, 0);
  assert.match(wrong.stderr, /Rollback must name/);
  f.run(legionary, '--rollback', backup);
  assert.equal(fs.readFileSync(f.target(shortcut), 'utf8'), 'synthetic previous');
  assert.equal(fs.statSync(f.target(shortcut)).mode & 0o777, 0o640);
  assert.equal(fs.existsSync(f.target(notice)), false);
  assert.equal(fs.readFileSync(sibling, 'utf8'), 'synthetic sibling');
  assert.equal(fs.readFileSync(f.target('local.txt'), 'utf8'), 'synthetic local');
});

for (const [label, change, diagnostic] of [
  ['missing dependency', f => { fs.unlinkSync(f.source(notice)); f.commit(); }, /missing required/],
  ['staged edit', f => { f.write(f.source(shortcut), 'edit'); f.git('add', 'web_games'); }, /committed main/],
  ['unstaged edit', f => f.write(f.source(notice), 'edit'), /working bytes differ/],
  ['wrong branch', f => f.git('checkout', '-qb', 'other'), /require main/],
  ['source link', f => {
    fs.unlinkSync(f.source(notice));
    fs.symlinkSync(f.source(shortcut), f.source(notice));
  }, /symlink/],
]) {
  test('multi-file installer rejects ' + label + ' before writing', t => {
    const f = multiFile(t);
    change(f);
    const result = f.cli(legionary);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, diagnostic);
    assert.equal(fs.existsSync(f.webroot), false);
    assert.equal(fs.existsSync(f.backupPath(legionary)), false);
  });
}

test('multi-file rollback validates every payload before making a backup or writing', t => {
  const f = multiFile(t);
  f.write(f.target(shortcut), 'previous');
  f.write(f.target(notice), 'previous');
  const backup = f.run(legionary).match(/Recovery backup: (.+)/)[1];
  f.write(path.join(backup, 'payload', notice), 'corrupt');
  const result = f.cli(legionary, '--rollback', backup);
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /hash mismatch/);
  assert.deepEqual(fs.readdirSync(f.backupPath(legionary)), [path.basename(backup)]);
  assert.match(f.run(legionary, '--check'), /matches committed source/);
});

test('each installer updates only its game page and can restore its previous bytes and mode', t => {
  const f = fixture(t);
  for (const game of games) {
    assert.match(f.run(game, '--dry-run'), /1 runtime files would change/);
    assert.equal(fs.existsSync(f.webroot), false);
    assert.equal(fs.existsSync(f.backupPath(game)), false);
  }
  for (const game of games) {
    f.write(f.gamePath(game, 'index.html'), 'synthetic previous ' + game);
    fs.chmodSync(f.gamePath(game, 'index.html'), 0o640);
    f.write(f.gamePath(game, 'local.json'), '{"example":"local"}');
  }
  for (const game of games) {
    const other = games.find(candidate => candidate !== game);
    const otherBefore = fs.readFileSync(f.gamePath(other, 'index.html'), 'utf8');
    const backup = f.run(game).match(/Recovery backup: (.+)/)[1];
    assert.equal(path.dirname(backup), fs.realpathSync(f.backupPath(game)));
    const wrongGame = f.cli(other, '--rollback', backup);
    assert.notEqual(wrongGame.status, 0);
    assert.match(wrongGame.stderr, /Rollback must name/);
    assert.match(f.run(game, '--check'), /matches committed source/);
    assert.match(f.run(game), /already matches/);
    assert.equal(fs.readFileSync(f.gamePath(game, 'index.html'), 'utf8'), 'synthetic current ' + game);
    assert.equal(fs.statSync(f.gamePath(game, 'index.html')).mode & 0o777, 0o644);
    assert.equal(fs.readFileSync(f.gamePath(other, 'index.html'), 'utf8'), otherBefore);
    for (const name of ['README.md', 'sample.json']) assert.equal(fs.existsSync(f.gamePath(game, name)), false);
    f.run(game, '--rollback', backup);
    assert.equal(fs.readFileSync(f.gamePath(game, 'index.html'), 'utf8'), 'synthetic previous ' + game);
    assert.equal(fs.statSync(f.gamePath(game, 'index.html')).mode & 0o777, 0o640);
    assert.equal(fs.readFileSync(f.gamePath(game, 'local.json'), 'utf8'), '{"example":"local"}');
  }
});

test('rejects unknown games, incompatible modes, and deployment through symlinks', t => {
  const f = fixture(t);
  for (const game of ['constructor', '../other', 'rps_screen']) {
    const result = f.cli(game);
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /Unknown game/);
  }
  assert.match(f.cli('gorilla', '--dry-run', '--check').stderr, /Choose one/);
  assert.equal(fs.existsSync(f.webroot), false);
  const target = path.dirname(f.gamePath('multibody_sim', 'index.html'));
  fs.mkdirSync(path.dirname(target), {recursive: true});
  fs.symlinkSync(f.repo, target);
  assert.match(f.cli('multibody_sim').stderr, /symlink/);
  assert.equal(fs.existsSync(f.backupPath('multibody_sim')), false);
});

test('web_game permits offline preview but refuses offline publication', t => {
  const f = fixture(t);
  assertOfflineRefusal({repo:f.repo, home:path.dirname(f.webroot), run:(...args) => f.cli('gorilla', ...args)});
});
