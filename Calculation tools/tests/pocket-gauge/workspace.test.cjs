const { test, before, after } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("@playwright/test");
const { resolve } = require("node:path");
const { pathToFileURL } = require("node:url");
const { checkedPage, emulate, idle, resize } = require("./browser-page.cjs");

const url = pathToFileURL(require("./page-path.cjs")).href;
const workspace = "pocket-gauge.workspace.v1", hand = "pocket-gauge.hand.v1", legacy = "astra-hand-fit";
const grip = { width: 95, tail: -15, anchor: "little-finger", alignment: "calibrated" };
let browser;
before(async () => { browser = await chromium.launch({channel: "chrome", args: ["--enable-unsafe-swiftshader"]}); });
after(async () => browser?.close());
const ready = page => page.waitForSelector('body[data-ready="true"]');
const reload = async page => { await page.reload(); await ready(page); };
const read = (page, key = workspace) => page.evaluate(k => JSON.parse(localStorage.getItem(k)), key);
const mode = (page, value) => page.locator('.modebar [data-mode="' + value + '"]').click();
const light = page => page.locator("#held-model");
async function start(t, records = {}, fail = "", owner = browser) {
  const page = await checkedPage(owner);
  t.after(() => page.close());
  await page.addInitScript(({ records, fail }) => {
    if (!sessionStorage.getItem("seed")) {
      sessionStorage.setItem("seed", "yes");
      for (const [key, value] of Object.entries(records)) localStorage.setItem(key, JSON.stringify(value));
    }
    window.fail = fail;
    window.writes = [];
    const original = Storage.prototype.setItem;
    Storage.prototype.setItem = function(key, value) {
      window.writes.push(key);
      if (key === window.fail) throw new DOMException("Quota failure", "QuotaExceededError");
      return original.call(this, key, value);
    };
  }, {records, fail});
  await page.goto(url);
  await ready(page);
  return page;
}
async function seed(page, scene) {
  await page.evaluate(([key, value]) => localStorage.setItem(key, JSON.stringify(value)), [workspace, scene]);
  await reload(page);
}
async function settled(page) {
  await page.waitForFunction(() => window.writes.includes("pocket-gauge.workspace.v1"));
  return read(page);
}

const shortcuts = "pocket-gauge.shortcuts.v1";
const groups = "pocket-gauge.groups.v1";
const library = p => p.click("#library-open");
async function createGroup(p,name) {
  await p.fill("#group-name",name);
  await p.press("#group-name","Enter");
}
async function groupAction(p,label,index=0,accept=true) {
  p.once("dialog",d=>accept ? d.accept() : d.dismiss());
  await p.locator("#group-list li").nth(index).getByRole("button",{name:label}).click({timeout:5000});
}
const bytes = p => p.evaluate(()=>({...localStorage}));

test("Visibility closes gaps and restores catalog order after reverse reveals and reload", async t=>{
  const p = await start(t,{[legacy]:{}});
  const initial = await read(p);
  const toggle = id => p.click("#row-"+id+" .eye");
  const snapshot = async () => {
    await mode(p,"overlay");
    const scene = await read(p);
    await mode(p,"bench");
    return scene;
  };
  await p.click("#ref-coin");
  await p.press("#scene","ArrowRight");
  for (const id of ["a3","aaa","e05","hds","pd35r","pd36r","pd40r"]) await toggle(id);
  await reload(p);
  for (const id of ["pd40r","pd36r","pd35r"]) await toggle(id);
  const ids = ["e12","pd25","ace","pd35r","pd36r","pd40r"];
  const check = scene => {
    assert.deepEqual(scene.order.filter(id=>scene.visibility[id]),ids);
    assert.equal(scene.visibility.coin,false);
    assert.equal(scene.bench.view,"free");
    assert.equal(scene.bench.fitted,true);
    const x = id => scene.placements[id].origin[0];
    for (const [i,id] of ids.entries()) {
      if (i) assert.ok(x(id)>x(ids[i-1]),id);
      // The widest adjacent pair is under 60 mm center to center with a 24 mm gap.
      if (i) assert.ok(x(id)-x(ids[i-1]) < 60, "unexpected gap before "+id);
    }
  };
  const compact = await snapshot();
  check(compact);
  const old = structuredClone(compact);
  old.mode = "bench";
  old.placements = initial.placements;
  [old.placements.pd35r,old.placements.pd40r] = [old.placements.pd40r,old.placements.pd35r];
  old.active = "pd36r";
  old.checked = ["pd36r","pd40r"];
  await seed(p,old);
  await p.click("#line-up-visible");
  const repaired = await snapshot();
  check(repaired);
  assert.deepEqual(repaired.placements,compact.placements);
  assert.equal(repaired.active,old.active);
  assert.deepEqual(repaired.checked,old.checked);
  assert.equal(repaired.bench.yaw,old.bench.yaw);
});

