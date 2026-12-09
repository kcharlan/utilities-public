# RPS skin packs design

Project: `web_games/rps_screen` (static page, opened from `file://`, no build step, no dependencies).

## Intent

Let the Rock Paper Scissors simulator be re-skinned by theme, starting with Christmas, so the
same simulation runs with different pieces (crossed candy canes, a sleigh, a reindeer) and a
matching field. New themes are added by dropping in a folder, not by editing the engine.

## Goals

- A skin replaces the pieces' pictures and names in the page's toolbar, field and console
  messages, plus the field background and the button accent color. The page title, the favicon
  and the README's explanation of the classic rules do not follow the skin.
- A skin is a self-contained folder. Adding one is: add the folder, add a `<script>` line to
  `index.html`.
- A picker that shows each skin's pieces and how they beat each other, with live preview.
- An Auto choice that follows the calendar.
- The choice is remembered between visits.
- Deliver the Classic pack (today's art) and the Christmas pack (see Art).

## Non-goals

- Loading a skin from disk inside the page (the earlier option C).
- Changing rules, physics, balancing, the handicap or the saving throw.
- Sounds, falling snow or other animated decoration.
- A Thanksgiving pack. The format supports it; it is not part of this work.
- Re-drawing or resizing the Classic art.

## Anti-goals

- A build step, a manifest fetched at run time, or any external request.
- A skin that changes game balance (piece size, speed or collision shape).
- A half-drawn skin on screen: a pack with a missing picture must not be selectable.

## Constraints found in the code

- Pieces are slot numbers and the beat order is fixed: `TYPES` and `RULES`, `script.js:29-39`.
  Items store only the slot (`script.js:224`) and look the picture up on every draw
  (`script.js:258`), so a skin can change mid-round with no restart.
- Piece names are written into: the count and wins spans (`index.html:48-50`, `57-59`); the
  count text (`script.js:598-600`); the wins text and its tie-break (`script.js:665-667`,
  `679-680`); the win banner (`script.js:645-648`); the handicap label (`script.js:484-485`);
  and a console message (`script.js:462`). Fallback colors are in `Item.getColor`
  (`script.js:290-296`) and picture file names in `ASSETS` (`script.js:41-45`) and the favicon
  (`index.html:9`). Found by reading both files in full.
- `file://` rules out `fetch()` and folder listing. `<script src>` and `<img src>` work.
- Collisions are circles of radius `iconSize / 2` (`script.js:184-185`) and the conversion
  counter is drawn at the piece's center (`script.js:277-287`).
- The control labelled "Theme" already means light or dark (`index.html:32-37`).
- `rg "localStorage|sessionStorage|indexedDB|cookie" web_games/rps_screen` matches nothing.
- The existing test, `tests/restart.test.mjs`, runs `script.js` in a Node `vm` with stub
  elements.
- `rg -l rps_screen` outside the project matches `agents.md` and `docs/projects.md`; neither is
  a deployer.

## Approaches

- **A. Sprite swap.** A skin table inside `script.js` and a dropdown. Smallest change; every new
  skin edits the engine and only the pictures change.
- **B. Skin packs (chosen by Kevin).** A folder per skin that registers itself; names, win
  text, verbs, field background and accent come from the pack; visual picker; Auto by date.
- **C. B plus loading a skin from disk in the page.** Keeps private art out of the public
  repository but roughly doubles the work. It can be added to B later without rework.

## Design

### Files

```
web_games/rps_screen/
  index.html
  style.css
  skins.js                  registry and pure skin logic (new)
  script.js                 engine; reads the active skin
  skins/
    classic/skin.js  rock.png  paper.png  scissors.png     (pictures moved with git mv)
    christmas/skin.js  sleigh.png  reindeer.png  candy_canes.png
  tests/harness.mjs         shared test harness (new, see Tests)
  tests/restart.test.mjs
  tests/skins.test.mjs      (new)
```

`index.html` loads, in order: `skins.js`, a `<script src="skins/<id>/skin.js">` per pack, then
`script.js`. Those pack tags are the list of packs; nothing else lists them. The favicon's
`href` moves to the Classic rock's new path.

### Pack format

A pack's folder name is its id. Pictures are resolved as `skins/<id>/<image>`.

```js
RPS_SKINS.register({
    id: 'christmas',
    name: 'Christmas',
    // Slot order follows RULES in script.js: slot 0 beats slot 2, slot 2 beats slot 1,
    // slot 1 beats slot 0.
    pieces: [
        { name: 'Sleigh',      image: 'sleigh.png',      winText: 'Sleighs win!',     verb: 'hauls' },
        { name: 'Reindeer',    image: 'reindeer.png',    winText: 'Reindeer win!',    verb: 'pulls' },
        { name: 'Candy Canes', image: 'candy_canes.png', winText: 'Candy canes win!', verb: 'lure' },
    ],
    field:  { light: '#6f9a86', dark: 'radial-gradient(circle at 50% 35%, #10291f, #07130f)' },
    accent: { light: '#b3202a', dark: '#d9434c' },
    season: { start: '12-01', end: '12-25' },
});
```

- `verb` is what that piece does to the piece it beats. A verb sentence is the piece's name,
  its verb and the beaten piece's name, joined by spaces, lower-cased as a whole, then given a
  capital first letter and a full stop.
- `color` is an optional per-piece CSS color for the disc drawn when that piece's picture is
  unavailable (see Failure handling). The default is `#888`.
- `field`, `accent` and `season` are optional. Without `field` or `accent` the stylesheet's
  colors apply. Without `season` Auto never picks the pack.
- `season` is inclusive `MM-DD`. A start later than the end wraps over New Year.

Classic: Rock (`color` `#888`, "Rock wins!", crushes), Paper (`#eee`, "Paper wins!", covers),
Scissors (`#f00`, "Scissors win!", cut); no field, accent or season.

### `skins.js`

Exposes the global `RPS_SKINS`, with no DOM access so tests can load it alone:

- `register(def)`: validates and stores. Rejects, with a `console.error` naming the pack and
  the reason:
  - a missing or duplicate id, or an id not matching `^[a-z0-9_-]+$`;
  - a missing name;
  - anything other than exactly three pieces, each with `name`, `image`, `winText` and `verb`;
  - an `image` that is not a bare file name matching `^[A-Za-z0-9_.-]+$`;
  - a `field` or `accent` without both a `light` and a `dark` string;
  - a malformed season.
- `list()`: registered packs in registration order.
- `get(id)`.
- `resolveAuto(date, availableIds)`: the first available pack, in registration order, whose
  season contains the date; otherwise `'classic'`. Dates are compared by the browser's local
  month and day.
- `resolveChoice(saved, date, availableIds)`: `'auto'` or an unknown, unavailable or empty
  value resolves through `resolveAuto`; a known available id resolves to itself.

### Engine changes (`script.js`)

- `ASSETS` becomes a per-pack picture cache. At start-up the page loads every registered pack's
  pictures before the first round, the way `init` awaits them at `script.js:142-159`.
- A pack is **available** when all its pictures loaded. Classic is always available. If no pack
  with the id `classic` is registered, the page logs an error and does not start.
- `activeSkin` holds the pack in use. `Item.draw` takes the picture from it; `getColor` takes
  the piece's `color`.
- A function, `applySkin(id)`, sets `activeSkin`, rewrites the counts and wins labels, the
  handicap label, the field background and the accent, and updates the Skin button. It does not
  touch items, the timer, win totals or the handicap, so it is safe mid-round and on the
  end-of-round screen (where it also redraws the frozen frame and banner).
- The win banner uses the winning piece's `winText`, as written. The handicap label and the
  console message at `script.js:462` use the piece's `name`, as written. The wins tie-break
  sorts by the active skin's names. The unreachable `"DRAW"` default at `script.js:645` goes.
- Each count and each wins entry shows the piece's picture at 20 px followed by the number. The
  picture is an `<img>` whose `alt` is the piece name; the entry's `title` is the piece name. A
  piece whose picture is unavailable shows its name and a colon in place of the picture.
- The drawing context's `imageSmoothingQuality` is set to `'high'`, and set again whenever
  `resizeCanvas` resets the canvas, so striped art does not shimmer when drawn far below its
  source size.
- Pieces converted by a saving throw keep the inverted drawing at `script.js:254-256`. It is a
  marker, and pack art is not designed around it.
- Field and accent are applied as inline custom properties: `--field-bg` on `.game-container`
  (new rule `background: var(--field-bg, transparent)`) and `--accent-color` on `body`. A pack
  without one of them leaves that property unset. The light or dark value is chosen from the
  Appearance control, and from `matchMedia('(prefers-color-scheme: dark)')` when it is set to
  System, and is re-applied when either changes.

### Choice and storage

- Stored under `rps_screen.skin` in `localStorage`: `'auto'` or a pack id. First visit is Auto.
- Storage access is wrapped; if it throws, the choice lasts for the page only.
- A stored id that is unknown or unavailable is left in storage and resolved through Auto for
  that visit.
- Auto is resolved at page load and again at the start of every round, so a page left running
  changes over on the right day. While the picker is open the round-start check waits until it
  closes, so that restoring a preview cannot undo a date change. A fixed choice never changes
  by itself.

### Picker

- The existing "Theme" label becomes "Appearance". Its id and behavior stay.
- A "Skin" button sits after Size. It shows the active pack's pictures, at the toolbar picture size given in Engine
  changes, and its name;
  when Auto is the choice the name is prefixed with `Auto: `.
- The button opens a tray under the toolbar: a tile for Auto, then a tile per available pack.
  Each pack tile shows its pictures in a triangle, placed clockwise in beat order with a small
  arrow between each pair, and the pack name beneath. The Auto tile shows the pictures of the
  pack Auto resolves to today and the text "Auto, by date".
- Under the tiles, a caption gives the verb sentences of the tile under the pointer or focus.
- Pointer over or keyboard focus on a tile previews that whole skin (pictures, labels, field,
  accent) on the running field. Click, Enter or Space keeps it, saves it and closes the tray.
  Escape, a click outside, Tab out of the tray, or the Skin button again closes the tray and
  restores the pack that was active when it opened. Moving the pointer off every tile restores
  it too, with the tray still open. On touch, a tap keeps.
- The tray is a `role="menu"` of `role="menuitemradio"` buttons; the Skin button has
  `aria-haspopup="menu"` and `aria-expanded`. Arrow keys move focus between tiles. The checked
  tile is Auto when the stored choice resolves through Auto, otherwise the stored pack. Opening
  the tray focuses the checked tile; closing returns focus to the Skin button. Focus has a
  visible ring.
- The Skin button and the tiles use the toolbar's control colors (`--control-bg`,
  `--control-border`, `--text-color`) and the existing 4 px radius, not the accent. No entrance
  animation.

