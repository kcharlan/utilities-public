import * as T from "three";

const schemes = {
  player: [0xf1e6cc, 0xe04321, 0x37dbff, 0xceffff, 12],
  patrol: [0x882332, 0xbab8ac, 0xff4120, 0xffcd84, 10],
  wingman: [0xd56829, 0x433a39, 0xff9b24, 0xffedbd, 8],
  runner: [0x624992, 0xa697d2, 0xc05aff, 0xffceff, 16],
};
const seam = 0x151c26,
  steel = 0x566173,
  nickel = 0xc1c5c4;

// Rows describe radius, axial position and optional angular width. Narrowing
// the ends of individual petals exposes the darker diverging bell beneath.
export function starDrives(model, { add }, key) {
  const [paint, trim, glow, hot, petals] = schemes[key];
  for (const side of [-1, 1]) {
    const x = side * 0.503,
      y = 0.025;
    function shell(
      color,
      finish,
      rows,
      count = 1,
      fill = 1,
      fine = false,
      offset = 0,
    ) {
      const pitch = (Math.PI * 2) / count,
        steps = Math.ceil(64 / count);
      const profile = rows.map(([r, z]) => new T.Vector2(r, z));
      const segment = new T.LatheGeometry(
        profile,
        steps,
        (-pitch * fill) / 2,
        pitch * fill,
      ).rotateX(Math.PI / 2);
      if (rows.some((row) => row.length > 2)) {
        const p = segment.attributes.position;
        for (let i = 0; i < p.count; i++) {
          const [r, z, width = 1] = rows[i % rows.length];
          const angle =
            (Math.floor(i / rows.length) / steps - 0.5) * pitch * fill * width;
          p.setXYZ(i, r * Math.sin(angle), -r * Math.cos(angle), z);
        }
        segment.computeVertexNormals();
      }
      for (let j = 0; j < count; j++)
        add(
          segment
            .clone()
            .rotateZ(j * pitch + offset)
            .translate(x, y, 0),
          typeof color === "function" ? color(j) : color,
          finish,
          fine,
        );
    }

    // The fan blades twist toward the rim and rise along their leading edges.
    // A dark backplate keeps the duct closed even at grazing angles.
    shell(seam, "dark", [
      [0, -0.501],
      [0.152, -0.501],
      [0.158, -0.625],
      [0.17, -0.65],
      [0.177, -0.65],
      [0.197, -0.53],
      [0.198, 0.68],
      [0.184, 0.795],
      [0.16, 0.93],
    ]);
    const blades = petals * 2;
    for (let j = 0; j < blades; j++) {
      const blade = new T.PlaneGeometry(1, 1, 4, 6);
      const { position, uv } = blade.attributes;
      for (let k = 0; k < position.count; k++) {
        const u = uv.getX(k),
          v = uv.getY(k),
          r = 0.035 + 0.12 * v;
        const a = ((j + u * 0.91) * Math.PI * 2) / blades + 0.45 * v * v;
        position.setXYZ(
          k,
          r * Math.cos(a),
          r * Math.sin(a),
          -0.543 - 0.034 * u + 0.013 * v * v - 0.008 * Math.sin(u * Math.PI),
        );
      }
      blade.computeVertexNormals();
      add(
        blade.translate(x, y, 0),
        j % 2 ? nickel : 0x8493a2,
        side < 0 ? "fanLeft" : "fanRight",
      );
    }
    shell(steel, "turbine", [
      [0, -0.662],
      [0.014, -0.66],
      [0.032, -0.646],
      [0.047, -0.601],
      [0.05, -0.547],
      [0.05, -0.502],
    ]);
    shell(glow, "light", [
      [0.021, -0.658],
      [0.026, -0.654],
      [0.031, -0.647],
    ]);
    shell(
      nickel,
      "alloy",
      [
        [0.042, -0.621],
        [0.048, -0.612],
        [0.05, -0.596],
      ],
      1,
      1,
      true,
    );
    shell(
      glow,
      "light",
      [
        [0.15, -0.596],
        [0.148, -0.619],
        [0.158, -0.627],
      ],
      petals,
      0.83,
    );
    shell(nickel, "turbine", [
      [0.151, -0.6],
      [0.151, -0.628],
      [0.157, -0.648],
      [0.167, -0.66],
      [0.18, -0.66],
      [0.19, -0.65],
      [0.196, -0.623],
      [0.197, -0.6],
    ]);
    shell(trim, "ceramic", [
      [0.193, -0.608],
      [0.2, -0.595],
      [0.204, -0.56],
      [0.205, -0.528],
    ]);

    // Separate removable cowlings, a pair of inspection stripes and a
    // gapped race of heat exchangers immediately forward of the nozzle.
    shell(
      paint,
      "hull",
      [
        [0.197, -0.524],
        [0.205, -0.519],
        [0.209, -0.389],
        [0.211, -0.171],
        [0.205, -0.14],
        [0.196, -0.135],
      ],
      8,
      0.977,
    );
    shell(steel, "alloy", [
      [0.199, -0.145],
      [0.204, -0.139],
      [0.204, -0.118],
      [0.199, -0.112],
    ]);
    shell(
      (j) => (j === 4 ? trim : paint),
      "hull",
      [
        [0.198, -0.113],
        [0.208, -0.106],
        [0.214, 0.224],
        [0.211, 0.44],
        [0.205, 0.512],
        [0.196, 0.52],
      ],
      8,
      0.963,
    );
    shell(
      seam,
      "dark",
      [
        [0.207, -0.045, 0.4],
        [0.214, -0.019],
        [0.218, 0.162],
        [0.212, 0.188, 0.65],
      ],
      4,
      0.248,
      true,
      Math.PI / 4,
    );
    for (let j = 0; j < 7; j++) {
      const z = j * 0.024;
      shell(
        j === 0 ? trim : nickel,
        "alloy",
        [
          [0.212, z],
          [0.222, z + 0.005],
          [0.222, z + 0.011],
          [0.215, z + 0.012],
        ],
        4,
        0.188,
        true,
        Math.PI / 4,
      );
    }
    for (const z of [-0.421, -0.385])
      shell(
        trim,
        "ceramic",
        [
          [0.21, z],
          [0.211, z + 0.019],
        ],
        8,
        0.97,
        true,
      );
    for (let j = 0; j < 6; j++) {
      const z = 0.528 + j * 0.024;
      shell(
        j % 3 === 0 ? nickel : steel,
        "alloy",
        [
          [0.196, z],
          [0.207, z + 0.003],
          [0.207, z + 0.01],
          [0.196, z + 0.014],
        ],
        1,
        1,
        true,
      );
    }
    shell(
      paint,
      "hull",
      [
        [0.196, 0.519, 0.48],
        [0.215, 0.531, 0.49],
        [0.215, 0.664],
        [0.211, 0.746],
        [0.199, 0.791],
        [0.18, 0.8],
      ],
      8,
      0.932,
    );
    shell(
      trim,
      "ceramic",
      [
        [0.214, 0.705],
        [0.212, 0.733],
      ],
      8,
      0.91,
    );

    // Nested exhaust liner, bright interrupted annuli and dark outer vanes.
    shell(seam, "dark", [
      [0.169, 0.777],
      [0.186, 0.825],
      [0.175, 0.952],
      [0.166, 1.089],
      [0.181, 1.177],
      [0.177, 1.185],
      [0.151, 1.181],
      [0.128, 1.099],
      [0.134, 0.98],
      [0, 0.969],
    ]);
    shell(nickel, "alloy", [
      [0.18, 0.794],
      [0.197, 0.808],
      [0.198, 0.846],
      [0.191, 0.86],
      [0.177, 0.866],
    ]);
    shell(
      steel,
      "turbine",
      [
        [0.179, 0.862],
        [0.19, 0.871],
        [0.186, 0.914],
        [0.174, 0.942],
      ],
      petals,
      0.87,
    );
    shell(
      glow,
      "light",
      [
        [0.179, 0.927],
        [0.179, 0.949],
      ],
      petals,
      0.88,
    );
    shell(
      (j) => (j % 2 ? 0x788393 : 0x99a0a9),
      "alloy",
      [
        [0.174, 0.95],
        [0.186, 0.96],
        [0.18, 1.047, 0.9],
        [0.177, 1.098, 0.86],
        [0.193, 1.191, 0.81],
        [0.19, 1.202, 0.78],
        [0.159, 1.201, 0.78],
        [0.147, 1.163, 0.86],
      ],
      petals,
      0.96,
    );
    shell(
      seam,
      "dark",
      [
        [0.184, 0.964],
        [0.189, 0.972],
        [0.182, 1.047, 0.64],
        [0.179, 1.093, 0.4],
        [0.177, 1.103, 0.2],
      ],
      petals,
      0.48,
      true,
    );
    shell(
      nickel,
      "turbine",
      [
        [0.187, 0.974],
        [0.193, 0.981],
        [0.191, 1.008],
        [0.183, 1.039, 0.6],
      ],
      petals,
      0.27,
      true,
    );
    shell(
      0xb79071,
      "alloy",
      [
        [0.184, 1.132],
        [0.19, 1.157],
        [0.188, 1.16],
      ],
      petals,
      0.78,
      true,
    );
    shell(
      steel,
      "turbine",
      [
        [0.157, 1.187],
        [0.14, 1.163],
        [0.13, 1.121],
        [0.121, 1.056],
      ],
      petals,
      0.93,
    );
    shell(
      glow,
      "light",
      [
        [0.145, 1.173],
        [0.129, 1.151],
        [0.124, 1.119],
      ],
      petals,
      0.76,
    );
    shell(
      hot,
      "light",
      [
        [0.119, 1.113],
        [0.096, 1.103],
        [0.077, 1.089],
      ],
      petals,
      0.9,
    );
    shell(glow, "light", [
      [0.128, 1.073],
      [0.068, 1.069],
      [0, 1.054],
    ]);
    shell(hot, "light", [
      [0.057, 1.086],
      [0.046, 1.092],
      [0, 1.093],
    ]);
  }
}
