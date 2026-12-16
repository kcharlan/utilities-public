import * as T from "three";
import { mergeGeometries } from "three/addons/utils/BufferGeometryUtils.js";

// The same deck is shared across retries. Generate it without Canvas so
// the standalone renderer and the geometry tests use the identical surface.
let deck;
function runway() {
  if (deck) return deck;
  const w = 256,
    h = 1536,
    pixels = new Uint8Array(w * h * 4),
    height = new Uint8Array(pixels.length);
  let state = 1997;
  const noise = () =>
    (state = (Math.imul(state, 1664525) + 1013904223) >>> 0) / 4294967296;
  for (let y = 0; y < h; y++)
    for (let x = 0; x < w; x++) {
      const d = Math.abs(x - 127.5),
        i = 4 * (w * y + (w - 1 - x)),
        grit = noise();
      const edge = Math.min(x, w - 1 - x);
      const seam = y % 192 < 2 || Math.abs(d - 71) < 1;
      const pit = grit < 0.03 ? -0.33 : 0;
      const drag =
        Math.exp(-(((d - 39) / 14) ** 2)) *
        (0.15 + 0.17 * Math.cos(0.88 * x) + 0.16 * Math.sin(0.007 * y));
      const worn =
        0.78 + 0.18 * Math.sin(0.05 * x + 0.012 * y) + 0.12 * noise();
      const asphalt =
        (55 +
          49 * grit +
          6 * Math.sin(0.091 * x + 0.01 * y) +
          4 * Math.cos(0.052 * y)) *
        (1 - drag + pit) *
        (seam ? 0.39 : 1) *
        Math.min(1, 0.48 + edge * 0.043);
      const threshold =
        y > 49 && y < 158 && d > 8 && d < 88 && (d - 8) % 20 < 11;
      const centre =
        d < 5 &&
        y > 400 &&
        y < 1340 &&
        (y - 400) % 148 < 81 &&
        !(y > 1020 && y < 1152);
      const arrow = y > 321 && y < 393 && Math.abs(d - (y - 321) * 0.67) < 6;
      const bars = y > 508 && y < 633 && d > 61 && d < 84;
      const zero =
        d > 7 &&
        d < 48 &&
        y > 1050 &&
        y < 1131 &&
        (d < 16 || d > 39 || y < 1060 || y > 1121);
      const chevron = y > 1370 && y < 1502 && (y - d * 0.56) % 51 < 14;
      const stripe = (edge > 17 && edge < 21) || chevron;
      const white =
        threshold ||
        centre ||
        arrow ||
        bars ||
        (zero && x > 128) ||
        (x > 83 && x < 94 && y > 1050 && y < 1131) ||
        Math.abs(d - 93) < 1.8 ||
        (y > 37 && y < 44 && d < 97);
      const pigment =
        (white || stripe) && !seam && grit > 0.085
          ? Math.min(1, worn) * (1 - drag)
          : 0;
      for (let c = 0; c < 3; c++)
        pixels[i + c] =
          asphalt * (1 - pigment) * [0.9, 0.96, 1][c] +
          pigment * (white ? [234, 231, 214] : [245, 158, 42])[c];
      height[i] =
        height[i + 1] =
        height[i + 2] =
          seam ? 0 : 75 + grit * 110 + pigment * 23;
      height[i + 3] = pixels[i + 3] = 255;
    }
  function texture(data) {
    const t = new T.DataTexture(data, w, h);
    t.magFilter = T.LinearFilter;
    t.minFilter = T.LinearMipmapLinearFilter;
    t.generateMipmaps = true;
    t.anisotropy = 8;
    t.needsUpdate = true;
    return t;
  }
  const map = texture(pixels);
  map.colorSpace = T.SRGBColorSpace;
  deck = new T.MeshStandardMaterial({
    map,
    bumpMap: texture(height),
    bumpScale: 0.0008,
    roughness: 0.91,
    metalness: 0.04,
  });
  return deck;
}
function surface(model, name, geometry, material) {
  const mesh = new T.Mesh(geometry, material);
  mesh.name = name;
  mesh.receiveShadow = true;
  model.add(mesh);
  return mesh;
}
const windowGlass = new T.MeshPhysicalMaterial({
  color: 0x285475,
  metalness: 0.23,
  roughness: 0.12,
  clearcoat: 1,
  transparent: true,
  opacity: 0.35,
  depthWrite: false,
  side: T.DoubleSide,
});
const trim = new T.MeshStandardMaterial({
  color: 0x657584,
  metalness: 0.74,
  roughness: 0.42,
});
const cabin = new T.MeshBasicMaterial({
  vertexColors: true,
  toneMapped: false,
});
export function capitalDetail(model, carrier, bridges) {
  if (carrier) {
    const lanes = [-0.82, 0.82].map((x) =>
      new T.PlaneGeometry(0.577, 3.21)
        .rotateX(-Math.PI / 2)
        .translate(x, 0.413, 0),
    );
    surface(model, "painted decks", mergeGeometries(lanes), runway());
  }
  const panes = [],
    frames = [],
    interiors = [];
  function fixture(x, y, z, w, h, d, tint) {
    const g = new T.BoxGeometry(w, h, d).translate(x, y, z);
    if (tint === undefined) {
      frames.push(g);
      return;
    }
    const c = new T.Color(tint);
    g.setAttribute(
      "color",
      new T.Float32BufferAttribute(
        Array.from({ length: g.attributes.position.count }, () =>
          c.toArray(),
        ).flat(),
        3,
      ),
    );
    interiors.push(g);
  }
  for (const [tier, [origin, y, z, w, h, n]] of bridges.entries()) {
    const pitch = w / n;
    const start = frames.length,
      first = panes.length,
      inside = interiors.length;
    for (const sign of [-1, 1])
      fixture(0, y + sign * 0.048, z - 0.03, w + 0.016, 0.01, 0.064);
    for (let i = 0; i <= n; i++) {
      const x = -w / 2 + i * pitch;
      fixture(x, y, z - 0.031, 0.009, 0.094, 0.061);
      if (i === n) break;
      const cx = x + pitch / 2;
      const pane = new T.PlaneGeometry(pitch - 0.009, 0.086)
        .rotateY(Math.PI)
        .rotateX(-0.15)
        .translate(cx, y, z - 0.05);
      panes.push(pane);
      // Warm back wall, ceiling kick, inset dark workstation and instrument light.
      fixture(
        cx,
        y,
        z - 0.004,
        pitch - 0.01,
        0.085,
        0.005,
        [0xb97e4a, 0x38526b, 0xfacb80, 0x93533a][(i + tier) % 4],
      );
      fixture(cx, y + 0.031, z - 0.017, pitch * 0.78, 0.006, 0.013, 0xffedbd);
      fixture(cx, y - 0.023, z - 0.024, pitch * 0.88, 0.034, 0.018, 0x142334);
      fixture(cx, y - 0.009, z - 0.035, pitch * 0.38, 0.006, 0.002, 0x89efff);
      fixture(cx + pitch * 0.23, y, z - 0.013, 0.013, 0.039, 0.008, 0x241f21);
    }
    for (const [list, index] of [
      [frames, start],
      [panes, first],
      [interiors, inside],
    ]) {
      for (const g of list.slice(index))
        g.translate(0, -y, 0)
          .scale(1, h / 0.1, 1)
          .translate(origin, y, 0);
    }
  }
  if (!bridges.length) return;
  surface(model, "bridge mullions", mergeGeometries(frames), trim).castShadow =
    true;
  surface(model, "bridge interior", mergeGeometries(interiors), cabin);
  surface(model, "bridge glass", mergeGeometries(panes), windowGlass);
}

