import { mountRosterHair } from "./rosterHair";
import guard from "../assets/newscans/guard.json";
import * as T from "three";
import marshal from "../assets/newscans/marshal.json";
import duelist from "../assets/newscans/duelist.json";
import phantom from "../assets/newscans/phantom.json";
import bruiser from "../assets/newscans/bruiser.json";
import warden from "../assets/newscans/warden.json";
const scans = { guard, duelist, phantom, bruiser, warden, marshal };
const cache = new Map();
// Centres measured on each scan in metres (Y, Z) in its own bind pose.
const eyes = {
  guard: [0.075, 0.039, 0.071, -0.044, 0x704936],
  duelist: [0.071, 0.053, 0.07, -0.02, 0xd69b7d],
  phantom: [0.058, 0.08, 0.065, 0.009, 0x64422e],
  bruiser: [0.065, 0.029, 0.064, -0.041, 0x623e30],
  warden: [0.083, 0.032, 0.084, -0.031, 0xd1967b],
  marshal: [0.064, 0.046, 0.064, -0.027, 0xbb8364],
};
function tailor(material, id) {
  const [y1, z1, y2, z2, tone] = eyes[id];
  const blink = (material.userData.blink = { value: 0 });
  material.customProgramCacheKey = () => id;
  material.onBeforeCompile = (shader) => {
    shader.uniforms.blink = blink;
    shader.uniforms.eyeLine = { value: new T.Vector4(y1, z1, y2, z2) };
    shader.uniforms.lidTint = { value: new T.Color(tone) };
    shader.vertexShader =
      "varying vec3 portrait;\n" +
      shader.vertexShader.replace(
        "#include <begin_vertex>",
        "#include <begin_vertex>\nportrait=position;",
      );
    shader.fragmentShader =
      "varying vec3 portrait;uniform vec4 eyeLine;uniform vec3 lidTint;uniform float blink;\n" +
      shader.fragmentShader.replace(
        "#include <map_fragment>",
        `#include <map_fragment>
      vec3 skin=diffuseColor.rgb;
      vec2 a=portrait.yz-eyeLine.xy, b=portrait.yz-eyeLine.zw;
      vec2 d=abs(a.y)+abs(a.x)<abs(b.y)+abs(b.x)?a:b;
      float lid=1.-smoothstep(.70,1.13,length(d*vec2(103.,48.)));
      float crease=1.-smoothstep(.0006,.0024,abs(d.x+.003-6.*d.y*d.y));
      if(portrait.x>.045)skin=mix(skin,lidTint*(1.-.64*crease),lid*blink);
      ${
        id === "phantom"
          ? `
      if(portrait.y>.108 && skin.r>.32 && skin.r>skin.g*1.45 && skin.g>skin.b*1.48)
        skin=vec3(.54,.20,.99)*skin.r;
      // Neutralize green spill between the curls without touching the headband.
      skin.g=min(skin.g,max(skin.r,skin.b)*1.08);
      if(portrait.y<-.042&&skin.g>skin.r)skin=vec3(.11,.02,.24)*skin.g;`
          : ""
      }
      ${
        id === "marshal"
          ? `
      float nape=(1.-smoothstep(-.052,-.028,portrait.x))*
                 (1.-smoothstep(.008,.038,portrait.y));
      float strand=.82+.18*sin(portrait.z*2400.+portrait.y*300.);
      skin=mix(skin,vec3(.17,.138,.112)*strand,nape);`
          : ""
      }
      ${
        id === "guard"
          ? `
      if(portrait.y<-.025 && skin.g>skin.r*.84 && skin.r>.14)skin=vec3(.06,.025,.045)*skin.g;
      if(portrait.y>.125) skin*=vec3(.85,.92,1.25);`
          : ""
      }
      diffuseColor.rgb=skin;
    `,
      );
  };
}

function build(id) {
  const scan = scans[id];
  const bytes = (key) =>
    Uint8Array.from(atob(scan[key]), (ch) => ch.charCodeAt(0)).buffer;
  const geometry = new T.BufferGeometry();
  for (const key of ["position", "uv", "normal"])
    geometry.setAttribute(
      key,
      new T.BufferAttribute(new Float32Array(bytes(key)), key === "uv" ? 2 : 3),
    );
  geometry.setIndex(
    new T.BufferAttribute(new Uint16Array(bytes("indices")), 1),
  );
  // Tuck the bottom edge of each scan into the tailored collar.
  const position = geometry.attributes.position;
  for (let i = 0; i < position.count; i++) {
    const h = position.getY(i);
    const x = position.getX(i);
    // These two scans include the standing collar of the source outfit.
    // Draw the back into the neck without shortening the jaw or long hair.
    const nape =
      id === "guard" || id === "marshal"
        ? 1 - T.MathUtils.smoothstep(x, -0.03, 0.045)
        : 0;
    const crop = id === "marshal" ? 0.075 : 0.052;
    const taper = T.MathUtils.smoothstep(-h + crop * nape, 0.029, 0.079);
    position.setXYZ(
      i,
      x * (1 - (0.36 + 0.22 * nape) * taper),
      h - (0.026 + 0.028 * nape) * taper,
      position.getZ(i) * (1 - (0.36 + 0.22 * nape) * taper),
    );
  }
  const map = new T.TextureLoader().load("data:image/jpeg;base64," + scan.map);
  map.colorSpace = T.SRGBColorSpace;
  const mat = new T.MeshStandardMaterial({
    map,
    roughness: 0.72,
    side: T.DoubleSide,
  });
  tailor(mat, id);
  const head = new T.Mesh(geometry, mat);
  head.name = id + "-face";
  head.castShadow = true;
  mountRosterHair(head, id);
  if (id === "guard") {
    // Pull the broad hat brim in close at the sides, keeping a peaked front.
    const p = geometry.attributes.position;
    for (let i = 0; i < p.count; i++) {
      const x = p.getX(i),
        y = p.getY(i),
        z = p.getZ(i);
      const edge =
        T.MathUtils.smoothstep(Math.hypot(x, z), 0.097, 0.138) *
        T.MathUtils.smoothstep(y, 0.055, 0.093);
      p.setXYZ(
        i,
        x * (1 - edge * (x > 0 ? 0.16 : 0.36)),
        y + edge * 0.006,
        z * (1 - 0.31 * edge),
      );
    }
  }
  if (id === "duelist") head.rotation.z = 0.085;
  if (id === "phantom") head.rotation.z = 0.04;
  return head;
}
export function mountRosterFace(parent, id) {
  if (!cache.has(id)) cache.set(id, build(id));
  const head = cache.get(id).clone();
  parent.add(head);
  return head;
}
