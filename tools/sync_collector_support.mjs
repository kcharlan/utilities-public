import fs from 'node:fs';
import path from 'node:path';
import {execFileSync, fork} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {createHash} from 'node:crypto';

const script = fileURLToPath(import.meta.url);
const repo = path.dirname(path.dirname(script));
const prefix = 'docker/llm_collector/';
const allowed = [prefix + 'README.md', prefix + 'migrate.sh'];
const installer = 'tools/sync_collector_support.mjs';
const tooling = [installer, 'tools/deployment_files.mjs'];
const usage = 'Usage: node tools/sync_collector_support.mjs [--dry-run | --help]';
const guide = 'See docs/local_deployment_sync.md#collector-support-sync.';
const results = new Map([
  ['clean', 'Collector matches local main. Publication unchecked.'],
  ['preview', 'Dry run only. Publication unchecked.'],
  ['complete', 'Collector support sync verified.'],
  ['blocked', 'Collector changes are ineligible. ' + guide],
  ['roots', 'Unsafe or inconsistent Docker or backup roots.'],
  ['source', 'Cannot verify local main and its inputs.'],
  ['scan', 'Unsafe or uncertain collector inventory.'],
  ['publication', 'Cannot verify captured main against live origin/main.'],
  ['backup', 'Backup creation or verification failed. ' + guide],
  ['replacement', 'Replacement or readback failed. ' + guide],
  ['worker', 'Worker failed. ' + guide],
]);
const successes = new Set(['clean', 'preview', 'complete']);
const reasons = new Set(['missing', 'bytes', 'mode', 'former', 'proposed', 'replacing', 'confirmed']);
const validName = name => typeof name === 'string' && name.startsWith(prefix) &&
  !name.includes('\0') && !name.split('/').some(part => ['', '.', '..', '.git'].includes(part)) &&
  Buffer.from(name).toString() === name;
function check(condition) {
  if (!condition) throw Error('Refused');
}

// Only this supervisor speaks to the terminal. Even successful Git invocations
// inside shared helpers may relay private diagnostics on their stderr.
function supervise(args) {
  const child = fork(script, args, {stdio: ['ignore', 'pipe', 'pipe', 'ipc'], execArgv: []});
  let result, interrupted, invalid;
  child.on('error', () => { invalid = true; });
  for (const stream of [child.stdout, child.stderr]) {
    stream?.on('error', () => { invalid = true; });
    stream?.resume();
  }
  const pending = new Set();
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGQUIT']) process.on(signal, () => {
    interrupted = true;
    // QUIT can dump private worker memory. TERM also stops synchronous work.
    child.kill(signal === 'SIGQUIT' ? 'SIGTERM' : signal);
  });
  child.on('message', message => {
    if (invalid || result || !message) invalid = true;
    else if (results.has(message.result)) result = message.result;
    else if (typeof message.run === 'string' && /^run-[a-zA-Z0-9]{6}$/.test(message.run)) {
      console.log('Backup:', message.run);
    } else if (reasons.has(message.reason) && validName(message.name)) {
      const {reason, name} = message;
      if (reason === 'replacing') pending.add(name);
      if (reason === 'confirmed') pending.delete(name);
      console.log(reason, JSON.stringify(name));
    } else invalid = true;
    if (invalid) child.kill();
  });
  child.on('close', (code, signal) => {
    if (invalid || signal || !result || code !== (successes.has(result) ? 0 : 1) ||
        (pending.size && successes.has(result))) result = 'worker';
    for (const name of pending) console.error('uncertain', JSON.stringify(name));
    if (interrupted) console.error('Interrupted.', guide);
    else if (successes.has(result)) return console.log(results.get(result));
    else console.error(results.get(result));
    process.exitCode = 1;
  });
  if (child.connected) child.send('start', error => { if (error) invalid = true; });
}

