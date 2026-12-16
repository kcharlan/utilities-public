const { test } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("playwright");
const url = require("node:url").pathToFileURL(
  process.cwd() + "/index.html",
).href;
test("pausing preserves the boss score and retry resets it", async () => {
  const browser = await chromium.launch({ channel: "chrome" });
  try {
    const page = await browser.newPage();
    // Read the real Web Audio scheduler's cursor without exposing it in the game.
    const source = require("node:fs").readFileSync("src/audio.js", "utf8");
    const bundle = require("esbuild").buildSync({
      stdin: {
        contents: source + "\nexport const cursor = () => ({step, intense});",
      },
      format: "iife",
      globalName: "score",
      write: false,
    });
    await page.addScriptTag({ content: bundle.outputFiles[0].text });
    await page.evaluate(() => {
      window.onkeydown = () => {
        score.unlock();
        score.music("fortress", true);
        score.intensity(true);
      };
    });
    await page.keyboard.press("Enter");
    await page.waitForFunction(() => score.cursor().step >= 6, null, {
      timeout: 5000,
    });
    const before = await page.evaluate(() => {
      score.music("paused");
      return score.cursor();
    });
    await page.waitForTimeout(300);
    assert.deepEqual(await page.evaluate(() => score.cursor()), before);
    const resumed = await page.evaluate(() => {
      score.music("fortress");
      return score.cursor();
    });
    assert.ok(resumed.step >= before.step - 1 && resumed.intense);
    await page.waitForFunction((n) => score.cursor().step > n, resumed.step, {
      timeout: 5000,
    });
    const retry = await page.evaluate(() => {
      score.music("fortress", true);
      return score.cursor();
    });
    assert.ok(retry.step < before.step && !retry.intense);
  } finally {
    await browser.close();
  }
});
for (const route of [
  "ice-city",
  "foundry-carrier",
  "ice-carrier",
  "foundry-city",
])
  test(
    "offline " +
      route +
      " campaign, upgrades, checkpoints, training, retry and victory",
    async () => {
      const browser = await chromium.launch({
        channel: "chrome",
        args: ["--enable-unsafe-swiftshader"],
      });
      try {
        const p = await browser.newPage({
          viewport: { width: 800, height: 480 },
        });
        const errors = [];
        p.on("pageerror", (e) => errors.push(e.message));
        await p.addInitScript(() => {
          // Tap the real audio graph without replacing the music or its output.
          const compressor = AudioContext.prototype.createDynamicsCompressor;
          AudioContext.prototype.createDynamicsCompressor = function () {
            const node = compressor.call(this),
              analyser = this.createAnalyser();
            node.connect(analyser);
            window.level = () => {
              const samples = new Float32Array(analyser.fftSize);
              analyser.getFloatTimeDomainData(samples);
              return samples.reduce(
                (peak, x) => Math.max(peak, Math.abs(x)),
                0,
              );
            };
            return node;
          };
          let frame, now;
          window.requestAnimationFrame = (cb) => {
            frame = cb;
          };
          window.advance = () => {
            now = (now || performance.now()) + 100;
            frame(now);
          };
        });
        await p.goto(url);
        const press = async (...keys) => {
          for (let k of keys) await p.keyboard.press(k);
        };
        const title = () =>
          p.evaluate(() => document.querySelector("h2")?.textContent);
        const tick = (n) =>
          p.evaluate((n) => {
            for (let i = 0; i < n; i++) window.advance();
          }, n);
        const save = () =>
          p.evaluate(() => JSON.parse(localStorage.getItem("legionary.v1")));
        await press("n");
        await p.waitForFunction(() => window.level() > 0.005, null, {
          polling: 50,
          timeout: 4000,
        });
        await press("m");
        await p.waitForTimeout(550);
        assert.ok(await p.evaluate(() => window.level() < 0.0001));
        await p.reload();
        for (const id of ["music", "sound"])
          assert.equal(
            await p.locator("#" + id).getAttribute("aria-pressed"),
            "false",
          );
        await press("m", "n");
        await press("ArrowUp", "Enter");
        assert.equal(await title(), "Controls");
        await press("Escape", "Enter");
        assert.equal(await title(), "Choose your rank");
        assert.match(
          await p.locator("nav button.active").textContent(),
          /Legionary · Easy/,
        );
        await press("Enter", "Enter");
        await p.keyboard.down("l");
        // The first kick connects after about 2.12 seconds, following the approach and wind-up.
        await tick(24);
        assert.equal(await p.locator("#call").textContent(), "BLOCK");
        const hp = () =>
          p
            .locator("meter")
            .first()
            .evaluate((m) => m.value);
        assert.ok(
          (await hp()) > 0.97 && (await hp()) < 1,
          "guard absorbs most damage",
        );
        assert.equal(await hp(), 0.9872);
        await tick(48);
        assert.match(await p.locator("#power").textContent(), /READY/);
        await p.keyboard.up("l");
        await press("f");
        await tick(3);
        assert.match(await p.locator("#power").textContent(), /0%$/);
        assert.ok(
          await p
            .locator("meter")
            .last()
            .evaluate((m) => m.value < 0.65),
        );
        await press("Escape");
        assert.equal(await title(), "Paused");
        const paused = await hp();
        await tick(30);
        assert.equal(await hp(), paused);
        await press("Enter");
        await tick(240);
        assert.equal(await title(), "Defeated");
        await press("Enter");
        const duel = async () => {
          await p.keyboard.down("d");
          for (let i = 0; i < 55 && !(await title()); i++) {
            await press(i % 2 ? "k" : "j");
            await tick(4);
          }
          await p.keyboard.up("d");
        };
        const rewards = () =>
          p.evaluate(() =>
            [
              ...document.querySelectorAll(".rewards .statline:not(.headings)"),
            ].map((row) =>
              [...row.querySelectorAll("b")]
                .slice(1)
                .map((cell) => cell.textContent),
            ),
          );
        await duel();
        assert.equal(await title(), "Stage clear");
        assert.deepEqual(await rewards(), [
          ["100%", "100", "100%", "0%"],
          ["130%", "100", "100%", "0%"],
          ["100%", "140", "100%", "0%"],
          ["100%", "100", "120%", "0%"],
        ]);
        await press("Enter");
        assert.deepEqual(await save(), { rank: 0, level: 1, perks: [0] });
        await p.reload();
        await press(
          "ArrowDown",
          "ArrowDown",
          "Enter",
          "ArrowDown",
          "Enter",
          "Enter",
          "Enter",
        );
        await tick(3);
        // The ships themselves now communicate patrol size. The HUD no longer counts them.
        assert.equal(await p.locator("#target").textContent(), "Patrol");
        assert.equal(await p.locator("#rank").textContent(), "Legionary");
        await press("Escape", "ArrowUp", "Enter", "Enter");
        assert.equal(await title(), "Orbital pursuit");
        assert.deepEqual(await save(), { rank: 0, level: 1, perks: [0] });
        const fly = async (boss) => {
          await press("Enter");
          await p.keyboard.down("Space");
          await p.keyboard.down("Shift");
          const targets = [];
          let fired = false,
            k = 0,
            inbound = false;
          let x = 0,
            y = 0;
          for (let i = 0; i < 320 && !(await title()); i++) {
            const current = boss && (await p.locator("#target").textContent());
            if (boss && current !== targets.at(-1)) targets.push(current);
            const heavy = current === "Dreadnought · Boss";
            if (
              heavy &&
              !(await p.locator("#lock").evaluate((el) => el.hidden)) &&
              !fired &&
              (await p.locator("#power").textContent()).includes("READY")
            ) {
              await press("f");
              fired = true;
            }
            if (!boss) {
              const hidden = await p
                .locator("#lock")
                .evaluate((el) => el.hidden);
              if (inbound && !hidden) k++;
              inbound = hidden;
            }
            let tx = Math.sin((i * 0.1 + 0.36) * (heavy ? 0.55 : 0.79) + k) * 4,
              ty = Math.sin((i * 0.1 + 0.36) * 0.98 + k) * 2;
            const dx = Math.round((tx - x) / 0.6),
              dy = Math.round((ty - y) / 0.5);
            const keys = [
              dx > 0 ? "d" : dx < 0 ? "a" : null,
              dy > 0 ? "w" : dy < 0 ? "s" : null,
            ].filter(Boolean);
            for (const key of keys) await p.keyboard.down(key);
            if (fired === true) {
              // Read the actual WebGL frame before Chrome discards its back buffer.
              // A label or spark at the target alone must not count as a Pulse.
              const pixels = await p.evaluate(() => {
                window.advance();
                const gl = document
                  .querySelector("canvas")
                  .getContext("webgl2");
                const w = gl.drawingBufferWidth,
                  h = gl.drawingBufferHeight;
                const rgba = new Uint8Array(w * h * 4);
                gl.readPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, rgba);
                let cyan = 0;
                for (let i = 0; i < rgba.length; i += 4)
                  if (
                    rgba[i + 1] > 100 &&
                    rgba[i + 2] > 150 &&
                    rgba[i + 2] > rgba[i] + 55
                  )
                    cyan++;
                return cyan;
              });
              assert.ok(
                pixels > 2000,
                "Pulse must visibly light the flight scene, got " +
                  pixels +
                  " cyan pixels",
              );
              assert.equal(await p.locator("#call").textContent(), "PULSE");
              assert.equal(
                await p.locator("#pulseResult").textContent(),
                "−9.1 hull",
              );
              assert.equal(await p.locator("#hud .stat3").count(), 0);
              assert.doesNotMatch(
                await p.locator("#power").textContent(),
                /READY/,
              );
              fired = "verified";
            } else await tick(1);
            for (const key of keys) await p.keyboard.up(key);
            x += Math.sign(dx) * 0.6;
            y += Math.sign(dy) * 0.5;
          }
          if (boss) {
            assert.deepEqual(targets, [
              "Vanguard",
              "Interceptor",
              "Dreadnought · Boss",
            ]);
            assert.equal(fired, "verified");
          } else
            assert.equal(k, 4, "four distinct ships enter after the leader");
          await p.keyboard.up("Space");
          await p.keyboard.up("Shift");
          assert.equal(await title(), "Stage clear");
        };
        await fly(false);
        assert.match(await p.locator(".inventory").textContent(), /Overdrive/);
        assert.deepEqual((await rewards())[1], ["160%", "100", "100%", "0%"]);
        await press("ArrowDown", "Enter");
        // The old all-flight and all-duel runs are no longer legal. Verify
        // both encounters at each destination, including saves in between.
        for (let choice = 0; choice < 2; choice++) {
          const fork =
            choice * 2 +
            Number(
              choice ? route.endsWith("carrier") : route.startsWith("foundry"),
            );
          assert.deepEqual(await save(), {
            rank: 0,
            choice,
            perks: [0, 1],
            ...(choice ? { boost: 0 } : {}),
          });
          await p.reload();
          await press("Enter");
          assert.equal(await title(), "Choose your route");
          assert.equal(await p.locator("nav button").count(), 2);
          if (fork % 2) await press("ArrowRight");
          await press("Enter");
          assert.equal(
            await title(),
            ["The shard belt", "Convoy run", "Slipstream", "Crown station"][
              fork
            ],
          );
          await press("Escape");
          assert.equal(await title(), "Choose your route");
          if (fork % 2) await press("ArrowRight");
          await press("Enter", "Enter");
          assert.deepEqual(await save(), {
            rank: 0,
            level: 5 + fork * 2,
            perks: [0, 1],
            ...(choice ? { boost: 0 } : {}),
          });
          const phases = [];
          {
            await p.keyboard.down("Space");
            await p.keyboard.down("Shift");
            let x = 0,
              y = 0;
            for (let n = 0; n < 380 && !(await title()); n++) {
              const status = await p.locator("#objective").textContent();
              const target = await p.locator("#target").textContent();
              if (target !== phases.at(-1)) phases.push(target);
              let dx = Math.sign(
                Math.round(
                  (4 *
                    Math.sin(
                      (n * 0.1 + 0.36) *
                        (target.includes("Bastion") ? 0.55 : 0.79),
                    ) -
                    x) /
                    0.6,
                ),
              );
              let dy = Math.sign(
                Math.round((2 * Math.sin((n * 0.1 + 0.36) * 0.98) - y) / 0.5),
              );
              if (/^(Convoy [0-9]|Gates [0-9])/.test(status)) {
                dx = status.includes("Right")
                  ? 1
                  : status.includes("Left")
                    ? -1
                    : 0;
                dy = status.includes("Up")
                  ? 1
                  : status.includes("Down")
                    ? -1
                    : 0;
              }
              const steer = [
                dx > 0 ? "d" : dx < 0 ? "a" : null,
                dy > 0 ? "w" : dy < 0 ? "s" : null,
              ].filter(Boolean);
              for (const key of steer) await p.keyboard.down(key);
              await tick(1);
              for (const key of steer) await p.keyboard.up(key);
              x += dx * 0.6;
              y += dy * 0.5;
            }
            await p.keyboard.up("Space");
            await p.keyboard.up("Shift");
            assert.equal(await title(), "Stage clear", "flight fork " + fork);
            assert.deepEqual(await rewards(), [
              ["130%", "140", "100%", "0%"],
              ["130%", "140", "100%", "60%"],
              ["130%", "155", "100%", "0%"],
              ["143%", "140", "100%", "0%"],
            ]);
            if (choice)
              assert.match(
                await p.locator(".expired").textContent(),
                /Hot start expired/,
              );
            await press("Enter");
            if (fork === 3)
              assert.deepEqual(phases, [
                "The Bastion · Boss",
                "Vanguard",
                "Interceptor",
                "The Bastion · Boss",
                "Vanguard",
                "Interceptor",
                "The Bastion · Boss",
              ]);
          }
          const ground = [
            "Frostline",
            "Iron tide",
            "Night signal",
            "The gilded vault",
          ][fork];
          assert.equal(await title(), ground);
          await p.reload();
          await press("Enter");
          assert.equal(await title(), ground);
          await press("Enter");
          assert.deepEqual(await save(), {
            rank: 0,
            level: 4 + 2 * fork,
            perks: [0, 1],
            boost: 0,
          });
          assert.match(await p.locator("#power").textContent(), /60%/);
          await p.keyboard.down("d");
          for (let i = 0; i < 80 && !(await title()); i++) {
            await press(
              (await p.locator("#power").textContent()).includes("READY")
                ? "f"
                : i % 2
                  ? "u"
                  : "i",
            );
            // Give the 560 ms uppercut time to recover before the next sweep.
            await tick(6);
          }
          await p.keyboard.up("d");
          assert.equal(await title(), "Stage clear", "duel fork " + fork);
          await press("Enter");
        }
        assert.deepEqual(await save(), {
          rank: 0,
          level: 2,
          perks: [0, 1],
          boost: 0,
        });
        await fly(true);
        assert.deepEqual((await rewards())[3], ["130%", "140", "120%", "0%"]);
        assert.match(
          await p.locator(".inventory").textContent(),
          /Overdrive.*Reinforced armor.*Hot start expired/,
        );
        await press("ArrowUp", "Enter");
        assert.deepEqual(await save(), { rank: 0, level: 3, perks: [0, 1, 2] });
        await press("Enter");
        await duel();
        assert.equal(await title(), "Legion avenged");
        assert.equal(await save(), null);
        await press("Space");
        assert.equal(await title(), "Legion avenged");
        assert.ok(await p.locator(".victory .honors").isVisible());
        assert.match(await p.locator(".final-rank").textContent(), /Legionary/);
        await p.waitForTimeout(1400);
        assert.equal(await title(), "Legion avenged");
        await press("Enter");
        assert.ok(await p.locator("h1").isVisible());
        assert.deepEqual(errors, []);
      } finally {
        await browser.close();
      }
    },
  );
