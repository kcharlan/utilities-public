const { test, before } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");

let actor, duel, pilot, ranks;
before(async () => {
  // Load the browser module as ESM inside the project's CommonJS test suite.
  const source = readFileSync(require.resolve("../src/tactics.js"), "base64");
  ({ actor, duel, pilot, ranks } = await import(
    "data:text/javascript;base64," + source
  ));
});

function match(rank, boss = false) {
  const messages = [],
    shots = [];
  const ctx = {
    rank,
    boss,
    messages,
    effects: [],
    shots,
    kills: 0,
    t: 0,
    guardAt: -Infinity,
    player: actor(0, 100),
    enemy: actor(1, 100),
    key: (code) => code === "KeyL" && ctx.hold,
    damage: () => 1,
    speed: () => 1,
    message: (text) => messages.push(text),
    effect: (name) => ctx.effects.push(name),
    impact() {},
    shoot: (...args) => shots.push(args),
    step(frames, move) {
      if (move) ctx.buffer = { type: move, until: ctx.t + 0.24 };
      for (let i = 0; i < frames; i++) {
        ctx.t += 0.01;
        ctx.buffer = duel(0.01, 0, ctx);
      }
    },
  };
  return ctx;
}

test("a later jab can interrupt an active kick, within its reach and startup advantage", () => {
  for (const [delay, distance, win] of [
    [6, 1, true],
    [12, 1, false],
    [6, 1.5, false],
  ]) {
    const c = match(0);
    c.enemy.x = distance;
    c.enemy.next = "kick";
    c.enemy.wind = 0.01;
    c.step(delay);
    assert.equal(c.enemy.action, "kick");
    c.step(30, "jab");
    // The first clean hit earns a counter only while the other move is starting.
    const bonus = delay === 12 ? 1.2 : 1;
    assert.equal(c.player.hp, win ? 100 : 100 - 16 * 0.8 * bonus);
    assert.equal(c.enemy.hp, win ? 88 : 100);
  }
});

test("every clean hit interrupts a warning and earns counter damage", () => {
  // Warning interruption used to be exclusive to sweep and Nova.
  for (const [move, power] of Object.entries({
    jab: 10,
    sweep: 11,
    uppercut: 19,
    kick: 16,
    special: 35,
  })) {
    const c = match(0);
    c.player.charge = 100;
    c.enemy.next = "kick";
    c.enemy.wind = 0.35;
    c.step(28, move);
    assert.equal(c.enemy.wind, 0, move);
    assert.equal(c.enemy.action, null, move);
    assert.equal(c.enemy.hp, 100 - power * 1.2, move);
    assert.ok(c.enemy.stun > 0);
  }
});

test("a perfect block's 50% counter replaces the startup bonus", () => {
  const c = match(0);
  c.player.counterUntil = 0.6;
  c.enemy.next = "kick";
  c.enemy.wind = 0.01;
  c.step(16, "jab");
  assert.equal(c.enemy.hp, 85);
  assert.equal(c.player.counterUntil, -1);
  assert.equal(c.enemy.action, null);
});

test("same-step hits use the original reach and normal damage even for a double KO", () => {
  for (const hp of [100, 8]) {
    const c = match(0);
    c.enemy.x = 1.35; // Either push would put the other jab out of range.
    c.enemy.hp = c.player.hp = hp;
    c.enemy.next = "jab";
    c.enemy.wind = 0.01;
    c.step(16, "jab");
    assert.equal(c.player.hp, hp - 8);
    assert.equal(c.enemy.hp, hp - 10);
    assert.equal(c.player.contact.distance, 1.35);
    assert.equal(c.enemy.contact.distance, 1.35);
    assert.equal(c.player.contact.t, c.enemy.contact.t);
    assert.ok(c.player.stun > 0 && c.enemy.stun > 0);
  }
});

// Start both moves normally, then align the rival's remaining startup at
// player contact. This isolates the armor boundary from the 10 ms frame grid.
function lateHit(style, attack, move, remaining, hp = 100) {
  const c = match(0, style !== "bruiser");
  c.style = style;
  c.enemy.hp = hp;
  c.enemy.next = attack;
  c.enemy.wind = 0.01;
  c.player.charge = 100;
  c.step(1, move);
  c.enemy.time = c.enemy.duration * 0.55 + remaining + 0.15;
  c.step(15);
  return c;
}