function git(...args) {
  return execFileSync('git', ['-C', repo, '--no-replace-objects', '--literal-pathspecs', ...args],
    {stdio: 'pipe', maxBuffer: 64 * 1024 * 1024, env: {...process.env, GIT_NO_LAZY_FETCH: '1'}});
}
function decoded(bytes) {
  const text = bytes.toString();
  check(Buffer.from(text).equals(bytes));
  return text;
}
function line(...args) {
  const text = decoded(git(...args));
  check(/^[^\n\0]+\n$/.test(text));
  return text.slice(0, -1);
}
function records(...args) {
  const text = decoded(git(...args));
  if (!text) return [];
  check(text.endsWith('\0'));
  return text.slice(0, -1).split('\0');
}
function head() {
  const revision = line('rev-parse', '--verify', 'HEAD^{commit}');
  check(/^(?:[0-9a-f]{40}|[0-9a-f]{64})$/.test(revision));
  return revision;
}
const id = stat => stat.dev + ':' + stat.ino;
const fileId = file => id(fs.lstatSync(file, {bigint: true}));
const permissions = stat => stat.mode & 0o7777;
function directoryId(dir) {
  const stat = fs.lstatSync(dir, {bigint: true});
  check(stat.isDirectory());
  return id(stat);
}
function exact(file) {
  check(fs.readdirSync(path.dirname(file), {encoding: 'buffer'})
    .some(entry => entry.equals(Buffer.from(path.basename(file)))));
}
function ancestors(dir) {
  const ids = new Set();
  for (;; dir = path.dirname(dir)) {
    ids.add(directoryId(dir));
    if (dir === path.dirname(dir)) return ids;
  }
}

function boundaries({externalDirectory, inspectAncestors, exists}) {
  const {HOME, PROPAGATE_DEPLOY_ROOT, PROPAGATE_BACKUP_ROOT, UTILITIES_LOCAL_ROOT} = process.env;
  const common = line('rev-parse', '--path-format=absolute', '--git-common-dir');
  check(path.isAbsolute(common));
  const shared = path.dirname(fs.realpathSync(common));
  const roots = [repo, shared];
  const protectedIds = roots.map(directoryId);
  const protectedAncestors = roots.map(ancestors);

  function outside(dir) {
    inspectAncestors(dir);
    for (let current = dir;; current = path.dirname(current)) {
      if (exists(current)) {
        check(!protectedIds.includes(directoryId(current)) && !exists(path.join(current, '.git')));
      }
      if (current === path.dirname(current)) break;
    }
  }
  function root(dir) {
    check(path.isAbsolute(dir) && path.resolve(dir) === dir);
    inspectAncestors(dir);
    for (let entry = dir; entry !== path.dirname(entry); entry = path.dirname(entry)) {
      if (exists(entry)) exact(entry);
    }
    const canonical = externalDirectory(dir, repo);
    outside(canonical);
    if (exists(canonical)) {
      const identity = directoryId(canonical);
      check(!protectedAncestors.some(set => set.has(identity)));
    }
    return canonical;
  }
  const docker = root(PROPAGATE_DEPLOY_ROOT || HOME + '/docker');
  const fleet = root((UTILITIES_LOCAL_ROOT || HOME) + '/docker');
  const backup = root(PROPAGATE_BACKUP_ROOT || HOME + '/.utilities-deploy-backups');
  const dockerId = directoryId(docker);
  check(directoryId(fleet) === dockerId);
  let enclosing = path.dirname(backup);
  while (!exists(enclosing)) enclosing = path.dirname(enclosing);
  check(!ancestors(enclosing).has(dockerId));
  if (exists(backup)) check(!ancestors(docker).has(directoryId(backup)));
  const collector = path.join(docker, 'llm_collector');
  outside(collector);
  exact(collector);
  return {docker, backup, collector, dockerId, collectorId: directoryId(collector), outside};
}

