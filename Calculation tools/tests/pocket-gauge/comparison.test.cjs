const { before, after, test } = require("node:test");
const assert = require("node:assert/strict");
const { checkedPage, emulate, resize } = require("./browser-page.cjs");
const { resolve } = require("node:path");
const { pathToFileURL } = require("node:url");
const { chromium } = require("@playwright/test");
const { countCrossingSections } = require("./grip-sections.cjs");
const { handIntegrity } = require("./hand-integrity.cjs");

const url = pathToFileURL(require("./page-path.cjs")).href;
const mode = (page, name) => page.locator(".modebar").getByRole("button", { name, exact: true }).click();
async function openPage(options) {
  const page = await checkedPage(browser, options);
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.addInitScript(() => {
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe", ({detail}) => {
      if (detail.isScene) detail.onBeforeRender = (renderer, scene, camera) => {
        if (renderer.domElement.id === "scene") window.bench = {scene, camera};
        if (renderer.domElement.classList.contains("overlay-candidate")) window.overlayCamera = camera;
        if (renderer.domElement.closest(".hand-stage")) window.gripCamera = camera;
      };
    });
  });
  await page.goto(url);
  await page.waitForSelector('body[data-ready=true]');
  return { page, errors };
}
// Project actual scene origins. A staggered label can be far from its light.
const tailAt = (page, index) => page.evaluate(index => {
  const {scene, camera} = window.bench;
  const light = scene.children.filter(child => child.isGroup)[index];
  const point = light.getWorldPosition(light.position.clone()).project(camera);
  const canvas = document.querySelector("#scene");
  return [(1 + point.x) * canvas.clientWidth / 2, (1 - point.y) * canvas.clientHeight / 2];
}, index);
let browser;
before(async () => {
  browser = await chromium.launch({ channel: "chrome", args: ["--enable-unsafe-swiftshader"] });
});
after(async () => {
  await browser?.close();
});

test("Input ownership separates a 4 px tap, 5 px drag, hover, focus and double-click isolation", async t => {
  const {page} = await openPage({reducedMotion:"reduce"});
  t.after(() => page.close());
  const [left,bottom] = await tailAt(page,0);
  const stage = await page.locator("#scene").boundingBox();
  const x = stage.x + left, y = stage.y + bottom - 30;
  await page.mouse.move(x,y);
  assert.equal(await page.locator("#measure-a3.linked").count(),1);
  assert.equal(await page.locator("#row-a3.linked").count(),1);
  assert.equal(await page.locator(".model-link").isVisible(),true);
  assert.equal(await page.locator(".measure-strip [aria-pressed=true]").count(),0);
  await page.mouse.down();
  await page.mouse.move(x+4,y);
  await page.mouse.up();
  assert.equal(await page.locator("#row-a3.bench-selected").count(),1);
  assert.equal(await page.innerText("#camera-name"),"Front view");
  await page.mouse.down();
  await page.mouse.move(x+9,y);
  await page.mouse.up();
  assert.equal(await page.innerText("#camera-name"),"Free rotation");
  await page.locator("#scene").press("r");
  await page.mouse.dblclick(x,y);
  assert.equal(await page.innerText("#count"),"1 of 10");
  assert.equal(await page.locator("#ref-coin").getAttribute("aria-pressed"),"true");
  await page.click("#show-all");
  await page.locator("#measure-hds").focus();
  assert.equal(await page.locator("#row-hds.linked").count(),1);
  // Scrolling a focused row into view can move the page under a stationary mouse.
  await page.locator("#scene").dispatchEvent("pointerleave",{pointerType:"mouse"});
  await page.locator("#measure-a3").dispatchEvent("pointerenter",{pointerType:"mouse"});
  assert.equal(await page.locator("#row-hds.linked").count(),1);
  await page.locator("#measure-hds").press("Enter");
  assert.equal(await page.locator("#row-hds.bench-selected").count(),1);
  // Plan table: [data-pair] steps replaced; the pair checkboxes are gone.
  await page.locator("#measure-hds").press("Escape");
  assert.equal(await page.evaluate(() => document.activeElement.id),"measure-hds");
  assert.equal(await page.locator(".bench-selected").count(),0); // Plan table: no [data-pair] to assert
});

