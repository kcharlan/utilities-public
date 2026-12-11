# Model Ladder

Model Ladder compares model effort levels using a registry of Artificial Analysis,
AI Coding Daily and FrontierCode sources. Each source is shown on its own; scores
are never combined. One command fetches current data and builds an offline page with:

- a source bar with each source's latest check or update and any fetch failure;
  on a first visit, the first source with data is selected in source-bar order;
- an index selector for the Intelligence Index and available domain indexes;
  Coding and Agentic appear when the API supplies scores for them;
- an axis switch when a source offers more than one measure, with values and
  frontier comparisons displayed in the selected unit;
- an all-models view: every model scored in the selected index, the overall frontier, and a sortable
  table filterable by creator and by text (matching creator, family or the full
  model name, so tags are searchable); source-specific columns are sortable too,
  and Released appears when the selected source has release dates;
- a compare view for the model families you pick: an effort ladder per family
  (in fixed effort order from the highest level to the lowest; this table is not
  header-sortable, the other tables sort by header), a whole-point Pareto ladder, what one step
  up or down costs, and plain sentences stating what the numbers show;
- a status strip with the last check, snapshot date, index version, request quota
  left, and a panel listing what changed. For Artificial Analysis, it compares the
  newest snapshot with the most recent older one that differs in index version,
  added or removed models, index scores or costs. The comparison excludes time to
  first answer, so its displayed movements leave the last real change visible.

The page states facts. The same data produces the same comparisons.

## Starting point ladder

In Compare, choose a starting row to see the selected frontier from highest score
to lowest, with the steps above and below that row. A dominated starting row is
inserted and identified as off the ladder. Rows without the selected axis value
cannot be placed; the view falls back to the cheapest frontier row.

## Freshness

**Published** is the date supplied by the source. **Last checked** shows when
Model Ladder last successfully checked that source, and the relative time
updates while the page is open. **Snapshot saved** shows when Model Ladder
first saved the results on the page. If a fetch fails, the page identifies the
failure and shows the last saved snapshot. When a published date is over 30
days old, a quiet note states when the source last published results.

If the newest saved snapshot cannot be read, Model Ladder reports the problem
and uses the newest readable snapshot for freshness and page building. A source
with no readable snapshot can be fetched again under the normal refresh rules.

## Indexes and cost

The API supplies cost per task for the Intelligence Index run only. Other indexes
pair their scores with that borrowed cost; the page marks costs and frontiers accordingly.
Models without a score in the selected index remain selected with an unscored chip.
Individual unscored effort levels show `No score`, and a note lists the omitted levels.

## Time to first answer

