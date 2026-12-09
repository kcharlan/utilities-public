import assert from 'node:assert/strict';
import test from 'node:test';
import { createPage } from './harness.mjs';

const pack = (id, season) => ({ id, name: 'Made Up', pieces: [
    { name: 'Sled', image: 'sled.png', winText: 'Sleds win!', verb: 'carries' },
    { name: 'Red Nose Deer', image: 'deer.png', winText: 'Deer win!', verb: 'greets' },
    { name: 'Candy Canes', image: 'canes.png', winText: 'Canes win!', verb: 'lure' }
], ...(season ? { season } : {}) });
const day = (month, date, year = 2026) => new Date(year, month - 1, date);
const pageWith = (...extraPacks) => createPage({ scripts: 'registry', extraPacks });
const auto = (page, date, ids) => { page.context.dateArg = date; page.context.idsArg = ids; return page.run('RPS_SKINS.resolveAuto(dateArg, idsArg)'); };

test('registers every pack listed in index.html', async () => {
    const page = await pageWith();
    assert.deepEqual(Array.from(page.run('RPS_SKINS.list().map(pack => pack.id)')), page.packIds);
    assert.equal(page.packIds[0], 'classic');
});

test('rejects invalid packs with a diagnostic and without registration', async () => {
    const page = await pageWith();
    const cases = [
        { ...pack('x'), id: undefined }, { ...pack('x'), id: 'Bad id' }, pack('classic'),
        { ...pack('x'), name: '' }, { ...pack('x'), pieces: [] },
        ...['name', 'image', 'winText', 'verb'].map(key => { const p = pack('x'); p.pieces[0][key] = ''; return p; }),
        ...['../sprite.png', '/file.png', 'sprite space.png'].map(image => { const p = pack('x'); p.pieces[0].image = image; return p; }),
        { ...pack('x'), field: { light: 'white' } }, { ...pack('x'), accent: { light: 'red', dark: 3 } },
        ...[{ start: '2-01', end: '03-01' }, { start: '02-30', end: '03-01' }, { start: '01-01', end: '13-01' }].map(season => ({ ...pack('x'), season }))
    ];
    for (const definition of cases) {
        const before = page.run('RPS_SKINS.list().length'), errors = page.consoleErrors.length;
        page.context.definition = definition;
        assert.equal(page.run('RPS_SKINS.register(definition)'), false);
        assert.equal(page.run('RPS_SKINS.list().length'), before);
        assert.equal(page.consoleErrors.length, errors + 1);
        if (typeof definition.id === 'string' && definition.id) assert.ok(page.consoleErrors.at(-1).includes(definition.id));
    }
});

test('color is optional', async () => {
    const page = await pageWith(pack('plain'));
    assert.equal(page.run("RPS_SKINS.get('plain').pieces[0].color"), '#888');
});

test('rejects non-string season endpoints without throwing', async () => {
    const page = await pageWith();
    for (const endpoint of [['03-10'], Symbol('date')]) {
        for (const field of ['start', 'end']) {
            const season = { start: '03-10', end: '03-20', [field]: endpoint };
            page.context.definition = pack('invalid-season', season);
            const errors = page.consoleErrors.length;
            assert.equal(page.run('RPS_SKINS.register(definition)'), false);
            assert.equal(page.run("RPS_SKINS.get('invalid-season')"), undefined);
            assert.match(page.consoleErrors[errors], /invalid-season/);
        }
    }
});

test('rejects dot-only image names', async () => {
    const page = await pageWith();
    for (const image of ['.', '..']) {
        const definition = pack('invalid-image');
        definition.pieces[0].image = image;
        page.context.definition = definition;
        const errors = page.consoleErrors.length;
        assert.equal(page.run('RPS_SKINS.register(definition)'), false);
        assert.equal(page.run("RPS_SKINS.get('invalid-image')"), undefined);
        assert.match(page.consoleErrors[errors], /invalid-image/);
    }
});

test('reserves auto for the built-in choice', async () => {
    const page = await pageWith();
    page.context.definition = pack('auto');
    const errors = page.consoleErrors.length;
    assert.equal(page.run('RPS_SKINS.register(definition)'), false);
    assert.equal(page.run("RPS_SKINS.get('auto')"), undefined);
    assert.match(page.consoleErrors[errors], /auto/);
});

