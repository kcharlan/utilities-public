const {test,before,after}=require("node:test");
const assert=require("node:assert/strict");
const {chromium}=require("@playwright/test");
const {checkedPage, resize}=require("./browser-page.cjs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const url=pathToFileURL(require("./page-path.cjs")).href;
const key="pocket-gauge.table-views.v1", workspace="pocket-gauge.workspace.v1";
const defaults={version:1,selected:"Physical",custom:null,named:[]};
const captures=process.env.ASTRA_CAPTURES;
let browser;
before(async()=>{ browser=await chromium.launch({channel:"chrome",args:["--disable-webgl"]}); });
after(async()=>browser.close());
const ready=p=>p.waitForSelector("body[data-ready]");
const read=p=>p.evaluate(k=>JSON.parse(localStorage.getItem(k)),key);
const view=(p,id)=>p.selectOption("#table-view",id);
const sort=(p,id)=>p.click("[data-sort="+id+"]");
const sorted=p=>p.locator("th[aria-sort] button").evaluateAll(nodes=>nodes.map(n=>[n.dataset.sort,n.parentNode.ariaSort]));
const confirm=(p,ok=true)=>p.once("dialog",d=>ok?d.accept():d.dismiss());
const reload=async p=>{await p.reload();await ready(p);};
async function start(t,record=null,owner=browser) {
  const p=await checkedPage(owner,owner===browser?{hasTouch:true,reducedMotion:"reduce"}:undefined);
  t.after(()=>p.close());
  p.setDefaultTimeout(7000);
  await p.addInitScript(({key,record})=>{
    if (record && !sessionStorage.seed) { localStorage.setItem(key,JSON.stringify(record)); sessionStorage.seed="1"; }
    const set=Storage.prototype.setItem;
    window.writes=[];
    Storage.prototype.setItem=function(k,v) {
      writes.push(k);
      if (window.fail===k) throw new DOMException("Full","QuotaExceededError");
      set.call(this,k,v);
    };
    Object.defineProperty(navigator,"clipboard",{value:{writeText(text){window.copied=text;}}});
  },{key,record});
  await p.goto(url);
  await ready(p);
  return p;
}
test("Catalog, transient and persistent sorts, sticky row controls and Custom restore",async t=>{
  const p=await start(t);
  assert.equal(await read(p),null);
  await sort(p,"length");
  await view(p,"Performance");
  await sort(p,"candela");
  assert.equal(await p.locator("#measurements tr").last().getAttribute("id"),"measure-hds");
  await sort(p,"candela");
  assert.equal(await p.locator("#measurements tr").last().getAttribute("id"),"measure-hds");
  await view(p,"Custom");
  assert.deepEqual(await sorted(p),[["length","ascending"]]);
  await view(p,"Performance");
  assert.deepEqual(await sorted(p),[]);
  assert.match(await p.innerText("#measure-a3 [data-dimension=lumens]"),/650 lm.*\n(?:.*\n)?High/); // Plan table: a reference always exists; allow its difference line
  // HDS lists all 24 outputs, but publishes runtimes for just five settings.
  const rotaryOutput=await p.innerText("#measure-hds [data-dimension=lumens]");
  assert.match(rotaryOutput,/250 lm.*\n(?:.*\n)?Level 24/); // Plan table: a reference always exists; allow its difference line
  assert.doesNotMatch(rotaryOutput,/Partial/);
  assert.match(await p.innerText("#measure-hds [data-dimension=seconds]"),/28 h 0 m 0 s.*\n(?:.*\n)?Level 16.*Partial/); // Plan table: a reference always exists; allow its difference line
  await sort(p,"seconds");
  await p.click("#customize-view");
  await p.uncheck('#layout-columns input[value="seconds"]');
  await p.locator("#layout-columns [data-move='1']").first().press("Enter");
  await p.click("#layout-apply");
  assert.equal((await read(p)).custom.sort,null);
  assert.equal((await read(p)).custom.columns[0],"candela");
  await sort(p,"ratio");
  // Plan table: [data-pair] steps and assertions removed.
  await p.check("#measure-ace [type=radio]");
  await p.press("#measure-ace","Enter");
  await p.click("#library-open");
  await p.fill("#group-name","Scene");
  await p.press("#group-name","Enter");
  confirm(p);
  await p.getByRole("button",{name:"Load",exact:true}).click();
  await reload(p);
  assert.deepEqual(await sorted(p),[["ratio","ascending"]]);
  assert.ok(await p.isChecked("#measure-ace [type=radio]"));
  // Plan table: no [data-pair] state to assert.
  await view(p,"Physical");
  assert.deepEqual(await sorted(p),[["length","ascending"]]);
});
test("Named layouts preserve snapshot sort, identity on rename and inactive update, duplicate and confirmed deletion",async t=>{
  const p=await start(t);
  await view(p,"Performance");
  await sort(p,"lumens");
  await p.click("#customize-view");
  await p.fill("#layout-name","physical");
  await p.click("#layout-save");
  assert.match(await p.innerText("#layout-error"),/unique/);
  await p.fill("#layout-name","Alpha");
  await p.click("#layout-save");
  const first=await read(p), id=first.selected;
  assert.equal(id,first.named[0].id);
  assert.match(id,/^[\da-f-]{36}$/);
  await sort(p,"ratio");
  await p.click("#manage-views");
  await p.fill("#layout-name","Bravo");
  await p.click("#layout-rename");
  assert.deepEqual(await sorted(p),[["ratio","ascending"]]);
  assert.equal((await read(p)).selected,id);
  await p.click("#manage-views");
  await p.fill("#layout-name","Charlie");
  await p.click("#layout-duplicate");
  const second=await read(p);
  assert.notEqual(second.selected,id);
  assert.deepEqual(await sorted(p),[["lumens","ascending"]]);
  await view(p,"Physical");
  await sort(p,"weight");
  await p.click("#customize-view");
  await p.selectOption("#layout-target",id);
  confirm(p,false);
  await p.click("#layout-update");
  await p.click("#layout-cancel");
  assert.equal((await read(p)).selected,"Physical");
  await p.click("#customize-view");
  await p.selectOption("#layout-target",id);
  confirm(p);
  await p.click("#layout-update");
  assert.equal((await read(p)).selected,id);
  await reload(p);
  assert.deepEqual(await sorted(p),[["weight","ascending"]]);
  await p.click("#manage-views");
  confirm(p);
  await p.click("#layout-delete");
  assert.equal((await read(p)).selected,"Physical");
  assert.deepEqual((await read(p)).named,[second.named[1]]);
});
test("Failed writes retry only the latest, Revert drops transient sorts and preview isolates both settings",async t=>{
  const p=await start(t);
  await view(p,"Performance");
  await p.evaluate(k=>window.fail=k,key);
  await view(p,"Custom");
  await sort(p,"body");
  assert.equal((await read(p)).selected,"Performance");
  await p.evaluate(()=>window.fail=null);
  await p.click("#retry-views");
  assert.equal((await read(p)).custom.sort.key,"body");
  await p.evaluate(k=>window.fail=k,key);
  await view(p,"Performance");
  await sort(p,"lumens");
  await p.selectOption("#measure-e05 select.profile-choice","nichia-nimh");
  await p.click("#share-open");
  await p.click("#copy-link");
  await p.fill("#incoming-link","broken");
  await p.click("#open-form button");
  assert.equal(await p.inputValue("#measure-e05 select.profile-choice"),"nichia-nimh");
  await p.fill("#incoming-link",await p.evaluate(()=>window.copied));
  await p.click("#open-form button");
  assert.equal(await p.inputValue("#measure-e05 select.profile-choice"),"cool-14500");
  assert.ok(await p.locator(".data").evaluate(el=>el.inert));
  await p.evaluate(k=>window.fail=k,workspace);
  await p.fill("#copy-name","New");
  confirm(p);
  await p.click("#save-copy");
  assert.match(await p.innerText("#copy-status"),/could not be replaced/);
  await p.click("#return-local");
  assert.equal(await p.inputValue("#measure-e05 select.profile-choice"),"nichia-nimh");
  await p.click("#revert-views");
  assert.deepEqual(await sorted(p),[["body","ascending"]]);
  assert.ok(await p.isHidden("#retry-views"));
});
test("Dangling selection stays protected through failed reset, temporary edits and cancellation",async t=>{
  const invalid={...defaults,selected:"missing"};
  const p=await start(t,invalid);
  assert.ok(await p.isVisible("#reset-views"));
  await p.evaluate(k=>window.fail=k,key);
  confirm(p);
  await p.click("#reset-views");
  assert.match(await p.innerText("#view-status"),/Full/);
  await view(p,"Performance");
  await p.click("#customize-view");
  assert.ok(await p.isDisabled("#layout-save"));
  await p.click("#layout-apply");
  await sort(p,"candela");
  assert.ok(await p.isHidden("#retry-views"));
  confirm(p,false);
  await p.click("#reset-views");
  assert.deepEqual(await read(p),invalid);
  assert.equal(await p.inputValue("#table-view"),"Custom");
  await p.evaluate(()=>window.fail=null);
  confirm(p);
  await p.click("#reset-views");
  assert.deepEqual(await read(p),defaults);
  assert.ok(await p.isHidden("#reset-views"));
  assert.ok(await p.isHidden("#revert-views"));
});
test("A competing reader and a writer losing access retain only temporary layouts",async t=>{
  const context=await browser.newContext();
  t.after(()=>context.close());
  const p=await start(t,null,context);
  await view(p,"Performance");
  const other=await start(t,null,p.context());
  await view(other,"Custom");
  assert.equal((await read(p)).selected,"Performance");
  await other.click("#customize-view");
  assert.ok(await other.isDisabled("#layout-save"));
  await other.click("#layout-cancel");
  await p.evaluate(()=>{
    dispatchEvent(new PageTransitionEvent("pagehide",{persisted:true}));
    dispatchEvent(new PageTransitionEvent("pageshow",{persisted:true}));
  });
  await view(p,"Physical");
  assert.ok(await p.isHidden("#retry-views"));
  assert.ok(await p.isVisible("#revert-views"));
  await p.click("#revert-views");
  assert.equal(await p.inputValue("#table-view"),"Performance");
});
async function traverseHeaders(p) {
  const headers=await p.locator(".data thead button").all();
  await p.locator(".tablewrap").focus();
  const check=async(button,key)=>{
    await p.keyboard.press(key);
    const state=await button.evaluate(el=>{
      const box=el.getBoundingClientRect(), wrap=el.closest(".tablewrap").getBoundingClientRect();
      const name=el.closest("tr").cells[0];
      const left=el.closest("th")!==name && matchMedia("(min-width:821px)").matches?name.getBoundingClientRect().right:wrap.left;
      return {focused:document.activeElement===el,left:box.left>=left-1,right:box.right<=wrap.right+1,
        exposed:document.elementFromPoint(box.left+3,box.top+box.height/2)?.closest("button")===el};
    });
    assert.deepEqual(state,{focused:true,left:true,right:true,exposed:true},key+" "+await button.innerText()+" at "+p.viewportSize().width);
  };
  for (const header of headers) await check(header,"Tab");
  assert.ok(await p.locator(".tablewrap").evaluate(el=>el.scrollLeft>0));
  for (const header of headers.slice(0,-1).reverse()) await check(header,"Shift+Tab");
}
for (const fallback of [true,false]) test("Offline table and dialog matrix · "+(fallback?"fallback":"WebGL"),async t=>{
  const owner=fallback ? browser : await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  if (!fallback) t.after(()=>owner.close());
  const p=await checkedPage(owner,{hasTouch:true,reducedMotion:"reduce"});
  t.after(()=>p.close());
  p.setDefaultTimeout(7000);
  await p.goto(url);
  await ready(p);
  await view(p,"Performance");
  for (const theme of ["light","dark"]) {
    await p.selectOption("#appearance",theme);
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(p, width, height);
      const check=async(selector,label)=>{
        assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),label+" page "+width);
        if (selector!=="#measurements") assert.ok(await p.locator(selector).evaluate(el=>el.scrollWidth<=el.clientWidth+1),label+" dialog "+width);
        if (captures) await p.screenshot({path:resolve(captures,"views-"+label+"-"+theme+"-"+width+"-"+fallback+".png")});
      };
      await p.locator(".tablewrap").evaluate(el=>{el.scrollTop=0;el.scrollLeft=0;el.scrollIntoView({block:"center"});});
      await check("#measurements","table");
      await traverseHeaders(p);
      await p.tap("#customize-view");
      await check("#layout-dialog","layout");
      await p.tap('#layout-columns input[value="ratio"]');
      await p.locator('#layout-columns [data-move="1"]').first().tap();
      await p.tap("#layout-apply");
      assert.equal(await p.inputValue("#table-view"),"Custom");
      assert.deepEqual(await p.locator(".data thead [data-sort]").evaluateAll(buttons=>buttons.map(b=>b.dataset.sort)),
        ["name","candela","lumens","throwMetres","lowest","seconds"]);
      await view(p,"Performance");
      if (await p.isVisible(".sheet-toggle")) await p.click(".sheet-toggle");
      await p.tap("#add-light");
      await p.tap("#add-mode");
      await p.locator(".mode-row").scrollIntoViewIfNeeded();
      await check("#custom-dialog","editor");
      if (width===320 || height===390) {
        const customRows=p.locator('#measurements tr[id^="measure-custom"]'), previous=await customRows.count();
        const entries={"#custom-name":"Touch "+theme+" "+width,"#custom-length":"100","#custom-head":"18","#custom-body":"16",
          ".mode-row [data-field=label]":"Walk",".mode-row [data-field=hours]":"32"};
        for (const [selector,value] of Object.entries(entries)) {
          await p.locator(selector).scrollIntoViewIfNeeded();
          await p.tap(selector);
          assert.ok(await p.locator(selector).evaluate(el=>el===document.activeElement));
          await p.keyboard.insertText(value);
          assert.equal(await p.inputValue(selector),value);
        }
        await p.tap("#custom-dialog [type=submit]");
        assert.equal(await customRows.count(),previous+1,await p.textContent("#custom-error"));
        assert.match(await customRows.last().innerText(),/32 h 0 m 0 s/);
      } else await p.keyboard.press("Escape");
      if (await p.isVisible(".sheet-toggle")) await p.click(".sheet-toggle");
    }
  }
});
