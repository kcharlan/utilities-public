const { test } = require("node:test");
const assert = require("node:assert/strict");
const { checkedPage } = require("./browser-page.cjs");
const { measureGripContacts } = require("./contact-sections.cjs");
const { countCrossingSections } = require("./grip-sections.cjs");
const { handIntegrity } = require("./hand-integrity.cjs");

class Point {
  constructor(x = 0, y = 0, z = 0) {
    Object.assign(this, { x, y, z });
  }
  clone() {
    return new Point(this.x, this.y, this.z);
  }
  fromBufferAttribute(attribute, index) {
    [this.x, this.y, this.z] = attribute.points[index];
    return this;
  }
  applyMatrix4() {
    return this;
  }
}
function plane(x, low, high) {
  return [
    [x, low, -1],
    [x, high, -1],
    [x, low, 1],
    [x, high, -1],
    [x, high, 1],
    [x, low, 1],
  ];
}
function mesh(points) {
  const attr = { points, count: points.length };
  return {
    isMesh: true,
    geometry: {
      index: null,
      getAttribute() {
        return attr;
      },
    },
    matrixWorld: {
      clone() {
        return this;
      },
    },
    position: new Point(),
  };
}
function group(m) {
  return {
    isGroup: true,
    traverseVisible(fn) {
      fn(m);
    },
  };
}
function setup(opposingX, opposingLow, opposingHigh) {
  const hand = mesh([...plane(-3, 0, 3), ...plane(opposingX, opposingLow, opposingHigh)]);
  const light = mesh([...plane(-2, 0, 10), ...plane(2, 0, 10)]);
  const joints = Buffer.alloc(12 * 4),
    weights = Buffer.alloc(12 * 16);
  for (let i = 0; i < 12; i++) {
    joints[i * 4] = i < 6 ? 3 : 22;
    weights.writeFloatLE(1, i * 16);
  }
  global.document = {
    scripts: [
      {
        textContent: `const rigData=${JSON.stringify({ joints: joints.toString("base64"), weights: weights.toString("base64") })};`,
      },
    ],
  };
  global.window = { testScenes: [{ children: [group(hand), group(light)], updateMatrixWorld() {} }] };
}
test("opposing contacts may occur at different heights on the light", () => {
  setup(3, 6, 9);
  const result = measureGripContacts({ threshold: 1.1 });
  assert.equal(result.opposedContact, true);
  assert.equal(result.gaps[0], 1);
  assert.equal(result.gaps[4], 1);
  assert.notEqual(result.bestOpposedPair.fingerY, result.bestOpposedPair.opponentY);
  assert.deepEqual(result.lightBounds, { min: [-2, 0, -1], max: [2, 10, 1] });
});
test("a distant or axially absent thumb does not form an opposing contact", () => {
  setup(8, 6, 9);
  assert.equal(measureGripContacts({ threshold: 1.1 }).opposedContact, false);
  setup(3, 12, 15);
  const result = measureGripContacts({ threshold: 1.1 });
  assert.equal(result.opposedContact, false);
  assert.equal(result.gaps[4], null);
});

