-- ============================================
-- whip_autos — the dyno's test bench (developer tool)
-- ============================================
-- /whiplashdyno <run [back | debug] | bed [ahead | off] | read | gears | road | pull [gear] | calibrate … | stop>, for whip.devtools
-- (server/dev.lua asks whip_core, then tells this file).
--   run     a whole dyno run on the car you drive (client/dyno.lua), its figures in F8. On a dyno bed, the car is
--           seated on it; anywhere else it is hung where it stands. `back` turns the wheels backwards. `debug` prints a
--           line a frame of what the game did with a driven wheel (debugFrames). A nitrous bottle counts for as long as
--           its key is held.
--   bed     stands a dyno bed under your car, on your game only (client/dyno_bed.lua), and sets the car down on it.
--           `ahead` stands it ahead of the car to look at. `off` takes it away.
-- And what the dyno is built on, each answered in F8 from the car you drive:
--   read    what the game says the engine is: its drive force with each engine upgrade and with GTA's own turbo
--           part, its gearing, and which of FiveM's engine and wheel natives this game has
--   gears   the game's gear ratios for every gear count, printed as shared/dyno.lua's Dyno.GEAR_RATIOS
--   road    the road run worked out for the car (0-30, 0-60 and 0-100 mph), as the dyno's Road run setting runs it
--   pull    a flat-out run you drive, recorded: how the push falls away toward the limiter, gear by gear. With a
--           gear (pull 2), the car is kept from changing up past it, so it runs to the limiter in that gear.
--   calibrate   the cars the road run is fitted to, timed down a straight (client/dyno_calibrate.lua)
-- Nothing here is part of the shop, and none of it runs until typed.

local ENGINE_SLOT, TURBO_SLOT = 11, PowerTurbo.GTA_SLOT      -- GTA's mod slots: engine upgrades, and its own turbo part
local yes, handling = AutosYes, AutosHandling
local GRAVITY = 9.81
local ACCELERATE = 71                      -- INPUT_VEH_ACCELERATE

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

-- ============================================
-- One test at a time, and one way out
-- ============================================

local busy = nil          -- the test under way: 'read' | 'gears' | 'road' | 'pull' | 'run' | 'bed' | 'calibrate'
local stopAsked = false
local undo = {}           -- what to put back when the test ends, last change first

--- Something to put back when the test under way ends, however it ends.
---@param fn function  never waits
local function putBack(fn) undo[#undo + 1] = fn end

--- Ends the test: everything it changed goes back. Every exit comes here; safe to call twice, and it never waits.
local function finish()
    for i = #undo, 1, -1 do pcall(undo[i]) end
    undo = {}
    busy, stopAsked = nil, false
end

--- Is no test under way? The player is told of one that is.
---@return boolean
local function free()
    if busy then notify(('The %s test is still running: /whiplashdyno stop ends it'):format(busy), 'error') end
    return busy == nil
end

--- A test started in its own thread, with what it takes (after `free`).
local function start(name, fn, ...)
    busy, stopAsked = name, false
    local args = table.pack(...)
    CreateThread(function()
        local ok, err = pcall(fn, table.unpack(args, 1, args.n))
        if not ok then say('the %s test stopped on an error: %s', name, tostring(err)) end
        finish()
    end)
end

--- Runs one test on the car this player drives.
local function run(name, fn, ...)
    if not free() then return end
    local veh = AutosDrivenCar()
    if not veh then
        notify('Drive the car you want to test', 'error')
        return
    end
    start(name, fn, veh, ...)
end

--- What a test in a file of its own takes from this one (client/dyno_calibrate.lua).
DynoTest = { ENGINE_SLOT = ENGINE_SLOT, has = has, notify = notify, putBack = putBack }

--- Has the test under way been asked to stop?
---@return boolean
function DynoTest.stopping() return stopAsked end

--- Is the test still wanted: not stopped, the car still there and still driven, by a driver alive?
local function going(veh)
    return not stopAsked and DoesEntityExist(veh) and AutosDrivenCar() == veh and GetResourceState('whip_core') == 'started'
        and not yes(IsEntityDead(PlayerPedId()))
end

-- ============================================
-- read: what the game says the engine is
-- ============================================

--- A gearbox's ratios (GearboxRead's) written out, first to top.
---@param box table
---@param fmt string  how each is written
---@param between string|nil  between them: ', ' for nil
---@return string
local function ratiosOf(box, fmt, between)
    local parts = {}
    for g, r in ipairs(box.ratio) do parts[g] = fmt:format(r) end
    return table.concat(parts, between or ', ')