for (const reducedMotion of ["reduce","no-preference"]) test("Input ownership preserves Home and visibility transitions with " + reducedMotion, async t => {
  const {page} = await openPage({reducedMotion});
  t.after(() => page.close());
  const scene = page.locator("#scene");
  await page.evaluate(() => {
    window.effects = [];
    const animate = Element.prototype.animate;
    Element.prototype.animate = function(frames,options) {
      window.effects.push([this.className,options.duration]);
      return animate.call(this,frames,options);
    };
  });
  const settled = () => page.waitForFunction(() => !document.querySelector(".previous-frame"));
  await scene.press("Home");
  await settled();
  assert.equal(await page.innerText("#camera-name"),"Angled view");
  await page.locator("#row-e12 .eye svg").click();
  await settled();
  assert.equal(await page.innerText("#count"),"9 of 10");
  assert.deepEqual(await page.evaluate(() => window.effects.filter(([name])=>name==="previous-frame")),
    reducedMotion === "reduce" ? [] : [["previous-frame",160],["previous-frame",160]]);
  await scene.press("Control+ArrowRight");
  assert.equal(await page.innerText("#camera-name"),"Angled view");
  await scene.press("r");
  assert.equal(await page.innerText("#camera-name"),"Front view");
  await scene.press("2");
  assert.equal(await page.evaluate(() => document.body.dataset.mode),"overlay");
  await page.locator("#pair-comparison").press("1"); // Plan table: selector swap
  assert.equal(await page.evaluate(() => document.body.dataset.mode),"overlay");
  await page.locator(".overlay-candidate").press("3");
  assert.equal(await page.evaluate(() => document.body.dataset.mode),"hand");
  await page.locator(".hand-stage canvas").press("1");
  await page.click("#notes");
  await page.keyboard.press("2");
  assert.equal(await page.evaluate(() => document.body.dataset.mode),"bench");
  await page.uncheck("#character-keys");
  await page.keyboard.press("Escape");
  await scene.press("3");
  assert.equal(await page.evaluate(() => document.body.dataset.mode),"bench");
  await scene.press("ArrowLeft");
  assert.equal(await page.innerText("#camera-name"),"Free rotation");
  await settled();
});

test("appearance follows the system, remembers overrides, and resumes following", async () => {
  const page = await checkedPage(browser, { colorScheme: "dark" });
  await page.goto(url);
  const theme = () => page.locator("html").getAttribute("data-theme");
  const appearance = page.getByLabel("Appearance", { exact: true });
  assert.equal(await theme(), "dark");
  await appearance.selectOption("light");
  await page.reload();
  assert.equal(await theme(), "light");
  await appearance.selectOption("dark");
  await emulate(page, { colorScheme: "light" });
  assert.equal(await theme(), "dark");
  await appearance.selectOption("system");
  assert.equal(await theme(), "light");
  await emulate(page, { colorScheme: "dark" });
  await page.waitForFunction(() => document.documentElement.dataset.theme === "dark");
  await page.close();
});

test("bench drag, nudge, hide/show, mode switching and reset retain measurement scale", async () => {
  const { page, errors } = await openPage();
  await page.locator("[data-view=front]").click();
  await page.getByRole("button", { name: "Rearrange", exact: true }).click();
  const pin = page.locator("#labels .pin").first();
  const position = () => tailAt(page, 0);
  const initial = await position();
  const scale = () => page.locator("#scale").evaluate((el) => el.style.width);
  const initialScale = await scale();
  const stage = await page.locator("#stage").boundingBox();
  await page.mouse.move(stage.x + initial[0], stage.y + initial[1] - 28);
  await page.mouse.down();
  await page.mouse.move(stage.x + initial[0] + 38, stage.y + initial[1] - 73, { steps: 7 });
  await page.mouse.up();
  const dragged = await position();
  assert.ok(dragged[1] < initial[1] - 25);
  await page.locator("#row-a3 .name").click();
  await page.getByRole("button", { name: "Move right" }).click();
  await page.locator("#scene").press("Shift+ArrowUp");
  const moved = await position();
  assert.ok(moved[0] > dragged[0] && moved[1] < dragged[1]);
  assert.equal(await scale(), initialScale);
  const eye = page.locator("#row-a3 .eye");
  await eye.click();
  assert.equal(await pin.isVisible(), false);
  await eye.click();
  await mode(page, "Overlay");
  await mode(page, "Bench");
  assert.deepEqual(await position(), moved);
  await page.getByRole("button", { name: /Restore lineup/i }).click();
  assert.deepEqual(await position(), initial);
  assert.ok((await page.locator("#rulers path").count()) > 0);
  assert.deepEqual(errors, []);
  await page.close();
});

