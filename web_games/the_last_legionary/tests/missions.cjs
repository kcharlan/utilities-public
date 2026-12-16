const { test } = require("node:test");
const assert = require("node:assert/strict");
const { buildSync } = require("esbuild");

const { outputFiles } = buildSync({
  stdin: {
    contents: `export * from "./src/missions.js";
      export { ship, approach, startApproach } from "./src/flight.js";
      export { actor, clamp, pilot } from "./src/tactics.js";
      export { Scene } from "three";`,
    resolveDir: process.cwd(),
  },
  bundle: true,
  format: "esm",
  write: false,
});
const game = import(
  "data:text/javascript;base64," +
    Buffer.from(outputFiles[0].contents).toString("base64")
);

async function launch(mode, rank = 0) {
  const { createMission, Scene, actor, ship, clamp, pilot } = await game;
  const scene = new Scene(),
    boss = mode === "fortress";
  const mission = createMission(scene, mode, rank);
  const shots = [],
    messages = [],
    impacts = [];
  const player = actor(0, 100),
    enemy = actor(0, boss ? 72 : 4);
  enemy.cool = 1;
  const foe = ship(scene, true, boss, mode);
  const ctx = {
    player,
    enemy,
    t: 0,
    rank,
    boss,
    kills: 0,
    ship: ship(scene, false),
    foe,
    message: (msg) => messages.push(msg),
    shoot: (...shot) => shots.push(shot),
    impact: (...pos) => impacts.push(pos),
    effect() {},
  };
  const mark = scene.getObjectByName(mode);
  function tick(dt, steer = false) {
    ctx.t += dt;
    if (steer) {
      player.x += clamp(mark.position.x - player.x, -6 * dt, 6 * dt);
      player.y += clamp(mark.position.y - player.y, -5 * dt, 5 * dt);
    }
    if (boss) {
      const z = pilot(dt, ctx);
      foe.position.set(enemy.x, enemy.y, z);
    }
    mission.update(dt, ctx);
  }
  tick(0);
  function run(seconds, steer) {
    for (let i = 0; i < seconds * 90; i++) tick(1 / 90, steer);
  }
  return { scene, mission, ctx, mark, run, shots, messages, impacts };
}

test("Belt locks onto the launch point, hits once, and respects roll immunity", async () => {
  const { mission, ctx, run, impacts, mark } = await launch("belt");
  run(2);
  assert.equal(ctx.player.hp, 82);
  ctx.player.roll = 1.8;
  run(2);
  ctx.player.roll = 0;
  for (let i = 0; i < 4; i++) {
    ctx.player.x = i % 2 ? -3 : 3;
    run(2);
  }
  assert.equal(impacts.length, 1);
  assert.equal(ctx.player.hp, 82);
  assert.equal(mission.complete, true);
  assert.equal(mark.visible, false);
  assert.match(mission.status, /Finish patrol/);
});

test("Gate misses repeat the same waypoint and all ranks can finish at base speed", async () => {
  for (let rank = 0; rank < 3; rank++) {
    const { mission, ctx, mark, run, messages } = await launch("gates", rank);
    const first = mark.position.clone();
    ctx.enemy.hp = 0;
    run(3);
    assert.equal(messages.length, 1);
    assert.match(messages[0], /MISSED/);
    assert.equal(mark.position.x, first.x);
    assert.equal(mark.position.y, first.y);
    assert.equal(mission.complete, false);
    run(12, true);
    assert.equal(mission.complete, true);
    assert.equal(messages.filter((x) => x === "GATE CLEARED").length, 4);
    assert.equal(mark.visible, false);
    assert.equal(ctx.player.hp, 100);
  }
});