Illustrative layout; `▫` is a piece picture and `n` a number:

```
[Restart] Count Speed Size  Skin [▫▫▫ name ▾]  Appearance [System]   ▫ n  ▫ n  ▫ n | Time | Wins ▫ n  ▫ n  ▫ n
┌───────────────────────────────────────────────────────┐
│   Auto, by date      Classic          Christmas       │
│        ▫                ▫                 ▫           │
│      ▫   ▫            ▫   ▫             ▫   ▫         │
│ verb sentences of the tile under the pointer or focus │
└───────────────────────────────────────────────────────┘
```

The sketch leaves out Pass Thru, Save % and the handicap indicator for width; they and the
timer text are unchanged.

### Failure handling

- A pack that fails validation is not registered.
- A pack other than Classic with any picture that fails to load is not available; `skins.js`,
  Choice and storage and Picker say what that means for Auto, a stored choice and the tiles.
  The page logs a `console.error` naming the pack and each file that failed.
- Classic with a failed picture still runs. That piece is drawn as a disc of its `color` on the
  field and shown by name in the toolbar; the other pieces keep their pictures.

### Art

Classic keeps its existing pictures (see Non-goals). A new pack's pictures are made together,
in one style, to this specification:

- 512 × 512 PNG with a transparent background.
- Stylized 3D cartoon render, soft light from the upper left, no cast shadow, no text.
- The subject is centered and fills a circle about 90% of the frame's width, so it matches the
  circular collision area. Compact three-quarter views; no long side-on shapes.
