const {test} = require("node:test");
const assert = require("node:assert/strict");
const {chromium} = require("@playwright/test");
const {checkedPage, collapsePanel, emulate, resize} = require("./browser-page.cjs");
const {pathToFileURL} = require("node:url");
const {join} = require("node:path");
const {readFileSync,writeFileSync,mkdtempSync,rmSync} = require("node:fs");
const {tmpdir} = require("node:os");

async function open(t,{fallback=false,equal=false}={}) {
  let file = require("./page-path.cjs");
  if (equal) {
    // The catalog has no equal-diameter pair with different lengths.
    const dir = mkdtempSync(join(tmpdir(),"overlay-"));
    t.after(() => rmSync(dir,{recursive:true,force:true}));
    const html = readFileSync(file,"utf8").replace('"length":57.5,"head":15.6,"body":15.6',
      '"length":57.5,"head":14.5,"body":14.5');
    file = join(dir,"equal.html");
    writeFileSync(file,html);
  }
  const browser = await chromium.launch({channel:"chrome",args:[fallback?"--disable-webgl":"--enable-unsafe-swiftshader"]});
  t.after(() => browser.close());
  const page = await checkedPage(browser,{viewport:{width:1280,height:900},hasTouch:true,reducedMotion:"reduce"});
  page.setDefaultTimeout(6000);
  await page.addInitScript(() => {
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe",({detail}) => {
      if (detail.isScene) detail.onBeforeRender = (renderer,scene,camera) => {
        if (!renderer.domElement.classList.contains("overlay-candidate")) return;
        const group = scene.children.find(child => child.isGroup && child.visible);
        if (!group) return;
        const world = group.getWorldPosition(group.position.clone());
        const origin = world.project(camera);
        const {clientWidth:w,clientHeight:h} = renderer.domElement;
        window[scene.overrideMaterial?"referenceOrigin":"candidateOrigin"] =
          {x:(1+origin.x)*w/2,y:(1-origin.y)*h/2,ppm:w/(camera.right-camera.left),
            normal:camera.getWorldDirection(camera.position.clone()).toArray()};
      };
    });
  });
  await page.goto(pathToFileURL(file).href);
  await page.click('[data-mode="overlay"]');
  return page;
}
const close = (actual,expected) => assert.ok(Math.abs(actual-expected)<1,actual+" expected "+expected);
const scale = page => page.evaluate(() => candidateOrigin.ppm);

