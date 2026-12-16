import * as T from "three";
import { mergeGeometries } from "three/addons/utils/BufferGeometryUtils.js";

// The flight camera looks down -Z. Simulate the ejecta in world space,
// then expand their projected paths into tapered, sub-frame streaks.
const sparkVertex = `
  uniform float age;
  attribute vec4 ejecta;
  varying vec2 p;
  varying float life;
  void main(){
    vec3 velocity = ejecta.xyz;
    life = age / ejecta.w;
    p = position.xy;
    // The last instance is the short-lived bloom around the ignition.
    if(ejecta.w < 0.){
      life = -age - .0001;
      gl_Position = projectionMatrix * modelViewMatrix * vec4(p*ejecta.x, .16, 1.);
      return;
    }
    if(life >= 1.){
      gl_Position = vec4(2.,2.,2.,1.);
      return;
    }
    vec2 axis = normalize(velocity.xy);
    float width = (.013 + .022*ejecta.w) * (1. - .62*life);
    float tail = min(age, .016 + .058*ejecta.w) * (.5 - .5*p.x);
    vec3 center = velocity * (age - tail);
    center.xy += vec2(-axis.y, axis.x) * width * p.y;
    center.xy += axis * width * p.x;
    gl_Position = projectionMatrix * modelViewMatrix * vec4(center, 1.);
  }`;

const sparkPixel = `
  varying vec2 p;
  varying float life;
  void main(){
    if(life < 0.){
      float halo = exp(-4.6*length(p));
      float spike = exp(-4.*abs(p.x)-64.*abs(p.y));
      gl_FragColor = vec4(1.,.67,.32,(halo+spike)*exp(6.*life));
      return;
    }
    float head = .5 + .5*p.x;
    float edge = abs(p.y) / (.18 + .82*head);
    float strength = (1.-smoothstep(.08,1.,edge))*pow(head,1.55);
    vec3 color = mix(vec3(1.,.21,.035),vec3(1.,.96,.68),
                     head * (1.-life) * (1.25-edge));
    gl_FragColor = vec4(color, strength*(1.-smoothstep(.4,1.,life)));
  }`;

// Separate pockets of propellant ignite at different times. Advect the
// noise toward the edge of each pocket as it expands and cools.
const plumeVertex = `
  uniform float age;
  attribute vec4 pocket;
  varying vec2 p;
  varying float life;
  varying float seed;
  void main(){
    life = (age - pocket.w) / (.63 + .34*pocket.z);
    float expansion = 1. - exp(-6.*max(life,0.));
    p = position.xy;
    seed = float(gl_InstanceID)*13.17;
    float radius = pocket.z * (.28 + .67*expansion + .29*life);
    vec2 center = pocket.xy * (.23 + expansion + .45*life);
    gl_Position = projectionMatrix * modelViewMatrix *
                  vec4(center + p*radius, .05*sin(seed), 1.);
  }`;

const plumePixel = `
  varying vec2 p;
  varying float life;
  varying float seed;
  float hash(vec2 q){
    vec3 a = fract(q.xyx * vec3(.1031,.1030,.0973));
    a += dot(a,a.yzx+33.33);
    return fract((a.x+a.y)*a.z);
  }
  float noise(vec2 q){
    vec2 i = floor(q), f = fract(q);
    f = f*f*(3.-2.*f);
    return mix(mix(hash(i), hash(i+vec2(1.,0.)), f.x),
               mix(hash(i+vec2(0.,1.)),hash(i+1.),f.x), f.y);
  }
  void main(){
    if(life < 0. || life >= 1.) discard;
    float r = length(p);
    if(r>1.) discard;
    vec2 q = p*(3.9-1.5*life)+seed;
    mat2 turn = mat2(1.68,1.28,-1.28,1.68);
    float n = 0.;
    for(int i=0;i<5;i++){
      n += (noise(q)-.5)*exp2(-.81*float(i));
      q = turn*q + vec2(5.4,life*2.);
    }
    float density = .83-r+.46*n;
    float heat = clamp(.92 + n*.78 - .54*r - 1.14*life,0.,1.);
    vec3 rgb = mix(vec3(.105,.093,.105),vec3(.41,.125,.044),smoothstep(.02,.23,heat));
    rgb = mix(rgb,vec3(1.,.35,.036),smoothstep(.19,.42,heat));
    rgb = mix(rgb,vec3(1.,.82,.29),smoothstep(.39,.64,heat));
    rgb = mix(rgb,vec3(1.,.995,.90),smoothstep(.60,.89,heat));
    float alpha = smoothstep(-.17,.18,density)*(1.-smoothstep(.72,1.,r));
    alpha *= 1.-smoothstep(.32,1.,life);
    gl_FragColor = vec4(rgb,alpha);
  }`;

