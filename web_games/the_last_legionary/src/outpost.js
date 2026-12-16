import * as T from "three";
import hero from "../assets/human/hero.json";
import guard from "../assets/human/guard.json";
import duelist from "../assets/human/duelist.json";
import bruiser from "../assets/human/bruiser.json";
import phantom from "../assets/human/phantom.json";
import warden from "../assets/human/warden.json";
import marshal from "../assets/human/marshal.json";
import { mountRosterFace } from "./rosterFaces";
import twill from "../assets/uniform/twill.json";
import { mountFace } from "./faceModel";
import { sampleMotion } from "./motion";

const V = (...p) => new T.Vector3(...p);
const bodies = {
  lead: hero,
  guard,
  duelist,
  bruiser,
  phantom,
  warden,
  marshal,
};
const cloth = new T.TextureLoader().load(twill);
cloth.wrapS = cloth.wrapT = T.RepeatWrapping;
cloth.repeat.set(5, 5);
cloth.anisotropy = 4;
const fabric = new T.MeshStandardMaterial({
  vertexColors: true,
  normalMap: cloth,
  normalScale: new T.Vector2(0.34, 0.34),
  roughness: 0.74,
  side: T.DoubleSide,
});
// Sew the suit panels in bind space so the stripes follow the skinned
// trousers and sleeves without rigid cuffs intersecting the moving legs.
fabric.onBeforeCompile = (shader) => {
  shader.vertexShader =
    "attribute vec3 trim; varying vec3 piping; varying vec3 fitted;\n" +
    shader.vertexShader.replace(
      "#include <begin_vertex>",
      "#include <begin_vertex>\n fitted=position; piping=trim;",
    );
  shader.fragmentShader =
    "varying vec3 piping; varying vec3 fitted;\n" +
    shader.fragmentShader
      .replace(
        "#include <color_fragment>",
        `#include <color_fragment>
    float h=fitted.y, w=abs(fitted.z), d=fitted.x;
    // Two directions of tension meet at a bent knee or elbow. Compute
    // the gradients before branching so quads along the seam stay smooth.
    float crease= h*119.+d*28.+3.6*sin(22.*d+17.*w+13.*h);
    float bias= h*174.-d*25.+2.*sin(34.*w-16.*h);
    float folds=sin(crease)+.46*sin(bias)+.28*sin(crease*2.);
    float bunch=exp(-pow(abs(h-.57)*8.,2.))+.55*exp(-pow(abs(h-.84)*11.,2.));
    float sleeveBend=smoothstep(.28,.38,w)*smoothstep(1.,1.2,h)*(1.-smoothstep(1.33,1.41,h));
    float tension=max(bunch,sleeveBend);
    float relief=tension*folds*.00125;
    diffuseColor.rgb*=1.+tension*(folds*.19-.09);
    if(h>.53 && h<.98){
      float panel=abs(d-.054-.015*sin(18.*h));
      float edge=1.-smoothstep(.001,.003,panel);
      diffuseColor.rgb*=1.-.53*edge*smoothstep(.138,.18,w);
    }
    if (h>.48 && h<.98 && w>.125) {
      float seam=abs(d+.003-.038*sin(7.*h));
      float strap=abs(h-.721+.23*d);
      float stitch=step(.45,fract(h*88.));
      float mask=smoothstep(.125,.204,w)*smoothstep(.48,.61,h)*(1.-smoothstep(.89,.98,h));
      vec3 finish=diffuseColor.rgb;
      finish*=1.+.18*sin(h*120.+5.*sin(25.*d))*(1.-smoothstep(.48,.91,h));
      finish=mix(finish,vec3(.012,.014,.019),1.-smoothstep(.02,.026,seam));
      finish=mix(finish,piping,1.-smoothstep(.004,.007,seam));
      if(abs(seam-.015)<.0016)finish+=.14*stitch;
      finish=mix(finish,vec3(.015,.018,.024),1.-smoothstep(.027,.03,strap));
      if(abs(strap-.019)<.002)finish+=.055;
      diffuseColor.rgb=mix(diffuseColor.rgb,finish,mask);
    }
    if(w>.27 && h>1.02 && h<1.42) {
      float hem=h-.43*(w-.29);
      float sleeve=smoothstep(1.227,1.238,hem);
      diffuseColor.rgb=mix(diffuseColor.rgb,vec3(.017,.021,.028),sleeve);
      float welt=abs(hem-1.257);
      if(welt<.017)diffuseColor.rgb*=.47;
      if(welt<.004)diffuseColor.rgb=mix(piping,diffuseColor.rgb,.3);
      if(abs(welt-.012)<.0013)diffuseColor.rgb+=.08*step(.38,fract(d*137.+w*165.));
    }`,
      )
      .replace(
        "#include <normal_fragment_maps>",
        `#include <normal_fragment_maps>
    vec3 sx=dFdx(-vViewPosition),sy=dFdy(-vViewPosition);
    vec3 r1=cross(sy,normal),r2=cross(normal,sx);
    float det=dot(sx,r1);
    normal=normalize(normal-sign(det)*(dFdx(relief)*r1+dFdy(relief)*r2)/max(abs(det),1e-10));`,
      );
};
const forms = new Map();
const point = ([x, y, z]) => V(z, y, -x);

