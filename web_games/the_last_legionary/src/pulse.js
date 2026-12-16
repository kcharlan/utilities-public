import { plasmaMaterial } from "./bolts";
import * as T from "three";

const duration = 0.8;

export function pulseImpact(shield, multiplier) {
  const power = 7 * multiplier;
  return {
    shieldHits: Math.min(shield, Math.floor(power)),
    damage: Math.max(0, power - shield),
  };
}

// Use normal alpha so the colored edges retain contrast even over a white sky.
const overlay = { transparent: true, depthTest: false, depthWrite: false };

function wave(position, impact) {
  const material = new T.ShaderMaterial({
    ...overlay,
    uniforms: {
      fade: { value: 1 },
      age: { value: 0 },
      impact: { value: impact },
    },
    vertexShader: `
      varying vec2 point;
      void main() {
        point = uv * 2. - 1.;
        gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.);
      }`,
    fragmentShader: `
      varying vec2 point;
      uniform float fade, age;
      uniform bool impact;
      void main() {
        float r = length(point);
        float angle = atan(point.y,point.x+.00001);
        float turbulence = sin(angle*19.+age*12.)*.007 + sin(angle*37.-age*14.)*.004;
        float rim = abs(r - .80 - turbulence);
        float wake = abs(r - .705 + turbulence*2.);
        vec3 cyan = vec3(.02, .80, 1.);
        vec3 gold = vec3(1., .53, .055);
        vec3 color = impact ? gold : cyan;
        float alpha = exp(-rim*14.)*.9 + exp(-rim*75.);
        float filament = exp(-wake*60.)*(.45+.3*cos(8.*angle+age*10.));
        alpha += filament;
        float heat = exp(-rim*rim*16500.);
        if (impact) {
          float ray = pow(abs(cos(27.*angle+sin(11.*angle)*4.)), 12.);
          float flash = exp(-r*5.);
          alpha += (flash*2.6 + ray*exp(-r*2.))*(1.-age);
          heat += flash*1.9;
        }
        alpha *= 1. - smoothstep(.9, 1., r);
        color = mix(color,vec3(1.),min(1.,heat));
        gl_FragColor = vec4(color, min(1., alpha) * fade);
      }`,
  });
  const mesh = new T.Mesh(new T.PlaneGeometry(2, 2), material);
  mesh.position.copy(position);
  mesh.renderOrder = 5;
  return mesh;
}

function beam(from, to) {
  const direction = new T.Vector3().subVectors(from, to);
  const mesh = new T.Mesh(
    new T.PlaneGeometry(2, 2),
    plasmaMaterial([0, 0.73, 1], false, true),
  );
  mesh.position.copy(from);
  mesh.scale.set(1.12, 1, direction.length());
  mesh.quaternion.setFromUnitVectors(
    new T.Vector3(0, 0, 1),
    direction.normalize(),
  );
  mesh.frustumCulled = false;
  mesh.renderOrder = 3;
  return mesh;
}

export function pulse(scene, from, to, t) {
  const origin = wave(from, false);
  const burst = wave(to, true);
  const channel = beam(from, to);
  const flash = new T.Mesh(
    new T.PlaneGeometry(2, 2),
    plasmaMaterial([0.05, 0.8, 1], true, true),
  );
  flash.position.copy(from);
  flash.scale.setScalar(1.95);
  flash.renderOrder = 4;
  const parts = [origin, burst, channel, flash];
  for (const mesh of parts) mesh.userData.disposeOnExit = true;
  scene.add(...parts);
  (scene.userData.pulses ??= []).push({
    t,
    origin,
    burst,
    channel,
    flash,
    parts,
  });
  updatePulse(scene, t);
}

export function updatePulse(scene, t) {
  const pulses = scene.userData.pulses;
  if (!pulses?.length) return;
  scene.userData.pulses = pulses.filter((effect) => {
    const { origin, burst, channel, flash, parts } = effect;
    if (t >= effect.t + duration) {
      for (const mesh of parts) {
        mesh.removeFromParent();
        mesh.geometry.dispose();
        mesh.material.dispose();
      }
      return false;
    }
    const age = (t - effect.t) / duration;
    const expansion = 1 - (1 - age) ** 2;
    origin.scale.setScalar(1.1 + expansion * 6);
    burst.scale.setScalar(1.4 + expansion * (scene.userData.boss ? 8 : 5));
    burst.rotation.z = expansion * 0.5;
    const fade = 1 - T.MathUtils.smoothstep(age, 0.32, 1);
    origin.material.uniforms.fade.value = burst.material.uniforms.fade.value =
      fade;
    origin.material.uniforms.age.value = burst.material.uniforms.age.value =
      age;
    channel.material.uniforms.time.value = t;
    flash.material.uniforms.fade.value = channel.material.uniforms.fade.value =
      1 - T.MathUtils.smoothstep(age, 0.12, 0.62);
    return true;
  });
}
