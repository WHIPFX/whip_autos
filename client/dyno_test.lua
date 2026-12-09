-- ============================================
-- whip_autos — the dyno's test bench (developer tool)
-- ============================================
-- /whiplashdyno <run [back | debug] | bed [rwd | fwd | awd | off] | read | revs | wheels | gap | pull [gear] | stop>, for
-- whip.devtools (server/dev.lua asks whip_core, then tells this file).
--   run     a whole dyno run on the car you drive (client/dyno.lua), its figures in F8. `back` turns the wheels
--           backwards. `debug` prints a line a frame of what the game did with a driven wheel (debugFrames). A
--           nitrous bottle counts for as long as its key is held. On a bed, the car is seated on it.
--   bed     stands the dyno bed your car needs under it, on your game only (client/dyno_bed.lua), and sets the car
--           down on it. With a bed named, that one is stood ahead of the car to look at. `off` takes it away.
-- And what the dyno is built on, each answered in F8 from the car you drive:
--   gap     how close under a hung tyre the ground can be with the tyre still turning freely, a step at a time
--   read    what the game says the engine is: its drive force with each engine upgrade and with GTA's own turbo
--           part, its gearing, and which of FiveM's engine and wheel natives this game has
--   revs    can a script hold a still car's revs and turn its wheels, and does the engine's sound follow?
--   wheels  the same with the car hung just off the ground and not held still: do its wheels turn then?
--   pull    a flat-out run you drive, recorded: how the push falls away toward the limiter, gear by gear. With a
--           gear (pull 2), the car is kept from changing up past it, so it runs to the limiter in that gear.
-- Nothing here is part of the shop, and none of it runs until typed.

local ENGINE_SLOT, TURBO_SLOT = 11, 18      -- GTA's mod slots: engine upgrades, and its own turbo part (on or off)
local GRAVITY = 9.81
local ACCELERATE, EXIT = 71, 75            -- INPUT_VEH_ACCELERATE, INPUT_VEH_EXIT

--- FiveM's own natives the dyno would use. A game without one answers nil for its name.
local NATIVES = {
    'GetVehicleCurrentRpm', 'SetVehicleCurrentRpm', 'GetVehicleWheelRotationSpeed', 'SetVehicleWheelRotationSpeed',
    'GetVehicleWheelSpeed', 'GetVehicleClutch', 'SetVehicleClutch', 'GetVehicleThrottleOffset', 'GetVehicleAcceleration',
    'GetVehicleModModifierValue', 'GetVehicleEstimatedMaxSpeed', 'GetVehicleCurrentGear', 'GetVehicleNextGear',
    'GetVehicleHighGear', 'SetVehicleHighGear', 'GetVehicleGearRatio',
}

local function has(name) return type(_G[name]) == 'function' end

local function say(fmt, ...)
    print('[whip_autos dyno] ' .. fmt:format(...))
end

local function notify(text, kind)
    Whip.core:Notify(text, kind or 'info', 8000)
end

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

local function handling(veh, field)
    return GetVehicleHandlingFloat(veh, 'CHandlingData', field)
end

-- ============================================
-- One test at a time, and one way out
-- ============================================

local busy = nil          -- the test under way: 'run' | 'read' | 'revs' | 'wheels' | 'pull'
local stopAsked = false
local undo = {}           -- what to put back when the test ends, last change first

--- Ends the test: everything it changed goes back. Every exit comes here; safe to call twice, and it never waits.
local function finish()
    for i = #undo, 1, -1 do pcall(undo[i]) end
    undo = {}
    busy, stopAsked = nil, false
end

--- Runs one test in its own thread, on the car this player drives.
local function run(name, fn, ...)
    if busy then
        notify(('The %s test is still running: /whiplashdyno stop ends it'):format(busy), 'error')
        return
    end
    local veh = AutosDrivenCar()
    if not veh then
        notify('Drive the car you want to test', 'error')
        return
    end
    busy, stopAsked = name, false
    local args = { ... }
    CreateThread(function()
        local ok, err = pcall(fn, veh, table.unpack(args))
        if not ok then say('the %s test stopped on an error: %s', name, tostring(err)) end
        finish()
    end)
end

--- Is the test still wanted: not stopped, the car still there and still driven, by a driver alive?
local function going(veh)
    return not stopAsked and DoesEntityExist(veh) and AutosDrivenCar() == veh and GetResourceState('whip_core') == 'started'
        and not yes(IsEntityDead(PlayerPedId()))
end

-- ============================================
-- read: what the game says the engine is
-- ============================================

local function gearRatios(veh)
    if not (has('GetVehicleHighGear') and has('GetVehicleGearRatio')) then return nil, {} end
    local high, ratio = GetVehicleHighGear(veh), {}
    if type(high) ~= 'number' then return nil, {} end
    for g = 1, high do ratio[g] = GetVehicleGearRatio(veh, g) end
    return high, ratio
end

