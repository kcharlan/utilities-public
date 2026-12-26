# Drawdown UI lessons learned

- **Payoff timing must match the balance date.** A remaining balance measured just after a payment accrues vendor interest until any later payoff date; discount the accrued payoff at that later date. A debt paid on the final permitted iteration is a successful payoff, not a limit error.
- **A numerical solver needs a valid bracket.** A grid point with the smallest sampled residual is not an IRR when the root was not bracketed; report no solution instead.

- **Script extraction is position-sensitive.** `tests/helpers/load_drawdown.js` extracts the first bare `<script>`. Keep the application as the single classic inline script; a new earlier bare script would feed the loader the wrong code.
- **`init()` has a sentinel ordering constraint.** `tests/drawdown_dates.test.js` expects the date stamp lookup first and its sentinel failure from the existing input listener loop. Put new DOM wiring after that loop.
- **SVG color sources have different precedence.** CSS rules override SVG presentation attributes such as `stroke`, but not an inline `style` declaration. Keep theme-controlled colors in CSS.
- **`light-dark()` resolves where a custom property is used.** Set `color-scheme` on the root for Auto and explicit theme overrides; token values then resolve in the consuming element's scheme. Force light for print.
- **Filtered banding changes selector specificity.** The `of S` argument in `:nth-child(of S)` contributes `S`'s specificity. Wrap the banding selector in `:where()` so pinned and failure row states can win.
- **Sticky ledger cells need full backgrounds.** Use opaque layered backgrounds and `border-collapse: separate` to prevent scrolled content and collapsed borders from showing through sticky cells.
- **A full-width editor can live inside the table scroller.** `100cqw` sizes the editor to the scroll container while a sticky row keeps it visible during horizontal scrolling.
- **Replacing rows removes keyboard focus.** Before a rerender, set one-shot `pendingFocus` for the editor opener or a stable fallback; restore it after the new DOM is in place.
- **Markup is part of the test contract.** `tests/drawdown_sales.test.js` asserts exact tax-label/input markup, the `inputs` array, the stats count, and pin field attributes. `tests/drawdown_dates.test.js` asserts the date stamp. `tests/drawdown.browser.spec.js` exercises the pin field chain, chart series paths, and editor, status, and table selectors. Inspect those locations before changing markup.
- **Chromium snaps fractional borders down.** At 1x device pixel ratio a `1.5px` table border computes and paints as `1px`, indistinguishable from the fine row rule. Year-boundary rules use `2px` so they read on every display.
- **Year-mark controls must not reuse `.toggle`.** The unit buttons call `setPressed(document.querySelectorAll('.toggle button'), …)`, which would clear any other `.toggle` group. Table-action button styles are scoped to `.table-actions > button` so the nested year toggle keeps toggle styling.
- **Count funded months in one place.** The Horizon tile showed `rows.length` on a reserve failure, which includes the failing month, while the table footer said "last fully funded month m − 1". Use `fundedMonths(result)` wherever longevity is shown or compared. `simulate()` declares failure only for a shortfall beyond `moneyTolerance()`, so a month ending exactly at the floor is funded.
- **Benchmark `simulate()` in a browser, not under `node:vm`.** The test loader runs the script in a `vm` context, where every global lookup (`Math`, `Number`, top-level functions) goes through interceptors. A summary run cost about 1.4 µs per month there and about 0.12 µs per month in Chromium.
- **Arrays from the `vm` context fail `assert.deepEqual` against test-realm arrays** ("same structure but are not reference-equal"). Compare lengths, or copy with `Array.from` first.
- **The page scrolls smoothly.** `html { scroll-behavior: smooth }` makes `scrollIntoView()` animate, so a test that reads `getBoundingClientRect()` right after it gets pre-scroll coordinates. Pass `behavior: 'instant'` before computing pointer positions.
- **`.stat-label` must stay on one line at 1024px.** A tablet-layout test checks every `.stat-label` on the page, including the waterline readouts, so keep those labels short and put amounts in the detail line.

