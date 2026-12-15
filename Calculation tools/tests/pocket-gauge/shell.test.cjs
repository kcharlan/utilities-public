const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("@playwright/test");
const { resolve } = require("node:path");
const { pathToFileURL } = require("node:url");
const { checkedPage, emulate, idle, resize } = require("./browser-page.cjs");

const url = pathToFileURL(require("./page-path.cjs")).href;
const workspaceKey = "pocket-gauge.workspace.v1";
let browser;
before(async () => { browser = await chromium.launch({channel: "chrome", args: ["--enable-unsafe-swiftshader"]}); });
after(async () => browser?.close());
const ready = page => page.waitForSelector('body[data-ready="true"]');
const mode = (page, value) => page.locator('.modebar [data-mode="' + value + '"]').click();
const box = (page, selector) => page.locator(selector).first().evaluate(node => {
  const {x, y, width, height, top, right, bottom, left} = node.getBoundingClientRect();
  return {x, y, width, height, top, right, bottom, left};
});
async function start(t, {viewport = {width: 1440, height: 900}, touch = false, records = {}, raw = {}, fullscreen = false} = {}) {
  const page = await checkedPage(browser, {viewport, hasTouch: touch, reducedMotion: "reduce"});
  t.after(() => page.close());
  page.setDefaultTimeout(8000);
  await page.addInitScript(([records, raw, fullscreen]) => {
    if (!sessionStorage.getItem("seed")) {
      sessionStorage.setItem("seed", "yes");
      for (const [key, value] of Object.entries(records)) localStorage.setItem(key, JSON.stringify(value));
      for (const [key, value] of Object.entries(raw)) localStorage.setItem(key, value);
    }
    if (fullscreen) Element.prototype.requestFullscreen = async () => { throw new Error("Fullscreen unavailable"); };
  }, [records, raw, fullscreen]);
  await page.goto(url);
  await ready(page);
  await idle(page);
  return page;
}
const stageArea = page => page.evaluate(() =>
  document.querySelector(".workspace > .viewer:not([hidden]), .workspace > .mode-root:not([hidden])").getBoundingClientRect().height);

for (const [width, height] of [[1440, 900], [1280, 720]]) {
  test("Wide shell at " + width + "×" + height + " fits the viewport with the rail, stage, strip and panel", async t => {
    const page = await start(t, {viewport: {width, height}});
    const facts = await page.evaluate(() => {
      const rect = selector => document.querySelector(selector).getBoundingClientRect();
      const strip = document.getElementById("pair-strip");
      return {
        scroll: document.documentElement.scrollHeight, inner: innerHeight,
        stage: rect(".workspace > .viewer").height, viewerBottom: rect(".workspace > .viewer").bottom,
        sideRight: rect("aside.side").right, stageLeft: rect("#stage").left, stripTop: rect("#pair-strip").top,
        modebar: strip.contains(document.querySelector(".modebar")), summary: strip.contains(document.getElementById("pair-summary")),
        panel: document.querySelector(".workspace").contains(document.getElementById("panel")),
      };
    });
    assert.equal(facts.scroll, facts.inner);
    assert.ok(facts.stage >= 300 - 0.5, "Stage area " + facts.stage);
    assert.ok(facts.sideRight <= facts.stageLeft + 0.5);
    assert.ok(Math.abs(facts.stripTop - facts.viewerBottom) <= 2);
    assert.ok(facts.modebar && facts.summary && facts.panel);
  });
}

