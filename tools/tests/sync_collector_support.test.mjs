import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {execFileSync, spawnSync} from 'node:child_process';
import {prepareOrigin, publishFixture} from './pushed-fixture.mjs';

const tool = 'tools/sync_collector_support.mjs';
const subtree = 'docker/llm_collector';
const sentinel = '#!/bin/sh\ntouch "$HOME/forbidden"\nexit 77\n';
const secret = 'SYNTHETIC-PRIVATE-MARKER';
const mode = file => fs.lstatSync(file).mode & 0o7777;
function write(file, text, permissions = 0o644) {
  fs.mkdirSync(path.dirname(file), {recursive: true});
  fs.writeFileSync(file, text);
  fs.chmodSync(file, permissions);
}

function fixture(t) {
  const root = fs.mkdtempSync(path.join(fs.realpathSync(os.tmpdir()), 'support-'));
  t.after(() => fs.rmSync(root, {recursive: true, force: true}));
  const home = path.join(root, 'home'), repo = path.join(root, 'source');
  const backup = path.join(home, '.utilities-deploy-backups');
  const runs = path.join(backup, 'collector-support');
  const local = path.join(home, subtree), source = path.join(repo, subtree);
  const dest = name => path.join(local, name);
  const readme = dest('README.md'), migrate = dest('migrate.sh');
  const bin = path.join(root, 'bin');
  const env = {...process.env, HOME: home, PATH: bin + ':' + process.env.PATH,
    PROPAGATE_DEPLOY_ROOT: '', PROPAGATE_BACKUP_ROOT: '', UTILITIES_LOCAL_ROOT: ''};
  fs.mkdirSync(repo);
  prepareOrigin(repo, [tool]);
  const git = (...args) => execFileSync('git', ['-C', repo, ...args], {stdio: 'pipe', encoding: 'utf8'}).trim();
  for (const name of ['docker', 'docker-compose', 'curl', 'rsync']) write(path.join(bin, name), sentinel, 0o755);
  for (const name of ['setup.sh', 'reset_collector.sh', 'migrate.sh']) write(path.join(source, name), sentinel, 0o755);
  for (const name of ['README.md', 'collector/collector.py', 'nested/README.md', 'nested/migrate.sh']) {
    write(path.join(source, name), 'published ' + name);
  }
  git('add', 'docker');
  publishFixture(repo);
  fs.cpSync(source, local, {recursive: true});
  const privateFiles = [dest('extension/config.local.js'), dest('state.json'), dest('counters'),
    path.join(home, '.config/llm_collector/secret.env'), path.join(home, '.local/state/llm_collector/data')];
  for (const file of privateFiles) write(file, secret, 0o600);
  function run(status, ...args) {
    const result = spawnSync(process.execPath, [path.join(repo, tool), ...args], {
      env, cwd: root, encoding: 'utf8', timeout: 30000,
    });
    const output = result.stdout + result.stderr;
    assert.equal(result.status, status, output);
    assert.ok(!output.includes(secret) && !output.includes(root), output);
    assert.ok(!fs.existsSync(path.join(home, 'forbidden')));
    for (const file of privateFiles) {
      assert.equal(fs.readFileSync(file, 'utf8'), secret);
      assert.equal(mode(file), 0o600);
    }
    return output;
  }
  function fault(code) {
    const file = path.join(root, 'fault.cjs');
    write(file, 'if (process.send) { const fs = require("node:fs");\n' + code + '\n}');
    env.NODE_OPTIONS = '--require=' + JSON.stringify(file);
  }
  return {root, home, repo, backup, runs, local, source, dest, readme, migrate, bin, env, git, run, fault};
}

test('help and usage need neither main, helpers, Git nor valid roots', t => {
  const {repo, git, run, env, bin} = fixture(t);
  git('switch', '-qc', 'topic');
  assert.match(run(1), /local main/);
  fs.unlinkSync(path.join(repo, 'tools/deployment_files.mjs'));
  env.PROPAGATE_DEPLOY_ROOT = 'relative';
  write(path.join(bin, 'git'), sentinel, 0o755);
  assert.match(run(0, '--help'), /Usage:/);
  for (const args of [['--worker'], ['--help', '--dry-run'], ['--dry-run', '--dry-run']]) {
    assert.match(run(1, ...args), /^Usage:/);
  }
});