// MakeHuman is authored facing +Z. Bake the quarter-turn into both
// the mesh and bind positions so the runtime rig can face +X.
function uniform(data, id, palette) {
  if (forms.has(data)) return forms.get(data);
  const g = new T.BufferGeometry();
  const vertices = [],
    colors = [],
    normals = [];
  const [armor, paint, , clothColor, complexion] = palette;
  const trim = [],
    piping = new T.Color(id === "guard" ? armor : paint);
  const suit = new T.Color(clothColor);
  const padding = suit.clone().multiplyScalar(0.52);
  const stripe = new T.Color(armor);
  const skin = new T.Color(id === "lead" ? 0xc48f74 : complexion);

  const bootLiner = new T.Color(0x131825);
  for (let i = 0; i < data.position.length; i += 3) {
    const [x, y, z] = data.position.slice(i, i + 3);
    const side = Math.abs(x);
    const arm = side > 0.25 && y > 1;
    const c =
      y > 1.512
        ? skin
        : y < 0.99
          ? side > 0.188 && y > 0.49
            ? suit
            : padding
          : arm
            ? padding
            : y > 1.425
              ? stripe
              : side > 0.125 || z < -0.07
                ? padding
                : suit;
    const fold = 0.003 * Math.sin(104 * y + 23 * z + 11 * x);
    const bend =
      Math.exp(-(((y - 0.56) / 0.112) ** 2)) +
      0.66 * Math.exp(-(((y - 0.845) / 0.09) ** 2));
    const gathering =
      bend *
      (0.0045 * Math.sin(121 * y + 31 * z + 17 * side) +
        0.002 * Math.sin(172 * y - 43 * z));
    const padded = y > 0.32 && (y < 1.0 || (!arm && y < 1.5));
    const depth = padded ? 1.056 + fold * 5 : 1;
    const lateral = padded ? 1.035 : 1;
    // A reinforced gusset, fitted trousers and jacket, all in the same skin.
    const front = y > 0.77 && y < 1 && side < 0.11 ? Math.min(0.116, z) : z;
    const normal = point(data.normal.slice(i, i + 3));
    normals.push(...normal.toArray());
    // Add cloth allowance and preserve the full muscle silhouette in profile.
    const ease =
      T.MathUtils.smoothstep(y, 0.24, 0.4) *
      (arm ? 0.012 : y < 0.92 ? 0.013 + gathering : 0.011);
    const neck = T.MathUtils.smoothstep(y, 1.48, 1.56);
    vertices.push(
      (front * depth + normal.x * ease) * (1 - 0.45 * neck),
      y + normal.y * ease - 0.03 * neck,
      (-x * lateral + normal.z * ease) * (1 - 0.52 * neck),
    );
    colors.push(...(y < 0.31 ? bootLiner : c).toArray());
    trim.push(...piping.toArray());
  }
  g.setAttribute("position", new T.Float32BufferAttribute(vertices, 3));
  g.setAttribute("color", new T.Float32BufferAttribute(colors, 3));
  g.setAttribute("trim", new T.Float32BufferAttribute(trim, 3));
  g.setAttribute("uv", new T.Float32BufferAttribute(data.uv, 2));
  g.setAttribute("skinIndex", new T.Uint16BufferAttribute(data.skinIndex, 4));
  g.setAttribute(
    "skinWeight",
    new T.Float32BufferAttribute(data.skinWeight, 4),
  );
  g.setIndex(data.index);
  g.setAttribute("normal", new T.Float32BufferAttribute(normals, 3));
  forms.set(data, g);
  return g;
}