test("only boss kicks and uppercuts absorb a jab in the final 80 ms", () => {
  for (const style of ["warden", "marshal"]) {
    for (const [attack, power] of [
      ["kick", 16],
      ["uppercut", 19],
    ]) {
      const c = lateHit(style, attack, "jab", 0.08);
      assert.equal(c.enemy.hp, 90);
      assert.equal(c.enemy.stun, 0);
      assert.equal(c.enemy.action, attack);
      c.step(10);
      assert.equal(c.player.hp, 100 - (power * 1.38) / 2);
      const early = lateHit(style, attack, "jab", 0.081);
      assert.equal(early.enemy.hp, 88);
      assert.equal(early.enemy.action, null);
      assert.ok(early.enemy.stun > 0);
    }
  }
  for (const [style, attack] of [
    ["bruiser", "uppercut"],
    ["marshal", "jab"],
    ["warden", "sweep"],
  ]) {
    const c = lateHit(style, attack, "jab", 0.04);
    assert.equal(c.enemy.hp, 88);
    assert.equal(c.enemy.action, null);
    assert.ok(c.enemy.stun > 0);
  }
  const ko = lateHit("marshal", "kick", "jab", 0.04, 10);
  assert.equal(ko.enemy.hp, 0);
  ko.step(6);
  assert.equal(ko.player.hp, 100);
});

test("a sweep, heavy hit or Nova interrupts even a late boss kick", () => {
  for (const [move, power] of [
    ["sweep", 11],
    ["kick", 16],
    ["uppercut", 19],
    ["special", 35],
  ]) {
    const c = match(0, true);
    c.player.charge = 100;
    c.enemy.next = "kick";
    c.enemy.wind = 0.06;
    c.step(27, move);
    assert.equal(c.enemy.hp, 100 - power * 1.2, move);
    assert.equal(c.enemy.action, null);
    assert.ok(c.enemy.stun > 0);
    c.step(5);
    assert.equal(c.player.hp, 100);
  }
});

test("only missed kicks, Nova and uppercuts add 120 ms of recovery", () => {
  for (const [move, duration, penalty] of [
    ["jab", 0.32, 0],
    ["sweep", 0.48, 0],
    ["kick", 0.52, 0.12],
    ["special", 0.52, 0.12],
    ["uppercut", 0.56, 0.12],
  ]) {
    const c = match(0);
    c.player.x = -2;
    c.player.charge = 100;
    c.enemy.cool = 3;
    c.step(30, move);
    assert.equal(c.player.contact, null);
    assert.ok(
      Math.abs(c.player.time - (duration - 0.29 + penalty)) < 1e-9,
      move,
    );
  }
  for (const hold of [true, false]) {
    const c = match(0);
    c.enemy.next = "kick";
    c.enemy.wind = 0.01;
    c.hold = hold;
    if (!hold) c.enemy.x = 2;
    c.step(30);
    assert.equal(c.player.hp, hold ? 98.72 : 100);
    assert.ok(Math.abs(c.enemy.time - (hold ? 0.23 : 0.35)) < 1e-9);
    c.hold = false;
    c.enemy.x = 1;
    c.step(16, "jab");
    assert.equal(c.enemy.hp, 90, "punishing recovery has no startup bonus");
  }
});

test("connected strikes share one contact and preserve the distance before knockback", () => {
  for (const move of ["jab", "uppercut", "kick", "sweep"]) {
    const c = match(0);
    c.enemy.cool = 3;
    const contacts = [];
    c.impact = (...args) => contacts.push(args.at(-1));
    c.step(40, move);
    assert.equal(contacts.length, 1);
    const [contact] = contacts;
    assert.equal(contact, c.player.contact);
    assert.equal(contact, c.enemy.reaction);
    assert.equal(contact.move, move);
    assert.equal(contact.distance, 1);
    assert.equal(contact.push, c.enemy.x - 1);
    assert.equal(contact.blocked, false);
  }
  const miss = match(0);
  miss.enemy.x = 2.45;
  miss.step(20, "jab");
  assert.equal(miss.player.contact, null);
  assert.equal(miss.enemy.reaction, undefined);
});

test("named combinations require connected hits within the combo window", () => {
  for (const [moves, label, damage] of [
    [["jab", "jab", "uppercut"], "SKYBREAKER", 20 + 19 * 1.55],
    [["jab", "sweep", "kick"], "FAULT LINE", 21 + 16 * 1.55],
    [["sweep", "uppercut"], "RISING TIDE", 11 + 19 * 1.55],
  ]) {
    const c = match(0);
    c.enemy.cool = 4;
    for (const move of moves) c.step(55, move);
    assert.equal(c.messages.at(-1), label);
    assert.ok(Math.abs(100 - c.enemy.hp - damage) < 1e-6);
  }
  const c = match(0);
  c.enemy.cool = 3;
  c.step(85, "sweep");
  c.step(35, "uppercut");
  assert.equal(c.enemy.hp, 70);
  assert.ok(!c.messages.includes("RISING TIDE"));
});

