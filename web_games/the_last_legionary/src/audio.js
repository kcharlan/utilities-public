// The score uses a sixteenth-note clock. Schedule just ahead of playback so
// animation stalls don't disturb the rhythm and scene changes stay responsive.
let ctx, noise, master, fx, track, timer, next, step;
let mode = "menu",
  scoreOn = true,
  fxOn = true;

export function unlock() {
  if (!window.AudioContext) return;
  if (!ctx || ctx.state === "closed") {
    ctx = new AudioContext();
    master = ctx.createDynamicsCompressor();
    master.threshold.value = -12;
    master.ratio.value = 5;
    master.connect(ctx.destination);
    fx = ctx.createGain();
    fx.gain.value = fxOn ? 1 : 0;
    fx.connect(master);
    noise = ctx.createBuffer(1, ctx.sampleRate * 2, ctx.sampleRate);
    const samples = noise.getChannelData(0);
    for (let i = 0; i < samples.length; i++) samples[i] = Math.random() * 2 - 1;
    restart();
  }
  if (ctx.state === "suspended") ctx.resume().catch(() => {});
}

export function setMix(musicEnabled, effectsEnabled) {
  fxOn = effectsEnabled;
  if (fx) fx.gain.setTargetAtTime(fxOn ? 1 : 0, ctx.currentTime, 0.008);
  if (scoreOn !== musicEnabled) {
    scoreOn = musicEnabled;
    restart();
  }
}

let paused,
  intense = false;
export function intensity(active) {
  intense = active;
}
export function music(scene, fresh = false) {
  if (scene === mode && !fresh) return;
  if (scene === "paused") paused = { mode, step: Math.max(0, step - 1) };
  const resume = !fresh && mode === "paused" && paused?.mode === scene;
  mode = scene;
  if (!resume && scene !== "paused") intense = false;
  restart(resume ? paused.step : 0);
}
function restart(start = 0) {
  clearInterval(timer);
  if (track) {
    const old = track;
    old.gain.setTargetAtTime(0, old.context.currentTime, 0.045);
    setTimeout(() => old.disconnect(), 350);
    track = null;
  }
  if (!ctx || !scoreOn || mode === "paused") return;
  track = ctx.createGain();
  track.connect(master);
  step = start;
  next = ctx.currentTime + 0.02;
  schedule();
  timer = setInterval(schedule, 40);
}

// Noise uses the pitch envelope to sweep a band-pass filter. For tonal voices
// a fixed cutoff softens harmonics independently of pitch.
function voice(
  bus,
  time,
  type,
  start,
  end,
  length,
  level,
  attack = 0.003,
  cutoff = 0,
  pan = 0,
  hold = 0,
) {
  const hiss = type === "noise";
  const source = hiss ? ctx.createBufferSource() : ctx.createOscillator();
  if (hiss) source.buffer = noise;
  else source.type = type;
  let node = source;
  if (hiss || cutoff) {
    node = source.connect(ctx.createBiquadFilter());
    node.type = hiss ? "bandpass" : "lowpass";
    node.frequency.value = cutoff;
    node.Q.value = 0.75;
  }
  const pitch = hiss ? node.frequency : source.frequency;
  pitch.setValueAtTime(start, time);
  pitch.exponentialRampToValueAtTime(
    end,
    time + (hold ? attack : length * 0.75),
  );
  if (hold && length > 0.4 && start !== end) {
    // A little vibrato enters after the initial brass scoop.
    for (let offset = 0.22; offset < length; offset += 0.09) {
      pitch.linearRampToValueAtTime(end * 1.005, time + offset);
      pitch.linearRampToValueAtTime(end * 0.995, time + offset + 0.045);
    }
  }
  const env = node.connect(ctx.createGain());
  env.gain.setValueAtTime(0, time);
  env.gain.linearRampToValueAtTime(level, time + attack);
  if (hold) env.gain.linearRampToValueAtTime(level * 0.68, time + hold);
  env.gain.exponentialRampToValueAtTime(0.00001, time + length);
  if (pan) {
    const panner = env.connect(ctx.createStereoPanner());
    panner.pan.value = pan;
    panner.connect(bus);
  } else env.connect(bus);
  source.start(time);
  source.stop(time + length);
}

