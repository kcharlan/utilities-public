const {test,before,after}=require("node:test");
const assert=require("node:assert/strict");
const {chromium}=require("@playwright/test");
const {checkedPage, resize}=require("./browser-page.cjs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const url=pathToFileURL(require("./page-path.cjs")).href;
const captures=process.env.ASTRA_CAPTURES, workspace="pocket-gauge.workspace.v1";
let browser;
before(async()=>{browser=await chromium.launch({channel:"chrome",args:["--disable-webgl"]});});
after(async()=>browser.close());
async function start(t,owner=browser,address=url) {
  const p=await checkedPage(owner,{hasTouch:true,reducedMotion:"reduce",viewport:{width:1440,height:900}});
  t.after(()=>p.close());
  p.setDefaultTimeout(7000);
  await p.addInitScript(()=>{
    Object.defineProperty(navigator,"clipboard",{value:{writeText(text){window.copied=text;}}});
    const set=Storage.prototype.setItem;
    Storage.prototype.setItem=function(k,v){
      if (window.fail===k) throw new DOMException("Full","QuotaExceededError");
      set.call(this,k,v);
    };
  });
  await p.goto(address);
  await p.waitForSelector("body[data-ready]");
  return p;
}
const open=p=>p.click("#performance-open"), close=p=>p.click("#performance-close");
const inspect=p=>p.click("[data-analysis=inspect]"), compare=p=>p.click("[data-analysis=compare]");
async function showMatch(p) {
  if (await p.isHidden("#axis-limits")) await p.click("#filter-toggle");
  if (await p.isHidden("#match-form")) await p.click("#match-toggle");
}
const match=p=>p.click("#match-form button");
const values=(p,...ids)=>Promise.all(ids.map(id=>p.inputValue("#"+id)));
const modes=p=>values(p,"left-mode","right-mode");
const feedback=(p,side)=>p.textContent("#"+side+"-pane .match-result");
const focus=p=>p.evaluate(()=>document.activeElement.id);
for (const fallback of [true,false]) test("Performance offline matrix · "+(fallback?"fallback":"WebGL"),async t=>{
  const owner=fallback?browser:await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  if (!fallback) t.after(()=>owner.close());
  const p=await start(t,owner);
  if (!fallback) {
    await p.click(".actual-size:visible");
    await p.fill("#card-width","342");
    await p.press("#match-confirm","Enter");
    await p.waitForSelector(".physical-bar:visible");
    await open(p);
    assert.ok(!await p.isVisible(".physical-bar:visible"));
    await close(p);
    const before=await snapshot(p);
    await open(p);
    await p.dispatchEvent("#scene","wheel",{deltaY:100});
    await p.dispatchEvent("#scene","pointerdown",{pointerId:51,pointerType:"touch",button:0});
    await p.keyboard.press("3");
    await close(p);
    assert.deepEqual(await snapshot(p),before);
  }
  for (const theme of ["light","dark"]) {
    await p.selectOption("#appearance",theme);
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(p, width, height);
      const check=async label=>{
        assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth &&
          ["performance","performance-body"].every(id=>{
            const el=document.getElementById(id);
            return el.scrollWidth<=el.clientWidth+1;
          })),label+" "+width);
        if (captures) await p.screenshot({path:resolve(captures,"analysis-"+label+"-"+theme+"-"+width+"-"+fallback+".png")});
      };
      await p.tap("#performance-open");
      await p.tap("[data-analysis=inspect]");
      await p.selectOption("#inspect-light","a3");
      if (width<=390) {
        const light=await p.locator("#inspect-light").boundingBox();
        const left=await p.locator("#send-left").boundingBox(), right=await p.locator("#send-right").boundingBox();
        assert.ok(light.width>250);
        assert.equal(left.y,right.y);
      }
      await check("inspect");
      const staged=p.locator(".mode-line[data-mode=med] .stage-row");
      assert.ok(await staged.evaluateAll(rows=>rows.length===2 && rows.every(row=>{
        const [lm,time]=Array.from(row.querySelectorAll(".stage-value .reading"),n=>n.getBoundingClientRect());
        return lm.right<=time.left && Math.abs(lm.y-time.y)<1 && time.right<=innerWidth;
      })),"Inspect paired readings at "+width);
      await p.tap("#inspect-setting-med");
      await p.tap("#send-right");
      assert.equal(await p.inputValue("#right-mode"),"med");
      await p.selectOption("#left-light","pd25");
      await showMatch(p);
      await p.fill("#target-lm","300");
      await p.press("#target-lm","Enter");
      assert.deepEqual(await modes(p),["high","med"]);
      await p.locator("#performance-body").evaluate(el=>el.scrollTop=0);
      await check("compare");
      await p.tap("#right-next");
      assert.equal(await p.inputValue("#right-mode"),"high");
      await p.locator("#performance-body").evaluate(el=>el.scrollTop=el.scrollHeight);
      await check("deltas");
      await p.press("#performance-close","Enter");
      await p.waitForSelector("#performance-open:focus");
      assert.equal(await focus(p),"performance-open");
    }
  }
});
test("Shared profiles, independent same-light settings and estimated and missing mass",async t=>{
  const p=await start(t);
  await p.click("#measure-e05 .inspect-light");
  await p.click("#inspect-setting-low");
  await p.click("#send-left");
  await p.selectOption("#right-light","e05");
  assert.deepEqual(await modes(p),["low","high"]);
  await showMatch(p);
  await p.fill("#target-lm","1");
  await match(p);
  await p.selectOption("#right-profile","cool-nimh");
  assert.deepEqual(await modes(p),["high","high"]);
  for (const side of ["left","right"]) assert.equal(await feedback(p,side),"");
  assert.equal(await delta(p,"weight"),"—");
  await inspect(p);
  assert.ok(await p.isChecked("#inspect-setting-high"));
  await compare(p);
  await selectPair(p,"a3","ace");
  assert.equal(await delta(p,"weight"),"≈ +79.2 g · +342.9%");
  await match(p);
  await close(p);
  await p.selectOption("#measure-a3 select","neutral");
  await open(p);
  assert.deepEqual(await modes(p),["high","eco"]);
  assert.equal(await feedback(p,"left"),"");
  assert.match(await feedback(p,"right"),/Closest/);
  await close(p);
  await p.click("[data-unit=in]");
  await open(p);
  assert.equal(await delta(p,"weight"),"≈ +2.79 oz · +342.9%");
  assert.match(await delta(p,"throwMetres"),/ft/);
});
test("Startup and pasted previews, refused load, failed copy, Return and replacement",async t=>{
  const p=await start(t);
  await p.selectOption("#measure-a3 select","neutral");
  await open(p);
  await compare(p);
  await showMatch(p);
  // Exercise preservation of a one-time choice across limit edits in manual mode.
  await p.uncheck("#auto-match");
  await p.fill("#target-lm","275");
  await match(p);
  await p.click("[data-analysis=explore]");
  await p.click("[data-layout-choice=split]");
  assert.ok(await p.isVisible("#axis-limits"));
  await p.selectOption("#limit-lumens","min");
  await p.fill("#limit-lumens-min","150");
  await p.press("#limit-lumens-min","Enter");
  await p.check("#hide-misses");
  await p.check("#pick-pd25-high");
  await compare(p);
  await close(p);
  const link=await share(p);
  const startup=await start(t,browser,url+link);
  async function blocked(page) {
    assert.ok(await page.locator("#performance-open").evaluate(el=>el.inert));
    await page.evaluate(()=>{
      document.querySelector("#performance-open").click();
      document.querySelector(".inspect-light").click();
    });
    assert.ok(!await page.isVisible("#performance"));
    assert.equal(await page.inputValue("#measure-a3 select"),"cool");
  }
  await blocked(startup);
  await startup.click("#return-local");
  await open(startup);
  assert.ok(await startup.isVisible("#inspect-view"));
  const submit=async()=>{
    await p.fill("#incoming-link",link);
    await p.click("#open-form button");
  };
  await p.evaluate(k=>window.fail=k,workspace);
  await submit();
  assert.match(await p.innerText("#share-status"),/could not be saved/);
  await p.click("#share-close");
  await open(p);
  assert.ok(await p.isVisible("#compare-view"));
  assert.equal(await p.inputValue("#target-lm"),"275");
  assert.match(await feedback(p,"right"),/Closest/);
  await p.click("[data-analysis=explore]");
  assert.equal(await p.inputValue("#limit-lumens-min"),"150");
  assert.ok(await p.isChecked("#pick-pd25-high"));
  assert.ok(await p.isChecked("#hide-misses"));
  await p.click("#explore-options > summary");
  assert.ok(!await p.isVisible("#battery-options"));
  await close(p);
  await p.evaluate(()=>window.fail="");
  for (const fail of [true,false]) {
    await p.click("#share-open");
    await submit();
    await blocked(p);
    if (fail) await p.evaluate(k=>window.fail=k,workspace);
    await p.fill("#copy-name",fail?"Failed":"Saved");
    accept(p);
    await p.click("#save-copy");
    if (fail) {
      assert.match(await p.innerText("#copy-status"),/could not be replaced/);
      await p.evaluate(()=>window.fail="");
      await p.click("#return-local");
    }
    assert.ok(!await p.isVisible("#incoming"));
    assert.equal(await p.inputValue("#measure-a3 select"),fail?"neutral":"cool");
    await open(p);
    assert.ok(await p.isVisible("#inspect-view"));
    await p.click("[data-analysis=explore]");
    assert.equal(await p.inputValue("#limit-lumens"),"off");
    await p.click("#filter-toggle");
    assert.ok(await p.isVisible("#battery-options"));
    assert.ok(!await p.isChecked("#pick-pd25-high"));
    assert.ok(!await p.isChecked("#hide-misses"));
    assert.equal(await p.inputValue("#explore-profile-a3"),fail?"neutral":"cool");
    await compare(p);
    assert.equal(await p.inputValue("#target-lm"),"");
    assert.ok(await p.isChecked("#auto-match"));
    assert.equal(await feedback(p,"right"),"");
    await showMatch(p);
    await p.fill("#target-lm","275");
    await close(p);
  }
});
test("Entry follows Overlay or In hand and Use current pair refreshes only Compare",async t=>{
  for (const [mode,selector] of [["overlay","#pair-comparison"],["hand","#held-model"]]) { // Plan table: selector swap
    const p=await start(t);
    await p.click(".modebar [data-mode="+mode+"]");
    await p.selectOption(selector,"pd35r");
    await open(p);
    assert.equal(await p.inputValue("#inspect-light"),"pd35r");
    await compare(p);
    if (mode==="overlay") assert.equal(await p.inputValue("#right-light"),"pd35r");
    await close(p);
    await p.selectOption(selector,"hds");
    await open(p);
    await p.click("#use-pair");
    if (mode==="overlay") assert.equal(await p.inputValue("#right-light"),"hds");
    await inspect(p);
    assert.equal(await p.inputValue("#inspect-light"),"pd35r");
  }
});
const delta=(p,key)=>p.innerText("[data-metric="+key+"] > :last-child");
const accept=p=>p.once("dialog",d=>d.accept());
async function selectPair(p,left="pd25",right="ace") {
  await p.selectOption("#left-light",left);
  await p.selectOption("#right-light",right);
}
async function share(p) {
  await p.click("#share-open");
  await p.click("#copy-link");
  return p.evaluate(()=>window.copied);
}
async function snapshot(p) {
  const link=await share(p);
  await p.click("#share-close");
  return JSON.parse(Buffer.from(link.slice(4),"base64url"));
}
const {addLight,mankerGate}=require("./performance-fixtures.cjs");
test("Manker gate in Inspect and Compare · stage transfer, restoration, matching, steps and suggestions",async t=>{
  const p=await start(t), gate=mankerGate, passing=gate.solePassingMode+":"+gate.passingOrdinal;
  await p.click("#measure-e05 .inspect-light");
  await p.selectOption("#inspect-profile",gate.profile);
  await p.click('[id="inspect-setting-high:2"]');
  await p.click("#filter-toggle");
  await p.selectOption("#limit-lumens","min");
  await p.fill("#limit-lumens-min",gate.minLumens);
  await p.press("#limit-lumens-min","Enter");
  await p.selectOption("#limit-seconds","min");
  await p.fill("#limit-seconds-min-h",String(gate.minSeconds/3600));
  await p.press("#limit-seconds-min-h","Enter");
  assert.deepEqual(await p.locator("#inspect-view .qualification[data-state=pass]").evaluateAll(ns=>ns.map(n=>n.dataset.mode)),[passing]);
  await p.click("#send-left");
  await p.selectOption("#right-light",gate.light);
  assert.deepEqual(await modes(p),[passing,passing]);
  await p.selectOption("#right-mode","high");
  assert.equal(await p.locator(".schedule .chosen-stage").count(),2);
  assert.match(await delta(p,"seconds"),/^−1 h 58 m/);
  assert.match(await delta(p,"lumens"),/^\+220 lm/);
  await p.click("#swap-modes");
  assert.deepEqual(await modes(p),["high",passing]);
  assert.match(await delta(p,"seconds"),/^\+1 h 58 m/);
  await p.click("#left-previous");
  assert.deepEqual(await modes(p),["medium",passing]);
  await p.uncheck("#auto-match");
  await p.check("#auto-match");
  assert.deepEqual(await modes(p),[passing,passing]);
  await p.uncheck("#auto-match");
  assert.deepEqual(await modes(p),["medium",passing]);
  await showMatch(p);
  await p.fill("#target-lm","300");
  await match(p);
  assert.deepEqual(await modes(p),[passing,passing]);
  await p.selectOption("#match-preference","min");
  await match(p);
  assert.deepEqual(await modes(p),["",""]);
  const suggestion=p.locator("#left-pane button").filter({hasText:"Lower"});
  assert.match(await suggestion.innerText(),/High · Stage 2 of 3/);
  await suggestion.click();
  assert.deepEqual(await modes(p),[passing,""]);
  assert.equal(await p.locator(".schedule").last().innerText(),"");
  await close(p);
  await open(p);
  assert.deepEqual(await modes(p),[passing,""]);
  await p.selectOption("#left-profile","cool-14500");
  assert.deepEqual(await modes(p),["high","high"]);
});
test("Aurora stage details, unequal schedules, signaling guards and PD25R ordinary Turbo",async t=>{
  const p=await start(t);
  await p.click("#measure-a3 .inspect-light");
  const medium=p.locator('.mode-line[data-mode=med]');
  assert.match(await medium.innerText(),/200 lm[\s\S]*1 m 0 s[\s\S]*80 lm[\s\S]*1 h 30 m[\s\S]*1 h 31 min/);
  assert.equal(await p.locator(".mode-line[data-mode=strobe] input").count(),0);
  await p.click('[id="inspect-setting-med:2"]');
  await p.click("#send-right");
  await p.selectOption("#left-light","pd25");
  assert.deepEqual(await modes(p),["turbo","med:2"]);
  assert.match(await p.innerText("#left-mode option:checked"),/Turbo · 800 lm · 44 min/);
  assert.equal(await p.locator(".schedule .stage-row").count(),3);
  assert.equal(await p.locator(".schedule .mode-total").count(),1);
  assert.equal(await p.locator("#right-mode option[value=strobe]").count(),0);
  await p.selectOption("#left-light","e05");
  const schedules=p.locator(".schedule");
  for(const n of [0,1]) {
    const y=await Promise.all([0,1].map(i=>schedules.nth(i).locator(".stage-row").nth(n).boundingBox()));
    assert.equal(y[0].y,y[1].y);
  }
  await p.selectOption("#right-light","pd25");
  await p.selectOption("#left-light","ace");
  assert.equal(await p.locator(".schedule").count(),0);
});
test("PD25R and ACE · scene isolation, Inspect sources, steps, deltas, keyboard and focus return",async t=>{
  const p=await start(t);
  await p.click("#row-pd25 strong");
  const scene=await snapshot(p);
  await open(p);
  assert.equal(await p.getAttribute(":focus","data-analysis"),"inspect");
  assert.equal(await p.inputValue("#inspect-light"),"pd25");
  assert.equal(await p.locator("#inspect-view input").count(),5);
  assert.match(await p.innerText("#inspect-view"),/Signaling[\s\S]*Strobe/);
  await p.locator("#inspect-view summary").first().press("Enter");
  assert.match(await p.innerText("#inspect-view"),/PD25R Reference Manual · p. 2/);
  await p.locator(".mode-line summary").first().press("Enter");
  assert.match(await p.innerText("#inspect-view"),/reduced output/);
  await p.press("#inspect-setting-turbo","ArrowDown");
  await p.press("#send-left","Enter");
  await p.selectOption("#right-light","ace");
  assert.deepEqual(await modes(p),["high","turbo"]);
  assert.equal(await delta(p,"lumens"),"+950 lm · +271.4%");
  assert.equal(await delta(p,"weight"),"+24.3 g · +31.2%");
  await p.press("#left-next","ArrowRight");
  assert.ok(await p.isDisabled("#left-next"));
  for (const step of ["high","med","low","eco"]) {
    if (step!=="high") await p.focus("#left-previous");
    assert.equal(await focus(p),"left-previous");
    await p.keyboard.press("ArrowLeft");
    await p.click("#right-previous");
    assert.deepEqual(await modes(p),[step,step]);
  }
  assert.ok(await p.isDisabled("#left-previous"));
  assert.equal(await delta(p,"seconds"),"+486 h 0 m 0 s · +694.3%");
  await p.press("#right-next","ArrowRight");
  assert.deepEqual(await modes(p),["eco","low"]);
  await p.keyboard.press("Escape");
  await p.waitForSelector("#performance-open:focus");
  await open(p);
  assert.equal(await p.getAttribute(":focus","data-analysis"),"compare");
  assert.deepEqual(await modes(p),["eco","low"]);
  await close(p);
  await p.click("#measure-hds .inspect-light");
  assert.equal(await p.inputValue("#inspect-light"),"hds");
  await p.click("#inspect-setting-level-2");
  await p.click("#send-right");
  // Level 2 now has a published nominal output. Its runtime remains unknown.
  for (const direction of ["next","previous"]) assert.ok(await p.isEnabled("#right-"+direction));
  assert.equal(await delta(p,"lumens"),"−4.97 lm · −99.4%");
  assert.equal(await delta(p,"seconds"),"—");
  await p.click("#right-previous");
  assert.equal(await p.inputValue("#right-mode"),"level-1");
  assert.ok(await p.isDisabled("#right-previous"));
  await close(p);
  await p.waitForSelector("#measure-hds .inspect-light:focus");
  assert.deepEqual(await snapshot(p),scene);
});
test("English built-in mode labels preserve source names, stable IDs and literal custom labels",async t=>{
  const p=await start(t);
  const custom=await addLight(p,"Literal labels",[{label:"WYSOKI",lumens:"123"}]);
  await p.click("#measure-pd40r .inspect-light");
  const rows=p.locator("#inspect-view .mode-line label");
  assert.deepEqual(await rows.allTextContents(),["Turbo","High","Medium","Low"]);
  assert.match(await p.innerText("#inspect-view"),/Signaling[\s\S]*Strobe/);
  await p.click("#inspect-setting-średni");
  await p.locator("#inspect-view .rating-tools summary").first().click();
  assert.match(await p.innerText("#inspect-view"),/ŚREDNI/);
  await p.click("#send-right");
  assert.equal(await p.inputValue("#right-mode"),"średni");
  assert.equal(await p.innerText("#right-mode option:checked"),"Medium · 350 lm · 8 h 30 min");
  await p.selectOption("#left-light","ace");
  assert.deepEqual(await p.locator("#left-mode option").evaluateAll(opts=>opts.map(o=>o.text.split(" · ")[0])),
    ["Turbo","High","Medium","Low","Eco"]);
  await p.selectOption("#left-light",custom);
  assert.equal(await p.innerText("#left-mode option:checked"),"WYSOKI · 123 lm · Runtime unknown");
  await p.click("[data-analysis=explore]");
  assert.equal(await p.getAttribute("#pick-pd40r-wysoki","aria-label"),"Fenix PD40R V2.0 · High");
  assert.equal(await p.getAttribute("#pick-pd40r-średni","aria-label"),"Fenix PD40R V2.0 · Medium");
});
test("HDS Rotary shows all dial outputs and plots only documented runtime levels for each model",async t=>{
  const p=await start(t);
  await p.click("#measure-hds .inspect-light");
  await p.click("[data-layout-choice=split]");
  assert.equal(await p.inputValue("#inspect-profile"),"r1s-250");
  for (const [model,output] of [["r1s-250","9.4"],["r1s-325","11.1"]]) {
    if (model==="r1s-325") await p.selectOption("#inspect-profile",model);
    assert.match(await p.innerText("#inspect-view"),/theoretical outputs/);
    assert.equal(await p.locator("#inspect-view input[name=inspect-setting]").count(),24);
    const line=p.locator(".mode-line:has(#inspect-setting-level-16)");
    assert.ok((await line.innerText()).includes(output+" lm"));
    assert.match(await line.innerText(),/28 h 0 m 0 s/);
    assert.deepEqual(await p.locator('.plot-point[data-light="hds"]').evaluateAll(pts=>pts.map(pt=>pt.dataset.mode)),
      ["level-16","level-21","level-22","level-23","level-24"]);
  }
});
test("PD25R and ACE · independent runtime floor and ceiling, exact edges and separate drafts",async t=>{
  const p=await start(t);
  await open(p);
  await compare(p);
  await selectPair(p);
  assert.deepEqual(await values(p,"match-by","match-preference","target-lm"),["lumens","closest",""]);
  await showMatch(p);
  await p.fill("#target-lm","350.000001");
  await p.selectOption("#match-preference","min");
  await match(p);
  assert.deepEqual(await modes(p),["turbo","turbo"]);
  await p.fill("#target-lm","350");
  assert.equal(await feedback(p,"left"),"");
  assert.deepEqual(await modes(p),["turbo","turbo"]);
  await match(p);
  assert.deepEqual(await modes(p),["high","high"]);
  await p.selectOption("#match-by","seconds");
  const hours=p.locator("#match-time input").first();
  await hours.fill("2");
  await match(p);
  assert.deepEqual(await modes(p),["med","high"]);
  await p.selectOption("#match-preference","max");
  await match(p);
  assert.deepEqual(await modes(p),["high","turbo"]);
  await p.selectOption("#match-preference","closest");
  await match(p);
  assert.deepEqual(await modes(p),["high","high"]);
  for (const bad of ["0","2.5","2501999792984"]) {
    await hours.fill(bad);
    await match(p);
    assert.equal(await hours.getAttribute("aria-invalid"),"true");
    assert.deepEqual(await modes(p),["high","high"]);
  }
  await p.selectOption("#match-by","lumens");
  assert.equal(await p.inputValue("#target-lm"),"350");
  await p.fill("#target-lm","1e2");
  await match(p);
  assert.match(await p.innerText("#match-error"),/positive lumens/);
  await p.selectOption("#match-by","seconds");
  assert.equal(await hours.inputValue(),"2501999792984");
});
test("Custom reversed and duplicate outputs, geometric ties, unknown output and stale light recovery",async t=>{
  const p=await start(t);
  const id=await addLight(p,"Reversed",[{label:"Bright",lumens:"400",hours:"1"},{label:"First",lumens:"100",hours:"3"},
    {label:"Duplicate",lumens:"100",hours:"4"},{label:"Unknown",hours:"8"},{label:"Low",lumens:"25"}]);
  await open(p);
  await compare(p);
  await selectPair(p,id,"ace");
  assert.deepEqual(await modes(p),["1","turbo"]);
  await p.click("#left-previous");
  assert.equal(await p.inputValue("#left-mode"),"2");
  await p.selectOption("#left-mode","3");
  await p.click("#left-previous");
  assert.equal(await p.inputValue("#left-mode"),"5");
  await p.click("#left-next");
  assert.equal(await p.inputValue("#left-mode"),"2");
  await showMatch(p);
  await p.fill("#target-lm","200");
  await match(p);
  assert.equal(await p.inputValue("#left-mode"),"1");
  await p.fill("#target-lm","100");
  await match(p);
  assert.equal(await p.inputValue("#left-mode"),"3");
  await p.selectOption("#match-by","seconds");
  await p.locator("#match-time input").first().fill("6");
  await p.selectOption("#match-preference","min");
  await match(p);
  assert.equal(await p.inputValue("#left-mode"),"");
  assert.match(await feedback(p,"left"),/known output/);
  await p.locator("#left-pane button").filter({hasText:"Higher"}).click();
  assert.equal(await p.inputValue("#left-mode"),"4");
  for (const direction of ["next","previous"]) assert.ok(await p.isDisabled("#left-"+direction));
  assert.equal(await delta(p,"lumens"),"—");
  assert.equal(await delta(p,"weight"),"—");
  await close(p);
  accept(p);
  await p.locator("#row-"+id).getByText("Remove").click();
  await open(p);
  assert.deepEqual(await values(p,"left-light","right-light"),["aaa","ace"]);
  assert.equal(await feedback(p,"left"),"");
  assert.match(await feedback(p,"right"),/At least/);
});
test("Manual recovery after reopening, suggestion lifetime, independent feedback and Use current pair",async t=>{
  const p=await start(t);
  await open(p);
  await compare(p);
  await showMatch(p);
  for (const fail of [false,true]) {
    await selectPair(p);
    await p.selectOption("#match-preference","min");
    await p.fill("#target-lm",fail?"900":"100");
    for (const route of ["menu","transfer","light",fail?"suggestion":"step"]) {
      await p.selectOption("#left-light","pd25");
      await match(p);
      const right=await feedback(p,"right"), rightMode=await p.inputValue("#right-mode");
      assert.match(right,/At least/);
      assert.match(await feedback(p,"left"),fail?/No steady/:/At least/);
      if (route==="light") await p.selectOption("#left-light","e12");
      if (route==="menu") await p.selectOption("#left-mode","eco");
      if (route==="step") await p.click("#left-next");
      if (route==="suggestion") {
        await p.locator("#left-pane button").filter({hasText:"Lower"}).press("Enter");
        assert.equal(await focus(p),"left-mode");
      }
      if (route==="transfer") {await inspect(p);await p.click("#send-left");}
      // The Inspect transfer is Aurora High. Its manual feedback must identify the exact stage.
      assert.equal(await feedback(p,"left"),route==="light"?"":route==="transfer"?"Manual · High · Stage 1 of 2":"Manual");
      assert.equal(await p.locator("#left-pane button").count(),2);
      assert.equal(await feedback(p,"right"),right);
      assert.equal(await p.inputValue("#right-mode"),rightMode);
    }
    await match(p);
    if (fail) {
      await close(p);
      await addLight(p,"Unrelated");
      await open(p);
      assert.equal(await p.inputValue("#left-mode"),"");
      assert.match(await feedback(p,"left"),/No steady/);
      await showMatch(p);
      await p.fill("#target-lm","1");
      assert.equal(await feedback(p,"left"),"");
      await close(p);
      await open(p);
      assert.equal(await p.inputValue("#left-mode"),"");
      assert.ok(await p.isEnabled("#left-mode"));
      await p.selectOption("#left-mode","low");
      assert.equal(await feedback(p,"left"),"Manual");
      await p.fill("#target-lm","900");
      await match(p);
    }
    await p.click("#use-pair");
    assert.deepEqual(await values(p,"left-light","right-light"),["aaa","e12"]);
    for (const side of ["left","right"]) assert.equal(await feedback(p,side),"");
  }
});
