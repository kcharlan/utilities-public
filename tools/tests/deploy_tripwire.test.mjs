import {prepareOrigin, publishFixture, pushFixture} from './pushed-fixture.mjs';
// Port: deploy_telltale.test.mjs; Tripwire identity and activation, without font or collector fixtures.
// Added: the required app icon input, following Telltale's required font inputs.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync,execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {buildInput,sourceInventory,contract,requiredInputs} from '../deploy_tripwire.mjs';
import {appTreeHash} from '../deploy_brew_version.mjs';
import {fakeDarwinTemp,releaseTempMakefile,assertReleaseTempHygiene} from './release-temp-fixture.mjs';
const script=fileURLToPath(new URL('../deploy_tripwire.mjs',import.meta.url));
const repoRoot=fileURLToPath(new URL('../../',import.meta.url));
const plist=fs.readFileSync(path.join(repoRoot,'tripwire/Resources/Info.plist'));
const release=Object.fromEntries([...fs.readFileSync(path.join(repoRoot,'tripwire/Sources/TripwireCore/Release.swift'),'utf8').matchAll(/static let (\w+) = "([^"]+)"/g)].map(m=>[m[1],m[2]]));
const fingerprint='A'.repeat(40);
const icon='Resources/AppIcon.icns';
function fixture(t) {
  const base=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'synthetic-tripwire-deploy-')));
  t.after(()=>fs.rmSync(base,{recursive:true,force:true}));
  const repo=path.join(base,'invented repo'),home=path.join(base,'invented home'),project=path.join(repo,'tripwire'),apps=path.join(home,'apps'),scripts=path.join(home,'Library/Scripts'),bin=path.join(base,'bin');
  for(const p of [project,apps,scripts,bin])fs.mkdirSync(p,{recursive:true});
  const darwin=fakeDarwinTemp(base,bin);
  const write=(name,bytes,mode=0o644)=>{const file=path.join(project,name);fs.mkdirSync(path.dirname(file),{recursive:true});fs.writeFileSync(file,bytes,{mode});fs.chmodSync(file,mode);};
  fs.mkdirSync(path.join(repo,'tools'));
  for(const name of ['deploy_tripwire.mjs','deployment_files.mjs','deploy_brew_version.mjs','transaction.mjs','macos_app_deployment.mjs','check_no_temp_leaks.sh'])fs.copyFileSync(path.join(repoRoot,'tools',name),path.join(repo,'tools',name));
  for(const name of ['install.sh','resolve_signing_identity.sh'])write('tools/'+name,fs.readFileSync(path.join(repoRoot,'tripwire/tools',name)),0o755);
  write('Package.swift','// conspicuously synthetic package\n');write('Resources/Info.plist',plist);write(icon,'conspicuously synthetic AppIcon.icns\n');
  write('Makefile',`release:\n\tmkdir -p 'build/release/Tripwire.app/Contents/MacOS' 'build/release/Tripwire.app/Contents/Resources'\n\tclang -mmacosx-version-min=27.0 Sources/main.c -o 'build/release/Tripwire.app/Contents/MacOS/Tripwire'\n\tcp Resources/Info.plist 'build/release/Tripwire.app/Contents/Info.plist'\n\tcp -p Resources/AppIcon.icns 'build/release/Tripwire.app/Contents/Resources/AppIcon.icns'\n`);
  const git=(...args)=>execFileSync('git',['-C',repo,...args],{stdio:'pipe'});
  prepareOrigin(repo);git('config','user.name','Synthetic Test');git('config','user.email','synthetic@example.invalid');
  const release=label=>{write('Sources/main.c',`#include <stdio.h>\nint main(void){puts("synthetic ${label} must never execute");return 91;}\n`);git('add','.');git('commit','-qm','Synthetic '+label);pushFixture(repo);};
  release('first');
  fs.writeFileSync(path.join(bin,'security'),`#!/bin/bash\n[ "\${SYNTHETIC_MISSING:-0}" = 0 ] || exit 0\necho ' Matching identities'\necho ' 1) ${fingerprint} "CodexBar Local"'\nif [ "\${SYNTHETIC_AMBIGUOUS:-0}" = 1 ]; then echo ' 2) ${'B'.repeat(40)} "CodexBar Local"'; fi\n`,{mode:0o755});
  fs.writeFileSync(path.join(bin,'codesign'),`#!/bin/bash\n[ "$#" = 5 ] && [ "$1" = --verify ] && [ "$2" = --strict ] && [ "$3" = -R ] && [ "$4" = '=identifier "local.utilities.tripwire" and certificate leaf = H"${fingerprint}"' ] || exit 94\n[ ! -e "\${!#}/synthetic-reject" ] || exit 95\n`,{mode:0o755});
  fs.writeFileSync(path.join(bin,'pgrep'),'#!/bin/sh\nexit 1\n',{mode:0o755});
  const launchctlCalls=path.join(base,'launchctl-called');
  fs.writeFileSync(path.join(bin,'launchctl'),`#!/bin/sh\necho "$@" >> ${JSON.stringify(launchctlCalls)}\nexit 97\n`,{mode:0o755});
  const env={...process.env,HOME:home,TMPDIR:base,PATH:bin+':'+process.env.PATH};
  const run=(...args)=>spawnSync(process.execPath,[path.join(repo,'tools/deploy_tripwire.mjs'),'--repo',repo,'--apps-dir',apps,'--scripts-dir',scripts,...args],{env,encoding:'utf8'});
  return {base,repo,home,project,apps,scripts,bin,darwin,write,git,release,env,run,launchctlCalls,app:path.join(apps,'Tripwire.app'),receipt:path.join(scripts,'.tripwire-native.json')};
}
function ok(result){assert.equal(result.status,0,result.stdout+result.stderr);return result;}
const backup=result=>/rollback backup: (.+)/.exec(result.stdout)[1];
function state(f){return [fs.existsSync(f.app)?appTreeHash(f.app):null,fs.existsSync(f.receipt)?fs.readFileSync(f.receipt,'utf8'):null];}
function tree(dir){return fs.readdirSync(dir,{withFileTypes:true}).sort((a,b)=>a.name.localeCompare(b.name)).map(e=>[e.name,fs.lstatSync(path.join(dir,e.name)).mode,e.isDirectory()?tree(path.join(dir,e.name)):fs.readFileSync(path.join(dir,e.name)).toString('base64')]);}

