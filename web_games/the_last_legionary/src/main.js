import credits from "../CREDITS.txt";
import threeLicense from "../three-license.txt";
import barlowLicense from "../barlow-license.txt";
import rajdhaniLicense from "../rajdhani-license.txt";
import scanLicense from "../assets/faces/LeePerrySmith_License.txt";
import hardwareLicense from "../assets/capital/parts/License.txt";
import { inspect } from "./inspect";
import { victory } from "./victory";
import { pulseImpact } from "./pulse";
import { carrierScreen, repairPercent } from "./missions";
let carrier, pulseUntil;
import {
  stages,
  forks,
  boosts,
  nextCheckpoint,
  isPermanent,
  chapters,
  chapterChoice,
} from "./campaign";
let stage, mission, boost;
import { actor, duel, pilot, ranks, clamp, momentum } from "./tactics";
import { unlock, music, effect, setMix, intensity } from "./audio";
import * as world from "./world";
const $ = (s) => document.querySelector(s),
  main = $("main"),
  hud = $("#hud");
const upgrades = [
  ["Overdrive", "Deal 30% more damage"],
  ["Reinforced armor", "Gain 40 maximum health"],
  ["Reflex boost", "Move and attack 20% faster"],
];
const icons = [
  "M5 3L20 12 5 21Z",
  "M3 7Q4 4 9 6H15Q20 4 21 9L23 17Q22 22 17 17L15 15H9L7 17Q2 22 1 17ZM6 10H10M8 8V12M16 11H16.2M19 9H19.2",
  "M2 5H22V19H2ZM6 9h.2m3.8 0h.2m3.8 0h.2m3.8 0h.2M6 12h.2m3.8 0h.2m3.8 0h.2m3.8 0h.2M8 15.5h8",
];
const svg = (d) => '<svg viewBox="0 0 24 24"><path d="' + d + '"/></svg>';
const crest =
  '<svg class="crest" viewBox="0 0 150 37" style="stroke:none"><path d="M0 5H56L64 14H13ZM18 17H64L71 25H32ZM150 5H94L86 14H137ZM132 17H86L79 25H118ZM75 0L87 6L75 35L63 6ZM75 6L71 9L75 20L79 9Z" fill-rule="evenodd"/></svg>';
let state,
  index,
  practice,
  level,
  perks,
  loadout,
  flight,
  boss,
  t,
  player,
  enemy,
  visuals,
  shots,
  kills,
  clock,
  callTime,
  back,
  buffer;
const keys = new Set();
let musicOn = true,
  fxOn = true,
  ending = 0;
try {
  [musicOn, fxOn] = JSON.parse(localStorage.getItem("legionary.audio")) ?? [
    true,
    true,
  ];
} catch {}
let rank = 0,
  guardAt = -Infinity,
  wing = [],
  arrival = 0;
const saveKey = "legionary.v1";
function saved() {
  try {
    return JSON.parse(localStorage.getItem(saveKey));
  } catch {
    return null;
  }
}
function save(data) {
  try {
    localStorage.setItem(
      saveKey,
      JSON.stringify(data ? { ...data, rank } : null),
    );
  } catch {
    message("Save unavailable", 2);
  }
}
window.addEventListener("pointerdown", unlock);
window.addEventListener("keydown", unlock);
function sound() {
  setMix(musicOn, fxOn);
  try {
    localStorage.setItem("legionary.audio", JSON.stringify([musicOn, fxOn]));
  } catch {}
  for (const [id, on, label, icon] of [
    [
      "music",
      musicOn,
      "music",
      "M9 17V5L20 3V15M9 8L20 6M9 17a3 3 0 1 1-6 0a3 3 0 1 1 6 0M20 15a3 3 0 1 1-6 0a3 3 0 1 1 6 0",
    ],
    [
      "sound",
      fxOn,
      "effects",
      "M3 9H7L12 5V19L7 15H3ZM16 9Q19 12 16 15M19 5Q26 12 19 19",
    ],
  ]) {
    const b = $("#" + id);
    b.innerHTML = svg(icon + (on ? "" : "M3 3L22 22"));
    b.title = b.ariaLabel =
      (on ? "Mute " : "Enable ") + label + (id === "music" ? " (M)" : " (N)");
    b.setAttribute("aria-pressed", on);
  }
}
$("#music").onclick = () => {
  musicOn = !musicOn;
  sound();
};
$("#sound").onclick = () => {
  fxOn = !fxOn;
  sound();
  effect("select");
};
$("#full").onclick = () =>
  document.fullscreenElement
    ? document.exitFullscreen()
    : document.documentElement.requestFullscreen?.();
