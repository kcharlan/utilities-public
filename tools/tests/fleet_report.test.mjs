import assert from 'node:assert/strict';
import {spawn, spawnSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import {once} from 'node:events';
import {observation} from '../fleet_report.mjs';

const begin = ['begin', 'fleet', 'v1', 'start'];
const end = n => ['end', 'fleet', String(n), 'complete'];
const other = ['group', 'other', 'fleet', '0'];
const unknown = ['group', 'unknown', 'fleet', '0'];
const direct = (name, reason = 'bytes', scope = 'tool') =>
  ['group', 'direct', scope, '1', 'detail', scope, name, reason];
const project = (counts, ...details) =>
  ['group', 'project', 'tree', counts, ...details.flatMap(([name, reason]) => ['detail', 'tree', name, reason])];
const missing = project('1,0,0,0,0,0,0', ['tree/file', 'missing']);
const wire = (...records) => Buffer.from(records.flat().join('\0') + '\0', 'latin1');
const frame = (...groups) => wire(begin, ...groups, end(groups.length));

test('closed event grammar rejects malformed frames, counts, owners, paths and duplicates', () => {
  for (const bytes of [
    Buffer.alloc(0), frame().subarray(1), frame(other).subarray(0, -1),
    wire(begin, end(1)), wire(begin, other, end(0)), wire(begin, end('00')),
    wire(begin, end(0), other), wire(begin, end(0), ''), wire(begin, other),
    wire(['begin', 'fleet', 'v2', 'start'], end(0)),
    frame(['group','unsupported','fleet','0']), frame(['group','other','tree','0']),
    frame(['group','unknown','fleet','1']), frame([...other, 'detail','fleet','a','bytes']),
    frame(project('0,0,0,0,0,0,0')), frame(project('0,0,0,0,1,0,0')),
    frame(project('01,0,0,0,0,0,0', ['tree/a','missing'])),
    frame(project('9007199254740992,0,0,0,0,0,0')),
    frame(project('1,0,0,0,0,0,0', ['tree/a','type'])),
    frame(project('1,0,0,0,0,0,0', ['tree/a','missing'], ['tree/b','missing'])),
    frame(project('2,0,0,0,0,0,0', ['tree/a','missing'], ['tree/a','missing'])),
    frame(project('1,0,0,0,0,0,0', ['tree2/a','missing'])),
    frame(missing, project('0,1,0,0,0,0,0', ['tree/b','type'])),
    frame(missing.with(2, 'tree/sub')), frame(missing.with(5,'another')),
    frame(direct('a'), direct('a')), frame(direct('a','stale')), frame(direct('a','invalid')),
    frame(direct('','source')), frame(direct('a').with(3,'2')), frame(direct('a').with(5,'another')),
    ...['', '/a', 'a//b', 'a/', '.', '..', 'a/./b', 'a/../b'].map(file => frame(direct(file))),
  ]) {
    // Try both statuses so a status mismatch cannot conceal a grammar defect.
    for (const code of [0, 1]) assert.throws(() => observation(bytes, code), /invalid audit observation/);
  }
  assert.throws(() => observation(frame(), 1));
  assert.throws(() => observation(frame(other), 0));
  assert.throws(() => observation(frame(other), 2));
  assert.equal(observation(frame(), 0).conditions.size, 0);
  assert.equal(observation(frame(other, other), 1).other, 2);
  const repeated = project('0,0,0,0,0,2,1', ['', 'source'], ['', 'source'], ['tree/a', 'operational']);
  assert.match(observation(frame(repeated), 1).uncertainty, /source/);
  assert.equal(observation(frame(direct('a'), direct('a', 'mode'), direct('a', 'bytes', 'second')), 1).conditions.size, 3);
});

function fixture(t, before = frame(), after = frame()) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'fleet-report-'));
  t.after(() => fs.rmSync(root, {force: true, recursive: true}));
  const reporter = path.join(root, 'fleet_report.mjs');
  fs.copyFileSync(new URL('../fleet_report.mjs', import.meta.url), reporter);
  const cwd = path.join(root, 'synthetic cwd');
  fs.mkdirSync(cwd);
  const write = (name, data) => fs.writeFileSync(path.join(cwd, name), data);
  const read = name => fs.readFileSync(path.join(cwd, name), 'utf8');
  write('before', before);
  write('after', after);
  fs.writeFileSync(path.join(root, 'check_local_deployments.zsh'), [
    '[[ "$1" == --events && $# == 1 && ! -o rcs ]] || exit 9',
    'phase=before',
    '[[ ! -f started ]] || phase=after',
    'print "$phase" >> started',
    'print -u2 "$phase diagnostic"',
    'if [[ -f "$phase.signal" ]]; then kill -TERM $$; fi',
    'cat "$phase"',
    'cmp -s "$phase" clean',
  ].join('\n'));
  write('clean', frame());
  const argv = [reporter, '--target', 'sample-v1.2', '--'];
  const options = {cwd, encoding: 'utf8', timeout: 15000};
  function run(...command) {
    const result = spawnSync(process.execPath, [...argv, ...command], options);
    assert.ifError(result.error);
    assert.equal(read('started'), 'before\nafter\n');
    assert.doesNotMatch(result.stderr, /before diagnostic/);
    assert.match(result.stderr, /after diagnostic/);
    return result;
  }
  return {cwd, read, write, run, argv, options};
}

