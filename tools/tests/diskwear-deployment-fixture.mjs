// Invented fleet pair. Neither executable should ever run.
import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {sourceInventory} from '../deploy_diskwear.mjs';
import {appTreeHash} from '../deploy_brew_version.mjs';

const [repo,home]=process.argv.slice(2);
const pair=path.join(home,'Applications/Disk Wear'), scripts=path.join(home,'Library/Scripts');
const contents=path.join(pair,'Disk Wear.app/Contents'), command=path.join(pair,'diskwear');
const plist=path.join(repo,'diskwear/Resources/Info.plist');
for(const name of ['MacOS','Resources','_CodeSignature']) fs.mkdirSync(path.join(contents,name),{recursive:true});
for(const file of [command,path.join(contents,'MacOS/DiskWearApp')]) {
  fs.writeFileSync(file,'synthetic never executed'); fs.chmodSync(file,0o755);
}
fs.writeFileSync(path.join(contents,'Resources/AppIcon.icns'),'invented icon');
fs.writeFileSync(path.join(contents,'_CodeSignature/CodeResources'),'invented manifest');
fs.copyFileSync(plist,path.join(contents,'Info.plist'));
fs.symlinkSync(command,path.join(scripts,'diskwear'));
const version=execFileSync('/usr/bin/plutil',['-extract','CFBundleShortVersionString','raw','--',plist],{encoding:'utf8'}).trim();
const receipt={schema:1,sourceHash:sourceInventory(repo).sourceHash,version,pairHash:appTreeHash(pair),signingIdentity:'A'.repeat(40)};
fs.writeFileSync(path.join(scripts,'.diskwear-native.json'),JSON.stringify(receipt)+'\n',{mode:0o600});
