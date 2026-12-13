#!/usr/bin/env node
// Direct-copy installer for the standalone Annuity Studio calculator page.
import {runCalculatorPageDeployment} from './calculator_page_deployment.mjs';

runCalculatorPageDeployment({
  filename: 'annuity-studio.html', label: 'Annuity Studio', backupName: 'annuity-studio',
  script: 'deploy_annuity_studio.mjs',
});
