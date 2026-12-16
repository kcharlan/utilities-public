const { test } = require("node:test");
const assert = require("node:assert/strict");
const { pathToFileURL } = require("node:url");
const { chromium } = require("playwright");

test("checkpoint bonuses stack in flight and duels and name their sources on pause", async () => {
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const page = await browser.newPage({
      viewport: { width: 960, height: 540 },
    });
    const errors = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await page.goto(pathToFileURL(process.cwd() + "/index.html").href);
    async function resume(level, perks, boost) {
      await page.evaluate(
        (save) => localStorage.setItem("legionary.v1", JSON.stringify(save)),
        { level, perks, boost, rank: 0 },
      );
      await page.reload();
      await page.keyboard.press("Enter");
      await page.keyboard.press("Enter");
      assert.ok(await page.locator("#health").isVisible());
    }
    async function check(stat, amount, temporary) {
      const badge = page.locator("#hud .bonus.stat" + stat);
      assert.ok(await badge.isVisible(), "visible stat " + stat);
      assert.equal(await badge.textContent(), amount);
      const icons = badge.locator("svg");
      assert.equal(await icons.count(), temporary ? 2 : 1);
      if (temporary) {
        assert.equal(
          await icons.last().evaluate((icon) => getComputedStyle(icon).color),
          "rgb(255, 196, 97)",
        );
      }
    }
    const badges = page.locator("#hud .bonus");
    await resume(2, [0, 0], 2);
    assert.equal(await badges.count(), 1);
    await check(0, "×2+76%", true);
    await page.keyboard.press("Escape");
    const details = page.locator("main .details");
    assert.ok(await details.isVisible());
    assert.match(await details.textContent(), /Overdrive.*Surge.*\+76%/);

    await resume(4, [1], 1);
    await check(1, "+55", true);
    assert.equal(await page.locator("#health").textContent(), "155 / 155");
    await page.keyboard.press("Escape");
    assert.match(
      await details.textContent(),
      /Reinforced armor.*Field armor.*\+55/,
    );

    await resume(4, [2, 2], 0);
    assert.equal(await badges.count(), 2);
    await check(2, "×2+40%", false);
    await check(3, "+60%", true);
    await page.keyboard.press("Escape");
    assert.match(await details.textContent(), /Reflex boost.*Hot start/);

    await resume(0, []);
    assert.equal(await badges.count(), 0);
    await page.keyboard.press("Escape");
    assert.equal(await details.count(), 0);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});