test("Performance is a full-height tab under the header in the wide shell", async t => {
  const page = await start(t);
  assert.equal(await page.locator("#panel-header #performance-open").getAttribute("role"), "tab");
  const check = async () => {
    assert.ok(await page.evaluate(() => document.getElementById("performance").matches(":modal")));
    const dialog = await box(page, "#performance"), header = await box(page, "header.top");
    const size = await page.evaluate(() => [innerWidth, innerHeight]);
    assert.ok(Math.abs(dialog.top - header.bottom) <= 1, dialog.top + " " + header.bottom);
    assert.ok(Math.abs(dialog.left) <= 1 && Math.abs(dialog.right - size[0]) <= 1 && Math.abs(dialog.bottom - size[1]) <= 1);
  };
  await page.click("#performance-open");
  await check();
  assert.ok(await page.isVisible("header.top"));
  assert.equal(await page.innerText("#performance-close"), "Measurements");
  await page.click("#performance-close");
  assert.equal(await page.evaluate(() => document.getElementById("performance").open), false);
  assert.equal(await page.evaluate(() => document.activeElement.id), "performance-open");
  await page.click("#performance-open");
  await check();
  await page.keyboard.press("Escape");
  assert.equal(await page.evaluate(() => document.getElementById("performance").open), false);
  assert.equal(await page.evaluate(() => document.activeElement.id), "performance-open");

  await page.click("#performance-open");
  await resize(page, 390, 844);
  assert.ok(await page.evaluate(() => document.getElementById("performance").matches(":modal")));
  assert.equal(await page.innerText("#performance-close"), "Close ×");
  await page.keyboard.press("Escape");

  await resize(page, 1440, 900);
  await page.click("#performance-open");
  const before = await box(page, "header.top");
  await resize(page, 1024, 768);
  await page.waitForFunction(() => document.querySelector(".topin").classList.contains("pair-row"));
  await page.waitForFunction(() => Math.abs(document.getElementById("performance").getBoundingClientRect().top -
    document.querySelector("header.top").getBoundingClientRect().bottom) <= 1);
  assert.ok((await box(page, "header.top")).height > before.height, "The pair bar wraps onto its own row");
  assert.ok(await page.evaluate(() => document.getElementById("performance").open));
});

test("A storage notice shrinks the wide workspace instead of scrolling the page", async t => {
  const page = await start(t, {raw: {[workspaceKey]: "{"}});
  assert.ok((await page.innerText(".storage-status")).trim().length > 0);
  assert.equal(await page.evaluate(() => document.documentElement.scrollHeight), 900);
});

test("At 1440×900 the rail stays beside Overlay and In hand without its Bench-only parts", async t => {
  const page = await start(t);
  for (const name of ["overlay", "hand"]) {
    await mode(page, name);
    await page.waitForFunction(m => document.body.dataset.mode === m, name);
    await idle(page);
    const root = 'section.mode-root:not([hidden])';
    assert.ok(await page.isVisible("aside.side"), name);
    assert.ok(await page.isVisible(root + " .mode-panel"), name);
    assert.equal(await page.isVisible("#show-all"), false);
    assert.equal(await page.isVisible("#line-up-visible"), false);
    assert.equal(await page.isVisible("#row-a3 .isolate"), false);
    assert.equal(await page.isVisible("aside.side > .camera-options"), false);
    assert.ok(await page.isVisible("#row-a3 .eye"));
    const widths = await page.locator(root + " canvas").evaluateAll(nodes => nodes.map(node => node.getBoundingClientRect().width));
    assert.ok(Math.max(...widths) > 500, name + " " + widths);
  }
});

test("At 1024×768 Overlay and In hand hide the rail and Bench shows it again", async t => {
  const page = await start(t, {viewport: {width: 1024, height: 768}});
  for (const name of ["overlay", "hand"]) {
    await mode(page, name);
    await page.waitForFunction(m => document.body.dataset.mode === m, name);
    assert.equal(await page.isVisible("aside.side"), false, name);
    assert.ok(await page.isVisible("section.mode-root:not([hidden]) .mode-panel"), name);
  }
  await mode(page, "bench");
  assert.ok(await page.isVisible("aside.side"));
});

