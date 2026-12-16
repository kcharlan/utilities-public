const { test } = require("node:test");
const assert = require("node:assert/strict");
const { chromium } = require("playwright");
const { buildSync } = require("esbuild");

test("Pulse renders expanding rings and a beam over white, then releases its meshes", async () => {
  const bundle = buildSync({
    stdin: {
      contents: 'export * from "./src/pulse.js"; export * as T from "three"',
      resolveDir: process.cwd(),
    },
    globalName: "fx",
    bundle: true,
    write: false,
  });
  const browser = await chromium.launch({
    channel: "chrome",
    args: ["--enable-unsafe-swiftshader"],
  });
  try {
    const page = await browser.newPage();
    await page.addScriptTag({ content: bundle.outputFiles[0].text });
    const result = await page.evaluate(() => {
      const { T, pulse, updatePulse } = fx;
      const scene = new T.Scene();
      const camera = new T.OrthographicCamera(-8, 8, 4, -4, 0.1, 100);
      camera.position.z = 7;
      const renderer = new T.WebGLRenderer();
      renderer.setSize(640, 320);
      renderer.setClearColor(0xffffff);
      const gl = renderer.getContext();
      const from = new T.Vector3(-3, 0, 0);
      const to = new T.Vector3(3, 0, -14);
      pulse(scene, from, to, 10);
      // The fighter and its target can move or be replaced after firing.
      from.x = to.x = 0;
      let disposed = 0;
      const resources = scene.children.flatMap((mesh) => [
        mesh.geometry,
        mesh.material,
      ]);
      for (const item of resources)
        item.addEventListener("dispose", () => disposed++);
      function frame(t) {
        updatePulse(scene, t);
        renderer.render(scene, camera);
        const pixels = new Uint8Array(640 * 4);
        // At 40 px per unit, the two centers are x=200 and x=440.
        // Read just above the white-hot core to sample its cyan halo.
        gl.readPixels(0, 164, 640, 1, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
        function ink(start, end) {
          for (let x = start; x < end; x++) {
            if (Math.min(...pixels.slice(x * 4, x * 4 + 3)) < 205) return true;
          }
          return false;
        }
        return {
          origin: ink(155, 180),
          expanded: ink(60, 95),
          beam: ink(310, 330),
          burst: ink(468, 555),
        };
      }
      const first = frame(10);
      const later = frame(10.2);
      const end = frame(10.8);
      renderer.dispose();
      return {
        first,
        later,
        end,
        disposed,
        count: resources.length,
        remaining: scene.children.length,
      };
    });
    assert.deepEqual(result.first, {
      origin: true,
      expanded: false,
      beam: true,
      burst: true,
    });
    assert.ok(result.later.expanded);
    assert.ok(result.later.burst);
    assert.ok(!Object.values(result.end).some(Boolean));
    assert.equal(result.remaining, 0);
    assert.equal(result.disposed, result.count);
  } finally {
    await browser.close();
  }
});
