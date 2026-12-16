import * as T from "three";
import plates from "../assets/capital/plate.json";

const finishes = {
  duel: ["#435263", "#d29c51", 0.64, 0.36],
  duelist: ["#7797a9", "#bfe8ed", 0.44, 0.14],
  bruiser: ["#574941", "#e48b3b", 0.73, 0.46],
  phantom: ["#302d46", "#aa88c9", 0.32, 0.34],
  warden: ["#454038", "#e8b760", 0.41, 0.52],
  marshal: ["#38343a", "#b84129", 0.49, 0.55],
};

function surface(size) {
  const c = document.createElement("canvas");
  c.width = c.height = size;
  return c.getContext("2d");
}

function texture(size) {
  const t = new T.CanvasTexture(surface(size).canvas);
  t.wrapS = T.RepeatWrapping;
  t.repeat.x = 4;
  t.offset.x = 0.5;
  t.anisotropy = 8;
  return t;
}

// Work in a seven-metre square with the fighters on the horizontal midline
// at pixel 880. Relief stores height in red and surface roughness in green.
function paint(mode, material) {
  const [steel, trim, roughness, metalness] = finishes[mode];
  const gilded = mode === "warden",
    ice = mode === "duelist";
  const color = material.map.image.getContext("2d");
  const relief = material.bumpMap.image.getContext("2d");
  let seed = 153;
  const random = () =>
    (seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296;
  const grain = surface(256);
  const noise = grain.createImageData(256, 256);
  for (let i = 0; i < noise.data.length; i += 4) {
    noise.data.fill(random() * 256, i, i + 3);
    noise.data[i + 3] = 255;
  }
  grain.putImageData(noise, 0, 0);
  const scratchSeed = seed;
  for (const g of [color, relief]) {
    seed = scratchSeed;
    const depth = g === relief;
    g.save();
    g.scale(g.canvas.width / 2048, g.canvas.width / 2048);
    g.fillStyle = depth ? "#20fe00" : "#10151c";
    g.fillRect(0, 0, 2048, 2048);
    const cols = gilded ? 4 : 5,
      w = 2048 / cols;
    for (let j = 0; j < 6; j++) {
      for (let i = -1; i < cols; i++) {
        g.save();
        g.translate((i + (j % 2) / 2) * w, j * 342);
        g.beginPath();
        g.roundRect(2, 2, w - 4, 338, gilded ? 2 : 10);
        g.fillStyle = depth ? "#80d000" : steel;
        g.fill();
        g.clip();
        g.fillStyle = (i + j) % 3 ? "#080f1912" : "#e3efff0c";
        g.fillRect(0, 0, w, 342);
        g.lineWidth = 5;
        g.strokeStyle = depth ? "#a5aa00" : "#bfd6e84a";
        g.stroke();
        if (!gilded) {
          for (const x of [17, w - 17])
            for (const y of [17, 325]) {
              g.beginPath();
              g.arc(x, y, 5, 0, 2 * Math.PI);
              g.fillStyle = depth ? "#33f000" : "#101519";
              g.fill();
              g.strokeStyle = "#ffffff42";
              g.lineWidth = 1.5;
              g.stroke();
              g.fillStyle = depth ? "#86ca00" : "#868d93";
              g.fillRect(x - 2, y - 2, 4, 4);
            }
        }
        g.restore();
      }
    }
    // The recessed channels run along both sides of the combat lane.
    for (const y of [308, 1452]) {
      g.fillStyle = depth ? "#38fb00" : "#13171c";
      g.fillRect(0, y - 28, 2048, 56);
      g.fillStyle = depth ? "#8fa500" : trim;
      g.fillRect(0, y - 36, 2048, 7);
      g.fillRect(0, y + 29, 2048, 7);
      if (gilded) g.fillRect(0, y - 4, 2048, 8);
      else {
        g.save();
        g.transform(1, 0, -0.5, 1, 0, 0);
        g.fillStyle = depth ? "#7cb900" : steel;
        for (let x = 0; x < 3072; x += 16) g.fillRect(x, y - 24, 9, 48);
        g.restore();
      }
    }
    g.save();
    g.translate(1024, 878);
    g.strokeStyle = depth ? "#838800" : trim;
    g.globalAlpha = gilded ? 0.94 : 0.57;
    for (const radius of [490, 514]) {
      g.lineWidth = radius === 490 ? 3 : 10;
      g.beginPath();
      if (gilded || mode === "marshal") {
        for (let i = 0; i < 8; i++) {
          const a = ((i + 0.5) * Math.PI) / 4;
          g.lineTo(radius * Math.cos(a), radius * Math.sin(a));
        }
        g.closePath();
      } else {
        if (radius === 514) g.setLineDash([118, 17]);
        g.arc(0, 0, radius, 0, Math.PI * 2);
      }
      g.stroke();
    }
    g.restore();
    // Vary polish over several scales so the grazing highlights break
    // into pools on Night Signal and frosted patches on Frostline.
    g.save();
    g.globalCompositeOperation = "soft-light";
    for (const size of [12, 39, 125, 254]) {
      g.globalAlpha = depth ? 0.56 : ice ? 0.47 : 0.24;
      g.drawImage(grain.canvas, 0, 0, size, size, 0, 0, 2048, 2048);
    }
    g.restore();
    for (let i = 0; i < 2300; i++) {
      const x = random() * 2048,
        y = random() * 2048;
      g.strokeStyle = i % 3 ? "#0b0d1448" : "#ffefd633";
      g.lineWidth = 0.4 + random() * 1.1;
      g.beginPath();
      g.moveTo(x, y);
      g.lineTo(x + random() * 84, y + random() * 55 - 28);
      g.stroke();
    }
    g.restore();
  }
  material.roughness = roughness;
  material.envMapIntensity = 0.7;
  material.metalness = metalness;
  material.bumpMap.needsUpdate = material.map.needsUpdate = true;
}

let floor, plate;
function weather() {
  const texture = floor.material.map;
  const g = texture.image.getContext("2d");
  g.save();
  g.globalCompositeOperation = "multiply";
  g.globalAlpha = 0.43;
  g.drawImage(plate, 0, 0);
  g.restore();
  texture.needsUpdate = true;
}

export function arenaFloor(mode) {
  if (!Object.hasOwn(finishes, mode)) mode = "duel";
  if (!floor) {
    const map = texture(2048),
      channels = texture(1024);
    map.colorSpace = T.SRGBColorSpace;
    floor = new T.Mesh(
      new T.PlaneGeometry(28, 7),
      new T.MeshStandardMaterial({
        map,
        bumpMap: channels,
        roughnessMap: channels,
        bumpScale: 0.008,
      }),
    );
    floor.position.z = 0.5;
    floor.rotation.x = -Math.PI / 2;
    floor.receiveShadow = true;
    new T.ImageLoader().load(plates[0], (image) => {
      plate = image;
      weather();
    });
  }
  if (floor.userData.mode !== mode) {
    paint(mode, floor.material);
    floor.userData.mode = mode;
    if (plate) weather();
  }
  return floor;
}