sound();
function select(i) {
  const buttons = main.querySelectorAll("nav button");
  index = (i + buttons.length) % buttons.length;
  buttons.forEach((b, j) => b.classList.toggle("active", index === j));
  if (main.scrollHeight > main.clientHeight)
    buttons[index].scrollIntoView({ block: "nearest" });
}
function menu(title, desc, items, escape = home) {
  state = "menu";
  keys.clear();
  $("#tools").hidden = false;
  back = escape;
  main.className = title ? "panel" : "";
  main.innerHTML =
    (title
      ? "<section><h2>" + title + "</h2><p>" + desc + "</p>"
      : '<div class="home"><h1>' +
        crest +
        "<small>The Last</small><span>Legionary</span></h1>") +
    "<nav></nav>" +
    (title
      ? "</section>"
      : "</div><footer><span><kbd>↑</kbd><kbd>↓</kbd> Navigate</span><span><kbd>Enter</kbd> Select</span><span><kbd>M</kbd> Music</span></footer>");
  items.forEach(([label, fn, icon], i) => {
    const button = document.createElement("button");
    button.innerHTML = (icon != null ? svg(icons[icon]) : "") + label;
    button.onpointermove = button.onfocus = () => select(i);
    button.onclick = () => {
      effect("select");
      fn();
    };
    $("nav").append(button);
  });
  select(0);
}
function home() {
  music("menu");
  hud.innerHTML = "";
  $("canvas").hidden = true;
  $("#tools").hidden = false;
  $("#sky").className = "";
  $("#sky").style.filter = "";
  const checkpoint = saved();
  const fresh = () => chooseRank(0, false);
  const items = [
    [
      "New campaign",
      checkpoint
        ? () =>
            menu(
              "Restart campaign?",
              "Your current checkpoint will be replaced when you launch.",
              [
                ["Keep save", home],
                ["Restart", fresh],
              ],
            )
        : fresh,
      0,
    ],
    ["Training", training, 1],
    ["Controls", controls, 2],
  ];
  if (checkpoint)
    items.unshift([
      "Continue",
      () => {
        rank = ranks[checkpoint.rank] ? checkpoint.rank : 0;
        resumeCheckpoint(checkpoint);
      },
      0,
    ]);
  menu("", "", items, () => {});
}
function training() {
  music("menu");
  $("canvas").hidden = true;
  $("#sky").className = "";
  menu(
    "Training",
    "Practice any challenge with standard gear. Campaign progress stays intact.",
    [
      ...stages.map(({ name, flight }, i) => [
        (flight ? "Flight · " : "Duel · ") + name,
        () => chooseRank(i, true),
      ]),
      ["Back", home],
    ],
  );
  main.classList.add("training");
}
function resumeCheckpoint(data) {
  boost = data.boost;
  const choice = chapterChoice(data);
  if (choice == null) return begin(data.level, data.perks, false);
  const { brief, destinations } = forks[choice];
  $("canvas").hidden = true;
  $("#sky").className = "";
  music("menu");
  menu(
    "Choose your route",
    "<strong>Chapter " +
      (choice + 2) +
      " / 4 · " +
      chapters[choice + 1] +
      "</strong><br>" +
      brief,
    destinations.map((id) => {
      const air = stages[id],
        ground = stages[id - 1];
      return [
        "<b>Flight · " +
          air.name +
          "</b>" +
          ground.name +
          "<span>" +
          air.objective +
          "<br>Then face " +
          ground.target +
          "</span>",
        () => begin(id, data.perks, false, () => resumeCheckpoint(data)),
      ];
    }),
  );
  main.classList.add("routes");
  main
    .querySelectorAll("button")
    .forEach((b, i) => b.classList.add(stages[destinations[i] - 1].mode));
}
function chooseRank(i, train) {
  boost = undefined;
  const leave = train ? training : home;
  const descriptions = [
    "Original combat pacing and unshielded ships",
    "Reactive guards and three-hit ship shields",
    "Adaptive counters and six-hit ship shields",
  ];
  menu(
    "Choose your rank",
    (train ? stages[i].name : "Campaign") + " · Target difficulty",
    [
      ...ranks.map(({ name }, r) => [
        name +
          " · " +
          ["Easy", "Medium · 2×", "Hard · 4×"][r] +
          "<span>" +
          descriptions[r] +
          "</span>",
        () => {
          rank = r;
          begin(i, [], train, () => chooseRank(i, train));
        },
      ]),
      ["Back", leave],
    ],
    leave,
  );
  main.querySelector("section").classList.add("ranks");
}
const help = (air) =>
  air
    ? "<kbd>W A S D</kbd> Steer &nbsp; <kbd>Space</kbd> Fire &nbsp; <kbd>Shift</kbd> Evade"
    : "<kbd>A D</kbd> Move <kbd>W</kbd> Jump <kbd>J</kbd> Punch <kbd>K</kbd> Kick <kbd>U</kbd> Uppercut <kbd>I</kbd> Sweep <kbd>L</kbd> Block";
