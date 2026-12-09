import {runWebGameDeployment} from './web_game_deployment.mjs';

const rootFiles = ['index.html', 'script.js', 'skins.js', 'style.css'];

function managed(file) {
  if (typeof file !== 'string' || /[\x00-\x1f\x7f]/.test(file)) return false;
  if (rootFiles.includes(file)) return true;
  const match = /^skins\/[a-z0-9_-]+\/([A-Za-z0-9_.-]+)$/.exec(file);
  return Boolean(match && (match[1] === 'skin.js' || match[1].toLowerCase().endsWith('.png')));
}

await runWebGameDeployment({
  directory: 'rps_screen',
  name: 'RPS Screen',
  backupName: 'rps-screen',
  paths: [...rootFiles, 'skins'],
  required: [...rootFiles, 'skins/classic/skin.js'],
  managed,
}, 'tools/deploy_rps_screen.mjs', process.argv.slice(2));
