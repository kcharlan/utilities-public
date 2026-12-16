import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { Triangle } from "three";
import { OBJLoader } from "three/addons/loaders/OBJLoader.js";

// Bake material groups separately so the ships can share their own finishes.
function extract(name) {
  const text = readFileSync(
    join(process.argv[2], "Models", name + ".obj"),
    "utf8",
  );
  const { geometry } = new OBJLoader().parse(text.replace(/^usemap .*$/gm, ""))
    .children[0];
  const { position } = geometry.attributes;
  const groups = geometry.groups.length
    ? geometry.groups
    : [{ start: 0, count: position.count }];
  return groups.map(({ start, count }) => {
    const points = [],
      face = new Triangle();
    for (let i = start; i < start + count; i += 3) {
      const vertices = Array.from(
        position.array.subarray(3 * i, 3 * i + 9),
        (n) => Math.round(n * 10000),
      );
      // A few triangles along the dish seams collapse when quantized.
      face.a.fromArray(vertices);
      face.b.fromArray(vertices, 3);
      face.c.fromArray(vertices, 6);
      if (face.getArea() > 0) points.push(...vertices);
    }
    return points;
  });
}

const parts = {
  dish: extract("satelliteDishLarge"),
  duct: extract("pipeOpening")[0],
};
writeFileSync(
  new URL("parts.json", import.meta.url),
  JSON.stringify(parts) + "\n",
);
