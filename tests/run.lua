-- whip_autos tests (plain Lua 5.4): lua54 tests/run.lua [model|tie|bill|ecu|screen ...]
--   model  shared/dyno.lua: every run of tests/cars.lua's cars (power and road, build boost, nitrous, a cut) reads as
--          tests/dyno_expected.lua has it; a crash ends a run braked and replays the same; the engine list's power and
--          torque; a run too long is capped; the road run fits the times measured in game; a wobble (the server's)
--          falls inside the drive
--   tie    server/dyno.lua's straps, wobbles and crashes, with whip_core and whip_rope stood in for
--   bill   server/dyno.lua's auto nitrous billing: the bottle drains as the run goes, ends down exactly what it burned,
--          and gets back what was billed past a stop heard late
--   ecu    shared/ecu.lua's sliders and what a tune adds up to on the model (Dyno.summary), and server/ecu.lua: one
--          tuner to a dyno, the tune checked and written, the points cap, what is passed on to the games near it
--   limits shared/ecu.lua's fuel rate and torque at the sliders' ends; a two-gear car's spin up kept to its limiter
--   claims server/dyno.lua: a driven claim only on the deck, one go a claim, a claim again ends the run first, the
--          bottle's toggles never back in time and their re-billing capped
--   tuner  server/ecu.lua: Config.WhoCanModify, a tune without the boost scored where the turbo is, the turbo counted
--          whatever the figures say, figures the model cannot measure refused
--   screen client/dyno_screen.lua: what its page is told of a run adds up to the run as the model has it, as it goes and
--          once it is over, whenever the screen comes into view
--   faces  client/dyno_screen.lua: each stand wears its cell's face or the ready one, never a live face with no browser
--          on it (one coming up, made again at another size, or never up); faces that will not load asked for again
--   prices shared/shop.lua: the turbo and the ECU at their own prices, never nothing for a price config.lua lacks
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
        rest = rest + (n.roll or 0) + (n.psi or 0) + (n.gear or 0) + (n.nitrous and 1 or 0)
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

    for i, c in ipairs(cars) do
        local car = carOf(c)
        for _, given in ipairs(SETTINGS) do
            local s = given.s
            -- a crash at steps through the run: it ends, braked to a stop within 4 s, and replays the same
            local whole = Dyno.simulate(car, s)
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
        end
    end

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
    local capped = Dyno.simulate(slow)
    check(capped.capped == true and capped.length >= 239.9,
        ('a run too long: capped %s at %.1f s'):format(tostring(capped.capped), capped.length))
    check(Dyno.simulate(carOf(cars[1])).capped == nil, 'a run that ends in time is not capped')

    -- the road run against the times tests/cars.lua's cars took in game (/whiplashdyno calibrate), the bottle open from
    -- their nitrousAt revs: every mark a car reached in game reached here too, within FIT_RMS of its time (rms)
    local FIT_RMS = 0.135
    local sum, timed = 0.0, 0
    for _, c in ipairs(dofile(H.root .. '/tests/cars.lua')) do
        local sim = Dyno.begin(carOf(c), { road = true })
        while sim.step(c.nitrousAt > 0 and sim.run.now.r >= c.nitrousAt) do end
        local road = sim.finish().road
        for _, m in ipairs(Dyno.ROAD_MARKS) do
            local measured = c['m' .. m]
            if measured then
                check(road[m] ~= nil, ('fit: car %d (%s) reaches %d mph, as in game'):format(c.n, c.model, m))
                local e = ((road[m] or 0.0) - measured) / measured
                sum, timed = sum + e * e, timed + 1
            end
        end
    end
    local rms = math.sqrt(sum / math.max(1, timed))
    check(timed > 60 and rms <= FIT_RMS, ('fit: the road run within %.1f%% (rms) of %d times in game, %.2f%% now'):format(
        FIT_RMS * 100, timed, rms * 100))

    -- a wobble (the server picks it: DynoServer.wobbleFor): from 2 s, a 1-3 s window, inside the drive with the bottle
    -- open all the way (each one picked runs the drive twice: 40 draws a car and setting)
    H.load(true)
    local draws, picked = 0, 0
    for i, c in ipairs(cars) do
        local car = carOf(c)
        for _, given in ipairs(SETTINGS) do
            local s = given.s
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
                local w = DynoServer.wobbleFor(car, s, random)
                if w then
                    picked = picked + 1
                    local where = ('car %d %s, wobble %d-%d'):format(i, given.name, w.from, w.crash)
                    check(w.crash <= shortest + 1 or w.from * Dyno.STEP <= 2.01, where .. ': inside the drive')
                    local window = (w.crash - w.from) * Dyno.STEP
                    check(window >= 0.99 and window <= 3.01, where .. (': window %.2f s'):format(window))
                    check(w.from * Dyno.STEP >= 1.99, where .. ': from 2 s')
                end
            end
        end
    end
    check(math.abs(picked / draws - 0.5) < 0.05, ('a wobble half the time: %d of %d'):format(picked, draws))
end)

-- ============================================================================
-- The server's runs: one car, and the look of it on its dyno
-- ============================================================================

local CAR = { force = 0.3385, mass = 1448, flatVel = 149.8, limiter = 8000, idle = 800, nitrous = 3.0,
              ratios = { 3.333, 1.934, 1.358, 1.054, 0.9 }, rollerKg = 4000, inertia = 1.0 }