test('clean and preview are offline, writes require live origin', t => {
  const {run, git, readme, backup} = fixture(t);
  git('remote', 'remove', 'origin');
  assert.match(run(0), /matches local main/);
  write(readme, secret);
  assert.match(run(0, '--dry-run'), /proposed "docker\/llm_collector\/README.md"\nDry run only. Publication unchecked/);
  assert.match(run(1), /live origin\/main/);
  assert.equal(fs.readFileSync(readme, 'utf8'), secret);
  assert.ok(!fs.existsSync(backup));
});

for (const selection of ['README.md', 'migrate.sh', 'both']) {
  test('backs up and replaces ' + selection + ' including mode-only changes', t => {
    const {run, source, readme, migrate, runs, backup, git, env, home} = fixture(t);
    env.UTILITIES_LOCAL_ROOT = home;
    env.PROPAGATE_DEPLOY_ROOT = path.join(home, 'docker');
    const changed = selection === 'both' ? [readme, migrate] : [selection === 'README.md' ? readme : migrate];
    if (changed.includes(readme)) write(readme, 'old', 0o640);
    if (changed.includes(migrate)) fs.chmodSync(migrate, 0o644);
    const originals = changed.map(file => ({file, bytes: fs.readFileSync(file), mode: mode(file)}));
    const output = run(0);
    assert.match(output, /sync verified/);
    if (changed.includes(migrate)) assert.match(output, /mode "docker\/llm_collector\/migrate.sh"/);
    const [id] = fs.readdirSync(runs);
    assert.ok(output.includes('Backup: ' + id));
    const runDir = path.join(runs, id);
    for (const dir of [backup, runs, runDir]) assert.equal(mode(dir), 0o700);
    const manifest = path.join(runDir, 'manifest.json');
    assert.equal(mode(manifest), 0o600);
    const {revision, entries} = JSON.parse(fs.readFileSync(manifest));
    assert.equal(revision, git('rev-parse', 'HEAD'));
    assert.equal(entries.length, originals.length);
    for (const [i, original] of originals.entries()) {
      const name = path.basename(original.file);
      const payload = path.join(runDir, name);
      assert.equal(mode(payload), 0o600);
      assert.deepEqual(fs.readFileSync(payload), original.bytes);
      assert.deepEqual(entries[i], {name: subtree + '/' + name, mode: original.mode,
        sha256: requireHash(original.bytes)});
      assert.deepEqual(fs.readFileSync(original.file), fs.readFileSync(path.join(source, name)));
      assert.equal(mode(original.file), mode(path.join(source, name)));
    }
    assert.match(run(0), /matches local main/);
    assert.deepEqual(fs.readdirSync(runs), [id]);
  });
}
import {createHash} from 'node:crypto';
const requireHash = bytes => createHash('sha256').update(bytes).digest('hex');

test('missing leaves, missing directories and nested namesakes block all replacements', t => {
  const {run, dest, readme, migrate, backup} = fixture(t);
  write(readme, 'old');
  write(dest('nested/README.md'), 'different');
  fs.chmodSync(dest('nested/migrate.sh'), 0o755);
  fs.unlinkSync(migrate);
  fs.rmSync(dest('collector'), {recursive: true});
  const output = run(1);
  for (const message of ['missing "docker/llm_collector/migrate.sh"', 'missing "docker/llm_collector/collector/collector.py"',
    'bytes "docker/llm_collector/nested/README.md"', 'mode "docker/llm_collector/nested/migrate.sh"', '#collector-support-sync']) {
    assert.ok(output.includes(message));
  }
  assert.equal(fs.readFileSync(readme, 'utf8'), 'old');
  assert.ok(!fs.existsSync(backup));
});

