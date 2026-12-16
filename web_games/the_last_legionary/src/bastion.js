import * as T from "three";

const pearl = 0xd6dbd9,
  frost = 0xacbdc7,
  steel = 0x718799,
  slate = 0x40566c,
  charcoal = 0x1d2c40,
  voidBlue = 0x091421,
  brass = 0xe99b41,
  oxide = 0xaf5121,
  amber = 0xffb645,
  ice = 0x8befff,
  warm = 0xffe6b3,
  red = 0xff3922;

// Bow faces -Z. Each launch tunnel is open right through the forward hull
// to the pressure door. The deck plane is a separate, flush painted surface.
export function bastion(model, kit) {
  const { loft, tube, box, bridge, add } = kit;
  const inset = (
    color,
    x,
    y,
    z,
    w,
    h,
    d,
    finish = "dark",
    rx = 0,
    ry = 0,
    rz = 0,
  ) => box(color, x, y, z, w, h, d, 0, finish, rx, ry, rz, true);
  const strut = (color, a, b, r, finish = "alloy") =>
    tube(color, [a, b], r, finish, 7, true);

  function launchBay(x) {
    loft(
      charcoal,
      [
        [-1.33, x, 0, 0.365, 0.254],
        [-1.26, x, 0, 0.408, 0.32],
        [-0.55, x, 0.01, 0.46, 0.37],
        [0.64, x, 0.015, 0.48, 0.38],
        [1.32, x, 0, 0.434, 0.349],
        [1.67, x, 0, 0.37, 0.301],
      ],
      "dark",
      0.49,
    );
    // Overlapping nose fairings and a projecting, lower recovery lip.
    loft(
      frost,
      [
        [-1.969, x, 0.229, 0.263, 0.012],
        [-1.944, x, 0.237, 0.328, 0.033],
        [-1.855, x, 0.26, 0.365, 0.063],
        [-1.58, x, 0.289, 0.395, 0.104],
        [-1.21, x, 0.255, 0.418, 0.13],
      ],
      "hull",
      0.4,
    );
    loft(
      slate,
      [
        [-2.055, x, -0.223, 0.24, 0.015],
        [-2.023, x, -0.233, 0.319, 0.041],
        [-1.85, x, -0.263, 0.37, 0.072],
        [-1.51, x, -0.298, 0.428, 0.118],
        [-0.42, x, -0.28, 0.453, 0.157],
        [1.24, x, -0.222, 0.408, 0.147],
        [1.64, x, -0.199, 0.31, 0.084],
      ],
      "hull",
      0.47,
    );
    box(steel, x, -0.193, -1.645, 0.617, 0.022, 0.795, 0.008, "alloy");
    box(voidBlue, x, 0.006, -1.34, 0.624, 0.388, 0.034, 0.014, "dark");
    box(0x0d4766, x, 0, -1.366, 0.485, 0.306, 0.018, 0.008, "light");
    for (let j = -5; j <= 5; j++) {
      const u = x + 0.043 * j;
      inset(slate, u, 0.044, -1.378, 0.04, 0.192, 0.012);
      inset(charcoal, u, -0.115, -1.378, 0.04, 0.07, 0.012);
      inset(ice, u, -0.066, -1.38, 0.037, 0.012, 0.013, "light");
      inset(
        j % 3 ? steel : amber,
        u,
        -0.023,
        -1.389,
        0.027,
        0.011,
        0.008,
        j % 3 ? "alloy" : "light",
      );
    }
    for (let i = 0; i < 6; i++) {
      const z = -1.901 + i * 0.092;
      for (const side of [-1, 1]) {
        const a = x + side * 0.292;
        tube(
          steel,
          [
            [a, -0.18, z],
            [a, 0.119, z],
            [x + side * 0.23, 0.192, z],
            [x, 0.192, z],
          ],
          0.015,
          "alloy",
          6,
          true,
        );
        inset(ice, a - side * 0.015, 0.007, z, 0.009, 0.129, 0.013, "light");
        inset(ice, x + side * 0.191, -0.179, z, 0.016, 0.004, 0.059, "light");
      }
      inset(warm, x, 0.171, z, 0.3, 0.013, 0.015, "light");
    }
    for (let i = -6; i <= 6; i++) {
      const u = x + i * 0.039;
      inset(
        charcoal,
        u,
        0.361 - 0.0012 * Math.abs(i),
        -1.728,
        0.032,
        0.016,
        0.131,
        "dark",
        -0.254,
      );
      inset(
        steel,
        u,
        0.368 - 0.0012 * Math.abs(i),
        -1.729,
        0.008,
        0.016,
        0.134,
        "alloy",
        -0.254,
      );
      inset(
        i % 3 ? ice : amber,
        u,
        -0.206,
        -2.046,
        0.026,
        0.008,
        0.007,
        "light",
      );
    }
    for (const side of [-1, 1]) {
      const u = x + side * 0.341;
      // Port and starboard identification lamps under the beveled brow.
      loft(
        slate,
        [
          [-1.946, x + side * 0.183, 0.267, 0.052, 0.01],
          [-1.899, x + side * 0.183, 0.302, 0.081, 0.018],
          [-1.836, x + side * 0.183, 0.317, 0.068, 0.011],
        ],
        "dark",
        0.43,
        16,
        true,
      );
      for (let j = -2; j <= 2; j++) {
        inset(
          j === 0 ? amber : warm,
          x + side * 0.183 + j * 0.021,
          0.302,
          -1.92,
          0.015,
          0.01,
          0.009,
          "light",
          -0.78,
        );
      }
      loft(
        pearl,
        [
          [-1.987, u, 0.012, 0.018, 0.129],
          [-1.956, u, 0.023, 0.042, 0.205],
          [-1.782, u + side * 0.033, 0.006, 0.068, 0.27],
          [-1.423, u + side * 0.055, -0.016, 0.095, 0.326],
          [-0.79, u + side * 0.045, -0.035, 0.083, 0.286],
        ],
        "hull",
        0.41,
        24,
      );
      loft(
        oxide,
        [
          [-1.954, u + side * 0.039, 0.026, 0.009, 0.138],
          [-1.816, u + side * 0.08, 0.03, 0.018, 0.216],
          [-1.5, u + side * 0.136, 0.008, 0.022, 0.244],
          [-1.23, u + side * 0.142, 0.014, 0.009, 0.207],
        ],
        "hull",
        0.55,
        16,
      );
      box(charcoal, u, 0, -1.979, 0.046, 0.31, 0.021, 0.009, "dark");
      box(amber, u, 0.024, -1.992, 0.019, 0.177, 0.006, 0, "light");
      for (let i = 0; i < 5; i++)
        inset(
          steel,
          u,
          -0.088 - i * 0.011,
          -1.992,
          0.034,
          0.004,
          0.007,
          "alloy",
        );
      inset(brass, x + side * 0.248, -0.18, -1.68, 0.009, 0.005, 0.711, "hull");
      inset(
        warm,
        x + side * 0.106,
        -0.18,
        -1.862,
        0.009,
        0.005,
        0.145,
        "light",
      );
    }
  }

  function deck(x) {
    box(slate, x, 0.375, 0, 0.737, 0.07, 3.265, 0.026);
    box(charcoal, x, 0.404, 0, 0.624, 0.014, 3.225, 0.006, "dark");
    for (const side of [-1, 1]) {
      const rail = x + side * 0.33;
      box(steel, rail, 0.41, 0, 0.067, 0.033, 3.188, 0.012, "alloy");
      box(brass, rail - side * 0.022, 0.427, 0, 0.011, 0.007, 3.172, 0);
      for (let i = 0; i < 22; i++) {
        const z = -1.522 + i * 0.145;
        inset(
          i % 6 === 0 ? oxide : charcoal,
          rail + 0.007 * side,
          0.428,
          z,
          0.039,
          0.012,
          0.139,
        );
        inset(
          i % 5 === 0 ? amber : ice,
          rail,
          0.436,
          z,
          0.012,
          0.005,
          0.033,
          "light",
        );
        inset(
          steel,
          rail + side * 0.013,
          0.436,
          z - 0.04,
          0.023,
          0.004,
          0.02,
          "alloy",
        );
      }
      // Low folding safety rails outside the landing lights, with periodic
      // breaks at the four service crossings on either side of each lane.
      const edge = rail + side * 0.032;
      for (let bay = 0; bay < 8; bay++) {
        const start = -1.55 + bay * 0.392;
        for (const y of [0.454, 0.474])
          strut(steel, [edge, y, start], [edge, y, start + 0.336], 0.0031);
        for (let i = 0; i <= 4; i++) {
          const z = start + i * 0.084;
          strut(
            i === 0 ? brass : steel,
            [edge, 0.419, z],
            [edge, 0.476, z],
            0.0036,
          );
          inset(charcoal, edge, 0.428, z, 0.016, 0.012, 0.019);
        }
        strut(frost, [edge, 0.43, start], [edge, 0.474, start + 0.083], 0.0025);
        strut(
          frost,
          [edge, 0.43, start + 0.336],
          [edge, 0.474, start + 0.253],
          0.0025,
        );
      }
      for (let i = 0; i < 4; i++) {
        const z = 1.02 + i * 0.132;
        inset(brass, x + side * 0.275, 0.43, z, 0.043, 0.038, 0.06, "hull");
        strut(steel, [x + side * 0.277, 0.44, z], [x, 0.422, z + 0.008], 0.005);
      }
    }
    // Concentric drive bells are visible when banking away.
    for (const side of [-1, 1]) {
      const u = x + side * 0.179;
      loft(
        steel,
        [
          [1.51, u, 0, 0.167, 0.17],
          [1.696, u, 0, 0.171, 0.171],
          [1.724, u, 0, 0.155, 0.155],
          [1.791, u, 0, 0.151, 0.151],
        ],
        "alloy",
        1,
        24,
      );
      loft(
        charcoal,
        [
          [1.79, u, 0, 0.133, 0.133],
          [1.798, u, 0, 0.135, 0.135],
        ],
        "dark",
        1,
        24,
        true,
      );
      loft(
        ice,
        [
          [1.796, u, 0, 0.108, 0.108],
          [1.801, u, 0, 0.109, 0.109],
        ],
        "light",
        1,
        24,
        true,
      );
    }
  }

  function gantry(s) {
    // A pair of long suspended armor leaves. The dark gap between them
    // exposes two decks of service galleries and the diagonal load frame.
    const sweep = [
      [-1.48, 1.225, 0.028, 0.034, 0.044],
      [-1.32, 1.289, 0.056, 0.087, 0.114],
      [-0.88, 1.438, 0.106, 0.158, 0.184],
      [-0.44, 1.548, 0.158, 0.182, 0.213],
      [0.08, 1.61, 0.207, 0.195, 0.208],
      [0.62, 1.635, 0.235, 0.192, 0.194],
      [1.08, 1.605, 0.231, 0.152, 0.165],
      [1.43, 1.502, 0.196, 0.092, 0.106],
      [1.59, 1.435, 0.174, 0.031, 0.053],
    ];
    const skin = (color, dx, dy, width, height, finish) =>
      loft(
        color,
        sweep.map(([z, x, y, w, h]) => [
          z,
          s * (x + dx * w),
          y + dy * h,
          w * width,
          h * height,
        ]),
        finish,
        0.58,
        24,
      );
    skin(charcoal, 0, 0, 1, 1, "dark");
    skin(frost, 0.047, 0.83, 1.08, 0.56, "hull");
    skin(slate, 0.012, -0.92, 1.015, 0.5, "hull");
    skin(brass, 0.86, 0.64, 0.214, 0.135, "alloy");
    skin(steel, 0.98, -0.6, 0.096, 0.102, "alloy");
    // Project the maintenance line onto each bay of the curved flank.
    for (let i = 1; i < sweep.length - 2; i++) {
      const p = sweep[i],
        q = sweep[i + 1];
      function at(t, v, u = 1.02) {
        const [z, x, y, w, h] = p.map((a, j) => a + t * (q[j] - a));
        return [s * (x + u * w), y + v * h, z];
      }
      for (const v of [0.18, -0.24]) {
        tube(
          v > 0 ? slate : steel,
          [at(0, v, 0.993), at(1, v, 0.993)],
          0.015,
          "alloy",
          8,
          true,
        );
      }
      for (let j = 0; j < 3; j++) {
        const t = j / 3;
        strut(steel, at(t, -0.53), at(t + 0.16, 0.53), 0.011);
        strut(frost, at(t + 0.16, 0.53), at(t + 1 / 3, -0.53), 0.011);
        for (let k = 0; k < 3; k++) {
          const [x, y, z] = at(t + 0.048 + k * 0.088, 0.19, 1.062);
          inset(
            (i + j + k) % 5 === 0 ? warm : ice,
            x,
            y,
            z,
            0.012,
            0.011,
            0.019,
            "light",
          );
        }
      }
      // Broad, transverse hoops separate armor sections.
      const ribs = [
        [-1.031, 0.91],
        [-0.902, 1.193],
        [-0.62, 1.359],
        [0, 1.405],
        [0.68, 1.359],
        [1.05, 1.153],
        [1.126, 0.89],
        [1.06, 0.64],
      ];
      tube(
        i === 3 ? brass : slate,
        ribs.map(([u, v]) => at(0.04, v, u)),
        0.011,
        "alloy",
        6,
        true,
      );
      for (const edge of [-1, 1]) {
        tube(
          steel,
          [at(0, 1.212, edge * 0.854), at(1, 1.212, edge * 0.854)],
          0.009,
          "alloy",
          7,
          true,
        );
        for (let k = 0; k < 4; k++) {
          const t = 0.22 + k * 0.071;
          strut(
            steel,
            at(t, 1.199, edge * 0.884),
            at(t + 0.037, 1.351, edge * 0.55),
            0.008,
          );
        }
      }
      if (i === 3 || i === 4) continue;
      const [x, y, z] = at(0.51, 1.375, 0);
      box(
        slate,
        x,
        y,
        z,
        0.135,
        0.023,
        0.177,
        0.011,
        "dark",
        0,
        (s * (q[1] - p[1])) / (q[0] - p[0]),
        0,
        true,
      );
      for (let k = -2; k <= 2; k++)
        inset(
          k === -2 ? ice : steel,
          x,
          y + 0.013,
          z + k * 0.028,
          0.084,
          0.012,
          0.012,
          k === -2 ? "light" : "alloy",
        );
    }
    for (let i = 0; i < 6; i++) {
      const z = -0.986 + i * 0.415,
        x = s * (1.395 + 0.14 * Math.sin(i * 0.54));
      loft(
        i === 1 || i === 4 ? oxide : slate,
        [
          [z - 0.104, s * 1.093, -0.008, 0.159, 0.153],
          [z + 0.053, s * 1.239, 0.032, 0.22, 0.187],
          [z + 0.191, x, 0.101, 0.123, 0.139],
          [z + 0.236, x, 0.115, 0.066, 0.101],
        ],
        "hull",
        0.52,
        16,
      );
      strut(steel, [s * 1.151, 0.326, z - 0.133], [x, 0.231, z + 0.246], 0.018);
      strut(brass, [s * 1.161, 0.278, z - 0.128], [x, 0.217, z + 0.147], 0.01);
    }
    // Splayed fins grow from the booms, leaving the deck approaches clear.
    loft(
      frost,
      [
        [0.105, s * 1.59, 0.421, 0.062, 0.033],
        [0.39, s * 1.628, 0.469, 0.078, 0.128],
        [0.89, s * 1.707, 0.611, 0.068, 0.301],
        [1.128, s * 1.729, 0.723, 0.048, 0.239],
        [1.296, s * 1.738, 0.875, 0.025, 0.079],
      ],
      "hull",
      0.67,
      24,
    );
    loft(
      oxide,
      [
        [0.44, s * 1.645, 0.608, 0.027, 0.009],
        [0.89, s * 1.707, 0.897, 0.048, 0.036],
        [1.13, s * 1.729, 0.947, 0.041, 0.032],
        [1.3, s * 1.738, 0.948, 0.018, 0.013],
      ],
      "hull",
      0.68,
      16,
    );
    box(red, s * 1.72, 0.977, 1.098, 0.036, 0.022, 0.082, 0.009, "light");
    for (let j = 0; j < 4; j++)
      strut(
        slate,
        [s * 1.773, 0.557 + j * 0.057, 0.897],
        [s * 1.78, 0.624 + j * 0.057, 1.05],
        0.007,
      );
  }

  loft(
    slate,
    [
      [-1.726, 0, -0.134, 0.058, 0.062],
      [-1.609, 0, -0.134, 0.176, 0.155],
      [-1.185, 0, -0.087, 0.273, 0.31],
      [-0.48, 0, 0.005, 0.497, 0.512],
      [0.53, 0, 0.044, 0.636, 0.534],
      [1.206, 0, 0.021, 0.494, 0.427],
      [1.656, 0, -0.014, 0.321, 0.266],
    ],
    "hull",
    0.65,
  );
  loft(
    charcoal,
    [
      [-1.679, 0, -0.186, 0.08, 0.073],
      [-0.475, 0, -0.394, 0.29, 0.174],
      [0.553, 0, -0.373, 0.402, 0.206],
      [1.519, 0, -0.165, 0.19, 0.112],
    ],
    "dark",
    0.53,
  );
  loft(
    charcoal,
    [
      [-1.748, 0, -0.119, 0.084, 0.043],
      [-1.72, 0, -0.119, 0.112, 0.068],
      [-1.572, 0, -0.119, 0.147, 0.098],
    ],
    "dark",
    0.63,
    24,
  );
  box(ice, 0, -0.119, -1.751, 0.109, 0.016, 0.009, 0, "light");
  for (const sign of [-1, 1])
    for (let i = 0; i < 4; i++)
      strut(
        steel,
        [sign * 0.028, -0.082 + i * 0.026, -1.718 + i * 0.037],
        [sign * 0.111, -0.085 + i * 0.027, -1.664 + i * 0.039],
        0.006,
      );
  for (const s of [-1, 1]) {
    launchBay(s * 0.82);
    deck(s * 0.82);
    gantry(s);
    loft(
      frost,
      [
        [-1.56, s * 0.126, -0.078, 0.025, 0.062],
        [-1.267, s * 0.206, 0.046, 0.069, 0.13],
        [-0.86, s * 0.284, 0.205, 0.102, 0.163],
        [-0.274, s * 0.346, 0.377, 0.117, 0.182],
        [0.287, s * 0.374, 0.429, 0.121, 0.163],
        [0.964, s * 0.357, 0.376, 0.122, 0.132],
        [1.541, s * 0.219, 0.243, 0.065, 0.096],
      ],
      "hull",
      0.6,
      24,
    );
    loft(
      brass,
      [
        [-1.522, s * 0.124, -0.018, 0.019, 0.013],
        [-1.259, s * 0.203, 0.173, 0.033, 0.021],
        [-0.853, s * 0.277, 0.363, 0.047, 0.022],
        [-0.254, s * 0.334, 0.555, 0.045, 0.025],
        [0.287, s * 0.37, 0.583, 0.038, 0.018],
        [0.963, s * 0.362, 0.505, 0.029, 0.012],
      ],
      "hull",
      0.51,
      16,
    );
  }
  // Spinal heat exchangers sit below the forward observation gallery.
  loft(
    charcoal,
    [
      [-1.43, 0, 0.032, 0.105, 0.045],
      [-0.89, 0, 0.265, 0.208, 0.092],
      [-0.224, 0, 0.491, 0.253, 0.081],
      [0.082, 0, 0.528, 0.263, 0.08],
    ],
    "dark",
    0.48,
  );
  for (let i = 0; i < 13; i++) {
    const t = i / 12,
      z = -1.312 + t * 1.113,
      y = 0.154 + t * 0.605 - 0.135 * t * t,
      w = 0.11 + t * 0.139;
    box(
      i % 4 === 0 ? pearl : steel,
      0,
      y,
      z,
      2 * w,
      0.031,
      0.061,
      0.009,
      "alloy",
      -0.4,
    );
    inset(charcoal, 0, y - 0.022, z - 0.029, w * 1.79, 0.026, 0.036);
    for (let j = -4; j <= 4; j++)
      inset(
        (i + j) % 5 === 0 ? ice : slate,
        j * w * 0.182,
        y - 0.022,
        z - 0.049,
        0.012,
        0.019,
        0.009,
        (i + j) % 5 === 0 ? "light" : "alloy",
      );
  }
  commandIsland();

  function commandIsland() {
    loft(
      frost,
      [
        [-0.304, 0, 0.483, 0.193, 0.076],
        [-0.137, 0, 0.531, 0.291, 0.119],
        [0.253, 0, 0.503, 0.39, 0.217],
        [0.822, 0, 0.48, 0.421, 0.271],
        [1.36, 0, 0.39, 0.334, 0.166],
        [1.552, 0, 0.303, 0.211, 0.09],
      ],
      "hull",
      0.55,
    );
    for (let i = 0; i < 2; i++) {
      const y = 0.738 + i * 0.212,
        z = 0.09 + i * 0.28,
        w = 0.457 - i * 0.111;
      const visor = (color, dy, h, r, finish) =>
        loft(
          color,
          [
            [z - 0.152, 0, y + dy, w * r * 0.62, h * 0.31],
            [z - 0.129, 0, y + dy, w * r * 0.81, h * 0.69],
            [z + 0.017, 0, y + dy, w * r, h],
            [z + 0.217, 0, y + dy + 0.012, w * r * 1.035, h * 1.04],
            [z + 0.609, 0, y + dy + 0.008, w * r * 0.869, h],
            [z + 0.804, 0, y + dy - 0.028, w * r * 0.48, h * 0.53],
          ],
          finish,
          0.46,
          24,
        );
      visor(slate, -0.092, 0.044, 0.968, "hull");
      loft(
        charcoal,
        [
          [z, 0, y, w * 0.799, 0.079],
          [z + 0.073, 0, y, w * 0.88, 0.095],
          [z + 0.385, 0, y, w * 0.92, 0.119],
          [z + 0.764, 0, y - 0.024, w * 0.607, 0.098],
        ],
        "dark",
        0.42,
        24,
      );
      bridge(0, y, z, w * 1.54, 0.102, i ? 10 : 14);
      visor(pearl, 0.089, 0.038, 1.07, "hull");
      visor(brass, 0.071, 0.012, 1.079, "alloy");
      for (const s of [-1, 1]) {
        // Standoff rails, lookout platforms, and downlights over the gallery.
        const x = s * w * 0.753;
        const stations = [
          [x * 0.73, y + 0.144, z - 0.122],
          [x, y + 0.15, z - 0.073],
          [x * 1.214, y + 0.154, z + 0.061],
          [x * 1.245, y + 0.168, z + 0.225],
        ];
        tube(steel, stations, 0.0034, "alloy", 6, true);
        for (const [a, b, c] of stations)
          strut(steel, [a, b - 0.045, c], [a, b, c], 0.003);
        for (let j = 0; j < 4; j++) {
          const u = s * w * (0.143 + 0.125 * j);
          inset(slate, u, y + 0.091, z - 0.147, 0.032, 0.016, 0.015);
          inset(warm, u, y + 0.09, z - 0.156, 0.021, 0.005, 0.004, "light");
        }
        for (let j = 0; j < 13; j++) {
          const u = j / 12;
          inset(
            (i + j) % 4 === 0 ? warm : ice,
            s * w * (0.893 + 0.037 * u),
            y,
            z + 0.082 + u * 0.296,
            0.009,
            0.024,
            0.016,
            "light",
          );
        }
        strut(
          steel,
          [s * w * 0.765, y - 0.073, z - 0.084],
          [s * w * 0.834, y + 0.071, z - 0.068],
          0.012,
        );
        strut(
          steel,
          [s * w * 0.79, y + 0.059, z - 0.059],
          [s * w * 0.967, y + 0.059, z + 0.083],
          0.012,
        );
      }
    }
    loft(
      slate,
      [
        [0.457, 0, 1.06, 0.123, 0.03],
        [0.646, 0, 1.081, 0.228, 0.112],
        [0.956, 0, 1.05, 0.185, 0.128],
        [1.106, 0, 1.011, 0.082, 0.054],
      ],
      "hull",
      0.58,
      24,
    );
    for (const s of [-1, 1]) {
      add(
        new T.SphereGeometry(0.071, 16, 10)
          .scale(1, 1.21, 1)
          .translate(s * 0.225, 1.093, 0.573),
        pearl,
      );
      strut(steel, [s * 0.151, 1.076, 0.736], [s * 0.035, 1.36, 0.811], 0.014);
      strut(steel, [s * 0.146, 1.077, 0.943], [s * 0.035, 1.36, 0.811], 0.011);
      for (let j = 0; j < 3; j++) {
        const x = s * (0.086 + j * 0.067),
          h = 1.411 - j * 0.081,
          z = 0.868 - j * 0.038;
        strut(steel, [x, 1.059, z], [x, h, z], 0.007);
        inset(amber, x, h, z, 0.016, 0.021, 0.016, "light");
      }
    }
    tube(
      slate,
      [
        [0, 1.121, 0.803],
        [0, 1.348, 0.803],
      ],
      0.042,
      "alloy",
      12,
    );
    tube(
      steel,
      [
        [0, 1.34, 0.803],
        [0, 1.559, 0.803],
      ],
      0.013,
      "alloy",
      10,
    );
    box(red, 0, 1.561, 0.803, 0.029, 0.027, 0.029, 0.008, "light");
    for (let j = 0; j < 3; j++) {
      const y = 1.265 + j * 0.067,
        w = 0.403 - j * 0.082;
      box(steel, 0, y, 0.801, w, 0.022, 0.047, 0.007, "alloy");
      inset(charcoal, 0, y, 0.774, w * 0.9, 0.014, 0.008);
    }
  }
}
