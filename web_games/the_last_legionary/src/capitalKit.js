import occlusion from "../assets/capital/occlusion.json";
import * as T from "three";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";
import { capitalDetail } from "./shipFinish";
import photos from "../assets/capital/plate.json";
let finishes;
function materials() {
  const [map, channels] = photos.map((uri) => {
    const t =
      typeof document === "undefined"
        ? new T.Texture()
        : new T.TextureLoader().load(uri);
    t.wrapS = t.wrapT = T.RepeatWrapping;
    t.anisotropy = 8;
    return t;
  });
  map.colorSpace = T.SRGBColorSpace;
  function metal(metalness, roughness) {
    const metal = new T.MeshStandardMaterial({
      vertexColors: true,
      map,
      bumpMap: channels,
      bumpScale: 0.005,
      roughnessMap: channels,
      metalness,
      roughness,
    });
    // Project from three axes in local space so the finish wraps sloping
    // plating and does not slide when the vessel banks.
    const varyings = "varying vec3 hullPosition; varying vec3 hullNormal;\n";
    metal.onBeforeCompile = (shader) => {
      shader.vertexShader =
        varyings +
        shader.vertexShader.replace(
          "#include <begin_vertex>",
          `#include <begin_vertex>
     hullPosition=position*.71; hullNormal=normal;`,
        );
      shader.fragmentShader =
        varyings +
        `
   vec4 samplePlate(sampler2D tex){
    vec3 w=pow(abs(hullNormal),vec3(6.));
    w/=max(.00001,w.x+w.y+w.z);
    return texture2D(tex,hullPosition.zy)*w.x+
           texture2D(tex,hullPosition.xz)*w.y+
           texture2D(tex,hullPosition.xy)*w.z;
   }\n` +
        shader.fragmentShader
          .replace("#include <map_fragment>", "diffuseColor*=samplePlate(map);")
          .replace(
            "#include <roughnessmap_fragment>",
            "float roughnessFactor=roughness*samplePlate(roughnessMap).g;",
          )
          .replace(
            "#include <bumpmap_pars_fragment>",
            T.ShaderChunk.bumpmap_pars_fragment.replace(
              /vec2 dHdxy_fwd\(\) \{[\s\S]*?\}/,
              `vec2 dHdxy_fwd(){
        float height=samplePlate(bumpMap).r*bumpScale;
        return vec2(dFdx(height),dFdy(height));}`,
            ),
          );
    };
    return metal;
  }
  return {
    turbine: new T.MeshStandardMaterial({
      vertexColors: true,
      metalness: 0.72,
      roughness: 0.33,
    }),
    ceramic: new T.MeshPhysicalMaterial({
      vertexColors: true,
      metalness: 0.32,
      roughness: 0.32,
      clearcoat: 0.48,
    }),
    hull: metal(0.46, 0.86),
    dark: metal(0.36, 1),
    alloy: metal(0.74, 0.68),
    glass: new T.MeshPhysicalMaterial({
      vertexColors: true,
      metalness: 0.55,
      roughness: 0.14,
      clearcoat: 1,
    }),
    light: new T.MeshBasicMaterial({ vertexColors: true, toneMapped: false }),
  };
}
const vec = ([x, y, z]) => new T.Vector3(x, y, z);
export function capitalKit(model, carrier, fighter) {
  const mode = fighter ?? (carrier ? "fortress" : "boss");
  const types = (finishes ??= materials()),
    batches = new Map(),
    bridges = [];
  function add(g, color, finish = "hull", detail = false) {
    if (finish === "fanLeft" || finish === "fanRight")
      types[finish] = types.turbine;
    if (!types[finish]) throw Error("Unknown finish " + finish);
    const key = finish + (detail ? " fine" : "");
    if (!batches.has(key))
      batches.set(key, {
        finish,
        detail,
        p: [],
        n: [],
        c: [],
        uv: [],
        index: [],
      });
    const b = batches.get(key),
      base = b.p.length / 3;
    if (!g.attributes.normal) g.computeVertexNormals();
    const { position: p, normal: n } = g.attributes,
      tint = new T.Color(color);
    for (let j = 0; j < p.count; j++) {
      const x = p.getX(j),
        y = p.getY(j),
        z = p.getZ(j),
        nx = n.getX(j),
        ny = n.getY(j),
        nz = n.getZ(j);
      b.p.push(x, y, z);
      b.n.push(nx, ny, nz);
      const value =
        finish === "light" ? 1 : 0.91 + 0.09 * ny + 0.05 * Math.min(1, y);
      b.c.push(tint.r * value, tint.g * value, tint.b * value);
      b.uv.push((x + 0.64 * z) * 0.39, (y + 0.69 * z - 0.13 * x) * 0.39);
    }
    if (g.index) for (const i of g.index.array) b.index.push(base + i);
    else for (let j = 0; j < p.count; j++) b.index.push(base + j);
  }
  function box(
    c,
    x,
    y,
    z,
    w,
    h,
    d,
    r = 0.015,
    f = "hull",
    rx = 0,
    ry = 0,
    rz = 0,
    detail = false,
  ) {
    const g =
      r > 0
        ? new RoundedBoxGeometry(
            w,
            h,
            d,
            2,
            Math.min(r, 0.49 * Math.min(w, h, d)),
          )
        : new T.BoxGeometry(w, h, d);
    if (rx || ry || rz)
      g.applyQuaternion(
        new T.Quaternion().setFromEuler(new T.Euler(rx, ry, rz)),
      );
    add(g.translate(x, y, z), c, f, detail);
  }
  function tube(c, points, r, f = "hull", sides = 8, detail = false) {
    const path =
      points.length === 2
        ? new T.LineCurve3(...points.map(vec))
        : new T.CatmullRomCurve3(points.map(vec));
    add(
      new T.TubeGeometry(
        path,
        points.length === 2 ? 1 : 5 * (points.length - 1),
        r,
        sides + 3,
      ),
      c,
      f,
      detail,
    );
  }
  function loft(
    c,
    rows,
    f = "hull",
    exponent = 0.55,
    segments = 32,
    detail = false,
  ) {
    // Shape-preserving cubic interpolation rounds long transitions, with
    // zero slope at crests so a thin lip cannot curl back through itself.
    const rings = [];
    for (let i = 0; i < rows.length - 1; i++) {
      const a = rows[i],
        b = rows[i + 1],
        dz = b[0] - a[0];
      rings.push(a);
      if (dz < 0.066) continue;
      const slope = (k, j) => {
        const l = rows[k - 1],
          m = rows[k],
          r = rows[k + 1];
        if (!l || !r) return b[j] - a[j];
        const before = (m[j] - l[j]) / (m[0] - l[0]),
          after = (r[j] - m[j]) / (r[0] - m[0]);
        return before * after > 0 && Number.isFinite(before + after)
          ? (dz * 2 * before * after) / (before + after)
          : 0;
      };
      rings.push(
        a.map(
          (v, j) => (v + b[j]) * 0.5 + (slope(i, j) - slope(i + 1, j)) * 0.125,
        ),
      );
    }
    rings.push(rows.at(-1));
    rows = rings;
    segments = Math.ceil((segments * 1.5) / 4) * 4;
    const p = [],
      idx = [],
      power = (n) => Math.sign(n) * Math.pow(Math.abs(n), exponent);
    for (const [z, x, y, w, h] of rows) {
      for (let j = 0; j < segments; j++) {
        const a = (j * Math.PI * 2) / segments;
        p.push(x + w * power(Math.cos(a)), y + h * power(Math.sin(a)), z);
      }
    }
    const last = (rows.length - 1) * segments;
    for (let i = 0; i < segments; i++) {
      const j = (i + 1) % segments;
      for (let a = 0; a < last; a += segments) {
        idx.push(
          i + a,
          j + a,
          i + a + segments,
          j + a,
          j + a + segments,
          i + a + segments,
        );
      }
    }
    // Duplicate cap vertices so the rolled sides end at a crisp lip.
    const offset = p.length / 3;
    for (const start of [0, last])
      p.push(...p.slice(start * 3, (start + segments) * 3));
    for (let i = 1; i < segments - 1; i++) {
      idx.push(
        offset,
        offset + i + 1,
        offset + i,
        offset + segments,
        offset + segments + i,
        offset + segments + i + 1,
      );
    }
    const g = new T.BufferGeometry();
    g.setAttribute("position", new T.Float32BufferAttribute(p, 3));
    g.setIndex(idx);
    add(g, c, f, detail);
  }
  function finish() {
    for (const [key, b] of [...batches].sort(
      ([, a], [, b]) => Number(a.detail) - Number(b.detail),
    )) {
      const name =
        key === "turbine"
          ? "intake turbines"
          : (fighter ? "fighter " : "capital ") + key;
      const encoded = occlusion[mode]?.[name];
      if (encoded) {
        const shade = atob(encoded);
        if (shade.length === b.c.length / 3)
          for (let i = 0; i < b.c.length; i++)
            b.c[i] *= shade.charCodeAt(Math.floor(i / 3)) / 255;
      }
      const g = new T.BufferGeometry();
      for (const [name, values, count] of [
        ["position", b.p, 3],
        ["normal", b.n, 3],
        ["color", b.c, 3],
        ["uv", b.uv, 2],
      ])
        g.setAttribute(name, new T.Float32BufferAttribute(values, count));
      g.setIndex(b.index);
      const m = new T.Mesh(g, types[b.finish]);
      m.name = name;
      if (b.finish === "fanLeft" || b.finish === "fanRight") {
        const side = b.finish === "fanLeft" ? -1 : 1;
        m.userData.rotor = side;
        m.position.set(side * 0.503, 0.025, 0);
        g.translate(-m.position.x, -m.position.y, 0);
      }
      m.userData.bake = b.finish !== "light";
      m.userData.fine = !!b.detail;
      m.castShadow = m.receiveShadow = b.finish !== "light";
      model.add(m);
    }
    if (!fighter) capitalDetail(model, carrier, bridges);
  }
  return {
    add,
    box,
    loft,
    tube,
    finish,
    bridge: (...args) => bridges.push(args),
  };
}
