const { chromium } = require("playwright"),
  { buildSync } = require("esbuild"),
  assert = require("node:assert/strict");
const [, , name = "bastion", angle = "0.37", file = name + ".jpg", pitch] =
  process.argv;
const carrier = name === "bastion";
const small = ["player", "patrol", "runner", "wingman"].includes(name);
if (!small && !["bastion", "dreadnought"].includes(name)) throw Error(name);

const code = buildSync({
  stdin: {
    contents: `
import * as T from 'three';
import {RoomEnvironment} from 'three/addons/environments/RoomEnvironment.js';
import {hull} from './src/flight';
const s=new T.Scene(),model=hull(${JSON.stringify(name)});s.add(model);
const renderer=new T.WebGLRenderer({antialias:true,preserveDrawingBuffer:true});
renderer.setSize(1440,960);renderer.shadowMap.enabled=true;
renderer.shadowMap.type=T.PCFShadowMap; renderer.toneMapping=T.ACESFilmicToneMapping;
document.body.appendChild(renderer.domElement);
s.background=new T.Color(0x091322);
s.environment=new T.PMREMGenerator(renderer).fromScene(new RoomEnvironment()).texture;
s.environmentIntensity=.38;
const sun=new T.DirectionalLight(0xffebd3,3.6);sun.position.set(-6,5,4);sun.castShadow=true;
Object.assign(sun.shadow.camera,{left:-3,right:3,top:3,bottom:-3,far:18});sun.shadow.camera.updateProjectionMatrix();
sun.shadow.normalBias=.004;sun.shadow.bias=-.0002;sun.shadow.mapSize.set(2048,2048);
const rim=new T.DirectionalLight(0x7fcaff,3.5);rim.position.set(6,2,-4);
s.add(sun,rim,new T.HemisphereLight(0xbadcff,0x806553,.48));
model.rotation.set(${Number(pitch ?? (carrier ? 0.48 : 0.35))},${name === "player" ? 0 : Math.PI}+${Number(angle)},0);
const bounds=new T.Box3().setFromObject(model,true),center=bounds.getCenter(new T.Vector3()),size=bounds.getSize(new T.Vector3());
const k=Math.max(size.x/3,size.y/2)*1.08;
const camera=new T.OrthographicCamera(-1.5*k,1.5*k,k,-k,.01,50);
camera.position.copy(center);camera.position.z+=10;
window.draw=()=>{renderer.render(s,camera);return renderer.info.render;};
window.ready=()=>model.children.filter(m=>m.material?.map).every(m=>m.material.map.image?.width);
`,
    resolveDir: process.cwd(),
  },
  write: false,
  bundle: true,
}).outputFiles[0].text;
(async () => {
  const b = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const p = await b.newPage({ viewport: { width: 1440, height: 960 } });
    const errors = [];
    p.on("pageerror", (e) => errors.push(e.message));
    p.on("console", (m) => {
      if (m.type() === "error") errors.push(m.text());
    });
    await p.setContent('<body style="margin:0">');
    await p.addScriptTag({ content: code });
    await p.waitForFunction(() => window.ready?.(), null, { timeout: 5000 });
    console.log(await p.evaluate(() => window.draw()));
    await p.screenshot({ path: file, quality: 94, type: "jpeg" });
    assert.deepEqual(errors, []);
  } finally {
    await b.close();
  }
})();
