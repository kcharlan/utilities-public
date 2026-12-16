import * as T from "three";

// Evaluate in object space so adjacent faces share a continuous ridgeline.
export function asteroid(radius, detail) {
  const rock = new T.IcosahedronGeometry(1, detail);
  const pos = rock.attributes.position;
  const v = new T.Vector3();
  const colors = [];
  for (let i = 0; i < pos.count; i++) {
    v.fromBufferAttribute(pos, i);
    const { x, y, z } = v;
    const ridge = Math.abs(Math.sin(5 * x + 2 * z) * Math.cos(4 * y - z));
    const grain = Math.sin(41 * x + 11 * y) * Math.sin(49 * z - 6 * y);
    const basin = Math.max(0, 1 - 6 * ((x - 0.34) ** 2 + (y + 0.23) ** 2));
    const depth =
      0.88 +
      0.16 * ridge +
      0.07 * Math.cos(9 * z + 8 * y) +
      0.034 * grain -
      0.18 * basin;
    v.multiplyScalar(radius * depth);
    pos.setXYZ(i, v.x, v.y, v.z);
    const tone = 0.58 + 0.37 * ridge + 0.17 * grain - 0.38 * basin;
    colors.push(tone, tone * 0.97, tone * 0.92);
  }
  rock.setAttribute("color", new T.Float32BufferAttribute(colors, 3));
  rock.computeVertexNormals();
  return rock;
}