test("overlay swaps the signed differences and preserves the camera and alignment", async () => {
  const { page, errors } = await openPage();
  await mode(page, "Overlay");
  const root = page.locator(".overlay-layout");
  const reference = page.locator("#pair-reference"); // Plan table: selector swap
  const candidate = page.locator("#pair-comparison"); // Plan table: selector swap
  await reference.selectOption("aaa");
  await candidate.selectOption("e12");
  const rows = root.locator("tbody");
  assert.match(await rows.innerText(), /Same.*81.5 mm/);
  assert.match(await rows.innerText(), /\+4.8 mm/);
  await root.getByRole("button", { name: "Head", exact: true }).click();
  await root.getByRole("button", { name: "Zoom in", exact: true }).click();
  await root.getByRole("button", { name: "Zoom in", exact: true }).click();
  const topEdge = await root.locator(".overlay-outline").evaluate((canvas) => {
    const pixels = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
    const first = pixels.findIndex((alpha, i) => i % 4 === 3 && alpha > 0);
    return Math.floor(first / (canvas.width * 4));
  });
  assert.ok(topEdge > 2, "aligned head stays inside the zoomed frame");
  const scale = () => root.locator(".overlay-scale i").evaluate((el) => el.style.width);
  const zoomed = await scale();
  await page.locator("#pair-swap").click(); // Plan table: selector swap
  assert.equal(await reference.inputValue(), "e12");
  assert.equal(await candidate.inputValue(), "aaa");
  assert.match(await rows.innerText(), /−4.8 mm/);
  assert.equal(await scale(), zoomed);
  assert.equal(
    await root.getByRole("button", { name: "Head", exact: true }).getAttribute("aria-pressed"),
    "true",
  );
  await root.getByRole("button", { name: "Lens end" }).click();
  const edgePixels = await root.locator(".overlay-outline").evaluate((canvas) => {
    const pixels = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
    let count = 0;
    for (let i = 3; i < pixels.length; i += 4) if (pixels[i]) count++;
    return count;
  });
  assert.ok(edgePixels > 100, "reference silhouette must be visible");
  await page.locator("[data-unit=in]").click();
  assert.match(await rows.innerText(), /−0.19 in/);
  assert.deepEqual(errors, []);
  await page.close();
});

test("a fitted bench still shows the lineup after rotating a narrow screen", async () => {
  const { page, errors } = await openPage({ viewport: { width: 1440, height: 900 } });
  for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390],[390,844]]) {
    await resize(page, width, height);
    for (const view of ["front","angled","top"]) {
      await page.locator("[data-view="+view+"]").click();
      const {expected, pins, stage} = await page.evaluate(async () => {
        await document.fonts.ready;
        await waitIdle();
        return {
          expected: [...document.querySelectorAll("#models .row")].filter(row =>
            row.querySelector(".eye").ariaPressed === "true").map(row => row.querySelector(".key").textContent),
          pins: [...document.querySelectorAll("#labels .pin:not([hidden])")].map(pin =>
            ({id:pin.querySelector(".key").textContent, ...pin.getBoundingClientRect().toJSON()})),
          stage: document.querySelector("#stage").getBoundingClientRect().toJSON()
        };
      });
      const context = [width,height,view].join(" ");
      assert.equal(expected.length, 10);
      assert.deepEqual(pins.map(p => p.id).sort(), expected.sort(), context);
      for (const p of pins) {
        assert.ok(p.width > 0 && p.height > 0 && p.left >= stage.left && p.right <= stage.right &&
          p.top >= stage.top && p.bottom <= stage.bottom && p.top >= 0 && p.bottom <= height, context + " " + p.id);
        for (const q of pins) if (p !== q)
          assert.ok(p.right <= q.left || p.left >= q.right || p.bottom <= q.top || p.top >= q.bottom, context);
      }
    }
  }
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  await mode(page, "Overlay");
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  await mode(page, "In hand");
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
  assert.deepEqual(errors, []);
  await page.close();
});

