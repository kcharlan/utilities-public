import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {exists, externalDirectory, inspectAncestors} from './deployment_files.mjs';
import {canonicalPath, committedInventory, deployStaticCopy, loadSnapshot, overlaps} from './static_copy_deployment.mjs';

const installerRepo = fs.realpathSync.native(fileURLToPath(new URL('../', import.meta.url)));
const name = 'RPS Screen';
const route = '/games/rps_screen/index.html';
const prefix = 'web_games/rps_screen/';
const rootFiles = ['index.html', 'script.js', 'skins.js', 'style.css'];
const required = [...rootFiles, 'skins/classic/skin.js'].map(file => prefix + file);
const paths = [...rootFiles, 'skins'].map(file => prefix + file);

function managed(file) {
  if (typeof file !== 'string' || /[\x00-\x1f\x7f]/.test(file)) return false;
  if (rootFiles.includes(file)) return true;
  const match = /^skins\/[a-z0-9_-]+\/([A-Za-z0-9_.-]+)$/.exec(file);
  return Boolean(match && (match[1] === 'skin.js' || match[1].toLowerCase().endsWith('.png')));
}

function sourceInventory(repo) {
  const items = committedInventory(repo, {
    name, paths, required,
    managed: file => file.startsWith(prefix) && managed(file.slice(prefix.length)),
  }).map(item => ({...item, name: item.name.slice(prefix.length)}));
  // Publish the new page once the files it references are in place.
  return [...items.filter(item => item.name !== 'index.html'), items.find(item => item.name === 'index.html')];
}

async function deploy({
  repo = installerRepo,
  webroot = process.env.UTILITIES_WEBROOT_DIR || path.join(os.homedir(), 'webroot'),
  backups = path.join(os.homedir(), '.utilities-deploy-backups', 'rps-screen'),
  dryRun, check, rollback,
} = {}) {
  if ([dryRun, check, Boolean(rollback)].filter(Boolean).length > 1) {
    throw Error('Choose one of --dry-run, --check or --rollback');
  }
  repo = rollback ? canonicalPath(repo) : fs.realpathSync.native(repo);
  webroot = externalDirectory(path.resolve(webroot), repo);
  backups = externalDirectory(path.resolve(backups), repo);
  if (overlaps(webroot, backups)) throw Error('RPS Screen backups must be outside webroot');
  if ([webroot, backups].some(dir => overlaps(dir, repo) || overlaps(dir, installerRepo))) {
    throw Error('RPS Screen destinations must be outside source repositories');
  }
  const target = path.join(webroot, 'games', 'rps_screen');
  inspectAncestors(target);
  if (exists(path.join(target, '.git'))) throw Error('RPS Screen destination is a Git checkout');
  const desired = rollback ? loadSnapshot(backups, rollback, {name, managed}) : sourceInventory(repo);
  await deployStaticCopy({
    name, route, target, backups, desired, dryRun, check, rollback, stagePrefix: '.rps-screen-file-',
  });
}

try {
  const options = {};
  const args = process.argv.slice(2);
  for (let index = 0; index < args.length; index++) {
    const arg = args[index];
    if (arg === '--help') {
      console.log('Usage: node tools/deploy_rps_screen.mjs [--dry-run | --check | --rollback BACKUP] [--repo DIR] [--webroot DIR] [--backups DIR]');
      process.exit(0);
    }
    if (arg === '--dry-run') options.dryRun = true;
    else if (arg === '--check') options.check = true;
    else if (['--repo', '--webroot', '--backups', '--rollback'].includes(arg) &&
      args[index + 1] && !args[index + 1].startsWith('--')) options[arg.slice(2)] = args[++index];
    else throw Error('Unknown or incomplete option: ' + arg);
  }
  await deploy(options);
} catch (error) {
  console.error('RPS Screen deployment failed: ' + error.message);
  process.exitCode = 1;
}
