const {test} = require("node:test");
const assert = require("node:assert/strict");
const {chromium} = require("@playwright/test");
const {checkedPage, emulate, resize} = require("./browser-page.cjs");
const {pathToFileURL} = require("node:url");
const {join} = require("node:path");

async function open(t,probe=false) {
  const browser = await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader","--disable-partial-raster"]});
  t.after(() => browser.close());
  const page = await checkedPage(browser,{viewport:{width:1440,height:900},hasTouch:true,reducedMotion:"reduce"});
  page.setDefaultTimeout(10000);
  if (probe) await page.addInitScript(() => {
    window.framesByMode = {};
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe",({detail}) => {
      if (detail.isScene) detail.onBeforeRender = (renderer,scene,camera) => {
        const canvas = renderer.domElement;
        if (!canvas.isConnected || scene.overrideMaterial || !camera.isOrthographicCamera) return;
        const mode = canvas.id==="scene" ? "bench" : canvas.closest(".hand-stage") ? "hand" : "overlay";
        const objects = scene.children.filter(c=>c.isGroup && c.visible);
        const lines = [], meshes = [];
        for (const root of objects) root.traverse(o => {
          if (o.isLine && o.visible && o.parent.isMesh) lines.push(o);
          if (o.isMesh) meshes.push(o);
        });
        const grid = scene.children.find(o=>o.material?.uniforms?.stepMM);
        const floor = scene.children.find(o=>o.material?.isShadowMaterial);
        framesByMode[mode] = {renderer,camera,objects,meshes,
          style:lines.length ? "technical" : meshes.some(m=>m.material.isMeshStandardMaterial) ? "studio" : "silhouette",
          lines:lines.length,depth:lines.every(line=>line.material.depthTest && line.geometry.attributes.position.count),
          contours:lines.some(line=>line.geometry.attributes.secondFace?.array.some(v=>v!==0)),
          grid:grid?.visible && grid.material.uniforms.stepMM.value,
          floor:floor?.visible,shadows:mode==="overlay" ? Boolean(canvas.style.filter) : renderer.shadowMap.enabled};
      };
    });
  });
  await page.goto(pathToFileURL(require("./page-path.cjs")).href);
  await page.waitForSelector("body[data-ready=true]");
  return page;
}

const snapshot = page => page.evaluate(() => {
  const frame = framesByMode[document.body.dataset.mode];
  const {renderer,camera,objects,meshes,style,depth,lines,grid,shadows,floor} = frame;
  const canvas = renderer.domElement;
  const bounds = meshes.map(mesh => {
    if (!mesh.geometry.boundingBox) mesh.geometry.computeBoundingBox();
    const box = mesh.geometry.boundingBox.clone().applyMatrix4(mesh.matrixWorld);
    return [box.min.toArray(),box.max.toArray(),box.min.project(camera).toArray(),box.max.project(camera).toArray()];
  });
  const origin = objects[0].getWorldPosition(objects[0].position.clone()).project(camera);
  return {style,depth,lines,grid,shadows,floor,contours:frame.contours,neutral:canvas.parentNode.classList.contains("neutral-surface"),
    invariant:{bounds,origin:origin.toArray(),ppm:canvas.clientWidth/(camera.right-camera.left),
      materials:meshes.map(m=>[].concat(m.material).map(a=>[a.uuid,a.color.getHex()]))},
    resources:{...renderer.info.memory,programs:renderer.info.programs.length}};
});