// Bass and close upper voicings. The melody moves in eighths, where a
// zero extends the previous note and a dash (-1) leaves a rest.
const voicings = {
  Dm: [38, 53, 57, 62],
  Bb: [34, 53, 58, 62],
  F: [41, 53, 57, 60],
  C: [36, 52, 55, 60],
  Gm: [31, 55, 58, 62],
  A: [33, 52, 57, 61],
  D: [38, 54, 57, 62],
  Eb: [39, 51, 55, 58],
  Am: [33, 52, 57, 60],
  E: [40, 52, 56, 59],
  G: [31, 50, 55, 59],
  Em: [40, 52, 55, 59],
  B: [35, 51, 54, 59],
  Bm: [35, 50, 54, 59],
  Ab: [32, 51, 56, 60],
  Cm: [36, 51, 55, 60],
};
const anthem = [
  ["Dm", 69, 0, 74, 0, 0, 72, 74, 77],
  ["Bb", 77, 0, 0, 74, 70, 0, 72, 74],
  ["F", 72, 0, 69, 0, 65, 69, 72, 77],
  ["C", 76, 0, 0, 0, 74, 0, 72, 67],
];
const scores = {
  duelist: {
    bpm: 112,
    wave: "sine",
    kick: [0, 6, 10],
    bass: [0, 4, 6, 10, 14],
    bars: [
      ["Em", 83, 0, 79, -1, 78, 0, 76, 71],
      ["C", 72, 0, 0, 76, 79, -1, 76, 72],
      ["Am", 69, 0, 76, 81, 0, 79, 76, 72],
      ["B", 71, 0, -1, 75, 78, 0, 81, 78],
      ["Em", 83, 0, 79, -1, 78, 0, 76, 74],
      ["G", 71, 0, 74, 79, 0, 83, 81, 79],
      ["D", 78, 0, 74, 69, 0, 74, 78, 81],
      ["B", 83, 0, 0, 78, 75, 0, -1, 71],
      ["C", 72, 76, 79, 84, 0, 83, 79, 76],
      ["Am", 81, 0, 79, 76, 72, 0, 69, 72],
      ["B", 75, 0, 78, 0, 81, 0, 78, 75],
      ["Em", 76, 0, 0, 0, -1, 71, 76, 79],
    ],
  },
  bruiser: {
    bpm: 106,
    kick: [0, 1, 6, 9, 12],
    bass: [0, 1, 4, 6, 8, 9, 12, 15],
    bars: [
      ["Gm", 55, -1, 62, 62, -1, 58, 55, -1],
      ["Ab", 56, 0, 63, -1, 60, 0, 56, 60],
      ["Gm", 55, -1, 62, 62, -1, 65, 67, 0],
      ["D", 66, 0, 62, -1, 57, 0, 54, -1],
      ["Bb", 58, 58, -1, 65, 70, 0, 65, 62],
      ["Cm", 60, 60, -1, 67, 72, 0, 67, 63],
      ["Ab", 68, 0, 63, 60, 56, 0, 60, 63],
      ["D", 66, 0, 0, 69, 62, -1, 57, 54],
      ["Gm", 67, 0, 0, 62, 58, -1, 55, 58],
      ["Eb", 63, 0, 0, 58, 55, -1, 51, 55],
      ["Cm", 60, 0, 63, 67, 72, 0, 67, 63],
      ["D", 62, -1, 62, -1, 57, 54, 50, -1],
    ],
  },
  phantom: {
    bpm: 132,
    wave: "triangle",
    kick: [0, 3, 7, 8, 13],
    bass: [0, 3, 5, 7, 10, 13, 15],
    bars: [
      ["Am", -1, 76, 72, 0, 69, -1, 72, 76],
      ["Em", 79, 0, -1, 71, 74, 0, 76, -1],
      ["F", -1, 77, 72, 0, 69, -1, 65, 69],
      ["E", 68, 0, 71, 76, -1, 71, 68, 64],
      ["Am", -1, 76, 72, 0, 69, -1, 76, 81],
      ["G", 83, 0, -1, 79, 74, 0, 71, -1],
      ["Dm", 74, 77, -1, 74, 69, 0, 65, 69],
      ["E", 71, 0, 68, 64, -1, 68, 71, -1],
      ["F", 77, 0, 0, 76, 72, 0, 69, 72],
      ["Em", 76, 0, 0, 74, 71, 0, 67, 71],
      ["Dm", 74, 0, 77, 81, 0, 77, 74, 69],
      ["E", 68, 71, 76, 0, -1, 64, 68, 71],
    ],
  },
  warden: {
    bpm: 124,
    kick: [0, 4, 7, 10, 12, 15],
    bass: [0, 3, 4, 7, 8, 10, 12, 15],
    bars: [
      ["Bm", 59, 0, 66, 0, 71, 71, 69, 66],
      ["G", 67, 0, 62, 0, 59, -1, 62, 67],
      ["D", 69, 0, 74, 0, 78, 74, 69, 66],
      ["A", 64, 0, 0, 69, 73, 0, 69, 64],
      ["Bm", 59, 0, 66, 0, 71, 71, 74, 78],
      ["Em", 79, 0, 76, 0, 71, -1, 67, 71],
      ["G", 74, 0, 79, 0, 83, 79, 74, 71],
      ["A", 73, 0, 0, 76, 81, 0, 76, 73],
      ["D", 74, 0, 0, 0, 69, 0, 66, 69],
      ["Em", 76, 0, 0, 0, 71, 0, 67, 71],
      ["A", 73, 76, 81, 0, 76, 73, 69, 64],
      ["Bm", 71, 0, 0, 66, 62, 0, 59, -1],
    ],
  },
  belt: {
    bpm: 146,
    kick: [0, 3, 6, 8, 11, 14],
    bass: [0, 3, 6, 8, 11, 14, 15],
    bars: [
      ["Dm", 62, 69, 65, 62, 69, 65, 74, -1],
      ["C", 60, 67, 64, 60, 67, 64, 72, -1],
      ["Bb", 58, 65, 62, 58, 65, 62, 70, -1],
      ["A", 61, 64, 69, 73, 0, 69, 64, 61],
      ["Dm", 62, 69, 65, 62, 69, 65, 77, 0],
      ["Gm", 67, 74, 70, 67, 74, 70, 79, 0],
      ["Bb", 70, 77, 74, 70, 77, 74, 82, 0],
      ["A", 81, 0, 76, 73, 69, 0, 64, -1],
      ["F", 65, 0, 72, 0, 77, 0, 76, 72],
      ["C", 67, 0, 72, 0, 76, 0, 74, 72],
      ["Gm", 70, 0, 74, 0, 79, 0, 77, 74],
      ["A", 76, 73, 69, 64, 61, 0, -1, 69],
    ],
  },
  escort: {
    bpm: 128,
    kick: [0, 4, 6, 8, 14],
    bass: [0, 2, 4, 6, 8, 11, 12, 14],
    bars: [
      ["F", 65, 0, 69, 72, 0, 77, 0, 76],
      ["C", 72, 0, 67, 0, 64, 67, 72, 76],
      ["Dm", 74, 0, 69, 0, 65, 0, 69, 74],
      ["Bb", 70, 0, 0, 0, 65, -1, 62, 65],
      ["F", 65, 0, 69, 72, 0, 77, 0, 81],
      ["Am", 79, 0, 76, 0, 72, 76, 81, 79],
      ["Bb", 77, 0, 74, 0, 70, 0, 74, 77],
      ["C", 79, 0, 0, 0, 76, -1, 72, 67],
      ["Dm", 69, 0, 74, 77, 81, 0, 0, 77],
      ["Bb", 70, 0, 74, 77, 82, 0, 0, 77],
      ["C", 79, 0, 76, 72, 67, 72, 76, 79],
      ["F", 77, 0, 0, 72, 69, 0, 65, -1],
    ],
  },
  gates: {
    bpm: 168,
    wave: "triangle",
    kick: [0, 4, 8, 12, 15],
    bass: [0, 2, 4, 6, 7, 8, 10, 12, 14, 15],
    bars: [
      ["D", 74, 78, 81, 78, 74, 78, 81, 86],
      ["A", 85, 0, 81, 76, 73, 0, 76, 81],
      ["Bm", 83, 0, 78, 74, 71, 74, 78, 83],
      ["G", 79, 0, 0, 74, 71, 67, 71, 74],
      ["D", 74, 78, 81, 78, 74, 78, 81, 86],
      ["G", 83, 0, 79, 74, 71, 0, 74, 79],
      ["Em", 76, 79, 83, 79, 76, 79, 83, 86],
      ["A", 85, 0, 0, 81, 76, 73, 69, 73],
      ["Bm", 74, 0, 0, 78, 83, 0, 0, 81],
      ["G", 79, 0, 0, 74, 71, 0, 0, 74],
      ["Em", 76, 0, 79, 83, 86, 0, 83, 79],
      ["A", 81, 76, 73, 69, 0, 64, 69, 73],
    ],
  },
  fortress: {
    bpm: 152,
    kick: [0, 2, 5, 7, 10, 12, 14],
    bass: [0, 2, 5, 7, 8, 10, 12, 13, 14],
    bars: [
      ["Cm", 67, 63, 60, 0, 67, 63, 60, 0],
      ["G", 67, 62, 59, 0, 67, 62, 59, 0],
      ["Ab", 68, 63, 60, 0, 68, 72, 75, 0],
      ["Bb", 77, 74, 70, 0, 65, 70, 74, 0],
      ["Cm", 79, 75, 72, 0, 67, 63, 60, 0],
      ["Eb", 70, 67, 63, 0, 58, 63, 67, 0],
      ["Ab", 68, 72, 75, 0, 80, 75, 72, 0],
      ["G", 79, 74, 71, 0, 67, 62, 59, 0],
      ["Cm", 60, 0, 67, 0, 72, 0, 75, 79],
      ["Ab", 80, 0, 75, 0, 72, 0, 68, 63],
      ["G", 59, 62, 67, 71, 74, 77, 79, 83],
      ["Cm", 84, 0, 79, 75, 72, 0, 67, -1],
    ],
  },
  menu: {
    bpm: 126,
    kick: [0, 6, 8, 11],
    bass: [0, 3, 6, 8, 10, 12, 14],
    bars: [
      ...anthem,
      ["Dm", 69, 0, 74, 0, 0, 72, 74, 81],
      ["Bb", 79, 77, 0, 74, 0, 70, 74, 77],
      ["Gm", 79, 0, 77, 74, 70, 0, 67, 70],
      ["A", 69, 0, 0, 0, -1, 64, 69, 73],
      ["Bb", 74, 0, 0, 70, 77, 0, 0, 74],
      ["C", 76, 0, 0, 72, 79, 0, 0, 76],
      ["Dm", 81, 0, 0, 0, 77, 76, 74, 72],
      ["Am", 76, 0, 0, 0, -1, 69, 72, 76],
      ["Gm", 79, 0, 74, 0, 0, 70, 74, 77],
      ["Bb", 82, 0, 81, 77, 74, 0, 70, 74],
      ["A", 76, 0, 73, 0, 69, 73, 76, 79],
      ["D", 78, 0, 0, 0, 74, 0, -1, 69],
    ],
  },
  duel: {
    bpm: 118,
    kick: [0, 3, 6, 10, 14],
    bass: [0, 3, 6, 7, 10, 12, 15],
    bars: [
      ["Am", 64, -1, 64, 67, 0, 69, -1, 72],
      ["G", 71, 0, 67, -1, 62, 0, 67, 71],
      ["F", 69, -1, 69, 72, 0, 69, 65, -1],
      ["E", 64, 0, -1, 59, 64, 68, 71, -1],
      ["Am", 64, -1, 64, 67, 0, 69, -1, 76],
      ["C", 79, 0, 76, -1, 72, 0, 67, 72],
      ["Dm", 74, 0, 69, 65, -1, 69, 74, 77],
      ["E", 76, 0, 71, 68, 0, 64, -1, 68],
      ["F", 69, 0, 72, 0, 77, 0, 0, 76],
      ["G", 74, 0, 71, 67, 0, 71, 74, 79],
      ["Am", 76, 0, 0, 72, 69, 0, 0, 67],
      ["Am", 69, -1, 72, 69, -1, 64, 67, 69],
      ["Dm", 65, -1, 65, 69, 0, 74, -1, 77],
      ["F", 76, 0, 72, 69, 0, 65, 69, 72],
      ["E", 71, -1, 68, 71, -1, 76, 71, 68],
      ["Am", 69, 0, 0, 0, -1, 64, 60, 62],
    ],
  },
  flight: {
    bpm: 154,
    kick: [0, 4, 8, 12],
    bass: [0, 2, 4, 6, 8, 10, 12, 14],
    bars: [
      ["G", 71, 74, 79, 0, 0, 78, 79, 83],
      ["D", 81, 0, 78, 74, 0, 69, 74, 78],
      ["Em", 79, 0, 76, 0, 71, 74, 76, 79],
      ["C", 76, 0, 0, 72, 67, 0, 71, 72],
      ["G", 71, 74, 79, 0, 0, 78, 79, 83],
      ["Bm", 86, 0, 83, 78, 0, 74, 78, 83],
      ["C", 84, 0, 83, 79, 76, 0, 72, 76],
      ["D", 81, 0, 0, 0, -1, 74, 76, 78],
      ["Em", 79, 0, 0, 0, 83, 0, 81, 79],
      ["Bm", 78, 0, 0, 0, 74, 0, 71, 74],
      ["C", 76, 0, 79, 0, 84, 0, 83, 79],
      ["G", 83, 0, 0, 0, 79, 0, 74, 71],
      ["Am", 72, 76, 81, 0, 79, 0, 76, 72],
      ["C", 67, 72, 76, 0, 79, 0, 83, 84],
      ["D", 81, 0, 78, 74, 69, 74, 78, 81],
      ["G", 79, 0, 0, 0, 0, -1, 67, 69],
    ],
  },
  boss: {
    bpm: 138,
    kick: [0, 2, 6, 8, 9, 14],
    bass: [0, 2, 3, 6, 8, 9, 10, 12, 14],
    bars: [
      ["Cm", 60, 0, -1, 60, 67, 0, 63, 60],
      ["Ab", 56, 0, 0, 0, 60, -1, 63, 0],
      ["Cm", 60, 0, -1, 60, 67, 0, 72, 0],
      ["G", 71, 0, 67, 0, 62, -1, 59, 0],
      ["Cm", 60, 0, -1, 60, 67, 0, 63, 60],
      ["Eb", 70, 0, 67, 0, 63, 0, -1, 67],
      ["Ab", 68, 0, 72, 0, 75, 0, 72, 68],
      ["G", 67, 0, 0, 0, -1, 62, 65, 71],
      ["Cm", 72, 0, 0, 0, 75, 0, 79, 0],
      ["Bb", 77, 0, 74, 70, 0, 65, 70, 74],
      ["Ab", 75, 0, 0, 0, 72, 0, 68, 0],
      ["G", 71, 0, 0, 67, 0, 65, 62, 59],
      ["Ab", 60, 0, -1, 60, 68, 0, 63, 60],
      ["G", 59, 0, -1, 59, 67, 0, 62, 59],
      ["Cm", 60, 63, 67, 72, 0, 75, 79, 0],
      ["G", 77, 0, 71, 0, 67, -1, 62, 59],
    ],
  },
  marshal: {
    bpm: 148,
    kick: [0, 3, 5, 8, 10, 11, 14],
    bass: [0, 2, 3, 5, 7, 8, 10, 11, 14, 15],
    bars: [
      ["Dm", 74, -1, 69, 74, 77, 76, 74, 69],
      ["Eb", 75, 0, 70, 75, 79, 0, 75, 70],
      ["Dm", 74, -1, 69, 74, 81, 77, 76, 74],
      ["A", 73, 0, 69, 64, -1, 69, 73, 76],
      ["Gm", 79, 0, 74, 70, 67, 70, 74, 79],
      ["Eb", 82, 0, 79, 75, 70, 0, 75, 79],
      ["Bb", 77, 0, 74, 70, 65, 70, 74, 77],
      ["A", 76, 0, 0, 73, 69, -1, 64, 69],
      ...anthem,
      ["Gm", 79, 0, 74, 79, 82, 0, 79, 74],
      ["Eb", 75, 0, 70, 75, 79, 82, 79, 75],
      ["A", 81, 0, 76, 73, 69, 73, 76, 81],
      ["Dm", 86, 0, 0, 81, 77, 76, 74, 69],
    ],
  },
  // Answer the title's D minor call in D major. The middle eight falls
  // back to bells and strings before the brass climbs into the reprise.
  finale: {
    bpm: 96,
    bars: [
      ["D", 69, 0, 74, 0, 0, 73, 74, 78],
      ["G", 79, 0, 0, 0, 74, 0, 71, 74],
      ["Bm", 78, 0, 0, 76, 74, 0, 78, 81],
      ["A", 81, 0, 0, 0, 76, 0, -1, 69],
      ["D", 74, 0, 78, 0, 81, 0, 0, 78],
      ["G", 83, 0, 0, 81, 79, 0, 78, 74],
      ["A", 76, 0, 73, 0, 69, 73, 76, 81],
      ["D", 78, 0, 0, 0, 74, 0, 0, -1],
      ["Bm", 66, 0, 0, 69, 71, 0, 0, 74],
      ["G", 74, 0, 0, 0, 71, 0, 69, 67],
      ["Em", 64, 0, 67, 0, 71, 0, 0, 69],
      ["A", 69, 0, 0, 0, -1, 64, 69, 73],
      ["Bm", 74, 0, 0, 71, 78, 0, 0, 74],
      ["G", 79, 0, 0, 78, 74, 0, 71, 74],
      ["Em", 76, 0, 79, 0, 83, 0, 81, 79],
      ["A", 81, 0, 0, 76, 73, 0, 69, 73],
      ["D", 74, 0, 81, 0, 0, 78, 81, 86],
      ["G", 86, 0, 0, 83, 79, 0, 74, 79],
      ["Bm", 83, 0, 0, 81, 78, 0, 74, 78],
      ["A", 81, 0, 0, 0, 0, 76, 78, 81],
      ["C", 84, 0, 0, 79, 76, 0, 79, 84],
      ["G", 83, 0, 0, 79, 74, 0, 79, 83],
      ["A", 81, 0, 76, 0, 73, 76, 81, 85],
      ["D", 86, 0, 0, 0, 0, 0, -1, -1],
    ],
  },
  victory: {
    bpm: 122,
    once: true,
    bars: [
      ["D", 69, 0, 74, 0, 0, 73, 74, 78],
      ["Bb", 77, 0, 74, 70, 0, 74, 77, 82],
      ["C", 79, 0, 76, 72, 0, 76, 79, 84],
      ["D", 81, 0, 0, 0, 86, 0, 0, 0],
    ],
  },
  defeat: {
    bpm: 72,
    once: true,
    bars: [
      ["Dm", 69, 0, 0, 65, 62, 0, 0, 0],
      ["Bb", 65, 0, 0, 62, 58, 0, 0, 0],
      ["A", 64, 0, 0, 61, 57, 0, 0, 0],
      ["Dm", 62, 0, 0, 0, 0, 0, 0, 0],
    ],
  },
};
const hz = (n) => 440 * 2 ** ((n - 69) / 12);

