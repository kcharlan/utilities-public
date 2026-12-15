# Annuity Studio

Use [Annuity Studio](../annuity-studio.html) to compare annuity quotes in USD. From a checkout, open the HTML file in a browser. From a repository file view, download the raw HTML first, then open the saved file. Everything needed to calculate is inside it. No server, package installation or internet connection is required. **Calculation guide** opens the in-page reference.

**Keep your data private.** Saved quotes, birthdates, notes and exports can contain sensitive information in plain text. Use a trusted browser profile. Pages sharing an origin can access the same browser storage, even under different paths. Local files may also share storage. Keep backups and reports outside the checkout and away from shared folders. Follow [Move or restore scenarios](#move-or-restore-scenarios) before changing browser, profile, file location or web address.

The [local installation guide](../../docs/local_deployment_sync.md#calculator-page-direct-copy-deployments) covers the dry run, installation, audit, browser checks and page rollback. Open the [installed page](http://127.0.0.1:7711/calculators/annuity-studio.html) after installation. Page backups contain only the HTML. Use JSON backups for your scenarios.

## Try a quote

1. Start in **Calculator** with **Fixed term**. Choose **Solve for** to find annual internal rate of return (IRR), purchase price, payment amount or term. Enter the other three values. Results update as you type. Correct any validation message before saving or exporting. **Reset example** restores the starting example and can discard edits.
2. Enter the amount of **one** payment and select monthly, quarterly, semiannual or annual payments. Decimal years must produce a whole payment count. Solving for term rounds the count up and reduces the final payment if needed, within a 100-year limit.
3. Set **Purchase date** and start payments immediately or one or two payment periods later. Editing **First payment date** selects **Custom date**. Later payments use that day of the month, falling back to the last day in shorter months.
4. Inspect **Cash flow** and **Tax split**. Focus the plot and use the arrow keys to step through purchase and payments. Switch the schedule between **By payment** and **By year**. Years start on the first payment date and its anniversaries.

The annual IRR discounts actual dated receipts to purchase on a 365-day basis. After-tax IRR uses receipts after estimated tax. A unique return requires a net outflow at purchase and later positive receipts. A discount rate entered to solve another field may differ from the realized IRR. Break-even compares cumulative receipts with price at cent precision, ignoring time value. Remaining value discounts future receipts at the calculated rate. It does not tell you what the insurer would pay on surrender.

## Life contracts

For **Single life**, enter the quoted price, payment and birthdate. Move the assumed age slider to explore death on each birthday after payments start, up to 120. Death precedes payments due that day. February 29 birthdays use February 28 in shorter years. These are conditional outcomes without survival probabilities.

**Joint life** adds a second birthdate, assumed age and survivor percentage. The second age stays fixed as the primary age varies. Either survivor gets the selected share from the first due date on or after first death. Simultaneous deaths skip that phase. Living income stops at last death.

Choose at most one protection option.

- **Period certain** pays guaranteed installments in full, including to a survivor or beneficiaries if necessary.
- **Cash refund** pays the positive difference between purchase price and gross living receipts at last death.
- **Installment refund** pays that difference from the next due date on or after last death, reducing the last payment if needed.

Guarantees and installments each have a 100-year limit. All trial ages must fit. Household totals include beneficiaries. The primary birthday separates earlier receipts from those on or after that date.

Enter an optional **Desired annual return** to find the first age meeting the gross IRR goal. The comparison rounds both percentages to eight decimal places. An earlier missing return can make the answer indeterminate. A goal beyond the selected age may appear only in the longevity report. Jumping to the row or inspecting charts leaves the assumed age alone.

## Tax assumptions

Use these estimates for planning only. Confirm the contract and tax treatment independently. The calculator applies one estimated effective tax rate to taxable income throughout. It does not compute tax brackets.

- For fixed terms, basis defaults to price. Unlink it to enter a different amount, including zero for fully taxable payments. The model assumes a nonqualified U.S. fixed-period annuity. It divides basis by scheduled receipts, rounds to three decimals and caps the excluded share at 100%. Exclusions stop at remaining basis. Terms under 13 months are illustrative only.
- For life contracts, enter confirmed unrecovered investment after adjustments and specify treatment for each applicable phase. Insurer exclusions can use a percentage or an amount. All phases draw on one basis in date order. No death deduction is assumed. **Unknown** can leave tax and net results unavailable from the affected payment onward. Missing returns are omitted from plots.
- Refunds may be fully taxable, nontaxable up to remaining basis or taxed on an estimated share. An exact cash refund confirmation depends on matching refund and available basis to the cent and satisfying the exact limits. Changing treatment or leaving the rider clears it.
- **Estimate with Table V** requires level monthly single life without protection, confirmed General Rule conditions and a tax start after 1986 between purchase and first payment. Use the later of the first covered period's start and the date the payment obligation became fixed. The estimate uses annual payments times the nearest-birthday multiple, independently of assumed death age. Tied birthdays, ages outside 5–115 or investment above expected return require another method.

## Save, compare and export

Give the offer a **Scenario name**. **Quote details and notes** are optional. **Save** adds a record. **Update** replaces the linked saved record. **Duplicate** creates a named copy and leaves the draft open. In **Saved scenarios**, open, rename, duplicate or delete records. Only saved changes can survive reload.

Check at least two offers and choose **Compare**. The report uses saved values in library order. A shared primary age applies to life quotes while fixed terms run to completion. Annual income scales the initial payment by frequency. Monthly equivalent divides that by twelve. Income charts ignore purchase cost. Point or use the arrow keys, Home and End to inspect payment dates. A lead change counts after all payments on a date, with ties preserving the previous lead.

Use **Print report** for the visible report in light colors. Use CSV controls for the schedule, quote summary, longevity results or comparison. Keep JSON for restoring editable quotes.

## Move or restore scenarios

1. Open the **original** page in its original browser profile. In **Saved scenarios** choose **Export library**. Separately use **Export draft** for unsaved edits. This creates an independent one-off record, using “Unsaved offer” if unnamed. It does not update the library. Keep both files and the original page.
2. Open the destination. Back up any existing library there first. In **Saved scenarios**, choose **Import JSON** and select one backup. Review the preview before writing anything.
3. New IDs are added. Identical records are skipped. If the same ID has different contents, the existing record stays. Check the conflict to import a separate copy. Choose **Cancel** to leave the library untouched or **Merge scenarios** to apply the preview. Review the added, skipped and copied names. Repeat for draft exports.
4. **Open** each transferred offer. Check its inputs, dates and recalculated figures. If persistent storage is available, reload and reopen it to verify it survived. Retain your original files and backups.

### Storage and recovery

Appearance uses `annuityStudio.theme` separately from the library at `annuityStudio.library.v1`. **System** follows device changes. **Light** and **Dark** override it. An inaccessible preference can be session-only. JSON backups omit appearance.

The page validates the library on startup. It uses Web Locks and checks the stored version again before writing. Changes in another tab refresh clean data and clear pending previews. If edits conflict, writes pause. Export the draft, then choose **Refresh** and confirm to load current data and detach your draft as an unsaved copy. Canceling leaves writes paused.

If storage is blocked, full or unreadable, the data format is unsupported, or locking fails, watch for **Session only**. Use **Back up JSON** before leaving and export unsaved drafts separately. **Download original data**, when offered, preserves the unreadable contents for recovery. Keep them separate from new exports. If import is rejected, check that you chose an intact supported JSON backup. Try the original profile or a compatible page version. Do not clear storage while recovering data.

## Provenance

The embedded [decimal.js and MIT notice](vendor/VERSIONS.md) support precise calculations. The page identifies its life multiples as [IRS Publication 939](https://www.irs.gov/publications/p939), December 2025, Table V. Its `tableId` is `2025-12/7a1a28efec3ee7ef4a03df67006fae02ab14bed4edcc5e3c146a1a8c94f5702e`.

`verifiedTable` checks consecutive ages beginning at 5 and positive finite multiples, then verifies the SHA-256 of the UTF-8 JSON age/multiple pairs against that identifier. The regression suite checks all 111 pairs by digest. Verification failure leaves the estimate unavailable. Saved estimates require their referenced table. Preview a replacement before choosing **Update**.

## Tests

From `Calculation tools`, run `node --test tests/*.test.js` with Node alone. See [Calculation Tools usage](../README.md#usage) for browser prerequisites, private output directories, test discovery and the full run across Node, installed Chrome and Playwright Chromium.

Annuity Studio’s Chromium tests cover offline file use and JSON transfer to fresh file and local HTTP contexts. Other browsers may differ in storage, locking and local file behavior.