const quad = new T.PlaneGeometry(2, 2);
function particles(group, name, data, vertexShader, fragmentShader) {
  const geo = new T.InstancedBufferGeometry();
  geo.setIndex(quad.index.clone());
  geo.setAttribute("position", quad.attributes.position.clone());
  geo.setAttribute(
    name,
    new T.InstancedBufferAttribute(new Float32Array(data), 4),
  );
  geo.instanceCount = data.length / 4;
  const mat = new T.ShaderMaterial({
    uniforms: { age: { value: 0 } },
    vertexShader,
    fragmentShader,
    transparent: true,
    depthWrite: false,
    blending: name === "ejecta" ? T.AdditiveBlending : T.NormalBlending,
  });
  const mesh = new T.Mesh(geo, mat);
  mesh.userData.disposeOnExit = true;
  mesh.frustumCulled = false;
  mesh.renderOrder = name === "ejecta" ? 4 : 3;
  group.add(mesh);
  return mat.uniforms.age;
}

function wreckage(group, count) {
  // Torn, chamfered armor sections with a raised rib and scorched edges.
  const shape = new T.Shape();
  shape.moveTo(-0.5, -0.25);
  shape.lineTo(0.37, -0.31);
  shape.lineTo(0.51, 0.08);
  shape.lineTo(0.16, 0.12);
  shape.lineTo(0.23, 0.33);
  shape.lineTo(-0.38, 0.23);
  shape.closePath();
  const plate = new T.ExtrudeGeometry(shape, {
    depth: 0.09,
    bevelSegments: 1,
    bevelSize: 0.018,
    bevelThickness: 0.018,
  });
  const rib = new T.BoxGeometry(0.79, 0.065, 0.055)
    .toNonIndexed()
    .translate(-0.012, -0.11, 0.13);
  const geo = mergeGeometries([plate, rib]);
  const colors = [];
  for (let i = 0; i < geo.attributes.position.count; i++) {
    if (i >= plate.attributes.position.count) colors.push(1, 1, 1);
    else if (Math.abs(geo.attributes.normal.getZ(i)) < 0.8)
      colors.push(0.29, 0.16, 0.09);
    else colors.push(0.7, 0.73, 0.75);
  }
  geo.setAttribute("color", new T.Float32BufferAttribute(colors, 3));
  const mat = new T.MeshStandardMaterial({
    vertexColors: true,
    metalness: 0.69,
    roughness: 0.46,
  });
  const mesh = new T.InstancedMesh(geo, mat, count);
  mesh.frustumCulled = false;
  mesh.userData.disposeOnExit = true;
  group.add(mesh);
  const pieces = Array.from({ length: count }, (_, i) => {
    const a = i * 2.4 + Math.random() * 0.52;
    const velocity = new T.Vector3(
      Math.cos(a),
      Math.sin(a) * 0.8,
      Math.random() - 0.35,
    ).multiplyScalar(1.4 + Math.random() * 2.2);
    mesh.setColorAt(
      i,
      new T.Color([0x56677b, 0xa7b3be, 0x403733, 0xbf6528][i % 4]),
    );
    return {
      velocity,
      scale: 0.042 + 0.2 * Math.random() ** 2,
      spin: Math.random() * 13 - 6,
    };
  });
  return { mesh, pieces };
}

