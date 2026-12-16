// Stable IDs 0–3 keep existing checkpoints tied to their original encounters.
export const stages = [
  [
    "Outpost Nine",
    "Dock guard",
    "The Directorate destroyed your legion. Break through the dock guard and take the last interceptor.",
    "duel",
    90,
  ],
  [
    "Orbital pursuit",
    "Patrol",
    "Track the lead ship and hold fire. Each wingman will break formation and take its place.",
    "flight",
    4,
  ],
  [
    "The blockade",
    "Dreadnought",
    "Break through two fighters guarding the jump gate, then slip between the Dreadnought’s volleys.",
    "boss",
    72,
  ],
  [
    "Last reckoning",
    "Marshal Voss",
    "Board the flagship and confront the marshal who ordered the attack. Parry just before impact, then strike while his guard is down.",
    "marshal",
    175,
  ],
  [
    "Frostline",
    "Sera Vale",
    "You made it through the belt. Take the jump chart from the ice mines. Vale turns high strikes against you. Sweep low with I, then follow with U.",
    "duelist",
    108,
    "Outmaneuver a counterfighter",
  ],
  [
    "The shard belt",
    "Razor patrol",
    "Follow the patrol through the debris. Dodge six marked rocks or roll through them with Shift. Destroy the patrol ship to escape.",
    "belt",
    12,
    "Dodge six moving asteroids",
  ],
  [
    "Iron tide",
    "Drax Orin",
    "Your freighters have docked, but Orin has locked the fuel lines. Interrupt his heavy uppercut with a sweep, then punish the opening.",
    "bruiser",
    140,
    "Interrupt heavy uppercuts",
  ],
  [
    "Convoy run",
    "Corsair",
    "Keep at least one freighter alive and destroy the corsair. Fly into the red rings to stop five drones. Three misses lose the convoy.",
    "escort",
    13,
    "Defend three freighters",
  ],
  [
    "Night signal",
    "The Phantom",
    "The gates led you to the signal thief above the city. Chase after each retreat and use a long sweep before the next attack.",
    "phantom",
    135,
    "Chase a retreating assassin",
  ],
  [
    "Slipstream",
    "Gate runner",
    "Trace the fleet’s route through four cyan gates and destroy the gate runner. Missed gates repeat. Follow the steering prompts.",
    "gates",
    15,
    "Thread four jump gates",
  ],
  [
    "The gilded vault",
    "Warden Sol",
    "The carrier is down. Take the fleet codes from the Warden. Break his guard with Nova Strike. Below half health he drops his guard and rushes you.",
    "warden",
    158,
    "Survive the Warden’s second phase",
  ],
  [
    "Crown station",
    "The Bastion",
    "The Bastion launches two fighters at two-thirds hull and two more at one-third. Roll when the beacon flashes red.",
    "fortress",
    56,
    "Break the carrier screen",
  ],
].map(([name, target, brief, mode, hp, objective], id) => ({
  id,
  name,
  target,
  brief,
  mode,
  hp,
  objective,
  flight: id === 1 || id === 2 || (id >= 4 && id % 2 === 1),
  boss: id === 2 || id === 3 || id >= 10,
  number: [1, 2, 7, 8, 4, 3, 4, 3, 6, 5, 6, 5][id],
}));
export const chapters = [
  "Escape velocity",
  "The supply line",
  "The fleet codes",
  "Last reckoning",
];
export const forks = [
  {
    brief:
      "Cross the belt to seize a jump chart or escort the fuel convoy. Both routes end in a duel.",
    destinations: [5, 7],
  },
  {
    brief:
      "Track the stolen signal through the gates or breach the carrier screen. Fight for the codes on arrival.",
    destinations: [9, 11],
  },
];
// Legacy forks were numbered 0–3, one per encounter. Resume at the
// corresponding destination choice. A launched encounter always retains its ID.
export function chapterChoice(save) {
  return save.choice ?? (save.fork == null ? null : Math.floor(save.fork / 2));
}
export const boosts = [
  ["Hot start", "Begin with 60% special charge"],
  ["Field armor", "Gain 15 extra health"],
  ["Surge", "Deal 10% more damage"],
];
export const isPermanent = (level) => level < 4;
export function nextCheckpoint(level, perks, choice) {
  const reward = isPermanent(level)
    ? { perks: [...perks, choice] }
    : { perks, boost: choice };
  const step = stages[level].number;
  if (step === 2 || step === 4) return { ...reward, choice: step / 2 - 1 };
  if (step === 3 || step === 5) return { ...reward, level: level - 1 };
  return { ...reward, level: step === 1 ? 1 : step === 6 ? 2 : 3 };
}
