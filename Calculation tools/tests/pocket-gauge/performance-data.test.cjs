const {test}=require("node:test");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("@playwright/test");
const {checkedPage}=require("./browser-page.cjs");
const file=require("./page-path.cjs"), html=readFileSync(file,"utf8");
function block(start,stop) {
  const a=html.indexOf(start), b=html.indexOf(stop,a);
  assert.ok(a>=0 && b>a,start);
  return html.slice(a,b);
}
const data=new Function(
  block("function exteriorProfile(","function buildProfileLight(")+
  block("const within =","function loadCatalog(")+block("const stagedFenix","let profileChoices=")+
  block("const dimensionKeys =","const inUnits =")+block("const ouncesInGrams","const carryUnits")+
  block("const columns = {","let views,baselineViews")+
  'let hs="in";return {performanceCatalog,validModes,validLights,decimalInput,durationInput,compareExact,multiplyExact,divideExact,'+
  'unitFactor,ratingText,ratingDifference,summarize,validViews,elapsedText,observations,modeValue,customModel,sameLight};')();

// Independent transcription. Each tuple is lm / minutes / cd / m. A blank denotes an unpaired or absent result.
const fixtures={
  "a3/cool":"0.5/3360 25/360/160/22 200/91/700/63 650/76/2500/110 -",
  "a3/neutral":"0.5/3360 20/360/80/10 150/91/300/18 420/76/1200/70 -",
  "aaa/osram":"5/3600 32/240 110/30",
  "e12/alkaline":"200/60/1533/78 30/900/221/30 5/6000/35/12",
  "e05/cool-14500":"8/3000 300/320 1300/302 1300",
  "e05/cool-nimh":"1.5/1620 100 420/152 420",
  "e05/cool-alkaline":"1.5/3300 100/1090 420/244 420",
  "e05/nichia-14500":"6.5/3000 220/320 800/302 800",
  "e05/nichia-nimh":"1.5/1620 80/293 300/152 300",
  "e05/nichia-alkaline":"1.5/3300 80/1090 300/244 300",
  "pd25/16340":"800/44/15530/250 350/90/6750/164 150/170/2860/107 30/960/580/48 5/4200/90/19 800",
  "hds/r1s-250":"0.02 0.03 0.05 0.07 0.10 0.16 0.23 0.35 0.53 0.80 1.21 1.82 2.75 4.14 6.24 9.40/1680 14.2 21.3 32.2 48.5 73.0/285 110/195 166/135 250/120 - - - - -",
  "hds/r1s-325":"0.02 0.03 0.05 0.07 0.11 0.16 0.25 0.38 0.58 0.89 1.35 2.06 3.14 4.79 7.31 11.1/1680 17.0 25.9 39.5 60.2 91.7/285 140/195 213/135 325/120 - - - - -",
  "ace/18350":"1300/62/31404/354 350/133/9025/190 100/515/2443/98 30/1627/748/54 1/33360/19/8 1300 30",
  "pd35r/18650":"1700/135/31200/353 1000/175/19300/278 350/285/6680/163 50/2280/930/60 10/6000/170/26 1700",
  "pd36r/21700":"1700/210/39240/396 800/255/18016/268 350/465/7809/177 50/3000/1107/67 5/28920/89/19 1700",
  "pd40r/21700":"3000/160/40567/405 1000/190/13256/230 350/510/4687/137 30/5290/507/45 2500"
};
const fenixLabels=[["Turbo","High","Med","Low","Eco"],["Strobe"]];
const modeGroups={
  a3:[["Moon","low","Med","High"],["Strobe"]],
  aaa:[["Low","Mid","High"],[]],
  e12:[["High","Med","Low"],[]],
  e05:[["Low","Medium","High"],["Strobe"]],
  hds:[Array.from({length:24},(_,i)=>"Level "+(i+1)),["Fast Strobe","Slow Strobe","Pulsating Strobe","Beacon Strobe","SOS"]],
  ace:[["TURBO","HIGH","MED","LOW","ECO"],["STROBE","SOS"]],
  pd25:fenixLabels,pd35r:fenixLabels,pd36r:fenixLabels,
  pd40r:[["TURBO","WYSOKI","ŚREDNI","NISKI"],["Stroboskop"]]
};
test("Registered configurations match source tables, including staged totals and missing ratings",()=>{
  // The document check made the suite fail when documentation moved; the catalog is still checked
  // against the fixtures in this file and each profile's in-code `sources`.
  const actual={};
  for (const [id,profiles] of Object.entries(data.performanceCatalog)) {
    for (const p of profiles) {
      const key=id+"/"+p.id;
      assert.ok(p.sources.length && Object.isFrozen(p.modes[0]));
      assert.equal(new Set(p.modes.map(row=>row.id)).size,p.modes.length);
      const [steady,flashing]=modeGroups[id];
      assert.deepEqual(p.modes.map(row=>[row.label,row.kind]),[
        ...steady.map(label=>[label,"steady"]),...flashing.map(label=>[label,"flashing"])
      ],key);
      actual[key]=p.modes.map(row=>{
        assert.ok(row.locator);
        return [row.lumens,row.seconds===null?null:row.seconds/60,row.candela,row.throwMetres].join("/").replace(/\/+$/,"")||"-";
      }).join(" ");
    }
  }
  assert.deepEqual(actual,fixtures);
  // The former prose sum is now checked as structured data here and as rendered intervals in Inspect.
});
test("Manufacturer schedules, exact stage values, beam ownership and ordinary ratings",()=>{
  const expected={
    "a3/cool":"200/1 80/90 | 650/1 80/75",
    "a3/neutral":"150/1 80/90 | 420/1 80/75",
    "e05/cool-14500":"300/90 8/230 | 1300/2 300/60 8/240",
    "e05/cool-nimh":"100/110 1.5/? | 420/2 100/120 1.5/30",
    "e05/cool-alkaline":"100/80 1.5/1010 | 420/1 100/48 1.5/195",
    "e05/nichia-14500":"220/90 6.5/230 | 800/2 220/60 6.5/240",
    "e05/nichia-nimh":"80/110 1.5/183 | 300/2 80/120 1.5/30",
    "e05/nichia-alkaline":"80/80 1.5/1010 | 300/1 80/48 1.5/195"
  };
  for(const [light,profiles] of Object.entries(data.performanceCatalog)) for(const profile of profiles){
    const key=light+"/"+profile.id;
    const schedules=expected[key]?.split(" | ")??[];
    for(const mode of profile.modes){
      const rows=data.observations(mode);
      if(!expected[key] || !["med","medium","high"].includes(mode.id)){
        assert.equal(rows.length,1);
        assert.equal(rows[0],mode);
        assert.equal(mode.stages,undefined);
        continue;
      }
      const stages=schedules.shift().split(" ").map(pair=>{
        const [lumens,m]=pair.split("/");
        return {lumens,seconds:m==="?"?null:Number(m)*60};
      });
      assert.deepEqual(mode.stages,stages,key);
      assert.ok(Object.isFrozen(mode.stages)&&mode.stages.every(Object.isFrozen));
      assert.deepEqual(rows.map(r=>[r.id,r.lumens,r.seconds,r.candela,r.throwMetres]),stages.map((s,i)=>
        [i?mode.id+":"+(i+1):mode.id,s.lumens,s.seconds,i?null:mode.candela,i?null:mode.throwMetres]));
      assert.equal(data.modeValue(rows[1],"ratio"),null);
      assert.equal(mode.seconds,stages.some(s=>s.seconds==null)?null:String(stages.reduce((a,s)=>a+s.seconds,0)));
    }
    assert.equal(schedules.length,0,key);
  }
});
test("Reduction evidence is limited to manual, graph and observed Fenix reductions",()=>{
  const marked={};
  for(const [id,profiles] of Object.entries(data.performanceCatalog)) for(const profile of profiles)
    for(const row of profile.modes) if(row.reduction){
      assert.equal(row.stages,undefined);
      marked[id+"/"+row.id]=row.reduction.url??row.reduction.evidence;
    }
  const manual="Manual · protection warning";
  assert.deepEqual(marked,{
    "e12/high":"Manual · p. 2 alkaline runtime graph","pd25/turbo":manual,"pd25/high":manual,
    "ace/turbo":manual,"pd35r/turbo":manual,"pd36r/turbo":manual,"pd40r/turbo":manual,
    "pd35r/high":"https://1lumen.com/review/fenix-pd35r/",
    "pd36r/high":"https://1lumen.com/review/fenix-pd36r-v2/",
    "pd40r/wysoki":"https://1lumen.com/review/fenix-pd40r-v2/"
  });
});
test("totalWinner retains the parent source and whole-mode runtime",()=>{
  const totalWinner={kind:"steady",id:1,seconds:70,lumens:"2",stages:[{lumens:"2",seconds:40},{lumens:"1",seconds:30}]};
  const rating={modes:[{kind:"steady",seconds:50,lumens:"3"},totalWinner]};
  assert.deepEqual(data.summarize({rating}).seconds,{mode:totalWinner,value:70,partial:false});
});
test("Exact conversions, source-order extrema, absent Turbo fields, elapsed time and precision",()=>{
  const {decimalInput,durationInput,compareExact,multiplyExact,divideExact,unitFactor,summarize,ratingText,ratingDifference}=data;
  for (const s of ["1e5","0","-1",".2","2."," 1","1.0000000","9007199254740991.000001"]) assert.equal(decimalInput(s),undefined);
  assert.equal(decimalInput("000.000001"),"0.000001");
  assert.equal(decimalInput("9007199254740991.000000"),"9007199254740991");
  assert.equal(durationInput("2501999792983","36","31"),Number.MAX_SAFE_INTEGER);
  assert.equal(durationInput("2501999792983","36","32"),undefined);
  for (const hms of [["","60",""],["","","60"],["","0",""],["2.1","",""]]) assert.equal(durationInput(...hms),undefined);
  assert.equal(compareExact(multiplyExact("2",unitFactor("weight")),"56.69904625"),0);
  assert.equal(compareExact(multiplyExact("10",unitFactor("throwMetres")),"3.048"),0);
  assert.equal(compareExact(1e-7,"0.0000001"),0);
  const lo="9007199254740990.999998", hi="9007199254740990.999999";
  assert.equal(compareExact(divideExact(1,hi),divideExact(1,lo)),-1);
  assert.equal(ratingDifference(hi,lo,"lumens"),"+<0.01 lm · +<0.1%");
  assert.equal(ratingText(hi,"lumens"),hi+" lm");
  assert.equal(ratingText("0.000001","throwMetres"),"<0.01 ft");
  assert.equal(data.elapsedText("90061.5"),"25 h 1 m 1.5 s");
  const turbo={id:"turbo",kind:"steady",label:"Turbo",lumens:"2",candela:null};
  const high={kind:"steady",label:"High",lumens:"3",candela:"10"};
  const rating={modes:[turbo,high,{...high,label:"Tie"},{kind:"flashing",lumens:"500"}]};
  assert.equal(ratingText(summarize({rating}).candela.value,"candela"),"—");
  assert.equal(summarize({rating}).ratio.partial,true);
  assert.equal(summarize({rating,badge:"C1"}).lumens.mode,high);
  assert.equal(ratingText(summarize({rating,badge:"C1"}).ratio.value,"ratio"),"3.3 cd/lm");
});
const mode={id:1,label:"É",note:null,kind:"steady",lumens:"2",candela:null,throwMetres:"0.000001",seconds:1};
test("Custom stages require complete canonical pairs and a safe whole-mode time",()=>{
  const pair={lumens:"2",seconds:1}, staged={...mode,additionalStages:[pair,pair]};
  const valid=patch=>data.validModes([{...staged,...patch}]);
  assert.ok(valid({}));
  assert.ok(valid({seconds:Number.MAX_SAFE_INTEGER-2}));
  for (const patch of [{seconds:Number.MAX_SAFE_INTEGER-1},{kind:"flashing"},{seconds:null},{lumens:null},
    {additionalStages:[]},{additionalStages:null},{additionalStages:pair},{stages:[pair]},
    ...[null,[],{}, {seconds:1},{lumens:"2"},{...pair,id:2},...[null,0,-2,"1",1.5,2**53].map(seconds=>({...pair,seconds})),
      ...[null,2,"0","02","1.0","1e2","1.0000001"].map(lumens=>({...pair,lumens}))].map(value=>({additionalStages:[pair,value]}))])
    assert.equal(valid(patch),false,JSON.stringify(patch));
});
test("Custom normalization freezes a separate rating and sameLight compares ordered pairs",()=>{
  const source={badge:"C1",name:"Run",length:90,body:18,head:20,modes:[{...mode,
    additionalStages:[{lumens:"3",seconds:2},{lumens:"1",seconds:5}]}]};
  const item=data.customModel(source), parent=item.rating.modes[0];
  assert.deepEqual(item.definition,source);
  assert.ok(Object.isFrozen(item.definition.modes[0].additionalStages[0]));
  assert.equal(parent.seconds,8);
  assert.ok(Object.isFrozen(parent.stages[1]));
  assert.deepEqual(data.observations(parent).map(r=>[r.id,r.lumens,r.seconds,r.throwMetres]),
    [[1,"2",1,"0.000001"],["1:2","3",2,null],["1:3","1",5,null]]);
  assert.ok(data.sameLight(item.definition,structuredClone(source)));
  for (const change of [a=>a.reverse(),a=>a[1].seconds++,a=>a[1].lumens="5",a=>a.pop()]) {
    const copy=structuredClone(source);
    change(copy.modes[0].additionalStages);
    assert.equal(data.sameLight(item.definition,copy),false);
  }
  assert.equal(data.sameLight(source,{...source,modes:[mode]}),false);
});
test("Mode imports require complete canonical rows and validate parsed JSON integers",()=>{
  const valid=data.validModes;
  assert.ok(valid([mode]));
  for (const key of Object.keys(mode)) {
    const copy={...mode};
    delete copy[key];
    assert.ok(!valid([copy]),key);
  }
  for (const patch of [{seconds:0.5},{id:1.2},{seconds:"1"},{label:" "},{note:""},{kind:"signal"},{lumens:"02"},
    {extra:null},{candela:2},{throwMetres:"1e-6"},{lumens:null,throwMetres:null,seconds:null}])
    assert.ok(!valid([{...mode,...patch}]),JSON.stringify(patch));
  assert.ok(!valid([mode,{...mode,id:2,label:"e\u0301"}]));
  assert.ok(!valid([mode,{...mode,label:"different"}]));
  assert.ok(!valid([]));
  assert.ok(valid(JSON.parse(JSON.stringify([mode]).replaceAll(":1",":1.00000000000000001"))));
});
test("Reject malformed layouts, duplicate IDs and unresolvable selections",()=>{
  const id="abcdeabc-1234-4123-9123-123456789abc", layout={columns:["lumens"],sort:{key:"lumens",direction:1}};
  const item={id,name:"Lamp",layout}, record={version:1,selected:id,custom:null,named:[item]};
  assert.ok(data.validViews(record));
  for (const edit of [{version:2},{extra:1},{selected:"Custom"},{selected:"unknown"},{named:[item,item]},
    {named:[{...item,name:" lamp"}]},{named:[{...item,name:"cUstom"}]},
    {named:[item,{...item,id:id.replace("abcde","00000"),name:"LAMP"}]},
    ...[{columns:[]},{columns:["lumens","lumens"]},{columns:["name"]},{extra:true},
      {sort:{key:"weight",direction:1}},{sort:{key:"name",direction:0}}].map(patch=>({custom:{...layout,...patch}}))])
    assert.ok(!data.validViews({...record,...edit}),JSON.stringify(edit));
});
const workspace="pocket-gauge.workspace.v1";
const ready=p=>p.waitForSelector("body[data-ready]");
async function open(t,fallback) {
  const browser=await chromium.launch({channel:"chrome",args:[fallback?"--disable-webgl":"--enable-unsafe-swiftshader"]});
  t.after(()=>browser.close());
  const p=await checkedPage(browser,{hasTouch:true,reducedMotion:"reduce"});
  p.setDefaultTimeout(7000);
  await p.addInitScript(()=>Object.defineProperty(navigator,"clipboard",{value:{writeText(text){window.copied=text;}}}));
  await p.goto(pathToFileURL(file).href);
  await ready(p);
  return p;
}
test("totalWinner after reload sorts and compares runtime-only Measurements by the parent sum",async t=>{
  const p=await open(t,true), {addLight}=require("./performance-fixtures.cjs");
  const winner=await addLight(p,"totalWinner",[{label:"Rival",seconds:"50"},
    {label:"Steps",lumens:"2",seconds:"40",additionalStages:[{lumens:"1",seconds:"30"}]}]);
  const reference=await addLight(p,"Middle",[{label:"Only",seconds:"50"}]);
  await p.selectOption("#table-view","Performance");
  await p.click("#customize-view");
  for (const input of await p.locator('#layout-columns input:not([value="seconds"])').all()) await input.uncheck();
  await p.click("#layout-apply");
  await p.reload();
  await ready(p);
  await p.check("#measure-"+reference+" [type=radio]");
  assert.match(await p.innerText('[data-sort="seconds"]'),/whole-mode rated time/i);
  const cell=await p.innerText("#measure-"+winner+" [data-dimension=seconds]");
  assert.match(cell,/0 h 1 m 10 s/);
  assert.match(cell,/Steps/);
  assert.match(cell,/\+0 h 0 m 20 s · \+40.0%/);
  const order=()=>p.locator('#measurements tr[id^=measure-custom]').evaluateAll(rows=>rows.map(row=>row.id.slice(8)));
  await p.click("[data-sort=seconds]");
  assert.deepEqual(await order(),[reference,winner]);
  await p.click("[data-sort=seconds]");
  assert.deepEqual(await order(),[winner,reference]);
});
test("A runtime-only layout after reload keeps user provenance and every runtime surface explains reductions",async t=>{
  const p=await open(t,true);
  const warning="Rated runtime can include output reductions and the initial brightness may fall.";
  await p.click("#add-light");
  await p.click("#add-mode");
  const editor=await p.innerText("#custom-dialog");
  const captures=process.env.ASTRA_CAPTURES;
  if (captures) {
    await p.locator("#mode-rows").evaluate(el=>el.previousElementSibling.scrollIntoView({block:"start"}));
    await p.screenshot({path:resolve(captures,"custom-runtime-warning.png")});
  }
  for (const [key,value] of Object.entries({name:"Endurance",length:"105",head:"24",body:"19"})) await p.fill("#custom-"+key,value);
  await p.fill(".mode-row [data-field=label]","Long");
  await p.fill(".mode-row [data-field=hours]","72");
  await p.click("#custom-dialog [type=submit]");
  await p.selectOption("#table-view","Performance");
  await p.click("#customize-view");
  for (const input of await p.locator('#layout-columns input:not([value="seconds"])').all()) await input.uncheck();
  await p.click("#layout-apply");
  await p.reload();
  await ready(p);
  const row=p.locator('#measurements tr[id^="measure-custom"]');
  assert.equal(await row.locator("[data-dimension]").count(),1);
  assert.match(await row.innerText(),/72 h 0 m 0 s/);
  assert.match(await p.innerText('[data-sort="seconds"]'),/whole-mode rated time/i);
  const provenance=(await row.innerText()).includes("User-entered");
  if (captures) {
    await row.scrollIntoViewIfNeeded();
    await p.screenshot({path:resolve(captures,"runtime-only.png")});
  }
  assert.ok((await p.innerText(".data")).includes(warning));
  await p.click("#share-open");
  assert.match(await p.innerText("#disclosures"),/259200 s/);
  if (captures) await p.screenshot({path:resolve(captures,"share-runtime-warning.png")});
  assert.deepEqual({editor:editor.includes(warning),share:(await p.innerText("#share-dialog")).includes(warning),provenance},
    {editor:true,share:true,provenance:true});
});
test("Draft row IDs, validation, duplication, sharing, groups, reload and oversized links preserve raw input",async t=>{
  const p=await open(t,true);
  const add=()=>p.click("#add-mode"), submit=()=>p.click("#custom-dialog [type=submit]");
  await p.click("#add-light");
  for (const [key,value] of Object.entries({name:"Probe",length:"90",head:"20",body:"18"})) await p.fill("#custom-"+key,value);
  await add();
  await p.click("#mode-rows button:last-child");
  await add();
  const fill=(key,value)=>p.locator("[data-field="+key+"]").last().fill(value);
  await fill("label","<img> Å");
  await fill("throwMetres","0.0000001");
  await submit();
  assert.match(await p.innerText("#custom-error"),/positive decimal/);
  await fill("throwMetres","000.000001");
  await add();
  await fill("label","<IMG> A\u030A");
  await fill("hours","1");
  await submit();
  assert.match(await p.innerText("#custom-error"),/unique/);
  await fill("label","Night");
  await fill("lumens","000.500000");
  await p.locator(".mode-row").last().locator("[data-move='-1']").press("Enter");
  await submit();
  await p.click("[data-unit=in]");
  await p.locator("#models .custom-actions button").first().click();
  await submit();
  const read=()=>p.evaluate(k=>JSON.parse(localStorage.getItem(k)),workspace);
  await p.click("#library-open");
  await p.fill("#group-name","Probe");
  await p.press("#group-name","Enter");
  const load=p.getByRole("button",{name:"Load",exact:true});
  p.once("dialog",d=>d.accept());
  await load.click();
  await p.reload();
  await ready(p);
  const scene=await read();
  assert.equal(scene.lights.length,2);
  for (const light of scene.lights) {
    assert.deepEqual(light.modes.map(row=>row.id),[3,2]);
    assert.equal(light.modes[1].throwMetres,"0.000001");
    assert.equal(light.modes[0].lumens,"0.5");
    assert.equal(light.modes[0].seconds,3600);
  }
  await p.click("#share-open");
  await p.click("#copy-link");
  const link=await p.evaluate(()=>window.copied);
  const portable=JSON.parse(Buffer.from(link.slice(4),"base64url"));
  assert.deepEqual(portable.lights,scene.lights);
  await p.fill("#incoming-link",link);
  await p.click("#open-form button");
  await p.click("#return-local");
  scene.lights[0].modes=Array.from({length:250},(_,i)=>({...mode,id:i+1,label:"Mode "+i,note:"x".repeat(50)}));
  await p.evaluate(([k,s])=>localStorage.setItem(k,JSON.stringify(s)),[workspace,scene]);
  await p.reload();
  await ready(p);
  await p.click("#share-open");
  assert.ok(await p.isDisabled("#copy-link"));
  assert.match(await p.innerText("#share-status"),/32 KiB/);
  assert.deepEqual((await read()).lights,scene.lights);
});
test("Changing the active battery updates all weight readers without moving the scene",async t=>{
  const p=await open(t,false);
  const choice="#measure-e05 select.profile-choice";
  await p.press("#measure-e05","Enter");
  await p.click("#carry-chart summary");
  await p.selectOption(choice,"cool-alkaline");
  assert.match(await p.innerText(".bench-selection"),/— loaded/);
  assert.match(await p.innerText("#carry-rows"),/Unknown/);
  assert.equal(await p.innerText("#measure-e05 [data-dimension=weight] > :first-child"),"—");
  await p.click("[data-mode=overlay]");
  await p.selectOption("#pair-comparison","e05"); // Plan table: selector swap
  assert.match(await p.innerText(".weight-pair"),/Both weights/);
  await p.selectOption(choice,"nichia-14500");
  assert.match(await p.innerText(".weight-pair"),/63.8 g/);
  await p.click("[data-mode=hand]");
  assert.match(await p.innerText(".grip-summary"),/63.8 g/);
  await p.selectOption(choice,"nichia-nimh");
  assert.match(await p.innerText(".grip-summary"),/weight —/);
  await p.evaluate(()=>{
    const draw=CanvasRenderingContext2D.prototype.fillText;
    window.drawn=[];
    CanvasRenderingContext2D.prototype.fillText=function(...args) {
      window.drawn.push(args[0]);
      return draw.apply(this,args);
    };
  });
  await p.click("#share-open");
  await p.click("#make-image");
  await p.waitForSelector("#image-preview");
  assert.match(await p.evaluate(()=>window.drawn.join(" ")),/Loaded weight —/);
  await p.reload();
  await ready(p);
  assert.equal(await p.inputValue(choice),"cool-14500");
});