test('deploy contract restates TripwireRelease and the tracked Info.plist',()=>{
  const info=JSON.parse(execFileSync('/usr/bin/plutil',['-convert','json','-o','-','--','-'],{input:plist,encoding:'utf8'}));
  assert.equal(contract.CFBundleIdentifier,release.bundleIdentifier);
  assert.equal(contract.CFBundleName,release.displayName);assert.equal(contract.CFBundleDisplayName,release.displayName);
  assert.equal(info.CFBundleShortVersionString,release.version);
  for(const [key,value] of Object.entries(contract)) assert.equal(info[key],value,key);
});

test('app source inventory includes maintained installer/signing, icon and build inputs',()=>{
  for(const name of ['Package.swift','Makefile','Sources/a.swift','Tests/a.sh','Resources/Info.plist',icon,'tools/install.sh','tools/resolve_signing_identity.sh']) assert.equal(buildInput('tripwire/'+name),true,name);
  assert.equal(buildInput('tools/check_no_temp_leaks.sh'),true);
  for(const name of ['tools/macos_app_deployment.mjs','tools/deployment_files.mjs','tools/deploy_brew_version.mjs','tools/deploy_tripwire.mjs']) assert.equal(buildInput(name),false,name);
  for(const name of ['README.md','docs/tripwire_design_spec.md','.gitignore','.build/a','build/release/a']) assert.equal(buildInput('tripwire/'+name),false,name);
  assert.ok(requiredInputs.includes('tripwire/'+icon));
});

