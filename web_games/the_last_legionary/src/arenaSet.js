import * as T from "three";
import { capitalKit } from "./capitalKit";

const sets = new Map();
// Painted metal, exposed trim and the color of the inset guide lamps.
const finishes = {
  duel: [0x46576c, 0x8396a7, 0xffcd82],
  duelist: [0x567782, 0xbfd6d9, 0x94eaff],
  bruiser: [0x513934, 0x99582f, 0xff7736],
  phantom: [0x302d48, 0x68618c, 0xc29aff],
  warden: [0x161924, 0xcb9144, 0xffe5ab],
  marshal: [0x393439, 0x826553, 0xff7144],
};

export function arenaSet(mode) {
  if (sets.has(mode)) return sets.get(mode);
  const root = new T.Group();
  root.name = mode + " architecture";
  const { box, tube, finish } = capitalKit(root, false, "arena");
  const [paint, trim, lamp] = finishes[mode] ?? finishes.duel;
  const iron = 0x222938,
    recess = 0x0c1018;
  const vault = mode === "warden";

  function beam(c, x, y, endX, endY, z, w, d, finish = "hull") {
    const dx = endX - x,
      dy = endY - y;
    box(
      c,
      (x + endX) / 2,
      (y + endY) / 2,
      z,
      w,
      Math.hypot(dx, dy),
      d,
      0.009,
      finish,
      0,
      0,
      -Math.atan2(dx, dy),
    );
  }

  // A continuous shadow gap beneath separately fastened sill plates.
  box(recess, 0, 0.046, -2.83, 18, 0.155, 0.28, 0);
  for (let i = -5; i <= 5; i++) {
    const x = i * 1.6;
    box(paint, x, 0.087, -2.79, 1.584, 0.122, 0.255, 0.018);
    box(trim, x, 0.142, -2.73, 1.57, 0.018, 0.115, 0, "turbine");
    if (vault) {
      box(trim, x, 0.055, -2.655, 1.58, 0.012, 0.018, 0, "turbine");
      box(
        trim,
        x,
        0.091,
        -2.65,
        0.07,
        0.07,
        0.026,
        0,
        "turbine",
        0,
        0,
        Math.PI / 4,
      );
    } else {
      box(recess, x, 0.084, -2.66, 0.51, 0.065, 0.025, 0);
      for (const side of [-1, 1]) {
        box(
          lamp,
          x + side * 0.105,
          0.091,
          -2.645,
          0.188,
          0.015,
          0.007,
          0,
          "light",
        );
        box(iron, x + side * 0.692, 0.076, -2.76, 0.1, 0.172, 0.29, 0.009);
        box(
          trim,
          x + side * 0.692,
          0.098,
          -2.61,
          0.028,
          0.028,
          0.014,
          0,
          "turbine",
        );
      }
    }
  }

  for (const s of [-1, 1]) {
    // Keep tall uprights outside the central sightline, even during a pan.
    if (vault) {
      // Fluted black piers with a spreading stepped plinth and gilt reveals.
      for (let j = 0; j < 2; j++) {
        const x = s * (4.18 + j * 2.22);
        box(paint, x, 2.22, -3.24, 0.74, 5, 0.78, 0.075, "ceramic");
        for (let i = -2; i <= 2; i++) {
          const xx = x + i * 0.137;
          tube(
            i % 2 ? trim : iron,
            [
              [xx, 0.4, -2.85],
              [xx, 4.8, -2.85],
            ],
            i % 2 ? 0.019 : 0.055,
            "turbine",
          );
        }
        box(lamp, x, 2.61, -2.788, 0.027, 3.6, 0.02, 0, "light");
        for (const [y, w, h, c] of [
          [0.12, 1.25, 0.24, paint],
          [0.255, 1.19, 0.045, trim],
          [0.38, 1.06, 0.21, paint],
          [0.51, 0.98, 0.058, trim],
          [0.62, 0.86, 0.16, paint],
          [0.72, 0.84, 0.036, trim],
        ]) {
          box(
            c,
            x,
            y,
            -3.22,
            w,
            h,
            w * 0.84,
            0.022,
            c === trim ? "turbine" : "ceramic",
          );
        }
      }
      continue;
    }
    if (mode === "marshal") {
      // Armored observation window with a dogleg at console height.
      for (const [z, w, c] of [
        [-3.47, 0.62, iron],
        [-3.16, 0.42, paint],
        [-2.98, 0.075, trim],
      ]) {
        beam(c, s * 4.38, -0.1, s * 3.57, 1.14, z, w, 0.32);
        beam(c, s * 3.57, 1.12, s * 5.48, 4.5, z, w, 0.32);
      }
      box(iron, s * 4.68, 0.27, -3.06, 3.28, 0.68, 0.68, 0.06);
      box(paint, s * 4.68, 0.67, -3.04, 3.36, 0.27, 0.73, 0.035, "hull", 0.31);
      for (let j = 0; j < 3; j++) {
        const x = s * (3.38 + j * 1.1);
        box(recess, x, 0.705, -2.667, 0.62, 0.123, 0.034, 0, "glass", 0.31);
        for (let k = 0; k < 5; k++)
          box(
            k === 0 ? lamp : 0xad885d,
            x + s * (k * 0.065 - 0.21),
            0.715,
            -2.641,
            0.04,
            0.021,
            0.012,
            0,
            "light",
          );
        for (let k = -4; k <= 4; k++)
          box(recess, x + k * 0.07, 0.36, -2.708, 0.043, 0.25, 0.045, 0);
      }
      continue;
    }

    const foundry = mode === "bruiser",
      frost = mode === "duelist",
      night = mode === "phantom";
    const base = s * (foundry ? 3.62 : 3.84);
    // Side catwalks extend into the landscape. Open rails show sky between posts.
    box(iron, s * 5.57, 0.045, -3.64, 5.1, 0.18, 1.51, 0.018);
    for (let i = 0; i < 5; i++) {
      const x = s * (3.18 + i * 1.15);
      box(paint, x, 0.48, -4.21, 0.057, 0.74, 0.068, 0);
    }
    for (const y of [0.49, 0.85])
      tube(
        trim,
        [
          [s * 3.15, y, -4.21],
          [s * 7.92, y, -4.21],
        ],
        0.022,
        "turbine",
      );
    if (foundry) {
      // Large insulated bends, compression bands and smaller return lines.
      for (let i = 0; i < 4; i++) {
        const x = base + s * i * 0.36,
          y = (s < 0 ? 2.66 : 3.45) - 0.36 * i;
        const r = i === 1 ? 0.195 : 0.112;
        tube(
          i === 1 ? trim : paint,
          [
            [x, 0, -3.36],
            [x, y - 0.36, -3.36],
            [x + s * 0.085, y - 0.1, -3.36],
            [x + s * 0.34, y, -3.36],
            [s * 8, y, -3.36],
          ],
          r,
          "hull",
          14,
        );
        for (const h of [0.36, 1.03, y - 0.4])
          tube(
            iron,
            [
              [x, h, -3.36],
              [x, h + 0.088, -3.36],
            ],
            r + 0.023,
            "turbine",
            14,
          );
      }
    } else if (night) {
      // Suspended signal bundles and violet slots on the relay mast.
      box(iron, base, 2.25, -3.65, 0.38, 4.55, 0.5, 0.04);
      for (let j = 0; j < 3; j++) {
        const y = 1.1 + j * 0.92;
        box(paint, base, y, -3.62, 0.55, 0.76, 0.69, 0.048);
        box(recess, base, y, -3.27, 0.102, 0.6, 0.04, 0);
        box(lamp, base, y, -3.246, 0.022, 0.49, 0.014, 0, "light");
        tube(
          iron,
          [
            [base, y, -3.54],
            [s * 4.6, y - 0.24, -3.44],
            [s * 5.5, y + 0.42, -3.76],
            [s * 6.1, 4.7, -4],
          ],
          0.026,
        );
      }
    } else if (frost) {
      // Triangulated mining trestle carrying the aerial tram.
      for (const x of [base, base + s * 0.74])
        beam(paint, x, 0, x, 3.32, -3.79, 0.12, 0.25);
      for (let i = 0; i < 4; i++)
        beam(
          trim,
          base + s * 0.74 * (i % 2),
          i * 0.8,
          base + s * 0.74 * (1 - (i % 2)),
          i * 0.8 + 0.8,
          -3.81,
          0.077,
          0.14,
        );
      for (const z of [-3.69, -4.07])
        tube(
          iron,
          [
            [base, 2.45, z],
            [s * 3.61, 3.24, z],
            [s * 2.03, 5.23, z],
          ],
          0.021,
        );
      box(trim, base + s * 0.36, 2.54, -3.76, 1.33, 0.15, 0.6, 0.016);
    } else {
      // Outpost antennae and stays leave the planet's limb unobstructed.
      const h = s < 0 ? 2.36 : 1.35;
      tube(
        trim,
        [
          [base, 0, -3.6],
          [base, h, -3.6],
        ],
        0.047,
        "turbine",
      );
      for (const dx of [-0.45, 0.45])
        beam(iron, base + dx, 0, base, h * 0.72, -3.6, 0.055, 0.082);
      box(paint, base, h, -3.6, 0.14, 0.21, 0.15);
      box(lamp, base, h + 0.12, -3.6, 0.082, 0.047, 0.085, 0, "light");
    }

    if (foundry) {
      // Pipes continue down into a recessed furnace trough.
      for (let j=0;j<6;j++){
        const x=s*(3.19+j*.25);
        box(iron,x,.205,-2.98,.22,.3,.44,.016);
        for (let i=0;i<3;i++)
          box(i===1?0xffbe61:lamp,x,.145+i*.059,-2.746,.155,.03,.02,0,"light");
      }
      tube(trim,[[s*3.11,.17,-3.26],[s*3.11,.54,-3.26],[s*3.2,.63,-3.26],[s*5,.63,-3.26]],.061,"turbine");
      continue;
    }
    if (night) {
      // Armored cable runs fan out at the base of each signal mast.
      for(let i=0;i<5;i++){
        const x=base+s*(i-2)*.09;
        tube(i%2?trim:iron,[[x,.8,-3.39],[x,.39,-3.31],[x-s*.12,.22,-3.2],[x-s*.38,.12,-3.16]],.04,"turbine");
      }
      box(paint,base,.23,-3.57,.73,.31,.53,.035);
      continue;
    }
    if(frost){
      for (let i=0;i<3;i++){
        const x=base+s*(i*.41-.2);
        box(iron,x,.17,-3.28,.39,.34,.85,.023);
        box(0xcadfe8,x,.34,-3.28,.39,.045,.85,.016);
        beam(trim,x-.15,.04,x+.15,.29,-2.85,.055,.046);
      }
      continue;
    }
    // Service enclosures at the feet of the structures.
    const x = base + s * 0.18;
    box(paint, x, 0.39, -3.05, 1.09, 0.71, 0.67, 0.046);
    box(recess, x, 0.42, -2.712, 0.78, 0.38, 0.04, 0.014);
    for (let i = 0; i < 5; i++)
      box(
        iron,
        x,
        0.29 + i * 0.065,
        -2.67,
        0.72,
        0.029,
        0.086,
        0,
        "hull",
        0.32,
      );
    box(trim, x, 0.751, -3.04, 1.13, 0.047, 0.72, 0.012);
    box(lamp, x - s * 0.33, 0.667, -2.706, 0.127, 0.022, 0.02, 0, "light");
  }
  finish();
  for (const mesh of root.children) {
    mesh.name = mesh.name.replace("fighter", "architecture");
    mesh.castShadow = false;
  }
  sets.set(mode, root);
  return root;
}
