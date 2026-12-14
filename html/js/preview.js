/* Whiplash as the /whip settings page previews it (html/settings.html): a stand-in for the game behind the shop page.

   whip_core's panel hands this page a MessageChannel (docs.html#settings-preview) and sends every value as it stands
   ('values') and the setting pointed at ('at'). This file plays client/ui.lua's and client/catalogue.lua's part for a
   stock Calico GTF, and nothing reaches the game. It answers with where the shop is ('place') and a clicked part's
   setting ('show'). Loaded before js/app.js, so the page's fetches to this resource come here. */

(function () {
    const RES = 'whip_autos';
    const send = (msg) => window.postMessage(msg, '*');   // to the page (js/app.js), as client/ui.lua's messages are
    let port = null;
    const tell = (msg) => { if (port) port.postMessage(msg); };

    /* ---- the car: its parts' names (GTA's, for a Calico GTF) ---- */

    const nums = (word, n) => Array.from({ length: n }, (_, i) => `${word} ${i + 1}`);
    const PART_NAMES = {
        0: ['Carbon Wing', 'Race Wing', 'Ducktail', 'GT Wing', 'Lip Spoiler', 'Street Wing', 'Drift Wing'],
        1: ['Carbon Splitter', 'Race Bumper', 'Street Bumper', 'Wide Bumper'],
        2: ['Carbon Diffuser', 'Race Diffuser', 'Street Bumper'],
        3: ['Carbon Skirts', 'Race Skirts'],
        4: ['Big Bore', 'Titanium Tips', 'Twin Exhaust', 'Quad Exhaust', 'Side Exit'],
        5: ['Street Half Cage', 'Dash Dodger Cage', 'Full Roll Cage'],
        6: ['Carbon Grille', 'Mesh Grille', 'Painted Grille'],
        7: ['Carbon Hood', 'Vented Hood', 'Race Hood', 'Scoop Hood', 'Double Vent Hood'],
        8: ['Primary Wheel Arches', 'Primary Bolt-On Wheel Arches'],
        10: ['Carbon Roof', 'Roof Scoop'],
        27: ['Black Sunstrip', 'Primary Sunstrip', 'Secondary Sunstrip'],
        30: ['Pod Mounted Tacho', 'Pod Tacho & Dash Gauges'],
        33: ['Apex Basic', 'Apex Professional', 'Rally Professional'],
    };
    const LEVELS = {
        11: ['EMS Upgrade, Level 1', 'EMS Upgrade, Level 2', 'EMS Upgrade, Level 3', 'EMS Upgrade, Level 4'],
        12: ['Street Brakes', 'Sport Brakes', 'Race Brakes'],
        13: ['Street Transmission', 'Sports Transmission', 'Race Transmission'],
        15: ['Lowered Suspension', 'Street Suspension', 'Sport Suspension', 'Competition Suspension'],
        16: ['Armor Upgrade 20%', 'Armor Upgrade 40%', 'Armor Upgrade 60%', 'Armor Upgrade 80%', 'Armor Upgrade 100%'],
    };
    const WHEELS = {
        0: ['Sport', ['Inferno', 'Deep Five', 'Lozspeed Mk.V', 'Diamond Cut', 'Chrono', 'Feroci RR', 'FiftyNine', 'Mercie',
                      'Synthetic Z', 'Organic Type 0', 'Endo v.1', 'GT One', 'Duper 7', 'Uzer', 'GroundRide', 'S Racer']],
        1: ['Muscle', ['Classic Five', 'Dukes', 'Muscle Freak', 'Kracka', 'Azreal', 'Mecha', 'Black Top', 'Drag SPL', 'Revolver']],
        2: ['Lowrider', ['Flare', 'Wired', 'Triple Golds', 'Big Worm', 'Seven Fives', 'Split Six', 'Fresh Mesh', 'Lead Sled']],
        3: ['SUV', ['VIP', 'Benefactor', 'Cosmo', 'Bippu', 'Royal Six', 'Fagorme', 'Deluxe', 'Iced Out', 'Cognoscenti']],
        4: ['Offroad', ['Raider', 'Mudslinger', 'Nevis', 'Cairngorm', 'Amazon', 'Challenger', 'Dune Basher', 'Five Star']],
        5: ['Tuner', ['Cosmo', 'Super Mesh', 'Outsider', 'Rollas', 'Driftmeister', 'Slicer', 'El Quatro', 'Dubbed']],
        7: ['High End', ['Shadow', 'Hypher', 'Blade', 'Diamond', 'Supa Gee', 'Chromatic Z', 'Mercie Ch.Lip', 'Obey RS']],
        8: ["Benny's Originals", nums('OG Hunnets', 31)],
        9: ["Benny's Bespoke", nums('Bespoke', 217)],
        10: ['Open Wheel', nums('Open Wheel', 20)],
        11: ['Street', nums('Retro Steelie', 30)],
        12: ['Track', nums('Rally Throwback', 30)],
    };
    const LIGHTS = ['White', 'Blue', 'Electric Blue', 'Mint Green', 'Lime Green', 'Yellow', 'Golden Shower', 'Orange', 'Red',
                    'Pony Pink', 'Hot Pink', 'Purple', 'Blacklight'];
    const NEON_LAYOUTS = ['Front', 'Back', 'Sides', 'Front and Back', 'Front and Sides', 'Back and Sides', 'All Round'];
    const TINTS = [['None', 0], ['Pure Black', 1], ['Darksmoke', 2], ['Lightsmoke', 3], ['Stock', 4], ['Limo', 5], ['Green', 6]];
    const FAMILIES = ['Classic', 'Metallic', 'Matte', 'Util', 'Worn', 'Metals', 'Chameleon'];
    const LIVERIES = ['Atomic', 'Globe Oil', 'Redwood', 'Xero Gas', 'Flash'];
    const SECTIONS = [
        { key: 'cosmetics', name: 'Cosmetics', framing: 'default' },
        { key: 'wheels', name: 'Wheels', framing: 'wheels' },
        { key: 'performance', name: 'Performance', framing: false },
        { key: 'paints', name: 'Paints', framing: 'default' },
        { key: 'tuning', name: 'Tuning', framing: false },
    ];

    /* ---- the settings, as Config: the panel's values over what the game gave (each slider's step) ---- */

    const clone = (x) => (x === undefined ? undefined : JSON.parse(JSON.stringify(x)));
    function setAt(root, path, value) {
        const parts = path.split('.');
        let t = root;
        for (let i = 0; i < parts.length - 1; i++) {
            if (!t[parts[i]] || typeof t[parts[i]] !== 'object') t[parts[i]] = {};
            t = t[parts[i]];
        }
        t[parts[parts.length - 1]] = value;
    }
    const rows = (list) => (Array.isArray(list) ? list : []);
    const rowOf = (list, id) => rows(list).find((r) => String(r.id) === String(id)) || null;

    /* ---- the shelves, as client/catalogue.lua builds them ---- */

    const listCat = (id, name, price, names) => ({
        key: String(id), slot: id, name, kind: 'list',
        items: [{ index: -1, name: 'Stock', price: 0, fitted: true }]
            .concat(names.map((n, i) => ({ index: i, name: n, price, fitted: false }))),
    });
    const offThen = (key, slot, name, price, names) => ({
        key, slot, name, kind: 'list',
        items: [{ index: 0, name: 'Off', price: 0, fitted: true }]
            .concat(names.map((n, i) => ({ index: i + 1, name: n, price, fitted: false }))),
    });
    const toggleCat = (key, slot, name, price) => ({
        key, slot, name, kind: 'toggle',
        items: [{ index: 0, name: 'Off', price: 0, fitted: true }, { index: 1, name: 'On', price, fitted: false }],
    });
    const ranged = (ranges) => (ranges && typeof ranges === 'object' ? ranges : {});

    function catalogueOf(v) {
        const cos = [];
        for (const r of rows(v.Cosmetics)) if (PART_NAMES[r.id]) cos.push(listCat(r.id, r.name, r.price, PART_NAMES[r.id]));
        const tint = (v.WindowTints && v.WindowTints.price) || 0;
        cos.push({ key: 'tint', slot: 'tint', name: 'Window Tint', kind: 'tint',
                   items: TINTS.map(([n, i]) => ({ index: i, name: n, price: i === 4 ? 0 : tint, fitted: i === 4 })) });
        const neon = v.Neon || {};
        cos.push(offThen('neon', 'neon', 'Neon Layout', neon.price || 0, NEON_LAYOUTS));
        cos.push({ key: 'neoncolor', slot: 'neoncolor', name: 'Neon Colour', kind: 'list',
                   items: LIGHTS.map((n, i) => ({ index: i, name: n, price: neon.colourPrice || 0, fitted: i === 0 })) });

        const wheel = rowOf(v.Wheels, 23);
        const wheels = Object.entries(WHEELS).map(([t, [name, names]]) => {
            const c = listCat(23, name, wheel ? wheel.price : 0, names);
            c.key = 'wheel' + t;
            c.wheelType = Number(t);
            if (Number(t) !== 0) c.items[0].fitted = false;
            return c;
        });
        const smoke = rowOf(v.Toggles, 20);
        if (smoke) wheels.push(offThen('20', 20, smoke.name, smoke.price, LIGHTS));

        const perf = [];
        for (const r of rows(v.Performance)) if (LEVELS[r.id]) perf.push(listCat(r.id, r.name, r.price, LEVELS[r.id]));
        // the turbo at its own price (shared/shop.lua ShopDataParts), not its Toggles row's
        perf.push(toggleCat('18', 18, 'Turbo', (v.Turbo && v.Turbo.Price) || 0));
        const xenon = rowOf(v.Toggles, 22);
        if (xenon) perf.push(offThen('22', 22, xenon.name, xenon.price, ['Stock'].concat(LIGHTS)));

        const current = { color1: 2, color2: 0, pearl: 4, wheelcolor: 156, interior: 0, dashboard: 0 };
        const paints = rows(v.PaintTargets).map((r) => ({
            key: r.id, slot: r.id, name: r.name, kind: 'paint', price: r.price, current: current[r.id] ?? 0, families: FAMILIES,
        }));
        for (const r of rows(v.PaintExtras)) paints.push(listCat(r.id, r.name, r.price, LIVERIES));

        const T = v.Tuning || {};
        const tuning = [
            { key: 'engine', slot: 'engine', kind: 'engine', name: 'Engine Swap', price: T.EngineSwapPrice || 0,
              current: null, currentLabel: null, items: [] },
            { key: 'stance', slot: 'stance', kind: 'stance', name: 'Stance', price: T.StancePrice || 0, owned: false,
              current: { height: 0, trackF: 0, trackR: 0, camberF: 0, camberR: 0, width: 100, size: 100 },
              ranges: ranged(T.Stance), wheels: 4, customWheels: true, items: [] },
            { key: 'setup', slot: 'setup', kind: 'setup', name: 'Handling', price: T.SetupPrice || 0, owned: false,
              current: { springs: 100, dampers: 100, antiroll: 100, steering: 100, grip: 100, handbrake: 100 },
              ranges: ranged(T.Setup), steerDeg: 40, items: [] },
            { key: 'drive', slot: 'drive', kind: 'drive', name: 'Drivetrain', price: T.DrivetrainPrice || 0, owned: false,
              current: { layout: 'stock', front: 50 }, ranges: ranged(T.Drive), stockLayout: 'awd', items: [] },
            toggleCat('ecu', 'ecu', 'ECU', (v.Ecu && v.Ecu.Price) || 0),
        ];
        return { cosmetics: cos, wheels, performance: perf, paints, tuning };
    }

    /* ---- the engine list, as the server sends it: what is left out, out ---- */

    let allEngines = [];
    function enginesOf(v) {
        const T = v.Tuning || {};
        const outClass = new Set(rows(T.HiddenEngineClasses).map(String));
        const outModel = new Set(rows(T.HiddenEngines).map(String));
        const soundOnly = new Set(rows(T.SoundOnlyEngineClasses).map(String));
        return allEngines
            .filter((e) => !outClass.has(String(e.class)) && !outModel.has(e.model))
            .map((e) => Object.assign({}, e, { soundOnly: soundOnly.has(String(e.class)) || undefined }));
    }

    /* ---- a setting and the place in the shop that shows it, both ways ---- */

    const C = (...p) => ['customise', ...p];
    const atRow = (list, row) => (Number.isInteger(row) ? rows(list)[row] : null);

    /** Where a setting shows: a path in the shop (js/app.js `path`), or null to stay. */
    function placeOf(path, row, v) {
        const r = (list) => atRow(list, row);
        if (path.startsWith('Shop.') || path === 'Blip.show' || path === 'WhoCanModify' || path === 'RepairPrice') return [];
        if (path === 'Cosmetics') return r(v.Cosmetics) ? C('cosmetics', String(r(v.Cosmetics).id)) : C('cosmetics');
        if (path === 'WindowTints.price') return C('cosmetics', 'tint');
        if (path === 'Neon.price') return C('cosmetics', 'neon');
        if (path === 'Neon.colourPrice') return C('cosmetics', 'neoncolor');
        if (path === 'Extras.price') return C('cosmetics');
        if (path === 'Wheels') return C('wheels', 'wheel0');
        if (path === 'TyreSmokeColours.colourPrice') return C('wheels', '20');
        if (path === 'Performance') return r(v.Performance) ? C('performance', String(r(v.Performance).id)) : C('performance');
        if (path === 'Toggles') {
            const t = r(v.Toggles);
            if (!t) return C('performance');
            return Number(t.id) === 20 ? C('wheels', '20') : C('performance', String(t.id));
        }
        if (path === 'XenonColours.colourPrice') return C('performance', '22');
        if (path.startsWith('Turbo.')) return C('performance', '18');
        if (path.startsWith('Nitrous.')) return C('performance');
        if (path === 'PaintTargets') return r(v.PaintTargets) ? C('paints', String(r(v.PaintTargets).id)) : C('paints');
        if (path === 'PaintExtras') return r(v.PaintExtras) ? C('paints', String(r(v.PaintExtras).id)) : C('paints');
        if (path === 'Tuning.EngineSwapPrice' || path.startsWith('Tuning.HiddenEngine') || path === 'Tuning.SoundOnlyEngineClasses') {
            return C('tuning', 'engine');
        }
        if (path.startsWith('Tuning.Stance')) return C('tuning', 'stance');
        if (path.startsWith('Tuning.Setup')) return C('tuning', 'setup');
        if (path.startsWith('Tuning.Drive')) return C('tuning', 'drive');
        if (path.startsWith('Ecu.')) return C('tuning', 'ecu');
        return null;
    }

    /** The setting a place in the shop is set by: { path, row }, or null. */
    function settingOf(section, slot, v) {
        const indexIn = (list) => rows(list).findIndex((r) => String(r.id) === String(slot));
        if (slot === null || slot === undefined) {
            return { cosmetics: { path: 'Cosmetics' }, wheels: { path: 'Wheels' }, performance: { path: 'Performance' },
                     paints: { path: 'PaintTargets' }, tuning: { path: 'Tuning.EngineSwapPrice' } }[section] || null;
        }
        // the turbo (slot 18) is set by its own price, not by the Toggles list's row
        const fixed = { repair: 'RepairPrice', tint: 'WindowTints.price', neon: 'Neon.price',
                        neoncolor: 'Neon.colourPrice', engine: 'Tuning.HiddenEngines', stance: 'Tuning.StancePrice',
                        setup: 'Tuning.SetupPrice', drive: 'Tuning.DrivetrainPrice', ecu: 'Ecu.Price',
                        18: 'Turbo.Price' }[slot];
        if (fixed) return { path: fixed };
        if (Number(slot) === 23 || Number(slot) === 24) return { path: 'Wheels', row: indexIn(v.Wheels) };
        for (const path of ['Cosmetics', 'Performance', 'Toggles', 'PaintTargets', 'PaintExtras']) {
            const i = indexIn(v[path]);
            if (i >= 0) return { path, row: i };
        }
        return null;
    }

    /** Words for where the shop is: its crumbs, as the page draws them. */
    function wordsFor(section, slot, catalogue) {
        const words = ['Whiplash'];
        const shelf = SECTIONS.find((s) => s.key === section);
        if (shelf) words.push('Customise', shelf.name);
        if (shelf && slot !== null && slot !== undefined) {
            const cat = (catalogue[section] || []).find((c) => String(c.slot) === String(slot));
            if (cat) words.push(cat.name);
        }
        return words.join('  ›  ');
    }

    /* ---- one visit, redrawn with each set of values ---- */

    // fromPanel: when the panel last moved the shop (ms), so the move's own focus is not told back as a click.
    const state = { open: false, basket: [], v: null, values: {}, catalogue: {}, fromPanel: 0, pendingGo: null };
    let base = { palette: [], tuning: {} };
    const realFetch = window.fetch.bind(window);
    const baseReady = realFetch(`https://${RES}/settingsPreview`, {
        method: 'POST', headers: { 'Content-Type': 'application/json; charset=UTF-8' }, body: '{}',
    }).then((r) => r.json()).then((b) => { if (b && typeof b === 'object') base = b; }).catch(() => {});

    async function showValues(values, choices) {
        await baseReady;
        state.values = values || {};
        const v = { Tuning: clone(base.tuning || {}) };
        for (const [path, x] of Object.entries(values || {})) setAt(v, path, clone(x));
        // Each slider's step is the game's (settingsPreview); had it no answer, a step of 1 keeps the sliders drawn.
        for (const key of ['Stance', 'Setup', 'Drive']) {
            for (const r of Object.values(v.Tuning[key] || {})) {
                if (r && typeof r === 'object' && 'min' in r && !r.step) r.step = 1;
            }
        }
        if (choices && Array.isArray(choices['Tuning.HiddenEngines'])) {
            allEngines = choices['Tuning.HiddenEngines'].map((c) => ({
                model: String(c.value), label: c.label, class: c.group, hp: c.hp, torque: c.torque,
            }));
        }
        state.v = v;
        state.catalogue = catalogueOf(v);
        const repair = { id: 'repair', name: 'Repair', desc: 'Panels, engine, tyres, and a wash with it.', price: v.RepairPrice };
        const msg = { catalogue: state.catalogue, engines: enginesOf(v), services: [repair], sections: SECTIONS };
        if (!state.open) {
            state.open = true;
            state.basket = [];
            send(Object.assign({ action: 'open', basket: [], palette: base.palette || [], pad: false }, msg));
            setTimeout(() => send({ action: 'cash', cash: 85000 }), 120);
        }
        send(Object.assign({ action: 'preview' }, msg));
        if (state.pendingGo) {
            const go = state.pendingGo;
            state.pendingGo = null;
            goPlace(go);
        }
    }

    // A group of the page opened (shared/settings.lua's ids): its shelf, or the counter.
    const GROUP_PLACE = { shop: [], cosmetics: C('cosmetics'), wheels: C('wheels'), performance: C('performance'),
                          paints: C('paints'), tuning: C('tuning') };

    function goPlace(go) {
        if (!go) return;
        // Before the shop has opened (its first values still on the way): the move waits for it.
        if (!state.open) { state.pendingGo = go; return; }
        state.fromPanel = Date.now();   // the focus this move brings is the panel's own: not told back as a click
        send({ action: 'preview', go });
    }

    function onPanel(e) {
        const d = e.data;
        if (!d || typeof d !== 'object') return;
        if (d.whipSettings === 'values') {
            showValues(d.values, d.choices);
        } else if (d.whipSettings === 'at') {
            if (typeof d.path === 'string') goPlace(state.v && placeOf(d.path, d.row, state.v));
            else if (typeof d.group === 'string') goPlace(GROUP_PLACE[d.group]);
        }
    }

    // The panel's end of the channel, once this page has loaded (whip_core html/js/wp/config.js previewSync).
    window.addEventListener('message', (e) => {
        if (e.source !== window.parent || !e.data || e.data.whipSettings !== 'port' || !e.ports || !e.ports[0]) return;
        if (port) port.close();
        port = e.ports[0];
        port.onmessage = onPanel;
        tell({ whipSettings: 'ready' });
    });

    /* ---- the page's callbacks (client/ui.lua's part); nothing goes to the game ---- */

    const handlers = {
        focus(d) {
            const section = d.section || null;
            const slot = d.slot ?? null;
            tell({ whipSettings: 'place', text: wordsFor(section, slot, state.catalogue) });
            if (Date.now() - state.fromPanel < 250) return;
            const found = state.v && settingOf(section, slot, state.v);
            if (found) tell({ whipSettings: 'show', path: found.path, row: Number.isInteger(found.row) && found.row >= 0 ? found.row : null });
        },
        add(d) {
            state.basket = state.basket.filter((b) => String(b.slot) !== String(d.slot)).concat([d]);
            send({ action: 'basket', basket: state.basket });
        },
        remove(d) {
            state.basket = state.basket.filter((b) => String(b.slot) !== String(d.slot));
            send({ action: 'basket', basket: state.basket });
        },
        layout(d) {
            const car = document.getElementById('car');
            if (car) car.style.transform = `translateX(${(Number(d.shift) || 0) * 100}vw)`;
        },
        cash() { send({ action: 'cash', cash: 85000 }); },
        // Paid, as the game does it: the shop closes (js/app.js lets go of the order and its basket dialog), and opens
        // again on the counter with an empty basket.
        checkout() { handlers.close(); },
        close() {
            state.open = false;
            state.basket = [];
            send({ action: 'close' });
            setTimeout(() => { if (state.v) showValues(state.values, null); }, 300);
        },
    };

    window.fetch = (url, opts) => {
        const m = new RegExp(`^https://${RES}/(\\w+)`).exec(String(url));
        if (!m) return realFetch(url, opts);
        let body = {};
        try { body = JSON.parse((opts && opts.body) || '{}'); } catch (err) { body = {}; }
        if (handlers[m[1]]) setTimeout(() => handlers[m[1]](body), 0);
        return Promise.resolve(new Response('{}', { headers: { 'Content-Type': 'application/json' } }));
    };
})();
