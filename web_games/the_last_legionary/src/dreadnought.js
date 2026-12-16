import * as T from "three";

const coal = 0x20242c,
  steel = 0x59616b,
  pewter = 0xa8a6a0;
const lacquer = 0x9a3028,
  wine = 0x5d2023,
  brass = 0xc18350;
const amber = 0xffad53,
  hot = 0xff4715,
  ice = 0xb3def1;
const tau = Math.PI * 2;

// The aperture sits behind a segmented collar. Profile pairs are radius and
// distance along the keel, traced from the center out toward the armor.
function aperture({ add }) {
  function turn(color, profile, finish, count = 1, fill = 1, detail = false) {
    const points = profile.map(([r, z]) => new T.Vector2(r, z));
    const pitch = tau / count;
    for (let j = 0; j < count; j++) {
      const arc = new T.LatheGeometry(
        points,
        Math.max(2, Math.ceil(80 / count)),
        (j - fill / 2) * pitch,
        fill * pitch,
      );
      add(arc.rotateX(Math.PI / 2), color, finish, detail);
    }
  }
  turn(
    0xfff4c6,
    [
      [0, -1.304],
      [0.06, -1.3],
      [0.089, -1.28],
    ],
    "light",
  );
  turn(
    amber,
    [
      [0.089, -1.28],
      [0.11, -1.26],
      [0.132, -1.227],
    ],
    "light",
  );
  turn(
    hot,
    [
      [0.132, -1.227],
      [0.169, -1.21],
      [0.213, -1.25],
    ],
    "light",
  );
  turn(
    wine,
    [
      [0.117, -1.25],
      [0.14, -1.28],
      [0.155, -1.275],
      [0.19, -1.235],
    ],
    "alloy",
    32,
    0.72,
    true,
  );
  turn(
    coal,
    [
      [0.179, -1.222],
      [0.203, -1.306],
      [0.223, -1.325],
      [0.319, -1.285],
      [0.393, -1.14],
      [0.424, -0.94],
    ],
    "dark",
  );
  turn(
    brass,
    [
      [0.181, -1.244],
      [0.191, -1.296],
      [0.198, -1.312],
      [0.207, -1.31],
    ],
    "alloy",
    48,
    0.59,
    true,
  );
  turn(
    amber,
    [
      [0.215, -1.323],
      [0.225, -1.337],
      [0.236, -1.333],
    ],
    "light",
    12,
    0.85,
  );
  turn(
    steel,
    [
      [0.237, -1.324],
      [0.251, -1.349],
      [0.279, -1.343],
      [0.308, -1.292],
    ],
    "alloy",
    36,
    0.88,
  );
  turn(
    lacquer,
    [
      [0.296, -1.299],
      [0.314, -1.314],
      [0.356, -1.289],
      [0.407, -1.153],
      [0.431, -1.04],
    ],
    "hull",
    12,
    0.87,
  );
  turn(
    pewter,
    [
      [0.258, -1.339],
      [0.268, -1.357],
      [0.311, -1.358],
      [0.339, -1.321],
      [0.36, -1.273],
    ],
    "alloy",
    6,
    0.205,
  );
  turn(
    hot,
    [
      [0.36, -1.282],
      [0.37, -1.261],
    ],
    "light",
    24,
    0.62,
    true,
  );
  turn(
    coal,
    [
      [0.276, -1.36],
      [0.307, -1.361],
    ],
    "dark",
    6,
    0.11,
    true,
  );
  turn(
    brass,
    [
      [0.326, -1.31],
      [0.328, -1.313],
      [0.334, -1.309],
    ],
    "alloy",
    12,
    0.55,
    true,
  );
}