test("Free rotate keeps a common camera, real alignment and scale through the full orbit",async t=>{
  const p = await open(t);
  await p.selectOption("#pair-reference","pd40r"); // Plan table: selector swap
  await p.selectOption("#pair-comparison","e12"); // Plan table: selector swap
  const before = await p.innerText(".overlay-diffs");
  const choose = view => p.click(".overlay-views [data-value="+view+"]");
  await choose("free");
  assert.equal(await p.innerText(".overlay-diffs"),before);
  assert.ok(await p.isDisabled(".overlay-check input"));
  assert.ok(await p.isDisabled(".overlay-controls .actual-size"));
  assert.ok(await p.isHidden(".overlay-callouts"));
  assert.ok(await p.isHidden(".overlay-scale"));
  assert.equal(await p.locator(".overlay-markings *").count(),0);
  const frame = ()=>p.evaluate(()=>[candidateOrigin,referenceOrigin]);
  const rect = await p.locator(".overlay-stage").boundingBox();
  const drag = async (dx,dy) => {
    await p.mouse.move(rect.x+70,rect.y+rect.height/2);
    await p.mouse.down();
    await p.mouse.move(rect.x+70+dx,rect.y+rect.height/2+dy,{steps:5});
    await p.mouse.up();
  };
  for (const kind of ["aligned","split","side-by-side"]) {
    await p.selectOption(".overlay-layout-select",kind);
    const ppm = await scale(p);
    await p.click(".overlay-align [data-value=tail]");
    const [start] = await frame();
    await drag(350,30);
    const [a,b] = await frame();
    assert.ok(Math.abs(start.normal[2]-a.normal[2])>.5);
    assert.deepEqual(a.normal,b.normal);
    close(a.y,b.y);
    if (kind==="side-by-side") assert.ok(a.x-b.x>33.2*ppm);
    else close(a.x,b.x);
    assert.equal(a.ppm,ppm);
    assert.equal(b.ppm,ppm);
    await p.click(".overlay-align [data-value=head]");
    const [c,d] = await frame();
    const projected = ppm*Math.sqrt(1-c.normal[1]**2);
    close(c.y-81.5*projected,d.y-138*projected);
    await drag(0,230);
    const [end,ref] = await frame();
    assert.ok(Math.abs(end.normal[1])>.999);
    close(end.y,ref.y);
    assert.equal(end.ppm,ppm);
    await drag(0,-175);
    const prior = (await frame())[0].normal;
    await p.press(".overlay-candidate","ArrowRight");
    assert.notDeepEqual((await frame())[0].normal,prior);
    await p.click(".overlay-zoom [data-zoom=in]");
    close(await scale(p),1.2*ppm);
    await p.click(".overlay-zoom [data-zoom=reset]");
    close(await scale(p),ppm);
  }
  await choose("end");
  assert.ok(await p.isChecked(".overlay-check input"));
  // Horizontal SVG lines have zero bounding-box height even with a visible stroke.
  assert.equal(await p.locator(".overlay-markings [data-dimension=head] line.span").count(),2);
  assert.ok(await p.isVisible(".overlay-markings path"));
  assert.match(await p.innerText(".overlay-callouts"),/Head Ø/);
  await p.uncheck(".overlay-check input");
  await choose("free");
  await choose("side");
  assert.ok(await p.isEnabled(".overlay-controls .actual-size"));
  assert.ok(await p.isEnabled(".overlay-check input"));
  assert.ok(!await p.isChecked(".overlay-check input"));
});