test('ignored former paths block without reading them, re-added paths match', t => {
  const {git, repo, dest, source, run} = fixture(t);
  const file = path.join(source, 'stale\nname');
  write(file, 'former');
  git('add', 'docker');
  publishFixture(repo);
  git('rm', file);
  publishFixture(repo);
  write(path.join(repo, '.git/info/exclude'), '*stale*\n');
  fs.symlinkSync('dangling', dest('stale\nname'));
  assert.match(run(1), /former "docker\/llm_collector\/stale\\nname"/);
  fs.unlinkSync(dest('stale\nname'));
  write(file, 'returned');
  write(dest('stale\nname'), 'returned');
  git('add', '-f', file);
  publishFixture(repo);
  assert.match(run(0), /matches local main/);
});

test('unsafe inventory aborts before reporting earlier differences', t => {
  const {readme, dest, run, backup, fault} = fixture(t);
  write(readme, 'old');
  const file = dest('nested/migrate.sh');
  const refused = () => assert.equal(run(1), 'Unsafe or uncertain collector inventory.\n');
  fs.chmodSync(file, 0o1644);
  refused();
  fs.unlinkSync(file);
  fs.linkSync(readme, file);
  refused();
  fs.unlinkSync(file);
  fs.symlinkSync(readme, file);
  refused();
  fs.unlinkSync(file);
  write(file, 'original');
  fault(`const read = fs.readFileSync;
    fs.readFileSync = (file, ...args) => {
      if (file === ${JSON.stringify(file)}) throw Error("${secret}");
      return read(file, ...args);
    };`);
  refused();
  assert.ok(!fs.existsSync(backup));
});

test('reject conflicting, relative, unnormalized, overlapping and linked roots', t => {
  const {env, home, run, backup, root, readme} = fixture(t);
  write(readme, 'old');
  const docker = path.join(home, 'docker');
  fs.symlinkSync(docker, path.join(root, 'link'));
  for (const other of [root, 'docker', docker + '/.', path.join(root, 'link')]) {
    env.PROPAGATE_DEPLOY_ROOT = other;
    assert.match(run(1, '--dry-run'), /roots/);
  }
  env.PROPAGATE_DEPLOY_ROOT = docker;
  for (const other of [home, docker + '/absent', path.join(root, 'link/absent')]) {
    env.PROPAGATE_BACKUP_ROOT = other;
    assert.match(run(1), /roots/);
  }
  assert.ok(!fs.existsSync(backup));
});

test('linked checkout, unrelated checkout and dangling markers protect absent children and destinations', t => {
  const {env, git, repo, root, run, readme, local, dest} = fixture(t);
  write(readme, 'old');
  const other = path.join(root, 'unrelated');
  execFileSync('git', ['init', '-q', other]);
  const linked = path.join(root, 'linked');
  git('worktree', 'add', '-q', '--detach', linked);
  for (const dir of [repo, linked, other]) {
    const absent = path.join(dir, 'absent');
    env.PROPAGATE_BACKUP_ROOT = absent;
    assert.match(run(1), /roots/);
    assert.ok(!fs.existsSync(absent));
    env.PROPAGATE_BACKUP_ROOT = '';
    env.UTILITIES_LOCAL_ROOT = dir;
    env.PROPAGATE_DEPLOY_ROOT = path.join(dir, 'docker');
    assert.match(run(1), /roots/);
    env.UTILITIES_LOCAL_ROOT = env.PROPAGATE_DEPLOY_ROOT = '';
  }
  const marker = dest('nested/.git');
  fs.symlinkSync('missing', marker);
  assert.match(run(1), /inventory/);
  fs.unlinkSync(marker);
  fs.symlinkSync('missing', path.join(local, '.git'));
  assert.match(run(1), /roots/);
  assert.equal(fs.readFileSync(readme, 'utf8'), 'old');
});

test('reject case aliases and linked or permissive backup directories', t => {
  const {readme, run, backup, runs, root, dest} = fixture(t);
  fs.renameSync(readme, dest('readme.MD'));
  assert.match(run(1), /inventory|missing/);
  fs.renameSync(dest('readme.MD'), readme);
  write(readme, 'old');
  fs.mkdirSync(backup);
  fs.chmodSync(backup, 0o755);
  assert.match(run(1), /Backup creation/);
  assert.equal(mode(backup), 0o755);
  fs.chmodSync(backup, 0o700);
  fs.symlinkSync(root, runs);
  assert.match(run(1), /Backup creation/);
  fs.unlinkSync(runs);
  fs.mkdirSync(path.join(backup, 'COLLECTOR-SUPPORT'), {mode: 0o700});
  if (fs.existsSync(runs)) assert.match(run(1), /Backup creation/);
  assert.equal(fs.readFileSync(readme, 'utf8'), 'old');
});

