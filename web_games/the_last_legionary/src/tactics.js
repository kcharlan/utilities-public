export const ranks = [
  { name: "Legionary", hp: 1, damage: 1, shield: 0 },
  { name: "Optio", hp: 1.35, damage: 1.3, shield: 3 },
  { name: "Centurion", hp: 1.8, damage: 1.65, shield: 6 },
];

export const clamp = (x, a, b) => Math.max(a, Math.min(x, b));

const moves = {
  jab: {
    key: "J",
    name: "PUNCH",
    time: 0.32,
    reach: 1.36,
    height: 0.68,
    power: 10,
  },
  kick: {
    key: "K",
    name: "KICK",
    time: 0.52,
    reach: 1.62,
    height: 0.68,
    power: 16,
  },
  uppercut: {
    key: "U",
    name: "UPPERCUT",
    time: 0.56,
    reach: 1.34,
    height: 1.15,
    power: 19,
  },
  sweep: {
    key: "I",
    name: "SWEEP",
    time: 0.48,
    reach: 1.7,
    height: 0.35,
    power: 11,
  },
};
const finishers = {
  JJU: "SKYBREAKER",
  JIK: "FAULT LINE",
  IU: "RISING TIDE",
  JK: "COMBO ×2",
};

const styles = {
  duelist: {
    pattern: ["jab", "jab", "kick"],
    speed: 2.2,
    wind: 0.26,
    rest: 0.86,
  },
  bruiser: {
    pattern: ["uppercut", "kick"],
    speed: 1.25,
    wind: 0.62,
    rest: 1.23,
  },
  phantom: {
    pattern: ["sweep", "kick", "sweep", "jab"],
    speed: 2.8,
    wind: 0.29,
    rest: 1.05,
  },
  warden: {
    pattern: ["kick", "uppercut"],
    speed: 1.65,
    wind: 0.48,
    rest: 1.04,
  },
  rush: {
    pattern: ["sweep", "jab", "uppercut"],
    speed: 3.2,
    wind: 0.21,
    rest: 0.64,
  },
};

export function actor(x, hp) {
  return {
    x,
    y: 0,
    vy: 0,
    hp,
    max: hp,
    time: 0,
    duration: 1,
    guard: false,
    parry: 0,
    breakIn: 0,
    breakDir: 0,
    breakCool: 1.4,
    stun: 0,
    walk: 0,
    wind: 0,
    cool: 0,
    combo: -1,
    sequence: "",
    phase: 1,
    roll: 0,
    charge: 0,
    deadTime: 0,
    special: false,
    turns: 0,
    repeats: 0,
    alternating: 0,
    lastAttack: -Infinity,
    counterUntil: -1,
  };
}

function attack(f, type, { player, enemy, speed, message, effect, rank, t }) {
  f.whiff = 0;
  f.weakened = false;
  f.contact = null;
  f.special = type === "special";
  if (f === player) {
    // Waiting or using Nova resets the opponent's read of the sequence.
    const rapid =
      t - f.lastAttack < 0.81 && !f.special && f.lastMove !== "special";
    f.repeats = rapid && f.lastMove === type ? f.repeats + 1 : 0;
    // Count ABAB cycles only. A third distinct move breaks the pattern.
    f.alternating =
      !rapid || f.lastMove === type
        ? 0
        : f.penultimate === type
          ? f.alternating + 1
          : 1;
    f.penultimate = f.lastMove;
    f.lastAttack = t;
    f.lastMove = type;
    f.turns++;
  }
  if (f.special) {
    type = "kick";
    f.charge = 0;
    f.x = Math.min(enemy.x - 0.92, f.x + 0.75);
    message("NOVA STRIKE");
    effect("special");
  }
  f.action = type;
  f.duration = f.time =
    moves[type].time / (f === player ? speed() : 1 + rank * 0.09);
  f.hit = false;
  effect("swing", f.action);
}

const heavy = (action) => action === "kick" || action === "uppercut";
const untilContact = (f) => f.time - f.duration * 0.55;

// The warning is visible before the brief protected part of the animation.
export function momentum(f) {
  if (f.wind > 0 && heavy(f.next)) return "warning";
  if (!f.time || f.hit || !heavy(f.action)) return "";
  if (f.weakened) return "weakened";
  return untilContact(f) <= 0.08 + 1e-9 ? "active" : "warning";
}

// Resolve both reach checks before applying either fighter's knockback.
function connects(f, distance, height) {
  if (f.hit || !f.action || untilContact(f) > 1e-9) return false;
  f.hit = true;
  const move = moves[f.action];
  if (distance <= move.reach && height <= move.height) return true;
  f.sequence = "";
  if (heavy(f.action)) {
    f.whiff = 0.12;
    f.duration += f.whiff;
    f.time += f.whiff;
  }
  return false;
}

function interrupt(f) {
  f.wind = 0;
  f.action = null;
  f.time = 0;
  f.sequence = "";
  f.weakened = false;
}