test("Free rotate separates touch orbit, pinch zoom and Split divider movement",async t=>{
  const p = await open(t);
  await p.selectOption(".overlay-layout-select","split");
  await p.click(".overlay-views [data-value=free]");
  const rect = await p.locator(".overlay-stage").boundingBox();
  const client = await p.context().newCDPSession(p);
  const send = (type,...touchPoints)=>client.send("Input.dispatchTouchEvent",{type,touchPoints});
  const at = (f,id=1)=>({x:rect.x+rect.width*f,y:rect.y+rect.height/2,id});
  const normal = ()=>p.evaluate(()=>candidateOrigin.normal);
  const first = await normal();
  await send("touchStart",at(.2));
  await send("touchMove",at(.35));
  await send("touchEnd");
  const rotated = await normal();
  assert.notDeepEqual(rotated,first);
  const base = await scale(p);
  await send("touchStart",at(.3),at(.7,2));
  await send("touchMove",at(.2),at(.8,2));
  await send("touchEnd");
  assert.ok(Math.abs(await scale(p)/base-1.5)<.01);
  await send("touchStart",at(.5));
  await send("touchMove",at(.7));
  await send("touchEnd");
  assert.equal(await p.getAttribute(".overlay-divider","aria-valuenow"),"70");
  assert.deepEqual(await normal(),rotated);
});
for (const custom of [false,true]) test("Overlay geometry keeps label backings clear of controls at fitted sizes"+(custom?" for short wide custom models":""),async t => {
  const page = await open(t);
  if (custom) {
    await page.click("[data-mode=bench]");
    for (const [head,body] of [[100,5],[5,100]]) {
      await page.click("#add-light");
      for (const [id,value] of Object.entries({name:"Wide "+head,length:20,head,body}))
        await page.fill("#custom-"+id,String(value));
      await page.click("#custom-dialog [type=submit]");
    }
    await page.click("[data-mode=overlay]");
    await page.selectOption("#pair-reference",{index:10}); // Plan table: selector swap
    await page.selectOption("#pair-comparison",{index:11}); // Plan table: selector swap
  }
  for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
    await resize(page, width, height);
    for (const kind of ["aligned","split","side-by-side"]) {
      await page.selectOption(".overlay-layout-select",kind);
      for (const view of ["side","end"]) {
        await page.click('.overlay-views [data-value="'+view+'"]');
        const issues = await page.locator(".overlay-stage").evaluate(async stage => {
          await waitIdle();
          const problems = [], paper = getComputedStyle(stage.querySelector(".overlay-scale")).backgroundColor;
          const bounds = stage.getBoundingClientRect();
          const seen = [...stage.querySelectorAll(".overlay-legend span,.overlay-zoom,.overlay-hint,.overlay-scale")].map(e=>e.getBoundingClientRect());
          if (!paper || paper.includes("rgba")) problems.push("transparent scale");
          for (const rect of stage.querySelectorAll(".overlay-markings rect")) {
            const r = rect.getBoundingClientRect();
            if (getComputedStyle(rect).fill!==paper) problems.push("wrong backing");
            if (r.left<bounds.left || r.top<bounds.top || r.bottom>bounds.bottom || r.right>bounds.right) problems.push("outside");
            if (seen.some(s => r.left<s.right && r.right>s.left && r.top<s.bottom && r.bottom>s.top)) problems.push("overlap");
            seen.push(r);
          }
          if (stage.clientWidth>900 && !stage.querySelector(".overlay-markings rect")) problems.push("missing desktop labels");
          if (document.documentElement.scrollWidth>innerWidth) problems.push("document overflow");
          return problems;
        });
        assert.deepEqual(issues,[],[width,height,kind,view].join(" "));
        if (process.env.ASTRA_CAPTURES && kind!=="aligned") {
          for (const colorScheme of ["light","dark"]) {
            await emulate(page, {colorScheme});
            await page.locator(".workspace").screenshot({path:join(process.env.ASTRA_CAPTURES,
              [custom?"custom-overlay":"overlay",width,kind,view,colorScheme].join("-")+".png")});
          }
        }
      }
    }
  }
});
const geometry = page => page.evaluate(() => {
  const lines = [...document.querySelectorAll(".overlay-markings g")].map(g => {
    const span = g.querySelector(".span"), leader = g.querySelector(".leader");
    const coords = node => ["x1","y1","x2","y2"].map(attr => Number(node.getAttribute(attr)));
    return {kind:g.dataset.dimension,role:g.getAttribute("class"),span:coords(span),
      leader:leader && coords(leader),ext:[...g.querySelectorAll(".extension")].map(coords)};
  });
  const stage = document.querySelector(".overlay-stage");
  return {lines,candidate:candidateOrigin,reference:referenceOrigin,w:stage.clientWidth,h:stage.clientHeight};
});