test('first install, update, current, rebuild and independent rollback preserve receipts and held readers',t=>{
  const f=fixture(t);const empty=backup(ok(f.run()));const first=state(f);
  const r=JSON.parse(first[1]);assert.equal(r.sourceHash,sourceInventory(f.repo).sourceHash);assert.equal(r.appTreeHash,first[0]);assert.equal(r.signingIdentity,fingerprint);assert.equal(r.version,release.version);assert.equal(fs.statSync(f.receipt).mode&0o7777,0o600);
  ok(f.run('--audit'));const before=tree(f.home);assert.match(ok(f.run()).stdout,/already current/);assert.deepEqual(tree(f.home),before);
  const exe=path.join(f.app,'Contents/MacOS/Tripwire'),reader=fs.openSync(exe,'r'),old=fs.readFileSync(reader);fs.closeSync(reader);
  const held=fs.openSync(exe,'r');f.release('second');const saved=backup(ok(f.run()));assert.notDeepEqual(state(f),first);assert.deepEqual(fs.readFileSync(held),old);fs.closeSync(held);
  const second=state(f);ok(f.run('--rollback',saved));assert.deepEqual(state(f),first);assert.notDeepEqual(state(f),second);
  ok(f.run('--rollback',empty));assert.deepEqual(state(f),[null,null]);
  ok(f.run());assert.match(ok(f.run('--rebuild')).stdout,/rollback backup:/);
  assert.equal(fs.existsSync(path.join(f.scripts,'Tripwire')),false);
  assert.equal(fs.existsSync(f.launchctlCalls),false,'the deploy tool must never call launchctl');
});

test('dry run and audit do not compile, query identities or change any source/deployment state',t=>{
  const f=fixture(t);ok(f.run());
  for(const name of ['security','make','codesign'])fs.writeFileSync(path.join(f.bin,name),'#!/bin/sh\necho synthetic forbidden mutation >&2\nexit 99\n',{mode:0o755});
  const before=tree(f.base);ok(f.run('--dry-run'));ok(f.run('--audit'));assert.deepEqual(tree(f.base),before);
});

test('source and app/receipt byte and mode drift fail audit',t=>{
  const f=fixture(t);ok(f.run());
  for(const file of [path.join(f.project,'Sources/main.c'),path.join(f.project,icon),path.join(f.project,'tools/install.sh'),path.join(f.app,'Contents/MacOS/Tripwire'),path.join(f.app,'Contents/Resources/AppIcon.icns'),f.receipt]){
    const bytes=fs.readFileSync(file),mode=fs.statSync(file).mode&0o7777;
    fs.appendFileSync(file,'synthetic drift');assert.equal(f.run('--audit').status,1,file);fs.writeFileSync(file,bytes);
    fs.chmodSync(file,0o600);if(mode!==0o600)assert.equal(f.run('--audit').status,1,file);fs.chmodSync(file,mode);ok(f.run('--audit'));
  }
  fs.chmodSync(f.app,0o700);assert.equal(f.run('--audit').status,1);
});

for(const kind of ['missing','ambiguous'])test(`${kind} signing identity fails before compile or deployment mutation`,t=>{
  const f=fixture(t);f.env['SYNTHETIC_'+kind.toUpperCase()]=1;const before=tree(f.base);const r=f.run();assert.equal(r.status,1);assert.match(r.stderr,/Signing identity missing or ambiguous/);assert.deepEqual(tree(f.base),before);
});

test('opposite activation is rejected before backup and installer invocation',t=>{
  const f=fixture(t);ok(f.run());
  const marker=path.join(f.base,'installer-called');f.env.SYNTHETIC_INSTALL_MARKER=marker;
  const installer=fs.readFileSync(path.join(f.project,'tools/install.sh'),'utf8');
  f.write('tools/install.sh',installer.replace('set -euo pipefail\n','set -euo pipefail\nprintf called > "$SYNTHETIC_INSTALL_MARKER"\n'),0o755);
  const make=fs.readFileSync(path.join(f.project,'Makefile'),'utf8');
  f.write('Makefile',make+"\t/usr/libexec/PlistBuddy -c 'Set :LSUIElement true' 'build/release/Tripwire.app/Contents/Info.plist'\n");f.git('add','.');publishFixture(f.repo);
  const backups=path.join(f.home,'.utilities-deploy-backups','tripwire'),before=tree(backups), prior=state(f);
  const result=f.run('--rebuild');assert.equal(result.status,1);assert.match(result.stderr,/App Info\.plist contract mismatch: LSUIElement/);
  assert.deepEqual(tree(backups),before);assert.deepEqual(state(f),prior);assert.equal(fs.existsSync(marker),false);
});

