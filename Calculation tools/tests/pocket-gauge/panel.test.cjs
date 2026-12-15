const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("@playwright/test");
const { pathToFileURL } = require("node:url");
const { checkedPage, emulate, idle, resize } = require("./browser-page.cjs");

const url = pathToFileURL(require("./page-path.cjs")).href;
let browser;
before(async () => { browser = await chromium.launch({channel: "chrome", args: ["--enable-unsafe-swiftshader"]}); });
after(async () => browser?.close());
async function start(t, {viewport = {width: 1440, height: 900}, touch = false} = {}) {
  const page = await checkedPage(browser, {viewport, hasTouch: touch, reducedMotion: "reduce"});
  t.after(() => page.close());
  page.setDefaultTimeout(8000);
  await page.goto(url);
  await page.waitForSelector('body[data-ready="true"]');
  await idle(page);
  return page;
}
// Rows whose whole box is inside #panel and inside the visible part of .tablewrap.
const rowsInPanel = page => page.evaluate(() => {
  const panel = document.getElementById("panel").getBoundingClientRect();
  const wrap = document.querySelector("#panel .tablewrap"), box = wrap.getBoundingClientRect();
  const top = Math.max(panel.top, box.top + wrap.clientTop), bottom = Math.min(panel.bottom, box.top + wrap.clientTop + wrap.clientHeight);
  return [...document.querySelectorAll("#measurements tr")].filter(row => {
    const r = row.getBoundingClientRect();
    return r.height > 0 && r.top >= top - 0.5 && r.bottom <= bottom + 0.5;
  }).length;
});

for (const touch of [false, true]) {
  test("Physical rows are one line at 1440×900" + (touch ? " on a touch page" : ""), async t => {
    const page = await start(t, {touch});
    assert.equal(await page.inputValue("#table-view"), "Physical");
    const facts = await page.evaluate(() => {
      const rect = node => node.getBoundingClientRect();
      const row = document.getElementById("measure-a3"), name = rect(row.querySelector(".light-name"));
      const overlaps = node => { const r = rect(node); return r.top < name.bottom && r.bottom > name.top; };
      return {
        heights: [...document.querySelectorAll("#measurements tr")].map(node => rect(node).height),
        select: overlaps(row.querySelector("select.profile-choice")),
        inspect: overlaps(row.querySelector(".inspect-light")),
        title: row.querySelector(".light-name").title,
      };
    });
    assert.ok(facts.heights.length > 0);
    for (const height of facts.heights) assert.ok(height <= (touch ? 52 : 40), "Row height " + height);
    assert.ok(facts.select && facts.inspect);
    assert.equal(facts.title, "RovyVon Aurora A3 G4");
  });
}

// The name column holds the key, a 14-character name (11 below 741 px), a fixed-width select and Inspect.
// At 1440 that content measures about 377 px; the 380 px bound (about 34% of the 1120 px panel) allows a few
// px of font rendering and fails if the name grows past 14 characters or the select loses its fixed width.
// At 390 the 340 px bound leaves the reference column on screen.
for (const [width, height, bound] of [[1440, 900, 380], [390, 844, 340]]) {
  test("Long names truncate and the name column stays narrow at " + width + "×" + height, async t => {
    const page = await start(t, {viewport: {width, height}});
    const facts = await page.evaluate(() => {
      const names = [...document.querySelectorAll("#measurements .light-name")];
      const longest = names.reduce((a, b) => b.textContent.length > a.textContent.length ? b : a);
      return {text: longest.textContent, title: longest.title, truncated: longest.scrollWidth > longest.clientWidth,
        column: document.querySelector(".data thead th").getBoundingClientRect().width,
        overflow: document.documentElement.scrollWidth - innerWidth};
    });
    assert.equal(facts.title, facts.text);
    assert.ok(facts.truncated, facts.text + " is not truncated");
    assert.ok(facts.column <= bound, "Name column " + facts.column);
    assert.ok(facts.overflow <= 0, "Document overflow " + facts.overflow);
  });
}

