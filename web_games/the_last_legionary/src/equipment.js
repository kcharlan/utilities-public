import * as T from "three";

// Curved, chamfered shell following the outside of a limb. Rows specify
// height, width, depth at the edges, crown height and fore/aft offset.
export function equipment(fit, plate, loft, disc, sweep, s, palette, alloy) {
  const [armor, trim, light, cloth] = palette;
  const leather = 0x282933,
    seal = 0x10151e,
    cord = 0x737479;
  function panel(color, rows) {
    const v = [],
      index = [],
      n = 13;
    rows.forEach(([y, w, z, bulge, x = 0], j) => {
      for (let k = 0; k < n; k++) {
        const t = (2 * k) / (n - 1) - 1;
        v.push(x + w * t, y, s * (z + bulge * (1 - t * t)));
        if (!k || !j) continue;
        const i = j * n + k;
        if (s > 0) index.push(i - n - 1, i - n, i, i, i - 1, i - n - 1);
        else index.push(i, i - n, i - n - 1, i - n - 1, i - 1, i);
      }
    });
    const g = new T.BufferGeometry();
    g.setAttribute("position", new T.Float32BufferAttribute(v, 3));
    g.setIndex(index);
    g.computeVertexNormals();
    fit(g, color, 0, 0, 0);
  }
  function stud(x, y, z, r = 0.006) {
    disc(seal, x, y, s * z, r * 1.4, 0.004);
    disc(alloy, x, y, s * (z + 0.002), r, 0.004);
    plate(seal, x, y, s * (z + 0.004), r * 1.34, 0.002, 0.001, 0.45);
  }
  function wrist() {
    // Layered wrist seal and separate straps around the forearm.
    loft(leather, [
      [-0.371, 0.052, 0.052],
      [-0.347, 0.068, 0.065],
      [-0.293, 0.071, 0.068],
      [-0.236, 0.075, 0.072],
      [-0.169, 0.084, 0.082],
      [-0.112, 0.081, 0.078],
      [-0.096, 0.072, 0.071],
    ]);
    for (const [y, r] of [
      [-0.335, 0.069],
      [-0.285, 0.075],
      [-0.159, 0.086],
    ]) {
      loft(seal, [
        [y - 0.016, r - 0.003, r - 0.003],
        [y - 0.012, r + 0.003, r + 0.003],
        [y + 0.012, r + 0.003, r + 0.003],
        [y + 0.015, r, r],
      ]);
      loft(cloth, [
        [y - 0.009, r + 0.004, r + 0.004],
        [y + 0.009, r + 0.004, r + 0.004],
      ]);
      plate(alloy, -0.042, y, s * (r - 0.005), 0.032, 0.024, 0.009);
    }
    panel(armor, [
      [-0.321, 0.023, 0.058, 0.01],
      [-0.317, 0.034, 0.067, 0.015],
      [-0.306, 0.042, 0.061, 0.024],
      [-0.289, 0.053, 0.056, 0.036],
      [-0.164, 0.064, 0.061, 0.044],
      [-0.129, 0.056, 0.067, 0.035],
      [-0.113, 0.04, 0.077, 0.02],
      [-0.107, 0.03, 0.071, 0.01],
    ]);
    plate(seal, 0, -0.22, s * 0.099, 0.059, 0.119, 0.013, -0.05);
    plate(cloth, 0, -0.22, s * 0.107, 0.049, 0.107, 0.005, -0.05);
    for (let i = 0; i < 5; i++)
      plate(
        i < 3 ? light : alloy,
        0.001 - i * 0.001,
        -0.253 + i * 0.016,
        s * 0.111,
        0.028,
        0.005,
        0.003,
        0.14,
        i < 3,
      );
    for (const x of [-1, 1]) {
      stud(x * 0.037, -0.153, 0.091, 0.0045);
      stud(x * 0.029, -0.285, 0.083, 0.0045);
    }
  }
  function shoulder() {
    // Lower return and piping on the pauldron, with a recessed unit badge.
    panel(armor, [
      [-0.11, 0.032, 0.096, 0.012],
      [-0.104, 0.037, 0.121, 0.018],
      [-0.081, 0.076, 0.116, 0.036],
      [-0.069, 0.085, 0.111, 0.046],
      [-0.015, 0.094, 0.11, 0.052],
      [0.033, 0.079, 0.102, 0.041],
      [0.056, 0.058, 0.11, 0.022],
      [0.063, 0.04, 0.09, 0.012],
    ]);
    for (const x of [-1, 1]) {
      stud(x * 0.062, -0.067, 0.133);
      stud(x * 0.056, 0.011, 0.131);
    }
    for (let i = 0; i < 2; i++)
      for (const x of [-1, 1])
        plate(
          i ? trim : seal,
          x * 0.018,
          -0.014 - i * 0.024,
          s * (0.161 - i * 0.001),
          0.047,
          0.01,
          0.005,
          x * 0.53,
        );
  }
  function leg() {
    panel(leather, [
      [-0.388, 0.032, 0.071, 0.01],
      [-0.304, 0.058, 0.066, 0.031],
      [-0.166, 0.079, 0.09, 0.034],
      [-0.121, 0.064, 0.08, 0.031],
    ]);
    panel(armor, [
      [-0.375, 0.025, 0.077, 0.012],
      [-0.353, 0.036, 0.078, 0.016],
      [-0.25, 0.05, 0.087, 0.028],
      [-0.169, 0.063, 0.1, 0.03],
      [-0.144, 0.054, 0.096, 0.023],
    ]);
    for (const x of [-1, 1]) {
      stud(x * 0.041, -0.171, 0.119, 0.005);
      stud(x * 0.023, -0.343, 0.089, 0.004);
    }
    for (let i = 0; i < 3; i++)
      plate(
        seal,
        0,
        -0.242 + i * 0.019,
        s * (0.118 + i * 0.004),
        0.052,
        0.006,
        0.005,
        0.09,
      );
    disc(seal, 0, -0.015, s * 0.115, 0.056, 0.012);
    disc(alloy, 0, -0.015, s * 0.124, 0.041, 0.008);
    disc(leather, 0, -0.015, s * 0.131, 0.032, 0.008);
    stud(0, -0.015, 0.137, 0.011);
  }
  function boot() {
    for (let i = 0; i < 9; i++)
      plate(
        leather,
        -0.078 + i * 0.032,
        -0.118,
        0.0,
        0.019,
        0.022,
        0.174,
        -0.14,
      );
    for (const side of [-1, 1]) {
      sweep(
        leather,
        [
          [-0.084, 0.061, side * 0.044],
          [-0.063, -0.022, side * 0.063],
          [0.026, -0.069, side * 0.092],
          [0.147, -0.065, side * 0.077],
          [0.175, -0.069, side * 0.06],
        ],
        0.009,
        1,
      );
      sweep(
        cord,
        [
          [-0.074, -0.089, side * 0.057],
          [0.027, -0.09, side * 0.093],
          [0.164, -0.085, side * 0.073],
        ],
        0.002,
        1,
      );
      for (let i = 0; i < 4; i++) {
        const x = 0.104 - i * 0.011,
          y = -0.021 + i * 0.021;
        disc(alloy, x, y, side * 0.048, 0.007, 0.007);
        sweep(
          leather,
          [
            [x, y, side * 0.05],
            [x + 0.016, y + 0.01, 0],
            [x - 0.01, y + 0.02, -side * 0.05],
          ],
          0.005,
          1,
        );
      }
    }
  }
  return { wrist, shoulder, leg, boot };
}
