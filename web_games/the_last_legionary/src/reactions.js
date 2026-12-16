import { MathUtils } from "three";
const { smoothstep } = MathUtils;

// A contact is timestamped in simulation time. These offsets affect the rig
// only, so the input buffer and counter window never wait for a recovery pose.
export function response(f, t, opponent) {
  const hit = f.reaction;
  const age = hit ? t - hit.t : Infinity;
  const strength = hit?.armored ? 0.18 : hit?.counterHit ? 1.2 : 1;
  const envelope = (peak, end) =>
    strength *
    smoothstep(age, hit?.trade ? 0.018 : 0, peak) *
    (1 - smoothstep(age, peak, end));
  const brace = hit?.blocked ? envelope(0.048, 0.205) : 0;
  const parry = hit?.parried ? envelope(0.06, 0.25) : 0;
  const anticipating =
    f.guard && opponent?.action === "sweep" && opponent.time > 0
      ? smoothstep(strikePhase(opponent, t), 0, 0.34)
      : 0;
  const low = Math.max(
    anticipating,
    hit?.blocked && hit.move === "sweep"
      ? 1 - smoothstep(age, 0.065, 0.235)
      : 0,
  );
  const clean = hit && !hit.blocked;
  const stumble = clean && hit.move === "sweep" ? envelope(0.115, 0.355) : 0;
  const lift = clean && hit.move === "uppercut" ? envelope(0.085, 0.265) : 0;
  const fold =
    clean && hit.move === "kick" && !hit.special ? envelope(0.078, 0.255) : 0;
  const snap = clean && hit.move === "jab" ? envelope(0.045, 0.188) : 0;
  const nova = clean && hit.special ? envelope(0.105, 0.45) : 0;
  const deflected = f.contact?.parried
    ? 1 - smoothstep(t - f.contact.t, 0.035, 0.23)
    : 0;
  const hurt = Math.max(stumble, lift, fold, snap, nova, 0.42 * deflected);
  return {
    brace,
    parry,
    low,
    stumble: Math.min(1, stumble),
    hurt: Math.min(1, hurt),
    offset: hit
      ? -hit.push * (1 - smoothstep(age, 0, hit.blocked ? 0.16 : 0.115))
      : 0,
    pitch:
      0.16 * snap +
      0.245 * lift -
      0.28 * fold -
      0.16 * stumble +
      0.38 * nova +
      0.08 * brace +
      0.09 * deflected,
    turn:
      -0.32 * snap - 0.15 * lift + 0.21 * fold + 0.24 * stumble - 0.18 * parry,
    nod: 0.29 * snap + 0.38 * lift - 0.12 * fold + 0.19 * nova - 0.11 * brace,
    sink:
      0.065 * fold + 0.18 * stumble + 0.05 * brace + 0.13 * low - 0.038 * lift,
  };
}

export function strikePhase(f, t) {
  if (!f.action && f.contact?.trade) {
    const age = t - f.contact.t;
    return age < 0.12 ? 0.45 + 0.55 * smoothstep(age, 0.018, 0.12) : 0;
  }
  if (f.contact?.parried && f.action === f.contact.move) {
    const age = t - f.contact.t;
    return age < 0.155 ? 0.45 + 0.55 * smoothstep(age, 0, 0.155) : 0;
  }
  if (!f.time) return 0;
  // A miss adds time only to the final 55% of the move.
  const u = f.whiff
    ? 1 - (0.55 * f.time) / ((f.duration - f.whiff) * 0.55 + f.whiff)
    : 1 - f.time / f.duration;
  if (!f.contact || f.action !== f.contact.move) return u;
  const age = t - f.contact.t;
  // Catch the extension for a few frames, then release into normal recovery.
  return MathUtils.lerp(0.45, u, smoothstep(age, 0.018, 0.105));
}
