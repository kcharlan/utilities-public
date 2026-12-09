RPS_SKINS.register({
    id: 'thanksgiving',
    name: 'Thanksgiving',
    // Slot order follows RULES in script.js: slot 0 beats slot 2, slot 2 beats slot 1,
    // slot 1 beats slot 0.
    pieces: [
        { name: 'Pilgrim',     image: 'pilgrim.png',     winText: 'Pilgrims win!',     verb: 'chases' },
        { name: 'Pumpkin Pie', image: 'pumpkin_pie.png', winText: 'Pumpkin pie wins!', verb: 'stuffs' },
        { name: 'Turkey',      image: 'turkey.png',      winText: 'Turkeys win!',      verb: 'snatches' },
    ],
    field:  { light: '#7d8c5a', dark: 'radial-gradient(circle at 50% 35%, #2e1626, #140a12)' },
    accent: { light: '#b4530a', dark: '#c2620f' },
    season: { start: '11-01', end: '11-30' },
});
