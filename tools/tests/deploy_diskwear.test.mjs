import {assertOfflineRefusal, prepareOrigin, pushFixture} from './pushed-fixture.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {execFileSync,spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {buildInput,sourceInventory} from '../deploy_diskwear.mjs';
import {appTreeHash} from '../deploy_brew_version.mjs';
import {fakeDarwinTemp} from './release-temp-fixture.mjs';

const script=fileURLToPath(new URL('../deploy_diskwear.mjs',import.meta.url));
const root=path.resolve(path.dirname(script),'..');
const fingerprint='A'.repeat(40);
function fixture(t) {
  const base=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'synthetic-pair-')));
  t.after(()=>fs.rmSync(base,{recursive:true,force:true}));
  const repo=path.join(base,'invented repo'),home=path.join(base,'invented home'),bin=path.join(base,'bin');
  const scripts=path.join(home,'Library/Scripts'),apps=path.join(home,'Applications'),pair=path.join(apps,'Disk Wear');
  const receipt=path.join(scripts,'.diskwear-native.json'),link=path.join(scripts,'diskwear');
  const write=(file,bytes,mode=0o644)=>{
    fs.mkdirSync(path.dirname(file),{recursive:true});
    fs.writeFileSync(file,bytes); fs.chmodSync(file,mode);
  };
  const input=(name,bytes)=>write(path.join(repo,'diskwear',name),bytes);
  for(const name of ['Package.swift','Packaging/icon.swift','Packaging/package.zsh','Packaging/inventory.zsh',
    'Tests/AppTests/synthetic.swift','Tests/CoreTests/synthetic.swift','Tests/CLITests/synthetic.swift','Tools/LegacyTransfer/ignored.swift'])
    input(name,'// synthetic fixture\n');
  for(const name of ['Packaging/resolve_signing_identity.sh','Resources/Info.plist'])
    input(name,fs.readFileSync(path.join(root,'diskwear',name)));
  const version=execFileSync('/usr/bin/plutil',['-extract','CFBundleShortVersionString','raw','--',path.join(repo,'diskwear/Resources/Info.plist')],{encoding:'utf8'}).trim();
  write(path.join(repo,'tools/check_no_temp_leaks.sh'),'# synthetic helper\n',0o755);
  // Compile a real CLI that can only answer safe help/version queries. Never run the fake app.
  input('Sources/main.c',`#include <stdio.h>
#include <stdlib.h>
#include <libgen.h>
#include <string.h>
int main(int n,char **args){
  char real[4096];
  if(!realpath(args[0],real))return 8;
  if(getenv("BREAK_LINK") && strstr(args[0],"Library/Scripts"))return 9;
  if(n==2 && !strcmp(args[1],"--version"))return puts("${version}")<0;
  if(n==2 && !strcmp(args[1],"--help"))return puts("diskwear open")<0;
  if(n==3 && !strcmp(args[1],"open") && !strcmp(args[2],"--help")){
    char *folder=dirname(real);
    if(!strncmp(folder,"/private/var/",13))folder+=8;
    printf("diskwear open\\nSigned application executable: %s/Disk Wear.app/Contents/MacOS/DiskWearApp\\n",folder);return 0;
  }
  return 99;
}`);
  input('Makefile',`C = build/release/Disk Wear.app/Contents
release:
\ttest ! -e Tools && test -x ../tools/check_no_temp_leaks.sh
\tmkdir -p "$(C)/MacOS" "$(C)/Resources" "$(C)/_CodeSignature"
\tclang -mmacosx-version-min=27.0 Sources/main.c -o build/release/diskwear
\tchmod 755 build/release/diskwear
\tcp -p build/release/diskwear "$(C)/MacOS/DiskWearApp"
\tcp Resources/Info.plist "$(C)/"
\tcp Sources/synthetic.swift "$(C)/Resources/AppIcon.icns"
\techo synthetic > "$(C)/_CodeSignature/CodeResources"
`);
  write(path.join(bin,'security'),`#!/bin/sh
echo ' Matching identities'
echo '  1) ${fingerprint} "CodexBar Local"'
`,0o755);
  write(path.join(bin,'codesign'),`#!/bin/bash
case "$5" in */diskwear) id=cli;; */"Disk Wear.app") id=app;; *) exit 90;; esac
[[ "$1 $2 $3" = "--verify --strict -R" && "$4" = '=identifier "local.diskwear.'"$id"'" and certificate leaf = H"${fingerprint}"' ]] || exit 91
[[ -z "$REJECT_SIGNATURE" ]] || exit 92
`,0o755);
  fakeDarwinTemp(base,bin);
  const git=(...args)=>execFileSync('git',['-C',repo,...args],{stdio:'pipe'});
  prepareOrigin(repo);
  const release=label=>{
    input('Sources/synthetic.swift','// synthetic '+label);
    git('add','.');
    git('-c','user.name=Synthetic','-c','user.email=synthetic@example.invalid','commit','-qm','Invented '+label);pushFixture(repo);
  };
  release('first');
  const env={...process.env,TMPDIR:base.replace(/^\/private\/var\//,'/var/'),HOME:home,PATH:bin+':'+process.env.PATH,SIGN_IDENTITY:'CodexBar Local',
    UTILITIES_APPS_DIR:apps,UTILITIES_SCRIPTS_DIR:scripts};
  const run=(...args)=>spawnSync(process.execPath,[path.join(repo,'tools',path.basename(script)),'--repo',repo,...args],{env,encoding:'utf8'});
  const state=()=>[appTreeHash(pair),fs.readFileSync(receipt,'utf8'),fs.readlinkSync(link),fs.statSync(receipt).mode&0o7777];
  return {base,home,scripts,apps,pair,link,receipt,repo,run,env,release,state,git,write};
}
function ok(r){assert.equal(r.status,0,r.stdout+r.stderr);return r.stdout;}
function refused(r,reason){assert.equal(r.status,1,r.stdout+r.stderr);assert.match(r.stderr,reason);}
function backup(result){return /rollback backup: (.+)/.exec(ok(result))[1];}

