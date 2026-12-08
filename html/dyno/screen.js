// The dyno's screen (client/dyno_screen.lua draws this page on the stand). It shows what it is told, and draws only
// when told something:
//   { type: 'start', from, to, turbo }                       a run begins: the rpm the graph spans, the turbo's psi (0: none)
//   { type: 'live', phase, gear, rpm, hp, tq, psi, n2o }     the reading now; phase is spin, hold, pull or coast
//   { type: 'end', finished, curve, peak }                   the run is over: curve is [[rpm, hp, tq, psi, n2o], ...],
//                                                            peak { hp, hpRpm, tq, tqRpm, psi }
//   { type: 'clear' }                                        nothing to show
(function () {
    'use strict';

    const $ = (id) => document.getElementById(id);
    const el = {
        state: $('state'), hp: $('hp'), tq: $('tq'), psi: $('psi'), hpAt: $('hpAt'), tqAt: $('tqAt'),
        rpm: $('rpm'), gear: $('gear'), boost: $('boostTile'), nitrous: $('nitrous'), foot: $('foot'),
    };
    const canvas = $('plot');
    const c = canvas.getContext('2d');
    const W = canvas.width, H = canvas.height;
    const X0 = 104, X1 = W - 40, Y0 = 40, Y1 = H - 70;

    const FONT = "'Rajdhani', sans-serif";
    const POWER = '#ffd200', TORQUE = '#22a8ee', NAVY = '#081a45';
    const GRID = 'rgba(255, 255, 255, 0.1)', AXIS = 'rgba(255, 255, 255, 0.36)', MID = '#9fb0d6';
    const NITROUS = 'rgba(180, 140, 255, 0.2)', NITROUS_TEXT = '#c9b0ff';
    const STATE = { spin: 'SPIN UP', hold: 'HOLD', pull: 'PULL', coast: 'COAST' };
    const TRACE_MAX = 900;       // points of the pull kept while it runs

    // what is on screen: the graph's span, the pull so far, the finished curve, the run before it
    const s = { from: 2000, to: 8000, turbo: 0, trace: [], curve: null, last: null, peak: null, lastPeak: null, live: null, state: 'ready' };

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

    function draw() {
        c.clearRect(0, 0, W, H);
        const now = s.curve || s.trace;
        const top = topOf(Math.max(60, most(now), most(s.last)));
        const xOf = (rpm) => X0 + (rpm - s.from) / (s.to - s.from) * (X1 - X0);
        const yOf = (v) => Y1 - v / top * (Y1 - Y0);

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
        const step = stepOf(top);
        for (let v = 0; v <= top + 0.5; v += step) {
            const y = Math.round(yOf(v)) + 1;
            c.beginPath(); c.moveTo(X0, y); c.lineTo(X1, y);
            c.strokeStyle = v === 0 ? AXIS : GRID; c.stroke();
            c.fillText(num(v), X0 - 16, y);
        }
        c.textAlign = 'center';
        const xStep = s.to - s.from > 9000 ? 2000 : 1000;
        for (let rpm = Math.ceil(s.from / xStep) * xStep; rpm <= s.to; rpm += xStep) {
            const x = Math.round(xOf(rpm)) + 1;
            c.beginPath(); c.moveTo(x, Y0); c.lineTo(x, Y1);
            c.strokeStyle = GRID; c.stroke();
            if (s.to - rpm >= 500 || rpm === s.to) c.fillText(num(rpm), x, Y1 + 34);
        }
        if (s.to % xStep !== 0) c.fillText(num(s.to), xOf(s.to), Y1 + 34);      // the limiter is always named
        c.textAlign = 'left';
        c.fillText('rpm', 14, Y1 + 34);

        const line = (points, k, colour, width, dash, alpha) => {
            if (!points || points.length < 2) return;
            c.beginPath();
            points.forEach((p, i) => { if (i === 0) c.moveTo(xOf(p[0]), yOf(p[k])); else c.lineTo(xOf(p[0]), yOf(p[k])); });
            c.lineWidth = width; c.lineJoin = 'round'; c.lineCap = 'round';
            c.strokeStyle = colour; c.globalAlpha = alpha; c.setLineDash(dash);
            c.stroke();
            c.setLineDash([]); c.globalAlpha = 1;
        };
        const dot = (x, y, colour) => {
            c.beginPath(); c.arc(x, y, 14, 0, Math.PI * 2); c.fillStyle = NAVY; c.fill();
            c.beginPath(); c.arc(x, y, 10, 0, Math.PI * 2); c.fillStyle = colour; c.fill();
        };

        c.save();
        c.beginPath(); c.rect(X0 - 2, Y0 - 16, X1 - X0 + 20, Y1 - Y0 + 18); c.clip();
        // the run before, dashed, under this one
        line(s.last, 2, TORQUE, 4, [16, 13], 0.55);
        line(s.last, 1, POWER, 4, [16, 13], 0.55);
        line(now, 2, TORQUE, 6, [], 1);
        line(now, 1, POWER, 6, [], 1);
        c.restore();

        if (s.curve && s.peak) {
            dot(xOf(s.peak.tqRpm), yOf(s.peak.tq), TORQUE);
            dot(xOf(s.peak.hpRpm), yOf(s.peak.hp), POWER);
        } else if (s.trace.length) {
            const head = s.trace[s.trace.length - 1];
            dot(xOf(head[0]), yOf(head[2]), TORQUE);
            dot(xOf(head[0]), yOf(head[1]), POWER);
        }
    }

    /** The readings down the side. */
    function show() {
        const live = s.live, peak = s.peak;
        const done = s.state === 'done' && peak;
        el.state.textContent = s.state === 'done' ? 'DONE' : (STATE[s.state] || 'READY');
        el.state.className = 'state' + (s.state === 'done' ? ' done' : STATE[s.state] ? ' go' : '');
        el.hp.textContent = num(done ? peak.hp : live ? live.hp : 0);
        el.tq.textContent = num(done ? peak.tq : live ? live.tq : 0);
        el.hpAt.textContent = done ? `at ${num(peak.hpRpm)} rpm` : '';
        el.tqAt.textContent = done ? `at ${num(peak.tqRpm)} rpm` : '';
        el.boost.className = 'tile boost' + (s.turbo > 0 ? '' : ' off');
        el.psi.textContent = (done ? peak.psi : live ? Math.max(0, live.psi) : 0).toFixed(1);
        el.foot.style.visibility = live ? 'visible' : 'hidden';
        el.rpm.textContent = num(live ? live.rpm : 0);
        el.gear.textContent = live && live.gear ? `GEAR ${live.gear}` : '';
        el.nitrous.className = 'nitrous' + (live && live.n2o ? ' on' : '');
    }

    let due = false;
    function paint() {
        show();
        if (due) return;
        due = true;
        requestAnimationFrame(() => { due = false; draw(); });
    }

    function onMessage(m) {
        if (!m || typeof m !== 'object') return;
        if (m.type === 'start') {
            s.from = m.from; s.to = Math.max(m.to, m.from + 1000); s.turbo = m.turbo || 0;
            if (s.curve) { s.last = s.curve; s.lastPeak = s.peak; }
            s.curve = null; s.peak = null; s.trace = []; s.live = null; s.state = 'spin';
        } else if (m.type === 'live') {
            s.live = m; s.state = m.phase;
            if (m.phase === 'pull') {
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
            s.live = null; s.trace = [];
            if (m.finished && m.curve && m.curve.length > 1 && m.peak) {
                s.curve = m.curve; s.peak = m.peak; s.state = 'done';
            } else {
                // stopped: the run before it comes back as the one shown
                s.curve = s.last; s.peak = s.lastPeak; s.last = null; s.lastPeak = null;
                s.state = s.curve && s.peak ? 'done' : 'ready';
            }
        } else if (m.type === 'clear') {
            s.curve = null; s.last = null; s.peak = null; s.lastPeak = null; s.trace = []; s.live = null; s.state = 'ready';
        } else {
            return;
        }
        paint();
    }

    window.addEventListener('message', (e) => onMessage(e.data));
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(paint);
    paint();
})();