export function outpostRig(rig, body, head, sides, id, palette) {
  const data = bodies[id],
    enemy = id !== "lead";
  const suit = new T.SkinnedMesh(uniform(data, id, palette), fabric);
  suit.castShadow = suit.receiveShadow = true;
  suit.frustumCulled = false;
  suit.name = id === "lead" ? "Legionary" : id === "guard" ? "Dock Guard" : id;
  rig.add(suit);
  const rest = {},
    bones = {},
    inverses = [];
  // Independent absolute bone transforms allow the action solver and the
  // capture clips to share the same foot locks and guaranteed contact frames.
  for (const { name, head } of data.bones) {
    rest[name] = point(head);
    const b = (bones[name] = new T.Bone());
    b.name = name;
    b.position.copy(rest[name]);
    inverses.push(new T.Matrix4().makeTranslation(rest[name].clone().negate()));
    suit.add(b);
  }
  suit.bind(new T.Skeleton(Object.values(bones), inverses), new T.Matrix4());
  const face = enemy ? mountRosterFace(head, id) : mountFace(head, false);
  const stretchMatrix = new T.Matrix4();
  function orient(name, next, a, b) {
    const bone = bones[name];
    const axis = rest[next].clone().sub(rest[name]);
    const target = b.clone().sub(a);
    bone.position.copy(a);
    const stretch = target.length() / axis.length();
    bone.quaternion.setFromUnitVectors(axis.normalize(), target.normalize());
    // Stretch along the segment only. Both ends meet the next joint even
    // when a long strike takes a wrist beyond the source actor's reach.
    const { x, y, z } = axis,
      k = stretch - 1;
    bone.matrixAutoUpdate = false;
    bone.matrix
      .makeRotationFromQuaternion(bone.quaternion)
      .multiply(
        stretchMatrix.set(
          1 + k * x * x,
          k * x * y,
          k * x * z,
          0,
          k * y * x,
          1 + k * y * y,
          k * y * z,
          0,
          k * z * x,
          k * z * y,
          1 + k * z * z,
          0,
          0,
          0,
          0,
          1,
        ),
      )
      .setPosition(a);
    bone.matrixWorldNeedsUpdate = true;
  }
  function spine(name) {
    const bone = bones[name];
    bone.position
      .copy(rest[name])
      .sub(rest.Hips)
      .multiplyScalar(1.075)
      .applyQuaternion(body.quaternion)
      .add(body.position);
    bone.quaternion.copy(body.quaternion);
    bone.scale.setScalar(1.075);
  }
  function update(f, t) {
    const phase = (t + (enemy ? 1.9 : 0.64)) % 3.7;
    face.material.userData.blink.value =
      f.hp <= 0
        ? 1
        : Math.max(
            1 - T.MathUtils.smoothstep(Math.abs(phase - 0.095), 0.02, 0.092),
            T.MathUtils.smoothstep(f.stun, 0, 0.16),
          );
    for (const name of ["Hips", "Spine", "Spine1", "Spine2", "Neck", "Head"])
      spine(name);
    for (const { s, arm, bracer, fist, thigh, shin, boot } of sides) {
      const side = s === 1 ? "Right" : "Left";
      const chain = (a, b, p, q) => orient(side + a, side + b, p, q);
      const origin = rest[side + "Shoulder"]
        .clone()
        .sub(rest.Hips)
        .multiplyScalar(1.075)
        .applyQuaternion(body.quaternion)
        .add(body.position);
      chain("Shoulder", "Arm", origin, arm.position);
      chain("Arm", "ForeArm", arm.position, bracer.position);
      chain("ForeArm", "Hand", bracer.position, fist.position);
      chain("UpLeg", "Leg", thigh.position, shin.position);
      chain("Leg", "Foot", shin.position, boot.position);
      for (const [key, pivot] of [
        ["Hand", fist],
        ["Foot", boot],
        ["ToeBase", boot],
      ]) {
        bones[side + key].position.copy(pivot.position);
        bones[side + key].quaternion.copy(pivot.quaternion);
        if (key === "ToeBase")
          bones[side + key].position.add(
            rest[side + key]
              .clone()
              .sub(rest[side + "Foot"])
              .applyQuaternion(boot.quaternion),
          );
      }
    }
  }
  return update;
}

export function capturedPose(f, t, u, enemy) {
  const active = f.time > 0 && (f.action === "jab" || f.action === "kick");

  const pose = sampleMotion("idle", (t * 0.36 + (enemy ? 0.45 : 0)) % 1);
  if (active) {
    const phase = u < 0.45 ? u / 0.9 : 0.5 + (u - 0.45) / 1.1;
    const clip = sampleMotion(f.action, phase);
    const amount =
      T.MathUtils.smoothstep(u, 0, 0.24) *
      (1 - T.MathUtils.smoothstep(u, 0.69, 1));
    for (const key in clip) pose[key].lerp(clip[key], amount);
  }
  return pose;
}