test('rejects wrong new version, runtime, name, identity and signature before activation',t=>{
  const f=fixture(t);ok(f.run());const before=state(f);
  for(const [key,value] of [['CFBundleShortVersionString','0.0.1'],['LSMinimumSystemVersion','14.0'],['CFBundleName','Synthetic Wrong Name'],['CFBundleIdentifier','synthetic.wrong']]){
    const make=fs.readFileSync(path.join(f.project,'Makefile'),'utf8');
    f.write('Makefile',make+`\t/usr/libexec/PlistBuddy -c 'Set :${key} ${value}' 'build/release/Tripwire.app/Contents/Info.plist'\n`);f.git('add','.');publishFixture(f.repo);
    assert.equal(f.run('--rebuild').status,1,key);assert.deepEqual(state(f),before);f.write('Makefile',make);f.git('add','.');publishFixture(f.repo);
  }
  fs.writeFileSync(path.join(f.app,'synthetic-reject'),'synthetic');const bad=state(f);assert.equal(f.run('--rebuild').status,1);assert.deepEqual(state(f),bad);
});

test('missing app rebuilds; rollback and updates preserve runtime directories',t=>{
  const f=fixture(t),runtime=path.join(f.home,'Library');
  for(const [dir,name] of [['Application Support/Tripwire','tripwire.sqlite']]){
    fs.mkdirSync(path.join(runtime,dir),{recursive:true});fs.writeFileSync(path.join(runtime,dir,name),'synthetic keep');
  }
  const kept=()=>['Application Support'].map(dir=>tree(path.join(runtime,dir)));const before=kept();
  ok(f.run());fs.rmSync(f.app,{recursive:true});ok(f.run());ok(f.run('--audit'));assert.deepEqual(kept(),before);
  assert.equal(fs.existsSync(f.launchctlCalls),false,'the deploy tool must never call launchctl');
});

test('untracked, missing, symlink ancestors and staged deletion cannot supply build inputs',t=>{
  for(const mode of ['missing','link','deletion','untracked','icon']){
    const f=fixture(t),source=path.join(f.project,'Sources');
    if(mode==='missing')fs.unlinkSync(path.join(source,'main.c'));
    if(mode==='link'){fs.renameSync(source,source+'-saved');fs.symlinkSync(source+'-saved',source);}
    if(mode==='deletion')f.git('rm','--cached','tripwire/Sources/main.c');
    if(mode==='untracked')fs.appendFileSync(path.join(source,'main.c'),'// unstaged');
    if(mode==='icon')f.git('rm','--cached','tripwire/'+icon);
    const result=f.run();assert.equal(result.status,1,mode+result.stdout+result.stderr);
    if(mode==='icon')assert.match(result.stderr,/Required app build input missing: tripwire\/Resources\/AppIcon\.icns/);
  }
});

for(const first of [false,true])test(`receipt publication failure restores ${first?'absent':'prior'} app and receipt`,t=>{
  const f=fixture(t);if(!first)ok(f.run());const before=state(f);f.release('receipt-failure');
  const hook=path.join(f.base,'synthetic-hook.cjs');fs.writeFileSync(hook,`const fs=require('node:fs');const rename=fs.renameSync;let failed=false;fs.renameSync=(a,b)=>{const r=rename(a,b);if(!failed&&b===${JSON.stringify(f.receipt)}){failed=true;throw Error('synthetic receipt failure');}return r;};`);f.env.NODE_OPTIONS='--require='+JSON.stringify(hook);
  const r=f.run();assert.equal(r.status,1);assert.match(r.stderr,/synthetic receipt failure/);assert.deepEqual(state(f),before);
});

