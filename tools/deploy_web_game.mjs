import {printWebGameUsage, runWebGameDeployment} from './web_game_deployment.mjs';

const games = new Map([
  ['gorilla', {name: 'Gorilla.BAS Reimagined'}],
  ['multibody_sim', {name: 'Multibody Gravity Lab'}],
  ['the_last_legionary', {
    name: 'The Last Legionary',
    paths: [
      'game.js', 'style.css', 'victory.css', 'title.woff2', 'ui.woff2',
      'cover.png', 'arena.png', 'orbit.png', 'bridge.png', 'blockade.png',
      'duelist.png', 'bruiser.png', 'phantom.png', 'warden.png',
      'CREDITS.txt', 'three-license.txt', 'barlow-license.txt', 'rajdhani-license.txt',
      'assets/faces/LeePerrySmith_License.txt', 'assets/capital/parts/License.txt',
      'Outpost Nine.html', 'index.html',
    ],
  }],
]);
const [directory, ...args] = process.argv.slice(2);
const choices = [...games.keys()];
const command = 'tools/deploy_web_game.mjs <' + choices.join('|') + '>';
const backupOption = '--backup-root';

if (directory === '--help') {
  printWebGameUsage(command, backupOption);
} else if (!games.has(directory)) {
  console.error('Unknown game. Specify ' + choices.join(' or ') + '. See --help.');
  process.exitCode = 1;
} else {
  await runWebGameDeployment({directory, ...games.get(directory), backupOption}, command, args);
}
