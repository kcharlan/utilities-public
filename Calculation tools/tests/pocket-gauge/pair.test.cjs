const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("@playwright/test");
const { pathToFileURL } = require("node:url");
const { checkedPage } = require("./browser-page.cjs");

const url = pathToFileURL(require("./page-path.cjs")).href;
const workspace = "pocket-gauge.workspace.v1", legacy = "astra-hand-fit";
let browser;
before(async () => { browser = await chromium.launch({channel: "chrome", args: ["--enable-unsafe-swiftshader"]}); });
after(async () => browser?.close());
const ready = page => page.waitForSelector('body[data-ready="true"]');
const stored = page => page.evaluate(k => JSON.parse(localStorage.getItem(k)), workspace);
const pair = page => page.evaluate(() => ["pair-reference","pair-comparison"].map(id => document.getElementById(id).value));
const mode = (page, value) => page.locator('.modebar [data-mode="' + value + '"]').click();
async function start(t, {records = {}, viewport = {width: 1440, height: 900}, touch = false} = {}) {
  const page = await checkedPage(browser, {viewport, hasTouch: touch, reducedMotion: "reduce"});
  t.after(() => page.close());
  page.setDefaultTimeout(8000);
  await page.addInitScript(records => {
    if (!sessionStorage.getItem("seed")) {
      sessionStorage.setItem("seed", "yes");
      for (const [key, value] of Object.entries(records)) localStorage.setItem(key, JSON.stringify(value));
    }
    Object.defineProperty(navigator, "clipboard", {value: {writeText(text) { window.copied = text; }}});
  }, records);
  await page.goto(url);
  await ready(page);
  return page;
}
async function seed(page, scene) {
  await page.evaluate(([key, value]) => localStorage.setItem(key, JSON.stringify(value)), [workspace, scene]);
  await page.reload();
  await ready(page);
}

test("Fresh load shows the default pair, stores no pair and checks only the reference radio", async t => {
  const page = await start(t, {records: {[legacy]: {}}});
  // A legacy grip record makes the first load write the workspace.
  assert.deepEqual(await pair(page), ["aaa","e12"]);
  assert.equal((await stored(page)).pair, null);
  assert.equal(await page.locator("#measurements input[type=radio]:checked").count(), 1);
  assert.equal(await page.locator("#measure-aaa input[type=radio]").isChecked(), true);
});

test("Choosing the comparison as reference swaps the pair and stores it", async t => {
  const page = await start(t);
  await page.selectOption("#pair-reference", "e12");
  assert.deepEqual(await pair(page), ["e12","aaa"]);
  assert.deepEqual((await stored(page)).pair, ["e12","aaa"]);
});

test("Swap flips the table differences", async t => {
  const page = await start(t);
  assert.match(await page.innerText("#measure-e12 [data-dimension=head] .difference"), /^\+4\.8 mm/);
  await page.click("#pair-swap");
  assert.match(await page.innerText("#measure-aaa [data-dimension=head] .difference"), /^−4\.8 mm/);
});

test("A chip pick sets the comparison and selects the light; the reference chip only selects", async t => {
  const page = await start(t);
  await page.click('.measure-strip [data-model="ace"]');
  assert.equal(await page.inputValue("#pair-comparison"), "ace");
  assert.equal(await page.locator("#row-ace.bench-selected").count(), 1);
  await page.click('.measure-strip [data-model="aaa"]');
  assert.equal(await page.locator("#row-aaa.bench-selected").count(), 1);
  assert.deepEqual(await pair(page), ["aaa","ace"]);
});

test("A table row pick sets the comparison", async t => {
  const page = await start(t);
  await page.click("#measure-hds [data-dimension=length]");
  assert.equal(await page.inputValue("#pair-comparison"), "hds");
});

test("Picking a hidden light's lineup row shows it and sets the comparison", async t => {
  const page = await start(t);
  await page.click("#row-pd25 .eye");
  assert.equal(await page.getAttribute("#row-pd25 .eye", "aria-pressed"), "false");
  await page.click("#row-pd25 .name");
  assert.equal(await page.getAttribute("#row-pd25 .eye", "aria-pressed"), "true");
  assert.equal(await page.inputValue("#pair-comparison"), "pd25");
});

test("A chip pick during Rearrange leaves the pair alone", async t => {
  const page = await start(t);
  await page.click("[data-bench=arrange]");
  await page.click('.measure-strip [data-model="hds"]');
  assert.deepEqual(await pair(page), ["aaa","e12"]);
});

test("The table radio sets the reference everywhere", async t => {
  const page = await start(t);
  await page.check("#measure-hds input[type=radio]");
  assert.equal(await page.inputValue("#pair-reference"), "hds");
  assert.equal(await page.getAttribute("#row-hds .make-reference", "aria-pressed"), "true");
  assert.match(await page.innerText("#reference-context"), /Compared with HDS EDC Rotary/);
});