test('failed activated signature restores prior bundle and receipt; upgrades permit old versions',t=>{
  const f=fixture(t);ok(f.run());const before=state(f);f.release('activation-failure');
  const mv=path.join(f.bin,'mv');fs.writeFileSync(mv,`#!/bin/bash\n/bin/mv "$@" || exit\nif [[ "$1" = *'.tripwire-stage-'*'/Tripwire.app' && "\${!#}" = ${JSON.stringify(f.app)} && -e "$SYNTHETIC_FAIL_ONCE" ]]; then rm "$SYNTHETIC_FAIL_ONCE"; touch "\${!#}/synthetic-reject"; fi\n`,{mode:0o755});
  f.env.SYNTHETIC_FAIL_ONCE=path.join(f.base,'fail-once');fs.writeFileSync(f.env.SYNTHETIC_FAIL_ONCE,'synthetic');assert.equal(f.run().status,1);assert.deepEqual(state(f),before);
  execFileSync('/usr/libexec/PlistBuddy',['-c','Set :CFBundleShortVersionString 0.0.1',path.join(f.app,'Contents/Info.plist')]);
  ok(f.run());ok(f.run('--audit'));
});

test('cleanup failure restores prior deployment and retains verified backups',t=>{
  const f=fixture(t);ok(f.run());const before=state(f);f.release('cleanup-failure');const hook=path.join(f.base,'synthetic-cleanup.cjs');
  const old=path.join(f.home,'.utilities-deploy-backups','tripwire','copy-old');fs.mkdirSync(old);fs.writeFileSync(path.join(old,'payload'),'invented');fs.utimesSync(old,1,1);
  fs.writeFileSync(hook,`const fs=require('node:fs'),path=require('node:path');const rm=fs.rmSync;let failed=false;fs.rmSync=(p,...args)=>{if(!failed&&path.basename(p).startsWith('tripwire-build-')){failed=true;throw Error('synthetic cleanup failure');}return rm(p,...args);};`);f.env.NODE_OPTIONS='--require='+JSON.stringify(hook);
  const r=f.run();assert.equal(r.status,1);assert.match(r.stderr,/cleanup failure/);assert.deepEqual(state(f),before);const saved=/Recovery backup: (.+)/.exec(r.stdout)[1];assert.equal(appTreeHash(path.join(saved,'Tripwire.app')),before[0]);
  assert.equal(fs.readFileSync(path.join(old,'payload'),'utf8'),'invented');
});

test('rollback receipt failure restores displaced release and retained backup is independent',t=>{
  const f=fixture(t);ok(f.run());f.release('second');const saved=backup(ok(f.run())),before=state(f),savedHash=appTreeHash(path.join(saved,'Tripwire.app'));
  const hook=path.join(f.base,'synthetic-rollback.cjs');fs.writeFileSync(hook,`const fs=require('node:fs');const rename=fs.renameSync;let once=false;fs.renameSync=(a,b)=>{const r=rename(a,b);if(!once&&b===${JSON.stringify(f.receipt)}){once=true;throw Error('synthetic rollback receipt failure');}return r;};`);f.env.NODE_OPTIONS='--require='+JSON.stringify(hook);
  const r=f.run('--rollback',saved);assert.equal(r.status,1);assert.match(r.stderr,/synthetic rollback receipt failure/);assert.deepEqual(state(f),before);assert.equal(appTreeHash(path.join(saved,'Tripwire.app')),savedHash);
  delete f.env.NODE_OPTIONS;fs.appendFileSync(path.join(saved,'Tripwire.app/Contents/MacOS/Tripwire'),'synthetic corrupt saved bytes');const result=f.run('--rollback',saved);assert.equal(result.status,1);assert.match(result.stderr,/Backup app hash mismatch/);assert.deepEqual(state(f),before);
});