## AI model timeline

- **Check the exact base model and the publication event.** Loyal Puli used Muse Glimmer 30B, while Puli 1.5 used Muse Glimmer 1.5 30B. Compare the original and successor cards before transferring a description. On Hugging Face, check the publisher’s activity feed for the publication date when uploads precede public access.

- **Separate roster admission from Headline eligibility.** A single top-25 ranking put two revisions of SubQ Savant in Headline. Find the earliest access milestone, fold revisions into it and check the lab's dated qualification history. A top-five result qualifies the individual model immediately.

- **Lab names identify chart lanes.** Reuse the existing lab label for a new release from the same publisher. A spelling variant creates a duplicate lane and changes the lab count and cross-lab statistics.
- **Limit wheel zoom by position, not SVG event target.** Lab names and counts share the chart SVG with the plot and ignore pointer events, so a zoom listener on the whole SVG also captures wheel input over the gutter. Check SVG-local x against the responsive plot bounds and leave rejected wheel events to normal page scrolling.
- **Resolve release dates and weight availability separately.** Kimi K3.1 Pro's official forum launch is October 23 while its research index says October 24; its hosted API is live but weights are promised by November 4. Phonon's October 20 technical release precedes its October 21 press release and distinguishes Apache-2.0 31m weights from CC BY-NC 40m variants. Use the earliest verified milestone and record date/access disagreements in the update manifest. Retain historical manifests, including exclusions that were accurate when checked, and admit later releases in a new manifest.
- **Date updates can expose SVG hit-testing bugs.** Extending the latest date changes D3's tick positions. The October 13 update aligned a desktop grid line with the October 12 Meta dots; the axis is painted after the dots and intercepted real clicks. Keep the decorative axis transparent to pointer events, and retain browser hit-testing and natural-click coverage rather than forcing clicks through overlays.
- **Overlapping dots need shared hit selection.** Paint order alone can make either a hollow fold or a solid main entry unreachable. Resolve mixed fold and main hits by nearest visible center, retain native same-type hits, and test natural clicks at desktop and phone widths with neighboring rows present.

- **Keep classification metadata outside DATA.** Update manifests compare raw release rows deeply; join levels only after loading the raw rows so classification changes do not alter manifest fidelity.
- **Treat generated replacement text as literal.** A model name can contain replacement tokens such as `$&`; use a callback when replacing generated HTML and test repeat writes with such a name.
- **Derive calendar coverage from the dataset dates.** The December refresh extended the month bins from 35 to 36. Check the first and last month, inclusive span, and contiguous bins against the raw dates so a valid new month does not break the test.
- **Discover update manifests for monthly report checks.** A fixed list ending December 23 expected 161 rows after the next update brought December to 206. Use the shared `timelineUpdates()` helper to apply later corrections before selecting a month and checking every source link.
- **Overlapping marks can still be selectable.** New dates change chart spacing and can put a main mark entirely beneath other marks on a phone. Test the tooltip from real clicks in the full view and check the circle's direct hit after filtering to the release.
- **Distinct dates can share a pixel.** Promoting a lab moves its releases out of shared lanes and changes which dots cover one another. Stack close centers using the initial horizontal scale, then reuse vertical slots as the dates spread out. Keep both natural clicks and hover checks in the dense phone view.

- **Select tooltip fixtures by entry type.** The first release can be a folded stage. Test a main entry’s `reason` and a stage’s `label` separately and click the dot matching the selected row.

## Annuity Studio

- **Seed storage only on the target document.** A context init script can run on the initial `about:blank` page, where accessing local storage throws. Install error guards before creating tabs and limit file-fixture seeding to `file:` so setup errors stay visible.
- **Check both ends of a synthetic age sweep.** The first eligible age is the first birthday strictly after payments start. Recompute that age as well as the target return when changing dates, since both determine the chart marker position.