test("Outside the wide shell the page flows and scrolls as before", async t => {
  const page = await start(t, {viewport: {width: 390, height: 844}});
  for (const [width, height] of [[390, 844], [844, 390], [900, 650]]) {
    await resize(page, width, height);
    const facts = await page.evaluate(() => {
      const workspace = document.querySelector(".workspace"), panel = document.getElementById("panel");
      const modebar = document.querySelector(".modebar");
      return {
        scrolls: document.documentElement.scrollHeight > innerHeight,
        modebarVisible: modebar.getClientRects().length > 0,
        modebarBefore: !!(modebar.compareDocumentPosition(workspace) & Node.DOCUMENT_POSITION_FOLLOWING) && !workspace.contains(modebar),
        panelAfter: !!(workspace.compareDocumentPosition(panel) & Node.DOCUMENT_POSITION_FOLLOWING) && !workspace.contains(panel),
      };
    });
    const label = width + "×" + height;
    assert.equal(await page.isVisible("#panel-divider"), false, label);
    assert.deepEqual(facts, {scrolls: true, modebarVisible: true, modebarBefore: true, panelAfter: true}, label);
    if (width !== 900) assert.ok(await page.isVisible(".sheet-toggle"), label);
  }
});

test("The pair strip states the comparison against the reference in units and carry objects", async t => {
  const page = await start(t);
  await page.selectOption("#pair-reference", "aaa");
  await page.selectOption("#pair-comparison", "e12");
  const summary = () => page.innerText("#pair-summary");
  assert.match(await summary(),
    /81\.5 mm.*Same.*19\.3 mm.*\+4\.8 mm.*17\.4 mm.*\+2\.9 mm.*53\.9 g.*≈ 9\.5 quarters.*\+27\.4 g.*≈ 4\.8 quarters/s);
  await page.click("#carry-chart summary");
  await page.selectOption("#carry-unit", "aa");
  assert.match(await summary(), /≈ 2\.3 AA cells.*≈ 1\.2 AA cells/s);
  await page.click('[data-unit="in"]');
  const inches = await summary();
  assert.match(inches, /in/);
  assert.doesNotMatch(inches, /mm/);
});

test("The panel divider resizes the panel within the stage minimum", async t => {
  const page = await start(t);
  const panel = () => box(page, "#panel"), scene = () => box(page, "#scene");
  const [panel0, scene0] = [await panel(), await scene()];
  await page.focus("#panel-divider");
  await page.keyboard.press("ArrowUp");
  const [panel1, scene1] = [await panel(), await scene()];
  assert.ok(Math.abs(panel1.height - panel0.height - 40) <= 1, panel0.height + " → " + panel1.height);
  assert.ok(Math.abs(scene0.height - scene1.height - 40) <= 1, scene0.height + " → " + scene1.height);
  await page.keyboard.press("Enter");
  assert.ok(Math.abs((await panel()).height - (await box(page, "#panel-header")).height) <= 1);
  for (let i = 0; i < 20; i++) await page.keyboard.press("ArrowUp");
  assert.ok(Math.abs(await stageArea(page) - 300) <= 1, String(await stageArea(page)));
  await mode(page, "overlay");
  await resize(page, 900, 650);
  await resize(page, 1440, 900);
  assert.ok(await page.isVisible("aside.side"));
  assert.ok(await page.evaluate(() => document.getElementById("pair-strip").contains(document.querySelector(".modebar"))));
});

test("Fullscreen keeps the strip and panel and Performance opens from the top edge", async t => {
  const page = await start(t, {fullscreen: true});
  await page.click("#expand-workspace");
  await page.waitForSelector(".workspace.expanded");
  assert.equal((await box(page, ".workspace")).height, 900);
  assert.ok(await page.evaluate(() => document.querySelector(".workspace.expanded").contains(document.getElementById("panel"))));
  await page.click("#performance-open");
  assert.ok(Math.abs((await box(page, "#performance")).top) <= 1);
});

