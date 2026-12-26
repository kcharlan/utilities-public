import {assertOfflineRefusal, prepareOrigin, publishFixture} from './pushed-fixture.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawn, spawnSync, execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {buildInput} from '../deploy_colophon.mjs';

const script = fileURLToPath(new URL('../deploy_colophon.mjs', import.meta.url));
const currentVersion = 'colophon 0.10.1';
test('synthetic current release matches the Colophon CLI version', () => {
  const source = fs.readFileSync(new URL('../../colophon/src/cli/args.c', import.meta.url), 'utf8');
  const versions = [...source.matchAll(/puts\("(colophon \d+\.\d+\.\d+)"\)/g)];
  assert.equal(versions.length, 1, 'expected one CLI version declaration');
  assert.equal(versions[0][1], currentVersion);
});
test('native build inputs include vendored zstd and exclude unrelated vendor trees', () => {
  assert.equal(buildInput('colophon/vendor/zstd/common/xxhash.c'), true);
  assert.equal(buildInput('colophon/vendor/zstd/VERSION'), true);
  assert.equal(buildInput('colophon/vendor/other/x.c'), false);
});
function fixture(t, root = 'colophon') {
  const base = fs.mkdtempSync(path.join(os.tmpdir(), 'synthetic-native-deploy-'));
  t.after(() => fs.rmSync(base, {recursive: true, force: true}));
  const repo = path.join(base, 'invented repo'), home = path.join(base, 'invented home');
  const project = path.join(repo, root), scripts = path.join(home, 'Library/Scripts');
  fs.mkdirSync(project, {recursive: true}); fs.mkdirSync(home);
  function write(name, bytes) {
    const target = path.join(project, name); fs.mkdirSync(path.dirname(target), {recursive: true}); fs.writeFileSync(target, bytes);
  }
  const gitEnv = {GIT_CONFIG_COUNT:'2', GIT_CONFIG_KEY_0:'maintenance.auto', GIT_CONFIG_VALUE_0:'false', GIT_CONFIG_KEY_1:'gc.auto', GIT_CONFIG_VALUE_1:'0'};
  const git = (...args) => execFileSync('git', ['-C', repo, ...args], {stdio: 'pipe', env:{...process.env, ...gitEnv}});
  function release(label, failInstalled = false) {
    write('src/main.c', `#include <stdio.h>\n#include <string.h>\nint main(int argc, char **argv) { if (${failInstalled ? 1 : 0} && strstr(argv[0], "/Scripts/")) return 1; if (argc == 2 && !strcmp(argv[1], "--version")) { puts("${currentVersion}"); return 0; } if (argc == 2 && !strcmp(argv[1], "--help")) { puts("synthetic ${label}"); return 0; } return 2; }\n`);
    git('add', '.'); publishFixture(repo);
  }
  write('Makefile', 'all: colophon\ncolophon: src/main.c\n\tclang -o colophon src/main.c\n');
  for (const name of ['assets/MANIFEST', 'tools/embed.pl', 'vendor/yyjson/yyjson.c', 'vendor/yyjson/yyjson.h', 'vendor/zstd/zstd.h', 'vendor/zstd/decompress/zstd_decompress.c']) write(name, 'synthetic unused build input\n');
  prepareOrigin(repo); git('config', 'user.name', 'Synthetic Tester'); git('config', 'user.email', 'tester@example.invalid');
  release('first');
  const runWith = (installer, ...args) => spawnSync(process.execPath, [fs.realpathSync(installer), '--repo', repo, '--scripts-dir', scripts, ...args], {
    encoding: 'utf8', env: {...process.env, ...gitEnv, HOME: home, TMPDIR: base, CPPFLAGS: '', CFLAGS: '', LDFLAGS: ''}
  });
  const run = (...args) => runWith(path.join(repo,'tools',path.basename(script)), ...args);
  return {base, repo, home, project, scripts, git, release, run, runWith, target: path.join(scripts, 'colophon'),
    receipt: path.join(scripts, '.colophon-native.json')};
}
function succeeds(result) { assert.equal(result.status, 0, result.stderr + result.stdout); }
function snapshot(directory) {
  const entries = [];
  function visit(file, name) {
    const stat = fs.lstatSync(file);
    entries.push([name, stat.mode & 0o7777, stat.isDirectory() ? null : fs.readFileSync(file).toString('base64')]);
    if (stat.isDirectory()) for (const child of fs.readdirSync(file).sort()) visit(path.join(file, child), name + '/' + child);
  }
  visit(directory, '');
  return entries;
}
// Reproduce the pre-cutover source-path contract using the same lifecycle code.
// Private receipt/backup names already have their historical spelling.
function preCutoverInstaller(f) {
  const tools = path.join(f.repo, 'tools');
  const old = fs.readFileSync(script, 'utf8')
    .replaceAll('colophon/', 'colophon-native/')
    .replaceAll('colophon\\/', 'colophon-native\\/')
    .replaceAll("'colophon'], {encoding", "'colophon-native'], {encoding")
    .replaceAll("path.join(scratch, 'colophon')", "path.join(scratch, 'colophon-native')");
  const installer = path.join(tools, 'deploy_colophon_native.mjs');
  fs.writeFileSync(installer, old);
  fs.copyFileSync(fileURLToPath(new URL('../deployment_files.mjs', import.meta.url)), path.join(tools, 'deployment_files.mjs'));
  fs.copyFileSync(fileURLToPath(new URL('../transaction.mjs', import.meta.url)), path.join(tools, 'transaction.mjs'));
  f.git('add','tools'); publishFixture(f.repo);
  return installer;
}
test('dry-run leaves source, destination and backup state untouched', t => {
  const f = fixture(t), before = fs.readdirSync(f.home);
  succeeds(f.run('--dry-run')); assert.deepEqual(fs.readdirSync(f.home), before);
  assert.equal(fs.existsSync(path.join(f.project, 'colophon')), false);
});
test('installs, updates, audits and rolls back the native command while preserving local state', t => {
  const f = fixture(t); fs.mkdirSync(f.scripts, {recursive: true});
  fs.writeFileSync(f.target, '#!/bin/sh\necho synthetic previous Python launcher\n'); fs.chmodSync(f.target, 0o755);
  fs.writeFileSync(path.join(f.scripts, 'synthetic-local-state'), 'synthetic keep');
  succeeds(f.run()); succeeds(f.run('--audit'));
  const first = fs.readFileSync(f.target), firstReceipt = fs.readFileSync(f.receipt);
  assert.equal(fs.statSync(f.target).mode & 0o7777, 0o755);
  assert.equal(fs.statSync(f.receipt).mode & 0o7777, 0o600);
  f.release('second'); succeeds(f.run()); succeeds(f.run('--audit'));
  assert.notDeepEqual(fs.readFileSync(f.target), first);
  const backups = path.join(f.home, '.utilities-deploy-backups/colophon-native');
  const updateBackup = fs.readdirSync(backups).map(n => path.join(backups, n)).find(p => fs.existsSync(path.join(p, 'receipt.json')));
  assert.ok(updateBackup); assert.equal(fs.statSync(updateBackup).mode & 0o7777, 0o700);
  succeeds(f.run('--rollback', updateBackup));
  assert.deepEqual(fs.readFileSync(f.target), first); assert.deepEqual(fs.readFileSync(f.receipt), firstReceipt);
  assert.equal(f.run('--audit').status, 1, 'rolled-back binary is older than current source');
  assert.equal(fs.readFileSync(path.join(f.scripts, 'synthetic-local-state'), 'utf8'), 'synthetic keep');
});
test('failed installed activation restores the previous binary and receipt', t => {
  const f = fixture(t); succeeds(f.run());
  const bytes = fs.readFileSync(f.target), receipt = fs.readFileSync(f.receipt);
  f.release('broken', true); const result = f.run();
  assert.equal(result.status, 1); assert.match(result.stderr, /activation|version/);
  assert.deepEqual(fs.readFileSync(f.target), bytes); assert.deepEqual(fs.readFileSync(f.receipt), receipt);
});
test('read-only audit fails for source, binary, modes or receipt drift', t => {
  const f = fixture(t); succeeds(f.run());
  const receipt = fs.readFileSync(f.receipt), binary = fs.readFileSync(f.target);
  const auditSnapshot = fs.readdirSync(f.scripts); succeeds(f.run('--audit'));
  assert.deepEqual(fs.readdirSync(f.scripts), auditSnapshot); assert.deepEqual(fs.readFileSync(f.receipt), receipt);
  fs.appendFileSync(f.target, 'synthetic corruption'); assert.equal(f.run('--audit').status, 1);
  fs.writeFileSync(f.target, binary); fs.chmodSync(f.target, 0o755);
  fs.chmodSync(f.target, 0o4755); assert.equal(f.run('--audit').status, 1); fs.chmodSync(f.target, 0o755);
  fs.chmodSync(f.receipt, 0o644); assert.equal(f.run('--audit').status, 1); fs.chmodSync(f.receipt, 0o600);
  fs.writeFileSync(f.receipt, '{}'); assert.equal(f.run('--audit').status, 1); fs.writeFileSync(f.receipt, receipt);
  fs.appendFileSync(path.join(f.project, 'src/main.c'), '// synthetic drift'); assert.equal(f.run('--audit').status, 1);
});
test('refuses unstaged, missing, unsupported input and linked or repository destinations', t => {
  const f = fixture(t);
  fs.appendFileSync(path.join(f.project, 'src/main.c'), '// unstaged');
  const unstaged = f.run(); assert.equal(unstaged.status, 1); assert.match(unstaged.stderr, /Native working bytes differ from Git index/);
  f.git('checkout', '--', 'colophon/src/main.c');
  fs.unlinkSync(path.join(f.project, 'assets/MANIFEST')); assert.equal(f.run().status, 1);
  f.git('checkout', '--', 'colophon/assets/MANIFEST');
  fs.mkdirSync(f.scripts, {recursive: true}); const protectedFile = path.join(f.home, 'synthetic protected'); fs.writeFileSync(protectedFile, 'keep');
  fs.symlinkSync(protectedFile, f.target); assert.equal(f.run().status, 1);
  assert.equal(fs.readFileSync(protectedFile, 'utf8'), 'keep');
  fs.unlinkSync(f.target); assert.equal(f.run('--scripts-dir', f.repo).status, 1);
  f.git('rm', '--cached', 'colophon/src/main.c'); assert.equal(f.run().status, 1);
});
test('invalid rollback cannot remove or partially replace the installed command', t => {
  const f = fixture(t); succeeds(f.run()); const bytes = fs.readFileSync(f.target), receipt = fs.readFileSync(f.receipt);
  assert.equal(f.run('--rollback', path.join(f.base, 'missing backup')).status, 1);
  assert.deepEqual(fs.readFileSync(f.target), bytes); assert.deepEqual(fs.readFileSync(f.receipt), receipt);
});
test('canonical dry-run and audit preserve the complete source and private deployment tree', t => {
  const f = fixture(t); succeeds(f.run());
  fs.writeFileSync(path.join(f.scripts, 'synthetic-local-state'), 'synthetic keep');
  fs.writeFileSync(path.join(f.project, 'colophon'), 'synthetic stale working binary');
  const source = snapshot(f.repo), privateState = snapshot(f.home);
  succeeds(f.run('--dry-run')); const audit = f.run('--audit'); succeeds(audit);
  assert.equal(audit.stdout, 'OK: colophon native deployment\n'); assert.equal(Buffer.byteLength(audit.stdout), 31);
  assert.equal(audit.stderr, '');
  assert.deepEqual(snapshot(f.repo), source); assert.deepEqual(snapshot(f.home), privateState);
});
test('actual installer rejects legacy-only and untracked canonical inputs without writing', t => {
  const legacy = fixture(t, 'colophon-native');
  const before = snapshot(legacy.base);
  for (const option of [[], ['--dry-run'], ['--audit']]) {
    const result = legacy.run(...option);
    assert.equal(result.status, 1); assert.match(result.stderr, /Required native build input missing: Makefile/);
  }
  assert.deepEqual(snapshot(legacy.base), before);
  const f = fixture(t); f.git('rm', '--cached', 'colophon/assets/MANIFEST');
  const result = f.run('--dry-run');
  assert.equal(result.status, 1); assert.match(result.stderr, /Required native build input missing: assets\/MANIFEST/);
});
test('pre-cutover receipt drifts after relocation; redeploy and rollback preserve compatible private state', t => {
  const f = fixture(t, 'colophon-native'), old = preCutoverInstaller(f);
  fs.mkdirSync(f.scripts, {recursive: true});
  const launcher = Buffer.from('#!/bin/sh\necho synthetic previous Python launcher\n');
  fs.writeFileSync(f.target, launcher, {mode: 0o755});
  const installed = f.runWith(old); succeeds(installed); assert.match(installed.stdout, /Native Colophon deployed/); succeeds(f.runWith(old, '--audit'));
  const launcherBackup = installed.stdout.trim().split('rollback backup: ')[1];
  const oldBinary = fs.readFileSync(f.target), oldReceipt = fs.readFileSync(f.receipt);
  f.git('mv', 'colophon-native', 'colophon'); publishFixture(f.repo);
  const drift = f.run('--audit'); assert.equal(drift.status, 1); assert.match(drift.stderr, /Native build source drift/);
  const redeploy = f.run(); succeeds(redeploy); succeeds(f.run('--audit'));
  assert.notDeepEqual(fs.readFileSync(f.receipt), oldReceipt);
  const oldReleaseBackup = redeploy.stdout.trim().split('rollback backup: ')[1];
  const canonicalMain = path.join(f.repo, 'colophon/src/main.c');
  const goodSource = fs.readFileSync(canonicalMain, 'utf8');
  const activeBinary = fs.readFileSync(f.target), activeReceipt = fs.readFileSync(f.receipt);
  fs.writeFileSync(canonicalMain, goodSource.replace('if (0 &&', 'if (1 &&')); f.git('add', 'colophon/src/main.c'); publishFixture(f.repo);
  const failed = f.run(); assert.equal(failed.status, 1); assert.match(failed.stderr, /version|activation/);
  assert.deepEqual(fs.readFileSync(f.target), activeBinary); assert.deepEqual(fs.readFileSync(f.receipt), activeReceipt);
  assert.equal(fs.statSync(f.target).mode & 0o7777, 0o755); assert.equal(fs.statSync(f.receipt).mode & 0o7777, 0o600);
  fs.writeFileSync(canonicalMain, goodSource); f.git('add', 'colophon/src/main.c'); publishFixture(f.repo); succeeds(f.run('--audit'));
  succeeds(f.run('--rollback', oldReleaseBackup));
  assert.deepEqual(fs.readFileSync(f.target), oldBinary); assert.deepEqual(fs.readFileSync(f.receipt), oldReceipt);
  assert.equal(fs.statSync(f.target).mode & 0o7777, 0o755);
  assert.equal(fs.statSync(f.receipt).mode & 0o7777, 0o600);
  assert.match(f.run('--audit').stderr, /Native build source drift/);
  succeeds(f.run('--rollback', launcherBackup));
  assert.deepEqual(fs.readFileSync(f.target), launcher); assert.equal(fs.existsSync(f.receipt), false);
  assert.equal(fs.statSync(f.target).mode & 0o7777, 0o755);
});

