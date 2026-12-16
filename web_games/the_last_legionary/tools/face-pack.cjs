// Run with node tools/face-pack.cjs to rebuild the offline module from the licensed files.
const fs = require("node:fs");
const path = require("node:path");
const dir = path.resolve(__dirname, "../assets/faces");
const read = (name) => fs.readFileSync(path.join(dir, name));
const model = read("LeePerrySmith.glb");
const length = model.readUInt32LE(12);
const { accessors, bufferViews } = JSON.parse(
  model.toString("utf8", 20, 20 + length),
);
const data = {};
for (const [i, key] of ["indices", "position", "normal", "uv"].entries()) {
  const view = bufferViews[accessors[i].bufferView];
  const start = 28 + length + view.byteOffset;
  data[key] = model.subarray(start, start + view.byteLength).toString("base64");
}
data.map = read("Map-COL.jpg").toString("base64");
data.normalMap = read("Infinite-Level_02_Tangent_SmoothUV.jpg").toString(
  "base64",
);
fs.writeFileSync(path.join(dir, "scan.json"), JSON.stringify(data));