test("At 1024×768 the table controls stay on one row and only the table scrolls", async t => {
  const page = await start(t, {viewport: {width: 1024, height: 768}});
  const facts = await page.evaluate(() => {
    const [a, b] = [".view-actions", ".dimension-tools"].map(s => document.querySelector("#panel .data>" + s).getBoundingClientRect());
    const data = document.querySelector("#panel .data");
    return {tops: [a.top, b.top], heights: [a.height, b.height], data: [data.scrollHeight, data.clientHeight],
      ellipsis: getComputedStyle(document.getElementById("reference-context")).textOverflow};
  });
  assert.equal(facts.tops[0], facts.tops[1]);
  for (const height of facts.heights) assert.ok(height <= 44, "Controls height " + height);
  assert.ok(facts.data[0] <= facts.data[1] + 1, "section.data scrolls: " + facts.data);
  assert.equal(facts.ellipsis, "ellipsis");
});

test("At 1440×900 the default panel shows 4 rows and the tallest panel shows 6", async t => {
  const page = await start(t);
  assert.ok(await rowsInPanel(page) >= 4, "Rows at the default height: " + await rowsInPanel(page));
  await page.focus("#panel-divider");
  for (let step = 0; step < 20; step++) await page.keyboard.press("ArrowUp");
  await idle(page);
  assert.equal(await page.evaluate(() => {
    const divider = document.getElementById("panel-divider");
    return Number(divider.getAttribute("aria-valuenow")) >= Number(divider.getAttribute("aria-valuemax")) - 1;
  }), true);
  assert.ok(await rowsInPanel(page) >= 6, "Rows at the maximum height: " + await rowsInPanel(page));
});

test("The table header stays at the top of the table while it scrolls", async t => {
  const page = await start(t);
  const offset = await page.locator("#panel .tablewrap").evaluate(wrap => {
    wrap.scrollTop = 200;
    const header = wrap.querySelector("thead th").getBoundingClientRect().top - wrap.getBoundingClientRect().top;
    return [wrap.scrollTop, header];
  });
  assert.ok(offset[0] > 0, "The table did not scroll");
  assert.ok(Math.abs(offset[1]) <= 2, "Header offset " + offset[1]);
});

test("The pair's table rows carry the pair colours on their left edge in both themes", async t => {
  const page = await start(t);
  await page.selectOption("#pair-comparison", "hds");
  await page.selectOption("#pair-comparison", "e12");
  await page.selectOption("#pair-reference", "aaa");
  assert.deepEqual(await page.evaluate(() => [document.getElementById("pair-reference").value, document.getElementById("pair-comparison").value]), ["aaa", "e12"]);
  assert.ok(await page.locator("#measure-aaa").evaluate(row => row.classList.contains("pair-reference")));
  assert.ok(await page.locator("#measure-e12").evaluate(row => row.classList.contains("pair-comparison")));
  for (const colorScheme of ["light", "dark"]) {
    await emulate(page, {colorScheme});
    await page.waitForFunction(theme => document.documentElement.dataset.theme === theme, colorScheme);
    // Table rows draw no border of their own (separate border model), so the edge is the first cell's left border.
    const edges = await page.evaluate(() => [["aaa", "--difference"], ["e12", "--active"]].map(([id, token]) => {
      const cell = document.getElementById("measure-" + id).cells[0], probe = document.createElement("i");
      probe.style.color = "var(" + token + ")";
      cell.append(probe);
      const expected = getComputedStyle(probe).color;
      probe.remove();
      const style = getComputedStyle(cell);
      return [style.borderLeftColor, style.borderLeftWidth, style.borderLeftStyle, expected];
    }));
    for (const [color, width, style, expected] of edges) assert.deepEqual([color, width, style], [expected, "3px", "solid"], colorScheme);
    assert.notEqual(edges[0][3], edges[1][3]);
  }
});

test("Table help is collapsed and the runtime warning stays outside it", async t => {
  const page = await start(t);
  assert.equal(await page.locator("#table-help").evaluate(node => node.tagName + ":" + node.open), "DETAILS:false");
  assert.equal(await page.locator("#table-help summary").innerText(), "About these measurements");
  assert.ok(await page.locator("#table-help").evaluate(node => node.contains(document.getElementById("profile-help"))));
  assert.match(await page.locator("#profile-help").textContent(), /beside the flashlight name/);
  assert.equal(await page.locator("#table-help #rating-help").count(), 0);
  assert.equal(await page.locator("#measure-a3 select.profile-choice").getAttribute("aria-describedby"), "profile-help");
  await page.selectOption("#table-view", "Performance");
  assert.ok(await page.isVisible("#rating-help"));
  assert.ok(await page.locator("#rating-help").evaluate(node => node.closest(".data") && !node.closest("#table-help")));
});