test("Shell controls keep touch sizes and no horizontal overflow in every mode", async t => {
  const page = await start(t, {touch: true});
  for (const [width, height] of [[1440, 900], [1024, 768], [390, 844], [320, 568], [844, 390]]) {
    await resize(page, width, height);
    for (const colorScheme of ["light", "dark"]) {
      await emulate(page, {colorScheme});
      await page.waitForFunction(theme => document.documentElement.dataset.theme === theme, colorScheme);
      for (const name of ["bench", "overlay", "hand"]) {
        await mode(page, name);
        await page.waitForFunction(m => document.body.dataset.mode === m, name);
        const label = [width, height, colorScheme, name].join(" ");
        const facts = await page.evaluate(() => {
          const wide = matchMedia("(min-width:1024px) and (min-height:700px)").matches;
          const small = [...document.querySelectorAll("#pair-bar :is(button,select),#pair-strip :is(button,select,input),#panel-header button")]
            .filter(node => node.getClientRects().length).filter(node => node.getBoundingClientRect().height < 44).map(node => node.id || node.textContent);
          return {overflow: document.documentElement.scrollWidth > innerWidth, small, wide,
            divider: document.getElementById("panel-divider").getBoundingClientRect().height};
        });
        assert.equal(facts.overflow, false, label);
        assert.deepEqual(facts.small, [], label);
        if (facts.wide) assert.ok(facts.divider >= 44, label);
      }
    }
  }
});

const headerRows = page => page.evaluate(() => {
  const items = [...document.querySelector(".topin").children].filter(node => node.getClientRects().length);
  const first = items[0].getBoundingClientRect();
  return items.some(node => node.getBoundingClientRect().top >= first.bottom - 1) ? 2 : 1;
});
const labelsShown = page => page.evaluate(() =>
  [...document.querySelectorAll(".topin .appearance>span,.topin .units>span")].every(node => node.getClientRects().length > 0));

test("The header keeps its labels when one row fits and drops them before wrapping the pair bar", async t => {
  const page = await start(t, {viewport: {width: 1920, height: 1080}});
  assert.equal(await headerRows(page), 1);
  assert.ok(await labelsShown(page), "Appearance and Units labels show at 1920");
  await resize(page, 1440, 900);
  await page.waitForFunction(() => document.querySelector(".topin").classList.contains("short-labels"));
  await idle(page);
  assert.equal(await headerRows(page), 1);
  assert.equal(await labelsShown(page), false);
  assert.equal(await page.getAttribute("#appearance", "aria-label"), "Appearance");
  assert.equal(await page.getAttribute(".topin .seg", "aria-label"), "Measurement units");
  await resize(page, 1920, 1080);
  await page.waitForFunction(() => !document.querySelector(".topin").className.match(/short-labels|pair-row/));
  assert.ok(await labelsShown(page));
});

test("Panel tabs and the divider describe their state", async t => {
  const page = await start(t);
  const selected = () => page.evaluate(() => ["tab-measurements", "performance-open"].map(id => document.getElementById(id).getAttribute("aria-selected")));
  // Final review M4: the Measurements tab controls section.data (#table-panel), not the panel that contains the tablist.
  assert.equal(await page.getAttribute("#tab-measurements", "aria-controls"), "table-panel");
  assert.equal(await page.getAttribute("#performance-open", "aria-controls"), "performance");
  const values = () => page.evaluate(() => {
    const divider = document.getElementById("panel-divider");
    return {now: +divider.getAttribute("aria-valuenow"), min: +divider.getAttribute("aria-valuemin"), max: +divider.getAttribute("aria-valuemax"),
      panel: document.getElementById("panel").offsetHeight, header: document.getElementById("panel-header").offsetHeight};
  });
  const initial = await values();
  assert.equal(initial.now, initial.panel);
  assert.equal(initial.min, initial.header);
  assert.ok(initial.max > initial.now);
  await page.focus("#panel-divider");
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.getElementById("panel-divider").getAttribute("aria-valuenow") ===
    String(document.getElementById("panel").offsetHeight));
  assert.equal((await values()).now, initial.header);
  assert.deepEqual(await selected(), ["true", "false"]);
  await page.click("#performance-open");
  await page.waitForFunction(() => document.getElementById("performance-open").getAttribute("aria-selected") === "true");
  assert.deepEqual(await selected(), ["false", "true"]);
  await page.click("#performance-close");
  await page.waitForFunction(() => document.getElementById("performance-open").getAttribute("aria-selected") === "false");
  assert.deepEqual(await selected(), ["true", "false"]);
});