test("clicking overlapping lights picks the visible surface", async () => {
  const { page, errors } = await openPage({ viewport: { width: 1410, height: 900 } });
  await page.locator("[data-view=front]").click();
  await page.getByRole("button", { name: "Rearrange", exact: true }).click();
  const stage = await page.locator("#scene").boundingBox();
  const [auroraX, auroraTail] = await tailAt(page, 0);
  const [fenixX, fenixTail] = await tailAt(page, 2);
  // Grab and click 20 mm above the tails, converted to screen pixels at the current Bench scale. Both bodies are longer than 20 mm.
  const up = 20 * await page.evaluate(() => {
    const {scene, camera} = window.bench;
    const light = scene.children.filter(child => child.isGroup)[0];
    const tail = light.getWorldPosition(light.position.clone()), above = tail.clone();
    above.y += 1;
    return (above.project(camera).y - tail.project(camera).y) * document.querySelector("#scene").clientHeight / 2;
  });
  await page.mouse.move(stage.x + fenixX, stage.y + fenixTail - up);
  await page.mouse.down();
  await page.mouse.move(stage.x + auroraX, stage.y + fenixTail - up, { steps: 8 });
  await page.mouse.up();
  await page.mouse.click(stage.x + Math.round(auroraX), stage.y + Math.round(auroraTail - up));
  assert.match(await page.locator(".bench-selection").textContent(), /Fenix E12 V3.0/);
  assert.equal(await page.locator(".measure-strip button:visible").count(), 10);
  assert.equal(await page.locator(".measure-strip [aria-pressed=true]").getAttribute("data-model"), "e12");
  assert.deepEqual(errors, []);
  await page.close();
});

test("Compact sheet, strip and direct taps preserve selection and expose empty state", async t => {
  const {page} = await openPage({viewport:{width:320,height:568},hasTouch:true});
  t.after(() => page.close());
  const sheet = page.locator(".sheet-toggle"), strip = page.locator(".measure-strip");
  await sheet.tap();
  const panel = await page.locator(".side").boundingBox(), canvas = await page.locator("#scene").boundingBox();
  assert.ok(canvas.height > 100 && canvas.y+canvas.height <= panel.y);
  assert.ok(await page.locator(".side").evaluate(el => el.scrollHeight > el.clientHeight));
  await page.locator("#row-ace .name").tap();
  assert.equal(await sheet.getAttribute("aria-expanded"),"false");
  assert.equal(await sheet.evaluate(el => el === document.activeElement),true);
  assert.match(await page.locator(".bench-selection").innerText(), /PD26R ACE.*106 mm.*26.6 mm.*24.6 mm/);
  assert.ok(await strip.evaluate(el => el.scrollLeft > 0));
  const selected = () => strip.locator("[aria-pressed=true]").getAttribute("data-model");
  assert.equal(await selected(), "ace");
  const entry = strip.locator('[data-model="aaa"]');
  await entry.focus();
  assert.ok(await entry.evaluate(el => el.getBoundingClientRect().left >= el.parentElement.getBoundingClientRect().left));
  await entry.press("Enter");
  assert.equal(await selected(), "aaa");
  const [x,y] = await tailAt(page, 6);
  const stage = await page.locator("#scene").boundingBox();
  await page.touchscreen.tap(stage.x + x, stage.y + y - 30);
  assert.equal(await selected(), "ace");
  await page.locator("#plus").tap();
  await page.locator("#plus").tap();
  assert.ok(await strip.locator("[data-edge]").count() > 0);
  await page.locator("#fit").tap();
  await resize(page, 844, 390);
  await page.locator('[data-bench="arrange"]').tap();
  const nudge = await page.locator(".bench-nudge").boundingBox();
  const hint = await page.locator(".hint").boundingBox();
  assert.ok(nudge.y >= hint.y + hint.height || nudge.y+nudge.height <= hint.y,"Nudge buttons cover gesture help");
  await page.locator('[data-bench="arrange"]').tap();
  await resize(page, 320, 568);
  await sheet.tap();
  for (const eye of await page.locator(".row .eye").all()) await eye.tap();
  await page.locator("#ref-coin").tap();
  assert.equal(await strip.locator("button:visible").count(),0);
  assert.match(await page.locator("#empty").innerText(), /Show a flashlight/);
  await page.keyboard.press("Escape");
  assert.equal(await sheet.evaluate(el => el === document.activeElement),true);
  await resize(page, 844, 390);
  for (const name of ["Bench","Overlay","In hand"]) {
    await mode(page,name);
    await sheet.tap();
    const bounds = await page.locator(".side:visible,.mode-panel:visible").boundingBox();
    const scene = await page.locator("canvas:visible").first().boundingBox();
    assert.ok(scene.x + scene.width <= bounds.x && scene.width > 200);
    await page.keyboard.press("Escape");
    assert.equal(await sheet.getAttribute("aria-expanded"),"false");
  }
});

