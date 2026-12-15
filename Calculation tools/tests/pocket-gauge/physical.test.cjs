const {test} = require("node:test");
const assert = require("node:assert/strict");
const {chromium} = require("@playwright/test");
const {checkedPage, emulate, idle, resize} = require("./browser-page.cjs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");

async function open(t,deviceScaleFactor=1,fallback=false) {
  const browser = await chromium.launch({channel:"chrome",args:[fallback?"--disable-webgl":"--enable-unsafe-swiftshader"]});
  t.after(()=>browser.close());
  const p = await checkedPage(browser,{viewport:{width:1440,height:900},deviceScaleFactor,hasTouch:true,reducedMotion:"reduce"});
  p.setDefaultTimeout(6000);
  await p.addInitScript(()=>{
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe",({detail})=>{
      if (detail.isScene) detail.onBeforeRender=(renderer,scene,camera)=>{
        const canvas = renderer.domElement;
        if (canvas.id==="scene" || canvas.matches(".overlay-candidate"))
          window.frame = {scene,camera,canvas};
      };
    });
  });
  await p.goto(pathToFileURL(require("./page-path.cjs")).href);
  await p.waitForSelector("body[data-ready]");
  return p;
}
const near = (a,b)=>assert.ok(Math.abs(a-b)<=1,a+" vs "+b);
const bar = ".physical-bar:visible";
const enter = ".actual-size:visible";
async function confirm(p,width=342) {
  await p.click(enter);
  assert.match(await p.innerText("#card-size"),/85.6 × 53.98 mm/);
  await p.fill("#card-width",String(width-1));
  await p.press("#card-width","ArrowRight");
  assert.equal((await p.locator("#card-line").boundingBox()).width,width);
  await p.press("#match-confirm","Enter");
  await p.waitForSelector(bar);
  assert.match(await p.innerText(bar),/Approximate actual size/);
}
const pose = p=>p.evaluate(()=>{
  const {canvas,camera} = frame;
  return [camera.position.x,camera.position.y,canvas.clientWidth/(camera.right-camera.left),canvas.clientHeight/(camera.top-camera.bottom)];
});
// Showing the strip changes stage height. Reconstructing ppm from the new
// orthographic span can differ by one rounding bit on either axis.
function samePose(actual,expected) {
  assert.deepEqual(actual.slice(0,2),expected.slice(0,2));
  for (const axis of [2,3]) assert.ok(Math.abs(actual[axis]-expected[axis])<1e-12,actual+" vs "+expected);
}
const snapshot = async p=>{
  await idle(p);
  return p.evaluate(()=>JSON.parse(localStorage.getItem("pocket-gauge.workspace.v1")));
};
const bounds = (p,id)=>p.evaluate(id=>{
  const {scene,camera,canvas} = frame;
  // The built-in flashlight groups are unnamed and retain built-in order.
  const object = id==="aaa" ? scene.children.filter(node=>node.isGroup)[1] : scene.getObjectByName(id);
  const v = object.position.clone();
  let left=Infinity,right=-Infinity,top=Infinity,bottom=-Infinity;
  object.traverse(node=>{
    if (!node.isMesh) return;
    const positions=node.geometry.attributes.position;
    for (let i=0;i<positions.count;i++) {
      v.fromBufferAttribute(positions,i).applyMatrix4(node.matrixWorld).project(camera);
      const x=(1+v.x)*canvas.clientWidth/2,y=(1-v.y)*canvas.clientHeight/2;
      left=Math.min(left,x);right=Math.max(right,x);top=Math.min(top,y);bottom=Math.max(bottom,y);
    }
  });
  return {width:right-left,height:bottom-top,x:(left+right)/2,y:(top+bottom)/2,left,right};
},id);
async function drag(p,selector,dx,dy,point) {
  const box = await p.locator(selector).boundingBox();
  const x = box.x+(point?.x??24), y = box.y+(point?.y??box.height/2);
  await p.mouse.move(x,y);
  await p.mouse.down();
  await p.mouse.move(x+dx,y+dy);
  await p.mouse.up();
}
async function pinch(p,selector) {
  const box=await p.locator(selector).boundingBox();
  const client=await p.context().newCDPSession(p);
  const send=(type,...touchPoints)=>client.send("Input.dispatchTouchEvent",{type,touchPoints});
  const at=(dx,id)=>({id,x:box.x+box.width/2+dx,y:box.y+box.height/2});
  const before=await pose(p);
  await send("touchStart",at(-32,1),at(32,2));
  await send("touchMove",at(-64,1),at(64,2));
  await send("touchEnd");
  await client.detach();
  assert.deepEqual(await pose(p),before);
  assert.ok(await p.isVisible(bar));
}
for (const dpr of [1,2,3]) test("Physical scale projects full ruler, card and model at DPR "+dpr,async t=>{
  const p=await open(t,dpr);
  await p.click("#row-a3 .isolate");
  await p.click("#row-a3 .eye");
  await p.click("#ref-coin");
  await p.click("#ref-ruler");
  const width=250+dpr*65, ppm=width/85.6;
  await confirm(p,width);
  const ruler=await bounds(p,"ruler");
  near(ruler.width,150*ppm);
  assert.ok(ruler.left>=0 && ruler.right<=(await p.locator("#scene").boundingBox()).width);
  near((await p.locator("#scale").boundingBox()).width,20*ppm);
  const start=await pose(p);
  await p.click("#ref-card");
  near((await bounds(p,"card")).width,width);
  await p.click("#row-aaa .eye");
  near((await bounds(p,"aaa")).height,81.5*ppm);
  await p.click("#ref-card");
  await p.click("#ref-card");
  samePose(await pose(p),start);
  await drag(p,"#scene",64,32);
  const moved=await pose(p);
  near((start[0]-moved[0])*ppm,64);
  near((moved[1]-start[1])*ppm,32);
  await p.click('[aria-label="Pan right"]:visible');
  near(((await pose(p))[0]-moved[0])*ppm,48);
  await pinch(p,"#scene");
  await p.click('[data-bench=arrange]');
  const before=await bounds(p,"ruler"), camera=await pose(p);
  await drag(p,"#scene",35,-30,before);
  near((await bounds(p,"ruler")).x-before.x,35);
  samePose(await pose(p),camera);
  await p.click("#add-light");
  for (const [id,value] of Object.entries({name:"Test",length:130,head:22,body:18}))
    await p.fill("#custom-"+id,String(value));
  await p.click("#custom-dialog [type=submit]");
  samePose(await pose(p),camera);
  assert.match(await p.innerText(bar),/Clipped/);
  const {bench}=await snapshot(p);
  assert.equal(bench.fitted,true);
  assert.equal(bench.zoom,1);
  assert.notEqual(bench.center[0],camera[0]);
  await p.reload();
  await p.waitForSelector("body[data-ready]");
  assert.ok(await p.isHidden(bar));
});
test("Physical scale preserves Overlay pan across replacement and layout and exits on split",async t=>{
  const p=await open(t,2);
  await p.click("[data-mode=overlay]");
  await confirm(p,428);
  near((await p.locator(".overlay-scale i").boundingBox()).width,100);
  const initial=await pose(p);
  await drag(p,".overlay-candidate",60,40);
  const camera=await pose(p);
  near(camera[0]*5,-60);
  near((camera[1]-initial[1])*5,40);
  near(camera[2]*100,500);
  await pinch(p,".overlay-candidate");
  await p.selectOption(".overlay-layout-select","side-by-side");
  await p.selectOption("#pair-comparison","a3"); // Plan table: selector swap
  await p.selectOption("#pair-reference","e12"); // Plan table: selector swap
  await p.click("#pair-swap"); // Plan table: selector swap
  assert.deepEqual(await pose(p),camera);
  assert.equal((await snapshot(p)).overlay.fitted,true);
  await p.selectOption(".overlay-layout-select","split");
  assert.ok(await p.isHidden(bar));
  assert.ok(await p.isDisabled(enter));
  await p.selectOption(".overlay-layout-select","aligned");
  await confirm(p);
  await p.click("[data-value=end]");
  assert.ok(await p.isHidden(bar));
  await p.click("[data-value=side]");
  await confirm(p);
  await p.click("[data-zoom=in]");
  assert.ok(await p.isHidden(bar));
});
test("Physical scale exits and requires a new card check on display and camera changes",async t=>{
  const p=await open(t);
  for (const action of ["#fit","#plus","[data-bench=reset]","[data-view=angled]","[data-mode=overlay]",
      "#expand-workspace","blur","orientationchange","hidden","ratio","screen","visual","resize"]) {
    await confirm(p);
    if (action==="resize") await resize(p, 1200, 850);
    else if (["blur","orientationchange"].includes(action)) await p.evaluate(a=>dispatchEvent(new Event(a)),action);
    else if (action==="hidden") await p.evaluate(()=>{
      Object.defineProperty(document,"hidden",{value:true,configurable:true});
      document.dispatchEvent(new Event("visibilitychange"));
      delete document.hidden;
    });
    else if (["ratio","screen","visual"].includes(action)) await p.evaluate(a=>{
      const [obj,key]=a==="ratio"?[window,"devicePixelRatio"]:a==="screen"?[screen,"width"]:[visualViewport,"scale"];
      const desc=Object.getOwnPropertyDescriptor(obj,key);
      Object.defineProperty(obj,key,{value:obj[key]+1,configurable:true});
      if (a==="ratio") dispatchEvent(new Event("focus"));
      if (a==="screen") document.querySelector("[data-unit=in]").click();
      if (a==="visual") visualViewport.dispatchEvent(new Event("resize"));
      if (desc) Object.defineProperty(obj,key,desc); else delete obj[key];
    },action);
    else await p.click(action);
    await p.waitForSelector(bar,{state:"hidden"});
    assert.match(await p.innerText("[data-notice=physical]"),/Actual size ended/,action);
    if (action.includes("angled")) await p.click("[data-view=front]");
    if (action.includes("overlay")) await p.click("[data-mode=bench]");
    if (action==="#expand-workspace") await p.click(action);
  }
  await confirm(p);
  await p.click(bar+" button:text-is('Recalibrate')");
  await p.click("#match-cancel");
  assert.ok(await p.isHidden(bar));
});
for (const axis of ["pitch","yaw"]) test("Physical scale requires straight Front after restoring nonzero "+axis,async t=>{
  const p=await open(t);
  await p.click("#row-aaa .isolate");
  const saved=await snapshot(p);
  saved.bench[axis]=Math.PI/3;
  await p.evaluate(record=>localStorage.setItem("pocket-gauge.workspace.v1",JSON.stringify(record)),saved);
  await p.reload();
  await p.waitForSelector("body[data-ready]");
  assert.equal(await p.getAttribute("[data-view=front]","aria-pressed"),"true");
  const direction=await p.evaluate(()=>frame.camera.getWorldDirection(frame.camera.position.clone()).toArray());
  assert.ok(Math.abs(direction[axis==="pitch"?1:0])>.8,"Restore the saved camera unmodified");
  assert.ok(await p.isDisabled(enter));
  assert.match(await p.innerText(enter),/choose Front/i);
  await p.click("[data-view=front]");
  await confirm(p,342);
  near((await bounds(p,"aaa")).height,81.5*342/85.6);
  await p.click("#ref-card");
  near((await bounds(p,"card")).width,342);
});
test("Physical scale disabled on renderer failure",async t=>{
  const p=await open(t,1,true);
  assert.ok(await p.isDisabled(enter));
  await p.click("[data-mode=overlay]");
  assert.ok(await p.isDisabled(enter));
});
test("Physical scale fits card dialog and controls in both themes across the viewport matrix",async t=>{
  const p=await open(t);
  for (const mode of ["bench","overlay"]) {
    await p.click("button[data-mode="+mode+"]");
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(p, width, height);
      for (const colorScheme of ["light","dark"]) {
        await emulate(p, {colorScheme});
        const capture=kind=>process.env.ASTRA_CAPTURES && p.screenshot({path:resolve(process.env.ASTRA_CAPTURES,
          ["physical",mode,width,colorScheme,kind].join("-")+".png")});
        await p.click(enter);
        await p.press("#card-width","End");
        const line=await p.locator("#card-line").boundingBox();
        assert.ok(line.x>=0 && line.x+line.width<=width);
        assert.match(await p.innerText("#card-advice"),/landscape or a larger window/);
        await capture("dialog");
        await p.click("#match-cancel");
        assert.ok(await p.isHidden(bar));
        await confirm(p,Math.min(width-48,342));
        await capture("lock");
        assert.ok(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
        assert.ok(await p.locator(bar+" strong").evaluate(el=>el.getBoundingClientRect().right<=innerWidth));
        for (const b of await p.locator(bar+" button").all()) {
          const box=await b.boundingBox();
          assert.ok(box.width>=44 && box.height>=44);
          assert.ok(await b.evaluate(el=>el.scrollWidth<=el.clientWidth),"Pan and calibration labels must fit");
        }
        await p.click(bar+" button:text-is('Exit')");
      }
    }
  }
});
