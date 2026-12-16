const { test } = require("node:test");
const assert = require("node:assert/strict");
const { buildSync } = require("esbuild");

async function loadFlight() {
  const { outputFiles } = buildSync({
    stdin: {
      contents:
        'export * from "./src/flight.js"; export {Scene,Raycaster,Vector3} from "three"',
      resolveDir: process.cwd(),
    },
    bundle: true,
    format: "esm",
    write: false,
  });
  return import(
    "data:text/javascript;base64," +
      Buffer.from(outputFiles[0].contents).toString("base64")
  );
}

test("flight roles have distinct hulls and reuse their geometry across encounters", async () => {
  const { Scene, ship, updateFlight } = await loadFlight();
  const scene = new Scene();
  const player = ship(scene, false);
  const patrol = ship(scene, true);
  const escort = ship(scene, true, false, "wingman");
  const runner = ship(scene, true, false, "gates");
  const dreadnought = ship(scene, true, true, "boss");
  const bastion = ship(scene, true, true, "fortress");
  const ships = [player, patrol, escort, runner, dreadnought, bastion];
  assert.deepEqual(
    ships.map((c) => c.name),
    ["player", "patrol", "wingman", "runner", "dreadnought", "bastion"],
  );
  const hull = (craft) =>
    craft.children.find((c) => c.material?.roughnessMap).geometry;
  const shapes = ships.map((c) => {
    const geometry = hull(c);
    geometry.computeBoundingBox();
    const { min, max } = geometry.boundingBox;
    assert.ok([...min.toArray(), ...max.toArray()].every(Number.isFinite));
    return JSON.stringify([min, max]);
  });
  assert.equal(new Set(shapes).size, ships.length);
  assert.equal(hull(ship(scene, true, false, "wingman")), hull(escort));
  assert.equal(hull(ship(scene, true, false, "escort")), hull(patrol));
  // A carrier screen uses fighter-sized flares even during boss encounters.
  updateFlight(scene, 1, player, escort, true);
  updateFlight(scene, 1, player, bastion, true);
  assert.ok(
    escort.userData.effects[0].scale.x < bastion.userData.effects[0].scale.x,
  );
});

test("four real wingmen keep their slots, bank in and become the last ship", async () => {
  const { Scene, ship, formation, approach, startApproach, shield } =
    await loadFlight();
  const scene = new Scene();
  let lead = ship(scene, true);
  const wing = Array.from({ length: 4 }, () => ship(scene, true));
  const player = { x: 0, y: 0 };
  formation(wing, 0, player);
  const positions = wing.map((c) => c.position.clone());
  assert.equal(new Set(positions.map((p) => p.x)).size, 4);
  const e = { x: 2, y: 1, shield: 3, shieldMax: 3, shieldHit: -Infinity };
  for (let i = 0; i < 4; i++) {
    lead.visible = false;
    lead = wing.shift();
    startApproach(lead);
    formation(wing, 0, player);
    for (const [j, other] of wing.entries())
      assert.deepEqual(other.position, positions[i + j + 1]);
    approach(lead, e, -15, 0, 1.05);
    assert.deepEqual(lead.position, positions[i]);
    approach(lead, e, -15, 0.525, 1.05);
    assert.ok(lead.position.z > positions[i].z && lead.position.z < -15);
    assert.ok(Math.abs(lead.rotation.z) > 0.5);
    approach(lead, e, -15, 1.05, 1.05);
    assert.deepEqual(lead.position.toArray(), [2, 1, -15]);
    assert.equal(lead.userData.inbound, false);
    assert.equal(scene.children.filter((c) => c.visible).length, 4 - i);
  }
  const pieces = lead.children.length;
  shield(lead, e, 2);
  assert.equal(lead.children.length, pieces + 1);
  const { wear, power, hit, tint } = lead.children.at(-1).material.uniforms;
  for (const capacity of [3, 6]) {
    e.shieldMax = capacity;
    let previousWear = -1;
    let previousPower = Infinity;
    for (let remaining = capacity; remaining > 0; remaining--) {
      e.shield = remaining;
      e.shieldHit = 1;
      shield(lead, e, 1);
      assert.equal(hit.value, 1);
      shield(lead, e, 1.5);
      assert.equal(hit.value, 0);
      assert.equal(e.shield, remaining);
      assert.ok(wear.value > previousWear && power.value < previousPower);
      previousWear = wear.value;
      previousPower = power.value;
      const { r, g, b } = tint.value;
      if (remaining === capacity) {
        assert.equal(wear.value, 0);
        assert.ok(b > g && g > r);
      } else if (remaining === (2 * capacity) / 3) {
        assert.ok(r > g && g > 0.5 && g > b);
      } else if (remaining === 1) {
        assert.ok(r > 0.9 && g < 0.2 && b < 0.2);
      }
    }
  }
  e.shield = 0;
  e.shieldHit = 2;
  shield(lead, e, 2.1);
  assert.equal(lead.children.length, pieces + 1);
  assert.equal(wear.value, 1);
  const initialFade = power.value;
  assert.ok(initialFade > 0 && initialFade < 1);
  shield(lead, e, 2.3);
  assert.ok(power.value > 0 && power.value < initialFade);
  shield(lead, e, 2.4);
  assert.equal(lead.children.length, pieces);
});

