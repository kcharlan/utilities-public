# Capital ship hardware

Kenney’s [Space Kit 1.0](https://opengameart.org/content/space-kit) supplies the `satelliteDishLarge` and `pipeOpening` meshes under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The original [license](License.txt) is included. The converter retains triangle positions in units of 0.0001 and discards the original materials. The game fits custom receivers and intake details to the meshes and applies the ships’ metal finishes.

The packaged JSON works offline. To rebuild it from the game directory with npm dependencies installed, run

```sh
(
set -e
source_dir=$(mktemp -d)
trap 'rm -r "$source_dir"' EXIT
curl -fsSL https://opengameart.org/sites/default/files/space-kit-1.0.zip -o "$source_dir/space.zip"
unzip "$source_dir/space.zip" Models/satelliteDishLarge.obj Models/pipeOpening.obj -d "$source_dir"
node assets/capital/parts/convert.mjs "$source_dir"
)
```

The source ZIP has SHA-256 `9b96df4925fffb1b460d6479766fb977b604d391a7d7f4f074beab1cc9104512`.