test('invalid usage starts neither audit nor command', t => {
  const f = fixture(t);
  for (const args of [['--target','ok','true'], ['--target','ok','--',''],
    ...['', 'a/b', 'a b', 'line\n'].map(name => ['--target',name,'--','true'])]) {
    const result = spawnSync(process.execPath, [f.argv[0], ...args], f.options);
    assert.equal(result.status, 1);
    assert.match(result.stderr, /Usage/);
    assert.ok(!fs.existsSync(path.join(f.cwd, 'started')));
  }
});

test('unverified baseline never vetoes one literal command with inherited streams', t => {
  const f = fixture(t, Buffer.from('SYNTHETIC_SECRET'));
  const args = ['one two', '', '--', '$(false)', 'line\nbreak'];
  const result = f.run(process.execPath, '-e',
    'require("fs").appendFileSync("args", JSON.stringify(process.argv.slice(1))); console.log("output"); console.error("warning")',
    '--', ...args);
  assert.deepEqual(JSON.parse(f.read('args')), args);
  assert.equal(result.status, 1);
  assert.match(result.stdout, /before audit exit 1 unverified/);
  assert.match(result.stdout, /command sample-v1.2 exit 0/);
  assert.match(result.stdout, /output/);
  assert.match(result.stderr, /warning/);
  assert.match(result.stdout, /comparison unavailable/);
  assert.doesNotMatch(result.stdout, /SYNTHETIC_SECRET|both audits|only/);
});

test('final audit follows nonzero, missing and signalled commands, preserving exit priority', t => {
  for (const [command, status, message] of [
    [[process.execPath, '-e', 'process.exit(37)'], 37, /exit 37/],
    [['./synthetic-nonexistent'], 1, /spawn/],
    [[process.execPath, '-e', 'process.kill(process.pid, "SIGTERM")'], 1, /signal SIGTERM/],
  ]) {
    const result = fixture(t, frame(), frame(other, unknown)).run(...command);
    assert.equal(result.status, status);
    assert.match(result.stdout, message);
    assert.match(result.stdout, /after audit exit 1 unclassified 1/);
    assert.match(result.stdout, /comparison unavailable unknown file coverage/);
  }
});