test("Overlay tracks both backing stores and the scale as the compact sheet and orientation change", async t => {
  const {page} = await openPage({viewport:{width:390,height:844},hasTouch:true,deviceScaleFactor:2});
  t.after(() => page.close());
  await mode(page,"Overlay");
  async function checkFrame() {
    const {size, buffers, scale, projected} = await page.locator(".overlay-stage").evaluate(async stage => {
      await waitIdle();
      const width = stage.clientWidth, height = stage.clientHeight, camera = window.overlayCamera;
      return {
        size:[width*2,height*2],
        buffers:[...stage.querySelectorAll(".overlay-candidate,.overlay-outline")].map(el => [el.width,el.height]),
        scale:stage.querySelector(".overlay-scale i").getBoundingClientRect().width,
        projected:20*width/(camera.right-camera.left)
      };
    });
    assert.deepEqual(buffers,[size,size]);
    assert.ok(Math.abs(scale-projected)<1, JSON.stringify({scale,projected}));
    return size;
  }
  const portrait = await checkFrame();
  await page.locator(".sheet-toggle").tap();
  assert.ok((await checkFrame())[1] < portrait[1]);
  await resize(page, 844, 390);
  const open = await checkFrame();
  await page.locator(".sheet-toggle").tap();
  assert.ok((await checkFrame())[0] > open[0]);
  await resize(page, 390, 844);
  assert.deepEqual(await checkFrame(),portrait);
});

for (const alignment of ["Tail","Head"]) test("Overlay pinch holds the world center with " + alignment + " alignment", async t => {
  const {page} = await openPage({viewport:{width:390,height:844},hasTouch:true});
  t.after(() => page.close());
  await mode(page,"Overlay");
  await page.locator(".overlay-align").getByRole("button",{name:alignment,exact:true}).tap();
  const projected = () => page.evaluate(() => {
    const camera = window.overlayCamera;
    return {
      center:camera.position.clone().set(0,0,0).unproject(camera).toArray(),
      span:camera.top-camera.bottom
    };
  });
  const before = await projected();
  const client = await page.context().newCDPSession(page);
  const box = await page.locator(".overlay-candidate").boundingBox();
  const send = (type,...touchPoints) => client.send("Input.dispatchTouchEvent",{type,touchPoints});
  const a = {id:1,x:box.x+60,y:box.y+box.height/2};
  const b = {...a,id:2,x:a.x+80};
  await send("touchStart",a);
  await send("touchStart",a,b);
  await send("touchMove",a,{...b,x:b.x+40});
  await send("touchEnd");
  const after = await projected();
  assert.ok(Math.abs(before.span/after.span-1.5)<.01);
  assert.deepEqual(after.center,before.center);
});