function controls() {
  menu(
    "Controls",
    "<strong>Hand-to-hand</strong><br>" +
      help(false) +
      "<br>Combos · J K &nbsp; / &nbsp; J J U Skybreaker &nbsp; / &nbsp; J I K Fault Line &nbsp; / &nbsp; I U Rising Tide." +
      "<br>Either fighter can interrupt a wind-up for +20% damage. Tap L just before impact to parry and counter for +50% instead. Simultaneous hits deal full damage without a counter bonus. Double KO means a rematch." +
      "<br>Hits and blocks charge F for a guard-breaking Nova strike. Miss a kick, uppercut or Nova and recovery takes 120 ms longer." +
      "<br><strong>Momentum</strong> · In the last 80 ms of Sol’s or Voss’s kick or uppercut, J deals full damage but only halves the incoming hit. Stop it with I, K, U or Nova.<br><br><strong>Starfighter</strong><br>" +
      help(true) +
      "<br>Hold fire for continuous shots. Evade grants brief immunity and recharges in two seconds. Land hits to charge F for a pulse that clears hostile shots and hits with the power of seven rounds.<br><br>Arrows move. P pauses for inspection. Esc opens the pause menu. M toggles music, N toggles effects.",
    [["Back", home]],
  );
  const section = main.querySelector("section");
  const heading = document.createElement("h3");
  heading.textContent = "Credits and licenses";
  section.append(heading);
  for (const text of [
    credits, threeLicense, barlowLicense, rajdhaniLicense, scanLicense, hardwareLicense,
  ]) {
    const notice = document.createElement("pre");
    notice.textContent = text;
    section.append(notice);
  }
}
function begin(i, p, train, leave = train ? training : home) {
  level = i;
  perks = p;
  loadout = equipment(p, boost);
  practice = train;
  stage = stages[i];
  flight = stage.flight;
  boss = stage.boss;
  music("menu");
  $("canvas").hidden = true;
  $("#sky").className = world.backdrop(flight, boss, stage.mode);
  const { name, target, brief } = stage;
  const chapter = Math.ceil(stage.number / 2);
  const intro = train
    ? "Training"
    : "Chapter " +
      chapter +
      " · " +
      chapters[chapter - 1] +
      "<br>Part " +
      (stage.number % 2 ? 1 : 2) +
      " / 2";

  menu(
    name,
    "<strong>" +
      intro +
      " · " +
      (boss ? "Boss · " : "") +
      target +
      " · " +
      ranks[rank].name +
      "</strong><br>" +
      brief +
      (stage.mode === "fortress" && rank
        ? ` Clear each wave quickly to limit repairs (${repairPercent[rank]}% hull or ${rank === 1 ? "one hit" : "two hits"} per wave, whichever is higher).`
        : "") +
      (flight && rank
        ? " Break the " +
          ranks[rank].shield +
          "-hit shield before attacking the hull."
        : "") +
      "<br><br>" +
      help(flight) +
      (boost != null ? "<br>Next stage · " + boosts[boost][0] : "") +
      (p.length
        ? "<br><br>Equipped · " + p.map((n) => upgrades[n][0]).join(" + ")
        : ""),
    [
      ["Launch", launch],
      ["Back", leave],
    ],
    leave,
  );
}
function play(fresh = false) {
  inspectKey = null;
  state = "play";
  music(stage.mode, fresh);
  guardAt = -Infinity;
  main.innerHTML = "";
  main.className = "";
  keys.clear();
  buffer = null;
  $("#tools").hidden = true;
  clock = performance.now();
}
let inspectKey;
function inspectScene() {
  music("paused");
  keys.clear();
  state = "inspect";
  $("#tools").hidden = true;
  inspectKey = inspect(main, play, pause);
}
function pause() {
  inspectKey = null;
  music("paused");
  menu(
    "Paused",
    ranks[rank].name + "<br>" + help(flight) + badges(true),
    [
      ["Resume", play],
      ["Retry stage", launch],
      ["Inspect scene", inspectScene],
      ["Main menu", home],
    ],
    play,
  );
  main.classList.add("paused");
}
function doubleKO() {
  return !flight && player.hp <= 0 && enemy.hp <= 0;
}
function finish(won) {
  hud.innerHTML = "";
  if (doubleKO()) {
    music("menu");
    return menu(
      "Double KO",
      "Both fighters fell. Replay this duel with the same gear and rank.",
      [
        ["Rematch", launch],
        ["Main menu", home],
      ],
    );
  }
  music(!won ? "defeat" : !practice && level === 3 ? "finale" : "victory");
  if (!won)
    return menu(
      "Defeated",
      mission?.failed
        ? "The freighters were lost. Fly through the red rings to protect the convoy."
        : "Your gear is intact. Try again from the start of this stage.",
      [
        ["Retry stage", launch],
        ["Main menu", home],
      ],
    );
  if (practice)
    return menu("Training complete", stage.name + " cleared.", [
      ["Training", training],
      ["Main menu", home],
    ]);
  if (level === 3) {
    save(null);
    const reveal = performance.now();
    const leave = () => {
      if (performance.now() - reveal >= 1300) home();
    };
    menu(
      "Legion avenged",
      "Voss falls. You release the fleet logs to every colony, exposing the Directorate. At dawn, the first volunteers arrive to rebuild the Legion.",
      [["Main menu", leave]],
      leave,
    );
    return victory(main, {
      rank: ranks[rank].name,
      health: player.hp,
      max: player.max,
      crest,
      badges: badges(true),
    });
  }
  const permanent = isPermanent(level);
  const choices = permanent ? upgrades : boosts;
  const owned = loadout.stacks
    .map((n, i) =>
      n
        ? `<span class="bonus stat${i}">${svg(symbols[i])}${upgrades[i][0]}${n > 1 ? " ×" + n : ""}</span>`
        : "",
    )
    .join("");
  const equipped =
    (owned || "Standard gear") +
    (boost != null
      ? `<span class="expired">${clockIcon}${boosts[boost][0]} expired</span>`
      : "");
  const baseline = equipment(perks);
  const stats = (gear) => [
    Math.round(gear.damage * 100) + "%",
    maxHealth(gear),
    Math.round(gear.speed * 100) + "%",
    gear.charge + "%",
  ];
  const current = stats(baseline);
  const cells = (values) =>
    values
      .map((v, i) => `<b class="${v !== current[i] ? "gain" : ""}">${v}</b>`)
      .join("");
  menu(
    "Stage clear",
    "<strong>" +
      (stage.number % 2
        ? stage.name + " secured"
        : "Chapter " + stage.number / 2 + " complete") +
      " · " +
      Math.ceil(player.hp) +
      " health left</strong><br>" +
      (permanent
        ? "Choose a permanent upgrade."
        : "Choose a boost for the next stage.") +
      `<span class="inventory">${equipped}</span>
      <span class="statline headings"><b>Totals</b>${["Damage", "Max HP", "Speed", "Charge"].map((name, i) => `<b>${svg(symbols[i])}${name}</b>`).join("")}</span>
      <span class="statline current"><b>Equipped</b>${cells(current)}</span>`,
    choices.map(([name, desc], i) => {
      const data = nextCheckpoint(level, perks, i);
      const projected = stats(equipment(data.perks, data.boost));
      return [
        `<span class="statline"><b>${name}<small>${desc}</small></b>${cells(projected)}</span>`,
        () => {
          save(data);
          resumeCheckpoint(data);
        },
      ];
    }),
    () => {},
  );
  main.classList.add("rewards");
}
function message(s, d = 0.55) {
  if ($("#call")) $("#call").textContent = s;
  callTime = t + d;
}
const symbols = [
  "M12 2v5m0 10v5M2 12h5m10 0h5M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M11 12h2",
  "M12 2 3 5v6q0 7 9 11 9-4 9-11V5ZM12 7v8m-4-4h8",
  "M3 4l7 8-7 8h5l7-8-7-8ZM14 4l7 8-7 8",
  "M14 2 4 14h7l-1 8 10-12h-7Z",
];
const clockIcon = svg("M21 13a9 9 0 1 1-18 0 9 9 0 1 1 18 0M12 8v5l3 2M10 1h4");
function equipment(items, temp) {
  const stacks = upgrades.map((_, i) => items.filter((n) => n === i).length);
  return {
    stacks,
    damage: (1 + 0.3 * stacks[0]) * (temp === 2 ? 1.1 : 1),
    health: stacks[1] * 40 + (temp === 1 ? 15 : 0),
    speed: 1 + 0.2 * stacks[2],
    charge: temp === 0 ? 60 : 0,
  };
}
const maxHealth = (gear) => 100 + gear.health;
const speed = () => loadout.speed;
const damage = () => loadout.damage;
function badges(detail = false) {
  const { stacks, health, charge } = loadout;
  const values = [
    Math.round((damage() - 1) * 100),
    health,
    Math.round((speed() - 1) * 100),
    charge,
  ];
  const rows = values
    .map((value, i) => {
      if (!value || (i === 3 && !player.hotStart)) return "";
      const temporary = [2, 1, undefined, 0][i] === boost && boost != null;
      const count = stacks[i] || 0;
      const copies = count > 1 ? "×" + count : "";
      const sources = [
        count && upgrades[i][0] + copies,
        temporary && boosts[boost][0],
      ]
        .filter(Boolean)
        .join(" + ");
      const stat = ["damage", "max HP", "speed", "starting charge"][i];
      const amount = "+" + value + (i === 1 ? "" : "%");
      const label = sources + " · " + amount + " " + stat;
      return `<span class="bonus stat${i}" aria-label="${label}">${svg(symbols[i])}${detail ? label : (copies ? "<small>" + copies + "</small>" : "") + amount}${temporary ? clockIcon : ""}</span>`;
    })
    .join("");
  return rows
    ? '<span class="bonuses' +
        (detail ? " details" : "") +
        '">' +
        rows +
        "</span>"
    : "";
}
function context() {
  return {
    player,
    enemy,
    t,
    boss: boss && !carrier?.screen.escort,
    rank,
    key,
    buffer,
    speed,
    damage,
    message,
    effect,
    style: stage.mode,
    impact: world.impact,
    guardAt,
    kills,
    shoot,
  };
}
function opponent(base = stage.hp) {
  const e = actor(flight ? 0 : 1.6, base * ranks[rank].hp);
  e.cool = kills ? 1.65 : 1;
  e.shield = flight ? ranks[rank].shield : 0;
  e.shieldMax = e.shield;
  e.shieldHit = -Infinity;
  return e;
}
function launch() {
  world.init(flight, boss, stage.mode);
  mission = world.mission(stage.mode, rank);
  $("canvas").hidden = false;
  play(true);
  t = kills = callTime = ending = pulseUntil = 0;
  shots = [];
  if (!practice) save({ level, perks, boost });
  player = actor(flight ? 0 : -1.6, maxHealth(loadout));
  player.charge = loadout.charge;
  player.hotStart = !!loadout.charge;
  carrier = null;
  enemy = opponent();
  wing = level === 1 ? Array.from({ length: 4 }, () => world.ship(true)) : [];
  arrival = 0;
  visuals = flight
    ? [world.ship(false), world.ship(true, boss, stage.mode)]
    : [
        world.fighter(false, false, stage.mode),
        world.fighter(true, boss, stage.mode),
      ];
  if (flight && boss) {
    carrier = {
      screen: carrierScreen(enemy, rank, stage.mode === "boss", damage()),
      hull: enemy,
      model: visuals[1],
    };
    if (carrier.screen.escort) {
      enemy = opponent(stages[1].hp);
      visuals[1] = world.ship(true, false, "wingman");
      wing.push(world.ship(true, false, "wingman"));
    }
  }
  if (flight) fly(0, 0);
  hud.innerHTML =
    '<div class="bars"><div>Legionary<small id="health"></small><meter></meter><aside><b></b></aside><em id="power"></em>' +
    badges() +
    "</div><label>" +
    (practice ? "Training" : "Stage 0" + stage.number) +
    "<br>" +
    stage.name +
    '<small id="rank">' +
    ranks[rank].name +
    "</small>" +
    '</label><div><span id="target"></span><meter></meter><span id="shield"></span></div></div><div id="call"></div><div id="hints">' +
    help(flight) +
    '</div><button id="pause" title="Pause and inspect (P)" aria-label="Pause and inspect"><svg viewBox="0 0 24 24"><path d="M8 5v14M16 5v14"/></svg>Pause <kbd>P</kbd></button>' +
    (flight
      ? '<div id="pulseResult"></div><div id="aim">+</div><div id="lock"></div><div id="evade"></div><div id="objective"></div><div id="reserve"></div>'
      : "");
  $("#pause").onclick = () => {
    if (state === "play") inspectScene();
  };
  draw();
}
const key = (...codes) => codes.some((c) => keys.has(c));
window.addEventListener("keydown", (e) => {
  const c = e.code;
  if (
    state === "inspect" &&
    (c === "Space" || c === "Enter") &&
    e.target.closest?.(".inspection button")
  )
    return;
  if (
    [
      "Space",
      "ArrowUp",
      "ArrowDown",
      "ArrowLeft",
      "ArrowRight",
      "Enter",
    ].includes(c)
  )
    e.preventDefault();
  if (e.repeat) return;
  if (c === "KeyM" || c === "KeyN") {
    $(c === "KeyM" ? "#music" : "#sound").click();
    return;
  }
  if (state === "ending") return;
  if (state === "inspect") return inspectKey(c);
  if (c === "KeyP") {
    if (state === "play") inspectScene();
    else if (main.classList.contains("paused")) play();
    return;
  }
  if (state === "menu") {
    if (c === "ArrowLeft" || c === "ArrowRight")
      select(index + (c === "ArrowRight" ? 1 : -1));
    if (c === "ArrowDown" || c === "ArrowUp") {
      select(index + (c === "ArrowUp" ? -1 : 1));
      effect("move");
    }
    if (c === "Enter" || c === "Space") $("nav button.active").click();
    if (c === "Escape") back();
  } else {
    keys.add(c);
    if (c === "KeyL") guardAt = t;
    if (c === "KeyF" && player.charge >= 100 && t >= arrival && enemy.hp > 0) {
      if (flight) {
        player.charge = 0;
        shots = shots.filter(({ bad, mesh }) => {
          if (bad) mesh.removeFromParent();
          return !bad;
        });
        player.hotStart = false;
        $("#hud .stat3")?.remove();
        const hit = pulseImpact(enemy.shield, damage());
        const amount = Math.min(hit.damage, enemy.hp);
        hitShip(hit.damage, hit.shieldHits, visuals[1].position);
        $("#pulseResult").textContent =
          (hit.shieldHits ? "−" + hit.shieldHits + " shield · " : "") +
          "−" +
          Number(amount.toFixed(2)) +
          " hull";
        pulseUntil = t + 1.25;
        world.firePulse(visuals[0].position, visuals[1].position, t);
        message("PULSE");
        effect("special");
      } else buffer = { type: "special", until: t + 0.38 };
    }
    if (c === "Escape") pause();
    const move = { KeyJ: "jab", KeyK: "kick", KeyU: "uppercut", KeyI: "sweep" }[
      c
    ];
    if (!flight && move) buffer = { type: move, until: t + 0.24 };
  }
});
window.addEventListener("keyup", (e) => keys.delete(e.code));
window.addEventListener("blur", () => {
  if (state === "play") pause();
});
function hitShip(amount, shieldHits, point) {
  if (shieldHits) {
    enemy.shield -= shieldHits;
    enemy.shieldHit = t;
    enemy.shieldPoint = point.clone();
    world.shieldLight(visuals[1], point, t);
    effect("shield");
    if (!enemy.shield) message("SHIELD DOWN");
  }
  if (amount > 0) {
    enemy.hp -= amount;
    effect("impact");
    if (enemy.hp > 0) world.hullHit(visuals[1], point, t);
  }
}
function shoot(bad, x, y, z, vx = 0, vy = 0) {
  const mesh = world.bolt(bad, vx, vy);
  mesh.position.set(x, y, z);
  shots.push({ mesh, bad, vx, vy });
}
function advanceShot({ mesh, bad, vx, vy }, dt) {
  const a = mesh.position;
  a.z += dt * (bad ? 12 : -48);
  a.x += vx * dt;
  a.y += vy * dt;
  return a;
}
function fly(dt, dx) {
  const p = player,
    e = enemy;
  p.cool -= dt;
  p.roll -= dt;

  if (key("ShiftLeft", "ShiftRight") && p.roll <= 0) {
    p.roll = 2;
    message("EVADE");
    effect("roll");
  }
  p.x = clamp(p.x + dx * dt * 6 * speed(), -6, 6);
  p.y = clamp(
    p.y +
      (+key("KeyW", "ArrowUp") - key("KeyS", "ArrowDown")) * dt * 5 * speed(),
    -3.6,
    3.6,
  );
  visuals[0].position.set(p.x, p.y, 0);
  visuals[0].rotation.z = -dx * 0.42 + Math.max(0, p.roll - 1.5) * 4 * Math.PI;
  const z = e.hp > 0 ? pilot(dt, context()) : visuals[1].position.z;
  world.formation(wing, t, p);
  world.approach(visuals[1], e, z, t, arrival);
  if (carrier?.screen.escort) {
    const ship = carrier.model;

    ship.position.set(
      p.x * 0.65 + 14.6 + Math.sin(t * 0.7),
      p.y * 0.55 + 4 + Math.sin(t * 0.38),
      -33,
    );
    if (carrier.departure) {
      const progress = clamp(1 - (arrival - t) / 1.05, 0, 1);
      ship.position.lerp(
        carrier.departure,
        1 - progress * progress * (3 - 2 * progress),
      );
    }
    ship.rotation.y = Math.PI + 0.34;
  } else if (t >= arrival)
    mission?.update(dt, { ...context(), ship: visuals[0], foe: visuals[1] });
  if (key("Space") && e.hp > 0 && p.cool <= 0) {
    shoot(false, p.x, p.y, -1);
    p.cool = 0.127 / speed();
    effect("fire");
  }
  shots = shots.filter((shot) => {
    const { mesh, bad } = shot;
    const a = advanceShot(shot, dt);
    const target = bad ? p : e;
    const hit =
      (bad || (t >= arrival && e.hp > 0)) &&
      Math.abs(a.z - (bad ? 0 : z)) < 0.95 &&
      Math.hypot(a.x - target.x, a.y - target.y) <
        (bad ? 0.67 : boss && !carrier?.screen.escort ? 2.65 : 1.25);
    if (hit && (!bad || p.roll <= 1.5)) {
      if (bad) {
        p.hp -= 14 * ranks[rank].damage;
        effect("damage");
        if (p.hp > 0) world.hullHit(visuals[0], a, t);
      } else hitShip(enemy.shield ? 0 : damage(), enemy.shield ? 1 : 0, a);
      if (bad) message("HULL HIT", 0.3);
      if (!bad) p.charge = Math.min(100, p.charge + 15);
    }
    if (hit || a.z > 3 || a.z < -26) {
      mesh.removeFromParent();
      return false;
    }
    return true;
  });
  if (carrier && p.hp > 0) {
    const next = carrier.screen.update(dt, e);
    if (next) {
      // No stray shots cross the handoff or hit an arriving ship.
      for (const shot of shots) shot.mesh.removeFromParent();
      shots = [];
      carrier.departure = null;
      if (next !== "escort") {
        world.impact(...visuals[1].position.toArray(), t, 3);
        visuals[1].visible = false;
        effect("explode");
      }
      if (next === "carrier") {
        enemy = carrier.hull;
        visuals[1] = carrier.model;
        message(
          stage.mode === "boss" ? "BLOCKADE BREACHED" : "BASTION EXPOSED",
          0.85,
        );
      } else if (next === "wingman") {
        enemy = opponent(stages[1].hp);
        enemy.cool = 1.65;
        visuals[1] = wing.shift();
        message("INTERCEPTOR INBOUND", 0.85);
      } else {
        wing.push(world.ship(true, false, "wingman"));
        enemy = opponent(stages[1].hp);
        enemy.cool = 1.65;
        visuals[1] = world.ship(true, false, "wingman");
        visuals[1].position.copy(carrier.model.position);
        carrier.departure = carrier.model.position.clone();
        message("ESCORT LAUNCH", 0.85);
      }
      world.startApproach(visuals[1]);
      arrival = t + 1.05;
      return;
    }
  }
  if (e.hp <= 0 && mission && !mission.complete && visuals[1].visible) {
    visuals[1].visible = false;
    effect("explode");
    world.impact(...visuals[1].position.toArray(), t, 3);
    message("PATROL DOWN");
  }
  if (!carrier && e.hp <= 0 && wing.length && p.hp > 0) {
    kills++;
    world.impact(...visuals[1].position.toArray(), t, 3);
    visuals[1].visible = false;
    visuals[1] = wing.shift();
    world.startApproach(visuals[1]);
    arrival = t + 1.05;
    enemy = opponent();
    effect("explode");
  }
}
function draw() {
  const phaseTwo =
    boss &&
    (stage.mode === "fortress"
      ? carrier.screen.wave === 2
      : !carrier?.screen.escort && enemy.hp <= enemy.max / 2);
  intensity(phaseTwo);
  if (carrier) {
    const reserve = $("#reserve");
    reserve.hidden = !carrier.screen.escort;
    reserve.style.setProperty(
      "--hull",
      (carrier.hull.hp / carrier.hull.max) * 100 + "%",
    );
  }
  const bars = hud.querySelectorAll("meter");
  [player, enemy].forEach((f, i) => {
    bars[i].value = clamp(f.hp / f.max, 0, 1);
    if (!flight) visuals[i](f, t, enemy.x - player.x, i ? player : enemy);
  });
  $("#target").textContent = carrier?.screen.escort
    ? carrier.screen.target
    : stage.target + (boss ? " · Boss" : "");
  if (flight) {
    $("#shield").textContent = enemy.shield
      ? "Shield  " + "◆".repeat(enemy.shield)
      : "";
    $("#shield").dataset.condition =
      enemy.shield === 0
        ? "offline"
        : enemy.shield * 3 <= enemy.shieldMax
          ? "critical"
          : enemy.shield < enemy.shieldMax
            ? "damaged"
            : "full";
    world.shield(visuals[1], enemy, t);
    if (mission || carrier)
      $("#objective").textContent =
        carrier?.screen.status || mission?.status || "";
    if (pulseUntil && t > pulseUntil) {
      $("#pulseResult").textContent = "";
      pulseUntil = 0;
    }
    world.damageState(visuals[0], player, t);
    world.damageState(visuals[1], enemy, t);
    if (carrier?.screen.escort)
      world.damageState(carrier.model, carrier.hull, t);
  }
  if (!flight && boss) {
    const phase = momentum(enemy);
    const indicator = $("#shield");
    indicator.dataset.momentum = phase;
    indicator.textContent =
      phase === "active"
        ? "Momentum · Active"
        : phase === "weakened"
          ? "Momentum · ½ power"
          : phase === "warning"
            ? "Momentum incoming"
            : "";
  }
  if (t > callTime) $("#call").textContent = "";
  $("#health").textContent =
    Math.max(0, Math.ceil(player.hp)) + " / " + player.max;
  if (player.hotStart && (!player.charge || player.special)) {
    player.hotStart = false;
    $("#hud .stat3")?.remove();
  }
  $("aside b").style.width = player.charge + "%";
  $("#power").textContent =
    (flight ? "Pulse" : "Nova strike") +
    "  " +
    (player.charge >= 100 ? "[ F ] READY" : player.charge + "%");
  if (flight)
    $("#evade").textContent =
      player.roll > 0
        ? "Evade  " + player.roll.toFixed(1) + "s"
        : "Evade ready";
  world.render(flight, t, player.x, player.y, visuals, enemy.x);
}
function frame(now) {
  requestAnimationFrame(frame);
  if (state === "ending") {
    const dt = clamp((now - clock) / 1000, 0, 0.1);
    clock = now;
    t += dt;
    ending += dt;
    // Let surviving rounds coast through the blast without resolving more hits.
    if (flight) for (const shot of shots) advanceShot(shot, dt);
    if (player.hp <= 0) player.deadTime = ending;
    if (enemy.hp <= 0) enemy.deadTime = ending;
    draw();
    if (ending >= 0.85) finish(player.hp > 0 && !mission?.failed);
    return;
  }
  if (state !== "play") return;
  let elapsed = clamp((now - clock) / 1000, 0, 0.1);
  clock = now;
  while (elapsed > 0) {
    const dt = Math.min(elapsed, 1 / 90);
    elapsed -= dt;
    t += dt;
    const dx = +key("KeyD", "ArrowRight") - key("KeyA", "ArrowLeft");
    if (flight) fly(dt, dx);
    else buffer = duel(dt, dx, context());
    if (
      player.hp <= 0 ||
      mission?.failed ||
      (enemy.hp <= 0 && (!mission || mission.complete))
    ) {
      state = "ending";
      $("#pause").hidden = true;
      message(
        mission?.failed
          ? "CONVOY LOST"
          : flight
            ? player.hp <= 0
              ? "SHIP LOST"
              : mission
                ? "MISSION CLEAR"
                : "TARGET DOWN"
            : doubleKO()
              ? "DOUBLE KO"
              : "K.O.",
        1,
      );
      if (flight && !mission?.failed) {
        const lost = visuals[player.hp <= 0 ? 0 : 1];
        if (!lost.visible) break;
        lost.visible = false;
        world.impact(
          ...lost.position.toArray(),
          t,
          lost.userData.capital ? 5 : 3,
        );
        effect("explode");
      }
      break;
    }
  }
  draw();
}
if (location.hash === "#outpost") chooseRank(0, true);
else home();
requestAnimationFrame(frame);
