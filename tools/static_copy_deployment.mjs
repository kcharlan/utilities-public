import {execFileSync, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import {atomicFile, exists, hashInventory, inspectAncestors, parseStagedListing,
  pruneBackups, regular, requireMain, sha} from './deployment_files.mjs';
import {runTransaction} from './transaction.mjs';

function contains(root, name) {
  if (process.platform === 'darwin') {
    root = root.toLowerCase();
    name = name.toLowerCase();
  }
  const relative = path.relative(root, name);
  return relative !== '..' && !relative.startsWith('..' + path.sep) && !path.isAbsolute(relative);
}
export const overlaps = (a, b) => contains(a, b) || contains(b, a);
export function canonicalPath(name) {
  let ancestor = path.resolve(name);
  while (!exists(ancestor)) ancestor = path.dirname(ancestor);
  return path.join(fs.realpathSync.native(ancestor), path.relative(ancestor, path.resolve(name)));
}

export function committedInventory(repo, {name, paths, managed, required}) {
  requireMain(repo);
  const git = ['-C', repo];
  const staged = spawnSync('git', [...git, 'diff', '--cached', '--quiet', 'HEAD', '--', ...paths]);
  if (staged.status !== 0) throw Error(name + ' runtime must match committed main in the Git index');
  const raw = execFileSync('git', [...git, 'ls-files', '--stage', '-z', '--', ...paths],
    {encoding: 'utf8'});
  const entries = parseStagedListing(raw).filter(entry => managed(entry.name));
  if (required.some(name => !entries.some(entry => entry.name === name))) {
    throw Error(name + ' source is missing required tracked runtime files');
  }
  for (const {name} of entries) inspectAncestors(path.dirname(path.join(repo, name)));
  return hashInventory(repo, entries, true).entries.map(({name, bytes, permissions}) =>
    ({name, bytes, mode: permissions}));
}

export function current(root, name) {
  const file = path.join(root, name);
  inspectAncestors(path.dirname(file));
  if (!exists(file)) return {name, bytes: null};
  const mode = regular(file).mode & 0o7777;
  if (mode > 0o777) throw Error('Unexpected special permission bits: ' + name);
  return {name, bytes: fs.readFileSync(file), mode};
}

export function matches(actual, desired) {
  if (desired.bytes === null) return actual.bytes === null;
  return actual.bytes !== null && actual.mode === desired.mode && actual.bytes.equals(desired.bytes);
}

export function publish(root, items, stagePrefix) {
  for (const {name, bytes, mode} of items) {
    const file = path.join(root, name);
    inspectAncestors(path.dirname(file));
    if (exists(file)) regular(file);
    if (bytes === null) {
      if (exists(file)) fs.unlinkSync(file);
    } else {
      fs.mkdirSync(path.dirname(file), {recursive: true, mode: 0o755});
      atomicFile(file, bytes, mode, stagePrefix);
    }
  }
}

function restorePublished(target, attempted, stagePrefix) {
  const errors = [];
  for (const item of attempted) {
    try {
      if (!matches(current(target, item.name), item)) publish(target, [item], stagePrefix);
    } catch (error) {
      errors.push(new Error(item.name + ': ' + error.message, {cause: error}));
    }
  }
  if (errors.length) throw new AggregateError(errors, errors.map(error => error.message).join(', '));
}

export function privateDirectory(backups, prefix) {
  inspectAncestors(backups);
  fs.mkdirSync(backups, {recursive: true, mode: 0o700});
  fs.chmodSync(backups, 0o700);
  return fs.mkdtempSync(path.join(backups, prefix));
}

function saveSnapshot(backups, items) {
  const backup = privateDirectory(backups, 'copy-');
  const records = items.map(({name, bytes, mode}) => {
    if (bytes === null) return {name, absent: true};
    const file = path.join(backup, 'payload', name);
    fs.mkdirSync(path.dirname(file), {recursive: true, mode: 0o700});
    fs.writeFileSync(file, bytes, {mode: 0o600});
    return {name, mode, hash: sha(bytes)};
  });
  fs.writeFileSync(path.join(backup, 'state.json'), JSON.stringify(records) + '\n', {mode: 0o600});
  return backup;
}

export function loadSnapshot(backups, requested, {name: label, managed}) {
  inspectAncestors(path.resolve(requested));
  const backup = canonicalPath(requested);
  if (path.dirname(backup) !== backups || !path.basename(backup).startsWith('copy-')) {
    throw Error('Rollback must name a ' + label + ' copy backup');
  }
  const state = path.join(backup, 'state.json');
  regular(state);
  const records = JSON.parse(fs.readFileSync(state, 'utf8'));
  if (!Array.isArray(records) || !records.length) throw Error('Invalid ' + label + ' backup inventory');
  const names = new Set();
  return records.map(record => {
    if (!record || !managed(record.name) || names.has(record.name)) {
      throw Error('Invalid ' + label + ' backup inventory');
    }
    const {name, mode, hash} = record;
    names.add(name);
    if (record.absent === true) return {name, bytes: null};
    if (!Number.isInteger(mode) || mode < 0 || mode > 0o777) throw Error('Invalid backup mode');
    const item = current(path.join(backup, 'payload'), name);
    if (item.bytes === null || sha(item.bytes) !== hash) throw Error('Backup content hash mismatch');
    return {name, bytes: item.bytes, mode};
  });
}

export async function deployStaticCopy({name, route, target, backups, desired, dryRun, check, rollback, stagePrefix}) {
  const previous = desired.map(item => current(target, item.name));
  const changed = desired.filter((item, index) => !matches(previous[index], item));
  if (check) {
    if (changed.length) throw Error('Installed ' + name + ' runtime differs: ' + changed.map(item => item.name).join(', '));
    console.log(name + ' installed runtime matches committed source');
    return;
  }
  if (dryRun || !changed.length) {
    console.log(dryRun ? `Dry run: ${changed.length} runtime files would change` : name + ' already matches source');
    return;
  }
  let backup;
  await runTransaction({
    name: name + ' deployment',
    admit() {},
    isCurrent: () => false,
    build: () => ({}),
    install(_value, recover) {
      backup = saveSnapshot(backups, previous);
      const priorByName = new Map(previous.map(item => [item.name, item]));
      const attempted = [];
      recover(() => restorePublished(target, attempted, stagePrefix));
      for (const item of changed) {
        attempted.push(priorByName.get(item.name));
        publish(target, [item], stagePrefix);
      }
    },
    verify() {
      if (desired.some(item => !matches(current(target, item.name), item))) {
        throw Error('Installed ' + name + ' bytes or modes failed verification');
      }
    },
  }).catch(error => {
    if (!backup) throw error;
    throw Error(error.message + '\nRecovery backup: ' + backup, {cause: error});
  });
  if (!rollback) pruneBackups(backups);
  console.log(name + ' deployed to ' + route + '\nRecovery backup: ' + backup);
}