function checkRail(frame,rail,diameter) {
  const {role,span:[left,y,right,end],leader} = rail;
  const axis = frame[role==="shared"?"candidate":role];
  const half = diameter*axis.ppm/2;
  close(left,axis.x-half);close(right,axis.x+half);close(y,end);
  close(leader[0],axis.x);close(leader[1],y);
  assert.ok(left>0 && right<frame.w && y>0 && y<frame.h);
  assert.ok(leader[2]>0 && leader[2]<frame.w && leader[3]>0 && leader[3]<frame.h);
}
for (const equal of [true,false]) test("Overlay geometry measures "+(equal?"equal":"different")+" spans at projected axes", async t => {
  const page = await open(t,{equal});
  // Ruling (Task 2 "Heights"): default panel shrinks the stage; collapse it so this geometry check runs on a full-height stage.
  await collapsePanel(page);
  await page.selectOption("#pair-comparison",equal?"a3":"e05"); // Plan table: selector swap
  const size = {a3:[57.5,14.5,14.5],aaa:[81.5,14.5,14.5],e05:[91.35,20,17]};
  for (const kind of ["aligned","split","side-by-side"]) {
    await page.selectOption(".overlay-layout-select",kind);
    const apart = kind === "side-by-side";
    const fitted = await scale(page);
    for (const align of ["tail","head"]) {
      await page.click('.overlay-align [data-value="'+align+'"]');
      for (let order=0;order<2;order++) {
        const frame = await geometry(page);
        const {candidate:a,reference:b,lines} = frame;
        const sizes = {candidate:size[await page.inputValue("#pair-comparison")],reference:size[await page.inputValue("#pair-reference")]}; // Plan table: selector swap
        close(a.ppm,fitted);close(b.ppm,fitted);
        assert.equal(Math.abs(a.x-b.x)>1,apart);
        const top = role => frame[role].y-sizes[role][0]*fitted;
        const free = role => align === "head" ? frame[role].y : top(role);
        if (align === "head") close(top("candidate"),top("reference")); else close(a.y,b.y);
        const length = lines.find(line => line.kind === "length");
        close(length.span[1],free("candidate"));close(length.span[3],free("reference"));
        for (const [i,role] of ["candidate","reference"].entries()) {
          close(length.ext[i][0],frame[role].x);close(length.ext[i][1],free(role));
        }
        for (const key of ["head","body"]) {
          const rails = lines.filter(line => line.kind === key);
          assert.equal(rails.length,equal&&!apart?1:2);
          if (rails.length===2 && !apart) assert.ok(Math.abs(rails[0].span[1]-rails[1].span[1])>=2);
          for (const rail of rails) {
            const {role,span:[,y]} = rail;
            const id = role==="shared"?"candidate":role;
            checkRail(frame,rail,sizes[id][key==="head"?1:2]);
            const outer = key==="head"?Math.min(top("candidate"),top("reference")):Math.max(a.y,b.y);
            if (!apart) assert.ok(key==="head"?y<outer:y>outer);
            if (equal && !apart) close(Math.abs(y-outer),15);
          }
        }
        await page.click("#pair-swap"); // Plan table: selector swap
      }
    }
    await page.click('.overlay-views [data-value="end"]');
    const lensScale = await scale(page);
    for (let order=0;order<2;order++) {
      const lens = await geometry(page);
      assert.ok(lens.lines.every(line => line.kind==="head"));
      assert.equal(lens.lines.length,equal&&!apart?1:2);
      close(lens.reference.y,lens.candidate.y);
      assert.equal(Math.abs(lens.candidate.x-lens.reference.x)>1,apart);
      for (const rail of lens.lines) {
        const role = rail.role==="shared"?"candidate":rail.role;
        const diameter = size[await page.inputValue((role==="reference"?"#pair-reference":"#pair-comparison"))][1]; // Plan table: selector swap
        checkRail(lens,rail,diameter);
        const axis = lens[role], radius = diameter*axis.ppm/2;
        close(axis.ppm,lensScale);
        assert.ok(rail.span[1]<axis.y-radius && axis.y+radius<lens.h);
      }
      await page.click("#pair-swap"); // Plan table: selector swap
    }
    await page.click('.overlay-views [data-value="side"]');
  }
});

for (const unit of ["mm","in"]) test("Zoomed Lens end scale clears the pinch hint after desktop-to-320 resize in "+unit,async t => {
  const page = await open(t);
  await resize(page, 1920, 1350);
  await page.click('[data-unit="'+unit+'"]');
  await page.click('.overlay-views [data-value="end"]');
  const zoom = page.locator('.overlay-zoom [data-zoom="in"]');
  for (let i=0;i<6;i++) await zoom.click();
  assert.ok(await zoom.isDisabled());
  const ppm = await scale(page);
  await resize(page, 320, 568);
  const bar = await page.locator(".overlay-stage").evaluate(async stage => {
    await waitIdle();
    const bounds = stage.getBoundingClientRect();
    const scale = stage.querySelector(".overlay-scale");
    const hint = stage.querySelector(".overlay-hint").getBoundingClientRect();
    return {label:scale.textContent,width:scale.querySelector("i").getBoundingClientRect().width,
      right:scale.getBoundingClientRect().right,limit:Math.min(bounds.right,hint.left)};
  });
  assert.ok(Math.abs(await scale(page)-ppm)<1e-12);
  assert.ok(bar.right<bar.limit,JSON.stringify(bar));
  assert.ok(bar.label.endsWith(" "+unit));
  close(bar.width,parseFloat(bar.label)*(unit==="in"?25.4:1)*ppm);
});