test("The pair strip reads with spaces and follows a configuration change of a pair light", async t => {
  const page = await start(t);
  await page.selectOption("#pair-reference", "aaa");
  await page.selectOption("#pair-comparison", "e12");
  assert.match(await page.textContent("#pair-summary"), /Length 81\.5 mm Same Head Ø 19\.3 mm \+4\.8 mm/);
  await page.selectOption("#pair-comparison", "e05");
  assert.match(await page.textContent("#pair-summary"), /Loaded weight 63\.8 g/);
  // Alkaline cells have no rated loaded weight for this light, so the weight becomes unknown.
  await page.selectOption("#measure-e05 select.profile-choice", "cool-alkaline");
  assert.match(await page.textContent("#pair-summary"), /Loaded weight — —/);
});

for (const touch of [false, true]) test("Bench toolbar buttons stay clear of the workspace tools" + (touch ? " on touch" : ""), async t => {
  const page = await start(t, {touch});
  for (const [width, height] of [[1024, 768], [1440, 900]]) {
    await resize(page, width, height);
    const blocked = await page.evaluate(() => {
      const toolbar = document.querySelector(".workspace .toolbar");
      toolbar.scrollLeft = 0;
      const tools = document.querySelector(".workspace-tools").getBoundingClientRect();
      return [...toolbar.querySelectorAll("button")].filter(button => button.getClientRects().length).filter(button => {
        const box = button.getBoundingClientRect();
        const overlaps = box.left < tools.right && box.right > tools.left && box.top < tools.bottom && box.bottom > tools.top;
        const hit = document.elementFromPoint(box.right - 1, box.top + box.height / 2);
        return overlaps || !button.contains(hit);
      }).map(button => button.textContent);
    });
    assert.deepEqual(blocked, [], width + "×" + height);
  }
});

for (const touch of [false, true]) test("The phone header keeps two rows and never strands one button" + (touch ? " on touch" : ""), async t => {
  const page = await start(t, {viewport: {width: 390, height: 844}, touch});
  for (const [width, height] of [[390, 844], [320, 568]]) {
    await resize(page, width, height);
    const rows = await page.evaluate(() => {
      const rows = [];
      for (const node of [...document.querySelector(".topin").children].filter(node => node.getClientRects().length)) {
        const box = node.getBoundingClientRect();
        const row = rows.find(row => box.top < row.bottom && box.bottom > row.top);
        if (row) { row.items.push(node); row.top = Math.min(row.top, box.top); row.bottom = Math.max(row.bottom, box.bottom); }
        else rows.push({top: box.top, bottom: box.bottom, items: [node]});
      }
      return rows.map(row => row.items.map(node => node.tagName + "#" + (node.id || node.className)));
    });
    const label = width + "×" + height + " " + JSON.stringify(rows);
    if (width === 390) assert.ok(rows.length <= 2, label);
    assert.ok(rows.every(row => !(row.length === 1 && row[0].startsWith("BUTTON"))), label);
    for (const [id, name] of [["library-open", "Library"], ["share-open", "Share"]]) {
      const facts = await page.locator("#" + id).evaluate(node => {
        const box = node.getBoundingClientRect();
        return {width: box.width, height: box.height, text: node.textContent.trim()};
      });
      assert.equal(facts.text, name);
      assert.ok(facts.width >= 44 && facts.height >= 44, label + " " + id);
      assert.ok(await page.getByRole("button", {name, exact: true}).isVisible(), label + " " + name);
    }
  }
});

