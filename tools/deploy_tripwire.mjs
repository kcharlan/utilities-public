#!/usr/bin/env node
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {createMacosAppDeployment} from './macos_app_deployment.mjs';
const project='tripwire', executable='Tripwire';
export const contract=Object.freeze({CFBundleName:'Tripwire',CFBundleDisplayName:'Tripwire',CFBundleIdentifier:'local.utilities.tripwire',CFBundleExecutable:executable,LSMinimumSystemVersion:'27.0',LSUIElement:false,CFBundlePackageType:'APPL'});
const helpers=['tools/check_no_temp_leaks.sh','tools/deploy_tripwire.mjs','tools/deployment_files.mjs','tools/deploy_brew_version.mjs','tools/transaction.mjs','tools/macos_app_deployment.mjs'];
export const requiredInputs=Object.freeze(['Package.swift','Makefile','Resources/Info.plist','Resources/AppIcon.icns','tools/install.sh','tools/resolve_signing_identity.sh'].map(n=>project+'/'+n).concat(helpers));
export const {buildInput,sourceInventory,main}=createMacosAppDeployment({project,executable,contract,helpers,requiredInputs,appName:'Tripwire.app',label:'Tripwire',envPrefix:'TRIPWIRE',receiptName:'.tripwire-native.json',backupName:'tripwire',removePrefix:'.tripwire-remove-',receiptPrefix:'.tripwire-receipt-',buildPrefix:'tripwire-build-',scriptName:'deploy_tripwire.mjs',repoRoot:path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..')});

if(process.argv[1]&&path.resolve(process.argv[1])===fileURLToPath(import.meta.url)) {
  main().catch(error=>{console.error('Tripwire deployment failed: '+error.message);process.exitCode=1;});
}