export function dreadnought(model, kit) {
  const { add, box, loft, tube, bridge } = kit;
  function pedestal(x, y, z, r) {
    for (const [height, radius, color] of [
      [0, 1, coal],
      [0.029, 0.91, pewter],
      [0.039, 0.856, steel],
      [0.054, 0.677, coal],
    ]) {
      const collar = new T.CylinderGeometry(
        r * radius * 0.945,
        r * radius,
        0.038,
        24,
      );
      add(collar.translate(x, y + height, z), color, "alloy", true);
    }
    add(
      new T.SphereGeometry(0.58 * r, 24, 12)
        .scale(1, 0.7, 1)
        .translate(x, y + 0.067, z),
      pewter,
      "alloy",
      true,
    );
  }
  // Dark pressure hull showing through the gaps in the overlapping mantles.
  loft(
    coal,
    [
      [-1.115, 0, 0, 0.389, 0.385],
      [-0.85, 0, -0.015, 0.529, 0.455],
      [-0.33, 0, -0.032, 0.82, 0.489],
      [0.44, 0, 0, 1.08, 0.452],
      [1.18, 0, 0.018, 0.87, 0.417],
      [1.41, 0, 0.02, 0.7, 0.351],
    ],
    "dark",
    0.76,
  );
  aperture(kit);
  loft(wine, [
    [-1.187, 0, -0.351, 0.174, 0.048],
    [-1.046, 0, -0.366, 0.281, 0.122],
    [-0.61, 0, -0.353, 0.41, 0.22],
    [0.39, 0, -0.339, 0.521, 0.237],
    [1.172, 0, -0.292, 0.431, 0.158],
  ]);
  // Graduated plates climb up the spine toward the wheelhouse.
  for (let i = 0; i < 4; i++) {
    const z = -1.124 + i * 0.239,
      y = 0.365 + 0.058 * i,
      w = 0.167 + 0.057 * i;
    loft(i === 2 ? wine : lacquer, [
      [z, 0, y, w, 0.043],
      [z + 0.026, 0, y + 0.01, w + 0.02, 0.06],
      [z + 0.139, 0, y + 0.039, w + 0.082, 0.081],
      [z + 0.278, 0, y + 0.043, w + 0.109, 0.064],
    ]);
    loft(
      pewter,
      [
        [z - 0.006, 0, y, w * 0.47, 0.033],
        [z + 0.012, 0, y + 0.031, w * 0.51, 0.029],
        [z + 0.106, 0, y + 0.084, w * 0.64, 0.019],
      ],
      "alloy",
      0.6,
      12,
      true,
    );
  }
  loft(steel, [
    [-0.26, 0, 0.407, 0.293, 0.095],
    [0.025, 0, 0.477, 0.44, 0.198],
    [0.628, 0, 0.475, 0.619, 0.324],
    [1.24, 0, 0.367, 0.41, 0.273],
    [1.381, 0, 0.288, 0.328, 0.212],
  ]);
  for (let i = 0; i < 2; i++) {
    const w = i ? 0.286 : 0.479,
      z = i ? 0.32 : 0.012,
      y = i ? 0.927 : 0.729;
    loft(
      coal,
      [
        [z, 0, y, w, 0.078],
        [z + 0.118, 0, y, w + 0.064, 0.094],
        [z + 0.661, 0, y - 0.024, w * 0.88, 0.118],
        [z + 0.812, 0, y - 0.059, w * 0.66, 0.102],
      ],
      "dark",
    );
    bridge(0, y, z, w * 1.92, 0.097, i ? 8 : 14);
    for (const sign of [-1, 1]) {
      const h = y + sign * 0.076;
      loft(sign === -1 ? steel : i ? pewter : lacquer, [
        [z - 0.095, 0, h, w + 0.008, 0.019],
        [z - 0.064, 0, h, w + 0.043, 0.028],
        [z + 0.121, 0, h + 0.006, w + 0.096, 0.042],
        [z + 0.598, 0, h, w * 0.996, 0.044],
        [z + 0.802, 0, h - 0.041, w * 0.739, 0.038],
      ]);
    }
  }
  pedestal(0, 1.044, 0.681, 0.137);
  for (const s of [-1, 1]) {
    // Sweep the broadside away from the narrow armored bow.
    const side = (
      color,
      rows,
      finish = "hull",
      e = 0.55,
      n = 24,
      detail = false,
    ) =>
      loft(
        color,
        rows.map(([z, x, y, w, h]) => [z, s * x, y, w, h]),
        finish,
        e,
        n,
        detail,
      );
    side(
      coal,
      [
        [-1.02, 0.582, 0.027, 0.14, 0.199],
        [-0.733, 0.723, 0.029, 0.31, 0.303],
        [-0.251, 0.943, 0.018, 0.522, 0.362],
        [0.66, 1.056, 0.05, 0.589, 0.34],
        [1.351, 1.028, 0.022, 0.492, 0.275],
      ],
      "dark",
    );
    for (let i = 0; i < 2; i++) {
      const x = s * (i ? 0.223 : 0.413),
        y = i ? 1.04 : 0.849,
        z = i ? 0.446 : 0.111;
      box(coal, x, y, z, 0.103, 0.028, 0.213, 0.012, "dark", 0, 0, 0, true);
      for (let j = 0; j < 6; j++) {
        box(
          steel,
          x,
          y + 0.014,
          z - 0.081 + j * 0.031,
          0.085,
          0.017,
          0.015,
          0,
          "alloy",
          -0.37,
          0,
          0,
          true,
        );
      }
      tube(
        brass,
        [
          [x * 0.67, y - 0.019, z - 0.09],
          [x * 0.69, y + 0.013, z - 0.07],
          [x * 0.69, y + 0.014, z + 0.161],
          [x * 0.67, y - 0.023, z + 0.209],
        ],
        0.008,
        "alloy",
        6,
        true,
      );
    }
    for (let i = 0; i < 3; i++) {
      const a = 0.278 + i * 0.027;
      tube(
        i === 1 ? brass : steel,
        [
          [s * (a - 0.048), 0.279, -1.219],
          [s * a, 0.361, -0.918],
          [s * (a + 0.064), 0.422, -0.677],
          [s * (a + 0.121), 0.446, -0.319],
          [s * (a + 0.144), 0.485, 0.048],
        ],
        0.013,
        "alloy",
        8,
        true,
      );
    }
    // Clamps keep the conduits against the curved spine.
    for (let i = 0; i < 4; i++) {
      const x = 0.302 + i * 0.046,
        z = -0.978 + i * 0.221;
      side(
        steel,
        [
          [z, x, 0.337 + i * 0.043, 0.064, 0.043],
          [z + 0.028, x, 0.352 + i * 0.043, 0.069, 0.057],
          [z + 0.079, x, 0.356 + i * 0.043, 0.069, 0.056],
          [z + 0.106, x, 0.355 + i * 0.043, 0.064, 0.039],
        ],
        "alloy",
        0.65,
        16,
        true,
      );
      box(
        amber,
        s * x,
        0.409 + i * 0.043,
        z + 0.049,
        0.043,
        0.009,
        0.017,
        0,
        "light",
        0,
        0,
        0,
        true,
      );
    }
    // Break up the transition from the tall bridge to the lower service deck.
    for (let i = 0; i < 4; i++) {
      const a = 0.551 + 0.027 * i;
      tube(
        i === 1 ? brass : steel,
        [
          [s * 0.459, 0.493, -0.007],
          [s * a, 0.499, 0.174],
          [s * (a + 0.05), 0.493, 0.439],
          [s * (a + 0.052), 0.475, 0.763],
          [s * (a + 0.011), 0.362, 1.039],
        ],
        0.013,
        "alloy",
        8,
        true,
      );
    }
    for (let i = 0; i < 5; i++) {
      const z = 0.157 + i * 0.151;
      side(
        wine,
        [
          [z, 0.584, 0.422, 0.072, 0.061],
          [z + 0.015, 0.604, 0.431, 0.078, 0.082],
          [z + 0.053, 0.611, 0.433, 0.076, 0.084],
          [z + 0.084, 0.614, 0.423, 0.067, 0.067],
        ],
        "hull",
        0.56,
        16,
        true,
      );
    }
    // A row of pin lights follows the raked leading edge of each deck.
    for (let k = 0; k < 2; k++) {
      const x = 0.554 + k * 0.263,
        z = -1.076 + 0.134 * k,
        y = 0.064 - k * 0.095;
      side(steel, [
        [z, x, y, 0.126, 0.122],
        [z + 0.083, x + 0.011, y, 0.145, 0.183],
        [z + 0.478, x + 0.099, y, 0.185, 0.267],
        [1.22, x + 0.161, y, 0.185, 0.303],
      ]);
      side(
        coal,
        [
          [z - 0.015, x, y, 0.118, 0.079],
          [z + 0.05, x, y, 0.14, 0.101],
        ],
        "dark",
      );
      for (let row = 0; row < 3; row++)
        for (let j = 0; j < 7; j++) {
          if ((j + k + row) % 5 === 1) continue;
          box(
            (j + row) % 4 ? amber : ice,
            s * (x + (j - 3) * 0.029),
            y + 0.039 * (row - 1),
            z - 0.019,
            0.018,
            0.011,
            0.007,
            0,
            "light",
            0,
            0,
            0,
            true,
          );
        }
      for (const sign of [-1, 1]) {
        const h = sign > 0 ? 0.208 : -0.203;
        side(sign > 0 ? (k === 1 ? wine : lacquer) : steel, [
          [z - 0.06, x, y + h * 0.57, 0.099, 0.031],
          [z - 0.02, x, y + h * 0.654, 0.129, 0.047],
          [z + 0.168, x + 0.012, y + h, 0.144, 0.074],
          [z + 0.497, x + 0.062, y + h * 1.31, 0.155, 0.107],
          [z + 0.91, x + 0.114, y + h * 1.32, 0.149, 0.099],
        ]);
      }
      for (let j = 0; j < 4; j++) {
        const a = x + 0.033 + j * 0.008;
        box(
          j === 0 ? brass : steel,
          s * a,
          y + 0.31 + j * 0.021,
          z + 0.263 + j * 0.077,
          0.182,
          0.043,
          0.04,
          0.006,
          "alloy",
          -0.234,
          0,
          0,
          true,
        );
      }
    }
    // Long outboard hulls split at the waterline, exposing the docking galleries.
    side(
      coal,
      [
        [-1.138, 1.238, 0.006, 0.156, 0.174],
        [-0.961, 1.276, 0.025, 0.251, 0.251],
        [-0.303, 1.344, 0.083, 0.334, 0.318],
        [0.687, 1.39, 0.163, 0.349, 0.406],
        [1.38, 1.399, 0.158, 0.302, 0.347],
      ],
      "dark",
      0.71,
    );
    for (const sign of [-1, 1]) {
      const h = sign * 0.199;
      side(
        sign === 1 ? lacquer : wine,
        [
          [-1.263, 1.221, h * 0.51, 0.106, 0.031],
          [-1.212, 1.233, h * 0.635, 0.182, 0.057],
          [-1.046, 1.256, h, 0.248, 0.116],
          [-0.743, 1.304, h * 1.24 + 0.035, 0.295, 0.172],
          [-0.168, 1.369, h * 1.425 + 0.082, 0.344, 0.19],
          [0.861, 1.391, h * 1.624 + 0.135, 0.341, 0.214],
          [1.31, 1.39, h * 1.56 + 0.15, 0.281, 0.181],
        ],
        "hull",
        0.74,
        40,
      );
      side(
        pewter,
        [
          [-1.273, 1.221, h * 0.51, 0.089, 0.024],
          [-1.22, 1.229, h * 0.659, 0.109, 0.057],
          [-1.033, 1.253, h * 1.31, 0.104, 0.081],
          [-0.922, 1.272, h * 1.44, 0.096, 0.085],
          [-0.776, 1.304, h * 1.5, 0.092, 0.067],
        ],
        "alloy",
      );
    }
    for (let j = -4; j <= 4; j++) {
      const x = s * (1.238 + 0.033 * j);
      box(
        steel,
        x,
        0.004,
        -1.148,
        0.013,
        0.189,
        0.036,
        0,
        "alloy",
        0,
        0,
        0,
        true,
      );
      box(
        Math.abs(j) === 4 ? amber : hot,
        x,
        0.004,
        -1.169,
        0.021,
        j % 3 === 0 ? 0.055 : 0.036,
        0.011,
        0,
        "light",
      );
    }
    for (let i = 0; i < 5; i++) {
      const z = -0.812 + i * 0.408,
        x = 1.305 + 0.022 * i,
        y = 0.048 + i * 0.036;
      side(
        i === 4 ? wine : lacquer,
        [
          [z, x, y + 0.162, 0.274, 0.176],
          [z + 0.043, x + 0.018, y + 0.171, 0.309, 0.216],
          [z + 0.198, x + 0.046, y + 0.186, 0.323, 0.254],
          [z + 0.451, x + 0.078, y + 0.209, 0.278, 0.227],
        ],
        "hull",
        0.69,
        36,
      );
      side(
        steel,
        [
          [z - 0.005, x + 0.233, y + 0.087, 0.052, 0.11],
          [z + 0.07, x + 0.264, y + 0.124, 0.076, 0.162],
          [z + 0.281, x + 0.297, y + 0.138, 0.058, 0.181],
          [z + 0.387, x + 0.31, y + 0.172, 0.026, 0.126],
        ],
        "alloy",
      );
      side(steel, [
        [z, x + 0.013, y - 0.201, 0.266, 0.148],
        [z + 0.159, x + 0.033, y - 0.244, 0.297, 0.204],
        [z + 0.444, x + 0.061, y - 0.234, 0.274, 0.181],
      ]);
      side(
        coal,
        [
          [z + 0.008, x + 0.287, y - 0.041, 0.053, 0.068],
          [z + 0.08, x + 0.302, y - 0.036, 0.063, 0.077],
          [z + 0.335, x + 0.311, y - 0.011, 0.057, 0.071],
          [z + 0.422, x + 0.302, y - 0.004, 0.042, 0.063],
        ],
        "dark",
        0.55,
        16,
        true,
      );
      for (let j = 0; j < 4; j++) {
        box(
          j % 3 ? amber : ice,
          s * (x + 0.364),
          y - 0.046 + 0.006 * j,
          z + 0.051 + j * 0.081,
          0.021,
          0.013,
          0.043,
          0,
          "light",
          0,
          0,
          0,
          true,
        );
      }
      // Each saddle bridges the opening between the belly and upper shell.
      side(
        steel,
        [
          [z + 0.281, x + 0.314, y - 0.047, 0.042, 0.114],
          [z + 0.327, x + 0.322, y - 0.034, 0.062, 0.148],
          [z + 0.365, x + 0.318, y - 0.031, 0.059, 0.145],
          [z + 0.386, x + 0.305, y - 0.03, 0.046, 0.125],
        ],
        "alloy",
        0.64,
        16,
        true,
      );
      for (let k = 0; k < 3; k++) {
        const bolt = new T.CylinderGeometry(0.014, 0.014, 0.019, 8);
        add(
          bolt
            .rotateZ(Math.PI / 2)
            .translate(s * (x + 0.38), y - 0.093 + 0.06 * k, z + 0.341),
          brass,
          "alloy",
          true,
        );
      }
    }
    // Slender dorsal sails and copper conduits break the shoulder silhouette.
    side(wine, [
      [-0.727, 1.297, 0.39, 0.072, 0.048],
      [-0.235, 1.353, 0.523, 0.142, 0.134],
      [0.454, 1.396, 0.633, 0.177, 0.218],
      [1.13, 1.468, 0.764, 0.112, 0.225],
      [1.345, 1.502, 0.821, 0.073, 0.185],
    ]);
    side(lacquer, [
      [-0.68, 1.305, 0.437, 0.057, 0.026],
      [-0.174, 1.354, 0.651, 0.114, 0.05],
      [0.452, 1.39, 0.847, 0.133, 0.052],
      [1.116, 1.468, 0.985, 0.101, 0.053],
      [1.371, 1.503, 1.016, 0.068, 0.029],
    ]);
    for (let j = 0; j < 6; j++) {
      const t = j * 0.191,
        z = -0.146 + t,
        x = s * (1.355 + 0.066 * t),
        slope = z < 0.452 ? 0.316 : 0.209,
        y = 0.899 + (z - 0.452) * slope;
      box(
        coal,
        x,
        y,
        z,
        0.146,
        0.035,
        0.152,
        0.009,
        "dark",
        -Math.atan(slope),
        s * 0.082,
        0,
        true,
      );
      for (let k = 0; k < 4; k++) {
        box(
          k === 3 ? brass : steel,
          x,
          y + 0.017 + (0.034 * k - 0.052) * slope,
          z - 0.052 + 0.034 * k,
          0.131,
          0.028,
          0.017,
          0,
          "alloy",
          -0.582,
          s * 0.082,
          0,
          true,
        );
      }
    }
    for (const sign of [-1, 1]) {
      const x = 1.26 + sign * 0.151;
      tube(
        brass,
        [
          [s * (x - 0.026), 0.159, -1.202],
          [s * x, 0.304, -1.003],
          [s * (x + 0.06), 0.416, -0.693],
          [s * (x + 0.118), 0.514, -0.242],
          [s * (x + 0.158), 0.514, 0.073],
        ],
        0.011,
        "alloy",
        7,
        true,
      );
    }
    // Staggered service galleries on the inner faces of the sails.
    for (let j = 0; j < 4; j++) {
      const z = -0.27 + j * 0.353,
        y = 0.425 + 0.049 * j,
        x = 1.077 + 0.014 * j;
      side(
        steel,
        [
          [z, x, y, 0.075, 0.055],
          [z + 0.042, x, y + 0.011, 0.101, 0.085],
          [z + 0.284, x + 0.02, y + 0.048, 0.107, 0.088],
          [z + 0.354, x + 0.025, y + 0.039, 0.09, 0.059],
        ],
        "hull",
        0.61,
        16,
        true,
      );
      for (let k = 0; k < 5; k++) {
        const a = x - 0.064 + k * 0.029;
        box(
          (k + j) % 3 ? ice : amber,
          s * a,
          y,
          z - 0.002,
          0.017,
          0.014,
          0.009,
          0,
          "light",
          0,
          0,
          0,
          true,
        );
      }
      for (let k = 0; k < 3; k++) {
        box(
          k === 2 ? brass : coal,
          s * x,
          y + 0.105 + k * 0.009,
          z + 0.081 + 0.071 * k,
          0.158,
          0.032,
          0.04,
          0.005,
          "alloy",
          -0.11,
          0,
          0,
          true,
        );
      }
    }
    for (let j = 0; j < 3; j++) {
      const r = 0.018 * j;
      tube(
        j === 1 ? brass : steel,
        [
          [s * (1.414 + r), 0.517, -0.41],
          [s * (1.489 + r), 0.624, -0.067],
          [s * (1.576 + r), 0.702, 0.472],
          [s * (1.599 + r), 0.784, 0.989],
          [s * (1.541 + r), 0.817, 1.238],
          [s * (1.496 + r), 0.825, 1.287],
        ],
        0.012,
        "alloy",
        7,
        true,
      );
    }
    box(amber, s * 1.497, 1.036, 1.302, 0.054, 0.031, 0.073, 0.007, "light");
    for (let j = 0; j < 3; j++) {
      const x = s * (0.153 + 0.047 * j),
        y = 1.058 - 0.036 * j,
        z = 0.743 + 0.124 * j;
      tube(
        steel,
        [
          [x, 0.821, z],
          [x, y, z + 0.06],
        ],
        0.016,
        "alloy",
        8,
        true,
      );
      tube(
        pewter,
        [
          [x, y, z + 0.06],
          [x, y + 0.152, z + 0.077],
        ],
        0.005,
        "alloy",
        6,
        true,
      );
      box(
        hot,
        x,
        y + 0.149,
        z + 0.077,
        0.014,
        0.016,
        0.014,
        0,
        "light",
        0,
        0,
        0,
        true,
      );
    }
  }
}
