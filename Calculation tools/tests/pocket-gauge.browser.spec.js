const { test, expect } = require('@playwright/test');
const { pathToFileURL } = require('node:url');
const pagePath = require('./pocket-gauge/page-path.cjs');
const { installWaitIdle, idle } = require('./pocket-gauge/idle-tools.cjs');

const workspace = page => page.evaluate(() => JSON.parse(localStorage.getItem('pocket-gauge.workspace.v1')));
const pair = page => page.evaluate(() => ['reference', 'comparison'].map(key =>
  document.getElementById('pair-' + key).value));

async function openPage(context, url, errors) {
  const page = await context.newPage();
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', message => { if (message.type() === 'error') errors.push(message.text()); });
  await page.route('**/*', route => {
    const request = route.request();
    if (/^(file|data|blob):/.test(request.url()) ||
        (request.isNavigationRequest() && request.frame() === page.mainFrame() && request.url() === url))
      return route.continue();
    errors.push(request.url());
    return route.abort();
  });
  await page.addInitScript(installWaitIdle, 10000);
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', { value: {
      async writeText(text) { window.copied = text; }
    } });
  });
  await page.goto(url);
  await expect(page.locator('body[data-ready]')).toBeVisible();
  await idle(page);
  expect(await page.evaluate(async () => {
    await document.fonts.ready;
    return [...document.fonts].filter(face => face.status === 'loaded')
      .map(face => face.family.replaceAll('"', '') + ' ' + face.weight).sort();
  })).toEqual(['IBM Plex Sans 400', 'IBM Plex Sans 600', 'IBM Plex Sans Condensed 600']);
  return page;
}

async function copy(page) {
  await page.click('#fit');
  await page.click('#share-open');
  await page.click('#copy-link');
  await page.waitForFunction(() => !!window.copied);
  await page.click('#share-close');
  return page.evaluate(() => window.copied);
}

test('Pocket Gauge transfers a file comparison without replacing local work during preview', async ({ browser, baseURL }) => {
  const errors = [];
  const source = await browser.newContext({ reducedMotion: 'reduce' });
  const destination = await browser.newContext({ reducedMotion: 'reduce' });
  try {
    const url = new URL('/pocket-gauge.html', baseURL).href;
    const file = await openPage(source, pathToFileURL(pagePath).href, errors);
    const http = await openPage(destination, url, errors);
    const incoming = ['aaa', 'ace'], local = ['aaa', 'hds'];
    await file.selectOption('#pair-comparison', incoming[1]);
    const fragment = await copy(file);
    expect(fragment).toMatch(/^#pg=[\w-]+$/);
    await expect.poll(async () => (await workspace(file))?.pair).toEqual(incoming);
    const original = await workspace(file);
    await http.selectOption('#pair-comparison', local[1]);
    await http.click('#library-open');
    await http.fill('#group-name', 'Local example');
    await http.press('#group-name', 'Enter');
    await expect(http.locator('#group-list')).toContainText('Local example');
    await http.click('#library-close');
    await expect.poll(async () => (await workspace(http))?.pair).toEqual(local);
    const prior = await workspace(http);

    async function preview() {
      await http.click('#share-open');
      await http.fill('#incoming-link', fragment);
      await http.click('#open-form button');
      await expect(http.locator('#incoming')).toBeVisible();
      await idle(http);
      expect(await pair(http)).toEqual(incoming);
      expect(await workspace(http)).toEqual(prior);
    }
    await preview();
    await http.click('#return-local');
    await idle(http);
    expect(await pair(http)).toEqual(local);
    expect(await workspace(http)).toEqual(prior);
    await preview();
    await http.fill('#copy-name', 'Transferred example');
    http.once('dialog', dialog => dialog.accept());
    await http.click('#save-copy');
    await expect(http.locator('#incoming')).toBeHidden();
    await http.reload();
    await idle(http);
    expect(await pair(http)).toEqual(incoming);
    expect((await workspace(http)).pair).toEqual(incoming);
    await http.click('#library-open');
    const groups = http.locator('#group-list li');
    await expect(groups).toHaveCount(2);
    for (const name of ['Local example', 'Transferred example'])
      await expect(groups.filter({ hasText: name }).getByRole('button', { name: 'Load' })).toBeEnabled();
    await http.click('#library-close');
    expect((await copy(http)).startsWith(url + '#pg=')).toBe(true);
    expect(await pair(file)).toEqual(incoming);
    expect(await workspace(file)).toEqual(original);
    expect(errors).toEqual([]);
  } finally {
    await Promise.all([source.close(), destination.close()]);
  }
});