test("Original seven-light workspaces and groups keep placements and selections", async t=>{
  const p = await start(t);
  await p.click("#row-ace .name");
  const scene = await settled(p);
  for (const id of scene.order.splice(7)) {
    delete scene.placements[id];
    delete scene.visibility[id];
  }
  scene.placements.ace.origin = [150,3,0];
  const q = await start(t,{[workspace]:scene,[groups]:{version:1,items:[{name:"Original",scene}]}});
  assert.equal(await q.innerText("#count"),"7 of 10");
  assert.equal(await q.locator("#row-ace.bench-selected").count(),1);
  await q.click("#show-all");
  const expanded = await settled(q);
  assert.deepEqual(expanded.placements.ace,scene.placements.ace);
  for (const id of ["pd35r","pd36r","pd40r"]) {
    assert.equal(expanded.visibility[id],true);
    assert.equal(expanded.placements[id].placed,true);
  }
  await library(q);
  await groupAction(q,"Load");
  assert.equal(await q.innerText("#count"),"7 of 10");
  assert.deepEqual((await read(q)).placements.ace,scene.placements.ace);
});
test("Library restores independent catalogs, controls, mode, table and camera poses without handoffs",async t=>{
  const p=await start(t,{[legacy]:grip});
  p.setDefaultTimeout(6000);
  await library(p);
  await createGroup(p,"Factory");
  await p.click("#library-close");
  await p.click("#add-light");
  for (const [key,value] of Object.entries({name:"Task light",length:84,head:20,body:18}))
    await p.fill("#custom-"+key,String(value));
  await p.click("#custom-dialog [type=submit]");
  const id=(await p.getAttribute("#models [id^=row-custom]","id")).slice(4);
  await p.click("#row-"+id+" strong");
  // Plan table: [data-pair] step removed.
  await p.check("#measure-ace [type=radio]");
  await p.click("#row-ace .eye");
  await p.click("[data-sort=head]");
  await p.check("#visible-only");
  await p.click("[data-bench=arrange]");
  await p.press("#scene","ArrowRight");
  await p.click("#plus");
  await p.click("#turn-card");
  await mode(p,"overlay");
  await p.selectOption("#pair-comparison",id); // Plan table: selector swap
  await p.selectOption(".overlay-layout-select","side-by-side");
  await p.click(".overlay-layout [data-zoom=in]");
  await mode(p,"hand");
  await light(p).selectOption("hds");
  await p.click(".hand-stage [data-zoom=in]");
  await p.click("[data-unit=in]");
  await library(p);
  const name="<em>My lights</em>";
  await createGroup(p,"  "+name+" ");
  assert.equal(await p.locator("#group-list em").count(),0);
  const expected=await read(p,groups), scene=expected.items[1].scene;
  assert.equal(expected.items[1].name,name);
  assert.equal(scene.active,id);
  assert.equal(scene.pair[1],id);
  assert.equal(scene.handLight,"hds");
  assert.equal(scene.sort.key,"head");
  assert.equal(scene.visibleOnly,true);
  for(const key of ["hand","overlay","bench"]) assert.ok(scene[key].zoom>1);
  await createGroup(p,name);
  assert.match(await p.innerText("#library-status"),/already exists/);
  await createGroup(p,"\u200b");
  assert.match(await p.innerText("#library-status"),/printable/);
  await p.click("#library-close");
  await p.selectOption("#appearance","dark");
  await p.selectOption("[data-field=alignment]","head");
  await library(p);
  const personal=await bytes(p);
  await groupAction(p,"Load",0,false);
  assert.ok(await p.isVisible("#library"));
  await groupAction(p,"Load");
  assert.equal(await p.locator("#row-"+id).count(),0);
  assert.equal(await p.isChecked("#visible-only"),false);
  await p.fill("#light-search","zzz");
  await library(p);
  await groupAction(p,"Load",1);
  assert.equal(await p.inputValue("#light-search"),"");
  assert.equal(await light(p).inputValue(),"hds");
  assert.equal(await p.inputValue("[data-field=alignment]"),"head");
  assert.equal(await p.inputValue("#appearance"),"dark");
  assert.equal(await p.getAttribute("body","data-mode"),"hand");
  assert.equal(await p.isChecked("#visible-only"),true);
  assert.equal(await p.getAttribute(".data [aria-sort]","aria-sort"),"ascending");
  assert.deepEqual(await read(p),scene);
  await library(p);
  await createGroup(p,"Recaptured");
  assert.deepEqual((await read(p,groups)).items[2].scene,scene);
  await p.click("#library-close");
  await mode(p,"overlay");
  assert.equal(await p.inputValue(".overlay-layout-select"),"side-by-side");
  assert.equal(await p.inputValue("#pair-comparison"),id); // Plan table: selector swap
  await p.click(".overlay-layout [data-zoom=out]");
  await mode(p,"bench");
  assert.equal((await read(p)).overlay.zoom,1);
  // Plan table: no [data-pair] state to assert.
  assert.equal(await p.getAttribute("#row-ace .eye","aria-pressed"),"false");
  await reload(p);
  assert.equal(await p.isChecked("#visible-only"),true);
  assert.equal(await p.getAttribute(".data [aria-sort]","aria-sort"),"ascending");
  assert.deepEqual((await read(p)).placements,scene.placements);
  assert.deepEqual((await read(p,groups)).items.slice(0,2),expected.items);
  assert.equal((await bytes(p))[hand],personal[hand]);
});

test("Library failures preserve saved groups and current work, allow cancellation, retry and temporary Load",async t=>{
  const p=await start(t);
  p.setDefaultTimeout(6000);
  const fault=key=>p.evaluate(k=>window.fail=k,key);
  await library(p);
  await fault(groups);
  await createGroup(p,"First");
  assert.equal(await read(p,groups),null);
  assert.match(await p.innerText("#library-status"),/Quota failure/);
  await fault("");
  await p.click("#library-actions :text('Retry')");
  const saved=await read(p,groups);
  await groupAction(p,"Delete",0,false);
  await fault(groups);
  await groupAction(p,"Delete");
  assert.match(await p.innerText("#library-status"),/Quota failure/);
  assert.deepEqual(await read(p,groups),saved);
  await p.click("#library-actions :text('Cancel')");
  await p.click("#library-close");
  await mode(p,"overlay");
  const prior=await read(p);
  await library(p);
  await p.evaluate(key=>{
    const write=Storage.prototype.setItem;
    Storage.prototype.setItem=function(k,v) {
      if(k===key && JSON.parse(v).mode==="bench") throw Error("Replacement failed");
      return write.call(this,k,v);
    };
  },workspace);
  await groupAction(p,"Load");
  assert.match(await p.innerText("#library-status"),/Replacement failed/);
  assert.equal(await p.getAttribute("body","data-mode"),"overlay");
  assert.deepEqual(await read(p),prior);
  await p.click("#library-actions :text('Cancel')");
  await fault(workspace);
  await groupAction(p,"Load");
  assert.match(await p.innerText("#library-status"),/Current workspace.*Quota failure/);
  await p.click("#library-actions :text('Continue temporarily')");
  assert.equal(await p.getAttribute("body","data-mode"),"bench");
  assert.deepEqual(await read(p),prior);
  await library(p);
  assert.ok(await p.isDisabled("#group-create button"));
  assert.ok(await p.isDisabled("#group-list :text('Delete')"));
  await reload(p);
  await library(p);
  await groupAction(p,"Delete");
  assert.deepEqual(await read(p,groups),{version:1,items:[]});
});

