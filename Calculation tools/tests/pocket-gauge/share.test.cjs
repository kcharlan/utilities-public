const {before,after,test} = require("node:test");
const assert = require("node:assert/strict");
const {chromium} = require("@playwright/test");
const {checkedPage, collapsePanel, emulate, idle, resize} = require("./browser-page.cjs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const {readFileSync,mkdtempSync,writeFileSync,rmSync} = require("node:fs");
const {tmpdir} = require("node:os");
const file = require("./page-path.cjs"), url = pathToFileURL(file).href;
const workspace = "pocket-gauge.workspace.v1", groups = "pocket-gauge.groups.v1", hand = "pocket-gauge.hand.v1";
const captures = process.env.ASTRA_CAPTURES;
const matrix=[[1440,900],[1024,768],[390,844],[320,568],[844,390]];
test("Portable comparison · manual Overlay scale depends on the received pair, independent of prior viewing",async t=>{
  const data=decode(fixture);
  data.mode="overlay";
  data.pair={reference:"a3",comparison:"ace"};
  data.overlay={...data.overlay,fitted:false,zoom:1.2};
  const fresh=await start(t,{address:url+encode(data)});
  const scale=p=>p.locator(".overlay-scale i").evaluate(node=>parseFloat(node.style.width));
  const p=await start(t);
  await mode(p,"overlay");
  await p.click(".overlay-zoom [data-zoom=in]");
  const prior=await scale(p);
  await open(p,encode(data));
  assert.equal(await scale(p),await scale(fresh));
  await p.click("#return-local");
  assert.equal(await scale(p),prior);
});
test("Portable comparison · losing the writer in back-forward cache disables copying without blocking Return",async t=>{
  const p=await start(t,{address:url+fixture});
  assert.ok(!await p.isDisabled("#save-copy"));
  await p.evaluate(()=>{
    window.dispatchEvent(new PageTransitionEvent("pagehide",{persisted:true}));
    window.dispatchEvent(new PageTransitionEvent("pageshow",{persisted:true}));
  });
  assert.ok(await p.isDisabled("#save-copy"));
  assert.match(await p.innerText("#copy-status"),/writable/);
  await p.click("#return-local");
  assert.deepEqual(await writes(p),[]);
});
test("Portable comparison · hidden placement history, hand reset, visible pair precedence and no exposure of grip",async t=>{
  const data=decode(fixture);
  for (const item of data.objects) item.visible=["e05","hds","hand"].includes(item.id);
  data.objects.find(o=>o.id==="hand").placed=true;
  data.objects.find(o=>o.id==="card").placed=true;
  const p=await start(t,{address:url+encode(data)});
  await p.fill("#copy-name","Positions");
  await save(p);
  await p.click("#ref-card");
  await p.click("#ref-ruler");
  await p.click("#edit-hand");
  await p.fill("#reference-fields input","198");
  await p.click("#reference-dialog button[type=submit]");
  await p.click("#plus");
  await p.click("#share-open");
  await p.click("#copy-link");
  const encoded=decode(await p.evaluate(()=>window.copied));
  assert.equal(encoded.benchHandLength,180);
  assert.equal(encoded.bench.fitted,true);
  assert.equal(encoded.objects.find(o=>o.id==="card").x,0);
  assert.ok(encoded.objects.find(o=>o.id==="ruler").x>0);
  assert.equal(Object.hasOwn(encoded,"hand"),false);
  await p.click("#share-close");
  await idle(p);
  const scene=await record(p,workspace);
  assert.equal(scene.benchHandLength,198);
  assert.equal(scene.bench.fitted,false);
  scene.pair=null;
  scene.baseline="ace";
  scene.active="e05";
  scene.checked=["hds"];
  scene.visibleOnly=true;
  scene.sort={key:"name",direction:-1};
  scene.hand.zoom=2;
  const other=await start(t,{seed:{[workspace]:scene}});
  const text=await getLink(other);
  assert.deepEqual(decode(text).pair,{reference:"e05",comparison:"hds"});
  await open(other,text);
  await other.fill("#copy-name","Copy");
  await save(other);
  const copied=await record(other,workspace);
  assert.deepEqual(copied.pair,["e05","hds"]);
  assert.equal(copied.hand.zoom,1);
  assert.equal(copied.active,null);
  assert.equal(copied.visibleOnly,false);
  assert.equal(copied.sort,null);
  assert.equal(copied.baseline,null);
  assert.deepEqual(copied.checked,[]);
});
test("Portable comparison · protected records block saving and leave Return available",async t=>{
  for(const key of [workspace,groups]) {
    const p=await start(t,{address:url+fixture,seed:{[key]:{version:9}}});
    assert.ok(await p.isDisabled("#save-copy"));
    await p.click("#return-local");
    assert.deepEqual(await writes(p),[]);
    assert.deepEqual(await record(p,key),{version:9});
  }
});
async function inspectPicture(p,stage,filename,rail) {
  const bounds=await p.locator(stage).evaluate(node=>[node.clientWidth*2,node.clientHeight*2]);
  await p.tap("#make-image");
  await p.waitForSelector("#download-image:visible");
  const download=p.waitForEvent("download");
  await p.tap("#download-image");
  const file=await (await download).path();
  const bytes=readFileSync(file);
  if(captures) writeFileSync(resolve(captures,filename+".png"),bytes);
  const result=await p.evaluate(async({encoded,bounds:[w,h],rail})=>{
    const image=new Image();
    image.src="data:image/png;base64,"+encoded;
    await image.decode();
    const preview=document.querySelector("#image-preview");
    const canvas=document.createElement("canvas");
    canvas.width=image.width; canvas.height=image.height;
    const ctx=canvas.getContext("2d",{willReadFrequently:true});
    ctx.drawImage(image,0,0);
    const pixels=ctx.getImageData(0,0,image.width,image.height).data;
    ctx.drawImage(preview,0,0);
    const shown=ctx.getImageData(0,0,image.width,image.height).data;
    const count=(top,bottom,left,right)=>{
      let n=0;
      const base=top*w*4;
      for(let y=top;y<bottom;y+=2) for(let x=Math.floor(left);x<right;x+=2) {
        const i=4*(y*w+x);
        if(Math.abs(pixels[i]-pixels[base])+Math.abs(pixels[i+1]-pixels[base+1])+
          Math.abs(pixels[i+2]-pixels[base+2])>65) n++;
      }
      return n;
    };
    const railPixels=rail && ctx.getImageData(...rail).data;
    return {width:image.width,height:image.height,equal:pixels.every((v,i)=>v===shown[i]),
      railPixels:railPixels && Array.from(railPixels),
      model:count(0,h-90,w*.2,w*.8),legend:count(h,image.height,0,w),
      scale:count(h-90,h,0,w/2)};
  },{encoded:bytes.toString("base64"),bounds,rail});
  assert.equal(result.width,bounds[0]);
  assert.ok(result.height>bounds[1]+100);
  assert.ok(result.equal);
  assert.ok(result.model>100 && result.legend>100 && result.scale>30,filename+" "+JSON.stringify(result));
  return result.railPixels;
}
test("Image content · the downloaded Overlay changes along the projected head rail when annotations toggle",async t=>{
  const p=await start(t,{touch:true});
  await mode(p,"overlay");
  const rail=await p.locator('.overlay-markings .candidate[data-dimension=head] line.span').evaluate(line=>{
    // Exclude arrowheads and the center leader. Sample inside the span at 2×.
    const left=line.x1.baseVal.value, right=line.x2.baseVal.value;
    return [Math.round(2*(left+8)),Math.round(2*line.y1.baseVal.value)-2,Math.floor(right-left)-20,5];
  });
  assert.ok(rail[2]>10);
  await p.tap("#share-open");
  const marked=await inspectPicture(p,".overlay-stage","rail-marked",rail);
  await p.tap("#share-close");
  await p.uncheck(".overlay-check input");
  await p.tap("#share-open");
  const plain=await inspectPicture(p,".overlay-stage","rail-plain",rail);
  let changed=0;
  for(let i=0;i<plain.length;i+=4)
    if(Math.abs(plain[i]-marked[i])+Math.abs(plain[i+1]-marked[i+1])+Math.abs(plain[i+2]-marked[i+2])>80) changed++;
  assert.ok(changed>=rail[2],"Expected at least one row of contrasting rail pixels, found "+changed);
});
for(const kind of ["bench","overlay"]) test("Image content · clipping notices follow panning in "+kind,async t=>{
  const p=await start(t);
  // Ruling (Task 2 "Heights"): default panel shrinks the stage; collapse it so this geometry check runs on a full-height stage.
  await collapsePanel(p);
  await mode(p,kind);
  await p.click(".actual-size:visible");
  // Fit the tallest model vertically so panning horizontally clips just part of the lineup.
  if(kind==="bench") await p.fill("#card-width","215");
  await p.click("#match-confirm");
  const pan=kind==="bench" ? "Pan right" : "Pan down";
  for(let i=0;i<4;i++) await p.click('[aria-label="'+pan+'"]:visible');
  const warning=await p.innerText(".physical-bar:visible span");
  assert.match(warning,/Clipped [←→↑↓]+/);
  const entries=await p.locator(".measure-strip [data-model]").evaluateAll(items=>
    items.map(item=>[item.firstChild.textContent,item.dataset.edge || ""]));
  if(kind==="bench") {
    assert.ok(entries.some(([,edge])=>edge==="Offscreen"));
    assert.ok(entries.some(([,edge])=>!edge));
  }
  await p.evaluate(()=>{
    const text=CanvasRenderingContext2D.prototype.fillText;
    window.legend=[];
    CanvasRenderingContext2D.prototype.fillText=function(value,...args){
      window.legend.push(value);
      return text.call(this,value,...args);
    };
  });
  await p.click("#share-open");
  await p.click("#make-image");
  await p.waitForSelector("#download-image");
  const lines=await p.evaluate(()=>window.legend);
  assert.ok(lines.join(" ").includes(warning),JSON.stringify(lines));
  if(kind==="bench") for(const [letter,edge] of entries) {
    const line=lines.find(row=>row.startsWith(letter+"  "));
    assert.equal(line.includes("Offscreen"),edge==="Offscreen",line);
  }
});
test("Image content · decoded previews, masks, model, scale and legend across modes, themes and viewports",async t=>{
  const p=await start(t,{touch:true});
  for (const [kind,stage] of [["bench","#stage"],["overlay",".overlay-stage"],["hand",".hand-stage"]]) {
    await mode(p,kind);
    if(kind==="hand") await p.check("[data-extensions]");
    for (const [width,height] of matrix) {
      await resize(p, width, height);
      for (const colorScheme of ["light","dark"]) {
        await emulate(p, {colorScheme});
        const prefix=kind+"-"+width+"-"+colorScheme;
        if(kind==="overlay") await p.selectOption(".overlay-layout-select",
          width===390 || width===1440 ? "split" : width===320 || width===1024 ? "side-by-side" : "aligned");
        await p.tap("#share-open");
        assert.ok(await p.evaluate(()=>{
          const dialog=document.querySelector("#share-dialog");
          return document.documentElement.scrollWidth<=innerWidth && dialog.scrollWidth<=dialog.clientWidth &&
            [...document.querySelectorAll("#share-dialog button,#share-open")].every(button=>
              button.offsetWidth>=44 && button.offsetHeight>=44);
        }),prefix);
        if(captures && kind==="bench") await p.screenshot({path:resolve(captures,"share-"+prefix+".png")});
        await inspectPicture(p,stage,"picture-"+prefix);
        await p.keyboard.press("Escape");
        assert.equal(await p.evaluate(()=>document.activeElement.id),"share-open");
      }
    }
    await resize(p, 1440, 900);
  }
});
test("Image content · rendering and encoding failure preserve work, retry, scaled illustration and cleanup",async t=>{
  const p=await start(t);
  await p.click(".actual-size:visible");
  await p.click("#match-confirm");
  await p.click("#share-open");
  await p.evaluate(()=>{
    const proto=CanvasRenderingContext2D.prototype;
    const draw=proto.drawImage, encode=HTMLCanvasElement.prototype.toBlob, text=proto.fillText;
    const revoke=URL.revokeObjectURL;
    window.words=[];
    window.revoked=[];
    proto.fillText=function(value,...args){window.words.push(value);return text.call(this,value,...args)};
    proto.drawImage=function(...args){proto.drawImage=draw;throw Error("Render failed")};
    HTMLCanvasElement.prototype.toBlob=function(cb){HTMLCanvasElement.prototype.toBlob=encode;cb(null)};
    URL.revokeObjectURL=function(url){window.revoked.push(url);revoke.call(this,url)};
  });
  for(const reason of [/Render failed/,/PNG encoding failed/]) {
    await p.click("#make-image");
    await p.waitForFunction(()=>!document.querySelector("#make-image").disabled);
    assert.match(await p.innerText("#share-status"),reason);
    assert.equal(await p.innerText("#make-image"),"Retry PNG");
    assert.ok(!await p.isVisible("#download-image"));
    assert.equal(await p.locator("#models .row").count(),10);
  }
  await p.click("#make-image");
  await p.waitForSelector("#download-image");
  const blob=await p.getAttribute("#download-image","href");
  assert.match((await p.evaluate(()=>window.words)).join(" "),/Scaled illustration/);
  await p.click("#share-close");
  await p.waitForFunction(()=>window.revoked.length===1);
  assert.deepEqual(await p.evaluate(()=>window.revoked),[blob]);
});
let browser, fixture;
test("Seven-light links preserve the original lineup and allow adding the new lights",async t=>{
  const old = decode(fixture);
  const added = old.order.splice(7);
  assert.deepEqual(added,["pd35r","pd36r","pd40r"]);
  old.objects = old.objects.filter(item=>!added.includes(item.id));
  const p = await start(t,{address:url+encode(old)});
  assert.equal(await p.innerText("#count"),"7 of 10");
  await p.fill("#copy-name","Original lineup");
  await save(p);
  const restored = decode(await getLink(p));
  for (const item of old.objects)
    assert.deepEqual(restored.objects.find(o=>o.id===item.id),item);
  await p.click("#show-all");
  assert.equal(await p.innerText("#count"),"10 of 10");
});
before(async()=>{
  browser = await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  const p = await checkedPage(browser);
  await p.addInitScript(()=>Object.defineProperty(navigator,"clipboard",{value:{writeText(text){window.copied=text}}}));
  await p.goto(url);
  await p.waitForSelector("body[data-ready]");
  fixture = await getLink(p);
  await p.close();
});
after(()=>browser?.close());
const decode = text=>JSON.parse(Buffer.from(text.split("#pg=")[1],"base64url"));
const encode = data=>"#pg="+Buffer.from(JSON.stringify(data)).toString("base64url");
const mode = (p,m)=>p.click(".modebar [data-mode="+m+"]");
const record = (p,key)=>p.evaluate(k=>JSON.parse(localStorage.getItem(k)),key);
const writes = p=>p.evaluate(()=>window.writes);
test("Free rotation survives reload, PNG preview and a portable comparison",async t=>{
  const p = await start(t);
  await mode(p,"overlay");
  await p.click(".overlay-views [data-value=free]");
  await p.press(".overlay-candidate","ArrowLeft");
  await p.press(".overlay-candidate","ArrowUp");
  await p.click(".overlay-zoom [data-zoom=in]");
  await mode(p,"bench");
  const pose = (await record(p,workspace)).overlay;
  assert.equal(pose.view,"free");
  assert.ok(pose.yaw>.3 && pose.pitch>.28);
  await p.reload();
  await p.waitForSelector("body[data-ready]");
  await mode(p,"overlay");
  assert.equal(await p.getAttribute(".overlay-views [data-value=free]","aria-pressed"),"true");
  await p.click("#share-open");
  await p.click("#make-image");
  await p.waitForSelector("#download-image:visible");
  await p.click("#copy-link");
  const link = await p.waitForFunction(()=>window.copied);
  const fragment = await link.jsonValue();
  const data = decode(fragment);
  assert.equal(data.overlay.yaw,pose.yaw);
  assert.equal(data.overlay.pitch,pose.pitch);
  const other = await start(t,{address:url+fragment});
  await other.fill("#copy-name","Orbit");
  await save(other);
  assert.deepEqual((await record(other,workspace)).overlay,pose);
  await other.press(".overlay-candidate","r");
  await mode(other,"bench");
  assert.deepEqual((await record(other,workspace)).overlay,
    {layout:"aligned",view:"side",align:"tail",opacity:.5,divider:.5,zoom:1,fitted:true});
});
async function start(t,{address=url,owner=browser,seed={},touch=false}={}) {
  const p = await checkedPage(owner,owner===browser ? {hasTouch:touch,reducedMotion:"reduce"} : undefined);
  t.after(()=>p.close());
  p.setDefaultTimeout(10000);
  await p.addInitScript(seed=>{
    for (const [key,value] of Object.entries(seed)) localStorage.setItem(key,JSON.stringify(value));
    window.writes=[];
    const set = Storage.prototype.setItem;
    Storage.prototype.setItem = function(k,v) {
      window.writes.push(k);
      if (window.fail===k) throw new DOMException("Storage full","QuotaExceededError");
      set.call(this,k,v);
    };
    Object.defineProperty(navigator,"clipboard",{value:{writeText(text) {
      if (window.rejectCopy) throw Error();
      window.copied=text;
    }}});
  },seed);
  if (address.startsWith("http")) await p.route("http://fixture.example/index.html*",route=>
    route.fulfill({path:file,contentType:"text/html"}));
  await p.goto(address);
  await p.waitForSelector("body[data-ready]");
  return p;
}
async function getLink(p) {
  await p.evaluate(()=>document.fonts.ready);
  await p.click("#fit");
  await p.click("#share-open");
  await p.click("#copy-link");
  await p.waitForFunction(()=>!!window.copied);
  await p.click("#share-close");
  return p.evaluate(()=>window.copied);
}
async function open(p,text) {
  await p.click("#share-open");
  await p.fill("#incoming-link",text);
  await p.click("#open-form button");
}
async function save(p,accept=true) {
  p.once("dialog",d=>accept ? d.accept() : d.dismiss());
  await p.click("#save-copy");
}
const keys = (data,names)=>assert.deepEqual(Object.keys(data).sort(),names.split(" ").sort());
test("Portable comparison · exact schema, hidden disclosures, literal names and a second file copy",async t=>{
  const p = await start(t);
  const data = decode(fixture);
  const name = "<img src=x onerror=alert(1)> Å";
  const custom = {id:"custom-"+"0".repeat(32),badge:"C1",name,length:45,head:14,body:13,finish:"bare"};
  data.lights.push(custom);
  data.order.unshift(custom.id);
  data.customReference = {name:"Hidden box",width:100,height:51,depth:11};
  for (const id of [custom.id,"custom-box"]) data.objects.push({id,x:0,y:0,z:0,visible:false,placed:false,quarterTurns:0});
  await open(p,encode(data));
  await p.fill("#copy-name","Received");
  await save(p);
  await p.evaluate(()=>window.rejectCopy=true);
  await p.press("#share-open","Enter");
  assert.match(await p.innerText("#link-help"),/fragment.*another copy/);
  assert.ok((await p.innerText("#disclosures")).includes(name));
  assert.match(await p.innerText("#disclosures"),/45 × 14 × 13 mm · Hidden/);
  assert.match(await p.innerText("#disclosures"),/Hidden box.*100 × 51 × 11 mm · Hidden/);
  assert.equal(await p.locator("#disclosures img").count(),0);
  await p.click("#copy-link");
  const text = await p.inputValue("#link-text");
  assert.match(text,/^#pg=[\w-]+$/);
  assert.equal(await p.locator("#link-text").evaluate(n=>n.selectionEnd-n.selectionStart),text.length);
  const s=decode(text);
  keys(s,"version lights order objects benchHandLength customReference pair mode units bench overlay studio annotations handLight");
  keys(s.bench,"view yaw pitch centerX centerY centerZ height zoom fitted");
  keys(s.overlay,"layout view alignment opacity divider zoom fitted");
  keys(s.pair,"reference comparison");
  keys(s.annotations,"overlay hand");
  keys(s.studio,"style shadows neutral grid");
  keys(s.customReference,"name width height depth");
  for(const light of s.lights) keys(light,"id badge name length head body finish");
  for(const obj of s.objects) keys(obj,"id visible placed x y z quarterTurns");
  assert.deepEqual(s.lights,[custom]);
  assert.deepEqual(s.order,data.order);
  const dir = mkdtempSync(resolve(tmpdir(),"share-file-"));
  t.after(()=>rmSync(dir,{recursive:true,force:true}));
  const path=resolve(dir,"copy.html");
  writeFileSync(path,readFileSync(file));
  const other=await start(t,{address:pathToFileURL(path).href+text});
  assert.ok(await other.isVisible("#incoming"));
  assert.ok((await other.innerText("#models")).includes(name));
  assert.deepEqual(await writes(other),[]);
  await other.click("#return-local");
  assert.equal(await other.locator("#models [id^=row-custom]").count(),0);
  assert.equal(other.url(),pathToFileURL(path).href);
});
test("Custom stages preserve storage on quota failure and round-trip safely through preview and Return",async t=>{
  const p=await start(t), {addLight,customGate}=require("./performance-fixtures.cjs");
  const stored=()=>p.evaluate(k=>localStorage.getItem(k),workspace);
  await mode(p,"overlay");
  await mode(p,"bench");
  const before=await stored();
  await p.evaluate(k=>window.fail=k,workspace);
  const id=await addLight(p,"User",[{...customGate[1],label:"<img>",note:"<b>"},
    {label:"Sparse",candela:"7",note:"100 lm → 50 lm"}]);
  await p.waitForSelector(".storage-status button");
  assert.match(await p.innerText(".storage-status"),/Unsaved workspace.*Storage full/);
  assert.equal(await stored(),before);
  await p.evaluate(()=>window.fail="");
  await p.getByRole("button",{name:"Retry"}).click();
  const saved=JSON.parse(await stored()).lights;
  await p.click("#share-open");
  assert.match(await p.innerText("#share-stages"),/Older copies.*this version/);
  assert.match(await p.innerText("#disclosures"),/<img> steady 300 lm 120 s → 80 lm 7200 s → 1.5 lm 1800 s <b>/);
  assert.equal(await p.locator("#disclosures img,#disclosures b").count(),0);
  await p.click("#share-close");
  const text=await getLink(p), data=decode(text);
  assert.deepEqual(data.lights,saved);
  assert.deepEqual(saved[0].modes[0].additionalStages,[{lumens:"80",seconds:7200},{lumens:"1.5",seconds:1800}]);
  assert.equal(Object.hasOwn(saved[0].modes[1],"additionalStages"),false);
  // Startup preview skips the deliberate local workspace flush used by Open.
  const other=await start(t,{address:url+text});
  assert.ok(await other.isVisible("#incoming"));
  assert.ok(await other.isVisible("#row-"+id));
  await other.click("#return-local");
  assert.equal(await other.locator("#row-"+id).count(),0);
  await other.click("#share-open");
  for (const patch of [{kind:"flashing"},{seconds:Number.MAX_SAFE_INTEGER},{additionalStages:[]},
    {additionalStages:[{lumens:"1",seconds:null}]},{additionalStages:[{lumens:"1",seconds:1,id:3}]}]) {
    const invalid=structuredClone(data);
    Object.assign(invalid.lights[0].modes[0],patch);
    await other.fill("#incoming-link",encode(invalid));
    await other.click("#open-form button");
    assert.match(await other.innerText("#share-status"),/Invalid|valid comparison/);
    assert.equal(await other.locator("#row-"+id).count(),0);
  }
  assert.deepEqual(await writes(other),[]);
});
test("Portable comparison · malformed input, duplicate IDs, invalid boundaries and unknown nested keys leave work intact",async t=>{
  const p = await start(t,{address:url+"#pg=!!"});
  assert.match(await p.innerText("[data-notice=link]"),/valid comparison/);
  await p.click("[data-notice=link] button");
  await p.click("#share-open");
  const samples=["bad","javascript:alert(1)"+fixture,"#pg=_w","#pg="+"a".repeat(43692),
    "#pg="+Buffer.from('{"version":1e999}').toString("base64url")];
  for(const mutate of [
    s=>s.objects.push(s.objects[0]),s=>s.objects.pop(),s=>s.objects[0].x=10001,
    s=>s.objects[0].visible="true",s=>s.objects[0].placed=false,s=>delete s.objects[0].placed,
    s=>s.objects[0].quarterTurns=1,s=>s.objects.at(-1).quarterTurns=4,s=>s.objects.at(-1).id="__proto__",
    s=>s.benchHandLength=189,s=>s.pair=null,s=>s.pair.comparison=s.pair.reference,
    s=>s.order[0]=s.order[1],s=>s.bench.zoom=0,s=>s.bench.height=0,s=>s.bench.centerY=50001,
    s=>s.overlay.opacity=-.1,s=>s.overlay.divider=1.01,s=>s.overlay.zoom="1",s=>s.handLight=null,
    s=>s.overlay.view="free",s=>s.overlay.yaw=0,
    s=>Object.assign(s.overlay,{view:"free",yaw:4,pitch:0}),
    s=>Object.assign(s.overlay,{view:"free",yaw:0,pitch:2}),
    s=>s.mode="__proto__",s=>s.extra=true,s=>s.version=2,s=>s.objects[1].extra=false,
    ...["bench","overlay","studio","annotations","pair"].map(key=>s=>s[key].extra="unsafe")
  ]) {
    const data=decode(fixture); mutate(data); samples.push(encode(data));
  }
  const results=await p.evaluate(samples=>samples.map(text=>{
    document.querySelector("#incoming-link").value=text;
    document.querySelector("#open-form").requestSubmit();
    return document.querySelector("#share-status").textContent;
  }),samples);
  assert.match(results[3],/32 KiB.*Reduce.*picture/);
  assert.ok(results.every(reason=>/Invalid|valid comparison|32 KiB/.test(reason)));
  assert.deepEqual(await writes(p),[]);
  await p.keyboard.press("Escape");
  assert.equal(await getLink(p),fixture);
});
test("Portable comparison · confirmation, temporary edits, group retry, load-only retry and reload",async t=>{
  const data=decode(fixture);
  data.handLight="hds";
  data.pair={reference:"e05",comparison:"ace"};
  data.bench={...data.bench,centerX:50000,centerY:-50000,zoom:.6,height:1000000,fitted:false};
  data.overlay={...data.overlay,opacity:0,divider:1,zoom:2.8,fitted:false};
  const card=data.objects.find(item=>item.id==="card");
  Object.assign(card,{placed:true,x:-10000,z:10000,quarterTurns:3});
  const p=await start(t,{address:url+encode(data)});
  await p.evaluate(()=>{
    for (const selector of ["#row-ace .eye","#add-light","#library-open","[data-bench=reset]"])
      document.querySelector(selector).click();
  });
  assert.equal(await p.locator("dialog[open]").count(),0);
  await mode(p,"overlay");
  await p.evaluate(()=>document.querySelector("#pair-swap").click()); // Plan table: selector swap
  await mode(p,"hand");
  assert.equal(await p.inputValue("#held-model"),"hds");
  await p.evaluate(()=>document.querySelector("[data-size='70']").click());
  assert.equal(await p.inputValue("[data-field=width]"),"85");
  await p.click(".hand-stage [data-zoom=in]");
  await p.click("[data-unit=in]");
  await p.fill("#copy-name","Trial");
  await save(p,false);
  assert.deepEqual(await writes(p),[]);
  assert.ok(await p.isVisible("#incoming"));
  await p.evaluate(key=>window.fail=key,groups);
  await save(p);
  assert.match(await p.innerText("#copy-status"),/Storage full/);
  assert.equal(await record(p,groups),null);
  await p.evaluate(key=>window.fail=key,workspace);
  await save(p);
  assert.equal(await p.innerText("#save-copy"),"Retry load");
  assert.ok(await p.isVisible("#incoming"));
  assert.equal(await record(p,workspace),null);
  const saved=(await record(p,groups)).items[0].scene;
  assert.equal(saved.mode,"hand");
  assert.equal(saved.units,"in");
  assert.equal(saved.hand.zoom,1.2);
  assert.equal(saved.handLight,"hds");
  assert.deepEqual(saved.pair,["e05","ace"]);
  assert.deepEqual(saved.placements.card,{placed:true,origin:[-10000,0,10000],quarterTurns:3});
  assert.equal(saved.visibility.ace,true);
  assert.equal(saved.overlay.zoom,2.8);
  assert.equal(saved.bench.height,1000000);
  assert.deepEqual(saved.checked,[]);
  assert.equal(saved.active,null);
  assert.equal(saved.sort,null);
  await p.evaluate(()=>window.fail="");
  await p.click("#save-copy");
  assert.equal(p.url(),url);
  assert.deepEqual(await writes(p),[groups,groups,workspace,workspace]);
  assert.deepEqual(await record(p,workspace),saved);
  await mode(p,"bench");
  await p.click("#library-open");
  p.once("dialog",d=>d.accept());
  await p.getByRole("button",{name:"Load",exact:true}).click();
  assert.equal(await p.getAttribute("body","data-mode"),"hand");
  await p.reload();
  await p.waitForSelector("body[data-ready]");
  assert.equal(await p.inputValue("#held-model"),"hds");
});
test("Portable comparison · remote HTTP and a competing tab disable Save a copy while Return stays available",async t=>{
  const http=await start(t,{address:"http://fixture.example/index.html?private=yes#old"});
  const link=await getLink(http);
  // The HTTP page shows the storage notice, so its stage is shorter and the fitted Bench camera differs; compare everything else.
  assert.ok(link.startsWith("http://fixture.example/index.html#pg="),link.slice(0,60));
  const unfitted=data=>({...data,bench:{...data.bench,centerX:0,centerY:0,height:0}});
  assert.deepEqual(unfitted(decode(link)),unfitted(decode(fixture)));
  assert.equal(await http.evaluate(()=>isSecureContext),false);
  const owner=await browser.newContext();
  t.after(()=>owner.close());
  await start(t,{owner});
  const tab=await start(t,{owner,address:url+fixture});
  await open(http,link);
  for(const p of [http,tab]) {
    assert.ok(await p.isDisabled("#save-copy"));
    assert.match(await p.innerText("#copy-status"),/writable/);
    await mode(p,"hand");
    await p.click("#return-local");
    assert.equal(await p.getAttribute("body","data-mode"),"bench");
    assert.deepEqual(await writes(p),[]);
    assert.equal(new URL(p.url()).hash,"");
  }
});
test("Portable comparison · startup defers migration through pagehide and Return restores the original hand",async t=>{
  const seed={"astra-hand-fit":{light:"hds",width:92}};
  const p=await start(t,{address:url+fixture,seed});
  await mode(p,"hand");
  assert.equal(await p.inputValue("[data-field=width]"),"92");
  await p.evaluate(()=>window.dispatchEvent(new PageTransitionEvent("pagehide")));
  assert.deepEqual(await writes(p),[]);
  const other=await start(t,{address:url+fixture,seed});
  assert.deepEqual(await writes(other),[]);
  await other.click("#return-local");
  assert.equal((await record(other,workspace)).handLight,"hds");
  assert.equal((await record(other,hand)).current.width,92);
});
test("Portable comparison · failed local flush, physical lock exit and pending work on Return",async t=>{
  const p=await start(t);
  await p.click("#row-ace .eye");
  await p.click(".actual-size:visible");
  await p.click("#match-confirm");
  await p.waitForSelector(".physical-bar:visible");
  await p.evaluate(key=>window.fail=key,workspace);
  await open(p,fixture);
  assert.match(await p.innerText("#share-status"),/Current work could not be saved/);
  assert.ok(await p.isVisible(".physical-bar"));
  await p.evaluate(()=>window.fail="");
  await p.click("#share-retry button:first-child");
  assert.ok(!await p.isVisible(".physical-bar"));
  const before=await writes(p);
  await p.click("[data-unit=in]");
  await p.click("#return-local");
  await idle(p);
  assert.deepEqual(await writes(p),before);
  assert.equal(await p.getAttribute("[data-unit=mm]","aria-pressed"),"true");
  assert.equal(await p.getAttribute("#row-ace .eye","aria-pressed"),"false");
  assert.ok(!await p.isVisible(".physical-bar"));
});
