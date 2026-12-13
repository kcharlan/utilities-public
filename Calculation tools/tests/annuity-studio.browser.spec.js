const { test, expect } = require('@playwright/test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { file, url, src, vm, close, dated, quote } = require('./helpers/annuity-studio');

// Install guards on the context before any page, including secondary tabs.
function scenario(title, run) {
  test(title, async ({ browser, baseURL }) => {
    test.setTimeout(120_000);
    const errors = [],
      blocked = [],
      contexts = new Set();
    const output = fs.mkdtempSync(path.join(os.tmpdir(), 'annuity-'));
    async function newContext(options = {}, origin = null) {
      const context = await browser.newContext({ ...options, offline: !origin, serviceWorkers: 'block' });
      contexts.add(context);
      context.once('close', () => contexts.delete(context));
      context.on('page', (page) => {
        page.on('pageerror', (error) => errors.push(error.message));
        page.on('console', (message) => {
          if (message.type() === 'error') errors.push(message.text());
        });
      });
      await context.route('**/*', (route) => {
        const target = new URL(route.request().url());
        if (['file:', 'blob:', 'data:'].includes(target.protocol) || target.origin === origin)
          return route.continue();
        blocked.push(target.href);
        return route.abort();
      });
      return context;
    }
    const newPage = async (options) => (await newContext(options)).newPage();
    try {
      await run({ newPage, newContext, output, baseURL });
    } finally {
      try {
        // Closing an owned context also closes all its pages and removes downloads.
        await Promise.all([...contexts].map((context) => context.close()));
      } finally {
        fs.rmSync(output, { recursive: true, force: true });
        assert.deepEqual(errors, []);
        expect(blocked).toEqual([]);
      }
    }
  });
}

const key = 'annuityStudio.library.v1';
const raw = (p) => p.evaluate((k) => localStorage.getItem(k), key);
const saved = async (p) => JSON.parse(await raw(p)).scenarios;
const wait = (p) => p.waitForFunction(() => !document.querySelector('main').inert);
async function click(p, id) {
  await p.click(id);
  await wait(p);
}
async function download(p, selector) {
  const [d] = await Promise.all([p.waitForEvent('download'), p.click(selector)]);
  return fs.readFileSync(await d.path(), 'utf8');
}
async function upload(p, data) {
  await p.setInputFiles('#importFile', {
    name: 'offers.json',
    mimeType: 'application/json',
    buffer: Buffer.from(typeof data === 'string' ? data : JSON.stringify(data)),
  });
  await p.waitForFunction(() => document.querySelector('#libraryMessage').textContent !== 'Reading file…');
}

async function respond(p, selector, answer) {
  const dialog = p.waitForEvent('dialog', { timeout: 2000 });
  const action = p.click(selector);
  const d = await dialog;
  if (answer === false) await d.dismiss();
  else await d.accept(typeof answer === 'string' ? answer : undefined);
  await action;
}
async function resetExample(p) {
  const old = await p.inputValue('#price');
  await respond(p, '#reset', false);
  assert.equal(await p.inputValue('#price'), old);
  await respond(p, '#reset', true);
  assert.equal(await p.inputValue('#price'), '250,000');
  assert.equal(await p.inputValue('#pay'), '1,650');
  assert.equal(await p.inputValue('#solve'), 'rate');
  assert.equal(await p.inputValue('#due'), '0');
}
async function themeSwitch({ newPage, output }) {
  const p = await newPage({ offline: true, colorScheme: 'dark', viewport: { width: 1360, height: 940 } });

  const theme = p.getByRole('combobox', { name: 'Appearance' });
  async function checkTheme(choice, scheme) {
    await p.waitForFunction(
      ([choice, scheme]) =>
        document.querySelector('#theme').value === choice &&
        getComputedStyle(document.documentElement).colorScheme === scheme,
      [choice, scheme],
    );
    assert.equal(
      await p.evaluate(() => getComputedStyle(document.body).backgroundColor),
      scheme === 'dark' ? 'rgb(13, 26, 37)' : 'rgb(243, 246, 248)',
    );
    await p.evaluate(() => {
      function contrast(a, b, limit, label) {
        function luminance(s) {
          const [r, g, b] = s
            .match(/\d+/g)
            .map(Number)
            .map((x) => x / 255)
            .map((x) => (x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4));
          return 0.2126 * r + 0.7152 * g + 0.0722 * b;
        }
        const l = luminance(a),
          r = luminance(b);
        if ((Math.max(l, r) + 0.05) / (Math.min(l, r) + 0.05) < limit)
          throw Error(label + ' ' + a + ' against ' + b);
      }
      for (const selector of [
        'body',
        '#theme',
        '.field',
        '#solve',
        '.primary',
        '.stat small',
        'th',
        'tfoot td',
        '#error',
        'dialog',
        '.tip',
        '#chart text',
        '#chart path[stroke-width="2.8"]',
      ]) {
        const el = document.querySelector(selector),
          style = getComputedStyle(el);
        let parent = el;
        while (getComputedStyle(parent).backgroundColor === 'rgba(0, 0, 0, 0)') parent = parent.parentElement;
        const bg = getComputedStyle(parent).backgroundColor;
        if (el.matches('path')) contrast(style.stroke, bg, 3, selector);
        else contrast(el.matches('text') ? style.fill : style.color, bg, 4.5, selector);
        if (el.matches('.field,#solve,#theme')) contrast(style.borderColor, bg, 3, selector);
      }
    });
  }
  await p.goto(url);
  await checkTheme('system', 'dark');
  await expect(theme).toHaveAccessibleDescription('', { timeout: 1000 });
  await p.keyboard.press('Tab');
  assert.ok(
    await theme.evaluate(
      (el) => el.matches(':focus-visible') && parseInt(getComputedStyle(el).outlineWidth) >= 2,
    ),
  );
  await p.keyboard.press('l');
  await checkTheme('light', 'light');
  await p.reload();
  await checkTheme('light', 'light');
  await p.emulateMedia({ colorScheme: 'light' });
  await p.emulateMedia({ colorScheme: 'dark' });
  await checkTheme('light', 'light');
  await theme.selectOption('system');
  await checkTheme('system', 'dark');
  await p.fill('#price', '200000');
  const results = () =>
    p.evaluate(() => [
      document.activeElement.id,
      document.querySelector('#price').value,
      document.querySelector('#stats').textContent,
      document.querySelector('table').textContent,
    ]);
  const before = await results();
  await p.emulateMedia({ colorScheme: 'light' });
  await checkTheme('system', 'light');
  assert.deepEqual(await results(), before);
  await theme.selectOption('dark');
  await resetExample(p);
  await checkTheme('dark', 'dark');
  await p.screenshot({ path: output + '/desktop.png', fullPage: true });
  await p.emulateMedia({ media: 'print' });
  assert.ok(
    await p.evaluate(() => document.querySelector('#chart').viewBox.baseVal.width > 0),
    'Chart needs scalable coordinates when the paper size changes',
  );
  assert.deepEqual(
    await p.evaluate(() => [
      getComputedStyle(document.documentElement).colorScheme,
      getComputedStyle(document.body).backgroundColor,
      getComputedStyle(document.querySelector('stop')).stopColor,
    ]),
    ['light', 'rgb(255, 255, 255)', 'rgb(0, 121, 108)'],
  );
  assert.ok((await p.pdf({ path: output + '/dark.pdf' })).length > 5000);
  await p.emulateMedia({ media: 'screen', colorScheme: 'light' });
  await checkTheme('dark', 'dark');
  await p.evaluate(() => localStorage.setItem('annuityStudio.theme', 'bad'));
  await p.reload();
  await checkTheme('system', 'light');
  await p.evaluate(() => {
    localStorage.setItem('annuityStudio.theme', 'dark');
    dispatchEvent(new StorageEvent('storage', { key: 'annuityStudio.theme' }));
  });
  await checkTheme('dark', 'dark');
  await p.evaluate(() => {
    localStorage.removeItem('annuityStudio.theme');
    dispatchEvent(new StorageEvent('storage'));
  });
  await checkTheme('system', 'light');
  await p.addInitScript(() =>
    Object.defineProperty(window, 'localStorage', {
      get() {
        throw Error('blocked');
      },
    }),
  );
  await p.reload();
  await theme.selectOption('dark');
  await checkTheme('dark', 'dark');
  assert.ok(await p.isVisible('#themeStatus'));
  await expect(theme).toHaveAccessibleDescription('Appearance is saved for this session only.');
  await p.setViewportSize({ width: 320, height: 850 });
  assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await p.screenshot({ path: output + '/narrow.png', fullPage: true });
  assert.ok(
    await p.evaluate(() =>
      [...document.querySelectorAll('.stat b')].every(
        (el) => el.offsetHeight <= parseFloat(getComputedStyle(el).lineHeight) + 1,
      ),
    ),
    'Example values must fit on one line',
  );
}
async function datedScreen({ newPage, output }) {
  const p = await newPage({ offline: true, viewport: { width: 1360, height: 940 } });

  await p.goto(url);
  await p.fill('#purchase', '2023-01-31', { timeout: 2000 });
  assert.equal(await p.inputValue('#first'), '2023-02-28');
  await p.focus('#plot');
  await p.keyboard.press('Home');
  await p.keyboard.press('ArrowRight');
  await p.keyboard.press('ArrowRight');
  assert.match(await p.innerText('#tip'), /2023-03-28 · 2 months/);
  await p.keyboard.press('Home');
  await p.setViewportSize({ width: 1290, height: 940 });
  await p.evaluate(
    () => new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))),
  );
  assert.ok(await p.isVisible('#tip'), 'Resizing must preserve keyboard inspection');
  assert.match(await p.innerText('#tip'), /Purchase/);
  await p.selectOption('#due', { label: 'Two periods later' }, { timeout: 2000 });
  for (const [f, date] of [
    ['12', '2023-03-31'],
    ['4', '2023-07-31'],
    ['2', '2024-01-31'],
    ['1', '2025-01-31'],
  ]) {
    await p.selectOption('#freq', f);
    assert.equal(await p.inputValue('#first'), date);
  }
  await p.selectOption('#freq', '12');
  await p.fill('#purchase', '2026-12-13');
  assert.equal(await p.inputValue('#first'), '2027-02-13');
  await p.focus('#plot');
  await p.keyboard.press('ArrowRight');
  assert.match(await p.innerText('#tip'), /Payment 1 · 2027-02-13 · 2 months/);
  await p.fill('#scenarioName', 'Delayed start');
  await p.click('#save');
  await p.waitForFunction(() => !document.querySelector('main').inert);
  await p.reload();
  await p.click('#showSaved');
  await p.locator('#records article').first().getByText('Open', { exact: true }).click();
  assert.equal(await p.innerText('#due option:checked'), 'Two periods later');
  assert.equal(await p.inputValue('#first'), '2027-02-13');
  assert.match(await p.innerText('#summaryRows'), /Two periods later/);
  assert.throws(() => dated({ ...quote, timing: 'two', first: '2023-02-28' }), /Match the first date/);
  await p.fill('#purchase', '2023-01-31');
  await p.selectOption('#due', '0');
  await p.selectOption('#freq', '4');
  assert.equal(await p.inputValue('#first'), '2023-04-30');
  await p.fill('#first', '2024-01-31');
  assert.equal(await p.inputValue('#due'), 'custom');
  await p.selectOption('#freq', '12');
  assert.equal(await p.inputValue('#first'), '2024-01-31');
  await p.fill('#term', '1.25');
  await p.fill('#pay', '1000');
  await p.fill('#price', '10000');
  assert.match(await p.innerText('#strip'), /2024-10-31/);
  const csv = async () => {
    const [download] = await Promise.all([p.waitForEvent('download'), p.click('#csv')]);
    return fs
      .readFileSync(await download.path(), 'utf8')
      .replaceAll('"', '')
      .split('\r\n');
  };
  const payments = await csv();
  assert.match(payments[2], /^2,2024-02-29,1000.00,/);
  assert.match(payments.at(-1), /^Total,,15000.00,/);
  await p.click('#periods button:last-child');
  const annual = await csv();
  assert.match(annual[1], /^1,2024-01-31,12000.00,/);
  assert.match(annual[2], /^2,2025-01-31,3000.00,/);
  // Elapsed labels use the payout frequency. Keep the underlying dated geometry exact.
  await p.focus('#plot');
  await p.keyboard.press('ArrowRight');
  assert.match(await p.innerText('#tip'), /2024-01-31.*12 months\n1 year/);
  assert.equal(await p.evaluate(() => data.events[1].days), 365);
  const bounds = await p.locator('#plot').boundingBox();
  await p.mouse.move(bounds.x + 57 + ((bounds.width - 73) * 365) / 790, bounds.y + 30);
  assert.match(await p.innerText('#tip'), /2024-01-31/);
  async function report(name, first) {
    for (const media of ['screen', 'print']) {
      await p.emulateMedia({ media });
      const report = await p.innerText('.report');
      assert.ok(report.includes('2023-01-31') && report.includes(first));
      assert.match(report, name === 'deferred' ? /12 months/ : /0 years/);
      assert.doesNotMatch(await p.innerText('#dates'), /days/);
      if (media === 'print') assert.ok((await p.pdf({ path: output + '/' + name + '.pdf' })).length > 5000);
      else await p.screenshot({ path: output + '/' + name + '.png', fullPage: true });
    }
    await p.emulateMedia({ media: 'screen' });
  }
  await report('deferred', '2024-01-31');
  await p.selectOption('#due', '1');
  await p.selectOption('#freq', '1');
  await p.fill('#term', '1');
  assert.match(await p.innerText('#stats'), /Unavailable/);
  assert.doesNotMatch(await p.innerText('#stats'), /1 payments/);
  await p.focus('#plot');
  await p.keyboard.press('Home');
  assert.match(await p.innerText('#tip'), /Purchase/);
  await p.keyboard.press('ArrowRight');
  assert.match(await p.innerText('#tip'), /Payment 1/);
  assert.match(await p.innerText('#tip'), /0 years/);
  assert.match(
    await p.innerText('#tip'),
    /Unavailable\. .+/,
    'Missing remaining value needs an explanation in the chart readout',
  );
  await report('same-day', '2023-01-31');
  await p.selectOption('#solve', 'term');
  await p.fill('#rate', '0');
  await p.fill('#pay', '10000.0000000000001');
  assert.match(await p.innerText('#error'), /exceed/);
  assert.equal(await p.locator('tbody tr').count(), 0);
  assert.ok(await p.isDisabled('#print'));
  assert.equal(await p.innerText('#stats'), '');
  await p.fill('#purchase', '2021-01-01');
  await p.fill('#first', '2023-01-01');
  await p.selectOption('#solve', 'price');
  await p.fill('#pay', '25.00125');
  await p.fill('#rate', '-50');
  assert.match(await p.innerText('#note'), /\$100\.01 purchase/);
  assert.equal(await p.inputValue('#price'), '100.01');
  await p.selectOption('#solve', 'rate');
  await p.fill('#purchase', '2026-12-13');
  await p.selectOption('#due', '0');
  for (const [f, term, period, normalized] of [
    ['12', '8.16666667', '98 months', '8 years 2 months'],
    ['4', '2.25', '9 quarters', '2 years 3 months'],
    ['2', '2.5', '5 half-years', '2 years 6 months'],
    ['1', '3', '3 years', ''],
  ]) {
    await p.selectOption('#freq', f);
    await p.fill('#term', term);
    await p.focus('#plot');
    await p.keyboard.press('End');
    const tip = await p.innerText('#tip'),
      axis = await p.locator('#chart text').allTextContents();
    assert.ok(tip.includes(period + '\n' + normalized), tip);
    assert.ok(axis.includes(period) && (!normalized || axis.includes(normalized)), axis.join('|'));
    assert.doesNotMatch(tip + axis.join(' '), /days/);
  }
  await p.selectOption('#freq', '12');
  await p.fill('#term', '36.41666667');
  await p.focus('#plot');
  await p.keyboard.press('Home');
  await p.keyboard.press('End');
  assert.match(await p.innerText('#tip'), /437 months\n36 years 5 months/);
  await p.fill('#first', '2027-01-16');
  await p.focus('#plot');
  await p.keyboard.press('Home');
  await p.keyboard.press('ArrowRight');
  assert.match(await p.innerText('#tip'), /1 month 3 days/);
}
async function compareQuotes({ newPage, output }) {
  const p = await newPage({ offline: true, viewport: { width: 1280, height: 900 } });
  p.setDefaultTimeout(5000);
  await p.goto(url);
  const key = 'annuityStudio.library.v1';
  const scenarios = [
    ['Quarterly', '600', '100', 4, '2025-01-01', '2'],
    ['Semiannual', '700', '200', 2, '2025-02-01', '2'],
    ['Annual', '100', '1', 1, '2025-04-01', '1'],
    ['=Same, "day"', '5', '1', 1, '2025-04-01', '1'],
  ].map(([name, price, pay, f, first, term], i) => ({
    name,
    id: '0000000' + i + '-1234-4123-8123-123456789abc',
    updatedAt: '2024-12-01T00:00:00.000Z',
    type: 'term',
    company: 'Offer ' + i,
    product: 'Level',
    quoteDate: '2024-11-01',
    notes: i ? '' : 'Line 1\n"Line 2"',
    inputs: {
      price,
      pay,
      f,
      first,
      term,
      tax: '20',
      basis: '0',
      timing: 'custom',
      purchase: i === 3 ? first : '2024-12-01',
      solve: 'rate',
    },
  }));
  async function replace(records) {
    await p.evaluate(
      ([k, scenarios]) => {
        localStorage.setItem(k, JSON.stringify({ format: 'annuity-studio', version: 1, scenarios }));
        dispatchEvent(new StorageEvent('storage', { key: k }));
      },
      [key, records],
    );
  }
  const csv = async (selector) => {
    const [d] = await Promise.all([p.waitForEvent('download'), p.click(selector)]);
    return fs.readFileSync(await d.path(), 'utf8');
  };
  await replace(scenarios);
  await p.click('#showSaved');
  const summaries = [];
  for (let i = 0; i < 4; i++) {
    await p.locator('#records article').nth(i).getByText('Open', { exact: true }).click();
    summaries.push(await p.locator('#summaryRows dd').allTextContents());
    if (!i) {
      const result = await csv('#summaryCSV');
      assert.ok(
        result.includes('"Net receipts","640.00"') && result.includes('"Monthly equivalent","33.33"'),
      );
      await p.screenshot({ path: output + '/summary.png', fullPage: true });
      await p.pdf({ path: output + '/summary.pdf' });
    }
    await p.click('#showSaved');
  }
  assert.ok(await p.isDisabled('#print'));
  for (const i of [3, 1, 2, 0]) await p.locator('#records input').nth(i).check();
  await p.click('#showCompare');
  const matrix = p.locator('.matrix');
  assert.deepEqual(
    await p.evaluate(() => {
      const host = document.createElement('div');
      document.body.append(host);
      const release = inspectableChart(
        host,
        'testLegend',
        'Legend',
        [0, 1],
        Array.from({ length: 6 }, (_, i) => ({ label: String(i), values: [0, i] })),
        [0, 1],
      );
      const style = (el) => ['stroke', 'stroke-width', 'stroke-dasharray'].map((k) => el?.getAttribute(k));
      const legend = host.querySelectorAll('.legend path'),
        series = host.querySelectorAll('.plot path[stroke-width="2.5"]');
      if (legend.length !== 6 || series.length !== 6)
        throw Error('Expected six samples and six paths, got ' + legend.length + ' and ' + series.length);
      const errors = [...series].flatMap((line, i) =>
        String(style(line)) === String(style(legend[i])) ? [] : [i + 1],
      );
      release();
      host.remove();
      return errors;
    }),
    [],
    'Legend samples must match each plotted stroke',
  );
  for (let i = 0; i < 4; i++)
    assert.deepEqual(
      await matrix.locator('tbody td:nth-child(' + (i + 2) + ')').allTextContents(),
      summaries[i],
    );
  const row = (label) =>
    matrix.getByRole('rowheader', { name: label, exact: true }).locator('..').locator('td').allTextContents();
  assert.deepEqual(await row('Annual income'), ['$400.00', '$400.00', '$1.00', '$1.00']);
  assert.deepEqual(await row('After-tax net gain'), ['$40.00', '−$60.00', '−$99.20', '−$4.20']);
  assert.match((await row('Annual IRR'))[3], /Unavailable\. .+/);
  assert.match((await row('Gross break-even'))[0], /Payment 6 on 2026-04-01/);
  assert.equal((await row('After-tax break-even'))[1], 'Not reached');
  const firstPair = await p.locator('#leads h3 + p').allTextContents();
  for (const text of firstPair)
    assert.deepEqual(text.match(/\d{4}-\d\d-\d\d/g), [
      '2025-02-01',
      '2025-07-01',
      '2025-08-01',
      '2026-01-01',
      '2026-02-01',
      '2026-07-01',
      '2026-08-01',
    ]);
  assert.equal(firstPair.length, 2);
  assert.match(await p.innerText('#leads'), /No reversal/);
  const result = await csv('#comparisonCSV');
  assert.ok(
    result.includes('"\'=Same, ""day"""') &&
      result.includes('"Line 1\n""Line 2"""') &&
      result.includes('"40.00","-60.00","-99.20","-4.20"'),
  );
  for (const [id, a, b] of [
    ['grossTime', '100.00', '200.00'],
    ['netTime', '80.00', '160.00'],
  ]) {
    const plot = p.locator('#' + id),
      read = () => p.innerText('#' + id + 'Reading');
    await plot.scrollIntoViewIfNeeded();
    await plot.focus();
    await p.keyboard.press('Home');
    await p.keyboard.press('ArrowRight');
    const text = await read();
    assert.ok(
      text.includes('2025-01-01') &&
        text.includes('Quarterly · 00000000 $' + a) &&
        text.includes('Semiannual · 00000001 $0.00'),
    );
    await p.keyboard.press('End');
    assert.ok((await read()).includes('Annual · 00000002 $' + (id === 'grossTime' ? '1.00' : '0.80')));
    const rect = await plot.boundingBox();
    await p.mouse.move(rect.x + 65 + ((rect.width - 77) * 62) / 669, rect.y + 50);
    assert.ok(
      (await read()).includes('2025-02-01') && (await read()).includes('Semiannual · 00000001 $' + b),
    );
    assert.match(await plot.locator('path[stroke-width="2.5"]').first().getAttribute('d'), /H[\d.]+V/);
  }
  await p.screenshot({ path: output + '/comparison.png', fullPage: true });
  await p.emulateMedia({ media: 'print' });
  assert.equal(await p.locator('.paper table:visible').count(), 2);
  assert.equal(
    await p.locator('#netTime').evaluate((el) => getComputedStyle(el).outlineStyle),
    'none',
    'Focus ring should not print',
  );
  assert.deepEqual(await p.locator('.paper thead th:first-child').allTextContents(), ['Metric', 'Metric']);
  assert.equal(
    await p.locator('.paper table + table').evaluate((el) => getComputedStyle(el).breakBefore),
    'page',
  );
  assert.ok((await p.pdf({ path: output + '/comparison.pdf' })).length > 5000);
  await p.emulateMedia({ media: 'screen', colorScheme: 'dark' });
  await p.setViewportSize({ width: 320, height: 840 });
  assert.ok(
    await matrix.evaluate((el) => {
      const header = el.querySelector('tbody th'),
        left = header.getBoundingClientRect().left;
      el.scrollLeft = 500;
      return (
        el.scrollLeft > 0 &&
        left === header.getBoundingClientRect().left &&
        document.documentElement.scrollWidth <= innerWidth
      );
    }),
  );
  await p.screenshot({ path: output + '/narrow-comparison.png', fullPage: true });
  await p.click('#choose');
  await p.locator('#records input').last().uncheck();
  // Keep a surviving source linked. Deleting an open source detaches the draft,
  // and another external change would then require deliberate conflict resolution.
  await p.locator('#records article').nth(1).getByText('Open', { exact: true }).click();
  await p.click('#showCompare');
  assert.equal(await matrix.locator('thead th').count(), 4);
  await replace([{ ...scenarios[0], inputs: { ...scenarios[0].inputs, pay: '150' } }, scenarios[1]]);
  assert.deepEqual(await row('Total payments'), ['$1,200.00', '$800.00']);
  await replace([scenarios[1]]);
  assert.ok(await p.isHidden('#comparisonReport'));
  assert.ok((await p.isDisabled('#print')) && (await p.isDisabled('#comparisonCSV')));
  await p.click('#choose');
  assert.equal(await p.locator('#records input:checked').count(), 1);
  // On the second date A briefly leads before B's two same-day receipts.
  // The combined amount is a tie at cents. Only the next date changes the lead.
  const changes = await p.evaluate(() => {
    const make = (label, entries) => ({
      label,
      a: {
        purchase: '2025-01-01',
        rows: entries.map(([day, v]) => ({ date: '2025-01-0' + day, exact: { received: new D(v) } })),
      },
    });
    const model = timeSeries([
      make('A', [
        [1, 1],
        [2, '5.0049'],
        [3, '5.005'],
      ]),
      make('B', [
        [1, 2],
        [2, 3],
        [2, 5],
      ]),
    ]);
    return crossovers(model, 'received');
  });
  assert.deepEqual(changes, [['A', 'B', '2025-01-03 · A takes the lead']]);
}
async function longevityBoundaries({ newPage, output }) {
  const { lifeResult, ageMinimum, attained } = vm.runInNewContext(
    src + ';({lifeResult,ageMinimum,attained})',
  );
  const q = {
    purchase: '2023-01-01',
    first: '2024-01-01',
    birth: '1907-01-01',
    age: 118,
    target: '5',
    tax: '0',
    f: 1,
    timing: 'next',
    price: '100',
    pay: '105',
  };
  const a = lifeResult(q);
  assert.equal(a.cutoff, '2025-01-01');
  assert.equal(a.n, 1);
  assert.equal(a.rate, 5);
  assert.equal(a.firstTarget, 118);
  const untargeted = lifeResult({ ...q, target: undefined });
  assert.equal(untargeted.firstTarget, null);
  assert.equal(untargeted.rate, a.rate);
  assert.equal(lifeResult({ ...q, target: '0' }).firstTarget, 118);
  assert.equal(a.after, 0);
  assert.equal(a.netAfter, 0);
  assert.equal(a.before, 105);
  for (const x of [a.rows[0], a.years[0], a.totals])
    for (const k of ['net', 'free', 'taxable', 'levy', 'netReceived']) assert.equal(x[k], null);
  assert.equal(a.netRate, null);
  assert.equal(a.netTotal, null);
  assert.equal(a.netBefore, null);
  assert.equal(lifeResult({ ...q, target: '5.000000005' }).firstTarget, 119);
  assert.equal(lifeResult({ ...q, target: '10000000' }).firstTarget, 'Not reached');
  assert.equal(
    lifeResult({ ...q, first: q.purchase, timing: 'immediate', pay: '75' }).firstTarget,
    'Indeterminate',
  );
  assert.equal(lifeResult({ ...q, age: 120 }).total, 315);
  for (const change of [
    { age: 117 },
    { age: 121 },
    { age: 118.1 },
    { birth: '1904-01-01' },
    { birth: '2023-01-02' },
    { target: '-100' },
    { tax: '101' },
  ])
    assert.throws(() => lifeResult({ ...q, ...change }));
  const leap = { ...q, birth: '1904-02-29', first: '2023-02-28', timing: 'custom', age: 120 };
  assert.equal(ageMinimum(leap), 120);
  assert.equal(lifeResult(leap).cutoff, '2024-02-29');
  assert.equal(lifeResult(leap).n, 2);
  assert.equal(attained(leap.birth, '2023-02-27').months, 11);
  const limit = { ...q, birth: '9880-01-01', purchase: '9997-01-01', first: '9998-01-01', age: 119 };
  assert.throws(() => lifeResult(limit), /Age 120.*9999/);
  assert.equal(lifeResult({ ...limit, birth: '9879-01-01', age: 120 }).cutoff, '9999-01-01');
  const long = lifeResult({ ...q, purchase: '2023-01-01', birth: '2023-01-01', age: 120, price: '12500' });
  assert.equal(long.n, 119);
  assert.equal(long.total, 12495);
  const p = await newPage({ offline: true });
  await p.goto(url);
  const save = async (name) => {
    await p.fill('#scenarioName', name);
    await p.click('#save');
    await p.waitForFunction(() => !document.querySelector('main').inert);
  };
  const csv = async (id) => {
    const [d] = await Promise.all([p.waitForEvent('download'), p.click('#' + id)]);
    return fs.readFileSync(await d.path(), 'utf8');
  };
  assert.ok(await p.isDisabled('#age'));
  await save('Fixed');
  await p.fill('#term', 'bad');
  for (const accept of [false, true]) {
    p.once('dialog', (d) => (accept ? d.accept() : d.dismiss()));
    await p.selectOption('#type', 'single');
    if (!accept) {
      assert.equal(await p.inputValue('#type'), 'term');
      assert.equal(await p.inputValue('#term'), 'bad');
      assert.equal(await p.inputValue('#scenarioName'), 'Fixed');
    }
  }
  assert.ok(await p.isDisabled('#update'));
  assert.equal(await p.inputValue('#scenarioName'), '');
  for (const id of ['term', 'solve', 'basis', 'rate'])
    assert.ok((await p.isDisabled('#' + id)) && (await p.isHidden('#' + id)));
  await p.fill('#purchase', q.purchase);
  await p.selectOption('#freq', '1');
  await p.fill('#birth', q.birth);
  assert.equal(await p.inputValue('#age'), '118');
  assert.ok(await p.isHidden('#lifeReport'));
  await p.fill('#price', '100');
  assert.ok(await p.isHidden('#summary'));
  await p.fill('#pay', '105');
  assert.equal(await p.inputValue('#longevity #target'), '');
  assert.ok(await p.getByLabel('Desired annual return (optional)').isVisible());
  const gross = await p.innerText('#stats');
  assert.doesNotMatch(await csv('lifeCSV'), /First age meeting target|Desired annual return/);
  await p.fill('#target', 'bad');
  assert.ok(await p.isVisible('#targetError'));
  assert.equal(await p.innerText('#stats'), gross);
  // The callout now leads with the qualifying age and shows both rates to two decimals.
  await p.fill('#target', '0');
  assert.match(await p.innerText('#targetResult'), /Target achieved at age 118.*Desired return.*0\.00%/s);
  await p.fill('#target', '10000000');
  assert.match(await p.innerText('#targetResult'), /not reached/i);
  assert.ok(await p.isHidden('#jumpTarget'));
  assert.equal(await p.locator('.lifeGrid .targetRow').count(), 0);
  await p.fill('#target', '5');
  assert.ok(await p.isHidden('#targetError'));
  assert.equal(await p.innerText('#stats'), gross);
  assert.match(
    await p.innerText('#targetResult'),
    /Target achieved at age 118.*Desired return.*5\.00%.*Actual return.*5\.00%/s,
  );
  assert.equal(await p.locator('.lifeGrid .targetRow[aria-current=true]').count(), 1);
  assert.equal(await p.locator('#lifeNet .goalGuide').count(), 0);
  await p.focus('#ageSlider');
  await p.keyboard.press('ArrowRight');
  assert.equal(await p.inputValue('#age'), '119');
  assert.equal(await p.locator('.schedule tbody tr').count(), 2);
  for (const id of ['lifeGross', 'lifeNet']) assert.match(await p.innerText('#' + id + 'Reading'), /^119/);
  assert.equal(await p.innerText('.lifeGrid [aria-current] th'), '119');
  await p.fill('#age', '118');
  assert.equal(await p.inputValue('#ageSlider'), '118');
  assert.equal(await p.evaluate(() => data.sweep === lifeTable.sweep), true);
  await p.click('#views button:last-child');
  await p.focus('#plot');
  await p.keyboard.press('End');
  assert.match(await p.innerText('#tip'), /unknown/);
  assert.match(await p.innerText('#strip'), /unknown/);
  await p.click('#views button:first-child');
  await p.fill('#scenarioName', 'First');
  await p.click('#metadata summary');
  await p.fill('#company', 'Company');
  const result = await csv('lifeCSV');
  assert.match(result, /"First","Company"/);
  assert.match(result, /"105.00","Unavailable. Tax treatment is unknown.","0.00","0.00"/);
  assert.equal(result.split('\r\n').length, 4);
  await save('First');
  for (const prefix of ['life', 'compare']) {
    if (prefix === 'compare') {
      await p.fill('#target', '');
      assert.doesNotMatch(await p.innerText('#targetResult'), /First age/);
      assert.ok(await p.isHidden('#targetResult'));
      assert.equal(await p.locator('#lifeGross .goalGuide').count(), 0);
      await p.fill('#birth', '1906-01-01');
      await p.fill('#age', '120');
      await save('Second');
      assert.equal(await p.evaluate(() => Object.hasOwn(library.at(-1).inputs, 'target')), false);
      await p.click('#showSaved');
      for (const i of [2, 1, 0]) await p.locator('#records input').nth(i).check();
      await p.click('#showCompare');
      assert.equal(await p.inputValue('#sharedAge'), '119');
      assert.match(await p.innerText('.matrix'), /Full-term reference/);
      assert.match(await p.innerText('.matrix'), /Desired annual return.*5%/);
      assert.doesNotMatch(await p.innerText('.matrix'), /undefined%|null%/);
      assert.match(await p.innerText('#leads'), /Unavailable/);
      await p.fill('#sharedAge', '120');
      for (const id of ['compareGross', 'compareNet'])
        assert.match(await p.innerText('#' + id + 'Reading'), /^120/);
      assert.match(await csv('comparisonCSV'), /"Total payments","396000.00","315.00","210.00"/);
      await p.focus('#sharedSlider');
      await p.keyboard.press('ArrowLeft');
      assert.match(await csv('comparisonCSV'), /"Total payments","396000.00","210.00","105.00"/);
    }
    const compare = prefix === 'compare',
      age = compare ? '119' : '118';
    for (const key of ['Gross', 'Net']) {
      const id = '#' + prefix + key,
        plot = p.locator(id);
      assert.ok((await p.innerText(id + 'Reading')).startsWith(age), 'Initial reading follows selected age');
      await plot.scrollIntoViewIfNeeded();
      await plot.focus();
      await p.keyboard.press('End');
      assert.match(await p.innerText(id + 'Reading'), /^120/);
      const rect = await plot.boundingBox();
      await p.mouse.move(rect.x + 65, rect.y + 50);
      const text = await p.innerText(id + 'Reading');
      assert.ok(text.startsWith(age), text);
      assert.match(text, key === 'Gross' ? /5\.00%/ : /unknown/);
      assert.equal(await p.inputValue(compare ? '#sharedAge' : '#age'), age);
    }
    await p.screenshot({ path: output + '/' + prefix + '-life.png', fullPage: true });
    await p.emulateMedia({ media: 'print' });
    assert.ok((await p.pdf({ path: output + '/' + prefix + '-life.pdf' })).length > 5000);
    await p.emulateMedia({ media: 'screen', colorScheme: 'dark' });
    await p.setViewportSize({ width: 320, height: 850 });
    assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    await p.screenshot({ path: output + '/' + prefix + '-narrow.png', fullPage: true });
    await p.setViewportSize({ width: 1200, height: 850 });
  }
  await p.click('#choose');
  await p.locator('#records input').last().uncheck();
  await p.click('#showCompare');
  assert.equal(await p.inputValue('#sharedAge'), '119');
  await p.click('#choose');
  await p.locator('#records article').nth(1).getByText('Open', { exact: true }).click();
  assert.equal(await p.inputValue('#age'), '118');
  assert.equal(await p.inputValue('#birth'), q.birth);
  assert.equal(await p.inputValue('#target'), '5');
  await p.fill('#target', '');
  await p.click('#update');
  await p.waitForFunction(() => !document.querySelector('main').inert);
  await p.reload();
  await p.click('#showSaved');
  await p.locator('#records article').nth(1).getByText('Open', { exact: true }).click();
  assert.equal(await p.inputValue('#target'), '');
  assert.ok(await p.isVisible('#lifeReport'));
  await p.fill('#birth', limit.birth);
  await p.fill('#purchase', limit.purchase);
  await p.fill('#age', '119');
  assert.match(await p.innerText('#error'), /Age 120.*9999/);
  assert.ok(await p.isHidden('#lifeReport'));
  await p.click('#update');
  assert.match(await p.innerText('#libraryMessage'), /Age 120.*9999/);
  assert.match(
    await p.evaluate((q) => {
      try {
        lifeInputs(q, 'single');
      } catch (e) {
        return e.message;
      }
    }, limit),
    /Age 120.*9999/,
  );
  await p.evaluate(() => linkDraft(null, 'single'));
  // Synthetic monthly payments from March 2400. At 5%, 313 payments have PV 175.93, 325 have PV 179.19.
  for (const [key, value] of Object.entries({
    purchase: '2400-01-01',
    birth: '2346-04-01',
    price: '178.64',
    pay: '1',
  }))
    await p.fill('#' + key, value);
  await p.selectOption('#due', '2');
  await p.selectOption('#protection', 'installment');
  await p.fill('#target', '5');
  assert.match(await p.innerText('#targetResult'), /Target achieved at age 81.*5\.00%.*5\.03%/s);
  assert.equal(await p.innerText('#jumpTarget'), 'Jump to age 81');
  assert.match(await p.locator('#chart').textContent(), /Break-even/);
  assert.match(await p.locator('#chart').textContent(), /5\.00% target · Age 81/);
  assert.match(await p.innerText('#strip'), /2427-04-01/);
  const cashMarker = () =>
    p.evaluate(() => [
      +document.querySelector('#cashTarget').getAttribute('x1'),
      document.querySelector('#chart').viewBox.baseVal.width,
    ]);
  const [goalX, chartWidth] = await cashMarker();
  const daysTo = (date) => Date.parse(date) - Date.parse('2400-01-01');
  close(goalX, 57 + ((chartWidth - 73) * daysTo('2427-04-01')) / daysTo('2436-03-01'));
  await p.click('#views button:last-child');
  assert.equal(await p.locator('#cashTarget').count(), 0);
  await p.click('#views button:first-child');
  await p.fill('#age', '80');
  assert.equal(await p.locator('#cashTarget').count(), 0);
  assert.match(await p.innerText('#strip'), /beyond the selected age/i);
  await p.fill('#age', '81');
  const [endX, endWidth] = await cashMarker();
  close(endX, endWidth - 16);
  await p.fill('#age', '90');
  assert.ok(
    (await p.locator('#lifeGross svg text').allTextContents()).includes('5.00%'),
    'Label the dashed line at the benchmark rather than the nearby grid tick',
  );
  await p.click('#jumpTarget');
  assert.equal(await p.inputValue('#ageSlider'), '90');
  assert.equal(await p.innerText('.lifeGrid [aria-current] th'), '90');
  assert.equal(await p.innerText('.lifeGrid .targetRow th'), '81');
  assert.ok(
    await p.evaluate(() => {
      const grid = document.querySelector('.lifeGrid'),
        cell = grid.querySelector('.targetRow td:nth-child(5)').getBoundingClientRect();
      return (
        cell.top >= grid.querySelector('thead').getBoundingClientRect().bottom &&
        cell.bottom <= grid.getBoundingClientRect().bottom &&
        cell.right <= grid.getBoundingClientRect().right + 1
      );
    }),
  );
  const markers = await p.evaluate(() => {
    const svg = document.querySelector('#lifeGross svg'),
      dot = svg.querySelector('.goalPoint'),
      guide = svg.querySelector('.goalGuide');
    return [
      +dot.getAttribute('cx'),
      +dot.getAttribute('cy'),
      +guide.getAttribute('y1'),
      svg.viewBox.baseVal.width,
      svg.viewBox.baseVal.height,
    ];
  });
  close(markers[0], 65 + ((markers[3] - 77) * (81 - 54)) / (120 - 54));
  assert.ok(markers[1] < markers[2] && markers[2] < markers[4] - 30);
  await p.setViewportSize({ width: 320, height: 850 });
  await p.click('#jumpTarget');
  assert.ok(
    await p.evaluate(() => {
      const row = document.querySelector('.lifeGrid .targetRow'),
        grid = document.querySelector('.lifeGrid');
      const rate = row.querySelector('.targetRate').getBoundingClientRect();
      return (
        Math.abs(row.cells[0].getBoundingClientRect().right - rate.left) < 1 &&
        rate.right <= grid.getBoundingClientRect().right + 1
      );
    }),
    'Phone jump must show the target age and IRR side by side without a sliver of the previous column',
  );
  await p.selectOption('#due', '1');
  await p.fill('#pay', '178.64');
  assert.match(await p.innerText('#targetResult'), /indeterminate/i);
  assert.equal(await p.locator('#cashTarget').count(), 0);
  assert.ok(await p.isHidden('#jumpTarget'));
  assert.equal(await p.locator('#lifeGross .goalPoint').count(), 0);
}
async function taxExamples({ newPage, output }) {
  const crypto = require('node:crypto'),
    digest = (pairs) => crypto.createHash('sha256').update(JSON.stringify(pairs)).digest('hex');
  const api = vm.runInNewContext(
    src + ';({tableV,tableId,verifiedTable,automaticEstimate,lifeResult,taxPolicy,applyPhase,taxState,D})',
    { crypto: crypto.webcrypto, TextEncoder },
  );
  const {
    tableV,
    tableId,
    verifiedTable,
    automaticEstimate,
    lifeResult,
    taxPolicy,
    applyPhase,
    taxState,
    D,
  } = api;
  // Every age/multiple pair in https://www.irs.gov/publications/p939 Table V, December 2025.
  const verified = '2025-12/7a1a28efec3ee7ef4a03df67006fae02ab14bed4edcc5e3c146a1a8c94f5702e';
  assert.equal(tableId, verified);
  assert.equal(tableV.length, 111);
  assert.equal(digest(tableV), verified.slice(8));
  const table = await verifiedTable(tableV, verified);
  const choice = { mode: 'automatic', start: '2025-01-01', reference: verified, confirmed: true };
  const q = {
    price: '800',
    pay: '100',
    f: 12,
    purchase: '2025-01-01',
    first: '2025-02-01',
    birth: '1915-01-01',
    tax: '20',
    target: '5',
    timing: 'next',
    age: 112,
  };
  const estimate = (age, basis, pay, change = {}, option = {}) =>
    automaticEstimate(
      { ...q, first: '2025-12-31', birth: 2025 - age + '-01-01', ...change },
      new D(basis),
      new D(pay),
      { ...choice, ...option },
      table,
    );
  assert.equal(+estimate(66, 10000, 500).expected, 115200);
  for (const [age, basis, pay, expected, ratio, count, free] of [
    [65, 10800, 100, 24000, 0.45, 1, '45.00'],
    [61, 22050, 125, 34950, 0.631, 3, '236.63'],
    [65, 7938, 147, 35280, 0.225, 11, '363.83'],
  ]) {
    const r = estimate(age, basis, pay);
    assert.equal(+r.expected, expected);
    assert.equal(+r.share, ratio);
    assert.equal(r.share.times(pay * count).toFixed(2), free);
  }
  assert.equal(estimate(65, 1, 100, {}, { start: '2025-07-02' }).age, 65);
  assert.equal(estimate(65, 1, 100, {}, { start: '2025-07-03' }).age, 66);
  assert.throws(
    () => estimate(64, 1, 100, { purchase: '2024-01-01' }, { start: '2024-07-02' }),
    /Equidistant/,
  );
  assert.throws(() => estimate(65, 24001, 100), /exceeds/);
  for (const option of [
    { confirmed: false },
    { start: '2024-12-31' },
    { start: '2026-01-01' },
    { reference: 'bad' },
  ])
    assert.throws(() => estimate(65, 100, 100, {}, option));
  assert.throws(() => estimate(65, 1, 100, { f: 4 }), /monthly/);
  assert.equal(dated({ ...quote, term: 1 }).shortFixed, true);
  assert.equal(dated({ ...quote, term: 13 / 12 }).shortFixed, false);
  const scenario = (basis, mode, value, change = {}) => ({
    ...q,
    policy: { basis, full: value === undefined ? { mode } : { mode, value } },
    ...change,
  });
  const a = lifeResult(scenario('125', 'amount', '60'));
  for (const [basis, second, exhausted] of [
    ['100.004', '0', 1],
    ['100.005', '0.005', 2],
  ]) {
    const r = lifeResult(scenario(basis, 'amount', '100'));
    assert.equal(r.rows[1].exact.free.toFixed(), second, 'Second exclusion with basis ' + basis);
    assert.equal(r.exhausted, exhausted);
    assert.equal(r.fullyTaxable, exhausted + 1);
    assert.equal(r.remaining, 0);
  }
  assert.deepEqual(
    Array.from(a.rows.slice(0, 4), (r) => [r.free, r.taxable, r.levy, r.net]),
    [
      [60, 40, 8, 92],
      [60, 40, 8, 92],
      [5, 95, 19, 81],
      [0, 100, 20, 80],
    ],
  );
  assert.equal(a.exhausted, 3);
  assert.equal(a.fullyTaxable, 4);
  assert.equal(a.netCross, 10);
  assert.equal(a.netTotal, 23 * 80 + 25);
  assert.equal(a.years[0].free, 125);
  assert.ok(a.netRate < a.rate);
  for (const row of a.rows)
    assert.ok(row.taxable >= 0 && row.free >= 0 && row.taxable + row.free === row.amount);
  const longer = lifeResult(scenario('125', 'percent', '60', { age: 113 }));
  assert.deepEqual(
    a.rows.map((r) => r.levy),
    longer.rows.slice(0, a.n).map((r) => r.levy),
  );
  assert.equal(lifeResult(scenario('0', 'taxable')).rows[0].net, 80);
  assert.equal(lifeResult(scenario('30', 'taxable')).remaining, 30);
  assert.equal(lifeResult(scenario('30', 'unknown', undefined, { tax: '0' })).netTotal, null);
  for (const args of [
    [null, 'amount', '1'],
    ['0', 'unknown'],
    ['1', 'percent', '101'],
    ['1', 'amount', '100.01'],
    ['1', 'percent', '-1'],
  ])
    assert.throws(() => lifeResult(scenario(...args)));
  const rule = taxPolicy(scenario('50', 'amount', '50'), new D(100), new D(100)),
    state = taxState(rule);
  for (const [i, phase] of [rule.full, { reason: 'Unknown' }, rule.full].entries()) {
    const row = { amount: new D(100) };
    applyPhase(state, row, phase, new D(0), new D(100), i + 1);
    assert.equal(row.net === null, i > 0);
  }
  assert.equal(state.netCross, 1);
  assert.equal(state.exhausted, 1);
  assert.equal(state.remaining, null);
  const changed = tableV.map(([age, m]) => [age, age === 110 ? 0.5 : m]),
    replacement = '2026-01/' + digest(changed);
  const newer = await verifiedTable(changed, replacement);
  assert.equal(await verifiedTable(changed, verified), null);
  assert.equal(await verifiedTable(null, verified), null);
  assert.match(automaticEstimate(q, new D(800), new D(100), choice, newer).reason, /unknown/);
  assert.throws(
    () => automaticEstimate(q, new D(800), new D(100), { ...choice, reference: replacement }, newer),
    /exceeds/,
  );
  const scenarios = [
    verified,
    verified.replace('2025', '2024'),
    verified.slice(0, 8) + '0'.repeat(64),
    null,
  ].map((reference, i) => ({
    id: crypto.randomUUID(),
    updatedAt: '2025-02-01T00:00:00.000Z',
    name: 'Tax ' + i,
    type: 'single',
    inputs: reference
      ? { ...q, policy: { basis: i === 2 ? '1500' : '800', full: { ...choice, reference } } }
      : q,
  }));
  const p = await newPage({ offline: true });
  await p.goto(url);
  const wait = () => p.waitForFunction(() => !document.querySelector('main').inert);
  const open = async (i) => {
    await p.click('#showSaved');
    await p.locator('#records article').nth(i).getByText('Open', { exact: true }).click();
  };
  const csv = async (id) => {
    const [d] = await Promise.all([p.waitForEvent('download'), p.click('#' + id)]);
    return fs.readFileSync(await d.path(), 'utf8');
  };
  await p.fill('#term', '1');
  assert.match(await csv('csv'), /Illustrative only.*outside the Publication 939/);
  await p.reload();
  await wait();
  await p.click('#showSaved');
  await p.setInputFiles('#importFile', {
    name: 'tax.json',
    mimeType: 'application/json',
    buffer: Buffer.from(JSON.stringify({ format: 'annuity-studio', version: 1, scenarios })),
  });
  await p.click('#merge');
  await wait();
  assert.equal(await p.locator('#records article').count(), 4);
  for (const kind of ['missing', 'failed', 'replacement']) {
    assert.deepEqual(
      await p.evaluate(
        async ({ kind, changed, replacement }) => {
          const original = availableTable;
          try {
            availableTable =
              kind === 'missing'
                ? null
                : await verifiedTable(changed, kind === 'failed' ? tableId : replacement);
            return parseLibrary(localStorage.getItem(libraryKey)).map(
              (r) => evaluateQuote(r.type, r.inputs).netTotal,
            );
          } finally {
            availableTable = original;
          }
        },
        { kind, changed, replacement },
      ),
      [null, null, null, null],
    );
  }
  await p.reload();
  await wait();
  await open(0);
  assert.match(await csv('summaryCSV'), /General Rule estimate/);
  assert.equal(await p.evaluate(() => data.rows[0].free), 66.7);
  await p.click('#taxSettings summary');
  await p.focus('#ageSlider');
  await p.keyboard.press('ArrowRight');
  assert.equal(await p.evaluate(() => data.rows[0].free), 66.7);
  await p.screenshot({ path: output + '/tax.png', fullPage: true });
  await p.emulateMedia({ media: 'print' });
  assert.ok((await p.pdf({ path: output + '/tax.pdf' })).length > 5000);
  assert.ok(
    await p.evaluate(
      () =>
        [...document.querySelectorAll('#summaryRows dt')].find((el) => el.textContent === 'Exclusion method')
          .clientWidth >= 70,
    ),
    'Print must leave room for tax labels alongside the digest',
  );
  await p.setViewportSize({ width: 816, height: 1056 });
  assert.ok(
    await p.evaluate(() => document.querySelector('#summary').offsetHeight < 1030),
    'Keep the tax summary with its heading on a letter page',
  );
  await p.emulateMedia({ media: 'screen', colorScheme: 'dark' });
  await p.setViewportSize({ width: 320, height: 850 });
  await p.screenshot({ path: output + '/tax-narrow.png', fullPage: true });
  assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await p.setViewportSize({ width: 1200, height: 850 });
  for (const value of ['0', '']) {
    p.once('dialog', (d) => d.dismiss());
    await p.fill('#lifeBasis', value);
    assert.equal(await p.inputValue('#lifeBasis'), '800');
    assert.equal(await p.inputValue('#fullMode'), 'automatic');
  }
  await p.selectOption('#freq', '4');
  assert.equal(await p.inputValue('#fullMode'), 'unknown');
  assert.match(await p.innerText('#policyHint'), /cleared/);
  await p.selectOption('#fullMode', 'amount');
  await p.fill('#fullValue', '10');
  assert.equal(await p.evaluate(() => data.rows[0].free), 10);
  p.once('dialog', (d) => d.accept());
  await p.fill('#lifeBasis', '0');
  assert.equal(await p.evaluate(() => data.rows[0].net), 80);
  await p.fill('#lifeBasis', '800');
  assert.equal(await p.inputValue('#fullMode'), 'unknown');
  p.once('dialog', (d) => d.accept());
  await p.reload();
  await wait();
  await open(1);
  assert.equal(await p.evaluate(() => data.netTotal), null);
  assert.match(
    await p.innerText('#limitations'),
    /Requested Table V 2024-12.*Available verified version 2025-12/,
  );
  if (!(await p.isVisible('#replaceTable'))) await p.click('#taxSettings summary');
  assert.ok((await p.isDisabled('#taxStart')) && (await p.isDisabled('#qualifiedRule')));
  for (const accept of [false, true]) {
    let preview;
    p.once('dialog', (d) => {
      preview = d.message();
      return accept ? d.accept() : d.dismiss();
    });
    await p.click('#replaceTable');
    assert.match(preview, /expected return.*66.7%/);
    assert.equal(
      await p.evaluate(() => readInputs().policy.full.reference),
      accept ? verified : scenarios[1].inputs.policy.full.reference,
    );
    assert.equal(await p.evaluate(() => data.netTotal === null), !accept);
    assert.equal(
      await p.evaluate(() => library[1].inputs.policy.full.reference),
      scenarios[1].inputs.policy.full.reference,
    );
  }
  await p.click('#update');
  await wait();
  await p.reload();
  await wait();
  await open(1);
  assert.equal(await p.evaluate(() => data.rows[0].free), 66.7);
  await open(2);
  assert.equal(await p.evaluate(() => data.netTotal), null);
}
async function protectedFlows({ newPage, output }) {
  const life = vm.runInNewContext(src + ';lifeResult');
  const taxable = { mode: 'taxable' },
    unknown = { mode: 'unknown' },
    amount = (value) => ({ mode: 'amount', value }),
    percent = (value) => ({ mode: 'percent', value });
  const policy = { basis: '250', full: amount('60'), survivor: percent('20') };
  const q = {
    purchase: '2023-01-01',
    first: '2024-01-01',
    timing: 'next',
    f: 1,
    price: '325',
    pay: '100',
    tax: '20',
    target: '5',
    birth: '1907-01-01',
    age: 118,
    birth2: '1907-01-01',
    age2: 120,
    survivor: '50',
    policy,
  };
  const schedule = (a) => Array.from(a.rows, (r) => [r.date, r.recipient, r.amount, r.free, r.net]);
  const full = ['2024-01-01', 'Both', 100, 60, 92];
  for (const primary of [true, false]) {
    const a = life({ ...q, age: primary ? 118 : 120, age2: primary ? 120 : 118 });
    const recipient = primary ? 'Second' : 'Primary';
    assert.deepEqual(schedule(a), [
      full,
      ['2025-01-01', recipient, 50, 10, 42],
      ['2026-01-01', recipient, 50, 10, 42],
    ]);
    assert.deepEqual(
      [a.total, a.netTotal, a.remaining, a.before, a.after, a.netBefore, a.netAfter],
      [200, 176, 170, primary ? 100 : 200, primary ? 100 : 0, primary ? 92 : 176, primary ? 84 : 0],
    );
    assert.equal(a.terms.death2, primary ? '2027-01-01' : '2025-01-01');
  }
  const simultaneous = { ...q, age2: 118 };
  assert.deepEqual(schedule(life(simultaneous)), [full]);
  const certain = { ...q, protection: 'certain', guarantee: 2, policy: { ...policy, certain: amount('35') } };
  assert.deepEqual(schedule(life(certain)), [
    full,
    ['2025-01-01', 'Second', 100, 60, 92],
    ['2026-01-01', 'Second', 50, 10, 42],
  ]);
  assert.deepEqual(schedule(life({ ...certain, age2: 118 })), [
    full,
    ['2025-01-01', 'Beneficiary', 100, 35, 87],
  ]);
  assert.deepEqual(schedule(life({ ...certain, age2: 118, guarantee: 1 })), [full]);
  // The retired acknowledgement no longer affects eligibility or benefit amounts.
  assert.deepEqual(schedule(life({ ...certain, matched: false })), schedule(life(certain)));
  for (const change of [
    { survivor: '0' },
    { survivor: '100.00000000000000001' },
    { age2: 117 },
    { birth2: '2023-01-02' },
    { guarantee: 101 },
    { guarantee: 0 },
    { guarantee: 1.1 },
    { protection: 'cash' },
    { policy: { ...certain.policy, certain: amount('100.0000001') } },
    { policy: { ...certain.policy, survivor: amount('50.0000000000000001') } },
    { policy: { ...certain.policy, full: { mode: 'automatic' } } },
  ])
    assert.throws(() => life({ ...certain, ...change }));
  const installment = { ...q, protection: 'installment', policy: { ...policy, installment: amount('80') } };
  const paid = life(installment);
  assert.deepEqual(schedule(paid).slice(-2), [
    ['2027-01-01', 'Beneficiary', 100, 80, 96],
    ['2028-01-01', 'Beneficiary', 25, 25, 25],
  ]);
  assert.deepEqual(
    [
      paid.living,
      paid.netLiving,
      paid.beneficiary,
      paid.netBeneficiary,
      paid.remaining,
      paid.total,
      paid.netTotal,
    ],
    [200, 176, 125, 121, 65, 325, 297],
  );
  assert.equal(life({ ...installment, price: '199' }).n, 3);
  assert.equal(life({ ...installment, price: '300.004' }).n, 4);
  assert.equal(life({ ...installment, price: '300.005' }).last, 0.005);
  const limit = { ...installment, age: 120, price: '10200.005' };
  assert.throws(() => life(limit), /Age 118.*100 years/);
  assert.equal(life({ ...limit, price: '10200.004', age: 118 }).n, 103);
  const gap = life({ ...installment, tax: '0', policy: { ...policy, basis: '60', installment: unknown } });
  assert.equal(gap.exhausted, 1);
  assert.equal(gap.fullyTaxable, 2);
  assert.equal(gap.netBefore, 100);
  assert.equal(gap.netLiving, 200);
  for (const k of ['netBeneficiary', 'netAfter', 'netRate', 'netTotal', 'remaining'])
    assert.equal(gap[k], null);
  const cash = { refundCents: 12500, basisCents: 17000, taxable: '25' };
  const refund = { ...q, protection: 'cash', policy: { ...policy, cash } };
  for (const protection of ['cash', 'installment']) {
    const key = protection === 'cash' ? 'cashTreatment' : 'installment';
    const simulate = (choice, basis = '250') =>
      life({ ...q, protection, policy: { ...policy, basis, [key]: choice } });
    const estimate = (value) => ({ mode: 'taxablePercent', value });
    // Living receipts use $80 of basis. A $125 refund at 20% tax costs $5 if 20% is taxable.
    assert.equal(simulate(taxable).netBeneficiary, 100);
    assert.equal(simulate({ mode: 'nontaxable' }).netBeneficiary, 125);
    assert.equal(simulate({ mode: 'nontaxable' }, '150').netBeneficiary, 114);
    assert.equal(simulate(estimate('20')).netBeneficiary, 120);
    assert.equal(simulate(estimate('20'), '150').netBeneficiary, 114);
    assert.equal(simulate(estimate('0')).netBeneficiary, 125);
    assert.equal(simulate(estimate('100')).netBeneficiary, 100);
    assert.deepEqual(
      Array.from(simulate(estimate('20')).sweep.trials, (t) => t.netBeneficiary),
      [120, 72, 24],
    );
    for (const v of ['-0.1', '100.000000001', '', 20]) assert.throws(() => simulate(estimate(v)));
  }
  assert.throws(() => life({ ...refund, policy: { ...refund.policy, cashTreatment: taxable } }));
  assert.throws(() => life({ ...refund, policy: { ...policy, cashTreatment: amount('5') } }));
  const a = life(refund);
  assert.deepEqual(schedule(a).at(-1), ['2027-01-01', 'Beneficiary', 125, 100, 120]);
  assert.deepEqual([a.remaining, a.total, a.netTotal, a.after, a.netAfter], [70, 325, 296, 225, 204]);
  assert.deepEqual(
    Array.from(a.sweep.trials, (t) => t.netBeneficiary),
    [120, null, null],
  );
  for (const key of [{ basis: '251' }, { cash: undefined }, { full: unknown }])
    assert.equal(life({ ...refund, policy: { ...refund.policy, ...key } }).netTotal, null);
  assert.equal(life({ ...refund, price: '200' }).n, 3);
  assert.equal(life({ ...refund, price: '325.004' }).netBeneficiary, 120.004);
  assert.equal(life({ ...refund, price: '325.005' }).netBeneficiary, null);
  const exact = { ...refund, policy: { ...policy, cash: { ...cash, taxable: '125' } } };
  assert.equal(life({ ...exact, price: '324.9999' }).netBeneficiary, null);
  assert.equal(
    life({ ...refund, policy: { ...policy, basis: '179.999', cash: { ...cash, basisCents: 10000 } } })
      .netBeneficiary,
    null,
  );
  for (const change of [
    { refundCents: 0 },
    { basisCents: 9999 },
    { refundCents: 12500.5 },
    { taxable: '125.000000001' },
    { taxable: '-0.001' },
  ])
    assert.throws(() => life({ ...refund, policy: { ...policy, cash: { ...cash, ...change } } }));
  const off = {
    ...refund,
    birth2: '1907-07-01',
    age2: 118,
    policy: { ...policy, cash: { refundCents: 17500, basisCents: 18000, taxable: '25' } },
  };
  const odd = life(off);
  assert.deepEqual(
    Array.from(odd.rows, (r) => r.days),
    [365, 731, 912],
  );
  assert.equal(odd.years[1].amount, 225);
  assert.equal(odd.years[1].net, 212);
  const p = await newPage({ offline: true });
  await p.goto(url);
  for (const [basis, expected] of [
    ['250', '84.00%'],
    ['150', '56.00%'],
  ]) {
    // Living payments consume $80 of basis. The $125 refund excludes $105, capped at $70 with $150 basis.
    const metrics = await p.evaluate((inputs) => benefitMetrics(lifeResult(inputs)), {
      ...installment,
      policy: { ...installment.policy, basis },
    });
    assert.equal(metrics['Beneficiary exclusion ratio'], '80.00000000%');
    assert.equal(metrics['Beneficiary excluded share'], expected);
  }
  const wait = () => p.waitForFunction(() => !document.querySelector('main').inert);
  const click = async (id) => {
    await p.click('#' + id);
    await wait();
  };
  const fill = (key, v) => p.fill('#' + key, String(v));
  const csv = async (id) => {
    const [d] = await Promise.all([p.waitForEvent('download'), p.click('#' + id)]);
    return fs.readFileSync(await d.path(), 'utf8');
  };
  await p.selectOption('#type', 'joint');
  await fill('purchase', q.purchase);
  await p.selectOption('#freq', '1');
  for (const key of ['birth', 'birth2', 'survivor', 'pay', 'price']) await fill(key, off[key]);
  await p.selectOption('#protection', 'cash');
  await fill('age2', 118);
  assert.equal(await p.locator('#matched').count(), 0);
  assert.match(
    await p.innerText('#benefitAssumptions'),
    /Calculation assumptions.*level payments.*Additional contract features may affect actual returns\./s,
  );
  assert.ok(await p.isHidden('#error'));
  assert.equal(await p.evaluate(() => data.beneficiary), 175);
  await p.click('#taxSettings summary');
  await fill('tax', 20);
  await fill('lifeBasis', 250);
  await p.selectOption('#fullMode', 'amount');
  await fill('fullValue', 60);
  await p.selectOption('#survivorMode', 'percent');
  await fill('survivorValue', 20);
  assert.ok(await p.isDisabled('#automatic'));
  assert.equal(await p.inputValue('#cashMode'), 'unknown');
  assert.doesNotMatch(await p.innerText('.lifeGrid'), /Unavailable\. Tax treatment is unknown/);
  assert.match(await p.innerText('#lifeTaxNotice'), /cash refund/i);
  assert.match(await p.innerText('.lifeGrid'), /—/);
  assert.match(await csv('lifeCSV'), /Unavailable\. Tax treatment is unknown/);
  assert.ok(await p.isHidden('#cashExact'));
  await p.selectOption('#cashMode', 'taxablePercent');
  await fill('cashPercent', '20');
  assert.equal(await p.evaluate(() => data.netBeneficiary), 168);
  assert.match(await csv('summaryCSV'), /Estimated taxable share 20%/);
  const restored = await p.evaluate(() => {
    const record = captureDraft('Estimated');
    const [copy] = parseLibrary(JSON.stringify(envelope([record])));
    linkDraft(copy);
    return [readPolicy().cashTreatment, $('cashPercent').value, data.netBeneficiary];
  });
  assert.deepEqual(restored, [{ mode: 'taxablePercent', value: '20' }, '20', 168]);
  if (!(await p.isVisible('#lifeBasis'))) await p.click('#taxSettings summary');
  assert.ok(await p.isHidden('#lifeTaxNotice'));
  await fill('age', 120);
  await fill('price', 150);
  assert.equal(await p.evaluate(() => data.beneficiary), 0);
  assert.ok(await p.isEnabled('#cashMode'));
  await p.selectOption('#cashMode', 'nontaxable');
  await fill('price', 325);
  await fill('age', 118);
  assert.equal(await p.evaluate(() => data.netBeneficiary), 175);
  await p.selectOption('#cashMode', 'exact');
  await fill('cashValue', '175.00000000001');
  await click('confirmCash');
  assert.match(await p.innerText('#cashStatus'), /Taxable/);
  await fill('cashValue', 25);
  await click('confirmCash');
  const net = () => p.evaluate(() => data.netBeneficiary);
  assert.equal(await net(), 170);
  p.once('dialog', (d) => d.dismiss());
  await p.selectOption('#cashMode', 'taxable');
  assert.equal(await p.inputValue('#cashMode'), 'exact');
  assert.equal(await net(), 170);
  const layout = await p.evaluate(() => [
    document.querySelector('#plot').clientHeight <= innerHeight,
    /before.*payment/i.test(document.querySelector('#ageHint').textContent),
  ]);
  assert.deepEqual(
    layout,
    [true, true],
    'Chart fits the viewport and death precedes any survivor or refund payment that day',
  );
  assert.match(await csv('csv'), /"2025-07-01","Beneficiary","Cash refund","175.00"/);
  assert.match(await csv('lifeCSV'), /Survivor excluded share/);
  await p.focus('#plot');
  await p.keyboard.press('End');
  assert.match(await p.innerText('#tip'), /2 years 6 months/);
  assert.equal(await p.evaluate(() => data.events.at(-1).days), 912);
  const axis = await p.evaluate(() =>
    Array.from(document.querySelectorAll('#chart circle'), (el) => Number(el.getAttribute('cx'))),
  );
  assert.ok(axis.every(Number.isFinite) && axis.length >= 4);
  const xs = await p.evaluate(() =>
    document
      .querySelector('#chart path[stroke-width="2.8"]')
      .getAttribute('d')
      .split(/[ML]/)
      .slice(1)
      .map((t) => Number(t.split(',')[0])),
  );
  close((xs[2] - xs[0]) / (xs[3] - xs[0]), 731 / 912);
  await fill('scenarioName', 'Joint refund');
  await click('save');
  await p.screenshot({ path: output + '/joint.png', fullPage: true });
  await p.emulateMedia({ media: 'print' });
  await p.pdf({ path: output + '/joint.pdf' });
  await p.emulateMedia({ media: 'screen', colorScheme: 'dark' });
  await p.setViewportSize({ width: 320, height: 850 });
  assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await p.screenshot({ path: output + '/joint-mobile.png', fullPage: true });
  await p.setViewportSize({ width: 1200, height: 850 });
  await p.focus('#ageSlider2');
  await p.keyboard.press('ArrowRight');
  assert.equal(await net(), null);
  await fill('age2', 118);
  assert.equal(await net(), 170);
  await fill('lifeBasis', 251);
  assert.equal(await net(), null);
  await fill('age', 119);
  await click('update');
  const stored = await p.evaluate(() => library[0]);
  assert.deepEqual(stored.inputs.policy.cash, off.policy.cash);
  assert.equal(Object.hasOwn(stored.inputs, 'matched'), false);
  await p.reload();
  await wait();
  await click('showSaved');
  await p.locator('#records article').first().getByText('Open', { exact: true }).click();
  assert.equal(await net(), null);
  await fill('age', 118);
  assert.equal(await net(), null);
  if (!(await p.isVisible('#lifeBasis'))) await p.click('#taxSettings summary');
  await fill('lifeBasis', 250);
  assert.equal(await net(), 170);
  for (const accept of [false, true]) {
    p.once('dialog', (d) => (accept ? d.accept() : d.dismiss()));
    await fill('lifeBasis', 0);
    assert.equal(await p.evaluate(() => !!readInputs().policy.cash), !accept);
  }
  await fill('lifeBasis', 250);
  await p.selectOption('#protection', 'installment');
  assert.ok(await p.isVisible('#benefitAssumptions'));
  assert.ok(await p.isHidden('#error'));
  await p.selectOption('#installmentMode', 'taxablePercent');
  await fill('installmentValue', '20');
  assert.equal(await p.evaluate(() => readPolicy().installment.value), '20');
  await p.selectOption('#installmentMode', 'unknown');
  await fill('scenarioName', 'Installment');
  await click('save');
  await click('showSaved');
  const upload = async (inputs, id = crypto.randomUUID()) => {
    const library = { format: 'annuity-studio', version: 1, scenarios: [{ ...stored, id, inputs }] };
    await p.setInputFiles('#importFile', {
      name: 'joint.json',
      mimeType: 'application/json',
      buffer: Buffer.from(JSON.stringify(library)),
    });
    await p.waitForFunction(() => document.querySelector('#libraryMessage').textContent !== 'Reading file…');
  };
  await upload({ ...stored.inputs, matched: true }, stored.id);
  assert.match(await p.innerText('#matches'), /Identical, skip/);
  const reordered = structuredClone(stored.inputs);
  for (const key of ['full', 'cash'])
    reordered.policy[key] = Object.fromEntries(Object.entries(reordered.policy[key]).reverse());
  await upload(reordered, stored.id);
  assert.match(await p.innerText('#matches'), /Identical, skip/);
  reordered.policy.cash.taxable = '26';
  await upload(reordered, stored.id);
  assert.match(await p.innerText('#matches'), /Conflict/);
  for (const invalid of [
    limit,
    { ...refund, policy: { ...policy, cash: { ...cash, taxable: '125.00001' } } },
    { ...certain, policy: { ...certain.policy, survivor: amount('50.001') } },
  ]) {
    await upload(invalid);
    assert.ok(await p.isHidden('#preview'));
    assert.match(await p.innerText('#libraryMessage'), /import/i);
  }
  await upload(stored.inputs);
  await click('merge');
  await p.locator('#records article').last().getByText('Open', { exact: true }).click();
  await fill('age', 118);
  await fill('lifeBasis', 250);
  assert.equal(await net(), 170);
  await click('update');
  await click('showSaved');
  for (const i of [1, 2]) await p.locator('#records input').nth(i).check();
  await click('showCompare');
  assert.match(await p.innerText('#leads'), /Unavailable/);
  assert.match(await csv('comparisonCSV'), /"Beneficiary gross","175.00","175.00"/);
  await fill('sharedAge', 119);
  assert.match(await csv('comparisonCSV'), /"Second assumed death age","118","118"/);
  assert.match(await p.innerText('#compareNetReading'), /unknown/);
  await click('choose');
  await p.locator('#records article').first().getByText('Open', { exact: true }).click();
  await p.selectOption('#protection', 'installment');
  await fill('price', '10150.005');
  await fill('age', 120);
  await click('update');
  assert.match(await p.innerText('#libraryMessage'), /Age 118.*100 years/);
}
async function libraryRoundTrip({ newContext, output }) {
  const c = await newContext({ offline: true });
  async function page(context = c) {
    const p = await context.newPage();
    p.setDefaultTimeout(5000);
    await p.goto(url);
    return p;
  }
  const p = await page();
  const name = '<img src=x onerror=alert(1)>',
    precise = '250000.000000000000000001';
  await click(p, '#save');
  assert.match(await p.innerText('#libraryMessage'), /name/i);
  await p.fill('#scenarioName', ' ' + name + ' ');
  await p.fill('#price', precise);
  await p.click('#metadata summary');
  await p.fill('#company', 'Insurance');
  await p.fill('#product', 'Offer');
  await p.fill('#quoteDate', '2026-02-28');
  await p.fill('#notes', 'Line 1\n"Line 2"');
  await click(p, '#save');
  const [first] = await saved(p);
  assert.equal(first.name, name);
  assert.equal(first.inputs.price, precise);
  assert.equal(first.inputs.basis, null);
  assert.equal(first.inputs.timing, 'next');
  assert.ok(!('rate' in first.inputs));
  assert.equal(first.product, 'Offer');
  await p.keyboard.press('ControlOrMeta+Home');
  await p.focus('#showSaved');
  await p.keyboard.press('Enter');
  assert.equal(await p.locator('#records img').count(), 0);
  assert.ok((await p.innerText('#records')).includes(name));
  const backup = await download(p, '#backup');
  assert.equal(await raw(p), JSON.stringify(JSON.parse(backup)));
  await p.reload();
  await click(p, '#showSaved');
  await click(p, '#records button:text-is("Open")');
  assert.equal(await p.inputValue('#price'), precise);
  assert.equal(await p.inputValue('#notes'), first.notes);
  assert.deepEqual(await p.evaluate(() => [csvCell(' =1+1'), csvCell('a,"b"'), csvCell(new D('-43.25'))]), [
    `"' =1+1"`,
    '"a,""b"""',
    '"-43.25"',
  ]);
  await p.fill('#pay', '1700');
  await respond(p, '#duplicate', 'Second');
  await wait(p);
  assert.equal((await saved(p))[1].inputs.pay, '1700');
  assert.equal(await p.inputValue('#scenarioName'), name);
  await click(p, '#update');
  assert.equal((await saved(p))[0].inputs.pay, '1700');
  await click(p, '#showSaved');
  const action = (label) => '#records article:first-child button:text-is("' + label + '")';
  await respond(p, action('Rename'), 'Renamed');
  await wait(p);
  assert.equal((await saved(p))[0].name, 'Renamed');
  assert.ok(await p.isDisabled('#print'), 'Rename in Saved scenarios must leave Print disabled');
  await respond(p, action('Delete'), false);
  assert.equal((await saved(p)).length, 2);
  await respond(p, action('Duplicate'), 'Third');
  await wait(p);
  assert.equal((await saved(p)).length, 3);
  const fresh = await newContext({ offline: true }),
    q = await page(fresh);
  await click(q, '#showSaved');
  await upload(q, backup);
  await click(q, '#cancelImport');
  assert.equal(await raw(q), null);
  await upload(q, backup);
  await click(q, '#merge');
  assert.deepEqual(await saved(q), [first]);
  const envelope = (scenarios) => ({ format: 'annuity-studio', version: 1, scenarios });
  const changed = { ...first, company: 'New' },
    inputs = first.inputs;
  const older = { ...first, id: await q.evaluate(() => crypto.randomUUID()) };
  delete older.notes;
  delete older.company;
  await upload(q, envelope([older]));
  await click(q, '#merge');
  await upload(q, envelope([{ ...older, notes: '', company: '' }]));
  assert.equal(await q.locator('#preview input').count(), 0);
  await click(q, '#cancelImport');
  await respond(q, '#records article:last-child button:text-is("Delete")', true);
  await wait(q);
  for (const bad of [
    '{',
    { ...envelope([]), version: 2 },
    envelope([first, first]),
    ...[
      { unknown: 1 },
      { type: 'joint' },
      { name: ' ' },
      { quoteDate: '2023-02-29' },
      { updatedAt: 'yesterday' },
      ...[
        { tax: 3 },
        { tax: '105' },
        { pay: '0' },
        { f: '12' },
        { first: inputs.purchase },
        { rate: '4' },
      ].map((x) => ({ inputs: { ...inputs, ...x } })),
    ].map((x) => envelope([{ ...first, ...x }])),
  ]) {
    await upload(q, bad);
    assert.ok(await q.isHidden('#preview'));
    assert.match(await q.innerText('#libraryMessage'), /import/i);
    assert.deepEqual(await saved(q), [first]);
  }
  await upload(q, envelope([Object.fromEntries(Object.entries(first).reverse())]));
  assert.equal(await q.locator('#preview input').count(), 0);
  await click(q, '#merge');
  assert.equal((await saved(q)).length, 1);
  await upload(q, envelope([changed]));
  assert.ok(!(await q.isChecked('#preview input')));
  await click(q, '#merge');
  assert.deepEqual(await saved(q), [first]);
  for (const n of [2, 3]) {
    await upload(q, envelope([changed]));
    await q.check('#preview input');
    await click(q, '#merge');
    assert.equal(new Set((await saved(q)).map((r) => r.id)).size, n);
  }
  await q.setViewportSize({ width: 320, height: 850 });
  await q.selectOption('#theme', 'dark');
  await upload(q, envelope([changed]));
  assert.ok(await q.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await q.screenshot({ path: output + '/library.png', fullPage: true });
  await respond(q, action('Delete'), true);
  await wait(q);
  assert.ok(await q.isHidden('#preview'));
  await fresh.close();
  const other = await page();
  await click(other, '#showSaved');
  await click(other, action('Open'));
  await respond(p, action('Rename'), 'New name');
  await wait(p);
  await other.waitForFunction(() => document.querySelector('#scenarioName').value === 'New name');
  await other.fill('#price', '60000');
  await click(other, '#showSaved');
  await upload(other, backup);
  await respond(p, action('Delete'), true);
  await wait(p);
  await other.waitForSelector('#refresh');
  assert.ok(await other.isHidden('#preview'));
  assert.ok(await other.isDisabled('#update'));
  assert.doesNotMatch(await other.innerText('#libraryMessage'), /Preview ready/);
  await respond(other, '#refresh', false);
  assert.ok(await other.isVisible('#refresh'));
  const before = await raw(other);
  assert.equal(JSON.parse(await download(other, '#draftBackup')).scenarios[0].inputs.price, '60000');
  assert.equal(await raw(other), before);
  await respond(other, '#refresh', true);
  await click(other, '#showCalculator');
  assert.equal(await other.inputValue('#price'), '60000');
  assert.ok(await other.isDisabled('#update'));
  await click(other, '#showSaved');
  await respond(other, action('Open'), true);
  await respond(p, action('Delete'), true);
  await wait(p);
  await other.waitForFunction(() => document.querySelector('#update').disabled);
  assert.equal(await other.inputValue('#scenarioName'), 'Second');
  await other.fill('#scenarioName', 'Waiting');
  await p.evaluate((k) => {
    navigator.locks.request(k, () => new Promise((resolve) => (window.release = resolve)));
  }, key);
  await p.waitForFunction(() => !!window.release);
  await other.click('#save');
  await other.waitForFunction(() => document.querySelector('main').inert);
  await p.evaluate((k) => {
    localStorage.setItem(k, ' ' + localStorage.getItem(k));
    window.release();
  }, key);
  await wait(other);
  await other.waitForSelector('#refresh');
  assert.equal((await saved(p)).length, 1);
  await respond(other, '#refresh', true);
  await other.evaluate(() => {
    const read = File.prototype.text;
    File.prototype.text = function () {
      const original = read.call(this);
      File.prototype.text = read;
      return new Promise((resolve) => (window.finishRead = () => resolve(original)));
    };
  });
  await click(other, '#showSaved');
  await other.setInputFiles('#importFile', {
    name: 'older.json',
    mimeType: 'application/json',
    buffer: Buffer.from(backup),
  });
  await upload(other, envelope([{ ...first, name: 'Newest' }]));
  await other.evaluate(() => window.finishRead());
  assert.match(await other.innerText('#matches'), /Newest/);
  await click(other, '#merge');
  assert.equal((await saved(other))[1].name, 'Newest');
  await p.evaluate((k) => localStorage.setItem(k, 'broken data'), key);
  await other.waitForSelector('#storageStatus');
  assert.equal(await download(other, '#rawBackup'), 'broken data');
  assert.equal(JSON.parse(await download(other, '#sessionBackup')).scenarios.length, 2);
  await c.close();
  for (const failure of ['invalid', 'newer', 'quota', 'blocked', 'locks', 'rejected']) {
    const context = await newContext({ offline: true });
    const seed =
      failure === 'invalid'
        ? 'not JSON'
        : failure === 'newer'
          ? JSON.stringify({ ...envelope([]), version: 2 })
          : backup;
    await context.addInitScript(
      ({ failure, key, seed }) => {
        // New tabs start at about:blank, which has no storage origin.
        if (location.protocol !== 'file:') return;
        localStorage.setItem(key, seed);
        window.writes = 0;
        const write = Storage.prototype.setItem;
        Storage.prototype.setItem = function (k, v) {
          if (k === key) {
            window.writes++;
            if (failure === 'quota') throw Error('quota');
          }
          return write.call(this, k, v);
        };
        if (failure === 'blocked')
          Object.defineProperty(window, 'localStorage', {
            get() {
              throw Error('blocked');
            },
          });
        if (failure === 'locks') Object.defineProperty(navigator, 'locks', { value: undefined });
        if (failure === 'rejected') navigator.locks.request = () => Promise.reject(Error('no lock'));
      },
      { failure, key, seed },
    );
    const tab = await page(context);
    await tab.fill('#scenarioName', 'New');
    await click(tab, '#save');
    await tab.waitForSelector('#storageStatus');
    if (['invalid', 'newer'].includes(failure)) assert.equal(await download(tab, '#rawBackup'), seed);
    if (failure !== 'blocked') assert.equal(await raw(tab), seed);
    await tab.evaluate((k) => dispatchEvent(new StorageEvent('storage', { key: k })), key);
    await tab.fill('#price', '300000');
    await click(tab, '#update');
    const records = JSON.parse(await download(tab, '#sessionBackup')).scenarios;
    assert.equal(records.length, ['locks', 'quota', 'rejected'].includes(failure) ? 2 : 1);
    assert.equal(records.at(-1).inputs.price, '300000');
    assert.equal(await tab.evaluate(() => window.writes), failure === 'quota' ? 1 : 0);
    await context.close();
  }
}
async function basicScenario({ newPage, output }) {
  const p = await newPage({ offline: true, viewport: { width: 1360, height: 940 } });
  await p.goto(url);
  assert.equal(await p.locator('tbody tr').count(), 240);
  await p.click('#periods button:last-child');
  assert.equal(await p.locator('tbody tr').count(), 20);
  const [download] = await Promise.all([p.waitForEvent('download'), p.click('#csv')]);
  assert.equal(fs.readFileSync(await download.path(), 'utf8').split('\r\n').length, 22);
  await p.click('#views button:last-child');
  assert.match(await p.innerText('#legend'), /Taxable/);
  await p.fill('#price', '');
  assert.ok(await p.isVisible('#error'));
  await p.fill('#price', '100,000');
  await p.selectOption('#solve', 'pay');
  await p.fill('#rate', '0');
  assert.equal(await p.inputValue('#pay'), '416.67');
  await p.selectOption('#solve', 'price');
  await p.fill('#pay', '1000');
  assert.equal(await p.inputValue('#price'), '240,000');
  await p.selectOption('#solve', 'term');
  await p.fill('#price', '17500');
  assert.match(await p.innerText('#note'), /Final payment: \$500.00/);
  await p.click('#taxSettings summary');
  await p.uncheck('#linked');
  await p.fill('#basis', '0');
  await p.selectOption('#due', '1');
  await p.fill('#tax', '15');
  assert.match(await p.innerText('#note'), /15%/);
  await resetExample(p);
  await p.click('#help');
  assert.ok(await p.isVisible('dialog'));
  await p.click('#close');
  await p.emulateMedia({ media: 'print' });
  assert.ok((await p.pdf()).length > 5000);
  await p.emulateMedia({ media: 'screen' });
  for (const width of [1050, 821, 768, 390, 320]) {
    await p.setViewportSize({ width, height: 850 });
    await p.waitForTimeout(80);
    assert.ok(await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth), String(width));
    if (width === 390) await p.screenshot({ path: output + '/ann-mobile.png', fullPage: true });
  }
}

