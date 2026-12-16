const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
test("every route has four complete flight/duel pairs and three permanent rewards", async () => {
  const code = readFileSync(require.resolve("../src/campaign.js"), "base64");
  const { stages, forks, chapterChoice, nextCheckpoint } = await import(
    "data:text/javascript;base64," + code
  );
  const paths = new Set(),
    all = new Set();
  // Each of the old four independent choices was a single encounter.
  // Both halves of each middle chapter now share one destination choice.
  for (let old = 0; old < 4; old++)
    assert.equal(chapterChoice({ fork: old }), Math.floor(old / 2));
  for (let mask = 0; mask < 4; mask++) {
    let save = { level: 0, perks: [] };
    const ids = [];
    for (let step = 1; step <= 8; step++) {
      const { level, perks, boost } = save;
      const choice = chapterChoice(save);
      if (step === 3 || step === 5) assert.equal(choice, (step - 3) / 2);
      else assert.equal(choice, null);
      const id = level ?? forks[choice].destinations[(mask >> choice) & 1];
      ids.push(id);
      all.add(id);
      assert.equal(stages[id].number, step);
      assert.equal(boost, step >= 4 && step <= 7 ? (step - 1) % 3 : undefined);
      if (step % 2 === 0)
        assert.notEqual(stages[ids.at(-2)].flight, stages[id].flight);
      if (step === 8) {
        assert.equal(id, 3);
        assert.deepEqual(perks, [1, 2, 1]);
        break;
      }
      save = nextCheckpoint(id, perks, step % 3);
    }
    paths.add(ids.join(","));
  }
  assert.equal(paths.size, 4);
  assert.equal(all.size, 12);
});
