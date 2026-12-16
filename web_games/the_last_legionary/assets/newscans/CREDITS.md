# Scanned fighter heads

Digital Reality Lab (2025), [HSRD-100: 100 High-Quality 3D Human Scans Dataset](https://huggingface.co/datasets/digitalrealitylab/HSRD-100), licensed under [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/). See also the [Human Scan Repository](https://humanscanrepository.com/).

Each character uses an adapted LOD1 scan. The game crops the head, adjusts the neck to fit the uniform, reorients and rescales the mesh, recalculates smooth normals, and masks and compresses the color texture for offline use. The roles and names are fictional.

| Game asset | Source scan |
| --- | --- |
| guard | HSR0161-Body-015 |
| duelist | HSR0015-Body-032 |
| bruiser | HSR0042-Body-018 |
| phantom | HSR0102-Body-073 |
| warden | HSR0023-Body-017 |
| marshal | HSR0040-Body-004 |

## Rebuild on macOS

After `npm ci`, download each source's `-Scan-LOD1.zip` from the dataset's `data/<person>/<scan>/scans/` directory. Extract each archive to a separate folder named for the scan without the HSR prefix. For example, the guard's mesh should be at `<root>/0161-Body-015/HSR0161-Body-015_LOD1.obj` alongside its PNG.

Run `node tools/scan-pack.mjs <root>` from the game folder to regenerate the JSON files. Append a game asset name to rebuild one fighter. The converter uses macOS sips and the JPEG codec bundled with the project's pinned Playwright installation.
