import {printWebGameUsage, runWebGameDeployment} from './web_game_deployment.mjs';

const games = new Map([
  ['gorilla', 'Gorilla.BAS Reimagined'],
  ['multibody_sim', 'Multibody Gravity Lab'],
]);
const [directory, ...args] = process.argv.slice(2);
const command = 'tools/deploy_web_game.mjs <gorilla|multibody_sim>';
const backupOption = '--backup-root';

if (directory === '--help') {
  printWebGameUsage(command, backupOption);
} else if (!games.has(directory)) {
  console.error('Unknown game. Specify gorilla or multibody_sim. See --help.');
  process.exitCode = 1;
} else {
  await runWebGameDeployment({directory, name: games.get(directory), backupOption}, command, args);
}
