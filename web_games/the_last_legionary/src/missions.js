import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { mergeGeometries } from "three/addons/utils/BufferGeometryUtils.js";
import * as T from "three";
import { ranks } from "./tactics";
import { asteroid } from "./asteroid";

const cyan = 0x39edff,
  gold = 0xffbf46,
  red = 0xff422d,
  steel = 0x455670;
const circle = Math.PI * 2;

// Keep mission meshes in the scene until world.init disposes them on stage exit.
function part(parent, geometry, color, x, y, z, light = false) {
  const material = light
    ? new T.MeshBasicMaterial({ color })
    : new T.MeshStandardMaterial({ color, flatShading: true, metalness: 0.32 });
  const mesh = new T.Mesh(geometry, material);
  mesh.userData.disposeOnExit = true;
  mesh.position.set(x, y, z);
  parent.add(mesh);
  return mesh;
}

function ring(parent, radius, width, color, z, light = true) {
  return part(
    parent,
    new T.TorusGeometry(radius, width, 8, 64),
    color,
    0,
    0,
    z,
    light,
  );
}

function waypoint(mode, radius) {
  const mark = new T.Group();
  mark.name = mode;
  const belt = mode === "belt",
    gate = mode === "gates";
  const color = belt ? gold : gate ? cyan : red;
  if (belt) {
    const rock = part(mark, asteroid(1.08, 19), 0x917060, 0, 0, 0);
    rock.scale.set(1.12, 0.85, 0.93);
    rock.material.vertexColors = true;
    rock.material.metalness = 0.09;
  } else if (gate) {
    ring(mark, radius + 0.17, 0.15, steel, 0, false);
    ring(mark, radius + 0.25, 0.035, gold, 0.14);
    ring(mark, radius, 0.035, cyan, -0.42);
  } else {
    part(mark, new T.OctahedronGeometry(0.49), steel, 0, 0, 0);
    part(mark, new T.IcosahedronGeometry(0.22), red, 0, 0, 0.38, true);
    for (const side of [-1, 1]) {
      part(
        mark,
        new T.BoxGeometry(0.89, 0.16, 0.42),
        0x8d2738,
        side * 0.62,
        0,
        0,
      );
      part(mark, new T.BoxGeometry(0.14, 0.7, 0.26), red, side, 0, 0, true);
    }
  }
  ring(mark, radius, gate ? 0.075 : 0.045, color, 0.12);
  for (let i = 0; i < 8; i++) {
    const angle = (i * circle) / 8;
    const fin = part(
      mark,
      new T.BoxGeometry(0.35, 0.13, 0.48),
      i % 2 ? color : 0xfff3cf,
      (radius + 0.15) * Math.cos(angle),
      (radius + 0.15) * Math.sin(angle),
      0,
      true,
    );
    fin.rotation.z = angle;
  }
  return mark;
}

function freighter(scene) {
  const craft = new T.Group();
  scene.add(craft);
  // Bake the corrugated freight pods, drive casing and cabin into two draws.
  const sets = [[], []];
  function add(g, color, x, y, z, lit = false) {
    if (g.index) g = g.toNonIndexed();
    const data = new Float32Array(g.attributes.position.count * 3),
      c = new T.Color(color);
    for (let j = 0; j < data.length; j += 3) c.toArray(data, j);
    g.setAttribute("color", new T.BufferAttribute(data, 3));
    sets[+lit].push(g.translate(x, y, z));
  }
  add(new RoundedBoxGeometry(0.84, 0.85, 3.75, 2, 0.17), steel, 0, 0, 0);
  add(
    new RoundedBoxGeometry(1.2, 0.6, 0.84, 2, 0.16),
    0xbdbfae,
    0,
    0.48,
    -1.38,
  );
  add(
    new RoundedBoxGeometry(1.1, 0.23, 0.88, 2, 0.075),
    0x16324a,
    0,
    0.57,
    -1.38,
  );
  for (let i = -3; i <= 3; i++)
    add(
      new T.BoxGeometry(0.101, 0.08, 0.029),
      i % 3 ? 0xa8dbff : 0xfec485,
      0.129 * i,
      0.576,
      -0.933,
      true,
    );
  for (const s of [-1, 1]) {
    for (let j = -1; j <= 1; j++) {
      const x = s * 0.72,
        z = j * 0.88;
      add(
        new RoundedBoxGeometry(0.68, 0.76, 0.814, 1, 0.074),
        j ? 0xbd6929 : 0xbec5c9,
        x,
        0,
        z,
      );
      for (let k = -3; k <= 3; k++)
        add(
          new T.BoxGeometry(0.69, 0.79, 0.03),
          Math.abs(k) === 3 ? steel : j ? 0xe48e33 : 0x9fa6ac,
          x,
          0,
          z + k * 0.105,
        );
    }
    for (const [r, d, z, c] of [
      [0.284, 0.81, 1.51, steel],
      [0.304, 0.086, 1.87, 0x939da3],
      [0.24, 0.095, 1.927, 0x1a2c39],
      [0.181, 0.04, 1.979, cyan],
      [0.097, 0.04, 2, 0xe6ffff],
    ])
      add(
        new T.CylinderGeometry(r, r, d, 24).rotateX(Math.PI / 2),
        c,
        0.58 * s,
        0,
        z,
        z > 1.95,
      );
  }
  sets.forEach((parts, i) => {
    const m = part(craft, mergeGeometries(parts), 0xffffff, 0, 0, 0, !!i);
    m.material.vertexColors = true;
    if (!i) {
      m.material.flatShading = false;
      m.castShadow = m.receiveShadow = true;
    }
  });
  return craft;
}