function source({requireMain, inspectAncestors, regular}, revision) {
  requireMain(repo);
  check(fs.realpathSync(line('rev-parse', '--show-toplevel')) === repo);
  check(head() === revision);
  const scope = ['--', prefix, ...tooling];
  const index = new Map();
  for (const record of records('ls-files', '--stage', '--sparse', '-z', ...scope)) {
    const name = record.slice(record.indexOf('\t') + 1);
    check(!index.has(name));
    index.set(name, record);
  }
  const snapshot = [];
  const required = new Set([...allowed, prefix + 'collector/collector.py', ...tooling]);
  const seen = new Set();
  for (const record of records('ls-tree', '-r', '-z', revision, ...scope)) {
    const [, mode, oid, name] = /^(100644|100755) blob ([a-f0-9]+)\t(.+)$/s.exec(record);
    check((validName(name) || tooling.includes(name)) && oid.length === revision.length);
    check(index.get(name) === mode + ' ' + oid + ' 0\t' + name);
    index.delete(name);
    required.delete(name);
    const file = path.join(repo, name);
    inspectAncestors(path.dirname(file));
    for (let current = file; current !== repo; current = path.dirname(current)) exact(current);
    const stat = regular(file);
    const identity = fileId(file);
    check(!seen.has(identity));
    seen.add(identity);
    const bytes = git('cat-file', 'blob', oid);
    const hash = createHash(oid.length === 64 ? 'sha256' : 'sha1')
      .update('blob ' + bytes.length + '\0').update(bytes).digest('hex');
    check(hash === oid && bytes.equals(fs.readFileSync(file)));
    check(permissions(stat) === (mode === '100644' ? 0o644 : 0o755));
    snapshot.push({name, bytes, permissions: permissions(stat)});
  }
  check(!required.size && !index.size && head() === revision);
  requireMain(repo);
  return snapshot;
}

function read(file, {regular}) {
  const stat = regular(file);
  check(stat.nlink === 1 && !(stat.mode & 0o7000));
  return {identity: fileId(file), permissions: permissions(stat), bytes: fs.readFileSync(file)};
}
function matches(actual, expected) {
  return actual.permissions === expected.permissions && actual.bytes.equals(expected.bytes) &&
    (!expected.identity || actual.identity === expected.identity);
}
const target = (roots, name) => path.join(roots.collector, name.slice(prefix.length));

function scan(api, roots, snapshot, revision) {
  const current = new Map(), differences = [];
  const seen = new Map();
  function locate(name) {
    check(validName(name));
    const file = target(roots, name);
    roots.outside(path.dirname(file));
    for (let entry = file; entry !== roots.collector; entry = path.dirname(entry)) {
      if (!api.exists(entry)) continue;
      exact(entry);
      const identity = fileId(entry);
      check(!seen.has(identity) || seen.get(identity) === entry);
      seen.set(identity, entry);
    }
    return api.exists(file) ? file : null;
  }
  for (const entry of snapshot) {
    const {name} = entry;
    if (!validName(name)) continue;
    const file = locate(name);
    const copy = file && read(file, api);
    current.set(name, copy);
    if (!copy) differences.push({name, reason: 'missing'});
    else {
      if (!copy.bytes.equals(entry.bytes)) differences.push({name, reason: 'bytes'});
      if (copy.permissions !== entry.permissions) differences.push({name, reason: 'mode'});
    }
  }
  check(line('rev-parse', '--is-shallow-repository') === 'false');
  const deleted = records('log', '--first-parent', '--diff-merges=first-parent', '--no-renames',
    '--diff-filter=D', '--format=', '--name-only', '-z', revision, '--', prefix.slice(0, -1));
  for (const name of new Set(deleted)) {
    if (!current.has(name) && locate(name)) differences.push({name, reason: 'former'});
  }
  return {current, differences};
}

