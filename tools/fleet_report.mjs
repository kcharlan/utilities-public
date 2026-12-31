import {spawn} from 'node:child_process';
import {existsSync, realpathSync} from 'node:fs';
import {fileURLToPath} from 'node:url';

const audit = fileURLToPath(new URL('./check_local_deployments.zsh', import.meta.url));
const reasons = ['missing', 'type', 'bytes', 'mode', 'stale', 'source', 'operational'];

function requireField(valid) {
  if (!valid) throw Error('invalid audit observation');
}

function count(text) {
  requireField(/^(0|[1-9][0-9]*)$/.test(text) && Number.isSafeInteger(Number(text)));
  return Number(text);
}

function checkPath(name) {
  requireField(name.split('/').every(part => part && part !== '.' && part !== '..'));
}

// latin1 maps each byte to one code unit, preserving raw order and identity
// even when two names would decode to the same Unicode replacement character.
export function observation(bytes, code) {
  const fields = bytes.toString('latin1').split('\0');
  requireField(fields.pop() === '' && fields.length % 4 === 0);
  let offset = 0;
  function record(tag) {
    requireField(fields[offset] === tag);
    offset += 4;
    return fields.slice(offset - 3, offset);
  }
  const [fleet, version, start] = record('begin');
  requireField(fleet === 'fleet' && version === 'v1' && start === 'start');
  const projects = new Set();
  const conditions = new Map();
  let groups = 0, other = 0, uncertainty;
  while (fields[offset] === 'group') {
    const [kind, scope, vector] = record('group');
    groups++;
    if (kind === 'unknown' || kind === 'other') {
      requireField(scope === 'fleet' && vector === '0');
      if (kind === 'unknown') uncertainty = 'unknown file coverage';
      else other++;
      continue;
    }
    checkPath(scope);
    const project = kind === 'project';
    if (project) {
      requireField(!scope.includes('/') && !projects.has(scope));
      projects.add(scope);
    } else requireField(kind === 'direct' && vector === '1');
    const remaining = vector.split(',').map(count);
    requireField(remaining.length === (project ? reasons.length : 1));
    let total = remaining.reduce((a, b) => a + b, 0);
    requireField(total > 0 && Number.isSafeInteger(total));
    while (total--) {
      const [owner, path, reason] = record('detail');
      const category = reasons.indexOf(reason);
      requireField(scope === owner && category >= 0 && (project || reason !== 'stale'));
      requireField(--remaining[project ? category : 0] >= 0);
      const uncertain = reason === 'source' || reason === 'operational';
      if (path || !project || !uncertain) {
        checkPath(path);
        requireField(!project || path.startsWith(scope + '/'));
      }
      if (uncertain) {
        uncertainty ??= reason + ' failure';
      } else {
        const key = [kind, scope, path, reason].join('\0');
        requireField(!conditions.has(key));
        conditions.set(key, {kind, scope, path, reason});
      }
    }
  }
  const [owner, failures, complete] = record('end');
  requireField(owner === 'fleet' && count(failures) === groups && complete === 'complete');
  requireField(offset === fields.length && code === (groups ? 1 : 0));
  return {conditions, other, uncertainty};
}

let active, cancelled;
function cancel(signal) {
  cancelled = true;
  active?.kill(signal);
}

function run(executable, args, phase) {
  return new Promise(resolve => {
    let failed = false;
    const chunks = [];
    try {
      active = spawn(executable, args, {
        stdio: phase ? ['ignore', 'pipe', phase === 'before' ? 'ignore' : 'inherit'] : 'inherit',
      });
    } catch {
      resolve({status: 'spawn failed', code: null});
      return;
    }
    const child = active;
    child.on('error', () => { failed = true; });
    child.stdout?.on('data', chunk => chunks.push(chunk));
    child.stdout?.on('error', () => { failed = true; });
    // close follows exit and closure of the event pipe.
    child.once('close', (code, signal) => {
      active = undefined;
      const status = failed ? 'spawn or stream failed' : signal ? 'signal ' + signal : 'exit ' + code;
      const result = {status, code: failed ? null : code};
      if (phase && !failed && child.stdout?.readableEnded) {
        try { result.audit = observation(Buffer.concat(chunks), code); }
        catch { /* Untrusted event stream. Never relay the rejected bytes. */ }
      }
      resolve(result);
    });
  });
}

function render(name) {
  return name.replace(/[^A-Za-z0-9._/-]/g, c =>
    '%' + c.charCodeAt(0).toString(16).toUpperCase().padStart(2, '0'));
}

function compare(left, right) {
  for (const key of ['path', 'reason', 'scope', 'kind']) {
    if (left[key] !== right[key]) return left[key] < right[key] ? -1 : 1;
  }
  return 0;
}

function show(label, items, other, intersection = false) {
  const rows = [...items].filter(([key]) => other.has(key) === intersection)
    .map(([, value]) => value).sort(compare);
  console.log(label + (rows.length ? '' : ' (none)'));
  for (const {kind, scope, path, reason} of rows) {
    console.log(' ', kind, render(scope), render(path), reason);
  }
  if (intersection && rows.length) {
    console.log('Conditions present in both audits, content and mode changes undetermined.');
  }
}

async function inspect(phase) {
  const {status, audit: result} = await run('zsh', ['-f', audit, '--events'], phase);
  console.log(phase, 'audit', status, result ? 'unclassified ' + result.other : 'unverified');
  return result ?? {uncertainty: 'unverified audit'};
}

async function main([flag, target, separator, command, ...args]) {
  if (flag !== '--target' || !/^[A-Za-z0-9._-]+$/.test(target) || separator !== '--' || !command) {
    console.error('Usage: node tools/fleet_report.mjs --target NAME -- COMMAND [ARG...]');
    return 1;
  }
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGQUIT']) process.on(signal, cancel);
  const before = await inspect('before');
  if (cancelled) return 1;
  const result = await run(command, args);
  console.log('command', target, result.status);
  if (cancelled) return 1;
  const after = await inspect('after');
  if (cancelled) return 1;
  if (before.uncertainty || after.uncertainty) {
    console.log('comparison unavailable', before.uncertainty || after.uncertainty);
    return result.code || 1;
  }
  show('both audits', after.conditions, before.conditions, true);
  show('after only', after.conditions, before.conditions);
  show('before only', before.conditions, after.conditions);
  console.log('Coverage or expected source may have changed. Absence proves neither repair nor a change to the copy.');
  if (result.code !== 0) return result.code ?? 1;
  return after.other || after.conditions.size ? 1 : 0;
}

// Older Node releases lack import.meta.main. Resolve macOS /var aliases
// when comparing the script path, including in private fixture directories.
if (import.meta.main ?? (existsSync(process.argv[1]) && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url))) {
  process.exitCode = await main(process.argv.slice(2));
}