function strike(f, g, context, distance, trade) {
  const { enemy, boss, rank, t, damage, message, effect, impact, guardAt } =
    context;
  const kick = f.action === "kick",
    cpu = f === enemy;
  const move = moves[f.action];
  // Include a hit exactly on the 660 ms boundary despite frame accumulation.
  const sequence = (f.combo + 1e-9 >= t ? f.sequence : "") + move.key;
  const chain = finishers[sequence] || finishers[sequence.slice(-2)];
  const counter = !cpu && !f.special && f.counterUntil > t;
  const protectedJab =
    !trade && !cpu && boss && f.action === "jab" && momentum(g) === "active";
  const counterHit =
    !trade &&
    !counter &&
    !protectedJab &&
    !f.weakened &&
    (!g.guard || f.special) &&
    (g.wind > 0 || (g.time > 0 && !g.hit));
  let amount =
    (f.special ? 35 : move.power) *
    (chain ? 1.55 : 1) *
    (counter ? 1.5 : counterHit ? 1.2 : 1) *
    (f.weakened ? 0.5 : 1) *
    (cpu ? (boss ? 1.38 : 0.8) * ranks[rank].damage : damage());
  const armored = protectedJab && g.hp > amount;
  if (f.special) g.guard = false;
  if (g.guard) {
    f.sequence = "";
    if (cpu) g.charge = Math.min(100, g.charge + 25);
    if (cpu && t - guardAt <= 0.15) {
      f.time = 0;
      f.stun = 0.6;
      g.counterUntil = t + f.stun;
      amount = 0;
      message("PERFECT BLOCK");
    } else if (!cpu && g.deflect) {
      // Give the player time to release the attack and guard the riposte.
      f.time = 0;
      f.stun = 0.12;
      f.alternating = 0;
      g.next = "jab";
      g.wind = rank === 2 ? 0.18 : 0.25;
      amount = 0;
      message("DEFLECT • COUNTER", g.wind);
    } else {
      amount *= 0.1;
      message("BLOCK");
    }
    if (amount === 0) {
      g.parry = 0.22;
      effect("parry", f.action);
    } else effect("block", f.action);
  } else {
    if (!cpu && !f.special)
      f.charge = Math.min(100, f.charge + (chain ? 45 : 30));
    const low = f.action === "sweep";
    if (armored) {
      g.weakened = true;
    } else {
      g.stun = f.special ? 0.48 : low ? 0.32 : 0.16;
      if (!trade) interrupt(g);
    }
    f.sequence = kick || f.action === "uppercut" ? "" : sequence.slice(-2);
    f.combo = t + 0.66;
    if (counter) {
      f.counterUntil = -1;
      message("COUNTER");
    } else if (armored) message("MOMENTUM · HALF POWER");
    else if (counterHit)
      message(chain ? chain + " · COUNTER HIT" : "COUNTER HIT +20%");
    else if (chain) message(chain);
    effect("hit", f.action);
  }
  const before = g.x;
  g.hp -= amount;
  if (amount)
    g.x = clamp(g.x + (cpu ? -1 : 1) * (kick ? 0.24 : 0.07), -2.45, 2.45);
  // Both poses and the renderer use one contact, even after a parry cancels time.
  f.contact = g.reaction = {
    t,
    move: f.action,
    special: f.special,
    blocked: g.guard,
    parried: g.guard && !amount,
    distance,
    counterHit,
    trade,
    armored,
    push: g.x - before,
    direction: cpu ? -1 : 1,
  };
  impact(before, g.y, 0, t, g.guard ? 0.32 : f.special ? 1.35 : 0.7, f.contact);
}

function rival(dt, context) {
  const { player: p, enemy: e, rank, boss, t, message, style } = context;
  if (style === "warden" && e.phase === 1 && e.hp <= e.max / 2) {
    e.phase = 2;
    e.turns = e.wind = 0;
    e.cool = 0.5;
    message("WARDEN • RUSH", 0.5);
  }
  const plan = styles[e.phase === 2 ? "rush" : style];
  const pace = 1 + rank * 0.17;
  e.cool -= dt;
  e.guard = e.deflect = false;
  const incoming =
    rank &&
    p.time &&
    !p.hit &&
    !p.special &&
    e.x - p.x <= moves[p.action].reach;
  // Skilled rivals can abandon a wind-up against a predictable combo,
  // but cannot cancel an active strike or escape a stun.
  if (
    incoming &&
    !e.time &&
    !e.stun &&
    (p.repeats >= 3 - rank || p.alternating >= (rank === 2 ? 3 : 5))
  ) {
    e.wind = 0;
    e.guard = e.deflect = true;
  } else if (e.wind > 0) {
    e.wind -= dt;
    if (e.wind <= 0) {
      attack(e, e.next, context);
      e.cool = (plan?.rest ?? (boss ? 0.78 : 1.15)) / pace;
    }
  } else if (!e.time && !e.stun) {
    if (incoming && p.turns % (6 - rank - Number(boss)) === 0) {
      e.guard = true;
    } else if (style === "phantom" && e.turns && e.cool > 0.32 / pace) {
      if (e.x - p.x < 1.9 && e.x < 2.45) {
        e.walk = -1;
        e.x = Math.min(2.45, e.x + dt * 3.6);
      }
    } else if (e.x - p.x > 1.14) {
      e.walk = 1;
      e.x -= dt * (plan?.speed ?? (boss ? 2 : 1.45)) * pace;
    } else if (e.cool <= 0) {
      e.next = plan
        ? plan.pattern[e.turns++ % plan.pattern.length]
        : boss
          ? ++e.turns % 3 === 2
            ? "jab"
            : "kick"
          : Math.sin(t) > 0
            ? "kick"
            : "jab";
      e.wind =
        (plan?.wind ?? (boss ? (e.hp < e.max / 2 ? 0.23 : 0.32) : 0.46)) / pace;
      message(moves[e.next].name + " INCOMING", e.wind);
    } else if (style === "duelist") {
      e.guard = e.deflect = e.turns > 0 && !(p.time && p.action === "sweep");
    } else if (plan) e.guard = style === "warden" && e.phase === 1;
    else e.guard = boss && e.cool < 0.34;
  }
}

