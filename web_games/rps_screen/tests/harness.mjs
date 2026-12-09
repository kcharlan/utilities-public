import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const root = new URL('../', import.meta.url);
const html = readFileSync(new URL('index.html', root), 'utf8');

export async function createPage(options = {}) {
    const packIds = [...html.matchAll(/<script\s+src="skins\/([^/]+)\/skin\.js"\s*><\/script>/g)]
        .map(match => match[1]).filter(id => !(options.omitPacks || []).includes(id));
    const consoleErrors = [], consoleLogs = [], drawCalls = [];
    const elements = new Map();
    const listeners = new WeakMap();
    const addListener = function (type, fn) {
        if (!listeners.has(this)) listeners.set(this, new Map());
        const byType = listeners.get(this);
        if (!byType.has(type)) byType.set(type, []);
        byType.get(type).push(fn);
    };
    const fire = (target, type, props = {}) => {
        const event = { type, target, bubbles: true, defaultPrevented: false,
            preventDefault() { this.defaultPrevented = true; },
            stopPropagation() { this.cancelBubble = true; }, ...props };
        const path = [target];
        if (event.bubbles) {
            for (let node = target.parentElement; node; node = node.parentElement) path.push(node);
            if (target !== window && !path.includes(document)) path.push(document);
            if (target !== window) path.push(window);
        }
        for (const node of path) {
            event.currentTarget = node;
            for (const fn of listeners.get(node)?.get(type) || []) fn.call(node, event);
            if (event.cancelBubble) break;
        }
        return event;
    };
    const drawing = new Proxy({}, {
        get(target, name) {
            if (name in target) return target[name];
            return (...args) => { drawCalls.push({ name, args }); };
        },
        set(target, name, value) { target[name] = value; drawCalls.push({ name, args: [value] }); return true; }
    });
    let document, focusVersion = 0;
    function makeElement(tag = 'div') {
        const attrs = new Map(), classes = new Set(), properties = new Map();
        const el = {
            tagName: tag.toUpperCase(), textContent: '', value: '', checked: false, hidden: false,
            children: [], parentElement: null, dataset: {}, attributes: attrs,
            style: { setProperty(name, value) { properties.set(name, String(value)); },
                removeProperty(name) { const old = properties.get(name) || ''; properties.delete(name); return old; },
                getPropertyValue(name) { return properties.get(name) || ''; } },
            classList: { add(...names) { names.forEach(name => classes.add(name)); },
                remove(...names) { names.forEach(name => classes.delete(name)); },
                contains(name) { return classes.has(name); },
                toggle(name, force) { const on = force === undefined ? !classes.has(name) : force; on ? classes.add(name) : classes.delete(name); return on; } },
            addEventListener: addListener,
            setAttribute(name, value) { attrs.set(name, String(value)); },
            getAttribute(name) { return attrs.has(name) ? attrs.get(name) : null; },
            removeAttribute(name) { attrs.delete(name); },
            appendChild(child) { if (child.parentElement?.children) child.parentElement.children = child.parentElement.children.filter(item => item !== child); child.parentElement = this; this.children.push(child); return child; },
            replaceChildren(...children) { this.children.forEach(child => { child.parentElement = null; }); this.children = []; children.forEach(child => this.appendChild(child)); },
            contains(child) { return this === child || this.children.some(item => item.contains(child)); },
            focus() {
                const previous = document.activeElement;
                if (previous === this) return;
                const version = ++focusVersion;
                document.activeElement = null;
                if (previous) {
                    fire(previous, 'blur', { bubbles: false, relatedTarget: this });
                    fire(previous, 'focusout', { relatedTarget: this });
                }
                if (focusVersion !== version) return;
                document.activeElement = this;
                fire(this, 'focus', { bubbles: false, relatedTarget: previous });
                if (focusVersion !== version) return;
                fire(this, 'focusin', { relatedTarget: previous });
            },
            getContext() { return drawing; }
        };
        return el;
    }
    document = { addEventListener: addListener, activeElement: null,
        getElementById(id) { if (!elements.has(id)) elements.set(id, makeElement()); return elements.get(id); },
        createElement: makeElement };
    document.body = makeElement('body');
    for (const match of html.matchAll(/<input\b([^>]*)>/g)) {
        const attrs = match[1], id = /\bid="([^"]+)"/.exec(attrs)?.[1];
        if (!id) continue;
        const el = document.getElementById(id);
        el.value = /\bvalue="([^"]*)"/.exec(attrs)?.[1] || '';
        el.checked = /\bchecked\b/.test(attrs);
    }
    document.getElementById('themeSelect').value = /<select\b[^>]*id="themeSelect"[^>]*>[\s\S]*?<option\b[^>]*value="([^"]*)"/.exec(html)?.[1] || '';
    const gameContainer = document.getElementById('gameContainer');
    gameContainer.clientWidth = 800; gameContainer.clientHeight = 600;
    document.getElementById('simCanvas').parentElement = gameContainer;
    for (const [parent, children] of [['skinControl', ['skinLabel', 'skinButton', 'skinTray']], ['skinTray', ['skinTiles', 'skinCaption']]]) {
        if (html.includes(`id="${parent}"`)) children.forEach(id => { if (html.includes(`id="${id}"`)) document.getElementById(parent).appendChild(document.getElementById(id)); });
    }
    let currentDate = options.date || new Date(2026, 6, 15);
    class FakeDate extends Date { constructor(...args) { super(...(args.length ? args : [currentDate.getTime()])); } static now() { return currentDate.getTime(); } }
    class FakeImage { set src(value) { this._src = value; queueMicrotask(() => { const failed = (options.failImages || []).some(part => value.includes(part)); (failed ? this.onerror : this.onload)?.call(this, { target: this }); }); } get src() { return this._src; } }
    const media = [];
    let dark = options.dark || false;
    const matchMedia = query => { const item = { media: query, matches: dark, addEventListener: addListener }; media.push(item); return item; };
    const storage = new Map();
    if (options.stored !== undefined) storage.set('rps_screen.skin', options.stored);
    const localStorage = {};
    for (const [name, fn] of Object.entries({ getItem: key => storage.has(key) ? storage.get(key) : null, setItem: (key, value) => storage.set(String(key), String(value)), removeItem: key => storage.delete(key), clear: () => storage.clear(), key: index => [...storage.keys()][index] ?? null })) {
        localStorage[name] = (...args) => { if (options.storageThrows) throw new Error('Storage unavailable'); return fn(...args); };
    }
    Object.defineProperty(localStorage, 'length', { get() { if (options.storageThrows) throw new Error('Storage unavailable'); return storage.size; } });
    const window = { addEventListener: addListener, devicePixelRatio: 1, matchMedia, localStorage };
    const resizeObservers = [];
    class ResizeObserver {
        constructor(callback) { this.callback = callback; this.targets = []; resizeObservers.push(this); }
        observe(target) { this.targets.push(target); }
    }
    const noop = () => {};
    const context = vm.createContext({ document, window, Image: FakeImage, Date: FakeDate, ResizeObserver, matchMedia, localStorage,
        console: { error: (...args) => consoleErrors.push(args.map(String).join(' ')), log: (...args) => consoleLogs.push(args.map(String).join(' ')) },
        requestAnimationFrame: noop, cancelAnimationFrame: noop, setTimeout: noop, clearTimeout: noop });
    const run = code => vm.runInContext(code, context);
    const load = file => vm.runInContext(readFileSync(new URL(file, root), 'utf8'), context, { filename: file });
    load('skins.js');
    packIds.forEach(id => load(`skins/${id}/skin.js`));
    for (const pack of options.extraPacks || []) { context.extraPack = pack; run('RPS_SKINS.register(extraPack)'); }
    if (options.scripts !== 'registry') load('script.js');
    const ready = run("typeof ready === 'undefined' ? Promise.resolve() : ready");
    return { context, run, ready, element: id => document.getElementById(id), window, consoleErrors, consoleLogs, storage, drawCalls,
        setDark(value) { dark = value; media.forEach(item => { item.matches = value; fire(item, 'change', { matches: value, media: item.media, bubbles: false }); }); },
        setDate(value) { currentDate = value; },
        resizeGame(width, height) {
            gameContainer.clientWidth = width; gameContainer.clientHeight = height;
            resizeObservers.forEach(observer => {
                if (observer.targets.includes(gameContainer)) observer.callback([{ target: gameContainer }]);
            });
        }, fire, packIds };
}
