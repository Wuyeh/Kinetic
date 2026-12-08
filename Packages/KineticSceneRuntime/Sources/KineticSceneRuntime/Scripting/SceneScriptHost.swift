import Foundation

/// The JavaScript side of SceneScript. Authors' scripts run as written, in the context's own JavaScript; this host only gives
/// them what Wallpaper Engine documents (`engine`, `input`, `thisScene`, `thisLayer`, `scriptProperties`, the event hooks
/// and the `WEMath`, `WEVector` and `WEColor` modules) and turns what they set into values the renderer reads by key.
///
/// When the user's Wallpaper Engine assets are present their own `scripts/jsclasses/baseclasses.js` is evaluated first and
/// provides the vector and matrix classes; the small classes and modules here stand in only when it is missing.
enum SceneScriptHost {
    static let source = #"""
    // SCENE-SCRIPT-HOST-BEGIN
    (function (global) {
    'use strict';
    const has = (o, k) => o !== null && o !== undefined && Object.prototype.hasOwnProperty.call(o, k);
    const numberList = /^\s*[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?(?:\s+[-+]?(?:\d+\.?\d*|\.\d+)(?:e[-+]?\d+)?){1,3}\s*$/i;
    const HOOKS = ['init', 'update', 'destroy', 'resizeScreen', 'applyUserProperties', 'applyGeneralSettings',
        'cursorEnter', 'cursorLeave', 'cursorMove', 'cursorDown', 'cursorUp', 'cursorClick', 'animationEvent',
        'mediaStatusChanged', 'mediaPlaybackChanged', 'mediaPropertiesChanged', 'mediaThumbnailChanged', 'mediaTimelineChanged'];
    const TEXT_LIMIT = 16384;

    // Vectors, for when the engine's own base classes are not installed.
    function vectorClass(size) {
        const keys = ['x', 'y', 'z', 'w'].slice(0, size);
        const operand = v => typeof v === 'number' ? keys.map(() => v) : keys.map(k => v !== null && typeof v === 'object' && typeof v[k] === 'number' ? v[k] : 0);
        const V = class {
            constructor(a, b, c, d) {
                const given = [a, b, c, d];
                if (typeof a === 'string') {
                    const parts = a.trim().split(/\s+/).map(parseFloat);
                    keys.forEach((k, i) => { this[k] = Number.isFinite(parts[i]) ? parts[i] : 0; });
                } else if (a !== null && typeof a === 'object') {
                    keys.forEach(k => { this[k] = typeof a[k] === 'number' ? a[k] : 0; });
                } else if (typeof a === 'number') {
                    keys.forEach((k, i) => { this[k] = i === 0 ? a : typeof b === 'number' ? (typeof given[i] === 'number' ? given[i] : 0) : a; });
                } else {
                    keys.forEach(k => { this[k] = 0; });
                }
            }
            map(f) { const r = new V(); keys.forEach((k, i) => { r[k] = f(this[k], i); }); return r; }
            copy() { return new V(this); }
            add(v) { const o = operand(v); return this.map((a, i) => a + o[i]); }
            subtract(v) { const o = operand(v); return this.map((a, i) => a - o[i]); }
            multiply(v) { const o = operand(v); return this.map((a, i) => a * o[i]); }
            divide(v) { const o = operand(v); return this.map((a, i) => a / o[i]); }
            negate() { return this.map(a => -a); }
            abs() { return this.map(Math.abs); }
            floor() { return this.map(Math.floor); }
            ceil() { return this.map(Math.ceil); }
            round() { return this.map(Math.round); }
            min(v) { const o = operand(v); return this.map((a, i) => Math.min(a, o[i])); }
            max(v) { const o = operand(v); return this.map((a, i) => Math.max(a, o[i])); }
            mix(v, t) { const o = operand(v); return this.map((a, i) => a + (o[i] - a) * t); }
            lengthSqr() { return keys.reduce((s, k) => s + this[k] * this[k], 0); }
            length() { return Math.sqrt(this.lengthSqr()); }
            normalize() { const l = this.length(); return this.map(a => l > 0 ? a / l : 0); }
            dot(v) { const o = operand(v); return keys.reduce((s, k, i) => s + this[k] * o[i], 0); }
            distance(v) { return this.subtract(v).length(); }
            equals(v) { const o = operand(v); return keys.every((k, i) => Math.abs(this[k] - o[i]) < 0.00001); }
            toString() { return keys.map(k => this[k]).join(' '); }
        };
        return V;
    }
    if (typeof Vec2 === 'undefined') global.Vec2 = vectorClass(2);
    if (typeof Vec3 === 'undefined') {
        global.Vec3 = vectorClass(3);
        global.Vec3.prototype.cross = function (v) {
            return new Vec3(this.y * v.z - this.z * v.y, this.z * v.x - this.x * v.z, this.x * v.y - this.y * v.x);
        };
    }
    if (typeof Vec4 === 'undefined') global.Vec4 = vectorClass(4);
    if (typeof MediaPlaybackEvent === 'undefined') {
        global.MediaPlaybackEvent = class MediaPlaybackEvent {};
        Object.assign(global.MediaPlaybackEvent, { PLAYBACK_STOPPED: 0, PLAYBACK_PLAYING: 1, PLAYBACK_PAUSED: 2 });
    }
    if (typeof createScriptProperties === 'undefined') {
        global.createScriptProperties = function () {
            const values = {};
            const builder = {};
            for (const kind of ['addSlider', 'addCheckbox', 'addText', 'addCombo', 'addColor', 'addFile', 'addDirectory']) {
                builder[kind] = function (options) {
                    if (options && typeof options.name === 'string') {
                        values[options.name] = kind === 'addCombo' && options.value === undefined && Array.isArray(options.options) && options.options.length
                            ? options.options[0].value : options.value;
                    }
                    return builder;
                };
            }
            builder.finish = () => values;
            return builder;
        };
    }
    if (typeof shared === 'undefined') global.shared = {};

    function vector(list) {
        switch (list.length) {
        case 2: return new Vec2(list[0], list[1]);
        case 3: return new Vec3(list[0], list[1], list[2]);
        default: return new Vec4(list[0], list[1], list[2], list[3]);
        }
    }
    /// What a script sees of a stored value: numbers in text become a vector, everything else is copied.
    function typed(key, raw) {
        if (Array.isArray(raw) && raw.length >= 2 && raw.length <= 4 && raw.every(n => typeof n === 'number')) return vector(raw);
        if (typeof raw === 'string' && key !== 'text' && key !== 'name' && numberList.test(raw)) return vector(raw.trim().split(/\s+/).map(Number));
        if (raw !== null && typeof raw === 'object') return JSON.parse(JSON.stringify(raw));
        return raw;
    }
    /// What the renderer gets of a value a script set: numbers, flags, text and vectors; anything else is not a value.
    function plain(v) {
        if (typeof v === 'number') return Number.isFinite(v) ? v : undefined;
        if (typeof v === 'boolean') return v;
        if (typeof v === 'string') return v.length > TEXT_LIMIT ? v.slice(0, TEXT_LIMIT) : v;
        if (v !== null && typeof v === 'object') {
            if (typeof v.x === 'number' && typeof v.y === 'number') {
                const out = [v.x, v.y];
                if (typeof v.z === 'number') { out.push(v.z); if (typeof v.w === 'number') out.push(v.w); }
                return out.every(Number.isFinite) ? out : undefined;
            }
            if (Array.isArray(v) && v.length >= 1 && v.length <= 16 && v.every(n => typeof n === 'number' && Number.isFinite(n))) return v.slice();
        }
        return undefined;
    }
    /// A layer a script describes, in the scene file's own form.
    function config(v, depth) {
        if (depth > 8) return undefined;
        if (typeof v === 'string' || typeof v === 'boolean') return v;
        if (typeof v === 'number') return Number.isFinite(v) ? v : undefined;
        if (v === null || typeof v !== 'object') return undefined;
        if (typeof v.x === 'number' && typeof v.y === 'number' && !Array.isArray(v)) {
            return [v.x, v.y, v.z, v.w].filter(n => typeof n === 'number').join(' ');
        }
        if (Array.isArray(v)) return v.slice(0, 256).map(x => config(x, depth + 1)).filter(x => x !== undefined);
        const out = {};
        for (const k of Object.keys(v).slice(0, 256)) { const x = config(v[k], depth + 1); if (x !== undefined) out[k] = x; }
        return out;
    }

    // Modules, for when the engine's own copies are not installed.
    const MODULES = {
        wemath: {
            deg2rad: Math.PI / 180,
            rad2deg: 180 / Math.PI,
            smoothStep(min, max, v) { const t = Math.max(0, Math.min(1, (v - min) / (max - min))); return t * t * (3 - 2 * t); },
            mix(a, b, t) { return a + (b - a) * t; },
            clamp(v, min, max) { return Math.max(min, Math.min(max, v)); }
        },
        wevector: {
            angleVector2(angle) { const r = angle * Math.PI / 180; return new Vec2(Math.cos(r), Math.sin(r)); },
            vectorAngle2(v) { return Math.atan2(v.y, v.x) * 180 / Math.PI; }
        },
        wecolor: {
            rgb2hsv(c) {
                const max = Math.max(c.x, c.y, c.z), min = Math.min(c.x, c.y, c.z), d = max - min;
                let h = 0;
                if (d > 0) {
                    if (max === c.x) h = ((c.y - c.z) / d) % 6;
                    else if (max === c.y) h = (c.z - c.x) / d + 2;
                    else h = (c.x - c.y) / d + 4;
                    h /= 6; if (h < 0) h += 1;
                }
                return new Vec3(h, max > 0 ? d / max : 0, max);
            },
            hsv2rgb(c) {
                const h = ((c.x % 1) + 1) % 1 * 6, s = c.y, v = c.z, i = Math.floor(h), f = h - i;
                const p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f));
                const rows = [[v, t, p], [q, v, p], [p, v, t], [p, q, v], [t, p, v], [v, p, q]][i % 6];
                return new Vec3(rows[0], rows[1], rows[2]);
            },
            normalizeColor(c) { return new Vec3(c.x / 255, c.y / 255, c.z / 255); },
            expandColor(c) { return new Vec3(c.x * 255, c.y * 255, c.z * 255); }
        }
    };

    /// An author's file becomes a function that runs it and hands back what it exports.
    function translate(source) {
        const exported = [];
        let defaulted = false;
        const bind = (what, name) => {
            const from = '__import(' + JSON.stringify(name) + ')';
            let out = '';
            let rest = what.trim();
            const all = /\*\s+as\s+([A-Za-z_$][\w$]*)/.exec(rest);
            if (all) { out += 'const ' + all[1] + ' = ' + from + ';'; rest = rest.replace(all[0], ''); }
            const list = /\{([^}]*)\}/.exec(rest);
            if (list) {
                const names = list[1].split(',').map(s => s.trim()).filter(Boolean).map(s => s.replace(/\s+as\s+/, ': '));
                out += 'const {' + names.join(', ') + '} = ' + from + ';'; rest = rest.replace(list[0], '');
            }
            const lone = /^\s*([A-Za-z_$][\w$]*)/.exec(rest);
            if (lone) out += 'const ' + lone[1] + ' = ' + from + '.default;';
            return out;
        };
        let body = String(source).replace(/^﻿/, '');
        body = body.replace(/(?<![\w$.])import\s+([\w$*{}\s,]+?)\s+from\s*(['"])([^'"\n]+)\2[ \t]*;?/g,
            (m, what, q, name) => bind(what, name));
        body = body.replace(/(?<![\w$.])import\s*(['"])([^'"\n]+)\1[ \t]*;?/g,
            (m, q, name) => '__import(' + JSON.stringify(name) + ');');
        body = body.replace(/(?<![\w$.])export\s*\{([^}]*)\}[ \t]*;?/g, (m, list) => {
            for (const entry of list.split(',').map(s => s.trim()).filter(Boolean)) {
                const parts = entry.split(/\s+as\s+/);
                exported.push([parts[0], parts[1] || parts[0]]);
            }
            return '';
        });
        body = body.replace(/(?<![\w$.])export\s+default\s+/g, () => { defaulted = true; return 'const __default = '; });
        body = body.replace(/(?<![\w$.])export\s+((?:async\s+)?function\s*\*?\s*([A-Za-z_$][\w$]*)|class\s+([A-Za-z_$][\w$]*)|(?:var|let|const)\s+([A-Za-z_$][\w$]*))/g,
            (m, declaration, f, c, v) => { const name = f || c || v; exported.push([name, name]); return declaration; });
        if (defaulted) exported.push(['__default', 'default']);
        return { body, exported };
    }
    function compile(source, program) {
        const t = translate(source);
        const value = local => 'typeof ' + local + " === 'undefined' ? undefined : " + local;
        const exports = '{' + t.exported.map(([local, name]) => JSON.stringify(name) + ': ' + value(local)).join(', ') + '}';
        const tail = program
            ? '\nreturn {exports: ' + exports + ', declared: ' + (t.exported.length > 0) + ', hooks: {' +
              HOOKS.map(h => h + ': ' + "typeof " + h + " === 'function' ? " + h + ' : undefined').join(', ') +
              "}, scriptProperties: typeof scriptProperties === 'undefined' ? undefined : scriptProperties};"
            : '\nreturn ' + exports + ';';
        const parameters = program ? 'thisLayer, thisObject, scriptProperties, __import' : '__import';
        return (0, eval)('(function (' + parameters + ') { return (function () { \'use strict\';\n' + t.body + tail + '\n})(); })');
    }

    const H = {
        programs: [], layers: new Map(), order: [], created: {}, writes: {}, general: {}, props: {}, colorKeys: new Set(),
        modules: {}, cache: {}, timers: new Map(), timer: 0, audio: {}, spectrum: { left: [], right: [] }, media: null,
        current: -1, nextId: -2000000000, maxLayers: 4096, screen: null
    };
    const write = (key, value) => { H.writes[key] = value; };

    // Layers.
    const still = () => undefined;
    const animation = Object.freeze({ play: still, pause: still, stop: still, isPlaying: () => false, getFrame: () => 0, setFrame: still,
        frameCount: 1, rate: 1, name: '', getCurrentTime: () => 0, setCurrentTime: still, duration: 0 });
    const defaults = { origin: [0, 0, 0], scale: [1, 1, 1], angles: [0, 0, 0], visible: true, alpha: 1, color: [1, 1, 1], parallaxDepth: [1, 1] };
    function stateOf(layer) {
        if (layer === null || layer === undefined) return undefined;
        if (typeof layer === 'number') return H.layers.get(layer);
        if (typeof layer === 'string') { for (const s of H.layers.values()) if (s.name === layer && !s.gone) return s; return undefined; }
        return H.layers.get(layer.__id);
    }
    const layerMethods = {
        getAnimation: () => animation,
        getTextureAnimation: () => animation,
        getVideoTexture: () => animation,
        play: still, pause: still, stop: still, isPlaying: () => false,
        getEffectCount: s => s.effects.length,
        getEffect(s, which) {
            const index = typeof which === 'number' ? which : s.effects.findIndex(e => e.name === which);
            const effect = s.effects[index];
            if (!effect) return null;
            if (!effect.proxy) {
                const key = s.id + '.effect' + index;
                effect.proxy = {
                    get name() { return effect.name; },
                    get visible() { return effect.visible; },
                    set visible(v) { effect.visible = !!v; write(key, effect.visible); },
                    getMaterial: () => null
                };
            }
            return effect.proxy;
        },
        getParent: s => { const p = H.layers.get(s.parent); return p ? p.proxy : null; },
        getChildren: s => [...H.layers.values()].filter(c => c.parent === s.id && !c.gone).map(c => c.proxy),
        setParent(s, layer) { const p = stateOf(layer); s.parent = p ? p.id : null; }
    };
    function addLayer(id, name, parent, values, effects) {
        const s = { id, name: name || '', parent: parent === undefined ? null : parent, values: values || {}, effects: (effects || []).map(e => ({ name: e.name || '', visible: e.visible !== false })), bound: {}, gone: false };
        s.proxy = new Proxy(s, {
            get(t, key) {
                if (key === '__id' || key === 'id') return t.id;
                if (typeof key !== 'string') return undefined;
                if (has(layerMethods, key)) return t.bound[key] || (t.bound[key] = (...args) => layerMethods[key](t, ...args));
                if (key === 'name') return t.name;
                if (has(t.values, key)) return typed(key, t.values[key]);
                if (has(defaults, key)) return typed(key, defaults[key]);
                return undefined;
            },
            set(t, key, value) {
                if (typeof key !== 'string' || key === 'id' || key === '__id' || has(layerMethods, key)) return true;
                if (key === 'name') { t.name = String(value); return true; }
                const out = plain(value);
                if (out !== undefined) { t.values[key] = out; write(t.id + '.' + key, out); }
                return true;
            },
            has(t, key) { return has(layerMethods, key) || has(t.values, key) || has(defaults, key) || key === 'name' || key === 'id'; }
        });
        H.layers.set(id, s);
        return s;
    }
    const sceneMethods = {
        getLayer(which) {
            if (typeof which === 'number') { const s = H.layers.get(H.order[which]); return s ? s.proxy : null; }
            const s = stateOf(String(which)); return s ? s.proxy : null;
        },
        getLayerByID(id) { const s = H.layers.get(Number(id)); return s && !s.gone ? s.proxy : null; },
        getLayerCount() { return H.order.length; },
        getLayerIndex(layer) { const s = stateOf(layer); return s ? H.order.indexOf(s.id) : -1; },
        enumerateLayers() { return H.order.map(id => H.layers.get(id).proxy); },
        sortLayer(layer, index) {
            const s = stateOf(layer); if (!s) return;
            const at = H.order.indexOf(s.id); if (at < 0) return;
            H.order.splice(at, 1);
            H.order.splice(Math.max(0, Math.min(H.order.length, Math.floor(Number(index) || 0))), 0, s.id);
        },
        createLayer(description) {
            if (H.nextId <= -2000000256 || H.order.length >= H.maxLayers) throw new Error('SceneScript: too many layers');
            const raw = typeof description === 'string'
                ? (/^particles\//i.test(description) ? { particle: description } : { image: description })
                : config(description, 0);
            if (!raw || typeof raw !== 'object' || Array.isArray(raw)) throw new TypeError('createLayer needs a layer description');
            const id = H.nextId--;
            H.created[id] = raw;
            const values = {};
            for (const k of Object.keys(raw)) { const v = raw[k]; if (typeof v !== 'object') values[k] = typeof v === 'string' && k !== 'text' && k !== 'name' && numberList.test(v) ? v.trim().split(/\s+/).map(Number) : v; }
            const s = addLayer(id, raw.name, typeof raw.parent === 'number' ? raw.parent : null, values, []);
            H.order.push(id);
            return s.proxy;
        },
        duplicateLayer(layer) {
            const source = stateOf(layer);
            if (!source) return null;
            if (H.nextId <= -2000000256 || H.order.length >= H.maxLayers) throw new Error('SceneScript: too many layers');
            const id = H.nextId--;
            H.created[id] = { $copy: source.id };
            const s = addLayer(id, source.name, source.parent, JSON.parse(JSON.stringify(source.values)), source.effects);
            for (const k of Object.keys(source.values)) if (has(H.writes, source.id + '.' + k)) write(id + '.' + k, s.values[k]);
            H.order.splice(H.order.indexOf(source.id) + 1, 0, id);
            return s.proxy;
        },
        destroyLayer(layer) {
            const s = stateOf(layer); if (!s) return;
            s.gone = true;
            const at = H.order.indexOf(s.id); if (at >= 0) H.order.splice(at, 1);
        },
        getAnimation: () => animation
    };
    const scene = new Proxy({}, {
        get(t, key) {
            if (typeof key !== 'string') return undefined;
            if (has(sceneMethods, key)) return sceneMethods[key];
            if (has(H.general, key)) return typed(key, H.general[key]);
            return undefined;
        },
        set(t, key, value) {
            if (typeof key !== 'string' || has(sceneMethods, key)) return true;
            const out = plain(value);
            if (out !== undefined) { H.general[key] = out; write('general.' + key.toLowerCase(), out); }
            return true;
        }
    });

    // Engine.
    function userProperties(props) {
        const out = {};
        for (const k of Object.keys(props)) {
            const v = props[k];
            out[k] = H.colorKeys.has(k) && typeof v === 'string' && numberList.test(v) ? new Vec3(v) : v;
        }
        return out;
    }
    function fill(buffer) {
        const n = buffer.left.length, left = H.spectrum.left, right = H.spectrum.right, bands = left.length;
        for (let i = 0; i < n; i++) {
            const from = Math.floor(i * bands / n), to = Math.max(from + 1, Math.floor((i + 1) * bands / n));
            let l = 0, r = 0;
            for (let j = from; j < to; j++) { l += left[j] || 0; r += right[j] || 0; }
            l /= (to - from); r /= (to - from);
            buffer.left[i] = l; buffer.right[i] = r; buffer.average[i] = (l + r) / 2;
        }
    }
    function timer(callback, delay, every) {
        if (typeof callback !== 'function') return 0;
        if (H.timers.size >= 256) throw new Error('SceneScript: too many timers');
        const id = ++H.timer, wait = Math.max(0, Number(delay) || 0);
        H.timers.set(id, { callback, due: engine.runtime * 1000 + wait, every: every ? Math.max(1, wait) : 0, owner: H.current });
        return id;
    }
    const cancel = id => { H.timers.delete(id); };
    const engine = {
        runtime: 0, frametime: 0, timeOfDay: 0, canvasSize: new Vec2(0, 0), screenResolution: new Vec2(0, 0),
        AUDIO_RESOLUTION_16: 16, AUDIO_RESOLUTION_32: 32, AUDIO_RESOLUTION_64: 64,
        get userProperties() { return userProperties(H.props); },
        isDesktopDevice: () => true, isMobileDevice: () => false, isWallpaper: () => true, isScreensaver: () => false,
        isRunningInEditor: () => false,
        isPortrait: () => engine.screenResolution.y > engine.screenResolution.x,
        isLandscape: () => engine.screenResolution.y <= engine.screenResolution.x,
        openUserShortcut: () => false,
        registerAsset: file => file,
        registerAudioBuffers(resolution) {
            const n = Math.max(1, Math.min(64, Math.round(Number(resolution) || 64)));
            if (!H.audio[n]) { H.audio[n] = { left: new Float32Array(n), right: new Float32Array(n), average: new Float32Array(n), resolution: n }; fill(H.audio[n]); }
            return H.audio[n];
        },
        setTimeout: (callback, delay) => timer(callback, delay, false),
        setInterval: (callback, delay) => timer(callback, delay, true),
        clearTimeout: cancel, clearInterval: cancel
    };
    const input = { cursorWorldPosition: new Vec3(0, 0, 0), cursorScreenPosition: new Vec2(0, 0), cursorLeftDown: false };
    const memory = new Map();
    global.engine = engine;
    global.input = input;
    global.thisScene = scene;
    global.console = { log: still, info: still, warn: still, error: still, debug: still, trace: still, assert: still };
    global.localStorage = {
        LOCATION_GLOBAL: 0, LOCATION_SCREEN: 1,
        get: k => memory.has(String(k)) ? memory.get(String(k)) : undefined,
        set: (k, v) => { if (memory.size < 1024) memory.set(String(k), v); },
        delete: k => { memory.delete(String(k)); },
        clear: () => { memory.clear(); },
        getItem: k => memory.has(String(k)) ? memory.get(String(k)) : null,
        setItem: (k, v) => { if (memory.size < 1024) memory.set(String(k), String(v)); },
        removeItem: k => { memory.delete(String(k)); }
    };
    for (const name of ['setTimeout', 'setInterval', 'clearTimeout', 'clearInterval']) if (typeof global[name] === 'undefined') global[name] = engine[name];

    function load(name) {
        const key = String(name).replace(/^\.\//, '').replace(/\.js$/i, '').split('/').pop().toLowerCase();
        if (has(H.cache, key)) return H.cache[key];
        if (!has(H.modules, key)) {
            if (has(MODULES, key)) return H.cache[key] = MODULES[key];
            throw new Error('SceneScript module not found: ' + name);
        }
        H.cache[key] = {};
        return H.cache[key] = compile(H.modules[key], false)(load);
    }
    function assign(target, values) {
        if (target === null || typeof target !== 'object') return;
        for (const k of Object.keys(values)) {
            if (!has(target, k)) continue;
            target[k] = target[k] instanceof Vec3 ? new Vec3(values[k]) : values[k];
        }
    }
    function call(p, name, args) {
        if (!p.alive || !p.loaded) return undefined;
        const f = p.hooks[name];
        if (typeof f !== 'function') return undefined;
        H.current = p.index;
        try {
            const result = f.apply(undefined, args);
            p.failures = 0;
            return result;
        } catch (error) {
            p.error = String(error);
            if (++p.failures >= 120) p.alive = false;
            return undefined;
        } finally {
            H.current = -1;
        }
    }
    function current(p) {
        if (p.direct) { const s = H.layers.get(p.layer); if (s && has(s.values, p.key)) return typed(p.key, s.values[p.key]); }
        return typed(p.key, p.raw);
    }
    function settle(p, result) {
        if (result === undefined || p.key === '$layer') return;
        const out = plain(result);
        if (out === undefined) return;
        p.raw = out;
        write(p.target, out);
        if (p.direct) { const s = H.layers.get(p.layer); if (s) s.values[p.key] = out; }
    }
    function emit(name, event) { for (const p of H.programs) if (p.started) call(p, name, [event]); }
    function media(m) {
        const old = H.media;
        H.media = m;
        const on = x => !!(x && (x.title || x.playing));
        if (!old && !on(m)) return;
        if (!old || on(old) !== on(m)) emit('mediaStatusChanged', { enabled: on(m) });
        if (!old || old.title !== m.title || old.artist !== m.artist || old.album !== m.album) {
            emit('mediaPropertiesChanged', { title: m.title || '', artist: m.artist || '', albumTitle: m.album || '', albumArtist: m.artist || '',
                subTitle: '', genres: '', contentType: m.title ? 'music' : '' });
        }
        const state = x => x && x.playing ? 1 : x && x.title ? 2 : 0;
        if (!old || state(old) !== state(m)) emit('mediaPlaybackChanged', { state: state(m) });
        const art = x => JSON.stringify(x && x.thumbnail || null);
        if ((!old && m.thumbnail) || (old && art(old) !== art(m))) {
            const t = m.thumbnail;
            emit('mediaThumbnailChanged', t ? { hasThumbnail: true, primaryColor: vector(t.primary), secondaryColor: vector(t.secondary),
                tertiaryColor: vector(t.tertiary), textColor: vector(t.text), highContrastColor: vector(t.contrast) }
                : { hasThumbnail: false, primaryColor: new Vec3(0, 0, 0), secondaryColor: new Vec3(0, 0, 0), tertiaryColor: new Vec3(0, 0, 0),
                    textColor: new Vec3(1, 1, 1), highContrastColor: new Vec3(1, 1, 1) });
        }
        const whole = x => x && typeof x.position === 'number' ? Math.floor(x.position) : -1;
        if (typeof m.duration === 'number' && (!old || whole(old) !== whole(m) || old.duration !== m.duration)) {
            emit('mediaTimelineChanged', { position: Math.max(0, whole(m)), duration: Math.floor(m.duration) });
        }
    }
    function runTimers() {
        const now = engine.runtime * 1000;
        for (const [id, t] of [...H.timers]) {
            if (t.due > now) continue;
            const p = H.programs[t.owner];
            if (p && !p.alive) { H.timers.delete(id); continue; }
            if (t.every) t.due = Math.max(t.due + t.every, now); else H.timers.delete(id);
            H.current = t.owner;
            try { t.callback(); } catch (error) { if (p) { p.error = String(error); if (++p.failures >= 120) p.alive = false; } }
            finally { H.current = -1; }
        }
    }

    global.__kineticInstall = function (json) {
        const d = JSON.parse(json);
        H.maxLayers = d.maxLayers;
        H.colorKeys = new Set(d.colorKeys);
        H.general = d.general || {};
        H.props = d.props || {};
        H.modules = d.modules || {};
        for (const row of d.layers) addLayer(row.id, row.name, row.parent, row.values, row.effects);
        H.order = d.layers.map(row => row.id);
        H.programs = d.programs.map((p, index) => Object.assign(p, { index, alive: true, loaded: false, started: false, failures: 0, hooks: {}, raw: p.value }));
    };
    /// Runs one author's file. A file that cannot be read or throws is left out; the others still run.
    global.__kineticLoad = function (index) {
        const p = H.programs[index];
        H.current = index;
        try {
            const settings = {};
            for (const k of Object.keys(p.settings)) settings[k] = has(p.bindings, k) && has(H.props, p.bindings[k]) ? H.props[p.bindings[k]] : p.settings[k];
            const layer = p.layer === null ? null : H.layers.get(p.layer);
            const made = compile(p.source, true)(layer ? layer.proxy : null, layer ? layer.proxy : null, settings, load);
            p.hooks = {};
            for (const h of HOOKS) {
                const f = made.declared ? made.exports[h] : made.hooks[h];
                if (typeof f === 'function') p.hooks[h] = f;
            }
            p.properties = made.scriptProperties;
            if (p.properties !== settings) assign(p.properties, settings);
            p.loaded = true;
        } catch (error) {
            p.alive = false;
            p.error = String(error);
        } finally {
            H.current = -1;
        }
        return p.alive;
    };
    /// After the time limit stopped a call: the script that was running is switched off. When none was (a promise callback
    /// runs after its hook returned), every script is, as there is no telling whose it was. False when nothing was stopped.
    global.__kineticAbandon = function (everyone) {
        const p = H.programs[H.current];
        H.current = -1;
        const stopped = p ? [p] : everyone ? H.programs : [];
        for (const q of stopped) { q.alive = false; q.error = 'time limit'; }
        if (!p && everyone) H.timers.clear();
        return stopped.length > 0;
    };
    global.__kineticFrame = function (json) {
        const h = JSON.parse(json);
        engine.runtime = h.time;
        engine.frametime = h.delta;
        const day = new Date(h.wall);
        engine.timeOfDay = (day.getHours() * 3600 + day.getMinutes() * 60 + day.getSeconds() + day.getMilliseconds() / 1000) / 86400;
        engine.canvasSize = new Vec2(h.canvas[0], h.canvas[1]);
        const resized = H.screen !== null && (H.screen[0] !== h.screen[0] || H.screen[1] !== h.screen[1]);
        H.screen = h.screen;
        engine.screenResolution = new Vec2(h.screen[0], h.screen[1]);
        input.cursorWorldPosition = new Vec3(h.pointer[0] * h.canvas[0], (1 - h.pointer[1]) * h.canvas[1], 0);
        input.cursorScreenPosition = new Vec2(h.pointer[0] * h.screen[0], h.pointer[1] * h.screen[1]);
        H.spectrum = h.spectrum;
        for (const n of Object.keys(H.audio)) fill(H.audio[n]);
        let changed = null;
        if (h.props) {
            changed = {};
            for (const k of Object.keys(h.props)) if (!has(H.props, k) || H.props[k] !== h.props[k]) changed[k] = h.props[k];
            for (const k of Object.keys(H.props)) if (!has(h.props, k)) changed[k] = undefined;
            H.props = h.props;
            for (const p of H.programs) {
                if (!p.loaded) continue;
                const values = {};
                for (const k of Object.keys(p.bindings)) if (has(changed, p.bindings[k]) && has(H.props, p.bindings[k])) values[k] = H.props[p.bindings[k]];
                assign(p.properties, values);
            }
        }
        for (const p of H.programs) {
            if (p.started || !p.alive || !p.loaded) continue;
            p.started = true;
            settle(p, call(p, 'init', [current(p)]));
            call(p, 'applyUserProperties', [userProperties(H.props)]);
        }
        if (changed && Object.keys(changed).length) {
            const event = userProperties(changed);
            for (const p of H.programs) if (p.started) call(p, 'applyUserProperties', [event]);
        }
        if (resized) emit('resizeScreen', engine.screenResolution);
        if (h.media) media(h.media);
        runTimers();
        for (const p of H.programs) if (p.started) settle(p, call(p, 'update', [current(p)]));
        return JSON.stringify({ values: H.writes, created: H.created, order: H.order });
    };
    global.__kineticFailures = function () {
        return JSON.stringify(H.programs.filter(p => p.error).map(p => ({ index: p.index, label: p.label, alive: p.alive, error: String(p.error).slice(0, 240) })));
    };
    })(this);
    // SCENE-SCRIPT-HOST-END
    """#
}