test("rank persists across reload, training preserves it, and shields absorb hits before hull damage", async () => {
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
    await page.addInitScript(() => {
      let frame, now;
      window.requestAnimationFrame = (cb) => {
        frame = cb;
      };
      window.step = () => frame((now = (now || performance.now()) + 100));
    });
    const press = async (...codes) => {
      for (const code of codes) await page.keyboard.press(code);
    };
    const tick = () => page.evaluate(() => window.step());
    await page.goto(url);
    // A checkpoint written by the previous release has no rank.
    await page.evaluate(() =>
      localStorage.setItem(
        "legionary.v1",
        JSON.stringify({ level: 2, perks: [0, 1] }),
      ),
    );
    await page.reload();
    await press("Enter", "Enter");
    assert.equal(await page.locator("#rank").textContent(), "Legionary");
    assert.equal(await page.locator("#health").textContent(), "140 / 140");
    for (const rank of [1, 2]) {
      await page.reload();
      await press(
        "ArrowDown",
        "Enter",
        "ArrowDown",
        "Enter",
        ...Array(rank).fill("ArrowDown"),
        "Enter",
        "Enter",
      );
      const name = rank === 1 ? "Optio" : "Centurion";
      assert.equal(await page.locator("#rank").textContent(), name);
      await page.reload();
      await press("Enter", "Enter");
      assert.equal(await page.locator("#rank").textContent(), name);
      await press(
        "Escape",
        "ArrowUp",
        "Enter",
        "ArrowDown",
        "ArrowDown",
        "Enter",
        "ArrowDown",
        "ArrowDown",
        "Enter",
        ...Array(3 - rank).fill("ArrowDown"),
        "Enter",
        "Enter",
      );
      assert.equal(
        await page.evaluate(
          () => JSON.parse(localStorage.getItem("legionary.v1")).rank,
        ),
        rank,
      );
      const count = (3 - rank) * 3;
      const read = () =>
        page.evaluate(() => ({
          hull: document.querySelectorAll("meter")[1].value,
          condition: document.querySelector("#shield").dataset.condition,
          shield:
            document.querySelector("#shield").textContent.split("◆").length - 1,
          target:
            document.querySelector("#lock").getBoundingClientRect().x +
            document.querySelector("#lock").getBoundingClientRect().width / 2,
          aim:
            document.querySelector("#aim").getBoundingClientRect().x +
            document.querySelector("#aim").getBoundingClientRect().width / 2,
        }));
      // Fly through the new screening pair before measuring the original
      // Dreadnought shield and 72-point hull at each training rank.
      await page.keyboard.down("Space");
      await page.keyboard.down("Shift");
      let x = 0,
        y = 0,
        n = 0;
      for (const name of ["Vanguard", "Interceptor"]) {
        assert.equal(await page.locator("#target").textContent(), name);
        const initial = await read();
        assert.equal(initial.shield, count);
        let fighter = initial;
        while (
          n < 250 &&
          (await page.locator("#target").textContent()) === name
        ) {
          const t = n++ * 0.1 + 0.35,
            difficulty = 3 - rank,
            phase = t * (1 + difficulty * 0.1);
          const dx = Math.sign(
            Math.round(
              (4 * Math.sin(phase * 0.79) +
                difficulty * 0.55 * Math.sin(t * 2.8) -
                x) /
                0.6,
            ),
          );
          const dy = Math.sign(
            Math.round(
              (2 * Math.sin(phase * 0.98) +
                difficulty * 0.38 * Math.sin(t * 3.2) -
                y) /
                0.5,
            ),
          );
          const steer = [
            dx > 0 ? "d" : dx < 0 ? "a" : null,
            dy > 0 ? "w" : dy < 0 ? "s" : null,
          ].filter(Boolean);
          for (const k of steer) await page.keyboard.down(k);
          await tick();
          for (const k of steer) await page.keyboard.up(k);
          x += dx * 0.6;
          y += dy * 0.5;
          const after = await read();
          if (fighter.shield > 0) assert.equal(after.hull, 1);
          if (fighter.hull === 1 && after.hull < 1)
            assert.ok(
              Math.abs(after.hull - (1 - 1 / (4 * (rank === 1 ? 1.8 : 1.35)))) <
                1e-7,
            );
          fighter = after;
        }
      }
      assert.equal(
        await page.locator("#target").textContent(),
        "Dreadnought · Boss",
      );
      let data = await read();
      assert.equal(data.shield, count);
      assert.equal(data.condition, "full");
      for (let i = 0; i < 100 && data.hull === 1; i++) {
        const vertical = Math.abs(y) > 0.25 ? (y > 0 ? "s" : "w") : null;
        if (vertical) await page.keyboard.down(vertical);
        const dir = data.target - data.aim;
        const move = dir > 0 ? "d" : "a";
        if (Math.abs(dir) > 6) await page.keyboard.down(move);
        await tick();
        await page.keyboard.up(move);
        if (vertical) {
          await page.keyboard.up(vertical);
          y += vertical === "s" ? -0.5 : 0.5;
        }
        const after = await read();
        if (data.shield > 0) assert.equal(after.hull, 1);
        assert.equal(
          after.condition,
          after.shield === count
            ? "full"
            : after.shield === 0
              ? "offline"
              : after.shield <= count / 3
                ? "critical"
                : "damaged",
        );
        assert.ok(
          after.shield === data.shield || after.shield === data.shield - 1,
        );
        data = after;
      }
      await page.keyboard.up("Space");
      await page.keyboard.up("Shift");
      assert.equal(data.shield, 0);
      assert.ok(data.hull < 1);
      assert.ok(
        Math.abs(data.hull - (1 - 1 / (72 * (rank === 1 ? 1.8 : 1.35)))) < 1e-7,
      );
    }
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
});
