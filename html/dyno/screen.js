// The dyno's screens (client/dyno_screen.lua draws this page on the stands). One page for every dyno: an atlas of
// three cells, the first full size (1280 x 720) and two half size under it, each showing the dyno it is given. Each
// dyno's screen is kept whether or not it is in a cell, and drawn only when told something. Lua works everything out;
// this page draws what it is told. `bay` names the dyno:
//   { type: 'cells', cells: [bay | false, ...] }                   which dyno each cell shows
//   { type: 'start', bay, n, mode, from, to, turbo, marks }        run number n begins: mode 'power' (a pull) or 'road'
//                                                                  (simulated, timed to each of `marks`, mph); the rpm a
//                                                                  pull's graph spans, the turbo's psi (0: none)
//   { type: 'live', bay, phase, gear, rpm, hp, tq, psi, n2o, mph, shake, has, points, times }   the reading now; phase
//                                                                  is spin, hold, build, pull, road, coast or crash (the
//                                                                  emergency stop: the car came off the rollers); mph a
//                                                                  road run's; shake: the car is wobbling on the rollers.
//                                                                  points: the run's curve from its point number `has` on
//                                                                  (0: the whole so far), left out when there is no more
//                                                                  of it; a pull's are [[rpm, hp, tq, psi, n2o], ...], a
//                                                                  road run's [[seconds, mph, n2o], ...]. times: a road
//                                                                  run's seconds to each mark (false: not reached yet)
//   { type: 'end', bay, n, finished, incomplete, crashed, points, peak }   run number n is over: its whole curve, and
//                                                                  peak { hp, hpRpm, tq, tqRpm, psi }, or a road run's
//                                                                  { times, top mph }; incomplete: it was stopped short,
//                                                                  its curve as far as it got; crashed: its car came off
//                                                                  the rollers
//   { type: 'clear', bay }                                         nothing to show
// The ECU tuner, a program drawn over a dyno's screen while someone tunes on it (client/dyno_ecu.lua). Lua keeps all of
// its state, its cursor and what is under the cursor (everything is in design px of the 1280 x 720 screen):
//   { type: 'tune', bay, open: true, car, maxPoints, layout, steps, sliders: [{ key, label, left, right, enabled, why,
//     words }] }                                                   the program up, laid out by `layout`; steps: a slider's
//                                                                  either side of its middle; words: what a slider shows
//                                                                  for each of them in place of its number ('20 psi')
//   { type: 'tune', bay, open: false }                             and gone: the screen as it was
//   { type: 'tuneState', bay, values, focus, hover, pressed, points, changes, over, dirty, status, view }   any of
//                                                                  these, merged: values { slider: -steps..steps }; focus,
//                                                                  hover and pressed a slider's key or a button's in
//                                                                  layout.buttons; points the tune's (not a number: being
//                                                                  worked out); changes [{ label, text, tone: good | bad |
//                                                                  even }], a line each; view 'run' shows the screen's run
//                                                                  under it; hints [{ key | pad | mouse, text }]: the keys
//                                                                  of the player tuning (their own screen only), in the
//                                                                  header or over the run
//   { type: 'tuneCurves', bay, rpm, stockHp, stockTq, tuneHp, tuneTq }   the preview: the pull without the tune
//                                                                  (dashed) and with it
//   { type: 'tuneCursor', bay, x, y, pad }                         the operator's pointer, moved alone (pad: whip's
//                                                                  circle, else an arrow)
// Until told, every cell is empty.
(function () {
    'use strict';

    // The page drawn at this many pixels to each of its own (?scale=, 1 to 2: Lua asks for more while a player tunes
    // close up). Everything is laid out in the page's own pixels and scaled as one; the graphs are drawn at the scale.
    const SCALE = (() => {
        const s = parseFloat(new URLSearchParams(location.search).get('scale'));
        return s >= 1 && s <= 2 ? s : 1;
    })();
    if (SCALE !== 1) {
        document.documentElement.style.width = `${1280 * SCALE}px`;
        document.documentElement.style.height = `${1080 * SCALE}px`;
        document.body.style.transformOrigin = '0 0';
        document.body.style.transform = `scale(${SCALE})`;
    }
    /** A canvas given SCALE pixels to each of its own, its size on the page kept: answers its context, drawn on in its
     *  own pixels. */
    function sharpen(canvas, w, h) {
        canvas.style.width = `${w}px`;
        canvas.style.height = `${h}px`;
        canvas.width = Math.round(w * SCALE);
        canvas.height = Math.round(h * SCALE);
        const ctx = canvas.getContext('2d');
        ctx.setTransform(SCALE, 0, 0, SCALE, 0, 0);
        return ctx;
    }

    const FONT = "'Rajdhani', sans-serif";
    const POWER = '#ffd200', TORQUE = '#22a8ee', BOOST = '#f0468c', NAVY = '#081a45';
    const GRID = 'rgba(255, 255, 255, 0.1)', AXIS = 'rgba(255, 255, 255, 0.36)', MID = '#9fb0d6', TEXT = '#f4f7ff';
    const NITROUS = 'rgba(180, 140, 255, 0.2)', NITROUS_TEXT = '#c9b0ff';
    const STATE = { spin: 'SPIN UP', hold: 'HOLD', build: 'SPOOLING', pull: 'PULL', road: 'ROAD RUN', coast: 'COAST', crash: 'E-STOP' };
    const ENDED = { done: true, incomplete: true, crashed: true };

    // each dyno's screen: what it runs (a pull or a road run), the graph's span, a road run's marks, the run so far (its
    // curve, and a road run's times), the finished one's curve and peaks (a road run's peaks: its times), the run before it
    const fresh = () => ({ mode: 'power', from: 2000, to: 8000, turbo: 0, marks: [], trace: [], times: [], curve: null, last: null, peak: null, lastPeak: null, live: null, state: 'ready' });
    const bays = {};
    const bayOf = (key) => bays[key] || (bays[key] = fresh());

    // the cells: each a copy of the screen, and of the tuner over it
    const template = document.getElementById('screen');
    const tuneTemplate = document.getElementById('tune');
    const views = Array.from(document.querySelectorAll('.cell')).map((cell) => {
        cell.appendChild(template.content.cloneNode(true));
        cell.appendChild(tuneTemplate.content.cloneNode(true));
        const q = (name) => cell.querySelector('.' + name);
        const canvas = q('plot');
        const prog = q('prog');
        const pq = (name) => prog.querySelector('.' + name);
        const W = canvas.width, H = canvas.height;
        return {
            cell, c: sharpen(canvas, W, H), W, H, mode: null,
            el: { screen: q('screen'), state: q('state'), hp: q('hp'), tq: q('tq'), psi: q('psi'), hpAt: q('hpAt'),
                  tqAt: q('tqAt'), psiAt: q('psiAt'), rpm: q('rpmValue'), rpmUnit: q('rpmUnit'), gear: q('gear'),
                  boost: q('boost'), nitrous: q('nitrous'), foot: q('foot'), hints: q('rhints'),
                  labels: [q('l1'), q('l2'), q('l3')], units: [q('u1'), q('u2'), q('u3')] },
            // the tuner: built from its layout when that changes (sig), its graph's context (pc, pw x ph), its buttons
            // and its rows with it; painted from its state after
            tune: { prog, appbar: pq('appbar'), car: pq('acar'), hints: pq('thints'), rows: pq('rows'), graph: pq('tgraph'),
                    plot: pq('tplot'),
                    meter: pq('meter'), fig: pq('mfig'), fill: pq('mfill'), zero: pq('mzero'), limit: pq('mlimit'),
                    changes: pq('tchanges'), status: pq('tstatus'), cursor: pq('cursor'), ring: pq('pcursor'),
                    sig: null, pc: null, pw: 0, ph: 0, buttons: [], rowEls: [] },
        };
    });
    let cells = views.map(() => false);

    const num = (v) => Math.round(v).toLocaleString('en-US');

    // ============================================================================
    // The graphs
    // ============================================================================
    // A plot's box `b` is { X0, X1, Y0, Y1 }, in its canvas' own pixels. A list of points has figures in each ([rpm, hp,
    // tq, ...]); `k` says which one.

    function topOf(v) {
        for (const top of [100, 150, 200, 300, 400, 500, 600, 800, 1000, 1200, 1500, 2000, 2500, 3000, 4000, 5000]) {
            if (v <= top * 0.92) return top;
        }
        return Math.ceil(v / 0.92 / 1000) * 1000;
    }

    function stepOf(top) {
        for (const step of [20, 25, 50, 100, 200, 250, 500, 1000]) {
            if (top / step <= 6) return step;
        }
        return 2000;
    }

    /** The boost axis' step, so that `lines` steps of it (the power axis' grid) hold `psi` with room over it. */
    function psiStepOf(psi, lines) {
        for (const step of [0.5, 1, 2, 2.5, 3, 4, 5, 6, 8, 10, 15, 20]) {
            if (psi <= step * lines * 0.92) return step;
        }
        return Math.ceil(psi / 0.92 / lines / 10) * 10;
    }

    /** The most of a figure in a list of points (none: 0), and the last one. */
    const most = (points, k) => (points || []).reduce((m, p) => Math.max(m, p[k]), 0);
    const lastOf = (points, k) => (points && points.length ? points[points.length - 1][k] : 0);

    /** A grid line, as wide as the context's lines are now. */
    function rule(c, x0, y0, x1, y1, colour) {
        c.beginPath(); c.moveTo(x0, y0); c.lineTo(x1, y1);
        c.strokeStyle = colour; c.stroke();
    }

    /** A line through a list, each of it at xAt(p, i) and yAt(p, i); dashed and see-through for what it is compared with. */
    function line(c, list, xAt, yAt, colour, width, dash = [], alpha = 1) {
        if (!list || list.length < 2) return;
        c.beginPath();
        list.forEach((p, i) => { if (i === 0) c.moveTo(xAt(p, i), yAt(p, i)); else c.lineTo(xAt(p, i), yAt(p, i)); });
        c.lineWidth = width; c.lineJoin = 'round'; c.lineCap = 'round';
        c.strokeStyle = colour; c.globalAlpha = alpha; c.setLineDash(dash);
        c.stroke();
        c.setLineDash([]); c.globalAlpha = 1;
    }

    function dot(c, x, y, colour, r = 10) {
        c.beginPath(); c.arc(x, y, r + 4, 0, Math.PI * 2); c.fillStyle = NAVY; c.fill();
        c.beginPath(); c.arc(x, y, r, 0, Math.PI * 2); c.fillStyle = colour; c.fill();
    }

    /** What `lines` draws kept to the box, with room for a line's width. */
    function clipped(c, b, lines) {
        c.save();
        c.beginPath(); c.rect(b.X0 - 2, b.Y0 - 16, b.X1 - b.X0 + 20, b.Y1 - b.Y0 + 18); c.clip();
        lines();
        c.restore();
    }

    /** Where the bottle was open in a run (figure `k`), shaded behind everything and named once. */
    function nitrousBands(c, b, points, k, xOf) {
        const bands = [];
        let open = null;
        for (const p of points) {
            if (p[k] && open === null) open = p[0];
            if (!p[k] && open !== null) { bands.push([open, p[0]]); open = null; }
        }
        if (open !== null) bands.push([open, lastOf(points, 0)]);
        if (!bands.length) return;
        c.fillStyle = NITROUS;
        for (const [from, to] of bands) c.fillRect(xOf(from), b.Y0, Math.max(3, xOf(to) - xOf(from)), b.Y1 - b.Y0);
        c.font = `700 22px ${FONT}`; c.textAlign = 'left'; c.textBaseline = 'top'; c.fillStyle = NITROUS_TEXT;
        c.fillText('NITROUS', Math.min(xOf(bands[0][0]) + 10, b.X1 - 100), b.Y0 + 8);
    }

    /** A road run's graph: speed against the seconds from the launch, the marks across it, the run before dashed. */
    function drawRoad(v, s) {
        const { c, W, H } = v;
        const now = s.curve || s.trace;
        const X0 = 104, X1 = W - 40, Y0 = 58, Y1 = H - 70, b = { X0, X1, Y0, Y1 };
        c.clearRect(0, 0, W, H);
        const longest = Math.max(lastOf(now, 0), lastOf(s.last, 0));
        let span = 10;
        for (const t of [10, 15, 20, 30, 40, 50, 60]) { span = t; if (longest <= t * 0.94) break; }
        const tStep = span <= 10 ? 1 : span <= 20 ? 2 : span <= 30 ? 5 : 10;
        const fastest = Math.max(most(now, 1), most(s.last, 1), 100);
        const top = fastest <= 110 ? 120 : fastest <= 128 ? 140 : Math.ceil(fastest / 0.92 / 20) * 20;
        const step = top <= 160 ? 20 : 40;
        const xOf = (t) => X0 + Math.min(t, span) / span * (X1 - X0);
        const yOf = (mph) => Y1 - Math.max(0, mph) / top * (Y1 - Y0);

        nitrousBands(c, b, now, 2, xOf);

        // grid and axes
        c.lineWidth = 2; c.lineCap = 'butt';
        c.font = `600 26px ${FONT}`; c.fillStyle = MID; c.textBaseline = 'middle'; c.textAlign = 'right';
        for (let mph = 0; mph <= top; mph += step) {
            const y = Math.round(yOf(mph)) + 1;
            rule(c, X0, y, X1, y, mph === 0 ? AXIS : GRID);
            c.fillText(num(mph), X0 - 16, y);
        }
        c.textAlign = 'left';
        c.fillText('mph', 14, Y0 - 32);
        c.textAlign = 'center';
        for (let t = 0; t <= span; t += tStep) {
            const x = Math.round(xOf(t)) + 1;
            if (t > 0) rule(c, x, Y0, x, Y1, GRID);
            c.fillText(String(t), x, Y1 + 34);
        }
        c.textAlign = 'left';
        c.fillText('s', 14, Y1 + 34);
        // it is worked out, not measured
        c.font = `600 20px ${FONT}`; c.textAlign = 'right'; c.fillStyle = MID;
        c.fillText('SIMULATED', X1, Y0 - 32);

        // the marks, across
        c.setLineDash([6, 10]);
        for (const mark of s.marks) {
            const y = Math.round(yOf(mark)) + 1;
            rule(c, X0, y, X1, y, AXIS);
        }
        c.setLineDash([]);

        const speed = (points, ...style) => line(c, points, (p) => xOf(p[0]), (p) => yOf(p[1]), POWER, ...style);
        clipped(c, b, () => {
            speed(s.last, 4, [16, 13], 0.55);
            speed(now, 6);
        });

        // each mark reached: a dot where the run crossed it, and its time beside it
        const times = timesOf(s);
        c.font = `700 30px ${FONT}`; c.textAlign = 'left'; c.textBaseline = 'top';
        s.marks.forEach((mark, i) => {
            const t = times[i];
            if (typeof t !== 'number') return;
            const x = xOf(t), y = yOf(mark);
            dot(c, x, y, POWER, 8);
            c.fillStyle = TEXT;
            c.fillText(`${t.toFixed(1)} s`, Math.min(x + 16, X1 - 70), y + 10);
        });
        if (!s.curve && s.trace.length) dot(c, xOf(lastOf(s.trace, 0)), yOf(lastOf(s.trace, 1)), POWER);
    }

    /** A dyno's graph, drawn into a cell's canvas. */
    function draw(v, s) {
        if (s.mode === 'road') return drawRoad(v, s);
        const { c, W, H } = v;
        const now = s.curve || s.trace;
        // boost has its own axis on the right, its numbers on the power axis' grid lines: drawn for a turbo car, or
        // once a run shows boost
        const psiMost = Math.max(most(now, 3), most(s.last, 3));
        const boosted = s.turbo > 0 || psiMost > 0.5;
        const X0 = 104, X1 = W - (boosted ? 78 : 40), Y0 = boosted ? 58 : 40, Y1 = H - 70, b = { X0, X1, Y0, Y1 };
        c.clearRect(0, 0, W, H);
        const top = topOf(Math.max(60, most(now, 1), most(now, 2), most(s.last, 1), most(s.last, 2)));
        const step = stepOf(top);
        const lines = Math.round(top / step);
        const psiStep = psiStepOf(Math.max(psiMost, s.turbo, 1), lines);
        const psiTop = psiStep * lines;
        const xOf = (rpm) => X0 + (rpm - s.from) / (s.to - s.from) * (X1 - X0);
        const yOf = (val) => Y1 - val / top * (Y1 - Y0);
        const yPsi = (psi) => Y1 - Math.max(0, psi) / psiTop * (Y1 - Y0);

        nitrousBands(c, b, now, 4, xOf);

        // grid and axes
        c.lineWidth = 2; c.lineCap = 'butt';
        c.font = `600 26px ${FONT}`; c.fillStyle = MID; c.textBaseline = 'middle'; c.textAlign = 'right';
        for (let k = 0; k <= lines; k++) {
            const val = k * step;
            const y = Math.round(yOf(val)) + 1;
            rule(c, X0, y, X1, y, val === 0 ? AXIS : GRID);
            c.fillStyle = MID; c.textAlign = 'right';
            c.fillText(num(val), X0 - 16, y);
            if (boosted) {
                c.fillStyle = BOOST; c.textAlign = 'left';
                c.fillText(String(+(k * psiStep).toFixed(1)), X1 + 14, y);
            }
        }
        if (boosted) {
            c.fillStyle = BOOST; c.textAlign = 'left';
            c.fillText('psi', X1 + 14, Y0 - 32);
        }
        c.fillStyle = MID;
        c.textAlign = 'center';
        const xStep = s.to - s.from > 9000 ? 2000 : 1000;
        for (let rpm = Math.ceil(s.from / xStep) * xStep; rpm <= s.to; rpm += xStep) {
            const x = Math.round(xOf(rpm)) + 1;
            rule(c, x, Y0, x, Y1, GRID);
            if (s.to - rpm >= xStep * 0.75 || rpm === s.to) c.fillText(num(rpm), x, Y1 + 34);   // clear of the limiter's
        }
        if (s.to % xStep !== 0) c.fillText(num(s.to), xOf(s.to), Y1 + 34);      // the limiter is always named
        c.textAlign = 'left';
        c.fillText('rpm', 14, Y1 + 34);

        const figure = (points, k, ...style) => line(c, points, (p) => xOf(p[0]), (p) => (k === 3 ? yPsi : yOf)(p[k]), ...style);
        clipped(c, b, () => {
            // the run before, dashed, under this one; boost thinner, under power and torque
            if (boosted) figure(s.last, 3, BOOST, 3, [12, 11], 0.55);
            figure(s.last, 2, TORQUE, 4, [16, 13], 0.55);
            figure(s.last, 1, POWER, 4, [16, 13], 0.55);
            if (boosted) figure(now, 3, BOOST, 4);
            figure(now, 2, TORQUE, 6);
            figure(now, 1, POWER, 6);
        });

        if (s.curve) {
            dot(c, xOf(s.peak.tqRpm), yOf(s.peak.tq), TORQUE);
            dot(c, xOf(s.peak.hpRpm), yOf(s.peak.hp), POWER);
        } else if (s.trace.length) {
            const head = s.trace[s.trace.length - 1];
            if (boosted) dot(c, xOf(head[0]), yPsi(head[3]), BOOST, 8);
            dot(c, xOf(head[0]), yOf(head[2]), TORQUE);
            dot(c, xOf(head[0]), yOf(head[1]), POWER);
        }
    }

    // ============================================================================
    // The readings down the side
    // ============================================================================

    // the side's labels and units for each kind of run
    const SIDE = {
        power: { labels: () => ['Power', 'Torque', 'Boost'], units: ['hp', 'lb-ft', 'psi'], foot: 'rpm' },
        road: { labels: (s) => s.marks.map((mark) => `0–${mark} mph`), units: ['s', 's', 's'], foot: 'mph' },
    };

    /** A road run's seconds to each mark: the finished run's, or this one's so far (not a number: not reached). */
    const timesOf = (s) => (s.curve ? s.peak.times : s.times);

    /** A road run's readings down the side: its time to each mark, as it reaches them. */
    function showRoad(v, s) {
        const el = v.el, times = timesOf(s);
        const values = [el.hp, el.tq, el.psi], ats = [el.hpAt, el.tqAt, el.psiAt];
        s.marks.forEach((_, i) => {
            const got = typeof times[i] === 'number';
            values[i].textContent = got ? times[i].toFixed(1) : '–';
            el.units[i].textContent = got ? 's' : '';
            ats[i].textContent = s.curve && !got ? 'not reached' : '';
        });
        if (s.curve && typeof times[times.length - 1] !== 'number') el.psiAt.textContent = `top ${num(s.peak.top)} mph`;
        el.rpm.textContent = num(s.live ? s.live.mph : 0);
    }

    /** A dyno's readings down the side of a cell. */
    function show(v, s) {
        const el = v.el, live = s.live, peak = s.peak;
        const ended = ENDED[s.state] === true;
        const done = ended && peak;
        // the emergency stop, and the sheet after it, in red; a wobble in amber
        const alarm = s.state === 'crash' || s.state === 'crashed';
        const shake = !ended && !alarm && live && live.shake;
        el.state.textContent = s.state === 'done' ? 'DONE' : s.state === 'incomplete' ? 'INCOMPLETE'
            : s.state === 'crashed' ? 'CRASHED' : shake ? 'UNSTABLE' : (STATE[s.state] || 'READY');
        el.state.className = 'state' + (s.state === 'done' ? ' done' : s.state === 'incomplete' ? ' cut'
            : alarm ? ' alarm' : shake ? ' warn' : STATE[s.state] ? ' go' : '');
        el.screen.classList.toggle('alarm', alarm);
        if (v.mode !== s.mode) {
            v.mode = s.mode;
            const side = SIDE[s.mode];
            el.screen.classList.toggle('road', s.mode === 'road');
            side.labels(s).forEach((text, i) => { el.labels[i].textContent = text; el.units[i].textContent = side.units[i]; });
            el.rpmUnit.textContent = side.foot;
            el.psiAt.textContent = '';
        }
        el.foot.style.visibility = live ? 'visible' : 'hidden';
        el.gear.textContent = live && live.gear ? `GEAR ${live.gear}` : '';
        el.nitrous.className = 'nitrous' + (live && live.n2o ? ' on' : '');
        if (s.mode === 'road') return showRoad(v, s);
        el.hp.textContent = num(done ? peak.hp : live ? live.hp : 0);
        el.tq.textContent = num(done ? peak.tq : live ? live.tq : 0);
        el.hpAt.textContent = done ? `at ${num(peak.hpRpm)} rpm` : '';
        el.tqAt.textContent = done ? `at ${num(peak.tqRpm)} rpm` : '';
        el.boost.className = 'tile boost' + (s.turbo > 0 ? '' : ' off');
        el.psi.textContent = (done ? peak.psi : live ? Math.max(0, live.psi) : 0).toFixed(1);
        el.rpm.textContent = num(live ? live.rpm : 0);
    }

    // ============================================================================
    // The ECU tuner
    // ============================================================================

    /** An element put where the layout has it: [left, top, width, height], or hidden when the layout leaves it out. */
    const place = (el, r) => {
        if (!r) { el.style.display = 'none'; return; }
        el.style.display = '';
        el.style.left = `${r[0]}px`; el.style.top = `${r[1]}px`; el.style.width = `${r[2]}px`; el.style.height = `${r[3]}px`;
    };
    const signed = (v) => (v > 0 ? `+${v}` : v < 0 ? `−${-v}` : '0');
    const signedPoints = (p) => {
        const n = Math.round(p * 10) / 10;
        return `${n > 0 ? '+' : n < 0 ? '−' : ''}${Math.abs(n).toFixed(1)}`;
    };
    const mk = (cls, parent) => { const e = document.createElement('div'); e.className = cls; parent.appendChild(e); return e; };

    /** A cell's tuner built for its layout and sliders: once, and again only when those change. */
    function buildTune(v, t) {
        const T = v.tune, L = t.layout;
        const sig = JSON.stringify([L, t.sliders]);
        if (T.sig === sig) return;
        T.sig = sig;
        place(T.appbar, L.header);
        place(T.graph, L.graph);
        place(T.meter, L.meter);
        place(T.changes, L.changes);
        place(T.status, L.status);
        T.buttons = Object.entries(L.buttons).map(([key, r]) => {
            const el = T.prog.querySelector('.btn.' + key);
            place(el, r);
            return { key, el };
        });
        T.pw = L.graph[2] - 4; T.ph = L.graph[3] - 4;
        T.pc = sharpen(T.plot, T.pw, T.ph);

        // each slider's row: its label and value, its track with a notch a step, its knob and fill, its two ends' names
        T.rows.textContent = '';
        T.rowEls = t.sliders.map((sl, i) => {
            const r = L.rows[i];
            const row = mk('abs row', T.rows);
            place(row, r);
            const w = r[2], dy = L.track.dy, h = L.track.h, middle = `${dy + h / 2}px`, under = `${dy + h + 8}px`;
            const label = mk('abs rlabel', row); label.textContent = sl.label;
            const value = mk('abs rvalue', row);
            const why = mk('abs rwhy', row); why.textContent = sl.why || '';
            const track = mk('abs rtrack', row);
            track.style.top = `${dy}px`; track.style.height = `${h}px`;
            for (let n = 0; n <= 2 * t.steps; n++) {
                const notch = mk('abs rnotch' + (n === t.steps ? ' mid' : ''), row);
                notch.style.left = `${n / (2 * t.steps) * w}px`; notch.style.top = middle;
            }
            const fill = mk('abs rfill', row); fill.style.top = middle;
            const knob = mk('abs rknob', row); knob.style.top = middle;
            const left = mk('abs rend', row); left.textContent = sl.left; left.style.left = '0px'; left.style.top = under;
            const right = mk('abs rend r', row); right.textContent = sl.right; right.style.right = '0px'; right.style.top = under;
            return { row, value, fill, knob, w };
        });
    }

    /** The preview: the car's pull without the tune (dashed) and with it, power and torque against the rpm. */
    function drawTuneGraph(v, t) {
        const { pc: c, pw: W, ph: H } = v.tune;
        c.clearRect(0, 0, W, H);
        const cv = t.curves && t.curves.rpm.length > 1 ? t.curves : null;
        const X0 = 54, X1 = W - 14, Y0 = 40, Y1 = H - 34;
        const top = topOf(Math.max(60, ...(cv ? [cv.stockHp, cv.stockTq, cv.tuneHp, cv.tuneTq].flat() : []))), step = stepOf(top);
        const from = cv ? cv.rpm[0] : 2000, to = cv ? Math.max(cv.rpm[cv.rpm.length - 1], from + 1000) : 8000;
        const xOf = (rpm) => X0 + (rpm - from) / (to - from) * (X1 - X0);
        const yOf = (val) => Y1 - val / top * (Y1 - Y0);

        // the legend, over the plot
        c.textBaseline = 'middle'; c.font = `700 18px ${FONT}`; c.textAlign = 'left';
        c.fillStyle = MID; c.fillText('PREVIEW', 14, 20);
        const key = (x, dash, text) => {
            c.lineWidth = 3; c.setLineDash(dash); rule(c, x, 20, x + 26, 20, TEXT); c.setLineDash([]);
            c.fillStyle = TEXT; c.fillText(text, x + 32, 20);
        };
        key(W - 210, [], 'TUNE');
        key(W - 112, [7, 6], 'STOCK');

        // grid and axes
        c.lineWidth = 1.5; c.font = `600 16px ${FONT}`; c.fillStyle = MID; c.textAlign = 'right';
        for (let val = 0; val <= top + 0.001; val += step) {
            const y = Math.round(yOf(val)) + 0.5;
            rule(c, X0, y, X1, y, val === 0 ? AXIS : GRID);
            c.fillText(num(val), X0 - 8, y);
        }
        c.textAlign = 'center';
        const xStep = to - from > 9000 ? 2000 : 1000;
        for (let rpm = Math.ceil(from / xStep) * xStep; rpm <= to; rpm += xStep) {
            const x = Math.round(xOf(rpm)) + 0.5;
            rule(c, x, Y0, x, Y1, GRID);
            if (to - rpm >= xStep * 0.6 || rpm === to) c.fillText(`${Math.round(rpm / 100) / 10}k`, x, Y1 + 18);
        }
        if (!cv) return;

        const figure = (vals, ...style) => line(c, vals, (_, i) => xOf(cv.rpm[i]), yOf, ...style);
        clipped(c, { X0, X1, Y0, Y1 }, () => {
            figure(cv.stockTq, TORQUE, 3, [10, 8], 0.6);
            figure(cv.stockHp, POWER, 3, [10, 8], 0.6);
            figure(cv.tuneTq, TORQUE, 4);
            figure(cv.tuneHp, POWER, 4);
        });
    }

    /** The keys of the player tuning, in a hint row: a keycap, the pad's button picture or the mouse with its left
     *  button lit each, then what it does. Only pictures of pad buttons by name. Built again only when they change; none
     *  hides the row. */
    const PAD_PICTURE = /^[a-z_]{1,12}$/;
    const LEFT_MOUSE = document.getElementById('lmb');
    function fillHints(el, hints) {
        const list = Array.isArray(hints) ? hints : [];
        const sig = JSON.stringify(list);
        if (el.dataset.sig === sig) return;
        el.dataset.sig = sig;
        el.textContent = '';
        for (const h of list) {
            const hint = document.createElement('span');
            hint.className = 'hint';
            if (h.mouse === 'left') {
                hint.appendChild(LEFT_MOUSE.content.cloneNode(true));
            } else if (typeof h.pad === 'string' && PAD_PICTURE.test(h.pad)) {
                const img = document.createElement('img');
                img.src = `../img/pad/${h.pad}.svg`;
                img.alt = h.pad.toUpperCase();
                hint.appendChild(img);
            } else {
                const kbd = document.createElement('kbd');
                kbd.textContent = String(h.key || '');
                hint.appendChild(kbd);
            }
            hint.append(String(h.text || ''));
            el.appendChild(hint);
        }
        el.classList.toggle('on', list.length > 0);
    }

    /** The operator's pointer, moved alone (it comes up to twenty times a second); none until told where it is. On a
     *  pad it is whip's circle, tightened over what it can press. */
    function placeCursor(v, t) {
        const { cursor: arrow, ring } = v.tune, at = t.cursor, pad = !!(at && at.pad);
        arrow.style.display = at && !pad ? 'block' : 'none';
        ring.style.display = pad ? 'block' : 'none';
        if (!at) return;
        if (pad) {
            ring.style.transform = `translate(${at.x}px, ${at.y}px)`;
            ring.classList.toggle('over', !!t.hover);
        } else {
            arrow.style.transform = `translate(${at.x - 3}px, ${at.y - 2}px)`;
        }
    }

    /** The points: a bar from -maxPoints to 2 x maxPoints, the limit marked. */
    function showMeter(T, t) {
        const limit = t.maxPoints, lo = -limit, hi = 2 * limit;
        const at = (g) => (Math.max(lo, Math.min(hi, g)) - lo) / (hi - lo) * 100;
        const points = typeof t.points === 'number' ? t.points : null;
        T.meter.className = 'abs meter' + (t.over === true ? ' over' : '');
        T.fig.textContent = points === null ? '…' : `${signedPoints(points)} of ${limit}`;
        T.zero.style.left = `${at(0)}%`;
        T.limit.style.left = `${at(limit)}%`;
        if (points === null) {
            T.fill.style.width = '0';
        } else {
            T.fill.className = 'mfill' + (points < 0 ? ' neg' : '');
            T.fill.style.left = `${Math.min(at(points), at(0))}%`;
            T.fill.style.width = `${Math.abs(at(points) - at(0))}%`;
        }
    }

    /** A cell's tuner painted from its dyno's state. */
    function showTune(v, t) {
        buildTune(v, t);
        const T = v.tune;
        T.car.textContent = t.car || '';
        fillHints(T.hints, t.hints);
        const st = (k) => (t.pressed === k ? ' pressed' : '') + (t.hover === k ? ' hover' : '') + (t.focus === k ? ' focus' : '');
        t.sliders.forEach((sl, i) => {
            const r = T.rowEls[i], val = t.values[sl.key] || 0;
            r.row.className = 'abs row' + (sl.enabled ? '' : ' off') + st(sl.key);
            r.value.textContent = sl.words ? sl.words[val + t.steps] : signed(val);
            r.value.className = 'abs rvalue' + (val === 0 ? ' zero' : '');
            const mid = r.w / 2, at = (val + t.steps) / (2 * t.steps) * r.w;
            r.knob.style.left = `${at}px`;
            r.fill.style.left = `${Math.min(mid, at)}px`;
            r.fill.style.width = `${Math.abs(at - mid)}px`;
        });
        for (const { key, el } of T.buttons) {
            const off = key === 'write' && (t.over === true || t.dirty !== true);
            el.className = `abs btn ${key}` + (off ? ' off' : st(key));
        }
        if (t.maxPoints > 0) showMeter(T, t);
        // what the tune changes, a line each, as Lua worked it out (kept while the next is worked out)
        const sigRows = JSON.stringify(t.changes || []);
        if (T.rowsSig !== sigRows) {
            T.rowsSig = sigRows;
            T.changes.textContent = '';
            for (const r of t.changes || []) {
                const row = mk('chg' + (r.tone === 'good' ? ' good' : r.tone === 'bad' ? ' bad' : ''), T.changes);
                const label = document.createElement('span'); label.className = 'clabel'; label.textContent = r.label;
                const text = document.createElement('span'); text.className = 'ctext'; text.textContent = r.text;
                row.append(label, text);
            }
        }
        T.status.textContent = t.status || '';
        T.status.className = 'abs tstatus' + (t.over === true ? ' over' : t.status && t.dirty === false ? ' ok' : '');
        drawTuneGraph(v, t);
        placeCursor(v, t);
    }

    /** Is a dyno's tuner up over its screen (open, and not showing the run under it)? */
    const tuneShown = (s) => !!(s && s.tune && s.tune.view !== 'run');

    /** A tuner message: its state kept on its dyno, merged. Answers whether the cells need painting. */
    function onTune(m, s) {
        const { type, bay, ...told } = m;
        if (type === 'tune') {
            // told again (a page just up is told everything twice more): what has changed since is kept
            s.tune = m.open ? Object.assign({ view: 'program', values: {} }, s.tune, told) : null;
            return true;
        }
        if (!s.tune) return false;
        if (type === 'tuneState') {
            Object.assign(s.tune, told);
            return true;
        }
        if (type === 'tuneCurves') {
            s.tune.curves = told;
            return true;
        }
        if (type === 'tuneCursor') s.tune.cursor = told;
        return false;
    }

    // ============================================================================
    // What Lua says
    // ============================================================================

    // a cell is drawn once a frame at most, and only when its dyno changed or it was given another
    const dirty = new Set();
    let due = false;
    function paint(key) {
        cells.forEach((k, i) => { if (key === undefined || k === key) dirty.add(i); });
        if (due) return;
        due = true;
        requestAnimationFrame(() => {
            due = false;
            for (const i of dirty) {
                const v = views[i], key = cells[i];
                if (!v) continue;
                v.cell.style.visibility = key ? 'visible' : 'hidden';
                if (!key) continue;
                const s = bayOf(key);
                // the tuner over the screen, or the screen itself (drawn again when the tuner shows it)
                const tuning = tuneShown(s);
                v.tune.prog.style.display = tuning ? 'block' : 'none';
                if (tuning) showTune(v, s.tune);
                else {
                    show(v, s); draw(v, s);
                    // a run the tuner started: its keys over the graph
                    fillHints(v.el.hints, s.tune && s.tune.view === 'run' ? s.tune.hints : null);
                }
            }
            dirty.clear();
        });
    }

    function onMessage(m) {
        if (!m || typeof m !== 'object') return;
        if (m.type === 'cells') {
            cells = views.map((_, i) => m.cells[i] || false);
            paint();
            return;
        }
        const key = m.bay;
        if (typeof key !== 'string') return;
        const s = bayOf(key);
        if (m.type.startsWith('tune')) {
            if (onTune(m, s)) { paint(key); return; }
            // the pointer alone: moved in every cell showing that dyno's tuner, nothing repainted
            if (m.type === 'tuneCursor' && tuneShown(s)) {
                views.forEach((v, i) => { if (cells[i] === key && v.tune.sig) placeCursor(v, s.tune); });
            }
            return;
        }
        if (m.type === 'start') {
            // told again (a page just up is told everything twice more): a run is begun once
            if (s.n === m.n) return;
            s.n = m.n;
            // the run before is drawn under this one only when it was the same kind
            if (m.mode !== s.mode) { s.curve = null; s.peak = null; s.last = null; s.lastPeak = null; }
            s.mode = m.mode; s.marks = m.marks || [];
            s.from = m.from; s.to = Math.max(m.to, m.from + 1000); s.turbo = m.turbo;
            if (s.curve) { s.last = s.curve; s.lastPeak = s.peak; }
            s.curve = null; s.peak = null; s.trace = []; s.times = []; s.live = null; s.state = m.mode === 'road' ? 'road' : 'spin';
        } else if (m.type === 'live') {
            s.live = m; s.state = m.phase;
            if (m.times) s.times = m.times;
            // more of the run's curve, after the points it has (one that missed some waits for the whole, told again)
            if (m.points && m.has <= s.trace.length) s.trace = s.trace.slice(0, m.has).concat(m.points);
        } else if (m.type === 'end') {
            // and ended once: a second end would take the run before it away
            if (s.endN === m.n) return;
            s.endN = m.n;
            s.live = null; s.trace = []; s.times = [];
            const short = m.crashed ? 'crashed' : 'incomplete';
            if (m.finished) {
                // played to its end, or stopped short: as far as it got, said to be incomplete
                s.curve = m.points; s.peak = m.peak; s.state = m.incomplete ? short : 'done';
            } else if (m.incomplete) {
                // stopped before its pull: nothing measured, and the run before stays dashed under it
                if (s.curve) { s.last = s.curve; s.lastPeak = s.peak; }
                s.curve = null; s.peak = null; s.state = short;
            } else {
                // stopped: the run before it comes back as the one shown
                s.curve = s.last; s.peak = s.lastPeak; s.last = null; s.lastPeak = null;
                s.state = s.curve ? 'done' : 'ready';
            }
        } else if (m.type === 'clear') {
            // the run's screen cleared: a tuner over it stays
            bays[key] = Object.assign(fresh(), { tune: s.tune });
        } else {
            return;
        }
        paint(key);
    }

    window.addEventListener('message', (e) => {
        let m = e.data;
        if (typeof m === 'string') { try { m = JSON.parse(m); } catch (err) { return; } }
        onMessage(m);
    });
    // the graph's labels are drawn in Rajdhani: once it has loaded, everything is drawn again in it
    if (document.fonts && document.fonts.load) {
        Promise.all([document.fonts.load("600 26px 'Rajdhani'"), document.fonts.load("700 22px 'Rajdhani'")])
            .then(() => paint(), () => paint());
    }
    paint();
})();