test('focus redirected during focusout is not overwritten or repeated', async () => {
    const page = await pageWith();
    const result = page.run(`(() => {
        const tile = document.createElement('button');
        const outside = document.createElement('button');
        const skinButton = document.createElement('button');
        let departures = 0;
        tile.focus();
        tile.addEventListener('focusout', () => { departures++; skinButton.focus(); });
        outside.focus();
        return { departures, redirected: document.activeElement === skinButton };
    })()`);
    assert.equal(result.departures, 1);
    assert.equal(result.redirected, true);
});

test('auto follows inclusive season boundaries and skips unavailable packs', async () => {
    const page = await pageWith(pack('spring', { start: '03-10', end: '03-20' }));
    for (const [date, expected] of [[9, 'classic'], [10, 'spring'], [20, 'spring'], [21, 'classic']]) assert.equal(auto(page, day(3, date), ['classic', 'spring']), expected);
    assert.equal(auto(page, day(3, 15), ['classic']), 'classic');
});

test('a pack with no season is never picked by Auto', async () => {
    const page = await pageWith(pack('plain'));
    for (let month = 1; month <= 12; month++) assert.equal(auto(page, day(month, 1), ['classic', 'plain']), 'classic');
});

test('season wraps over New Year', async () => {
    const page = await pageWith(pack('winter', { start: '12-26', end: '01-02' }));
    for (const [month, date, expected] of [[12, 25, 'classic'], [12, 26, 'winter'], [12, 31, 'winter'], [1, 1, 'winter'], [1, 2, 'winter'], [1, 3, 'classic']]) assert.equal(auto(page, day(month, date), ['classic', 'winter']), expected);
});

test('one-day and leap-day seasons', async () => {
    const page = await pageWith(pack('leap', { start: '02-29', end: '02-29' }), pack('wide', { start: '02-01', end: '03-01' }));
    for (const [month, date, expected] of [[2, 28, 'classic'], [2, 29, 'leap'], [3, 1, 'classic']]) assert.equal(auto(page, day(month, date, 2028), ['classic', 'leap']), expected);
    assert.equal(auto(page, day(2, 29, 2028), ['classic', 'wide']), 'wide');
});

test('overlapping seasons pick the first registered', async () => {
    const page = await pageWith(pack('first', { start: '03-01', end: '03-31' }), pack('second', { start: '03-01', end: '03-31' }));
    assert.equal(auto(page, day(3, 15), ['classic', 'second', 'first']), 'first');
});

test('resolveChoice uses Auto for invalid or unavailable choices', async () => {
    const page = await pageWith(pack('spring', { start: '03-01', end: '03-31' }), pack('unavailable'));
    page.context.dateArg = day(3, 15); page.context.idsArg = ['classic', 'spring'];
    for (const choice of ['auto', '', undefined, 'unknown', 'constructor', '__proto__', 'unavailable']) {
        page.context.choice = choice;
        assert.equal(page.run('RPS_SKINS.resolveChoice(choice, dateArg, idsArg)'), 'spring');
    }
    page.context.choice = 'classic';
    assert.equal(page.run('RPS_SKINS.resolveChoice(choice, dateArg, idsArg)'), 'classic');
});

test('verb sentence and image path use pack data', async () => {
    const page = await pageWith(pack('plain'));
    assert.equal(page.run("RPS_SKINS.verbSentence(RPS_SKINS.get('plain'), 2)"), 'Candy canes lure red nose deer.');
    assert.equal(page.run("RPS_SKINS.imagePath(RPS_SKINS.get('christmas'), 0)"), 'skins/christmas/sleigh.png');
});

const loaded = async options => { const page = await createPage(options); await page.ready; return page; };
const entryNames = (page, ids) => ids.map(id => page.element(id).children[0]?.alt);

