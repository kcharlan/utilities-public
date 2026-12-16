import { equipment } from "./equipment";
import { response, strikePhase } from "./reactions";
import { outpostRig, capturedPose } from "./outpost";
import { sculptGlove, alignGlove } from "./gloves";
import * as T from "three";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { mergeGeometries } from "three/addons/utils/BufferGeometryUtils.js";

// Each quadrant carries a different finish. Sharing the atlas keeps the
// fittings, cloth and exposed skin on each bone in one draw call.
const size = 512;
const atlas = document.createElement("canvas");
atlas.width = atlas.height = size * 2;
const brush = atlas.getContext("2d");
const pixels = brush.createImageData(atlas.width, atlas.height);
const finish = new Uint8Array(pixels.data.length);
const SKIN = 0,
  CLOTH = 1,
  METAL = 2,
  LEATHER = 3;
let seed = 243;
function grain() {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
  return seed / 4294967296;
}
for (let y = 0; y < atlas.height; y++) {
  for (let x = 0; x < atlas.width; x++) {
    const kind = (x >= size ? 1 : 0) + (y >= size ? 2 : 0);
    const offset = (y * atlas.width + x) * 4;
    const fiber = Math.sin((x + y) * 1.25) * Math.cos((x - y) * 0.64);
    const noise = grain() - 0.5;
    const patina =
      Math.sin(x * 0.032 + Math.sin(y * 0.048)) *
      Math.sin(0.073 * y + 0.65 * Math.sin(x * 0.093));
    const pores =
      Math.cos(x * 0.9 + Math.sin(y * 0.7) * 1.8) *
      Math.sin(y * 0.81 + 0.6 * Math.sin(x * 0.5));
    const value =
      kind === SKIN
        ? 250 + noise * 13
        : kind === CLOTH
          ? 227 + fiber * 38 + noise * 25
          : kind === METAL
            ? 220 + noise * 37 + Math.sin(y * 1.4) * 9 + patina * 19
            : 215 + noise * 42 + pores * 26 + patina * 16;
    pixels.data.fill(value, offset, offset + 3);
    pixels.data[offset + 3] = 255;
    finish[offset + 1] = [139, 205, 109, 149][kind] + noise * 32 + patina * 28;
    finish[offset + 2] = kind === METAL ? 160 + noise * 38 : 0;
    finish[offset + 3] = 255;
  }
}
brush.putImageData(pixels, 0, 0);
for (let i = 0; i < 780; i++) {
  const x = grain() * 488,
    y = size + 18 + grain() * 493;
  brush.strokeStyle = i % 3 ? "#191c2040" : "#ffffffad";
  brush.beginPath();
  brush.moveTo(x, y);
  brush.lineTo(x + grain() * 21, y - grain() * 16);
  brush.stroke();
}
const albedo = new T.CanvasTexture(atlas);
albedo.anisotropy = 4;
albedo.colorSpace = T.SRGBColorSpace;
const properties = new T.DataTexture(finish, atlas.width, atlas.height);
properties.flipY = true;
properties.generateMipmaps = true;
properties.minFilter = T.LinearMipMapLinearFilter;
properties.magFilter = T.LinearFilter;
properties.needsUpdate = true;
const shell = new T.MeshStandardMaterial({
  vertexColors: true,
  map: albedo,
  bumpMap: albedo,
  bumpScale: 0.00044,
  roughnessMap: properties,
  metalnessMap: properties,
  metalness: 1,
});
const luminous = new T.MeshBasicMaterial({ vertexColors: true });
const castings = new Map();
const V = (x, y, z) => new T.Vector3(x, y, z);
const { sin, cos, PI } = Math;
const mix = T.MathUtils.lerp,
  ease = T.MathUtils.smoothstep;

function pivot(p, x = 0, y = 0, z = 0) {
  const a = new T.Group();
  a.position.set(x, y, z);
  p.add(a);
  return a;
}

