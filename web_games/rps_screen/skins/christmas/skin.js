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