export const repairPercent = [0, 5, 10];
export function repairLimit(max, rank, shot) {
  return Math.max((max * repairPercent[rank]) / 100, rank * shot);
}
// A wave is consumed when it launches. Recovery cannot retrigger a threshold.
export function carrierScreen(hull, rank, blockade = false, shot = 1) {
  const thresholds = blockade ? [] : [2 / 3, 1 / 3];
  const limit = blockade ? 0 : repairLimit(hull.max, rank, shot);
  let wave = 0,
    remaining = blockade ? 2 : 0,
    repaired = 0;
  return {
    get escort() {
      return remaining > 0;
    },
    get wave() {
      return wave;
    },
    get target() {
      return remaining === 2 ? "Vanguard" : "Interceptor";
    },
    get status() {
      if (!remaining) return "";
      if (blockade) return "Break the Dreadnought’s escort";
      const percent = Math.ceil((100 * hull.hp) / hull.max);
      return (
        "Escort · Bastion " +
        percent +
        "%" +
        (limit
          ? repaired >= limit
            ? " · Repairs capped"
            : " · Repairing"
          : "")
      );
    },
    update(dt, active) {
      if (remaining) {
        if (active.hp <= 0) {
          if (--remaining) return "wingman";
          hull.cool = 1.5;
          return "carrier";
        }
        const amount = Math.min(limit - repaired, (limit * dt) / 6);
        repaired += amount;
        hull.hp = Math.min(hull.max, hull.hp + amount);
      } else if (
        wave < thresholds.length &&
        hull.hp > 0 &&
        hull.hp <= hull.max * thresholds[wave]
      ) {
        wave++;
        repaired = 0;
        remaining = 2;
        return "escort";
      }
      return null;
    },
  };
}
function fortress(rank) {
  const crown = new T.Group();
  ring(crown, 1.58, 0.14, steel, 0, false);
  ring(crown, 1.43, 0.037, 0x8f99a1, -0.049, false);
  ring(crown, 1.76, 0.034, 0xb4afb1, -0.033, false);
  const rim = ring(crown, 1.59, 0.045, gold, -0.14);
  for (let i = 0; i < 8; i++) {
    const angle = (i * circle) / 8;
    const x = Math.cos(angle),
      y = Math.sin(angle);
    const tower = part(
      crown,
      new RoundedBoxGeometry(0.48, 0.29, 0.41, 2, 0.085),
      0x475566,
      x * 1.54,
      y * 1.54,
      0,
    );
    tower.rotation.z = angle;
    part(
      crown,
      new T.CylinderGeometry(0.097, 0.123, 0.079, 20).rotateX(Math.PI / 2),
      gold,
      x * 1.54,
      y * 1.54,
      -0.227,
      true,
    );
  }
  // Seat the beacon on the sloped spine. Its local Z rotation still drives
  // the existing telegraph, independent of the carrier's bank.
  crown.scale.setScalar(0.174);
  crown.rotation.x = 1.105;
  crown.position.set(0, 0.469, -0.904);
  part(
    crown,
    new T.CylinderGeometry(1.49, 1.57, 0.46, 64).rotateX(Math.PI / 2),
    0x192635,
    0,
    0,
    0.26,
  );
  ring(crown, 1.16, 0.036, 0x758590, -0.02, false);
  ring(crown, 0.89, 0.028, cyan, -0.025);
  crown.name = "volley-beacon";
  const deckLights = [-1, 1].map((side) =>
    part(
      crown,
      new T.BoxGeometry(0.16, 0.16, 0.16),
      cyan,
      side * 1.5,
      0,
      -0.231,
      true,
    ),
  );
  let next = 3.6,
    charging = false;
  return {
    complete: true,
    failed: false,
    status: "Disable the carrier",
    update(dt, { foe, enemy, player, shoot, message, effect }) {
      if (enemy.hp <= 0) return;
      if (!crown.parent) foe.add(crown);
      const critical = enemy.hp < enemy.max / 2;
      next -= dt;
      crown.rotation.z += dt * (charging ? 2 : 0.35);
      if (!charging && next <= 0.85) {
        charging = true;
        // Replace a regular volley so the two patterns cannot fire together.
        enemy.cool = next + 0.65;
        rim.material.color.set(red);
        deckLights.forEach((l) => l.material.color.set(red));
        this.status = "Radial volley · Move clear";
        message("RADIAL VOLLEY", 0.85);
      }
      if (next > 0) return;
      const { x, y, z } = foe.position;
      const speed = 12 / -z;
      const radius = critical ? 1.6 : 2.15;
      for (let i = 0; i <= 8; i++) {
        const angle = crown.rotation.z + (i * circle) / 8;
        const r = i === 8 ? 0 : radius;
        shoot(
          true,
          x,
          y,
          z,
          (player.x - x + r * Math.cos(angle)) * speed,
          (player.y - y + r * Math.sin(angle)) * speed,
        );
      }
      effect("special");
      rim.material.color.set(gold);
      deckLights.forEach((l) => l.material.color.set(cyan));
      charging = false;
      this.status = critical
        ? "Bastion · Tight volleys"
        : "Disable the carrier";
      next = (critical ? 3.5 : 4.5) - 0.22 * rank;
    },
  };
}

