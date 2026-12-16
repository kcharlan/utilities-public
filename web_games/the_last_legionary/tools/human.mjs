// Rebuild the fitted uniform meshes. See assets/human/SOURCE.md.
import { readFileSync, writeFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { Vector3 } from "three";

const source =
  "https://raw.githubusercontent.com/makehumancommunity/makehuman/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data/";
const cache = new Map();
function read(path) {
  if (!cache.has(path)) {
    const input = process.argv[2]
      ? readFileSync(process.argv[2] + "/" + path.split("/").pop(), "utf8")
      : execFileSync("curl", ["-fsSL", source + path], {
          encoding: "utf8",
          maxBuffer: 4000000,
        });
    cache.set(path, input);
  }
  return cache.get(path);
}
const rig = JSON.parse(read("rigs/default.mhskel"));
const weights = JSON.parse(read("rigs/default_weights.mhw")).weights;
const base = [],
  tex = [],
  faces = [];
let body = false;
for (const line of read("3dobjs/base.obj").split("\n")) {
  const [key, ...args] = line.trim().split(/\s+/);
  if (key === "v") base.push(new Vector3(...args.map(Number)));
  if (key === "vt") tex.push(args.map(Number));
  if (key === "g") body = args[0] === "body";
  if (key === "f" && body)
    faces.push(args.map((pair) => pair.split("/").map((n) => n - 1)));
}
const round = (n) => Math.round(n * 100000) / 100000;
const xyz = (v) => v.toArray().map(round);
function make(name, blend, bulk, sex = "male", muscle = 1) {
  const points = base.map((v) => v.clone());
  function apply(target, factor) {
    if (!factor) return;
    for (const line of read("targets/macrodetails/" + target + ".target").split(
      "\n",
    )) {
      if (!/^\d/.test(line)) continue;
      const [i, x, y, z] = line.split(/\s+/).map(Number);
      points[i].addScaledVector(new Vector3(x, y, z), factor);
    }
  }
  apply(`caucasian-${sex}-young`, 1 - blend);
  apply(`african-${sex}-young`, blend);
  apply(`universal-${sex}-young-maxmuscle-averageweight`, muscle * (1 - bulk));
  apply(`universal-${sex}-young-maxmuscle-maxweight`, muscle * bulk);
  apply(`universal-${sex}-young-averagemuscle-averageweight`, 1 - muscle);
  const heights = points.slice(0, 13380).map((p) => p.y);
  const floor = Math.min(...heights);
  for (const p of points) p.y -= floor;
  const scale = 1.8 / (Math.max(...heights) - floor);
  points.forEach((p) => p.multiplyScalar(scale));
  function joint(key, end = "head") {
    const ids = rig.joints[rig.bones[key][end]];
    return ids
      .reduce((v, i) => v.add(points[i]), new Vector3())
      .divideScalar(ids.length);
  }
  const bones = [],
    mapping = new Map();
  function bone(name, parent, start, end, ...sources) {
    const index = bones.length;
    bones.push({ name, parent, head: xyz(start), tail: xyz(end) });
    sources.forEach((key) => mapping.set(key, index));
    return index;
  }
  const hips = bone(
    "Hips",
    -1,
    joint("upperleg01.L").lerp(joint("upperleg01.R"), 0.5),
    joint("spine04"),
    "root",
    "pelvis.L",
    "pelvis.R",
    "spine05",
  );
  const spine = bone(
    "Spine",
    hips,
    joint("spine04"),
    joint("spine02"),
    "spine04",
    "spine03",
  );
  const mid = bone(
    "Spine1",
    spine,
    joint("spine02"),
    joint("spine01"),
    "spine02",
  );
  const chest = bone(
    "Spine2",
    mid,
    joint("spine01"),
    joint("neck01"),
    "spine01",
    "breast.L",
    "breast.R",
  );
  const neck = bone(
    "Neck",
    chest,
    joint("neck01"),
    joint("head"),
    "neck01",
    "neck02",
    "neck03",
  );
  bone("Head", neck, joint("head"), joint("head", "tail"), "head");
  for (const side of ["Left", "Right"]) {
    const tag = (k) => k + "." + side[0];
    const j = (k) => joint(tag(k));
    const shoulder = bone(
      side + "Shoulder",
      chest,
      j("clavicle"),
      j("upperarm01"),
      tag("clavicle"),
      tag("shoulder01"),
    );
    const arm = bone(
      side + "Arm",
      shoulder,
      j("upperarm01"),
      j("lowerarm01"),
      tag("upperarm01"),
      tag("upperarm02"),
    );
    const fore = bone(
      side + "ForeArm",
      arm,
      j("lowerarm01"),
      j("wrist"),
      tag("lowerarm01"),
      tag("lowerarm02"),
    );
    bone(side + "Hand", fore, j("wrist"), j("finger3-1"), tag("wrist"));
    const thigh = bone(
      side + "UpLeg",
      hips,
      j("upperleg01"),
      j("lowerleg01"),
      tag("upperleg01"),
      tag("upperleg02"),
    );
    const leg = bone(
      side + "Leg",
      thigh,
      j("lowerleg01"),
      j("foot"),
      tag("lowerleg01"),
      tag("lowerleg02"),
    );
    const foot = bone(side + "Foot", leg, j("foot"), j("toe1-1"), tag("foot"));
    bone(
      side + "ToeBase",
      foot,
      j("toe1-1"),
      joint(tag("toe1-2"), "tail"),
      tag("toe1-1"),
    );
  }
  const influences = points.map(() => new Map());
  for (const [key, entries] of Object.entries(weights)) {
    let parent = key;
    while (!mapping.has(parent)) parent = rig.bones[parent].parent;
    const id = mapping.get(parent);
    for (const [i, w] of entries)
      influences[i].set(id, (influences[i].get(id) || 0) + w);
  }
  // Soften surface detail under the uniform, retaining the joint landmarks.
  const neighbours = points.map(() => new Set());
  for (const face of faces)
    face.forEach(([i], k) => {
      const j = face[(k + 1) % face.length][0];
      neighbours[i].add(j);
      neighbours[j].add(i);
    });
  for (let pass = 0; pass < 6; pass++) {
    const old = points.map((v) => v.clone());
    points.forEach((p, i) => {
      if (!neighbours[i].size || p.y > 1.58 || p.y < 0.09) return;
      const avg = new Vector3();
      neighbours[i].forEach((j) => avg.add(old[j]));
      p.lerp(
        avg.divideScalar(neighbours[i].size),
        Math.abs(p.x) < 0.2 && p.y > 0.74 && p.y < 1.47 ? 0.52 : 0.13,
      );
    });
  }
  const wrist = joint("wrist.L"),
    axis = wrist.clone().sub(joint("lowerarm01.L")).normalize();
  const hem = joint("foot.L").y - 0.01;
  const retained = points.map(
    (p) =>
      p.y < 1.565 &&
      p.y > hem &&
      (Math.abs(p.x) < 0.32 ||
        new Vector3(Math.abs(p.x), p.y, p.z).sub(wrist).dot(axis) < 0.01),
  );
  const position = [],
    uv = [],
    index = [],
    skinIndex = [],
    skinWeight = [],
    normal = [];
  const normals = points.map(() => new Vector3());
  const ids = new Map(),
    originals = [];
  function add([i, t]) {
    const key = i + "/" + t;
    if (ids.has(key)) return ids.get(key);
    const id = ids.size;
    ids.set(key, id);
    originals.push(i);
    position.push(...xyz(points[i]));
    uv.push(...tex[t]);
    const pairs = [...influences[i]].sort((a, b) => b[1] - a[1]).slice(0, 4);
    const total = pairs.reduce((s, [, v]) => s + v, 0);
    if (!total) throw Error("No weights for " + i);
    while (pairs.length < 4) pairs.push([0, 0]);
    const values = pairs.map(([, w]) => round(w / total));
    values[0] = round(1 - values[1] - values[2] - values[3]);
    skinIndex.push(...pairs.map(([id]) => id));
    skinWeight.push(...values);
    return id;
  }
  for (const face of faces) {
    if (!face.every(([i]) => retained[i])) continue;
    for (let k = 2; k < face.length; k++) {
      const tri = [face[0], face[k - 1], face[k]];
      const [a, b, c] = tri.map(([i]) => points[i]);
      const n = b.clone().sub(a).cross(c.clone().sub(a));
      tri.forEach(([i]) => normals[i].add(n));
      index.push(...tri.map(add));
    }
  }
  for (const i of originals) normal.push(...xyz(normals[i].normalize()));
  writeFileSync(
    new URL("../assets/human/" + name + ".json", import.meta.url),
    JSON.stringify({
      bones,
      position,
      uv,
      normal,
      index,
      skinIndex,
      skinWeight,
    }),
  );
}
make("hero", 0, 0);
make("guard", 0.78, 0.44);
make("duelist", 0.08, 0, "female", 0.56);
make("phantom", 0.35, 0, "female", 0.92);
make("bruiser", 0.48, 0.94);
make("warden", 0.96, 0.28);
make("marshal", 0.13, 0.51);
