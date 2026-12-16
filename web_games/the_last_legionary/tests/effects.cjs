const { test } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("playwright");
const { build } = require("esbuild");
const fs = require("node:fs");
const { pathToFileURL } = require("node:url");

async function withCombat(run) {
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const page = await browser.newPage({
      viewport: { width: 1280, height: 720 },
    });
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    page.on("console", (m) => {
      if (m.type() === "error") errors.push(m.text());
    });
    const bundle = await build({
      entryPoints: ["src/main.js"],
      bundle: true,
      write: false,
      plugins: [
        {
          name: "observe-combat",
          setup(b) {
            b.onLoad({ filter: /src\/(main|world)\.js$/ }, ({ path }) => ({
              contents:
                fs.readFileSync(path, "utf8") +
                (path.endsWith("world.js")
                  ? "\nexport const bursts=()=>scene.userData.detonations||[];"
                  : `
 window.combat={
 start(id,r){rank=r;begin(id,[],true);launch();draw();this.step(.05)},
 step(dt){frame(clock+dt*1000)},
 count(){return world.bursts().length},
 fire(){shoot(false,enemy.x+.38,enemy.y,visuals[1].position.z+.5);this.step(.01)},
 charge(){player.charge=100},
 volley(){for(let i=-2;i<=2;i++) shoot(true,enemy.x+i*.86,enemy.y+.2,-6,i*1.55,.3);shoot(false,player.x,player.y,-4)},
 destroy(){enemy.shield=0;enemy.hp=1;this.fire()},
 get shields(){return enemy.shield},
 get point(){return enemy.shieldPoint?.toArray()},
 setupDuel(move,wind,hp=100){
   player.x=-.53;enemy.x=.53;
   player.hp=enemy.hp=hp;
   enemy.next=move;enemy.wind=wind;
   draw();
 },
 get health(){return [player.hp,enemy.hp]},
 get falls(){return [player.deadTime,enemy.deadTime]},
 };`),
            }));
          },
        },
      ],
    });
    await page.addInitScript(() => {
      window.requestAnimationFrame = () => {};
    });
    await page.route("**/game.js", (route) =>
      route.fulfill({
        body: Buffer.from(bundle.outputFiles[0].contents),
        contentType: "application/javascript",
      }),
    );
    await page.goto(pathToFileURL(process.cwd() + "/index.html").href);
    const snap = async (name) => {
      if (process.env.FX_PREVIEW)
        await page.screenshot({
          path: process.env.FX_PREVIEW + "/" + name + ".jpg",
          quality: 94,
          animations: "disabled",
        });
    };
    await run(page, snap);
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}

test("Momentum cues match the boss attack and a double KO offers a fresh rematch", async () =>
  withCombat(async (page, snap) => {
    const label = () => page.locator("#shield").getAttribute("data-momentum");
    const step = (seconds) => page.evaluate((dt) => combat.step(dt), seconds);
    await page.evaluate(() => {
      combat.start(10, 0);
      combat.setupDuel("kick", 0.04);
    });
    assert.equal(await label(), "warning");
    await step(0.08);
    await page.keyboard.press("j");
    await step(0.1);
    await step(0.04);
    assert.equal(await label(), "active");
    await snap("momentum");
    await step(0.03);
    assert.equal(await label(), "weakened");
    assert.match(await page.locator("#call").textContent(), /HALF POWER/);
    await step(0.06);
    assert.equal(await label(), "");
    assert.deepEqual(await page.evaluate(() => combat.health), [
      100 - (16 * 1.38) / 2,
      90,
    ]);
    await page.evaluate(() => {
      combat.start(0, 0);
      combat.setupDuel("jab", 0.005, 8);
    });
    await page.keyboard.press("j");
    await step(0.1);
    await step(0.06);
    assert.equal(await page.locator("#call").textContent(), "DOUBLE KO");
    await step(0.1);
    assert.ok(
      (await page.evaluate(() => combat.falls)).every((age) => age > 0),
    );
    await page.evaluate(() => {
      for (let i = 0; i < 8; i++) combat.step(0.1);
    });
    assert.equal(await page.locator("h2").textContent(), "Double KO");
    assert.equal(
      await page.locator("nav button.active").textContent(),
      "Rematch",
    );
    await page.keyboard.press("Enter");
    assert.deepEqual(await page.evaluate(() => combat.health), [100, 90]);
    assert.equal(await page.locator("#target").textContent(), "Dock guard");
  }));

test("flight impacts distinguish shield, hull and single ship breakup for rounds and Pulse", async () =>
  withCombat(async (page, snap) => {
    const count = () => page.evaluate(() => combat.count());
    await page.evaluate(() => {
      combat.start(11, 2);
      combat.volley();
      combat.fire();
      combat.step(0.07);
    });
    assert.deepEqual(
      await page.evaluate(() => [
        combat.shields,
        combat.point.length,
        combat.count(),
      ]),
      [5, 3, 0],
    );
    await snap("shield");
    await page.evaluate(() => {
      combat.start(1, 0);
      combat.fire();
      combat.step(0.08);
    });
    assert.equal(await count(), 1);
    await snap("strike");
    await page.evaluate(() => {
      for (let i = 0; i < 4; i++) combat.step(0.1);
      combat.charge();
    });
    assert.equal(await count(), 0);
    await page.keyboard.press("f");
    await page.evaluate(() => combat.step(0.03));
    assert.equal(await count(), 1);
    await snap("pulse");
    await page.evaluate(() => {
      combat.start(11, 0);
      combat.fire();
      combat.step(0.06);
    });
    assert.equal(await count(), 1);
    await snap("carrier-hit");
    await page.evaluate(() => {
      combat.start(1, 0);
      combat.destroy();
      combat.step(0.1);
      combat.step(0.1);
    });
    assert.equal(await count(), 1);
    await snap("blast");
    await page.evaluate(() => {
      for (let i = 0; i < 4; i++) combat.step(0.1);
    });
    await snap("wreck");
    await page.evaluate(() => {
      for (let i = 0; i < 17; i++) combat.step(0.1);
    });
    assert.equal(await count(), 0);
    await page.evaluate(() => {
      combat.start(2, 0);
      combat.destroy();
    });
    assert.equal(
      await count(),
      1,
      "an escort defeat must not spawn a second explosion during handoff",
    );
    await page.evaluate(() => {
      combat.start(11, 0);
      combat.destroy();
      combat.step(0.1);
      combat.step(0.1);
      combat.step(0.06);
    });
    assert.equal(
      await count(),
      1,
      "a finishing hit and stage ending share a single explosion",
    );
    await snap("capital");
  }));