end
DynoTest.ratiosOf = ratiosOf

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

    local box = GearboxRead(veh)
    if box then say('gears %d, ratios %s', box.high, ratiosOf(box, '%.3f')) end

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
        putBack(function() Whip.core:HoldVehicleAppearance(vehicleId, false) end)
    end
    SetVehicleModKit(veh, 0)
    local hadEngine, hadTurbo = GetVehicleMod(veh, ENGINE_SLOT), yes(IsToggleModOn(veh, TURBO_SLOT))
    putBack(function()
        if not DoesEntityExist(veh) then return end
        SetVehicleMod(veh, ENGINE_SLOT, hadEngine, false)
        ToggleVehicleMod(veh, TURBO_SLOT, hadTurbo)
    end)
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
    local box = GearboxRead(veh) or { ratio = {} }
    local high, ratio = box.high, box.ratio
    local force = has('GetVehicleAcceleration') and GetVehicleAcceleration(veh) or handling(veh, 'fInitialDriveForce')
    local flatVel = handling(veh, 'fInitialDriveMaxFlatVel')
    say('drive force as fitted %.4f (handling %.4f), max flat vel %.2f, mass %.1f', force, handling(veh, 'fInitialDriveForce'), flatVel, handling(veh, 'fMass'))
    local turbo = Whip.core:GetVehicleData({ entity = veh }, TUNING_TURBO_KEY)
    if type(turbo) == 'table' then say('WARNING: this car has a whiplash turbo (%s psi): its boost bends the readings. Use a car without one.', tostring(turbo.psi)) end

    -- kept from changing up past the gear asked for, so it runs to the limiter in it
    if lockGear and high and has('SetVehicleHighGear') and lockGear >= 1 and lockGear < high then
        SetVehicleHighGear(veh, lockGear)
        putBack(function() if DoesEntityExist(veh) then SetVehicleHighGear(veh, high) end end)
        say('held to gear %d of %d', lockGear, high)
    end
    putBack(function() Whip.core:HideText() end)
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
-- run: a whole dyno run on the car
-- ============================================

local PHASE = { [Dyno.SPIN] = 'Spin up', [Dyno.HOLD] = 'Hold', [Dyno.BUILD] = 'Building boost', [Dyno.PULL] = 'Pull',
                [Dyno.COAST] = 'Coast', [Dyno.ROAD] = 'Road run' }

--- The car's first driven wheel (DynoWheels.of's), the one the bench watches, or nil.
---@return table|nil wheel
local function drivenWheel(veh)
    local wheels = DynoWheels.of(veh)
    return wheels and DynoWheels.driven(veh, wheels)[1] or nil
end

--- How far a bone's picture turned between two readings of its rotation: the most on any axis, degrees (+-180: no
--- telling past half a turn).
local function turnedBy(rot, last)
    local most = 0.0
    for _, axis in ipairs({ 'x', 'y', 'z' }) do
        local d = (rot[axis] - last[axis] + 180.0) % 360.0 - 180.0
        if math.abs(d) > math.abs(most) then most = d end
    end
    return most
end

--- Watches a wheel's picture: does the game turn the wheel on screen, frame to frame? Its bone's own rotation is read
--- each frame; a turning wheel's changes every frame. nil for a game that cannot read a bone's rotation.
---@return { frame: fun(), said: fun(): string }|nil
local function wheelWatch(veh, wheel)
    if not has('GetEntityBoneObjectRotation') or not wheel then return nil end
    local last, frames, turned = nil, 0, 0
    return {
        frame = function()
            local rot = GetEntityBoneObjectRotation(veh, wheel.bone)
            if last then
                frames = frames + 1
                if math.abs(turnedBy(rot, last)) > 0.5 then turned = turned + 1 end
            end
            last = rot
        end,
        said = function()
            return ('the driven wheel\'s picture turned in %d of %d frames'):format(turned, frames)
        end,
    }
end

--- Where a car is and which way it lies, as `apart` compares them.
local function placeOf(veh)
    local f, r, u, p = GetEntityMatrix(veh)
    return { f = f, r = r, u = u, p = p }
end