test('live main controls publication even when the tracking ref disagrees', t => {
  const {git, repo, run, readme, backup} = fixture(t);
  const previous = git('rev-parse', 'HEAD');
  write(path.join(repo, 'notes'), 'synthetic');
  git('add', 'notes');
  publishFixture(repo);
  const revision = git('rev-parse', 'HEAD');
  write(readme, 'old');
  git('--git-dir=.git/synthetic-origin', 'update-ref', 'refs/heads/main', previous);
  assert.equal(git('rev-parse', 'origin/main'), revision);
  assert.match(run(1), /live origin\/main/);
  assert.ok(!fs.existsSync(backup));
  git('--git-dir=.git/synthetic-origin', 'update-ref', 'refs/heads/main', revision);
  git('update-ref', 'refs/remotes/origin/main', previous);
  assert.match(run(0), /sync verified/);
  assert.equal(git('rev-parse', 'origin/main'), previous);
});

test('altered tooling, source bytes, modes and index never qualify even offline', t => {
  const {repo, source, git, run, backup} = fixture(t);
  const file = path.join(source, 'README.md');
  fs.chmodSync(file, 0o600);
  assert.match(run(1, '--dry-run'), /local main/);
  write(file, 'edited');
  git('update-index', '--assume-unchanged', file);
  assert.match(run(1), /local main/);
  git('update-index', '--no-assume-unchanged', file);
  git('add', file);
  assert.match(run(1), /local main/);
  git('restore', '--source=HEAD', '--staged', '--worktree', file);
  fs.appendFileSync(path.join(repo, tool), '\n// synthetic change\n');
  assert.match(run(1), /local main/);
  assert.ok(!fs.existsSync(backup));
});

function shim(f, body) {
  const real = execFileSync('/usr/bin/which', ['git'], {encoding: 'utf8'}).trim();
  write(path.join(f.bin, 'git'), `#!/bin/sh
git="${real}"
${body}
exec "$git" "$@"
`, 0o755);
}
test('malformed inventory, failed history and shallow history never imply a clean scan', t => {
  const f = fixture(t);
  for (const producer of ['ls-tree', 'ls-files', 'log']) {
    shim(f, `case " $* " in *" ${producer} "*) "$git" "$@" && printf 'bad'; exit 0;; esac`);
    assert.match(f.run(1), /inventory|local main/);
  }
  shim(f, 'case " $* " in *" log "*) exit 2;; esac');
  assert.match(f.run(1), /inventory/);
  shim(f, 'case " $* " in *--is-shallow-repository*) echo true; exit;; esac');
  assert.match(f.run(1), /inventory/);
});

test('Git stderr from requireMain and final revision reads stays private', t => {
  const f = fixture(t);
  write(f.readme, 'old');
  shim(f, `case "$*" in *--symbolic-full-name*|*"rev-parse HEAD") echo "${secret}" >&2;; esac`);
  assert.match(f.run(0), /sync verified/);
  for (const pattern of ['*--symbolic-full-name*', '*"rev-parse HEAD"']) {
    write(f.readme, 'old');
    shim(f, `case "$*" in ${pattern}) echo "${secret}" >&2; exit 42;; esac`);
    assert.match(f.run(1), /local main|live origin\/main/);
    assert.equal(fs.readFileSync(f.readme, 'utf8'), 'old');
  }
});

test('HEAD movement during the first verifier stops before backup', t => {
  const f = fixture(t);
  const previous = f.git('rev-parse', 'HEAD');
  write(path.join(f.repo, 'notes'), 'synthetic');
  f.git('add', 'notes');
  publishFixture(f.repo);
  write(f.readme, 'old');
  shim(f, `case " $* " in *" ls-remote "*) "$git" -C "$2" update-ref refs/heads/main ${previous};; esac`);
  assert.match(f.run(1), /live origin\/main/);
  assert.ok(!fs.existsSync(f.backup));
});

