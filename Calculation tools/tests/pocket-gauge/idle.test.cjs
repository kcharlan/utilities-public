const {test, before, after} = require("node:test");
const assert = require("node:assert/strict");
const {spawnSync} = require("node:child_process");
const {readdirSync, readFileSync} = require("node:fs");
const {join, resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const {chromium} = require("@playwright/test");
const {checkedPage, emulate, idle, resize} = require("./browser-page.cjs");

const url = pathToFileURL(require("./page-path.cjs")).href, key = "pocket-gauge.workspace.v1";
let browser;
before(async () => { browser = await chromium.launch({channel: "chrome", args: ["--enable-unsafe-swiftshader"]}); });
after(async () => browser?.close());
async function open(t, options = {}) {
  const page = await checkedPage(browser, {viewport: {width: 1440, height: 900}, reducedMotion: "reduce", ...options});
  t.after(() => page.close());
  // Records what the page looked like at the instant it reported ready.
  await page.addInitScript(() => new MutationObserver((records, observer) => {
    if (!document.body?.dataset.ready) return;
    observer.disconnect();
    window.atReady = {unfinished: pocketGaugeIdle.unfinished(),
      headerBottom: getComputedStyle(document.documentElement).getPropertyValue("--header-bottom")};
  }).observe(document, {attributes: true, subtree: true, attributeFilter: ["data-ready"]}));
  await page.goto(url);
  await page.waitForSelector("body[data-ready]");
  return page;
}
// Every box the layout decides, and every canvas's drawing size.
const layout = page => page.evaluate(() => ({
  header: document.querySelector(".topin").className,
  panelParent: document.getElementById("panel").parentNode.className,
  boxes: ["header.top", ".workspace", "#stage", "#panel", "nav.modebar"].map(selector => {
    const {x, y, width, height} = document.querySelector(selector).getBoundingClientRect();
    return [selector, x, y, width, height];
  }),
  canvases: [...document.querySelectorAll("canvas")].filter(canvas => canvas.clientWidth).map(canvas => [canvas.id || canvas.className, canvas.width, canvas.height]),
}));

test("The page reports ready only after its size observers have run and nothing is unfinished", async t => {
  const page = await open(t);
  const {unfinished, headerBottom} = await page.evaluate(() => atReady);
  assert.deepEqual(unfinished, []);
  // The header's size observer sets this on its first report, in the frame after startup.
  assert.match(headerBottom, /^\d+px$/);
});

test("A size change that arrives during startup does not end load or report ready", async t => {
  const page = await checkedPage(browser, {viewport: {width: 1440, height: 900}, reducedMotion: "reduce"});
  t.after(() => page.close());
  // Holds startup's lock request until the test lets it go.
  await page.addInitScript(() => {
    const request = navigator.locks.request.bind(navigator.locks);
    navigator.locks.request = (...args) => new Promise((done, fail) => window.startApp = () => request(...args).then(done, fail));
  });
  await page.goto(url);
  const held = await page.evaluate(async () => {
    const frame = () => new Promise(done => requestAnimationFrame(done));
    dispatchEvent(new Event("resize"));
    await frame();
    await frame();
    await frame();
    return {ready: document.body.dataset.ready ?? null, unfinished: pocketGaugeIdle.unfinished()};
  });
  assert.deepEqual(held, {ready: null, unfinished: ["load"]});
  await page.evaluate(() => { startApp(); });
  await idle(page);
  assert.equal(await page.evaluate(() => document.body.dataset.ready), "true");
});

test("idle waits for the header refit and the stage that follows a size change made without a resize", async t => {
  const page = await open(t, {viewport: {width: 1920, height: 1080}});
  const {before, first, second} = await page.evaluate(async () => {
    const facts = () => [document.querySelector(".topin").className, document.querySelector("header.top").offsetHeight,
      document.getElementById("scene").width, document.getElementById("scene").height].join(" ");
    const before = facts();
    document.querySelector("header.top").style.width = "900px";
    await waitIdle();
    const first = facts();
    await waitIdle();
    return {before, first, second: facts()};
  });
  assert.notEqual(first, before, "narrowing the header changes its rows and the stage");
  assert.equal(first, second, "nothing changed after the app first reported idle");
});

test("A delivered resize is unfinished layout until the app has responded", async t => {
  const page = await open(t);
  const {during, after} = await page.evaluate(async () => {
    dispatchEvent(new Event("resize"));
    const during = pocketGaugeIdle.unfinished();
    await waitIdle();
    return {during, after: pocketGaugeIdle.unfinished()};
  });
  assert.deepEqual(during, ["layout"]);
  assert.deepEqual(after, []);
});

test("Layout stays unfinished until the second animation callback after the last report", async t => {
  const page = await open(t);
  // Reports a size change in one frame and again in the next, and notes what is unfinished in each frame after.
  const seen = await page.evaluate(async () => {
    const frame = () => new Promise(done => requestAnimationFrame(done)), report = () => dispatchEvent(new Event("resize"));
    const seen = [], note = () => seen.push(pocketGaugeIdle.unfinished().join());
    await frame();
    report();
    await frame();
    note();
    report();
    await frame();
    note();
    await frame();
    note();
    return seen;
  });
  assert.deepEqual(seen, ["layout", "layout", ""]);
});

test("A resize is confirmed by the size the app's resize listener saw, not by the window's size", async t => {
  const page = await open(t);
  // The window reports a new width before any resize has been delivered to the app.
  await page.evaluate(() => Object.defineProperty(window, "innerWidth", {get: () => 1200}));
  await assert.rejects(idle(page, {width: 1200, height: 900}, 300), /Unfinished: a resize to 1200×900 \(the window is 1200×900\)/);
  await page.evaluate(() => dispatchEvent(new Event("resize")));
  await idle(page, {width: 1200, height: 900});
});

for (const touch of [false, true]) for (const [from, to] of [[[1440, 900], [390, 844]], [[390, 844], [1440, 900]], [[1440, 900], [1440, 720]]])
  test("After resize, the layout is the one a page opened at that size has: " + from.join("×") + " to " + to.join("×") + (touch ? " on touch" : ""), async t => {
    const resized = await open(t, {viewport: {width: from[0], height: from[1]}, hasTouch: touch});
    const fresh = await open(t, {viewport: {width: to[0], height: to[1]}, hasTouch: touch});
    await resize(resized, to[0], to[1]);
    assert.deepEqual(await layout(resized), await layout(fresh));
  });

test("A delayed save is unfinished until it is written, and idle waits for it", async t => {
  const page = await open(t);
  const {during, stored, after, saved} = await page.evaluate(async key => {
    document.querySelector("[data-unit=in]").click();
    const during = pocketGaugeIdle.unfinished(), stored = JSON.parse(localStorage.getItem(key))?.units ?? null;
    await waitIdle();
    return {during, stored, after: pocketGaugeIdle.unfinished(), saved: JSON.parse(localStorage.getItem(key)).units};
  }, key);
  assert.deepEqual(during, ["save"]);
  assert.notEqual(stored, "in");
  assert.deepEqual(after, []);
  assert.equal(saved, "in");
});

test("A crossfade is unfinished until its layer is removed, and idle waits for it", async t => {
  const page = await open(t, {reducedMotion: "no-preference"});
  const {during, layers, after, left} = await page.evaluate(async () => {
    document.querySelector("[data-view=top]").click();
    const during = pocketGaugeIdle.unfinished(), layers = document.querySelectorAll(".previous-frame").length;
    await waitIdle();
    return {during, layers, after: pocketGaugeIdle.unfinished(), left: document.querySelectorAll(".previous-frame").length};
  });
  assert.ok(during.includes("motion"), JSON.stringify(during));
  assert.equal(layers, 1);
  assert.deepEqual(after, []);
  assert.equal(left, 0);
});

test("Motion stays unfinished until the last of several crossfades has ended", async t => {
  const page = await open(t, {reducedMotion: "no-preference"});
  const {fades, afterFirst, after, left} = await page.evaluate(async () => {
    // Selecting a light fades its table row and its entry in the stage.
    document.querySelector("#row-aaa .key").click();
    const fades = document.getAnimations();
    const ended = new Promise(done => fades[0].addEventListener("finish", done));
    fades[0].finish();
    await ended;
    const afterFirst = pocketGaugeIdle.unfinished();
    await waitIdle();
    return {fades: fades.length, afterFirst, after: pocketGaugeIdle.unfinished(), left: document.getAnimations().length};
  });
  assert.equal(fades, 2);
  assert.ok(afterFirst.includes("motion"), JSON.stringify(afterFirst));
  assert.deepEqual(after, []);
  assert.equal(left, 0);
});

test("emulate waits until the app has taken up a colour-scheme switch", async t => {
  const page = await open(t);
  // The second "dark" changes nothing; emulate has to return for it too.
  for (const colorScheme of ["dark", "dark", "light", "dark"]) {
    await emulate(page, {colorScheme});
    assert.equal(await page.evaluate(() => document.documentElement.dataset.theme), colorScheme);
  }
});

test("emulate waits for the browser to report a colour-scheme switch, not for a count of frames", async t => {
  const page = await open(t);
  // With the signal answering at once, the wait for the report is the only wait left in emulate.
  await page.evaluate(() => { window.waitIdle = async () => {}; });
  for (const colorScheme of ["dark", "light", "dark"]) {
    await emulate(page, {colorScheme});
    assert.equal(await page.evaluate(() => document.documentElement.dataset.theme), colorScheme);
  }
});

test("idle fails with the unfinished work when the app does not become idle", async t => {
  const page = await open(t);
  await assert.rejects(idle(page, {width: 1441, height: 900}, 300),
    /The app was not idle after 0\.3 s\. Unfinished: a resize to 1441×900 \(the window is 1440×900\)/);
  await assert.rejects(idle(page, {width: 1440, height: 901}, 300), /Unfinished: a resize to 1440×901 \(the window is 1440×900\)/);
  // The click and the wait start in one task, so the short limit always passes before the save is due.
  await assert.rejects(page.evaluate(() => {
    document.querySelector("[data-unit=in]").click();
    return waitIdle(undefined, undefined, 20);
  }), /The app was not idle after 0\.02 s\. Unfinished: save\n/);
  await idle(page);
  await page.evaluate(() => window.requestAnimationFrame = () => 0);
  await assert.rejects(idle(page, {}, 300), /Unfinished: nothing when the limit passed \(no animation frames, or work that kept restarting\)\n/);
});

test("A wait in the page fails the same way", async t => {
  const page = await open(t);
  await assert.rejects(page.evaluate(() => waitIdle(1441, 900, 300)), /Unfinished: a resize to 1441×900 \(the window is 1440×900\)/);
});

test("A page error fails its test file and the file still exits", () => {
  const {NODE_TEST_CONTEXT, ...env} = process.env;
  // The limit only ends a hung run; the fixture exits by itself when its browser is closed.
  const run = spawnSync(process.execPath, [join(__dirname, "page-error.fixture.cjs")], {env, encoding: "utf8", timeout: 60000, killSignal: "SIGKILL"});
  assert.equal(run.status, 1, "exit status (null means it was still running at the limit)");
  assert.match(run.stderr, /Uncaught page errors or external requests:\n.*fixture page error/);
});

test("Test files wait on the app, not on time", () => {
  const banned = /\.setViewportSize\(|\.emulateMedia\(|\.waitForTimeout\(|requestAnimationFrame\(|setTimeout\(|setInterval\(|pocketGaugeIdle\(/g;
  // The helpers resize, emulate, set the limit and call the signal. This file counts frames to pin the signal's frame rule.
  const allowed = {"browser-page.cjs": /^(\.setViewportSize\(|\.emulateMedia\()$/, "idle-tools.cjs": /^(setTimeout\(|pocketGaugeIdle\()$/, "idle.test.cjs": /^requestAnimationFrame\($/};
  const found = readdirSync(__dirname).filter(name => name.endsWith(".cjs")).flatMap(name =>
    [...new Set(readFileSync(join(__dirname, name), "utf8").match(banned))].filter(call => !allowed[name]?.test(call)).map(call => name + " " + call));
  assert.deepEqual(found, [], "Resize, emulate and wait through resize, emulate, idle and waitIdle from browser-page.cjs");
});