--- How far apart two of them are: metres, and the degrees of the turn between them (from that turn's trace).
---@return number metres, number degrees
local function apart(a, b)
    local trace = 0.0
    for _, axis in ipairs({ 'f', 'r', 'u' }) do
        trace = trace + a[axis].x * b[axis].x + a[axis].y * b[axis].y + a[axis].z * b[axis].z
    end
    return #(a.p - b.p), math.deg(math.acos(math.max(-1.0, math.min(1.0, (trace - 1.0) * 0.5))))
end

--- Watches how well the rig holds the car: how far it drifts from where the run's first frame found it (a wobble's
--- shake counted), and how often it is put back outright. Held, the car is only given a speed; put back, it has moved
--- between the rig's beforeFrame and its onFrame.
---@return { before: fun(), after: fun(), said: fun(): string }
local function holdWatch(veh)
    local first, was = nil, nil
    local metres, degrees, snaps = 0.0, 0.0, 0
    return {
        before = function()
            was = placeOf(veh)
            first = first or was
            local m, d = apart(was, first)
            metres, degrees = math.max(metres, m), math.max(degrees, d)
        end,
        after = function()
            local m, d = apart(placeOf(veh), was)
            if m > 0.01 or d > 0.1 then snaps = snaps + 1 end
        end,
        said = function()
            return ('it drifted at most %.3f m and %.2f degrees from where it hung, and was put back outright %d times')
                :format(metres, degrees, snaps)
        end,
    }
end

--- `run debug`: one F8 line a frame, for the car's driven wheel `w`. Read before the rig sets anything (beforeFrame), so
--- it is what the game did with last frame's settings:
---   t        seconds into the run's clock;  dt  this frame's length
---   phase    the run's;  gear  the run's gear, the game's gear / its top gear (the rig gives GTA one gear)
---   clutch   the game's clutch (1 in, 0 out)
---   revs     asked last frame > the game's now (0.2 idle, 1.0 the limiter)
---   wheel    as the rig left it last frame (read back once it had set it) > the game's turning speed now, rad/s; true =
---            the run's speed this frame (`trueAt` of its roller's)
---   tyre     the game's tyre speed, m/s;  press  its spring's compression (above 0: touching something)
---   bone     how far the wheel's picture turned since the last frame, degrees (+-180: no telling past half a turn)
---   pedal    the car's throttle as the game has it;  brake  the wheel's brake pressure;  hand  the handbrake on (1)
---@param w table  drivenWheel's
---@param trueAt fun(roll: number): number  the wheel's turning speed for the roller's (a share of its speed on the limiter)
local function debugFrames(w, trueAt)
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
            now.bone = rot and lastRot and turnedBy(rot, lastRot) or 0.0
            lastRot = rot
        end,
        after = function(v, live, t)
            local r = live.now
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
                t, GetFrameTime(), PHASE[r.phase] or '?', r.gear, now.gear, now.high, now.clutch,
                lastRevs or 0.0, now.revs, lastAsk or 0.0, now.wheel, trueAt(r.roll), now.tyre, now.press, now.bone,
                now.pedal, now.brake, now.hand)
            lastAsk, lastRevs = GetVehicleWheelRotationSpeed(v, w.index), r.r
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
    local stopWhy = nil
    local sheet, car = nil, nil
    local wheel = drivenWheel(veh)
    local watch, hold = wheelWatch(veh, wheel), holdWatch(veh)
    local dbg = debug and wheel and debugFrames(wheel, function(roll)
        -- as the rig turns it (client/dyno.lua): the roller's speed at the tyre, the way the wheels are turned
        local tyre = type(car) == 'table' and roll * Dyno.tyreTop(car.gearFlatVel, car.ratio) or 0.0
        return (spin == -1 and -DynoWheels.FORWARD or DynoWheels.FORWARD) * tyre / wheel.radius
    end) or nil
    sheet, car = DynoRig.start(veh, {
        spin = spin,
        anywhere = true,     -- off a bed, the car is hung where it stands
        beforeFrame = function(v)
            hold.before()
            if dbg then dbg.before(v) end
        end,
        onFrame = function(live, seconds)
            hold.after()
            if dbg then dbg.after(veh, live, seconds) end
            local r = live.now
            if watch and r.phase == Dyno.PULL then watch.frame() end
            local now = GetGameTimer()
            if now - textAt < 250 then return end     -- the text four times a second, not every frame
            textAt = now
            Whip.core:ShowText(('%s   gear %d   %.0f rpm   %.0f hp   %.0f lb-ft%s'):format(PHASE[r.phase] or '', r.gear,
                r.rpm, r.hp, r.tq, r.nitrous and '   nitrous' or ''))
        end,
        onEnd = function(_, done, why) ended, finished, stopWhy = true, done, why end,
    })
    if not sheet then
        notify(tostring(car), 'error')
        return
    end
    ---@cast car table
    putBack(function() Whip.core:HideText() end)
    putBack(function() DynoRig.stop(veh) end)      -- stopped half way, or the car left: the car comes down

    say('car: drive force %.4f, mass %.1f, the engine\'s max flat vel %.2f, revs %.0f to %.0f, %d gears, pulled in the top one (ratio %.3f), roller %.0f kg, turbo %s, nitrous x%.1f while its bottle is open',
        car.force, car.mass, car.flatVel, car.idle, car.limiter, car.gear, car.ratio, car.rollerKg,
        car.turbo and (tostring(car.turbo.psi) .. ' psi') or 'none', car.nitrous)
    -- the same car with the bottle shut all the way, to read the run against
    local plain = Dyno.simulate(car).peak
    say('with no nitrous it would read: %.0f hp at %d rpm, %.0f lb-ft at %d rpm', plain.hp.hp, plain.hp.rpm, plain.tq.tq, plain.tq.rpm)

    while not ended and going(veh) do Wait(100) end
    say('in the pull, %s', watch and watch.said() or 'this game cannot say whether the wheels turned')
    if dbg then say('debug: %s', dbg.said()) end
    say('this game turns a wheel by its %s', DynoWheels.found() or 'speed or angle: not found yet')
    say('held: %s', hold.said())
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
-- The bed is stood under the car and the car set down on it: /whiplashdyno run then seats it on the drums. `ahead`
-- stands it ahead of the car instead, to look at.

