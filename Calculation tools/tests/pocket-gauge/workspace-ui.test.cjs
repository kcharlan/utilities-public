const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("@playwright/test");
const { checkedPage, collapsePanel, emulate, idle, resize } = require("./browser-page.cjs");
const { pathToFileURL } = require("node:url");
const { resolve } = require("node:path");
const url = pathToFileURL(require("./page-path.cjs")).href;
let browser;
before(async () => {
  browser = await chromium.launch({ channel: "chrome", args: ["--enable-unsafe-swiftshader"] });
});
after(async () => browser?.close());

async function localPage(t, options) {
  const page = await checkedPage(browser, options);
  t.after(() => page.close());
  return page;
}

test("Workspace fit keeps offline type, canvas and fullscreen controls usable", async t => {
  const page = await localPage(t, { reducedMotion: "reduce" });
  await page.addInitScript(() => {
    Element.prototype.requestFullscreen = async () => { throw new Error("Fullscreen unavailable"); };
  });
  await page.goto(url);
  await page.waitForSelector("#models .row");
  const loaded = await page.evaluate(async () => {
    await document.fonts.ready;
    return Promise.all(['400 16px "IBM Plex Sans"', '600 16px "IBM Plex Sans"', '600 20px "IBM Plex Sans Condensed"']
      .map(async font => (await document.fonts.load(font, "Ø≈−")).length));
  });
  assert.deepEqual(loaded, [1, 1, 1]);
  for (const [width, height] of [[1440,900],[1024,768]]) {
    await resize(page, width, height);
    const canvas = page.locator("#scene");
    const sidebar = page.locator("#collapse-panel");
    const expand = page.locator("#expand-workspace");
    await page.waitForFunction(() => document.body.dataset.ready === "true");
    // Ruling (Task 2 "Heights"): default panel shrinks the stage; collapse it so this geometry check runs on a full-height stage.
    await collapsePanel(page);
    await idle(page);
    assert.equal(await page.locator("[data-view=front]").getAttribute("aria-pressed"), "true");
    const rulers = await page.locator("#rulers path").evaluateAll(paths => paths.map(p => p.getBBox().height));
    assert.equal(rulers.length, 10);
    assert.ok(rulers.every(h => Number.isFinite(h) && h > 50), "Every projected light has positive measurable length");
    assert.equal(await page.getByText(/Use a wider viewport/).count(), 0);
    const original = await canvas.boundingBox();
    // On Front the ten tails share a datum. The quarter extends the row
    // beyond the last light. Read the camera independently from its scale.
    const projected = await page.evaluate(() => {
      const paths = [...document.querySelectorAll("#rulers path")].map(p => p.getBBox());
      const px = paths.at(-1).height / 138;
      return { span: paths.at(-1).x - paths[0].x, px };
    });
    assert.ok(projected.span > original.width * 0.65);
    const measuredWidth = projected.span + (33.2 + 24 + 24.26) * projected.px;
    assert.ok(measuredWidth >= (original.width - 32) * 0.9);
    assert.ok(measuredWidth <= original.width);
    const viewer = await page.locator(".viewer").boundingBox();
    assert.ok(Math.abs(original.y + original.height - viewer.y - viewer.height) < 2);
    await sidebar.click();
    assert.ok((await canvas.boundingBox()).width > original.width);
    await page.waitForFunction(() => {
      const c = document.querySelector("#scene");
      return Math.abs(c.width / c.height - c.clientWidth / c.clientHeight) < 0.02;
    });
    await sidebar.click();
    await expand.focus();
    await page.keyboard.press("Enter");
    await page.waitForSelector(".workspace.expanded");
    assert.equal((await page.locator(".workspace").boundingBox()).height, height);
    await page.keyboard.press("Escape");
    await page.waitForSelector(".workspace.expanded", {state:"detached"});
    assert.equal(await page.evaluate(() => document.activeElement.id), "expand-workspace");
  }
});

test("Local comparison stays offline at desktop and compact sizes in both themes", async t => {
  const page = await localPage(t, {hasTouch:true, reducedMotion:"reduce"});
  await page.goto(url);
  await page.waitForSelector("#models .row", {state:"attached"});
  for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
    await resize(page, width, height);
    for (const colorScheme of ["light","dark"]) {
      await emulate(page, { colorScheme });
      await page.waitForFunction(theme => document.documentElement.dataset.theme === theme, colorScheme);
      for (const mode of ["bench","overlay","hand"]) {
        await page.locator('.modebar [data-mode="'+mode+'"]').click();
        await page.waitForFunction(m => document.body.dataset.mode === m, mode);
        assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), [width,height,colorScheme,mode].join(" "));
        const surface = await page.locator(".workspace").boundingBox();
        assert.ok(surface.height > 100, "Workspace collapsed at " + [width,height,mode].join(" "));
        const tools = await page.locator(".workspace-tools").boundingBox();
        for (const selector of ["#count", ".sheet-toggle"]) {
          const control = await page.locator(selector).boundingBox();
          if (control) assert.ok(control.x + control.width <= tools.x || control.x >= tools.x + tools.width ||
            control.y >= tools.y + tools.height || control.y + control.height <= tools.y,
            "Workspace tools cover " + selector + " at " + [width,height,mode].join(" "));
        }
        if (mode === "hand" && width < 741) {
          const hand = await page.locator(".hand-stage").boundingBox();
          const sheet = await page.locator(".sheet-toggle").boundingBox();
          assert.ok(Math.abs(hand.y + hand.height - sheet.y) < 2, "In hand should fill the viewer");
        }
        if (process.env.ASTRA_CAPTURES) {
          await idle(page);
          await page.screenshot({path:resolve(process.env.ASTRA_CAPTURES, [width,height,colorScheme,mode].join("-")+".png")});
        }
      }
    }
  }
});
