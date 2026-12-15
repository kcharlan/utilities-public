const { defineConfig } = require('@playwright/test');

module.exports = defineConfig({
  testDir: './tests',
  testMatch: ['browser.spec.js', 'drawdown.browser.spec.js', 'ai-model-timeline.browser.spec.js', 'offline.browser.spec.js', 'annuity-studio.browser.spec.js', 'pocket-gauge.browser.spec.js'],
  use: {
    baseURL: 'http://127.0.0.1:4174',
  },
  webServer: {
    command: './node_modules/.bin/http-server . -a 127.0.0.1 -p 4174 -c-1',
    url: 'http://127.0.0.1:4174',
    reuseExistingServer: false,
  },
});
