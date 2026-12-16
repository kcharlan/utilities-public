import { capitalKit } from "./capitalKit";
import { bastion } from "./bastion";
import { dreadnought } from "./dreadnought";
import { addParts } from "./shipParts";
import { legionaryShip } from "./legionaryShip";
import { rivalWings } from "./rivalWings";
import { starDrives } from "./starDrives";
import { starCabin } from "./starCabin";
import * as T from "three";

const cyan = 0x40eaff,
  ember = 0xff391b;
const prototypes = new Map();

export function hull(key) {
  const enemy = key !== "player",
    carrier = key === "bastion",
    boss = carrier || key === "dreadnought";
  const model = new T.Group();
  const kit = capitalKit(model, carrier, boss ? undefined : key);
  if (boss) {
    (carrier ? bastion : dreadnought)(model, kit);
    addParts(model, carrier, kit);
  } else {
    (enemy ? rivalWings : legionaryShip)(model, kit, key);
    starDrives(model, kit, key);
    starCabin(model, kit, key);
  }
  kit.finish();
  return model;
}

function flareMap() {
  const pixels = new Uint8Array(64 * 64 * 4);
  for (let i = 0; i < 4096; i++) {
    const r = Math.hypot((i % 64) - 31.5, Math.floor(i / 64) - 31.5) / 32;
    pixels.set([255, 255, 255, 255 * Math.max(0, 1 - r) ** 3], i * 4);
  }
  const map = new T.DataTexture(pixels, 64, 64);
  map.magFilter = T.LinearFilter;
  map.needsUpdate = true;
  return map;
}
const halo = flareMap();
export const glow = [cyan, ember, 0xc34cff, 0xff9515].map(
  (color) =>
    new T.SpriteMaterial({
      map: halo,
      color,
      transparent: true,
      blending: T.AdditiveBlending,
      depthWrite: false,
    }),
);
// Overlapping light slices soften the plume edges during a bank.
const jet = new T.BufferGeometry();
const jetColors = [],
  jetPositions = [],
  jetUvs = [];
for (let i = 0; i < 32; i++) {
  const t = i / 32;
  // Successive pressure diamonds fade as the jet expands into vacuum.
  const wave = Math.cos(t * Math.PI * 7) * (1 - t);
  const r = 0.205 - t * 0.083 - wave * 0.042;
  for (const [x, y] of [
    [-1, -1],
    [1, -1],
    [1, 1],
    [-1, -1],
    [1, 1],
    [-1, 1],
  ]) {
    jetPositions.push(x * r, y * r, t);
    jetUvs.push(0.5 + x * 0.5, 0.5 + y * 0.5);
    jetColors.push(
      (1 - t) ** 12,
      (1 - t) ** 3,
      1 - t,
      (1 - t) ** 1.25 * (0.75 + wave * 0.25),
    );
  }
}
jet.setAttribute("position", new T.Float32BufferAttribute(jetPositions, 3));
jet.setAttribute("uv", new T.Float32BufferAttribute(jetUvs, 2));
jet.setAttribute("color", new T.Float32BufferAttribute(jetColors, 4));
const exhaust = new T.MeshBasicMaterial({
  map: halo,
  vertexColors: true,
  transparent: true,
  opacity: 0.245,
  blending: T.AdditiveBlending,
  depthWrite: false,
});

export function ship(scene, enemy, boss = false, mode) {
  const carrier = mode === "fortress" && boss;
  const key = carrier
    ? "bastion"
    : boss
      ? "dreadnought"
      : enemy
        ? mode === "gates"
          ? "runner"
          : mode === "wingman"
            ? "wingman"
            : "patrol"
        : "player";
  if (!prototypes.has(key)) prototypes.set(key, hull(key));
  const craft = prototypes.get(key).clone();
  if (enemy) craft.rotation.y = Math.PI;
  craft.name = key;
  craft.userData.fighter = !boss;
  if (boss) {
    craft.scale.setScalar(carrier ? 2.95 : 2.82);
    craft.rotation.x = carrier ? 0.48 : 0.29;
    craft.userData.capital = true;
  }
  const effects = (craft.userData.effects = []);
  for (const s of boss && !carrier ? [0] : [-1, 1]) {
    const flare = new T.Sprite(
      glow[key === "runner" ? 2 : key === "wingman" ? 3 : +(enemy && !carrier)],
    );
    flare.position.set(
      s * (carrier ? 0.82 : 0.503),
      boss ? 0 : 0.025,
      carrier ? -1.95 : boss ? -1.35 : enemy ? -0.68 : 1.205,
    );
    craft.add(flare);
    effects.push(flare);
    if (!enemy) {
      const plume = new T.Mesh(jet, exhaust);
      plume.position.copy(flare.position);
      plume.position.z = 1.125;
      craft.add(plume);
      effects.push(plume);
    }
  }
  scene.add(craft);
  return craft;
}

