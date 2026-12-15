const {test,before,after}=require("node:test");
const assert=require("node:assert/strict");
const {chromium}=require("@playwright/test");
const {checkedPage, resize}=require("./browser-page.cjs");
const {addLight}=require("./performance-fixtures.cjs");
const {resolve}=require("node:path");
const {pathToFileURL}=require("node:url");
const url=pathToFileURL(require("./page-path.cjs")).href;
const captures=process.env.ASTRA_CAPTURES;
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
const point=(p,id,mode)=>p.locator('.plot-point[data-light="'+id+'"][data-mode="'+mode+'"]');
const summary=p=>p.innerText("#chart-summary");
const modes=p=>Promise.all(["left","right"].map(side=>p.inputValue("#"+side+"-mode")));
async function pair(p,left="pd25",right="ace") {
  await p.click("[data-analysis=compare]");
  await p.selectOption("#left-light",left);
  await p.selectOption("#right-light",right);
}
async function position(locator) {
  return locator.evaluate(g=>{
    const grid=g.ownerSVGElement.querySelectorAll("line");
    const xs=Array.from(grid,l=>l.x1.baseVal.value), ys=Array.from(grid,l=>l.y1.baseVal.value);
    const {e,f}=g.transform.baseVal[0].matrix;
    return [(e-Math.min(...xs))/(Math.max(...xs)-Math.min(...xs)),(Math.max(...ys)-f)/(Math.max(...ys)-Math.min(...ys))];
  });
}
function near(actual,expected) {
  assert.ok(Math.abs(actual-expected)<1e-5,actual+" ≠ "+expected);
}
test("PD25R · log and linear geometry, single selection anchor, independent views, fit and recovery",async t=>{
  const p=await start(t);
  await p.click("#measure-pd25 .inspect-light");
  await p.click("[data-layout-choice=split]");
  const turbo=point(p,"pd25","turbo"), med=point(p,"pd25","med");
  const fitted=await position(turbo);
  near(fitted[0],.05/1.1);
  near(fitted[1],1.05/1.1);
  const [x,y]=await position(med);
  near(x,(Math.log(10200/2640)/Math.log(252000/2640)+.05)/1.1);
  near(y,(Math.log(150/5)/Math.log(800/5)+.05)/1.1);
  await p.click("#chart-in");
  assert.deepEqual(await position(turbo),fitted);
  await p.selectOption("#chart-x","linear");
  near((await position(med))[0],10200/(252000+.05*(252000-2640)));
  near((await position(med))[1],y);
  await p.selectOption("#chart-y","linear");
  near((await position(med))[1],150/(800+.05*795));
  for (let i=0;i<4;i++) await p.click("#chart-in");
  assert.ok(await p.isDisabled("#chart-in"));
  await p.click("#chart-right");
  assert.match(await summary(p),/All points outside zoom.*Reset zoom/);
  assert.ok(await p.isChecked("#inspect-setting-turbo"));
  assert.ok(await p.locator("#mode-plot line").count()>=4);
  assert.ok(await p.locator("#mode-plot text").filter({hasText:"Rated runtime (h)"}).isVisible());
  await p.click("#chart-left");
  assert.ok(await turbo.isVisible());
  await p.click("#chart-down");
  assert.equal(await turbo.count(),0);
  await p.click("#chart-up");
  assert.ok(await turbo.isVisible());
  await p.click("#chart-right");
  await p.click("#performance-close");
  await p.click("#performance-open");
  await p.click("[data-layout-choice=split]");
  assert.match(await summary(p),/16×/);
  await pair(p);
  assert.equal(await p.inputValue("#chart-x"),"log");
  const low=point(p,"pd25","low");
  const before=await position(low);
  await p.click("#chart-in");
  const after=await position(low);
  for (const i of [0,1]) near(after[i],2*before[i]-.5);
  await p.click("[data-analysis=inspect]");
  assert.match(await summary(p),/16×/);
  await p.click("#chart-reset");
  assert.equal(await p.locator(".plot-point").count(),5);
  await p.click("#chart-in");
  await p.selectOption("#inspect-light","e05");
  assert.match(await summary(p),/^1×/);
  await p.click("#chart-in");
  await p.selectOption("#inspect-profile","cool-nimh");
  assert.match(await summary(p),/^1×/);
  // The agreed first interval is plottable. Only the disputed tail lacks a time.
  assert.equal(await point(p,"e05","medium").count(),1);
  assert.equal(await point(p,"e05","medium:2").count(),0);
  assert.match(await p.innerText('[data-observation="medium:2"]'),/Missing runtime/);
  assert.match(await p.textContent('.mode-line[data-mode=medium]'),/3 h 03 min.*3 h 08 min/);
  assert.equal(await p.locator(".stage-link").count(),2);
});
test("Stage geometry and noninteractive links across Inspect, Compare and Explore",async t=>{
  const p=await start(t);
  await p.click("#measure-a3 .inspect-light");
  await p.click("[data-layout-choice=split]");
  const tail=point(p,"a3","med:2"), links=p.locator(".stage-link[data-series=a3]");
  const [x,y]=await position(tail);
  near(x,(Math.log(90)/Math.log(3360)+.05)/1.1);
  near(y,(Math.log(80/.5)/Math.log(650/.5)+.05)/1.1);
  assert.deepEqual(await links.evaluateAll(ns=>ns.map(n=>[n.dataset.from,n.dataset.to,n.getAttribute("aria-hidden"),n.getAttribute("pointer-events")])),
    [["med","med:2","true","none"],["high","high:2","true","none"]]);
  const path=await links.first().getAttribute("d");
  await tail.focus();
  await resize(p, 1024, 768);
  await p.waitForFunction(old=>document.querySelector(".stage-link").getAttribute("d")!==old,path);
  assert.equal(await p.getAttribute(":focus","data-mode"),"med:2");
  await tail.press("Enter");
  const choice=p.locator("#chart-detail button").filter({hasText:"Medium · Stage 2"});
  await choice.tap();
  assert.match(await p.innerText("#chart-detail"),/Whole-mode rated time · 1 h 31 min/);
  await p.locator("#chart-detail button").filter({hasText:"Select in Inspect"}).tap();
  assert.equal(await tail.getAttribute("aria-pressed"),"true");
  await p.click("#send-left");
  await p.selectOption("#right-light","a3");
  assert.equal(await links.count(),2);
  assert.deepEqual(await modes(p),["med:2","high"]);
  await p.click("#chart-in");
  assert.equal(await links.count(),0);
  await p.click("#chart-right");
  assert.equal(await links.count(),0);
  await p.click("#chart-reset");
  assert.equal(await links.count(),2);
  await p.click("[data-analysis=explore]");
  await p.click("#filter-toggle");
  await p.selectOption("#limit-lumens","min");
  await p.fill("#limit-lumens-min","100");
  await p.press("#limit-lumens-min","Enter");
  assert.equal(await links.first().getAttribute("opacity"),"0.16");
  await p.check("#hide-misses");
  assert.equal(await links.count(),0);
  await p.uncheck("#hide-misses");
  await tail.press("Enter");
  await choice.tap();
  await p.locator("#chart-detail button").filter({hasText:"Select in Left"}).tap();
  assert.equal(await p.inputValue("#left-mode"),"med:2");
  assert.match(await p.innerText("#left-qualification"),/Outside limits · Output/);
});
test("Reduction attribution follows each selection across the table, panes, points and reopen",async t=>{
  const p=await start(t);
  await p.click("#measure-pd35r .inspect-light");
  const high=p.locator(".mode-line[data-mode=high]");
  assert.equal(await high.locator(".reduction").innerText(),"Reduction observed");
  assert.equal(await high.locator("a").last().getAttribute("href"),"https://1lumen.com/review/fenix-pd35r/");
  assert.match(await p.textContent(".mode-line[data-mode=turbo]"),/Manual · protection warning/);
  assert.equal(await p.locator(".mode-line[data-mode=med] .reduction").count(),0);
  await p.click("#inspect-setting-high");
  await p.click("#send-left");
  await p.click("[data-layout-choice=split]");
  for(const [mode,marker,source] of [["high","Reduction observed","1Lumen · PD35R review"],["med","",""],["turbo","Output reduces","Manual · protection warning"]]){
    await p.selectOption("#left-mode",mode);
    await point(p,"pd35r",mode).focus();
    for(const root of ["#left-pane","#chart-detail"]){
      assert.deepEqual(await p.locator(root+" .reduction").allTextContents(),marker?[marker]:[]);
      if(source) assert.ok((await p.textContent(root)).includes(source));
    }
  }
  await p.click("#performance-close");
  await p.click("#performance-open");
  assert.equal(await p.innerText("#left-pane .reduction"),"Output reduces");
  await p.click("[data-analysis=explore]");
  assert.equal(await p.locator(".explore-line .reduction").count(),10);
  await p.click("#details-e12-high");
  const e12=p.locator(".explore-line[data-light=e12][data-mode=high]");
  assert.equal(await e12.locator(".reduction").innerText(),"Output declines");
  assert.match(await e12.textContent(),/Manual · p. 2 alkaline runtime graph/);
});
test("Keyboard scale switches retain selector focus and Tab order",async t=>{
  const p=await start(t);
  await p.click("#measure-pd25 .inspect-light");
  await p.click("[data-layout-choice=split]");
  await p.focus("#chart-x");
  for (const [axis,next] of [["x","y"],["y","in"]]) {
    await p.keyboard.press("l");
    assert.equal(await p.inputValue("#chart-"+axis),"linear");
    assert.equal(await p.evaluate(()=>document.activeElement.id),"chart-"+axis);
    await p.keyboard.press("Tab");
    assert.equal(await p.getAttribute(":focus","id"),"chart-"+next);
  }
});
test("Close fractional and large outputs keep distinct unclipped ticks on each scale through 16×",async t=>{
  const p=await start(t);
  for (const [a,b] of [["1.000001","1.000002"],["1000000000","1000001000"]]) {
    const id=await addLight(p,"Tick "+a,[{label:"One",lumens:a,hours:"1"},{label:"Two",lumens:b,hours:"2"}]);
    await p.click("#measure-"+id+" .inspect-light");
    await p.click("[data-layout-choice=split]");
    for (const width of [320,1440]) {
      await resize(p, width, width===320?568:900);
      for (const scale of ["log","linear"]) {
        await p.selectOption("#chart-y",scale);
        await p.click("#chart-reset");
        for (let zoom=1;zoom<=16;zoom*=2) {
          if (zoom>1) await p.click("#chart-in");
          const labels=await p.locator("#mode-plot").evaluate(svg=>{
            const box=svg.getBoundingClientRect();
            return Array.from(svg.querySelectorAll('text[text-anchor="end"]'),text=>{
              const rect=text.getBoundingClientRect();
              return {label:text.textContent,inside:rect.left>=box.left && rect.right<=box.right &&
                rect.top>=box.top && rect.bottom<=box.bottom};
            });
          });
          assert.ok(labels.length>=3);
          assert.equal(new Set(labels.map(t=>t.label)).size,labels.length,JSON.stringify({a,scale,zoom,labels}));
          assert.ok(labels.every(t=>t.inside),JSON.stringify(labels));
          assert.match(await p.textContent("#chart-offsets"),/Lumens = .+ \+ tick × /);
          if (captures && zoom===16 && width===320) {
            await p.locator("#mode-plot").evaluate(el=>el.scrollIntoView({block:"center"}));
            await p.screenshot({path:resolve(captures,"ticks-"+a+"-"+scale+".png")});
          }
        }
      }
    }
    await p.click("#performance-close");
  }
});
test("Shared and unique Compare hits, pinned weight, keyboard details, Escape and opposite pane isolation",async t=>{
  const p=await start(t);
  await p.click("#performance-open");
  await p.click("[data-layout-choice=split]");
  await pair(p);
  const med=point(p,"pd25","med");
  await med.focus();
  assert.match(await p.innerText("#chart-detail"),/2 h 50 m 0 s.*Loaded weight 78 g/s);
  await p.keyboard.press("Enter");
  assert.equal(await p.locator("#chart-detail button").first().innerText(),"Select in Left");
  assert.equal(await p.locator("#chart-detail button").count(),2);
  await p.keyboard.press("Escape");
  assert.ok(await p.isVisible("#performance"));
  assert.equal(await p.innerText("#chart-detail"),"");
  await p.keyboard.press("Space");
  await p.keyboard.press("Enter");
  assert.deepEqual(await modes(p),["med","turbo"]);
  await p.selectOption("#right-light","pd25");
  assert.equal(await p.locator(".plot-point").count(),5);
  assert.match(await p.innerText("#chart-legend"),/Left \+ Right/);
  await point(p,"pd25","low").tap();
  await p.getByRole("button",{name:"Select in Right"}).tap();
  assert.deepEqual(await modes(p),["med","low"]);
  assert.equal(await med.textContent(),"L");
  assert.equal(await point(p,"pd25","low").textContent(),"R");
  await med.tap();
  await p.getByRole("button",{name:"Select in Right"}).tap();
  const fit=await position(med);
  await p.click("#chart-in");
  assert.deepEqual(await position(med),fit);
  assert.equal(await med.textContent(),"L+R");
});
test("Projected singleton extremes, duplicate hits in catalog and source order and empty domain",async t=>{
  const p=await start(t);
  const a=await addLight(p,"One",[{label:"Top",lumens:"9007199254740990.999999",hours:"2"},
    {label:"Second",lumens:"9007199254740991",hours:"2"}]);
  const b=await addLight(p,"Two",[{label:"Only",lumens:"9007199254740991",hours:"2"}]);
  const c=await addLight(p,"Three",[{label:"Unknown",lumens:"2"}]);
  await p.click("#performance-open");
  await p.click("[data-layout-choice=split]");
  await pair(p,b,a);
  const only=point(p,b,1);
  for (const axis of ["x","y"]) {
    for (const coordinate of await position(only)) near(coordinate,.5);
    await p.selectOption("#chart-"+axis,"linear");
  }
  for (const coordinate of await position(only)) near(coordinate,.5);
  await only.press("Enter");
  const options=p.getByRole("group",{name:"Choose a mode"}).locator("button");
  assert.deepEqual((await options.allInnerTexts()).slice(0,3).map(s=>s.match(/Top|Second|Only/)[0]),["Top","Second","Only"]);
  await options.first().press("Enter");
  await p.keyboard.press("Enter");
  assert.deepEqual(await modes(p),["1","1"]);
  await only.tap();
  await options.nth(1).tap();
  await p.getByRole("button",{name:"Select in Right"}).tap();
  assert.deepEqual(await modes(p),["1","2"]);
  await p.selectOption("#left-light",c);
  await p.selectOption("#right-light",c);
  assert.match(await summary(p),/No settings/);
  assert.equal(await p.locator(".chart-nav :enabled").count(),0);
  assert.equal(await p.locator(".plot-point").count(),0);
  assert.match(await p.innerText("#left-pane"),/Missing runtime/);
});
for (const fallback of [true,false]) test("Chart offline resize, touch and keyboard matrix · "+(fallback?"fallback":"WebGL"),async t=>{
  const owner=fallback?browser:await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  if (!fallback) t.after(()=>owner.close());
  const p=await start(t,owner);
  for (const theme of ["light","dark"]) {
    await p.selectOption("#appearance",theme);
    await p.tap("#measure-pd25 .inspect-light");
    await p.click("[data-layout-choice=split]");
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(p, width, height);
      for (const view of ["inspect","compare"]) {
        if (view==="compare") await pair(p);
        else await p.tap("[data-analysis=inspect]");
        const hit=point(p,"pd25","eco");
        await hit.scrollIntoViewIfNeeded();
        await p.locator("#mode-plot").evaluate(el=>el.scrollIntoView({block:"center"}));
        const box=await hit.boundingBox();
        assert.ok(box.width>=44 && box.height>=44);
        assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth &&
          ["performance","performance-body","mode-chart"].every(id=>{
            const el=document.getElementById(id);
            return el.scrollWidth<=el.clientWidth+1;
          })),view+" "+width);
        if (captures) await p.screenshot({path:resolve(captures,"chart-"+view+"-"+theme+"-"+width+"-"+fallback+".png")});
        if (view==="inspect") await hit.tap();
        else await hit.press("Enter");
        assert.match(await p.innerText("#chart-detail"),/Eco.*Loaded weight 78 g/s);
        if (view==="inspect") {
          await p.getByRole("button",{name:"Select in Inspect"}).tap();
          assert.ok(await p.isChecked("#inspect-setting-eco"));
          await p.tap("#inspect-setting-turbo");
        } else {
          await p.keyboard.press("Enter");
          assert.deepEqual(await modes(p),["eco","turbo"]);
          await p.selectOption("#left-mode","turbo");
        }
      }
    }
    await p.tap("#performance-close");
  }
});
