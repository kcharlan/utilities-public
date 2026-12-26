#!/usr/bin/env node
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {execFileSync,spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {parseArgs} from 'node:util';
import {regular, inspectAncestors, externalDirectory, sha, exists, parseIndexSnapshot,
  parseStagedListing, normalizeEntries, hashInventory, cleanupDirectories, finishCleanup,
  pruneBackups, verifyDeployment} from './deployment_files.mjs';
import {appTreeHash,makeRelease} from './deploy_brew_version.mjs';
import {runTransaction} from './transaction.mjs';

const helper='tools/check_no_temp_leaks.sh', resolver='diskwear/Packaging/resolve_signing_identity.sh';
const required=[helper,resolver,'diskwear/Package.swift','diskwear/Makefile','diskwear/Resources/Info.plist',
  'diskwear/Packaging/icon.swift','diskwear/Packaging/package.zsh','diskwear/Packaging/inventory.zsh'];
const targets=['Sources','Tests/AppTests','Tests/CLITests','Tests/CoreTests'];
export const buildInput=name=>name===helper || ['diskwear/Package.swift','diskwear/Makefile'].includes(name)
  || [...targets,'Resources','Packaging'].some(dir=>name.startsWith('diskwear/'+dir+'/'));

export function sourceInventory(repo,snapshot) {
  const listing=snapshot?parseIndexSnapshot(snapshot):parseStagedListing(execFileSync('git',
    ['-C',repo,'ls-files','--stage','--sparse','-z','--','diskwear',helper],{encoding:'utf8'}));
  const entries=normalizeEntries(listing.filter(e=>buildInput(e.name)));
  for(const name of required) if(!entries.some(e=>e.name===name)) throw Error('Missing Disk Wear input: '+name);
  for(const dir of targets) if(!entries.some(e=>e.name.startsWith('diskwear/'+dir+'/') && e.name.endsWith('.swift')))
    throw Error('Missing Swift sources: '+dir);
  for(const entry of entries) inspectAncestors(path.dirname(path.join(repo,entry.name)));
  return hashInventory(repo,entries,true);
}

const app='Disk Wear.app', contents=app+'/Contents', executable=contents+'/MacOS/DiskWearApp';
const versionPattern=/^\d+\.\d+\.\d+$/, identityPattern=/^[A-F0-9]{40}$/;
const run=(command,args,opts={})=>execFileSync(command,args,{stdio:'pipe',encoding:'utf8',timeout:10000,...opts});
function info(input) {
  const value=JSON.parse(run('/usr/bin/plutil',['-convert','json','-o','-','--','-'],{input}));
  const contract={CFBundleName:'Disk Wear',CFBundleDisplayName:'Disk Wear',CFBundleIdentifier:'local.diskwear.app',
    CFBundleExecutable:'DiskWearApp',CFBundlePackageType:'APPL',CFBundleIconFile:'AppIcon',LSMinimumSystemVersion:'27.0'};
  for(const [key,wanted] of Object.entries(contract)) if(value[key]!==wanted) throw Error('Invalid Disk Wear plist: '+key);
  if(value.LSUIElement || value.LSBackgroundOnly || !versionPattern.test(value.CFBundleShortVersionString)
    || !/^\d+$/.test(value.CFBundleVersion)) throw Error('Invalid Disk Wear version or Dock activation');
  return value.CFBundleShortVersionString;
}

function privateBytes(file) {
  const stat=regular(file);
  if(stat.uid!==process.getuid() || stat.nlink!==1 || (stat.mode&0o7777)!==0o600) throw Error('Expected private 0600 file: '+file);
  return fs.readFileSync(file);
}
function parseReceipt(bytes) {
  const r=JSON.parse(bytes);
  if(Object.keys(r).sort().join()!=='pairHash,schema,signingIdentity,sourceHash,version' || r.schema!==1
    || typeof r.version!=='string' || !versionPattern.test(r.version) || typeof r.signingIdentity!=='string'
    || !identityPattern.test(r.signingIdentity) || ![r.pairHash,r.sourceHash].every(x=>typeof x==='string' && /^[0-9a-f]{64}$/.test(x)))
    throw Error('Invalid Disk Wear receipt');
  return r;
}
// Finder can write a view preference beside the installed app and CLI. Keep
// the signed bundle, build output, staged releases and backups exact.
const finderFile='.DS_Store';
function finderMetadata(relative,stat) {
  if(relative!==finderFile) return false;
  if(stat.uid!==process.getuid() || stat.nlink!==1 || (stat.mode&0o7111)!==0)
    throw Error('Unsafe Disk Wear Finder metadata');
  return true;
}
function checkPair(pair,r,{plist,installedPair=false}={}) {
  const omitFile=installedPair ? finderMetadata : undefined;
  if(appTreeHash(pair,{omitFile})!==r.pairHash) throw Error('Disk Wear pair bytes or mode drift');
  const files=['diskwear',executable,contents+'/Info.plist',contents+'/Resources/AppIcon.icns',contents+'/_CodeSignature/CodeResources'];
  const names=fs.readdirSync(pair,{recursive:true});
  const metadata=installedPair && names.includes(finderFile) &&
    finderMetadata(finderFile,regular(path.join(pair,finderFile)));
  if(names.length!==files.length+5+Number(metadata)) throw Error('Unexpected contents in Disk Wear pair');
  for(const name of files) {
    const stat=regular(path.join(pair,name));
    if(stat.nlink!==1 || !stat.size || stat.uid!==process.getuid()) throw Error('Unsafe Disk Wear file: '+name);
    if((name==='diskwear'||name===executable) && (stat.mode&0o7777)!==0o755) throw Error('Disk Wear executable mode drift');
  }
  const bytes=fs.readFileSync(path.join(pair,contents,'Info.plist'));
  if(info(bytes)!==r.version || (plist&&!bytes.equals(plist))) throw Error('Disk Wear plist drift');
}
function checkSignature(pair,identity) {
  for(const [name,binary,id] of [[app,executable,'app'],['diskwear','diskwear','cli']]) {
    const runtime=run('vtool',['-show-build',path.join(pair,binary)]);
    if(!/\bminos 27\.0(?:\.0)?\s/.test(runtime)) throw Error('Disk Wear requires minimum macOS 27.0');
    run('codesign',['--verify','--strict','-R','=identifier "local.diskwear.'+id+'" and certificate leaf = H"'+identity+'"',path.join(pair,name)]);
  }
}
function diagnostics(command,pair,version) {
  function output(...args) {
    const result=spawnSync(command,args,{encoding:'utf8',timeout:10000});
    if(result.status!==0 || result.stderr) throw Error('Disk Wear CLI diagnostic failed: '+args.join(' '));
    return result.stdout;
  }
  // Foundation and realpath may spell the same Darwin temporary path /var or /private/var.
  const help=output('--help'), prefix=help+'Signed application executable: ';
  const lookup=output('open','--help'), found=lookup.slice(prefix.length,-1);
  if(output('--version')!==version+'\n' || !help.includes('diskwear open')
    || !lookup.startsWith(prefix) || !lookup.endsWith('\n') || !path.isAbsolute(found)
    || fs.realpathSync(found)!==fs.realpathSync(path.join(pair,executable)))
    throw Error('Disk Wear version, help or signed sibling lookup failed');
}

function installed({pair,receipt,link}) {
  if(![pair,receipt,link].some(exists)) return null;
  if(![pair,receipt,link].every(exists) || !fs.lstatSync(link).isSymbolicLink()
    || fs.readlinkSync(link)!==path.join(pair,'diskwear')) throw Error('Incomplete or unowned Disk Wear installation or link');
  const bytes=privateBytes(receipt), r=parseReceipt(bytes);
  checkPair(pair,r,{installedPair:true});
  return {pair,bytes,r};
}
function same(actual,expected) {
  if(expected ? !actual?.bytes.equals(expected.bytes) : actual) throw Error('Disk Wear installation changed');
}
function noSchedule() {
  const root=path.join(os.homedir(),'Library/Application Support/DiskWear');
  const agents=path.join(os.homedir(),'Library/LaunchAgents');
  inspectAncestors(root); inspectAncestors(agents);
  if(exists(path.join(agents,'local.diskwear.capture.plist')) ||
    ['Schedule.json','Registration.json','RegistrationTransition.json'].some(name=>exists(path.join(root,name))))
    throw Error('Disk Wear registration present. Resolve conflicts and run diskwear schedule remove before replacement.');
  return path.join(root,'registration.lock');
}

function copyPair(source,target,{installedPair=false}={}) {
  const include=file=>!installedPair || file!==path.join(source,finderFile);
  fs.cpSync(source,target,{recursive:true,errorOnExist:true,force:false,filter:include});
  // cpSync respects umask for newly created directories. Preserve all hashed modes.
  for(const name of ['',...fs.readdirSync(source,{recursive:true})]) {
    const file=path.join(source,name);
    if(include(file)) fs.chmodSync(path.join(target,name),fs.lstatSync(file).mode&0o7777);
  }
}
function readBackup(directory) {
  inspectAncestors(directory);
  const dir=fs.lstatSync(directory);
  if(dir.uid!==process.getuid() || (dir.mode&0o7777)!==0o700) throw Error('Unsafe Disk Wear backup');
  const metadata=privateBytes(path.join(directory,'state.json'));
  const names=fs.readdirSync(directory).sort().join();
  if(names==='state.json' && metadata.equals(manifest(null))) return null;
  if(names!=='Disk Wear,receipt.json,state.json') throw Error('Unexpected Disk Wear backup inventory');
  const pair=path.join(directory,'Disk Wear'),bytes=privateBytes(path.join(directory,'receipt.json'));
  if(!metadata.equals(manifest({bytes}))) throw Error('Disk Wear backup receipt hash mismatch');
  const r=parseReceipt(bytes);
  checkPair(pair,r);
  return {pair,bytes,r};
}
function manifest(value) {
  return Buffer.from(JSON.stringify({schema:1,product:'diskwear',receiptHash:value?sha(value.bytes):null})+'\n');
}
function backup(root,previous) {
  fs.mkdirSync(root,{recursive:true,mode:0o700});
  if((fs.statSync(root).mode&0o7777)!==0o700) throw Error('Expected private Disk Wear backup root');
  const directory=fs.mkdtempSync(path.join(root,'copy-'));
  try {
    if(previous) {
      copyPair(previous.pair,path.join(directory,'Disk Wear'),{installedPair:true});
      fs.writeFileSync(path.join(directory,'receipt.json'),previous.bytes,{mode:0o600});
    }
    fs.writeFileSync(path.join(directory,'state.json'),manifest(previous),{mode:0o600});
    same(readBackup(directory),previous);
    return directory;
  } catch(error) { finishCleanup(error,cleanupDirectories([directory])); }
}

// Node's rename replaces existing files and cannot exchange two nonempty directories.
// Compile only in private scratch. flock on an inherited descriptor lasts until Node
// closes its copy, including while we check the installed command and receipt.
function nativeOperations(scratch) {
  const command=path.join(scratch,'activate');
  run('/usr/bin/clang',['-x','c','-','-o',command],{env:{...process.env,TMPDIR:scratch},input:[
    '#include <stdio.h>', '#include <string.h>', '#include <sys/file.h>',
    'int main(int argc, char **argv) {',
    '  if (argc==2 && !strcmp(argv[1],"lock")) return flock(3, LOCK_EX|LOCK_NB)!=0;',
    '  if (argc!=4) return 2;',
    '  unsigned flags=!strcmp(argv[1],"exchange") ? RENAME_SWAP : RENAME_EXCL;',
    '  if (renamex_np(argv[2],argv[3],flags)) { perror("renamex_np"); return 1; }',
    '  return 0;', '}'].join('\n')});
  return command;
}

// A hash alone cannot distinguish a replacement with identical bytes. Include
// each object's identity, and never traverse a link encountered in a pair.
function objectIdentity(file,recursive=true) {
  const stat=fs.lstatSync(file,{bigint:true,throwIfNoEntry:false});
  if(!stat) return null;
  const metadata=[stat.dev,stat.ino,stat.mode,stat.uid,stat.gid,stat.nlink].join(':');
  if(stat.isSymbolicLink()) return metadata+':'+fs.readlinkSync(file);
  if(stat.isFile()) return metadata+':'+sha(fs.readFileSync(file));
  if(!stat.isDirectory()) throw Error('Unsafe Disk Wear object: '+file);
  // Child directory counts change as we move the pair in and out of staging.
  if(!recursive) return [stat.dev,stat.ino,stat.mode,stat.uid,stat.gid].join(':');
  return metadata+':'+JSON.stringify(fs.readdirSync(file).sort().map(name=>
    [name,objectIdentity(path.join(file,name))]));
}

function activationMoves(native,paths,staged) {
  const expected=new Map(paths.map(file=>[file,objectIdentity(file)]));
  for(const file of staged) expected.set(file,null);
  const containers=new Map(staged.map(file=>{
    const dir=path.dirname(file);
    return [dir,objectIdentity(dir,false)];
  }));
  const undo=[];
  function verify() {
    for(const [dir,id] of containers) {
      if(objectIdentity(dir,false)!==id || fs.readdirSync(dir).some(name=>!expected.has(path.join(dir,name))))
        throw Error('Unexpected Disk Wear staging contents: '+dir);
    }
    for(const [file,id] of expected)
      if(objectIdentity(file)!==id) throw Error('Disk Wear object changed: '+file);
  }
  function admit(file,validate) {
    if(expected.get(file)!==null) throw Error('Occupied Disk Wear staging path: '+file);
    const id=objectIdentity(file);
    validate();
    expected.set(file,id);
    verify();
  }
  function move(from,to,reversing=false) {
    verify();
    const source=expected.get(from), destination=expected.get(to);
    if(!source) throw Error('Missing Disk Wear move source: '+from);
    let failure;
    try {run(native,[destination?'exchange':'exclusive',from,to]);}
    catch(error) {failure=error;}
    // A signal can arrive after renamex_np succeeds. Reconcile both paths
    // even on error, before deciding whether the reverse move is necessary.
    if(objectIdentity(from)===destination && objectIdentity(to)===source) {
      expected.set(from,destination);
      expected.set(to,source);
      if(!reversing) undo.push([to,from]);
      verify();
      if(failure && !reversing) throw failure;
    } else {
      verify(); // If neither state matches, recovery must preserve both paths.
      throw failure || Error('Disk Wear move did not complete: '+from);
    }
  }
  function restore() {
    verify();
    for(const [from,to] of undo.reverse()) move(from,to,true);
  }
  return {admit,move,restore,verify};
}

async function activate(paths,previous,identity,inputs,version,plist,rollback) {
  const {repo,apps,scripts,pair,link,receipt}=paths;
  const root=externalDirectory(path.join(os.homedir(),'.utilities-deploy-backups/diskwear'),repo);
  if(rollback) {
    rollback=externalDirectory(path.resolve(rollback),repo);
    if(path.dirname(rollback)!==root || !/^copy-[A-Za-z0-9]{6}$/.test(path.basename(rollback))) throw Error('Expected a Disk Wear recovery backup');
  }
  noSchedule();
  const cleanup=[],locks=[];
  let saved,primary,moves,retain=false;
  function stage(dir,prefix) {
    const folder=fs.mkdtempSync(path.join(dir,prefix));
    cleanup.push(folder);
    return folder;
  }
  try {
    const scratch=stage(fs.realpathSync(os.tmpdir()),'diskwear-build-');
    const native=nativeOperations(scratch);
    function lock(file) {
      const fd=fs.openSync(file,fs.constants.O_RDONLY|fs.constants.O_NOFOLLOW);
      locks.push(fd);
      try {run(native,['lock'],{stdio:['ignore','pipe','pipe',fd]});}
      catch {throw Error('Disk Wear installation or registration busy');}
    }
    let next;
    await runTransaction({name:'Disk Wear',admit:()=>{},isCurrent:()=>false,
      build:()=>{
        if(rollback) {
          next=readBackup(rollback);
          if(next && next.r.signingIdentity!==identity) throw Error('Disk Wear backup signing identity mismatch');
        } else {
          for(const entry of inputs.entries) {
            const file=path.join(scratch,entry.name);
            fs.mkdirSync(path.dirname(file),{recursive:true});
            fs.writeFileSync(file,entry.bytes);
            fs.chmodSync(file,entry.permissions);
          }
          makeRelease(scratch,'diskwear',{SIGN_IDENTITY:identity});
          const built=path.join(scratch,'diskwear/build/release');
          const r={schema:1,sourceHash:inputs.sourceHash,version,pairHash:appTreeHash(built),signingIdentity:identity};
          next={pair:built,r,bytes:Buffer.from(JSON.stringify(r)+'\n')};
          checkPair(built,r,{plist});
          if(sourceInventory(repo).sourceHash!==inputs.sourceHash) throw Error('Disk Wear inputs changed during build');
        }
        if(next) {
          checkSignature(next.pair,identity);
          diagnostics(path.join(next.pair,'diskwear'),next.pair,next.r.version);
        }
        return {value:next};
      },
      install:(_,registerRecovery)=>{
        paths.recheck?.();
        for(const dir of [apps,scripts]) fs.mkdirSync(dir,{recursive:true,mode:0o755});
        lock(apps);
        const candidate=path.join(stage(apps,'.diskwear-stage-'),'Disk Wear');
        const staging=stage(scripts,'.diskwear-stage-');
        const record=path.join(staging,'receipt'), entry=path.join(staging,'diskwear');
        moves=activationMoves(native,[pair,receipt,link],[candidate,record,entry]);
        moves.verify();
        if(next) {
          copyPair(next.pair,candidate);
          moves.admit(candidate,()=>checkPair(candidate,next.r));
          fs.writeFileSync(record,next.bytes,{mode:0o600,flag:'wx'});
          moves.admit(record,()=>{
            if(!privateBytes(record).equals(next.bytes)) throw Error('Staged receipt mismatch');
          });
          if(!previous) {
            fs.symlinkSync(path.join(pair,'diskwear'),entry);
            moves.admit(entry,()=>{
              if(fs.readlinkSync(entry)!==path.join(pair,'diskwear')) throw Error('Staged link mismatch');
            });
          }
        }
        same(installed(paths),previous);
        saved=backup(root,previous);
        console.log('Recovery backup: '+saved);
        const registration=noSchedule();
        // The app creates its first registration lock under the state lock.
        const state=path.join(path.dirname(registration),'state.lock');
        for(const file of [registration,state]) if(exists(file)) {regular(file);lock(file);}
        same(installed(paths),previous);
        noSchedule();
        registerRecovery(()=>{
          try {
            moves.restore();
            same(installed(paths),previous);
          } catch(error) {retain=true;throw Error(error.message+'; retained staging: '+cleanup.join(', '));}
        });
        if(previous||next) {
          const change=(live,staged)=>next?moves.move(staged,live):moves.move(live,staged);
          change(pair,candidate);
          if(previous) checkPair(candidate,previous.r,{installedPair:true});
          change(receipt,record);
          if(previous && !privateBytes(record).equals(previous.bytes)) throw Error('Displaced receipt changed');
          if(!previous || !next) change(link,entry);
          if(!next && fs.readlinkSync(entry)!==path.join(pair,'diskwear')) throw Error('Displaced link changed');
        }
      },
      verify:()=>{
        same(installed(paths),next);
        noSchedule();
        if(next) {
          checkSignature(pair,identity);
          diagnostics(link,pair,next.r.version);
        }
        moves.verify();
      }
    });
  } catch(error) {primary=error;}
  finally {
    if(!retain && moves) {
      try {moves.verify();}
      catch(error) {
        retain=true;
        primary=Error([primary?.message,error.message,'retained staging: '+cleanup.join(', ')].filter(Boolean).join('; '));
      }
    }
    // Remove the checked staging directories under the lock, before the larger build tree.
    const errors=retain?[]:cleanupDirectories(cleanup.reverse());
    for(const fd of locks) fs.closeSync(fd);
    finishCleanup(primary,errors,'Disk Wear activation completed, but cleanup failed',saved);
  }
  if(!rollback) pruneBackups(root,{isBackup:name=>{
    if(!/^copy-[A-Za-z0-9]{6}$/.test(name)) return false;
    readBackup(path.join(root,name)); return true;
  }});
  console.log('Disk Wear '+(rollback?'rollback restored':'deployed')+'; rollback backup: '+saved);
}

export async function main(argv=process.argv.slice(2)) {
  const string={type:'string'}, bool={type:'boolean'};
  const {values:v}=parseArgs({args:argv,options:{help:bool,audit:bool,'dry-run':bool,rebuild:bool,
    repo:string,'scripts-dir':string,'apps-dir':string,'source-inventory':string,rollback:string}});
  if(v.help) return console.log('Usage: node tools/deploy_diskwear.mjs [--dry-run | --audit | --rollback BACKUP] [--rebuild] [--repo DIR] [--scripts-dir DIR] [--apps-dir DIR] [--source-inventory FILE]');
  if([v.audit,v['dry-run'],v.rollback].filter(Boolean).length>1 || (v['source-inventory']&&!v.audit)
    || (v.rebuild&&(v.audit||v.rollback)) || Object.values(v).includes('')) throw Error('Incompatible deployment options');
  const repo=fs.realpathSync(v.repo||fileURLToPath(new URL('../',import.meta.url)));
  const dir=(arg,env,relative)=>externalDirectory(path.resolve(v[arg]||process.env[env]||path.join(os.homedir(),relative)),repo);
  const apps=dir('apps-dir','UTILITIES_APPS_DIR','Applications'), scripts=dir('scripts-dir','UTILITIES_SCRIPTS_DIR','Library/Scripts');
  const pair=path.join(apps,'Disk Wear'), link=path.join(scripts,'diskwear'), receipt=path.join(scripts,'.diskwear-native.json');
  if(scripts===pair || scripts.startsWith(pair+'/')) throw Error('Scripts directory cannot be inside the pair');
  const paths={repo,apps,scripts,pair,link,receipt};
  const inputs=v.rollback?null:sourceInventory(repo,v['source-inventory']);
  const input=name=>inputs.entries.find(e=>e.name===name).bytes;
  const plist=inputs&&input('diskwear/Resources/Info.plist'), version=plist&&info(plist);
  const previous=installed(paths);
  const current=previous && inputs && previous.r.sourceHash===inputs.sourceHash && previous.r.version===version;
  if(v.audit) {
    if(!current) throw Error('Disk Wear missing or source drift; redeploy with node tools/deploy_diskwear.mjs');
    checkPair(pair,previous.r,{plist,installedPair:true});
    return console.log('OK: diskwear native deployment');
  }
  if(v['dry-run']) return console.log('Dry run: validated tracked Disk Wear inputs and destination ownership; no files changed');
  paths.recheck=v.rollback ? null : verifyDeployment(repo,['diskwear',helper],
    ['tools/deploy_diskwear.mjs','tools/deploy_brew_version.mjs','tools/transaction.mjs'], {include:buildInput, snapshot:inputs.entries});
  const identity=run('bash',['-s','--',process.env.SIGN_IDENTITY??'CodexBar Local'],{
    input:v.rollback?run('git',['-C',repo,'show','HEAD:'+resolver]):input(resolver)}).trim();
  if(!identityPattern.test(identity)) throw Error('Invalid signing identity');
  if(previous) {
    if(previous.r.signingIdentity!==identity) throw Error('Installed Disk Wear signing identity mismatch');
    checkSignature(pair,identity);
  }
  if(current && !v.rebuild) {
    checkPair(pair,previous.r,{plist,installedPair:true});
    diagnostics(link,pair,version);
    return console.log('Disk Wear already current; nothing changed');
  }
  await activate(paths,previous,identity,inputs,version,plist,v.rollback);
}
if(process.argv[1] && path.resolve(process.argv[1])===fileURLToPath(import.meta.url))
  main().catch(error=>{console.error('Disk Wear deployment: '+error.message);process.exitCode=1;});