Artificial Analysis supplies time to first answer from its speed benchmark. It is
the average wait for the first answer token, including reasoning time, across its
speed-test workloads over the past five days. It does not measure the duration of
an index task. See its [performance benchmarking methodology](https://artificialanalysis.ai/methodology/performance-benchmarking).

This is a second axis for Artificial Analysis. Cost per task remains the default.
If rounding to tenths gives less than 60 seconds, the page shows seconds with
up to one decimal. Otherwise, it rounds the original value to whole seconds
and displays minutes and seconds. An hour field appears when the rounded
duration reaches an hour.
The same time applies to every index and is never marked as borrowed. Models
without a recent measurement show no time and are left off the time frontier.
Time movements are excluded from what changed because the rolling average can
change frequently and obscure the last score or cost change.

## Setup

1. Install [uv](https://docs.astral.sh/uv/) (`brew install uv`). The launcher is
   a single uv script with no other dependencies; the first run resolves its
   interpreter.
2. Create a free Artificial Analysis API key on their site.
3. Give the tool the key in one of two ways:
   - set the environment variable `MODEL_LADDER_AA_KEY`; or
   - store the key in a 1Password Login item and put that item's name in
     `~/.model_ladder/config.json` as `op_item`. This needs the
     [1Password CLI](https://developer.1password.com/docs/cli/get-started/)
     (`op`) at `/opt/homebrew/bin/op` or `/usr/local/bin/op`, with 1Password open
     and unlocked and **Settings, Developer, Integrate with 1Password CLI**
     enabled. Optional `op_vault` selects a vault and `op_field` names the field
     (default `credential`).

The key is read at fetch time and held in memory only. It is never logged,
written to disk, placed on a command line or embedded in the page.

## Commands

```
model_ladder [refresh|build] [--source {aa,aicd,fc}] [--no-refresh] [--no-open] [--output PATH] [--version]
```

| Command | What it does |
| --- | --- |
| `model_ladder` | Fetches if the newest readable snapshot is older than `max_age_hours` (or missing), builds the page, opens it. |
| `model_ladder refresh` | Always fetches, then builds and opens. |
| `model_ladder build` | Builds from the newest readable snapshot; never fetches. |
| `--no-refresh` | Never fetch, even if the data is old. |
| `--source KEY` | Fetch only the named source; the page still includes saved snapshots from all sources. |
| `--no-open` | Do not open the page in a browser. |
| `--output PATH` | Write the page there instead of the runtime home. |
| `--version` | Print the version. |

Each slow step announces itself on stdout before it starts. Stderr carries only
problems.

If a fetch fails (no key, network error, HTTP error, quota used up) and a
snapshot exists, the command says why and builds from the snapshot; the page
shows the age of the data it actually holds. It exits non-zero only when there
is no snapshot to build from.

## Quota

The free tier allows 100 requests per fixed 24-hour window. A full fetch costs 4
requests (four pages). The command prints the requests remaining and the reset
time from the response headers after each fetch. Automatic refresh happens only
when the newest data is older than `max_age_hours` (default 12). The API serves
current data only; Model Ladder keeps its own snapshots.

## Whole points

The analysis works in whole index points: every comparison uses the index rounded
to the nearest whole point, halves rounding up, computed in integer tenths. For
example, two invented settings of "Example Model" that score 61.8 and 62.2 are both 62, so they
are not separate steps. On the Pareto ladder the cheaper of the two is on the
frontier and the other is marked as dominated, with the reason that the cheaper one
scores the same for less. The decimal is shown small and muted beside each whole
number, and a "Whole points / Decimals" switch reruns the same logic on raw
values. Costs are not rounded for arithmetic.

Rows with no cost per task (missing, `null` or 0) stay on effort ladders with the
cost blank but are left out of the Pareto and step-cost calculations.

## Names, effort levels and "Needs attention"

The data has no structured field for effort or family, so both come from the
model name, once, in Python. A name ending in one parenthesised group has its
family before the group; the group is split on commas into words. A word equal
to one of `max, xhigh, high, medium, low, minimal` (any case) is the row's effort;
the word `Non-reasoning` places the row below every effort level; other words are
kept as tags and shown beside the name.

"Needs attention" lists scored models the rule cannot place: a name with more
than one parenthesised group, a name with two effort words, or two models of the
same maker and family that share one effort level. They are never guessed or
dropped: they stay in the all-models table under their full name and are left out
of effort ladders. The fix is a visible row, or one word added to the vocabulary
in the launcher.

## Model identity

Artificial Analysis rows use the provider model ID for change reporting and saved
starting rows. If an existing model changes its slug and a new model takes the old
slug, the new model is reported as added. The existing model remains the same row.
A name-only edit leaves change reporting as it was.

Older snapshots use the slug as the key when an ID is missing. History compares
keys exactly. An API ID equal to the old slug matches the older row. A different
ID appears as a removal and addition, which can remain visible through later
unchanged snapshots. Keys must be distinct within each Artificial Analysis snapshot,
including fallback keys.

A saved starting row matches an ID in the current Compare selection, including a
legacy fallback key. If it is unavailable or lacks a value on the selected axis,
the ladder uses its usual fallback. The saved value remains available for a later
match. AI Coding Daily derives its key from the link (or model name), effort and
harness. FrontierCode uses model and effort for individual rows and the feed's
model name for a saved family. When opening a bookmark or restoring browser
state, the page matches older harness-based selections by their exact
FrontierCode model name.

## Runtime home

`~/.model_ladder/` (override with `MODEL_LADDER_HOME`), directory mode 0700,
files 0600:

- `config.json`: written on first run. Keys `op_item`, `op_vault`, `op_field`,
  `max_age_hours` (a positive number of hours, at most 87600, ten years), and
  `source_max_age_hours` (per-source ages for `aicd` and `fc`, default 24 hours).
- `snapshots/<UTC timestamp>.json.gz` (directory mode 0700): each fetch as
  delivered, newest 60 kept. A fetch identical to the newest readable snapshot adds no
  file; it only updates that snapshot's check time, which is what
  `max_age_hours` is measured from. If a timestamp is already in use, a new
  snapshot uses `<UTC timestamp>_<ordinal:06d>.json.gz` with an increasing
  ordinal.
- After a successful save or update, unreadable files skipped before the
  selected snapshot are renamed with `.unreadable` appended; if that name is
  occupied, a numbered suffix precedes `.unreadable`. These files are kept
  indefinitely outside discovery and pruning and can be deleted manually.
  Building or reading alone does not move them.
- `snapshots/<source>/`: separate private snapshot directories for other sources.
- `status.json`: the last attempt and error, if any, for each source.
- `model_ladder.html`: the built page, replaced atomically.

Nothing is written inside the repository.

## Tests

No test contacts Artificial Analysis or runs `op`. From the repository root:

```
UV_PYTHON_DOWNLOADS=never tools/run_project_tests.py model_ladder
node --test "model_ladder/tests/js/*.test.mjs"
node tools/sync_frontend_vendor.mjs --check model_ladder/model_ladder
UV_PYTHON_DOWNLOADS=never ./model_ladder/model_ladder --help
```

The first covers the unit, launcher and Chromium browser tests, all on invented
data. A real `refresh` contacts Artificial Analysis and uses the API key; run it
yourself when you want live data.

## Deploy

Commit on `main`, then:

```
node tools/deploy_copies.mjs --only model_ladder --dry-run
node tools/deploy_copies.mjs --only model_ladder
```

The installed command is `~/Library/Scripts/model_ladder`. Repository updates do
not update it; deploy again after changes.

## Sources

- [Artificial Analysis](https://artificialanalysis.ai/) supplies index scores,
  model creators, cost per task and time to first answer. A refresh follows pagination: currently a
  full fetch makes four requests.
- [AI Coding Daily](https://aicodingdaily.com/leaderboard) supplies total and
  category points, cost and time per prompt.
  **Feed request:** A refresh requests the complete leaderboard feed, including
  older models, then requests the leaderboard page for metadata.
  **Categories:** The feed defines the available categories. A configuration
  with a blank category score still appears in the total-points view and any
  category for which it has a score. A model in different harnesses is treated
  as a separate family. Some configurations have no cost. Use the time axis to
  include them.
  **Leaderboard metadata:** Published maxima from the page set the points
  scales when available. If the total maximum cannot be read, Model Ladder reuses
  maxima from the newest snapshot when its category keys match and its total
  maximum is known. Otherwise the scale is unknown. Scores remain available,
  and category bars appear only for categories with known maxima.
- [FrontierCode 2.0](https://cognition.com/frontiercode) supplies scores, harnesses,
  cost and output tokens per rollout, and flagged-run rates. A refresh makes two
  requests: the JSON feed and the page for its current version and changelog.

Fetched data stays in the runtime home and must never be committed to this
repository. Artificial Analysis data requires their permission to redistribute.