test('rejects executable runtime drift even when plist claims the current runtime',t=>{
  const f=fixture(t),make=fs.readFileSync(path.join(f.project,'Makefile'),'utf8');f.write('Makefile',make.replace('-mmacosx-version-min=27.0','-mmacosx-version-min=14.0'));f.git('add','.');publishFixture(f.repo);const r=f.run();assert.equal(r.status,1);assert.match(r.stderr,/minimum runtime/);assert.deepEqual(state(f),[null,null]);
});

test('failed activation on first install preserves absence and no receipt',t=>{
  const f=fixture(t);fs.writeFileSync(path.join(f.bin,'mv'),`#!/bin/bash\n/bin/mv "$@" || exit\nif [[ "$1" = *'.tripwire-stage-'*'/Tripwire.app' && "\${!#}" = ${JSON.stringify(f.app)} ]]; then touch "\${!#}/synthetic-reject"; fi\n`,{mode:0o755});const r=f.run();assert.equal(r.status,1);assert.deepEqual(state(f),[null,null]);
});

test('private scratch retains the exact indexed input modes under a restrictive umask',t=>{
  const f=fixture(t),make=fs.readFileSync(path.join(f.project,'Makefile'),'utf8');
  f.write('Makefile',make.replace('release:\n',()=>"release:\n\ttest \"$$(stat -f %Lp Resources/Info.plist)\" = 644\n\ttest \"$$(stat -f %Lp tools/install.sh)\" = 755\n"));f.git('add','.');publishFixture(f.repo);
  const hook=path.join(f.base,'synthetic-umask.cjs');fs.writeFileSync(hook,'process.umask(0o077);\n');f.env.NODE_OPTIONS='--require='+JSON.stringify(hook);
  ok(f.run());ok(f.run('--audit'));
});

test('canonical make install delegates to the root CLI without a separate release build or launchd',()=>{
  const output=execFileSync('make',['-s','-n','-C',fileURLToPath(new URL('../../tripwire',import.meta.url)),'install'],{encoding:'utf8'});
  assert.deepEqual(output.split('\n').map(line=>line.trim()).filter(Boolean),['node ../tools/deploy_tripwire.mjs']);
  for(const file of ['../../tripwire/Makefile','../../tripwire/tools/install.sh','../deploy_tripwire.mjs']) assert.doesNotMatch(fs.readFileSync(new URL(file,import.meta.url),'utf8'),/\blaunchctl\b/,file);
});

for(const fail of [false,true]) test(`a ${fail?'failed':'successful'} release build gets a TMPDIR inside the removed scratch and leaves no temporary entries in TMPDIR or the Darwin user temp dir`,t=>{
  const f=fixture(t);
  assertReleaseTempHygiene({...f,run:fail=>{f.write('Makefile',releaseTempMakefile(fs.readFileSync(path.join(f.project,'Makefile'),'utf8'),fail));f.git('add','.');publishFixture(f.repo);return f.run();}},'tripwire-build-',fail);
  assert.deepEqual(fs.readdirSync(f.base).filter(name=>/tripwire/i.test(name)),[]);
});

