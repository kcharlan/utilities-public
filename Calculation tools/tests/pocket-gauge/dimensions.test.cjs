const {test} = require("node:test");
const assert = require("node:assert/strict");
const {readFileSync} = require("node:fs");
const {resolve} = require("node:path");
const {pathToFileURL} = require("node:url");
const {chromium} = require("@playwright/test");
const {checkedPage, emulate, idle, resize} = require("./browser-page.cjs");
const file = require("./page-path.cjs");
const fixtures = {
  a3:[57.5,15.6,15.6], aaa:[81.5,14.5,14.5], e12:[81.5,19.3,17.4],
  e05:[91.35,20,17], pd25:[92,24,24], hds:[94,25.4,20.8], ace:[106,26.6,24.6],
  pd35r:[136,25.4,23.2], pd36r:[140.7,26.5,25.5], pd40r:[138,33.2,26]
};
const ids = Object.keys(fixtures);

test("Exterior integration follows the modeled barrel, shoulder and bezel without double counting",()=>{
  const html=readFileSync(file,"utf8");
  const source=html.slice(html.indexOf("const lightProfiles = {"),html.indexOf("function buildProfileLight("));
  const integrate=new Function(source+"\nreturn profileMeasurements;")();
  const cylinder=integrate({badge:"C1",length:100,head:20,body:20});
  const stepped=integrate({badge:"C2",length:100,head:40,body:20});
  assert.ok(Math.abs(cylinder.volume-10*Math.PI)<1e-8);
  assert.ok(Math.abs(cylinder.footprint-20)<1e-8);
  assert.ok(Math.abs(stepped.volume-17.5*Math.PI)<1e-8);
  assert.ok(Math.abs(stepped.footprint-25)<1e-8);
  // A flared 33.2 mm head must add bulk relative to a straight 26 mm body.
  const rotary=integrate({id:"pd40r",fullSizePD:true,length:138,head:33.2,body:26});
  assert.ok(rotary.volume>80 && rotary.volume<95);
  assert.ok(rotary.footprint>37 && rotary.footprint<42);
});

test("Loaded weights, relative chart, object references and quarter advice agree when swapped",async t=>{
  const browser=await chromium.launch({channel:"chrome",args:["--enable-unsafe-swiftshader"]});
  t.after(()=>browser.close());
  const p=await checkedPage(browser,{reducedMotion:"reduce"});
  p.setDefaultTimeout(6000);
  await p.goto(pathToFileURL(file).href);
  await p.waitForSelector("body[data-ready=true]");
  assert.deepEqual(await p.locator("#measurements [data-dimension=weight] > :first-child").allTextContents(),
    ["≈ 23.1 g","≈ 26.5 g","53.9 g","63.8 g","78 g","102 g","102.3 g","140 g","167 g","≈ 189.5 g"]);
  await p.click("#carry-chart summary");
  const rows=p.locator("#carry-rows .carry-row");
  await rows.first().waitFor();
  assert.equal(await rows.count(),10);
  const fraction=row=>row.locator("i").evaluate(i=>parseFloat(i.style.width)/100);
  // Plan table: carry totals. A reference always exists, so each row states its total instead of a total-weight bar.
  assert.deepEqual(await p.locator("#carry-rows .carry-total").allTextContents(),
    ["4.1","4.7","9.5","11.3","13.8","18","18","24.7","29.5","33.4"].map(n=>"≈ "+n+" quarters total"));
  await p.check("#measure-pd25 [type=radio]");
  assert.match(await rows.nth(6).innerText(),/31.2%/);
  assert.match(await rows.nth(6).innerText(),/\+4.3 quarters/);
  assert.match(await rows.nth(0).innerText(),/−9.7 quarters/);
  assert.equal(await rows.nth(0).locator(".lighter").count(),1);
  await p.selectOption("#carry-unit","custom");
  await p.fill("#carry-custom","24.3");
  assert.match(await rows.nth(6).innerText(),/\+1 object/);
  await p.selectOption("#carry-unit","phone");
  assert.match(await rows.nth(6).innerText(),/\+0.12 phones/);
  await p.click("[data-sort=weight]");
  await p.click("[data-sort=weight]");
  assert.match(await rows.first().innerText(),/PD40R/);
  await p.click("#row-pd25 .isolate");
  await p.check("#visible-only");
  assert.equal(await rows.count(),1);
  await p.click("[data-mode=overlay]");
  await p.selectOption("#pair-reference","pd25"); // Plan table: selector swap
  await p.selectOption("#pair-comparison","ace"); // Plan table: selector swap
  const pair=p.locator(".weight-pair");
  assert.match(await pair.innerText(),/\+24.3 g · \+31.2%/);
  assert.ok(Math.abs(await fraction(pair.locator(".carry-row").first())-78/102.3)<1e-5);
  assert.equal(await pair.locator(".coin-stack i").count(),4);
  const advice=await pair.locator("p").innerText();
  assert.match(advice,/E with 4 U.S. quarters.*G/);
  await p.click("#pair-swap"); // Plan table: selector swap
  assert.equal(await pair.locator("p").innerText(),advice);
  assert.match(await pair.innerText(),/−24.3 g · −23.8%/);
  await p.selectOption("#pair-comparison","hds"); // Plan table: selector swap
  assert.match(await pair.innerText(),/less than half/);
  assert.equal(await pair.locator(".coin-stack").count(),0);
  await p.click("[data-mode=hand]");
  assert.match(await p.innerText(".grip-summary"),/102 g/);
  await p.click("[data-unit=in]");
  assert.match(await p.innerText(".grip-summary"),/3.6 oz/);
});
const approximate = (id,i) => id === "e05" && i === 1 || id === "hds" && i === 2;
function expected(id,ref,i,unit) {
  const mm = fixtures[id][i], base = fixtures[ref][i];
  const absolute = (unit === "mm" ? mm : (mm/25.4).toFixed(2))+" "+unit;
  const sign = mm > base ? "+" : "−";
  const change = Math.abs(mm-base);
  // The ACE and PD36R heads differ by 0.1 mm, below the inch display precision.
  const amount = Number((unit === "mm" ? change : change/25.4).toFixed(2)) || "<0.01";
  const percentage = (change*100/base).toFixed(1);
  return [(approximate(id,i) ? "≈ " : "")+absolute,
    (approximate(id,i)||approximate(ref,i) ? "≈ " : "")+
      (mm === base ? "Same · "+absolute : sign+amount+" "+unit+" · "+sign+percentage+"%")];
}

