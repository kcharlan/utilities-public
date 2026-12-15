# Pocket Gauge embedded assets

[The page](../../pocket-gauge.html) contains the runtime code, fonts, model data and license notices. Opening it requires no package downloads or build. The following hashes cover raw upstream files before encoding or compilation. For npm sources, extract each listed path under `package/` from the linked tarball.

## three 0.180.0

[Source archive](https://registry.npmjs.org/three/-/three-0.180.0.tgz) · [MIT license](three.LICENSE)

| Upstream file | SHA-256 |
| --- | --- |
| `build/three.module.js` | `c8211c69345d2e9949dc7a8ac969380497aa0600a5a8ac6a459c8cd02dd9cb8a` |
| `build/three.core.js` | `eb077d2417f61d3e6d9264c317cabc4ea35769ed6b0ab533067292a550784c20` |
| `examples/jsm/environments/RoomEnvironment.js` | `c20f0b4677f6128a138d7152b85cbef9091f4f45cdfa05adca04d40c1697c7ae` |
| `LICENSE` | `bfe119ea4fd413f5f7ca3fcd63adb0c4a073ed39daa2fe7d3e6b769e21272601` |

## @ibm/plex 6.4.1

[Source archive](https://registry.npmjs.org/@ibm/plex/-/plex-6.4.1.tgz) · [SIL Open Font License 1.1](plex.LICENSE)

| Upstream file | SHA-256 |
| --- | --- |
| `IBM-Plex-Sans/fonts/complete/woff2/IBMPlexSans-Regular.woff2` | `ba711a3085ff9f27440b6b9c4550cfc47c97bf36591d5da958b975bb3add8c1a` |
| `IBM-Plex-Sans/fonts/complete/woff2/IBMPlexSans-SemiBold.woff2` | `f78048030eab62e860efa39a0df79e2e5581bf122eb95b9bc42c0b8a4988d205` |
| `IBM-Plex-Sans-Condensed/fonts/complete/woff2/IBMPlexSansCondensed-SemiBold.woff2` | `ec28b4f7f62878e81f86936dee2c49dd688bf0a654469e088d5cb758ee1fbbff` |
| `LICENSE.txt` | `7e6b2818edbd8f6a01ae80641cc8f16a51080d08fb4e532be3a0b6f74adb07da` |

## @webxr-input-profiles/assets 1.0.20

[Source archive](https://registry.npmjs.org/@webxr-input-profiles/assets/-/assets-1.0.20.tgz) · [MIT license](assets.LICENSE)

| Upstream file | SHA-256 |
| --- | --- |
| `dist/profiles/generic-hand/left.glb` | `bc67783144944ea1cda54d9247885825ea5fb9d4651469fe7d00be517a5c2b87` |
| `LICENSE.md` | `0ef0c87e8ffdd0681f332dc3b39f284dee2166d1f853fabc3853884fe81a6f30` |

## handy-work 8d934d4064955dfec4922596d3a74434e1cbf0a3

[Source revision](https://github.com/AdaRoseCannon/handy-work/tree/8d934d4064955dfec4922596d3a74434e1cbf0a3) · [MIT license](handy-work.LICENSE)

| Upstream file | SHA-256 |
| --- | --- |
| [poses/fist.handpose](https://raw.githubusercontent.com/AdaRoseCannon/handy-work/8d934d4064955dfec4922596d3a74434e1cbf0a3/poses/fist.handpose) | `a0f5ee81460f160650bd0ad78ce6760ca1e3e711494698c280801c5712401c05` |
| [poses/relax.handpose](https://raw.githubusercontent.com/AdaRoseCannon/handy-work/8d934d4064955dfec4922596d3a74434e1cbf0a3/poses/relax.handpose) | `c9ad3f31eaffd4a66fdb6b2fb0fce4ec289627a8e92bc1b9301556771a48a629` |
| [LICENSE](https://raw.githubusercontent.com/AdaRoseCannon/handy-work/8d934d4064955dfec4922596d3a74434e1cbf0a3/LICENSE) | `ca7527a61ad2ff8cf4d38e8622223f6547f0aa28726e15af2e9b1198b41901c1` |

## Embedded forms

The original application imported Three.js and `three/addons/environments/RoomEnvironment.js`. esbuild 0.28.2 bundled the application entry point with `bundle: true`, `minify: true` and `legalComments: "inline"`. The page builder escaped closing script tags. The resulting code shares minified names with the application. Rebuilding that prefix requires the original application entry point. To verify the shipped bytes, [the baseline test](../../tests/pocket-gauge/baseline.test.cjs) hashes the UTF-8 range from `<script>(()=>{/**` up to but excluding `var au=[`. Its SHA-256 is `5c990b80a6a9c8b2ef1d6aaa9311599a61f70ac7b4595b002b4691054f62ebdf`.

Decode the three `@font-face` data URLs as Base64. The WOFF2 bytes match the Plex files in table order. The inline OFL uses LF line endings.

For the left-hand GLB, read the first mesh primitive's accessor numbers below. For each accessor, take its buffer view's byte offset and length relative to the BIN chunk. Encode that slice as Base64. For pivots, map `skins[0].joints` in order to the corresponding node translations and serialize the array with `JSON.stringify`. For each Handy Work pose, skip the four-byte count and take the next 1,600 bytes (25 left-hand matrices of 16 float32 values) before Base64 encoding.

| Page value | Input | SHA-256 of decoded bytes or UTF-8 pivot JSON |
| --- | --- | --- |
| `au[0]` | 0 · positions | `060a186ff0d89c43d85c33bd0cd225f1e50dbeaac3e143f0d8936c76a8350f6e` |
| `au[1]` | 1 · normals | `f64ccca63a1f54d9682d989181a01eaef6d2f24f9a0216e94798119f820ac98e` |
| `au[2]` | 5 · indices | `708fd0c9a724a3daa4fc6ee49009a959f9b869b75b01388d7a1871cc70f81999` |
| `rigData.joints` | 3 · joint indices | `d62a05c5aa3097efa1e3e1124a832c5004f238329026f693b90db4fe62aa2820` |
| `rigData.weights` | 4 · weights | `cbf864358f311375def7caed18e9ae3f9e0b6ce448a719795dc86841fa911ed1` |
| `rigData.pivots` | 25 translations | `d71f5ee389812db3bcb2348007a91462392bbefc41c28490c8bb4c7fede750d8` |
| `recordedPoses.fist` | fist.handpose | `c5c0042454525c876143cf67c5165c51a60ae6ee24625b67b01c5f7778da5061` |
| `recordedPoses.relax` | relax.handpose | `ee21a7228c5ef8cfc72618d8d6e5a01e67caac2f2f3cd7df2a4fec5e425cfbf2` |

The page ends with both hand copyright notices and their shared MIT terms, followed by the Three.js license. The adjacent MIT files retain upstream bytes. The standalone `plex.LICENSE` uses LF in place of CRLF and drops one trailing space on line 21. Its SHA-256 is `d741e57d5f865e294df801f96b7b5161a88b211df65887e4358d271c9fc5fb4f`.