- The middle of the picture stays visually calm, because the counter is drawn there.

Christmas pieces:

- `candy_canes.png`: two red and white striped candy canes crossed in an X, hooks at the top
  facing outward.
- `sleigh.png`: a red wooden sleigh with gold runners, seen from the front three-quarter, drawn
  short and tall so it fits the circle.
- `reindeer.png`: a reindeer head and shoulders, front three-quarter, antlers inside the frame,
  with a harness of bells.

The Christmas art exists: Kevin picked each piece from generated candidates, and the picks were
trimmed, padded to fill 94% of the frame and resized to this specification. They are in
`skins/christmas/` under the file names above.

### Tests

`tests/harness.mjs` replaces the stub set-up inside `tests/restart.test.mjs` and is shared by
the test files. It reads the pack script tags from `index.html` and runs `skins.js`, those
packs and `script.js` in that order. It provides at least: pictures that load or fail as a
test chooses, `matchMedia` with a settable result and change event, a `localStorage` that can
be made to throw, elements that can be created and looked up, dispatch events and hold
attributes and inline properties, a drawing context that records its calls, a `console` that
records messages, and a settable date. `tests/restart.test.mjs` changes only to use it; its
assertions stay as they are. The reason for the edit is that the page can no longer start
without `skins.js` and the packs loaded first.

