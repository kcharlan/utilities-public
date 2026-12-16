import { readFileSync, writeFileSync } from "node:fs";
import { Vector3 } from "three";
import { BVHLoader } from "three/addons/loaders/BVHLoader.js";

const names = { hips: "Hips", chest: "Spine1", neck: "Neck1", head: "Head" };
for (const side of ["Left", "Right"]) {
  for (const [key, bone] of Object.entries({
    Hip: "UpLeg",
    Knee: "Leg",
    Ankle: "Foot",
    Toe: "ToeBase",
    Shoulder: "Arm",
    Elbow: "ForeArm",
    Wrist: "Hand",
  }))
    names[side.toLowerCase() + key] = side + bone;
}
function read(source) {
  const { skeleton, clip } = new BVHLoader().parse(
    readFileSync(process.argv[2] + "/" + source + ".bvh", "utf8"),
  );
  const tracks = clip.tracks.map((t) => {
    const [bone, key] = t.name.split(".");
    return [skeleton.getBoneByName(bone)[key], t.values, t.getValueSize()];
  });
  return (frame) => {
    for (const [value, data, size] of tracks)
      value.fromArray(data, frame * size);
    skeleton.bones[0].updateMatrixWorld(true);
    return Object.fromEntries(
      Object.entries(names).map(([key, name]) => [
        key,
        new Vector3().setFromMatrixPosition(
          skeleton.getBoneByName(name).matrixWorld,
        ),
      ]),
    );
  };
}
// BVH frame 0 is the conversion's calibration pose. Allow 12cm above
// the head joint and 4cm below the toe joint on a 1.8m reference rig.
function extract(source, start, end, step, yaw) {
  const sample = read(source);
  const reference = sample(0);
  const scale = 1.64 / (reference.head.y - reference.leftToe.y);
  const up = new Vector3(0, 1, 0);
  const frames = [];
  for (let frame = start; frame <= end; frame += step) {
    const p = sample(frame);
    const origin = p.hips.clone();
    origin.y =
      Math.min(
        p.leftToe.y,
        p.rightToe.y,
        p.leftAnkle.y - 0.05 / scale,
        p.rightAnkle.y - 0.05 / scale,
      ) -
      0.04 / scale;
    const positions = Object.values(p).flatMap((v) =>
      v
        .sub(origin)
        .applyAxisAngle(up, yaw)
        .multiplyScalar(scale * 1000)
        .toArray()
        .map(Math.round),
    );
    frames.push(positions);
  }
  return frames;
}
const data = {
  joints: Object.keys(names),
  idle: extract("17_10", 1705, 1737, 2, 1.3),
  jab: extract("79_08", 149, 173, 1, 1.78),
  kick: extract("144_05", 322, 394, 3, Math.PI / 2),
};
writeFileSync(
  new URL("../assets/motion/clips.json", import.meta.url),
  JSON.stringify(data) + "\n",
);
