# Calculation Tools

The standalone financial calculators and Pocket Gauge flashlight comparison tool are self-contained HTML files with no build step or server component. Open those files directly in a modern browser or serve them with a static host. The independently maintained [Market Atlas](backtest/README.md) app lives in `backtest/` and uses external local historical data and a static packaging step. Its data-bearing builds are local runtime artifacts.

The standalone [`ai-model-timeline.html`](#ai-model-timelinehtml) visualization also lives here.

Calculations run in the browser. Drawdown, early loan termination, lump sum and money sense keep scenarios and preferences in memory only. Market Atlas saves its appearance preference. Annuity Studio can save quotes and appearance in browser storage. Back up its library before moving the file or switching browsers. Pocket Gauge saves the workspace, named groups, grip, table views and preferences separately in browser storage. Keep the original file and profile when moving comparisons.

## Calculators

### [Annuity Studio](annuity-studio/README.md)

Open [annuity-studio.html](annuity-studio.html) to solve a fixed term or compare single and joint life quotes at assumed ages. Inspect dated payments, tax estimates and break-even points. Save offers for comparison, print reports or export CSV. Follow the [JSON transfer guide](annuity-studio/README.md#move-or-restore-scenarios) to move your library and drafts safely.

For the [installed Annuity Studio page](http://127.0.0.1:7711/calculators/annuity-studio.html), see the [installer, audit and rollback procedure](../docs/local_deployment_sync.md#calculator-page-direct-copy-deployments).

### [Pocket Gauge](pocket-gauge/README.md)

Open [pocket-gauge.html](pocket-gauge.html) to compare flashlight dimensions, grip, weight, output and rated runtime. Preview a PNG or [move one comparison](pocket-gauge/README.md#move-one-comparison) to another copy. A shared link cannot restore the whole library.

For the [installed Pocket Gauge page](http://127.0.0.1:7711/calculators/pocket-gauge.html), see the [installation, verification and rollback procedure](../docs/local_deployment_sync.md#calculator-page-direct-copy-deployments).

### `backtest/` — Market Atlas

Compares fixed-real, fixed-percent, Guyton–Klinger, configurable barbell and Josh Tbill full refill withdrawal strategies across historical windows, with a choice of Damodaran or FRED DTB3 T-bill series. Window, Sweep and Lifestyle views include pinned comparisons, spending floors, frontier exploration and CSV export. Ordinary numerical defaults are synthetic examples.

Historical workbooks, compiled datasets, exports and local builds stay outside this public repository. Follow the [project README](backtest/README.md) for setup, offline use and the separate complete historical/browser validation gate. The parent test command covers the standalone calculators; it does not run this child project’s suite.

When installed through the existing localhost server, the canonical app link is [Market Atlas](http://127.0.0.1:7711/calculators/backtest/index.html). The folder URL may show the existing file browser. This port does not change shared proxy routing.

### `drawdown.html`

Projects monthly cash flow and investment principal until the requested horizon, a protected-reserve failure, or the 1,200-month safety cap.

- Models starting cash, a cash floor, external income, investment principal and income, expenses, annual inflation, and separate effective rates for recurring income and asset sales.
- Applies the income effective rate to recurring investment income plus external income before expenses. It applies the asset sale effective rate to gross asset-sale proceeds.
- Protects the cash floor while funding monthly expenses. A sale seeks enough net proceeds to cover expenses *and* restore the floor; when sufficient principal exists and the asset sale rate is below 100%, gross sale is `shortfall / (1 - rate)`. A 100% sale rate cannot fund a sale. The final row reports required expense, funded expense, unmet expense, and unmet reserve separately. The projection ends with `reserve_failure` when either amount remains unfunded; reaching zero principal or touching the floor alone does not end it.
- Reduces principal by gross liquidation, not net proceeds. The income ledger retains a raw income amount and yield; each sale or closing-principal valuation adjusts raw income by `modifier × yield × principal change`, using the modifier in force at that event. The change persists in the running ledger and can be reversed by later principal changes. Payable investment income is zero while principal is zero, even if the raw ledger remains positive. An explicit beginning or ending income edit resets the raw baseline and yield; ending income starts paying in the next month.
- Simulates monthly even in yearly view. Yearly rows group up to 12 actual months, sum flows, and show the exact closing balances of the last simulated month. A short final group can be a requested partial horizon or a group cut short by reserve failure; its planned last month and failure month are retained separately.
- Supports one identified adjustment per month. Beginning assumptions affect that month's flow; ending cash, principal valuation, and income baseline apply after expenses and sales. Closing cash is a separate cash adjustment, not recurring income. Only explicitly changed fields are stored. Pins can be moved to another unoccupied month, edited, reset, or removed. An unreachable pin remains visible with unapplied phase status for recovery; a failure-month ending phase does not apply.
- Expense and investment-income table cells edit the selected month's opening assumption; buffer and investment cells set its exact closing balance. In yearly view, flow cells set a target for the planned group by solving the first month's monthly assumption, while closing balance cells target the last simulated month. Annual targets are verified when saved and their target, resolved monthly value, and span are kept as provenance, not as a constraint automatically re-solved after later edits. Moving an annual pin preserves its monthly assumption but clears annual-target provenance.
- Lists adjustments in the **Adjustments** panel, where each can be opened at its exact month or removed. Changes compose chronologically and remain in page memory only.
- Offers Auto, Light, and Dark themes. Auto is selected on every load and follows the operating system's color setting; a Light or Dark override lasts only until reload. No theme choice is stored. Printing always uses the light theme.
- Leads the results with a verdict headline for the current projection. Hovering over the chart highlights the matching table row. On a reserve failure the **Horizon** tile counts fully funded months, so it excludes the failure month; a month that ends with cash exactly at the floor is funded.
- Maps, in **The Waterline**, which combinations of starting principal (x) and monthly investment income (y) last the requested horizon, with every other input and adjustment as set. The heavy waterline marks exactly the horizon. Bands on either side count how far each point lasts beyond it or falls short, one year wide in yearly view (in monthly view about an eighth of the horizon, at least one month), and level off after five. Reaching the horizon exactly counts as lasting. Faint rays show annual yield. Leaders trace the scenario to the waterline along both axes, and readouts give the income needed at the scenario's principal and the principal needed at its income. Hover, or focus the map and use the arrow keys (Shift for ten steps), to read a snapped point's longevity and failure month. Click or press Enter to pin it, then **Use these values** copies it into the sidebar. With Periods at `0` the map shows plain longevity contours instead. The map is off, with nothing computed, while any adjustment sets principal or investment income, because those replace the starting values its axes describe. Contours are searched in short slices after each accepted change, using a summary projection mode that runs the same monthly model without building table rows.
- Marks year boundaries in monthly view. **Mark years** chooses **12 months** (the default: every 12 months from month 1, the same groups yearly view uses) or **Calendar** (between December and January, so the first and last calendar years can be partial). The table draws a heavier rule after each year's last month and sets the first month's date in bold; in 12-month mode that date also carries a year tag such as `Y2`. The chart draws year lines in both views, thinning to every 5th or 10th year and labelling fewer of them when space is tight. Yearly view always uses 12-month groups and hides the control. The choice resets to 12 months on reload and does not affect the projection or CSV.
- Provides keyboard-accessible **+** and **✎** edit buttons, Enter or Space to open an editable table cell, and buttons for entries in **Adjustments**. Focus returns to a useful control after an editor closes.
- Stacks the sidebar above the results below 900px. Validation and updating status appear in an overlay near the top of the sidebar. Six money inputs have formatted readouts alongside their numeric controls, and **Clear pins** is disabled when no pins exist.
- Explains the projection's assumptions and boundaries in the structured **Method & scope** appendix.
- Shows summary statistics, a trajectory chart, a detailed table, and CSV export. Table money is rounded to whole dollars for display; hover or keyboard focus reveals cents and, on editable cells, the exact model value. CSV has readable cents columns and exact JavaScript Number `*_raw` columns. Its date, `first_month`, `last_month`, `planned_last_month`, `overrides`, and `adjustments_json` fields preserve row spans and applied/unapplied start/end provenance. Readable tax and sale columns reconcile at cents (`tax_paid = income_tax_paid + sale_tax_paid`; `sold = sale_tax_paid + net_sale_proceeds`), while raw columns retain the unrounded computation.
- Treats a period count of `0` as a run until reserve failure or the 1,200-month (100-year) safety cap. Invalid inputs show a recoverable status and keep the last valid projection visible; CSV export is disabled while it is stale and revalidates before download. Unreachable adjustments remain in the Adjustments panel for correction or removal.

Projection dates are anchored to the browser's current local month when the page loads. Month 1 is the following calendar month. Adjustments exist only in page memory and disappear on reload. Closing principal changes are valuations that affect subsequent investment income without creating a sale or sale tax. Closing cash changes are separate adjustments to cash, not recurring income. Fonts are embedded for offline use, with local fallbacks for characters outside the embedded Latin subset.

In CSV exports, `tax_paid` combines recurring-income and asset-sale tax. The `overrides` column contains deterministic month and phase-qualified values with application status. The `income_tax_paid`, `sale_tax_paid`, and `net_sale_proceeds` columns provide readable tax and sale components.

The tax model is a planning simplification. It does not model cost basis, lot selection, account type, capital-gains character, deductions, or jurisdiction-specific rules.

The installed copy is served at [drawdown](http://127.0.0.1:7711/calculators/drawdown.html). Its direct-copy installer (`tools/deploy_drawdown.mjs`) and read-only drift audit are documented in [Local Deployment Synchronization](../docs/local_deployment_sync.md#calculator-page-direct-copy-deployments).

### `early_loan_termination_calculator.html`

Compares the present value of vendor financing at each possible payoff month with paying the full vendor price at time zero.

- Accepts the vendor price, down payment, term, vendor rate, personal discount rate, and first-payment timing.
- Supports APR or APY input for both rates and converts them to monthly rates.
- Produces a standard vendor amortization table and an early-payoff savings table.
- Charts each month's savings as a percentage of the savings at the end of the term.
- Exports both tables as CSV and the chart as PNG.

"Savings" means `vendor price - present value of the financing scenario`; negative values are displayed as zero. The model assumes the remaining loan balance is paid as a lump sum after the selected number of payments. Immediate timing uses an annuity-due payment, with the first payment at time zero and no interest before it. End timing pays the remaining balance one month after the selected payment, including interest accrued until that payoff. It does not include payoff penalties, transaction fees, taxes, or other financing charges. Chart.js is embedded, so chart rendering works offline.

### `lump_sum_calculator.html`

Finds the monthly internal rate of return (IRR) that makes a lump sum equivalent to a fixed monthly payment stream.

- Accepts a lump sum, periodic payment, term in months, and beginning- or end-of-month payment timing.
- Reports monthly IRR, nominal annualized IRR (`monthly IRR × 12`), and effective annual IRR.
- Builds an amortization table using the calculated rate.
- Accepts a custom monthly rate for a second comparison table.
- Exports either table as CSV.

For beginning-of-month timing, the first payment occurs at time zero and is deducted from the lump sum before Month 1. The page then models the remaining payments at the beginning of later months. The calculator does not model taxes, fees, inflation, or a variable payment stream.

### `money_sense_calculators.html`

Provides separate debt-payoff and savings-growth calculators on one page.

The debt calculator supports:

- A fixed monthly payment plus an optional extra payment.
- A payment calculated from a requested term plus an optional extra payment.
- A credit-card-style minimum payment based on a percentage of balance and a dollar floor.
- Payoff totals, a monthly amortization table, a principal/interest breakdown, and CSV export.

The savings calculator supports:

- A starting amount, annual rate, duration, and monthly contribution.
- Contributions at either the beginning or end of each month.
- Ending-balance, contribution, and interest totals; a monthly growth table; a sparkline; and CSV export.

Both calculators use `APR / 12` monthly compounding and round monthly amounts to cents. The debt loop is capped at 1,200 months. Its payment rules always increase an otherwise insufficient payment enough to cover interest plus at least one cent of principal. Actual credit-card interest commonly uses average daily balance calculations, so statement results can differ.

## Other pages

### `ai-model-timeline.html`

A curated timeline of notable AI model releases by lab, with the dataset embedded in the page. It is not a calculator and has no build step.

- **Timeline** view plots releases in dedicated or shared lanes with an overview strip; scroll over lab names to move the page, or wheel or pinch over the plot to zoom. Drag pans, and hovering or clicking a dot shows its details, who the lab is, why the release is listed (its level, field and the reason or evidence in plain words) and its source link. Hovering a lab name shows the full name and the lab description. Hollow marks represent folded releases and connect to a visible main entry. **Report** view lists the selected releases as text that can be sorted, copied or printed.
- Detail controls show Headline, Notable (the default), or Everything. Dot sizes indicate detail level; Report adds a Level column with folded relationships.
- Range presets (Month, Quarter, Year, 12 mo, All, Custom) with a previous/next period stepper, tier checkboxes (in Filters on phones), field checkboxes in Filters with All fields and No fields actions, and a lab/model filter that accepts comma-separated terms to compare labs. Press **?** for shortcuts (`T`/`R` switch views, `[`/`]` change period, Esc closes panels).
- View, range, sort, tiers, fields and filter terms are kept in the URL hash (`fields` contains selected field keys; an empty value selects none), so a view can be bookmarked; nothing is stored in browser storage.
- A "What the data says" section summarizes release-timing patterns for Headline and Notable main entries across the full dataset. Folded stages, snapshots and variants are excluded from the analysis, although access stages can appear in the chart and report. It is generated by `node scripts/timeline-analysis.cjs --write`, and a test fails if the published section differs from the current analysis.
- D3 is embedded, so the timeline works offline. Opening a source link requires network access.

The [levels file](docs/ai_model_timeline_levels.json) stores classification metadata, lab descriptions and the plain-language reasons the tooltip shows; follow the [update guide](docs/ai_model_timeline_update_guide.md) and run `node scripts/timeline-levels.cjs --write` to validate and embed it.

The `docs/ai_model_timeline_update_sources_*.json` manifests record the sources and corrections for each data update; the tests check the embedded data against them, so keep them when updating the timeline.

The [December 23 Record review](docs/ai_model_timeline_record_review_2026_12_23.json) lists all 306 decisions and the evidence for each promotion. The [roster rules](docs/ai_model_timeline_update_guide.md#roster) explain when a lab's new flagship generations qualify for Headline.

Open it directly or use the installed [AI model timeline](http://127.0.0.1:7711/calculators/ai-model-timeline.html); its Help button describes the live controls. Its direct-copy installer (`tools/deploy_ai_model_timeline.mjs`) and read-only drift audit are documented in [Local Deployment Synchronization](../docs/local_deployment_sync.md#calculator-page-direct-copy-deployments).

## Usage

1. Open the desired `.html` file in Chrome or Edge 123+, Firefox 120+, or Safari 17.5+. Older versions do not render `drawdown.html` correctly. For Pocket Gauge, use a browser with WebGL for 3D views. Start with the [first comparison](pocket-gauge/README.md#compare-two-lights).
2. Enter a scenario. Annuity Studio recalculates as you type. Use **Save** or **Update** to retain changes where storage is available. Only Chromium is tested here. Other browsers may handle local files, storage and locks differently.
3. Click **Calculate** where provided. `drawdown.html` also recalculates shortly after an input changes.
4. Use the page's export controls if you need CSV data or, for the early-loan calculator, a PNG chart.

Run the dependency-free Node regression suite with `node --test tests/*.test.js`. It covers drawdown dates, protected-reserve settlement, funded-month counting, summary-projection parity, sales and income-ledger changes, adjustments, yearly aggregation and targets, year marks, waterline bands, contour and needs searches, and axes, and CSV schema and precision, plus the AI model timeline's data records, update manifests, range/URL-state logic, label placement and published analysis. Annuity Studio checks cover periodic and dated solves, validation, rounding and exact payment boundaries. A drawdown theme-token guard checks contrast, styling without color literals, absence of browser storage, and the single-script structure. No package installation is required for that suite.

Annuity Studio browser tests exercise contract types, tax phases, targets, comparison, storage failures, multiple tabs, appearance, print, CSV and JSON transfer from a local file to both file and HTTP destinations.

The Playwright suite also covers the drawdown editor, yearly target workflow, validation and stale-export recovery, CSV download, theme modes and print styling, responsive layout, chart interaction, the waterline map (rendering, hover, pinning, keyboard probing, its inactive and no-horizon states, and phone fit), keyboard editing, and focus recovery, as well as the Chart.js-backed financing calculator, lump-sum IRR, the money-sense debt and savings modes, each calculator's default downloads, offline `file://` loading of the pages with embedded assets, and the AI model timeline (desktop and phone widths, over HTTP and `file://`) in Chromium. Pocket Gauge checks embedded fonts, offline loading and transfer from a local file to HTTP with separate storage.

### Test from a checkout

Run these commands from `Calculation tools` in zsh with Node.js, npm and Google Chrome installed. The Pocket Gauge CJS suite uses the installed Chrome channel. Playwright specs use managed Chromium and start a local server on port 4174. Leave the port free and run one browser command at a time.

```sh
npm ci
npx playwright install chromium
unset ASTRA_CAPTURES
npm run test:pocket-gauge
```

The Pocket Gauge command runs its Node tests and Chrome checks serially. Playwright discovery lists only the configured browser specs. It excludes the CJS suite and the dependency-free Node tests. The full run includes all three suites. Market Atlas has its own separate checks.

Use a fresh private output directory for each run. The example lists browser specs and runs the full suite. For discovery alone omit the last npm command. For browser specs alone replace both commands after the trap with `npm run test:browser -- --output "$out/browser"`.

```sh
(
  set -e
  unset ASTRA_CAPTURES
  out=$(mktemp -d) || exit 1
  trap 'rm -r -- "$out"' EXIT
  npx playwright test --list --output "$out/list"
  npm test -- --output "$out/full"
)
```

The lump-sum and money-sense coverage is narrower than drawdown's, so still check those pages in a browser when changing them; verify their default scenarios, representative edge cases such as zero interest, and download controls.

These tools provide planning estimates, not financial, tax, or investment advice.