`tests/skins.test.mjs`:

- `register` accepts every pack listed in `index.html` and rejects each invalid shape in the
  `register` list above.
- `resolveAuto` across a season's first and last day, the days either side, a season that wraps
  New Year, no season, an unavailable in-season pack, and overlapping seasons (the pack
  registered first is picked).
- `resolveChoice` for `'auto'`, a known id, an unknown id and an unavailable id.
- Verb sentences for a pack with multi-word piece names.
- After `applySkin` with a second pack: counts, wins, handicap label, console message and win
  banner carry that pack's text; the wins tie-break follows its names; items, win totals and
  timer are unchanged.
- `applySkin` on the end-of-round screen redraws the banner with the new pack's `winText`.
- Field and accent: set from the pack for light and for dark, switched by the Appearance
  control and by the system setting under System, and unset for a pack that declares neither.
- A pack whose picture fails to load is absent from the picker and from Auto, and a stored
  choice naming it stays in storage.
- Classic with a failed picture draws that piece as a disc and shows its name in the toolbar.
- The stored choice is read at start-up, and a throwing `localStorage` does not stop the page.
- The Skin button's text for a fixed choice and for Auto.
- Click, Enter and Space each keep, save and close.
- Preview then each way of closing without keeping (Escape, a click outside, Tab out, the Skin
  button) restores the previous pack and saves nothing; so does moving the pointer off every
  tile, with the tray still open.
- Arrow keys move focus without keeping; the checked tile for a fixed choice, for Auto and for
  a stored unavailable pack; focus on the checked tile on opening and on the Skin button on
  closing.
