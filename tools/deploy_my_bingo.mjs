import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {exists, externalDirectory, inspectAncestors, verifyDeployment} from './deployment_files.mjs';
import {canonicalPath, committedInventory, current, deployStaticCopy, loadSnapshot, matches,
  overlaps, privateDirectory, publish} from './static_copy_deployment.mjs';
import {runTransaction} from './transaction.mjs';

const installerRepo = fs.realpathSync.native(fileURLToPath(new URL('../', import.meta.url)));
const samples = ['fixtures/thanksgiving.txt', 'fixtures/thanksgiving2.txt'];
const required = ['bingo_app.html', 'css/app.css', 'js/ui/view.js', ...samples];
const sourcePaths = ['bingo_app.html', 'css', 'js', 'themes', ...samples];
const themeAsset = /\.(?:css|json|avif|gif|ico|jpe?g|png|svg|webp|woff2?)$/i;
const themeId = /^[a-zA-Z0-9_-]+$/;
const route = '/games/my_bingo/bingo_app.html';
const cleanPath = name => typeof name === 'string' && !/[\\\x00-\x1f\x7f]/.test(name) &&
  name.split('/').every(part => part && !part.startsWith('.'));

function managed(name) {
  if (!cleanPath(name)) return false;
  return name === 'bingo_app.html' || samples.includes(name) ||
    (name.startsWith('css/') && name.endsWith('.css')) ||
    (name.startsWith('js/') && name.endsWith('.js')) ||
    (name.startsWith('themes/') && themeAsset.test(name) && !name.endsWith('/orig-theme.css'));
}

function localFiles(target, source) {
  const files = [];
  const shipped = new Set(source.filter(item => item.name.startsWith('themes/'))
    .map(item => item.name.split('/')[1]));
  function readTheme(folder) {
    inspectAncestors(path.join(target, folder));
    for (const entry of fs.readdirSync(path.join(target, folder), {withFileTypes: true})) {
      const name = folder + '/' + entry.name;
      if (!cleanPath(name)) continue;
      if (entry.isDirectory()) readTheme(name);
      else if (entry.isFile()) files.push(current(target, name));
    }
  }
  const themes = path.join(target, 'themes');
  if (exists(themes)) {
    inspectAncestors(themes);
    const manifest = 'themes/manifest.json';
    if (exists(path.join(target, manifest)) && !source.some(item => item.name === manifest)) {
      files.push(current(target, manifest));
    }
    for (const entry of fs.readdirSync(themes, {withFileTypes: true})) {
      if (!entry.isDirectory() || !themeId.test(entry.name) || shipped.has(entry.name)) continue;
      const folder = 'themes/' + entry.name;
      if (exists(path.join(target, folder, 'theme.json'))) readTheme(folder);
    }
  }
  const oldTracked = new Set(execFileSync('git', ['-C', target, 'ls-files', '-z', '--', 'fixtures', 'wordlists'],
    {encoding: 'utf8'}).split('\0'));
  for (const folder of ['fixtures', 'wordlists']) {
    const dir = path.join(target, folder);
    if (!exists(dir)) continue;
    inspectAncestors(dir);
    for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
      const name = folder + '/' + entry.name;
      if (entry.isFile() && cleanPath(name) && name.endsWith('.txt') && !oldTracked.has(name) &&
          !samples.includes(name)) files.push(current(target, name));
    }
  }
  return files;
}

async function migrate(target, backups, items) {
  let archive;
  await runTransaction({
    name: 'My Bingo checkout migration',
    admit() {},
    isCurrent: () => false,
    build(registerCleanup) {
      const stage = fs.mkdtempSync(path.join(path.dirname(target), '.my-bingo-stage-'));
      registerCleanup(() => fs.rmSync(stage, {recursive: true, force: true}));
      const candidate = path.join(stage, 'runtime');
      publish(candidate, items, '.my-bingo-file-');
      return {value: candidate};
    },
    install(candidate, recover) {
      archive = privateDirectory(backups, 'legacy-');
      const saved = path.join(archive, 'checkout');
      recover(() => {
        if (!exists(saved)) return;
        if (exists(target)) fs.renameSync(target, path.join(archive, 'failed-runtime'));
        fs.renameSync(saved, target);
      });
      fs.renameSync(target, saved);
      fs.renameSync(candidate, target);
    },
    verify() {
      if (items.some(item => !matches(current(target, item.name), item))) {
        throw Error('Migrated My Bingo runtime failed verification');
      }
    },
  }).catch(error => {
    if (!archive) throw error;
    throw Error(error.message + '\nMigration archive: ' + archive, {cause: error});
  });
  return archive;
}