local BED_AHEAD = 7.0      -- metres ahead of the car a bed to look at is stood
local TEST_BED = 'test'    -- the key a bed stood with no place has (DynoBay.stand)
local testBeds = {}        -- the beds this command stood, for `off`

--- Every bed this command stood is taken away.
local function bedsOff()
    for _, b in ipairs(testBeds) do DynoBay.remove(b) end
    testBeds = {}
end

local function testBed(veh, ahead)
    say('--- bed ---')
    if DynoRig.driving() or DynoRig.on(TEST_BED) then notify('A run is under way', 'error') return end
    if GetEntitySpeed(veh) > 0.5 then notify('Stop the car first', 'error') return end
    local at, heading = GetEntityCoords(veh), GetEntityHeading(veh)
    bedsOff()

    if ahead then
        local fwd = GetEntityForwardVector(veh)
        local x, y = at.x + fwd.x * BED_AHEAD, at.y + fwd.y * BED_AHEAD
        local found, ground = GetGroundZFor_3dCoord(x, y, at.z + 1.0, false)
        if not yes(found) then notify('No ground ahead of the car', 'error') return end
        local b, why = DynoBay.stand(vector3(x, y, ground), heading)
        if b then testBeds[#testBeds + 1] = b end
        notify(b and 'The dyno bed stands ahead of you' or tostring(why), b and 'info' or 'error')
        return
    end

    local found, ground = GetGroundZFor_3dCoord(at.x, at.y, at.z, false)
    if not yes(found) then notify('No ground under the car', 'error') return end
    -- held up out of the way while the bed is made: a bed made round a car throws it
    FreezeEntityPosition(veh, true)
    putBack(function() if DoesEntityExist(veh) then FreezeEntityPosition(veh, false) end end)
    SetEntityCoordsNoOffset(veh, at.x, at.y, at.z + 1.5, false, false, false)
    local b, whyNot = DynoBay.stand(vector3(at.x, at.y, ground), heading)
    local seat = nil
    if b then
        testBeds[#testBeds + 1] = b
        seat, whyNot = DynoBay.seatFor(veh, b)
    end
    if not DoesEntityExist(veh) then return end
    if not seat then
        bedsOff()
        SetEntityCoordsNoOffset(veh, at.x, at.y, at.z, false, false, false)
        notify(tostring(whyNot), 'error')
        return
    end
    ---@cast b table
    DynoBay.arrange(b, seat)
    -- set down on it: as far above the deck as it stood above its own tyres, and a little to fall
    local front, rear = DynoBay.bottoms(veh, seat.wheels)
    local height = GetEntityCoords(veh).z - math.min(front, rear)
    SetEntityCoordsNoOffset(veh, seat.x, seat.y, seat.top + height + 0.05, false, false, false)
    SetEntityHeading(veh, seat.heading)
    say('the dyno bed: { at = vector4(%.3f, %.3f, %.3f, %.2f) }, a Config.Dyno.Places row; the car\'s wheelbase %.3f',
        at.x, at.y, ground, heading, seat.wheelbase)
    notify('The dyno bed stands under the car: /whiplashdyno run for a run on it, /whiplashdyno bed off to take it away')
end

-- ============================================
-- gears: GTA's gear ratios for each number of gears
-- ============================================
-- The game works a car's gear ratios out from its gear count alone. This gives the car you drive each count from 1
-- to MOST_GEARS in turn (a handling layer of its own, whip_core's, so the car goes back as it was), reads the ratios
-- the game makes, and prints them as Dyno.GEAR_RATIOS (shared/dyno.lua) for a car nobody sits in whose engine swap
-- changes its gear count.

local MOST_GEARS = 10
local GEARS_LAYER = 'dynoGears'

local function testGears(veh)
    say('--- gears ---')
    GearboxPause(true)     -- the gearbox computer holds a car on one gear: GTA's own box, while this reads
    putBack(function() GearboxPause(false) end)
    putBack(function() Whip.core:ClearVehicleHandlingLayer(GEARS_LAYER) end)
    Whip.core:ShowText('Reading the game\'s gear ratios')
    putBack(function() Whip.core:HideText() end)

    local rows, same = {}, true
    for n = 1, MOST_GEARS do
        if not going(veh) then return end
        local ok, why = Whip.core:SetVehicleHandlingLayer({ entity = veh }, GEARS_LAYER, { set = { nInitialDriveGears = n }, order = 1000 })
        if not ok then
            say('%d gears: the layer was refused: %s', n, tostring(why))
            return
        end
        Wait(300)      -- the gearbox is built again from the new count
        local box, none = GearboxRead(veh)
        local ratios = box and ratiosOf(box, '%.4f') or none
        say('%d gears asked: the game made %s: %s', n, box and box.high or 'none', ratios)
        if box and box.high == n then rows[#rows + 1] = ('    [%d] = { %s },'):format(n, ratios) else same = false end
    end
    say('As shared/dyno.lua takes it%s:', same and '' or ' (counts the game would not make are left out)')
    say('Dyno.GEAR_RATIOS = {')
    for _, row in ipairs(rows) do say('%s', row) end
    say('}')
    notify('Gear ratios read: the table is in F8')
end

-- ============================================
-- road: the road run worked out for the car you drive, as the dyno's Road run setting runs it
-- ============================================

local function testRoad(veh)
    say('--- road ---')
    local car, why = DynoRig.read(veh)
    if not car then
        say('%s', tostring(why))
        notify(tostring(why), 'error')
        return
    end
    ---@cast car table
    local model = Dyno.carOf(Dyno.figures(car))
    say('road figures: drag %.2f, grip %.2f, low speed grip loss %.2f, front drive share %.2f, change up rate %.3f, %d gears',
        model.drag, model.grip, model.lowLoss, model.bias, model.clutchUp, #model.ratios)
    local function secs(t) return t and ('%.1f s'):format(t) or 'not reached' end
    local said
    for _, s in ipairs({ { road = true }, { road = true, buildBoost = true } }) do
        if s.buildBoost and not model.turbo then break end
        local road = Dyno.simulate(model, s).road
        local line = ('0-30 %s, 0-60 %s, 0-100 %s'):format(secs(road[30]), secs(road[60]), secs(road[100]))
        say('%s%s, top %.0f mph', s.buildBoost and 'with boost built: ' or '', line, road.top)
        said = said or line
    end
    notify('Road run (simulated): ' .. said)
end

-- ============================================
-- Told by the server (server/dev.lua's /whiplashdyno, for whip.devtools)
-- ============================================

RegisterNetEvent('whip_autos:client:dynoTest', function(what, option, extra)
    if what == 'stop' then
        stopAsked = busy ~= nil
        if not busy then notify('No dyno test is running') end
        if busy == 'calibrate' then notify('Calibration stopping') end      -- its car brakes to a stop first
    elseif what == 'calibrate' then
        if not free() then return end
        if type(option) == 'string' and option:lower() == 'here' then DynoCalibrate.setStart(extra)
        else start('calibrate', DynoCalibrate.run, tonumber(option)) end
    elseif what == 'read' then
        run('read', testRead)
    elseif what == 'gears' then
        run('gears', testGears)
    elseif what == 'road' then
        run('road', testRoad)
    elseif what == 'pull' then
        run('pull', testPull, tonumber(option))
    elseif what == 'run' then
        run('run', testRun, option == 'back' and -1 or nil, option == 'debug')
    elseif what == 'bed' then
        option = type(option) == 'string' and option:lower() or nil
        if option == 'off' then
            if DynoRig.on(TEST_BED) then notify('A run is under way on it', 'error') return end
            bedsOff()
            notify('The dyno bed is gone')
        elseif option == nil or option == 'ahead' then
            run('bed', testBed, option == 'ahead')
        else
            notify('Usage: /whiplashdyno bed [ahead | off]', 'info')
        end
    else
        notify('Usage: /whiplashdyno run [back | debug] · bed [ahead | off] · read · gears · road · pull [gear] · calibrate [here [metres] | from] · stop', 'info')
    end
end)

-- This resource stopping mid-test: the car is let go. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() and busy then finish() end
end)
