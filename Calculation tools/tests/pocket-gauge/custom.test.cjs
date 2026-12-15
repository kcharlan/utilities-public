const {test} = require("node:test");
const assert = require("node:assert/strict");
const {chromium} = require("@playwright/test");
const {checkedPage, emulate, idle, resize} = require("./browser-page.cjs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const key = "pocket-gauge.workspace.v1";
const ready = p => p.waitForSelector("body[data-ready]");
const read = p => p.evaluate(key=>JSON.parse(localStorage.getItem(key)),key);
const mode = (p,name)=>p.click('[data-mode="'+name+'"]');
const submit = p => p.click('#custom-dialog [type=submit]');
async function open(t,fallback=false,file=require("./page-path.cjs")) {
  const browser = await chromium.launch({channel:"chrome",args:[fallback?"--disable-webgl":"--enable-unsafe-swiftshader"]});
  t.after(()=>browser.close());
  const p = await checkedPage(browser,{viewport:{width:1440,height:900},hasTouch:true,reducedMotion:"reduce"});
  p.setDefaultTimeout(6000);
  await p.addInitScript(()=>{
    window.scenes = [];
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe",({detail})=>{
      if (detail.isScene) {
        scenes.push(detail);
        detail.onBeforeRender = (renderer,scene,camera) => {
          if (renderer.domElement.closest(".hand-stage")) window.held = {scene,camera};
        };
      }
      if (detail.isWebGLRenderer) window.renderer = detail;
    });
    window.writes = 0;
    const save = Storage.prototype.setItem;
    Storage.prototype.setItem = function(...args) { writes++; return save.apply(this,args); };
  });
  await p.goto(pathToFileURL(file).href);
  await ready(p);
  return p;
}
async function fill(p,name="My light",length=20,head=5,body=100) {
  await p.click("#add-light");
  for (const [id,value] of Object.entries({name,length,head,body})) await p.fill("#custom-"+id,String(value));
  await p.selectOption("#custom-finish","brass");
}
async function remove(p,id) {
  p.once("dialog",d=>d.accept());
  await p.locator("#row-"+id).getByText("Remove").click();
}
const customs = p => p.locator('#models [id^=row-custom]');
async function seed(p,s) {
  await p.evaluate(([key,s])=>localStorage.setItem(key,JSON.stringify(s)),[key,s]);
  await p.reload();
  await ready(p);
}
const {addLight,customGate}=require("./performance-fixtures.cjs");
test("Custom stage draft validates pairs, renumbers, recovers focus and restores optional fields",async t=>{
  const p=await open(t,true);
  await fill(p);
  await p.click("#add-mode");
  const row=p.locator(".mode-row"), kind=row.locator("select"), add=row.getByText("Add stage");
  await row.locator("[data-field=label]").fill("Run");
  await kind.selectOption("flashing");
  assert.ok(await add.isDisabled());
  await kind.selectOption("steady");
  await add.click();
  const stages=row.locator(".custom-stage");
  assert.ok(await kind.isDisabled());
  assert.ok(await stages.locator("[data-field=lumens]:focus").count());
  const invalid=async (ordinal,key)=>{
    await submit(p);
    assert.match(await p.innerText("#custom-error"),new RegExp("Mode 1 · Stage "+ordinal));
    assert.equal(await p.getAttribute("[aria-invalid=true]:focus","data-field"),key);
  };
  await invalid(1,"lumens");
  await row.locator("[data-field=lumens]").first().fill("30");
  await row.locator("[data-field=note]").fill("x".repeat(61));
  for (const key of ["candela","throwMetres"]) {
    await row.locator("[data-field="+key+"]").fill("bad");
    await invalid(1,key);
    await row.locator("[data-field="+key+"]").fill("");
  }
  await invalid(1,"hours");
  await row.locator("[data-field=minutes]").first().fill("2");
  await invalid(2,"lumens");
  await row.locator("[data-field=note]").fill("");
  await stages.locator("[data-field=lumens]").fill("03.00");
  await stages.locator("[data-field=minutes]").fill("60");
  await invalid(2,"minutes");
  await stages.locator("[data-field=minutes]").fill("");
  await stages.locator("[data-field=hours]").fill(String(Math.floor(Number.MAX_SAFE_INTEGER/3600)));
  await stages.locator("[data-field=seconds]").fill(String(Number.MAX_SAFE_INTEGER%60));
  await stages.locator("[data-field=minutes]").fill(String(Math.floor(Number.MAX_SAFE_INTEGER/60)%60));
  await invalid(2,"hours");
  assert.match(await p.innerText("#custom-error"),/Whole-mode/);
  await add.click();
  await stages.last().locator("[data-field=lumens]").fill("1.5");
  await invalid(2,"hours");
  const cleared=async ()=>{
    assert.equal(await p.innerText("#custom-error"),"");
    assert.equal(await row.locator(".mode-issue,[aria-invalid],[aria-describedby=custom-error]").count(),0);
  };
  await stages.first().getByText("Remove stage").click();
  await cleared();
  assert.match(await stages.locator("legend").innerText(),/Stage 2/);
  assert.equal(await p.inputValue(".custom-stage input:focus"),"1.5");
  for (const [width,height] of [[1440,900],[320,568]]) {
    await resize(p, width, height);
    await p.locator("#custom-dialog").evaluate(d=>d.scrollTop=d.scrollHeight);
    assert.ok(await p.locator("#custom-stages").evaluate(el=>{
      const box=el.getBoundingClientRect(), dialog=el.closest("dialog").getBoundingClientRect();
      return box.top>=dialog.top && box.bottom<=dialog.bottom && /Older copies.*this version/.test(el.innerText);
    }));
  }
  await row.locator("[data-field=minutes]").first().fill("");
  await invalid(1,"hours");
  await stages.getByText("Remove stage").click();
  await cleared();
  assert.ok(await add.evaluate(el=>el===document.activeElement));
  assert.ok(await kind.isEnabled());
  assert.ok(await p.isHidden("#custom-stages"));
  await row.locator("[data-field=minutes]").fill("2");
  await p.click("#add-mode");
  await submit(p);
  assert.match(await p.innerText("#custom-error"),/Mode 2/);
  await row.last().locator('[data-move="-1"]').click();
  await cleared();
  await p.fill("#custom-name"," ");
  await submit(p);
  const nameError=await p.innerText("#custom-error");
  assert.match(nameError,/name/);
  await row.first().getByText("Remove mode").click();
  assert.equal(await p.innerText("#custom-error"),nameError);
  await p.fill("#custom-name","My light");
  await kind.selectOption("flashing");
  await row.locator("[data-field=lumens]").fill("");
  await submit(p);
  await mode(p,"overlay");
  const stored=(await read(p)).lights[0].modes[0];
  assert.equal(stored.lumens,null);
  assert.equal(stored.kind,"flashing");
  assert.ok(!Object.hasOwn(stored,"additionalStages"));
});
test("Custom stages survive reorder, duplicate, cancel, group restore and reload, invalid storage stays intact",async t=>{
  const p=await open(t,true), id=await addLight(p,"Gate",customGate);
  await customs(p).getByText("Duplicate").click();
  await p.locator(".custom-stage").first().getByText("Remove stage").click();
  await p.click("#cancel-custom");
  await customs(p).getByText("Duplicate").click();
  assert.equal(await p.locator(".custom-stage").count(),3);
  await p.locator(".mode-row").last().locator('[data-move="-1"]').click();
  await submit(p);
  await p.click("#library-open");
  await p.fill("#group-name","Stages");
  await p.press("#group-name","Enter");
  await p.click("#library-close");
  await remove(p,id);
  assert.equal(await customs(p).count(),1);
  await p.click("#library-open");
  p.once("dialog",d=>d.accept());
  await p.locator("#group-list").getByRole("button",{name:"Load"}).click();
  await p.reload(); await ready(p);
  const scene=await read(p), [a,b]=scene.lights;
  assert.equal(a.id,id);
  assert.deepEqual(a.modes[1].additionalStages,[{lumens:"80",seconds:7200},{lumens:"1.5",seconds:1800}]);
  assert.equal(a.modes[1].seconds,120);
  assert.deepEqual(b.modes,[a.modes[1],a.modes[0]]);
  for (const patch of [{kind:"flashing"},{additionalStages:[{lumens:null,seconds:1}]}]) {
    const invalid=structuredClone(scene);
    Object.assign(invalid.lights[1].modes[0],patch);
    await seed(p,invalid);
    assert.match(await p.textContent(".storage-status"),/invalid/);
    assert.equal(await customs(p).count(),0);
    assert.deepEqual(await read(p),invalid);
  }
});
test("Replacing a later stage under the same ID resets only affected live choices",async t=>{
  const {mkdtempSync,readFileSync,writeFileSync,rmSync}=require("node:fs");
  const dir=mkdtempSync(resolve(require("node:os").tmpdir(),"custom-replace-"));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const file=resolve(dir,"replace.html");
  writeFileSync(file,readFileSync(require("./page-path.cjs"),"utf8")
    .replace("performancePanel=initializePerformance();",`$&
      window.replaceStage=id=>{
        const i=wi.findIndex(item=>item.id===id), old=wi[i], data=structuredClone(old.definition);
        const changed=data.modes[1].additionalStages[0];
        changed.lumens=String(Number(changed.lumens)+1);
        if (!validLights([data])) throw Error("Invalid replacement");
        wi[i]=customModel(data);
        performancePanel.reconcile([old]);
      };`));
  const p=await open(t,true,file), a=await addLight(p,"First",customGate), b=await addLight(p,"Other",customGate);
  await p.click("#performance-open");
  await p.click("[data-analysis=explore]");
  for (const id of [a,b]) await p.check('[id="pick-'+id+'-2:2"]');
  await p.click("#explore-transfer");
  const modes=()=>Promise.all(["left","right"].map(side=>p.inputValue("#"+side+"-mode")));
  assert.deepEqual(await modes(),["2:2","2:2"]);
  await p.click("[data-analysis=explore]");
  if (await p.isHidden("#axis-limits")) await p.click("#filter-toggle");
  // A time-only limit selects the brightest stage, caching the transfers as originals.
  await p.selectOption("#limit-seconds","min");
  await p.fill("#limit-seconds-min-s","1");
  await p.press("#limit-seconds-min-s","Enter");
  await p.click("[data-analysis=compare]");
  assert.deepEqual(await modes(),["2","2"]);
  await p.click("[data-analysis=explore]");
  await p.evaluate(id=>window.replaceStage(id),a);
  assert.deepEqual(await p.locator(".explore-line :checked").evaluateAll(nodes=>nodes.map(n=>n.id)),["pick-"+b+"-2:2"]);
  await p.click("[data-analysis=compare]");
  await p.uncheck("#auto-match");
  assert.deepEqual(await modes(),["2","2:2"]);
  assert.match(await p.innerText("#left-mode"),/81 lm/);
  if (await p.isHidden("#match-form")) await p.click("#match-toggle");
  await p.fill("#target-lm","301");
  await p.selectOption("#match-preference","min");
  await p.click("#match-form button");
  const suggestions=side=>p.locator("#"+side+"-pane button").filter({hasText:"Lower"});
  assert.equal(await suggestions("left").count(),1);
  assert.equal(await suggestions("right").count(),1);
  await p.evaluate(id=>window.replaceStage(id),a);
  assert.deepEqual(await modes(),["2",""]);
  assert.equal(await suggestions("left").count(),0);
  assert.equal(await suggestions("right").count(),1);
});
test("Hand Fit frames both ends of a long supported light and the grip after resize",async t=>{
  const p = await open(t);
  await fill(p,"Long",300,20,20);
  await submit(p);
  await customs(p).locator("strong").click();
  await mode(p,"hand");
  await p.locator(".hand-stage [data-zoom=in]").click();
  await p.locator(".hand-stage canvas").press("f");
  async function bounds() {
    return p.evaluate(()=>{
      const {scene,camera} = held;
      return ["Held flashlight","Calibrated hand"].map(name=>{
        const extent = [Infinity,-Infinity,Infinity,-Infinity];
        const point = camera.position.clone();
        scene.getObjectByName(name).traverseVisible(mesh=>{
          if (!mesh.isMesh) return;
          const vertices = mesh.geometry.attributes.position;
          for (let i=0;i<vertices.count;i++) {
            point.fromBufferAttribute(vertices,i).applyMatrix4(mesh.matrixWorld).project(camera);
            extent[0]=Math.min(extent[0],point.x);
            extent[1]=Math.max(extent[1],point.x);
            extent[2]=Math.min(extent[2],point.y);
            extent[3]=Math.max(extent[3],point.y);
          }
        });
        return extent;
      });
    });
  }
  for (const width of [1440,320]) {
    await resize(p, width, 900);
    await p.waitForFunction(()=>{
      const stage=document.querySelector(".hand-stage"), camera=held.camera;
      return Math.abs(camera.right/camera.top-stage.clientWidth/stage.clientHeight)<1e-6;
    });
    for (const extent of await bounds())
      assert.ok(extent.every(v=>Math.abs(v)<1),JSON.stringify({width,extent}));
  }
  await resize(p, 1440, 900);
  await p.waitForFunction(()=>held.camera.right>held.camera.top);
  const pose = () => p.evaluate(()=>[...held.camera.matrixWorld.elements,...held.camera.projectionMatrix.elements]);
  const fitted = await pose();
  await p.click(".hand-layout [data-switch]");
  assert.deepEqual(await pose(),fitted);
  await p.locator(".hand-stage [data-zoom=in]").click();
  await p.locator(".hand-stage canvas").press("ArrowRight");
  const manual = await pose();
  assert.notDeepEqual(manual,fitted);
  await p.reload();
  await ready(p);
  await p.waitForFunction(()=>window.held);
  assert.deepEqual(await pose(),manual,"Reload must preserve the manual long-light frame");
  await p.click("#library-open");
  await p.fill("#group-name","Long frame");
  await p.press("#group-name","Enter");
  await p.click("#library-close");
  await p.locator(".hand-stage canvas").press("f");
  assert.notDeepEqual(await pose(),manual);
  // Ruling (Task 2 "Wide shell"): the Loaded notice shrinks the workspace; dismiss it before comparing the restored frame.
  const stageSize = await p.evaluate(()=>{const s=document.querySelector(".hand-stage");return [s.clientWidth,s.clientHeight];});
  await p.click("#library-open");
  p.once("dialog",d=>d.accept());
  await p.locator("#group-list").getByRole("button",{name:"Load"}).click();
  await p.locator('.storage-status [data-notice="loaded"] button').click();
  await p.waitForFunction(([w,h])=>{
    const stage=document.querySelector(".hand-stage"), camera=held.camera;
    return stage.clientWidth===w && stage.clientHeight===h && Math.abs(camera.right/camera.top-w/h)<1e-6;
  },stageSize);
  assert.deepEqual(await pose(),manual,"Load must preserve the saved frame");
  await p.evaluate(()=>Object.defineProperty(navigator,"clipboard",{value:{writeText(text){window.copied=text}}}));
  await p.click("#share-open");
  await p.click("#copy-link");
  await p.fill("#incoming-link",await p.evaluate(()=>window.copied));
  await p.click("#open-form button");
  assert.notDeepEqual(await pose(),manual,"The recipient gets a fresh hand camera");
  await p.click("#return-local");
  assert.deepEqual(await pose(),manual,"Return must restore the local frame");
});
test("Custom lifecycle validates input, filters without hiding, registers meshes in existing views and releases them",async t=>{
  const p = await open(t);
  for (const name of ["overlay","hand","bench"]) await mode(p,name);
  const before = await read(p);
  for (const [term,expected] of [["05 II","e05"],["Pd25","pd25"],["123a","hds"],["18650","pd35r"]]) {
    await p.fill("#light-search",term);
    assert.equal(await p.locator("#models .row:visible").getAttribute("id"),"row-"+expected);
  }
  await p.fill("#light-search","21700");
  assert.deepEqual(await p.locator("#models .row:visible").evaluateAll(rows=>rows.map(row=>row.id)),
    ["row-pd36r","row-pd40r"]);
  await p.fill("#light-search","<b>no hits</b>");
  assert.equal(await p.locator("#models .row:visible").count(),0);
  await p.click("#clear-search");
  assert.equal(await p.locator("#models .row:visible").count(),10);
  assert.deepEqual(await read(p),before);
  const name = '<img src=x onerror="window.injected=1">';
  await fill(p,"   ");
  for (const [field,value] of [["name"," "],["name","A".repeat(61)],["name","bad\u0001input"],["length","19.99"],["length","301"],["head","4.99"],["body","101"],["body",""]]) {
    await p.fill("#custom-name"," "+name+" ");
    const input = p.locator("#custom-"+field), original = await input.inputValue();
    await input.fill(value);
    await submit(p);
    assert.ok(await p.isVisible("#custom-error"),field+" "+value);
    assert.equal(await customs(p).count(),0);
    await input.fill(original);
  }
  await submit(p);
  const id = (await customs(p).getAttribute("id")).slice(4);
  assert.match(id,/^custom-[0-9a-f]{32}$/);
  assert.equal(await customs(p).locator("strong").textContent(),name+" · Simplified");
  assert.ok(await customs(p).locator("img").isVisible());
  assert.ok(await p.locator("#measure-"+id).isVisible());
  assert.equal(await p.evaluate(()=>window.injected),undefined);
  const dims = await p.evaluate(id=>{
    const group = scenes.map(s=>s.getObjectByName(id)).find(Boolean);
    const pos = group.children[0].geometry.attributes.position;
    const points = Array.from({length:pos.count},(_,i)=>[pos.getY(i),Math.hypot(pos.getX(i),pos.getZ(i))]);
    return [...new Set(points.map(([y,r])=>y+" "+Math.round(r*2)))];
  },id);
  assert.deepEqual(dims,["0 0","0 100","15 100","15 5","20 5","20 0"]);
  for (const term of [id.toUpperCase(),"C1","Onerror"]) {
    await p.fill("#light-search",term);
    assert.ok(await customs(p).isVisible());
  }
  await p.click("#clear-search");
  await mode(p,"overlay");
  await p.selectOption("#pair-comparison",id); // Plan table: selector swap
  assert.match(await p.textContent(".overlay-sentence"),/onerror/);
  await mode(p,"hand");
  assert.equal(await p.inputValue("#held-model"),id);
  await p.selectOption("[data-field=alignment]","head");
  assert.match(await p.textContent(".hand-seat"),/unavailable/);
  await p.reload(); await ready(p);
  assert.equal(await p.inputValue("#held-model"),id);
  await mode(p,"bench");
  await p.click("#row-"+id+" strong");
  // Plan table: [data-pair] step removed.
  await p.check("#measure-"+id+" [type=radio]");
  await p.click('[data-unit=in]');
  await customs(p).getByText("Duplicate").click();
  await p.evaluate(id=>{
    const get = crypto.getRandomValues.bind(crypto);
    crypto.getRandomValues = array=>{
      crypto.getRandomValues = get;
      array.set(id.slice(7).match(/../g).map(hex=>parseInt(hex,16)));
      return array;
    };
  },id);
  await submit(p);
  await mode(p,"overlay");
  await mode(p,"bench");
  const snapshot = await read(p), [first,second] = snapshot.lights;
  assert.deepEqual(first,{id,badge:"C1",name,finish:"brass",length:20,head:5,body:100});
  assert.deepEqual(second,{...first,id:second.id,badge:"C2"});
  assert.notEqual(first.id,second.id);
  // Plan table: the radio sets the pair's reference; no [data-pair] state to assert.
  assert.equal(snapshot.active,id); assert.equal(snapshot.pair[0],id);
  await p.evaluate(id=>{
    window.disposed = 0;
    scenes[0].getObjectByName(id).children[0].geometry.addEventListener("dispose",()=>disposed++);
  },id);
  await emulate(p, {reducedMotion:"no-preference"});
  await p.evaluate(()=>{
    const animate = Element.prototype.animate;
    Element.prototype.animate = function(...args) {
      if (this.classList.contains("previous-frame")) window.removalMotion = args[1].duration;
      return animate.apply(this,args);
    };
  });
  await p.evaluate(key=>document.addEventListener("click",()=>{
    window.atRemoval = JSON.parse(localStorage.getItem(key));
  },{once:true}),key);
  await remove(p,id);
  const immediate = await p.evaluate(()=>atRemoval);
  assert.equal(immediate.handLight,"a3");
  assert.deepEqual(immediate.lights,[second]);
  assert.equal(immediate.mode,"bench");
  await idle(p);
  assert.deepEqual(immediate,await read(p));
  assert.equal(await p.evaluate(()=>removalMotion),160);
  await emulate(p, {reducedMotion:"reduce"});
  assert.equal(await p.evaluate(()=>document.activeElement.id),"catalog-heading");
  assert.equal(await p.evaluate(()=>disposed),1);
  assert.ok(await p.evaluate(id=>scenes.every(s=>!s.getObjectByName(id)),id));
  await mode(p,"hand");
  const removed = await read(p);
  assert.deepEqual(removed.lights,[second]);
  assert.deepEqual(removed.checked,[]);
  assert.equal(removed.active,null); assert.equal(removed.baseline,null); assert.equal(removed.pair,null);
  assert.equal(removed.handLight,"a3"); assert.equal(await p.inputValue("#held-model"),"a3");
  assert.equal(removed.placements[id],undefined);
  await mode(p,"bench");
  await p.click("[data-bench=reset]");
  assert.equal(await customs(p).locator(".eye").getAttribute("aria-pressed"),"false");
  for (let i=0;i<3;i++) {
    await customs(p).getByText("Duplicate").click(); await submit(p);
    const row = customs(p).last();
    assert.equal(await row.locator(".key").textContent(),"C1");
    await remove(p,(await row.getAttribute("id")).slice(4));
    assert.equal(await p.locator("#held-model option").count(),11);
    assert.equal(await p.locator("#pair-reference option").count(),11); // Plan table: selector swap
    assert.equal(await p.evaluate(()=>scenes.reduce((n,s)=>n+s.children.filter(c=>c.name.startsWith("custom-")).length,0)),2);
  }
});
test("Optional loaded weights preserve unknown values, units, comparison and storage",async t=>{
  const p=await open(t);
  await fill(p,"Stepped",100,40,20);
  await submit(p);
  const row=p.locator("#measurements tr[id^=measure-custom]").first();
  assert.equal(await row.locator("[data-dimension=weight]").innerText(),"—");
  // Plan table: a reference always exists, so read the values without the difference line.
  assert.equal(await row.locator("[data-dimension=volume] > :first-child").innerText(),"≈ 55 cm³");
  assert.equal(await row.locator("[data-dimension=footprint] > :first-child").innerText(),"≈ 25 cm²");
  await p.click("[data-unit=in]");
  await customs(p).first().getByText("Duplicate").click();
  await p.fill("#custom-weight","-2");
  await submit(p);
  assert.match(await p.innerText("#custom-error"),/loaded weight/);
  await p.fill("#custom-weight","2");
  await submit(p);
  await mode(p,"overlay");
  const [first,second]=(await read(p)).lights;
  assert.equal(first.weight,undefined);
  assert.equal(second.weight,56.69904625);
  await p.selectOption("#pair-reference",first.id); // Plan table: selector swap
  await p.selectOption("#pair-comparison",second.id); // Plan table: selector swap
  assert.match(await p.innerText(".weight-pair"),/Both weights/);
  assert.equal(await p.locator(".coin-stack").count(),0);
  await p.reload();await ready(p);
  assert.match(await p.innerText(".weight-pair"),/2 oz/);
  await p.click("#share-open");
  assert.match(await p.innerText("#disclosures"),/Loaded weight 56.69904625 g/);
  assert.ok(await p.isEnabled("#copy-link"));
});
test("Custom controls preserve inch precision, input motion and keyboard focus at all workspace sizes",async t=>{
  const p = await open(t);
  await p.click("[data-unit=in]");
  await fill(p,"M".repeat(60),1.234567891,.25,1);
  await emulate(p, {reducedMotion:"no-preference"});
  const motion = await p.evaluate(()=>{
    document.querySelector(".custom-form").requestSubmit();
    return document.querySelector(".previous-frame")?.getAnimations()[0]?.effect.getTiming().duration;
  });
  assert.equal(motion,160);
  await p.waitForSelector(".previous-frame",{state:"detached"});
  await mode(p,"hand"); await mode(p,"bench");
  assert.equal((await read(p)).lights[0].length,1.234567891*25.4);
  await emulate(p, {reducedMotion:"reduce"});
  await customs(p).getByText("Duplicate").click();
  await submit(p);
  assert.equal(await p.locator(".previous-frame").count(),0);
  await mode(p,"overlay"); await mode(p,"bench");
  assert.equal((await read(p)).lights[1].length,1.234567891*25.4);
  for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
    await resize(p, width, height);
    const toggle = p.locator(".sheet-toggle");
    if (await toggle.isVisible() && !await p.isVisible("#add-light")) await toggle.tap();
    await p.fill("#light-search","C1");
    await p.locator("#add-light").focus();
    await p.keyboard.press("Enter");
    assert.ok(await p.evaluate(()=>document.activeElement.id==="custom-name"));
    for (const colorScheme of ["light","dark"]) {
      await emulate(p, {colorScheme});
      assert.ok(await p.locator("#custom-dialog").evaluate(d=>d.scrollWidth<=d.clientWidth &&
        document.documentElement.scrollWidth<=innerWidth && [...d.querySelectorAll("input,select,button:not([hidden])")]
          .every(e=>e.offsetHeight>=44 && e.offsetWidth>=44)),width+" "+colorScheme);
      if (process.env.ASTRA_CAPTURES) await p.screenshot({path:resolve(process.env.ASTRA_CAPTURES,"custom-form-"+width+"-"+colorScheme+".png")});
    }
    await p.keyboard.press("Escape");
    assert.equal(await p.evaluate(()=>document.activeElement.id),"add-light");
    await customs(p).first().scrollIntoViewIfNeeded();
    assert.ok(await p.locator(".side").evaluate(side=>side.scrollWidth<=side.clientWidth),String(width));
    if (process.env.ASTRA_CAPTURES) await p.screenshot({path:resolve(process.env.ASTRA_CAPTURES,"custom-search-"+width+".png")});
  }
});
test("Failed mesh creation preserves wide-body bounds on subsequent placement",async t=>{
  const {mkdtempSync,readFileSync,writeFileSync,rmSync} = require("node:fs");
  const dir = mkdtempSync(resolve(require("node:os").tmpdir(),"custom-mesh-"));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const file = resolve(dir,"mesh.html");
  writeFileSync(file,readFileSync(require("./page-path.cjs"),"utf8")
    .replace("function du(model) {",'function du(model) { if (model.badge) { window.meshFailed=true; throw Error("Mesh unavailable"); }'));
  const p = await open(t,false,file);
  await mode(p,"overlay"); await mode(p,"bench");
  const scene = await read(p);
  for (const id in scene.visibility) scene.visibility[id] = false;
  for (let i=1;i<=2;i++) {
    const id = "custom-"+String(i).padStart(32,"0");
    scene.lights.push({id,badge:"C"+i,name:"Wide "+i,length:20,head:5,body:100,finish:"bare"});
    scene.visibility[id] = i===1;
    scene.placements[id] = {origin:[0,0,0],placed:i===1};
    scene.order.push(id);
  }
  await seed(p,scene);
  assert.equal(await p.evaluate(()=>window.meshFailed),true);
  await customs(p).last().locator(".eye").click();
  await mode(p,"overlay");
  assert.deepEqual((await read(p)).placements[scene.lights[1].id].origin,[50+24+50,0,0]);
  await mode(p,"bench");
  await customs(p).first().getByText("Duplicate").click();
  await submit(p);
  await mode(p,"overlay");
  const after = await read(p);
  assert.deepEqual(after.placements[after.lights[2].id].origin,[248,0,0]);
});
test("Invisible custom names are rejected in the form and saved snapshots",async t=>{
  const p = await open(t,true);
  await fill(p,"\u200B");
  await submit(p);
  assert.match(await p.textContent("#custom-error"),/printable/);
  assert.equal(await customs(p).count(),0);
  await p.fill("#custom-name","🔦");
  await submit(p);
  await mode(p,"overlay");
  const invalid = await read(p);
  invalid.lights[0].name="\u200B";
  await seed(p,invalid);
  assert.match(await p.textContent(".storage-status"),/invalid/);
  assert.equal(await customs(p).count(),0);
  assert.deepEqual(await read(p),invalid);
});
test("Placement rejection preserves the last slot, inputs and saved catalog for Add and Duplicate without WebGL",async t=>{
  const p = await open(t,true);
  await mode(p,"overlay"); await mode(p,"bench");
  const scene = await read(p);
  for (let i=1;i<=19;i++) {
    const id = "custom-"+String(i).padStart(32,"0");
    scene.lights.push({id,badge:"C"+i,name:"Light "+i,length:300,head:100,body:5,finish:"bare"});
    scene.visibility[id] = false;
    scene.placements[id] = {origin:[0,0,0],placed:false};
    scene.order.push(id);
  }
  scene.placements.a3.origin[0]=10000;
  await seed(p,scene);
  for (const action of ["Add","Duplicate"]) {
    if (action==="Add") await fill(p,"Manual",300,100,5);
    else await customs(p).first().getByText("Duplicate").click();
    const value = await p.inputValue("#custom-name");
    await submit(p);
    assert.match(await p.textContent("#custom-error"),/10,000/);
    assert.equal(await p.inputValue("#custom-name"),value);
    assert.equal(await customs(p).count(),19);
    await idle(p);
    assert.equal(await p.evaluate(()=>writes),0);
    assert.deepEqual(await read(p),scene);
    if (action==="Add") await p.click("#cancel-custom");
  }
  await p.click("#retry-custom");
  await submit(p);
  assert.equal(await customs(p).count(),20);
  await p.click("#add-light");
  assert.match(await p.textContent("#catalog-feedback"),/20 custom lights/);
  await mode(p,"overlay"); await mode(p,"bench");
  const saved = await read(p);
  assert.equal(saved.lights.at(-1).badge,"C20");
  assert.equal(saved.placements[saved.lights.at(-1).id].placed,true);
  for (const patch of [{badge:"C1"},{id:"hand"},{length:"300"},{finish:"unknown"},{badge:"A"}]) {
    const invalid = structuredClone(saved);
    Object.assign(invalid.lights.at(-1),patch);
    await seed(p,invalid);
    assert.equal(await customs(p).count(),0);
    assert.match(await p.textContent(".storage-status"),/invalid/);
    assert.deepEqual(await read(p),invalid);
  }
});