local function testRead(veh)
    say('--- read ---')
    say('game: %s', tostring(Whip.core:GetPlatform()))
    local missing = {}
    for _, name in ipairs(NATIVES) do
        if not has(name) then missing[#missing + 1] = name end
    end
    say('natives this game does not have: %s', #missing > 0 and table.concat(missing, ', ') or 'none')

    local model = GetEntityModel(veh)
    say('car: %s, class %d', GetDisplayNameFromVehicleModel(model), GetVehicleClass(veh))
    say('handling now: drive force %.4f, max flat vel %.2f, mass %.1f, drive inertia %.3f, gears %d, drag %.5f',
        handling(veh, 'fInitialDriveForce'), handling(veh, 'fInitialDriveMaxFlatVel'), handling(veh, 'fMass'),
        handling(veh, 'fDriveInertia'), GetVehicleHandlingInt(veh, 'CHandlingData', 'nInitialDriveGears'),
        handling(veh, 'fInitialDragCoeff'))
    say('the model\'s own drive force: %.4f', GetVehicleModelAcceleration(model))

    local high, ratio = gearRatios(veh)
    if high then
        local parts = {}
        for g = 1, high do parts[g] = ('%d: %.3f'):format(g, ratio[g]) end
        say('gears %d, ratios %s', high, table.concat(parts, '  '))
    end

    -- what whip_autos has on it (a local first: nil through an export arrives as no value)
    local engine = Whip.core:GetVehicleData({ entity = veh }, TUNING_ENGINE_KEY)
    local turbo = Whip.core:GetVehicleData({ entity = veh }, TUNING_TURBO_KEY)
    say('whiplash engine swap: %s; whiplash turbo: %s',
        type(engine) == 'table' and tostring(engine.model) or 'none',
        type(turbo) == 'table' and (tostring(turbo.psi) .. ' psi') or 'none')

    if not has('GetVehicleAcceleration') then return end
    if not NetworkHasControlOfEntity(veh) then
        say('drive force as fitted: %.4f (no control of the car, so its upgrades were not tried one by one)', GetVehicleAcceleration(veh))
        return
    end

    -- Each engine upgrade tried on for a moment, then the car back as it was. whip is kept from storing the car
    -- meanwhile, as the shop does for its previews.
    local vehicleId = Whip.core:GetVehicleId(veh)
    if vehicleId then
        Whip.core:HoldVehicleAppearance(vehicleId, true)
        undo[#undo + 1] = function() Whip.core:HoldVehicleAppearance(vehicleId, false) end
    end
    SetVehicleModKit(veh, 0)
    local hadEngine, hadTurbo = GetVehicleMod(veh, ENGINE_SLOT), yes(IsToggleModOn(veh, TURBO_SLOT))
    undo[#undo + 1] = function()
        if not DoesEntityExist(veh) then return end
        SetVehicleMod(veh, ENGINE_SLOT, hadEngine, false)
        ToggleVehicleMod(veh, TURBO_SLOT, hadTurbo)
    end
    say('fitted now: engine upgrade %d (-1 is none), GTA\'s turbo part %s', hadEngine, hadTurbo and 'on' or 'off')

    ToggleVehicleMod(veh, TURBO_SLOT, false)
    SetVehicleMod(veh, ENGINE_SLOT, -1, false)
    Wait(200)
    local stock = GetVehicleAcceleration(veh)
    local top = has('GetVehicleEstimatedMaxSpeed') and GetVehicleEstimatedMaxSpeed(veh) or 0
    say('no upgrade, no turbo part: drive force %.4f, estimated top speed %.2f m/s', stock, top)
    for level = 0, GetNumVehicleMods(veh, ENGINE_SLOT) - 1 do
        if not going(veh) then return end
        SetVehicleMod(veh, ENGINE_SLOT, level, false)
        Wait(200)
        local force = GetVehicleAcceleration(veh)
        say('engine upgrade %d: drive force %.4f (%.1f%% of none), its modifier %s, estimated top speed %.2f m/s',
            level, force, stock > 0 and force / stock * 100 or 0,
            has('GetVehicleModModifierValue') and tostring(GetVehicleModModifierValue(veh, ENGINE_SLOT, level)) or '?',
            has('GetVehicleEstimatedMaxSpeed') and GetVehicleEstimatedMaxSpeed(veh) or 0)
    end
    SetVehicleMod(veh, ENGINE_SLOT, -1, false)
    ToggleVehicleMod(veh, TURBO_SLOT, true)
    Wait(200)
    local boosted = GetVehicleAcceleration(veh)
    say('GTA\'s turbo part on, no upgrade: drive force %.4f (%.1f%% of none)', boosted, stock > 0 and boosted / stock * 100 or 0)
    notify('Read: the figures are in F8')
end

-- ============================================
-- revs: a still car's revs and wheels, set by a script
-- ============================================

local PASS_SECONDS = 7.5
local WHEEL_SPIN = 80.0    -- the wheel turning speed asked for at the limiter (about 60 mph on a road car's wheel)

--- The revs asked for `t` seconds into a pass, in GTA's own (0.2 idle, 1.0 the limiter): up over 5 s, held 1 s, down.
local function sweep(t)
    if t < 5.0 then return 0.2 + 0.8 * t / 5.0 end
    if t < 6.0 then return 1.0 end
    return math.max(0.2, 1.0 - 0.8 * (t - 6.0) / 1.0)
end

--- The passes, run one after another on the held car. `set`: the script writes the revs every frame. `foot`: how
--- far the script holds the accelerator down, `t` seconds in. `spin`: which way it turns the wheels (0: not at all).
---@type { name: string, set: boolean, foot: (fun(t: number): number), spin: integer }[]
local PASSES = {
    { name = 'the script sets the revs, foot off the pedal',        set = true,  foot = function(_) return 0.0 end, spin = -1 },
    { name = 'the script sets the revs, foot flat',                 set = true,  foot = function(_) return 1.0 end, spin = 1 },
    { name = 'only the pedal, half then flat (GTA revs it itself)', set = false, foot = function(t) return t < 3.0 and 0.5 or t < 6.0 and 1.0 or 0.0 end, spin = 0 },
}

local function testRevs(veh)
    say('--- revs ---')
    if not has('GetVehicleCurrentRpm') then say('this game has no GetVehicleCurrentRpm: nothing to test') return end
    if not yes(GetIsVehicleEngineRunning(veh)) then notify('Start the engine first', 'error') return end
    if GetEntitySpeed(veh) > 0.5 then notify('Stop the car first', 'error') return end

    local canSet, canSpin = has('SetVehicleCurrentRpm'), has('SetVehicleWheelRotationSpeed') and has('GetVehicleWheelRotationSpeed')
    say('SetVehicleCurrentRpm %s, SetVehicleWheelRotationSpeed %s', canSet and 'is here' or 'is MISSING', canSpin and 'is here' or 'is MISSING')

    -- held still as the shop's Engine Swap screen holds it, and nobody hops out half way
    FreezeEntityPosition(veh, true)
    undo[#undo + 1] = function() if DoesEntityExist(veh) then FreezeEntityPosition(veh, false) end end
    Whip.core:BlockControls('dynoTest', { controls = { EXIT } })
    undo[#undo + 1] = function() Whip.core:UnblockControls('dynoTest') end
    undo[#undo + 1] = function() Whip.core:HideText() end

    local wheels = GetVehicleNumberOfWheels(veh)
    for n, pass in ipairs(PASSES) do
        if pass.set and not canSet then
            say('pass %d skipped: this game cannot set the revs', n)
        else
            Whip.core:ShowText(('Dyno test %d of %d: %s'):format(n, #PASSES, pass.name))
            say('pass %d: %s%s', n, pass.name, pass.spin ~= 0 and canSpin and (', wheels turned %s'):format(pass.spin < 0 and 'with a minus sign' or 'with a plus sign') or '')
            local from, logAt = GetGameTimer(), 0
            local asked, drift, top = nil, 0.0, 0.0   -- the revs last written, and how far the game moved them by the next frame
            while going(veh) do
                local t = (GetGameTimer() - from) / 1000.0
                if t >= PASS_SECONDS then break end
                local was = GetVehicleCurrentRpm(veh)
                if asked then drift = math.max(drift, math.abs(was - asked)) end
                top = math.max(top, was)

                local want, foot = sweep(t), pass.foot(t)
                if pass.set then
                    SetVehicleCurrentRpm(veh, want + 0.0)
                    asked = want
                end
                if foot > 0 then SetControlNormal(0, ACCELERATE, foot + 0.0) end
                if pass.spin ~= 0 and canSpin then
                    for i = 0, wheels - 1 do SetVehicleWheelRotationSpeed(veh, i, pass.spin * want * WHEEL_SPIN) end
                end

                if t >= logAt then
                    logAt = logAt + 0.5
                    say('  %.1f s: %s the game had it at %.3f, pedal %.1f, wheel 0 turning %.1f',
                        t, pass.set and ('asked %.3f,'):format(want) or '', was, foot,
                        canSpin and GetVehicleWheelRotationSpeed(veh, 0) or 0.0)
                end
                Wait(0)
            end
            if pass.set then
                say('pass %d: the game moved the revs by at most %.3f between frames (0 means they stay where they are put)', n, drift)
            else
                say('pass %d: the revs reached %.3f', n, top)
            end
            if not going(veh) then break end
            -- a second at rest between passes
            local restUntil = GetGameTimer() + 1000
            while going(veh) and GetGameTimer() < restUntil do Wait(0) end
        end
    end
    notify('Revs test done. Did the engine SOUND follow the revs in passes 1 and 2, and did the wheels turn? The readings are in F8.')
end

-- ============================================
-- wheels: a car hung off the ground, its wheels turned by a script
-- ============================================
-- A car held still (frozen) keeps the wheel speed it is given but its wheels do not turn: the revs test showed it.
-- Here the car is not frozen. It hangs a hand's width off the ground with its weight taken away, so its wheels are
-- free, and only its own speed is zeroed every frame to keep it there.

local LIFT = 0.25                  -- metres the car is raised
local WHEEL_PASS_SECONDS = 5.0

--- `spin`: which way the script turns the driven wheels (0: it leaves them). `set`: it writes the revs too.
local WHEEL_PASSES = {
    { name = 'the script turns the wheels (minus sign) and sets the revs, foot flat', spin = -1, set = true },
    { name = 'the script turns the wheels (plus sign) and sets the revs, foot flat',  spin = 1,  set = true },
    { name = 'the script turns the wheels (minus sign) only, foot flat: do the revs follow them?', spin = -1, set = false },
    { name = 'only the pedal, flat: does GTA spin the wheels itself?', spin = 0, set = false },
}

local function testWheels(veh)
    say('--- wheels ---')
    if not (has('GetVehicleCurrentRpm') and has('SetVehicleWheelRotationSpeed') and has('GetVehicleWheelRotationSpeed')) then
        say('this game has no wheel speed natives: nothing to test')
        return
    end
    if not yes(GetIsVehicleEngineRunning(veh)) then notify('Start the engine first', 'error') return end
    if GetEntitySpeed(veh) > 0.5 then notify('Stop the car first', 'error') return end
    local canSet = has('SetVehicleCurrentRpm')

    -- the driven wheels, and the first of them for the readings
    local wheels, driven, watch = GetVehicleNumberOfWheels(veh), {}, nil
    for i = 0, wheels - 1 do
        local powered = not has('GetVehicleWheelIsPowered') or yes(GetVehicleWheelIsPowered(veh, i))
        if powered then
            driven[#driven + 1] = i
            watch = watch or i
        end
    end
    watch = watch or 0
    say('%d wheels, driven: %s; readings are wheel %d\'s', wheels, table.concat(driven, ' '), watch)

    local at = GetEntityCoords(veh)
    SetVehicleGravity(veh, false)
    undo[#undo + 1] = function()
        if not DoesEntityExist(veh) then return end
        SetVehicleGravity(veh, true)
        SetVehicleOnGroundProperly(veh)
    end
    SetEntityCoordsNoOffset(veh, at.x, at.y, at.z + LIFT, false, false, false)
    Whip.core:BlockControls('dynoTest', { controls = { EXIT } })
    undo[#undo + 1] = function() Whip.core:UnblockControls('dynoTest') end
    undo[#undo + 1] = function() Whip.core:HideText() end

    for n, pass in ipairs(WHEEL_PASSES) do
        if pass.set and not canSet then
            say('pass %d skipped: this game cannot set the revs', n)
        else
            Whip.core:ShowText(('Dyno wheels test %d of %d: %s'):format(n, #WHEEL_PASSES, pass.name))
            say('pass %d: %s', n, pass.name)
            local from, logAt = GetGameTimer(), 0
            local asked, gap = nil, 0.0      -- the wheel speed last written, and how far the game had moved it by the next frame
            while going(veh) do
                local t = (GetGameTimer() - from) / 1000.0
                if t >= WHEEL_PASS_SECONDS then break end
                local revs, turning = GetVehicleCurrentRpm(veh), GetVehicleWheelRotationSpeed(veh, watch)
                if asked then gap = math.max(gap, math.abs(turning - asked)) end

                -- hung where it is
                SetEntityVelocity(veh, 0.0, 0.0, 0.0)
                SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
                ActivatePhysics(veh)

                local want = sweep(t * PASS_SECONDS / WHEEL_PASS_SECONDS)
                if pass.set then SetVehicleCurrentRpm(veh, want + 0.0) end
                SetControlNormal(0, ACCELERATE, 1.0)
                if pass.spin ~= 0 then
                    asked = pass.spin * want * WHEEL_SPIN
                    for _, i in ipairs(driven) do SetVehicleWheelRotationSpeed(veh, i, asked) end
                end

                if t >= logAt then
                    logAt = logAt + 0.5
                    say('  %.1f s: revs %s the game had %.3f; wheel %s the game had %.1f',
                        t, pass.set and ('asked %.3f,'):format(want) or 'not asked,', revs,
                        pass.spin ~= 0 and ('asked %.1f,'):format(asked) or 'not asked,', turning)
                end
                Wait(0)
            end
            if pass.spin ~= 0 then
                say('pass %d: the game moved the wheel\'s speed by at most %.1f between frames', n, gap)
            end
            if not going(veh) then break end
            local restUntil = GetGameTimer() + 1000
            while going(veh) and GetGameTimer() < restUntil do
                SetEntityVelocity(veh, 0.0, 0.0, 0.0)
                SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
                Wait(0)
            end
        end
    end
    notify('Wheels test done. In which passes did the wheels turn, which way, and did the car stay put? The readings are in F8.')
end

-- ============================================
-- pull: a flat-out run, recorded
-- ============================================

local PULL_SECONDS = 60
local BIN = 0.025          -- the revs are read in steps this wide
local SPAN = 4             -- an acceleration is taken across this many frames either side

--- The run's readings, a list each (one table of seven lists, not a table a frame).
local function newLog()
    return { t = {}, v = {}, rpm = {}, gear = {}, next = {}, clutch = {}, foot = {} }
end

--- Is reading `i` one to trust: in gear and not changing, the clutch in, the foot flat, the car moving?
local function clean(log, i, gear)
    return log.gear[i] == gear and log.next[i] == gear and log.clutch[i] >= 0.9 and log.foot[i] >= 0.95 and log.v[i] > 2.0
end

--- What one gear's readings say: each step of revs with the acceleration there, the flat part's acceleration, and
--- the road speed per unit of revs.
local function gearReport(log, gear)
    local sum, count, speed = {}, {}, {}
    local perRev, perRevN = 0.0, 0
    for i = 1 + SPAN, #log.t - SPAN do
        local good = true
        for j = i - SPAN, i + SPAN do
            if not clean(log, j, gear) then good = false break end
        end
        if good then
            local dt = log.t[i + SPAN] - log.t[i - SPAN]
            if dt > 0.02 then
                local bin = math.floor(log.rpm[i] / BIN + 0.5)
                sum[bin] = (sum[bin] or 0.0) + (log.v[i + SPAN] - log.v[i - SPAN]) / dt
                speed[bin] = (speed[bin] or 0.0) + log.v[i]
                count[bin] = (count[bin] or 0) + 1
                perRev, perRevN = perRev + log.v[i] / log.rpm[i], perRevN + 1
            end
        end
    end
    local bins = {}
    for bin, n in pairs(count) do
        if n >= 3 then bins[#bins + 1] = { rpm = bin * BIN, accel = sum[bin] / n, speed = speed[bin] / n, n = n } end
    end
    table.sort(bins, function(a, b) return a.rpm < b.rpm end)

    -- the flat part: the middle one of the steps between 45% and 78% revs, else the strongest step
    local flat = {}
    for _, b in ipairs(bins) do
        if b.rpm >= 0.45 and b.rpm <= 0.78 then flat[#flat + 1] = b.accel end
    end
    table.sort(flat)
    local plateau = flat[math.ceil(#flat / 2)]
    if not plateau then
        for _, b in ipairs(bins) do plateau = math.max(plateau or 0.0, b.accel) end
    end
    return bins, plateau, perRevN > 0 and perRev / perRevN or nil
end

local function testPull(veh, lockGear)
    say('--- pull ---')
    if not (has('GetVehicleCurrentRpm') and has('GetVehicleCurrentGear') and has('GetVehicleNextGear')) then
        say('this game has no rev or gear natives: nothing to record')
        return
    end
    local high, ratio = gearRatios(veh)
    local force = has('GetVehicleAcceleration') and GetVehicleAcceleration(veh) or handling(veh, 'fInitialDriveForce')
    local flatVel = handling(veh, 'fInitialDriveMaxFlatVel')
    say('drive force as fitted %.4f (handling %.4f), max flat vel %.2f, mass %.1f', force, handling(veh, 'fInitialDriveForce'), flatVel, handling(veh, 'fMass'))
    local turbo = Whip.core:GetVehicleData({ entity = veh }, TUNING_TURBO_KEY)
    if type(turbo) == 'table' then say('WARNING: this car has a whiplash turbo (%s psi): its boost bends the readings. Use a car without one.', tostring(turbo.psi)) end

    -- kept from changing up past the gear asked for, so it runs to the limiter in it
    if lockGear and high and has('SetVehicleHighGear') and lockGear >= 1 and lockGear < high then
        SetVehicleHighGear(veh, lockGear)
        undo[#undo + 1] = function() if DoesEntityExist(veh) then SetVehicleHighGear(veh, high) end end
        say('held to gear %d of %d', lockGear, high)
    end
    undo[#undo + 1] = function() Whip.core:HideText() end
    Whip.core:ShowText('Recording: floor it on a long flat straight, then lift off (or /whiplashdyno stop)')

    -- GTA's own turbo part builds a pressure of its own: where it ran, for a car that has the part
    local gtaTurbo = yes(IsToggleModOn(veh, TURBO_SLOT)) and has('GetVehicleTurboPressure')
    local pressLow, pressHigh = math.huge, -math.huge
    say('GTA\'s turbo part is %s', yes(IsToggleModOn(veh, TURBO_SLOT)) and 'on' or 'off')

    local hasClutch, hasWheels = has('GetVehicleClutch'), has('GetVehicleWheelRotationSpeed') and has('GetVehicleWheelSpeed')
    local log, from = newLog(), GetGameTimer()
    local been, liftedAt = false, nil       -- been up to speed, and when the foot came off after that
    local turn, roll, wheelN = 0.0, 0.0, 0  -- wheel 0's turning speed and tyre speed per m/s of road speed
    while going(veh) do
        local now = GetGameTimer()
        local t = (now - from) / 1000.0
        if t >= PULL_SECONDS then break end
        local v, foot = GetEntitySpeed(veh), GetControlNormal(0, ACCELERATE)
        local n = #log.t + 1
        log.t[n], log.v[n], log.rpm[n], log.foot[n] = t, v, GetVehicleCurrentRpm(veh), foot
        log.gear[n], log.next[n] = GetVehicleCurrentGear(veh), GetVehicleNextGear(veh)
        log.clutch[n] = hasClutch and GetVehicleClutch(veh) or 1.0
        if hasWheels and v > 10.0 then
            turn, roll, wheelN = turn + GetVehicleWheelRotationSpeed(veh, 0) / v, roll + GetVehicleWheelSpeed(veh, 0) / v, wheelN + 1
        end
        if gtaTurbo then
            local pressure = GetVehicleTurboPressure(veh)
            pressLow, pressHigh = math.min(pressLow, pressure), math.max(pressHigh, pressure)
        end

        if v > 12.0 and foot >= 0.95 then been = true end
        if been and foot < 0.5 then
            liftedAt = liftedAt or now
            if now - liftedAt >= 700 then break end
        else
            liftedAt = nil
        end
        Wait(0)
    end
    Whip.core:HideText()

    say('%d readings over %.1f s', #log.t, log.t[#log.t] or 0.0)
    if wheelN > 0 then
        say('wheel 0 per m/s of road speed: turning speed %.3f, tyre speed %.3f (the sign is the way a forward wheel turns)', turn / wheelN, roll / wheelN)
    end
    if gtaTurbo and pressHigh >= pressLow then say('GTA\'s turbo part: its pressure ran from %.3f to %.3f', pressLow, pressHigh) end
    local any = false
    for gear = 1, high or 7 do
        local bins, plateau, perRev = gearReport(log, gear)
        if #bins > 0 and plateau and plateau > 0 then
            any = true
            local r = ratio[gear]
            say('gear %d%s: flat part %.3f m/s2%s; road speed per unit of revs %.2f m/s%s',
                gear, r and (' (ratio %.3f)'):format(r) or '', plateau,
                r and (', drive force x g x ratio is %.3f'):format(force * GRAVITY * r) or '',
                perRev or 0.0,
                r and (', max flat vel x 1.2 / 3.6 / ratio is %.2f'):format(flatVel * 1.2 / 3.6 / r) or '')
            local line = {}
            for _, b in ipairs(bins) do
                if b.rpm >= 0.4 then
                    line[#line + 1] = ('%.3f=%.2f'):format(b.rpm, b.accel / plateau)
                    if #line == 8 then say('  revs=share of the flat part: %s', table.concat(line, '  ')) line = {} end
                end
            end
            if #line > 0 then say('  revs=share of the flat part: %s', table.concat(line, '  ')) end
            local last = bins[#bins]
            say('  the last step: revs %.3f at %.1f m/s, %.2f of the flat part (%d readings)', last.rpm, last.speed, last.accel / plateau, last.n)
        end
    end
    if not any then say('nothing to read: no gear had the foot flat long enough') end
    notify('Pull recorded: the readings are in F8')
end

-- ============================================
-- run: a whole dyno run on the car, as the shop's screen will ask for one
-- ============================================

local PHASE = { [Dyno.SPIN] = 'Spin up', [Dyno.HOLD] = 'Hold', [Dyno.PULL] = 'Pull', [Dyno.COAST] = 'Coast' }

--- Watches a wheel's picture: does the game turn the wheel on screen, frame to frame? Its bone's own rotation is read
--- each frame; a turning wheel's changes every frame. nil for a game that cannot read a bone's rotation.
---@return { frame: fun(), said: fun(): string }|nil
local function wheelWatch(veh, bone)
    if not has('GetEntityBoneObjectRotation') or not bone then return nil end
    local last, frames, turned = nil, 0, 0
    return {
        frame = function()
            local rot = GetEntityBoneObjectRotation(veh, bone)
            if last then
                frames = frames + 1
                local moved = 0.0
                for _, axis in ipairs({ 'x', 'y', 'z' }) do
                    moved = math.max(moved, math.abs((rot[axis] - last[axis] + 180.0) % 360.0 - 180.0))
                end
                if moved > 0.5 then turned = turned + 1 end
            end
            last = rot
        end,
        said = function()
            return ('the driven wheel\'s picture turned in %d of %d frames'):format(turned, frames)
        end,
    }
end

--- A driven wheel's bone, for wheelWatch.
local function drivenBone(veh)
    for _, w in ipairs(DynoBay.wheels(veh) or {}) do
        if w.driven then return w.bone end
    end
    return nil
end

--- `run debug`: one F8 line a frame, for the first driven wheel. Read before the rig sets anything (beforeFrame), so
--- it is what the game did with last frame's settings:
---   t        seconds into the run's clock;  dt  this frame's length
---   phase    the run's;  gear  the run's gear, the game's gear / its top gear (the rig gives GTA one gear)
---   clutch   the game's clutch (1 in, 0 out)
---   revs     asked last frame > the game's now (0.2 idle, 1.0 the limiter)
---   wheel    asked last frame (as drawn) > the game's turning speed now, rad/s; true = the run's speed this frame
---   tyre     the game's tyre speed, m/s;  press  its spring's compression (above 0: touching something)
---   bone     how far the wheel's picture turned since the last frame, degrees (+-180: no telling past half a turn)
---   pedal    the car's throttle as the game has it;  brake  the wheel's brake pressure;  hand  the handbrake on (1)
local function debugFrames(veh)
    local w = nil
    for _, wheel in ipairs(DynoBay.wheels(veh) or {}) do
        if wheel.driven then w = wheel break end
    end
    if not w then return nil end
    local canRot, canClutch = has('GetEntityBoneObjectRotation'), has('GetVehicleClutch')
    local canTyre, canPress = has('GetVehicleWheelSpeed'), has('GetVehicleWheelSuspensionCompression')
    local canPedal, canBrake, canHand = has('GetVehicleThrottleOffset'), has('GetVehicleWheelBrakePressure'), has('GetVehicleHandbrake')
    local now = {}             -- this frame's reading, refilled each frame
    local lastRot, lastAsk, lastRevs = nil, nil, nil
    local n, overridden, worst, still, braked, pedalMost = 0, 0, 0.0, 0, 0, 0.0
    say('dbg columns: t dt | phase | gear run game/top | clutch | revs asked>game | wheel asked>game (true) | tyre | press | bone | pedal | brake | hand')
    return {
        before = function(v)
            now.wheel = GetVehicleWheelRotationSpeed(v, w.index)
            now.tyre = canTyre and GetVehicleWheelSpeed(v, w.index) or 0.0
            now.press = canPress and GetVehicleWheelSuspensionCompression(v, w.index) or -1.0
            now.revs = GetVehicleCurrentRpm(v)
            now.gear, now.high = GetVehicleCurrentGear(v), GetVehicleHighGear(v)
            now.clutch = canClutch and GetVehicleClutch(v) or -1.0
            now.pedal = canPedal and GetVehicleThrottleOffset(v) or -1.0
            now.brake = canBrake and GetVehicleWheelBrakePressure(v, w.index) or -1.0
            now.hand = canHand and (yes(GetVehicleHandbrake(v)) and 1 or 0) or -1
            local rot = canRot and GetEntityBoneObjectRotation(v, w.bone) or nil
            now.bone = 0.0
            if rot and lastRot then
                for _, axis in ipairs({ 'x', 'y', 'z' }) do
                    local d = (rot[axis] - lastRot[axis] + 180.0) % 360.0 - 180.0
                    if math.abs(d) > math.abs(now.bone) then now.bone = d end
                end
            end
            lastRot = rot
        end,
        after = function(r, i, t, asked)
            n = n + 1
            if lastAsk then
                local off = math.abs(now.wheel - lastAsk)
                worst = math.max(worst, off)
                if off > 1.0 then overridden = overridden + 1 end
            end
            if math.abs(now.bone) < 0.5 then still = still + 1 end
            if now.brake > 0.001 then braked = braked + 1 end
            pedalMost = math.max(pedalMost, now.pedal)
            say('dbg %7.3f %.4f | %-5s | %d %d/%d | %.2f | %.3f>%.3f | %7.1f>%7.1f (%7.1f) | %5.1f | %.3f | %+6.1f | %.2f | %.3f | %d',
                t, GetFrameTime(), PHASE[r.phase[i]] or '?', r.gear[i], now.gear, now.high, now.clutch,
                lastRevs or 0.0, now.revs, lastAsk or 0.0, now.wheel, asked.trueW, now.tyre, now.press, now.bone,
                now.pedal, now.brake, now.hand)
            lastAsk, lastRevs = asked.drawnW, r.r[i]
        end,
        said = function()
            return ('%d frames; the game had moved the wheel off what was asked (by over 1 rad/s) in %d, at most %.1f rad/s; the wheel\'s picture stood still in %d; the wheel was braked in %d; the game\'s throttle reached %.2f'):format(
                n, overridden, worst, still, braked, pedalMost)
        end,
    }
end

local function testRun(veh, spin, debug)
    say('--- run%s ---', debug and ' (debug)' or '')
    local ended, finished, textAt = false, false, 0
    local drift, stopWhy = nil, nil
    local watch = wheelWatch(veh, drivenBone(veh))
    local dbg = debug and debugFrames(veh) or nil
    local sheet, car = DynoRig.start(veh, {
        spin = spin,
        beforeFrame = dbg and dbg.before or nil,
        onFrame = function(r, i, seconds, asked)
            if dbg then dbg.after(r, i, seconds, asked) end
            if watch and r.phase[i] == Dyno.PULL then watch.frame() end
            local now = GetGameTimer()
            if now - textAt < 250 then return end     -- the text four times a second, not every frame
            textAt = now
            Whip.core:ShowText(('%s   gear %d   %.0f rpm   %.0f hp   %.0f lb-ft%s'):format(PHASE[r.phase[i]] or '', r.gear[i],
                r.rpm[i], r.hp[i], r.tq[i], r.nitrous[i] and '   nitrous' or ''))
        end,
        onEnd = function(_, done, held, why) ended, finished, drift, stopWhy = true, done, held, why end,
    })
    if not sheet then
        notify(tostring(car), 'error')
        return
    end
    ---@cast car table
    undo[#undo + 1] = function() Whip.core:HideText() end
    undo[#undo + 1] = function() DynoRig.stop() end      -- stopped half way, or the car left: the car comes down

    say('car: drive force %.4f, mass %.1f, the engine\'s max flat vel %.2f, revs %.0f to %.0f, %d gears, pulled in the top one (ratio %.3f), roller %.0f kg, turbo %s, nitrous x%.1f while its bottle is open',
        car.force, car.mass, car.flatVel, car.idle, car.limiter, car.gear, car.ratio, car.rollerKg,
        car.turbo and (tostring(car.turbo.psi) .. ' psi') or 'none', car.nitrous)
    -- the same car with the bottle shut all the way, to read the run against
    local plain = Dyno.simulate(car).peak
    say('with no nitrous it would read: %.0f hp at %d rpm, %.0f lb-ft at %d rpm', plain.hp.hp, plain.hp.rpm, plain.tq.tq, plain.tq.rpm)

    while not ended and going(veh) do Wait(100) end
    say('in the pull, %s', watch and watch.said() or 'this game cannot say whether the wheels turned')
    if dbg then say('debug: %s', dbg.said()) end
    say('this game turns a wheel by its %s', DynoLive.mode() or 'speed or angle: not found yet')
    if drift then
        say('held: it drifted at most %.3f m and %.2f degrees from where it hung, and was put back outright %d times',
            drift.metres, drift.degrees, drift.snaps)
    end
    local peak = sheet.peak     -- there once the run has ended
    if finished and peak and peak.hp then
        say('measured: %.0f hp at %d rpm, %.0f lb-ft at %d rpm, boost %.1f psi, pull %.1f s with the bottle open for %.1f s of it, the whole run %.1f s',
            peak.hp.hp, peak.hp.rpm, peak.tq.tq, peak.tq.rpm, peak.psi, sheet.seconds, sheet.nitrousSeconds, sheet.length)
        notify(('Dyno: %.0f hp at %d rpm, %.0f lb-ft at %d rpm, pulled in %.1f s%s'):format(peak.hp.hp, peak.hp.rpm, peak.tq.tq,
            peak.tq.rpm, sheet.seconds, sheet.nitrousSeconds > 0 and (', nitrous for %.1f s of it'):format(sheet.nitrousSeconds) or ''))
    else
        -- an ending with a reason was told by the rig already
        say('stopped: %s', (stopWhy and stopWhy ~= '') and stopWhy or 'by /whiplashdyno stop, or the driver left or died')
        if stopWhy == nil then notify('The run was stopped') end
    end
end

-- ============================================
-- bed: a dyno bed stood under the car, on this game only
-- ============================================
-- With no bed named, the car's own (by its driven axles) is stood under it and the car set down on it: /whiplashdyno
-- run then seats it on the drums. With one named, that bed is stood ahead of the car, to look at.

local BED_AHEAD = 7.0      -- metres ahead of the car a named bed is stood
local testBeds = {}        -- the beds this command stood, for `off`

--- Every bed this command stood is taken away.
local function bedsOff()
    for _, b in ipairs(testBeds) do DynoBay.remove(b) end
    testBeds = {}
end

local function testBed(veh, want)
    say('--- bed ---')
    if DynoRig.running() then notify('A run is under way', 'error') return end
    if GetEntitySpeed(veh) > 0.5 then notify('Stop the car first', 'error') return end
    local at, heading = GetEntityCoords(veh), GetEntityHeading(veh)
    bedsOff()

    if want then
        local ahead = GetEntityForwardVector(veh)
        local x, y = at.x + ahead.x * BED_AHEAD, at.y + ahead.y * BED_AHEAD
        local found, ground = GetGroundZFor_3dCoord(x, y, at.z + 1.0, false)
        if not yes(found) then notify('No ground ahead of the car', 'error') return end
        local b, why = DynoBay.stand(vector3(x, y, ground), heading, want, true)
        if b then testBeds[#testBeds + 1] = b end
        notify(b and ('The %s bed stands ahead of you'):format(want) or tostring(why), b and 'info' or 'error')
        return
    end

    local found, ground = GetGroundZFor_3dCoord(at.x, at.y, at.z, false)
    if not yes(found) then notify('No ground under the car', 'error') return end
    -- held up out of the way while the bed is made: a bed made round a car throws it
    FreezeEntityPosition(veh, true)
    undo[#undo + 1] = function() if DoesEntityExist(veh) then FreezeEntityPosition(veh, false) end end
    SetEntityCoordsNoOffset(veh, at.x, at.y, at.z + 1.5, false, false, false)
    local b, why = DynoBay.stand(vector3(at.x, at.y, ground), heading, 'rwd')
    local seat = nil
    if b then
        testBeds[#testBeds + 1] = b
        seat, why = DynoBay.take(veh, b)     -- changes it for the bed this car needs
    end
    if not DoesEntityExist(veh) then return end
    if not seat then
        bedsOff()
        SetEntityCoordsNoOffset(veh, at.x, at.y, at.z, false, false, false)
        notify(tostring(why), 'error')
        return
    end
    ---@cast b table
    -- set down on it: as far above the deck as it stood above its own tyres, and a little to fall
    local front, rear = DynoBay.bottoms(veh, seat.wheels)
    local height = GetEntityCoords(veh).z - math.min(front, rear)
    SetEntityCoordsNoOffset(veh, seat.x, seat.y, seat.top + height + 0.05, false, false, false)
    SetEntityHeading(veh, seat.heading)
    say('the %s bed, its origin at %.3f %.3f %.3f heading %.2f; the car\'s wheelbase %.3f', tostring(b.kind),
        at.x, at.y, ground, heading, seat.wheelbase)
    notify(('The %s bed stands under the car: /whiplashdyno run for a run on it, /whiplashdyno bed off to take it away'):format(tostring(b.kind)))
end

-- ============================================
-- gap: how close under a hung tyre can the ground be, with the tyre still turning freely?
-- ============================================
-- The rig hangs a car a finger's width over the dyno's drums. This hangs it over plain flat ground, held the rig's way
-- (DynoRig.pin), nearer a step at a time, and turns its driven wheels at each: where the wheel's picture stops
-- turning, the tyre has met the ground. It also says whether a wheel's bone drops with its spring once the car hangs
-- (the rig reads the tyres' height from the bones).

local GAPS = { 0.10, 0.05, 0.03, 0.02, 0.01, 0.0 }     -- metres of air under the driven tyres
local GAP_SECONDS = 3.0
local GAP_SPIN = -40.0     -- the wheel speed asked for

local function testGap(veh)
    say('--- gap ---')
    if not (has('SetVehicleCurrentRpm') and has('SetVehicleWheelRotationSpeed') and has('GetVehicleWheelRotationSpeed')) then
        say('this game has no rev or wheel speed natives: nothing to test')
        return
    end
    if not yes(GetIsVehicleEngineRunning(veh)) then notify('Start the engine first', 'error') return end
    if GetEntitySpeed(veh) > 0.5 then notify('Stop the car first', 'error') return end
    local wheels = DynoBay.wheels(veh)
    if not wheels then notify('This test takes a vehicle with two axles', 'error') return end
    local pressed = has('GetVehicleWheelSuspensionCompression')

    --- Each wheel's bone height in the car's own space, and the lowest driven tyre's bottom in the world.
    local function reading()
        local rel, low = {}, math.huge
        for i, w in ipairs(wheels) do
            local p = GetWorldPositionOfEntityBone(veh, w.bone)
            rel[i] = GetOffsetFromEntityGivenWorldCoords(veh, p.x, p.y, p.z).z
            if w.driven then low = math.min(low, p.z - w.radius) end
        end
        return rel, low
    end

    -- as it stands: the ground under its driven tyres, and how far off it the bones say the tyres are
    local at, heading = GetEntityCoords(veh), GetEntityHeading(veh)
    local stoodRel, stoodLow = reading()
    local floor = nil
    for _, w in ipairs(wheels) do
        if w.driven then
            local p = GetWorldPositionOfEntityBone(veh, w.bone)
            local found, z = GetGroundZFor_3dCoord(p.x, p.y, p.z, false)
            if yes(found) then floor = math.max(floor or -math.huge, z) end
        end
    end
    if not floor then notify('No ground under the driven wheels', 'error') return end
    say('standing: the driven tyres\' bottoms read %.3f m off the ground under them (0 means bone height less tyre radius is the tyre\'s bottom)', stoodLow - floor)

    SetVehicleGravity(veh, false)
    undo[#undo + 1] = function()
        if not DoesEntityExist(veh) then return end
        for _, w in ipairs(wheels) do SetVehicleWheelRotationSpeed(veh, w.index, 0.0) end
        SetEntityVelocity(veh, 0.0, 0.0, 0.0)
        SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
        SetVehicleGravity(veh, true)
        SetVehicleOnGroundProperly(veh)
    end
    Whip.core:BlockControls('dynoTest', { controls = { EXIT } })
    undo[#undo + 1] = function() Whip.core:UnblockControls('dynoTest') end
    undo[#undo + 1] = function() Whip.core:HideText() end

    -- moved up once, then held there the rig's way
    local nose = GetEntityForwardVector(veh).z
    local hold = DynoRig.place(at.x, at.y, at.z + 0.30, math.deg(math.asin(math.max(-1.0, math.min(1.0, nose)))), heading)
    SetEntityCoordsNoOffset(veh, at.x, at.y, hold.z, false, false, false)
    local drift, turnDrift, snaps = 0.0, 0.0, 0

    --- A frame held at the hold, its driven wheels turned. Something that takes the car away ends the test.
    local function spin()
        local metres, degrees, how = DynoRig.pin(veh, hold)
        if how == 'moved' then
            say('the car was moved away: the test ends')
            stopAsked = true
            return
        end
        drift, turnDrift = math.max(drift, metres), math.max(turnDrift, degrees)
        if how == 'snapped' then snaps = snaps + 1 end
        SetVehicleCurrentRpm(veh, 0.5)
        SetControlNormal(0, ACCELERATE, 0.7)
        for _, w in ipairs(wheels) do
            if w.driven then SetVehicleWheelRotationSpeed(veh, w.index, GAP_SPIN) end
        end
    end

    -- hung well clear for two seconds: do the bones drop with the springs, and does the wheel's picture turn?
    local bone = nil
    for _, w in ipairs(wheels) do
        if w.driven then bone = bone or w.bone end
    end
    local watch = wheelWatch(veh, bone)
    local untilAt = GetGameTimer() + 2000
    while going(veh) and GetGameTimer() < untilAt do
        spin()
        if watch then watch.frame() end
        Wait(0)
    end
    if not going(veh) then return end
    local hungRel = reading()
    local parts = {}
    for i, w in ipairs(wheels) do
        parts[i] = ('wheel %d %s%.3f'):format(w.index, hungRel[i] - stoodRel[i] <= 0 and '' or '+', hungRel[i] - stoodRel[i])
    end
    say('hung: each wheel\'s bone moved by this much in the car\'s own space (a drop of some centimetres means the bones follow the springs): %s', table.concat(parts, '  '))
    say('hung clear: %s; it drifted at most %.3f m and %.2f degrees, put back outright %d times',
        watch and watch.said() or 'this game cannot say whether the wheels turned', drift, turnDrift, snaps)

    for n, gap in ipairs(GAPS) do
        Whip.core:ShowText(('Dyno gap test %d of %d: the driven tyres %.0f cm off the ground'):format(n, #GAPS, gap * 100))
        local from = GetGameTimer()
        local press, measured = 0.0, 0.0
        watch = wheelWatch(veh, bone)
        drift, turnDrift, snaps = 0.0, 0.0, 0
        while going(veh) do
            local t = (GetGameTimer() - from) / 1000.0
            if t >= GAP_SECONDS then break end
            local _, low = reading()
            if t < 1.0 then
                -- brought to the gap over the first second, from where the tyres are now
                local want = GetEntityCoords(veh).z + floor + gap - low
                hold.z = hold.z + (want - hold.z) * 0.4
            else
                measured = low - floor
                if watch then watch.frame() end
                if pressed then
                    for _, w in ipairs(wheels) do
                        if w.driven then press = math.max(press, GetVehicleWheelSuspensionCompression(veh, w.index)) end
                    end
                end
            end
            spin()
            Wait(0)
        end
        say('gap %.0f cm (measured %.3f m): %s; springs pressed at most %s; drifted at most %.3f m and %.2f degrees, put back outright %d times',
            gap * 100, measured, watch and watch.said() or 'this game cannot say whether the wheels turned',
            pressed and ('%.3f'):format(press) or '(this game cannot say)', drift, turnDrift, snaps)
        if not going(veh) then break end
    end
    notify('Gap test done. At which gap did the driven wheels stop turning, or the car start to shake? The readings are in F8.')
end

-- ============================================
-- Told by the server (server/dev.lua's /whiplashdyno, for whip.devtools)
-- ============================================

RegisterNetEvent('whip_autos:client:dynoTest', function(what, option)
    if what == 'stop' then
        if busy then stopAsked = true else notify('No dyno test is running') end
    elseif what == 'read' then
        run('read', testRead)
    elseif what == 'revs' then
        run('revs', testRevs)
    elseif what == 'wheels' then
        run('wheels', testWheels)
    elseif what == 'pull' then
        run('pull', testPull, tonumber(option))
    elseif what == 'run' then
        run('run', testRun, option == 'back' and -1 or nil, option == 'debug')
    elseif what == 'bed' then
        option = type(option) == 'string' and option:lower() or nil
        if option == 'off' then
            if DynoRig.running() then notify('A run is under way', 'error') return end
            bedsOff()
            notify('The dyno bed is gone')
        elseif option == nil or DynoBed.MODEL[option] then
            run('bed', testBed, option)
        else
            notify('Usage: /whiplashdyno bed [rwd | fwd | awd | off]', 'info')
        end
    elseif what == 'gap' then
        run('gap', testGap)
    else
        notify('Usage: /whiplashdyno run [back | debug] · bed [rwd | fwd | awd | off] · read · revs · wheels · gap · pull [gear] · stop', 'info')
    end
end)

-- This resource stopping mid-test: the car is let go. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() and busy then finish() end
end)
