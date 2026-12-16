import * as T from "three";

const portraits = new Map();
const material = new T.MeshStandardMaterial({
  vertexColors: true,
  roughness: 0.62,
  side: T.DoubleSide,
});
const { sin, cos, abs, PI, exp, sqrt } = Math;
const bell = (x) => exp(-x * x);
const clamp = (x) => Math.min(1, Math.max(0, x));

export function mountHead(parent, id, palette) {
  if (!portraits.has(id)) portraits.set(id, sculpt(id, palette));
  const mesh = new T.Mesh(portraits.get(id), material);
  mesh.castShadow = true;
  parent.add(mesh);
}

function sculpt(id, palette) {
  const [, trim, , , skin, shadow, hair, highlight] = palette.map(
    (c) => new T.Color(c),
  );
  const soft = id === "duelist" || id === "phantom",
    heavy = id === "bruiser",
    silver = id === "marshal",
    close = id === "guard",
    long = id === "phantom";
  const jaw = soft ? 0.87 : heavy ? 1.13 : silver ? 1.07 : close ? 1.06 : 1;
  const positions = [],
    colors = [],
    indices = [];
  // Dimensions in thousandths of a rig unit. All patches share one indexed draw.
  function patch(cols, rows, sample, flip = false) {
    const start = positions.length / 3;
    for (let j = 0; j <= rows; j++)
      for (let i = 0; i <= cols; i++) {
        const [x, y, z, c] = sample(i / cols, j / rows);
        positions.push(x / 1000, y / 1000, z / 1000);
        colors.push(c.r, c.g, c.b);
        if (i && j) {
          const d = start + j * (cols + 1) + i,
            a = d - cols - 2,
            b = a + 1,
            k = d - 1;
          if (flip) indices.push(a, b, k, b, d, k);
          else indices.push(a, k, b, b, k, d);
        }
      }
  }
  // Profile stations: altitude, front, occiput, half breadth.
  const profile = [
    [-155, 96, 96, 0],
    [-151, 117, 54, 40 * jaw],
    [-139, 128, 19, 62 * jaw],
    [-120, 126, -19, 84 * jaw],
    [-103, 124, -66, 94 * jaw],
    [-81, 130, -110, 103 * jaw],
    [-54, 130, -143, 110 + (jaw - 1) * 60],
    [-30, 126, -159, 116 + (jaw - 1) * 15],
    [-4, 121, -165, 118],
    [19, 130, -165, 117],
    [42, 126, -161, 118],
    [80, 115, -147, 112],
    [115, 90, -125, 99],
    [145, 51, -88, 67],
    [161, 11, -45, 31],
    [165, -18, -18, 0],
  ];
  function section(y) {
    const i = profile.findIndex((p) => p[0] >= y);
    if (i <= 0) return profile[i === 0 ? 0 : profile.length - 1];
    const a = profile[i - 1],
      b = profile[i],
      t = (y - a[0]) / (b[0] - a[0]);
    // Interpolate slopes as well as radii so sidelight does not reveal rings.
    const p = profile[i - 2] || a,
      q = profile[i + 1] || b;
    return a.map((n, k) => {
      const m = (b[k] - p[k]) / (b[0] - p[0]),
        l = (q[k] - n) / (q[0] - a[0]);
      return (
        n +
        (b[k] - n) * t * t * (3 - 2 * t) +
        t * (1 - t) * (b[0] - a[0]) * (m * (1 - t) - l * t)
      );
    });
  }
  function relief(y, z) {
    const w = abs(z),
      nose = soft ? 0.74 : close ? 0.76 : silver ? 1.08 : 0.92;
    const spot = (a, b, r, h) => bell((w - a) / r) * bell((y - b) / h);
    return (
      8 * spot(68, -33, 32, 25) -
      9 * spot(49, -3, 30, 16) +
      (soft ? 4 : 8) * spot(49, 19, 39, 12) -
      2 * spot(87, -72, 23, 29) +
      nose *
        (25 * spot(0, -24, 15, 38) +
          17 * spot(0, -40, 18, 12) +
          15 * spot(17, -47, 11, 9)) +
      (close || heavy ? 8 : 3) * spot(20, -44, 12, 10) +
      4 * spot(44, -14, 24, 5) +
      3 * spot(49, 6, 22, 4) +
      3 * spot(7, -62, 5, 10) +
      7 * spot(12, -76, 26, 6) +
      9 * spot(0, -88, 31, 7) -
      3 * spot(0, -103, 34, 8) +
      5 * spot(0, -130, 33, 15)
    );
  }
  function front(y, z) {
    const [, f, b, r] = section(y);
    return (
      (f + b + (f - b) * sqrt(Math.max(0, 1 - (z / r) ** 2))) / 2 + relief(y, z)
    );
  }
  const wine = new T.Color(soft ? 0x9e3042 : 0x853834),
    dark = new T.Color(0x241219);
  patch(112, 88, (u, v) => {
    const y = -155 + 320 * v,
      [, f, b, r] = section(y);
    // More samples near the nose and lips than the back of the skull.
    const a = (u - 0.5) * 2 * PI,
      t = a - 0.67 * sin(a),
      depth = cos(t),
      z = r * sin(t),
      w = abs(z);
    const c = skin.clone();
    if (depth > 0) {
      const spot = (a, b, r, h) => bell((w - a) / r) * bell((y - b) / h);
      c.lerp(
        shadow,
        0.72 * spot(49, -2, 38, 21) +
          0.38 * spot(74, -63, 25, 30) +
          0.55 * spot(0, -53, 30, 7),
      )
        .lerp(wine, 0.2 * spot(69, -33, 30, 18) + 0.14 * spot(0, -40, 20, 14))
        .lerp(wine, 0.83 * bell((y + 82) / 10) * clamp((44 - w) / 17))
        .lerp(dark, 0.96 * spot(14, -51, 7, 4));
      if (!soft) {
        const beard =
          clamp((-y - 105 + w * 0.46) / 16) *
          clamp((w - 41) / 23 + (-y - 94) / 26) *
          clamp(depth * 3);
        const moustache = spot(20, -70, 24, 7);
        c.lerp(
          hair,
          (silver ? 0.95 : heavy ? 0.88 : 0.3) * Math.max(beard, moustache),
        );
        if (silver) c.lerp(hair, clamp((-y - 103) / 16));
      }
      c.multiplyScalar(1 + 0.055 * sin(z * 39 + y) * cos(y * 31 - z));
    }
    if (close)
      c.lerp(hair, clamp((y - 62 + 98 * clamp(-depth + 0.51)) / 39) * 0.84);
    return [
      (f + b + (f - b) * depth) / 2 + relief(y, z) * clamp(depth * 4),
      y,
      z,
      c,
    ];
  });
  patch(32, 2, (u, v) => {
    const z = (u - 0.5) * 82,
      y =
        -81 -
        4 * (z / 41) ** 2 -
        1.3 * bell(z / 7) +
        (v - 0.5) * 3.4 * sin(PI * u);
    return [front(y, z) + 2, y, z, dark];
  });
  const sclera = new T.Color(0xffeade),
    iris = new T.Color(id === "lead" ? 0x23616a : 0x693a27);
  for (const s of [-1, 1]) {
    patch(
      30,
      10,
      (u, v) => {
        const w = 25 + 47 * u,
          z = s * w,
          lid = sin(PI * u) ** 0.72;
        const y = -6 + 5 * u + (v - 0.46) * lid * (soft ? 17 : 14);
        const d = Math.hypot(w - 44, y + 2);
        const c = v > 0.82 || v === 0 || d < 5 ? dark : d < 10 ? iris : sclera;
        return [
          front(y, z) + 2 + lid * (3 + 2 * sin(PI * v)),
          y,
          z,
          Math.hypot(w - 46, y - 1) < 2 ? sclera : c,
        ];
      },
      s < 0,
    );
    patch(
      24,
      3,
      (u, v) => {
        const z = s * (19 + 69 * u),
          y =
            10 +
            11 * sin(u * 2.5) +
            3 * u +
            (v - 0.5) * (soft ? 8 : 13) * (1 - u ** 4);
        return [front(y, z) + 2 + 2 * sin(PI * v), y, z, silver ? dark : hair];
      },
      s < 0,
    );
    patch(
      28,
      4,
      (u, v) => {
        const z = s * (25 + 47 * u),
          lid = sin(PI * u) ** 0.72;
        const y = -6 + 5 * u + (0.54 * (soft ? 17 : 14) + v * 5) * lid;
        const c = shadow.clone().lerp(skin, 0.78 * sin(PI * v));
        return [front(y, z) + 2 + lid * (3 + sin(PI * v) - v * 3), y, z, c];
      },
      s < 0,
    );
    // Helix, concha and lobe.
    patch(
      20,
      10,
      (u, v) => {
        const t = 2 * PI * u,
          y = -21 + 35 * v * sin(t),
          x = -14 + 20 * v * cos(t) - 0.2 * y;
        const z = 108 + 20 * bell((v - 0.76) / 0.24) + 9 * bell(v / 0.46);
        return [
          x,
          y,
          s * z,
          shadow.clone().lerp(skin, clamp((v - 0.36) * 2.4)),
        ];
      },
      s > 0,
    );
  }
  if (!heavy) {
    // Sweep the hairline over the temples and grow ridges toward the crown.
    patch(156, 34, (u, v) => {
      const angle = (u - 0.5) * 2 * PI,
        side = abs(angle);
      const base = close
        ? 88 + 8 * sin(3 * side) - 62 * clamp((side - 1) / 1.8)
        : (silver ? 107 : 88) -
          177 * clamp((side - 0.38) / 2.32) -
          54 * bell((side - 1.32) / 0.14) +
          18 * bell((side - 1.54) / 0.21) +
          3 * sin(angle * 9);
      const t = angle + v * (long ? 0.94 : 0.36) + 0.07 * sin(v * 5);
      const flow =
        angle * (close ? 51 : 30) + 2 * sin(angle * 8) + sin(7 * v + angle * 4);
      const ridge = 0.5 + 0.5 * cos(flow);
      const y = base + (165 - base) * (1 - (1 - v) ** 1.55);
      const [, f, b, r] = section(y);
      const loft =
        (close ? 4 : long ? 28 : silver ? 24 : 13) *
        (1 + 0.26 * ridge) *
        clamp(v * 7);
      const thickness = 3 + (close ? 4 : 13) * clamp(v * 12) + ridge * 5;
      const taper = clamp((1 - v) * 6);
      const c = hair
        .clone()
        .lerp(
          highlight,
          (0.06 + 0.42 * ridge ** 4 + 0.12 * sin(flow * 3)) * clamp(v * 9),
        );
      if (close)
        c.multiplyScalar(
          1 + 0.44 * sin(97 * u + v * 56) * cos(v * 93 - u * 120),
        );
      return [
        (f + b) / 2 + ((f - b) / 2 + thickness * taper) * cos(t),
        y +
          clamp(y / 120) *
            (loft * taper +
              (close ? 5 : long ? 30 : silver ? 26 : 15) * (1 - taper)) +
          (long ? Math.min(0, cos(t)) * 98 * (1 - v) ** 3 : 0),
        (r + thickness * taper) * sin(t),
        c,
      ];
    });
  }
  // Tapered locks follow individual comb lines. A transported frame keeps
  // the highlights on the same strands through a change in direction.
  function lock(points, width, coat = hair, shine = highlight) {
    const curve = new T.CatmullRomCurve3(
      points.map((p) => new T.Vector3(...p)),
    );
    const steps = 12,
      frames = curve.computeFrenetFrames(steps, false);
    const centers = curve.getSpacedPoints(steps);
    patch(
      12,
      steps,
      (u, v) => {
        const i = Math.round(v * steps),
          a = u * 2 * PI;
        const r = width * (0.72 + 0.5 * sin(PI * v)) * (1 - v ** 3);
        const p = centers[i]
          .clone()
          .addScaledVector(frames.normals[i], cos(a) * r)
          .addScaledVector(frames.binormals[i], sin(a) * r * 0.78);
        return [
          p.x,
          p.y,
          p.z,
          coat.clone().lerp(shine, 0.08 + 0.42 * bell(2.8 * sin(a * 2 + v))),
        ];
      },
      true,
    );
  }
  if (id === "lead" || silver) {
    for (let i = -5; i <= 5; i++) {
      const z = i * 18,
        e = (i / 5) ** 2,
        h = (silver ? 10 : 0) + sin(i * 2) * 8;
      lock(
        [
          [95 - 44 * e, 86 - 18 * e, z],
          [117 - 48 * e, 132 - 40 * e + h, z + 8],
          [52 - 34 * e, 189 - 56 * e + h, z + 15],
          [-68, 176 - 55 * e + h, z + 7],
          [-164 + 29 * e, 104 - 38 * e + h, z - 5],
        ],
        18 + 3 * cos(i),
      );
    }
    for (const s of [-1, 1]) {
      for (let j = 0; j < 4; j++)
        lock(
          [
            [53, 52 + j * 18, s * (98 - 7 * j)],
            [-14, 41 + j * 24, s * (121 - 8 * j)],
            [-112, 23 + j * 24, s * (98 - 10 * j)],
            [-178, 2 + j * 22, s * 49],
          ],
          13,
        );
      if (silver)
        for (let i = 0; i < 6; i++) {
          const f = i / 5;
          lock(
            [
              [4, -26 - 51 * f, s * 109],
              [42, -85 - 36 * f, s * (107 - 17 * f)],
              [91, -121 - 29 * f, s * (78 - 23 * f)],
              [117, -146 - 33 * f, s * (49 - 42 * f)],
            ],
            12,
          );
        }
      if (silver)
        for (let i = 0; i < 5; i++)
          lock(
            [
              [116, -110, s * i * 11],
              [126 - i * 3, -142, s * i * 12],
              [112, -184 + i * 4, s * i * 9],
            ],
            15,
          );
    }
    if (!silver)
      for (let i = 0; i < 3; i++)
        lock(
          [
            [31, 150, 36 + i * 12],
            [101, 142 - i * 12, 58 + i * 12],
            [125 - i * 9, 91, 72 + i * 9],
            [110 - i * 11, 36 + i * 9, 82 + i * 9],
          ],
          14 - i * 2,
        );
  }
  if (soft || id === "warden")
    for (const s of [-1, 1]) {
      if (long)
        for (let i = 0; i < 9; i++)
          lock(
            [
              [25 - i * 16, 95, s * 74],
              [50 - i * 21, 32, s * (123 - i * 3)],
              [38 - i * 21, -78, s * (130 - i * 4)],
              [14 - i * 19, -174 + 24 * sin(i), s * (110 - i * 4)],
            ],
            22,
          );
      else if (id === "warden")
        for (let i = 0; i < 6; i++)
          lock(
            [
              [89, 89 - i * 6, s * (12 + i * 17)],
              [1, 182 - i * 16, s * (13 + i * 21)],
              [-149, 133 - i * 15, s * (12 + i * 16)],
              [-176, -95 + 17 * cos(i), s * (16 + i * 17)],
            ],
            19,
            i === 4 ? trim : hair,
          );
      else
        lock(
          [
            [64, 108, s * 77],
            [61, 57, s * 110],
            [49, -26, s * 122],
            [22, -106, s * 117],
          ],
          15,
        );
    }
  if (long)
    for (let i = 0; i < 5; i++)
      lock(
        [
          [4, 150, -55 + i * 14],
          [105, 132, -19 + i * 15],
          [124, 62 + i * 8, 48 + i * 11],
          [79, 1 + i * 6, 107],
        ],
        20,
      );
  const g = new T.BufferGeometry();
  g.setAttribute("position", new T.Float32BufferAttribute(positions, 3));
  g.setAttribute("color", new T.Float32BufferAttribute(colors, 3));
  g.setIndex(indices);
  g.computeVertexNormals();
  return g;
}