test('forward deployment prunes older backups while rollback and dry run preserve them', t => {
  const f = fixture(t); succeeds(f.run());
  const root = path.join(f.home, '.utilities-deploy-backups', 'colophon-native');
  for (const name of ['copy-old-a','copy-old-b','copy-old-c']) { const dir=path.join(root,name); fs.mkdirSync(dir); fs.writeFileSync(path.join(dir,'payload'),'invented'); fs.utimesSync(dir,1,1); }
  f.release('next'); succeeds(f.run('--dry-run'));
  const beforeFailure=fs.readdirSync(root).sort();
  fs.appendFileSync(path.join(f.project,'Makefile'),'\\n# invented unstaged change\\n');
  assert.equal(f.run().status,1); f.git('checkout','--','.');
  assert.deepEqual(fs.readdirSync(root).sort(),beforeFailure);
  for (const name of ['copy-old-a','copy-old-b','copy-old-c']) assert.equal(fs.readFileSync(path.join(root,name,'payload'),'utf8'),'invented');
  const result=f.run(); succeeds(result); const saved=/rollback backup: (.+)/.exec(result.stdout)[1];
  const names=fs.readdirSync(root); assert.equal(names.length,2); assert.ok(names.includes(path.basename(saved)));
  for (const name of ['copy-old-a','copy-old-b','copy-old-c']) {const dir=path.join(root,name);if(!fs.existsSync(dir)){fs.mkdirSync(dir);fs.writeFileSync(path.join(dir,'payload'),'invented');}}
  const before=fs.readdirSync(root).sort(); succeeds(f.run('--rollback',saved));
  for(const name of before) assert.ok(fs.existsSync(path.join(root,name)),name);
});
test('rerunning a current release preserves its rollback backup', t => {
  const f = fixture(t);
  succeeds(f.run());
  f.release('second'); succeeds(f.run());
  const backups = path.join(f.home, '.utilities-deploy-backups/colophon-native');
  const before = snapshot(backups);
  succeeds(f.run());
  assert.deepEqual(snapshot(backups), before);
});
test('forward deployment requires main while rollback remains available on another branch', t => {
  const f=fixture(t); f.git('branch','-M','main'); succeeds(f.run());
  f.release('second'); const deployed=f.run(); succeeds(deployed);
  const saved=/rollback backup: (.+)/.exec(deployed.stdout)[1];
  f.git('checkout','-b','synthetic-other');
  const result=f.run(); assert.equal(result.status,1); assert.match(result.stderr,/require main/);
  succeeds(f.run('--rollback',saved));
});
test('failed rollback restores the displaced release and reports its recovery backup', t => {
  const f=fixture(t); succeeds(f.run()); f.release('second'); const result=f.run(); succeeds(result);
  const saved=/rollback backup: (.+)/.exec(result.stdout)[1], before=fs.readFileSync(f.target), receipt=fs.readFileSync(f.receipt);
  const hook=path.join(f.base,'synthetic-failure.cjs');
  fs.writeFileSync(hook,`const fs=require('node:fs');const rename=fs.renameSync;let once=false;fs.renameSync=(a,b)=>{const result=rename(a,b);if(!once&&b===${JSON.stringify(fs.realpathSync(f.receipt))}){once=true;throw Error('synthetic rollback failure');}return result;};`);
  const prior=process.env.NODE_OPTIONS; process.env.NODE_OPTIONS='--require='+JSON.stringify(hook);
  try {const failed=f.run('--rollback',saved); assert.equal(failed.status,1); assert.match(failed.stderr,/synthetic rollback failure/); assert.match(failed.stdout,/Recovery backup:/);}
  finally {if(prior===undefined)delete process.env.NODE_OPTIONS;else process.env.NODE_OPTIONS=prior;}
  assert.deepEqual(fs.readFileSync(f.target),before); assert.deepEqual(fs.readFileSync(f.receipt),receipt);
});
test('SIGTERM during build removes scratch and leaves the installation untouched',async t=>{
 const f=fixture(t), bin=path.join(f.base,'bin'), marker=path.join(f.base,'ready'); fs.mkdirSync(bin);
 fs.writeFileSync(path.join(bin,'make'),'#!/bin/sh\nprintf ready > "$SYNTHETIC_BUILD_READY"\nsleep 1\nexec /usr/bin/make "$@"\n',{mode:0o755});
 const child=spawn(process.execPath,[fs.realpathSync(path.join(f.repo,'tools',path.basename(script))),'--repo',f.repo,'--scripts-dir',f.scripts],{env:{...process.env,HOME:f.home,TMPDIR:f.base,PATH:bin+':'+process.env.PATH,SYNTHETIC_BUILD_READY:marker},stdio:['ignore','pipe','pipe']});
 const exited=new Promise(resolve=>child.once('exit',(...args)=>resolve(args)));
 for(let i=0;i<100&&!fs.existsSync(marker);i++)await new Promise(resolve=>setTimeout(resolve,20));
 assert.ok(fs.existsSync(marker),'build did not start');child.kill('SIGTERM');
 const [code,signal]=await exited;assert.ok(code!==0||signal);assert.equal(fs.existsSync(f.target),false);
 assert.equal(fs.readdirSync(f.base).some(n=>n.startsWith('colophon-native-build-')),false);
});

test('colophon permits offline preview but refuses offline publication', t => {
  assertOfflineRefusal(fixture(t));
});