test('classic by default', async () => {
    const p = await loaded();
    assert.equal(p.run('activeSkin.id'), 'classic');
    assert.deepEqual(entryNames(p, ['rockCount', 'paperCount', 'scissorsCount']), ['Rock', 'Paper', 'Scissors']);
});
test('stored choice is read at start-up', async () => {
    const p = await loaded({ stored: 'christmas' }); assert.equal(p.run('activeSkin.id'), 'christmas');
});
test('auto picks each seasonal pack in its season', async () => {
    // Thanksgiving runs through November, Christmas follows it, and the New Year season
    // starts the day after Christmas ends and wraps over 1 January.
    for (const [month, date, expected] of [[10, 31, 'classic'], [11, 1, 'thanksgiving'], [11, 30, 'thanksgiving'],
        [12, 1, 'christmas'], [12, 10, 'christmas'], [12, 25, 'christmas'],
        [12, 26, 'new_year'], [12, 31, 'new_year'], [1, 1, 'new_year'], [1, 2, 'new_year'], [1, 3, 'classic']]) {
        const p = await loaded({ date: day(month, date) }); assert.equal(p.run('activeSkin.id'), expected, `${month}-${date}`);
    }
});
test('new year pack names its pieces in beat order', async () => {
    const p = await loaded({ stored: 'new_year' });
    assert.deepEqual(entryNames(p, ['rockCount', 'paperCount', 'scissorsCount']), ['Clock', 'Champagne', 'Fireworks']);
    assert.deepEqual([0, 1, 2].map(slot => p.run(`RPS_SKINS.verbSentence(activeSkin, ${slot})`)),
        ['Clock sets off fireworks.', 'Champagne toasts clock.', 'Fireworks pop champagne.']);
    for (const slot of [0, 1, 2]) assert.match(p.run(`RPS_SKINS.imagePath(activeSkin, ${slot})`), /^skins\/new_year\/[a-z]+\.png$/);
});
test('thanksgiving pack names its pieces in beat order', async () => {
    const p = await loaded({ stored: 'thanksgiving' });
    assert.deepEqual(entryNames(p, ['rockCount', 'paperCount', 'scissorsCount']), ['Pilgrim', 'Pumpkin Pie', 'Turkey']);
    assert.deepEqual([0, 1, 2].map(slot => p.run(`RPS_SKINS.verbSentence(activeSkin, ${slot})`)),
        ['Pilgrim chases turkey.', 'Pumpkin pie stuffs pilgrim.', 'Turkey snatches pumpkin pie.']);
    for (const slot of [0, 1, 2]) assert.match(p.run(`RPS_SKINS.imagePath(activeSkin, ${slot})`), /^skins\/thanksgiving\/[a-z_]+\.png$/);
});
test('throwing storage does not stop the page', async () => {
    const p = await loaded({ storageThrows: true }); assert.equal(p.run('activeSkin.id'), 'classic');
    p.run("setSkinChoice('christmas')"); assert.equal(p.run('activeSkin.id'), 'christmas');
});
test('applySkin swaps text and keeps game state', async () => {
    const p = await loaded();
    p.run('winCounts[0] = 4; winCounts[1] = 4; winCounts[2] = 4; BALANCING.active = true; BALANCING.handicapType = 0');
    const before = p.run('JSON.stringify([items.length, CONFIG.startTime, winCounts, BALANCING.active, BALANCING.handicapType])');
    p.run("applySkin('christmas')");
    assert.equal(p.run('items.length'), Number(p.element('countInput').value));
    assert.equal(p.run('JSON.stringify([items.length, CONFIG.startTime, winCounts, BALANCING.active, BALANCING.handicapType])'), before);
    for (const [id, name] of [['rock', 'Sleigh'], ['paper', 'Reindeer'], ['scissors', 'Candy Canes']]) {
        for (const suffix of ['Count', 'Wins']) { const el = p.element(id + suffix); assert.equal(el.children[0].alt, name); assert.equal(el.title, name); }
    }
    assert.equal(p.element('handicapIndicator').textContent, 'Handicap: Sleigh');
    assert.deepEqual(p.element('winsList').children.map(el => el.title), ['Candy Canes', 'Reindeer', 'Sleigh']);
});
test('balancing console message uses the piece name', async () => {
    const p = await loaded(); p.run("applySkin('christmas'); winCounts[0] = 25; winCounts[1] = 6; winCounts[2] = 6; analyzeBalance()");
    assert.ok(p.consoleLogs.some(line => line.includes('Capping Sleigh')));
});
test('banner uses winText', async () => {
    const p = await loaded(); p.run("applySkin('christmas'); items.forEach(i => i.type = 2); updateStats(); applySkin('classic')");
    assert.ok(p.drawCalls.some(call => call.name === 'fillText' && call.args[0] === 'Candy canes win!'));
    assert.ok(p.drawCalls.some(call => call.name === 'fillText' && call.args[0] === 'Scissors win!'));
});
test('field and accent follow appearance', async () => {
    const p = await loaded(); p.run("applySkin('christmas')");
    const field = () => p.element('gameContainer').style.getPropertyValue('--field-bg');
    const accent = () => p.run("document.body.style.getPropertyValue('--accent-color')");
    assert.equal(field(), '#6f9a86'); assert.equal(accent(), '#b3202a');
    p.setDark(true); assert.equal(field(), 'radial-gradient(circle at 50% 35%, #10291f, #07130f)'); assert.equal(accent(), '#d9434c');
    p.element('themeSelect').value = 'light'; p.fire(p.element('themeSelect'), 'change');
    assert.equal(field(), '#6f9a86'); assert.equal(accent(), '#b3202a');
    p.run("applySkin('classic')"); assert.equal(field(), ''); assert.equal(accent(), '');
});
test('field without accent', async () => {
    const p = await loaded({ extraPacks: [{ ...pack('fieldonly'), field: { light: 'white', dark: 'black' } }] });
    p.run("applySkin('fieldonly')"); assert.equal(p.element('gameContainer').style.getPropertyValue('--field-bg'), 'white');
    assert.equal(p.run("document.body.style.getPropertyValue('--accent-color')"), '');
});
test('failed picture hides the pack without rewriting storage', async () => {
    for (const stored of [undefined, 'christmas']) {
        const p = await loaded({ failImages: ['reindeer'], date: day(12, 10), stored });
        assert.equal(p.run("availableIds.includes('christmas')"), false); assert.equal(p.run('activeSkin.id'), 'classic');
        assert.ok(p.consoleErrors.some(line => line.includes('christmas') && line.includes('reindeer.png')));
        if (stored) assert.equal(p.storage.get('rps_screen.skin'), stored);
    }
});
test('classic survives a failed picture', async () => {
    const p = await loaded({ failImages: ['paper'] });
    assert.equal(p.run('items.length'), Number(p.element('countInput').value));
    p.drawCalls.length = 0; p.run('items[0].type = 1; items[0].draw()');
    assert.ok(p.drawCalls.some(c => c.name === 'arc')); assert.ok(p.drawCalls.some(c => c.name === 'fillStyle' && c.args[0] === '#eee'));
    assert.equal(p.element('paperCount').children[0].textContent, 'Paper: ');
    assert.equal(p.element('rockCount').children[0].alt, 'Rock');
    assert.ok(p.consoleErrors.some(line => line.includes('paper.png')));
});
test('missing classic stops the page', async () => {
    const p = await loaded({ omitPacks: ['classic'] });
    assert.ok(p.consoleErrors.some(line => line.includes('classic'))); assert.equal(p.run('items.length'), 0); assert.equal(p.drawCalls.length, 0);
});
test('auto re-resolves at round start unless held', async () => {
    for (const held of [false, true]) {
        const p = await loaded({ date: day(10, 31) }); assert.equal(p.run('activeSkin.id'), 'classic');
        p.setDate(day(11, 1)); p.run(`autoHold = ${held}; startSimulation(false)`);
        assert.equal(p.run('activeSkin.id'), held ? 'classic' : 'thanksgiving');
    }
});
test('image smoothing is set on every resize', async () => {
    const p = await loaded(); p.drawCalls.length = 0; p.fire(p.window, 'resize');
    assert.ok(p.drawCalls.some(c => c.name === 'imageSmoothingQuality' && c.args[0] === 'high'));
});

