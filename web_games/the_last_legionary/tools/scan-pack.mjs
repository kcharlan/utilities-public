// Pass a directory containing the extracted HSRD-100 LOD1 archives. See assets/newscans.
import fs from "node:fs";
import path from "node:path";
import * as T from "three";
import { execFileSync } from "node:child_process";
import codecs from "../node_modules/playwright-core/lib/utilsBundle.js";
const { jpegjs } = codecs;
const root = process.argv[2];
const output = path.resolve(import.meta.dirname, "../assets/newscans");
fs.mkdirSync(output, { recursive: true });
const sources = {
  guard: ["0161-Body-015", 0.092, -0.102, 0.244],
  marshal: ["0040-Body-004", 0, -0.085, 0.252],
  warden: ["0023-Body-017", -0.009, -0.028, 0.224],
  bruiser: ["0042-Body-018", 0.052, -0.006, 0.285],
  duelist: ["0015-Body-032", 0.038, 0.073, 0.233],
  phantom: ["0102-Body-073", -0.166, 0.054, 0.254],
};
for (const [name, [id, cx, cy, height]] of Object.entries(sources)) {
  if (process.argv[3] && process.argv[3] !== name) continue;
  const dir = path.join(root, id),
    prefix = path.join(dir, "HSR" + id + "_LOD1");
  const vertices = [null],
    tex = [null],
    tri = [];
  for (const line of fs.readFileSync(prefix + ".obj", "utf8").split("\n")) {
    const [type, ...a] = line.trim().split(/\s+/);
    if (type === "v") vertices.push(a.slice(0, 3).map(Number));
    if (type === "vt") tex.push(a.slice(0, 2).map(Number));
    if (type === "f") tri.push(a);
  }
  const top = Math.max(...vertices.slice(1).map((v) => v[2]));
  const ids = new Map(),
    positions = [],
    uv = [],
    indices = [],
    original = [],
    welded = [];
  for (const face of tri) {
    const p = face.map((s) => vertices[parseInt(s)]);
    if (
      p.some(([x, y, z]) => top - z > height * 1.12 || Math.abs(x - cx) > 0.196)
    )
      continue;
    for (const s of face) {
      if (!ids.has(s)) {
        const [i, j] = s.split("/"),
          [x, y, z] = vertices[i],
          scale = 0.28 / height;
        const h = 0.22 + (z - top) * scale;
        const neck = Math.min(1, Math.max(0, (h + 0.09) / 0.065));
        const taper = ["marshal", "warden", "guard"].includes(name)
          ? 0.48
          : 0.7;
        positions.push(
          (y - cy) * scale * (taper + (1 - taper) * neck),
          h,
          (x - cx) * scale * (taper + (1 - taper) * neck),
        );
        original.push(i);
        welded[i] ??= ids.size;
        uv.push(...tex[j]);
        ids.set(s, ids.size);
      }
      indices.push(ids.get(s));
    }
  }
  const geometry = new T.BufferGeometry();
  geometry.setAttribute("position", new T.Float32BufferAttribute(positions, 3));
  // Accumulate area-weighted normals across UV seams before splitting vertices for texturing.
  geometry.setIndex(indices.map((i) => welded[original[i]]));
  geometry.computeVertexNormals();
  const normals = geometry.attributes.normal;
  original.forEach((v, i) => normals.copyAt(i, normals, welded[v]));
  geometry.setIndex(indices);
  const temp = path.join(dir, "tex2048.jpg");
  execFileSync("sips", [
    "-Z",
    "2048",
    "-s",
    "format",
    "jpeg",
    "-s",
    "formatOptions",
    "97",
    prefix + "_u0_v0_diffuse.png",
    "--out",
    temp,
  ]);
  const src = jpegjs.decode(fs.readFileSync(temp), {
    useTArray: true,
    maxMemoryUsageInMB: 1024,
  });
  // Copy only texels in padded triangle bounds, leaving the rest of the body out of the asset.
  const n = src.width,
    data = Buffer.alloc(src.data.length);
  for (let i = 0; i < indices.length; i += 3) {
    const face = indices.slice(i, i + 3);
    const xs = face.map((j) => uv[j * 2] * n),
      ys = face.map((j) => (1 - uv[j * 2 + 1]) * n);
    const left = Math.max(0, Math.floor(Math.min(...xs)) - 6),
      right = Math.min(n, Math.ceil(Math.max(...xs)) + 6);
    for (
      let y = Math.max(0, Math.floor(Math.min(...ys)) - 6);
      y < Math.min(n, Math.ceil(Math.max(...ys)) + 6);
      y++
    ) {
      const k = (y * n + left) * 4;
      data.set(src.data.subarray(k, (y * n + right) * 4), k);
    }
  }
  const bytes = (a) => Buffer.from(a.buffer).toString("base64");
  const result = {
    position: bytes(geometry.attributes.position.array),
    normal: bytes(geometry.attributes.normal.array),
    indices: bytes(geometry.index.array),
    uv: bytes(new Float32Array(uv)),
    map: jpegjs
      .encode({ width: n, height: n, data }, 89)
      .data.toString("base64"),
  };
  console.log(name, ids.size, indices.length / 3, result.map.length);
  fs.writeFileSync(path.join(output, name + ".json"), JSON.stringify(result));
}
