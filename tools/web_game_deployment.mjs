import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {exists, externalDirectory, inspectAncestors, verifyDeployment} from './deployment_files.mjs';
import {canonicalPath, committedInventory, deployStaticCopy, loadSnapshot, overlaps} from './static_copy_deployment.mjs';

const installerRepo = fs.realpathSync.native(fileURLToPath(new URL('../', import.meta.url)));

function sourceInventory(repo, {directory, name, paths, required, managed}) {
  const prefix = 'web_games/' + directory + '/';
  const items = committedInventory(repo, {
    name,
    paths: paths.map(file => prefix + file),
    required: required.map(file => prefix + file),
    managed: file => file.startsWith(prefix) && managed(file.slice(prefix.length)),
  }).map(item => ({...item, name: item.name.slice(prefix.length)}));
  // Publish the new page once the files it references are in place.
  return [...items.filter(item => item.name !== 'index.html'), items.find(item => item.name === 'index.html')];
}

async function deploy(game, {
  repo = installerRepo,
  webroot = process.env.UTILITIES_WEBROOT_DIR || path.join(os.homedir(), 'webroot'),
  backups = path.join(os.homedir(), '.utilities-deploy-backups', game.backupName),
  dryRun, check, rollback,
} = {}) {
  const {directory, name, managed} = game;
  const route = '/games/' + directory + '/index.html';
  if ([dryRun, check, Boolean(rollback)].filter(Boolean).length > 1) {
    throw Error('Choose one of --dry-run, --check or --rollback');
  }
  repo = rollback ? canonicalPath(repo) : fs.realpathSync.native(repo);
  webroot = externalDirectory(path.resolve(webroot), repo);
  backups = externalDirectory(path.resolve(backups), repo);
  if (overlaps(webroot, backups)) throw Error(name + ' backups must be outside webroot');
  if ([webroot, backups].some(dir => overlaps(dir, repo) || overlaps(dir, installerRepo))) {
    throw Error(name + ' destinations must be outside source repositories');
  }
  const target = path.join(webroot, 'games', directory);
  inspectAncestors(target);
  if (exists(path.join(target, '.git'))) throw Error(name + ' destination is a Git checkout');
  const desired = rollback ? loadSnapshot(backups, rollback, {name, managed}) : sourceInventory(repo, game);
  if (!rollback && !dryRun && !check) {
    const prefix = 'web_games/' + directory + '/';
    verifyDeployment(repo, game.paths.map(file => prefix + file),
      [game.installer, 'tools/web_game_deployment.mjs', 'tools/static_copy_deployment.mjs', 'tools/transaction.mjs'],
      {include: file => file.startsWith(prefix) && managed(file.slice(prefix.length)),
       snapshot: desired.map(item => ({name:prefix + item.name, bytes:item.bytes, permissions:item.mode}))});
  }
  await deployStaticCopy({
    name, route, target, backups, desired, dryRun, check, rollback, stagePrefix: '.' + game.backupName + '-file-',
  });
}

export function printWebGameUsage(command, backupOption = '--backups') {
  console.log('Usage: node ' + command + ' [--dry-run | --check | --rollback BACKUP] [--repo DIR] [--webroot DIR] [' + backupOption + ' DIR]');
}

export async function runWebGameDeployment({
  directory, name, backupName = directory, paths = ['index.html'], required = paths,
  managed = file => paths.includes(file), backupOption = '--backups',
}, command, args) {
  const game = {installer: path.relative(installerRepo, fs.realpathSync(process.argv[1])), directory, name, backupName, paths, required, managed};
  try {
    const options = {};
    for (let index = 0; index < args.length; index++) {
      const arg = args[index];
      if (arg === '--help') {
        printWebGameUsage(command, backupOption);
        return;
      }
      if (arg === '--dry-run') options.dryRun = true;
      else if (arg === '--check') options.check = true;
      else if (['--repo', '--webroot', backupOption, '--rollback'].includes(arg) &&
        args[index + 1] && !args[index + 1].startsWith('--')) {
        const value = args[++index];
        if (arg === '--backup-root') options.backups = path.join(value, backupName);
        else options[arg.slice(2)] = value;
      }
      else throw Error('Unknown or incomplete option: ' + arg);
    }
    await deploy(game, options);
  } catch (error) {
    console.error(game.name + ' deployment failed: ' + error.message);
    process.exitCode = 1;
  }
}