function schedule() {
  const score = scores[mode];
  const tick = 15 / (score.bpm + (intense ? 9 : 0));
  if (next < ctx.currentTime) next = ctx.currentTime + 0.01;
  while (next < ctx.currentTime + 0.15) {
    playStep(score, next, tick);
    next += tick;
    step++;
    if (score.once && step === score.bars.length * 16) {
      clearInterval(timer);
      break;
    }
  }
}

function playStep(score, t, d) {
  const bar = Math.floor(step / 16) % score.bars.length,
    i = step % 16;
  const [key, ...melody] = score.bars[bar];
  const [root, ...chord] = voicings[key];
  const siege = mode === "boss" || mode === "bruiser" || mode === "fortress",
    rush =
      mode === "flight" ||
      mode === "gates" ||
      mode === "phantom" ||
      mode === "duelist",
    final =
      mode === "marshal" ||
      mode === "warden" ||
      mode === "belt" ||
      mode === "fortress";
  const bridge = bar >= 8 && bar < 12;
  const interlude = mode === "finale" && bar >= 8 && bar < 16;
  const fill = bar % 4 === 3 && i >= 12;
  const lead = melody[i / 2];
  if (lead > 0) {
    let beats = 1;
    while (melody[i / 2 + beats] === 0) beats++;
    const hold = d * (2 * beats - 0.42);
    const pitch = hz(lead);
    const cut = siege ? 970 : rush ? 2700 : 1950;
    voice(
      track,
      t,
      interlude ? "triangle" : (score.wave ?? "sawtooth"),
      pitch * 0.965,
      pitch,
      hold + 0.18,
      0.098,
      0.034,
      cut,
      -0.19,
      hold,
    );
    voice(
      track,
      t,
      interlude ? "sine" : rush ? "triangle" : "square",
      pitch * 0.99,
      pitch * 1.004,
      hold + 0.21,
      0.066,
      0.022,
      cut * 0.75,
      0.19,
      hold,
    );
    if (beats >= 2 || final)
      voice(
        track,
        t,
        "triangle",
        pitch / 2,
        pitch / 2,
        hold + 0.23,
        0.074,
        0.04,
        0,
        0,
        hold,
      );
    voice(track, t + 3 * d, "sine", pitch, pitch, 0.64, 0.04, 0.018, 0, 0.57);
    if (mode === "duelist")
      voice(
        track,
        t,
        "sine",
        pitch * 2.01,
        pitch * 2,
        0.84,
        0.036,
        0.003,
        0,
        -0.45,
      );
  }
  if (!i) {
    const span = score.once && bar === 3 ? 2.75 : 15 * d;
    chord.forEach((n, j) => {
      const pitch = hz(n);
      voice(
        track,
        t,
        "sawtooth",
        pitch,
        pitch,
        span + 0.52,
        0.044,
        0.14,
        bridge ? 1080 : 710,
        (j - 1) * 0.65,
        span,
      );
      voice(
        track,
        t,
        "triangle",
        pitch * 1.006,
        pitch * 1.006,
        span + 0.7,
        0.047,
        0.19,
        0,
        (1 - j) * 0.65,
        span,
      );
    });
    voice(
      track,
      t,
      "sine",
      hz(root),
      hz(root),
      span + 0.3,
      0.083,
      0.03,
      0,
      0,
      span,
    );
    if ((bar % 4 === 0 || (score.once && bar === 3)) && mode !== "defeat")
      voice(track, t, "noise", 10600, 2800, 2.85, 0.092, 0.011, 0, -0.4);
  }
  if (score.once) return;
  if (mode === "finale") {
    // Let the fanfare breathe over half-time kettledrums and pealing bells.
    if (!i || (interlude && i % 4 === 0)) {
      const bell = hz(chord[(i / 4) % 3] + 24);
      voice(track, t, "sine", bell, bell, 2.3, 0.067, 0.009, 0, -0.45);
      voice(
        track,
        t,
        "sine",
        bell * 2.01,
        bell * 2.01,
        0.83,
        0.019,
        0.004,
        0,
        0.45,
      );
    }
    if (!interlude && (i === 0 || i === 8 || (fill && bar !== 23))) {
      const drum = hz(root + (i === 8 ? 7 : 0));
      voice(
        track,
        t,
        "sine",
        drum * 1.8,
        drum,
        0.84,
        fill ? 0.14 : 0.26,
        0.004,
        0,
        0,
        0.09,
      );
      voice(track, t, "noise", 1500, 180, 0.38, 0.09);
    }
    return;
  }
  if (intense) {
    // Double-time string ostinato above the boss theme, with low drum replies.
    const accent = hz(chord[[0, 1, 2, 1][i % 4]] + 12);
    voice(
      track,
      t,
      "sawtooth",
      accent,
      accent,
      d * 1.7,
      0.049,
      0.008,
      1700,
      i % 2 ? 0.53 : -0.53,
    );
    if (i % 4 === 2)
      voice(track, t, "triangle", 164, 52, 0.24, 0.174, 0.006, 650);
    if (i === 0 || i === 8) {
      voice(
        track,
        t,
        "sawtooth",
        hz(root + 12),
        hz(root + 12),
        d * 7,
        0.078,
        0.037,
        870,
        -0.2,
        d * 4,
      );
      voice(track, t, "noise", 8100, 1600, 0.55, 0.05);
    }
  }

  if (score.bass.includes(i)) {
    const pitch = hz(root + (i % 4 === 2 && !siege ? 12 : 0));
    voice(
      track,
      t,
      "sawtooth",
      pitch,
      pitch,
      d * 3,
      0.123,
      0.006,
      siege ? 680 : 415,
      0,
      d * 0.61,
    );
  }
  if (rush || final || !(i % 2)) {
    const index = (rush || final ? i : i / 2) % 8;
    const pitch = hz(chord[[0, 1, 2, 1, 0, 2, 1, 2][index]] + (siege ? 0 : 12));
    voice(
      track,
      t,
      siege ? "square" : "triangle",
      pitch,
      pitch,
      3 * d,
      0.052,
      0.009,
      1450,
      index % 2 ? 0.56 : -0.56,
    );
  }
  if (score.kick.includes(i) && (!bridge || i % 4 === 0)) {
    voice(track, t, "sine", 155, 51, 0.115, 0.31, 0.002, 0, 0, 0.067);
    voice(track, t + 0.038, "sine", 56, 38, 0.41, 0.25);
    voice(track, t, "noise", 4300, 610, 0.085, 0.105);
  }
  if (siege ? i === 8 : i % 8 === 4) {
    voice(track, t, "noise", 4400, 1050, 0.46, 0.16);
    voice(track, t, "triangle", 215, 127, 0.29, 0.155);
    voice(track, t + 0.024, "noise", 2400, 870, 0.51, 0.08, 0.008, 0, -0.28);
  }
  if (
    (fill && (bar % 8 === 7 || !(i % 2))) ||
    (mode === "duel" && [3, 7, 11].includes(i)) ||
    (mode === "warden" && [2, 6, 14].includes(i)) ||
    (mode === "escort" && [11, 13].includes(i))
  ) {
    const pitch = 205 - (i % 4) * 33;
    voice(
      track,
      t,
      "sine",
      pitch,
      pitch * 0.59,
      0.55,
      0.19,
      0.003,
      0,
      ((i % 4) - 1.5) * 0.35,
    );
    voice(track, t, "noise", 2300, 560, 0.15, 0.078);
  }
  if (!(i % 2) || final || rush)
    voice(
      track,
      t,
      "noise",
      10500,
      6500,
      i % 4 === 2 ? 0.24 : 0.073,
      i % 2 ? 0.025 : 0.05,
      0.002,
      0,
      0.33,
    );
}

