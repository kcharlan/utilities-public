const {test,before,after}=require("node:test");
const assert=require("node:assert/strict");
const {readFileSync}=require("node:fs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const {chromium}=require("@playwright/test");
const {checkedPage, resize}=require("./browser-page.cjs");
const {addLight,mankerGate,durationExtrema,customGate}=require("./performance-fixtures.cjs");
const file=require("./page-path.cjs"), url=pathToFileURL(file).href, captures=process.env.ASTRA_CAPTURES;
let browser;
before(async()=>{browser=await chromium.launch({channel:"chrome",args:["--disable-webgl"]});});
after(async()=>browser.close());
async function start(t,owner=browser) {
  const p=await checkedPage(owner,{hasTouch:true,reducedMotion:"reduce",viewport:{width:1440,height:900}});
  t.after(()=>p.close());
  p.setDefaultTimeout(7000);
  await p.goto(url);
  await p.waitForSelector("body[data-ready]");
  return p;
}
const view=(p,name)=>p.click("[data-analysis="+name+"]");
async function showFiltersAndPlot(p) {
  await p.click("[data-layout-choice=split]");
  if (await p.isHidden("#axis-limits")) await p.click("#filter-toggle");
}
async function open(p) {
  await p.click("#performance-open");
  await view(p,"explore");
  await showFiltersAndPlot(p);
}
const identities=(p,selector=".explore-line")=>p.locator(selector).evaluateAll(rows=>rows.map(el=>el.dataset.light+"/"+el.dataset.mode));
const battery=(p,name)=>p.click('#battery-options input[value="'+name+'"]');
const pair=p=>Promise.all(["left-light","left-mode","right-light","right-mode"].map(id=>p.inputValue("#"+id)));
const point=(p,id,mode)=>p.locator('.plot-point[data-light="'+id+'"][data-mode="'+mode+'"]');
async function edit(p,key,type,parts) {
  const prefix="#limit-"+key;
  await p.selectOption(prefix,type);
  let id;
  for (const [name,value] of Object.entries(parts)) {
    id=prefix+"-"+name;
    await p.fill(id,value);
  }
  if (id) await p.press(id,"Enter");
}
const limits=p=>p.locator(".band :is(select,input)").evaluateAll(nodes=>nodes.map(el=>[el.id,el.value]));
const shade=p=>p.getAttribute("#excluded-area","d");
test("Custom same-stage gate feeds the plot and same-light comparison",async t=>{
  const p=await start(t), id=await addLight(p,"Gate",customGate);
  await open(p);
  await battery(p,"Unknown");
  await edit(p,"lumens","min",{min:mankerGate.minLumens});
  await edit(p,"seconds","min",{"min-h":String(mankerGate.minSeconds/3600)});
  await p.check("#hide-misses");
  assert.deepEqual(await identities(p),[id+"/2"]);
  assert.deepEqual(await identities(p,".plot-point"),[id+"/2:2"]);
  await edit(p,"lumens","min",{min:"80.000001"});
  assert.deepEqual(await identities(p),[]);
  await edit(p,"lumens","min",{min:"80"});
  await edit(p,"seconds","min",{"min-s":"1"});
  assert.deepEqual(await identities(p),[]);
  await p.selectOption("#limit-seconds","off");
  await p.check('[id="pick-'+id+'-2:2"]');
  await p.check("#pick-"+id+"-2");
  await p.click("#explore-transfer");
  assert.deepEqual(await pair(p),[id,"2:2",id,"2"]);
  assert.match(await p.innerText("#rating-results"),/\+220 lm/);
});
test("Chart-only runtime axis and points stay inside the plot through limits, dragging, zoom and clear",async t=>{
  const p=await start(t);
  await p.click("#performance-open");
  await view(p,"explore");
  if (await p.isHidden("#axis-limits")) await p.click("#filter-toggle");
  await p.selectOption("#explore-profile-e05",mankerGate.profile);
  await edit(p,"lumens","min",{min:mankerGate.minLumens});
  await edit(p,"seconds","min",{"min-h":String(mankerGate.minSeconds/3600)});
  await p.click("[data-layout-choice=chart]");
  const check=async()=>{
    const box=await p.locator("#mode-plot").evaluate(plot=>{
      const axis=[...plot.querySelectorAll("text")].find(node=>node.textContent.startsWith("Rated runtime"));
      const points=[...plot.querySelectorAll(".plot-point")];
      const frame=plot.getBoundingClientRect();
      const clipped=[axis,...points].filter(node=>{
        const rect=node.getBoundingClientRect();
        return rect.top<frame.top || rect.bottom>frame.bottom || rect.left<frame.left || rect.right>frame.right;
      });
      return {height:plot.clientHeight,bottom:axis.getBBox().y+axis.getBBox().height,
        points:points.length,clipped:clipped.map(node=>node.textContent)};
    });
    assert.ok(box.points>0);
    assert.ok(box.bottom<=box.height,JSON.stringify(box));
    assert.deepEqual(box.clipped,[]);
    return box.height;
  };
  assert.equal(await p.locator("#cutoff-gutter button").count(),2);
  const limited=await check();
  await beginDrag(p,"#handle-lumens-min",0,-12);
  assert.notEqual(await p.inputValue("#limit-lumens-min"),mankerGate.minLumens);
  await check();
  await p.mouse.up();
  await p.click("#chart-in");
  await check();
  await p.click("#chart-reset");
  await p.click("#clear-filters");
  assert.equal(await p.locator("#cutoff-gutter button").count(),0);
  assert.ok(await check()>limited);
});
test("Manker same-stage gate",async t=>{
  const p=await start(t), gate=mankerGate;
  await open(p);
  await p.selectOption("#explore-profile-e05",gate.profile);
  await battery(p,"AA Ni-MH");
  const passing=()=>p.locator(".explore-line input").evaluateAll(nodes=>nodes.map(n=>n.id));
  assert.deepEqual(await identities(p),["e05/low","e05/medium","e05/high"]);
  await edit(p,"lumens","min",{min:gate.minLumens});
  await edit(p,"seconds","min",{"min-h":String(gate.minSeconds/3600)});
  assert.deepEqual(await identities(p),[gate.light+"/"+gate.solePassingMode]);
  const pick="pick-e05-"+gate.solePassingMode+":"+gate.passingOrdinal;
  assert.deepEqual(await passing(),[pick]);
  assert.equal(await point(p,"e05",gate.excluded).evaluate(el=>el.classList.contains("near-miss")),true);
  await p.check("#hide-misses");
  assert.deepEqual(await identities(p,".plot-point"),["e05/high:2"]);
  await p.check('[id="'+pick+'"]');
  await edit(p,"lumens","min",{min:"80.000001"});
  assert.deepEqual(await identities(p),[]);
  assert.equal(await p.locator("#pending-pair button").count(),0);
  await edit(p,"lumens","min",{min:gate.minLumens});
  await edit(p,"seconds","min",{"min-s":"1"});
  assert.deepEqual(await identities(p),[]);
  await edit(p,"seconds","min",{"min-s":"0"});
  await edit(p,"lumens","between",{min:"80",max:"80"});
  assert.deepEqual(await passing(),[pick]);
  await edit(p,"lumens","approx",{target:"80"});
  assert.deepEqual(await passing(),[pick]);
  await edit(p,"lumens","max",{max:"80"});
  assert.deepEqual(await passing(),["pick-e05-low","pick-e05-medium:2",pick]);
  await battery(p,"AA Ni-MH");
  await battery(p,"AAA");
  assert.equal(await p.locator(".explore-line[data-light=e05]").count(),0);
  await view(p,"compare");
  await p.selectOption("#left-light","e05");
  assert.equal(await p.inputValue("#left-mode"),"high:2");
});
const pd25=["turbo","high","med","low","eco"].map(id=>"pd25/"+id);
test("Exact tick intersections, zero, subsecond, out-of-grid bands, nearest legal tick and saturation",()=>{
  const html=readFileSync(file,"utf8");
  const block=(from,to)=>html.slice(html.indexOf(from),html.indexOf(to,html.indexOf(from)));
  const {dragRange,approximateBand,compareExact}=new Function(block("function fraction(value","function decimalInput(")+
    block("function approximateBand(","function compareColumn(")+"return {dragRange,approximateBand,compareExact}")();
  const min=(a,b)=>dragRange("seconds","min",{type:"min",min:1},a,b);
  for (const [a,b] of [[0,0],[0,.9999999999999999],[1.000001,1.999999],[9007199254740992,1e18]]) assert.equal(min(a,b),null);
  const same=(value,target)=>assert.equal(compareExact(value,target),0);
  same(min(0,2)(0).min,1);
  same(min(1.0000000000000002,5)(1).min,2);
  same(min(0,5)(3.9999999999999996).min,3);
  const max=dragRange("seconds","max",{type:"between",min:2,max:4},0,5);
  same(max(2.0000000000000004).max,3);
  same(max(1).max,2);
  assert.equal(dragRange("seconds","max",{type:"between",min:2,max:4},0,1),null);
  const a=approximateBand("1.111111","10");
  same(a.min,"0.9999999");
  same(a.max,"1.2222221");
  const floor=dragRange("lumens","min",a,0,2)("0.9999999");
  assert.equal(floor.type,"between");
  same(floor.min,"0.999999");
  same(floor.max,"1.222223");
  same(dragRange("lumens","max",a,0,2)("1.0000001").max,"1.000001");
  same(dragRange("lumens","max",approximateBand("0.000001",10),0,1)(1).min,"0.000001");
  same(dragRange("lumens","min",approximateBand("9007199254740991",10),1,1e17)(1).max,Number.MAX_SAFE_INTEGER);
  assert.equal(dragRange("lumens","min",a,"0.9999991","0.9999999"),null);
});
test("Shared inclusive axes, constrained matching, exact runtime and output, invalid drafts and clipped shading",async t=>{
  const p=await start(t);
  await open(p);
  await battery(p,"16340 ARB-L16-700P");
  assert.deepEqual(await identities(p),pd25);
  await edit(p,"lumens","min",{min:"150"});
  assert.deepEqual(await identities(p),pd25.slice(0,3));
  await edit(p,"seconds","min",{"min-h":"2","min-m":"50"});
  assert.deepEqual(await identities(p),["pd25/med"]);
  assert.equal(await p.locator("#excluded-area").count(),1);
  assert.equal((await shade(p)).split("M").length,3);
  assert.match(await p.innerText("#cutoff-gutter"),/↑ ≥ 150 lm.*→ ≥ 2 h 50 m 0 s/s);
  await p.fill("#limit-seconds-min-s","1");
  await p.press("#limit-seconds-min-s","Tab");
  assert.deepEqual(await identities(p),[]);
  await p.fill("#limit-seconds-min-s","60");
  await p.press("#limit-seconds-min-s","Enter");
  assert.equal(await p.getAttribute("#limit-seconds-min-s","aria-invalid"),"true");
  await p.press("#limit-seconds-min-s","Escape");
  assert.equal(await p.inputValue("#limit-seconds-min-s"),"1");
  await edit(p,"seconds","max",{"max-h":"1","max-m":"30"});
  assert.deepEqual(await identities(p),pd25.slice(0,2));
  await p.selectOption("#limit-lumens","off");
  await view(p,"compare");
  await p.click("#match-toggle");
  await p.selectOption("#left-light","pd25");
  await p.selectOption("#match-by","seconds");
  await p.selectOption("#match-preference","max");
  await p.locator("#match-time input").first().fill("1");
  await p.locator("#match-time input").nth(1).fill("30");
  await p.click("#match-form button");
  assert.equal(await p.inputValue("#left-mode"),"high");
  assert.equal(await p.textContent("#left-qualification"),"Meets limits");
  // Manual retains the out-of-range choice. Even a one-time target must respect both limits.
  await p.uncheck("#auto-match");
  await edit(p,"lumens","max",{max:"5"});
  assert.equal(await p.inputValue("#left-mode"),"high");
  assert.match(await p.innerText("#left-qualification"),/Outside limits · Output/);
  await p.click("#match-form button");
  assert.equal(await p.inputValue("#left-mode"),"");
  assert.equal(await p.textContent("#left-qualification"),"No qualifying mode");
  await view(p,"inspect");
  await p.selectOption("#inspect-light","pd25");
  await p.check("#inspect-setting-low");
  assert.match(await p.innerText(".mode-line:has(:checked)"),/Outside limits · Output, Rated runtime/);
  await view(p,"explore");
  await edit(p,"seconds","off",{});
  await edit(p,"lumens","between",{min:"5",max:"5"});
  assert.deepEqual(await identities(p),["pd25/eco"]);
  assert.equal(await p.locator("#cutoff-gutter button").count(),2);
  assert.equal((await shade(p)).split("M").length,2);
  await p.fill("#limit-lumens-min","6");
  await p.press("#limit-lumens-min","Enter");
  assert.deepEqual(await identities(p),["pd25/eco"]);
  assert.match(await p.innerText("#axis-limits"),/Minimum must/);
  await p.press("#limit-lumens-min","Escape");
  await edit(p,"lumens","min",{min:"9007199254740991"});
  assert.match(await p.innerText("#limit-lumens-edge"),/off top/);
  assert.equal((await shade(p)).split("M").length,2);
  assert.equal(await p.locator("#cutoff-gutter button").count(),0);
  await edit(p,"seconds","max",{"max-s":"1"});
  assert.match(await p.innerText("#limit-seconds-edge"),/off left/);
  assert.equal((await shade(p)).split("M").length,2);
  await p.check("#hide-misses");
  assert.equal(await p.locator(".plot-point").count(),0);
  assert.match(await p.innerText("#chart-summary"),/excluded by filters.*Clear filters/);
  const ticks=await p.locator("#mode-plot > text:not(.cutoff-label)").allTextContents();
  await p.click("#result-list button");
  assert.deepEqual(await p.locator("#mode-plot > text:not(.cutoff-label)").allTextContents(),ticks);
  assert.ok((await identities(p)).length>pd25.length);
});
test("Unknown battery union, omitted coordinates, independent catalog sorting and same-light ordered transfer",async t=>{
  const p=await start(t);
  const id=await addLight(p,"Tiny",[{label:"A",lumens:"0.999999",seconds:"1"},{label:"B",lumens:"1",seconds:"2"},
    {label:"C",lumens:"1.222222",seconds:"2"},{label:"D",lumens:"1.222223"},{label:"E",seconds:"3"}]);
  const custom=[1,2,3,4,5].map(n=>id+"/"+n);
  await open(p);
  await battery(p,"Unknown");
  assert.deepEqual(await identities(p),custom);
  assert.match(await p.innerText("#result-count"),/^5 qualifying settings · 2 missing/);
  await p.click("#chart-in");
  assert.deepEqual(await identities(p),custom);
  await battery(p,"16340 ARB-L16-700P");
  assert.deepEqual(await identities(p),[...pd25,...custom]);
  await battery(p,"16340 ARB-L16-700P");
  await edit(p,"lumens","approx",{target:"1.111111"});
  assert.equal(await p.inputValue("#limit-lumens-tolerance"),"10");
  assert.deepEqual(await identities(p),custom.slice(1,3));
  for (const text of ["0","100","1e1","1.0000001"]) {
    await p.fill("#limit-lumens-tolerance",text);
    await p.press("#limit-lumens-tolerance","Enter");
    assert.deepEqual(await identities(p),custom.slice(1,3));
    assert.equal(await p.getAttribute("#limit-lumens-tolerance","aria-invalid"),"true");
  }
  await p.press("#limit-lumens-tolerance","Escape");
  await p.selectOption("#limit-lumens","off");
  await p.check("#pick-"+id+"-3");
  await p.selectOption("#result-sort","seconds");
  assert.deepEqual(await identities(p),[1,2,3,5,4].map(i=>id+"/"+i));
  await p.click("#result-order");
  assert.deepEqual(await identities(p),[5,2,3,1,4].map(i=>id+"/"+i));
  await p.check("#pick-"+id+"-2");
  assert.ok(await p.isDisabled("#pick-"+id+"-1"));
  // Plan table: Bench "Compare selected" is removed; Explore still adds no control with that id.
  assert.equal(await p.locator("#compare-selected").count(),0);
  await p.click("#explore-transfer");
  assert.deepEqual(await pair(p),[id,"3",id,"2"]);
  await view(p,"explore");
  assert.equal(await p.locator(".explore-line :checked").count(),2);
  await p.uncheck("#pick-"+id+"-3");
  await p.check("#pick-"+id+"-5");
  await p.click("#explore-transfer");
  assert.deepEqual(await pair(p),[id,"2",id,"5"]);
  await view(p,"explore");
  await edit(p,"lumens","min",{min:"1"});
  assert.match(await p.innerText("#selection-notice"),/Removed/);
  assert.equal(await p.locator(".explore-line :checked").count(),1);
});
test("Mixed units, exact ratio and loaded mass, unknowns and same-setting AND",async t=>{
  const p=await start(t);
  await open(p);
  await battery(p,"16340 ARB-L16-700P");
  await edit(p,"weight","between",{min:"78",max:"78"});
  await edit(p,"throwMetres","between",{min:"107",max:"164"});
  assert.deepEqual(await identities(p),pd25.slice(1,3));
  await p.click("#performance-close");
  await p.click("[data-unit=in]");
  await p.click("#performance-open");
  assert.match(await p.innerText("#library-limits"),/Loaded weight \(oz\).*Throw \(ft\)/s);
  await p.fill("#limit-weight-max","3");
  await p.press("#limit-weight-max","Enter");
  await p.fill("#limit-throwMetres-max","538");
  await p.press("#limit-throwMetres-max","Enter");
  assert.deepEqual(await identities(p),["pd25/med"]);
  await edit(p,"ratio","max",{max:"19.066666"});
  assert.deepEqual(await identities(p),[]);
  await edit(p,"ratio","max",{max:"19.066667"});
  assert.deepEqual(await identities(p),["pd25/med"]);
  await edit(p,"candela","min",{min:"2860.000001"});
  assert.deepEqual(await identities(p),[]);
  await p.selectOption("#explore-profile-e05","cool-nimh");
  await p.click("#clear-filters");
  await battery(p,"AA Ni-MH");
  assert.deepEqual(await identities(p),["e05/low","e05/medium","e05/high"]);
  const medium=p.locator(".explore-line[data-light=e05][data-mode=medium]");
  const picks=()=>medium.locator("input").evaluateAll(nodes=>nodes.map(n=>n.id));
  assert.deepEqual(await picks(),["pick-e05-medium","pick-e05-medium:2"]);
  assert.equal(await p.innerText("#result-count"),"3 qualifying settings · 1 missing chart coordinates (observations) · 1 light");
  await p.click("#details-e05-medium");
  assert.equal(await medium.locator(".mode-total").innerText(),"Whole-mode rated time · Unknown");
  await edit(p,"seconds","min",{"min-h":"1","min-m":"50"});
  assert.deepEqual(await picks(),["pick-e05-medium"]);
  assert.match(await medium.locator('[data-observation="medium:2"]').innerText(),/Outside filters · Rated runtime/);
  assert.equal(await p.innerText("#result-count"),"3 qualifying settings · 1 light");
  await p.selectOption("#limit-seconds","off");
  await edit(p,"weight","max",{max:"100"});
  assert.deepEqual(await identities(p),[]);
});
test("Visibility changes while closed and a flashing-only custom light",async t=>{
  const p=await start(t);
  const id=await addLight(p,"Flasher",[{kind:"flashing",label:"Blink",lumens:"2",hours:"2"}]);
  await open(p);
  await p.check("#explore-visible");
  await p.check("#pick-pd25-med");
  await p.click("#performance-close");
  await p.click("#row-pd25 .eye");
  await p.click("#row-pd25 .eye");
  await p.click("#performance-open");
  assert.ok(!await p.isChecked("#pick-pd25-med"));
  await p.click("#performance-close");
  await p.click("#row-pd25 .eye");
  await p.click("#performance-open");
  assert.match(await p.innerText("#selection-notice"),/Removed/);
  assert.equal(await p.locator('[data-light="pd25"].explore-line,[data-light="pd25"].plot-point').count(),0);
  await p.uncheck("#explore-visible");
  await battery(p,"Unknown");
  assert.deepEqual(await identities(p),[]);
  assert.equal(await point(p,id,1).count(),0);
  await p.check("#include-flashing");
  assert.deepEqual(await identities(p),[id+"/1"]);
  assert.match(await p.innerText("#result-list"),/Blink · Flashing/);
  assert.equal(await p.locator(".explore-line :is(button,input)").count(),0);
  await point(p,id,1).press("Enter");
  const choice=p.locator("#chart-detail button").filter({hasText:"Blink"});
  if (await choice.count()) await choice.press("Enter");
  assert.match(await p.innerText("#chart-detail"),/Flashing/);
  assert.equal(await p.locator("#chart-detail button").count(),1);
});
test("Exact eligibility before ranking, stale feedback, profile invalidation and zoomed identities",async t=>{
  const p=await start(t);
  const id=await addLight(p,"Limits",[{label:"A",lumens:"9007199254740990.999999",hours:"1"},
    {label:"B",lumens:"9007199254740991",hours:"2"},{label:"C",hours:"3"}]);
  await open(p);
  await battery(p,"Unknown");
  await edit(p,"lumens","max",{max:"9007199254740990.999999"});
  assert.deepEqual(await identities(p),[id+"/1"]);
  await view(p,"compare");
  for (const side of ["left","right"]) await p.selectOption("#"+side+"-light",id);
  await p.click("#match-toggle");
  await p.selectOption("#match-preference","max");
  await p.fill("#target-lm","9007199254740990.999999");
  await p.click("#match-form button");
  assert.deepEqual(await pair(p),[id,"1",id,"1"]);
  await p.selectOption("#match-preference","min");
  await p.fill("#target-lm","9007199254740991");
  await p.click("#match-form button");
  // An exact target cannot bypass the shared ceiling. Remove it before retrying.
  assert.deepEqual(await pair(p),[id,"",id,""]);
  await p.selectOption("#limit-lumens","off");
  await p.click("#match-form button");
  assert.deepEqual(await pair(p),[id,"2",id,"2"]);
  await view(p,"explore");
  await p.locator(".explore-line .expand-mode").first().press("Enter");
  await p.locator(".explore-line .row-actions button").first().press("Enter");
  assert.deepEqual(await pair(p),[id,"1",id,"2"]);
  assert.equal(await p.textContent("#left-pane .match-result"),"Manual");
  assert.match(await p.textContent("#right-pane .match-result"),/At least/);
  await view(p,"explore");
  await p.click("#clear-filters");
  await p.check("#pick-e05-low");
  await p.selectOption("#explore-profile-e05","cool-nimh");
  assert.ok(!await p.isChecked("#pick-e05-low"));
  assert.match(await p.innerText("#selection-notice"),/Removed/);
  await battery(p,"16340 ARB-L16-700P");
  await p.check("#hide-misses");
  await p.check("#pick-pd25-med");
  await p.click("#chart-in");
  await p.click("#chart-in");
  // Anchor the 4× log frame on Med using the full default interval domain.
  const inside=(v,a,b,anchor)=>{
    const x=value=>(Math.log(value/a)/Math.log(b/a)+.05)/1.1;
    const position=x(anchor)+4*(x(v)-x(anchor));
    return position>=0 && position<=1;
  };
  const expected=pd25.filter((name,i)=>inside([2640,5400,10200,57600,252000][i],...durationExtrema,10200) &&
    inside([800,350,150,30,5][i],.5,9007199254740991,150));
  assert.deepEqual((await identities(p,".plot-point")).sort(),expected.sort());
  assert.deepEqual(await identities(p),pd25);
});
async function pin(p,locator,label) {
  await locator.press("Enter");
  const choices=p.getByRole("group",{name:"Choose a mode"});
  if (await choices.count()) await choices.locator("button").filter({hasText:label}).first().press("Enter");
}
test("Direct dimmed transfer, full-domain framing, profile persistence and Clear filters",async t=>{
  const p=await start(t);
  await open(p);
  await p.selectOption("#explore-profile-e05","cool-nimh");
  const initial=await identities(p), inputs=await limits(p);
  const before=await p.locator("#mode-plot > text:not(.cutoff-label)").allTextContents();
  await view(p,"compare");
  await p.selectOption("#left-light","ace");
  await p.selectOption("#right-light","e12");
  await p.selectOption("#right-mode","low");
  await view(p,"explore");
  await battery(p,"16340 ARB-L16-700P");
  await edit(p,"lumens","min",{min:"150"});
  await p.check("#pick-pd25-high");
  const miss=point(p,"pd25","low");
  assert.match(await miss.getAttribute("class"),/near-miss/);
  await pin(p,miss,/PD25R.*Low/);
  assert.match(await p.innerText("#chart-detail"),/Outside limits · Output/);
  await p.click("#chart-detail button:text('Select in Left')");
  const expected=["pd25","low","e12","low"];
  assert.deepEqual(await pair(p),expected);
  await view(p,"explore");
  assert.ok(await p.isChecked("#pick-pd25-high"));
  await p.check("#hide-misses");
  assert.deepEqual(await identities(p,".plot-point").then(ids=>ids.sort()),pd25.slice(0,3).sort());
  assert.equal(await p.inputValue("#explore-profile-e05"),"cool-nimh");
  await view(p,"compare");
  assert.deepEqual(await pair(p),expected);
  await view(p,"explore");
  await p.click("#chart-in");
  await p.click("#chart-reset");
  await p.click("#clear-filters");
  assert.deepEqual(await identities(p),initial);
  assert.deepEqual(await limits(p),inputs);
  assert.equal(await p.locator("#explore-view :is(.filter-actions,#battery-options) :checked").count(),0);
  assert.equal(await p.isChecked("#hide-misses"),false);
  assert.equal(await p.inputValue("#explore-profile-e05"),"cool-nimh");
  assert.deepEqual(await p.locator("#mode-plot > text:not(.cutoff-label)").allTextContents(),before);
  await view(p,"compare");
  assert.deepEqual(await pair(p),expected);
});
async function beginDrag(p,id,dx,dy) {
  const handle=p.locator(id);
  await handle.evaluate(el=>el.scrollIntoView({block:"center"}));
  const box=await handle.boundingBox();
  const x=box.x+box.width/2, y=box.y+box.height/2;
  await p.mouse.move(x,y);
  await p.mouse.down();
  if (dx || dy) await p.mouse.move(x+dx,y+dy);
}
test("Chart tray removal restores the precise stage or a visible table switch when off chart",async t=>{
  const p=await start(t);
  await open(p);
  await p.selectOption("#explore-profile-e05","cool-nimh");
  const table=p.locator("[data-layout-choice=table]"), chart=p.locator("[data-layout-choice=chart]");
  const remove=p.locator("#pending-pair button");
  for(const scenario of ["visible","unknown","zoomed"]){
    await table.click();
    const id=scenario==="unknown"?"medium:2":"high:2";
    await p.check('[id="pick-e05-'+id+'"]');
    await chart.click();
    if(scenario==="zoomed"){
      await p.click("#chart-in");
      await p.click("#chart-in");
      for(let i=0;i<4 && await p.isEnabled("#chart-left");i++) await p.click("#chart-left");
    }
    const target=point(p,"e05",id);
    assert.equal(await target.count(),scenario==="visible"?1:0);
    await remove.press("Enter");
    assert.equal(await remove.count(),0);
    const expected=scenario==="visible"?target:table;
    assert.ok(await expected.isVisible());
    assert.ok(await expected.evaluate(n=>document.activeElement===n),scenario);
  }
});
test("Staged groups retain pairing, initial sort and hidden-column controls, with committed drag pruning",async t=>{
  const p=await start(t);
  await open(p);
  await p.selectOption("#explore-profile-e05",mankerGate.profile);
  await battery(p,"AA Ni-MH");
  const high=p.locator(".explore-line[data-mode=high]");
  assert.deepEqual(await high.locator(".stage-value .reading").allTextContents(),["300 lm","2 min","80 lm","2 h","1.5 lm","30 min"]);
  assert.equal(await high.locator(".runtime-track i").nth(1).evaluate(n=>parseFloat(n.style.width).toFixed(3)),(200/27).toFixed(3));
  await p.selectOption("#result-sort","seconds");
  assert.deepEqual(await identities(p),["e05/high","e05/medium","e05/low"]);
  await edit(p,"lumens","min",{min:"80"});
  await p.click("#result-columns summary");
  for(const control of await p.locator("#result-columns input").all()) await control.uncheck();
  await p.click("#result-columns summary");
  await p.click("#details-e05-high");
  assert.match(await high.locator(".stage-details").nth(1).innerText(),/80 lm[\s\S]*2 h/);
  const pick=p.locator('[id="pick-e05-high:2"]');
  await pick.check();
  await p.locator("#pending-pair button").click();
  assert.equal(await p.getAttribute(":focus","id"),"pick-e05-high:2");
  await pick.check();
  await beginDrag(p,"#handle-lumens-min",0,-10);
  assert.equal(await pick.count(),0);
  assert.match(await p.innerText("#pending-pair"),/Stage 2/);
  await p.keyboard.press("Escape");
  await p.mouse.up();
  assert.ok(await pick.isChecked());
  await beginDrag(p,"#handle-lumens-min",0,-10);
  await p.mouse.up();
  assert.equal(await p.locator("#pending-pair button").count(),0);
  await p.click("#clear-filters");
  await battery(p,"300 mAh Li-polymer");
  await edit(p,"seconds","min",{"min-h":"1"});
  await edit(p,"candela","min",{min:"700"});
  assert.deepEqual(await identities(p),[]);
});
async function snapshot(p) {
  return [await limits(p),await shade(p),await identities(p),await p.textContent("#pending-pair"),
    await p.locator("#result-list :checked").evaluateAll(nodes=>nodes.map(el=>el.id))];
}
test("Approximate preview, tap, Escape, lost capture, cancellation, close, navigation, resize and committed drag",async t=>{
  const p=await start(t);
  await open(p);
  await edit(p,"lumens","approx",{target:"150.000001"});
  await p.check("#pick-pd25-med");
  const handle="#handle-lumens-min", before=await snapshot(p);
  await p.tap(handle);
  assert.deepEqual(await snapshot(p),before);
  for (const reason of ["Escape","pointercancel","lostpointercapture","close","exit","resize","zoom","scale"]) {
    await p.locator(handle).evaluate(el=>el.addEventListener("pointerdown",e=>window.activeId=e.pointerId,{once:true}));
    await beginDrag(p,handle,0,-32);
    assert.equal(await p.inputValue("#limit-lumens"),"between",reason);
    assert.equal(await p.inputValue("#limit-lumens-max"),"165.000002");
    assert.equal(await p.inputValue("#limit-lumens-min"),"165.000002");
    assert.notDeepEqual(await identities(p),before[2]);
    assert.notEqual(await shade(p),before[1]);
    assert.equal(await p.textContent("#pending-pair"),before[3]);
    assert.equal(await p.locator("#chart-detail button").count(),0);
    if (reason==="Escape") {
      assert.ok(await p.locator("#limit-lumens-min").evaluate(el=>!!el.closest("[inert]")));
      assert.ok(await p.locator("#explore-transfer").isDisabled());
      await p.dispatchEvent(handle,"pointermove",{pointerId:1002,clientY:1000});
      assert.equal(await p.inputValue("#limit-lumens-min"),"165.000002");
      await p.keyboard.press("Escape");
    }
    if (reason==="pointercancel") await p.evaluate(()=>document.querySelector("#handle-lumens-min").dispatchEvent(
      new PointerEvent("pointercancel",{pointerId:window.activeId})));
    if (reason==="lostpointercapture") {
      await p.evaluate(()=>document.querySelector("#handle-lumens-min").releasePointerCapture(window.activeId));
      await p.mouse.move(100,100);
    }
    if (reason==="exit") await p.press("[data-analysis=inspect]","Enter");
    if (reason==="close") await p.press("#performance-close","Enter");
    if (reason==="resize") {
      await resize(p, 1250, 800);
      await p.waitForFunction(()=>document.getElementById("limit-lumens").value==="approx");
    }
    if (reason==="zoom") await p.press("#chart-in","Enter");
    if (reason==="scale") await p.selectOption("#chart-y","linear");
    await p.mouse.up();
    if (reason==="exit") await view(p,"explore");
    if (reason==="close") await p.click("#performance-open");
    if (reason==="zoom") await p.click("#chart-reset");
    if (reason==="scale") await p.selectOption("#chart-y","log");
    if (reason==="resize") {
      await resize(p, 1440, 900);
      await p.waitForFunction(d=>document.getElementById("excluded-area").getAttribute("d")===d,before[1]);
    }
    assert.deepEqual(await snapshot(p),before,reason);
  }
  await beginDrag(p,handle,0,-32);
  await p.mouse.up();
  assert.equal(await p.inputValue("#limit-lumens"),"between");
  assert.match(await p.innerText("#selection-notice"),/Removed/);
  assert.equal(await p.inputValue("#limit-lumens-max"),"165.000002");
  await p.selectOption("#limit-lumens","off");
  await edit(p,"seconds","max",{"max-h":"1"});
  const originalTime=await snapshot(p);
  await beginDrag(p,"#handle-seconds-max",40,0);
  await p.keyboard.press("Escape");
  await p.mouse.up();
  assert.deepEqual(await snapshot(p),originalTime,"Keep blank duration components on cancel");
  await beginDrag(p,"#handle-seconds-max",40,0);
  await p.mouse.up();
  const [h,m,s]=await Promise.all(["h","m","s"].map(part=>p.inputValue("#limit-seconds-max-"+part)));
  const width=await p.locator("#mode-plot").evaluate(el=>el.clientWidth-74-36);
  const seconds=3600*(durationExtrema[1]/durationExtrema[0])**(1.1*40/width);
  assert.equal(+h*3600 + m*60 + Number(s),Math.ceil(seconds));
});
test("Keyboard handles focus the current incomplete draft and Escape restores the applied band",async t=>{
  const p=await start(t);
  await open(p);
  await edit(p,"lumens","min",{min:"150"});
  const before=await snapshot(p);
  for (const [type,field] of [["max","max"],["approx","target"]]) {
    await p.selectOption("#limit-lumens",type);
    await p.press("#handle-lumens-min","Enter");
    assert.equal(await p.getAttribute(":focus","id"),"limit-lumens-"+field);
    assert.equal(await p.inputValue("#limit-lumens-"+field),"");
    await p.keyboard.press("Escape");
    assert.ok(await p.isVisible("#performance"));
    assert.deepEqual(await snapshot(p),before);
  }
});
test("Inherited selector values apply on Tab and Enter, keeping unrounded converted limits",async t=>{
  const p=await start(t);
  await open(p);
  await battery(p,"16340 ARB-L16-700P");
  await edit(p,"lumens","between",{min:"100",max:"200"});
  const original=await shade(p);
  assert.deepEqual(await identities(p),["pd25/med"]);
  await p.focus("#limit-lumens");
  await p.selectOption("#limit-lumens","min");
  await p.keyboard.press("Tab");
  assert.equal(await p.getAttribute(":focus","id"),"limit-lumens-min");
  assert.deepEqual(await identities(p),pd25.slice(0,3));
  assert.notEqual(await shade(p),original);
  assert.equal(await p.locator("#handle-lumens-max").count(),0);
  await edit(p,"lumens","between",{min:"100",max:"200"});
  await p.selectOption("#limit-lumens","max");
  await p.press("#limit-lumens","Enter");
  assert.deepEqual(await identities(p),pd25.slice(2));
  assert.equal(await p.locator("#handle-lumens-min").count(),0);
  assert.notEqual(await shade(p),original);
  await p.selectOption("#limit-lumens","off");
  await edit(p,"throwMetres","between",{min:"107",max:"164"});
  await p.click("#performance-close");
  await p.click("[data-unit=in]");
  await p.click("#performance-open");
  await p.focus("#limit-throwMetres");
  await p.selectOption("#limit-throwMetres","min");
  await p.keyboard.press("Tab");
  assert.equal(await p.inputValue("#limit-throwMetres-min"),"351.049869");
  assert.deepEqual(await identities(p),pd25.slice(0,3));
});
test("Inspect configuration controls stay inert throughout a drag and regain focus on cancellation",async t=>{
  const p=await start(t);
  await p.click("#measure-e05 .inspect-light");
  await showFiltersAndPlot(p);
  await edit(p,"lumens","min",{min:"150"});
  const ids=["inspect-light","inspect-profile"];
  const locked=()=>p.evaluate(ids=>ids.map(id=>!!document.getElementById(id).closest("[inert]")),ids);
  await beginDrag(p,"#handle-lumens-min",0,-10);
  assert.deepEqual(await locked(),[true,true]);
  for (const id of ids) assert.equal(await p.locator("#"+id).evaluate(el=>{el.focus();return document.activeElement===el;}),false);
  await p.keyboard.press("Escape");
  await p.mouse.up();
  assert.deepEqual(await locked(),[false,false]);
  for (const id of ids) {
    await p.focus("#"+id);
    assert.equal(await p.getAttribute(":focus","id"),id);
  }
  assert.equal(await p.inputValue("#limit-lumens-min"),"150");
  await p.selectOption("#inspect-profile","cool-nimh");
  assert.equal(await p.inputValue("#inspect-profile"),"cool-nimh");
});
test("Tick-free viewport disables the handle and empty domains retain exact qualification",async t=>{
  const p=await start(t);
  const id=await addLight(p,"Tickless",[{label:"A",lumens:"1",hours:"1"},{label:"B",lumens:"1.000001",hours:"2"}]);
  const empty=await addLight(p,"No runtime",[{label:"C",lumens:"1"}]);
  await p.click("#measure-"+id+" .inspect-light");
  await showFiltersAndPlot(p);
  await edit(p,"lumens","approx",{target:"1",tolerance:"0.00005"});
  for (let i=0;i<3;i++) await p.click("#chart-in");
  for (let i=0;i<7;i++) await p.click("#chart-down");
  assert.ok(await p.isDisabled("#handle-lumens-max"));
  assert.match(await p.innerText("#cutoff-gutter"),/no legal tick/);
  await p.selectOption("#inspect-light",empty);
  assert.equal(await p.locator("#cutoff-gutter button").count(),0);
  assert.match(await p.innerText(".mode-line:has(:checked)"),/Meets limits/);
  await edit(p,"seconds","min",{"min-s":"1"});
  assert.match(await p.innerText(".mode-line:has(:checked)"),/Outside limits · Rated runtime/);
});
for (const fallback of [true,false]) test("Explore offline matrix · "+(fallback?"fallback":"WebGL"),async t=>{
  const owner=fallback?browser:await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  if (!fallback) t.after(()=>owner.close());
  const p=await start(t,owner);
  for (const theme of ["light","dark"]) {
    await p.selectOption("#appearance",theme);
    await p.tap("#performance-open");
    await p.tap("[data-analysis=explore]");
    await showFiltersAndPlot(p);
    await edit(p,"lumens","between",{min:"5",max:"800"});
    await edit(p,"seconds","min",{"min-h":"1"});
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(p, width, height);
      if (width<=390) assert.ok((await p.locator("#explore-profile-e05").boundingBox()).width>250);
      const group=p.locator(".explore-line[data-light=a3][data-mode=med]");
      assert.ok(await group.locator(".stage-row").evaluateAll(rows=>rows.length===2 && rows.every(row=>{
        const [output,duration]=Array.from(row.querySelectorAll(".stage-value .reading"),n=>n.getBoundingClientRect());
        return output.right<=duration.left && Math.abs(output.y-duration.y)<1 && duration.right<=innerWidth;
      })),theme+" paired readings "+width);
      const check=group.locator("input");
      assert.match(await check.getAttribute("aria-label"),/Medium · Stage 2 of 2 · automatic/);
      await check.focus();
      await p.keyboard.press("Tab");
      assert.equal(await p.getAttribute(":focus","id"),"details-a3-med");
      await p.tap("#hide-misses");
      await p.locator("#handle-lumens-min").press("Enter");
      assert.equal(await p.getAttribute(":focus","id"),"limit-lumens-min");
      await p.press("#limit-lumens-min","Enter");
      await p.tap("#pick-pd25-high");
      assert.ok(await p.isChecked("#pick-pd25-high"));
      await p.press("#pick-pd25-high","Space");
      assert.ok(!await p.isChecked("#pick-pd25-high"));
      assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth &&
        ["performance","performance-body","mode-chart","explore-view","explore-results"].every(id=>{
          const el=document.getElementById(id);
          return el.scrollWidth<=el.clientWidth+1;
        })),theme+" "+width);
      if (captures) for (const id of ["explore-profiles","mode-plot","explore-results"]) {
        await p.locator("#"+id).evaluate(el=>el.scrollIntoView({block:"start"}));
        await p.screenshot({path:resolve(captures,"explore-"+id+"-"+theme+"-"+width+"-"+fallback+".png")});
      }
    }
    await p.click("#clear-filters");
    await p.tap("#performance-close");
  }
});
test("Table is the default. Layouts retain sorted choices, exact limits, expanded details and zoom",async t=>{
  const p=await start(t);
  await resize(p, 1320, 900);
  await p.click("#performance-open");
  const layout=name=>p.click("[data-layout-choice="+name+"]");
  assert.equal(await p.getAttribute("#performance","data-layout"),"table");
  assert.ok(await p.isHidden("#mode-chart"));
  assert.ok(await p.isVisible(".inspect-rows"));
  await view(p,"explore");
  assert.ok(await p.isHidden("#library-filters"));
  await p.click("#filter-toggle");
  await edit(p,"lumens","min",{min:"300"});
  await edit(p,"seconds","min",{"min-h":"2"});
  await p.click("#filter-toggle");
  await p.click("#order-seconds");
  await p.click("#order-seconds");
  const expected=await identities(p);
  // The old count included Manker Medium and High by pairing 300+ lm with their whole-mode totals.
  // Neither holds 300 lm for two hours. Keep the complete remaining set under test.
  assert.deepEqual([...expected].sort(),["ace/high","pd35r/high","pd35r/med","pd35r/turbo",
    "pd36r/high","pd36r/med","pd36r/turbo","pd40r/turbo","pd40r/wysoki","pd40r/średni"]);
  assert.deepEqual(expected.slice(0,2),["pd40r/średni","pd36r/med"]);
  await p.check("#pick-pd36r-med");
  await p.check("#pick-pd40r-średni");
  const last=await p.locator(".explore-line").last().boundingBox();
  assert.ok(last.y+last.height<=(await p.locator("#performance-footer").boundingBox()).y);
  await p.click("#result-columns summary");
  await p.locator("#result-columns label").filter({hasText:"Battery"}).locator("input").check();
  await p.click("#result-columns summary");
  assert.ok(await p.isVisible("#order-battery"));
  await p.press("#details-pd36r-med","Enter");
  assert.ok(await p.isVisible(".explore-line[data-light=pd36r][data-mode=med] .row-actions"));
  await layout("split");
  const plot=p.locator("#mode-plot"), divider=p.locator("#plot-divider");
  const height=async()=>(await plot.boundingBox()).height;
  const original=await height();
  await divider.press("ArrowDown");
  assert.ok(await height()>original);
  const bounds=await divider.boundingBox();
  await p.mouse.move(bounds.x+60,bounds.y+bounds.height/2);
  await p.mouse.down();
  await p.mouse.move(bounds.x+60,bounds.y+70);
  assert.ok(await height()>original+90);
  await p.keyboard.press("Escape");
  await p.mouse.up();
  assert.ok(await p.isVisible("#performance"));
  assert.ok(await height()<original+90);
  await divider.press("ArrowUp");
  assert.equal(await height(),original);
  await p.click("#chart-in");
  const frame=await p.innerText("#chart-summary");
  assert.match(frame,/2×/);
  await layout("chart");
  assert.ok(await height()>original);
  assert.ok(await p.isHidden("#explore-results"));
  assert.ok(await p.isHidden("#plot-divider"));
  assert.equal(await p.innerText("#chart-summary"),frame);
  await p.click('#chart-legend [data-series=pd36r]');
  assert.equal(await p.getAttribute('#chart-legend [data-series=pd36r]',"aria-pressed"),"true");
  await layout("table");
  assert.deepEqual(await identities(p),expected);
  assert.equal(await p.getAttribute("#details-pd36r-med","aria-expanded"),"true");
  assert.ok(await p.isVisible("#order-battery"));
  assert.ok(await p.isChecked("#pick-pd36r-med"));
  assert.equal(await p.inputValue("#limit-lumens-min"),"300");
  await layout("split");
  assert.equal(await p.innerText("#chart-summary"),frame);
  await p.click("#explore-transfer");
  assert.deepEqual(await pair(p),["pd36r","med","pd40r","średni"]);
  assert.match(await p.innerText("#comparison-tradeoff"),/45 minutes longer.*40 m farther/);
  await layout("table");
  await p.click("#swap-modes");
  assert.deepEqual(await pair(p),["pd40r","średni","pd36r","med"]);
  assert.match(await p.innerText("[data-metric=seconds]"),/−0 h 45 m/);
  await layout("chart");
  assert.ok(await p.isHidden("#rating-results"));
  await p.click("#show-controls");
  assert.ok(await p.isVisible("#left-mode"));
  await view(p,"explore");
  await layout("table");
  await p.locator("#pending-pair button").first().click();
  assert.ok(!await p.isChecked("#pick-pd36r-med"));
  assert.ok(await p.isChecked("#pick-pd40r-średni"));
  await p.reload();
  await p.click("#performance-open");
  assert.equal(await p.getAttribute("#performance","data-layout"),"table");
});
test("Phone and desktop layouts keep controls, sorting and chart reachable on touch",async t=>{
  const p=await start(t);
  await p.click("#performance-open");
  await view(p,"explore");
  for (const [width,height] of [[1440,900],[1024,768],[844,390],[390,844],[320,568]]) {
    await resize(p, width, height);
    for (const name of ["table","split","chart"]) {
      await p.tap("[data-layout-choice="+name+"]");
      assert.equal(await p.getAttribute("#performance","data-layout"),name);
      assert.equal(await p.isVisible("#mode-plot"),name!=="table");
      assert.equal(await p.isVisible("#explore-results"),name!=="chart");
      assert.equal(await p.isVisible("#plot-divider"),name==="split");
      assert.ok(await p.evaluate(()=>["performance","performance-body","explore-view","result-list"].every(id=>{
        const el=document.getElementById(id);
        return el.scrollWidth<=el.clientWidth+1;
      })),width+" "+name);
      if (captures) await p.screenshot({path:resolve(captures,"layout-"+name+"-"+width+".png")});
    }
  }
});
test("Compare automatically picks the brightest qualifying modes, restores manual choices and handles no matches",async t=>{
  const p=await start(t);
  await p.click("#performance-open");
  await view(p,"compare");
  await p.selectOption("#left-light","pd25");
  await p.selectOption("#right-light","ace");
  for (const side of ["left","right"]) await p.selectOption("#"+side+"-mode","med");
  await p.click("#filter-toggle");
  await edit(p,"seconds","min",{"min-h":"8"});
  assert.deepEqual(await pair(p),["pd25","low","ace","med"]);
  assert.ok(await p.isChecked("#auto-match"));
  assert.match(await p.textContent("#left-mode option:checked"),/Low · 30 lm · 16 h/);
  assert.match(await p.textContent("#right-mode option:checked"),/100 lm · 8 h 35 min/);
  await edit(p,"lumens","min",{min:"100"});
  assert.deepEqual(await pair(p),["pd25","","ace","med"]);
  assert.equal(await p.innerText("#left-qualification"),"No qualifying mode");
  assert.match(await p.innerText("#comparison-tradeoff"),/PD25R.*No qualifying mode/);
  assert.equal(await p.getAttribute("#right-qualification","data-state"),"pass");
  await p.uncheck("#auto-match");
  assert.deepEqual(await pair(p),["pd25","med","ace","med"]);
  assert.equal(await p.getAttribute("#left-qualification","data-state"),"fail");
  await edit(p,"seconds","min",{"min-h":"9"});
  assert.deepEqual(await pair(p),["pd25","med","ace","med"]);
  await p.check("#auto-match");
  assert.deepEqual(await pair(p),["pd25","","ace",""]);
  await p.click("#active-limits button[aria-label^=Remove][aria-label*=Output]");
  assert.deepEqual(await pair(p),["pd25","low","ace","low"]);
  await p.click("#active-limits button");
  assert.deepEqual(await pair(p),["pd25","med","ace","med"]);
});
test("Auto-match ranks eligible steady modes by output then runtime and respects manual transfers",async t=>{
  const p=await start(t);
  const id=await addLight(p,"Rank",[{label:"High",lumens:"400",hours:"1"},
    {label:"First",lumens:"100",hours:"8"},{label:"Longer",lumens:"100",hours:"9"},
    {label:"Unknown",hours:"20"},{label:"Unrated",lumens:"600"}]);
  await p.click("#performance-open");
  await view(p,"compare");
  await p.selectOption("#left-light",id);
  await p.selectOption("#right-light","ace");
  await p.click("#filter-toggle");
  await edit(p,"seconds","min",{"min-h":"8"});
  assert.deepEqual(await pair(p),[id,"3","ace","med"]);
  await view(p,"inspect");
  await p.selectOption("#inspect-light","pd25");
  await p.check("#inspect-setting-high");
  await edit(p,"seconds","min",{"min-h":"10"});
  await p.click("#send-left");
  assert.deepEqual(await pair(p),["pd25","high","ace","low"]);
  assert.equal(await p.getAttribute("#left-qualification","data-state"),"fail");
  await p.selectOption("#left-light",id);
  assert.deepEqual(await pair(p),[id,"","ace","low"]);
  await edit(p,"seconds","between",{"min-h":"8","max-h":"8"});
  assert.deepEqual(await pair(p),[id,"2","ace",""]);
});
test("Auto-match chooses the nearest qualifying output and enforces runtime before ranking",async t=>{
  const p=await start(t);
  await p.click("#performance-open");
  await view(p,"compare");
  await p.selectOption("#left-light","pd25");
  await p.selectOption("#right-light","ace");
  await p.click("#filter-toggle");
  await edit(p,"lumens","min",{min:"125"});
  assert.deepEqual(await pair(p),["pd25","med","ace","high"]);
  assert.match(await p.innerText("#match-hint"),/lowest output/i);
  assert.match(await p.innerText("#left-pane .match-result"),/Closest output/);
  await edit(p,"lumens","min",{min:"150"});
  assert.deepEqual(await pair(p),["pd25","med","ace","high"]);
  await edit(p,"lumens","min",{min:"150.000001"});
  assert.deepEqual(await pair(p),["pd25","high","ace","high"]);
  await edit(p,"lumens","max",{max:"125"});
  assert.deepEqual(await pair(p),["pd25","low","ace","med"]);
  await edit(p,"lumens","approx",{target:"200",tolerance:"80"});
  assert.deepEqual(await pair(p),["pd25","med","ace","high"]);
  await edit(p,"lumens","min",{min:"125"});
  await edit(p,"seconds","min",{"min-h":"2","min-m":"30"});
  assert.deepEqual(await pair(p),["pd25","med","ace",""]);
  await edit(p,"lumens","off",{});
  assert.deepEqual(await pair(p),["pd25","med","ace","med"]);
  assert.match(await p.innerText("#match-hint"),/brightest/);
});
