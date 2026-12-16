import * as T from "three";
import { Reflector } from "three/addons/objects/Reflector.js";

// Key, reflected light, backlight, haze, airborne particles.
const looks = {
  duel: [0xffe0bc, 0x66aeff, 0x8edbff, 0x8ebfff, 0xffedc9],
  duelist: [0xc8ecff, 0x77bdde, 0xb2ffff, 0x9cd6e4, 0xcff6ff],
  bruiser: [0xffd1ac, 0xf36730, 0xff9d45, 0x883a21, 0xff9b39],
  phantom: [0xddd6ff, 0xbd65ff, 0x72caff, 0x9875ce, 0xb5ceff],
  warden: [0xffe1ae, 0xffb763, 0xffe7a3, 0xc79654, 0xffe0a8],
  marshal: [0xffc7a2, 0xff6535, 0xffab60, 0x9a5940, 0xff996b],
};
export function arenaLight(mode) {
  return looks[mode] || looks.duel;
}

let mirror;
function polishedDeck(strength) {
  if (!mirror) {
    const shader = Reflector.ReflectorShader;
    mirror = new Reflector(new T.PlaneGeometry(28, 6), {
      textureWidth: 512,
      textureHeight: 288,
      multisample: 0,
      clipBias: 0.001,
      shader: {
        ...shader,
        uniforms: {
          ...shader.uniforms,
          strength: { value: 0 },
          time: { value: 0 },
        },
        vertexShader: `
          uniform mat4 textureMatrix;
          varying vec2 deck;
          varying vec4 vUv;
          void main(){
            deck=position.xy;
            vUv=textureMatrix*vec4(position,1.);
            gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);
          }`,
        fragmentShader: `
          uniform sampler2D tDiffuse;
          uniform float strength,time;
          varying vec2 deck;
          varying vec4 vUv;
          void main(){
            vec2 uv=vUv.xy/vUv.w;
            float grain=fract(52.982*fract(dot(gl_FragCoord.xy,vec2(.06711,.00584))));
            vec2 delta=vec2(.0007,.0035);
            uv.y+=(grain-.5)*.009;
            float ripple=0.;
            if(strength>.3){
              vec2 cell=floor(deck*4.);
              float seed=fract(sin(dot(cell,vec2(14.2,78.3)))*839.37);
              float life=fract(time*1.63+seed);
              vec2 local=fract(deck*4.)-.5+vec2(seed-.5,fract(seed*31.)-.5)*.39;
              float wave=length(local)-life*.42;
              ripple=(1.-smoothstep(.0,.054,abs(wave)))*(1.-life)*step(.65,seed);
              uv.y+=.014*ripple;
            }
            vec4 c=texture2D(tDiffuse,uv)*.4;
            for(int i=1;i<=2;i++){
              vec2 d=float(i)*delta;
              c+=.15*(texture2D(tDiffuse,uv-d)+texture2D(tDiffuse,uv+d));
            }
            gl_FragColor=vec4(c.rgb/max(.01,c.a)+ripple*vec3(.17,.21,.3),strength*c.a+.22*ripple);
            #include <tonemapping_fragment>
            #include <colorspace_fragment>
          }`,
      },
    });
    mirror.rotation.x = -Math.PI / 2;
    mirror.position.y = 0.001;
    mirror.material.transparent = true;
    mirror.material.depthWrite = false;
    mirror.name = "polished-deck";
  }
  mirror.material.uniforms.strength.value = strength;
  return mirror;
}

// Wind-driven particles in world space, all in one draw call.
function drift(mode, clock, color) {
  const rain = mode === "phantom",
    snow = mode === "duelist",
    hot = mode === "bruiser";
  const count = rain ? 1700 : snow ? 720 : hot ? 310 : 125;
  const g = new T.InstancedBufferGeometry().copy(new T.PlaneGeometry(2, 2));
  g.instanceCount = count;
  const seeds = new Float32Array(count * 4);
  for (let i = 0; i < seeds.length; i++) {
    const sample = (i + 19) * 0.75487766 + Math.sin(i * 23.78) * 132.12;
    seeds[i] = sample - Math.floor(sample);
  }
  g.setAttribute("seed", new T.InstancedBufferAttribute(seeds, 4));
  const mat = new T.ShaderMaterial({
    uniforms: {
      time: clock,
      tint: { value: new T.Color(color) },
      speed: { value: rain ? -6.8 : snow ? -0.53 : hot ? 0.73 : 0.078 },
      size: {
        value: new T.Vector2(
          rain ? 0.003 : snow ? 0.012 : hot ? 0.009 : 0.008,
          rain ? 0.081 : snow ? 0.014 : hot ? 0.019 : 0.008,
        ),
      },
      opacity: { value: rain ? 0.32 : snow ? 0.72 : hot ? 1 : 0.52 },
    },
    transparent: true,
    depthWrite: false,
    blending: T.AdditiveBlending,
    vertexShader: `
      uniform float time,speed,opacity;
      uniform vec2 size;
      attribute vec4 seed;
      varying vec2 p;
      varying float amount;
      void main(){
        float age=fract(seed.y+time*speed*(.55+seed.w*.55)/4.);
        vec3 center=vec3(seed.x*13.-6.5,age*4.,seed.z*5.-3.7);
        bool rain=speed < -2.;
        float drift=rain?.9:.19;
        center.x=mod(center.x+6.5+time*drift+.19*sin(seed.y*49.+time*1.45),13.)-6.5;
        p=position.xy;
        vec2 offset=p*size*(.45+seed.w);
        offset.x-=offset.y*(rain?.19:.12);
        center.xy+=offset;
        amount=opacity*(.4+.6*seed.w)*smoothstep(0.,.07,age)*(1.-smoothstep(.8,1.,age));
        if(center.z>-.4)amount*=.4;
        gl_Position=projectionMatrix*modelViewMatrix*vec4(center,1.);
      }`,
    fragmentShader: `
      varying vec2 p;
      varying float amount;
      uniform vec3 tint;
      void main(){
        gl_FragColor=vec4(tint,amount*(1.-smoothstep(.05,1.,length(p))));
        #include <colorspace_fragment>
      }`,
  });
  const mesh = new T.Mesh(g, mat);
  mesh.name = "drift-" + mode;
  mesh.frustumCulled = false;
  mesh.userData.disposeOnExit = true;
  return mesh;
}