test('restart stays inert when classic is missing', async () => {
    const p = await loaded({ omitPacks: ['classic'] });
    assert.doesNotThrow(() => p.fire(p.element('restartBtn'), 'click'));
    assert.equal(p.run('isRunning'), false);
    assert.equal(p.run('items.length'), 0);
    assert.equal(p.run('CONFIG.startTime'), 0);
    assert.equal(p.drawCalls.length, 0);
});

test('changing skin with a single remaining type does not finish the round', async () => {
    const p = await loaded();
    p.run('items.forEach(item => item.type = 0)');
    const wins = p.run('JSON.stringify(winCounts)');
    p.run("applySkin('christmas')");
    assert.equal(p.run('isRunning'), true);
    assert.equal(p.run('JSON.stringify(winCounts)'), wins);
    assert.equal(Number(p.element('rockCount').children[1].textContent), p.run('items.length'));
});

test('resize stays inert when classic is missing', async () => {
    const p = await loaded({ omitPacks: ['classic'] });
    p.fire(p.window, 'resize');
    assert.equal(p.drawCalls.length, 0);
});

test('container resize updates canvas dimensions during a running round without redundant resets', async () => {
    const p = await loaded();
    p.run("setSkinChoice('christmas')");
    p.drawCalls.length = 0; p.resizeGame(691, 615);
    assert.equal(p.run('width'), 691); assert.equal(p.run('height'), 615);
    assert.equal(p.element('simCanvas').width, 691); assert.equal(p.element('simCanvas').height, 615);
    assert.ok(p.drawCalls.some(call => call.name === 'scale'));
    p.drawCalls.length = 0; p.resizeGame(691, 615);
    assert.equal(p.drawCalls.length, 0);
});

