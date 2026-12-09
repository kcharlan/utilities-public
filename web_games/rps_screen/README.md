# Rock Paper Scissors Simulator

A screensaver-style browser simulation where Rock, Paper, and Scissors battle
for dominance. When different types collide, the winner normally converts the
loser according to the standard rules: Rock beats Scissors, Scissors beats
Paper, and Paper beats Rock.

## Features

- **Physics:** Equal-mass elastic collisions, wall bouncing, and adjustable
  movement speed.
- **Auto-restart:** After one type takes over the field, the next round starts
  automatically. The delay is `10000 / speed` milliseconds.
- **Fair starts:** Each type receives `floor(count * 0.15)` guaranteed entries;
  remaining entries are random. Entries of each type rotate through offset
  quadrants to reduce starting clusters. At very small counts, representation
  of all three types cannot be guaranteed.
- **Controls:**
  - **Count:** Set the population from 2 to 200. A new count takes effect on
    the next manual or automatic restart.
  - **Speed:** Adjust movement speed immediately from 1 to 20.
  - **Size:** Adjust icon and collision size immediately on a logarithmic scale
    from 1 to 10.
  - **Skin** opens the picker. Hover over or focus a tile to preview the pack,
    then select it to keep it. Auto chooses by date and rechecks each round.
    The page remembers your selection.
  - **Appearance** follows the system color scheme or forces light or dark mode.
  - **Pass Thru:** Let same-type items pass through one another (enabled by
    default).
  - **Save %:** Give a loser a 0–100% chance to reverse the result and convert
    the winner.
- **Stats and feedback:**
  - Current populations and elapsed session time.
  - A cumulative round-wins leaderboard, sorted by wins and then
    alphabetically.
  - A per-item conversion counter, reset whenever that item is converted.
  - Inverted colors on an item converted by a successful saving throw.
  - A gold MVP glow at round end when one to three items share the highest
    nonzero conversion count.

## Project layout

- `index.html`: Page structure and controls.
- `script.js`: Game engine, physics, collision, balancing logic, and rendering.
- `style.css` defines the layout and appearance modes.
- `skins.js` registers packs and resolves choices and seasons.
- `skins/classic/`, `skins/thanksgiving/`, `skins/christmas/` and `skins/new_year/` contain
  pack definitions and piece pictures.
- `tests/` contains the shared harness and Node tests.

## Adding a skin

Create `skins/<id>/skin.js` and its pictures, then add a
`<script src="skins/<id>/skin.js"></script>` tag in `index.html` after
`skins.js` and before `script.js`. The folder and unique id must match. Use
lowercase letters, digits, underscores or hyphens for ids. `auto` is reserved for
the built-in calendar choice. Pack scripts register in tag order, which also
determines priority when seasons overlap.

Call `RPS_SKINS.register` with an object containing `id`, `name`, and exactly
three `pieces`. Each piece needs a nonempty `name`, a bare `image` filename,
`winText`, and a `verb` describing what it does to the piece it beats. Slot 0
beats 2, slot 2 beats 1, and slot 1 beats 0. An optional `color` supplies the
fallback disc color (default `#888`). See `skins/christmas/skin.js` for a
complete example.

Optional `field` and `accent` objects each provide `light` and `dark` CSS
values. Optional `season` has inclusive `start` and `end` dates in `MM-DD`
format. A start after the end wraps over New Year, as `skins/new_year/skin.js`
does. Without a season, Auto does not select the pack. A pack with a missing
picture is unavailable, except Classic, which falls back to a colored disc and
text for that piece.

New pictures should be 512 × 512 PNGs with transparent backgrounds, rendered
together in a consistent stylized 3D cartoon style with soft upper-left light,
no cast shadow and no text. Center each compact three-quarter subject within
about 90% of the frame width, keeping the middle visually calm for the counter.
Classic's pictures predate this specification.

## Simulation mechanics

### Round initialization

At the start of each round, the simulator builds a shuffled type pool. It adds
`floor(count * 0.15)` entries for each type, fills the remainder randomly, and
spreads each type through the four quadrants with a different starting offset.

### Round-win handicap

The handicap compares **cumulative round-win totals**, not the current
populations within a round. It is not evaluated until at least 35 rounds have
finished, and it can activate only after every type has won at least once.

The leading type becomes handicapped when its win total is greater than:

- 1.5 times the lowest win total, or
- the lowest win total plus 8,

whichever is greater:

```text
activation threshold = max(lowest wins * 1.5, lowest wins + 8)
```

While active, the handicap follows whichever type currently has the most round
wins. When that type wins a collision and already occupies at least 33% of the
current field, the loser is assigned one of the other two types instead of
joining the winner. The red `Handicap: TYPE` indicator shows the affected type.

The handicap is released when the leading win total is no greater than:

```text
release threshold = max(lowest wins * 1.2, lowest wins + 5)
```

### Session timer and restarts

The timer spans automatic round restarts. Clicking **Restart** starts a new
session by clearing the timer, round-win totals, and any active handicap, then
rebuilding the field from the current controls. Reloading the page also starts
a new session.

## Running

Open `index.html` in a browser:

```bash
open web_games/rps_screen/index.html
```

No build steps or dependencies required.

## Local webserver deployment

From the repository root on `main`, run the installer with Node.js.

```sh
node tools/deploy_rps_screen.mjs --dry-run
node tools/deploy_rps_screen.mjs
node tools/deploy_rps_screen.mjs --check
```

The installer verifies the tracked runtime against committed source and copies
it to `~/webroot/games/rps_screen/`. Use `--webroot DIR` or
`UTILITIES_WEBROOT_DIR` for a different webroot. The installed game is served at
[localhost:7711/games/rps_screen/index.html](http://localhost:7711/games/rps_screen/index.html).
Use the explicit `index.html` URL because the directory URL opens the file browser.
The static server serves the updated files on reload.

Each update preserves neighboring games and local files outside the managed
inventory, including the old root-level sprites. The installer saves the previous
managed files and their modes in a private backup under
`~/.utilities-deploy-backups/rps-screen/`. It retains the newest two copy
backups after a successful update. To restore a copy, use the exact backup
directory printed by the installer.

```sh
node tools/deploy_rps_screen.mjs --rollback BACKUP
```

## Tests

```bash
node --test 'web_games/rps_screen/tests/*.test.mjs'
node --test tools/tests/deploy_rps_screen.test.mjs tools/tests/deploy_my_bingo.test.mjs
```