export function duel(dt, dx, context) {
  const { player: p, enemy: e, key, speed, t } = context;
  let { buffer } = context;
  for (const f of [p, e]) {
    f.time = Math.max(0, f.time - dt);
    f.stun = Math.max(0, f.stun - dt);
    f.walk = 0;
    f.parry = Math.max(0, f.parry - dt);
  }
  p.guard = key("KeyL") && !p.time && !p.stun && !p.y;
  if (!p.stun && !p.guard && !p.time) {
    p.walk = dx;
    p.x = clamp(p.x + dx * dt * 2.55 * speed(), -2.45, e.x - 0.75);
    if (key("KeyW", "ArrowUp") && !p.y) p.vy = 5.3;
    if (buffer && buffer.until >= t) {
      attack(p, buffer.type, context);
      buffer = null;
    }
  }
  p.vy -= 14 * dt;
  p.y = Math.max(0, p.y + dt * p.vy);
  if (!p.y) p.vy = 0;
  rival(dt, context);
  const distance = Math.abs(e.x - p.x),
    height = Math.abs(e.y - p.y);
  const playerHit = connects(p, distance, height);
  const enemyHit = connects(e, distance, height);
  const trade = playerHit && enemyHit;
  if (playerHit) strike(p, e, context, distance, trade);
  if (enemyHit) strike(e, p, context, distance, trade);
  if (trade) {
    interrupt(p);
    interrupt(e);
    context.message("TRADE");
  }
  return buffer;
}

export function pilot(
  dt,
  { player: p, enemy: e, rank, boss, kills, t, shoot, message },
) {
  const z = boss
    ? -19 + 2 * Math.sin(t * 0.73)
    : -15 + 3 * Math.sin(t * 1.3 + kills);
  const phase = t * (1 + rank * 0.1);
  e.x =
    Math.sin(phase * (boss ? 0.55 : 0.79) + kills) * 4 +
    rank * 0.55 * Math.sin(t * 2.8 + kills);
  e.y = Math.sin(phase * 0.98 + kills) * 2 + rank * 0.38 * Math.sin(t * 3.2);
  if (rank) {
    e.breakCool -= dt;
    if (
      e.breakCool <= 0 &&
      Math.hypot(e.x - p.x, e.y - p.y) < (boss ? 2.65 : 1.25)
    ) {
      e.breakDir = e.x >= 0 ? -1 : 1;
      e.breakIn = 0.4;
      e.breakCool = rank === 1 ? 3.4 : 2.6;
      message(e.breakDir < 0 ? "BREAK LEFT" : "BREAK RIGHT", e.breakIn);
    } else if (e.breakDir) {
      // Negative time tracks the one-second excursion back to the flight path.
      e.breakIn -= dt;
      if (e.breakIn <= -1) e.breakDir = e.breakIn = 0;
      else if (e.breakIn < 0) {
        const excursion = Math.sin(Math.PI * e.breakIn) ** 2;
        const distance = (boss ? 2.8 : 1.6) + rank * 0.4;
        e.x = clamp(e.x + e.breakDir * distance * excursion, -5.8, 5.8);
      }
    }
  }
  e.cool -= dt;
  if (e.cool <= 0) {
    e.turns++;
    const vertical = e.turns % 2 === 0;
    const diagonal = rank && e.turns % 3 === 0;
    const spread = boss
      ? 2 + Number(rank === 2)
      : rank && e.turns % (4 - rank) === 0
        ? 1
        : 0;
    for (let i = -spread; i <= spread; i++)
      shoot(
        true,
        e.x,
        e.y,
        z,
        ((p.x - e.x) * 12) / -z + (vertical && !diagonal ? 0 : i * 1.55),
        ((p.y - e.y) * 12) / -z + (vertical || diagonal ? i * 1.45 : 0),
      );
    e.cool =
      (boss ? (e.hp < e.max / 2 ? 0.68 : 0.84) : 1.4) / (1 + rank * 0.17);
  }
  return z;
}