async function deploy({repo = path.join(path.dirname(installerRepo), 'my_bingo'),
  webroot = process.env.UTILITIES_WEBROOT_DIR || path.join(os.homedir(), 'webroot'),
  backups = path.join(os.homedir(), '.utilities-deploy-backups', 'my-bingo'),
  dryRun, check, rollback, migrateCheckout} = {}) {
  if ([dryRun, check, Boolean(rollback)].filter(Boolean).length > 1 ||
      (migrateCheckout && (check || rollback))) throw Error('Incompatible deployment options');
  repo = rollback ? canonicalPath(repo) : fs.realpathSync.native(repo);
  webroot = canonicalPath(externalDirectory(path.resolve(webroot), repo));
  backups = canonicalPath(externalDirectory(path.resolve(backups), repo));
  if (overlaps(webroot, backups)) throw Error('My Bingo backups must be outside webroot');
  if ([webroot, backups].some(dir => overlaps(dir, repo) || overlaps(dir, installerRepo))) {
    throw Error('My Bingo destinations must be outside both source repositories');
  }
  const target = path.join(webroot, 'games', 'my_bingo');
  inspectAncestors(target);
  const legacy = exists(path.join(target, '.git'));
  if (legacy && !migrateCheckout) throw Error('Existing checkout requires --migrate-checkout');
  if (!legacy && migrateCheckout) throw Error('No legacy My Bingo checkout to migrate');
  const desired = rollback ? loadSnapshot(backups, rollback, {name: 'My Bingo', managed})
    : committedInventory(repo, {name: 'My Bingo', paths: sourcePaths, managed, required});
  if (!rollback && !dryRun && !check) verifyDeployment(repo, sourcePaths,
    ['tools/deploy_my_bingo.mjs', 'tools/static_copy_deployment.mjs', 'tools/transaction.mjs'], {include:managed,
      snapshot:desired.map(item => ({...item, permissions:item.mode}))});
  if (migrateCheckout) {
    inspectAncestors(path.join(target, '.git'));
    const local = localFiles(target, desired);
    if (dryRun) {
      console.log(`Dry run: archive legacy checkout and install ${desired.length} runtime files, preserving ${local.length} local files`);
      return;
    }
    const archive = await migrate(target, backups, [...desired, ...local]);
    console.log('My Bingo deployed to ' + route + '\nLegacy checkout: ' + archive);
    return;
  }
  await deployStaticCopy({name: 'My Bingo', route, target, backups, desired, dryRun, check, rollback,
    stagePrefix: '.my-bingo-file-'});
}

const options = {};
try {
  const args = process.argv.slice(2);
  for (let index = 0; index < args.length; index++) {
    const arg = args[index];
    if (arg === '--help') {
      console.log('Usage: node tools/deploy_my_bingo.mjs [--dry-run | --check | --rollback BACKUP] [--migrate-checkout] [--repo DIR] [--webroot DIR] [--backups DIR]');
      process.exit(0);
    }
    if (arg === '--dry-run') options.dryRun = true;
    else if (arg === '--check') options.check = true;
    else if (arg === '--migrate-checkout') options.migrateCheckout = true;
    else if (['--repo', '--webroot', '--backups', '--rollback'].includes(arg) &&
      args[index + 1] && !args[index + 1].startsWith('--')) options[arg.slice(2)] = args[++index];
    else throw Error('Unknown or incomplete option: ' + arg);
  }
  await deploy(options);
} catch (error) {
  console.error('My Bingo deployment failed: ' + error.message);
  process.exitCode = 1;
}