async function transfer({ newPage, newContext, output, baseURL }) {
  const source = path.join(output, 'index.html');
  fs.copyFileSync(file, source);
  const p = await newPage();
  await p.goto(pathToFileURL(source).href);
  await p.fill('#scenarioName', 'Synthetic transfer');
  await p.selectOption('#solve', 'pay');
  await p.fill('#price', '120');
  await p.fill('#rate', '0');
  await p.fill('#term', '1');
  await expect(p.locator('#pay')).toHaveValue('10');
  await click(p, '#save');
  const records = await saved(p);
  await click(p, '#showSaved');
  const backup = await download(p, '#backup');
  const http = new URL(path.basename(file), baseURL);
  for (const target of [new URL(url), http]) {
    const context = await newContext({}, target === http ? http.origin : null);
    const q = await context.newPage();
    await q.goto(target.href);
    await click(q, '#showSaved');
    assert.equal(await raw(q), null);
    await upload(q, backup);
    await expect(q.locator('#matches')).toContainText('Synthetic transfer');
    await click(q, '#merge');
    for (const reload of [false, true]) {
      if (reload) {
        await q.reload();
        await click(q, '#showSaved');
      }
      assert.deepEqual(await saved(q), records);
      await click(q, '#records button:text-is("Open")');
      await expect(q.locator('#price')).toHaveValue('120');
      await expect(q.locator('#pay')).toHaveValue('10');
      await expect(q.locator('.schedule tbody tr')).toHaveCount(12);
    }
  }
}

scenario('appearance, contrast and print colors', themeSwitch);
scenario('dated cash flows, print and CSV', datedScreen);
scenario('library, concurrent edits and storage failures', libraryRoundTrip);
scenario('comparison charts, metrics and reports', compareQuotes);
scenario('conditional longevity, targets and shared ages', longevityBoundaries);
scenario('tax examples, phase limits and Table V', taxExamples);
scenario('household flows, contingent phases and refunds', protectedFlows);
scenario('default calculator, CSV, print and responsive layout', basicScenario);
scenario('transfer a JSON backup from index.html to file and HTTP', transfer);