test("Library contention keeps Apply, Load, legacy migration and pagehide temporary until writer exits",async t=>{
  const context=await browser.newContext();
  t.after(()=>context.close());
  const owner=await start(t,{},"",context);
  await library(owner);
  await createGroup(owner,"Bench");
  await owner.click("#library-close");
  await mode(owner,"overlay");
  const reader=await start(t,{[legacy]:grip},"",context);
  const original=await bytes(owner);
  assert.equal(await reader.getAttribute("body","data-mode"),"overlay");
  await library(reader);
  assert.ok(await reader.isDisabled("#group-create button"));
  assert.ok(await reader.isDisabled("#group-list :text('Delete')"));
  await groupAction(reader,"Load");
  assert.equal(await reader.getAttribute("body","data-mode"),"bench");
  await mode(reader,"hand");
  await reader.click(".hand-calibration summary");
  await reader.click("[data-size='70']");
  await reader.click("[data-apply]");
  await reader.evaluate(()=>dispatchEvent(new PageTransitionEvent("pagehide")));
  assert.deepEqual(await reader.evaluate(()=>window.writes),[]);
  assert.deepEqual(await bytes(owner),original);
  await mode(owner,"hand");
  await light(owner).selectOption("ace");
  await owner.close();
  await reload(reader);
  assert.equal(await light(reader).inputValue(),"ace");
  assert.deepEqual((await read(reader,hand)).current,grip);
  await library(reader);
  assert.ok(await reader.isEnabled("#group-create button"));
});
test("Library placement history and rejection survive Load, stale callbacks and reset",async t=>{
  const p=await start(t,{[legacy]:grip});
  const scene=await read(p);
  const placed=structuredClone(scene);
  placed.placements.hand.placed=true;
  const blocked=structuredClone(scene);
  blocked.active="e12";
  blocked.placements.e12.origin=[9940,0,0];
  for (const id of ["hds","ace"]) {
    blocked.visibility[id]=false;
    blocked.placements[id].placed=false;
  }
  const records={version:1,items:[scene,placed,blocked].map((scene,i)=>({name:"Test "+i,scene}))};
  await p.evaluate(([key,value])=>localStorage.setItem(key,JSON.stringify(value)),[groups,records]);
  await reload(p);
  for (const i of [0,1,2]) {
    await p.evaluate(index=>{
      const get=id=>document.getElementById(id);
      document.querySelector("[data-unit=in]").click();
      get("library-open").click();
      window.writes=[];
      window.confirm=()=>true;
      get("group-list").children[index].querySelector("button").click();
    },i);
    await idle(p);
    assert.deepEqual(await p.evaluate(()=>window.writes),[workspace,workspace]);
    assert.deepEqual(await read(p),records.items[i].scene);
    if (i<2) {
      for(const repeat of [false,true]) {
        if (repeat) await p.click("#ref-hand");
        await p.click("#ref-hand");
        await idle(p);
        assert.equal((await read(p)).placements.hand.origin[0]===0,i===1);
      }
      await p.click("[data-bench=reset]");
      await idle(p);
      assert.equal((await read(p)).placements.hand.placed,false);
    } else {
      await p.click("#show-all");
      assert.match(await p.innerText(".storage-status"),/10,000/);
      await idle(p);
      assert.deepEqual(await read(p),blocked);
      await p.press("#measure-hds","Enter");
      await idle(p);
      const partial=await read(p);
      assert.equal(partial.active,"hds");
      await p.press("#measure-ace","Enter");
      await idle(p);
      assert.deepEqual(await read(p),partial);
    }
    assert.deepEqual(await read(p,groups),records);
  }
});

test("Library protects malformed records independently and reset cancels queued saves",async t=>{
  const p=await start(t,{[legacy]:grip,[groups]:{version:2,items:[]}});
  const before=await bytes(p);
  await library(p);
  assert.ok(await p.isDisabled("#group-create button"));
  assert.match(await p.innerText("#library-reason"),/Reset/);
  await p.click("#library-close");
  await p.evaluate(key=>window.fail=key,groups);
  p.once("dialog",d=>d.accept());
  await p.click("[data-notice=groups] button");
  assert.match(await p.innerText(".storage-status"),/Quota failure/);
  assert.deepEqual(await bytes(p),before);
  await Promise.all([p.waitForEvent("load"),p.evaluate(()=>{
    window.fail="";
    window.confirm=()=>true;
    document.querySelector("[data-unit=in]").click();
    document.querySelector("[data-notice=groups] button").click();
  })]);
  await ready(p);
  assert.deepEqual(await bytes(p),{...before,[groups]:JSON.stringify({version:1,items:[]})});
  await mode(p,"overlay");
  await library(p);
  await createGroup(p,"Readable");
  await p.evaluate(key=>localStorage.setItem(key,"{"),workspace);
  await reload(p);
  await library(p);
  await groupAction(p,"Load");
  assert.equal(await p.getAttribute("body","data-mode"),"overlay");
  await mode(p,"hand");
  assert.equal((await bytes(p))[workspace],"{");
  assert.deepEqual(await p.evaluate(()=>window.writes),[]);
});

test("Library snapshot limits survive encoding and reject unsupported groups without overwriting storage",async t=>{
  const p=await start(t,{[legacy]:grip});
  const scene=await read(p);
  Object.assign(scene.bench,{height:.1,center:[-50000,0,50000],zoom:2.8,fitted:false,yaw:Math.PI,pitch:-Math.PI/2});
  Object.assign(scene.overlay,{opacity:0,divider:1,zoom:.6,fitted:false});
  Object.assign(scene.hand,{zoom:.55,fitted:false});
  scene.placements.hand.origin=[-10000,0,10000];
  await seed(p,scene);
  await library(p);
  await createGroup(p,"Limits");
  assert.deepEqual((await read(p,groups)).items[0].scene,scene);
  await groupAction(p,"Load");
  assert.deepEqual(await read(p),scene);
  const prior=await read(p,groups);
  for(const mutation of [
    g=>g.items.push(g.items[0]),g=>g.items[0].name=" Name ",
    g=>delete g.items[0].scene.sort,g=>g.items[0].scene.sort={key:"name",direction:2},
    g=>g.items[0].scene.visibleOnly="false",g=>g.items[0].scene.placements.a3.placed=false,
    g=>g.items[0].scene.pair=["hds","hds"],g=>g.items[0].scene.overlay.zoom=0,
    g=>g.items[0].scene.placements.hand.origin[0]=10001,g=>g.items[0].scene.overlay.opacity=1.001,
    g=>g.items[0].scene.bench.height=0,g=>g.items[0].scene.order[0]="e12",
    g=>delete g.items[0].scene.visibility.coin,g=>g.items[0].scene.bench.center[1]=Infinity
  ]) {
    const invalid=structuredClone(prior);
    mutation(invalid);
    const raw=JSON.stringify(invalid,(_,v)=>v===Infinity ? "nonfinite" : v).replace('"nonfinite"',"1e999");
    await p.evaluate(([k,v])=>localStorage.setItem(k,v),[groups,raw]);
    await reload(p);
    assert.match(await p.innerText(".storage-status"),/groups.*unsupported/);
    assert.equal((await bytes(p))[groups],raw);
    assert.deepEqual(await read(p),scene);
  }
});

