const { test } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("playwright");
const { buildSync } = require("esbuild");
const { pathToFileURL } = require("node:url");

const fs = require("node:fs");
const path = require("node:path");

const notices = [
  "CREDITS.txt",
  "three-license.txt",
  "barlow-license.txt",
  "rajdhani-license.txt",
  "assets/faces/LeePerrySmith_License.txt",
  "assets/capital/parts/License.txt",
];

// Follow the page and stylesheets independently of the installer allowlist.
function runtimeFiles() {
  const files = new Set(["index.html", "Outpost Nine.html", ...notices]);
  for (const name of files) {
    if (!/\.(html|css)$/.test(name)) continue;
    const source = fs.readFileSync(name, "utf8");
    const references = name.endsWith(".html")
      ? /(?:href|src)=["']([^"']+)["']/gi
      : /(?:@import\s+|url\(\s*)["']?([^"')\s]+)/gi;
    for (const [, ref] of source.matchAll(references)) {
      if (ref.startsWith("data:")) continue;
      const file = path.join(path.dirname(name), ref.split("#")[0]);
      assert.ok(!file.startsWith("..") && !path.isAbsolute(file), ref);
      files.add(file);
    }
  }
  return files;
}

async function checkControls(page) {
  const normalize = (s) => s.replace(/\r\n/g, "\n");
  const expected = notices.map((file) => normalize(fs.readFileSync(file, "utf8")));
  for (const back of ["Back", "Escape"]) {
    await page.getByRole("button", { name: "Controls" }).click();
    const section = page.locator("main section");
    assert.equal(await section.locator("h3").textContent(), "Credits and licenses");
    assert.deepEqual((await section.locator("pre").allTextContents()).map(normalize), expected);
    assert.ok(await page.locator("main.panel").evaluate((el) => {
      el.scrollTop = el.scrollHeight;
      const last = el.querySelector("pre:last-of-type");
      const style = getComputedStyle(last);
      const bottom = last.getBoundingClientRect().bottom;
      const box = el.getBoundingClientRect();
      return el.scrollTop > 0 && /auto|scroll/.test(getComputedStyle(el).overflowY)
        && bottom > box.top && bottom <= box.bottom + 1
        && style.userSelect === "text" && el.scrollWidth <= el.clientWidth + 1;
    }));
    if (back === "Back") await page.getByRole("button", { name: back }).click();
    else await page.keyboard.press(back);
    assert.ok(await page.locator("h1").isVisible());
  }
}

async function preview(base) {
  const files = runtimeFiles();
  const resources = new Set([...files].map((file) => new URL(file, base).href));
  const allowed = (url) => /^(data|blob):/.test(url) || resources.has(url.split("#")[0]);
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const p = await browser.newPage({
      viewport: { width: 930, height: 540 },
      serviceWorkers: "block",
    });
    const errors = [];
    p.on("pageerror", (e) => errors.push(e.message));
    p.on("console", (m) => {
      if (m.type() === "error") errors.push(m.text());
    });
    const context = p.context();
    context.on("request", (r) => {
      if (!allowed(r.url())) errors.push(r.url());
    });
    context.on("requestfailed", (r) => errors.push(r.url() + " " + r.failure().errorText));
    context.on("response", (r) => {
      if (r.status() >= 400) errors.push(r.status() + " " + r.url());
    });
    await context.route("**/*", (route) =>
      allowed(route.request().url()) ? route.continue() : route.abort(),
    );
    await context.routeWebSocket("**/*", (socket) => {
      errors.push(socket.url());
      return socket.close();
    });
    await p.goto(base + "index.html");
    assert.equal(await p.title(), "The Last Legionary");
    assert.ok(await p.locator("h1").isVisible());
    const art = [...files].filter((name) => name.endsWith(".png"));
    assert.ok(art.length > 0);
    const fonts = await p.evaluate(async (images) => {
      await document.fonts.ready;
      await Promise.all(images.map(async (src) => {
        const image = new Image();
        image.src = src;
        await image.decode();
      }));
      return [...document.fonts].filter((face) => face.status === "loaded")
        .map((face) => face.family).sort();
    }, art);
    assert.deepEqual(fonts, ["Title", "UI"]);
    await checkControls(p);
    const save = JSON.stringify({ level: 2, perks: [1, 0], rank: 2 });
    await p.evaluate((s) => localStorage.setItem("legionary.v1", s), save);
    await p.goto(base + "Outpost%20Nine.html");
    await p.waitForURL("**/index.html#outpost");
    assert.equal(await p.locator("h2").textContent(), "Choose your rank");
    await p.keyboard.press("Enter");
    assert.equal(await p.locator("h2").textContent(), "Outpost Nine");
    await p.keyboard.press("Enter");
    assert.equal(await p.locator("#target").textContent(), "Dock guard");
    assert.match(await p.locator(".bars label").textContent(), /Training/);
    await p.keyboard.down("d");
    await p.waitForTimeout(480);
    await p.keyboard.up("d");
    await p.keyboard.press("j");
    await p.waitForTimeout(180);
    await p.keyboard.press("Escape");
    assert.equal(await p.locator("h2").textContent(), "Paused");
    assert.equal(
      await p.evaluate(() => localStorage.getItem("legionary.v1")),
      save,
    );
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
  }
}

async function checkFighters() {
  const browser = await chromium.launch({ channel: "chrome" });
  try {
    const p = await browser.newPage();
    const source = buildSync({
      stdin: {
        contents: `
 import { Scene,Vector3 } from "three";
 import { fighter } from "./src/fighters.js";
 import { actor } from "./src/tactics.js";
 import { stages } from "./src/campaign.js";
 export function bodies(){
   const counts=[], portraits=new Set(), inspected=new Set();
   for(const stage of stages.filter(s=>!s.flight)){
    const scene=new Scene();
    for(const enemy of [false,true]){
     const pose=fighter(scene,enemy,stage.boss,stage.mode);
     const f=actor(enemy?.75:0,100);
     for(const action of ["jab","kick","uppercut","sweep"]){
       f.action=action;
       f.duration=1;
       for(const time of [.98,.55,.18]){
         f.time=time;
         pose(f,1-time,.75);
         scene.updateMatrixWorld(true);
         scene.traverse(o=>{
           if(/-glove-?1$/.test(o.name)){
             const forearm=scene.getObjectByName(o.name.replace("glove","forearm")).parent;
             const axis=new Vector3(1,0,0).applyQuaternion(o.parent.quaternion);
             const wrist=o.parent.position.clone().sub(forearm.position).normalize();
             if(axis.dot(wrist)<.999) throw Error("wrist alignment "+o.name+" "+action);
           }
           if(o.isMesh && o.material.bumpMap && !inspected.has(o.geometry)){
             const uv=o.geometry.attributes.uv;
             for(let j=0;j<uv.count;j+=3){
               const cell=k=>Math.floor(uv.getX(k)*2)+2*Math.floor(uv.getY(k)*2);
               if(cell(j)!==cell(j+1)||cell(j)!==cell(j+2))throw Error("material seam "+o.name);
             }
             inspected.add(o.geometry);
           }
           if(!o.isSkinnedMesh)return;
           const s=o.skeleton;
           if(s.bones.length!==22)throw Error("incomplete rig");
           for(const b of s.bones) if(!b.matrixWorld.elements.every(Number.isFinite))throw Error("invalid joint "+b.name);
           const pos=o.geometry.attributes.position;
           const v=new Vector3();
           for(let j=0;j<pos.count;j+=7){
             o.getVertexPosition(j,v);
             if(!(v.length()<3))throw Error("invalid deformation "+action);
           }
         });
       }
     }
    }
    scene.traverse(o=>{if(o.name.endsWith("-face"))portraits.add(o.geometry)});
    const gloves=[];
    scene.traverse(o=>{if(/-glove-?1$/.test(o.name))gloves.push(o)});
    if(gloves.length!==4)throw Error("missing gloves "+stage.mode);
    counts.push(scene.getObjectsByProperty("isSkinnedMesh",true).length);
   }
   return {counts,opponents:portraits.size};
 }`,
        resolveDir: process.cwd(),
      },
      bundle: true,
      write: false,
      globalName: "prototypeTest",
    });
    await p.addScriptTag({ content: source.outputFiles[0].text });
    assert.deepEqual(await p.evaluate(() => prototypeTest.bodies()), {
      counts: [2, 2, 2, 2, 2, 2],
      opponents: 6,
    });
  } finally {
    await browser.close();
  }
}

module.exports = { preview, runtimeFiles };
if (require.main === module) {
  test("offline preview launches both fighters in training and leaves the campaign intact",
    () => preview(pathToFileURL(process.cwd() + "/").href));
  test("all duels use two skinned bodies, distinct opponents and valid weighted poses", checkFighters);
}
