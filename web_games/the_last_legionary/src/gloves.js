import * as T from "three";

const forward = new T.Vector3(1, 0, 0);
const across = new T.Vector3(0, 1, 0);
const direction = new T.Vector3();

export function alignGlove(fist, bracer, side, jab, guard, rise) {
  direction.subVectors(fist.position, bracer.position).normalize();
  fist.quaternion.setFromUnitVectors(forward, direction);
  // Rotate around the forearm, keeping the wrist seated in the cuff.
  fist.rotateX(side * (0.17 + guard * 0.24 - jab * 1.42 + rise * 0.82));
}

// Glove last in millimetres. X follows the forearm, Y points to the
// index finger, and Z faces out through the back of the hand.
export function sculptGlove(fit, side, armor, paint, graphite) {
  const hide = new T.Color(graphite).lerp(new T.Color(0x34343b), 0.55);
  const palm = 0x211e23;
  const thread = 0xc3ac8c;
  function attach(g, color) {
    g.scale(0.001, 0.001, side * 0.001);
    if (side < 0) {
      const a = g.index.array;
      for (let i = 0; i < a.length; i += 3) {
        [a[i], a[i + 1]] = [a[i + 1], a[i]];
      }
    }
    fit(g, color, 0, 0, 0);
  }

  // Each section supplies a centre and two radii. Project the guide into
  // the section plane so curled joints retain their lateral width.
  function form(color, rows, guide = across, power = 0.77, count = 16) {
    const centers = rows.map(([x, y, z]) => new T.Vector3(x, y, z));
    const points = [],
      indices = [];
    const curve = (v) => Math.sign(v) * Math.abs(v) ** power;
    const last = rows.length - 1;
    for (let k = 0; k <= last; k++) {
      const tangent = centers[Math.min(last, k + 1)]
        .clone()
        .sub(centers[Math.max(0, k - 1)])
        .normalize();
      const v = tangent.clone().cross(guide).normalize();
      const u = v.clone().cross(tangent);
      for (let i = 0; i < count; i++) {
        const angle = (i * 2 * Math.PI) / count;
        const p = centers[k]
          .clone()
          .addScaledVector(u, rows[k][3] * curve(Math.cos(angle)))
          .addScaledVector(v, rows[k][4] * curve(Math.sin(angle)));
        points.push(p.x, p.y, p.z);
        const a = k * count + i,
          b = k * count + ((i + 1) % count);
        if (k < last) indices.push(a, b, a + count, b, b + count, a + count);
        if (i > 0 && i < count - 1) {
          if (!k) indices.push(0, b, a);
          if (k === last) indices.push(k * count, a, b);
        }
      }
    }
    const g = new T.BufferGeometry();
    g.setAttribute("position", new T.Float32BufferAttribute(points, 3));
    g.setIndex(indices);
    g.computeVertexNormals();
    attach(g, color);
  }

  function welt(points) {
    const line = new T.CatmullRomCurve3(points.map((p) => new T.Vector3(...p)));
    attach(new T.TubeGeometry(line, 20, 1.45, 6), palm);
    const n = Math.round(line.getLength() / 7);
    for (let i = 0; i < n; i++) {
      const start = line.getPointAt(i / n),
        end = line.getPointAt((i + 0.63) / n);
      start.z += 1.25;
      end.z += 1.25;
      attach(
        new T.TubeGeometry(new T.LineCurve3(start, end), 1, 0.72, 5),
        thread,
      );
    }
  }

  form(hide, [
    [-24, 0, 0, 51, 44],
    [0, 0, 0, 55, 44],
    [19, 0, 0, 56, 41],
    [37, 0, 0, 61, 40],
    [62, 0, 1, 66, 42],
    [79, 2, 3, 66, 42],
    [91, 4, 4, 60, 38],
    [98, 7, 5, 49, 32],
    [101, 10, 5, 35, 20],
  ]);
  form(
    palm,
    [
      [-18, 0, 0, 60, 58],
      [-9, 0, 0, 64, 59],
      [10, 0, 0, 63, 54],
      [16, 0, 0, 57, 48],
    ],
    across,
    0.91,
  );
  form(
    paint,
    [
      [3, 0, 0, 65, 58],
      [8, 0, 0, 65, 57],
    ],
    across,
    0.91,
  );

  // Index to little finger. The second joint folds underneath the palm.
  for (const [x, y, r] of [
    [106, 49, 17],
    [112, 16, 17],
    [105, -17, 16],
    [93, -47, 15],
  ]) {
    form(hide, [
      [x - 51, y * 0.93, 24, r * 0.84, 14],
      [x - 30, y, 29, r, 17],
      [x - 14, y, 29, r, 19],
      [x - 4, y, 23, r, 18],
      [x, y, 12, r * 0.96, 16],
      [x, y, 7, r * 0.87, 14],
      [x, y, 4, r * 0.95, 16],
      [x, y, -6, r * 0.94, 16],
      [x, y, -10, r * 0.89, 14],
      [x, y, -13, r * 0.97, 16],
      [x - 2, y, -23, r, 17],
      [x - 9, y, -35, r, 16],
      [x - 24, y, -42, r * 0.93, 14],
      [x - 38, y, -41, r * 0.87, 13],
      [x - 47, y, -35, r * 0.72, 11],
      [x - 51, y, -29, r * 0.42, 7],
    ]);
    form(armor, [
      [x - 35, y, 42, r * 0.52, 3],
      [x - 30, y, 45, r * 0.76, 5],
      [x - 15, y, 47, r * 0.8, 6],
      [x - 3, y, 42, r * 0.75, 5],
      [x + 3, y, 35, r * 0.63, 4],
      [x + 3, y, 30, r * 0.47, 2],
    ]);
  }
  // Thumb crosses the bent index and middle fingers on the palm side.
  form(
    hide,
    [
      [32, 33, -5, 25, 23],
      [39, 51, -16, 25, 22],
      [50, 60, -34, 23, 21],
      [63, 57, -50, 22, 20],
      [73, 43, -61, 20, 18],
      [75, 37, -62, 18, 16],
      [77, 33, -63, 19, 18],
      [78, 23, -64, 19, 17],
      [80, 9, -62, 15, 14],
      [80, 3, -59, 9, 9],
    ],
    forward,
  );
  for (const s of [-1, 1]) {
    welt([
      [14, s * 27, 43],
      [27, s * 28, 38],
      [45, s * 32, 38],
      [58, s * 41, 41],
      [s > 0 ? 74 : 60, s * 49, 45],
    ]);
  }
}
