const { chromium } = require("playwright");
const { buildSync } = require("esbuild");
(async () => {
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const page = await browser.newPage({
      viewport: { width: 1680, height: 322 },
    });
    const errors = [];
    page.on("console", (m) => {
      if (m.type() === "error") errors.push(m.text());
    });
    page.on("pageerror", (e) => errors.push(e.message));
    await page.setContent(
      `<style>body{margin:0;background:radial-gradient(ellipse at top,#38516a,#0a1421 74%)}footer{position:absolute;top:260px;width:100%;display:flex;border-top:2px solid #d8b16a;background:#09131f;color:#ebd7ab;font:600 16px/60px Arial;letter-spacing:2px;text-transform:uppercase;text-align:center}span{flex:1}</style><footer>${["Legionary", "Dock Guard", "Sera Vale", "Drax Orin", "The Phantom", "Warden Sol", "Marshal Voss"].map((n) => "<span>" + n + "</span>").join("")}</footer>`,
    );
    await page.addScriptTag({
      content: buildSync({
        stdin: {
          contents: `
 import * as T from "three";
 import {mountFace} from "./src/faceModel.js";
 import {mountRosterFace} from "./src/rosterFaces.js";
 const r=new T.WebGLRenderer({antialias:true,alpha:true});r.setSize(1680,260);document.body.appendChild(r.domElement);
 const s=new T.Scene(),cam=new T.OrthographicCamera(-.127,.127,.1376,-.1376,.01,10);
 cam.position.set(0,.091,1);
 const rim=new T.DirectionalLight(0x9adbff,3);rim.position.set(-1,1,-1);s.add(rim);
 s.add(new T.HemisphereLight(0xffffff,0xffcca0,1.5));
 const lamp=new T.DirectionalLight(0xfff4ea,2.2);
 lamp.position.set(1,1,2);s.add(lamp);
 const heads=[];
 for(const id of [null,"guard","duelist","bruiser","phantom","warden","marshal"]){const g=new T.Group();s.add(g);g.rotation.y=-.89;heads.push(id?mountRosterFace(g,id):mountFace(g,false));}
 function frame(){
   r.setScissorTest(true);
   s.children.filter(o=>o.isGroup).forEach((group,i,groups)=>{
     groups.forEach(g=>g.visible=g===group);
     r.setScissor(i*240,0,240,260);r.setViewport(i*240,0,240,260);
     r.render(s,cam);
   });
   if(heads.every(h=>h.material.map.image?.width ) && heads[0].material.normalMap.image?.width){
     if(heads.some(h=>!h.material.map.flipY||h.material.normalMap?.flipY===false))throw Error("Scan UVs require vertically flipped textures");
     window.ready=true;
   }
   requestAnimationFrame(frame);
 }
 frame();
 `,
          resolveDir: process.cwd(),
        },
        bundle: true,
        write: false,
      }).outputFiles[0].text,
    });
    await page.waitForFunction(() => window.ready, null, { timeout: 5000 });
    await page.screenshot({ path: "assets/faces/preview.png" });
    if (errors.length) throw Error(errors.join("\n"));
  } finally {
    await browser.close();
  }
})();