test("Workspace reset uses fresh defaults even after temporary catalog changes",async t=>{
  const p=await start(t,{[workspace]:{version:2}});
  await p.click("#add-light");
  for (const [key,value] of Object.entries({name:"Temporary",length:84,head:20,body:18}))
    await p.fill("#custom-"+key,String(value));
  await p.click("#custom-dialog [type=submit]");
  assert.equal(await p.locator("#models [id^=row-custom]").count(),1);
  p.once("dialog",d=>d.accept());
  await Promise.all([p.waitForEvent("load"),p.click("[data-notice=workspace] button")]);
  await ready(p);
  assert.deepEqual((await read(p)).lights,[]);
  assert.equal(await p.locator("#models [id^=row-custom]").count(),0);
});

test("Scene boundaries reject invalid workspace and group encoding before storage",async t=>{
  const {mkdtempSync,readFileSync,writeFileSync,rmSync}=require("node:fs");
  const dir=mkdtempSync(resolve(require("node:os").tmpdir(),"library-codec-"));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const file=resolve(dir,"index.html");
  writeFileSync(file,readFileSync(require("./page-path.cjs"),"utf8").replace("startWorkspace();",
    "startWorkspace(); window.codec = {writeRecord,addGroup,sceneSnapshot};"));
  const p=await checkedPage(browser);
  t.after(()=>p.close());
  await p.goto(pathToFileURL(file).href);
  await ready(p);
  await p.click("#add-light");
  for (const [key,value] of Object.entries({name:"A",length:84,head:20,body:18}))
    await p.fill("#custom-"+key,String(value));
  await p.click("#custom-dialog [type=submit]");
  await p.locator("#models [id^=row-custom]").getByText("Duplicate").click();
  await p.click("#custom-dialog [type=submit]");
  await mode(p,"overlay");
  await library(p);
  await createGroup(p,"Valid");
  const original=await bytes(p);
  const rejected=await p.evaluate(()=>{
    const scene=codec.sceneSnapshot();
    return [
      s=>s.lights[1].badge=s.lights[0].badge,s=>s.lights[1].id=s.lights[0].id,
      s=>s.bench.center[0]=Infinity,s=>s.bench.height=0,s=>s.overlay.zoom=0,
      s=>s.overlay.divider=1.01,s=>s.overlay.opacity=-.01,s=>s.pair=["ace","ace"],
      s=>s.hand.yaw=NaN,s=>s.placements.hand.origin[2]=-10001,s=>delete s.visibility.ace,
      s=>s.checked=["coin"],s=>s.checked=["hds","hds"],s=>s.placements.hand.placed="true"
    ].map(mutate=>{
      const copy=structuredClone(scene);
      mutate(copy);
      const failures=[];
      const failure=reason=>failures.push(reason);
      return !codec.writeRecord("workspace",copy,{failure}) && !codec.addGroup("Invalid",copy,failure) &&
        failures.length===2 && JSON.stringify(scene)===JSON.stringify(codec.sceneSnapshot());
    });
  });
  assert.ok(rejected.every(Boolean));
  assert.deepEqual(await bytes(p),original);
});

for(const failure of ["storage","missing","throw","reject","bfcache","single","group-security","legacy"])
  test("Storage access and writer ownership after "+failure,async t=>{
    const p=await checkedPage(browser);
    t.after(()=>p.close());
    p.setDefaultTimeout(5000);
    await p.addInitScript(({failure,groups,legacy})=>{
      localStorage.setItem(legacy,JSON.stringify({light:"ace"}));
      window.writes=[];
      const set=Storage.prototype.setItem,get=Storage.prototype.getItem;
      Storage.prototype.setItem=function(k,v){writes.push(k);return set.call(this,k,v);};
      if(failure==="storage") Object.defineProperty(window,"localStorage",{get(){throw Error("Inaccessible");}});
      Storage.prototype.getItem=function(k){
        if(failure==="single" && k===groups) throw Error("Unavailable record");
        if(failure==="group-security" && k===groups) throw new DOMException("Unavailable group","SecurityError");
        if(failure==="legacy" && k===legacy) throw Error("Unavailable legacy source");
        return get.call(this,k);
      };
      if(["missing","throw","reject"].includes(failure)) Object.defineProperty(navigator,"locks",{
        value:failure==="missing" ? undefined : {request(){
          if(failure==="reject") return Promise.reject(Error("Failed lock"));
          throw Error("No lock");
        }}
      });
    },{failure,groups,legacy});
    await p.goto(url);
    await ready(p);
    if(failure==="bfcache") await p.evaluate(()=>{
      dispatchEvent(new PageTransitionEvent("pagehide",{persisted:true}));
      dispatchEvent(new PageTransitionEvent("pageshow",{persisted:true}));
      window.writes=[];
    });
    await mode(p,"hand");
    assert.equal(await light(p).inputValue(),["storage","legacy"].includes(failure) ? "a3" : "ace");
    await light(p).selectOption("hds");
    if(["single","group-security","legacy"].includes(failure)) {
      assert.equal((await read(p))?.handLight,"hds");
      assert.ok(await p.evaluate(async()=> (await navigator.locks.query()).held.some(l=>l.name==="pocket-gauge-writer")));
      assert.equal(await p.locator("[data-notice=temporary]").count(),0);
      if(failure==="legacy") {
        assert.match(await p.innerText("[data-notice=legacy]"),/could not be read/);
        assert.equal(await read(p,hand),null);
        await p.selectOption("[data-field=alignment]","head");
        assert.equal((await read(p,hand)).current.alignment,"head");
        assert.equal((await bytes(p))[legacy],JSON.stringify({light:"ace"}));
      } else {
        assert.ok(await p.isVisible("[data-notice=groups] button"));
        assert.ok(!await p.evaluate(key=>window.writes.includes(key),groups));
      }
    } else {
      assert.equal(await p.locator(".storage-status button").count(),1,failure);
      assert.match(await p.innerText(".storage-status"),/Reload/);
      assert.deepEqual(await p.evaluate(()=>window.writes),[],failure);
    }
    await library(p);
    if(failure==="legacy") {
      await createGroup(p,"Unaffected");
      assert.equal((await read(p,groups)).items[0].scene.handLight,"hds");
    } else assert.ok(await p.isDisabled("#group-create button"));
    await p.close();
  });

