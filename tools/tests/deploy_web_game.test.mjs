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
  git('init', '-qb', 'main');
  for (const game of games) {
    const dir = path.join(repo, 'web_games', game);
    write(path.join(dir, 'index.html'), 'synthetic current ' + game);
    write(path.join(dir, 'README.md'), 'synthetic docs');
    write(path.join(dir, 'sample.json'), '{"synthetic":true}');
  }
  git('add', 'web_games');
  git('-c', 'user.name=Synthetic', '-c', 'user.email=synthetic@example.invalid',
    '-c', 'commit.gpgsign=false', 'commit', '-qm', 'Add synthetic game pages');

  function cli(game, ...args) {
    const result = spawnSync(process.execPath, [installer, game, '--repo', repo, '--webroot', webroot,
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
  return {repo, webroot, gamePath, backupPath, write, cli, run};
}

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
