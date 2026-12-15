const {test} = require("node:test");
const assert = require("node:assert/strict");
const {chromium} = require("@playwright/test");
const {checkedPage, collapsePanel, emulate, idle, resize} = require("./browser-page.cjs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const key = "pocket-gauge.workspace.v1";
const ready = page => page.waitForSelector("body[data-ready]");
const read = async page => {
  await idle(page);
  return page.evaluate(key=>JSON.parse(localStorage.getItem(key)),key);
};
async function open(t,fallback=false,file=require("./page-path.cjs")) {
  const browser = await chromium.launch({channel:"chrome",args:[fallback?"--disable-webgl":"--enable-unsafe-swiftshader"]});
  t.after(()=>browser.close());
  const page = await checkedPage(browser,{viewport:{width:1440,height:900},hasTouch:true,reducedMotion:"reduce"});
  page.setDefaultTimeout(7000);
  await page.addInitScript(()=>{
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe",({detail})=>{
      if (detail.isScene && !window.benchScene) window.benchScene = detail;
    });
    localStorage.setItem("astra-hand-fit","{}");
  });
  await page.goto(pathToFileURL(file).href);
  await ready(page);
  return page;
}
const submit = p=>p.click("#reference-dialog [type=submit]");
const extents = (p,id)=>p.evaluate(id=>{
  const object = benchScene.getObjectByName(id);
  object.updateMatrixWorld(true);
  const lo = [Infinity,Infinity,Infinity], hi = lo.map(n=>-n);
  object.traverse(child=>{
    if (!child.isMesh) return;
    const points = child.geometry.attributes.position, v = object.position.clone();
    for (let i=0; i<points.count; i++) {
      v.fromBufferAttribute(points,i).applyMatrix4(child.matrixWorld).toArray().forEach((x,j)=>{
        lo[j]=Math.min(x,lo[j]); hi[j]=Math.max(x,hi[j]);
      });
    }
  });
  return {size:hi.map((x,i)=>x-lo[i]),center:hi.map((x,i)=>(x+lo[i])/2)};
},id);
function close(actual,expected) {
  for (const [index,value] of expected.entries())
    assert.ok(Math.abs(value-actual[index])<.0001,actual+" vs "+expected);
}
test("Reference transforms preserve exact mesh extents, center, tick pitch, picking and physical ratios",async t=>{
  const p = await open(t);
  const initial = await read(p);
  for (const [id,expected] of Object.entries({"cell-aaa":[10.5,44.5,10.5],"cell-aa":[14.5,50.5,14.5],
    "cell-18650":[18,65,18],card:[85.6,53.98,.76],ruler:[150,20,2]})) {
    assert.equal(initial.visibility[id],false);
    assert.equal(initial.placements[id].placed,false);
    close((await extents(p,id)).size,expected);
  }
  const ticks = await p.evaluate(()=>{
    let values;
    benchScene.getObjectByName("ruler").traverse(node=>{
      if (node.isLineSegments) values=Array.from(node.geometry.attributes.position.array);
    });
    return values;
  });
  assert.equal(ticks.length,151*6);
  for (let i=0;i<=150;i++) assert.equal(ticks[i*6],i-75);
  await p.click("#row-a3 .isolate");
  await p.click("#row-a3 .eye");
  await p.click("#ref-coin");
  await p.click("#ref-ruler");
  assert.equal(await p.innerText("#count"),"0 of 10");
  assert.ok(await p.isHidden("#empty"));
  const before = await extents(p,"ruler");
  await p.click("#turn-ruler");
  const after = await extents(p,"ruler");
  close(after.center,before.center);
  close(after.size,[20,150,2]);
  for (const [width,height] of [[1440,900],[1024,768]]) {
    await resize(p, width, height);
    // Ruling (Task 2 "Heights"): default panel shrinks the stage; collapse it so this geometry check runs on a full-height stage.
    await collapsePanel(p);
    await p.click("#fit");
    const s = await read(p), rect = await p.locator("#stage").boundingBox();
    const ratio = rect.height/s.bench.height;
    assert.ok(Math.abs((await p.locator("#scale").boundingBox()).width-20*ratio)<1);
    assert.ok(150*ratio<=rect.height-31 && 150*ratio>rect.height*.75);
  }
  await p.click("[data-bench=arrange]");
  const canvas = await p.locator("#scene").boundingBox();
  const x=canvas.x+canvas.width/2, y=canvas.y+canvas.height*.3;
  await p.mouse.click(x,y);
  assert.ok(await p.isVisible("#ref-ruler.bench-selected"));
  await p.keyboard.press("ArrowRight");
  assert.deepEqual((await read(p)).placements.ruler.origin,[1,0,0]);
  await p.mouse.move(x,y); await p.mouse.down();
  await p.mouse.move(x+40,y+10,{steps:3}); await p.mouse.up();
  const moved = await read(p);
  assert.ok(moved.placements.ruler.origin[0]>1);
  await p.click("#ref-ruler");
  await p.click("#ref-ruler");
  await p.click("[data-mode=overlay]");
  await p.click("[data-mode=bench]");
  await p.reload(); await ready(p);
  assert.deepEqual((await read(p)).placements.ruler,moved.placements.ruler);
  close((await extents(p,"ruler")).size,[20,150,2]);
  await p.click("#turn-card");
  await p.click("#ref-card");
  const card = await extents(p,"card");
  close([card.center[0]-53.98/2],[moved.placements.ruler.origin[0]+10+24]);
  assert.deepEqual((await read(p)).placements.ruler,moved.placements.ruler);
  await p.click("[data-bench=reset]");
  const reset = await read(p);
  assert.deepEqual(reset.placements,initial.placements);
  assert.deepEqual(reset.visibility,initial.visibility);
  close((await extents(p,"ruler")).size,[150,20,2]);
});
test("Restore lineup uses creation bounds after turning the coin and resizing the Bench hand",async t=>{
  const p = await open(t);
  const fresh = await read(p);
  await p.click("#turn-coin");
  await p.click("#edit-hand");
  await p.fill("#reference-length","215");
  await submit(p);
  const edited = await read(p);
  assert.equal(edited.placements.coin.quarterTurns,1);
  assert.equal(edited.benchHandLength,215);
  await p.click("[data-bench=reset]");
  const reset = await read(p);
  assert.equal(reset.benchHandLength,215);
  assert.deepEqual(reset.placements,fresh.placements);
});
test("Bench hand scales uniformly and one editable reference keeps its canonical measurements and turn",async t=>{
  const p = await open(t);
  const grip = ()=>p.evaluate(()=>localStorage.getItem("pocket-gauge.hand.v1"));
  const personal = await grip(), hand = (await extents(p,"hand")).size;
  await p.click("#edit-hand");
  for (const value of ["119.99","241",""]) {
    await p.fill("#reference-length",value); await submit(p);
    assert.ok(await p.isVisible("#reference-error"));
  }
  for (const mm of [120,240]) {
    if (mm===240) await p.click("#edit-hand");
    await p.fill("#reference-length",String(mm)); await submit(p);
    close((await extents(p,"hand")).size,hand.map(x=>x*mm/180));
    close([(await extents(p,"hand")).size[1]],[mm]);
  }
  assert.equal(await grip(),personal);
  await p.click("#edit-reference");
  const name = "<img src=x onerror=alert(1)>";
  for (const [field,value] of Object.entries({name,width:1,height:500,depth:17.000009})) {
    await p.fill("#reference-"+field,""+value);
  }
  for (const [field,value] of [["name","  "],["name","a".repeat(61)],["width",".99"],["height","501"],["depth",""]]) {
    const input = p.locator("#reference-"+field), initial = await input.inputValue();
    await input.fill(value); await submit(p);
    assert.ok(await p.isVisible("#reference-error"));
    await input.fill(initial);
  }
  await submit(p);
  assert.equal(await p.innerText("#ref-custom-box strong"),name);
  const created = await read(p);
  assert.deepEqual(created.placements["custom-box"],{origin:[0,0,0],placed:false,quarterTurns:0});
  await p.click("#ref-custom-box");
  await p.click("#turn-custom-box");
  close((await extents(p,"custom-box")).size,[500,1,17.000009]);
  await p.click("[data-unit=in]");
  await p.click("#edit-reference");
  await p.fill("#reference-name","  New size  ");
  await p.fill("#reference-width","1.125");
  await submit(p);
  const modified = await read(p);
  assert.deepEqual(modified.customReference,{name:"New size",width:1.125*25.4,height:500,depth:17.000009});
  assert.equal(modified.order.length,10);
  assert.equal(await p.locator("#measurements tr").count(),10);
  await p.reload(); await ready(p);
  close((await extents(p,"custom-box")).size,[500,1.125*25.4,17.000009]);
  await p.click("[data-bench=reset]");
  const reset = await read(p);
  assert.equal(reset.benchHandLength,240);
  assert.deepEqual(reset.customReference,modified.customReference);
  assert.deepEqual(reset.placements["custom-box"],created.placements["custom-box"]);
  assert.equal(reset.visibility["custom-box"],false);
  await p.click("#edit-reference");
  await p.fill("#reference-width",String(1/25.4));
  await submit(p);
  assert.equal((await read(p)).customReference.width,1);
});
test("A failed Bench hand mesh leaves reference dimensions available",async t=>{
  const {mkdtempSync,readFileSync,writeFileSync,rmSync} = require("node:fs");
  const dir = mkdtempSync(resolve(require("node:os").tmpdir(),"reference-mesh-"));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const file = resolve(dir,"mesh.html");
  writeFileSync(file,readFileSync(require("./page-path.cjs"),"utf8")
    .replace("function pu(){",'function pu(){throw Error("Hand mesh unavailable");'));
  const p = await open(t,false,file);
  assert.match(await p.innerText("#empty"),/unavailable/);
  await p.click("#ref-hand");
  await p.click("#ref-card");
  const s = await read(p);
  close([s.placements.card.origin[0]-s.placements.hand.origin[0]],[138.4573211669922/2+24+85.6/2]);
});
test("Reference fallback keeps text controls, disables 3D turns and validates hidden records",async t=>{
  const p = await open(t,true);
  assert.ok(await p.isDisabled("#turn-card"));
  await p.click("#ref-card");
  await p.click("#ref-ruler");
  const scene = await read(p);
  close([scene.placements.ruler.origin[0]-scene.placements.card.origin[0]],[85.6/2+24+75]);
  for (const mutate of [
    s=>s.placements.hand.quarterTurns=4, s=>s.placements.coin.quarterTurns=1.1,
    s=>delete s.placements["cell-aaa"].quarterTurns, s=>s.placements.a3.quarterTurns=1,
    s=>s.benchHandLength="180",s=>s.benchHandLength=119,
    s=>s.customReference={name:"Box",width:2,height:3,depth:4},
    s=>delete s.customReference,
  ]) {
    const invalid = structuredClone(scene);
    mutate(invalid);
    await p.evaluate(([key,data])=>localStorage.setItem(key,JSON.stringify(data)),[key,invalid]);
    await p.reload(); await ready(p);
    assert.match(await p.innerText(".storage-status"),/unsupported/);
    assert.deepEqual(await read(p),invalid);
  }
});
test("Reference controls stay reachable in both themes and compact layouts",async t=>{
  const p = await open(t);
  await p.click("#edit-reference");
  for (const [id,value] of Object.entries({name:"W".repeat(60),width:105,height:69,depth:13}))
    await p.fill("#reference-"+id,String(value));
  await submit(p);
  await p.tap("#ref-custom-box");
  for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
    await resize(p, width, height);
    if (await p.isVisible(".sheet-toggle") && !await p.isVisible("#edit-reference")) await p.tap(".sheet-toggle");
    await p.locator("#edit-reference").scrollIntoViewIfNeeded();
    for (const colorScheme of ["light","dark"]) {
      await emulate(p, {colorScheme});
      const capture = async name=>{
        assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth &&
          [...document.querySelectorAll(".side,#reference-dialog[open]")].every(node=>node.scrollWidth<=node.clientWidth)),
          name+" "+width);
        if (process.env.ASTRA_CAPTURES) await p.screenshot({path:resolve(process.env.ASTRA_CAPTURES,
          "references-"+name+"-"+width+"-"+colorScheme+".png")});
      };
      await capture("list");
      if (width>740 && height>480) assert.ok(await p.evaluate(()=>{
        const header = document.querySelector(".side .sect-head").getBoundingClientRect();
        return header.bottom>=document.querySelector(".workspace-tools").getBoundingClientRect().bottom;
      }),"Desktop tools must stay within the sticky heading at "+width);
      await p.locator("#edit-reference").focus();
      await p.keyboard.press("Enter");
      assert.equal(await p.evaluate(()=>document.activeElement.id),"reference-name");
      assert.ok(await p.evaluate(()=>[...document.querySelectorAll(".refs button,#reference-dialog input,#reference-dialog button")]
        .filter(el=>el.offsetWidth).every(el=>el.offsetWidth>=44 && el.offsetHeight>=44)),String(width));
      await capture("form");
      await p.keyboard.press("Escape");
      assert.equal(await p.evaluate(()=>document.activeElement.id),"edit-reference");
    }
  }
});