for (const touch of [false, true]) {
  test("Panel has no horizontal overflow across the viewport matrix" + (touch ? " and keeps touch-size controls" : ""), async t => {
    const page = await start(t, {touch});
    for (const [width, height] of [[1440, 900], [1024, 768], [390, 844], [320, 568], [844, 390]]) {
      await resize(page, width, height);
      const label = width + "×" + height;
      const facts = await page.evaluate(() => {
        const panel = document.getElementById("panel");
        return {
          page: document.documentElement.scrollWidth - innerWidth,
          panel: panel.scrollWidth - panel.clientWidth,
          small: [...document.querySelectorAll(".data .view-actions :is(select,button),.data .dimension-tools :is(label,button)")]
            .filter(node => node.getClientRects().length && node.getBoundingClientRect().height < 44)
            .map(node => node.id || node.textContent.trim()),
        };
      });
      assert.ok(facts.page <= 0, "Page overflow at " + label);
      assert.ok(facts.panel <= 0, "Panel overflow at " + label);
      if (touch) assert.deepEqual(facts.small, [], label);
    }
  });
}

test("At 1024×768 the default panel shows at least 3 rows", async t => {
  const page = await start(t, {viewport: {width: 1024, height: 768}});
  assert.ok(await rowsInPanel(page) >= 3, "Rows: " + await rowsInPanel(page));
});

test("The help line sits beside the carry-weight bar and neither disclosure moves its own summary", async t => {
  const page = await start(t);
  const rect = selector => page.locator(selector).boundingBox();
  assert.ok(await page.evaluate(() => {
    const help = document.getElementById("table-help"), wrap = document.querySelector("#panel .tablewrap");
    return help.compareDocumentPosition(wrap) & Node.DOCUMENT_POSITION_FOLLOWING;
  }), "#table-help comes before .tablewrap");
  const [carry, help, wrap] = [await rect("#carry-chart"), await rect("#table-help summary"), await rect("#panel .tablewrap")];
  assert.ok(Math.abs(help.y - carry.y) <= 6, "Tops " + help.y + " vs " + carry.y);
  assert.ok(help.x >= carry.x + carry.width, "Help left " + help.x + " vs carry right " + (carry.x + carry.width));
  assert.ok(carry.y + carry.height < wrap.y && help.y + help.height < wrap.y, "Both above the table");

  const carryBefore = await rect("#carry-chart summary");
  await page.click("#carry-chart summary");
  await idle(page);
  const carryAfter = await rect("#carry-chart summary");
  assert.ok(Math.abs(carryAfter.x - carryBefore.x) <= 1 && Math.abs(carryAfter.y - carryBefore.y) <= 1, JSON.stringify([carryBefore, carryAfter]));
  const [openCarry, helpBelow] = [await rect("#carry-chart"), await rect("#table-help")];
  assert.ok(helpBelow.y >= openCarry.y + openCarry.height - 0.5, "Help top " + helpBelow.y + " vs carry bottom " + (openCarry.y + openCarry.height));
  await page.click("#carry-chart summary");
  await idle(page);

  const helpBefore = await rect("#table-help summary");
  await page.click("#table-help summary");
  await idle(page);
  const helpAfter = await rect("#table-help summary");
  assert.ok(Math.abs(helpAfter.x - helpBefore.x) <= 1 && Math.abs(helpAfter.y - helpBefore.y) <= 1, JSON.stringify([helpBefore, helpAfter]));
  assert.ok((await rect("#carry-chart")).height <= 36, "Carry bar height " + (await rect("#carry-chart")).height);
  assert.ok(await page.locator("#profile-help").isVisible());
});

test("On a phone the help line sits above the table and below the carry-weight bar", async t => {
  const page = await start(t, {viewport: {width: 390, height: 844}});
  const [carry, help, wrap] = [await page.locator("#carry-chart").boundingBox(), await page.locator("#table-help").boundingBox(), await page.locator("#panel .tablewrap").boundingBox()];
  assert.ok(help.y >= carry.y + carry.height - 0.5, "Help top " + help.y + " vs carry bottom " + (carry.y + carry.height));
  assert.ok(help.y + help.height <= wrap.y + 1, "Help bottom " + (help.y + help.height) + " vs table top " + wrap.y);
  assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
});