test("Duelist ripostes a punch in recovery but a sweep gets underneath", () => {
  for (const move of ["jab", "sweep"]) {
    const c = match(0);
    c.style = "duelist";
    c.step(65);
    assert.equal(c.enemy.guard, true);
    c.step(25, move);
    assert.equal(c.enemy.hp, move === "sweep" ? 89 : 100);
    assert.equal(c.enemy.wind > 0, move === "jab");
  }
});

test("Bruiser telegraphs an anti-air uppercut that a low hit interrupts", () => {
  for (const interrupt of [false, true]) {
    const c = match(0);
    c.style = "bruiser";
    c.step(5);
    assert.equal(c.messages[0], "UPPERCUT INCOMING");
    if (interrupt) {
      c.step(27, "sweep");
      assert.equal(c.enemy.wind, 0);
      assert.ok(c.enemy.stun > 0);
    } else {
      c.step(46);
      c.key = (key) => key === "KeyW";
      c.step(42);
      assert.ok(c.player.y > 0.68);
      assert.equal(c.player.hp, 100 - 19 * 0.8);
    }
  }
});

test("Phantom opens low, disengages and closes again for a kick", () => {
  const c = match(0);
  c.style = "phantom";
  c.step(96);
  assert.equal(c.messages[0], "SWEEP INCOMING");
  assert.equal(c.enemy.walk, -1);
  assert.ok(c.enemy.x > 1.4);
  c.step(48);
  assert.equal(c.messages.at(-1), "KICK INCOMING");
});

test("Warden trades guard for a faster second phase at half health", () => {
  const c = match(0, true);
  c.style = "warden";
  c.step(1);
  assert.equal(c.enemy.next, "kick");
  const wind = c.enemy.wind;
  c.step(107);
  assert.equal(c.enemy.guard, true);
  c.enemy.hp = 50;
  c.step(1);
  assert.equal(c.enemy.phase, 2);
  assert.equal(c.enemy.guard, false);
  c.step(54);
  assert.equal(c.enemy.next, "sweep");
  assert.ok(c.enemy.wind > 0 && c.enemy.wind < wind);
  assert.equal(c.messages.filter((m) => m === "WARDEN • RUSH").length, 1);
});

test("held guard takes chip damage, a timed block earns one boosted hit", () => {
  const held = match(0);
  held.hold = true;
  held.guardAt = 0;
  held.step(75);
  assert.equal(held.player.hp, 98.72);
  assert.equal(held.messages.at(-1), "BLOCK");
  assert.equal(held.effects.at(-1), "block");
  assert.equal(held.player.parry, 0);
  for (const wait of [0, 65]) {
    const c = match(0);
    c.step(62);
    c.hold = true;
    c.guardAt = c.t;
    c.step(13);
    assert.equal(c.player.hp, 100);
    assert.equal(c.messages.at(-1), "PERFECT BLOCK");
    assert.ok(c.player.parry > 0 && c.player.parry <= 0.22);
    assert.equal(c.effects.at(-1), "parry");
    assert.ok(c.enemy.stun > 0.5);
    c.hold = false;
    c.step(wait);
    c.step(34, "jab");
    assert.equal(c.player.parry, 0);
    assert.equal(c.enemy.hp, wait ? 90 : 85);
    // The delayed second jab catches a fresh warning after the parry expires.
    assert.equal(c.enemy.wind > 0, Boolean(wait));
    c.step(20, "jab");
    assert.equal(c.player.contact.counterHit, Boolean(wait));
    assert.equal(c.enemy.hp, wait ? 78 : 75);
  }
});

test("higher ranks read repeated jabs earlier and retaliate, mixed moves still chain", () => {
  for (const rank of [1, 2]) {
    const c = match(rank);
    c.enemy.cool = 2;
    for (let i = 0; i < 3 - rank; i++) c.step(35, "jab");
    const hp = c.enemy.hp;
    assert.equal(hp, 100 - 10 * (3 - rank));
    c.step(19, "jab");
    assert.equal(c.enemy.hp, hp);
    assert.ok(c.enemy.wind > 0);
    assert.equal(c.messages.at(-1), "DEFLECT • COUNTER");
    assert.ok(c.enemy.parry > 0 && c.enemy.parry <= 0.22);
    assert.equal(c.effects.at(-1), "parry");
    c.step(45);
    assert.equal(c.enemy.parry, 0);
    assert.equal(c.player.hp, 100 - 8 * ranks[rank].damage);
    const mixed = match(rank);
    mixed.enemy.cool = 2;
    mixed.step(35, "jab");
    mixed.step(28, "kick");
    assert.equal(mixed.enemy.hp, 65.2);
    assert.equal(mixed.messages.at(-1), "COMBO ×2");
  }
});

