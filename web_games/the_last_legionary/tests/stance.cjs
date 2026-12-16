const { test } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("playwright");
const { buildSync } = require("esbuild");

test("short and long strikes adjust reach, leave head clearance and keep the supporting foot down", async () => {
  const bundle = buildSync({
    stdin: {
      contents: `
      import {Scene,Box3,Vector3} from "three";
      import {fighter} from "./src/fighters";
      import {actor} from "./src/tactics";
      import {response,strikePhase} from "./src/reactions";
      import {updateContacts} from "./src/contact";
      import {PointLight} from "three";
      export function exchanges(){
        const scene=new Scene(), flash=new PointLight();
        const p=actor(0,100), e=actor(1.3,100);
        p.action=e.action=null;
        p.contact=e.reaction={move:"jab",t:1,trade:true,direction:1,push:0,distance:1.3};
        e.contact=p.reaction={...p.contact,direction:-1};
        fighter(scene,false,false,"duel")(p,1,1.3,e);
        fighter(scene,true,false,"duel")(e,1,1.3,p);
        scene.userData={contacts:[p.contact,e.contact],drops:[]};
        updateContacts(scene,flash,1);
        const jab=flags=>response({reaction:{move:"jab",push:0,t:1,...flags}},1.045);
        const miss=time=>strikePhase({duration:.52,time,whiff:.12,action:"kick"},1);
        return {points:[p.contact.point.x,e.contact.point.x],states:[p.action,p.time,e.action,e.time],
          phases:[1,1.016,1.08,1.13].map(t=>strikePhase(p,t)),
          drops:scene.userData.drops.length,kick:flash.userData.kick,
          armored:jab({armored:true}),normal:jab({}),counter:jab({counterHit:true}),
          miss:[miss(.34),miss(.17),miss(.001),miss(0)]};
      }
      export function poses(){
        const scene=new Scene(), left=fighter(scene,false,false,"duel"),right=fighter(scene,true,false,"duel");
        const rows=[];
        const center=name=>scene.getObjectByName(name).getWorldPosition(new Vector3());
        for (const move of ["jab","kick","uppercut","sweep"]){
          for(const d of [.75,1.3]){
            const p=actor(0,100),e=actor(d,100);
            p.action=move;p.time=.55;
            p.contact=e.reaction={t:1,move,push:.07,distance:d};
            e.x+=.07;
            left(p,1,d+.07,e);right(e,1,d+.07,p);
            scene.updateMatrixWorld(true);
            const gap=center("opponent-head").x-center("player-head").x;
            const floor=new Box3().setFromObject(scene.getObjectByName("rear-boot"),true).min.y;
            rows.push({move,d,gap,floor,x:p.contact.point.x,peak:response(e,1.08,p),end:response(e,1.6,p)});
          }
        }
        const parried={action:"jab",time:0,contact:{move:"jab",t:2,parried:true}};
        return {rows,catchPose:strikePhase(parried,2),rest:strikePhase(parried,2.2)};
      }`,
      resolveDir: process.cwd(),
    },
    bundle: true,
    write: false,
    globalName: "combat",
  });
  const browser = await chromium.launch({ channel: "chrome" });
  try {
    const page = await browser.newPage();
    await page.addScriptTag({ content: bundle.outputFiles[0].text });
    const { rows, catchPose, rest } = await page.evaluate(() => combat.poses());
    const exchange = await page.evaluate(() => combat.exchanges());
    assert.deepEqual(exchange.states, [null, 0, null, 0]);
    assert.deepEqual(exchange.phases.slice(0, 2), [0.45, 0.45]);
    assert.ok(exchange.phases[2] > 0.45 && exchange.phases[2] < 1);
    assert.equal(exchange.phases[3], 0);
    assert.ok(
      exchange.points[0] > 0.9 && exchange.points[1] < 0.4,
      JSON.stringify(exchange.points),
    );
    assert.equal(exchange.drops, 22);
    assert.equal(exchange.kick, 0);
    assert.ok(exchange.armored.hurt > 0 && exchange.armored.hurt < 0.25);
    assert.ok(exchange.counter.nod > exchange.normal.nod);
    assert.deepEqual(
      exchange.miss.map((x) => +x.toFixed(3)),
      [0.45, 0.725, 0.998, 0],
    );
    assert.equal(catchPose, 0.45);
    assert.equal(rest, 0);
    for (const [i, row] of rows.entries()) {
      const { move, d, gap, floor, x, peak, end } = row;
      assert.ok(gap > 0.23, move + " head clearance " + gap);
      assert.ok(Math.abs(floor) < 0.01, move + " support height " + floor);
      assert.ok(Number.isFinite(x));
      if (d > 1) assert.ok(x > rows[i - 1].x + 0.25, move + " reach");
      assert.equal(end.hurt, 0);
      assert.equal(Math.abs(end.offset), 0);
      if (move === "sweep") assert.ok(peak.stumble > 0.5);
      else if (move === "kick") assert.ok(peak.pitch < 0);
      else assert.ok(peak.nod > 0);
    }
  } finally {
    await browser.close();
  }
});

test("idle stances plant both soles and leave room for the opponent at minimum spacing", async () => {
  const bundle = buildSync({
    stdin: {
      contents: `
        import { Scene, Box3 } from "three";
        import { fighter } from "./src/fighters.js";
        import { actor } from "./src/tactics.js";
        import { stages } from "./src/campaign.js";
        export function measure() {
          return stages.filter(stage=>!stage.flight).map(stage=>{
            const feet = [false,true].map(enemy=>{
              const scene = new Scene();
              const pose = fighter(scene,enemy,stage.boss,stage.mode);
              pose(actor(enemy ? .75 : 0,100),.4,.75);
              scene.updateMatrixWorld(true);
              const boxes = ["lead-boot","rear-boot"].map(name=>
                new Box3().setFromObject(scene.getObjectByName(name),true));
              return {soles:boxes.map(box=>box.min.y),toe:enemy?boxes[0].min.x:boxes[0].max.x};
            });
            return {mode:stage.mode,gap:feet[1].toe-feet[0].toe,soles:feet.flatMap(f=>f.soles)};
          });
        }`,
      resolveDir: process.cwd(),
    },
    bundle: true,
    write: false,
    globalName: "stance",
  });
  const browser = await chromium.launch({ channel: "chrome" });
  try {
    const page = await browser.newPage();
    await page.addScriptTag({ content: bundle.outputFiles[0].text });
    const results = await page.evaluate(() => stance.measure());
    assert.equal(results.length, 6);
    for (const { mode, gap, soles } of results) {
      assert.ok(gap > 0, mode + " toe clearance " + gap);
      for (const height of soles)
        assert.ok(Math.abs(height) < 0.01, mode + " floor distance " + height);
    }
  } finally {
    await browser.close();
  }
});