const transform = new T.Object3D();
function animate(burst, t) {
  const { group, start, duration, cloud, streaks, metal } = burst;
  const age = (t - start) / duration;
  cloud.value = streaks.value = age;
  if (metal) {
    const { mesh, pieces } = metal;
    mesh.material.emissive
      .setRGB(1, 0.14, 0.012)
      .multiplyScalar(2 * Math.exp(-age * 6));
    pieces.forEach(({ velocity, scale, spin }, i) => {
      transform.position.copy(velocity).multiplyScalar(age + 0.06);
      transform.rotation.set(
        i + age * spin,
        spin + age * 5,
        i * 3 + age * spin * 0.65,
      );
      const s = scale * (1 - T.MathUtils.smoothstep(age, 1.05, 1.43));
      transform.scale.set(s, s * (0.5 + (i % 3) * 0.45), s);
      transform.updateMatrix();
      mesh.setMatrixAt(i, transform.matrix);
    });
    mesh.instanceMatrix.needsUpdate = true;
  }
  group.visible = age >= 0;
  return age >= (metal ? 1.43 : 1);
}

function release({ group }) {
  group.removeFromParent();
  for (const mesh of group.children) {
    mesh.dispose?.();
    mesh.geometry.dispose();
    mesh.material.dispose();
  }
}

export function detonate(scene, x, y, z, t, size) {
  const active = (scene.userData.detonations ??= []);
  if (active.length >= 12) release(active.shift());
  const group = new T.Group();
  group.name = "detonation";
  const kill = size >= 3;
  group.position.set(x, y, z + (kill ? 0 : 0.35));
  group.scale.setScalar(kill ? size * 0.86 : 1.18 * size);
  scene.add(group);
  const sparks = [],
    lobes = [];
  for (let i = 0; i < (kill ? size * 29 : 24); i++) {
    const angle = i * 2.4 + Math.random() * 0.27;
    const speed = kill
      ? 1.3 + Math.random() ** 1.3 * 6.2
      : 1.35 + Math.random() * 2.4;
    sparks.push(
      Math.cos(angle) * speed,
      Math.sin(angle) * speed,
      Math.random() * 2.4 - 0.7,
      0.24 + Math.random() * 0.74,
    );
  }
  const capital = size >= 5;
  for (let i = 0; i < (capital ? 22 : kill ? 12 : 3); i++) {
    const a = i * 2.4;
    const r = (0.22 + Math.random() * 0.38) * (kill ? 1 : 0.35);
    lobes.push(
      Math.cos(a) * r * (capital ? 2.1 : 1),
      Math.sin(a) * r * (capital ? 1.35 : 0.76),
      (0.25 + 0.29 * Math.random()) * (kill ? 1 : 0.52),
      Math.random() * 0.19,
    );
  }
  sparks.push(kill ? 2.3 : 1.26, 0, 0, -1);
  lobes.push(0, 0, kill ? 0.87 : 0.48, 0);
  const burst = {
    group,
    start: t,
    duration: kill ? 1.08 : 0.34,
    cloud: particles(group, "pocket", lobes, plumeVertex, plumePixel),
    streaks: particles(group, "ejecta", sparks, sparkVertex, sparkPixel),
    metal: kill ? wreckage(group, size * 6) : null,
  };
  active.push(burst);
  animate(burst, t);
}

export function updateDetonations(scene, t) {
  const active = scene.userData.detonations;
  if (!active) return;
  for (let i = active.length - 1; i >= 0; i--) {
    if (animate(active[i], t)) release(active.splice(i, 1)[0]);
  }
}
