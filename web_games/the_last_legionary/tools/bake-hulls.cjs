// Project the assembled hull from uniformly distributed directions. Each
// sample contributes cosine-weighted visibility at the original vertices.
const { buildSync } = require("esbuild");
const fs = require("node:fs");
const { ship } = new Function(
  "module",
  buildSync({
    stdin: {
      contents: `
 import {ship} from "./src/flight"; import {Scene} from "three";
 module.exports={ship:mode=>ship(new Scene(),mode!=="player",mode==="boss"||mode==="fortress",mode==="runner"?"gates":mode)};
`,
      resolveDir: process.cwd(),
    },
    bundle: true,
    write: false,
    platform: "node",
  }).outputFiles[0].text + ";return module.exports",
)({});
const side = 1024,
  depth = new Float32Array(side * side),
  sc = side / 6;
function bake(mode) {
  const surfaces = ship(mode)
    .children.filter((m) => m.userData.bake)
    .map((m) => {
      // Assemble in ship space, including the two independently pivoted fans.
      m.updateMatrix();
      const g = m.geometry.clone().applyMatrix4(m.matrix),
        p = g.attributes.position;
      return {
        name: m.name,
        p: p.array,
        N: g.attributes.normal.array,
        idx: g.index.array,
        buf: new Float32Array(p.array.length),
        weight: new Float32Array(p.count),
        hits: new Float32Array(p.count),
      };
    });
  const samples = 48;
  for (let k = 0; k < samples; k++) {
    const a = k * 2.39996323,
      y = (2 * (k + 0.5)) / samples - 1,
      r = Math.sqrt(1 - y * y),
      c = Math.cos(a),
      s = Math.sin(a);
    depth.fill(-1000);
    for (const { p, buf, idx } of surfaces) {
      for (let i = 0; i < p.length; i += 3) {
        const h = p[i] * c + p[i + 2] * s;
        buf[i] = (p[i] * s - p[i + 2] * c) * sc + side / 2;
        buf[i + 1] = (p[i + 1] * r - h * y) * sc + side / 2;
        buf[i + 2] = h * r + p[i + 1] * y;
      }
      for (let i = 0; i < idx.length; i += 3) {
        const A = idx[i] * 3,
          B = idx[i + 1] * 3,
          C = idx[i + 2] * 3;
        const x = buf[A],
          v = buf[A + 1],
          dx = buf[B] - x,
          dy = buf[B + 1] - v,
          ex = buf[C] - x,
          ey = buf[C + 1] - v;
        const det = dx * ey - dy * ex;
        if (Math.abs(det) < 0.00001) continue;
        const left = Math.ceil(Math.min(x, buf[B], buf[C])),
          right = Math.floor(Math.max(x, buf[B], buf[C]));
        const bottom = Math.floor(Math.max(v, buf[B + 1], buf[C + 1]));
        for (
          let j = Math.ceil(Math.min(v, buf[B + 1], buf[C + 1]));
          j <= bottom;
          j++
        ) {
          for (let q = left; q <= right; q++) {
            const u = ((q - x) * ey - (j - v) * ex) / det,
              b = ((j - v) * dx - (q - x) * dy) / det;
            if (u < 0 || b < 0 || u + b > 1) continue;
            const d =
              (1 - u - b) * buf[A + 2] + u * buf[B + 2] + b * buf[C + 2];
            const off = j * side + q;
            if (d > depth[off]) depth[off] = d;
          }
        }
      }
    }
    for (const { N, buf, weight, hits } of surfaces) {
      for (let i = 0, j = 0; i < buf.length; i += 3, j++) {
        const w = (N[i] * c + N[i + 2] * s) * r + N[i + 1] * y;
        if (w <= 0) continue;
        weight[j] += w;
        if (
          depth[Math.round(buf[i]) + side * Math.round(buf[i + 1])] -
            buf[i + 2] <
          0.0055 / Math.max(0.28, w)
        )
          hits[j] += w;
      }
    }
  }
  const result = {};
  for (const { name, hits, weight } of surfaces) {
    const out = Buffer.alloc(hits.length);
    for (let j = 0; j < hits.length; j++)
      out[j] = Math.round(
        255 * (0.29 + 0.71 * (weight[j] ? hits[j] / weight[j] : 1)),
      );
    result[name] = out.toString("base64");
  }
  return result;
}
const modes = ["boss", "fortress", "player", "patrol", "runner", "wingman"];
const selected = process.argv.slice(2);
const result = selected.length
  ? require("../assets/capital/occlusion.json")
  : {};
for (const mode of selected.length ? selected : modes) {
  if (!modes.includes(mode)) throw Error("Unknown ship " + mode);
  result[mode] = bake(mode);
  console.log(mode, Object.keys(result[mode]));
}
fs.writeFileSync("assets/capital/occlusion.json", JSON.stringify(result));
