# Motion capture

The data used in this project was obtained from mocap.cs.cmu.edu. The database was created with funding from NSF EIA-0196217.

The [CMU Graphics Lab Motion Capture Database](https://mocap.cs.cmu.edu/) permits all uses. Bruce Hahne's 2010 MotionBuilder BVH conversion adds no restrictions under its [usage rights](https://github.com/una-dinosauria/cmu-mocap/blob/09a07f54f3bbb58797325f009282d0b2048a2871/READMEFIRST.txt). The files below come from the una-dinosauria mirror.

| Game motion | CMU recording | BVH frames (inclusive, zero-based) | Sample stride |
| --- | --- | --- | --- |
| Guard weight shift | 17_10 boxing | 1705–1737 | 2 |
| Right jab | 79_08 boxing | 149–173 | 1 |
| Right front kick | 144_05 front kicking | 322–394 | 3 |

The converter evaluates the skeleton with Three.js, removes horizontal travel, rotates toward positive X, scales the calibration pose to a common stature and grounds the supporting foot. Each row contains joint positions in millimetres in the order listed in `joints`. The game interpolates samples, reverses the guard smoothly to loop and sets strike timing independently of capture speed.

## Rebuild the samples

The game and regular builds use the packaged samples offline. To reproduce `clips.json` from the game directory with npm dependencies installed, run

```sh
(
set -e
source_dir=$(mktemp -d)
trap 'rm -r "$source_dir"' EXIT
base=https://raw.githubusercontent.com/una-dinosauria/cmu-mocap/09a07f54f3bbb58797325f009282d0b2048a2871/data
for clip in 017/17_10 079/79_08 144/144_05
do
  curl -fsSL "$base/$clip.bvh" -o "$source_dir/${clip#*/}.bvh" || exit 1
done
node tools/motion.mjs "$source_dir"
)
```