// Inject at the subprocess boundary. The real native helper still performs each rename.
function intercept(f,body) {
  const preload=path.join(f.base,'synthetic-intercept.cjs');
  f.write(preload,`
    const child=require('node:child_process'), fs=require('node:fs'), path=require('node:path');
    const exec=child.execFileSync, spawn=child.spawnSync;
    const pair=path.join(process.env.UTILITIES_APPS_DIR,'Disk Wear');
    const receipt=path.join(process.env.UTILITIES_SCRIPTS_DIR,'.diskwear-native.json');
    ${body}
    require('node:module').syncBuiltinESMExports();
  `);
  f.env.NODE_OPTIONS='--require="'+preload+'"';
}

for(const target of ['pair','receipt','displaced']) test('preserve foreign '+target+' contents during verification and recovery',t=>{
  const f=fixture(t);
  ok(f.run());f.release('second');
  intercept(f,`
    child.spawnSync=(command,args,opts)=>{
      const result=spawn(command,args,opts);
      if(command===path.join(process.env.UTILITIES_SCRIPTS_DIR,'diskwear') && args[0]==='--version'){
        const staging=fs.readdirSync(path.dirname(pair)).find(name=>name.startsWith('.diskwear-stage-'));
        const target=${JSON.stringify(target)};
        if(target==='receipt'){
          fs.writeFileSync(receipt+'.foreign','invented foreign bytes',{mode:0o600});
          fs.renameSync(receipt+'.foreign',receipt);
        }else{
          const dir=target==='pair'?pair:path.join(path.dirname(pair),staging,'Disk Wear');
          fs.writeFileSync(path.join(dir,'foreign'),'invented foreign bytes');
        }
        if(target!=='displaced')result.status=93;
      }
      return result;
    };
  `);
  const result=f.run();
  refused(result,/retained staging/);
  const stage=fs.readdirSync(f.apps).find(name=>name.startsWith('.diskwear-stage-'));
  assert.ok(stage);assert.ok(result.stderr.includes(path.join(f.apps,stage)));
  const changed=target==='displaced'?path.join(f.apps,stage,'Disk Wear'):target==='receipt'?f.receipt:f.pair;
  assert.ok(result.stderr.includes(changed));
  assert.equal(fs.readFileSync(target==='receipt'?changed:path.join(changed,'foreign'),'utf8'),'invented foreign bytes');
});

