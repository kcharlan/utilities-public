import * as T from "three";

// Keep each burst attached to its first contact position. The glove is already
// retracting by the time the last droplets fall clear of the defender.
const dust = new T.SphereGeometry(1, 6, 4);
const kinds = [0xb3d8e5, 0xd4ac80, 0xffc275, 0x88eaff].map(
  (color, i) =>
    new T.MeshBasicMaterial({
      color,
      transparent: true,
      opacity: i < 2 ? 0.54 : 0.93,
      depthWrite: false,
      blending: i < 2 ? T.NormalBlending : T.AdditiveBlending,
    }),
);
function contactBurst(scene, flash, hit) {
  const low = hit.move === "sweep",
    metal = hit.blocked || hit.special || hit.armored;
  const count = hit.special
    ? 27
    : hit.parried
      ? 18
      : hit.blocked || hit.armored
        ? 7
        : low
          ? 16
          : 11;
  const point = hit.point;
  flash.position.copy(point);
  flash.position.z += 0.32;
  flash.color.set(hit.parried ? 0x8bddff : 0xffd5a3);
  flash.userData.start = hit.t;
  flash.userData.power = hit.special
    ? 3.8
    : hit.parried
      ? 1.9
      : metal
        ? 0.62
        : hit.counterHit
          ? 0.92
          : 0.28;
  flash.userData.kick =
    (hit.trade ? 0 : hit.direction) *
    (hit.special
      ? 0.044
      : hit.parried
        ? -0.016
        : hit.blocked || hit.armored
          ? 0.004
          : hit.move === "jab"
            ? 0.009
            : 0.021);
  for (let i = 0; i < count; i++) {
    const mesh = new T.Mesh(
      dust,
      kinds[metal ? (hit.parried ? 3 : 2) : low ? 1 : 0],
    );
    const angle = metal
      ? i * 2.4
      : (Math.random() - 0.52) * 1.45 +
        (hit.move === "uppercut" ? 0.85 : low ? 0.78 : 0.23);
    const speed = (0.68 + Math.random() * 1.75) * (metal ? 1.35 : 1);
    const vx = hit.direction * Math.cos(angle) * speed;
    const vy = Math.sin(angle) * speed;
    scene.add(mesh);
    scene.userData.drops.push({
      mesh,
      point,
      vx,
      vy,
      vz: Math.random() * 0.94,
      t: hit.t,
      life: (metal ? 0.19 : 0.265) * (0.52 + 0.48 * Math.random()),
      width: metal ? 0.005 : 0.004,
      metal,
    });
  }
}
export function updateContacts(scene, flash, t) {
  const data = scene.userData;
  for (const hit of data.contacts)
    if (hit.point) contactBurst(scene, flash, hit);
  data.contacts.length = 0;
  data.drops = data.drops.filter(
    ({ mesh, point, vx, vy, vz, t: start, life, width, metal }) => {
      const age = t - start;
      if (age >= life) {
        mesh.removeFromParent();
        return false;
      }
      mesh.position.set(
        point.x + age * vx,
        point.y + age * (vy - age * 4.9),
        point.z + 0.05 + age * vz,
      );
      const size = width * (1 - (age / life) ** 2);
      mesh.rotation.z = Math.atan2(vy - age * 9.8, vx);
      mesh.scale.set(size * (metal ? 6 : 2.2), size, size);
      return true;
    },
  );
}
