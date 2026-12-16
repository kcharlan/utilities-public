import { execFileSync } from "node:child_process";
import { writeFileSync, mkdirSync } from "node:fs";
import codecs from "../node_modules/playwright-core/lib/utilsBundle.js";
const n = 2048;
const photo = (id, map) =>
  codecs.jpegjs.decode(
    execFileSync(
      "curl",
      [
        "-fsSL",
        "https://dl.polyhaven.org/file/ph-assets/Textures/jpg/2k/" +
          id +
          "/" +
          id +
          "_" +
          map +
          "_2k.jpg",
      ],
      { maxBuffer: 12000000 },
    ),
  ).data;
const steel = photo("blue_metal_plate", "diff"),
  rust = photo("rusty_metal_02", "rough");
const pixels = Buffer.alloc(n * n * 4),
  relief = Buffer.alloc(n * n * 4);
let seed = 73;
const random = () =>
  (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296;
const byte = (v) => Math.min(255, Math.max(0, v));
function plate(x, y, w, h) {
  if (w >= 186 || h >= 145 || (Math.min(w, h) > 54 && random() < 0.53)) {
    const t = 0.28 + random() * 0.44;
    if (w > h * 1.38) {
      const k = Math.floor(w * t);
      plate(x, y, k, h);
      plate(x + k, y, w - k, h);
    } else {
      const k = Math.floor(h * t);
      plate(x, y, w, k);
      plate(x, y + k, w, h - k);
    }
    return;
  }
  const value = 174 + 66 * random(),
    vent = random() < 0.075 && w > 33 && h > 26,
    hatch = random() < 0.19;
  for (let j = 0; j < h; j++)
    for (let i = 0; i < w; i++) {
      const u = Math.min(i, w - i - 1),
        v = Math.min(j, h - j - 1),
        d = Math.min(u, v),
        a = ((y + j) * n + x + i) * 4;
      const slot = vent && u > 7 && v > 6 && j % 5 < 3;
      const pin = u === 4 && v === 4;
      const weather = (steel[a] + steel[a + 1] + steel[a + 2]) / 3 - 108;
      const chip = d < 4 && random() < 0.125;
      const line = d === 0 || slot || pin || (hatch && d === 6);
      const shade = line
        ? 48 + random() * 58
        : chip
          ? 250
          : value +
            weather * 0.54 +
            random() * 21 -
            11 +
            (d === 1 ? 22 : 0) -
            (d < 5 ? 14 : 0);
      pixels[a] = byte(shade);
      pixels[a + 1] = byte(shade + 2);
      pixels[a + 2] = byte(shade + 5);
      const r = line ? 42 : chip ? 202 : (d === 1 ? 162 : 127) + weather * 0.12;
      relief[a] = byte(r);
      relief[a + 1] = byte(
        line ? 234 : chip ? 65 : 88 + rust[a] * 0.35 + weather * 0.33,
      );
      relief[a + 2] = byte(r);
      pixels[a + 3] = relief[a + 3] = 255;
    }
}
plate(0, 0, n, n);
const pack = (data) =>
  "data:image/jpeg;base64," +
  codecs.jpegjs
    .encode({ width: n, height: n, data }, 91)
    .data.toString("base64");
mkdirSync("assets/capital", { recursive: true });
writeFileSync(
  "assets/capital/plate.json",
  JSON.stringify([pack(pixels), pack(relief)]),
);
