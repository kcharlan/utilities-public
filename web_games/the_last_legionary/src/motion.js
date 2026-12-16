import { Vector3 } from "three";
import clips from "../assets/motion/clips.json";

// Coordinates in metres. X points toward the opponent, Z toward the
// fighter's right. Each attack reaches full extension halfway through.
export function sampleMotion(name, progress) {
  const frames = clips[name];
  const t =
    name === "idle"
      ? (1 - Math.cos(progress * 2 * Math.PI)) / 2
      : Math.min(1, Math.max(0, progress));
  const frame = t * (frames.length - 1);
  const i = Math.min(frames.length - 2, Math.floor(frame));
  const a = frames[i],
    b = frames[i + 1];
  const axis = (j) => (a[j] + (b[j] - a[j]) * (frame - i)) / 1000;
  const pose = {};
  clips.joints.forEach((key, index) => {
    const j = index * 3;
    pose[key] = new Vector3(axis(j), axis(j + 1), axis(j + 2));
  });
  return pose;
}