const go = (page,name) => page.click('.modebar [data-mode="'+name+'"]');
const options = page => page.locator(".studio-options:visible");
async function set(page,key,value) {
  const field = options(page).locator('[data-studio="'+key+'"]');
  if (typeof value==="boolean") await field.setChecked(value);
  else await field.selectOption(value);
}
async function pick(page,frame) {
  const box = await page.locator("#scene").boundingBox();
  const [x,y] = frame.invariant.origin;
  await page.mouse.move(0,0);
  await page.mouse.move(box.x+(1+x)*box.width/2,box.y+(1-y)*box.height/2-30);
  assert.equal(await page.locator("#row-a3.linked").count(),1);
}
test("Rendering invariants preserve bounds, landmarks, picking, scale, materials and resource counts",async t => {
  const page = await open(t,true);
  for (const mode of ["bench","overlay","hand"]) {
    await go(page,mode);
    const panel = options(page);
    await panel.locator("summary").press("Enter");
    const baseline = await snapshot(page);
    assert.equal(baseline.style,"studio");
    assert.ok(baseline.shadows && !baseline.neutral && baseline.invariant.bounds.length>0);
    if (mode==="bench") assert.equal(baseline.grid,false);
    const changes = [["shadows",false],["neutral",true],["shadows",true],["neutral",false]];
    if (mode!=="hand") changes.push(["style","technical"],["style","silhouette"],["style","studio"]);
    if (mode==="bench") changes.push(["grid","coarse"],["grid","off"],["grid","fine"]);
    let warmed;
    for (let cycle=0;cycle<3;cycle++) {
      for (const [key,value] of changes) {
        await set(page,key,value);
        const frame = await snapshot(page);
        assert.deepEqual(frame.invariant,baseline.invariant,mode+" "+key);
        if (key!=="grid") assert.equal(frame[key],value);
        if (value==="technical") {
          assert.ok(frame.lines && frame.depth);
          assert.ok(frame.contours,"Curved sides need camera-facing contours as well as fixed creases");
        }
        if (mode==="bench") await pick(page,frame);
        if (!cycle && process.env.ASTRA_CAPTURES && (key==="style" || value===false))
          await page.locator(".workspace").screenshot({path:join(process.env.ASTRA_CAPTURES,
            ["studio",mode,key,value].join("-")+".png")});
      }
      const {resources} = await snapshot(page);
      if (warmed) assert.deepEqual(resources,warmed);
      warmed = resources;
    }
    await go(page,mode==="bench"?"overlay":"bench");
    await go(page,mode);
    assert.deepEqual((await snapshot(page)).invariant,baseline.invariant);
    if (mode==="bench") {
      await page.click('[data-view="angled"]');
      const angled = await snapshot(page);
      assert.equal(angled.grid,5);
      assert.equal(angled.floor,true);
      await set(page,"shadows",false);
      assert.equal((await snapshot(page)).floor,false);
      await set(page,"shadows",true);
      for (const [setting,spacing] of [["coarse",20],["off",false],["fine",5]]) {
        await set(page,"grid",setting);
        const next = await snapshot(page);
        assert.equal(next.grid,spacing);
        assert.deepEqual(next.invariant,angled.invariant);
      }
    }
  }
});

test("Neutral surface, independent shadows and inspection survive navigation and reload without leaking into grip materials",async t => {
  const page = await open(t,true);
  await go(page,"hand");
  const grip = await snapshot(page);
  const lightId = await page.locator('[data-field="light"]').inputValue();
  await go(page,"bench");
  await page.click('[data-view="angled"]');
  await options(page).locator("summary").press("Enter");
  await set(page,"style","technical");
  await set(page,"neutral",true);
  await set(page,"grid","coarse");
  await set(page,"shadows",false);
  const capture = async (selector,name) => {
    const path = process.env.ASTRA_CAPTURES && join(process.env.ASTRA_CAPTURES,"studio-"+name+".png");
    // A fractional stage origin rounds outward into the themed workspace
    // border, whose lower corners have a 5px radius. Compare the surface.
    const {x,y,width,height} = await page.locator(selector).boundingBox();
    return page.screenshot({path,clip:{x:x+5,y:y+5,width:width-10,height:height-10}});
  };
  const light = await capture("#stage","neutral-light");
  await emulate(page, {colorScheme:"dark"});
  await page.waitForSelector("html[data-theme=dark]");
  assert.ok(light.equals(await capture("#stage","neutral-dark")),"neutral view is identical across themes");
  await go(page,"overlay");
  assert.equal((await snapshot(page)).style,"technical");
  await options(page).locator("summary").click();
  assert.equal(await options(page).locator('[data-studio="shadows"]').isChecked(),false);
  await set(page,"neutral",false);
  // Hand entry deliberately takes the candidate. Keep that light constant.
  await page.selectOption("#pair-comparison",lightId); // Plan table: selector swap
  await capture(".overlay-stage","technical-dark");
  await go(page,"hand");
  const next = await snapshot(page);
  assert.equal(next.style,"studio");
  assert.equal(next.shadows,false);
  assert.equal(next.neutral,false);
  assert.deepEqual(next.invariant,grip.invariant);
  await go(page,"bench");
  await page.reload();
  await page.waitForSelector("body[data-ready=true]");
  const restored = await snapshot(page);
  assert.equal(restored.style,"technical");
  assert.equal(restored.grid,20);
  assert.equal(restored.shadows,false);
  assert.equal(restored.neutral,false);
});

test("Studio captures keep all three views within the viewport",async t => {
  const page = await open(t);
  for (const mode of ["bench","overlay","hand"]) {
    await page.click('[data-mode="'+mode+'"]');
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(page, width, height);
      for (const colorScheme of ["light","dark"]) {
        await emulate(page, {colorScheme});
        assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
        if (!process.env.ASTRA_CAPTURES) continue;
        const capture = name => page.locator(".workspace").screenshot({path:join(process.env.ASTRA_CAPTURES,
          ["studio",mode,width,name,colorScheme].join("-")+".png")});
        if (mode==="bench") {
          for (const view of ["front","angled","top"]) {
            await page.click('[data-view="'+view+'"]');
            await capture(view);
          }
        } else if (mode==="overlay") {
          for (const view of ["side","end"]) {
            await page.click('.overlay-views [data-value="'+view+'"]');
            await capture(view);
          }
        } else await capture("grip");
      }
    }
  }
});