function heading(dx, dy) {
  const axes = [];
  if (Math.abs(dx) > 0.9) axes.push(dx < 0 ? "Left" : "Right");
  if (Math.abs(dy) > 0.9) axes.push(dy < 0 ? "Down" : "Up");
  return axes.join(" + ") || "On course";
}

export function createMission(scene, mode, rank) {
  if (mode === "fortress") return fortress(rank);
  const belt = mode === "belt",
    escort = mode === "escort";
  if (!belt && !escort && mode !== "gates") return null;
  const route = escort
    ? [
        [3, 1.1],
        [-2.1, 2],
        [-3.4, -1.6],
        [1.7, -2.1],
        [3.6, 1.4],
      ]
    : [
        [-3, 1.6],
        [2.8, -0.9],
        [0.5, 2.4],
        [-2.7, -1.9],
      ];
  const total = belt ? 6 : escort ? 5 : 4;
  const radius = belt ? 1.55 : 1.75;
  const duration = (belt ? 1.85 : 2.65) - 0.15 * rank;
  const mark = waypoint(mode, radius);
  scene.add(mark);
  const convoy = escort
    ? Array.from({ length: 3 }, () => freighter(scene))
    : [];
  let progress = 0,
    remaining = 3,
    elapsed = 0;
  function place(player) {
    const [x, y] = belt ? [player.x, player.y] : route[progress];
    mark.position.set(x, y, -24);
  }
  mark.visible = false;
  return {
    complete: false,
    failed: false,
    status: "",
    update(dt, { player, enemy, t, impact, message, effect }) {
      for (const [i, craft] of convoy.entries()) {
        const side = i === 1 ? 1 : -1;
        craft.position.set(
          player.x * 0.65 + side * (i === 2 ? 11 : 7),
          player.y * 0.6 - 3 + Math.sin(t + i) * 0.3,
          i === 2 ? -18 : -12,
        );
        craft.rotation.y = side * 0.5;
      }
      if (this.failed || this.complete) return;
      if (!mark.visible) {
        place(player);
        mark.visible = true;
      }
      elapsed += dt;
      mark.position.z = -24 * (1 - elapsed / duration);
      if (escort) {
        // Drones bank across the approach lane before lining up on the convoy.
        const [x, y] = route[progress];
        const bank = Math.sin(Math.PI * Math.min(1, elapsed / duration));
        mark.position.x = x - Math.sign(x) * 1.9 * bank;
        mark.position.y = y + Math.cos(progress * 2) * bank;
      }
      mark.rotation.z += dt * (escort ? 1.7 : 0.65);
      if (belt) mark.children[0].rotation.x += dt * 1.3;
      const dx = mark.position.x - player.x,
        dy = mark.position.y - player.y;
      const inside = Math.hypot(dx, dy) <= radius;
      const action = belt
        ? inside
          ? "Dodge or roll"
          : "Clear"
        : heading(dx, dy);
      const counter = belt
        ? "Rocks"
        : escort
          ? "Convoy " + remaining + "/3 · Drones"
          : "Gates";
      this.status = counter + " " + progress + "/" + total + " · " + action;
      if (elapsed < duration) return;
      elapsed = 0;
      if (belt && inside && player.roll <= 1.5) {
        player.hp -= 18 * ranks[rank].damage;
        impact(player.x, player.y, 0, t, 1.6);
        effect("damage");
        message("ROCK STRIKE", 0.6);
      } else if (escort && !inside) {
        const lost = convoy[--remaining];
        lost.visible = false;
        impact(...lost.position.toArray(), t, 3);
        effect("explode");
        message("FREIGHTER LOST", 0.7);
        if (!remaining) {
          this.failed = true;
          mark.visible = false;
          this.status = "Convoy lost";
          return;
        }
      } else if (!belt && !inside) {
        message("MISSED · TRY AGAIN", 0.6);
        place(player);
        return;
      } else if (!belt) {
        if (escort) impact(mark.position.x, mark.position.y, 0, t, 1);
        effect("select");
        message(escort ? "INTERCEPTED" : "GATE CLEARED", 0.55);
      }
      progress++;
      this.complete = progress === total;
      mark.visible = !this.complete;
      if (!this.complete) place(player);
      if (this.complete)
        this.status =
          (escort ? "Convoy safe" : belt ? "Belt clear" : "Gates clear") +
          (enemy.hp > 0 ? " · Finish patrol" : "");
    },
  };
}