function retain(api, roots, revision, changes, originals) {
  const {backup, outside} = roots;
  directoryId(path.dirname(backup));
  const parent = path.join(backup, 'collector-support');
  function privateDir(dir) {
    outside(dir);
    exact(dir);
    const stat = fs.lstatSync(dir);
    check(stat.isDirectory() && stat.uid === process.getuid() && permissions(stat) === 0o700);
  }
  for (const dir of [backup, parent]) {
    outside(dir);
    if (!api.exists(dir)) fs.mkdirSync(dir, {mode: 0o700});
    privateDir(dir);
  }
  privateDir(parent);
  const run = fs.mkdtempSync(path.join(parent, 'run-'));
  privateDir(run);
  process.send({run: path.basename(run)});
  const entries = changes.map(name => {
    const original = originals.get(name);
    const file = path.join(run, path.basename(name));
    privateDir(run);
    fs.writeFileSync(file, original.bytes, {flag: 'wx', mode: 0o600});
    check(matches(read(file, api), {bytes: original.bytes, permissions: 0o600}));
    return {name, mode: original.permissions, sha256: api.sha(original.bytes)};
  });
  const manifest = Buffer.from(JSON.stringify({revision, entries}, null, 2) + '\n');
  privateDir(run);
  api.atomicFile(path.join(run, 'manifest.json'), manifest, 0o600, '.support-');
  for (const dir of [backup, parent, run]) privateDir(dir);
  check(fs.readdirSync(run).length === entries.length + 1);
  function verify(name, bytes) {
    const file = path.join(run, name);
    exact(file);
    check(api.regular(file).uid === process.getuid());
    const saved = read(file, api);
    check(matches(saved, {bytes, permissions: 0o600}));
    return api.sha(saved.bytes);
  }
  verify('manifest.json', manifest);
  for (const entry of entries) {
    check(verify(path.basename(entry.name), originals.get(entry.name).bytes) === entry.sha256);
  }
}

let phase = 'worker';
async function synchronize(preview) {
  const api = await import('./deployment_files.mjs');
  phase = 'roots';
  const roots = boundaries(api);
  phase = 'source';
  api.requireMain(repo);
  const revision = head();
  const snapshot = source(api, revision);
  phase = 'scan';
  const {current, differences} = scan(api, roots, snapshot, revision);
  for (const item of differences) process.send(item);
  if (!differences.length) return 'clean';
  if (differences.some(({name, reason}) => !allowed.includes(name) || reason === 'missing')) return 'blocked';
  const changes = allowed.filter(name => differences.some(item => item.name === name));
  if (preview) {
    for (const name of changes) process.send({name, reason: 'proposed'});
    return 'preview';
  }

  function published(verify) {
    phase = 'publication';
    check(head() === revision);
    const result = verify();
    check(head() === revision);
    return result;
  }
  const recheck = published(() => api.verifyDeployment(repo, [prefix], [installer], {snapshot}));
  phase = 'backup';
  retain(api, roots, revision, changes, current);
  phase = 'roots';
  const next = boundaries(api);
  check(next.dockerId === roots.dockerId && next.collectorId === roots.collectorId);
  phase = 'source';
  const refreshed = source(api, revision);
  check(refreshed.length === snapshot.length && refreshed.every((entry, i) =>
    entry.name === snapshot[i].name && matches(entry, snapshot[i])));
  phase = 'scan';
  const again = scan(api, roots, snapshot, revision);
  check(!again.differences.some(item => item.reason === 'former'));
  for (const [name, original] of current) check(matches(again.current.get(name), original));
  published(recheck);
  phase = 'replacement';
  for (const name of changes) {
    const file = target(roots, name);
    const entry = snapshot.find(item => item.name === name);
    roots.outside(roots.collector);
    exact(file);
    check(matches(read(file, api), current.get(name)));
    process.send({name, reason: 'replacing'});
    api.atomicFile(file, entry.bytes, entry.permissions, '.support-');
    check(matches(read(file, api), entry));
    process.send({name, reason: 'confirmed'});
  }
  phase = 'scan';
  check(!scan(api, roots, snapshot, revision).differences.length);
  published(recheck);
  return 'complete';
}

const args = process.argv.slice(2);
if (args.length === 1 && args[0] === '--help') {
  console.log(usage, '\nSync existing README.md and migrate.sh only. ' + guide);
} else if (args.length > 1 || (args.length && args[0] !== '--dry-run')) {
  console.error(usage);
  process.exitCode = 1;
} else if (process.send) {
  process.once('message', async start => {
    let result;
    try {
      check(start === 'start');
      result = await synchronize(args.length === 1);
    } catch {
      result = phase;
    }
    process.exitCode = successes.has(result) ? 0 : 1;
    process.send({result});
    process.disconnect();
  });
} else {
  try { supervise(args); }
  catch {
    console.error(results.get('worker'));
    process.exitCode = 1;
  }
}