test('container resize redraws a frozen winner without awarding another win', async () => {
    const p = await loaded(); p.run('items.forEach(item => item.type = 0); updateStats()');
    const wins = p.run('JSON.stringify(winCounts)'); p.drawCalls.length = 0;
    p.resizeGame(691, 615);
    assert.equal(p.run('height'), 615); assert.equal(p.element('simCanvas').height, 615);
    assert.ok(p.drawCalls.some(call => call.name === 'fillText' && call.args[0] === 'Rock wins!' && call.args[2] === 307.5));
    assert.equal(p.run('JSON.stringify(winCounts)'), wins); assert.equal(p.run('isRunning'), false);
});

test('container resize stays inert without a classic pack', async () => {
    const p = await loaded({ omitPacks: ['classic'] }); p.resizeGame(691, 615);
    assert.equal(p.drawCalls.length, 0); assert.equal(p.element('simCanvas').width, undefined);
});

const openPicker = p => p.fire(p.element('skinButton'), 'click');
const tiles = p => p.element('skinTiles').children;
const tile = (p, id) => tiles(p).find(el => el.dataset.skin === id);
const label = el => el.children.at(-1)?.textContent;
const key = (p, value) => p.fire(p.element('skinTray'), 'keydown', { key: value });

test('skin button reflects fixed and automatic choices', async () => {
    for (const [options, expected] of [[{ stored: 'classic' }, 'Classic'], [{}, 'Auto: Classic'], [{ date: day(12, 10) }, 'Auto: Christmas'], [{ date: day(12, 31) }, 'Auto: New Year'], [{ date: day(11, 26) }, 'Auto: Thanksgiving']]) {
        const p = await loaded(options);
        assert.equal(label(p.element('skinButton')), expected);
    }
});

test('picker lists available skins with beat-order pictures and labels', async () => {
    for (const [options, expected] of [[{ date: day(12, 10) }, ['auto', 'classic', 'thanksgiving', 'christmas', 'new_year']], [{ failImages: ['sleigh'] }, ['auto', 'classic', 'thanksgiving', 'new_year']], [{ failImages: ['sleigh', 'clock', 'turkey'] }, ['auto', 'classic']]]) {
        const p = await loaded(options); openPicker(p);
        assert.deepEqual(tiles(p).map(t => t.dataset.skin), expected);
        assert.deepEqual(tiles(p).map(label), expected.map(id => ({ auto: 'Auto, by date', classic: 'Classic', christmas: 'Christmas', new_year: 'New Year', thanksgiving: 'Thanksgiving' })[id]));
        if (tile(p, 'christmas')) {
            const sources = t => t.children[0].children.filter(el => el.tagName === 'IMG').map(el => el.src);
            assert.deepEqual(sources(tile(p, 'auto')), ['skins/christmas/sleigh.png', 'skins/christmas/candy_canes.png', 'skins/christmas/reindeer.png']);
            assert.deepEqual(sources(tile(p, 'christmas')), sources(tile(p, 'auto')));
        }
    }
});

test('focus and hover preview with caption without saving', async () => {
    for (const event of ['focus', 'mouseenter']) {
        const p = await loaded(); openPicker(p); const christmas = tile(p, 'christmas');
        p.fire(christmas, event); assert.equal(p.run('activeSkin.id'), 'christmas');
        assert.equal(p.element('skinCaption').textContent, 'Sleigh hauls candy canes. Candy canes lure reindeer. Reindeer pulls sleigh.');
        assert.equal(p.storage.size, 0);
    }
});

test('click, Enter and Space keep a choice and return focus', async () => {
    for (const action of ['click', 'Enter', ' ']) {
        const p = await loaded(); openPicker(p); const christmas = tile(p, 'christmas'); christmas.focus();
        if (action === 'click') p.fire(christmas, 'click'); else key(p, action);
        assert.equal(p.storage.get('rps_screen.skin'), 'christmas');
        assert.equal(p.element('skinTray').hidden, true); assert.equal(p.element('skinButton').getAttribute('aria-expanded'), 'false');
        assert.equal(p.run('document.activeElement'), p.element('skinButton'));
    }
});