// Peak the rush of air just before contact. Heavier strikes leave more
// low-end resonance, while the jab has a short, bright glove slap.
const strikes = {
  jab: { peak: 0.085, air: 3600, snap: 5100, body: 155, tail: 0.21 },
  kick: { peak: 0.146, air: 1750, snap: 2650, body: 103, tail: 0.36 },
  uppercut: { peak: 0.16, air: 4200, snap: 3900, body: 118, tail: 0.41 },
  sweep: { peak: 0.133, air: 960, snap: 1850, body: 134, tail: 0.28 },
};

function melee(name, action) {
  const { peak, air, snap, body, tail } = strikes[action] ?? strikes.jab;
  const t = ctx.currentTime;
  // Vary tuning without consuming random numbers used by combat.
  const tune = 1 + 0.055 * Math.sin(t * 93);
  const low = body * tune;
  if (name === "swing") {
    voice(
      fx,
      t,
      "noise",
      330,
      air * tune,
      peak + 0.13,
      0.25,
      peak,
      0,
      0,
      peak + 0.018,
    );
    voice(fx, t, "noise", 810, 160, peak + 0.18, 0.29, peak * 0.75);
    return;
  }
  if (name === "hit") {
    voice(fx, t, "noise", snap * tune, 520, 0.115, 0.43, 0.001);
    voice(fx, t + 0.005, "noise", 950 * tune, 145, tail, 0.39, 0.004);
    voice(
      fx,
      t + 0.008,
      "sine",
      low * 2.2,
      low * 0.68,
      tail,
      0.34,
      0.006,
      0,
      0,
      tail * 0.083,
    );
    if (action === "sweep")
      voice(fx, t + 0.021, "noise", 2800, 330, 0.32, 0.17, 0.035);
    return;
  }
  // A padded stop under the armor clack. Only perfect guards ring out.
  const parry = name === "parry";
  voice(fx, t, "noise", parry ? 7800 : 4600, 1050, 0.17, 0.32, 0.001);
  voice(fx, t, "triangle", low * 1.8, low, 0.18, 0.21, 0.002, 860);
  for (const f of [610, 977, 1640])
    voice(fx, t, "sine", f * tune, f * tune * 0.98, 0.26, 0.066);
  if (parry)
    for (const f of [880, 1320, 1760])
      voice(fx, t + (f - 880) / 12000, "triangle", f * 0.97, f, 0.82, 0.098);
}