- The Auto tile shows the pictures of the pack Auto resolves to.
- Count and wins entries carry the piece name as the picture's `alt` and the entry's `title`.
- A failed picture in a pack other than Classic logs a `console.error` naming the pack and each
  failed file.
- With no `classic` pack registered the page logs an error and starts no round.
- Auto changes pack at a round start when the date has moved into a season, and waits for the
  tray to close when it is open.

Checked by the builder by eye, from `file://`, in light and dark: the tray's layout, the beat
arrows, the focus ring, and the Christmas field and accent.

### Documents

- `README.md`: the Skin and Appearance controls, the new layout, the test command, and an
  "Adding a skin" section with the pack format, the slot order and the art specification for
  new packs.
- `docs/projects.md`: the project's description mentions skins.

## Decisions

Each names where the fact is stated and gives the reason.

- **Packs are scripts, not JSON** (Files). `file://` cannot fetch JSON.
- **The pack list is the script tags in `index.html`** (Files, Tests). A separate list file
  would be another place to edit when adding a pack.
- **Folder name equals id** (Pack format). A pack then never needs to state its own path.
- **Christmas slot assignment** (Pack format example). Crossed canes echo the scissors, and the
  verbs then read naturally.
- **Christmas season dates** (Pack format example). They leave November free for a Thanksgiving
  pack.
- **Auto is the first-visit default and re-checks each round** (Choice and storage). The page
  is used as a screen saver and should change over unattended.
- **Per-skin field and accent only; the toolbar keeps its colors** (Engine changes, Picker).
  Controls stay legible in every skin, a pack author chooses a field and an accent rather than
  a palette, and red pictures never sit on a red button.
- **The Christmas field values** (Pack format example). The art has white and red. Among the
  greens tried for light (from pale to mid), computed WCAG contrast against white rises as
  contrast against the pack's light accent red falls; the chosen value favors white, at 3.16
  against white and 2.10 against that red. The dark gradient gives 2.32 against that red at its
  center and 2.85 at its edge. Flat-color contrast is a rough guide for shaded art. The builder
  uses the values as given; Kevin judges both fields in the running page and asks for a change
  if either looks wrong.
- **Pictures replace names in the toolbar counts** (Engine changes). Long piece names do not
  fit there.
- **Unavailable packs are hidden, not shown disabled** (Picker; `skins.js` for Auto). A tile that cannot
  be chosen is noise.
- **"Theme" is renamed "Appearance"** (Picker). It would otherwise share a meaning with Skin.
- **Classic art is moved, not resized** (Non-goals, Files). Keeps this change to skins.
- **Picture format and size for new packs** (Art). 512 px covers the largest piece (`script.js:180-185`)
  at three times pixel density, and PNG needs no extra tools.
- **No browser test suite is added** (Tests). The project has none and no dependencies.
- **Title and favicon do not follow the skin** (Goals). They identify the page, not the
  round.
- **Pack text is shown as written** (Engine changes). Packs control their own wording. Classic's
  banner and handicap text therefore change from the strings at `script.js:645-648` and
  `484-485` to the Classic definition in Pack format.
- **Verb sentence casing** (Pack format). A single rule that reads as a sentence for any name.
- **The tray is a menu, not a radio group** (Picker). In a radio group arrow keys select; here
  selecting saves and closes, so arrows must only move focus.
- **A stored choice for an unavailable pack is kept** (Choice and storage). It takes effect
  again once the pack's pictures exist.
- **`color` is optional** (Pack format). Only a pack that can run with a missing picture uses
  it, and that is Classic.
- **A missing Classic pack stops the page** (Engine changes). It is a broken checkout, not a
  state to recover from.
- **Christmas piece choices** (Art). Kevin's picks: the canes tied with a bow, the calm reindeer
  with full antlers, and the sleigh with the gift sack.

## Left to the builder

Function and variable names beyond those above, the tray's exact spacing and arrow drawing, how
the harness implements what Tests says it provides, and the wording of console messages.
