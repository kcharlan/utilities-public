const { test } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("playwright");
const url = require("node:url").pathToFileURL(
  process.cwd() + "/index.html",
).href;
test("Night Signal parallax follows movement and freezes during inspection and reduced motion", async () => {
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const page = await browser.newPage({
      viewport: { width: 960, height: 540 },
    });
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    page.on("console", (m) => {
      if (m.type() === "error") errors.push(m.text());
    });
    await page.addInitScript(() => {
      let frame, now;
      window.requestAnimationFrame = (cb) => (frame = cb);
      window.tick = () => frame((now = (now || performance.now()) + 100));
    });
    await page.goto(url);
    await page.keyboard.press("ArrowDown");
    await page.keyboard.press("Enter");
    await page.getByRole("button", { name: /night signal/i }).click();
    await page.keyboard.press("Enter");
    await page.keyboard.press("Enter");
    const pan = () =>
      page.evaluate(() => {
        tick();
        return document
          .querySelector("#sky.phantom")
          .style.getPropertyValue("--pan-x");
      });
    const a = await pan();
    const b = await pan();
    assert.notEqual(a, b);
    await page.keyboard.press("p");
    assert.equal(await pan(), b);
    await page.keyboard.press("p");
    await page.emulateMedia({ reducedMotion: "reduce" });
    assert.equal(parseFloat(await pan()), 0);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});

test("pause freezes both modes, supports inspection, menu, keyboard and pointer resume", async () => {
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const p = await browser.newPage({ viewport: { width: 960, height: 540 } });
    const errors = [];
    p.on("pageerror", (e) => errors.push(e.message));
    p.on("console", (m) => {
      if (m.type() === "error") errors.push(m.text());
    });
    await p.addInitScript(() => {
      let frame, clock;
      window.requestAnimationFrame = (cb) => (frame = cb);
      window.advance = (n) => {
        for (let i = 0; i < n; i++)
          frame((clock = (clock || performance.now()) + 100));
      };
    });
    const tick = (n) => p.evaluate((n) => advance(n), n);
    const press = async (...keys) => {
      for (const k of keys) await p.keyboard.press(k);
    };
    for (const flight of [false, true]) {
      await p.goto(url);
      await press(
        "ArrowDown",
        "Enter",
        ...(flight ? ["ArrowDown"] : []),
        "Enter",
        "Enter",
        "Enter",
      );
      await tick(5);
      const status = () =>
        p.evaluate(() =>
          [...document.querySelectorAll("meter")]
            .map((m) => m.value)
            .concat(document.querySelector("#power").textContent),
        );
      const before = await status();
      const click = (sel) => p.locator(sel).evaluate((el) => el.click());
      const button = p.locator("#pause");
      const box = await button.boundingBox();
      assert.ok(box);
      await p.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
      assert.equal(await p.locator("h2").textContent(), "Paused");
      assert.ok(await p.locator("#hud").isHidden());
      await press("j", "k", "f", "Space");
      await tick(200);
      assert.deepEqual(await status(), before);
      await click('[data-action="in"]');
      const transform = () =>
        p.locator("#sky").evaluate((el) => el.style.transform);
      assert.match(await transform(), /scale\(1.5\)/);
      const zoom = await transform();
      {
        await press("1");
        const player = await transform();
        if (flight) assert.match(player, /scale\([234](\.5)?\)/);
        else assert.match(player, /scale\(5\)/);
        await press("2");
        assert.notEqual(await transform(), player);
        await press("0", "Equal");
        assert.equal(await transform(), zoom);
      }
      await p.mouse.move(400, 250);
      await p.mouse.down();
      await p.mouse.move(470, 280);
      await p.mouse.up();
      assert.notEqual(await transform(), zoom);
      await press("h");
      assert.ok(await p.locator(".inspection").isHidden());
      await press("h", "Escape");
      assert.equal(await transform(), "");
      assert.ok(await p.locator("main.paused").isVisible());
      await click("nav button:nth-child(3)");
      await click('[data-action="resume"]');
      assert.ok(await button.isVisible());
      await press("p", "Equal", "ArrowLeft", "0", "p");
      assert.equal(await transform(), "");
      assert.deepEqual(await status(), before);
      await tick(110);
      assert.notDeepEqual(
        await status(),
        before,
        "the enemy can act again after resuming",
      );
    }
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});
