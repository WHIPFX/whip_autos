-- whip_autos tests (plain Lua 5.4): lua54 tests/run.lua [model|tie|bill ...]
--   model  shared/dyno.lua: every run of tests/cars.lua's cars (power and road, build boost, nitrous, a cut) reads as
--          tests/dyno_expected.lua has it; a crash ends a run braked and replays the same; a wobble falls inside the
--          drive; the engine list's power and torque; a run too long is capped
--   tie    server/dyno.lua's straps, wobbles and crashes, with whip_core and whip_rope stood in for
--   bill   server/dyno.lua's auto nitrous billing: the bottle drains as the run goes, ends down exactly what it burned,
--          and gets back what was billed past a stop heard late
-- lua54 tests/run.lua --record model   writes tests/dyno_expected.lua from the model as it is now: only after a change
--                                       to the model's readings that is meant

-- (a test reads an answer the line before has checked: the language server is not told each one is there)
---@diagnostic disable: need-check-nil, param-type-mismatch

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
-- ecu
-- ============================================================================

--- A model car with a tune on it (a copy).
local function tunedCar(car, tune)
    local out = {}
    for k, v in pairs(car) do out[k] = v end
    out.ecu = tune
    return out
end

test('ecu', function()
    H.load(false)

    -- a tune, checked
    local t = Ecu.clean({ timing = 3.4, fuel = -12, boost = 'x' })
    check(t == nil, 'a slider that is not a number refuses the tune')
    t = Ecu.clean({ timing = 3.4, fuel = -12, final = 9.6 })
    check(t and t.timing == 3 and t.fuel == -10 and t.final == 10 and t.boost == 0 and t.shift == 0 and t.v == 1,
        'sliders rounded, kept in range, missing ones 0')
    t = Ecu.clean({ fuel = 5, boost = 5 }, { turbo = false, fuel = false })
    check(t and t.fuel == 0 and t.boost == 0, 'a slider the car cannot use is 0')
    check(Ecu.checkFigure({ timing = 2.5 }) == nil and Ecu.checkFigure({ shift = 11 }) == nil
        and Ecu.checkFigure({ final = -10 }) ~= nil, 'a tune from another game: whole numbers in range, or refused')
    check(Ecu.isStock(Ecu.stock()) and not Ecu.isStock({ final = 1 }), 'stock is every slider at 0')

    -- what each slider does
    check(Ecu.torque({ timing = 10 }, 0.5) < 1 and Ecu.torque({ timing = 10 }, 0.85) > 1
        and Ecu.torque({ timing = -10 }, 0.5) > 1 and Ecu.torque({ timing = -10 }, 0.85) < 1,
        'timing: the flat torque lower and its fall later, or higher and sooner')
    check(Ecu.torque({ fuel = 10 }, 0.6) > 1 and Ecu.torque({ fuel = -10 }, 0.6) < 1, 'fuel: rich more torque, lean less')
    local per = Config.Ecu.FuelPerNotch / 100
    check(math.abs(Ecu.fuelRate({ timing = 3, final = 2, shift = -4 }) - (1 + 5 * per)) < 1e-9
        and math.abs(Ecu.fuelRate({ fuel = 10 }) - (1 + 10 * per)) < 1e-9 and Ecu.fuelRate({ timing = -10 }) == 1.0
        and Ecu.fuelRate({ fuel = -10 }) < 1.0, 'fuel use: a notch right of the middle burns more, the lean side less')
    local layer = Ecu.layer({ final = 10 })
    check(layer and layer.scale.fInitialDriveMaxFlatVel > 1
        and math.abs(layer.scale.fInitialDriveMaxFlatVel * layer.scale.fInitialDriveForce - 1.0) < 1e-9,
        'final drive: longer gearing, the push less by as much')
    check(Ecu.layer(Ecu.stock()) == nil and Ecu.torque(nil, 0.5) == 1.0, 'no tune: no layer, no torque change')
    check(Ecu.shiftRate({ shift = 10 }) > 1 and Ecu.shiftLoss({ shift = 10 }) > 1 and Ecu.torque({ shift = 10 }, 0.5) < 1
        and Ecu.shiftRate({ shift = -10 }) < 1 and Ecu.shiftLoss({ shift = -10 }) < 1 and Ecu.torque({ shift = -10 }, 0.5) == 1,
        'shift: quick changes dump more boost and hold the torque lower; smooth ones are slower and dump less')
    local stage = TuningTurboStage({ psi = 15 })
    local more, less = Ecu.turbo(stage, { boost = 10 }), Ecu.turbo(stage, { boost = -10 })
    check(more.psi > stage.psi and more.spool > stage.spool and more.gain > stage.gain
        and less.psi < stage.psi and less.spool < stage.spool, 'boost: more boost spools slower, less spools quicker')
    check(less.spoolPeak <= PowerTurbo.fastestRise + 1e-9, 'boost: never climbs faster than the server believes')
    check(Ecu.turbo(stage, Ecu.stock()) == stage and Ecu.turbo(nil, { boost = 10 }) == nil, 'boost: no turbo, no stage')

    -- on every test car (with whip's top speed bonus, as in game), on the dyno: the timing trades peak torque for peak
    -- power (top end: power up, torque down; low end the other way), the final drive leaves the engine's power as it is
    -- (gearing spreads it over more or less speed), and every slider at whichever end is its best on its own, all at
    -- once, is over the points
    local most = Ecu.mostPoints()
    local function greedy(car, own)
        local tune = {}
        for _, sl in ipairs(Ecu.SLIDERS) do
            if not (sl.turbo and not car.turbo) then
                local up = Ecu.points(own, Ecu.figures(tunedCar(car, { [sl.key] = Ecu.STEPS })))
                local down = Ecu.points(own, Ecu.figures(tunedCar(car, { [sl.key] = -Ecu.STEPS })))
                tune[sl.key] = up >= down and Ecu.STEPS or -Ecu.STEPS
            end
        end
        return tune
    end
    for i, c in ipairs(allCars()) do
        local car = carOf(c)
        car.gearFlatVel = car.gearFlatVel + 35 * 1.609344 * 0.9 / 1.2
        local own = Ecu.figures(car)
        local function figuresWith(tune) return Ecu.figures(tunedCar(car, tune)) end
        local top, low = figuresWith({ timing = 10 }), figuresWith({ timing = -10 })
        check(top.hp > own.hp and top.tq < own.tq, ('car %d timing +10: power %+.1f%%, torque %+.1f%%'):format(i,
            (top.hp / own.hp - 1) * 100, (top.tq / own.tq - 1) * 100))
        check(low.hp < own.hp and low.tq > own.tq, ('car %d timing -10: power %+.1f%%, torque %+.1f%%'):format(i,
            (low.hp / own.hp - 1) * 100, (low.tq / own.tq - 1) * 100))
        for _, v in ipairs({ -10, 10 }) do
            local f = figuresWith({ final = v })
            check(math.abs(f.hp / own.hp - 1) < 0.01, ('car %d final %+d: power %+.1f%% on the dyno'):format(i, v,
                (f.hp / own.hp - 1) * 100))
        end
        local best = Ecu.points(own, figuresWith(greedy(car, own)))
        check(best > most, ('car %d every slider at its best end: %+.1f points, inside the limit'):format(i, best))
        check(math.abs(Ecu.points(own, own)) < 1e-9, 'no tune: no points')
    end

    -- a run with a tune: the same on every game (its figures carry the tune), and a bad one refused whole
    local car = carOf(allCars()[5])
    car.ecu = { timing = 4, final = -3, shift = 6 }
    local fig = Dyno.figures(car)
    local again = Dyno.carOf(Dyno.checkFigures(fig))
    local a, b = Dyno.simulate(Dyno.carOf(fig), false, nil), Dyno.simulate(again, false, nil)
    check(a.count == b.count and a.peak.hp.hp == b.peak.hp.hp, 'a tuned run: the same from its figures')
    local plain = {}
    for k, x in pairs(car) do plain[k] = x end
    plain.ecu = nil
    check(Dyno.simulate(plain, false, nil).peak.hp.hp ~= a.peak.hp.hp, 'a tuned run reads differently from the car\'s own')
    fig.ecu = { timing = 40 }
    check(Dyno.checkFigures(fig) == nil, 'figures with a tune out of range: refused whole')

    -- the server: one tuner to a dyno, the tune checked and written, the fuel rate asked
    local data, rate, written = {}, {}, nil
    H.core = {
        GetVehicleData = function(_, id, key) return data[id] and data[id][key] end,
        SetVehicleData = function(_, id, key, value)
            data[id] = data[id] or {}
            data[id][key] = value
            written = value
            return true
        end,
        GetVehicleStat = function(_, _, name) return name == 'fuel' and 80.0 or nil end,
        GetVehicle = function() return { netId = 5 } end,
        GetVehicleDriver = function() return nil end,
        IsPlayerDrivingVehicle = function() return false end,
        IsVehicleKeyInIgnition = function() return true end,
        HasVehicleStat = function() return false end,
        SetVehicleStatUseRate = function(_, id, name, r) rate[id] = { name = name, r = r } return true end,
        ClearVehicleStatUseRate = function(_, id) rate[id] = nil return true end,
    }
    H.rope = {}
    H.load(true)
    local on = H.handlers
    local fig7 = Dyno.figures(carOf(allCars()[5]))
    local ok, why = on['whip_autos:ecuOpen'](1, nil, { vehicleId = 7 }, 'rwd', fig7)
    check(ok == false and why == 'This car has no ECU: fit one at Whiplash', 'open: no ECU, refused (' .. tostring(why) .. ')')
    data[7] = { [ECU_KEY] = Ecu.stock() }
    ok, why = on['whip_autos:ecuOpen'](1, nil, { vehicleId = 7 }, 'awd', fig7)
    check(ok == false and why == 'There is no car on the dyno', 'open: the car on another dyno, refused')
    local got = on['whip_autos:ecuOpen'](1, nil, { vehicleId = 7 }, 'rwd', fig7)
    check(type(got) == 'table' and got.can.fuel == true and got.can.turbo == false and got.tune.timing == 0,
        'open: the tune, and what this car can tune')
    ok, why = on['whip_autos:ecuOpen'](2, nil, { vehicleId = 7 }, 'rwd', fig7)
    check(ok == false and why == 'Someone is tuning the car on this dyno', 'open: a second tuner, refused')
    ok, why = on['whip_autos:dynoClaim'](2, nil, { vehicleId = 7 }, 'rwd', true)
    check(ok == false, 'a run by someone else while it is tuned: refused (' .. tostring(why) .. ')')
    local watchedOpen = H.sentOf('whip_autos:client:ecuState')
    check(#watchedOpen == 1 and watchedOpen[1].to == 2 and watchedOpen[1].args[2].open == true,
        'open: the other player near the dyno is shown it')

    -- over the limit: refused, nothing written (a rich mixture alone is more than the points)
    ok, why = on['whip_autos:ecuSave'](1, nil, 'rwd', { fuel = 10 })
    check(ok == false and written == nil, 'save: over the limit, refused (' .. tostring(why) .. ')')
    ok, why = on['whip_autos:ecuSave'](2, nil, 'rwd', { timing = 2 })
    check(ok == false and why == 'You are not tuning this car', 'save: by someone not tuning, refused')
    got, why = on['whip_autos:ecuSave'](1, nil, 'rwd', { timing = -2, fuel = -2, boost = 9 })
    check(type(got) == 'table' and written and written.timing == -2 and written.fuel == -2 and written.boost == 0,
        'save: written, a slider the car cannot use at 0 (' .. tostring(why) .. ')')
    H.dataListeners[ECU_KEY](7, written, false)
    check(rate[7] and rate[7].name == 'fuel' and math.abs(rate[7].r - Ecu.fuelRate(written)) < 1e-9, 'save: the fuel rate asked')
    H.dataListeners[ECU_KEY](7, nil, true)
    check(rate[7] == nil, 'the ECU off: the fuel rate taken back')

    -- what the program shows, passed on checked; closed: everyone shown it is told, and the dyno is free again
    H.sent = {}
    on['whip_autos:server:ecuState'](1, nil, 'rwd', { cursor = { 300, 200 }, focus = 'write', points = 3.2,
        changes = { { label = 'Peak power', text = '+12 hp (+4.0%)', tone = 'good' } } })
    on['whip_autos:server:ecuState'](1, nil, 'rwd', { cursor = { 9000, 200 } })
    on['whip_autos:server:ecuState'](1, nil, 'rwd', { changes = { { label = 'x', text = 'y', tone = 'loud' } } })
    on['whip_autos:server:ecuState'](2, nil, 'rwd', { focus = 'run' })
    local states = H.sentOf('whip_autos:client:ecuState')
    check(#states == 1 and states[1].args[2].focus == 'write' and states[1].args[2].points == 3.2
        and states[1].args[2].changes[1].tone == 'good', 'state: passed on checked, only from the tuner')
    on['whip_autos:server:ecuClose'](1, nil, 'rwd')
    states = H.sentOf('whip_autos:client:ecuState')
    check(states[#states] and states[#states].args[2].open == false, 'close: the watchers told')
    got = on['whip_autos:ecuOpen'](2, nil, { vehicleId = 7 }, 'rwd', fig7)
    check(type(got) == 'table', 'close: another player may tune it now')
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