test("Two real touches pinch around the view center and cancel taps and drags across modes", async t => {
  const {page} = await openPage({viewport:{width:390,height:844},hasTouch:true});
  t.after(() => page.close());
  const client = await page.context().newCDPSession(page);
  const send = (type,...touchPoints) => client.send("Input.dispatchTouchEvent",{type,touchPoints});
  await page.locator('.measure-strip [data-model="aaa"]').tap();
  const saved = () => page.evaluate(() => JSON.parse(localStorage.getItem("pocket-gauge.workspace.v1")));
  await page.waitForFunction(() => JSON.parse(localStorage.getItem("pocket-gauge.workspace.v1"))?.active === "aaa");
  for (const [name,key,selector] of [["Bench","bench","#scene"],["Overlay","overlay",".overlay-candidate"],["In hand","hand",".hand-stage canvas"]]) {
    await mode(page, name);
    const bounds = await page.locator(selector).boundingBox();
    const point = (id,offset) => ({id,x:bounds.x+bounds.width/2+offset,y:bounds.y+bounds.height/2});
    const a = point(1,-30), b = point(2,30), c = point(3,100);
    const before = (await saved())[key];
    await send("touchStart",a);
    await send("touchStart",a,b);
    await send("touchStart",a,b,c);
    await send("touchMove",a,point(2,60),point(3,110));
    await send("touchEnd",a,point(2,60));
    await send("touchEnd",a);
    await send("touchMove",point(1,-90));
    await send("touchEnd");
    await page.waitForFunction(k => Math.abs(JSON.parse(localStorage.getItem("pocket-gauge.workspace.v1"))[k].zoom-1.5)<.01,key,{timeout:4000});
    const after = await saved();
    assert.equal(after.active,"aaa");
    assert.equal(after[key].yaw,before.yaw);
    assert.equal(after[key].pitch,before.pitch);
    await send("touchStart",a);
    await send("touchStart",a,b);
    await send("touchCancel");
    await send("touchStart",a);
    await send("touchMove",point(1,5));
    await send("touchEnd");
    if (key !== "overlay") {
      await page.waitForFunction(([k,yaw]) => JSON.parse(localStorage.getItem("pocket-gauge.workspace.v1"))[k].yaw !== yaw,[key,before.yaw],{timeout:4000});
      assert.equal((await saved()).active, "aaa");
    }
  }
});

test("the selected flashlight opens in hand and calibration survives swaps and reload", async () => {
  const { page, errors } = await openPage();
  await mode(page, "Overlay");
  await page.locator("#pair-comparison").selectOption("pd25"); // Plan table: selector swap
  await mode(page, "In hand");
  const root = page.locator(".hand-layout");
  const light = root.locator('[data-field="light"]');
  assert.equal(await light.inputValue(), "pd25");
  await root.getByLabel("Align flashlights").selectOption("calibrated");
  // Camera controls have their own disclosure alongside hand calibration.
  const details = root.locator("details.hand-calibration");
  if (!(await details.evaluate((el) => el.open))) await details.locator("summary").click();
  const width = root.locator('[data-field="width-number"]');
  await width.fill("92");
  await width.press("Tab");
  const tail = root.locator('[data-field="tail"]');
  await tail.press("ArrowRight");
  const tailSetting = await tail.inputValue();
  for (const id of ["a3", "aaa", "e12", "e05", "pd25", "hds", "pd35r", "pd36r", "pd40r", "ace"]) {
    await light.selectOption(id);
    assert.equal(await width.inputValue(), "92");
    assert.equal(await tail.inputValue(), tailSetting);
  }
  await root.locator("canvas").press("ArrowLeft");
  await root.getByRole("button", { name: "Zoom in", exact: true }).click();
  await page.reload();
  await mode(page, "In hand");
  assert.equal(await light.inputValue(), "ace");
  assert.equal(await width.inputValue(), "92");
  assert.equal(await tail.inputValue(), tailSetting);
  assert.deepEqual(errors, []);
  await page.close();
});

