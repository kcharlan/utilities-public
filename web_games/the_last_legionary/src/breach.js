import * as T from "three";
import { glow } from "./flight";

// Hot fragments vent from ruptured seams. Use ship time so inspection freezes them.
const spark = new T.SpriteMaterial({
  map: glow[0].map,
  color: 0xffbd55,
  blending: T.AdditiveBlending,
  depthWrite: false,
  transparent: true,
});
function rupture(ship, pos) {
  const site = new T.Group();
  site.position.set(...pos);
  ship.add(site);
  const halo = new T.Sprite(glow[1]);
  site.add(halo);
  const motes = Array.from({ length: 7 }, () => {
    const ember = new T.Sprite(spark);
    site.add(ember);
    return ember;
  });
  return { site, halo, motes };
}
export function damageState(ship, actor, t) {
  if (!ship.visible) return;
  const loss = 1 - actor.hp / actor.max;
  if (loss < 0.3 && !ship.userData.fires) return;
  const player = ship.name === "player";
  const sites = ship.userData.capital
    ? [
        [0.9, 0.29, -1],
        [-0.74, 0.37, ship.name === "bastion" ? -1.5 : -0.78],
        [0.14, 0.51, -0.35],
      ]
    : [
        [0.5, 0.21, 0.16],
        [-0.58, 0.19, -0.28],
        [0, 0.26, 0.52],
      ];
  ship.userData.fires ??= sites.map((p) => rupture(ship, p));
  ship.userData.fires.forEach(({ site, halo, motes }, i) => {
    const heat = T.MathUtils.smoothstep(loss, 0.28 + i * 0.24, 0.58 + i * 0.2);
    site.visible = heat > 0;
    if (!site.visible) return;
    const flicker =
      0.78 + 0.14 * Math.sin(43 * t + 3 * i) + 0.08 * Math.sin(79 * t + 6 * i);
    halo.scale.setScalar((0.37 + heat * (player ? 0.55 : 1.2)) * flicker);
    motes.forEach((ember, j) => {
      const phase = i * 7 + j,
        age = (t * (2.8 + 0.7 * Math.sin(phase)) + j / 7) % 1;
      ember.position.set(
        age * 0.19 * Math.cos(phase * 4),
        age * (0.26 + 0.16 * Math.sin(phase)),
        age * (player ? 0.56 : 0.82) * heat,
      );
      ember.scale.setScalar((0.08 + 0.21 * heat) * (1 - age) * flicker);
    });
  });
}
