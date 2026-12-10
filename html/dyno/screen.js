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
// Until told, every cell is empty.
(function () {
    'use strict';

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

    // the cells: each a copy of the screen
    const template = document.getElementById('screen');
    const views = Array.from(document.querySelectorAll('.cell')).map((cell) => {
        cell.appendChild(template.content.cloneNode(true));
        const q = (name) => cell.querySelector('.' + name);
        const canvas = q('plot');
        return {
            cell, canvas, c: canvas.getContext('2d'), W: canvas.width, H: canvas.height, mode: null,
            el: { screen: q('screen'), state: q('state'), hp: q('hp'), tq: q('tq'), psi: q('psi'), hpAt: q('hpAt'),
                  tqAt: q('tqAt'), psiAt: q('psiAt'), rpm: q('rpmValue'), rpmUnit: q('rpmUnit'), gear: q('gear'),
                  boost: q('boost'), nitrous: q('nitrous'), foot: q('foot'),
                  labels: [q('l1'), q('l2'), q('l3')], units: [q('u1'), q('u2'), q('u3')] },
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
                if (key) { const s = bayOf(key); show(v, s); draw(v, s); }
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
            bays[key] = fresh();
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