test("Grip comparison keeps the camera and confirmed calibration while switching from outside the pair", async t => {
  const {page} = await openPage({reducedMotion:"reduce",hasTouch:true,viewport:{width:1440,height:900}});
  t.after(()=>page.close());
  await mode(page,"Overlay");
  await page.getByLabel("Reference",{exact:true}).selectOption("hds");
  await page.getByLabel("Compare with",{exact:true}).selectOption("ace");
  await mode(page,"In hand");
  const root = page.locator(".hand-layout"), field = name => root.locator("[data-field="+name+"]");
  const saved = () => page.evaluate(()=>JSON.parse(localStorage.getItem("pocket-gauge.hand.v1")));
  const camera = () => page.evaluate(()=>[...gripCamera.matrixWorld.elements,...gripCamera.projectionMatrix.elements]);
  assert.equal(await field("handedness").inputValue(),"right");
  assert.equal(await field("tone").inputValue(),"medium");
  await field("light").selectOption("aaa");
  await field("alignment").selectOption("calibrated");
  await root.locator(".hand-calibration summary").press("Enter");
  const reset=root.locator("[data-restore]");
  assert.ok(await reset.isDisabled());
  for (const width of [70,85,100]) {
    await root.locator("[data-size='"+width+"']").tap();
    assert.equal(await field("width-number").inputValue(),String(width));
    assert.match(await root.locator(".grip-summary").innerText(),new RegExp(width+" mm"));
  }
  await field("tail").press("ArrowLeft");
  await root.locator("[data-apply]").click();
  const confirmed={width:100,tail:9,anchor:"little-finger",alignment:"calibrated"};
  assert.deepEqual((await saved()).confirmed,confirmed);
  await field("tail").press("ArrowRight");
  await field("alignment").selectOption("centered");
  await root.locator("[data-size='85']").tap();
  await field("handedness").selectOption("left");
  await field("tone").selectOption("deep");
  await root.locator("canvas").press("ArrowLeft");
  await root.locator("[data-zoom=in]").click();
  const original=await camera(), grip=await saved();
  for (const id of ["hds","ace","hds"]) {
    await root.locator("[data-switch]").tap();
    assert.equal(await field("light").inputValue(),id);
    assert.deepEqual(await camera(),original);
    assert.deepEqual(await saved(),grip);
  }
  await page.reload();
  await page.waitForSelector("body[data-ready]");
  assert.equal(await field("alignment").inputValue(),"centered");
  await root.locator(".hand-calibration summary").press("Enter");
  await reset.click();
  assert.deepEqual(await saved(),{version:1,current:confirmed,confirmed,handedness:"left",tone:"deep"});
  assert.equal(await field("light").inputValue(),"hds");
  assert.equal(await field("width").inputValue(),"100");
  assert.equal(await field("tail").inputValue(),"9");
  assert.equal(await field("alignment").inputValue(),"calibrated");
});

test("rendered flashlight and hand contours do not cross at the grip or tail", async () => {
  const page = await checkedPage(browser);
  await page.addInitScript(() => {
    window.testScenes = [];
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe", (event) => {
      if (event.detail.isScene) window.testScenes.push(event.detail);
    });
  });
  await page.goto(url);
  await mode(page, "In hand");
  const root = page.locator(".hand-layout");
  await root.getByLabel("Align flashlights").selectOption("calibrated");
  const intersections = [];
  for (const width of [60, 72, 85, 98, 110])
    for (const tail of [-40, -20, 0, 10, 20, 30, 40]) {
      await root.evaluate(
        (root, settings) => {
          for (const [key, value] of Object.entries(settings)) {
            const slider = root.querySelector('[data-field="' + key + '"]');
            slider.value = value;
            slider.dispatchEvent(new Event("input"));
          }
        },
        { width, tail },
      );
      for (const id of ["a3", "aaa", "e12", "e05", "pd25", "hds", "pd35r", "pd36r", "pd40r", "ace"]) {
        await root.locator('[data-field="light"]').selectOption(id);
        const result = await page.evaluate(countCrossingSections);
        assert.ok(
          result.handSlices > 50 && result.lightSlices > 50,
          JSON.stringify({ id, width, tail, result }),
        );
        if (result.crossingSections)
          intersections.push({ id, width, tail, sections: result.crossingSections });
        const pose = await page.evaluate(handIntegrity);
        assert.ok(pose.rigidThumbRatios.count > 0);
        if (pose.rigidThumbRatios.min < 0.99 || pose.rigidThumbRatios.max > 1.01)
          intersections.push({
            id,
            width,
            tail,
            rigidThumb: [pose.rigidThumbRatios.min, pose.rigidThumbRatios.max],
          });
        for (const [digits, count] of Object.entries(pose.intersections)) {
          if (count) intersections.push({ id, width, tail, digits, crossings: count });
        }
        if (pose.weldedSeamGapsMm.max > 0.01)
          intersections.push({ id, width, tail, seamGap: pose.weldedSeamGapsMm.max });
      }
    }
  await page.close();
  assert.deepEqual(intersections, []);
});