// Bake all rigid fittings on a bone into one shell and one optional light strip.
// Reuse that geometry when the player restarts or switches arenas.
function casting(parent, name, build, finishFor) {
  if (!castings.has(name)) {
    const parts = [[], []];
    function fit(g, c, x, y, z, tilt = 0, glow = false) {
      if (g.index) g = g.toNonIndexed();
      g.deleteAttribute("uv");
      g.rotateZ(tilt).translate(x, y, z);
      if (!glow) {
        const pos = g.attributes.position,
          uv = [];
        const kind = finishFor(c);
        // Project each triangle along its dominant normal. Keep all three
        // vertices inside one atlas cell, even at the cuffs and boot soles.
        const n = g.attributes.normal;
        g.computeBoundingBox();
        const center = g.boundingBox.getCenter(V());
        const span = g.boundingBox.getSize(V());
        const scale = 0.476 / Math.max(0.29, span.x, span.y, span.z);
        for (let i = 0; i < pos.count; i += 3) {
          const strength = (key) =>
            Math.abs(n[key](i) + n[key](i + 1) + n[key](i + 2));
          const nx = strength("getX"),
            ny = strength("getY"),
            nz = strength("getZ");
          for (let j = i; j < i + 3; j++) {
            const x = pos.getX(j) - center.x,
              y = pos.getY(j) - center.y,
              z = pos.getZ(j) - center.z;
            uv.push(
              (kind % 2) * 0.5 + 0.25 + scale * (nx > nz && nx > ny ? z : x),
              (kind < 2 ? 0.75 : 0.25) + scale * (ny > nx && ny > nz ? z : y),
            );
          }
        }
        g.setAttribute("uv", new T.Float32BufferAttribute(uv, 2));
      }
      const color = new T.Color(c);
      const attr = new T.Float32BufferAttribute(
        new Float32Array(g.attributes.position.count * 3),
        3,
      );
      const normal = g.attributes.normal;
      for (let i = 0; i < attr.count; i++) {
        const shade = glow ? 1 : 0.9 + normal.getY(i) * 0.16;
        const skin = !glow && finishFor(c) === SKIN;
        const warmth = skin ? 0.11 * (1 - normal.getY(i)) : 0;
        attr.setXYZ(
          i,
          color.r * shade,
          color.g * shade * (1 - warmth),
          color.b * shade * (1 - warmth),
        );
      }
      g.setAttribute("color", attr);
      parts[+glow].push(g);
    }
    const plate = (c, x, y, z, w, h, d, r = 0, glow = false) =>
      fit(new RoundedBoxGeometry(w, h, d, 1, 0.035), c, x, y, z, r, glow);
    const disc = (c, x, y, z, r, d, glow = false) =>
      fit(
        new T.CylinderGeometry(r, r, d, 12).rotateX(PI / 2),
        c,
        x,
        y,
        z,
        0,
        glow,
      );
    // Horizontal rings ordered from bottom to top. X is forward.
    function loft(c, rows, glow = false, sculpt) {
      const points = [];
      const n = 24;
      for (const [y, w, d, x = 0] of rows) {
        for (let i = 0; i < n; i++) {
          const angle = (i * 2 * PI) / n;
          const u = cos(angle),
            v = sin(angle);
          const [r, dy] = sculpt ? sculpt(y, u, v) : [1, 0];
          points.push(x + w * u * r, y + dy, d * v * r);
        }
      }
      const indices = [],
        end = (rows.length - 1) * n;
      for (let i = 0; i < n; i++) {
        const j = (i + 1) % n;
        for (let k = 0; k < end; k += n)
          indices.push(k + i, k + i + n, k + j, k + j, k + i + n, k + j + n);
        if (i > 0 && j > 0) indices.push(0, i, j, end, end + j, end + i);
      }
      const g = new T.BufferGeometry();
      g.setAttribute("position", new T.Float32BufferAttribute(points, 3));
      g.setIndex(indices);
      g.computeVertexNormals();
      fit(g, c, 0, 0, 0, 0, glow);
    }
    function oval(c, x, y, z, a, b, d, r = 0, yaw = 0) {
      fit(
        new T.SphereGeometry(1, 16, 10).scale(a, b, d).rotateY(yaw),
        c,
        x,
        y,
        z,
        r,
      );
    }
    // Tapered swept shapes for hair, folds, brows and seams.
    function sweep(c, path, radius, tip = 0.05) {
      const curve = new T.CatmullRomCurve3(path.map((point) => V(...point)));
      const g = new T.TubeGeometry(curve, 9, radius, 8);
      const pos = g.attributes.position;
      for (let i = 0; i <= 9; i++) {
        const center = curve.getPointAt(i / 9);
        const scale = mix(1, tip, (i / 9) ** 2);
        for (let j = 0; j <= 8; j++) {
          const index = i * 9 + j;
          const v = new T.Vector3()
            .fromBufferAttribute(pos, index)
            .lerp(center, 1 - scale);
          pos.setXYZ(index, v.x, v.y, v.z);
        }
      }
      g.computeVertexNormals();
      fit(g, c, 0, 0, 0);
    }
    build(plate, loft, disc, oval, sweep, fit);
    castings.set(
      name,
      parts.map((p) => (p.length ? mergeGeometries(p) : null)),
    );
  }
  castings.get(name).forEach((g, i) => {
    if (!g) return;
    const m = new T.Mesh(g, i ? luminous : shell);
    m.name = name + (i ? "-lights" : "");
    m.castShadow = !i;
    parent.add(m);
  });
}

const down = V(0, -1, 0);
// Joint pole lies in the gameplay plane, so the knee points forward and the
// elbow folds down even as the hands cross the body to block.
function solve(upper, lower, a, b, len, pole, bend, weight = 0) {
  const d = b.clone().sub(a);
  const h = Math.sqrt(Math.max(0, len * len - d.lengthSq() / 4));
  const joint = a
    .clone()
    .lerp(b, 0.5)
    .addScaledVector(V(-d.y, d.x, 0).normalize(), pole * h);
  if (bend && weight > 0 && h > 0) {
    // Project the captured elbow/knee direction into the joint plane.
    const axis = d.normalize();
    bend.addScaledVector(axis, -bend.dot(axis));
    if (bend.lengthSq() > 0.0001) {
      const center = a.clone().lerp(b, 0.5);
      joint
        .sub(center)
        .lerp(bend.setLength(h), weight)
        .setLength(h)
        .add(center);
    }
  }
  function orient(bone, from, to) {
    const v = to.clone().sub(from);
    bone.position.copy(from);
    bone.scale.y = v.length() / len;
    bone.quaternion.setFromUnitVectors(down, v.normalize());
  }
  orient(upper, a, joint);
  orient(lower, joint, b);
}

