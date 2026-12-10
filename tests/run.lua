-- whip_autos tests (plain Lua 5.4): lua54 tests/run.lua [model|tie|bill ...]
--   model  shared/dyno.lua: every run of tests/cars.lua's cars (power and road, build boost, nitrous, a cut) reads as
--          tests/dyno_expected.lua has it; a crash ends a run braked and replays the same; a wobble falls inside the
--          drive; the engine list's power and torque; a run too long is capped
--   tie    server/dyno.lua's straps, wobbles and crashes, with whip_core and whip_rope stood in for
--   bill   server/dyno.lua's auto nitrous billing: the bottle drains as the run goes, ends down exactly what it burned,
--          and gets back what was billed past a stop heard late
-- lua54 tests/run.lua --record model   writes tests/dyno_expected.lua from the model as it is now: only after a change
--                                       to the model's readings that is meant

package.path = (arg[0]:gsub('[\\/][^\\/]*$', '')) .. '/?.lua;' .. package.path
local H = require('harness')
local vec, check = H.vec, H.check

local record = false
local only = {}
for i = 1, #arg do
    if arg[i] == '--record' then record = true else only[arg[i]] = true end
end

local tests, order = {}, {}
local function test(name, fn)
    tests[name] = fn
    order[#order + 1] = name
end

--- A car the model takes, from one of tests/cars.lua's.
local function carOf(c)
    return {
        force = c.force * c.torque, mass = c.mass, flatVel = c.flat, gearFlatVel = c.flat, drag = c.drag, grip = c.grip,
        lowLoss = c.lowLoss, bias = c.bias, clutchUp = c.clutchUp, inertia = c.inertia, idle = 800, limiter = 8000,
        ratios = c.ratios, nitrous = c.nitrous, rollerKg = 4000,
        turbo = c.psi > 0 and TuningTurboStage({ psi = c.psi }) or nil,
    }
end

--- tests/cars.lua's cars, and three of them again with a turbo.
local function allCars()
    local cars = dofile(H.root .. '/tests/cars.lua')
    for _, t in ipairs({ { 1, 10 }, { 10, 20 }, { 20, 30 } }) do
        local c = {}
        for k, v in pairs(cars[t[1]]) do c[k] = v end
        c.psi = t[2]
        cars[#cars + 1] = c
    end
    return cars
end

-- ============================================================================
-- model
-- ============================================================================

local SETTINGS = {
    { name = 'none' },
    { name = 'boost', s = { buildBoost = true } },
    { name = 'road', s = { road = true } },
    { name = 'road boost', s = { road = true, buildBoost = true } },
    { name = 'auto nitrous', s = { nosRpm = 5000, bottle = 3 } },
}
local VARIANTS = {
    { name = 'plain' },
    { name = 'nitrous', from = 900, to = 1400 },
    { name = 'cut', cut = 700 },
}

--- A run stepped to its end, summed up: { steps, peak hp, 0-60 s, top speed, and three sums over every step's
--- readings, so a change anywhere in the run shows }.
local function summary(car, settings, v)
    local sim = Dyno.begin(car, settings)
    local k, revs, power, rest = 0, 0.0, 0.0, 0.0
    while true do
        k = k + 1
        if v.cut and k == v.cut then sim.cut() end
        local going = sim.step(v.from ~= nil and k >= v.from and k < v.to)
        local n = sim.run.now
        revs = revs + (n.r or 0) + (n.rpm or 0)
        power = power + (n.hp or 0) + (n.tq or 0) + (n.throttle or 0)
        rest = rest + (n.roll or 0) + (n.psi or 0) + (n.gear or 0) + (n.nitrous and 1 or 0) + (n.t or 0)
        if not going then break end
    end
    local run = sim.finish()
    local road = run.road or {}
    return { run.count, run.peak and run.peak.hp and run.peak.hp.hp or -1, road[60] or -1, road.top or -1, revs, power, rest }
end

local function near(a, b) return math.abs(a - b) <= 1e-9 * math.max(1.0, math.abs(b)) end

local function writeExpected(got, keys)
    local f = assert(io.open(H.root .. '/tests/dyno_expected.lua', 'wb'))
    f:write('-- What every run of tests/run.lua model reads (lua54 tests/run.lua --record model writes it): steps, peak hp,\n')
    f:write('-- 0-60 s, top speed, and three sums over its readings.\nreturn {\n')
    for _, key in ipairs(keys) do
        local s = {}
        for i, x in ipairs(got[key]) do s[i] = ('%.17g'):format(x) end
        f:write(('    [%q] = { %s },\n'):format(key, table.concat(s, ', ')))
    end
    f:write('}\n')
    f:close()
end

test('model', function()
    H.load(false)
    math.randomseed(1)
    local cars = allCars()

    -- every run reads as recorded
    local got, keys = {}, {}
    for i, c in ipairs(cars) do
        local car = carOf(c)
        for _, s in ipairs(SETTINGS) do
            for _, v in ipairs(VARIANTS) do
                local key = ('%d %s %s'):format(i, s.name, v.name)
                keys[#keys + 1] = key
                got[key] = summary(car, s.s, v)
            end
        end
    end
    if record then
        writeExpected(got, keys)
        print(('    recorded %d runs'):format(#keys))
    else
        local ok, want = pcall(dofile, H.root .. '/tests/dyno_expected.lua')
        check(ok, 'tests/dyno_expected.lua: ' .. tostring(want))
        if ok then
            for _, key in ipairs(keys) do
                local w, g, same = want[key], got[key], want[key] ~= nil
                for j = 1, same and #w or 0 do same = same and near(g[j], w[j]) end
                check(same, ('run %s reads differently (steps %s, peak hp %s; recorded %s, %s)'):format(key,
                    tostring(g[1]), tostring(g[2]), tostring(w and w[1]), tostring(w and w[2])))
            end
        end
    end

    local draws, picked = 0, 0
    for i, c in ipairs(cars) do
        local car = carOf(c)
        for _, given in ipairs(SETTINGS) do
            local s = given.s
            -- a crash at steps through the run: it ends, braked to a stop within 4 s, and replays the same
            local whole = Dyno.simulate(car, false, s)
            for _, frac in ipairs({ 0.05, 0.3, 0.6, 0.9 }) do
                local at = math.max(1, math.floor(whole.count * frac))
                local sim = Dyno.begin(car, s)
                local k = 0
                while true do
                    k = k + 1
                    if k == at then check(sim.crash() == true, 'crash taken') end
                    if not sim.step(false) then break end
                end
                local run = sim.finish()
                local where = ('car %d %s, crash at %d'):format(i, given.name, at)
                check((run.count - at) * Dyno.STEP <= 4.0, where .. ': ends within 4 s')
                check(run.crash == at, where .. ': run.crash ' .. tostring(run.crash))
                check(run.now.roll <= 0.0, where .. ': the roller stopped')
                check(sim.crash() == false, where .. ': no crash twice')
                local f = Dyno.follow(car, s, { toggles = {}, crashStep = at })
                f.to(run.count)
                local again = f.sim.finish()
                check(again.count == run.count and again.now.roll == run.now.roll and again.crash == run.crash,
                    where .. ': replays the same')
            end

            -- a wobble: from 2 s, a 1-3 s window, inside the drive with the bottle open all the way (each one picked
            -- runs the drive twice: 40 draws a car and setting)
            local seed = 12345 + i
            local function random()
                seed = (seed * 1103515245 + 12345) % 2147483648
                return seed / 2147483648
            end
            local short = Dyno.begin(car, s)
            while not short.run.driveTo and short.step(true) do end
            local shortest = math.floor((short.run.driveTo or short.run.length) / Dyno.STEP)
            for _ = 1, 40 do
                draws = draws + 1
                local w = Dyno.wobbleFor(car, s, random)
                if w then
                    picked = picked + 1
                    local where = ('car %d %s, wobble %d-%d'):format(i, given.name, w.from, w.crash)
                    check(w.crash <= shortest + 1 or w.from * Dyno.STEP <= 2.01, where .. ': inside the drive')
                    check(Dyno.checkWobble(w) ~= nil, where .. ': checks')
                    local window = (w.crash - w.from) * Dyno.STEP
                    check(window >= 0.99 and window <= 3.01, where .. (': window %.2f s'):format(window))
                    check(w.from * Dyno.STEP >= 1.99, where .. ': from 2 s')
                end
            end
        end
    end
    check(math.abs(picked / draws - 0.5) < 0.05, ('a wobble half the time: %d of %d'):format(picked, draws))

    -- the engine list's power (server/engines.lua): force x weight x g x 0.9 x the top speed, as it always was
    local worst = 0
    for _ = 1, 2000 do
        local force, mass, flat = 0.05 + math.random() * 0.6, 500 + math.random() * 3000, 100 + math.random() * 200
        local was = math.floor(force * mass * 9.81 * 0.9 * (0.8 * flat * 1.2 / 0.9 / 3.6) / 745.7 + 0.5)
        worst = math.max(worst, math.abs(was - math.floor(Dyno.peakHp(force, mass, flat) + 0.5)))
    end
    check(worst == 0, ('engine list hp moved (worst %d hp apart)'):format(worst))
    check(math.floor(Dyno.peakTorque(300, 8000) + 0.5) == 246, 'engine list torque: 300 hp at 8,000 rpm is 246 lb-ft')

    -- a run that cannot end in time: capped, not ended
    local slow = carOf(cars[1])
    slow.force, slow.rollerKg = 0.02, 20000
    local capped = Dyno.simulate(slow, false, nil)
    check(capped.capped == true and capped.length >= 239.9,
        ('a run too long: capped %s at %.1f s'):format(tostring(capped.capped), capped.length))
    check(Dyno.simulate(carOf(cars[1]), false, nil).capped == nil, 'a run that ends in time is not capped')
end)

-- ============================================================================
-- The server's runs: one car, and the look of it on its dyno
-- ============================================================================

local CAR = { force = 0.3385, mass = 1448, flatVel = 149.8, limiter = 8000, idle = 800, nitrous = 3.0,
              ratios = { 3.333, 1.934, 1.358, 1.054, 0.9 }, rollerKg = 4000, inertia = 1.0 }
local LOOK = { tyre = 50.0, spin = -1, drums = { -1.6, 1.0 }, turns = { true, true }, along = 0.0, carZ = 0.5 }

-- ============================================================================
-- tie
-- ============================================================================

test('tie', function()
    local driver = nil
    H.core = {
        HasVehicleStat = function() return false end,
        GetVehicle = function() return { netId = 5 } end,
        IsPlayerDrivingVehicle = function() return true end,
        GetVehicleDriver = function() return driver end,
        IsVehicleKeyInIgnition = function() return true end,
    }
    local ropes, lastRope, lengths = {}, 0, {}
    H.rope = {
        CreateRope = function(_, spec) lastRope = lastRope + 1 ropes[lastRope] = spec return lastRope end,
        SetRopeLength = function(_, id, length, secs) lengths[#lengths + 1] = { id = id, length = length, secs = secs } return true end,
        RemoveRope = function(_, id) ropes[id] = nil return true end,
        GetRope = function(_, id) return ropes[id] and {} or false end,
    }
    H.load(true)
    local on = H.handlers
    local figures = Dyno.figures(CAR)
    local function lastOf(name)
        local l = H.sentOf(name)
        return l[#l] and l[#l].args[2]
    end
    local function lastTie() return lastOf('whip_autos:client:dynoTie') end
    local function lastRun() return lastOf('whip_autos:client:dynoRun') end
    local tieLook = { straps = { { eye = 1, x = -0.8, y = -2.0, z = 0.1 }, { eye = 2, x = 0.8, y = -2.0, z = 0.1 },
                                 { eye = 7, x = -0.8, y = 1.4, z = 0.1 } }, along = 0.2, carZ = 0.48, floor = 0.0 }

    -- refused: someone at the wheel, a floor far from the place, a car on the next dyno
    driver = 3
    local ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'rwd', tieLook)
    check(ok == false and why == 'Someone is at the wheel', 'refused with someone at the wheel: ' .. tostring(why))
    driver = nil
    local high = {}
    for k, v in pairs(tieLook) do high[k] = v end
    high.floor = 2.0
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'rwd', high)
    check(ok == false, 'refused with the floor 2 m off: ' .. tostring(why))
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'awd', tieLook)
    check(ok == false and why == 'There is no car on the dyno', 'a car on the rwd bed refused at awd: ' .. tostring(why))
    check(lastRope == 0, 'nothing made by the refusals')

    -- tied down: three straps made slack and taken in over 1.6 s, 'tying' then 'held'
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'rwd', tieLook)
    check(ok == true, 'tie taken: ' .. tostring(why))
    check(lastRope == 3, 'three straps made')
    local slack = ropes[1] and ropes[1].length or 0
    check(#lengths == 3 and lengths[1].secs == 1.6 and lengths[1].length < slack, 'each strap taken in, over 1.6 s')
    check(lastTie() and lastTie().state == 'tying', 'tying first')
    H.advance(1700)
    check(lastTie() and lastTie().state == 'held', 'held once taken in')
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'rwd', tieLook)
    check(ok == false, 'refused twice: ' .. tostring(why))
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'awd', tieLook)
    check(ok == false, 'the tied car refused on another dyno: ' .. tostring(why))

    -- a run on the tied car: never a wobble, whatever the dice; untied only once it is over
    H.dice = { 0.0, 0.0, 0.0, 0.0 }
    on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'rwd', false)
    on['whip_autos:server:dynoGo'](1, nil, 'rwd', figures, LOOK)
    check(lastRun() and lastRun().wobble == nil, 'a tied run: no wobble')
    ok, why = on['whip_autos:dynoUntie'](2, nil, 'rwd')
    check(ok == false, 'untie refused mid-run: ' .. tostring(why))
    on['whip_autos:server:dynoRelease'](1, nil, 'rwd', 100, false)
    lengths = {}
    ok = on['whip_autos:dynoUntie'](2, nil, 'rwd')
    check(ok == true, 'untie taken')
    check(#lengths == 3 and lengths[1].secs == 0.6, 'untie: let out over 0.6 s')
    check(lastTie() and lastTie().state == 'releasing', 'untie: releasing')
    H.advance(800)
    check(lastTie() == nil and next(ropes) == nil, 'untie: the straps taken off')

    --- An untied run that wobbles (a 1.2 s window, early in the drive), from claim to go: its info.
    local function wobblingRun(place)
        H.dice = { 0.1, 0.1, 0.1, 0.1 }
        on['whip_autos:dynoClaim'](1, nil, { vehicleId = 8 }, place, false)
        on['whip_autos:server:dynoGo'](1, nil, place, figures, LOOK)
        return lastRun()
    end

    -- not stopped: the runner is told once, and the step it says its car came off at is kept once
    H.sent = {}
    local w = wobblingRun('rwd').wobble
    check(w ~= nil and w.crash > w.from, 'a wobble picked')
    if not w then return end
    check(math.abs((w.crash - w.from) * Dyno.STEP - 1.2) < 0.02, ('wobble window %.2f s'):format((w.crash - w.from) * Dyno.STEP))
    H.advance(math.floor(w.crash * Dyno.STEP * 1000) + 600)
    local told = H.sentOf('whip_autos:client:dynoCrash')
    check(#told == 1 and told[1].to == 1 and told[1].args[1] == 'rwd', 'crash: the runner told, once')
    on['whip_autos:server:dynoCrashed'](1, nil, 'rwd', w.crash + 20)
    check(lastRun().crashStep == w.crash + 20, 'crash: its step kept')
    on['whip_autos:server:dynoCrashed'](1, nil, 'rwd', w.crash + 90)
    check(lastRun().crashStep == w.crash + 20, 'crash: kept once')
    on['whip_autos:server:dynoRelease'](1, nil, 'rwd', w.crash + 300, false)

    -- stopped by the button in time, the runner's cut heard only after the window: the press counts
    H.sent = {}
    w = wobblingRun('awd').wobble
    H.advance(math.floor((w.from + 30) * Dyno.STEP * 1000))
    on['whip_autos:server:dynoStop'](2, nil, 'awd')
    H.advance(math.floor((w.crash - w.from) * Dyno.STEP * 1000) + 200)
    on['whip_autos:server:dynoCut'](1, nil, 'awd', w.crash + 40)
    H.advance(1500)
    check(#H.sentOf('whip_autos:client:dynoCrash') == 0 and lastRun().crashStep == nil, 'stopped by the button: no crash')
    on['whip_autos:server:dynoRelease'](1, nil, 'awd', w.crash + 300, false)

    -- cut by its driver before the step: no crash
    H.sent = {}
    w = wobblingRun('fwd').wobble
    H.advance(math.floor((w.crash - 10) * Dyno.STEP * 1000))
    on['whip_autos:server:dynoCut'](1, nil, 'fwd', w.crash - 10)
    H.advance(2500)
    check(#H.sentOf('whip_autos:client:dynoCrash') == 0, 'cut in time: no crash')
    on['whip_autos:server:dynoRelease'](1, nil, 'fwd', w.crash + 300, false)

    -- its runner never says: the server takes the wobble's step
    H.sent = {}
    w = wobblingRun('rwd').wobble
    H.advance(math.floor(w.crash * Dyno.STEP * 1000) + 600 + 1600)
    check(lastRun().crashStep == w.crash, 'a silent runner: the crash taken at the wobble\'s step')
    on['whip_autos:server:dynoRelease'](1, nil, 'rwd', w.crash + 300, false)

    -- a car on a run on one dyno cannot be tied on another
    H.dice = {}
    on['whip_autos:dynoClaim'](1, nil, { vehicleId = 11 }, 'fwd', false)
    H.carPos = vec(10, 0, 0.5)
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 11 }, 'awd', tieLook)
    check(ok == false and why == 'This car is on a run', 'a car on a run refused: ' .. tostring(why))
    on['whip_autos:server:dynoRelease'](1, nil, 'fwd', 0, false)

    -- a tied car driven off its dyno: let go of
    H.carPos = vec(10, 0, 0.5)
    on['whip_autos:dynoTie'](2, nil, { vehicleId = 9 }, 'awd', tieLook)
    check(lastTie() ~= nil, 'tied at awd')
    H.carPos = vec(30, 0, 0.5)
    H.advance(2500)
    check(lastTie() == nil, 'a tied car gone from its dyno is let go of')
end)

-- ============================================================================
-- bill
-- ============================================================================

test('bill', function()
    local stat, statOn, log = 100.0, true, {}
    H.core = {
        HasVehicleStat = function(_, _, name) return name == 'nitro' and statOn end,
        GetVehicleStat = function(_, _, name) return name == 'nitro' and statOn and stat or nil end,
        AddVehicleStat = function(_, _, _, delta)
            stat = math.min(PowerNitrous.BOTTLE, stat + delta)
            log[#log + 1] = delta
        end,
        ClearVehicleStat = function() statOn, stat = false, 0.0 end,
        GetVehicle = function() return { netId = 5 } end,
        IsPlayerDrivingVehicle = function() return true end,
        GetVehicleDriver = function() return 1 end,
    }
    H.rope = {}

    for _, case in ipairs({ { name = 'played to its end' }, { name = 'stopped, the stop heard late', cut = 0.5 } }) do
        H.load(true)
        local on = H.handlers
        local figures = Dyno.figures(CAR)
        stat, statOn, log = PowerNitrous.BOTTLE, true, {}
        on['whip_autos:server:dynoSettings'](1, nil, 'rwd', false, 4000)
        local claim = on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'rwd', false)
        local seconds = PowerNitrous.BOTTLE / PowerNitrous.burnPerSec
        check(type(claim) == 'table' and math.abs(claim.bottle - seconds) < 1e-9,
            case.name .. (': the claim takes the bottle (%g s)'):format(seconds))
        on['whip_autos:server:dynoGo'](1, nil, 'rwd', figures, LOOK)

        -- the game's own run, stepped as the rig steps it, to know its end and when the bottle is open
        local sim = Dyno.begin(Dyno.carOf(figures), claim)
        local nFrom, nTo = nil, nil
        while sim.step(false) do
            if sim.run.now.nitrous then nFrom, nTo = nFrom or sim.run.count, sim.run.count end
        end
        local length = sim.run.count
        check(nFrom ~= nil, case.name .. ': the run opened the bottle')
        if not nFrom then return end

        -- a stop half way through the bottle's time, heard two seconds late: billed past it already
        local cutStep = case.cut and math.floor(nFrom + (nTo - nFrom) * case.cut) or nil
        local lowest, cutSent = stat, false
        local function steps() return math.floor(H.time() / 1000 / Dyno.STEP) end
        while steps() < (cutStep or length) + 200 do
            H.advance(250)
            lowest = math.min(lowest, stat)
            if cutStep and not cutSent and steps() >= cutStep + 200 then
                on['whip_autos:server:dynoCut'](1, nil, 'rwd', cutStep)
                cutSent = true
            end
        end
        local endStep = math.min(steps(), length)
        local f = Dyno.follow(Dyno.carOf(figures), claim, { toggles = {}, cutStep = cutStep })
        f.to(endStep)
        local burned = f.sim.finish().autoNitrous
        on['whip_autos:server:dynoRelease'](1, nil, 'rwd', endStep, true)

        check(#log > 2, case.name .. ': it drained while the run went')
        local want = PowerNitrous.BOTTLE - burned * PowerNitrous.burnPerSec
        check(math.abs(stat - want) < 1e-6, case.name .. (': ends down what the run burned (%.3f, wanted %.3f)'):format(stat, want))
        if cutStep then
            local back = false
            for _, d in ipairs(log) do back = back or d > 0 end
            check(back and lowest < stat + 1e-9, case.name .. ': what was billed past the stop went back')
        end
    end
end)

-- ============================================================================

local ran = 0
for _, name in ipairs(order) do
    if next(only) == nil or only[name] then
        ran = ran + 1
        local before = H.failures
        local ok, err = pcall(tests[name])
        if not ok then
            H.failures = H.failures + 1
            print('    ERROR: ' .. tostring(err))
        end
        print(('%-6s %s'):format(name, H.failures == before and 'ok' or ((H.failures - before) .. ' failed')))
    end
end
if ran == 0 then print('no test of that name: ' .. table.concat(order, ', ')) end
print(('%d passed, %d failed'):format(H.passes, H.failures))
os.exit(H.failures == 0 and ran > 0 and 0 or 1)