export function effect(name, action) {
  if (!ctx || !fxOn) return;
  const sound = (
    type,
    from,
    to,
    len,
    gain,
    delay = 0,
    attack = 0.003,
    cutoff = 0,
  ) =>
    voice(
      fx,
      ctx.currentTime + delay,
      type,
      from,
      to,
      len,
      gain,
      attack,
      cutoff,
    );
  switch (name) {
    case "move":
      sound("triangle", 670, 890, 0.095, 0.118);
      break;
    case "select":
      sound("sine", 523, 523, 0.16, 0.12);
      sound("triangle", 784, 784, 0.26, 0.14, 0.065);
      break;
    case "swing":
    case "hit":
    case "block":
    case "parry":
      melee(name, action);
      break;
    case "roll":
      sound("noise", 380, 3400, 0.65, 0.21, 0, 0.066);
      sound("triangle", 280, 54, 0.32, 0.1);
      break;
    case "shield":
      sound("noise", 3800, 320, 0.31, 0.21);
      sound("sine", 154, 81, 0.44, 0.22);
      sound("triangle", 370, 740, 0.36, 0.13, 0.025, 0.05);
      break;
    case "fire":
      sound("sawtooth", 1250, 112, 0.19, 0.108, 0, 0.003, 2500);
      sound("sine", 420, 80, 0.13, 0.15);
      break;
    case "special":
      sound("noise", 320, 7400, 0.8, 0.25, 0, 0.24);
      sound("sawtooth", 116, 930, 0.59, 0.135, 0, 0.2, 1600);
      sound("sine", 276, 38, 0.61, 0.31, 0.24);
      break;
    case "explode":
      sound("noise", 2500, 84, 1.7, 0.41);
      sound("noise", 770, 135, 1.3, 0.34, 0.11, 0.08);
      sound("sine", 134, 28, 1.24, 0.34);
      break;
    case "damage":
      sound("sawtooth", 174, 44, 0.47, 0.18, 0, 0.003, 1100);
      sound("noise", 2700, 240, 0.49, 0.33);
      break;
    case "impact":
      sound("noise", 4900, 310, 0.24, 0.31);
      sound("sine", 177, 43, 0.33, 0.32, 0.009);
      break;
  }
}
