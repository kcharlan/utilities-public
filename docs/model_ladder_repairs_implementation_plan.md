# Model Ladder repairs implementation plan

Restore FrontierCode Compare selections after harness labels change, and make the published date, snapshot date, and check time clear and consistent.

## Task 1. Restore FrontierCode selections across harness label changes

- In `model_ladder/model_ladder`, have `classify_frontiercode(records)` build `family_key` from `_family_key("fc", model)`. The FrontierCode feed maps each model name to its efforts and to one harness. Keep the harness in `maker` for display and filtering. The model-and-effort row ID continues to identify the starting row and change history.
- In the page's `clean(raw)` state reader, resolve saved FrontierCode keys against that source's rows. Keep exact keys. For an unmatched key that parses as a two-string JSON array, match its second element exactly to a FrontierCode family and use that row's canonical key. Preserve unmatched keys, including when the source has no snapshot, so a returning family can resolve later. Leave other sources' identity rules in place. Deduplicate resolved keys in selection order before applying the existing eight-family limit. Both URL fragments and browser storage use this reader.
- In `model_ladder/tests/test_browser.py`, build a synthetic FrontierCode payload through `build_payload` and restore an older harness key through each state input. Assert that Compare renders its effort ladder and the new harness label, retains the starting row, writes the canonical key, and shows one chip when both key forms were saved. A truly missing family stays visible as a removable chip. Exercise a snapshot with no FrontierCode data and a later snapshot where the family returns.
- In `model_ladder/tests/test_source_fc.py`, verify identical family and row identities for invented records whose harness labels differ and verify that distinct models keep distinct keys.
- Update the Model Ladder README and record the identity lesson in `docs/lessons_learned.md`.
- Run `UV_PYTHON_DOWNLOADS=never tools/run_project_tests.py model_ladder -- -k frontiercode_family` before changing the implementation. The new cases must fail on identity or restoration. After the repair they must pass.

## Task 2. Keep freshness labels accurate while a page is open

- Move the one-minute clock from `Status` to `App` and pass the active source's computed check status into `Status`. Use that same clock for every source tab and the existing quiet-source note. The clock only changes the displayed ages and stale styles.
- In the source bar, display `Published <date> · Last checked <age> ago` when a published date is available, and the last-check label on its own otherwise. Preserve unavailable, unreadable, failed-fetch, and unknown-check states. In the status strip, display `Last checked` from `last_checked` and `Snapshot saved` from `fetched_at`. Keep the existing refresh threshold and snapshot write behavior.
- In `model_ladder/tests/test_browser.py`, use Playwright's controllable clock on a synthetic page to cross the one-hour and freshness thresholds while idle. Assert that the selected source tab and status strip advance together, the inactive source's age also advances, and publication and snapshot dates retain their own values. Update tests that check intentional wording changes, keeping the existing failure, stale, and missing-data cases. Adjust the `checkedText` tests in `model_ladder/tests/js/ladder_math.test.mjs` for the new wording.
- Run `UV_PYTHON_DOWNLOADS=never tools/run_project_tests.py model_ladder -- -k freshness_clock` before changing the implementation. The test must fail when the tab age stops updating. After the repair both locations must agree. Update the Model Ladder README and record the shared-clock lesson.
- Increment `VERSION` in the launcher from 1.2.4 to 1.2.5 and update the expected output in `tests/test_launcher.py::test_version_prints_and_creates_nothing`. The CLI and built page both read this version.
- Run the full project validation below after the two tasks. The Python runner must report zero failures and zero skips. The Node suite, vendor check, and launcher smoke commands must exit zero, and the version command must print `Model Ladder 1.2.5`.

```sh
UV_PYTHON_DOWNLOADS=never tools/run_project_tests.py model_ladder
node --test "model_ladder/tests/js/*.test.mjs"
node tools/sync_frontend_vendor.mjs --check model_ladder/model_ladder
UV_PYTHON_DOWNLOADS=never ./model_ladder/model_ladder --help
UV_PYTHON_DOWNLOADS=never ./model_ladder/model_ladder --version
git diff --check
```
