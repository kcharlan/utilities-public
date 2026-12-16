import { createMission } from "./missions";
export function mission(mode, rank) {
  return createMission(scene, mode, rank);
}
import { pulse, updatePulse } from "./pulse";
export function firePulse(from, to, t) {
  pulse(scene, from, to, t);
}
export { formation, approach, startApproach, shield } from "./flight";
import { fighter as model } from "./fighters";
import { ship as craft, updateFlight, glow, detailLevel } from "./flight";
export function fighter(enemy, boss, style) {
  const start = scene.children.length;
  const animate = model(scene, enemy, boss, style);
  for (const root of scene.children.slice(start))
    root.traverse((o) => {
      if (o.isMesh && o.material.isMeshStandardMaterial) o.receiveShadow = true;
    });
  return animate;
}
export function ship(enemy, boss, mode) {
  return craft(scene, enemy, boss, mode);
}
import { arenaFloor } from "./arenaFloor";
import { arenaSet } from "./arenaSet";
import { atmosphere, arenaLight } from "./atmosphere";
import { flightVista } from "./flightVista";
let flash;
import * as T from "three";
const canvas = document.querySelector("canvas");
import { updateContacts } from "./contact";
let renderer, scene, camera, stars;
import { bolt as plasmaBolt, updateBolts } from "./bolts";
import { detonate, updateDetonations } from "./detonation";
export { damageState } from "./breach";
export function resize() {
  if (!renderer) return;
  renderer.setSize(innerWidth, innerHeight);
  camera.aspect = innerWidth / innerHeight;
  camera.fov =
    camera.userData.base * Math.max(1, Math.min(2, 1.4 / camera.aspect));
  camera.updateProjectionMatrix();
  if (frozen) renderStill(frozen);
}
export function portraitPoint(side) {
  if (scene.userData.ships) {
    const target = scene.userData.ships[side === "player" ? 0 : 1];
    if (!target.visible) return null;
    const pt = target.position.clone().project(camera);
    const width = target.userData.capital ? 13.4 : 3.5;
    const projected =
      (width * camera.projectionMatrix.elements[0]) /
      (2 * (camera.position.z - target.position.z));
    return [
      (pt.x + 1) / 2,
      (1 - pt.y) / 2,
      T.MathUtils.clamp(Math.floor(1.54 / projected) * 0.5, 1.5, 5),
    ];
  }
  const head = scene.getObjectByName(side + "-head");
  if (!head) return null;
  const pt = head.localToWorld(new T.Vector3(0.02, 0.05, 0)).project(camera);
  return [(pt.x + 1) / 2, (1 - pt.y) / 2];
}
let frozen;
T.DefaultLoadingManager.onLoad = () => {
  if (frozen) renderStill(frozen);
};
// Use a separate camera so inspecting a paused frame cannot affect aiming,
// collision timing, animation, or the camera used after resuming.
export function renderStill(view) {
  frozen = view;
  const lens = camera.clone();
  if (view) {
    const { scale, x, y } = view;
    lens.setViewOffset(
      innerWidth * scale,
      innerHeight * scale,
      innerWidth * x,
      innerHeight * y,
      innerWidth,
      innerHeight,
    );
  }
  if (scene.userData.ships) detailLevel(scene, view?.scale ?? 1);
  renderer.render(scene, lens);
}
window.addEventListener("resize", resize);
// A small linear HDR panorama gives polished surfaces distinct reflections
// even in file:// play. Three filters it once per renderer for rough materials.
let reflections;
function studioSky() {
  const w = 256,
    h = 128,
    data = new Uint16Array(w * h * 4);
  const strips = [
    // azimuth, elevation, half extents, radiance
    [0.18, 0.35, 0.09, 0.036, [3, 5, 8]],
    [0.69, 0.29, 0.12, 0.055, [7, 5.2, 3.5]],
    [0.35, 0.47, 0.014, 0.18, [2, 3, 5]],
    [0.85, 0.46, 0.025, 0.13, [4, 3, 2]],
    [0.53, 0.49, 0.16, 0.008, [2.5, 1.1, 0.52]],
  ];
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const u = x / w,
        v = y / h,
        sky = Math.max(0, 1 - v * 1.9);
      const rgb = [0.035 + sky * 0.18, 0.045 + sky * 0.26, 0.073 + sky * 0.44];
      for (const [cx, cy, rx, ry, color] of strips) {
        const d = Math.max(Math.abs(u - cx) / rx, Math.abs(v - cy) / ry);
        if (d < 1)
          for (let i = 0; i < 3; i++)
            rgb[i] += color[i] * Math.min(1, 5 * (1 - d));
      }
      const offset = (y * w + x) * 4;
      for (let i = 0; i < 3; i++)
        data[offset + i] = T.DataUtils.toHalfFloat(rgb[i]);
      data[offset + 3] = T.DataUtils.toHalfFloat(1);
    }
  const texture = new T.DataTexture(data, w, h, T.RGBAFormat, T.HalfFloatType);
  texture.flipY = true;
  texture.mapping = T.EquirectangularReflectionMapping;
  texture.needsUpdate = true;
  return texture;
}
export function init(flight, boss, mode) {
  renderer ??= new T.WebGLRenderer({ canvas, antialias: true, alpha: true });
  renderer.toneMapping = T.ACESFilmicToneMapping;
  renderer.toneMappingExposure = flight ? 0.94 : 0.9;
  renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
  if (stars) {
    stars.geometry.dispose();
    stars.material.dispose();
  }
  scene?.children.forEach((o) => o.shadow?.dispose());
  scene?.traverse((o) => {
    if (o.isSkinnedMesh) o.skeleton.dispose();
    if (o.userData.disposeOnExit) {
      o.dispose?.();
      o.geometry.dispose();
      o.material.dispose();
    }
  });
  scene?.clear();
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = T.PCFShadowMap;
  scene = new T.Scene();
  scene.userData.contacts = [];
  scene.userData.drops = [];
  scene.environment = reflections ??= studioSky();
  scene.environmentIntensity = flight ? 0.63 : 0.65;
  scene.environmentRotation.y = flight ? 0.48 : -0.28;
  flash = new T.PointLight(0xff9c3a, 0, 6);
  scene.add(flash);
  scene.userData.boss = boss;
  scene.userData.duel = !flight;
  camera = new T.PerspectiveCamera(44, 1, 0.1, 300);
  camera.userData.base = flight ? 60 : 35;
  resize();
  camera.position.set(0, flight ? 1.8 : 2, flight ? 7 : 5.7);
  camera.lookAt(0, flight ? 0 : 1.15, flight ? -9 : 0);
  const [key, fill, edge] = arenaLight(mode);
  if (!flight) {
    const rim = new T.DirectionalLight(edge, 1.65);
    scene.userData.rim = rim;
    rim.position.set(3, 2, -5);
    scene.add(rim);
  }
  scene.add(new T.HemisphereLight(0xd8e6ff, 0x827385, flight ? 0.38 : 0.86));
  for (const [x, y, z, color] of [
    [3, 5, 4, 0xffe4c7],
    [-3, 4, -4, boss ? 0xff5b2e : 0x66ccff],
  ]) {
    const light = new T.DirectionalLight(
      flight ? color : z > 0 ? key : fill,
      z > 0 ? 2.85 : 2.25,
    );
    if (!flight && z < 0) light.intensity = 1.76;
    light.position.set(x, y, z);
    if (flight) {
      // Raking sunlight brings out recesses. Reflected light follows the planet.
      light.position.set(z > 0 ? -6 : 4, z > 0 ? 3 : 1, z);
      light.color.set(
        z > 0 ? (boss ? 0xffe4c4 : 0xffe1b9) : boss ? 0x88baff : 0x68bcff,
      );
      light.intensity = z > 0 ? (boss ? 3.35 : 2.46) : 3.8;
    }
    if (z > 0) {
      light.castShadow = true;
      const resolution = flight && boss ? 2048 : 1024;
      light.shadow.mapSize.set(resolution, resolution);
      Object.assign(light.shadow.camera, {
        left: -3.7,
        right: 3.7,
        top: 3.5,
        bottom: -2.8,
        near: 0.4,
        far: 14,
      });
      if (flight) {
        // Frame both designs with one map, including the active escort wave.
        scene.userData.sun = light;
        scene.add(light.target);
        Object.assign(light.shadow.camera, {
          left: -17,
          right: 17,
          top: 13,
          bottom: -13,
          far: 72,
        });
      }
      light.shadow.camera.updateProjectionMatrix();
      light.shadow.normalBias = 0.009;
      light.shadow.bias = -0.00025;
      light.shadow.radius = 2;
      light.shadow.intensity = 0.7;
    }
    scene.add(light);
  }
  const sky = document.querySelector("#sky");
  sky.className = backdrop(flight, boss, mode);
  if (flight) {
    scene.userData.background = flightVista(scene, mode);
    const points = [];
    for (let i = 0; i < 2500; i++)
      points.push(
        Math.random() * 220 - 110,
        Math.random() * 170 - 85,
        -Math.random() * 180,
      );
    const geometry = new T.BufferGeometry();
    geometry.setAttribute("position", new T.Float32BufferAttribute(points, 3));
    stars = new T.Points(
      geometry,
      new T.PointsMaterial({
        size: 0.16,
        color: 0xbfeeff,
        map: glow[0].map,
        transparent: true,
        depthWrite: false,
        blending: T.AdditiveBlending,
      }),
    );
    scene.add(stars);
  } else {
    stars = null;
    scene.add(arenaFloor(mode), arenaSet(mode));
    scene.userData.background = atmosphere(scene, mode, sky);
  }
}
export function backdrop(flight, boss, mode) {
  if (
    [
      "duelist",
      "bruiser",
      "phantom",
      "warden",
      "belt",
      "escort",
      "gates",
      "fortress",
    ].includes(mode)
  )
    return mode;
  return flight ? (boss ? "blockade" : "orbit") : boss ? "bridge" : "arena";
}
export function bolt(bad, vx, vy) {
  return plasmaBolt(scene, bad, vx, vy);
}
function illuminate(x, y, z, t, color, power) {
  flash.color.set(color);
  flash.position.set(x, y, z);
  flash.userData.start = t;
  flash.userData.power = power;
}
export function shieldLight(ship, point, t) {
  const capital = ship.userData.capital;
  illuminate(
    point.x,
    point.y + 0.4,
    ship.position.z + (capital ? 5 : 1.45),
    t,
    0x61dfff,
    capital ? 36 : 5,
  );
}
// Keep the forgiving aim radius, but put the visible strike on the armor.
const probe = new T.Raycaster();
export function hullHit(ship, point, t) {
  const origin = camera.position;
  ship.updateMatrixWorld(true);
  const hull = ship.children.filter(
    (o) => o.visible && o.userData.bake && !o.userData.fine,
  );
  probe.ray.origin.copy(origin);
  probe.ray.direction.subVectors(point, origin).normalize();
  let hit = probe.intersectObjects(hull, false)[0];
  if (!hit) {
    probe.ray.direction.subVectors(ship.position, origin).normalize();
    hit = probe.intersectObjects(hull, false)[0];
  }
  const p = hit?.point || point;
  impact(p.x, p.y, p.z, t, ship.userData.capital ? 1.55 : 1);
}
export function impact(x, y, z, t, size, contact) {
  if (scene.userData.duel) {
    scene.userData.contacts.push(contact);
    return;
  }
  illuminate(x, y, z + 0.6, t, 0xff9c3a, Math.min(18, 5 * size));
  detonate(scene, x, y, z, t, size);
}
export function render(flight, t, x, y, visuals, otherX) {
  if (!flight) updateContacts(scene, flash, t);
  flash.intensity = flash.userData.power
    ? flash.userData.power * Math.max(0, 1 - (t - flash.userData.start) * 6)
    : 0;
  if (!flight) {
    const age = t - flash.userData.start;
    const recoil =
      !flash.userData.kick ||
      matchMedia("(prefers-reduced-motion: reduce)").matches
        ? 0
        : flash.userData.kick * Math.sin(age * 36) * Math.exp(-age * 18);
    camera.position.x = (x + otherX) * 0.33 + recoil;
    camera.position.y = 2 + y * 0.53;
    // Frame the new faces closer in the opening bout. Ease back for jumps
    // so the guard's feet and the Legionary's head both stay on screen.
    const close = scene.userData.duel ? 1 - T.MathUtils.smoothstep(y, 0, 1) : 0;
    camera.position.z = 5.18 + Math.abs(x - otherX) * 0.2 - close * 0.61;
    camera.lookAt(camera.position.x, 1.14 + y * 0.53 - close * 0.085, 0);
  }
  if (flight) {
    stars.frustumCulled = false;
    stars.position.z = (t * 24) % 180;
    const points = stars.geometry.attributes.position;
    for (let i = 0; i < points.count; i++) {
      const z = points.getZ(i) + stars.position.z;
      if (z > 6) points.setZ(i, points.getZ(i) - 180);
      if (z < -174) points.setZ(i, points.getZ(i) + 180);
    }
    points.needsUpdate = true;
    camera.position.x = x * 0.76;
    camera.position.y = y * 0.76 + 1.8;
    camera.updateMatrixWorld();
    const sun = scene.userData.sun;
    sun.target.position.lerpVectors(
      visuals[0].position,
      visuals[1].position,
      0.5,
    );
    sun.position.set(-24, 12, 16).add(sun.target.position);
    scene.userData.ships = visuals;
    updateFlight(scene, t, ...visuals, scene.userData.boss);
    updatePulse(scene, t);
    updateBolts(scene, t);
    updateDetonations(scene, t);
    const target = visuals[1].position;
    const v = new T.Vector3(x, y, target.z).project(camera);
    const lock = document.querySelector("#lock");
    const pos = target.clone().project(camera);
    const width =
      ((visuals[1].name === "bastion"
        ? 13.4
        : visuals[1].userData.capital
          ? 11.8
          : 3.3) *
        innerHeight *
        camera.projectionMatrix.elements[5]) /
      (2 * (camera.position.z - target.z));
    lock.style.width = width + "px";
    lock.style.height =
      width * (visuals[1].name === "bastion" ? 0.66 : 0.5) + "px";
    lock.hidden = !visuals[1].visible || !!visuals[1].userData.inbound;
    lock.style.left = (pos.x + 1) * 50 + "%";
    lock.style.top = (1 - pos.y) * 50 + "%";
    lock.classList.toggle(
      "aligned",
      Math.hypot(x - target.x, y - target.y) <
        (visuals[1].userData.capital ? 2.65 : 1.25),
    );
    const aim = document.querySelector("#aim");
    aim.hidden = !visuals[1].visible;
    aim.style.left = (v.x + 1) * 50 + "%";
    aim.style.top = (1 - v.y) * 50 + "%";
  }
  scene.userData.background(t, camera);
  renderer.render(scene, camera);
}