for(const operation of ['exchange','exclusive']) test('reconcile '+operation+' when helper fails after moving the pair',t=>{
  const f=fixture(t);
  if(operation==='exchange')ok(f.run());
  const original=operation==='exchange'?f.state():null;
  const inode=original && fs.statSync(f.link).ino;
  f.release('second');
  intercept(f,`
    child.execFileSync=(command,args,opts)=>{
      const output=exec(command,args,opts);
      if(path.basename(command)==='activate' && args[0]==='${operation}' && args[2]===pair)
        throw Error('synthetic signal after successful rename');
      return output;
    };
  `);
  const result=f.run();
  refused(result,/synthetic signal/);
  assert.doesNotMatch(result.stderr,/restoration failed/);
  if(original) {
    assert.deepEqual(f.state(),original);assert.equal(fs.statSync(f.link).ino,inode);
  } else {
    assert.deepEqual(fs.readdirSync(f.apps),[]);assert.deepEqual(fs.readdirSync(f.scripts),[]);
  }
});

test('admit the release recipe and SwiftPM targets, exclude transfer and tooling',t=>{
  const f=fixture(t);
  for(const file of ['Sources/main.swift','Resources/Info.plist','Packaging/icon.swift','Tests/CoreTests/a.swift',
    'Tests/CLITests/a.swift','Tests/AppTests/a.swift','Package.swift','Makefile']) assert.ok(buildInput('diskwear/'+file));
  for(const file of ['Tools/LegacyTransfer/main.swift','Tests/Browser/test.py','Tests/ReleaseChecks/commands.zsh','README.md'])
    assert.equal(buildInput('diskwear/'+file),false);
  assert.ok(buildInput('tools/check_no_temp_leaks.sh'));
  ok(f.run('--dry-run'));
  assert.equal(fs.existsSync(f.home),false);
  fs.appendFileSync(path.join(f.repo,'diskwear/Packaging/package.zsh'),'# changed');
  refused(f.run('--dry-run'),/working bytes differ/);
  f.git('rm','--cached','diskwear/Packaging/package.zsh');
  refused(f.run('--dry-run'),/Missing Disk Wear input/);
});

test('install and exchange a pair, verify linked CLI, restore release and absence',t=>{
  const f=fixture(t);
  const empty=backup(f.run()), first=f.state();
  const receipt=JSON.parse(first[1]);
  assert.equal(receipt.sourceHash,sourceInventory(f.repo).sourceHash);
  assert.equal(receipt.pairHash,first[0]);assert.equal(receipt.signingIdentity,fingerprint);
  assert.equal(first[2],path.join(f.pair,'diskwear'));assert.equal(first[3],0o600);
  const inode=fs.statSync(f.link).ino;
  assert.match(ok(f.run()),/already current/);
  assert.equal(fs.statSync(f.link).ino,inode);
  f.env.REJECT_SIGNATURE='yes';
  assert.equal(ok(f.run('--audit')),'OK: diskwear native deployment\n');
  refused(f.run('--rebuild'),/codesign/);
  delete f.env.REJECT_SIGNATURE;
  f.release('second');refused(f.run('--audit'),/source drift/);
  const saved=backup(f.run());
  assert.notDeepEqual(f.state(),first);
  assert.notEqual(fs.statSync(f.link).ino,inode);
  ok(f.run('--rollback',saved));assert.deepEqual(f.state(),first);
  ok(f.run('--rollback',empty));
  for(const file of [f.link,f.receipt,f.pair]) assert.equal(fs.lstatSync(file,{throwIfNoEntry:false}),undefined);
});

