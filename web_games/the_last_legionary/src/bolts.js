import * as T from "three";

// Stretch the ribbon along local Z and give it its full width in view space.
// The optical flare stays parallel to the sensor, including straight-on views.
export function plasmaMaterial(color, head = false, pulse = false) {
  return new T.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    depthTest: !pulse,
    side: T.DoubleSide,
    forceSinglePass: true,
    uniforms: {
      tint: { value: new T.Vector3(...color) },
      time: { value: 0 },
      fade: { value: 1 },
    },
    defines: { HEAD: head, PULSE: pulse },
    vertexShader: `
      varying vec2 p;
      void main() {
        p = uv * 2. - 1.;
        vec4 center = modelViewMatrix[3];
        float width = length(modelViewMatrix[0].xyz);
        #ifdef HEAD
          center.xy += width * p;
        #else
          vec4 axis = modelViewMatrix[2];
          vec2 projected = axis.xy;
          if (projectionMatrix[2][3] != 0.)
            projected = projected * (-center.z) + center.xy * axis.z;
          vec2 normal = length(projected) < .00001 ? vec2(0.,1.) :
            normalize(vec2(-projected.y, projected.x));
          center -= axis * uv.y;
          center.xy += width * normal * p.x;
        #endif
        gl_Position = projectionMatrix * center;
      }`,
    fragmentShader: `
      varying vec2 p;
      uniform vec3 tint;
      uniform float time, fade;
      void main() {
        #ifdef HEAD
          float r = length(p);
          float core = exp(-135. * r*r);
          float glow = exp(-5.7*r);
          float flare = exp(-64.*abs(p.y) - 3.8*abs(p.x));
          float alpha = (core + glow * 1.65 + flare * .65) * (1. - smoothstep(.75,1.,r));
        #else
          float s = .5 + .5*p.y;
          float x = p.x;
          #ifdef PULSE
            x += .022*sin(34.*s - 23.*time) + .011*sin(71.*s + 27.*time);
            float taper = 1.;
          #else
            float taper = (1. - smoothstep(.0,1.,s));
            x /= .4 + .6*taper;
          #endif
          float core = exp(-280.*x*x);
          float glow = exp(-6.*abs(x));
          float alpha = (core + glow * 1.65) * taper;
        #endif
        gl_FragColor = vec4(mix(tint, vec3(1.), smoothstep(.05,.88,core)), min(1.,alpha)*fade);
      }`,
  });
}

const quad = new T.PlaneGeometry(2, 2);
const materials = [
  [0.025, 0.78, 1],
  [1, 0.215, 0.025],
].map((color) => ({
  head: plasmaMaterial(color, true),
  trail: plasmaMaterial(color),
}));

export function bolt(scene, bad, vx = 0, vy = 0) {
  const material = materials[+bad];
  const root = new T.Group();
  root.quaternion.setFromUnitVectors(
    new T.Vector3(0, 0, 1),
    new T.Vector3(vx, vy, bad ? 12 : -48).normalize(),
  );
  const head = new T.Mesh(quad, material.head);
  const trail = new T.Mesh(quad, material.trail);
  head.scale.setScalar(bad ? 1.35 : 0.98);
  trail.scale.set(bad ? 0.85 : 0.72, 1, bad ? 1.7 : 4.4);
  trail.frustumCulled = false;
  head.renderOrder = 2;
  root.add(trail, head);
  scene.add(root);
  return root;
}

export function updateBolts(scene, t) {
  for (const { head } of materials)
    head.uniforms.fade.value = 0.964 + 0.036 * Math.sin(t * 41);
}