test("Library dialog supports touch, keyboard and long names at all workspace sizes",async t=>{
  const p=await checkedPage(browser,{hasTouch:true,reducedMotion:"reduce"});
  t.after(()=>p.close());
  await p.goto(url);
  await ready(p);
  await p.press("#library-open","Enter");
  assert.equal(await p.evaluate(()=>document.activeElement.id),"group-name");
  await createGroup(p,"M".repeat(60));
  await p.keyboard.press("Escape");
  assert.equal(await p.evaluate(()=>document.activeElement.id),"library-open");
  for(const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
    await resize(p, width, height);
    for(const colorScheme of ["light","dark"]) {
      await emulate(p, {colorScheme});
      await p.tap("#library-open");
      assert.ok(await p.evaluate(()=>{
        const d=document.querySelector("#library");
        return document.documentElement.scrollWidth<=innerWidth && d.scrollWidth<=d.clientWidth &&
          [...document.querySelectorAll("#library button,#library input,#library-open")].every(n=>
            n.offsetWidth>=44 && n.offsetHeight>=44);
      }),width+" "+colorScheme);
      if(process.env.ASTRA_CAPTURES)
        await p.screenshot({path:resolve(process.env.ASTRA_CAPTURES,"library-"+width+"-"+colorScheme+".png")});
      await p.tap("#library-close");
    }
  }
});
test("Shortcut preference survives reload and retries independently after quota failure", async t => {
  const page = await start(t);
  await page.click("#notes");
  await page.uncheck("#character-keys");
  assert.deepEqual(await read(page,shortcuts),{version:1,enabled:false});
  await reload(page);
  await page.locator("#scene").press("2");
  assert.equal(await page.evaluate(() => document.body.dataset.mode),"bench");
  await page.evaluate(key => window.fail = key,shortcuts);
  await page.click("#notes");
  await page.check("#character-keys");
  await page.keyboard.press("Escape");
  assert.equal((await read(page,shortcuts)).enabled,false);
  assert.match(await page.innerText(".storage-status"),/Unsaved shortcuts.*Quota failure/);
  await page.evaluate(() => window.fail = "");
  await page.click('[data-notice="shortcuts"] button');
  assert.equal((await read(page,shortcuts)).enabled,true);
  assert.equal(await read(page),null);
});

test("Shortcut preference protects unsupported records until confirmed reset", async t => {
  const invalid = {version:2,enabled:false};
  const page = await start(t,{[shortcuts]:invalid});
  assert.match(await page.innerText(".storage-status"),/shortcuts.*unsupported/);
  await page.click("#notes");
  assert.equal(await page.isChecked("#character-keys"),true);
  await page.uncheck("#character-keys");
  await page.keyboard.press("Escape");
  assert.deepEqual(await read(page,shortcuts),invalid);
  page.once("dialog",dialog => dialog.accept());
  await Promise.all([page.waitForEvent("load"),page.click('[data-notice="shortcuts"] button')]);
  await ready(page);
  assert.deepEqual(await read(page,shortcuts),{version:1,enabled:true});
  assert.equal(await read(page),null);
});

test("Shortcut preference reads and edits in memory only in a competing tab", async t => {
  const context = await browser.newContext();
  t.after(() => context.close());
  const writer = await start(t,{[shortcuts]:{version:1,enabled:false}},"",context);
  const reader = await start(t,{},"",context);
  assert.match(await reader.innerText(".storage-status"),/temporary/);
  await reader.click("#notes");
  assert.equal(await reader.isChecked("#character-keys"),false);
  await reader.check("#character-keys");
  await reader.keyboard.press("Escape");
  await reader.locator("#scene").press("2");
  assert.equal(await reader.evaluate(() => document.body.dataset.mode),"overlay");
  assert.deepEqual(await reader.evaluate(() => window.writes),[]);
  await reader.close();
  assert.deepEqual(await read(writer,shortcuts),{version:1,enabled:false});
});

test("Fallback fullscreen consumes Escape before active and checked lights clear", async t => {
  const page = await start(t);
  await page.evaluate(() => Element.prototype.requestFullscreen = async () => { throw Error("Unavailable"); });
  await page.click("#row-hds .name");
  // Plan table: [data-pair] step removed.
  await page.click("#expand-workspace");
  await page.waitForSelector(".workspace.expanded");
  await page.keyboard.press("Escape");
  assert.equal(await page.locator(".workspace.expanded").count(),0);
  assert.equal(await page.locator("#row-hds.bench-selected").count(),1);
  // Plan table: no [data-pair] state to assert.
  assert.equal(await page.evaluate(() => document.activeElement.id),"expand-workspace");
  await page.keyboard.press("Escape");
  assert.equal(await page.locator(".bench-selected").count(),0); // Plan table: no [data-pair] to assert
});

test("Pair precedence follows lineup then deliberate choices, visibility and handoffs", async t => {
  const page = await start(t,{ [legacy]: {} });
  const scene = await read(page);
  scene.order.reverse();
  scene.active = "hds";
  scene.baseline = "e05";
  for (const id of scene.order) scene.visibility[id] = ["hds","e05"].includes(id);
  await seed(page,scene);
  const pair = () => page.evaluate(() => ["reference","candidate"].map(role =>
    document.getElementById(role==="reference"?"pair-reference":"pair-comparison").value)); // Plan table: selector swap
  await mode(page,"overlay");
  assert.deepEqual(await pair(),["hds","e05"]);
  assert.equal((await read(page)).pair,null);
  await mode(page,"bench");
  await page.click("#show-all");
  await mode(page,"overlay");
  assert.deepEqual(await pair(),["aaa","e12"]);
  await mode(page,"bench");
  // Plan table: [data-pair] steps replaced by choosing both lights in the pair bar, then Overlay.
  await page.selectOption("#pair-reference","ace");
  await page.selectOption("#pair-comparison","e05");
  await mode(page,"overlay");
  assert.deepEqual(await pair(),["ace","e05"]);
  await page.selectOption("#pair-reference","e05"); // Plan table: selector swap
  assert.deepEqual(await pair(),["e05","ace"]);
  await page.selectOption("#pair-comparison","a3"); // Plan table: selector swap
  await page.click("#pair-swap"); // Plan table: selector swap
  assert.deepEqual(await pair(),["a3","e05"]);
  await mode(page,"hand");
  assert.equal(await light(page).inputValue(),"e05");
  await light(page).selectOption("aaa");
  await mode(page,"bench");
  await page.click("#row-hds .isolate");
  assert.equal(await page.innerText("#count"),"1 of 10");
  // Plan table: no [data-pair] to assert.
  await page.click("#row-hds .eye");
  assert.equal(await page.innerText("#count"),"0 of 10");
  await mode(page,"hand");
  assert.equal(await light(page).inputValue(),"aaa");
  await mode(page,"bench");
  await page.locator("#measure-ace [data-dimension=length]").click();
  assert.equal(await page.locator("#row-ace .eye").getAttribute("aria-pressed"),"true");
  await page.click("[data-bench=arrange]");
  await page.click("#ref-coin + button");
  await mode(page,"hand");
  assert.equal(await light(page).inputValue(),"ace");
  await mode(page,"bench");
  await page.click("[data-bench=reset]");
  await mode(page,"overlay");
  // Plan table: the table pick of ace above set it as the comparison.
  assert.deepEqual(await pair(),["a3","ace"]);
  const reset = await read(page);
  assert.equal(reset.active,null);
  assert.deepEqual(reset.checked,[]);
  assert.equal(reset.baseline,"e05");
  assert.equal(reset.handLight,"ace");
});

