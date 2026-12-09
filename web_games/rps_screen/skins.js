const RPS_SKINS = (() => {
    const packs = new Map();
    const DAYS = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    const nonempty = value => typeof value === 'string' && value.trim().length > 0;

    function dayNumber(text) {
        if (typeof text !== 'string') return null;
        const m = /^(\d\d)-(\d\d)$/.exec(text);
        if (!m) return null;
        const month = Number(m[1]), day = Number(m[2]);
        if (month < 1 || month > 12 || day < 1 || day > DAYS[month - 1]) return null;
        return month * 100 + day;
    }

    function inSeason(season, date) {
        const d = (date.getMonth() + 1) * 100 + date.getDate();
        const s = dayNumber(season.start), e = dayNumber(season.end);
        return s <= e ? d >= s && d <= e : d >= s || d <= e;
    }

    function register(def) {
        const reject = reason => { console.error(`Invalid skin ${typeof def?.id === 'string' && def.id ? def.id : '(unknown)'}: ${reason}`); return false; };
        if (!def || typeof def.id !== 'string' || !/^[a-z0-9_-]+$/.test(def.id)) return reject('invalid id');
        // Auto is the built-in calendar choice, not a pack id.
        if (def.id === 'auto') return reject('reserved id');
        if (packs.has(def.id)) return reject('duplicate id');
        if (!nonempty(def.name)) return reject('missing name');
        if (!Array.isArray(def.pieces) || def.pieces.length !== 3) return reject('expected three pieces');
        for (const piece of def.pieces) {
            if (!piece || !['name', 'image', 'winText', 'verb'].every(key => nonempty(piece[key]))) return reject('missing piece field');
            if (piece.image === '.' || piece.image === '..' || !/^[A-Za-z0-9_.-]+$/.test(piece.image)) return reject('invalid image filename');
        }
        for (const key of ['field', 'accent']) {
            if (def[key] !== undefined && (!def[key] || typeof def[key].light !== 'string' || typeof def[key].dark !== 'string')) return reject(`invalid ${key}`);
        }
        if (def.season !== undefined && (!def.season || dayNumber(def.season.start) === null || dayNumber(def.season.end) === null)) return reject('invalid season');
        packs.set(def.id, { ...def, pieces: def.pieces.map(piece => ({ ...piece, color: piece.color ?? '#888' })) });
        return true;
    }

    function resolveAuto(date, availableIds) {
        for (const pack of packs.values()) {
            if (pack.season && availableIds.includes(pack.id) && inSeason(pack.season, date)) return pack.id;
        }
        return 'classic';
    }

    function resolveChoice(saved, date, availableIds) {
        return saved !== 'auto' && packs.has(saved) && availableIds.includes(saved) ? saved : resolveAuto(date, availableIds);
    }

    function verbSentence(pack, slot) {
        const piece = pack.pieces[slot], beaten = pack.pieces[(slot + 2) % 3];
        const text = `${piece.name} ${piece.verb} ${beaten.name}`.toLowerCase();
        return text.charAt(0).toUpperCase() + text.slice(1) + '.';
    }

    return { register, list: () => [...packs.values()], get: id => packs.get(id), resolveAuto, resolveChoice,
        verbSentence, imagePath: (pack, slot) => `skins/${pack.id}/${pack.pieces[slot].image}` };
})();
