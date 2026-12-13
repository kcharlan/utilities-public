const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const vm = require('node:vm');

const file = path.resolve(__dirname, '../../annuity-studio.html');
const url = pathToFileURL(file).href;
const html = fs.readFileSync(file, 'utf8');
const scripts = html.split('<script id="calculations">');
assert.equal(scripts.length, 2, 'Expected exactly one calculations script in annuity-studio.html');
const src = scripts[1].split('</script>')[0];
assert.ok(
  src.trim() && scripts[1].includes('</script>') && !src.includes('<script'),
  'Empty or unclosed calculations script',
);

const calc = vm.runInNewContext(src + ';calculate');
const close = (a, b) => assert.ok(Math.abs(a - b) < 1e-6 * Math.max(1, Math.abs(b)), a + ' != ' + b);
const base = { price: 250000, pay: 1650, term: 20, f: 12, d: 0, solve: 'rate', basis: null, tax: 24 };
const { dated, addMonths, cents, meetsTarget } = vm.runInNewContext(
  src + ';({dated,addMonths,cents,meetsTarget})',
);
const quote = {
  ...base,
  purchase: '2023-01-31',
  first: '2024-02-29',
  timing: 'custom',
  price: 10000,
  pay: 1000,
  tax: 0,
};

module.exports = { file, url, src, vm, calc, close, base, quote, dated, addMonths, cents, meetsTarget };