test('Finder metadata is local to the installed pair and never enters a recovery copy',t=>{
  const f=fixture(t);
  ok(f.run());
  const original=f.state(), metadata=path.join(f.pair,'.DS_Store');
  f.write(metadata,'synthetic folder view');
  const withMetadata=f.state();
  assert.notEqual(withMetadata[0],original[0]); // Other tree hashes remain strict.
  assert.equal(ok(f.run('--audit')),'OK: diskwear native deployment\n');
  ok(f.run('--dry-run'));
  assert.match(ok(f.run()),/already current/);
  assert.deepEqual(f.state(),withMetadata);
  f.release('second');
  f.env.BREAK_LINK='yes';
  refused(f.run(),/CLI diagnostic failed/);
  assert.deepEqual(f.state(),withMetadata);
  delete f.env.BREAK_LINK;
  const saved=backup(f.run());
  assert.equal(appTreeHash(path.join(saved,'Disk Wear')),original[0]);
  assert.equal(fs.existsSync(metadata),false);
  ok(f.run('--rollback',saved));
  assert.deepEqual(f.state(),original);
  f.write(path.join(saved,'Disk Wear/.DS_Store'),'synthetic altered backup');
  refused(f.run('--rollback',saved),/pair bytes/);
});

test('Finder exception rejects impostors and cannot hide other pair drift',t=>{
  const f=fixture(t);
  ok(f.run());
  const metadata=path.join(f.pair,'.DS_Store'), cli=path.join(f.pair,'diskwear');
  const other=path.join(f.base,'synthetic-file');
  f.write(other,'synthetic hard link');
  for(const create of [()=>fs.symlinkSync(cli,metadata),()=>fs.linkSync(other,metadata),
    ()=>fs.mkdirSync(metadata),()=>f.write(metadata,'synthetic executable',0o755)]) {
    create();
    refused(f.run('--audit'),/symlink|pair bytes|metadata/);
    fs.rmSync(metadata,{recursive:true});
  }
  f.write(metadata,'synthetic folder view',0o600);
  for(const name of ['.DS_Store.extra','Disk Wear.app/Contents/.DS_Store','foreign']) {
    const file=path.join(f.pair,name);
    f.write(file,'synthetic foreign content');
    refused(f.run('--audit'),/pair bytes/);
    refused(f.run('--rebuild'),/pair bytes/);
    fs.unlinkSync(file);
  }
  fs.chmodSync(cli,0o700);
  refused(f.run('--audit'),/pair bytes/);
  fs.chmodSync(cli,0o755);
  fs.appendFileSync(cli,'altered');
  refused(f.run('--audit'),/pair bytes/);
});

test('a Finder metadata change during activation still stops cleanup',t=>{
  const f=fixture(t);
  ok(f.run());
  f.release('second');
  intercept(f,`
    child.spawnSync=(command,args,opts)=>{
      const result=spawn(command,args,opts);
      if(command===path.join(process.env.UTILITIES_SCRIPTS_DIR,'diskwear') && args[0]==='--version')
        fs.writeFileSync(path.join(pair,'.DS_Store'),'synthetic concurrent write');
      return result;
    };
  `);
  refused(f.run(),/retained staging/);
  assert.equal(fs.readFileSync(path.join(f.pair,'.DS_Store'),'utf8'),'synthetic concurrent write');
  assert.ok(fs.readdirSync(f.apps).some(name=>name.startsWith('.diskwear-stage-')));
});

test('failed post-activation link diagnostics restore both old inodes and prior absence',t=>{
  const f=fixture(t);
  f.env.BREAK_LINK='yes';
  refused(f.run(),/CLI diagnostic failed/);
  assert.deepEqual(fs.readdirSync(f.apps),[]);assert.deepEqual(fs.readdirSync(f.scripts),[]);
  delete f.env.BREAK_LINK;
  ok(f.run());const old=f.state(), inode=fs.statSync(f.link).ino;
  f.release('second');f.env.BREAK_LINK='yes';
  refused(f.run(),/CLI diagnostic failed/);
  assert.deepEqual(f.state(),old);assert.equal(fs.statSync(f.link).ino,inode);
  assert.deepEqual(fs.readdirSync(f.apps),['Disk Wear']);
  assert.equal(fs.readdirSync(f.base).some(name=>name.startsWith('diskwear-build-')),false);
});

