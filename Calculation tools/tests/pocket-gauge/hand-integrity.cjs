// Evaluated in the page, after installing the Three devtools scene observer and
// opening In hand. Source data is read from this self-contained document, so the
// diagnostic always compares the rendered mesh with its actual source asset.
function handIntegrity() {
  const html = document.documentElement.innerHTML;
  const extract = (marker) => {
    const start = html.indexOf(marker);
    if (start < 0) throw new Error("Missing hand source: " + marker);
    const begin = start + marker.length;
    return JSON.parse(html.slice(begin, html.indexOf(";", begin)));
  };
  const asset = extract("var au=");
  const rig = extract("const rigData=");
  const decode = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
  const source = new Float32Array(decode(asset[0]).buffer);
  const joints = decode(rig.joints),
    weights = new Float32Array(decode(rig.weights).buffer);
  const scene = window.testScenes?.find((s) => s.getObjectByName("Calibrated hand"));
  if (!scene) throw new Error("Calibrated hand scene not found");
  const group = scene.getObjectByName("Calibrated hand");
  let mesh;
  group.traverseVisible((o) => {
    if (o.isMesh) mesh = o;
  });
  if (!mesh) throw new Error("Calibrated hand mesh not found");
  const geometry = mesh.geometry,
    position = geometry.getAttribute("position"),
    index = geometry.index;
  if (
    !index ||
    position.count !== source.length / 3 ||
    joints.length !== position.count * 4 ||
    weights.length !== joints.length
  )
    throw new Error("Rendered hand topology does not match source mesh");
  const width = Number(document.querySelector('.hand-layout [data-field="width"]').value);
  const sourceScale = ((180 / (0.13390782475471497 + 0.05598624)) * width) / 85;
  const p = Array.from({ length: position.count }, (_, i) => [
    position.getX(i),
    position.getY(i),
    position.getZ(i),
  ]);
  const sourcePoint = (i) => [source[i * 3], source[i * 3 + 1], source[i * 3 + 2]];
  const distance = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
  const sub = (a, b) => a.map((x, i) => x - b[i]);
  const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  const dominant = (i) => {
    const totals = [0, 0, 0, 0, 0];
    for (let k = 0; k < 4; k++) {
      const j = joints[i * 4 + k];
      if (j < 24) totals[j < 20 ? Math.floor(j / 5) : 4] += weights[i * 4 + k];
    }
    const group = totals.indexOf(Math.max(...totals));
    return totals[group] >= 0.75 ? group : -1;
  };
  const digit = p.map((_, i) => dominant(i));
  const names = ["little", "ring", "middle", "index", "thumb"];
  const rigidThumbBone = (i) => {
    for (let k = 0; k < 4; k++) {
      const bone = joints[i * 4 + k];
      if ((bone === 21 || bone === 22) && weights[i * 4 + k] > 0.9999) return bone;
    }
    return -1;
  };
  const edges = new Set(),
    triangles = names.map(() => []),
    ratios = [],
    thumbRatios = [];
  for (let t = 0; t < index.count; t += 3) {
    const v = [index.getX(t), index.getX(t + 1), index.getX(t + 2)];
    for (let j = 0; j < 3; j++) {
      const a = v[j],
        b = v[(j + 1) % 3],
        key = a < b ? a + ":" + b : b + ":" + a;
      if (edges.has(key)) continue;
      edges.add(key);
      const length = distance(sourcePoint(a), sourcePoint(b)) * sourceScale;
      // Edges in the wrist termination and zero-length seam duplicates do not
      // represent deformable skin; seams are measured separately below.
      if (length > 1e-5 && digit[a] >= 0 && digit[b] >= 0) {
        const ratio = distance(p[a], p[b]) / length;
        ratios.push(ratio);
        if (rigidThumbBone(a) !== -1 && rigidThumbBone(a) === rigidThumbBone(b)) thumbRatios.push(ratio);
      }
    }
    const d = digit[v[0]];
    if (d >= 0 && digit[v[1]] === d && digit[v[2]] === d) {
      const pts = v.map((i) => p[i]);
      triangles[d].push({
        pts,
        min: [0, 1, 2].map((k) => Math.min(...pts.map((q) => q[k]))),
        max: [0, 1, 2].map((k) => Math.max(...pts.map((q) => q[k]))),
      });
    }
  }
  // Strict transverse segment/triangle crossings: shared edges, grazing and
  // coplanar contact do not count as a digit penetrating another digit.
  function segmentTriangle(a, b, tri) {
    const e1 = sub(tri[1], tri[0]),
      e2 = sub(tri[2], tri[0]),
      dir = sub(b, a),
      h = cross(dir, e2),
      det = dot(e1, h);
    if (Math.abs(det) < 1e-9) return false;
    const f = 1 / det,
      s = sub(a, tri[0]),
      u = f * dot(s, h),
      q = cross(s, e1),
      v = f * dot(dir, q),
      t = f * dot(e2, q),
      eps = 1e-6;
    return u > eps && v > eps && u + v < 1 - eps && t > eps && t < 1 - eps;
  }
  const intersections = {};
  for (let a = 0; a < 5; a++)
    for (let b = a + 1; b < 5; b++) {
      let count = 0;
      for (const x of triangles[a])
        for (const y of triangles[b]) {
          if ([0, 1, 2].some((k) => x.max[k] < y.min[k] || y.max[k] < x.min[k])) continue;
          if (
            [0, 1, 2].some(
              (k) =>
                segmentTriangle(x.pts[k], x.pts[(k + 1) % 3], y.pts) ||
                segmentTriangle(y.pts[k], y.pts[(k + 1) % 3], x.pts),
            )
          )
            count++;
        }
      intersections[names[a] + "-" + names[b]] = count;
    }
  // Vertices duplicated at the source UV seam must remain coincident when
  // posed. Report maximum and quantiles in mm, not ratios of zero-length edges.
  const welded = new Map(),
    gaps = [];
  for (let i = 0; i < p.length; i++) {
    const key = sourcePoint(i)
      .map((x) => x.toFixed(7))
      .join(",");
    if (welded.has(key))
      for (const other of welded.get(key))
        if (digit[i] >= 0 && digit[other] >= 0) gaps.push(distance(p[i], p[other]));
    if (!welded.has(key)) welded.set(key, []);
    welded.get(key).push(i);
  }
  const stats = (values) => {
    values.sort((a, b) => a - b);
    const at = (q) => (values.length ? values[Math.floor((values.length - 1) * q)] : null);
    return {
      count: values.length,
      min: at(0),
      p01: at(0.01),
      p05: at(0.05),
      median: at(0.5),
      p95: at(0.95),
      p99: at(0.99),
      max: at(1),
    };
  };
  return {
    width,
    triangleCounts: Object.fromEntries(names.map((name, i) => [name, triangles[i].length])),
    intersections,
    edgeRatios: stats(ratios),
    rigidThumbRatios: stats(thumbRatios),
    weldedSeamGapsMm: stats(gaps),
  };
}
module.exports = { handIntegrity };
