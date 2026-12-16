import * as T from "three";
import parts from "../assets/capital/parts/parts.json";

function geometry(data) {
  const g = new T.BufferGeometry();
  g.setAttribute("position", new T.Float32BufferAttribute(data, 3));
  g.scale(0.0001, 0.0001, 0.0001);
  g.computeVertexNormals();
  return g;
}

// The reflector in the source mesh is pitched 45 degrees. Build the receiver
// bracing in the dish's own plane before turning the pedestal on its mount.
function receiver({ add, tube }, x, y, z, width, yaw, accent) {
  const size = width / 10.92;
  const mount = new T.Matrix4()
    .makeRotationY(yaw)
    .scale(new T.Vector3(size, size, size))
    .setPosition(x, y, z);
  const face = mount
    .clone()
    .multiply(
      new T.Matrix4()
        .makeRotationX((-3 * Math.PI) / 4)
        .setPosition(0, 5.427, -2.473),
    );
  const [shell, trim, sensor] = parts.dish;
  // Sink the turntable skirt into the curved shoulder under the flat pedestal.
  add(
    new T.CylinderGeometry(3.34, 3.93, 2.1, 24)
      .translate(0, -0.83, 0)
      .applyMatrix4(mount),
    0x3d4854,
    "dark",
  );
  add(geometry(shell).applyMatrix4(mount), 0x99a3ac, "alloy");
  add(geometry(trim).applyMatrix4(mount), accent, "alloy");
  add(geometry(sensor).applyMatrix4(mount), 0x263a49, "glass");
  add(
    new T.TorusGeometry(3.98, 0.09, 6, 40).applyMatrix4(face),
    0x303945,
    "dark",
    true,
  );
  for (let i = 0; i < 4; i++) {
    const angle = ((i + 0.5) * Math.PI) / 2;
    const edge = (r, h) =>
      new T.Vector3(r * Math.cos(angle), r * Math.sin(angle), h)
        .applyMatrix4(face)
        .toArray();
    tube(
      0xd6c9ae,
      [edge(3.97, 0), edge(0.49, 2.03)],
      size * 0.087,
      "alloy",
      6,
      true,
    );
  }
  add(
    new T.CylinderGeometry(0.32, 0.4, 0.18, 12)
      .rotateX(Math.PI / 2)
      .translate(0, 0, 2.44)
      .applyMatrix4(face),
    accent,
    "light",
    true,
  );
}

// Recess the louvres below the octagonal pipe lip. Local -Z points out.
function vent({ add }, x, y, z, radius, accent) {
  const unit = radius / 2.448;
  function place(g, color, finish, detail = false) {
    g.scale(unit, unit, unit)
      .rotateX(Math.PI * 0.37)
      .translate(x, y + radius * 1.18, z - radius * 0.34);
    add(g, color, finish, detail);
  }
  place(
    geometry(parts.duct).translate(5, -2.448, 0).scale(1, 1, 0.51),
    0x747c83,
    "alloy",
  );
  place(
    new T.CylinderGeometry(2.08, 2.08, 0.3, 20)
      .rotateX(Math.PI / 2)
      .translate(0, 0, 1.12),
    0x101621,
    "dark",
  );
  place(
    new T.TorusGeometry(1.85, 0.11, 5, 32).translate(0, 0, 0.22),
    accent,
    "alloy",
    true,
  );
  for (let i = -3; i <= 3; i++) {
    const h = i * 0.46;
    place(
      new T.BoxGeometry(2 * Math.sqrt(3.6 - h * h), 0.112, 0.48)
        .rotateX(0.52)
        .translate(0, h, 0.6),
      0x9b9d99,
      "alloy",
      true,
    );
  }
}

export function addParts(model, carrier, kit) {
  if (carrier) vent(kit, 0, 1.078, 0.367, 0.085, 0xda8639);
  for (const s of [-1, 1]) {
    if (carrier) {
      receiver(kit, s * 1.545, 0.445, -0.4, 0.26, -s * 0.48, 0x8df3ff);
    } else {
      receiver(kit, s * 0.853, 0.391, 0.55, 0.29, -s * 0.27, 0xf79c4a);
      vent(kit, s * 0.856, 0.342, -0.05, 0.117, 0xb77339);
    }
  }
}