test("Grip comparison measures centered world height, opposed support, gap and unavailable surfaces on both hands", async t=>{
  const browser = await require("@playwright/test").chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  t.after(()=>browser.close());
  const p=await checkedPage(browser,{reducedMotion:"reduce"});
  await p.addInitScript(()=>{
    window.testScenes=[];
    window.__THREE_DEVTOOLS__=new EventTarget();
    window.__THREE_DEVTOOLS__.addEventListener("observe",({detail})=>{if(detail.isScene)testScenes.push(detail)});
  });
  await p.goto(require("node:url").pathToFileURL(require("./page-path.cjs")).href);
  await p.waitForSelector("body[data-ready]");
  await p.click("#add-light");
  for (const [key,value] of Object.entries({name:"Oversize",length:300,head:100,body:100}))
    await p.fill("#custom-"+key,String(value));
  await p.click("#custom-dialog [type=submit]");
  const custom=(await p.locator("#models [id^=row-custom]").getAttribute("id")).slice(4);
  await p.click(".modebar [data-mode=hand]");
  await p.selectOption("[data-field=alignment]","centered");
  await p.check("[data-extensions]");
  const transforms=[];
  for(const side of ["right","left"]) {
    await p.selectOption("[data-field=handedness]",side);
    for(const [width,id,status] of [[60,"pd25","supported"],[60,"hds","supported"],[85,"ace","supported"],
        [85,"pd25","supported"],[85,custom,"unavailable"],[110,"aaa","supported"],[110,"a3","gap"]]) {
      await p.locator("[data-field=width]").evaluate((el,w)=>{el.value=w;el.dispatchEvent(new Event("input"))},width);
      await p.selectOption("#held-model",id);
      const label=side+" "+width+" "+id, message=await p.textContent(".hand-seat");
      const result=await p.evaluate(measureGripContacts,{threshold:2.5});
      if(status==="unavailable"){
        assert.match(message,/unavailable/,label);
        assert.equal(result.handSections+result.lightSections,0,label);
        assert.equal(await p.textContent(".extensions"),"",label);
        assert.ok(await p.isHidden(".hand-datum"));
        continue;
      }
      assert.equal(message.includes("gap"),status==="gap",label+" "+message);
      assert.equal(result.opposedContact,status==="supported",label+" "+JSON.stringify(result));
      if(width===85 && id==="ace" && side==="right")
        assert.ok(result.gaps.slice(0,4).every(mm=>mm!==null && mm<2.5),label+" finger gaps "+result.gaps);
      const {tail,head}=result.fingerEdges, {top,bottom}=result.lampEnds;
      assert.ok(Math.abs((top+bottom-width)/2)<.01,label);
      assert.ok(Math.abs((top+bottom-head-tail)/2)<=.5,label);
      assert.ok(await p.isVisible(".hand-datum"));
      const values=(await p.textContent(".extensions")).replaceAll("−","-").match(/[+-]?[\d.]+/g).map(Number);
      assert.ok(Math.abs(values[0]-(top-head))<.056 && Math.abs(values[1]-(tail-bottom))<.056,label);
      assert.equal((await p.evaluate(countCrossingSections)).crossingSections,0,label);
      const pose=await p.evaluate(handIntegrity);
      assert.ok(Object.values(pose.intersections).every(n=>!n),label);
      assert.ok(pose.weldedSeamGapsMm.max<.01 && pose.rigidThumbRatios.min>.99 && pose.rigidThumbRatios.max<1.01,label);
      if(id==="ace") transforms.push(await p.evaluate(()=>{
        const scene=testScenes.find(s=>s.getObjectByName("Calibrated hand"));
        const g=scene.children[0].children[0].geometry;
        return {face:[...g.index.array.slice(0,3)],wrist:g.attributes.position.getX(0),
          lamp:scene.children[1].children[0].matrixWorld.determinant()};
      }));
    }
  }
  const [right,left]=transforms;
  assert.deepEqual(left.face,[right.face[0],right.face[2],right.face[1]]);
  assert.ok(left.wrist*right.wrist<0 && left.lamp>0 && right.lamp>0);
  // Equal extensions at the center cannot expose reversed head and tail labels.
  await p.selectOption("#held-model","ace");
  await p.selectOption("[data-field=alignment]","calibrated");
  for (const [field,value] of [["width",85],["tail",25]]) {
    await p.locator("[data-field="+field+"]").evaluate((el,n)=>{
      el.value=n;
      el.dispatchEvent(new Event("input"));
    },value);
  }
  const {fingerEdges, lampEnds}=await p.evaluate(measureGripContacts,{threshold:2.5});
  const headExtension=lampEnds.top-fingerEdges.head;
  const tailExtension=fingerEdges.tail-lampEnds.bottom;
  assert.ok(Math.abs(headExtension-tailExtension)>5);
  const readings=(await p.textContent(".extensions")).replaceAll("−","-").match(/[+-]?[\d.]+/g).map(Number);
  assert.ok(Math.abs(readings[0]-headExtension)<.056);
  assert.ok(Math.abs(readings[1]-tailExtension)<.056);
});

test("calibrated representative lights are supported only when rendered surfaces oppose", async () => {
  const { chromium } = require("@playwright/test");
  const { pathToFileURL } = require("node:url");
  const browser = await chromium.launch({ channel: "chrome", args: ["--enable-unsafe-swiftshader"] });
  try {
    const page = await checkedPage(browser);
    await page.addInitScript(() => {
      window.testScenes = [];
      window.__THREE_DEVTOOLS__ = new EventTarget();
      window.__THREE_DEVTOOLS__.addEventListener("observe", (event) => {
        if (event.detail.isScene) window.testScenes.push(event.detail);
      });
    });
    await page.goto(pathToFileURL(require("./page-path.cjs")).href);
    await page.locator(".modebar").getByRole("button", { name: "In hand", exact: true }).click();
    const root = page.locator(".hand-layout");
    await root.locator('[data-field="alignment"]').selectOption("calibrated");
    const results = [];
    for (const id of ["a3", "aaa", "ace"]) {
      await root.locator('[data-field="light"]').selectOption(id);
      const result = await page.evaluate(measureGripContacts);
      const text = await root.locator(".hand-seat").textContent();
      results.push({
        id,
        unavailable: text.includes("unavailable"),
        ...result,
        ...(await page.evaluate(countCrossingSections)),
      });
    }
    await root.locator('[data-field="light"]').selectOption("a3");
    await root.evaluate((element) => {
      for (const [field, value] of [
        ["width", 110],
        ["tail", 40],
      ]) {
        const input = element.querySelector('[data-field="' + field + '"]');
        input.value = value;
        input.dispatchEvent(new Event("input"));
      }
    });
    const extreme = await page.evaluate(measureGripContacts);
    const extremeStatus = await root.locator(".hand-seat").textContent();
    console.log(
      "A3 width 110 mm, requested tail 40 mm:",
      JSON.stringify({ status: extremeStatus, ...extreme }),
    );
    if (!extremeStatus.includes("unavailable")) {
      assert.equal(
        extreme.opposedContact,
        true,
        `Extreme fit lacks opposing contact: ${JSON.stringify(extreme)}`,
      );
      assert.equal(
        (await page.evaluate(countCrossingSections)).crossingSections,
        0,
        "Extreme fit penetrates the light",
      );
    }
    await page.close();
    const supported = results.filter((r) => !r.unavailable);
    assert.ok(supported.length > 0, `No representative light was supported: ${JSON.stringify(results)}`);
    for (const result of supported) {
      assert.equal(
        result.opposedContact,
        true,
        `Missing opposing surface contact: ${JSON.stringify(result)}`,
      );
      assert.equal(
        result.crossingSections,
        0,
        `Apparent contact penetrates the light: ${JSON.stringify(result)}`,
      );
    }
  } finally {
    await browser.close();
  }
});
