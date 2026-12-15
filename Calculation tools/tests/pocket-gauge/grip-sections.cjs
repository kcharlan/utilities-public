// Runs inside the browser. Intersect both rendered surfaces with the same set
// of horizontal planes. Crossing contours mean the light penetrates the hand.
function countCrossingSections() {
  const scene = window.testScenes.find((scene) => scene.children[0]?.isGroup && scene.children[1]?.isGroup);
  const [hand, light] = scene.children;
  scene.updateMatrixWorld(true);
  const spacing = 0.5;
  function sections(group) {
    const result = new Map();
    group.traverseVisible((mesh) => {
      if (!mesh.isMesh) return;
      const geometry = mesh.geometry;
      const vertices = geometry.getAttribute("position");
      const count = geometry.index?.count ?? vertices.count;
      const matrix = mesh.matrixWorld.clone();
      for (let instance = 0; instance < (mesh.isInstancedMesh ? mesh.count : 1); instance++) {
        if (mesh.isInstancedMesh) {
          mesh.getMatrixAt(instance, matrix);
          matrix.premultiply(mesh.matrixWorld);
        }
        const points = Array.from({ length: vertices.count }, (_, i) =>
          mesh.position.clone().fromBufferAttribute(vertices, i).applyMatrix4(matrix),
        );
        for (let i = 0; i < count; i += 3) {
          const triangle = [0, 1, 2].map((j) => points[geometry.index ? geometry.index.getX(i + j) : i + j]);
          const ys = triangle.map((p) => p.y);
          for (
            let k = Math.ceil(Math.min(...ys) / spacing);
            k <= Math.floor(Math.max(...ys) / spacing);
            k++
          ) {
            const y = k * spacing;
            const line = [];
            for (let j = 0; j < 3; j++) {
              const a = triangle[j],
                b = triangle[(j + 1) % 3];
              if (a.y > y === b.y > y) continue;
              const t = (y - a.y) / (b.y - a.y);
              line.push([a.x + (b.x - a.x) * t, a.z + (b.z - a.z) * t]);
            }
            if (line.length !== 2) continue;
            if (!result.has(k)) result.set(k, []);
            result.get(k).push(line);
          }
        }
      }
    });
    return result;
  }
  const area = (a, b, p) => (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
  function crosses([a, b], [c, d]) {
    // Coincident edges and grazing contact are valid. Count transverse crossings.
    return area(a, b, c) * area(a, b, d) < -1e-8 && area(c, d, a) * area(c, d, b) < -1e-8;
  }
  const handSlices = sections(hand);
  const lightSlices = sections(light);
  let crossingSections = 0;
  for (const [k, edges] of handSlices) {
    const barrel = lightSlices.get(k);
    if (barrel && edges.some((edge) => barrel.some((other) => crosses(edge, other)))) crossingSections++;
  }
  return { handSlices: handSlices.size, lightSlices: lightSlices.size, crossingSections };
}
module.exports = { countCrossingSections };