test("a lined-up pilot signals its break, dodges, then must recover", () => {
  for (const rank of [1, 2]) {
    const c = match(rank),
      reference = match(rank);
    reference.player.x = -6;
    reference.player.y = -3.6;
    const step = (dt) => {
      for (const s of [c, reference]) {
        s.t += dt;
        pilot(dt, s);
      }
    };
    step(1.5);
    assert.equal(c.messages.length, 0);
    const align = () => {
      c.player.x = c.enemy.x;
      c.player.y = c.enemy.y;
      step(0);
    };
    align();
    assert.deepEqual(c.messages, ["BREAK LEFT"]);
    assert.equal(c.enemy.breakIn, 0.4);
    step(0.39);
    assert.equal(c.enemy.x, reference.enemy.x);
    step(0.51);
    assert.ok(c.enemy.x < reference.enemy.x - 1.9);
    step(0.6);
    assert.equal(c.enemy.x, reference.enemy.x);
    align();
    assert.equal(c.messages.length, 1);
    step(c.enemy.breakCool + 0.01);
    align();
    assert.equal(c.messages.length, 2);
  }
});

test("Centurion boss anticipates a third attack but Nova breaks guard", () => {
  for (const move of ["jab", "special"]) {
    const c = match(2, true);
    c.enemy.cool = 3;
    c.step(35, "jab");
    c.step(55, "kick");
    c.player.charge = 100;
    c.step(30, move);
    assert.equal(c.enemy.hp, 65.2 - (move === "jab" ? 1 : 35));
  }
});

test("pilot waits to fire, retains the base path and varies harder patrol volleys", () => {
  for (const rank of [0, 1, 2]) {
    const c = match(rank);
    c.t = 1;
    c.enemy.cool = 0.2;
    pilot(0.1, c);
    assert.equal(c.shots.length, 0);
    assert.equal(c.enemy.x === 4 * Math.sin(0.79), rank === 0);
    assert.equal(c.enemy.y === 2 * Math.sin(0.98), rank === 0);
    for (let turn = 1; turn <= 3; turn++) {
      c.shots.length = 0;
      pilot(c.enemy.cool, c);
      assert.equal(c.shots.length, rank && turn === 4 - rank ? 3 : 1);
    }
  }
});

test("Dreadnought alternates axes, adds diagonal fire and accelerates when hurt", () => {
  for (const rank of [0, 1, 2]) {
    const c = match(rank, true);
    for (let turn = 1; turn <= 3; turn++) {
      c.shots.length = 0;
      const delay = c.enemy.cool;
      if (turn === 3) c.enemy.hp = 40;
      pilot(delay, c);
      assert.equal(c.shots.length, rank === 2 ? 7 : 5);
      const axes = [4, 5].map((i) => c.shots[0][i] !== c.shots.at(-1)[i]);
      assert.deepEqual(axes, [
        turn !== 2,
        turn === 2 || (turn === 3 && rank > 0),
      ]);
      if (turn === 3) assert.ok(c.enemy.cool < delay);
    }
  }
});
test("a Centurion reads repeated jab-kick cycles but a pause breaks the pattern", () => {
  for (const pause of [0, 50]) {
    const c = match(2);
    c.enemy.cool = 6;
    for (const move of ["jab", "kick", "jab"]) {
      c.player.x = c.enemy.x - 1;
      c.step(move === "kick" ? 54 : 36, move);
    }
    c.step(pause);
    c.player.x = c.enemy.x - 1;
    c.step(25, "kick");
    assert.equal(c.enemy.parry > 0, !pause);
    assert.equal(c.enemy.wind > 0, !pause);
  }
});
test("a third distinct move breaks an alternating pattern", () => {
  const c = match(2);
  c.enemy.cool = 6;
  for (const move of ["jab", "kick", "jab", "sweep"]) {
    c.player.x = c.enemy.x - 1;
    c.step(move === "kick" ? 54 : move === "sweep" ? 24 : 36, move);
  }
  assert.equal(c.enemy.parry, 0);
  assert.equal(c.enemy.wind, 0);
  assert.equal(c.messages.at(-1), "BLOCK");
});