test("Panel tabs use roving focus and name the table section they control", async t => {
  const page = await start(t);
  const state = () => page.evaluate(() => ({
    focus: document.activeElement.id,
    tabbable: ["tab-measurements", "performance-open"].filter(id => document.getElementById(id).tabIndex === 0),
    open: document.getElementById("performance").open,
  }));
  const controls = await page.getAttribute("#tab-measurements", "aria-controls");
  assert.ok(controls);
  assert.ok(await page.evaluate(id => document.getElementById(id)?.matches("section.data"), controls));
  assert.deepEqual((await state()).tabbable, ["tab-measurements"]);
  await page.focus("#tab-measurements");
  await page.keyboard.press("ArrowRight");
  assert.deepEqual(await state(), {focus: "performance-open", tabbable: ["tab-measurements"], open: false});
  await page.keyboard.press("ArrowRight");
  assert.equal((await state()).focus, "tab-measurements");
  await page.keyboard.press("ArrowLeft");
  assert.equal((await state()).focus, "performance-open");
  await page.keyboard.press("Home");
  assert.equal((await state()).focus, "tab-measurements");
  await page.keyboard.press("End");
  assert.deepEqual(await state(), {focus: "performance-open", tabbable: ["tab-measurements"], open: false});
  await page.keyboard.press("Enter");
  await page.waitForFunction(() => document.getElementById("performance").open);
  assert.deepEqual((await state()).tabbable, ["performance-open"]);
  await page.keyboard.press("Escape");
  await page.waitForFunction(() => !document.getElementById("performance").open);
  assert.deepEqual((await state()).tabbable, ["tab-measurements"]);
});

for (const [width, height, minimum] of [[1024, 768, 236], [1280, 800, 280], [1440, 900, 372]]) {
  test("The canvas is at least " + minimum + " px tall at " + width + "×" + height, async t => {
    const page = await start(t, {viewport: {width, height}});
    const facts = await page.evaluate(() => ({
      scene: document.getElementById("scene").getBoundingClientRect().height,
      scroll: document.documentElement.scrollHeight, inner: innerHeight,
    }));
    assert.ok(facts.scene >= minimum, "Canvas height " + facts.scene);
    assert.equal(facts.scroll, facts.inner);
  });
}

test("The pair strip is one row with the mode tabs beside the summary", async t => {
  const page = await start(t);
  await page.selectOption("#pair-reference", "aaa");
  await page.selectOption("#pair-comparison", "e12");
  await idle(page);
  const [tabs, summary, strip] = [await box(page, "nav.modebar"), await box(page, "#pair-summary"), await box(page, "#pair-strip")];
  assert.ok(tabs.top < summary.bottom, "Tabs top " + tabs.top + " vs summary bottom " + summary.bottom);
  assert.ok(tabs.bottom > summary.top, "Tabs bottom " + tabs.bottom + " vs summary top " + summary.top);
  assert.ok(tabs.right <= summary.left, "Tabs right " + tabs.right + " vs summary left " + summary.left);
  assert.ok(strip.height <= 60, "Pair strip height " + strip.height);
  assert.match(await page.innerText("#pair-summary"), /≈ 9\.5 quarters.*≈ 4\.8 quarters/s);
});

test("A mouse page uses the shorter toolbar, lineup strip, panel tabs and table controls at 1440×900", async t => {
  const page = await start(t);
  const heights = {};
  for (const selector of [".workspace .toolbar", ".workspace .measure-strip", "#panel-header", "#panel .data>.view-actions"]) {
    heights[selector] = (await box(page, selector)).height;
  }
  assert.ok(heights[".workspace .toolbar"] <= 44, JSON.stringify(heights));
  assert.ok(heights[".workspace .measure-strip"] <= 43, JSON.stringify(heights));
  assert.ok(heights["#panel-header"] <= 37, JSON.stringify(heights));
  assert.ok(heights["#panel .data>.view-actions"] <= 36, JSON.stringify(heights));
});

test("A touch page keeps 44 px lineup strip buttons at 1440×900", async t => {
  const page = await start(t, {touch: true});
  const heights = await page.evaluate(() => [...document.querySelectorAll(".workspace .measure-strip button")]
    .map(node => node.getBoundingClientRect()).filter(r => r.width > 0 && r.height > 0).map(r => r.height));
  assert.ok(heights.length > 0);
  for (const height of heights) assert.ok(height >= 44 - 0.5, "Lineup button height " + height);
});
