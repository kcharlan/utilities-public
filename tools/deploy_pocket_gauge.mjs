#!/usr/bin/env node
// Direct-copy installer for the standalone Pocket Gauge flashlight comparison page.
import {runCalculatorPageDeployment} from './calculator_page_deployment.mjs';

runCalculatorPageDeployment({
  filename: 'pocket-gauge.html', label: 'Pocket Gauge', backupName: 'pocket-gauge',
  script: 'deploy_pocket_gauge.mjs',
});