function mist(clock, tint, mode) {
  const mat = new T.ShaderMaterial({
    transparent: true,
    depthWrite: false,
    uniforms: {
      time: clock,
      tint: { value: new T.Color(tint) },
      density: {
        value: mode === "duelist" ? 0.68 : mode === "warden" ? 0.21 : 0.43,
      },
    },
    vertexShader: `
      varying vec2 v;
      void main(){v=uv;gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}
    `,
    fragmentShader: `
      varying vec2 v;
      uniform float time,density;
      uniform vec3 tint;
      float hash(vec2 p){
        vec3 h=fract(vec3(p.xyx)*vec3(.1031,.103,.0973));
        h+=dot(h,h.yzx+33.33);
        return fract((h.x+h.y)*h.z);
      }
      float noise(vec2 p){
        vec2 a=floor(p),f=fract(p);
        f=f*f*(3.-2.*f);
        return mix(mix(hash(a),hash(a+vec2(1,0)),f.x),mix(hash(a+vec2(0,1)),hash(a+1.),f.x),f.y);
      }
      void main(){
        vec2 p=v*vec2(17.,4.);
        float n=noise(p-vec2(time*.072,0.))*.52+noise(p*2.8-vec2(time*.15,time*.05))*.33+noise(p*6.-time*.14)*.15;
        float a=density*smoothstep(.14,.78,n)*(1.-smoothstep(.12,.98,v.y))*smoothstep(0.,.14,v.y);
        gl_FragColor=vec4(tint,a);
        #include <colorspace_fragment>
      }`,
  });
  const mesh = new T.Mesh(new T.PlaneGeometry(30, 2.7), mat);
  mesh.position.set(0, 0.8, -4.6);
  mesh.userData.disposeOnExit = true;
  return mesh;
}

export function atmosphere(scene, mode, sky) {
  const [, , , haze, dust] = arenaLight(mode);
  const clock = { value: 0 };
  const amount = { phantom: 0.34, warden: 0.23, duelist: 0.135 }[mode];
  if (amount) scene.add(polishedDeck(amount));
  scene.add(drift(mode, clock, dust), mist(clock, haze, mode));
  const reduce = matchMedia("(prefers-reduced-motion: reduce)");
  const rim = scene.userData.rim;
  const lights = [];
  for (const side of [-1, 1]) {
    const light = new T.PointLight(
      mode === "bruiser" ? 0xff560d : arenaLight(mode)[1],
      mode === "bruiser" ? 3.1 : 1.15,
      3.65,
    );
    light.position.set(side * 3.48, 0.68, -2.29);
    lights.push(light);
    scene.add(light);
  }
  return (time, camera) => {
    const t = reduce.matches ? 0 : time;
    clock.value = t;
    if (amount) mirror.material.uniforms.time.value = t;
    if (mode === "bruiser") {
      rim.intensity = 1.85 + 0.16 * Math.sin(7 * t) + 0.13 * Math.cos(13 * t);
      for (const light of lights)
        light.intensity =
          3.1 +
          0.6 * Math.cos(t * 11 + light.position.x) +
          0.36 * Math.sin(17 * t);
    }
    sky.style.setProperty(
      "--pan-x",
      reduce.matches ? "0px" : (-camera.position.x * 1.18).toFixed(2) + "%",
    );
    sky.style.setProperty(
      "--pan-y",
      reduce.matches ? "0px" : ((camera.position.y - 2) * 2.3).toFixed(2) + "%",
    );
  };
}