local LOOK = { tyre = 50.0, spin = -1, drums = { -1.6, 1.0 }, turns = { true, true },
               held = { x = 0.0, y = -0.3, z = 0.9, pitch = 0.4, ride = 0.07 } }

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
    local ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno1', tieLook)
    check(ok == false and why == 'Someone is at the wheel', 'refused with someone at the wheel: ' .. tostring(why))
    driver = nil
    local high = {}
    for k, v in pairs(tieLook) do high[k] = v end
    high.floor = 2.0
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno1', high)
    check(ok == false, 'refused with the floor 2 m off: ' .. tostring(why))
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno2', tieLook)
    check(ok == false and why == 'There is no car on the dyno', 'a car on dyno 1 refused at dyno 2: ' .. tostring(why))
    -- a dyno of the ten with no place in Config.Dyno.Places stands nowhere: a tie or a run there is refused
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno5', tieLook)
    check(ok == false, 'a tie at a dyno with no place refused: ' .. tostring(why))
    ok, why = on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'dyno5', false)
    check(ok == false, 'a run at a dyno with no place refused: ' .. tostring(why))
    check(DynoBed.placeOf(DynoBed.PLACE.dyno5) == nil and DynoBed.placeOf(DynoBed.PLACE.dyno3) ~= nil,
          'dynos 1 to 3 have a place, 5 has none')
    -- a stand stands in front of its dyno, facing as it does, unless its row places it on its own
    local s1, h1, own1 = DynoBed.standOf(DynoBed.PLACE.dyno1)
    check(s1 ~= nil and math.abs(s1.x) < 1e-6 and math.abs(s1.y - DynoBed.STAND_AT[2]) < 1e-6 and h1 == 0.0
          and not own1, 'dyno 1\'s stand in front of it')
    Config.Dyno.Places[2].stand = vector4(12, 5, 0, 90)
    local s2, h2, own2 = DynoBed.standOf(DynoBed.PLACE.dyno2)
    check(own2 and s2 ~= nil and s2.x == 12 and s2.y == 5 and h2 == 90, 'dyno 2\'s stand where its row puts it')
    Config.Dyno.Places[2].stand = nil
    check(DynoBed.standOf(DynoBed.PLACE.dyno5) == nil, 'a dyno with no place has no stand')
    check(lastRope == 0, 'nothing made by the refusals')

    -- tied down: three straps made slack and taken in over 1.6 s
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno1', tieLook)
    check(ok == true, 'tie taken: ' .. tostring(why))
    check(lastRope == 3, 'three straps made')
    local slack = ropes[1] and ropes[1].length or 0
    check(#lengths == 3 and lengths[1].secs == 1.6 and lengths[1].length < slack, 'each strap taken in, over 1.6 s')
    check(lastTie() and lastTie().state == 'tying', 'tied: its state told')
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno1', tieLook)
    check(ok == false, 'refused twice: ' .. tostring(why))
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 7 }, 'dyno2', tieLook)
    check(ok == false, 'the tied car refused on another dyno: ' .. tostring(why))

    -- a run on the tied car: never a wobble, whatever the dice; untied only once it is over
    H.dice = { 0.0, 0.0, 0.0, 0.0 }
    on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'dyno1', false)
    on['whip_autos:server:dynoGo'](1, nil, 'dyno1', figures, LOOK)
    check(lastRun() and lastRun().wobble == nil, 'a tied run: no wobble')
    ok, why = on['whip_autos:dynoUntie'](2, nil, 'dyno1')
    check(ok == false, 'untie refused mid-run: ' .. tostring(why))
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno1', 100, false)
    lengths = {}
    ok = on['whip_autos:dynoUntie'](2, nil, 'dyno1')
    check(ok == true, 'untie taken')
    check(#lengths == 3 and lengths[1].secs == 0.6, 'untie: let out over 0.6 s')
    check(lastTie() and lastTie().state == 'releasing', 'untie: releasing')
    H.advance(800)
    check(lastTie() == nil and next(ropes) == nil, 'untie: the straps taken off')

    --- The car moved onto a dyno's deck (the three stand 10 m apart along x).
    local function onDeckOf(place) H.carPos = vec(({ dyno1 = 0, dyno2 = 10, dyno3 = 20 })[place], 0, 0.5) end

    --- An untied run that wobbles (a 1.2 s window, early in the drive), from claim to go: its info.
    local function wobblingRun(place)
        H.dice = { 0.1, 0.1, 0.1, 0.1 }
        onDeckOf(place)
        on['whip_autos:dynoClaim'](1, nil, { vehicleId = 8 }, place, false)
        on['whip_autos:server:dynoGo'](1, nil, place, figures, LOOK)
        return lastRun()
    end

    -- not stopped: the runner is told once, and the step it says its car came off at is kept once
    H.sent = {}
    local w = wobblingRun('dyno1').wobble
    check(w ~= nil and w.crash > w.from, 'a wobble picked')
    if not w then return end
    check(math.abs((w.crash - w.from) * Dyno.STEP - 1.2) < 0.02, ('wobble window %.2f s'):format((w.crash - w.from) * Dyno.STEP))
    H.advance(math.floor(w.crash * Dyno.STEP * 1000) + 600)
    local told = H.sentOf('whip_autos:client:dynoCrash')
    check(#told == 1 and told[1].to == 1 and told[1].args[1] == 'dyno1', 'crash: the runner told, once')
    on['whip_autos:server:dynoCrashed'](1, nil, 'dyno1', w.crash + 20)
    check(lastRun().crashStep == w.crash + 20, 'crash: its step kept')
    on['whip_autos:server:dynoCrashed'](1, nil, 'dyno1', w.crash + 90)
    check(lastRun().crashStep == w.crash + 20, 'crash: kept once')
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno1', w.crash + 300, false)

    -- stopped by the button in time, the runner's cut heard only after the window: the press counts
    H.sent = {}
    w = wobblingRun('dyno2').wobble
    H.advance(math.floor((w.from + 30) * Dyno.STEP * 1000))
    on['whip_autos:server:dynoStop'](2, nil, 'dyno2')
    H.advance(math.floor((w.crash - w.from) * Dyno.STEP * 1000) + 200)
    on['whip_autos:server:dynoCut'](1, nil, 'dyno2', w.crash + 40)
    H.advance(1500)
    check(#H.sentOf('whip_autos:client:dynoCrash') == 0 and lastRun().crashStep == nil, 'stopped by the button: no crash')
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno2', w.crash + 300, false)

    -- cut by its driver before the step: no crash
    H.sent = {}
    w = wobblingRun('dyno3').wobble
    H.advance(math.floor((w.crash - 10) * Dyno.STEP * 1000))
    on['whip_autos:server:dynoCut'](1, nil, 'dyno3', w.crash - 10)
    H.advance(2500)
    check(#H.sentOf('whip_autos:client:dynoCrash') == 0, 'cut in time: no crash')
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno3', w.crash + 300, false)

    -- its runner never says: the server takes the wobble's step
    H.sent = {}
    w = wobblingRun('dyno1').wobble
    H.advance(math.floor(w.crash * Dyno.STEP * 1000) + 600 + 1600)
    check(lastRun().crashStep == w.crash, 'a silent runner: the crash taken at the wobble\'s step')
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno1', w.crash + 300, false)

    -- a car on a run on one dyno cannot be tied on another
    H.dice = {}
    onDeckOf('dyno3')
    on['whip_autos:dynoClaim'](1, nil, { vehicleId = 11 }, 'dyno3', false)
    H.carPos = vec(10, 0, 0.5)
    ok, why = on['whip_autos:dynoTie'](2, nil, { vehicleId = 11 }, 'dyno2', tieLook)
    check(ok == false and why == 'This car is on a run', 'a car on a run refused: ' .. tostring(why))
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno3', 0, false)

    -- a tied car driven off its dyno: let go of
    H.carPos = vec(10, 0, 0.5)
    on['whip_autos:dynoTie'](2, nil, { vehicleId = 9 }, 'dyno2', tieLook)
    check(lastTie() ~= nil, 'tied at dyno 2')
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
        on['whip_autos:server:dynoSettings'](1, nil, 'dyno1', false, 4000)
        local claim = on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'dyno1', false)
        local seconds = PowerNitrous.BOTTLE / PowerNitrous.burnPerSec
        check(type(claim) == 'table' and math.abs(claim.bottle - seconds) < 1e-9,
            case.name .. (': the claim takes the bottle (%g s)'):format(seconds))
        on['whip_autos:server:dynoGo'](1, nil, 'dyno1', figures, LOOK)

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
                on['whip_autos:server:dynoCut'](1, nil, 'dyno1', cutStep)
                cutSent = true
            end
        end
        local endStep = math.min(steps(), length)
        local f = Dyno.follow(Dyno.carOf(figures), claim, { toggles = {}, cutStep = cutStep })
        f.to(endStep)
        local burned = f.sim.finish().autoNitrous
        on['whip_autos:server:dynoRelease'](1, nil, 'dyno1', endStep, true)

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

test('ecu', function()
    H.load(false)

    -- a tune, checked
    local t = Ecu.clean({ ignition = 3.4, fuel = 'x' })
    check(t == nil, 'a slider that is not a number refuses the tune')
    t = Ecu.clean({ ignition = 3.4, fuel = -12, cam = 9.6 })
    check(t and t.ignition == 3 and t.fuel == -10 and t.cam == 10 and t.nitrous == 0 and t.boost == nil and t.v == 1,
        'sliders rounded, kept in range, missing ones 0 (the boost stays missing: the turbo says it)')
    t = Ecu.clean({ fuel = 5, boost = 5 }, { turbo = false, fuel = false })
    check(t and t.fuel == 0 and t.boost == nil, 'a slider the car cannot use is 0 (the boost: missing)')
    check(Ecu.kept({ v = 1, cam = 2, boost = 4 }).boost == nil, 'the boost is not kept with the tune: the turbo keeps it')
    check(Ecu.checkFigure({ ignition = 2.5 }) == nil and Ecu.checkFigure({ cam = 11 }) == nil
        and Ecu.checkFigure({ boost = -10 }) ~= nil and Ecu.checkFigure({}).boost == nil,
        'a tune from another game: whole numbers in range, or refused; the boost may be missing')

    -- the boost slider is the turbo's psi: the middle where a turbo is fitted, the ends the range, each notch its own
    check(Ecu.psiOf(0) == PowerTurbo.psi and Ecu.psiOf(-Ecu.STEPS) == PowerTurbo.minPsi
        and Ecu.psiOf(Ecu.STEPS) == PowerTurbo.maxPsi, 'boost: the middle is the fitted psi, the ends the range')
    local backAndForth = true
    for n = -Ecu.STEPS, Ecu.STEPS do backAndForth = backAndForth and Ecu.notchOf(Ecu.psiOf(n)) == n end
    check(backAndForth, 'boost: every notch a psi of its own, and back')
    local low, high = PowerTurbo.stage(PowerTurbo.minPsi), PowerTurbo.stage(PowerTurbo.maxPsi)
    check(low and high and high.spool > low.spool and high.gain > low.gain and PowerTurbo.stage(PowerTurbo.maxPsi + 1) == nil,
        'boost: more spools slower for more torque, nothing outside the range')

    -- what each slider does
    check(Ecu.torque({ ignition = 10 }, 0.5) > 1 and Ecu.torque({ ignition = 10 }, 1.0) < 1
        and Ecu.torque({ ignition = -10 }, 0.5) < 1 and Ecu.torque({ ignition = -10 }, 1.0) > 1,
        'ignition: advance more torque low and mid and less at the top; retard the other way')
    check(Ecu.torque({ cam = 10 }, 0.5) < 1 and Ecu.torque({ cam = 10 }, 0.95) > 1
        and Ecu.torque({ cam = -10 }, 0.5) > 1 and Ecu.torque({ cam = -10 }, 0.95) < 1,
        'cam: the torque lower and holding on later, or higher and falling sooner')
    check(Ecu.torque({ fuel = 10 }, 0.6) > 1 and Ecu.torque({ fuel = -10 }, 0.6) < 1, 'fuel: rich more torque, lean less')
    check(Ecu.torque(nil, 0.5) == 1.0 and Ecu.torque(Ecu.stock(), 0.9) == 1.0, 'no tune: no torque change')
    local per = Config.Ecu.FuelPerNotch / 100
    check(math.abs(Ecu.fuelRate({ ignition = 3, cam = 2, nitrous = -4, boost = 4 }) - (1 + 9 * per)) < 1e-9
        and math.abs(Ecu.fuelRate({ ignition = -3, cam = -2, boost = -4 }) - (1 + 5 * per)) < 1e-9
        and math.abs(Ecu.fuelRate({ cam = -10 }) - (1 + 10 * per)) < 1e-9
        and math.abs(Ecu.fuelRate({ fuel = 10 }) - (1 + 10 * per)) < 1e-9 and Ecu.fuelRate({ fuel = -10 }) < 1.0,
        'fuel use: the timing either way and the others right of the middle burn more, the lean side less')
    check(Ecu.jet({ nitrous = 10 }) > 1 and Ecu.jet({ nitrous = -10 }) < 1 and Ecu.jet(nil) == 1.0
        and Ecu.nitrous({ nitrous = 10 }, 3.0) > 3.0 and Ecu.nitrous({ nitrous = -10 }, 3.0) < 3.0,
        'nitrous jet: a bigger shot or a smaller one')
    local base = carOf(allCars()[12])
    base.turbo, base.nitrous = PowerTurbo.stage(PowerTurbo.psi), 3.0
    local tuned = Ecu.car(Ecu.withTune(base, { boost = 6, nitrous = 5 }))
    check(tuned.turbo.psi == Ecu.psiOf(6) and tuned.nitrous > base.nitrous, 'the model car: the draft\'s boost and jet')
    check(Ecu.car(Ecu.withTune(base, { cam = 3 })).turbo == base.turbo, 'the model car: a tune with no boost leaves its turbo')
    check(Ecu.turboOf({ boost = 6 }, base.turbo).psi == Ecu.psiOf(6) and Ecu.turboOf({ boost = 6 }, nil) == nil
        and Ecu.turboOf({}, base.turbo) == base.turbo, 'the boost slider\'s turbo: only on a car with one')
    local okUse, whyNot = Ecu.usable(Ecu.SLIDERS[4], { turbo = false, fuel = true })
    check(okUse == false and whyNot == 'No turbo' and Ecu.usable(Ecu.SLIDERS[1], { turbo = false, fuel = false }) == true,
        'a slider a car cannot use says why')

    -- on every test car (with whip's top speed bonus, as in game), on the dyno and the road: the cam's top end is more
    -- peak power for a slower 0-60, its low end more torque and a quicker 0-60 for less power; advancing the ignition
    -- gives torque, and a turbo turned up gives power
    for i, c in ipairs(allCars()) do
        local car = carOf(c)
        car.gearFlatVel = car.gearFlatVel + 35 * 1.609344 * 0.9 / 1.2
        if car.turbo then car.turbo = PowerTurbo.stage(PowerTurbo.psi) end     -- as an untuned ECU has it
        local own = Dyno.summary(car)
        local function figuresWith(tune) return Dyno.summary(Ecu.withTune(car, tune)) end
        local camTop, camLow = figuresWith({ cam = 10 }), figuresWith({ cam = -10 })
        local s60, top60, low60 = own.s60 or 0, camTop.s60 or 0, camLow.s60 or 0
        check(camTop.hp > own.hp and top60 > s60, ('car %d cam +10: power %+.1f%%, 0-60 %+.2f s'):format(i,
            (camTop.hp / own.hp - 1) * 100, top60 - s60))
        check(camLow.hp < own.hp and camLow.tq > own.tq and low60 < s60,
            ('car %d cam -10: power %+.1f%%, torque %+.1f%%, 0-60 %+.2f s'):format(i, (camLow.hp / own.hp - 1) * 100,
                (camLow.tq / own.tq - 1) * 100, low60 - s60))
        local adv = figuresWith({ ignition = 10 })
        check(adv.tq > own.tq, ('car %d ignition +10: torque %+.1f%%'):format(i, (adv.tq / own.tq - 1) * 100))
        if car.turbo then
            local up = figuresWith({ boost = Ecu.STEPS })
            check(up.hp > own.hp, ('car %d boost +10: power %+.1f%%'):format(i, (up.hp / own.hp - 1) * 100))
        end
        check(math.abs(Dyno.points(own, own)) < 1e-9, 'no tune: no points')
    end

    -- the jet on the dyno: auto nitrous empties the same bottle faster with a bigger shot
    local nosCar = carOf(allCars()[5])
    nosCar.nitrous = 3.0
    local settings = { nosRpm = 4000, bottle = 3.0 }
    local plainRun = Dyno.simulate(nosCar, settings)
    local bigRun = Dyno.simulate(Ecu.withTune(nosCar, { nitrous = 10 }), settings)
    check(bigRun.nitrousSeconds < plainRun.nitrousSeconds * 0.8 and math.abs(bigRun.autoNitrous - plainRun.autoNitrous) < 0.05,
        ('nitrous jet: the bottle open %.2f s against %.2f s, the same bottle burned'):format(bigRun.nitrousSeconds,
            plainRun.nitrousSeconds))

    -- a run with a tune: the same on every game (its figures carry the tune), and a bad one refused whole
    local car = carOf(allCars()[5])
    car.ecu = { ignition = 4, cam = -3, nitrous = 6 }
    local fig = Dyno.figures(car)
    local again = Dyno.carOf(Dyno.checkFigures(fig))
    local a, b = Dyno.simulate(Dyno.carOf(fig)), Dyno.simulate(again)
    check(a.count == b.count and a.peak.hp.hp == b.peak.hp.hp, 'a tuned run: the same from its figures')
    check(Dyno.simulate(Ecu.withTune(car, nil)).peak.hp.hp ~= a.peak.hp.hp, 'a tuned run reads differently from the car\'s own')
    fig.ecu = { ignition = 40 }
    check(Dyno.checkFigures(fig) == nil, 'figures with a tune out of range: refused whole')

    -- the server: one tuner to a dyno, the tune checked and written with the boost as the turbo's psi, what it burns
    -- asked of whip_core
    local data, rates, writes = {}, {}, 0
    local function put(id, key, value)
        data[id] = data[id] or {}
        data[id][key] = value
    end
    H.core = {
        GetVehicleData = function(_, id, key) return data[id] and data[id][key] end,
        SetVehicleData = function(_, id, key, value)
            writes = writes + 1
            if type(key) == 'table' then
                for k, v in pairs(key) do put(id, k, v) end
            else
                put(id, key, value)
            end
            return true
        end,
        GetVehicleStat = function(_, _, name) return name == 'fuel' and 80.0 or nil end,
        GetVehicle = function() return { netId = 5 } end,
        GetVehicleDriver = function() return nil end,
        IsPlayerDrivingVehicle = function() return false end,
        IsVehicleKeyInIgnition = function() return true end,
        HasVehicleStat = function() return false end,
        SetVehicleStatUseRate = function(_, id, name, r) rates[id .. name] = r return true end,
        ClearVehicleStatUseRate = function(_, id, name) rates[id .. name] = nil return true end,
    }
    H.rope = {}
    H.load(true)
    local on = H.handlers
    local turboCar = carOf(allCars()[5])
    turboCar.turbo = PowerTurbo.stage(PowerTurbo.psi)
    local fig7 = Dyno.figures(turboCar)
    local ok, why = on['whip_autos:ecuOpen'](1, nil, { vehicleId = 7 }, 'dyno1', fig7)
    check(ok == false and why == 'This car has no ECU: fit one at Whiplash', 'open: no ECU, refused (' .. tostring(why) .. ')')
    data[7] = { [ECU_KEY] = Ecu.stock(), [TUNING_TURBO_KEY] = { psi = 20 } }
    ok, why = on['whip_autos:ecuOpen'](1, nil, { vehicleId = 7 }, 'dyno2', fig7)
    check(ok == false and why == 'There is no car on the dyno', 'open: the car on another dyno, refused')
    local got = on['whip_autos:ecuOpen'](1, nil, { vehicleId = 7 }, 'dyno1', fig7)
    check(type(got) == 'table' and got.can.fuel == true and got.can.turbo == true and got.tune.cam == 0
        and got.tune.boost == Ecu.notchOf(20), 'open: the tune, its boost where the turbo is, and what this car can tune')
    ok, why = on['whip_autos:ecuOpen'](2, nil, { vehicleId = 7 }, 'dyno1', fig7)
    check(ok == false and why == 'Someone is tuning the car on this dyno', 'open: a second tuner, refused')
    ok, why = on['whip_autos:dynoClaim'](2, nil, { vehicleId = 7 }, 'dyno1', true)
    check(ok == false, 'a run by someone else while it is tuned: refused (' .. tostring(why) .. ')')
    local watchedOpen = H.sentOf('whip_autos:client:ecuState')
    check(#watchedOpen == 1 and watchedOpen[1].to == 2 and watchedOpen[1].args[2].open == true,
        'open: the other player near the dyno is shown it')

    -- with a cap on points: over it, refused and nothing written
    H.setConfig('Ecu', 'Points', 5)
    ok, why = on['whip_autos:ecuSave'](1, nil, 'dyno1', { fuel = 10, boost = 10 })
    check(ok == false and writes == 0, 'save: over the cap, refused (' .. tostring(why) .. ')')
    H.setConfig('Ecu', 'Points', 0)
    ok, why = on['whip_autos:ecuSave'](2, nil, 'dyno1', { cam = 2 })
    check(ok == false and why == 'You are not tuning this car', 'save: by someone not tuning, refused')
    got, why = on['whip_autos:ecuSave'](1, nil, 'dyno1',
        { ignition = 3, cam = -2, fuel = 10, boost = 10, nitrous = -5 })
    local kept = data[7][ECU_KEY]
    check(got == true and writes == 1 and kept.ignition == 3 and kept.fuel == 10 and kept.boost == nil
        and data[7][TUNING_TURBO_KEY].psi == PowerTurbo.maxPsi,
        'save: no cap, written in one write, the boost as the turbo\'s psi (' .. tostring(why) .. ')')
    H.dataListeners[ECU_KEY]({ vehicleId = 7, key = ECU_KEY, value = kept, cleared = false })
    local withBoost = {}
    for k, v in pairs(kept) do withBoost[k] = v end
    withBoost.boost = Ecu.STEPS
    check(math.abs((rates['7fuel'] or 0) - Ecu.fuelRate(withBoost)) < 1e-9 and math.abs((rates['7nitro'] or 0) - Ecu.jet(kept)) < 1e-9,
        'save: the fuel rate (the boost\'s notches with it) and the nitrous rate asked')
    data[7][ECU_KEY] = nil
    H.dataListeners[ECU_KEY]({ vehicleId = 7, key = ECU_KEY, cleared = true })
    check(rates['7fuel'] == nil and rates['7nitro'] == nil and data[7][TUNING_TURBO_KEY].psi == PowerTurbo.psi,
        'the ECU off: the rates taken back, the turbo back to the boost it was fitted at')

    -- what the program shows, passed on checked; closed: everyone shown it is told, and the dyno is free again
    H.sent = {}
    data[7][ECU_KEY] = Ecu.stock()
    on['whip_autos:server:ecuState'](1, nil, 'dyno1', { cursor = { 300, 200 }, focus = 'write', points = 3.2,
        changes = { { label = 'Peak power', text = '+12 hp (+4.0%)', tone = 'good' } }, labels = { boost = '20 psi' } })
    on['whip_autos:server:ecuState'](1, nil, 'dyno1', { cursor = { 9000, 200 } })
    on['whip_autos:server:ecuState'](1, nil, 'dyno1', { changes = { { label = 'x', text = 'y', tone = 'loud' } } })
    on['whip_autos:server:ecuState'](2, nil, 'dyno1', { focus = 'run' })
    local states = H.sentOf('whip_autos:client:ecuState')
    check(#states == 1 and states[1].args[2].focus == 'write' and states[1].args[2].points == 3.2
        and states[1].args[2].changes[1].tone == 'good' and states[1].args[2].labels == nil,
        'state: passed on checked, only from the tuner (labels are each game\'s own, from the values)')

    -- a watcher who walks out of range is told it closed, then shown nothing; back near, it is shown it whole again
    H.sent = {}
    H.playerPos[2] = vec(500, 0, 0.5)
    on['whip_autos:server:ecuState'](1, nil, 'dyno1', { focus = 'reset' })
    on['whip_autos:server:ecuState'](1, nil, 'dyno1', { focus = 'exit' })
    states = H.sentOf('whip_autos:client:ecuState')
    check(#states == 1 and states[1].to == 2 and states[1].args[2].open == false,
        'out of range: told it closed, then nothing (' .. #states .. ' sent)')
    H.sent = {}
    H.playerPos[2] = nil
    on['whip_autos:server:ecuState'](1, nil, 'dyno1', { focus = 'run' })
    states = H.sentOf('whip_autos:client:ecuState')
    check(#states == 2 and states[1].args[2].open == true and states[2].args[2].focus == 'run'
        and states[2].args[2].points == 3.2, 'back in range: shown how it opened, then everything since')

    on['whip_autos:server:ecuClose'](1, nil, 'dyno1')
    states = H.sentOf('whip_autos:client:ecuState')
    check(states[#states] and states[#states].args[2].open == false, 'close: the watchers told')
    got = on['whip_autos:ecuOpen'](2, nil, { vehicleId = 7 }, 'dyno1', fig7)
    check(type(got) == 'table', 'close: another player may tune it now')
end)

-- ============================================================================
-- limits: what a tune, a claim and a run's messages may do at their extremes
-- ============================================================================

test('limits', function()
    H.load(false)

    -- a tune's fuel rate stays within what whip_core takes (10 times); its torque stays above nothing at every
    -- slider's end, the torque settings set past their rows
    H.setConfig('Ecu', 'FuelPerNotch', 100)
    check(Ecu.fuelRate({ ignition = 10, cam = 10, fuel = 10, boost = 10, nitrous = 10 }) == 10.0,
        'fuel rate: 10 at the most')
    for _, k in ipairs({ 'Ignition', 'Cam', 'Mixture' }) do H.setConfig('Ecu', k, 100) end
    local least = math.huge
    for _, i in ipairs({ -10, 10 }) do
        for _, c in ipairs({ -10, 10 }) do
            for _, f in ipairs({ -10, 10 }) do
                for k = 0, 16 do
                    least = math.min(least, Ecu.torque({ ignition = i, cam = c, fuel = f }, 0.2 + k * 0.05))
                end
            end
        end
    end
    check(least >= 0.1, ('torque: above nothing at the sliders\' ends (%.3f at the least)'):format(least))

    -- a car of two gears far apart: never past its limiter in the spin up, and on to its pull
    local two = carOf(allCars()[1])
    two.ratios = { 3.3333, 0.9 }
    local sim = Dyno.begin(two, nil)
    local most = 0.0
    while sim.step(false) do
        if sim.run.now.phase == Dyno.SPIN then most = math.max(most, sim.run.now.r) end
    end
    check(most <= 1.0 and sim.finish().peak ~= nil, ('two gears: the spin up at most %.3f of the limiter'):format(most))
end)

test('claims', function()
    H.core = {
        HasVehicleStat = function(_, _, name) return name == 'nitro' end,
        GetVehicleStat = function(_, _, name) return name == 'nitro' and PowerNitrous.BOTTLE or nil end,
        AddVehicleStat = function() return true end,
        ClearVehicleStat = function() return true end,
        GetVehicle = function() return { netId = 5 } end,
        IsPlayerDrivingVehicle = function() return true end,
        GetVehicleDriver = function() return 1 end,
    }
    H.rope = {}
    H.load(true)
    local on = H.handlers
    local figures = Dyno.figures(CAR)
    local function lastRun()
        local l = H.sentOf('whip_autos:client:dynoRun')
        return l[#l] and l[#l].args[2]
    end

    -- a driven claim: only with the car on that dyno's deck
    local ok, why = on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'dyno2', false)
    check(ok == false and why == 'Drive onto the dyno first',
        'a driven car off the deck: refused (' .. tostring(why) .. ')')

    -- one run a claim: a second go is refused, and the run going stays
    check(type(on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'dyno1', false)) == 'table', 'claimed')
    check(on['whip_autos:server:dynoGo'](1, nil, 'dyno1', figures, LOOK) == true, 'the run started')
    local first = lastRun()
    ok, why = on['whip_autos:server:dynoGo'](1, nil, 'dyno1', figures, LOOK)
    check(ok == false and lastRun().id == first.id, 'a second go on one claim: refused (' .. tostring(why) .. ')')

    -- claimed again by the same game: its run there is ended first, then a new one starts
    H.advance(1000)
    check(type(on['whip_autos:dynoClaim'](1, nil, { vehicleId = 7 }, 'dyno1', false)) == 'table', 'claimed again')
    check(lastRun().id == first.id and lastRun().endStep ~= nil, 'claimed again: the run going ended first')
    check(on['whip_autos:server:dynoGo'](1, nil, 'dyno1', figures, LOOK) == true and lastRun().id ~= first.id,
        'claimed again: a new run')
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno1', 0, false)

    -- the bottle's toggles on a billed run: none back in time, a repeat dropped, and the run worked out again
    -- MAX_REDOS (20) times at the most for toggles heard after it was billed past them
    H.carPos = vec(10, 0, 0.5)
    on['whip_autos:server:dynoSettings'](1, nil, 'dyno2', false, 4000)
    on['whip_autos:dynoClaim'](1, nil, { vehicleId = 8 }, 'dyno2', false)
    -- every working out of the run counted (set through rawset: a stand-in, not the model's own)
    local follows, follow = 0, Dyno.follow
    rawset(Dyno, 'follow', function(...)
        follows = follows + 1
        return follow(...)
    end)
    on['whip_autos:server:dynoGo'](1, nil, 'dyno2', figures, LOOK)
    H.advance(3000)
    local billed = follows
    local function passedOn() return #H.sentOf('whip_autos:client:dynoNitrous') end
    on['whip_autos:server:dynoNitrous'](1, nil, 'dyno2', 100, true)
    on['whip_autos:server:dynoNitrous'](1, nil, 'dyno2', 100, true)
    on['whip_autos:server:dynoNitrous'](1, nil, 'dyno2', 50, false)
    check(passedOn() == 1, ('toggles: a repeat and one back in time dropped (%d passed on)'):format(passedOn()))
    for i = 1, 60 do
        on['whip_autos:server:dynoNitrous'](1, nil, 'dyno2', 100, i % 2 == 0)
        H.advance(250)
    end
    rawset(Dyno, 'follow', follow)
    check(follows - billed <= 20 and passedOn() == 20,
        ('toggles: worked out again %d times, %d passed on'):format(follows - billed, passedOn()))
    on['whip_autos:server:dynoRelease'](1, nil, 'dyno2', 0, false)
end)

test('tuner', function()
    local data, writes, owner = {}, 0, nil
    H.core = {
        GetVehicleData = function(_, id, key) return data[id] and data[id][key] end,
        SetVehicleData = function(_, id, values)
            writes = writes + 1
            for k, v in pairs(values) do data[id][k] = v end
            return true
        end,
        GetVehicleStat = function(_, _, name) return name == 'fuel' and 80.0 or nil end,
        GetVehicle = function() return { netId = 5, owner = owner and { charId = owner } or nil } end,
        GetVehicleDriver = function() return nil end,
        IsPlayerDrivingVehicle = function() return false end,
        HasVehicleStat = function() return false end,
        SetVehicleStatUseRate = function() return true end,
        ClearVehicleStatUseRate = function() return true end,
    }
    H.rope = {}
    H.load(true)
    local on = H.handlers
    local turboCar = carOf(allCars()[5])
    turboCar.turbo = PowerTurbo.stage(PowerTurbo.psi)
    local fig = Dyno.figures(turboCar)
    data[7] = { [ECU_KEY] = Ecu.stock(), [TUNING_TURBO_KEY] = { psi = PowerTurbo.psi } }
    local me, them = { charId = 1 }, { charId = 50 }

    -- Config.WhoCanModify 'ownerTuning': only the car's owner tunes it, opening and writing alike
    Config.WhoCanModify, owner = 'ownerTuning', 50
    local ok, why = on['whip_autos:ecuOpen'](1, me, { vehicleId = 7 }, 'dyno1', fig)
    check(ok == false and why == 'Only this car\'s owner can tune its ECU', 'owners only: another refused the open ('
        .. tostring(why) .. ')')
    check(type(on['whip_autos:ecuOpen'](1, them, { vehicleId = 7 }, 'dyno1', fig)) == 'table',
        'owners only: its owner opens')
    owner = 99      -- sold while the program is open
    ok, why = on['whip_autos:ecuSave'](1, them, 'dyno1', { cam = 2 })
    check(ok == false and writes == 0, 'owners only: no write once it is someone else\'s (' .. tostring(why) .. ')')
    Config.WhoCanModify, owner = 'owner', nil
    check(on['whip_autos:ecuSave'](1, me, 'dyno1', { cam = 2 }) == true and writes == 1, 'a car nobody owns: anyone\'s')
    Config.WhoCanModify = 'anyone'

    -- with a cap: a tune without the boost is scored with the turbo where it is, not where it was fitted
    data[7][TUNING_TURBO_KEY] = { psi = PowerTurbo.maxPsi }
    local turned = Dyno.tunePoints(Dyno.carOf(fig), { boost = Ecu.STEPS })
    H.setConfig('Ecu', 'Points', turned / 2)
    writes = 0
    ok, why = on['whip_autos:ecuSave'](1, me, 'dyno1', { cam = 0 })
    check(turned > 2 and ok == false and writes == 0,
        ('the boost left out: scored at the turbo\'s %+.1f points (%s)'):format(turned, tostring(why)))
    ok, why = on['whip_autos:ecuSave'](1, me, 'dyno1', { cam = 0, boost = 0 })
    check(ok == true and data[7][TUNING_TURBO_KEY].psi == PowerTurbo.psi, 'the boost back to the middle: written ('
        .. tostring(why) .. ')')

    -- figures that say the car has no turbo: its turbo counts all the same
    on['whip_autos:server:ecuClose'](1, nil, 'dyno1')
    local noTurbo = Dyno.figures(turboCar)
    noTurbo.psi = 0.0
    check(type(on['whip_autos:ecuOpen'](1, me, { vehicleId = 7 }, 'dyno1', noTurbo)) == 'table',
        'opened, no turbo said')
    ok, why = on['whip_autos:ecuSave'](1, me, 'dyno1', { boost = Ecu.STEPS })
    check(ok == false, 'no turbo said: the boost still counts (' .. tostring(why) .. ')')
    H.setConfig('Ecu', 'Points', 0)
    on['whip_autos:server:ecuClose'](1, nil, 'dyno1')

    -- figures the model cannot measure a tune against: refused as the program opens
    local dead = Dyno.figures(turboCar)
    dead.force = 0.001
    ok, why = on['whip_autos:ecuOpen'](1, me, { vehicleId = 7 }, 'dyno1', dead)
    check(ok == false and why == 'The dyno could not read this vehicle', 'no power: refused (' .. tostring(why) .. ')')
    local slow = Dyno.figures(turboCar)
    slow.flatVel, slow.gearFlatVel = 50.0, 50.0
    ok, why = on['whip_autos:ecuOpen'](1, me, { vehicleId = 7 }, 'dyno1', slow)
    check(ok == false and tostring(why):find('60 mph', 1, true) ~= nil,
        'never reaches 60: refused (' .. tostring(why) .. ')')
end)

-- ============================================================================
-- screen
-- ============================================================================

test('screen', function()
    H.load(false)
    H.loadScreen()
    DynoScreen.put(101, 'dyno1', nil)

    --- The run on the page, put together from what it was told as html/dyno/screen.js puts it together.
    local function onPage()
        local s = {}
        for _, m in ipairs(H.page) do
            if m.type == 'start' and s.n ~= m.n then
                s = { n = m.n, marks = m.marks, points = {}, times = {} }
            elseif m.type == 'live' then
                s.times = m.times or s.times
                if m.points and m.has <= #s.points then
                    for i = #s.points, m.has + 1, -1 do s.points[i] = nil end
                    for _, p in ipairs(m.points) do s.points[#s.points + 1] = p end
                end
            elseif m.type == 'end' then
                s.ended, s.points, s.peak = m, m.points, m.peak
            end
        end
        return s
    end

    --- A run played a frame at a time on the dyno's screen, as client/dyno_live.lua shows one, until `stop(run)`.
    local function play(sim, stop)
        local run = sim.run
        while not stop(run) and sim.step(false) do
            if run.count % 2 == 0 then
                H.advance(17)
                DynoScreen.live('dyno1', run, false)
            end
        end
    end
    local function starts(car, settings)
        local sim = Dyno.begin(car, settings)
        DynoScreen.start('dyno1', sim.run, car)
        return sim
    end
    --- The page has a run's whole trace so far, reading for reading.
    local function tracked(run, what)
        H.advance(200)
        DynoScreen.live('dyno1', run, false)
        local s, tr = onPage(), run.trace
        local same = #s.points == tr.count
        for i = 1, same and tr.count or 0 do same = same and s.points[i][1] == math.floor(tr.rpm[i] + 0.5) end
        check(tr.count > 10 and same, ('%s: the page has the trace (%d of %d readings)'):format(what, #s.points, tr.count))
    end

    -- a pull, seen from its start; then out of range and back; then worked out again with the bottle open
    local car = carOf(allCars()[5])
    car.nitrous = 3.0
    local sim = starts(car)
    play(sim, function(run) return run.now.phase == Dyno.PULL and run.now.rpm >= 4000 end)
    tracked(sim.run, 'a pull from its start')
    H.carPos = vec(500, 0, 0)
    H.advance(1000)
    H.page = { H.page[1] }
    play(sim, function(run) return run.now.rpm >= 5000 end)
    check(#H.page <= 2, 'out of range: the page is told no reading')
    H.carPos = vec(0, 0, 0)
    H.advance(1000)
    tracked(sim.run, 'come into view half way')
    local again = Dyno.follow(car, nil, { toggles = { { step = sim.run.count - 300, on = true } } })
    again.to(sim.run.count)
    tracked(again.run, 'worked out again')
    local last = onPage().points
    check(last[#last][5] == 1 and last[1][5] == 0, 'worked out again: the bottle is open at its end')

    -- over: the page reads the model's curve and peaks
    while again.sim.step(false) do end
    local run = again.sim.finish()
    DynoScreen.finish('dyno1', run, true)
    local s = onPage()
    check(s.ended.finished == true and #s.points == #run.curve and s.peak.hp == Dyno.tenth(run.peak.hp.hp)
        and s.peak.tqRpm == run.peak.tq.rpm, 'a pull over: its curve and its peaks')

    -- a road run: each mark's time as it is reached, and the same once it is over
    sim = starts(car, { road = true })
    play(sim, function(r) return r.road[60] ~= nil end)
    H.advance(200)
    DynoScreen.live('dyno1', sim.run, false)
    s = onPage()
    local function secs(m) return math.floor(sim.run.road[m] * 100 + 0.5) / 100 end
    check(#s.marks == 3 and s.times[1] == secs(30) and s.times[2] == secs(60) and s.times[3] == false,
        'a road run: the marks reached so far')
    while sim.step(false) do end
    DynoScreen.finish('dyno1', sim.finish(), true)
    s = onPage()
    check(#s.points == sim.run.trace.count and s.peak.times[2] == secs(60) and s.peak.top == Dyno.tenth(sim.run.road.top),
        'a road run over: its readings and its times')
end)

test('faces', function()
    H.load(false)
    H.loadScreen()
    rawset(_G, 'CreateRuntimeTextureFromImage', function() return 1 end)     -- the ready picture is made
    -- five stands 2 m apart along x, the player at their start; each wears what it is handed
    rawset(_G, 'GetEntityMatrix', function(e)
        return vec(0, 1, 0), vec(1, 0, 0), vec(0, 0, 1), vec((e - 200) * 2, 0, 0)
    end)
    local worn, asked = {}, {}
    --- A stand whose face is made (`takes` true), refused at once (false, as the game refuses one) or after a while
    --- ('slow', a time-out).
    local function stand(i, takes)
        local e = 200 + i
        asked[e] = 0
        DynoScreen.put(e, 'dyno' .. i, function(model)
            asked[e] = asked[e] + 1
            if takes == 'slow' then Wait(6000) end
            local ok = takes == true
            worn[e] = ok and model or nil
            return ok and model ~= nil
        end)
    end
    for i = 1, 5 do stand(i, true) end
    local FACE, READY = DynoBed.FACES, DynoBed.READY_FACE

    H.advance(300)
    local all = true
    for e = 201, 205 do all = all and worn[e] == READY end
    check(all, 'faces: every stand with nothing to show wears the ready face')
    check(H.dictHeld and H.swaps.whip_dyno_ready == 'whip_dyno_still' and H.swaps.whip_dyno_live == nil,
        'faces: the ready texture is the still; no browser, no live swap')

    --- Is a stand wearing a live face with no browser's page on the live faces (their own texture: black)?
    local function black()
        if H.liveDui() then return false end
        for e = 201, 205 do
            for _, f in ipairs(FACE) do
                if worn[e] == f then return true end
            end
        end
        return false
    end
    --- The clock moved on `ms` a step at a time: true when no stand was black at any step and no browser went while
    --- its page was on the faces.
    local function neverBlack(ms)
        local seen, gone = false, H.goneOnFaces
        for _ = 1, ms // 50 do
            H.advance(50)
            seen = seen or black()
        end
        return not seen and H.goneOnFaces == gone
    end

    -- runs on dyno2 and dyno4: the nearer takes the full-size cell's face, the other a half-size one's, each the ready
    -- face until the browser is shown
    local car = carOf(allCars()[5])
    DynoScreen.start('dyno2', Dyno.begin(car).run, car)
    DynoScreen.start('dyno4', Dyno.begin(car).run, car)
    check(neverBlack(1500), 'faces: no stand black while the browser comes up')
    check(worn[202] == FACE[1] and worn[204] == FACE[2] and worn[201] == READY and worn[203] == READY
        and worn[205] == READY, 'faces: a stand with a run wears its cell\'s face, the rest the ready face')
    check(H.swaps.whip_dyno_live == 'whip_dyno_dui' and H.liveDui() == 1,
        'faces: the live texture is the browser once it is shown')

    -- the player walks to dyno4: it takes the full-size cell, and the faces change hands
    H.playerPos[1] = vec(8, 0, 0)
    H.advance(600)
    check(worn[204] == FACE[1] and worn[202] == FACE[2], 'faces: the faces follow the cells')

    -- up close the browser is made again, bigger: the one on the faces stays there until the new one is shown
    DynoScreen.sharp('dyno4')
    check(H.liveDui() == 1 and H.duis[2], 'faces: the browser on the faces stays while a bigger one comes up')
    check(neverBlack(1500) and H.liveDui() == 2 and not H.duis[1] and worn[204] == FACE[1],
        'faces: ... and goes once the bigger one is on the faces, no stand black meanwhile')
    -- back before the smaller one is up: the bigger one, still on the faces, is the browser again
    DynoScreen.sharp(nil)
    DynoScreen.sharp('dyno4')
    check(H.liveDui() == 2 and not H.duis[3] and neverBlack(1500) and H.liveDui() == 2,
        'faces: back to the size on the faces: that browser stays, the new one goes')
    -- a smaller one that never comes up: the bigger one stays on the faces
    H.duiDown[4] = true
    DynoScreen.sharp(nil)
    check(neverBlack(6000) and H.liveDui() == 2 and not H.duis[4],
        'faces: a browser that never comes up leaves the one on the faces')

    -- a stand whose ready face did not load in time is not asked again for a while
    DynoScreen.take(205)
    stand(5, 'slow')
    H.advance(8000)
    check(asked[205] == 1, ('faces: a face not loaded in time is not asked for again at once (%d)'):format(asked[205]))
    H.advance(30000)
    check(asked[205] == 2, 'faces: ... but is asked for again later')

    for e = 201, 205 do DynoScreen.take(e) end
    H.advance(300)
    check(next(H.swaps) == nil and not H.dictHeld, 'faces: every swap taken back, the dictionary let go')

    -- a face the game will not make (it may throw asking for one): asked for by one stand, once
    H.loadScreen()
    rawset(_G, 'CreateRuntimeTextureFromImage', function() return 1 end)
    for i = 1, 5 do stand(i, false) end
    local function asks()
        local n = 0
        for e = 201, 205 do n = n + asked[e] end
        return n
    end
    H.advance(5000)
    check(asks() == 1, ('faces: five stands, one ask for a face the game refuses (%d)'):format(asks()))
    H.advance(60000)
    check(asks() == 1, ('faces: ... and never again (%d)'):format(asks()))
end)

-- ============================================================================
-- live
-- ============================================================================

test('live', function()
    H.load(false)
    H.loadScreen()
    DynoScreen.put(101, 'dyno1', nil)

    -- client/dyno_hold.lua and client/dyno_live.lua, the game and the files they lean on stood in for (put back as
    -- they were at the end)
    local saved = {}
    local function stub(name, v)
        if not saved[name] then saved[name] = { v = rawget(_G, name) } end
        rawset(_G, name, v)
    end
    local events, stood, gone = {}, {}, {}
    local gravity, flamesOn, ended, lit = {}, {}, {}, false
    local bed = { at = vec(0, 0, 0), heading = 0.0, key = 'dyno1' }
    stub('RegisterNetEvent', function(name, fn) events[name] = fn end)
    stub('GetPlayerServerId', function() return 1 end)
    stub('PlayerId', function() return 0 end)
    stub('NetworkDoesNetworkIdExist', function(id) return id == 42 end)    -- the other game's car, 99 here
    stub('AutosDrivenCar', function() return nil end)
    stub('SetVehicleGravity', function(veh, on) gravity[veh] = on end)
    stub('NitrousFlames', function(veh, _, on)
        flamesOn[veh] = on or nil
        lit = lit or on
    end)
    stub('TuningRideDropOf', function() return 0.0 end)
    for _, name in ipairs({ 'SetVehicleCurrentRpm', 'SetEntityCoordsNoOffset', 'SetEntityRotation', 'SetEntityVelocity',
                            'SetEntityAngularVelocity', 'ActivatePhysics', 'TuningRideDrop', 'TuningRideKeep' }) do
        stub(name, function() end)
    end
    local partsRun = function(...) end
    stub('DynoParts', { run = function(...) return partsRun(...) end,
                        ended = function(_, whole) ended[#ended + 1] = whole end })
    stub('DynoBay', { onStood = function(fn) stood[#stood + 1] = fn end, onGone = function(fn) gone[#gone + 1] = fn end,
                      byKey = function(key) return key == 'dyno1' and bed or nil end,
                      arrange = function() end, turn = function() end, grip = function() end })
    stub('DynoWheels', { FORWARD = -1.0, frame = function() end, driven = function() return {} end,
                         spin = function() end, stop = function() end })
    stub('DynoRig', { wobble = function() end })
    rawset(Whip, 'ready', function() return false end)      -- no character: nothing fetched from the server
    dofile(H.root .. '/client/dyno_hold.lua')
    dofile(H.root .. '/client/dyno_live.lua')
    local dynoRun = events['whip_autos:client:dynoRun']

    check(DynoHold.carOf(nil) == nil and DynoHold.carOf(0) == nil and DynoHold.carOf(7) == nil
        and DynoHold.carOf(42) == 99, 'live: a car by its network id, only one this game has')

    --- The highest run number the page was told a start of.
    local function lastStart()
        local n = 0
        for _, m in ipairs(H.page) do
            if m.type == 'start' then n = math.max(n, m.n) end
        end
        return n
    end

    -- this game's own run: begun on its screen with no id, the server's id heard after, played to its end and kept
    local car = carOf(allCars()[5])
    car.nitrous = 3.0
    local fig = Dyno.figures(car)
    local look = { tyre = 40.0, spin = 1, drums = { -1.6, 1.3 }, carriage = 1.3, turns = { true, false }, fan = 0.0,
                   held = { x = 0.0, y = 0.0, z = 0.0, pitch = 0.0, ride = 0.0 } }
    local follow = Dyno.follow(Dyno.carOf(fig), nil, { toggles = {} })
    DynoLive.own('dyno1', follow.run, Dyno.carOf(fig), look, 77)
    H.advance(1500)      -- the screens' browser up, and told
    dynoRun('dyno1', { id = 7, by = 1, car = fig, look = look, ago = 0, toggles = {} })
    while follow.to(follow.run.count + 1) do end
    follow.sim.finish()
    DynoLive.ownEnd('dyno1', follow.run, true)
    dynoRun('dyno1', { id = 7, by = 1, car = fig, look = look, ago = 0, toggles = {}, endStep = follow.run.count,
                       finished = true })
    check(lastStart() == 1 and DynoScreen.ended('dyno1', 7), 'live: this game\'s own run over, its screen has its id')

    -- the player walks away from the dynos and back: their beds stood again
    for _, fn in ipairs(gone) do fn() end
    for _, fn in ipairs(stood) do fn(nil) end
    H.advance(500)
    check(lastStart() == 1 and DynoScreen.ended('dyno1', 7) and ended[#ended] == true,
        ('live: shown again, the own run is only set on its bed, not begun on its screen again (%d starts)')
            :format(lastStart()))

    -- another game's run, its car held here, whose showing throws once its bottle is open: its car let go of, the
    -- flames out, the bed's parts ended, and it is not shown on
    local armed, thrown = false, 0
    partsRun = function(_, run)
        if armed then
            thrown = thrown + 1
            error('a part broke')
        end
        if run.now.nitrous then armed = true end
    end
    dynoRun('dyno1', { id = 8, by = 2, car = fig, look = look, ago = 0, toggles = { { step = 1, on = true } },
                       netId = 42 })
    H.advance(20000)
    check(lit and thrown == 1, ('live: the other game\'s car held and its flames lit, then its showing threw (%s, %d)')
        :format(tostring(lit), thrown))
    check(gravity[99] == true and flamesOn[99] == nil and ended[#ended] == false,
        'live: a run that throws as it is shown is let go of: its car\'s weight back, the flames out, the parts ended')

    for name, s in pairs(saved) do rawset(_G, name, s.v) end
    rawset(Whip, 'ready', nil)
end)

-- ============================================================================
-- prices
-- ============================================================================

test('prices', function()
    H.load(false)
    local turbo, ecu = ShopDataPart(PowerTurbo.GTA_SLOT), ShopDataPart('ecu')
    -- a Toggles list saved with the Turbo row at nothing (whip_core keeps a row's id and name)
    Config.Toggles[1] = { id = PowerTurbo.GTA_SLOT, name = 'Turbo', price = 0 }
    Config.Turbo.Price = 18000
    check(turbo.row().price == 18000, 'prices: the turbo is sold at its own price, never its Toggles row\'s')
    -- a config.lua with neither price
    Config.Turbo.Price, Config.Ecu.Price = nil, nil
    local t, e = turbo.row().price, ecu.row().price
    check(t == 20000 and e == 25000, ('prices: a missing price is config.lua\'s default, not free (%d, %d)'):format(t, e))
    Config.Turbo.Price = 12.5e9
    check(turbo.row().price == 10000000, 'prices: a price past the page\'s limit is read as the limit')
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