// Plate, trim, light, cloth, skin.
const uniforms = {
  duelist: [0xc5fff0, 0x20dfca, 0x9ffffa, 0x096868, 0xd3a082],
  bruiser: [0xe98827, 0x763518, 0xffd448, 0x3a342f, 0x634034],
  phantom: [0xa576fb, 0x672fb7, 0xeeaaff, 0x201935, 0x634432],
  warden: [0xfff8e6, 0xe2a037, 0xffec85, 0xd7dedf, 0xcf947f],
  marshal: [0xe3ac57, 0x8d1c30, 0xff7339, 0x362335, 0xd69673],
  guard: [0xba3340, 0x57202d, 0xff7339, 0x322836, 0x5c4030],
  lead: [0xf4ebd3, 0xff5516, 0x73faff, 0x263954, 0xe7a173],
};
export function fighter(scene, enemy, boss, style) {
  const id = !enemy
    ? "lead"
    : Object.hasOwn(uniforms, style)
      ? style
      : boss
        ? "marshal"
        : "guard";
  const duelist = id === "duelist",
    bruiser = id === "bruiser",
    phantom = id === "phantom",
    warden = id === "warden";
  const [armor, paint, light, graphite, skin] = uniforms[id];
  const rubber = 0x131825,
    alloy = warden ? paint : 0x8994a3;
  const width = bruiser
    ? 1.26
    : warden
      ? 1.13
      : duelist
        ? 0.82
        : phantom
          ? 0.9
          : 1;
  const root = pivot(scene),
    rig = pivot(root),
    body = pivot(rig),
    head = pivot(body, 0.064, 0.746);
  head.name = enemy ? "opponent-head" : "player-head";
  root.scale.x = enemy ? -1 : 1;
  rig.scale.setScalar(
    warden
      ? 1.12
      : bruiser
        ? 1.075
        : duelist
          ? 0.964
          : phantom
            ? 0.99
            : boss
              ? 1.09
              : 1,
  );
  body.scale.set(width, 1, width);
  head.scale.setScalar(
    (bruiser ? 1.08 : warden ? 1.04 : duelist ? 0.95 : 1) / width,
  );
  head.scale.y = bruiser ? 1.035 : duelist ? 0.96 : 1;
  const finishFor = (c) =>
    c === skin
      ? SKIN
      : c === armor || c === alloy
        ? METAL
        : c === graphite || c === paint
          ? CLOTH
          : LEATHER;
  const mount = (p, name, build) =>
    casting(p, id + "-" + name, build, finishFor);
  mount(body, "torso", (plate, loft, disc, oval, sweep) => {
    // Keep the neck core inside the moving scan, even during guard poses.
    const neckWidth = (duelist || phantom ? 0.62 : 0.72) / width;
    loft(graphite, [
      [0.536, 0.094, 0.09, 0.014],
      [0.649, 0.084, 0.082, 0.029],
      [0.703, 0.074 * neckWidth, 0.074 * neckWidth, 0.051],
      [0.757, 0.048 * neckWidth, 0.047 * neckWidth, 0.064],
    ]);
    // Padded side panels under the shoulder straps and high collar.
    loft(graphite, [
      [0.065, 0.136, 0.157],
      [0.195, 0.143, 0.184],
      [0.358, 0.16, 0.212],
      [0.475, 0.172, 0.229],
      [0.542, 0.149, 0.207],
      [0.594, 0.118, 0.158],
    ]);
    for (const s of [-1, 1]) {
      // Padded ribs and webbing taper toward the belt.
      for (let k = 0; k < 5; k++) {
        const x = -0.084 + 0.009 * k,
          y = 0.134 + k * 0.054,
          z = 0.173 + 0.009 * k;
        plate(rubber, x, y, s * z, 0.116, 0.05, 0.04, -0.17);
        plate(
          graphite,
          x,
          y + 0.006,
          s * (z + 0.016),
          0.101,
          0.034,
          0.023,
          -0.17,
        );
        plate(
          alloy,
          x - 0.033,
          y + 0.012,
          s * (z + 0.026),
          0.01,
          0.011,
          0.006,
          -0.17,
        );
      }
      sweep(
        0x292834,
        [
          [-0.124, 0.12, s * 0.123],
          [-0.122, 0.27, s * 0.164],
          [-0.103, 0.398, s * 0.194],
          [-0.08, 0.538, s * 0.193],
        ],
        0.015,
        1,
      );
      plate(graphite, 0, 0.283, s * 0.169, 0.165, 0.26, 0.05, -0.13);
      for (let k = 0; k < 4; k++) {
        plate(
          rubber,
          -0.018 + 0.009 * k,
          0.184 + k * 0.062,
          s * (0.165 + 0.007 * k),
          0.145,
          0.054,
          0.036,
          -0.13,
        );
        plate(
          alloy,
          0.025 + 0.009 * k,
          0.178 + k * 0.062,
          s * (0.184 + 0.007 * k),
          0.018,
          0.037,
          0.009,
          -0.13,
        );
      }
      plate(armor, 0.135, 0.386, s * 0.139, 0.071, 0.19, 0.045, -0.19);
    }
    for (const s of [-1, 1]) {
      sweep(
        rubber,
        [
          [0.083, 0.59, s * 0.118],
          [0.178, 0.49, s * 0.144],
          [0.158, 0.33, s * 0.098],
          [0.112, 0.238, s * 0.064],
        ],
        0.032,
        0.81,
      );
      plate(armor, 0.19, 0.446, s * 0.13, 0.026, 0.094, 0.062, 0.04);
      plate(light, 0.205, 0.453, s * 0.13, 0.009, 0.02, 0.045, 0, true);
      sweep(
        armor,
        [
          [-0.094, 0.47, s * 0.18],
          [-0.044, 0.38, s * 0.2],
          [0.055, 0.29, s * 0.186],
          [0.123, 0.27, s * 0.094],
        ],
        0.007,
        0.42,
      );
    }
    loft(rubber, [
      [-0.022, 0.175, 0.223],
      [0.061, 0.166, 0.21],
    ]);
    plate(armor, 0.17, 0.018, 0, 0.038, 0.076, 0.119);
    for (const s of [-1, 1]) {
      plate(0x352829, -0.038, 0.004, s * 0.211, 0.118, 0.128, 0.051, 0.15);
      plate(0x654136, -0.032, 0.035, s * 0.236, 0.126, 0.066, 0.021, 0.15);
      disc(rubber, -0.03, 0.029, s * 0.25, 0.016, 0.009);
      disc(alloy, -0.03, 0.029, s * 0.257, 0.01, 0.008);
      for (let i = 0; i < 8; i++)
        plate(
          0xb79474,
          -0.081 + i * 0.013,
          0.01 + i * 0.002,
          s * 0.247,
          0.007,
          0.0015,
          0.001,
          0.15,
        );
    }
    for (const side of [-1, 1]) {
      for (let i = 0; i < 4; i++) {
        plate(
          rubber,
          -0.126 + 0.039 * i,
          0.023,
          side * 0.189,
          0.035,
          0.084,
          0.036,
        );
        plate(
          alloy,
          -0.126 + 0.039 * i,
          0.038,
          side * 0.208,
          0.012,
          0.009,
          0.004,
        );
      }
    }
    // A raised nape hides the scan crop. The front dips clear of the chin.
    const rim = duelist ? 0.701 : phantom ? 0.702 : 0.719;
    const opening = (duelist ? 0.083 : bruiser ? 0.105 : 0.095) / width;
    const neckline = (y, u) => [
      1,
      -0.016 * u * T.MathUtils.smoothstep(y, 0.62, rim),
    ];
    loft(
      rubber,
      [
        [0.572, 0.111, 0.132],
        [rim - 0.034, opening * 1.12, opening * 1.15, 0.029],
        [rim - 0.006, opening, opening, 0.036],
        [rim, opening * 0.96, opening * 0.96, 0.037],
        [rim + 0.002, opening * 0.85, opening * 0.85, 0.039],
      ],
      false,
      neckline,
    );
    loft(
      paint,
      [
        [rim - 0.023, opening * 1.09, opening * 1.12, 0.031],
        [rim - 0.016, opening * 1.06, opening * 1.08, 0.033],
      ],
      false,
      neckline,
    );
    if (id === "guard")
      loft(0x2b1c28, [
        [0.58, 0.134, 0.14],
        [0.641, 0.113, 0.12, 0.014],
        [0.684, 0.102, 0.099, 0.025],
      ]);
    if (bruiser) {
      loft(rubber, [
        [0.535, 0.147, 0.162],
        [0.605, 0.151, 0.159],
        [0.662, 0.113, 0.112, 0.018],
      ]);
      loft(armor, [
        [0.603, 0.155, 0.161],
        [0.618, 0.146, 0.151, 0.006],
      ]);
      for (let i = 0; i < 3; i++)
        sweep(
          armor,
          [
            [-0.048, 0.569, 0.194],
            [-0.14, 0.436, 0.148],
            [-0.145, 0.31, 0.061],
            [-0.101, 0.138, -0.123],
          ],
          0.016 - i * 0.002,
          0.84,
        );
    } else if (!enemy) {
      // Asymmetric wrapped folds follow the same neckline as the undersuit.
      for (let i = 0; i < 4; i++) {
        const y = 0.538 + i * 0.031,
          radius = 0.162 - i * 0.009;
        loft(
          [0x9b2c18, 0xbf3719, 0xe5471b, 0xff6025][i],
          [
            [y, radius - 0.021, radius + 0.004],
            [y + 0.016, radius + 0.003, radius + 0.028],
            [y + 0.029, radius + 0.005, radius + 0.029],
            [y + 0.046, radius - 0.004, radius + 0.018],
            [y + 0.063, radius - 0.019, radius + 0.001],
          ],
          false,
          (_, u, v) => [
            1 + 0.021 * Math.sin(6 * u + 4 * v + i),
            0.018 * u * (i % 2 ? 1 : -1) + 0.009 * v,
          ],
        );
      }
      oval(0xcd3914, -0.141, 0.62, 0.04, 0.062, 0.051, 0.068, 0.38);
    } else {
      loft(paint, [
        [0.532, 0.146, 0.191],
        [0.586, 0.14, 0.172],
        [phantom ? 0.665 : warden ? 0.657 : boss ? 0.67 : 0.625, 0.131, 0.151],
      ]);
      if (warden || id === "marshal")
        for (let i = 0; i < 3; i++)
          plate(
            armor,
            0.02,
            0.605 + i * 0.026,
            0.153,
            0.088,
            0.012,
            0.007,
            0.28,
          );
    }
  });
  const mantle = warden ? pivot(body) : null;
  const flare = warden ? pivot(mantle) : null;
  if (warden) {
    mount(mantle, "mantle", (plate, loft, disc, oval, sweep) => {
      for (const s of [-1, 1]) {
        sweep(
          paint,
          [
            [-0.093, 0.635, s * 0.134],
            [-0.191, 0.498, s * 0.19],
            [-0.211, 0.286, s * 0.165],
            [-0.286, -0.127, s * 0.211],
            [-0.32, -0.286, s * 0.234],
          ],
          0.055,
          0.29,
        );
        oval(armor, -0.194, 0.201, s * 0.121, 0.065, 0.412, 0.101, -0.178);
        plate(paint, -0.16, 0.47, s * 0.218, 0.06, 0.177, 0.026, -0.47);
      }
    });
    mount(flare, "radiance", (plate, loft) => {
      for (const s of [-1, 1])
        for (let j = 0; j < 4; j++) {
          plate(
            light,
            -0.227 - 0.044 * j,
            0.482 - 0.073 * j,
            s * 0.201,
            0.262,
            0.022,
            0.017,
            -0.81 + 0.18 * j,
            true,
          );
        }
      loft(
        light,
        [
          [0.066, 0.174, 0.216],
          [0.094, 0.17, 0.214],
        ],
        true,
      );
    });
  }
  const ribbons = [];
  if (!enemy)
    for (let row = 0; row < 2; row++) {
      const geometry = new T.PlaneGeometry(1, 1, 28, 3);
      const material = new T.MeshStandardMaterial({
        side: T.DoubleSide,
        vertexColors: true,
      });
      const colors = [];
      for (let i = 0; i < 4; i++)
        for (let j = 0; j <= 28; j++) {
          const color = new T.Color(
            j === 24 ? 0xffb042 : row ? 0xc53212 : paint,
          );
          colors.push(...color.multiplyScalar(i === 2 ? 0.7 : 1).toArray());
        }
      geometry.setAttribute("color", new T.Float32BufferAttribute(colors, 3));
      const cloth = new T.Mesh(geometry, material);
      cloth.userData.disposeOnExit = true;
      cloth.frustumCulled = false;
      body.add(cloth);
      ribbons.push({ geometry, row });
    }

  const sides = [-1, 1].map((s) => {
    const arm = pivot(rig),
      bracer = pivot(rig),
      fist = pivot(rig);
    const thigh = pivot(rig),
      shin = pivot(rig),
      boot = pivot(rig);
    for (const bone of [arm, bracer, thigh, shin])
      bone.scale.set(width, 1, width);
    // Leave clearance for the calf cloth under the greave.
    shin.scale.x = shin.scale.z = Math.max(0.96, width);
    fist.scale.setScalar(width);
    boot.scale.set(width, 1, width);
    const fittings = (part) => (plate, loft, disc, oval, sweep, fit) =>
      equipment(fit, plate, loft, disc, sweep, s, uniforms[id], alloy)[part]();
    mount(arm, "arm" + s, (plate, loft, disc, oval, sweep, fit) => {
      if (bruiser) {
        oval(armor, 0, -0.048, 0, 0.123, 0.155, 0.124);
        disc(rubber, 0, -0.044, s * 0.119, 0.058, 0.024);
        disc(alloy, 0, -0.044, s * 0.132, 0.046, 0.009);
        disc(light, 0, -0.044, s * 0.138, 0.019, 0.007, true);
        for (let i = 0; i < 3; i++)
          loft(i === 1 ? armor : rubber, [
            [-0.185 + i * 0.025, 0.105, 0.099],
            [-0.168 + i * 0.025, 0.106, 0.101],
          ]);
        return;
      }
      loft(
        graphite,
        [
          [-0.146, 0.097, 0.099],
          [-0.129, 0.114, 0.113],
          [-0.11, 0.119, 0.112],
          [-0.096, 0.116, 0.116],
          [-0.065, 0.129, 0.125],
          [-0.015, 0.132, 0.127],
          [0.037, 0.12, 0.112],
          [0.082, 0.09, 0.091],
          [0.104, 0.041, 0.044],
          [0.108, 0.012, 0.015],
        ],
        false,
        (y, u, v) => [1, y < -0.09 ? 0.013 * u - 0.009 * v * s : 0],
      );
      loft(
        paint,
        [
          [-0.153, 0.112, 0.106],
          [-0.142, 0.12, 0.111],
          [-0.132, 0.118, 0.113],
        ],
        false,
        (y, u, v) => [1, 0.013 * u - 0.009 * v * s],
      );
      for (const edge of [-1, 1]) {
        disc(alloy, 0.086 * edge, -0.033, s * 0.109, 0.011, 0.018);
        disc(rubber, 0.086 * edge, -0.033, s * 0.121, 0.005, 0.008);
      }
      if (phantom || duelist) {
        fittings("shoulder")(plate, loft, disc, oval, sweep, fit);
      } else if (s === 1 || boss || warden) {
        loft(
          armor,
          [
            [-0.082, 0.12, 0.12],
            [-0.075, 0.126, 0.127],
            [-0.066, 0.128, 0.128],
            [-0.051, 0.13, 0.128],
            [-0.013, 0.135, 0.131],
            [0.034, 0.131, 0.127],
            [0.073, 0.112, 0.108],
            [0.103, 0.074, 0.078],
            [0.117, 0.041, 0.044],
            [0.121, 0.013, 0.014],
          ],
          false,
          (y, u, v) => [1, y < 0 ? 0.017 * u - 0.022 * v * s : -0.013 * v * s],
        );
        fittings("shoulder")(plate, loft, disc, oval, sweep, fit);
        if (warden)
          loft(paint, [
            [-0.099, 0.122, 0.126],
            [-0.067, 0.132, 0.13],
          ]);
        if (boss || warden)
          loft(armor, [
            [-0.134, 0.115, 0.112],
            [-0.092, 0.124, 0.12],
            [-0.074, 0.115, 0.111],
          ]);
      }
    });
    mount(bracer, "forearm" + s, fittings("wrist"));
    mount(fist, "glove" + s, (_plate, _loft, _disc, _oval, _sweep, fit) =>
      sculptGlove(fit, s, armor, paint, graphite),
    );
    mount(shin, "shin" + s, (...args) => {
      const [plate, loft] = args;
      fittings("leg")(...args);
      loft(rubber, [
        [-0.513, 0.073, 0.074],
        [-0.439, 0.081, 0.079],
        [-0.415, 0.076, 0.073],
        [-0.393, 0.082, 0.079],
        [-0.371, 0.075, 0.073],
        [-0.335, 0.077, 0.077, -0.005],
        [-0.267, 0.099, 0.091, -0.015],
        [-0.199, 0.114, 0.103, -0.021],
        [-0.168, 0.118, 0.106, -0.022],
      ]);
      // Curved patella guard and articulated greave.
      loft(rubber, [
        [-0.095, 0.031, 0.055, 0.067],
        [-0.059, 0.059, 0.094, 0.048],
        [0.014, 0.076, 0.1, 0.041],
        [0.079, 0.036, 0.069, 0.058],
      ]);
      loft(armor, [
        [-0.082, 0.014, 0.041, 0.092],
        [-0.044, 0.036, 0.084, 0.082],
        [0.016, 0.047, 0.092, 0.081],
        [0.054, 0.042, 0.08, 0.076],
        [0.077, 0.014, 0.051, 0.079],
      ]);
      loft(armor, [
        [-0.396, 0.015, 0.038, 0.072],
        [-0.331, 0.032, 0.063, 0.06],
        [-0.211, 0.048, 0.088, 0.055],
        [-0.155, 0.047, 0.093, 0.058],
        [-0.131, 0.026, 0.062, 0.069],
      ]);
      for (let i = 0; i < 2; i++)
        loft(i ? paint : alloy, [
          [
            -0.448 + i * 0.243,
            0.087 + i * 0.033,
            0.086 + i * 0.025,
            -0.021 * i,
          ],
          [
            -0.427 + i * 0.243,
            0.086 + i * 0.036,
            0.084 + i * 0.026,
            -0.021 * i,
          ],
        ]);
    });
    mount(boot, "boot", (...args) => {
      const [, loft] = args;
      fittings("boot")(...args);
      loft(
        0x0b1017,
        [
          [-0.13, 0.147, 0.082, 0.051],
          [-0.124, 0.158, 0.09, 0.054],
          [-0.098, 0.166, 0.093, 0.057],
          [-0.089, 0.162, 0.091, 0.057],
        ],
        false,
        (y, u) => [1, 0.018 * Math.max(0, u) ** 6],
      );
      loft(rubber, [
        [-0.095, 0.16, 0.089, 0.056],
        [-0.07, 0.163, 0.09, 0.057],
        [-0.043, 0.149, 0.086, 0.049],
        [-0.027, 0.126, 0.082, 0.029],
        [-0.012, 0.107, 0.078, 0.012],
        [0.023, 0.091, 0.074, -0.001],
        [0.062, 0.083, 0.078, -0.005],
        [0.089, 0.084, 0.081, -0.005],
      ]);
    });
    return { s, arm, bracer, fist, thigh, shin, boot };
  });

  const skinPose = outpostRig(rig, body, head, sides, id, uniforms[id]);
  const shade = new T.Mesh(
    new T.PlaneGeometry(2.2, 0.97),
    new T.ShaderMaterial({
      transparent: true,
      depthWrite: false,
      uniforms: { strength: { value: 1 } },
      vertexShader:
        "varying vec2 v;void main(){v=uv;gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}",
      fragmentShader:
        "varying vec2 v;uniform float strength;void main(){gl_FragColor=vec4(.005,.01,.021,strength*(1.-smoothstep(.05,.5,length(v-.5))));}",
    }),
  );
  shade.rotation.x = -PI / 2;
  shade.userData.disposeOnExit = true;
  root.add(shade);
  for (const side of sides) {
    const contact = shade.clone();
    contact.geometry = new T.PlaneGeometry(0.61 * width, 0.32 * width);
    contact.material = shade.material.clone();
    side.contact = contact;
    side.boot.name = side.s === 1 ? "lead-boot" : "rear-boot";
    side.fist.name = side.s === 1 ? "lead-glove" : "rear-glove";
    root.add(contact);
  }

  let stride = 0,
    previousX,
    previousT,
    walk = 0,
    guard = 0;
  return (f, t, separation = Infinity, opponent) => {
    const dt = Math.max(0, t - (previousT ?? t));
    const dx = (f.x - (previousX ?? f.x)) * (enemy ? -1 : 1);
    previousT = t;
    previousX = f.x;
    if (f.walk) stride += dx * 5.55;
    walk = mix(walk, Math.abs(f.walk), 1 - Math.exp(-dt * 20));
    const reaction = response(f, t, opponent);
    const brace = f.reaction?.blocked
      ? 1 - ease(t - f.reaction.t, 0.06, 0.18)
      : 0;
    guard = Math.max(brace, mix(guard, +f.guard, 1 - Math.exp(-dt * 32)));
    const fall = f.hp <= 0 ? ease(f.deadTime ?? 0, 0, 0.52) : 0;
    const leap = ease(f.y, 0, 0.75);
    const hurt = reaction.hurt * (1 - fall);
    const wind = ease(f.wind, 0, 0.13);
    const exhausted = 1 - ease(f.hp / f.max, 0.05, 0.46);
    const parry = reaction.parry;
    const shift = sin(3.1 * t + (enemy ? 2 : 0)) * (1 - guard) * (1 - walk);
    const travel = walk * (1 - leap);
    const u = strikePhase(f, t);
    // Keep both limbs at impact after a trade clears both combat actions.
    if (!f.action && f.contact?.trade && u > 0)
      f = { ...f, action: f.contact.move, time: (1 - u) * f.duration };
    if (f.contact && u > 0) separation = f.contact.distance;
    // The fist continues upward after contact. The sweep passes through the
    // gameplay plane at 45%, then retracts before the supporting leg rises.
    const rise =
      f.action === "uppercut"
        ? ease(u, 0.18, 0.49) * (1 - ease(u, 0.56, 0.96))
        : 0;
    const dip = f.action === "uppercut" ? sin(PI * ease(u, 0, 0.4)) : 0;
    const low =
      f.action === "sweep" ? ease(u, 0, 0.32) * (1 - ease(u, 0.65, 1)) : 0;
    const arc =
      f.action === "sweep"
        ? ease(u, 0.17, 0.45) * (1 - ease(u, 0.54, 0.93))
        : 0;
    const extend = ease(u, 0.17, 0.445) * (1 - ease(u, 0.54, 0.96));
    const punch = f.action === "jab" ? extend : 0;
    const room = ease(separation, 0.74, 1.4);
    const reachWeight = 0.12 + 0.88 * room;
    const incoming = opponent ? strikePhase(opponent, t) : 0;
    const pocket = (1 - room) * (1 - guard) * (1 - fall);
    const meet =
      ease(incoming, 0.12, 0.42) *
      (1 - ease(incoming, 0.54, 0.94)) *
      (1 - guard);
    const kicking = f.action === "kick" && u > 0;
    const kick = kicking ? extend : 0;
    const chamber = kicking ? ease(u, 0, 0.23) * (1 - ease(u, 0.72, 1)) : 0;
    const load = wind + 0.64 * sin(PI * ease(u, 0, 0.34));
    const breath =
      sin((enemy ? 3.8 : 4.2) * t + (enemy ? 2 : 0)) *
      (0.013 + 0.01 * exhausted);
    const mocap = capturedPose(f, t, u, enemy);
    const influence =
      (1 - fall) *
      (1 - guard) *
      (1 - hurt) *
      (1 - low) *
      (1 - rise) *
      (1 - parry) *
      (1 - leap) *
      (1 - wind);
    const hipY = mix(
      0.982 -
        reaction.sink -
        0.38 * low -
        0.12 * dip +
        0.044 * rise -
        (phantom ? 0.062 : 0) -
        0.043 * exhausted +
        breath -
        0.038 * travel * sin(stride) ** 2 -
        0.107 * guard -
        0.083 * load -
        0.063 * punch +
        0.09 * chamber,
      0.19 + 0.042 * sin(fall * PI * 3),
      fall,
    );
    const hipX = mix(
      0.035 * shift +
        0.211 * rise * reachWeight +
        0.155 * arc +
        0.169 * punch * reachWeight -
        0.093 * load -
        0.054 * guard -
        0.083 * hurt -
        0.045 * reaction.brace +
        (0.061 + 0.148 * room) * kick,
      -0.25,
      fall,
    );
    root.position.set(f.x + reaction.offset, f.y, 0);
    shade.position.y = 0.008 - f.y;
    shade.material.uniforms.strength.value = 0.79 - 0.45 * leap;
    body.position.set(hipX, hipY, 0);
    body.rotation.set(
      0,
      (0.26 +
        reaction.turn +
        0.49 * rise -
        0.82 * arc +
        0.065 * shift -
        0.111 * travel * sin(stride) +
        0.33 * punch -
        0.35 * load -
        0.16 * guard) *
        (1 - fall),
      mix(
        -0.121 +
          0.377 * low -
          0.139 * dip -
          0.063 * rise -
          0.055 * exhausted +
          0.86 * breath -
          0.223 * punch * reachWeight +
          0.435 * kick +
          reaction.pitch -
          0.064 * guard,
        1.63,
        fall,
      ),
      "ZXY",
    );
    head.rotation.y =
      -body.rotation.y - 0.53 + 0.027 * shift - 0.78 * reaction.turn;
    head.rotation.z =
      -0.043 -
      0.075 * exhausted -
      0.13 * guard +
      reaction.nod -
      0.235 * kick +
      0.186 * punch +
      0.23 * fall;
    if (flare) {
      mantle.scale.x = 1 - 0.57 * fall;
      flare.visible = f.phase === 2 && f.hp > 0;
      flare.scale.x = 1 + 0.13 * sin(t * 9);
    }
    head.position.y = 0.746 + breath * 0.43 - 0.023 * guard;
    body.rotation.z -= influence * 0.46 * mocap.neck.x * (1 - 0.9 * pocket);
    body.rotation.y +=
      influence * 0.38 * (mocap.rightShoulder.x - mocap.leftShoulder.x);
    head.rotation.y += 0.16;
    head.rotation.z -= 0.06;
    for (const { geometry, row } of ribbons) {
      const pos = geometry.attributes.position;
      const angle = mix(
        0.4 - 0.34 * walk - 0.24 * leap - 0.21 * kick + 0.23 * row,
        -1.54,
        fall,
      );
      for (let i = 0; i <= 28; i++) {
        const u = i / 28,
          phase = t * 6 - u * 6 + row;
        for (let j = 0; j <= 3; j++) {
          const w =
            (0.5 - j / 3) *
            (0.128 - 0.061 * u) *
            (0.31 + 0.69 * ease(u, 0, 0.14));
          const length = u * (0.81 - 0.16 * row + w * 0.7);
          pos.setXYZ(
            j * 29 + i,
            -0.15 - length * cos(angle) + w * sin(angle),
            0.62 -
              length * sin(angle) +
              w * cos(angle) +
              u * (1 - fall) * (0.083 * sin(phase) + 0.027 * sin(phase * 2)),
            0.03 -
              0.075 * row +
              u * (0.11 + 0.056 * cos(phase)) +
              0.016 * cos(j * 2 + phase),
          );
        }
      }
      pos.needsUpdate = true;
      geometry.computeVertexNormals();
    }

    for (const { s, arm, bracer, fist, thigh, shin, boot, contact } of sides) {
      const front = s === 1;
      const jab =
        front && f.action === "jab"
          ? ease(u, 0.155, 0.45) * (1 - ease(u, 0.47, 0.87))
          : 0;
      const lift =
        front && f.action === "uppercut"
          ? ease(u, 0.21, 0.45) * (1 - ease(u, 0.57, 0.93))
          : 0;
      const catchHand = front ? reaction.parry : 0;
      const shoulder = V(0.013, 0.501 + 0.059 * jab, s * 0.25 * width)
        .applyQuaternion(body.quaternion)
        .add(body.position);
      const hand = V(
        mix(
          0.462 +
            0.025 * shift +
            s * 0.137 -
            0.065 * sin(stride) * travel * s -
            0.215 * load -
            0.213 * kick -
            0.118 * hurt,
          0.337 + 0.052 * s - 0.066 * reaction.brace + 0.168 * catchHand,
          guard,
        ),
        mix(
          hipY +
            0.54 -
            0.046 * exhausted +
            0.036 * shift +
            0.038 * s -
            0.127 * load -
            0.133 * hurt -
            0.12 * kick * s,
          hipY +
            0.695 +
            0.034 * s +
            0.053 * catchHand -
            (front ? 0.33 * reaction.low : 0),
          guard,
        ),
        s * (0.276 - 0.137 * guard) - 0.106 * catchHand,
      );
      if (front) {
        hand.lerp(V(0.39, hipY + 0.294, 0.304), low);
      } else {
        hand.lerp(V(-0.547, 0.243, -0.314), low);
      }
      const side = front ? "right" : "left";
      const wrist = mocap[side + "Wrist"].clone().sub(mocap[side + "Shoulder"]);
      wrist.multiplyScalar(1.18).add(shoulder);
      wrist.y += 0.14;
      wrist.z += s * 0.04;
      hand.lerp(wrist, influence * 0.42);
      // Keep the receiving forearm near the ribs when fighting in the pocket.
      hand.x -= (front ? 0.18 : 0.07) * pocket;
      if (front && !f.time)
        hand.lerp(V(hipX + 0.295, hipY + 0.37, 0.365), meet * 0.88);
      // Aim the wrist behind the knuckles, leaving elbow room at close range.
      if (front && (jab || dip || lift)) {
        const blocked = f.contact?.blocked ?? opponent?.guard;
        const reach = Math.max(
          shoulder.x + 0.09,
          (separation - (blocked ? 0.46 : 0.32)) / rig.scale.x,
        );
        const recoil = blocked ? ease(u, 0.45, 0.63) : 0;
        const lane = blocked ? -0.055 - 0.11 * recoil : 0.065;
        hand.lerp(V(hipX + 0.315, hipY + 0.32, 0.245), dip);
        hand.lerp(
          V(
            Math.min(1.2, reach),
            (blocked ? 1.535 : 1.655) / rig.scale.x + 0.075 * recoil,
            lane,
          ),
          jab,
        );
        // Keep vertical speed through contact, then curve back toward the cheek.
        const follow = ease(u, 0.45, 0.64);
        hand.lerp(
          V(
            Math.min(1.065, reach) - 0.104 * follow,
            1.245 + 0.56 * ease(u, 0.3, 0.6) - 0.245 * recoil,
            lane + 0.08 * follow,
          ),
          lift,
        );
      } else if (!front && (f.action === "jab" || f.action === "uppercut")) {
        const cover = ease(u, 0, 0.17) * (1 - ease(u, 0.73, 1));
        hand.lerp(V(hipX + 0.324, hipY + 0.657, -0.166), cover);
      }
      hand.lerp(V(-0.045 + s * 0.018, 0.137, s * 0.56), fall);
      const elbow = mocap[side + "Elbow"].clone().sub(mocap[side + "Shoulder"]);
      // Fold the jab outward in the pocket. Keep the rising elbow underneath.
      const guide = Math.max(jab, lift, guard);
      elbow.lerp(V(0, -0.31, s * 0.1), guide);
      // The straight punch leads with the knuckles. Fold the elbow toward
      // the camera at short reach instead of pointing the fist upward.
      elbow.lerp(V(-0.23, -0.135, s * 0.46), jab);
      solve(
        arm,
        bracer,
        shoulder,
        hand,
        0.364,
        -1,
        elbow,
        mix(influence * 0.53, 0.84 + 0.16 * jab, guide),
      );
      fist.position.copy(hand);
      alignGlove(fist, bracer, s, jab, guard + catchHand, lift);

      const hip = V(hipX + s * 0.052, hipY, s * 0.112 * width);
      const scale = rig.scale.x;
      const close = 1 - ease(separation, 0.71, 1.53);
      const strideWeight = travel * (1 - chamber) * (1 - low);
      const step = Math.max(0, s * cos(stride)) * strideWeight;
      const ankle = V(
        s * (0.404 - 0.078 * leap) -
          (front ? close * 0.322 : 0) +
          0.18 * s * sin(stride) * strideWeight * (front ? 1 - close : 1) -
          0.231 * leap,
        0.13 + step * 0.091 + 0.29 * leap,
        s * 0.202,
      );
      let pitch = -0.28 * step - 0.38 * leap;
      let yaw = front ? -0.07 : 0.67 + 0.48 * chamber + 0.66 * low;
      if (front && kicking) {
        // Let the knee lead, then snap the heel out. Fold the leg back
        // under the knee before dropping the foot to its stance position.
        const snap = ease(u, 0.235, 0.45) * (1 - ease(u, 0.51, 0.79));
        const follow = ease(u, 0.4, 0.56);
        const caught = f.contact?.blocked ?? opponent?.guard;
        const reach = T.MathUtils.clamp(
          (separation - (caught ? 0.48 : 0.28)) / scale,
          0.42,
          1.29,
        );
        const tuck = V(0.225 + 0.08 * follow, 0.72, 0.21);
        tuck.lerp(mocap.rightAnkle, influence * 0.29);
        ankle.lerp(tuck, chamber);
        const height = (f.special ? 1.57 : 1.27) / scale + 0.065 * follow;
        ankle.lerp(V(reach + 0.054 * follow, height, 0.045), snap);
        pitch += 1.47 * snap - 0.37 * chamber;
      } else if (front && low) {
        // The boot circles outside the opponent's shin, crosses at 45%,
        // then clears the ground on its way back to the lead stance.
        const cross = ease(u, 0.25, 0.65);
        const reach = T.MathUtils.clamp(
          (separation - 0.53) / scale,
          0.31,
          1.17,
        );
        ankle.lerp(V(0.21, 0.25, 0.44 - 0.49 * cross), low);
        ankle.lerp(V(reach, 0.22, 0.38 - 0.76 * cross), arc);
        pitch += 0.68 * arc;
        yaw += (cross - 0.5) * 1.18 * low;
      }
      if (front) {
        ankle.lerp(V(-0.16, 0.48, 0.33), reaction.stumble);
        ankle.lerp(V(0.23, 0.39, 0.21), reaction.low);
        pitch -= 0.51 * reaction.stumble + 0.33 * reaction.low;
      }
      ankle.lerp(V(0.579 + s * 0.19, 0.13, s * 0.225), fall);
      const knee = mocap[side + "Knee"].clone().sub(mocap[side + "Hip"]);
      // Give the bent leg room outside the torso on a short kick. Turn
      // the supporting knee with the pivot instead of collapsing inward.
      const open = front ? close * kick + low : 0.72 * low;
      knee.lerp(V(0.18, 0.07, s * 0.45), open);
      solve(
        thigh,
        shin,
        hip,
        ankle,
        0.498,
        1,
        knee,
        mix(influence * (0.22 + chamber * 0.35), 0.85, open),
      );
      boot.position.copy(ankle);
      boot.rotation.z = (1 - fall) * pitch;
      boot.rotation.y = yaw;
      contact.position.set(
        (ankle.x + 0.045) * scale,
        0.009 - f.y,
        ankle.z * scale,
      );
      contact.rotation.z = boot.rotation.y;
      contact.material.uniforms.strength.value =
        0.92 * (1 - ease(f.y + ankle.y, 0.13, 0.35));
    }
    if (f.contact && !f.contact.point && t - f.contact.t < 0.12) {
      const lead = sides.find((side) => side.s === 1);
      const foot = f.contact.move === "kick" || f.contact.move === "sweep";
      f.contact.point = foot
        ? lead.boot.localToWorld(V(0.145, -0.088, 0.025))
        : lead.fist.localToWorld(V(0.115, 0, 0.035));
    }
    skinPose(f, t);
  };
}