for (const fallback of [false,true]) test("Placement rejection preserves selection on table reveal and rolls back all Show all candidates"+
  (fallback ? " under Renderer fallback" : ""), async t => {
  const owner = fallback ? await chromium.launch({channel:"chrome",args:["--disable-webgl"]}) : browser;
  const page = await start(t,{ [legacy]: {} },"",owner);
  if (fallback) {
    t.after(() => owner.close());
    assert.equal(await page.evaluate(() => ["webgl","webgl2"].every(type=>!document.createElement("canvas").getContext(type))),true);
  }
  const scene = await read(page);
  scene.baseline = "ace";
  scene.active = "e12";
  scene.checked = ["e12"];
  scene.placements.e12.origin = [9940,0,0];
  for (const id of ["hds","ace"]) {
    scene.visibility[id] = false;
    scene.placements[id].placed = false;
  }
  await seed(page,scene);
  await page.click("#show-all");
  assert.match(await page.innerText(".storage-status"),/10,000 mm/);
  assert.equal(await page.innerText("#count"),"8 of 10");
  await idle(page);
  assert.deepEqual(await page.evaluate(() => window.writes),[]);
  assert.deepEqual(await read(page),scene);
  await page.locator("#measure-hds").press("Enter");
  assert.equal(await page.innerText("#count"),"9 of 10");
  const placed = await settled(page);
  assert.equal(placed.active,"hds");
  assert.equal(placed.baseline,"ace");
  assert.deepEqual(placed.checked,["e12"]);
  await page.locator("#measure-ace").press("Enter");
  await idle(page);
  assert.equal(await page.innerText("#count"),"9 of 10");
  assert.equal(await page.locator("#measure-ace").evaluate(el => el === document.activeElement),true);
  // Plan table: the radio shows the pair's reference. The #measure-hds pick wrote an explicit pair, whose reference aaa came from resolvedPair's default.
  assert.equal(await page.locator("#measure-aaa input[type=radio]").isChecked(),true);
  assert.deepEqual(await read(page),placed);
  await page.click("[data-bench=reset]");
  await page.click("#show-all");
  assert.equal(await page.innerText("#count"),"10 of 10");
});

test("Hand reload saves selections, grip edits and handoffs immediately and independently", async t => {
  const page = await start(t);
  await mode(page, "hand");
  await light(page).selectOption("ace");
  assert.equal((await read(page)).handLight, "ace");
  assert.equal(await read(page, hand), null);
  await reload(page);
  assert.equal(await light(page).inputValue(), "ace");
  await page.getByLabel("Align flashlights").selectOption("head");
  assert.equal((await read(page, hand)).current.alignment, "head");
  await reload(page);
  assert.equal(await page.getByLabel("Align flashlights").inputValue(), "head");
  await mode(page, "overlay");
  await page.locator("#pair-comparison").selectOption("pd25"); // Plan table: selector swap
  await mode(page, "hand");
  await reload(page);
  assert.equal(await light(page).inputValue(), "pd25");
  assert.equal(await page.getByLabel("Align flashlights").inputValue(), "head");
});

test("Migration isolation keeps the legacy source read-only and prefers the saved hand light", async t => {
  const context = await browser.newContext();
  t.after(() => context.close());
  const page = await start(t, { [legacy]: { ...grip, light: "ace" } }, "", context);
  assert.deepEqual(await page.evaluate(() => window.writes), [workspace, hand]);
  assert.deepEqual((await read(page, hand)).confirmed, grip);
  assert.equal((await read(page)).handLight, "ace");
  await mode(page, "hand");
  await light(page).selectOption("hds");
  const before = [await read(page), await read(page, hand)];
  const other = await checkedPage(page.context());
  await other.goto(url);
  await ready(other);
  assert.match(await other.locator(".storage-status").innerText(), /temporary/);
  await mode(other, "hand");
  await light(other).selectOption("aaa");
  await other.evaluate(key => localStorage.setItem(key, JSON.stringify({ light: "a3", width: 60 })), legacy);
  await other.close();
  assert.deepEqual([await read(page), await read(page, hand)], before);
  await reload(page);
  assert.equal(await light(page).inputValue(), "hds");
  assert.deepEqual((await read(page, hand)).current, grip);
  await page.evaluate(key => localStorage.removeItem(key), hand);
  await reload(page);
  assert.equal(await light(page).inputValue(), "hds");
  assert.equal((await read(page, hand)).current.width, 60);
  assert.equal((await read(page, hand)).confirmed, null);
});

test("Legacy writes from a second tab cannot replace applied or reset calibration",async t=>{
  const context=await browser.newContext();
  t.after(()=>context.close());
  const page=await start(t,{[legacy]:{...grip,light:"ace"}}, "",context);
  assert.deepEqual((await read(page,hand)).confirmed,grip);
  await mode(page,"hand");
  await page.click(".hand-calibration summary");
  await page.click("[data-size='70']");
  await page.click("[data-apply]");
  const other=await checkedPage(context);
  await other.goto(url);
  await ready(other);
  for(const reset of [false,true]) {
    if(reset) {
      await page.evaluate(key=>localStorage.setItem(key,"{}"),hand);
      await reload(page);
      page.once("dialog",d=>d.accept());
      await Promise.all([page.waitForEvent("load"),page.getByRole("button",{name:"Reset hand"}).click()]);
      await ready(page);
    }
    const expected=await read(page,hand), scene=await read(page);
    assert.deepEqual(expected.confirmed,reset ? null : {...grip,width:70});
    await other.evaluate(([key,width])=>localStorage.setItem(key,JSON.stringify({light:"aaa",width})),[legacy,reset?100:65]);
    await reload(page);
    assert.deepEqual(await read(page,hand),expected);
    assert.deepEqual(await read(page),scene);
    assert.equal(await light(page).inputValue(),"ace");
    assert.equal(await page.inputValue("[data-field=width]"),reset?"85":"70");
  }
});

