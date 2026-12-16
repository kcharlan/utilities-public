import * as T from "three";
import { cockpit } from "./shipFinish";

const shades = {
  player: [0xe9e0ca, 0xb23e20, 0x6ffaff, 0x225878],
  patrol: [0x982d2a, 0xd75232, 0xff733e, 0x284462],
  wingman: [0xd27a39, 0xf7d6a1, 0xffbc63, 0x70432f],
  runner: [0x584783, 0xbba3ea, 0xc589ff, 0x493d81],
};
const silver = 0xabb4bf,
  slate = 0x425569,
  seal = 0x111925;

function prow({ loft, tube, box, add }, key) {
  const [paint, accent, light] = shades[key];
  const runner = key === "runner",
    escort = key === "wingman";
  const length = runner ? 1.55 : escort ? 1.23 : 1.425;
  const tip = runner ? 0.018 : escort ? 0.104 : 0.052;
  const beam = runner ? 0.248 : escort ? 0.329 : 0.296;
  // Reinforced keel under the pressure cabin. The outboard shoulders
  // overlap the inboard wall of each engine nacelle.
  loft(
    slate,
    [
      [-length, 0, 0.003, tip, 0.034],
      [-length + 0.057, 0, -0.002, tip + 0.018, 0.048],
      [-0.925, 0, -0.006, 0.148, 0.096],
      [-0.624, 0, -0.008, 0.219, 0.157],
      [-0.21, 0, -0.021, beam, 0.21],
      [0.092, 0, -0.009, 0.341, 0.215],
      [0.355, 0, -0.006, 0.344, 0.214],
      [0.636, 0, 0.008, 0.278, 0.176],
      [0.902, 0, 0.004, 0.192, 0.126],
      [0.989, 0, 0.011, 0.121, 0.085],
    ],
    "dark",
    runner ? 0.89 : 0.63,
  );
  loft(
    paint,
    [
      [-length - 0.003, 0, 0.019, tip, 0.018],
      [-length + 0.087, 0, 0.044, tip + 0.027, 0.027],
      [-0.938, 0, 0.101, 0.14, 0.045],
      [-0.773, 0, 0.131, 0.165, 0.059],
      [-0.49, 0, 0.136, 0.235, 0.073],
      [-0.12, 0, 0.12, beam - 0.012, 0.093],
      [0.216, 0, 0.125, 0.305, 0.097],
      [0.506, 0, 0.135, 0.226, 0.095],
      [0.849, 0, 0.09, 0.162, 0.056],
    ],
    "hull",
    escort ? 0.42 : 0.73,
  );
  loft(
    paint,
    [
      [-0.94, 0, -0.066, 0.074, 0.048],
      [-0.544, 0, -0.135, 0.151, 0.06],
      [-0.192, 0, -0.179, 0.181, 0.087],
      [0.289, 0, -0.159, 0.174, 0.088],
      [0.729, 0, -0.086, 0.087, 0.049],
    ],
    "hull",
    0.65,
  );
  // Dorsal fairing and inset heat exchanger behind the glazing.
  loft(
    paint,
    [
      [0.174, 0, 0.204, 0.132, 0.046],
      [0.301, 0, 0.213, 0.176, 0.071],
      [0.539, 0, 0.186, 0.185, 0.089],
      [0.793, 0, 0.155, 0.143, 0.066],
      [0.958, 0, 0.09, 0.092, 0.041],
    ],
    "hull",
    0.57,
  );
  for (let i = 0; i < 7; i++) {
    const z = 0.416 + i * 0.056,
      y = 0.279 - i * 0.007;
    box(
      seal,
      0,
      y,
      z,
      0.229 - 0.009 * i,
      0.023,
      0.042,
      0.004,
      "dark",
      0.13,
      0,
      0,
      true,
    );
    box(
      i === 2 ? accent : silver,
      0,
      y + 0.014,
      z - 0.009,
      0.225 - 0.009 * i,
      0.008,
      0.017,
      0,
      "alloy",
      0.2,
      0,
      0,
      true,
    );
  }
  for (const side of [-1, 1]) {
    const x = (v) => side * v;
    loft(
      paint,
      [
        [-0.714, x(0.164), 0.025, 0.022, 0.031],
        [-0.554, x(0.221), 0.02, 0.053, 0.097],
        [-0.237, x(0.26), 0.028, 0.101, 0.139],
        [0.129, x(0.28), 0.029, 0.126, 0.145],
        [0.56, x(0.264), 0.025, 0.108, 0.116],
        [0.82, x(0.228), 0.02, 0.043, 0.066],
      ],
      "hull",
      0.55,
      20,
    );
    tube(
      silver,
      [
        [x(tip * 0.83), 0.033, -length + 0.013],
        [x(0.135), 0.088, -0.926],
        [x(0.187), 0.132, -0.626],
        [x(beam * 0.9), 0.149, -0.167],
        [x(0.268), 0.15, 0.191],
      ],
      0.009,
      "alloy",
    );
    tube(
      seal,
      [
        [x(0.109), -0.049, -0.98],
        [x(0.215), -0.073, -0.568],
        [x(0.29), -0.099, -0.19],
        [x(0.263), -0.098, 0.431],
      ],
      0.023,
      "dark",
    );
    tube(
      accent,
      [
        [x(0.119), -0.053, -0.946],
        [x(0.223), -0.075, -0.568],
        [x(0.302), -0.099, -0.19],
        [x(0.272), -0.098, 0.431],
      ],
      0.012,
      "ceramic",
    );
    for (let i = 0; i < 5; i++) {
      const z = -0.74 + i * 0.051;
      box(
        seal,
        x(0.149 + i * 0.011),
        0.122 + i * 0.003,
        z,
        0.063,
        0.019,
        0.028,
        0.003,
        "dark",
        0,
        side * 0.21,
        -side * 0.78,
        true,
      );
      box(
        i === 1 ? light : silver,
        x(0.158 + i * 0.011),
        0.129 + i * 0.003,
        z,
        0.04,
        0.014,
        0.008,
        0,
        i === 1 ? "light" : "alloy",
        0,
        side * 0.21,
        -side * 0.78,
        true,
      );
    }
    const lensX = x(tip + 0.026);
    add(
      new T.SphereGeometry(0.021, 12, 8)
        .scale(1, 0.59, 1.5)
        .translate(lensX, 0.024, -length + 0.099),
      light,
      "light",
    );
  }
  if (escort) {
    loft(
      seal,
      [
        [-length - 0.014, 0, 0.007, 0.088, 0.024],
        [-length + 0.029, 0, 0.014, 0.114, 0.049],
      ],
      "dark",
      0.4,
      16,
    );
    for (let i = -2; i <= 2; i++)
      box(
        i === 0 ? light : slate,
        i * 0.029,
        0.009,
        -length - 0.016,
        0.019,
        0.02,
        0.008,
        0,
        i === 0 ? "light" : "alloy",
      );
  } else {
    loft(
      accent,
      [
        [-length - 0.005, 0, 0.024, tip * 0.46, 0.015],
        [-0.989, 0, 0.132, 0.047, 0.012],
        [-0.794, 0, 0.186, 0.072, 0.01],
      ],
      "ceramic",
      0.53,
      12,
    );
  }
}

