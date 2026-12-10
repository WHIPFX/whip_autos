// The dyno's screens (client/dyno_screen.lua draws this page on the stands). One page for every dyno: an atlas of
// three cells, the first full size (1280 x 720) and two half size under it, each showing the dyno it is given. Each
// dyno's screen is kept whether or not it is in a cell, and drawn only when told something:
//   { type: 'cells', cells: [bay | false, ...] }                   which dyno each cell shows
//   { type: 'start', bay, mode, from, to, turbo }                  a run begins: mode 'power' (a pull) or 'road' (0-30,
//                                                                  0-60 and 0-100 mph, simulated); the rpm a pull's graph
//                                                                  spans, the turbo's psi (0: none)
//   { type: 'trace', bay, points }                                 the run so far: a pull's [[rpm, hp, tq, psi, n2o], ...],
//                                                                  a road run's [[seconds, mph, n2o], ...]
//   { type: 'live', bay, phase, gear, rpm, hp, tq, psi, n2o, mph, s, shake }   the reading now; phase is spin, hold,
//                                                                  build, pull, road, coast or crash (the emergency
//                                                                  stop: the car came off the rollers); mph and s
//                                                                  (seconds from the launch) a road run's; shake: the car
//                                                                  is wobbling on the rollers
//   { type: 'end', bay, finished, incomplete, crashed, curve, peak }   a pull is over: curve is [[rpm, hp, tq, psi, n2o],
//                                                                  ...], peak { hp, hpRpm, tq, tqRpm, psi }; incomplete:
//                                                                  it was stopped short, its curve as far as its pull
//                                                                  got; crashed: its car came off the rollers
//   { type: 'end', bay, finished, incomplete, points, road }       a road run is over: its readings, and road { times:
//                                                                  [0-30, 0-60, 0-100 seconds | false], top mph, psi }
//   { type: 'clear', bay }                                         nothing to show
// The ECU tuner, a program drawn over a dyno's screen while someone tunes on it (client/dyno_ecu.lua). Lua keeps all of
// its state, its cursor and what is under the cursor; this page only paints what it is told (key, or bay, names the
// dyno; everything is in design px of the 1280 x 720 screen):
//   { type: 'tune', key, open: true, car, maxPoints, layout, sliders: [{ key, label, left, right, enabled, why }] }
//                                                                  the program up, laid out by `layout`
//   { type: 'tune', key, open: false }                             and gone: the screen as it was
//   { type: 'tuneState', key, values, focus, hover, pressed, points, changes, over, dirty, status, view }   any of
//                                                                  these, merged: values { slider: -10..10 }; focus,
//                                                                  hover and pressed a slider's key or a button ('reset',
//                                                                  'exit', 'run', 'write'); points the tune's (not a
//                                                                  number: being worked out); changes [{ label, text,
//                                                                  tone: good | bad | even }], a line each under the
//                                                                  points; labels { slider: words } shown in place of
//                                                                  a slider's number ('20 psi'); view 'run' shows the
//                                                                  screen's run under it
//   { type: 'tuneCurves', key, rpm, stockHp, stockTq, tuneHp, tuneTq }   the preview: the pull without the tune
//                                                                  (dashed) and with it
//   { type: 'tuneCursor', key, x, y }                              the operator's pointer (x null: hidden); moved alone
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
    const TRACE_MAX = 900;       // points of the run kept while it runs
    const MARKS = [30, 60, 100]; // a road run's, mph

    // each dyno's screen: what it runs (a pull or a road run), the graph's span, the run so far, the finished one (a
    // pull's curve and peaks, or a road run's readings and times), the run before it
    const fresh = () => ({ mode: 'power', from: 2000, to: 8000, turbo: 0, trace: [], curve: null, last: null, peak: null, lastPeak: null, live: null, state: 'ready' });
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
        const tplot = pq('tplot');
        const W = canvas.width, H = canvas.height;
        return {
            cell, canvas, c: sharpen(canvas, W, H), W, H, mode: null,
            el: { screen: q('screen'), state: q('state'), hp: q('hp'), tq: q('tq'), psi: q('psi'), hpAt: q('hpAt'),
                  tqAt: q('tqAt'), psiAt: q('psiAt'), rpm: q('rpmValue'), rpmUnit: q('rpmUnit'), gear: q('gear'),
                  boost: q('boost'), nitrous: q('nitrous'), foot: q('foot'),
                  labels: [q('l1'), q('l2'), q('l3')], units: [q('u1'), q('u2'), q('u3')] },
            // the tuner: built from its layout when that changes (tuneSig), painted from its state after
            tune: { prog, win: pq('win'), title: pq('wtitle'), rows: pq('rows'), graph: pq('tgraph'), plot: tplot,
                    pc: tplot.getContext('2d'), meter: pq('meter'), fig: pq('mfig'), fill: pq('mfill'), zero: pq('mzero'),
                    limit: pq('mlimit'), changes: pq('tchanges'), status: pq('tstatus'), taskbar: pq('taskbar'),
                    clock: pq('clock'),
                    cursor: pq('cursor'), buttons: { reset: pq('reset'), exit: pq('exit'), run: pq('run'), write: pq('write') },
                    rowEls: [], sig: null },
        };
    });
    let cells = views.map(() => false);

    const num = (v) => Math.round(v).toLocaleString('en-US');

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

    /** The most power or torque in a list of points. */
    function most(points) {
        let m = 0;
        for (const p of points || []) m = Math.max(m, p[1], p[2]);
        return m;
    }

    /** The most boost in a list of points, psi. */
    function mostPsi(points) {
        let m = 0;
        for (const p of points || []) m = Math.max(m, p[3] || 0);
        return m;
    }

    /** The boost axis' step, so that `lines` steps of it (the power axis' grid) hold `psi` with room over it. */
    function psiStepOf(psi, lines) {
        for (const step of [0.5, 1, 2, 2.5, 3, 4, 5, 6, 8, 10, 15, 20]) {
            if (psi <= step * lines * 0.92) return step;
        }
        return Math.ceil(psi / 0.92 / lines / 10) * 10;
    }

    /** A road run's seconds to each mark, read off its readings ([[s, mph, n2o], ...]); null for a mark not reached. */
    function markTimes(points) {
        return MARKS.map((mark) => {
            for (let i = 0; i < points.length; i++) {
                if (points[i][1] < mark) continue;
                if (i === 0) return points[0][0];
                const a = points[i - 1], b = points[i];
                return a[0] + (b[0] - a[0]) * (mark - a[1]) / Math.max(0.001, b[1] - a[1]);
            }
            return null;
        });
    }

    const lastOf = (points, k) => (points && points.length ? points[points.length - 1][k] : 0);
    const mostOf = (points, k) => { let m = 0; for (const p of points || []) m = Math.max(m, p[k]); return m; };

    /** A road run's graph: speed against the seconds from the launch, the marks across it, the run before dashed. */
    function drawRoad(v, s) {
        const { c, W, H } = v;
        const now = s.curve || s.trace;
        const X0 = 104, X1 = W - 40, Y0 = 58, Y1 = H - 70;
        c.clearRect(0, 0, W, H);
        const longest = Math.max(lastOf(now, 0), lastOf(s.last, 0));
        let span = 10;
        for (const t of [10, 15, 20, 30, 40, 50, 60]) { span = t; if (longest <= t * 0.94) break; }
        const tStep = span <= 10 ? 1 : span <= 20 ? 2 : span <= 30 ? 5 : 10;
        const fastest = Math.max(mostOf(now, 1), mostOf(s.last, 1), 100);
        const top = fastest <= 110 ? 120 : fastest <= 128 ? 140 : Math.ceil(fastest / 0.92 / 20) * 20;
        const step = top <= 160 ? 20 : 40;
        const xOf = (t) => X0 + Math.min(t, span) / span * (X1 - X0);
        const yOf = (mph) => Y1 - Math.max(0, mph) / top * (Y1 - Y0);

        // where the bottle was open, behind everything
        let open = null, first = null;
        const band = (a, b) => {
            c.fillStyle = NITROUS; c.fillRect(xOf(a), Y0, Math.max(3, xOf(b) - xOf(a)), Y1 - Y0);
            if (first === null) first = a;
        };
        for (const p of now) {
            if (p[2] && open === null) open = p[0];
            if (!p[2] && open !== null) { band(open, p[0]); open = null; }
        }
        if (open !== null && now.length) band(open, lastOf(now, 0));
        if (first !== null) {
            c.font = `700 22px ${FONT}`; c.textAlign = 'left'; c.textBaseline = 'top'; c.fillStyle = NITROUS_TEXT;
            c.fillText('NITROUS', Math.min(xOf(first) + 10, X1 - 100), Y0 + 8);
        }

        // grid and axes
        c.lineWidth = 2; c.lineCap = 'butt';
        c.font = `600 26px ${FONT}`; c.fillStyle = MID; c.textBaseline = 'middle'; c.textAlign = 'right';
        for (let mph = 0; mph <= top; mph += step) {
            const y = Math.round(yOf(mph)) + 1;
            c.beginPath(); c.moveTo(X0, y); c.lineTo(X1, y);
            c.strokeStyle = mph === 0 ? AXIS : GRID; c.stroke();
            c.fillText(num(mph), X0 - 16, y);
        }
        c.textAlign = 'left';
        c.fillText('mph', 14, Y0 - 32);
        c.textAlign = 'center';
        for (let t = 0; t <= span; t += tStep) {
            const x = Math.round(xOf(t)) + 1;
            if (t > 0) { c.beginPath(); c.moveTo(x, Y0); c.lineTo(x, Y1); c.strokeStyle = GRID; c.stroke(); }
            c.fillText(String(t), x, Y1 + 34);
        }
        c.textAlign = 'left';
        c.fillText('s', 14, Y1 + 34);
        // it is worked out, not measured
        c.font = `600 20px ${FONT}`; c.textAlign = 'right'; c.fillStyle = MID;
        c.fillText('SIMULATED', X1, Y0 - 32);

        // the marks, across
        c.setLineDash([6, 10]); c.strokeStyle = AXIS; c.lineWidth = 2;
        for (const mark of MARKS) {
            const y = Math.round(yOf(mark)) + 1;
            c.beginPath(); c.moveTo(X0, y); c.lineTo(X1, y); c.stroke();
        }
        c.setLineDash([]);

        const line = (points, width, dash, alpha) => {
            if (!points || points.length < 2) return;
            c.beginPath();
            points.forEach((p, i) => { if (i === 0) c.moveTo(xOf(p[0]), yOf(p[1])); else c.lineTo(xOf(p[0]), yOf(p[1])); });
            c.lineWidth = width; c.lineJoin = 'round'; c.lineCap = 'round';
            c.strokeStyle = POWER; c.globalAlpha = alpha; c.setLineDash(dash);
            c.stroke();
            c.setLineDash([]); c.globalAlpha = 1;
        };
        const dot = (x, y, r = 10) => {
            c.beginPath(); c.arc(x, y, r + 4, 0, Math.PI * 2); c.fillStyle = NAVY; c.fill();
            c.beginPath(); c.arc(x, y, r, 0, Math.PI * 2); c.fillStyle = POWER; c.fill();
        };

        c.save();
        c.beginPath(); c.rect(X0 - 2, Y0 - 16, X1 - X0 + 20, Y1 - Y0 + 18); c.clip();
        line(s.last, 4, [16, 13], 0.55);
        line(now, 6, [], 1);
        c.restore();

        // each mark reached: a dot where the run crossed it, and its time beside it
        const times = s.curve && s.peak ? s.peak.times : markTimes(now);
        c.font = `700 30px ${FONT}`; c.textAlign = 'left'; c.textBaseline = 'top';
        MARKS.forEach((mark, i) => {
            const t = times[i];
            if (t === null || t === false || t === undefined) return;
            const x = xOf(t), y = yOf(mark);
            dot(x, y, 8);
            c.fillStyle = TEXT;
            c.fillText(`${t.toFixed(1)} s`, Math.min(x + 16, X1 - 70), y + 10);
        });
        if (!s.curve && s.trace.length) {
            const head = s.trace[s.trace.length - 1];
            dot(xOf(head[0]), yOf(head[1]));
        }
    }

    /** A dyno's graph, drawn into a cell's canvas. */
    function draw(v, s) {
        if (s.mode === 'road') return drawRoad(v, s);
        const { c, W, H } = v;
        const now = s.curve || s.trace;
        // boost has its own axis on the right, its numbers on the power axis' grid lines: drawn for a turbo car, or
        // once a run shows boost
        const psiMost = Math.max(mostPsi(now), mostPsi(s.last));
        const boosted = s.turbo > 0 || psiMost > 0.5;
        const X0 = 104, X1 = W - (boosted ? 78 : 40), Y0 = boosted ? 58 : 40, Y1 = H - 70;
        c.clearRect(0, 0, W, H);
        const top = topOf(Math.max(60, most(now), most(s.last)));
        const step = stepOf(top);
        const lines = Math.round(top / step);
        const psiStep = psiStepOf(Math.max(psiMost, s.turbo || 0, 1), lines);
        const psiTop = psiStep * lines;
        const xOf = (rpm) => X0 + (rpm - s.from) / (s.to - s.from) * (X1 - X0);
        const yOf = (val) => Y1 - val / top * (Y1 - Y0);
        const yPsi = (psi) => Y1 - Math.max(0, psi) / psiTop * (Y1 - Y0);

        // where the bottle was open, behind everything
        let open = null;
        const bands = [];
        for (const p of now) {
            if (p[4] && open === null) open = p[0];
            if (!p[4] && open !== null) { bands.push([open, p[0]]); open = null; }
        }
        if (open !== null && now.length) bands.push([open, now[now.length - 1][0]]);
        for (const [a, b] of bands) {
            c.fillStyle = NITROUS;
            c.fillRect(xOf(a), Y0, Math.max(3, xOf(b) - xOf(a)), Y1 - Y0);
        }
        if (bands.length) {
            c.font = `700 22px ${FONT}`; c.textAlign = 'left'; c.textBaseline = 'top'; c.fillStyle = NITROUS_TEXT;
            c.fillText('NITROUS', Math.min(xOf(bands[0][0]) + 10, X1 - 100), Y0 + 8);
        }

        // grid and axes
        c.lineWidth = 2; c.lineCap = 'butt';
        c.font = `600 26px ${FONT}`; c.fillStyle = MID; c.textBaseline = 'middle'; c.textAlign = 'right';
        for (let k = 0; k <= lines; k++) {
            const val = k * step;
            const y = Math.round(yOf(val)) + 1;
            c.beginPath(); c.moveTo(X0, y); c.lineTo(X1, y);
            c.strokeStyle = val === 0 ? AXIS : GRID; c.stroke();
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
            c.beginPath(); c.moveTo(x, Y0); c.lineTo(x, Y1);
            c.strokeStyle = GRID; c.stroke();
            if (s.to - rpm >= xStep * 0.75 || rpm === s.to) c.fillText(num(rpm), x, Y1 + 34);   // clear of the limiter's
        }
        if (s.to % xStep !== 0) c.fillText(num(s.to), xOf(s.to), Y1 + 34);      // the limiter is always named
        c.textAlign = 'left';
        c.fillText('rpm', 14, Y1 + 34);

        const line = (points, k, colour, width, dash, alpha) => {
            if (!points || points.length < 2) return;
            const yAt = k === 3 ? yPsi : yOf;
            c.beginPath();
            points.forEach((p, i) => { if (i === 0) c.moveTo(xOf(p[0]), yAt(p[k])); else c.lineTo(xOf(p[0]), yAt(p[k])); });
            c.lineWidth = width; c.lineJoin = 'round'; c.lineCap = 'round';
            c.strokeStyle = colour; c.globalAlpha = alpha; c.setLineDash(dash);
            c.stroke();
            c.setLineDash([]); c.globalAlpha = 1;
        };
        const dot = (x, y, colour, r = 10) => {
            c.beginPath(); c.arc(x, y, r + 4, 0, Math.PI * 2); c.fillStyle = NAVY; c.fill();
            c.beginPath(); c.arc(x, y, r, 0, Math.PI * 2); c.fillStyle = colour; c.fill();
        };

        c.save();
        c.beginPath(); c.rect(X0 - 2, Y0 - 16, X1 - X0 + 20, Y1 - Y0 + 18); c.clip();
        // the run before, dashed, under this one; boost thinner, under power and torque
        if (boosted) line(s.last, 3, BOOST, 3, [12, 11], 0.55);
        line(s.last, 2, TORQUE, 4, [16, 13], 0.55);
        line(s.last, 1, POWER, 4, [16, 13], 0.55);
        if (boosted) line(now, 3, BOOST, 4, [], 1);
        line(now, 2, TORQUE, 6, [], 1);
        line(now, 1, POWER, 6, [], 1);
        c.restore();

        if (s.curve && s.peak) {
            dot(xOf(s.peak.tqRpm), yOf(s.peak.tq), TORQUE);
            dot(xOf(s.peak.hpRpm), yOf(s.peak.hp), POWER);
        } else if (s.trace.length) {
            const head = s.trace[s.trace.length - 1];
            if (boosted) dot(xOf(head[0]), yPsi(head[3]), BOOST, 8);
            dot(xOf(head[0]), yOf(head[2]), TORQUE);
            dot(xOf(head[0]), yOf(head[1]), POWER);
        }
    }

    // the side's labels and units for each kind of run
    const SIDE = {
        power: { labels: ['Power', 'Torque', 'Boost'], units: ['hp', 'lb-ft', 'psi'], foot: 'rpm' },
        road: { labels: ['0–30 mph', '0–60 mph', '0–100 mph'], units: ['s', 's', 's'], foot: 'mph' },
    };

    /** A road run's readings down the side: its time to each mark, as it reaches them. */
    function showRoad(v, s) {
        const el = v.el, live = s.live;
        const ended = ENDED[s.state] === true;
        const summary = s.curve && s.peak ? s.peak : null;
        const times = summary ? summary.times : markTimes(s.trace);
        const values = [el.hp, el.tq, el.psi], ats = [el.hpAt, el.tqAt, el.psiAt];
        times.forEach((t, i) => {
            const got = typeof t === 'number';
            values[i].textContent = got ? t.toFixed(1) : '–';
            el.units[i].textContent = got ? 's' : '';
            ats[i].textContent = ended && summary && !got ? 'not reached' : '';
        });
        if (summary && typeof summary.times[2] !== 'number') el.psiAt.textContent = `top ${num(summary.top)} mph`;
        el.rpm.textContent = num(live ? live.mph : 0);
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
            const side = SIDE[s.mode] || SIDE.power;
            el.screen.classList.toggle('road', s.mode === 'road');
            side.labels.forEach((text, i) => { el.labels[i].textContent = text; el.units[i].textContent = side.units[i]; });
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

    const STEPS = 10;    // a slider's steps either side of its middle
    const BUTTONS = ['reset', 'exit', 'run', 'write'];
    const rect = (r) => (Array.isArray(r) && r.length === 4 && r.every((n) => typeof n === 'number') ? r : null);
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

    /** A tuner's layout, from what Lua sent: the parts it names, each checked. */
    function layoutOf(t) {
        const l = t.layout || {};
        const track = l.track && typeof l.track.dy === 'number' && typeof l.track.h === 'number' ? l.track : { dy: 40, h: 20 };
        const b = l.buttons || {};
        return {
            window: rect(l.window), rows: Array.isArray(l.rows) ? l.rows.map(rect) : [], track,
            graph: rect(l.graph), meter: rect(l.meter), changes: rect(l.changes), status: rect(l.status),
            taskbar: rect(l.taskbar),
            buttons: { reset: rect(b.reset), exit: rect(b.exit), run: rect(b.run), write: rect(b.write) },
        };
    }

    /** A cell's tuner built for its layout and sliders: once, and again only when those change. */
    function buildTune(v, t) {
        const T = v.tune;
        const sig = JSON.stringify([t.layout, t.sliders]);
        if (T.sig === sig) return;
        T.sig = sig;
        const L = layoutOf(t);
        T.L = L;
        place(T.win, L.window);
        place(T.graph, L.graph);
        place(T.meter, L.meter);
        place(T.changes, L.changes);
        place(T.status, L.status);
        place(T.taskbar, L.taskbar);
        for (const k of BUTTONS) place(T.buttons[k], L.buttons[k]);
        if (L.graph) {
            T.pw = L.graph[2] - 4; T.ph = L.graph[3] - 4;
            T.pc = sharpen(T.plot, T.pw, T.ph);
        }

        // each slider's row: its label and value, its track with a notch a step, its knob and fill, its two ends' names
        T.rows.textContent = '';
        T.rowEls = (t.sliders || []).map((sl, i) => {
            const r = L.rows[i];
            const row = mk('abs row', T.rows);
            place(row, r);
            if (!r) return null;
            const w = r[2], dy = L.track.dy, h = L.track.h;
            const label = mk('abs rlabel', row); label.textContent = sl.label || sl.key || '';
            const value = mk('abs rvalue', row);
            const why = mk('abs rwhy', row); why.textContent = sl.why || '';
            const track = mk('abs rtrack', row);
            track.style.top = `${dy}px`; track.style.height = `${h}px`;
            for (let n = 0; n <= 2 * STEPS; n++) {
                const notch = mk('abs rnotch' + (n === STEPS ? ' mid' : ''), row);
                const nh = n === STEPS ? 30 : 8;
                notch.style.left = `${n / (2 * STEPS) * w}px`;
                notch.style.top = `${dy + (h - nh) / 2}px`;
            }
            const fill = mk('abs rfill', row);
            fill.style.top = `${dy + h / 2 - 4}px`; fill.style.height = '8px';
            const knob = mk('abs rknob', row);
            knob.style.top = `${dy + h / 2 - 15}px`;
            const left = mk('abs rend', row); left.textContent = sl.left || '';
            left.style.left = '0px'; left.style.top = `${dy + h + 8}px`;
            const right = mk('abs rend r', row); right.textContent = sl.right || '';
            right.style.right = '0px'; right.style.top = `${dy + h + 8}px`;
            return { key: sl.key, row, value, fill, knob, w };
        });
        T.cursorAt = null;
    }

    /** The preview: the car's pull without the tune (dashed) and with it, power and torque against the rpm. */
    function drawTuneGraph(v, t) {
        const T = v.tune, c = T.pc, W = T.pw || T.plot.width, H = T.ph || T.plot.height;
        c.clearRect(0, 0, W, H);
        const cv = t.curves;
        const X0 = 54, X1 = W - 14, Y0 = 40, Y1 = H - 34;
        const ok = cv && Array.isArray(cv.rpm) && cv.rpm.length > 1;
        const lists = ok ? [cv.stockHp, cv.stockTq, cv.tuneHp, cv.tuneTq].filter(Array.isArray) : [];
        let m = 60;
        for (const list of lists) for (const n of list) if (typeof n === 'number') m = Math.max(m, n);
        const top = topOf(m), step = stepOf(top);
        const from = ok ? cv.rpm[0] : 2000, to = ok ? Math.max(cv.rpm[cv.rpm.length - 1], from + 1000) : 8000;
        const xOf = (rpm) => X0 + (rpm - from) / (to - from) * (X1 - X0);
        const yOf = (val) => Y1 - val / top * (Y1 - Y0);

        // the legend, over the plot
        c.textBaseline = 'middle'; c.font = `700 18px ${FONT}`; c.textAlign = 'left';
        c.fillStyle = MID; c.fillText('PREVIEW', 14, 20);
        const key = (x, dash, text) => {
            c.beginPath(); c.moveTo(x, 20); c.lineTo(x + 26, 20);
            c.lineWidth = 3; c.strokeStyle = TEXT; c.setLineDash(dash); c.stroke(); c.setLineDash([]);
            c.fillStyle = TEXT; c.fillText(text, x + 32, 20);
        };
        key(W - 210, [], 'TUNE');
        key(W - 112, [7, 6], 'STOCK');

        // grid and axes
        c.lineWidth = 1.5; c.font = `600 16px ${FONT}`; c.fillStyle = MID; c.textAlign = 'right';
        for (let val = 0; val <= top + 0.001; val += step) {
            const y = Math.round(yOf(val)) + 0.5;
            c.beginPath(); c.moveTo(X0, y); c.lineTo(X1, y);
            c.strokeStyle = val === 0 ? AXIS : GRID; c.stroke();
            c.fillText(num(val), X0 - 8, y);
        }
        c.textAlign = 'center';
        const xStep = to - from > 9000 ? 2000 : 1000;
        for (let rpm = Math.ceil(from / xStep) * xStep; rpm <= to; rpm += xStep) {
            const x = Math.round(xOf(rpm)) + 0.5;
            c.beginPath(); c.moveTo(x, Y0); c.lineTo(x, Y1); c.strokeStyle = GRID; c.stroke();
            if (to - rpm >= xStep * 0.6 || rpm === to) c.fillText(`${Math.round(rpm / 100) / 10}k`, x, Y1 + 18);
        }
        if (!ok) return;

        const line = (vals, colour, width, dash, alpha) => {
            if (!Array.isArray(vals) || vals.length < 2) return;
            c.beginPath();
            let started = false;
            cv.rpm.forEach((rpm, i) => {
                const val = vals[i];
                if (typeof val !== 'number' || typeof rpm !== 'number') return;
                if (!started) { c.moveTo(xOf(rpm), yOf(val)); started = true; } else c.lineTo(xOf(rpm), yOf(val));
            });
            c.lineWidth = width; c.lineJoin = 'round'; c.lineCap = 'round';
            c.strokeStyle = colour; c.globalAlpha = alpha; c.setLineDash(dash);
            c.stroke();
            c.setLineDash([]); c.globalAlpha = 1;
        };
        c.save();
        c.beginPath(); c.rect(X0 - 2, Y0 - 8, X1 - X0 + 10, Y1 - Y0 + 10); c.clip();
        line(cv.stockTq, TORQUE, 3, [10, 8], 0.6);
        line(cv.stockHp, POWER, 3, [10, 8], 0.6);
        line(cv.tuneTq, TORQUE, 4, [], 1);
        line(cv.tuneHp, POWER, 4, [], 1);
        c.restore();
    }

    /** The operator's pointer, moved alone (it comes up to twenty times a second). */
    function placeCursor(v, t) {
        const T = v.tune, at = t.cursor;
        const shown = at && typeof at.x === 'number' && typeof at.y === 'number';
        T.cursor.style.display = shown ? 'block' : 'none';
        if (shown) T.cursor.style.transform = `translate(${at.x - 3}px, ${at.y - 2}px)`;
    }

    const clockText = () => {
        const d = new Date();
        return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
    };

    /** A cell's tuner painted from its dyno's state. */
    function showTune(v, t) {
        buildTune(v, t);
        const T = v.tune;
        T.title.innerHTML = '';
        T.title.append('WHIPLASH ', Object.assign(document.createElement('b'), { textContent: 'ECU' }), ' TUNER',
            t.car ? ` — ${t.car}` : '');
        const values = t.values || {};
        const st = (k) => (t.pressed === k ? ' pressed' : '') + (t.hover === k ? ' hover' : '') + (t.focus === k ? ' focus' : '');
        (t.sliders || []).forEach((sl, i) => {
            const r = T.rowEls[i];
            if (!r) return;
            const raw = Number(values[sl.key]);
            const val = Number.isFinite(raw) ? Math.max(-STEPS, Math.min(STEPS, Math.round(raw))) : 0;
            r.row.className = 'abs row' + (sl.enabled === false ? ' off' : '') + st(sl.key);
            const words = t.labels && typeof t.labels[sl.key] === 'string' ? t.labels[sl.key] : null;
            r.value.textContent = words || signed(val);
            r.value.className = 'abs rvalue' + (val === 0 ? ' zero' : '');
            const mid = r.w / 2, at = (val + STEPS) / (2 * STEPS) * r.w;
            r.knob.style.left = `${at}px`;
            r.fill.style.left = `${Math.min(mid, at)}px`;
            r.fill.style.width = `${Math.abs(at - mid)}px`;
        });
        for (const k of BUTTONS) {
            const off = k === 'write' && (t.over === true || t.dirty !== true);
            T.buttons[k].className = `abs btn ${k}` + (off ? ' off' : st(k));
        }

        // the points: a bar from -most to 2 x most, the limit marked
        const most = typeof t.maxPoints === 'number' && t.maxPoints > 0 ? t.maxPoints : 5;
        const lo = -most, hi = 2 * most;
        const xAt = (g) => `${(Math.max(lo, Math.min(hi, g)) - lo) / (hi - lo) * 100}%`;
        const points = typeof t.points === 'number' ? t.points : null;
        T.meter.className = 'abs meter' + (t.over === true ? ' over' : '');
        T.fig.textContent = points === null ? '…' : `${signedPoints(points)} of ${most}`;
        T.zero.style.left = xAt(0);
        T.limit.style.left = xAt(most);
        if (points === null) {
            T.fill.style.width = '0';
        } else {
            T.fill.className = 'mfill' + (points < 0 ? ' neg' : '');
            T.fill.style.left = points < 0 ? xAt(points) : xAt(0);
            T.fill.style.width = `${Math.abs(parseFloat(xAt(points)) - parseFloat(xAt(0)))}%`;
        }
        // what the tune changes, a line each, as Lua worked it out (kept while the next is worked out)
        const rows = Array.isArray(t.changes) ? t.changes : [];
        const sigRows = JSON.stringify(rows);
        if (T.rowsSig !== sigRows) {
            T.rowsSig = sigRows;
            T.changes.textContent = '';
            for (const r of rows.slice(0, 8)) {
                const line = mk('chg' + (r.tone === 'good' ? ' good' : r.tone === 'bad' ? ' bad' : ''), T.changes);
                const label = document.createElement('span'); label.className = 'clabel'; label.textContent = String(r.label || '');
                const text = document.createElement('span'); text.className = 'ctext'; text.textContent = String(r.text || '');
                line.append(label, text);
            }
        }
        T.status.textContent = t.status || '';
        T.status.className = 'abs tstatus' + (t.over === true ? ' over' : t.status && t.dirty === false ? ' ok' : '');
        T.clock.textContent = clockText();
        drawTuneGraph(v, t);
        placeCursor(v, t);
    }

    /** Is a dyno's tuner up over its screen (open, and not showing the run under it)? */
    const tuneShown = (s) => !!(s && s.tune && s.tune.open && s.tune.view !== 'run');

    // the taskbar's clock, on the minute, in any cell showing the tuner
    setInterval(() => {
        const text = clockText();
        views.forEach((v, i) => { if (cells[i] && tuneShown(bays[cells[i]])) v.tune.clock.textContent = text; });
    }, 30000);

    /** A tuner message: its state kept on its dyno, merged. Answers whether the cells need painting. */
    function onTune(m, s) {
        if (m.type === 'tune') {
            if (m.open === true) {
                const keep = s.tune && s.tune.open ? s.tune : {};
                s.tune = Object.assign({}, keep, {
                    open: true, car: typeof m.car === 'string' ? m.car : '', maxPoints: m.maxPoints, layout: m.layout,
                    sliders: Array.isArray(m.sliders) ? m.sliders : [], view: keep.view || 'program',
                    values: keep.values || {},
                });
            } else {
                s.tune = null;
            }
            return true;
        }
        if (!s.tune || !s.tune.open) return false;
        const t = s.tune;
        if (m.type === 'tuneState') {
            if (m.values && typeof m.values === 'object') t.values = Object.assign({}, t.values, m.values);
            for (const k of ['focus', 'hover', 'pressed', 'points', 'changes', 'labels', 'over', 'dirty', 'status', 'view']) {
                if (k in m) t[k] = m[k];
            }
            return true;
        }
        if (m.type === 'tuneCurves') {
            t.curves = { rpm: m.rpm, stockHp: m.stockHp, stockTq: m.stockTq, tuneHp: m.tuneHp, tuneTq: m.tuneTq };
            return true;
        }
        if (m.type === 'tuneCursor') {
            t.cursor = typeof m.x === 'number' && typeof m.y === 'number' ? { x: m.x, y: m.y } : null;
            return false;
        }
        return false;
    }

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
                else { show(v, s); draw(v, s); }
            }
            dirty.clear();
        });
    }

    function onMessage(m) {
        if (!m || typeof m !== 'object') return;
        if (m.type === 'cells') {
            if (!Array.isArray(m.cells)) return;
            cells = views.map((_, i) => (typeof m.cells[i] === 'string' ? m.cells[i] : false));
            paint();
            return;
        }
        if (typeof m.type === 'string' && m.type.startsWith('tune')) {
            const tk = typeof m.key === 'string' ? m.key : m.bay;
            if (typeof tk !== 'string') return;
            const ts = bayOf(tk);
            if (onTune(m, ts)) { paint(tk); return; }
            // the pointer alone: moved in every cell showing that dyno's tuner, nothing repainted
            if (m.type === 'tuneCursor' && tuneShown(ts)) {
                views.forEach((v, i) => { if (cells[i] === tk && v.tune.sig) placeCursor(v, ts.tune); });
            }
            return;
        }
        if (typeof m.bay !== 'string') return;
        const key = m.bay;
        const s = bayOf(key);
        if (m.type === 'start') {
            // told again (a page just up is told everything twice more): a run is begun once
            if (typeof m.n === 'number' && s.n === m.n) return;
            s.n = m.n;
            const mode = m.mode === 'road' ? 'road' : 'power';
            // the run before is drawn under this one only when it was the same kind
            if (mode !== s.mode) { s.curve = null; s.peak = null; s.last = null; s.lastPeak = null; }
            s.mode = mode;
            s.from = m.from; s.to = Math.max(m.to, m.from + 1000); s.turbo = m.turbo || 0;
            if (s.curve) { s.last = s.curve; s.lastPeak = s.peak; }
            s.curve = null; s.peak = null; s.trace = []; s.live = null; s.state = mode === 'road' ? 'road' : 'spin';
        } else if (m.type === 'trace') {
            if (!Array.isArray(m.points)) return;
            s.trace = m.points.slice(-TRACE_MAX);
        } else if (m.type === 'live') {
            s.live = m; s.state = m.phase;
            if (m.phase === 'road') {
                const head = s.trace[s.trace.length - 1];
                if (!head || m.s >= head[0] + 0.05) {
                    if (s.trace.length >= TRACE_MAX) s.trace = s.trace.filter((_, i) => i % 2 === 0);
                    s.trace.push([m.s, m.mph, m.n2o ? 1 : 0]);
                }
            } else if (m.phase === 'pull') {
                const head = s.trace[s.trace.length - 1];
                if (!head || m.rpm >= head[0] + 4) {
                    if (s.trace.length >= TRACE_MAX) s.trace = s.trace.filter((_, i) => i % 2 === 0);
                    // torque eased toward each new reading, so the roller's shake does not fur the line; a step (the
                    // bottle opening) is let through, and power follows from torque
                    let tq = m.tq;
                    if (head && Math.abs(m.tq - head[2]) < head[2] * 0.05) tq = head[2] + (m.tq - head[2]) * 0.35;
                    s.trace.push([m.rpm, tq * m.rpm / 5252, tq, m.psi, m.n2o ? 1 : 0]);
                }
            }
        } else if (m.type === 'end') {
            // and ended once: a second end would take the run before it away
            if (typeof m.n === 'number' && s.endN === m.n) return;
            s.endN = m.n;
            s.live = null; s.trace = [];
            const short = m.crashed ? 'crashed' : 'incomplete';
            if (s.mode === 'road' && m.finished && Array.isArray(m.points) && m.points.length > 1 && m.road) {
                // a road run, played to its end or stopped short: its readings and its times
                s.curve = m.points; s.peak = m.road; s.state = m.incomplete ? short : 'done';
            } else if (s.mode !== 'road' && m.finished && m.curve && m.curve.length > 1 && m.peak) {
                // played to its end, or stopped short: as far as its pull got, said to be incomplete
                s.curve = m.curve; s.peak = m.peak; s.state = m.incomplete ? short : 'done';
            } else if (m.incomplete) {
                // stopped before its pull: nothing measured, and the run before stays dashed under it
                if (s.curve) { s.last = s.curve; s.lastPeak = s.peak; }
                s.curve = null; s.peak = null; s.state = short;
            } else {
                // stopped: the run before it comes back as the one shown
                s.curve = s.last; s.peak = s.lastPeak; s.last = null; s.lastPeak = null;
                s.state = s.curve && s.peak ? 'done' : 'ready';
            }
        } else if (m.type === 'clear') {
            // the run's screen cleared: a tuner over it stays
            const tune = s.tune;
            bays[key] = fresh();
            bays[key].tune = tune;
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