test('unclassified failures do not hide comparison, while final-only uncertainty does', t => {
  const result = fixture(t, frame(), frame(other, missing)).run('/usr/bin/true');
  assert.equal(result.status, 1);
  assert.match(result.stdout, /after audit exit 1 unclassified 1/);
  assert.match(result.stdout, /after only\n  project tree tree\/file missing/);
  for (const uncertain of [frame(unknown), frame(direct('a','operational')),
    frame(direct('a','source')), frame(other).subarray(0, -1), null]) {
    const f = fixture(t, frame(missing), uncertain ?? frame());
    if (!uncertain) f.write('after.signal', '');
    const failure = f.run('/usr/bin/true');
    assert.equal(failure.status, 1);
    assert.match(failure.stdout, /comparison unavailable/);
    assert.doesNotMatch(failure.stdout, /both audits|before only|after only/);
  }
});

test('reordering, raw bytes and equal counts preserve temporal identity and stable sort', t => {
  const rows = [direct('\xff', 'mode'), direct('a %\n'), direct('\xfe'), direct('\xff')];
  const f = fixture(t, frame(...rows, direct('old')), frame(direct('new'), ...rows.reverse()));
  const result = f.run('/usr/bin/true');
  assert.equal(result.status, 1);
  assert.match(result.stdout, /both audits\n  direct tool a%20%25%0A bytes\n  direct tool %FE bytes\n  direct tool %FF bytes\n  direct tool %FF mode/);
  assert.match(result.stdout, /after only\n  direct tool new bytes\nbefore only\n  direct tool old bytes/);
  assert.match(result.stdout, /present in both audits, content and mode changes undetermined/);
});

for (const [label, baseline, action] of [
  ['remove a failing mapping', direct('file'), 'rm mapping'],
  ['remove a failing project', missing, 'rm project'],
  ['change the reference to match an untouched copy', direct('file'), 'cp copy reference'],
  ['replace wrong bytes with different wrong bytes', direct('file'), 'echo wrong-again > copy'],
]) test(label, t => {
  const f = fixture(t, frame(baseline), frame(baseline));
  for (const file of ['mapping','project','reference','copy']) f.write(file, file);
  // Recompute the fixture observation from scope and the two actual values.
  const result = f.run('/bin/zsh', '-fc', action + '\nif [[ ! -e mapping || ! -e project ]] || cmp -s copy reference; then cp clean after; fi');
  const continuing = action.startsWith('echo');
  assert.equal(result.status, continuing ? 1 : 0);
  assert.match(result.stdout, continuing ? /both audits\n  direct/ : /before only\n  (direct|project)/);
  assert.match(result.stdout, /Coverage or expected source may have changed. Absence proves neither repair nor a change to the copy./);
  assert.doesNotMatch(result.stdout, /fixed|repaired|caused|introduced|resolved|unchanged/i);
});

test('independent runs consume large event pipes concurrently', async t => {
  const cases = ['first','second'].map(name => fixture(t, frame(direct(name), ...Array(10000).fill(other))));
  await Promise.all(cases.map(async (f, index) => {
    const child = spawn(process.execPath, [...f.argv, '/usr/bin/true'], f.options);
    let output = '';
    child.stdout.on('data', chunk => { output += chunk; });
    assert.deepEqual(await once(child, 'close'), [0, null]);
    assert.match(output, /unclassified 10000/);
    assert.match(output, index ? /second/ : /first/);
    assert.doesNotMatch(output, index ? /first/ : /second/);
  }));
});

test('wrapper cancellation forwards the signal, waits and starts no final audit', async t => {
  const f = fixture(t);
  const child = spawn(process.execPath, [...f.argv, process.execPath, '-e', [
    'process.on("SIGTERM", () => setTimeout(() => {require("fs").writeFileSync("done","done");process.exit(0)}, 100));',
    'console.log("ready");setTimeout(() => process.exit(42), 5000);',
  ].join('')], f.options);
  let output = '';
  child.stdout.on('data', chunk => {
    output += chunk;
    if (output.endsWith('ready\n')) child.kill('SIGTERM');
  });
  assert.deepEqual(await once(child, 'close'), [1, null]);
  assert.equal(f.read('done'), 'done');
  assert.equal(f.read('started'), 'before\n');
});