test('foreign contents, link drift and altered backup block mutation',t=>{
  const f=fixture(t);
  f.write(f.link,'invented foreign command');
  refused(f.run(),/unowned/); assert.equal(fs.readFileSync(f.link,'utf8'),'invented foreign command');
  fs.unlinkSync(f.link);
  ok(f.run());f.release('second');const saved=backup(f.run()), old=f.state();
  fs.appendFileSync(path.join(saved,'Disk Wear/diskwear'),'damaged');
  refused(f.run('--rollback',saved),/pair bytes/);assert.deepEqual(f.state(),old);
  fs.chmodSync(f.receipt,0o644);
  refused(f.run('--audit'),/0600/);refused(f.run('--rebuild'),/0600/);
  fs.chmodSync(f.receipt,0o600);
  fs.unlinkSync(f.link);fs.symlinkSync('invented-foreign',f.link);
  refused(f.run('--rebuild'),/unowned/);assert.equal(fs.readlinkSync(f.link),'invented-foreign');
  fs.unlinkSync(f.link);fs.symlinkSync(old[2],f.link);
  f.write(path.join(f.pair,'foreign'),'invented');
  refused(f.run('--rebuild'),/pair bytes/);refused(f.run('--audit'),/pair bytes/);
  assert.equal(fs.readFileSync(path.join(f.pair,'foreign'),'utf8'),'invented');
});

test('rollback verifies the activated command and keeps the newer release on failure',t=>{
  const f=fixture(t);
  ok(f.run()); f.release('second');
  const saved=backup(f.run()), before=f.state();
  f.env.BREAK_LINK='yes';
  refused(f.run('--rollback',saved),/CLI diagnostic failed/);
  assert.deepEqual(f.state(),before);
  assert.equal(fs.existsSync(saved),true);
});

test('rebuild preserves private state and prunes only after success',t=>{
  const f=fixture(t), state=path.join(f.home,'Library/Application Support/DiskWear');
  for(const name of ['state.lock','registration.lock','DiskWear.sqlite']) f.write(path.join(state,name),'invented',0o600);
  const before=appTreeHash(state);
  const empty=backup(f.run()), first=backup(f.run('--rebuild'));
  const old=f.state();
  f.env.BREAK_LINK='yes';
  refused(f.run('--rebuild'),/CLI diagnostic failed/);
  assert.deepEqual(f.state(),old);assert.ok(fs.existsSync(empty));
  delete f.env.BREAK_LINK;
  const latest=backup(f.run('--rebuild'));
  assert.equal(fs.existsSync(empty),false);assert.equal(fs.existsSync(first),false);
  assert.equal(fs.readdirSync(path.dirname(latest)).length,2);
  assert.equal(appTreeHash(state),before);
});

test('schedule artifacts block replacement and rollback, including disabled and incomplete registrations',t=>{
  const f=fixture(t), saved=backup(f.run()), old=f.state();
  for(const name of ['Application Support/DiskWear/Schedule.json','Application Support/DiskWear/Registration.json',
    'Application Support/DiskWear/RegistrationTransition.json','LaunchAgents/local.diskwear.capture.plist']) {
    const file=path.join(f.home,'Library',name);
    f.write(file,'invented untouched evidence',0o600);
    refused(f.run('--rebuild'),/registration present/);refused(f.run('--rollback',saved),/registration present/);
    assert.deepEqual(f.state(),old);assert.equal(fs.readFileSync(file,'utf8'),'invented untouched evidence');
    fs.unlinkSync(file);
  }
});

test('diskwear permits offline preview but refuses offline publication', t => {
  assertOfflineRefusal(fixture(t));
});