test("Dimension agreement distinguishes raw equality from signed subprecision changes", () => {
  const html = readFileSync(file,"utf8");
  // Stop before catalog DOM initialization, which now precedes Iv.
  const block = html.slice(html.indexOf("const inUnits ="),html.indexOf("const searchInput ="));
  const diff = new Function("hs",block+"\nreturn dimensionDifference;");
  const measure = (length,unit="mm") => diff(unit)({length},{length:100},"length").text;
  assert.equal(measure(100),"Same · 100 mm");
  assert.equal(measure(100+1e-11),"+<0.01 mm · +<0.1%");
  assert.equal(measure(99.996),"−<0.01 mm · −<0.1%");
  assert.equal(measure(100.006),"+0.01 mm · +<0.1%");
  assert.equal(measure(99.88,"in"),"−<0.01 in · −0.1%");
  assert.equal(measure(100.13,"in"),"+0.01 in · +0.1%");
});

for (const fallback of [false,true]) test("Dimension agreement for all pairs, units, sort, filter and actions with "+
    (fallback ? "Renderer fallback" : "WebGL"), async t => {
  const browser = await chromium.launch({channel:"chrome",args:[fallback?"--disable-webgl":"--enable-unsafe-swiftshader"]});
  t.after(() => browser.close());
  const page = await checkedPage(browser,{reducedMotion:"reduce",hasTouch:true});
  page.setDefaultTimeout(6000);
  await page.goto(pathToFileURL(file).href);
  const ready = () => page.waitForSelector("body[data-ready=true]");
  await ready();
  if (fallback) assert.deepEqual(await page.evaluate(() => ["webgl","webgl2"].map(
    type => document.createElement("canvas").getContext(type) === null)),[true,true]);
  const order = () => page.locator("#measurements tr:visible").evaluateAll(rows => rows.map(row=>row.id.slice(8)));
  assert.deepEqual(await order(),ids);
  // The object selector always has a default option. No sorts start selected.
  assert.equal(await page.locator(".data [aria-sort]").count(),0);
  // Plan table: the reference radio shows the pair's reference, so exactly one starts checked.
  assert.deepEqual(await page.locator(".data input:checked").evaluateAll(inputs=>inputs.map(input=>input.value)),["aaa"]);
  const carryDiffs = new Map();
  const radio = id => page.locator("#measure-"+id+" input[type=radio]");
  const baseline = "ace";
  for (const unit of ["mm","in"]) {
    await page.click("[data-unit="+unit+"]");
    assert.deepEqual(await page.locator("[data-sort] span").allTextContents(),
      [...Array(3).fill("("+unit+")"),...(unit==="mm"?["(g)","(cm³)","(cm²)"]:["(oz)","(in³)","(in²)"])]);
    for (const ref of ids) {
      await radio(ref).check();
      const values = await page.locator("#measurements tr").evaluateAll(rows => rows.map(row =>
        [...row.querySelectorAll("[data-dimension]")].map(cell=>[...cell.children].map(el=>el.textContent))));
      assert.deepEqual(values.map(row=>row.slice(0,3)),ids.map(id=>[0,1,2].map(i=>expected(id,ref,i,unit))),ref+" "+unit);
      for (const [i,row] of values.entries()) {
        assert.equal(row.length,6);
        const carry = row.slice(3).map(([absolute,diff])=>{
          assert.doesNotMatch(absolute+diff,/NaN|undefined|Infinity|—/);
          assert.equal(diff.includes("Same"),ids[i]===ref);
          return diff;
        });
        if (unit==="in") carryDiffs.set(ref+":"+ids[i],carry);
      }
    }
  }
  await radio(baseline).check();
  assert.equal(await page.locator(".bench-selected").count(),0); // Plan table: no [data-pair] to assert
  await page.click('.modebar [data-mode=overlay]');
  for (const ref of fallback ? ids : ["e05"]) {
    await page.selectOption("#pair-reference",ref); // Plan table: selector swap
    for (const id of (fallback ? ids : ["hds"]).filter(id=>id!==ref)) {
      await page.selectOption("#pair-comparison",id); // Plan table: selector swap
      assert.deepEqual(await page.locator(".overlay-diffs td").allTextContents(),
        [...[0,1,2].map(i=>expected(id,ref,i,"in")[1]),...carryDiffs.get(ref+":"+id)]);
    }
  }
  // Plan table: the radio follows #pair-reference, then the baseline is chosen again for the steps below.
  assert.equal(await radio(fallback ? ids.at(-1) : "e05").isChecked(),true);
  await page.click('.modebar [data-mode=bench]');
  await radio(baseline).check();
  await page.locator("#measure-e05 [data-dimension=head] .estimate").press("Enter");
  assert.match(await page.innerText("#info"),/estimated from its 20 mm tail/);
  await page.keyboard.press("Escape");
  assert.equal(await page.locator("#measure-e05 .estimate:focus").count(),1);
  // Plan table: [data-pair] step removed.
  assert.equal(await page.locator(".bench-selected").count(),0);
  await page.locator("#measure-hds").press("Space");
  assert.equal(await page.locator("#row-hds.bench-selected").count(),1);
  await page.tap("[data-sort=length]");
  assert.equal(await page.locator(".data [aria-sort]").getAttribute("aria-sort"),"ascending");
  await page.tap("[data-sort=length]");
  assert.deepEqual(await order(),["pd36r","pd40r","pd35r","ace","hds","pd25","e05","aaa","e12","a3"]);
  assert.equal(await page.locator(".data [aria-sort]").getAttribute("aria-sort"),"descending");
  await page.click("[data-sort=head]");
  assert.deepEqual(await order(),["aaa","a3","e12","e05","pd25","hds","pd35r","pd36r","ace","pd40r"]);
  await page.click("#catalog-order");
  assert.deepEqual(await order(),ids);
  await page.click("#row-ace .eye");
  await page.check("#visible-only");
  assert.deepEqual(await order(),ids.filter(id=>id!=="ace"));
  assert.match(await page.innerText("#reference-context"),/PD26R ACE.*hidden/);
  assert.equal(await page.innerText("#measure-a3 [data-dimension=length] .difference"),expected("a3","ace",0,"in")[1]);
  assert.equal(await page.locator("#measure-a3 [data-dimension=length]").evaluate(cell =>
    Number(cell.style.getPropertyValue("--ratio"))),57.5/140.7);
  await page.uncheck("#visible-only");
  await page.click("#measure-ace [data-dimension=head]");
  assert.equal(await page.locator("#row-ace.bench-selected").count(),1);
  // Plan table: no [data-pair] state to assert.
  await page.reload();
  await ready();
  assert.equal(await radio("ace").isChecked(),true);
  await page.click("#row-hds .isolate");
  await page.click("#row-hds .eye");
  await page.check("#visible-only");
  assert.deepEqual(await order(),[]);
  await page.click("#dimension-empty button");
  assert.deepEqual(await order(),ids);
  assert.equal(await page.innerText("#count"),"0 of 10");
  // Plan table: #clear-reference removed; a reference always exists.
  await radio("hds").check();
  await page.click("#show-all");
  for (const colorScheme of ["light","dark"]) {
    await emulate(page, {colorScheme});
    for (const [width,height] of [[1440,900],[1024,768],[390,844],[320,568],[844,390]]) {
      await resize(page, width, height);
      await page.locator(".data").evaluate(section=>section.scrollIntoView());
      await idle(page);
      const layout = await page.locator(".tablewrap").evaluate(box=>{
        box.scrollTop=500;
        const offset = box.querySelector("th").getBoundingClientRect().top-box.getBoundingClientRect().top;
        box.scrollTop=0;
        return [document.documentElement.scrollWidth,offset,box.scrollWidth>box.clientWidth];
      });
      assert.equal(layout[0],width);
      assert.ok(Math.abs(layout[1])<=2);
      if (width<400) {
        assert.ok(layout[2]);
        await page.locator(".tablewrap").evaluate(box => box.scrollLeft=box.scrollWidth);
        assert.equal(await page.locator("#measure-ace [data-dimension=body]").evaluate(
          cell=>getComputedStyle(cell,"::before").content),'"G"');
        assert.equal(await page.locator("#measure-ace .key").isVisible(),true);
      }
      await idle(page);
      if (process.env.ASTRA_CAPTURES && !fallback)
        await page.screenshot({path:resolve(process.env.ASTRA_CAPTURES,"dimensions-"+colorScheme+"-"+width+".png")});
      await page.locator(".tablewrap").evaluate(box=>box.scrollLeft=0);
    }
  }
});
