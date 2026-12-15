// Evaluated in the page by Playwright; reads only rendered mesh surfaces.
// Plane-section sampling is approximate: it does not certify the spaces
// between sections, nor the exact curved surfaces between mesh triangles.
function measureGripContacts(options = {}) {
  const spacing = options.spacing || 1,
    threshold = options.threshold || 3;
  const minAngle = options.minAngle || 60;
  const scene = window.testScenes.find((s) => s.children[0]?.isGroup && s.children[1]?.isGroup);
  if (!scene) throw new Error("Hand scene not found");
  const [hand, light] = scene.children;
  scene.updateMatrixWorld(true);
  const source = [...document.scripts].map((s) => s.textContent).find((s) => s.includes("const rigData="));
  const match = source && source.match(/const rigData=(.*?);/);
  if (!match) throw new Error("Hand skin weights not found");
  const data = JSON.parse(match[1]);
  const bytes = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  const joints = bytes(data.joints),
    raw = bytes(data.weights),
    weights = new Float32Array(raw.buffer);
  const vertexDigit = (i) => {
    const d = [0, 0, 0, 0, 0, 0];
    for (let k = 0; k < 4; k++) {
      const j = joints[i * 4 + k],
        w = weights[i * 4 + k];
      if (j === 24 || j === 23 || j % 5 === 4) d[5] += w;
      else if (j < 24) d[Math.min(4, Math.floor(j / 5))] += w;
    }
    return d;
  };
  const digitCache = Array.from({ length: joints.length / 4 }, (_, i) => vertexDigit(i));
  const fingerEdges = {tail:Infinity,head:-Infinity};
  function sections(group, isHand) {
    const slices = new Map(),
      bounds = { min: [Infinity, Infinity, Infinity], max: [-Infinity, -Infinity, -Infinity] };
    group.traverseVisible((mesh) => {
      if (!mesh.isMesh) return;
      const geometry = mesh.geometry,
        positions = geometry.getAttribute("position"),
        count = geometry.index?.count ?? positions.count,
        matrix = mesh.matrixWorld.clone();
      for (let instance = 0; instance < (mesh.isInstancedMesh ? mesh.count : 1); instance++) {
        if (mesh.isInstancedMesh) {
          mesh.getMatrixAt(instance, matrix);
          matrix.premultiply(mesh.matrixWorld);
        }
        const points = Array.from({ length: positions.count }, (_, i) =>
          mesh.position.clone().fromBufferAttribute(positions, i).applyMatrix4(matrix),
        );
        if (isHand) points.forEach(({y},i)=>{
          if (digitCache[i][0]>.5) fingerEdges.tail=Math.min(fingerEdges.tail,y);
          if (digitCache[i][3]>.5) fingerEdges.head=Math.max(fingerEdges.head,y);
        });
        for (const p of points) {
          const v = [p.x, p.y, p.z];
          for (let q = 0; q < 3; q++) {
            bounds.min[q] = Math.min(bounds.min[q], v[q]);
            bounds.max[q] = Math.max(bounds.max[q], v[q]);
          }
        }
        for (let i = 0; i < count; i += 3) {
          const ids = [0, 1, 2].map((j) => (geometry.index ? geometry.index.getX(i + j) : i + j)),
            tri = ids.map((j) => points[j]);
          const min = Math.min(tri[0].y, tri[1].y, tri[2].y),
            max = Math.max(tri[0].y, tri[1].y, tri[2].y);
          const digit = isHand
            ? [0, 1, 2, 3, 4, 5].map(
                (k) => (digitCache[ids[0]][k] + digitCache[ids[1]][k] + digitCache[ids[2]][k]) / 3,
              )
            : null;
          for (let slice = Math.ceil(min / spacing); slice <= Math.floor(max / spacing); slice++) {
            const y = slice * spacing,
              line = [];
            for (let edge = 0; edge < 3; edge++) {
              const a = tri[edge],
                b = tri[(edge + 1) % 3];
              if (a.y > y === b.y > y) continue;
              const t = (y - a.y) / (b.y - a.y);
              line.push([a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t]);
            }
            if (line.length !== 2) continue;
            if (!slices.has(slice)) slices.set(slice, []);
            slices.get(slice).push({ a: line[0], b: line[1], digit });
          }
        }
      }
    });
    return { slices, bounds };
  }
  function nearestPoint(p, a, b) {
    const dx = b[0] - a[0],
      dz = b[1] - a[1],
      t = Math.max(0, Math.min(1, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dz) / (dx * dx + dz * dz || 1)));
    return [a[0] + t * dx, a[1] + t * dz];
  }
  function nearest(a, b) {
    const ax = a.b[0] - a.a[0],
      az = a.b[1] - a.a[1],
      bx = b.b[0] - b.a[0],
      bz = b.b[1] - b.a[1],
      den = ax * bz - az * bx;
    if (Math.abs(den) > 1e-12) {
      const dx = b.a[0] - a.a[0],
        dz = b.a[1] - a.a[1],
        t = (dx * bz - dz * bx) / den,
        u = (dx * az - dz * ax) / den;
      if (t >= 0 && t <= 1 && u >= 0 && u <= 1) {
        const p = [a.a[0] + t * ax, a.a[1] + t * az];
        return { distance: 0, hand: p, light: p };
      }
    }
    let best = null;
    for (const [p, s] of [
      [a.a, b],
      [a.b, b],
      [b.a, a],
      [b.b, a],
    ]) {
      const q = nearestPoint(p, s.a, s.b),
        d = Math.hypot(p[0] - q[0], p[1] - q[1]);
      if (!best || d < best.distance) best = { distance: d, hand: s === b ? p : q, light: s === b ? q : p };
    }
    return best;
  }
  const hs = sections(hand, true),
    ls = sections(light, false),
    closest = Array(6).fill(null),
    candidates = Array.from({ length: 6 }, () => new Map());
  let bestPair = null;
  for (const [slice, faces] of hs.slices) {
    const barrel = ls.slices.get(slice);
    if (!barrel) continue;
    for (const face of faces) {
      const d = face.digit,
        idx = d.indexOf(Math.max(...d));
      if (d[idx] < 0.5) continue;
      let best = null;
      for (const lightFace of barrel) {
        if (best && Math.min(lightFace.a[0], lightFace.b[0]) > Math.max(face.a[0], face.b[0]) + best.distance)
          continue;
        if (best && Math.max(lightFace.a[0], lightFace.b[0]) < Math.min(face.a[0], face.b[0]) - best.distance)
          continue;
        const value = nearest(face, lightFace);
        if (!best || value.distance < best.distance) best = value;
      }
      if (!best) continue;
      best.y = slice * spacing;
      best.digit = idx;
      if (!closest[idx] || best.distance < closest[idx].distance) closest[idx] = best;
      if (best.distance <= threshold) {
        const sector = Math.floor((Math.atan2(best.light[1], best.light[0]) + Math.PI) / (Math.PI / 12));
        const old = candidates[idx].get(sector);
        if (!old || best.distance < old.distance) candidates[idx].set(sector, best);
      }
    }
  }
  // A thumb can oppose the fingers at a different height along the shaft.
  for (let g = 0; g < 4; g++)
    for (const f of candidates[g].values())
      for (const o of [...candidates[4].values(), ...candidates[5].values()]) {
        const na = Math.hypot(...f.light),
          nb = Math.hypot(...o.light);
        if (!na || !nb) continue;
        const angle =
          (Math.acos(
            Math.max(-1, Math.min(1, (f.light[0] * o.light[0] + f.light[1] * o.light[1]) / (na * nb))),
          ) *
            180) /
          Math.PI;
        const distance = Math.max(f.distance, o.distance);
        if (angle >= minAngle && (!bestPair || distance < bestPair.distance))
          bestPair = { finger: g, opponent: o.digit, fingerY: f.y, opponentY: o.y, angle, distance };
      }
  const rounded = (v) => (v == null ? null : Math.round(v * 100) / 100);
  return {
    threshold,
    fingerEdges,
    lampEnds: {top:ls.bounds.max[1],bottom:ls.bounds.min[1]},
    spacing,
    minAngle,
    // Digit order: little, ring, middle, index, thumb, palm/metacarpals.
    gaps: closest.map((c) => (c ? rounded(c.distance) : null)),
    bestOpposedPair: bestPair,
    opposedContact: bestPair !== null,
    handBounds: { min: hs.bounds.min.map(rounded), max: hs.bounds.max.map(rounded) },
    lightBounds: { min: ls.bounds.min.map(rounded), max: ls.bounds.max.map(rounded) },
    handSections: hs.slices.size,
    lightSections: ls.slices.size,
    limitations:
      "Discrete horizontal sections and radial angle; does not prove absence of mesh intersections.",
  };
}
module.exports = { measureGripContacts };