export function starCabin(model, kit, key) {
  const { box, tube, loft, add } = kit;
  const [paint, accent, light, tint] = shades[key];
  if (key !== "player") prow(kit, key);
  const glazing = new T.MeshPhysicalMaterial({
    color: tint,
    roughness: 0.12,
    metalness: 0.33,
    clearcoat: 1,
    clearcoatRoughness: 0.1,
    transparent: true,
    opacity: 0.67,
    depthWrite: false,
    envMapIntensity: 1.4,
  });
  cockpit(model, glazing);
  loft(
    seal,
    [
      [-0.861, 0, 0.172, 0.029, 0.032],
      [-0.694, 0, 0.173, 0.145, 0.052],
      [-0.225, 0, 0.165, 0.206, 0.052],
      [0.112, 0, 0.162, 0.174, 0.063],
      [0.386, 0, 0.173, 0.062, 0.047],
    ],
    "dark",
    0.59,
    24,
  );
  // Seat and pilot are visible through the transparent curved canopy.
  if (key === "player") {
    loft(
      seal,
      [
        [-0.733, 0, 0.211, 0.08, 0.014],
        [-0.48, 0, 0.212, 0.166, 0.038],
        [-0.206, 0, 0.216, 0.187, 0.036],
        [0.1, 0, 0.22, 0.163, 0.04],
        [0.214, 0, 0.226, 0.113, 0.031],
      ],
      "dark",
      0.58,
      24,
    );
  }
  box(
    0x222c3b,
    0,
    0.287,
    -0.111,
    0.199,
    0.163,
    0.074,
    0.03,
    "dark",
    -0.16,
    0,
    0,
    true,
  );
  box(
    0x3d4654,
    0,
    0.355,
    -0.101,
    0.119,
    0.064,
    0.079,
    0.017,
    "dark",
    0,
    0,
    0,
    true,
  );
  const oval = (c, x, y, z, w, h, d, f) =>
    add(
      new T.SphereGeometry(1, 20, 14).scale(w, h, d).translate(x, y, z),
      c,
      f,
      true,
    );
  oval(slate, 0, 0.262, -0.233, 0.117, 0.081, 0.098, "dark");
  oval(
    key === "player" ? 0xf3ead6 : silver,
    0,
    0.329,
    -0.264,
    0.067,
    0.072,
    0.078,
    "ceramic",
  );
  oval(0x26333d, 0, 0.333, -0.302, 0.067, 0.041, 0.054, "glass");
  for (const s of [-1, 1]) {
    oval(accent, s * 0.064, 0.324, -0.259, 0.01, 0.026, 0.026, "alloy");
    tube(
      paint,
      [
        [s * 0.061, 0.301, -0.171],
        [s * 0.083, 0.291, -0.28],
        [s * 0.047, 0.228, -0.313],
      ],
      0.013,
      "ceramic",
      6,
      true,
    );
    tube(
      0x96999e,
      [
        [s * 0.056, 0.345, -0.115],
        [s * 0.107, 0.325, -0.134],
        [s * 0.113, 0.243, -0.161],
      ],
      0.006,
      "alloy",
      5,
      true,
    );
    box(
      light,
      s * 0.104,
      0.247,
      -0.428,
      0.027,
      0.008,
      0.024,
      0,
      "light",
      0,
      0,
      0,
      true,
    );
  }
  box(
    seal,
    0,
    0.245,
    -0.555,
    0.228,
    0.088,
    0.111,
    0.021,
    "dark",
    0.21,
    0,
    0,
    true,
  );
  for (let i = -2; i <= 2; i++)
    box(
      i === 0 ? 0xffb565 : light,
      i * 0.036,
      0.267,
      -0.496,
      0.024,
      0.014,
      0.005,
      0,
      "light",
      0.18,
      0,
      0,
      true,
    );
}
