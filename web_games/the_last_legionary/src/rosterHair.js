import * as T from "three";

export function mountRosterHair(head, id) {
  if (id === "marshal") head.add(sweptHair(head.geometry, true));
}

// Grow tapered locks from the actual crown triangles, following the scalp.
export function sweptHair(geo, silver = false) {
  // The original scan is Z-forward in scan units. The roster uses X-forward metres.
  const scale = silver ? 0.025 : 1;
  const points = [],
    colors = [],
    indices = [];
  let seed = 761;
  const random = () =>
    (seed = (Math.imul(1664525, seed) + 1013904223) >>> 0) / 4294967296;
  const vert = (attr, i) =>
    new T.Vector3().fromBufferAttribute(geo.attributes[attr], i);
  for (let i = 0; i < geo.index.count; i += 3) {
    const tri = geo.index.array.subarray(i, i + 3);
    if (
      tri.some((j) =>
        silver
          ? geo.attributes.position.getY(j) < 0.15
          : geo.attributes.scanPoint.getY(j) < 2.76,
      )
    )
      continue;
    const [a, b, c] = Array.from(tri, (j) => vert("position", j));
    const area = new T.Triangle(a, b, c).getArea();
    const height = (a.y + b.y + c.y) / 3;
    const fade = silver
      ? T.MathUtils.smoothstep(height, 0.15, 0.197)
      : T.MathUtils.smoothstep(height, 2.78, 3.32);
    const count = silver
      ? Math.floor(area * 72000 * fade + random())
      : Math.floor(area * 82 * fade + random());
    for (let n = 0; n < count; n++) {
      let u = random(),
        v = random();
      if (u + v > 1) {
        u = 1 - u;
        v = 1 - v;
      }
      const root = a.clone().lerp(b, u).addScaledVector(c.clone().sub(a), v);
      const normal = Array.from(tri, (j) => vert("normal", j))
        .reduce((a, b) => a.add(b))
        .normalize();
      const flow = silver
        ? new T.Vector3(-1, 0, 0.22 + random() * 0.4)
        : new T.Vector3(-0.28 + random() * 0.23, 0, -1);
      flow.addScaledVector(normal, -flow.dot(normal)).normalize();
      const across = flow.clone().cross(normal).normalize();
      const length = (0.33 + 0.4 * random()) * scale * (0.6 + 0.4 * fade),
        width = (0.022 + 0.042 * random()) * scale,
        lift = 0.078 + 0.125 * random() * fade;
      const tone = new T.Color(silver ? 0xb6aaa3 : 0x39251c).multiplyScalar(
        0.32 + random() * 0.82,
      );
      const first = points.length / 3;
      for (let j = 0; j <= 4; j++) {
        const t = j / 4;
        for (let k = -1; k <= 1; k++) {
          const p = root
            .clone()
            .addScaledVector(flow, length * t)
            .addScaledVector(
              normal,
              scale *
                (-0.054 +
                  lift * Math.sin(t * 2.34) -
                  t * t * 0.055 -
                  k * k * 0.024 * (1 - t)),
            )
            .addScaledVector(across, k * width * (1 - t * t));
          points.push(p.x, p.y, p.z);
          colors.push(...tone.toArray());
          const h = first + j * 3 + k + 1;
          if (j && k > -1) indices.push(h - 4, h - 1, h, h - 4, h, h - 3);
        }
      }
    }
  }
  const hair = new T.BufferGeometry();
  hair.setAttribute("position", new T.Float32BufferAttribute(points, 3));
  hair.setAttribute("color", new T.Float32BufferAttribute(colors, 3));
  hair.setIndex(indices);
  hair.computeVertexNormals();
  return new T.Mesh(
    hair,
    new T.MeshStandardMaterial({
      vertexColors: true,
      side: T.DoubleSide,
      roughness: 0.67,
    }),
  );
}
