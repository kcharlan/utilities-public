import {fileURLToPath} from 'node:url';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import {execFileSync} from 'node:child_process';

export const sha = bytes => crypto.createHash('sha256').update(bytes).digest('hex');
export function requireMain(repo) {
  if (execFileSync('git', ['-C', repo, 'rev-parse', '--symbolic-full-name', 'HEAD'], {encoding:'utf8'}).trim() !== 'refs/heads/main') throw new Error('Deployments require main');
}

// Branch names and remote-tracking refs alone are not publication evidence.
// Read the advertised branch without fetching or updating any local refs.
function pushedRevision(repo) {
  requireMain(repo);
  const git = (...args) => execFileSync('git', ['-C', repo, '--no-replace-objects', ...args], {
    encoding:'utf8', stdio:'pipe', timeout:30000,
    env:{...process.env, GIT_TERMINAL_PROMPT:'0', GIT_OPTIONAL_LOCKS:'0'}
  }).trimEnd();
  if (fs.realpathSync(git('rev-parse','--show-toplevel')) !== repo) {
    throw Error('Deployment requires the source repository root');
  }
  const revision = git('rev-parse','--verify','HEAD^{commit}');
  let advertised;
  try {
    git('remote','get-url','origin');
    advertised = git('ls-remote','--exit-code','--refs','origin','refs/heads/main');
  } catch {
    // Remote errors may contain credentials or private URLs.
    throw Error('Cannot verify live origin/main. Check the origin remote and connectivity.');
  }
  if (advertised !== revision + '\trefs/heads/main') {
    throw Error('Deployment requires HEAD to match live origin/main. Merge and sync main first.');
  }
  return revision;
}

function checkTree(repo, revision, paths, include, required, snapshot) {
  const listing = (...args) => execFileSync('git',
    ['-C',repo,'--no-replace-objects','--literal-pathspecs',...args,'--',...paths],
    {encoding:'utf8', maxBuffer:64*1024*1024, stdio:'pipe'}).split('\0').filter(Boolean);
  const index = new Map();
  for (const record of listing('ls-files','--stage','--sparse','-z')) {
    const name = record.slice(record.indexOf('\t') + 1);
    if (include(name)) index.set(name, record);
  }
  // Compare the bytes captured by the installer too. An edit reverted while
  // ls-remote is running must never be able to ride along in the build.
  const captured = new Map(snapshot.map(entry => [entry.name, entry]));
  const missing = new Set([...required, ...captured.keys()]);
  for (const record of listing('ls-tree','-r','-z',revision)) {
    const name = record.slice(record.indexOf('\t') + 1);
    if (!include(name)) continue;
    const match = /^(100644|100755) blob ([0-9a-f]+)\t/.exec(record);
    if (!match || index.get(name) !== match[1]+' '+match[2]+' 0\t'+name) {
      throw Error('Uncommitted deployment input in index, must match committed main: '+name);
    }
    index.delete(name);
    missing.delete(name);
    const file = path.join(repo,name);
    inspectAncestors(path.dirname(file));
    const stat = regular(file), bytes = fs.readFileSync(file);
    // Compare raw bytes even with clean filters, assume-unchanged or skip-worktree.
    const entry = captured.get(name);
    if (entry && (!bytes.equals(entry.bytes) || (entry.permissions !== undefined &&
        entry.permissions !== (stat.mode & 0o7777)))) {
      throw Error('Deployment input changed after capture: '+name);
    }
    const oid = crypto.createHash(match[2].length === 64 ? 'sha256' : 'sha1')
      .update('blob '+bytes.length+'\0').update(bytes).digest('hex');
    if (oid !== match[2] || Boolean(stat.mode & 0o100) !== (match[1] === '100755')) {
      throw Error('Uncommitted deployment input differs from committed main: '+name);
    }
  }
  if (index.size || missing.size) {
    throw Error('Deployment input missing from committed main: '+(index.keys().next().value || [...missing][0]));
  }
  requireMain(repo);
  if (execFileSync('git',['-C',repo,'rev-parse','HEAD'],{encoding:'utf8'}).trim() !== revision) {
    throw Error('HEAD changed during deployment');
  }
}