for (const action of ['death', 'SIGINT', 'SIGTERM', 'SIGHUP', 'SIGQUIT', 'corrupt', 'intervene', 'second rename']) {
  test('retain evidence after ' + action + ' and retry from live inputs', t => {
    const f = fixture(t);
    write(f.readme, 'old');
    write(f.migrate, 'old script', 0o755);
    const cancel = action.startsWith('SIG');
    const actions = {
      death: 'process.kill(process.pid, "SIGKILL");',
      corrupt: 'fs.writeFileSync(to, "corrupt");',
      intervene: `fs.writeFileSync(${JSON.stringify(f.readme)}, "intervening");`,
      'second rename': 'throw Error("synthetic");',
    };
    f.fault(`const rename = fs.renameSync;
      fs.renameSync = (from, to) => {
        if (to.endsWith("/manifest.json")) {
          ${action === 'death' ? actions.death : ''}
          ${cancel ? `
            // A raw QUIT would dump core by default. Ignore it so the test
            // catches a supervisor that fails to send a terminating signal.
            process.on('SIGQUIT', () => {});
            process.kill(process.ppid, "${action}");
            Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 2000);
          ` : ''}
          rename(from, to);
          ${['corrupt', 'intervene'].includes(action) ? actions[action] : ''}
          return;
        }
        if (to.endsWith("/migrate.sh")) { ${action === 'second rename' ? actions[action] : ''} }
        rename(from, to);
      };`);
    const output = f.run(1);
    assert.doesNotMatch(output, /sync verified/);
    assert.match(output, /Backup: run-/);
    if (cancel) assert.match(output, /Interrupted/);
    const [id] = fs.readdirSync(f.runs);
    const manifest = path.join(f.runs, id, 'manifest.json');
    assert.equal(fs.existsSync(manifest), action !== 'death' && !cancel);
    if (action === 'corrupt') assert.match(output, /Backup creation or verification failed/);
    if (action === 'second rename') {
      assert.match(output, /confirmed "docker\/llm_collector\/README.md"/);
      assert.match(output, /uncertain "docker\/llm_collector\/migrate.sh"/);
    }
    assert.equal(fs.readFileSync(f.readme, 'utf8'), action === 'intervene' ? 'intervening' :
      action === 'second rename' ? 'published README.md' : 'old');
    assert.equal(fs.readFileSync(f.migrate, 'utf8'), 'old script');
    delete f.env.NODE_OPTIONS;
    assert.match(f.run(0), /sync verified/);
    assert.equal(fs.readdirSync(f.runs).length, 2);
  });
}

test('final publication failure reports confirmed replacements and no success', t => {
  const f = fixture(t);
  write(f.readme, 'old');
  shim(f, `case " $* " in *" ls-remote "*)
    echo called >> "$HOME/calls"
    if [ "$(wc -l < "$HOME/calls")" -eq 3 ]; then exit 42; fi;;
    esac`);
  const output = f.run(1);
  assert.match(output, /confirmed "docker\/llm_collector\/README.md"/);
  assert.match(output, /live origin\/main/);
  assert.doesNotMatch(output, /sync verified/);
  assert.match(f.run(0), /matches local main/);
});

test('backup enclosure is a write prerequisite only and root spelling must match', t => {
  const {env, run, root, home, backup, readme} = fixture(t);
  const absent = path.join(root, 'absent');
  env.PROPAGATE_BACKUP_ROOT = path.join(absent, 'backups');
  assert.match(run(0), /matches local main/);
  write(readme, 'old');
  assert.match(run(0, '--dry-run'), /Publication unchecked/);
  assert.match(run(1), /Backup creation/);
  assert.ok(!fs.existsSync(absent));
  fs.mkdirSync(backup, {mode: 0o700});
  env.PROPAGATE_BACKUP_ROOT = path.join(home, '.UTILITIES-DEPLOY-BACKUPS');
  if (fs.existsSync(env.PROPAGATE_BACKUP_ROOT)) assert.match(run(1), /roots/);
  env.PROPAGATE_BACKUP_ROOT = backup;
  env.PROPAGATE_DEPLOY_ROOT = path.join(home, 'DOCKER');
  assert.match(run(1, '--dry-run'), /roots/);
  assert.deepEqual(fs.readdirSync(backup), []);
});