// Reuse one debris field across encounters. Keep the approach corridor clear.
import { asteroid } from "./asteroid";
const rock = asteroid(1, 3);
const debris = new T.InstancedMesh(
  rock,
  new T.MeshStandardMaterial({
    color: 0x665965,
    vertexColors: true,
    roughness: 0.96,
  }),
  64,
);
debris.name = "flight-debris";
debris.frustumCulled = false;
const transform = new T.Object3D();
// Parked capitals and distant formation fighters keep their silhouettes.
export function detailLevel(scene, zoom = 1) {
  for (const craft of scene.children) {
    const { capital, fighter } = craft.userData;
    if (!capital && !fighter) continue;
    const full = craft.position.z > (capital ? -27 : -22) || zoom > 1.3;
    for (const obj of craft.children) if (obj.userData.fine) obj.visible = full;
  }
}
export function updateFlight(scene, t, playerShip, enemyShip, boss) {
  detailLevel(scene);
  for (const ship of scene.children) {
    if (!ship.visible || !ship.userData.fighter) continue;
    for (const part of ship.children) {
      if (part.userData.rotor) part.rotation.z = part.userData.rotor * t * 1.85;
    }
  }
  if (debris.parent !== scene) scene.add(debris);
  for (let i = 0; i < debris.count; i++) {
    const z = ((t * 11 + i * 37.71) % 118) - 109;
    const size = (0.15 + (i % 7) * 0.115) * Math.min(1, (z + 109) / 12);
    transform.position.set(
      (i % 2 ? -1 : 1) * (12 + ((i * 13.31) % 39)),
      Math.sin(i * 29) * 26,
      z,
    );
    transform.rotation.set(i + t * 0.17, i * 0.3, t * 0.085 + i);
    transform.scale.set(
      size,
      size * (0.58 + 0.28 * Math.sin(i)),
      size * (1.3 + 0.35 * Math.cos(i * 3)),
    );
    transform.updateMatrix();
    debris.setMatrixAt(i, transform.matrix);
  }
  debris.instanceMatrix.needsUpdate = true;
  for (const craft of [playerShip, enemyShip]) {
    for (const effect of craft.userData.effects) {
      const pulse =
        Math.sin(t * 32 + effect.position.x) * 0.055 + Math.sin(t * 47) * 0.036;
      if (effect.isSprite)
        effect.scale.setScalar(
          (craft.userData.capital ? 1.52 : craft === playerShip ? 0.8 : 0.38) +
            pulse,
        );
      else
        effect.scale.z =
          1.07 + pulse * 1.36 + Math.abs(craft.rotation.z) * 0.09;
    }
  }
}
// A ship keeps its place on its wing until it breaks formation. Coordinates
// follow the camera loosely enough for parallax without losing the outer pair.
export function formation(wing, t, player) {
  for (const [i, ship] of wing.entries()) {
    const slot = (ship.userData.slot ??= i);
    const side = slot % 2 ? 1 : -1,
      outer = slot >= 2;
    ship.position.set(
      player.x * 0.54 + side * ((outer ? 20 : 11) + 0.9 * Math.sin(t + slot)),
      player.y * 0.55 + (outer ? 1.35 : 4.3) + 0.63 * Math.cos(t * 0.9 + slot),
      outer ? -32 : -27,
    );
    ship.rotation.z = side * 0.19 + 0.12 * Math.sin(t + slot);
    ship.rotation.y = Math.PI + side * 0.32;
    ship.scale.setScalar(1.17);
  }
}
export function startApproach(ship) {
  ship.userData.origin = ship.position.clone();
  ship.userData.bank = ship.rotation.z;
  ship.userData.inbound = true;
}
export function approach(ship, e, z, t, arrival) {
  const bank = Math.cos(t * 0.79) * (ship.userData.capital ? 0.075 : 0.22);
  if (ship.userData.capital)
    ship.rotation.y = Math.PI + Math.sin(t * 0.48) * 0.36 + 0.32;
  ship.position.set(e.x, e.y, z);
  ship.rotation.z = bank;
  const data = ship.userData;
  if (!data.origin) return;
  if (t >= arrival) {
    if (!data.capital) {
      ship.rotation.y = Math.PI;
      ship.scale.setScalar(1);
    }
    data.inbound = false;
    delete data.origin;
    return;
  }
  const u = T.MathUtils.smoothstep(t, arrival - 1.05, arrival);
  const side = Math.sign(data.origin.x);
  ship.position.lerp(data.origin, 1 - u);
  ship.position.y += Math.sin(u * Math.PI) * 1.45;
  if (data.capital) return;
  ship.rotation.z =
    T.MathUtils.lerp(data.bank, bank, u) - side * 0.95 * Math.sin(u * Math.PI);
  ship.rotation.y = Math.PI + side * 0.32 * (1 - u);
  ship.scale.setScalar(1 + 0.17 * (1 - u));
}

