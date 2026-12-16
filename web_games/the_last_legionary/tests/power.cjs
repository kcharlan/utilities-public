const { test, before } = require("node:test");
const assert = require("node:assert/strict");
const { buildSync } = require("esbuild");

let pulseImpact;
before(async () => {
  const bundle = buildSync({
    entryPoints: ["src/pulse.js"],
    format: "esm",
    bundle: true,
    write: false,
  });
  const source = Buffer.from(bundle.outputFiles[0].contents).toString("base64");
  ({ pulseImpact } = await import("data:text/javascript;base64," + source));
});

test("Pulse spends one point per shield before damaging the hull", () => {
  for (const shield of [0, 1, 3, 6]) {
    assert.deepEqual(pulseImpact(shield, 1), {
      shieldHits: shield,
      damage: 7 - shield,
    });
  }
  assert.deepEqual(pulseImpact(8, 1), { shieldHits: 7, damage: 0 });
});

test("Pulse keeps fractional damage from stacked Overdrive and Surge", () => {
  const multiplier = (1 + 2 * 0.3) * 1.1;
  const { shieldHits, damage } = pulseImpact(6, multiplier);
  assert.equal(shieldHits, 6);
  assert.ok(Math.abs(damage - 6.32) < 1e-10);
});