test('each dismissal immediately restores the preview', async () => {
    for (const action of ['Escape', 'outside', 'focusout', 'button']) {
        const p = await loaded(); openPicker(p); tile(p, 'christmas').focus();
        if (action === 'Escape') key(p, 'Escape');
        if (action === 'outside') p.fire(p.run('document'), 'click');
        if (action === 'focusout') p.fire(p.element('skinTray'), 'focusout', { relatedTarget: p.element('restartBtn') });
        if (action === 'button') p.fire(p.element('skinButton'), 'click');
        assert.equal(p.run('activeSkin.id'), 'classic'); assert.equal(p.storage.size, 0);
        assert.equal(p.element('skinTray').hidden, true); assert.equal(p.run('document.activeElement'), p.element('skinButton'));
        assert.deepEqual(p.consoleErrors, []);
    }
});

test('Tab and Shift+Tab dismiss the tray and restore the preview', async () => {
    for (const shiftKey of [false, true]) {
        const p = await loaded(); openPicker(p); tile(p, 'christmas').focus();
        const event = p.fire(p.element('skinTray'), 'keydown', { key: 'Tab', shiftKey });
        assert.equal(event.defaultPrevented, true);
        assert.equal(p.run('activeSkin.id'), 'classic'); assert.equal(p.storage.size, 0);
        assert.equal(p.element('skinTray').hidden, true);
        assert.equal(p.run('document.activeElement'), p.element('skinButton'));
    }
});

test('repeated closure is harmless', async () => {
    const p = await loaded(); openPicker(p); tile(p, 'christmas').focus();
    p.fire(p.element('skinTray'), 'focusout', { relatedTarget: p.element('restartBtn') });
    p.fire(p.run('document'), 'click');
    assert.equal(p.run('activeSkin.id'), 'classic'); assert.deepEqual(p.consoleErrors, []);
});

test('null focusout is ignored and leaving tiles restores without closing', async () => {
    const p = await loaded(); openPicker(p); p.fire(p.element('skinTray'), 'focusout', { relatedTarget: null });
    assert.equal(p.element('skinTray').hidden, false);
    tile(p, 'christmas').focus(); p.fire(p.element('skinTiles'), 'mouseleave');
    assert.equal(p.run('activeSkin.id'), 'classic'); assert.equal(p.element('skinCaption').textContent, ''); assert.equal(p.element('skinTray').hidden, false);
});

test('arrow keys wrap focus and checked choice resolves through Auto', async () => {
    for (const [options, checked] of [[{ stored: 'christmas' }, 'christmas'], [{}, 'auto'], [{ stored: 'christmas', failImages: ['sleigh'] }, 'auto']]) {
        const p = await loaded(options); openPicker(p);
        assert.equal(tile(p, checked).getAttribute('aria-checked'), 'true'); assert.equal(p.run('document.activeElement'), tile(p, checked));
        const sequence = tiles(p), start = sequence.indexOf(tile(p, checked));
        for (const [arrow, offset] of [['ArrowRight', 1], ['ArrowDown', 2], ['ArrowLeft', 1], ['ArrowUp', 0]]) {
            key(p, arrow); assert.equal(p.run('document.activeElement'), sequence[(start + offset) % sequence.length]);
        }
        assert.equal(p.element('skinTray').hidden, false);
        assert.equal(p.storage.get('rps_screen.skin'), options.stored);
    }
});

test('automatic date changes wait for closing the picker', async () => {
    const p = await loaded({ date: day(10, 31) }); openPicker(p); p.setDate(day(11, 1)); p.run('startSimulation(false)');
    assert.equal(p.run('activeSkin.id'), 'classic'); key(p, 'Escape'); assert.equal(p.run('activeSkin.id'), 'thanksgiving');
});

test('closing preview redraws the end screen and restores appearance', async () => {
    const p = await loaded(); openPicker(p); tile(p, 'christmas').focus();
    p.run('items.forEach(i => i.type = 0); updateStats()'); key(p, 'Escape');
    const captions = p.drawCalls.filter(c => c.name === 'fillText').map(c => c.args[0]);
    assert.ok(captions.indexOf('Sleighs win!') >= 0); assert.ok(captions.lastIndexOf('Rock wins!') > captions.indexOf('Sleighs win!'));
    const q = await loaded({ stored: 'christmas' }); openPicker(q); tile(q, 'classic').focus(); q.setDark(true);
    assert.equal(q.element('gameContainer').style.getPropertyValue('--field-bg'), ''); key(q, 'Escape');
    assert.equal(q.element('gameContainer').style.getPropertyValue('--field-bg'), 'radial-gradient(circle at 50% 35%, #10291f, #07130f)');
});