// Check the running installer separately when --repo selects another checkout
// (including My Bingo). Return a second check for long builds before activation.
export function verifyDeployment(repo, paths, installers, {include = () => true, snapshot = []} = {}) {
  repo = fs.realpathSync(repo);
  const owner = fs.realpathSync(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..'));
  const code = new Set(['tools/deployment_files.mjs', ...installers]);
  const scopes = owner === repo
    ? [[repo, [...paths,...code], name => code.has(name) || include(name), code]]
    : [[owner, [...code], name => code.has(name), code], [repo, paths, include, []]];
  const revisions = scopes.map(([root]) => pushedRevision(root));
  function verify(refresh) {
    for (const [i,[root,files,filter,required]] of scopes.entries()) {
      if (refresh && pushedRevision(root) !== revisions[i]) throw Error('Deployment revision changed during build');
      checkTree(root,revisions[i],files,filter,required,root === repo ? snapshot : []);
    }
  }
  verify(false);
  return () => verify(true);
}

// Shell installers pass the revision captured before staging. Exact files are
// mandatory. A directory ending in / admits only its tracked inventory.
function checkShellDeployment(revision, project, ...files) {
  const repo = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
  if (fs.realpathSync(project) !== path.join(repo, path.basename(project))) {
    throw Error('Deploy from the installer checkout');
  }
  const prefix = path.basename(project) + '/';
  const inputs = files.map(name => prefix + name);
  if (!inputs.length) throw Error('Missing deployment inventory');
  verifyDeployment(repo, inputs.filter(name => name.endsWith('/')),
    inputs.filter(name => !name.endsWith('/')));
  if (execFileSync('git', ['-C', repo, 'rev-parse', 'HEAD'], {encoding:'utf8'}).trim() !== revision) {
    throw Error('HEAD changed during deployment');
  }
}

if (process.argv[1] && fs.existsSync(process.argv[1]) &&
    fs.realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try { checkShellDeployment(...process.argv.slice(2)); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}

export function restoreWithRecovery(operation, recovery, backup) {
  try { return operation(); }
  catch (error) {
    try { recovery(); }
    catch (restoreError) { throw new AggregateError([error, restoreError], error.message + '; restoration failed: ' + restoreError.message + '; Recovery backup: ' + backup); }
    throw error;
  }
}
export function exists(file) { try { fs.lstatSync(file); return true; } catch (e) { if (e.code === 'ENOENT') return false; throw e; } }

export function cleanupDirectories(directories) {
  const errors = [];
  for (const directory of directories) {
    try { fs.rmSync(directory, {recursive: true, force: true}); }
    catch (error) { errors.push(new Error('Cleanup failed for ' + directory + ': ' + error.message, {cause: error})); }
  }
  return errors;
}
export function finishCleanup(primary, cleanupErrors, completedMessage, backup) {
  if (!primary && !cleanupErrors.length) return;
  if (primary && !cleanupErrors.length && !backup) throw primary;
  const message = (primary ? primary.message : completedMessage)
    + (cleanupErrors.length ? '; ' + cleanupErrors.map(error => error.message).join('; ') : '')
    + (backup ? '; Recovery backup: ' + backup : '');
  throw new AggregateError([...(primary ? [primary] : []), ...cleanupErrors], message);
}

export function atomicFile(target, bytes, mode, stagePrefix) {
  const staging = fs.mkdtempSync(path.join(path.dirname(target), stagePrefix));
  let primary;
  try {
    const candidate = path.join(staging, 'candidate'); fs.writeFileSync(candidate, bytes, {mode}); fs.chmodSync(candidate, mode);
    if (!fs.readFileSync(candidate).equals(bytes) || (regular(candidate).mode & 0o7777) !== mode) throw new Error('Native staged bytes/mode mismatch');
    fs.renameSync(candidate, target);
  } catch (error) { primary = error; }
  finishCleanup(primary, cleanupDirectories([staging]), 'File publication completed, but cleanup failed');
}

export function parseIndexSnapshot(file) {
  return fs.readFileSync(file, 'utf8').split('\0').filter(Boolean).map(record => {
    const [mode, name, ...extra] = record.split('\t');
    if (extra.length || !['100644', '100755'].includes(mode)) throw new Error('Invalid native source inventory');
    return {mode, name};
  });
}

export function parseStagedListing(raw) {
  return raw.split('\0').filter(Boolean).map(record => {
    const match = /^(100644|100755) ([a-f0-9]+) 0\t(.+)$/.exec(record);
    if (!match) throw new Error('Native project must have only regular stage-zero tracked files');
    return {mode: match[1], oid: match[2], name: match[3]};
  });
}

export function normalizeEntries(entries) {
  entries.sort((a, b) => a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
  const names = new Set(entries.map(e => e.name));
  if (names.size !== entries.length) throw new Error('Duplicate native input');
  return entries;
}

export function hashInventory(repo, entries, requireStaged) {
  const hash = crypto.createHash('sha256');
  for (const entry of entries) {
    if (entry.name.split('/').some(part => part === '..' || part === '.')) throw new Error('Invalid native input path');
    const file = path.join(repo, entry.name), stat = regular(file), bytes = fs.readFileSync(file);
    const mode = stat.mode & 0o7777;
    if (mode !== (entry.mode === '100755' ? 0o755 : 0o644)) throw new Error('Native source mode differs from index');
    if (requireStaged && !bytes.equals(execFileSync('git', ['-C', repo, 'show', ':' + entry.name], {maxBuffer: Math.max(1024 * 1024, bytes.length + 1)}))) {
      throw new Error('Native working bytes differ from Git index; validate, merge and sync main first');
    }
    hash.update(entry.name + '\0' + mode.toString(8) + '\0' + sha(bytes) + '\0');
    entry.bytes = bytes; entry.permissions = mode;
  }
  return {entries, sourceHash: hash.digest('hex')};
}

export function regular(file) {
  const stat = fs.lstatSync(file);
  if (!stat.isFile() || stat.isSymbolicLink()) throw new Error('Expected a regular non-symlink file');
  return stat;
}
export function inspectAncestors(directory) {
  for (let current = directory;; current = path.dirname(current)) {
    let stat;
    try { stat = fs.lstatSync(current); } catch (error) { if (error.code !== 'ENOENT') throw error; }
    if (stat) {
      const systemAlias = process.platform === 'darwin' && ['/var', '/tmp'].includes(current) && fs.statSync(current).isDirectory();
      if ((!stat.isDirectory() || stat.isSymbolicLink()) && !systemAlias) throw new Error('Directory path contains a symlink or non-directory');
    }
    if (current === path.dirname(current)) break;
  }
}
export function externalDirectory(directory, repo) {
  inspectAncestors(directory);
  let ancestor = directory;
  while (!fs.existsSync(ancestor)) ancestor = path.dirname(ancestor);
  const canonical = path.join(fs.realpathSync(ancestor), path.relative(ancestor, directory));
  if (canonical === repo || canonical.startsWith(repo + path.sep)) throw new Error('Destination must be outside the repository');
  return canonical;
}

// Keep the newest eligible directories; pruning must never fail a deployment.
export function pruneBackups(root, options = {}) {
  const removed = [];
  const warn = (file, error) => console.warn('Backup pruning failed for ' + file + ': ' + error.message);
  try {
    // lstat follows a linked directory when its path ends with a separator.
    if (typeof root === 'string') while (root.length > path.parse(root).root.length && root.endsWith(path.sep)) root = root.slice(0, -1);
    if (!options || typeof options !== 'object' || Array.isArray(options)) throw new Error('Invalid retention options');
    const {keep = 2, isBackup = name => /^copy[-.]/.test(name)} = options;
    if (!Number.isInteger(keep) || keep < 0 || typeof isBackup !== 'function') throw new Error('Invalid retention options');
    inspectAncestors(root);
    const stat = fs.statSync(root);
    if (!stat.isDirectory() || !(stat.mode & 0o222) || !(stat.mode & 0o111)) throw new Error('Backup root is not writable/searchable');
    fs.accessSync(root, fs.constants.W_OK | fs.constants.X_OK);
    const candidates = [];
    for (const name of fs.readdirSync(root)) {
      const file = path.join(root, name);
      try {
        if (!isBackup(name)) continue;
        const entry = fs.lstatSync(file);
        if (entry.isDirectory() && !entry.isSymbolicLink()) candidates.push({name, file, mtime: entry.mtimeMs});
      } catch (error) { warn(file, error); return removed; }
    }
    candidates.sort((a, b) => b.mtime - a.mtime || (a.name < b.name ? 1 : a.name > b.name ? -1 : 0));
    function writable(directory) {
      let names;
      try {
        const entry = fs.lstatSync(directory);
        if (!entry.isDirectory() || entry.isSymbolicLink()) return;
        fs.chmodSync(directory, (entry.mode & 0o7777) | 0o700);
        names = fs.readdirSync(directory);
      } catch (error) { throw new Error(directory + ': ' + error.message, {cause: error}); }
      for (const name of names) writable(path.join(directory, name));
    }
    for (const {file} of candidates.slice(keep)) {
      try { writable(file); fs.rmSync(file, {recursive: true}); removed.push(file); }
      catch (error) { warn(file, error); }
    }
  } catch (error) { warn(root, error); }
  return removed;
}
