# Pocket Gauge

Open [pocket-gauge.html](../pocket-gauge.html) to compare flashlights at the same scale. Download the raw file first if you are viewing it in a repository browser. The models, fonts and scripts are [embedded in the page](vendor/VERSIONS.md). No server or build is needed. Manufacturer and review links in **Measurement notes** require internet access.

## Compare two lights

1. Choose a reference you know and a comparison in the header. On **Bench**, choose **Front** to line up their tails. Add a card or ruler under **Scale references**. **Fit** brings visible objects back into view. The physical table shows differences from the reference, calculated before rounding. A ≈ marks an estimate.
2. Switch to **Overlay**. Align the heads or tails in **Side** view, then choose **Lens end** to compare diameters. For approximate **Actual size**, match the line to a physical card of the specified size. Recalibrate after moving the window or changing displays. Fit and zoom end calibration.
3. Open **In hand** for an approximate grip. Finger proportions and switch reach are illustrative. Clip clearance is excluded from dimensions. Weight depends on the battery and accessories. Volume and side area use simplified profiles. If WebGL is unavailable, use the measurement table and Performance controls. Try **Reload** to restore the 3D view after resolving graphics problems.
4. In **Performance**, inspect a steady mode on each side of **Compare**. Check battery and emitter choices. Rated runtime can include automatic step-downs. Inspect individual stages before assuming the light sustains its starting output. Missing data can leave a mode off the chart. Performance selections are independent of the physical pair.
5. Choose **Share → Preview PNG** and review the legend, then **Download PNG**. The image includes the current view and can show your hand fit. It is a scaled illustration and cannot restore an editable comparison.

## Local library and recovery

The page automatically saves the current comparison when storage is writable. In **Library**, enter a group name and choose **Save group** for an independent snapshot. **Load** replaces current work. **Delete** removes the named snapshot. Save a group before trying a different scene.

Keep the original file at its original location and keep the browser profile. Moving or renaming it, opening a served copy or changing profiles can expose different storage. Clearing browser data can erase your work. Other pages on the same origin may access the records. Use a trusted profile.

- Only one tab can write. Preserve temporary changes with a comparison link where possible before closing or reloading. Close the writing tab, then reload the tab you want to use.
- If saving fails, the previous saved record may still be intact. Free space without clearing this page's data and use **Retry** where offered. Verify a save before leaving.
- If a record is unreadable or unsupported, try the original page version first. A confirmed reset replaces that record with defaults. Avoid resetting while recovering work.

Browser storage uses `pocket-gauge.workspace.v1`, `pocket-gauge.groups.v1`, `pocket-gauge.hand.v1`, `pocket-gauge.shortcuts.v1`, `pocket-gauge.table-views.v1` and `pocket-gauge.appearance`. Grip calibration is separate from the workspace and groups.

## Move one comparison

1. Open the comparison in the original page. In **Share**, inspect the disclosures and choose **Copy link**. A file copy produces a portable `#pg=` fragment. An HTTP copy includes its page address. If the clipboard is unavailable, copy the selected text manually.
2. At the destination, save any work you want to keep as a group. In **Share → Open comparison**, paste the text and open it. The page reads the comparison locally without visiting the pasted address.
3. Check the pair in preview. **Return** restores the local scene at standard scale. To keep the comparison, reopen the preview, enter a copy name and choose **Save a copy**. Confirm to create a new group and replace the active workspace with the preview. This requires writable storage.
4. Reload and verify the new pair and both groups in **Library**. Repeat for each comparison you want to move.

Anyone with the text can decode it. It includes hidden objects, custom names, dimensions, weights, modes, stages and notes when present, plus the pair, placements, units and view settings. Review these even if you hid the objects. Older copies may reject newer data.

A link carries one scene. It omits other groups, table views, shortcut and appearance preferences, physical display calibration and personal grip settings. The Bench hand returns to 180 mm. In hand uses the recipient's grip and resets its camera. Battery and emitter choices reset on preview. Keep the original library for recovery.

See [Calculation Tools setup and tests](../README.md#usage) and the [calculator installation guide](../../docs/local_deployment_sync.md#calculator-page-direct-copy-deployments). A page backup contains only the HTML.
