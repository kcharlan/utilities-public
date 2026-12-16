# Fighter uniforms

The seven rigged uniform meshes in this directory use [MakeHuman core assets](https://github.com/makehumancommunity/makehuman/tree/a8bc2d54ff0ac92e78ff71431b1023eda42bf482/makehuman/data). The [MakeHuman asset license](https://static.makehumancommunity.org/about/license.html) is [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). Credits in the source files include Manuel Bastioni, Data Collection AB, Joel Palmius and Jonas Hauquier.

The converter uses the HM08 base mesh, adult male and female macro targets, default skeleton and skin weights. It blends separate builds for all seven roles, softens the surface for fitted clothing, cuts the neck, sleeves and ankles to join the game's accessories, and reduces the rig to 22 bones with up to four normalized influences per vertex.

From the game folder, run `node tools/human.mjs` after `npm ci` to regenerate all seven JSON files. The converter uses curl to read the pinned sources. The game uses only the bundled data and runs offline.

Each bone has a parent index (-1 for the root) and absolute head and tail coordinates in metres, with Y up and Z forward. Rest rotations are identity. The mesh arrays use Three.js attribute names. The normals are averaged across UV seams.
