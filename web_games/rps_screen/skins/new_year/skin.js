RPS_SKINS.register({
    id: 'new_year',
    name: 'New Year',
    // Slot order follows RULES in script.js: slot 0 beats slot 2, slot 2 beats slot 1,
    // slot 1 beats slot 0.
    pieces: [
        { name: 'Clock',     image: 'clock.png',     winText: 'Clocks win!',     verb: 'sets off' },
        { name: 'Champagne', image: 'champagne.png', winText: 'Champagne wins!', verb: 'toasts' },
        { name: 'Fireworks', image: 'fireworks.png', winText: 'Fireworks win!',  verb: 'pop' },
    ],
    field:  { light: '#4a5f8a', dark: 'radial-gradient(circle at 50% 35%, #141c3a, #070a18)' },
    accent: { light: '#9a6b00', dark: '#b07a00' },
    // Starts after the end and wraps over 1 January.
    season: { start: '12-26', end: '01-02' },
});