test("A null pair follows the visible lineup without being stored", async t => {
  const page = await start(t, {records: {[legacy]: {}}});
  const scene = await stored(page);
  scene.order.reverse();
  scene.active = "hds";
  for (const id of scene.order) scene.visibility[id] = ["hds","e05"].includes(id);
  await seed(page, scene);
  assert.deepEqual(await pair(page), ["hds","e05"]);
  await page.click("#show-all");
  assert.deepEqual(await pair(page), ["aaa","e12"]);
  assert.equal((await stored(page)).pair, null);
});

test("Overlay follows the pair bar and has no pair controls of its own", async t => {
  const page = await start(t);
  await mode(page, "overlay");
  const before = await page.innerText(".overlay-sentence");
  await page.selectOption("#pair-comparison", "pd40r");
  assert.notEqual(await page.innerText(".overlay-sentence"), before);
  for (const selector of ["#overlay-reference","#overlay-candidate",".overlay-swap","[data-pair]","#compare-selected","#clear-reference"])
    assert.equal(await page.locator(selector).count(), 0, selector);
});

test("The held light and the pair are independent", async t => {
  const page = await start(t);
  await mode(page, "hand");
  assert.deepEqual(await pair(page), ["aaa","e12"]);
  await page.selectOption("#held-model", "hds");
  assert.deepEqual(await pair(page), ["aaa","e12"]);
  await page.selectOption("#pair-comparison", "ace");
  assert.equal(await page.inputValue("#held-model"), "hds");
});

test("A stored table reference is ignored and kept as stored", async t => {
  const page = await start(t, {records: {[legacy]: {}}});
  const scene = await stored(page);
  Object.assign(scene, {baseline: "e05", checked: [], pair: ["a3","e05"]});
  await seed(page, scene);
  assert.equal(await page.locator("#measure-a3 input[type=radio]").isChecked(), true);
  await page.selectOption("#pair-comparison", "hds");
  const saved = await stored(page);
  assert.deepEqual(saved.pair, ["a3","hds"]);
  assert.equal(saved.baseline, "e05");
});

test("During a link preview the pair bar is inert and the mode buttons still work", async t => {
  const page = await start(t);
  await page.click("#share-open");
  await page.click("#copy-link");
  await page.waitForFunction(() => !!window.copied);
  const link = await page.evaluate(() => window.copied);
  await page.click("#share-close");
  await page.click("#share-open");
  await page.fill("#incoming-link", link);
  await page.click("#open-form button");
  await page.waitForSelector("#incoming:not([hidden])");
  assert.equal(await page.locator("#pair-bar").evaluate(node => node.inert), true);
  await mode(page, "overlay");
  assert.equal(await page.evaluate(() => document.body.dataset.mode), "overlay");
});

for (const [width, height] of [[390,844],[320,568]]) test("At " + width + "×" + height + " on touch the pair bar fits with 44 px selects", async t => {
  const page = await start(t, {viewport: {width, height}, touch: true});
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
  for (const id of ["#pair-reference","#pair-comparison"]) {
    const box = await page.locator(id).boundingBox();
    assert.ok(box.height >= 44, id + " " + box.height);
  }
  const toggle = page.locator(".sheet-toggle");
  if (await toggle.isVisible() && !await page.isVisible("#row-aaa .make-reference")) await toggle.tap();
  for (const id of ["#pair-swap","#row-aaa .make-reference"]) {
    const box = await page.locator(id).boundingBox();
    assert.ok(box.height >= 44 && box.width >= 44, id + " " + box.width + "×" + box.height);
  }
});

test("Carry rows state each light's total beside its difference", async t => {
  const page = await start(t);
  await page.click("#carry-chart summary");
  assert.equal(await page.inputValue("#carry-unit"), "quarter");
  const row = name => page.locator(".carry-row").filter({hasText: name});
  assert.equal(await row("Fenix E12 V3.0").locator(".carry-total").innerText(), "≈ 9.5 quarters total");
  assert.equal(await row("Lumintop Tool AAA").locator(".carry-total").innerText(), "≈ 4.7 quarters total");
  assert.match(await row("Fenix E12 V3.0").innerText(), /\+4\.8 quarters/);
});

test("Showing a light from its row leaves the pair alone when placement is rejected", async t => {
  const page = await start(t, {records: {[legacy]: {}}});
  const scene = await stored(page);
  scene.placements.e12.origin = [9940,0,0];
  for (const id of ["hds","ace"]) {
    scene.visibility[id] = false;
    scene.placements[id].placed = false;
  }
  await seed(page, scene);
  await page.locator("#measure-hds").press("Enter");
  assert.deepEqual(await pair(page), ["aaa","hds"]);
  await page.locator("#measure-ace").press("Enter");
  assert.match(await page.innerText(".storage-status"), /10,000 mm/);
  assert.equal(await page.getAttribute("#row-ace .eye", "aria-pressed"), "false");
  assert.deepEqual(await pair(page), ["aaa","hds"]);
});