export function cockpit(model, material) {
  const dome = new T.SphereGeometry(1, 64, 24,0,Math.PI*2,0,Math.PI*.52)
    .scale(0.19, 0.22, 0.614)
    .translate(0, 0.213, -0.224);
  const canopy=surface(model, "cockpit glazing", dome, material);
  canopy.renderOrder=1;
  const frames = [];
  for (const z of [-0.55, 0.106]) {
    const k = Math.sqrt(1 - ((z + 0.224) / 0.614) ** 2);
    const path = [];
    for (let i = 0; i <= 32; i++) {
      const t = (i * Math.PI) / 32;
      path.push(
        new T.Vector3(
          0.194 * k * Math.cos(t),
          0.213 + 0.224 * k * Math.sin(t),
          z,
        ),
      );
    }
    frames.push(new T.TubeGeometry(new T.CatmullRomCurve3(path), 32, 0.009, 8));
  }
  for (const side of [-1,1]){
    const sill=[];
    for(let i=0;i<=32;i++){
      const t=Math.PI*i/32;
      sill.push(new T.Vector3(.19*side*Math.sin(t),.215,-.224+.614*Math.cos(t)));
    }
    frames.push(new T.TubeGeometry(new T.CatmullRomCurve3(sill),48,.011,8));
  }
  surface(model, "canopy frames", mergeGeometries(frames), trim).castShadow=true;
}