test('forward deployment prunes older backups while rollback and dry run preserve them', t => {
  const f = fixture(t); ok(f.run());
  const root = path.join(f.home, '.utilities-deploy-backups', 'tripwire');
  for (const name of ['copy-old-a','copy-old-b','copy-old-c']) { const dir=path.join(root,name); fs.mkdirSync(dir); fs.writeFileSync(path.join(dir,'payload'),'invented'); fs.utimesSync(dir,1,1); }
  f.release('next'); ok(f.run('--dry-run'));
  const beforeFailure=fs.readdirSync(root).sort();
  fs.appendFileSync(path.join(f.project,'Makefile'),'\\n# invented unstaged change\\n');
  assert.equal(f.run().status,1); f.git('checkout','--','.');
  assert.deepEqual(fs.readdirSync(root).sort(),beforeFailure);
  for (const name of ['copy-old-a','copy-old-b','copy-old-c']) assert.equal(fs.readFileSync(path.join(root,name,'payload'),'utf8'),'invented');
  const result=f.run(); ok(result); const saved=/rollback backup: (.+)/.exec(result.stdout)[1];
  const names=fs.readdirSync(root); assert.equal(names.length,2); assert.ok(names.includes(path.basename(saved)));
  for (const name of ['copy-old-a','copy-old-b','copy-old-c']) {const dir=path.join(root,name);if(!fs.existsSync(dir)){fs.mkdirSync(dir);fs.writeFileSync(path.join(dir,'payload'),'invented');}}
  const before=fs.readdirSync(root).sort(); ok(f.run('--rollback',saved));
  for(const name of before) assert.ok(fs.existsSync(path.join(root,name)),name);
});
test('rollback restores a verified backup despite dirty build inputs', t => {
  const f=fixture(t); ok(f.run()); const first=state(f);
  f.release('second'); const saved=backup(ok(f.run()));
  fs.appendFileSync(path.join(f.project,'Sources/main.c'),'// dirty input\n');
  fs.writeFileSync(path.join(f.project,'tools/resolve_signing_identity.sh'),'#!/bin/sh\nexit 91\n');
  ok(f.run('--rollback',saved)); assert.deepEqual(state(f),first);
});
test('forward deployment refuses a non-main branch before touching destinations', t => {
  const f=fixture(t); f.git('checkout','-b','synthetic-other');
  const before=tree(f.home), result=f.run(); assert.equal(result.status,1); assert.match(result.stderr,/require main/); assert.deepEqual(tree(f.home),before);
});
test('committed deployer helper changes keep the receipt current', t => {
  const f=fixture(t); ok(f.run());
  for(const name of ['macos_app_deployment.mjs','deployment_files.mjs','transaction.mjs']) fs.appendFileSync(path.join(f.repo,'tools',name),'\n// synthetic helper edit\n');
  f.git('commit','-qam','Synthetic helper edit');
  assert.equal(sourceInventory(f.repo).sourceHash,JSON.parse(fs.readFileSync(f.receipt,'utf8')).sourceHash);
  assert.match(ok(f.run('--audit')).stdout,/OK: .* native deployment/);
});
test('committed temp-leak checker changes drift the receipt', t => {
  const f=fixture(t); ok(f.run());
  fs.appendFileSync(path.join(f.repo,'tools/check_no_temp_leaks.sh'),'\n# synthetic edit\n');
  f.git('commit','-qam','Synthetic checker edit');
  const result=f.run('--audit'); assert.equal(result.status,1); assert.match(result.stderr,/App source drift; redeploy with node tools\/deploy_tripwire\.mjs/);
});
test('rollback replaces a damaged installed app with the verified backup',t=>{
 const f=fixture(t);ok(f.run());const first=state(f);f.release('second');const saved=backup(ok(f.run()));
 fs.writeFileSync(path.join(f.app,'synthetic-reject'),'synthetic damage');
 ok(f.run('--rollback',saved));assert.deepEqual(state(f),first);
});

test('Tripwire refuses unpublished source before building or changing a working app', t => {
  const f=fixture(t);
  ok(f.run());
  const before=tree(f.home);
  const reject=pattern=>{
    const result=f.run('--rebuild');
    assert.notEqual(result.status,0);
    assert.match(result.stderr,pattern);
    assert.deepEqual(tree(f.home),before);
  };
  f.write('Sources/main.c','int main(void){return 0;}\n');
  f.git('add','tripwire/Sources/main.c');
  reject(/committed main/);
  f.git('commit','-qm','Local edit');
  reject(/origin\/main/);
  pushFixture(f.repo);
  fs.appendFileSync(path.join(f.repo,'tools/macos_app_deployment.mjs'),'\n// dirty helper\n');
  reject(/macos_app_deployment/);
  f.git('restore','tools/macos_app_deployment.mjs');
  f.write('README.md','unrelated guide');
  f.git('add','tripwire/README.md');
  ok(f.run());
  ok(f.run('--audit'));
});
