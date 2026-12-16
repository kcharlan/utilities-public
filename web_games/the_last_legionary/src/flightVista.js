import * as T from "three";

// Bake the relief once. Crater distances are measured on the unit sphere so
// rims continue across the longitude seam and stay round at the poles.
function satellite() {
  const surface = new T.SphereGeometry(1, 192, 128);
  const points = surface.attributes.position;
  const direction = new T.Vector3();
  const basins = Array.from({ length: 210 }, (_, i) => ({
    center: new T.Vector3().setFromSphericalCoords(
      1,
      Math.acos((i + 0.5) / 105 - 1),
      i * 2.39996,
    ),
    radius: 0.021 + 0.105 * Math.pow(Math.sin(i * 34.21), 12),
  }));
  for (let i = 0; i < points.count; i++) {
    direction.fromBufferAttribute(points, i);
    let elevation = 0;
    for (const { center, radius } of basins) {
      const d2 = direction.distanceToSquared(center);
      if (d2 > 1.44 * radius * radius) continue;
      const d = Math.sqrt(d2) / radius;
      elevation +=
        radius *
        (0.027 * Math.max(0, 1 - 5 * Math.abs(d - 1)) -
          0.065 * Math.max(0, 1 - d * d));
    }
    direction.multiplyScalar(1 + elevation);
    points.setXYZ(i, direction.x, direction.y, direction.z);
  }
  surface.computeVertexNormals();
  return new T.Mesh(
    surface,
    new T.ShaderMaterial({
      uniforms: {
        sun: { value: new T.Vector3() },
        tint: { value: new T.Color() },
      },
      vertexShader: `
        varying vec3 n,p,v;
        void main(){
          p=position;
          n=mat3(modelMatrix)*normal;
          vec4 world=modelMatrix*vec4(position,1.);
          v=cameraPosition-world.xyz;
          gl_Position=projectionMatrix*viewMatrix*world;
        }`,
      fragmentShader: `
        varying vec3 n,p,v;
        uniform vec3 sun,tint;
        float hash(vec3 q){
          q=fract(q*.1031);
          q+=dot(q,q.zyx+31.32);
          return fract((q.x+q.y)*q.z);
        }
        float terrain(vec3 q){
          vec3 a=floor(q),f=fract(q);
          f=f*f*(3.-2.*f);
          const vec3 x=vec3(1,0,0),y=vec3(0,1,0),z=vec3(0,0,1);
          return mix(mix(mix(hash(a),hash(a+x),f.x),mix(hash(a+y),hash(a+x+y),f.x),f.y),
                     mix(mix(hash(a+z),hash(a+x+z),f.x),mix(hash(a+y+z),hash(a+1.),f.x),f.y),f.z);
        }
        void main(){
          vec3 normal=normalize(n);
          float ndl=dot(normal,sun);
          float edge=pow(max(0.,1.-dot(normal,normalize(v))),3.);
          float rock=terrain(p*5.)*.58+terrain(p*14.)*.29+terrain(p*33.)*.22+terrain(p*92.)*.26;
          vec3 albedo=mix(vec3(.19,.2,.25),vec3(.75,.73,.7),smoothstep(.35,.93,rock));
          vec3 radiance=albedo*tint*pow(max(0.,ndl),.62);
          radiance+=vec3(.006,.011,.024)+tint*edge*(.044+.54*max(0.,ndl));
          gl_FragColor=vec4(radiance,1.);
          #include <tonemapping_fragment>
          #include <colorspace_fragment>
        }`,
    }),
  );
}

// One draw for the spine, articulated radiator banks, panel seams and ports.
function relay() {
  const sections = [];
  const part = (x, y, z, w, h, d, color) =>
    sections.push([
      new T.Matrix4().makeScale(w, h, d).setPosition(x, y, z),
      new T.Color(color),
    ]);
  part(0, 0, 0, 0.42, 14, 0.42, 0x46414a);
  part(0, 0, 0, 0.08, 19, 0.08, 0x818590);
  for (const side of [-1, 1]) {
    part(0, side * 5.8, 0, 0.94, 1.8, 0.96, 0x555051);
    part(0, side * 6.45, 0, 1, 0.12, 1, 0xd69962);
    for (const row of [-3, 0, 3]) {
      part(0, row, 0, 1.3, 1.45, 1.35, 0x575560);
      part(side * 3.8, row, 0, 7, 0.13, 0.26, 0x726052);
      for (let i = 0; i < 9; i++) {
        const x = side * (1.73 + i * 0.65);
        part(x, row, 0, 0.61, 2.04, 0.1, i % 3 ? 0x142038 : 0x1c293e);
      }
    }
  }
  const mesh = new T.InstancedMesh(
    new T.BoxGeometry(),
    new T.MeshLambertMaterial({ emissive: 0x080d19 }),
    sections.length,
  );
  sections.forEach(([matrix, color], i) => {
    mesh.setMatrixAt(i, matrix);
    mesh.setColorAt(i, color);
  });
  return mesh;
}

// The renderer clears the previous scene on each launch. Reattach these two
// fixed assets just like the flight debris, without allocating per replay.
let moon, station;
export function flightVista(scene, mode) {
  const mirrored = mode === "gates";
  const lunar = mirrored || mode === "flight" || mode === "escort";
  const industrial = mode === "fortress" || mode === "boss";
  if (lunar) {
    moon ??= satellite();
    moon.position.set(mirrored ? -99 : 99, mode === "escort" ? 13 : 21, -170);
    moon.scale.setScalar(mirrored ? 22 : mode === "escort" ? 9 : 16);
    const { sun, tint } = moon.material.uniforms;
    sun.value.set(mirrored ? 1 : -1, -0.28, -0.28).normalize();
    tint.value.set(mirrored ? 0xeacaff : 0xd6eaff);
    scene.add(moon);
  }
  const hasRelay = industrial || mode === "escort" || mode === "belt";
  if (hasRelay) {
    station ??= relay();
    station.position.set(mode === "belt" ? 72 : -72, industrial ? 4 : 9, -100);
    station.scale.setScalar(
      mode === "fortress" ? 1.7 : mode === "belt" ? 0.64 : 1,
    );
    scene.add(station);
  }
  return (t) => {
    if (lunar) moon.rotation.y = (mirrored ? 2 : 0) + t * 0.005;
    if (hasRelay) {
      station.rotation.set(
        0.24,
        0.52 + 0.15 * Math.sin(t * 0.045),
        (industrial ? -0.4 : 0.72) + t * 0.012,
      );
      station.position.y = (industrial ? 4 : 9) + 2 * Math.sin(t * 0.065);
    }
  };
}