test("Convoy can survive two misses, but the third ends the mission", async () => {
  const lost = await launch("escort");
  lost.run(12);
  assert.equal(lost.impacts.length, 3);
  assert.equal(lost.mission.failed, true);
  assert.equal(lost.mission.complete, false);
  for (let rank = 0; rank < 3; rank++) {
    const { mission, messages, run, mark } = await launch("escort", rank);
    run(5.5);
    assert.equal(messages.filter((x) => x === "FREIGHTER LOST").length, 2);
    run(9, true);
    assert.equal(messages.filter((x) => x === "INTERCEPTED").length, 3);
    assert.equal(mission.complete, true);
    assert.equal(mission.failed, false);
    assert.equal(mark.visible, false);
  }
});

test("Fortress signals its radial volleys, replaces normal fire and tightens the pattern below half", async () => {
  const { mission, ctx, run, shots, messages } = await launch("fortress");
  assert.equal(mission.complete, true);
  const crown = ctx.foe.children.at(-1);
  assert.ok(crown.children.length >= 8);
  assert.ok(
    crown.rotation.x > 1 && crown.rotation.x < 1.2,
    "beacon follows the slope of the deck",
  );
  run(2.8);
  assert.ok(messages.includes("RADIAL VOLLEY"));
  assert.ok(crown.rotation.z > 0);
  function checkVolley(radius) {
    shots.length = 0;
    run(0.9);
    assert.equal(shots.length, 9);
    for (const [i, [bad, x, y, z, vx, vy]] of shots.entries()) {
      assert.equal(bad, true);
      const distance = Math.hypot(
        x - (vx * z) / 12 - ctx.player.x,
        y - (vy * z) / 12 - ctx.player.y,
      );
      assert.ok(Math.abs(distance - (i === 8 ? 0 : radius)) < 0.001);
    }
  }
  checkVolley(2.15);
  ctx.enemy.hp = 30;
  run(3.6);
  checkVolley(1.6);
  assert.equal(ctx.foe.children.at(-1), crown);
});
test("two escort pairs at thirds each allow one capped repair without retriggering", async () => {
  const { carrierScreen, actor, repairLimit } = await game;
  for (const [rank, cap] of [0, 5, 10].entries()) {
    assert.equal(repairLimit(10, rank, 1.76), rank * 1.76);
    const hull = actor(0, 100),
      screen = carrierScreen(hull, rank);
    assert.equal(screen.escort, false);
    for (const threshold of [100 * (2 / 3), 100 * (1 / 3)]) {
      hull.hp = threshold + 0.1;
      assert.equal(screen.update(0.01, hull), null);
      hull.hp = threshold;
      assert.equal(screen.update(0.01, hull), "escort");
      const escort = actor(0, 4);
      assert.equal(screen.escort, true);
      screen.update(3, escort);
      assert.equal(hull.hp, threshold + cap / 2);
      escort.hp = 0;
      assert.equal(screen.update(0.01, escort), "wingman");
      assert.equal(screen.escort, true);
      escort.hp = 4;
      screen.update(300, escort);
      assert.equal(hull.hp, threshold + cap);
      escort.hp = 0;
      assert.equal(screen.update(0.01, escort), "carrier");
      assert.equal(screen.escort, false);
      hull.hp = threshold - 1;
      assert.equal(screen.update(300, hull), null);
      assert.equal(hull.hp, threshold - 1);
    }
  }
});
test("capital hulls are distinct and retain their scale when approaching", async () => {
  const { Scene, ship, approach, startApproach } = await game,
    scene = new Scene();
  const carrier = ship(scene, true, true, "fortress"),
    battleship = ship(scene, true, true, "boss");
  assert.notEqual(
    carrier.children[0].geometry,
    battleship.children[0].geometry,
  );
  assert.notEqual(
    carrier.children[0].geometry.attributes.position.count,
    battleship.children[0].geometry.attributes.position.count,
  );
  const size = carrier.scale.x;
  startApproach(carrier);
  for (const t of [0, 0.5, 1.05, 2]) {
    approach(carrier, { x: 2, y: 1 }, -18, t, 1.05);
    assert.equal(carrier.scale.x, size);
  }
});