for (const fail of [workspace, hand]) test("Migration retries current settings after failure at " + fail, async t => {
  const source = { light: "ace", width: 92 };
  const page = await start(t, { [legacy]: source }, fail);
  assert.equal(await read(page, hand), null);
  assert.equal(!!(await read(page)), fail === hand);
  await mode(page, "hand");
  await light(page).selectOption("pd25");
  await page.getByLabel("Align flashlights").selectOption("head");
  assert.equal(await read(page, hand), null);
  await page.evaluate(() => window.fail = "");
  await page.getByRole("button", {name: "Retry"}).click();
  assert.equal((await read(page)).handLight, "pd25");
  assert.equal((await read(page, hand)).current.alignment, "head");
  assert.deepEqual(await read(page, legacy), source);
  await reload(page);
  assert.equal(await light(page).inputValue(), "pd25");
});

for (const fail of [workspace,hand]) test("Apply retries migration immediately after failure at "+fail, async t => {
  const page = await start(t,{[legacy]:{...grip,width:111,light:"aaa"}},fail);
  await mode(page,"hand");
  await page.click(".hand-calibration summary");
  assert.ok(await page.isDisabled("[data-restore]"));
  await light(page).selectOption("ace");
  await page.click("[data-size='70']");
  assert.equal(await read(page,hand),null);
  await page.evaluate(()=>window.fail="");
  await page.click("[data-apply]");
  const expected = {...grip,width:70};
  assert.equal((await read(page)).handLight,"ace");
  assert.deepEqual((await read(page,hand)).confirmed,expected);
  await reload(page);
  assert.deepEqual((await read(page,hand)).current,expected);
  assert.ok(await page.isEnabled("[data-restore]"));
});

test("Migration Retry survives a successful workspace-only save after a grip edit", async t => {
  const page = await start(t, { [legacy]: { ...grip, light: "ace" } }, workspace);
  await mode(page, "hand");
  await page.getByLabel("Align flashlights").selectOption("head");
  assert.equal(await read(page, hand), null);
  await page.evaluate(() => window.fail = "");
  await light(page).selectOption("pd25");
  assert.equal((await read(page)).handLight, "pd25");
  assert.equal(await read(page, hand), null);
  const retry = page.getByRole("button", {name: "Retry"});
  assert.equal(await retry.count(), 1);
  await retry.click();
  assert.equal(await retry.count(), 0);
  assert.deepEqual((await read(page, hand)).current, { ...grip, alignment: "head" });
  await reload(page);
  assert.equal(await light(page).inputValue(), "pd25");
  assert.equal(await page.getByLabel("Align flashlights").inputValue(), "head");
});

test("Pagehide flushes a newer queued edit after an earlier workspace save failed", async t => {
  const page = await start(t);
  await mode(page, "hand");
  await page.evaluate(key => window.fail = key, workspace);
  await light(page).selectOption("hds");
  assert.match(await page.locator(".storage-status").innerText(), /Unsaved workspace/);
  await Promise.all([page.waitForEvent("load"), page.evaluate(() => {
    window.fail = "";
    document.querySelector("[data-unit=in]").click();
    location.reload();
  })]);
  await ready(page);
  assert.equal((await read(page)).units, "in");
  assert.equal(await light(page).inputValue(), "hds");
});