test("switching lights keeps the selected end at the same hand edge and world height", async () => {
  const page = await checkedPage(browser);
  await page.addInitScript(() => {
    window.testScenes = [];
    window.__THREE_DEVTOOLS__ = new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe", (e) => {
      if (e.detail.isScene) window.testScenes.push(e.detail);
    });
  });
  await page.goto(url);
  await mode(page, "In hand");
  const alignment = page.getByLabel("Align flashlights");
  assert.equal(await alignment.inputValue(), "tail");
  for (const width of [60, 85, 110]) {
    await page.locator('.hand-layout [data-field="width"]').evaluate((el, v) => {
      el.value = v;
      el.dispatchEvent(new Event("input"));
    }, width);
    for (const anchor of ["tail", "head"]) {
      await alignment.selectOption(anchor);
      for (const id of ["a3", "aaa", "e12", "e05", "pd25", "hds", "pd35r", "pd36r", "pd40r", "ace"]) {
        await page.locator('.hand-layout [data-field="light"]').selectOption(id);
        const { end, edge } = await page.evaluate((anchor) => {
          const scene = window.testScenes.find((s) => s.getObjectByName("Calibrated hand"));
          scene.updateMatrixWorld(true);
          const head = anchor === "head",
            limit = head ? Math.max : Math.min;
          let end = head ? -Infinity : Infinity,
            edge = end;
          const code = Array.from(document.scripts).find((s) => s.text.includes("const rigData=")).text;
          const rig = JSON.parse(code.split("const rigData=")[1].split(";")[0]);
          const bytes = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
          const weights = new Float32Array(bytes(rig.weights).buffer),
            joints = bytes(rig.joints);
          for (const [name, isHand] of [
            ["Held flashlight", false],
            ["Calibrated hand", true],
          ]) {
            scene.getObjectByName(name).traverseVisible((m) => {
              if (!m.isMesh) return;
              const positions = m.geometry.attributes.position;
              for (let n = 0; n < (m.isInstancedMesh ? m.count : 1); n++) {
                const matrix = m.matrixWorld.clone();
                if (m.isInstancedMesh) {
                  m.getMatrixAt(n, matrix);
                  matrix.premultiply(m.matrixWorld);
                }
                const p = m.position.clone();
                for (let i = 0; i < positions.count; i++) {
                  const y = p.fromBufferAttribute(positions, i).applyMatrix4(matrix).y;
                  if (!isHand) {
                    end = limit(end, y);
                    continue;
                  }
                  let total = 0;
                  for (let k = 0; k < 4; k++)
                    if (Math.floor(joints[4 * i + k] / 5) === (head ? 3 : 0) && joints[4 * i + k] % 5 !== 4)
                      total += weights[4 * i + k];
                  if (total > 0.5) edge = limit(edge, y);
                }
              }
            });
          }
          return { end, edge };
        }, anchor);
        const label = JSON.stringify({ width, anchor, id, end, edge });
        assert.ok(Math.abs(end - (anchor === "head" ? width : 0)) < 0.1, label);
        assert.ok(Math.abs(end - edge) < 0.6, label);
        const contours = await page.evaluate(countCrossingSections);
        assert.equal(contours.crossingSections, 0, label);
      }
    }
  }
  await page.reload();
  await mode(page, "In hand");
  assert.equal(await alignment.inputValue(), "head");
  await page.close();
});