test('a tool in a linked main worktree protects the common checkout even without a visible marker', t => {
  const f = fixture(t);
  const linked = path.join(f.root, 'linked');
  f.git('switch', '-qc', 'other');
  f.git('worktree', 'add', '-q', linked, 'main');
  const run = () => spawnSync(process.execPath, [path.join(linked, tool)], {
    env: f.env, cwd: linked, encoding: 'utf8', timeout: 30000,
  });
  assert.equal(run().status, 0);
  write(f.readme, 'old');
  f.env.PROPAGATE_BACKUP_ROOT = path.join(f.repo, 'absent');
  f.fault(`const lstat = fs.lstatSync;
    fs.lstatSync = (file, ...args) => {
      if (file === ${JSON.stringify(path.join(f.repo, '.git'))}) {
        throw Object.assign(Error("missing marker"), {code: "ENOENT"});
      }
      return lstat(file, ...args);
    };`);
  const result = run();
  assert.equal(result.status, 1);
  assert.match(result.stderr, /roots/);
  assert.ok(!fs.existsSync(f.env.PROPAGATE_BACKUP_ROOT));
  assert.equal(fs.readFileSync(f.readme, 'utf8'), 'old');
});

test('worker startup errors cannot print exception text', t => {
  const {root, env, run} = fixture(t);
  const preload = path.join(root, 'spawn.cjs');
  write(preload, `require('node:child_process').fork = () => { throw Error('${secret}'); };
    require('node:module').syncBuiltinESMExports();`);
  env.NODE_OPTIONS = '--require=' + JSON.stringify(preload);
  assert.match(run(1), /Worker failed/);
});

test('root spelling includes existing parents of Docker and absent backup roots', t => {
  const f = fixture(t);
  write(f.readme, 'old');
  const alias = path.join(f.root, 'HOME');
  if (!fs.existsSync(alias)) {
    // Simulate the differing directory entry on case-sensitive volumes.
    f.fault(`const list = fs.readdirSync;
      fs.readdirSync = (dir, options) => list(dir, options).map(entry =>
        dir === ${JSON.stringify(f.root)} && String(entry) === "home" ? Buffer.from("HOME") : entry);`);
  }
  const parent = fs.existsSync(alias) ? alias : f.home;
  f.env.PROPAGATE_DEPLOY_ROOT = path.join(parent, 'docker');
  assert.match(f.run(1, '--dry-run'), /roots/);
  f.env.PROPAGATE_DEPLOY_ROOT = '';
  const enclosing = path.join(f.root, 'backups');
  fs.mkdirSync(enclosing);
  const wrong = path.join(f.root, 'BACKUPS');
  if (!fs.existsSync(wrong)) {
    f.fault(`const list = fs.readdirSync;
      fs.readdirSync = (dir, options) => list(dir, options).map(entry =>
        dir === ${JSON.stringify(f.root)} && String(entry) === "backups" ? Buffer.from("BACKUPS") : entry);`);
  }
  f.env.PROPAGATE_BACKUP_ROOT = path.join(fs.existsSync(wrong) ? wrong : enclosing, 'absent');
  assert.match(f.run(1), /roots/);
  assert.deepEqual(fs.readdirSync(enclosing), []);
  assert.equal(fs.readFileSync(f.readme, 'utf8'), 'old');
});

test('distinct original inodes above the safe integer range block replacement', t => {
  const f = fixture(t);
  write(f.readme, 'old');
  f.fault(`const lstat = fs.lstatSync, rename = fs.renameSync;
    let inode = 2n ** 53n;
    fs.lstatSync = (file, options) => {
      const stat = lstat(file, options);
      if (file === ${JSON.stringify(f.readme)}) stat.ino = options?.bigint ? inode : Number(inode);
      return stat;
    };
    fs.renameSync = (from, to) => {
      rename(from, to);
      if (to.endsWith('/manifest.json')) inode++;
    };`);
  assert.match(f.run(1), /inventory/);
  assert.equal(fs.readFileSync(f.readme, 'utf8'), 'old');
  assert.equal(fs.readdirSync(f.runs).length, 1);
});