test("Overlay geometry keeps manual scale and cancels divider drag on a second touch", async t => {
  const page = await open(t);
  await page.selectOption(".overlay-layout-select","split");
  const divider = page.locator(".overlay-divider");
  const value = () => divider.getAttribute("aria-valuenow");
  assert.equal(await value(),"50");
  await divider.press("Home");assert.equal(await value(),"0");
  await divider.press("End");assert.equal(await value(),"100");
  await divider.press("Shift+ArrowLeft");assert.equal(await value(),"90");
  const client = await page.context().newCDPSession(page);
  const send = (type,...touchPoints) => client.send("Input.dispatchTouchEvent",{type,touchPoints});
  const rect = await page.locator(".overlay-stage").boundingBox();
  const at = (n,id=1) => ({x:rect.x+rect.width*n,y:rect.y+rect.height/2,id});
  await send("touchStart",at(.9));
  await send("touchMove",at(.6));
  assert.equal(await value(),"60");
  await send("touchStart",at(.6),at(.2,2));
  await send("touchMove",at(.7),at(.2,2));
  await send("touchEnd",at(.7));
  await send("touchMove",at(.8));
  await send("touchEnd");
  assert.equal(await value(),"60");
  const before = await scale(page);
  await page.click('.overlay-zoom [data-zoom="in"]');
  const zoomed = await scale(page);
  assert.ok(Math.abs(zoomed/before-1.2)<.001);
  for (const [key,alpha] of [["Home","0"],["End","1"]]) {
    await page.press("#overlay-opacity",key);
    assert.equal(await page.locator(".overlay-candidate").evaluate(c => c.style.opacity),alpha);
    assert.equal(await page.locator(".overlay-outline").evaluate(c => getComputedStyle(c).opacity),"1");
  }
  await page.click("#pair-swap"); // Plan table: selector swap
  await page.click(".overlay-check input");
  await page.click('[data-unit="in"]');
  await page.click('.overlay-align [data-value="head"]');
  await resize(page, 900, 650);
  // Reconstructing px/mm from a different viewport introduces float roundoff.
  assert.ok(Math.abs(await scale(page)-zoomed)<1e-12);
  assert.equal(await value(),"60");
  await page.reload();
  await divider.waitFor();
  assert.equal(await value(),"60");
  assert.equal(await page.inputValue("#overlay-opacity"),"100");
  assert.equal(await page.isChecked(".overlay-check input"),false);
  assert.equal(await page.locator(".overlay-markings g").count(),0);
});

for(const fallback of [false,true]) test("Overlay geometry explains estimates, equality and swap under "+(fallback?"Renderer fallback":"WebGL"),async t => {
  const page = await open(t,{fallback});
  const sentence = () => page.innerText(".overlay-sentence");
  assert.equal(await page.isVisible(".overlay-error"),fallback);
  assert.match(await sentence(),/Lumintop Tool AAA, Fenix E12 V3.0 is the same length/);
  await page.selectOption("#pair-reference","e05"); // Plan table: selector swap
  await page.selectOption("#pair-comparison","hds"); // Plan table: selector swap
  assert.match(await sentence(),/Manker E05 II, HDS EDC Rotary is longer, wider at the head \(estimated\), and wider at the body \(estimated\)/);
  assert.match(await page.innerText(".overlay-diffs"),/≈ \+5.4 mm/);
  await page.click("#pair-swap"); // Plan table: selector swap
  assert.match(await sentence(),/HDS EDC Rotary, Manker E05 II is shorter, narrower at the head \(estimated\), and narrower at the body \(estimated\)/);
  await page.click('[data-unit="in"]');
  assert.match(await page.innerText(".overlay-diffs"),/≈ −0.21 in/);
});