const energyField = new T.Mesh(
  new T.SphereGeometry(1, 72, 48),
  new T.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    blending: T.AdditiveBlending,
    uniforms: {
      power: { value: 0 },
      time: { value: 0 },
      hit: { value: 0 },
      wear: { value: 0 },
      tint: { value: new T.Color() },
      contact: { value: new T.Vector3(0, 0, -1) },
    },
    vertexShader: `
      varying vec3 local, viewNormal, eye;
      void main(){
        local = position;
        vec4 v = modelViewMatrix * vec4(position, 1.);
        viewNormal = normalMatrix * normal;
        eye = -v.xyz;
        gl_Position = projectionMatrix * v;
      }`,
    fragmentShader: `
      uniform float power, time, hit, wear;
      uniform vec3 tint, contact;
      varying vec3 local, viewNormal, eye;
      float band(float x, float width) {
        return 1. - smoothstep(0., width, abs(x));
      }
      void main(){
        vec3 p = normalize(local);
        float facing = clamp(dot(normalize(viewNormal), normalize(eye)), 0., 1.);
        float rim = 1. - facing;
        float age = 1. - hit;
        float collapse = step(.999, wear);
        float d = length(p - contact);
        float aa = max(.012, fwidth(d));
        float front = d - age * (2.05 + .55 * collapse);
        float crest = band(front, .055 + aa);
        float echo = band(front + .18, .075 + aa);
        float heat = exp(-13. * d * d) * hit * hit;
        float wave = hit * (.84 * crest + .31 * echo + .38 * band(front, .26));

        // Vary the rim along the surface, keeping the clear center over the hull.
        float flow = sin(dot(p, vec3(9., 4., 7.)) + time * 1.7)
                   + .5 * sin(dot(p, vec3(-6., 13., 5.)) - time);
        float edge = pow(rim, 1.8) * (.78 + .14 * flow)
                   + .65 * pow(rim, 6.) + .13 * band(facing - .36, .075);
        // Branching fissures open as charge drops. The last wave consumes the film.
        vec3 q = p * 8. + .42 * sin(p.yzx * 16. + sin(p.zxy * 24.));
        float fault = abs(sin(q.x + q.y) + sin(q.z - q.y) + .52 * cos(q.x - q.z));
        float gap = wear * wear * (.62 + .22 * flow);
        float intact = smoothstep(gap - .08, gap + .08, fault);
        float spark = wear * band(fault - gap, .115) * (.54 + .34 * flow);
        float film = mix(1., intact, smoothstep(.12, .75, wear));
        float fade = mix(1., smoothstep(-.3, .05, front), collapse);
        float glow = ((.022 + edge) * power * film + spark * (.14 + rim)) * fade;
        glow += wave * (.72 + .28 * intact) + 1.24 * heat;
        vec3 color = mix(tint, vec3(.93, .98, 1.), clamp(.87 * heat + .4 * wave + .18 * rim, 0., 1.));
        gl_FragColor = vec4(color, glow);
      }`,
  }),
);

// Intersect the incoming line with the ellipsoid in unit-sphere coordinates.
// Freeze this point on the shell so the ripple banks with the ship.
const fieldDirection = new T.Vector3();
const inverseField = new T.Matrix4();
let lastPoint, lastHit, lastShip;
function locateContact(ship, e, point) {
  if (
    lastPoint === e.shieldPoint &&
    lastHit === e.shieldHit &&
    lastShip === ship
  )
    return;
  lastPoint = e.shieldPoint;
  lastHit = e.shieldHit;
  lastShip = ship;
  energyField.updateWorldMatrix(true, false);
  inverseField.copy(energyField.matrixWorld).invert();
  fieldDirection.set(0, 0, 1).transformDirection(inverseField);
  if (!e.shieldPoint) return point.copy(fieldDirection);
  point.copy(e.shieldPoint).applyMatrix4(inverseField);
  point
    .addScaledVector(fieldDirection, -point.dot(fieldDirection))
    .clampLength(0, 0.985);
  point.addScaledVector(fieldDirection, Math.sqrt(1 - point.lengthSq()));
}
export function shield(ship, e, t) {
  const flash = Math.max(0, 1 - (t - e.shieldHit) / 0.35);
  if (!e.shield && !flash) {
    energyField.removeFromParent();
    return;
  }
  if (energyField.parent !== ship) ship.add(energyField);
  if (ship.name === "bastion") energyField.scale.set(2.28, 1.69, 2.88);
  else if (ship.userData.capital) energyField.scale.set(2.04, 1.08, 2.68);
  else energyField.scale.set(1.84, 0.85, 1.65);
  const uniforms = energyField.material.uniforms;
  if (flash) locateContact(ship, e, uniforms.contact.value);
  const charge = e.shield ? e.shield / e.shieldMax : 0;
  uniforms.wear.value = 1 - charge;
  const tint = uniforms.tint.value;
  if (charge === 1) tint.setRGB(0.13, 0.57, 1);
  else if (charge > 1 / 3) tint.setRGB(1, 0.62, 0.08);
  else tint.setRGB(1, 0.14, 0.05);
  uniforms.power.value = e.shield ? 0.16 + 0.84 * charge : flash;
  uniforms.hit.value = flash;
  uniforms.time.value = t;
}
