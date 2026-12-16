import * as T from "three";
import { sweptHair } from "./rosterHair.js";
import scan from "../assets/faces/scan.json";

// Adapted from Infinite, 3D Head Scan by Lee Perry-Smith (CC BY 3.0).
// See assets/faces/CREDITS.md for sources, changes and licensing.
const faces = new Map();
const bytes = (key) =>
  Uint8Array.from(atob(scan[key]), (c) => c.charCodeAt(0)).buffer;
function texture(key) {
  const tex = new T.TextureLoader().load("data:image/jpeg;base64," + scan[key]);
  tex.flipY = true;
  if (key === "map") tex.colorSpace = T.SRGBColorSpace;
  return tex;
}
let maps;
function makeFace(guard) {
  maps ??= { map: texture("map"), normalMap: texture("normalMap") };
  const geo = new T.BufferGeometry();
  const coords = new Float32Array(bytes("position"));
  const positions = coords.slice();
  const indices = new Uint16Array(bytes("indices"));
  const keep = [];
  for (let i = 0; i < indices.length; i += 3) {
    const tri = indices.subarray(i, i + 3);
    if (tri.some((j) => coords[j * 3 + 1] > -1.12)) keep.push(...tri);
  }
  const clamp = (x) => Math.max(0, Math.min(1, x));
  const bell = (x) => Math.exp(-x * x);
  for (let i = 0; i < positions.length; i += 3) {
    const x = coords[i],
      y = coords[i + 1],
      z = coords[i + 2];
    const front = clamp(z - 0.45);
    const chin = bell((y + 0.15) / 0.85) * front;
    const nose = bell((x + 0.08) / 0.34) * bell((y - 1.1) / 0.47) * front;
    const brow = bell((y - 2.08) / 0.27) * front;
    const top = clamp((y - 2.6) * 1.2);
    positions[i] =
      (x + 0.078) *
      (guard
        ? 1.045 + 0.125 * chin + 0.27 * nose
        : 0.97 + 0.05 * chin - 0.08 * nose);
    positions[i + 1] =
      Math.max(y, -1.12) +
      (guard ? -0.065 : 0.035) * brow +
      (guard
        ? 0
        : top *
          (0.17 +
            0.075 * Math.sin(x * 8 + z * 2) +
            0.028 * Math.sin(x * 34 + z * 6)));
    positions[i + 2] =
      z +
      (guard
        ? -0.17 * nose + 0.115 * brow + 0.08 * chin
        : 0.04 * nose + 0.06 * brow);
    // Blend the cropped scan into the high uniform collar on head turns.
    const neck = clamp((-y - 0.28) / 0.84);
    positions[i] *= 1 - 0.43 * neck;
    positions[i + 2] *= 1 - 0.62 * neck;
  }
  geo.setAttribute("position", new T.BufferAttribute(positions, 3));
  geo.setAttribute("scanPoint", new T.BufferAttribute(coords, 3));
  geo.setAttribute(
    "normal",
    new T.BufferAttribute(new Float32Array(bytes("normal")), 3),
  );
  geo.setAttribute(
    "uv",
    new T.BufferAttribute(new Float32Array(bytes("uv")), 2),
  );
  geo.setIndex(keep);
  const mat = new T.MeshStandardMaterial({
    ...maps,
    roughness: 0.6,
    normalScale: new T.Vector2(0.67, 0.67),
  });
  mat.customProgramCacheKey = () => "portrait-" + guard;
  const blink = (mat.userData.blink = { value: 0 });
  mat.onBeforeCompile = (shader) => {
    shader.uniforms.blink = blink;
    shader.vertexShader =
      "attribute vec3 scanPoint; varying vec3 point;\n" +
      shader.vertexShader.replace(
        "#include <begin_vertex>",
        "#include <begin_vertex>\n point=scanPoint;",
      );
    shader.fragmentShader =
      "uniform float blink; varying vec3 point;\n" +
      shader.fragmentShader.replace(
        "#include <map_fragment>",
        "#include <map_fragment>\n const bool guard=" + guard + ";\n" + groom,
      );
  };
  const head = new T.Mesh(geo, mat);
  const scale = guard ? 0.061 : 0.059;
  head.scale.setScalar(scale);
  head.rotation.y = Math.PI / 2;
  head.position.set(-0.009, -0.022, 0);
  head.castShadow = true;
  if (!guard) head.add(sweptHair(geo));
  return head;
}

export function mountFace(parent, enemy) {
  const guard = Boolean(enemy);
  if (!faces.has(guard)) faces.set(guard, makeFace(guard));
  const mesh = faces.get(guard).clone();
  parent.add(mesh);
  return mesh;
}

const groom = `
  float x=point.x+.08, a=abs(x), y=point.y, z=point.z;
  float grain=fract(sin(dot(floor(vMapUv*1200.),vec2(12.9898,78.233)))*43758.5453);
  vec3 skin=diffuseColor.rgb*(guard?vec3(.45,.28,.22):vec3(.98,.80,.66));
  float front=smoothstep(.45,1.8,z);
  float temple=smoothstep(.9,1.35,a);
  float line=mix(1.05,3.02,front)-.40*temple+.10*sin(4.*a);
  line=max(line,1.96-smoothstep(.1,1.7,-z)*1.2);
  float strands=.5+.5*sin(x*214.+z*31.+y*12.+sin(28.*x+7.*z)*3.+grain*2.);
  float feather=mix(.36,.115,front);
  float hair=smoothstep(-feather,feather,y-line+.05*grain+.055*strands);
  float fade=smoothstep(.95,3.08,y+.58*front);
  vec3 brown=vec3(.025,.014,.009)*(.22+strands*.65+grain*.86);
  skin=mix(skin,brown,guard?0.:hair*(.25+.75*fade));
  float jaw=smoothstep(.15,.65,z)*smoothstep(-.88,-.5,y);
  float cheek=.215+ .82*smoothstep(.19,1.42,a);
  float beard=jaw*(1.-smoothstep(cheek-.09,cheek+.1,y-.14*grain));
  float lip=1.-smoothstep(.88,1.1,length(vec2(a/.58,(y-.415)/.13)));
  float moustache=(1.-smoothstep(.64,1.14,length(vec2(a/.74,(y-.625+.52*a*a)/.19))))*front;
  beard=max(beard,moustache)*(1.-lip);
  skin=mix(skin,vec3(.019,.01,.006)*(.1+1.18*grain),beard*(guard?.89:.23));
  vec2 eye=vec2((a-.604)/.258,(y-1.72+.055*x-.12*(a-.604))/.085);
  float rim=abs(eye.y)*1.3/(1.-.96*blink)+eye.x*eye.x;
  if(z>1.55 && rim<1.65){
    float radial=length(eye*vec2(2.48,.86));
    vec3 iris=mix(vec3(.004),guard?vec3(.135,.058,.019):vec3(.049,.105,.115),smoothstep(.35,.55,radial)*(1.-smoothstep(.78,.99,radial)));
    vec3 white=vec3(.31,.255,.21)*(1.-.6*rim);
    vec3 eyeball=mix(iris,white,smoothstep(.94,1.04,radial));
    eyeball+=vec3(.83)*(1.-smoothstep(.06,.2,length(eye*vec2(2.5,1.)-vec2(.24,.24))));
    skin=mix(skin,vec3(.016,.007,.006),1.-smoothstep(.77,1.65,rim));
    skin=mix(skin,eyeball,(1.-blink)*(1.-smoothstep(.78,1.,rim)));
  }
  diffuseColor.rgb=skin;
`;