test("inspection models have glazed cabins, recessed machinery and flush carrier markings", async () => {
  const { Scene, ship } = await loadFlight();
  const scene = new Scene();
  for (const mode of ["flight", "wingman", "gates"]) {
    const craft = ship(scene, true, false, mode);
    const turbine = craft.getObjectByName("intake turbines").geometry;
    turbine.computeBoundingBox();
    assert.ok(
      turbine.boundingBox.min.x < -0.65 && turbine.boundingBox.max.x > 0.65,
      mode,
    );
    assert.ok(
      craft.getObjectByName("cockpit glazing").material.roughness < 0.25,
    );
    assert.ok(craft.getObjectByName("canopy frames"));
  }
  for (const mode of ["fortress", "boss"]) {
    const craft = ship(scene, true, true, mode);
    const glass = craft.getObjectByName("bridge glass");
    assert.ok(glass.material.transparent && glass.material.opacity < 1);
    for (const name of ["bridge interior", "bridge mullions"])
      assert.ok(craft.getObjectByName(name));
    if (mode === "fortress") {
      const lanes = craft.getObjectByName("painted decks");
      lanes.geometry.computeBoundingBox();
      assert.equal(
        lanes.geometry.boundingBox.min.y,
        lanes.geometry.boundingBox.max.y,
      );
      assert.ok(
        lanes.material.bumpMap && lanes.material.map.image.height >= 1024,
      );
      const pixels = lanes.material.map.image.data;
      const shades = new Set();
      for (let i = 0; i < pixels.length; i += 4) shades.add(pixels[i]);
      assert.ok(shades.size > 100);
    }
  }
});

test("capital hulls retain their silhouette and restore the baked fine detail during inspection", async () => {
  const { Scene, ship, detailLevel } = await loadFlight();
  const shadows = require("../assets/capital/occlusion.json");
  for (const mode of ["boss", "fortress"]) {
    const scene = new Scene(),
      craft = ship(scene, true, true, mode);
    const triangles = () =>
      craft.children
        .filter((c) => c.visible && c.isMesh)
        .reduce(
          (n, c) =>
            n +
            (c.geometry.index?.count ?? c.geometry.attributes.position.count) /
              3,
          0,
        );
    const full = triangles();
    assert.ok(full >= 100000 && full <= 250000, mode + " " + full);
    for (const [name, data] of Object.entries(shadows[mode])) {
      const mesh = craft.getObjectByName(name);
      assert.equal(
        mesh.geometry.attributes.position.count,
        Buffer.from(data, "base64").length,
        name,
      );
    }
    craft.position.z = -33;
    detailLevel(scene);
    assert.ok(triangles() > 0.35 * full && triangles() < 0.7 * full);
    assert.ok(craft.getObjectByName("bridge glass").visible);
    detailLevel(scene, 3);
    assert.equal(triangles(), full);
    craft.position.z = -19;
    detailLevel(scene);
    assert.equal(triangles(), full);
  }
});

test("fighter intakes stay unobstructed, fans turn about their hubs, and zoom restores baked parts", async () => {
  const { Scene, ship, detailLevel, updateFlight, Raycaster, Vector3 } =
    await loadFlight();
  const baked = require("../assets/capital/occlusion.json");
  for (const mode of ["player", "flight", "wingman", "gates"]) {
    const scene = new Scene();
    const craft = ship(scene, mode !== "player", false, mode);
    const parts = craft.children.filter((m) => m.userData.bake);
    for (const part of parts) {
      const encoded = baked[craft.name][part.name];
      assert.equal(
        Buffer.from(encoded, "base64").length,
        part.geometry.attributes.position.count,
        craft.name + " " + part.name,
      );
    }
    const fans = parts.filter((m) => m.userData.rotor);
    assert.equal(fans.length, 2);
    // Probe along the intake axis in the model's own coordinate system.
    craft.rotation.set(0, 0, 0);
    craft.updateMatrixWorld(true);
    for (const fan of fans) {
      assert.equal(fan.position.x, 0.503 * fan.userData.rotor);
      for (let i = 0; i < 12; i++) {
        const angle = (i * Math.PI) / 6;
        const ray = new Raycaster(
          new Vector3(
            fan.position.x + 0.112 * Math.cos(angle),
            fan.position.y + 0.112 * Math.sin(angle),
            -2,
          ),
          new Vector3(0, 0, 1),
          0,
          1.412,
        );
        const hit = ray.intersectObjects(parts, false)[0];
        assert.equal(
          hit?.object.name,
          undefined,
          craft.name + " blocked at " + i + " by " + hit?.object.name,
        );
      }
    }
    const other = ship(scene, mode === "player");
    updateFlight(
      scene,
      0.43,
      mode === "player" ? craft : other,
      mode === "player" ? other : craft,
      false,
    );
    assert.ok(
      fans[0].rotation.z !== 0 && fans[0].rotation.z === -fans[1].rotation.z,
    );
    const fine = parts.filter((m) => m.userData.fine);
    assert.ok(fine.length > 0);
    craft.position.z = -32;
    detailLevel(scene);
    assert.ok(fine.every((m) => !m.visible));
    detailLevel(scene, 5);
    assert.ok(fine.every((m) => m.visible));
  }
});