test("Instrument marks use surface colors with at least 3 to 1 contrast in both themes", async t => {
  const page = await start(t);
  for (const theme of ["light", "dark"]) {
    await mode(page, "bench");
    await page.locator("#appearance").selectOption(theme);
    const marks = await page.evaluate(() => [
      getComputedStyle(document.querySelector("#rulers g")).stroke,
      getComputedStyle(document.querySelector(".bench-guides")).stroke,
      getComputedStyle(document.querySelector("#stage")).backgroundColor,
    ]);
    const expected = theme === "dark" ? ["#b4c6c4","#91d4ff","#34474d","#ffb48d","#202a31"] :
      ["#647580","#17699c","#dce1e4","#b65d29","#f5f7f8"];
    const rgb = hex => hex.slice(1).match(/../g).map(part => parseInt(part, 16));
    const css = hex => "rgb(" + rgb(hex).join(", ") + ")";
    assert.deepEqual(marks, expected.slice(0, 3).map(css));
    const luminosity = hex => rgb(hex).reduce((sum, n, i) => {
      const c = n / 255;
      return sum + [0.2126, 0.7152, 0.0722][i] * (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
    }, 0);
    for (const [a,b] of [[0,2],[1,2],[3,4],[1,4]]) {
      const l = [luminosity(expected[a]),luminosity(expected[b])];
      assert.ok((Math.max(...l)+0.05)/(Math.min(...l)+0.05) >= 3);
    }
    await mode(page, "overlay");
    const legend = await page.locator(".overlay-legend i").evaluateAll(nodes =>
      nodes.map(n => getComputedStyle(n).backgroundColor));
    assert.deepEqual(legend, [css(expected[1]), css(expected[3])]);
    const colors = await page.locator(".overlay-outline").evaluate(canvas => {
      const pixels = canvas.getContext("2d").getImageData(0,0,canvas.width,canvas.height).data;
      const found = new Set();
      for (let n = 0; n < pixels.length; n += 4)
        if (pixels[n + 3]) found.add(Array.from(pixels.slice(n,n+3)).join(","));
      return [...found].sort();
    });
    assert.deepEqual(colors, [rgb(expected[3]).join(","), rgb(expected[4]).join(",")].sort());
  }
});

test("Placement history preserves placed origins, fits first reveals and rejects overflow atomically", async t => {
  const page = await start(t, { [legacy]: {} });
  const scene = await read(page);
  assert.equal(scene.placements.hand.placed, false);
  const toggle = page.locator("#ref-hand");
  for (const placed of [true, false]) {
    scene.placements.hand.placed = placed;
    await seed(page, scene);
    await toggle.click();
    const first = (await settled(page)).placements.hand;
    assert.equal(first.placed, true);
    assert.equal(first.origin[0] === 0, placed);
    await toggle.click();
    await reload(page);
    assert.deepEqual((await read(page)).placements.hand, first);
    await toggle.click();
    assert.deepEqual((await settled(page)).placements.hand, first);
    await page.locator("[data-bench=reset]").click();
    await reload(page);
    assert.equal((await read(page)).placements.hand.placed, false);
  }
  scene.placements.a3.origin = [10000,0,0];
  await seed(page, scene);
  await toggle.click();
  assert.match(await page.locator(".storage-status").innerText(), /10,000 mm/);
  assert.equal(await toggle.getAttribute("aria-pressed"), "false");
  await idle(page);
  assert.deepEqual(await read(page), scene);
  assert.deepEqual(await page.evaluate(() => window.writes), []);
  await page.locator("[data-bench=reset]").click();
  await toggle.click();
  assert.equal((await settled(page)).visibility.hand, true);
});

test("Scene boundaries protect malformed records and reject inconsistent placement flags", async t => {
  const page = await start(t, { [legacy]: {} });
  const scene = await read(page);
  Object.assign(scene.bench, { fitted: false, height: 1000000, center: [-50000,0,50000], zoom: 0.6 });
  scene.placements.ace.origin = [-10000,0,10000];
  await seed(page, scene);
  assert.equal(await page.locator('[data-notice="workspace"]').count(), 0);
  for (const invalidate of [
    s => delete s.placements.a3.placed, s => s.placements.a3.placed = 1,
    s => s.placements.a3.placed = false, s => s.order[0] = s.order[1],
    s => s.placements.ace.origin[0] = -10001, s => s.bench.zoom = 0,
    s => s.bench.height = 0, s => s.hand.zoom = "1", s => s.overlay.divider = 1.1,
    s => s.hand.center[0] = 50001, s => s.hand.height = 0, s => delete s.hand.center,
    s => s.overlay.layout = "mirror", s => s.annotations.overlay = 1, s => s.overlay.opacity = -0.01,
    s => s.studio.style = "xray", s => s.studio.grid = "medium",
    s => s.studio.shadows = "on", s => s.studio.neutral = 0, s => delete s.studio,
    s => delete s.visibility.hand, s => s.pair = ["a3","a3"], s => s.handLight = "coin",
  ]) {
    const invalid = structuredClone(scene);
    invalidate(invalid);
    await seed(page, invalid);
    assert.match(await page.locator(".storage-status").innerText(), /unsupported/);
    await mode(page, "overlay");
    assert.deepEqual(await read(page), invalid);
  }
});

test("Protected hand records block import and reset leaves the legacy source intact", async t => {
  const source = { ...grip, light: "ace" };
  const invalid = { version: 2 };
  const page = await start(t, { [legacy]: source, [hand]: invalid });
  assert.equal(await read(page), null);
  await mode(page, "hand");
  assert.equal(await light(page).inputValue(), "a3");
  await page.getByLabel("Align flashlights").selectOption("head");
  assert.deepEqual(await read(page, hand), invalid);
  page.once("dialog", dialog => dialog.accept());
  await Promise.all([page.waitForEvent("load"), page.getByRole("button", {name:"Reset hand"}).click()]);
  await ready(page);
  assert.equal((await read(page, hand)).current.width, 85);
  assert.equal((await read(page, hand)).confirmed, null);
  assert.deepEqual(await read(page, legacy), source);
});

test("Ordinary save failure preserves the previous workspace until a successful retry", async t => {
  const page = await start(t);
  await mode(page, "hand");
  const prior = await read(page);
  await page.evaluate(key => window.fail = key, workspace);
  await light(page).selectOption("ace");
  await light(page).selectOption("hds");
  assert.deepEqual(await read(page), prior);
  assert.match(await page.locator(".storage-status").innerText(), /Unsaved workspace.*Quota failure/);
  await page.evaluate(() => window.fail = "");
  await page.getByRole("button", {name: "Retry"}).click();
  assert.equal((await read(page)).handLight, "hds");
});

test("Renderer fallback preserves text comparisons with disabled or isolated WebGL failures", async t => {
  const disabled = await chromium.launch({channel: "chrome", args: ["--disable-webgl"]});
  t.after(() => disabled.close());
  for (const target of ["all", "#scene", ".overlay-candidate", ".hand-stage canvas"]) {
    const page = await checkedPage(target === "all" ? disabled : browser);
    if (target !== "all") await page.addInitScript(selector => {
      const context = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function(type, ...args) {
        if (type.startsWith("webgl") && this.matches(selector)) return null;
        return context.call(this, type, ...args);
      };
    }, target);
    await page.goto(url);
    await ready(page);
    if (target === "all") assert.ok(await page.evaluate(() =>
      ["webgl", "webgl2"].every(type => !document.createElement("canvas").getContext(type))));
    const shared = target === "all" || target === "#scene";
    async function checkFallback(name,next) {
      const before = (await read(page))[name];
      await page.evaluate(()=>document.activeElement.blur());
      for (const key of ["r","f","ArrowLeft","+"]) await page.keyboard.press(key);
      await page.keyboard.press(next);
      assert.equal(await page.getAttribute("body","data-mode"),next==="2"?"overlay":"bench");
      assert.deepEqual((await read(page))[name],before);
      await mode(page,name);
      assert.equal(await page.locator(".camera-options:visible").count(),0);
    }
    assert.equal(await page.locator("#fit").isDisabled(), shared);
    await page.locator("#row-e12 .eye").click();
    assert.equal(await page.locator("#row-e12 .eye").getAttribute("aria-pressed"), "false");
    if (shared) {
      await idle(page);
      await checkFallback("bench","2");
    }
    await mode(page, "overlay");
    if (shared || target === ".overlay-candidate") await checkFallback("overlay","1");
    assert.equal(await page.locator(".overlay-error").isVisible(), shared || target === ".overlay-candidate");
    await page.locator("#pair-comparison").selectOption("ace"); // Plan table: selector swap
    assert.match(await page.locator(".overlay-diffs").innerText(), /\+24.5 mm/);
    await page.locator("#pair-swap").click(); // Plan table: selector swap
    await page.locator("[data-unit=in]").click();
    assert.match(await page.locator(".overlay-diffs").innerText(), /−0.96 in/);
    await mode(page, "hand");
    assert.equal(await page.locator(".hand-error").isVisible(), shared || target === ".hand-stage canvas");
    await light(page).selectOption("hds");
    assert.equal((await read(page)).handLight, "hds");
    await page.close();
  }
});
