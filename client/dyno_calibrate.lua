-- ============================================
-- whip_autos — the dyno's road calibration (developer tool)
-- ============================================
-- What the dyno's top speed run is fitted to: real cars driven flat out down a straight, timed.
--   /whiplashdyno calibrate here [metres]   the start of the straight: where you stand, the way you face, and how much
--                                           of it can be driven (default 2500 m; the car is braked in time to stop)
--   /whiplashdyno calibrate [from]          every test car in CARS in turn, from `from` (to carry on after a stop)
--   /whiplashdyno stop                      stops at once; the test car goes
-- Each test car is a temporary one (server/dev.lua), with its engine upgrades, GTA's turbo part, a Whiplash turbo
-- stage or engine swap as listed, or a torque multiplier like a turbo at full boost or nitrous above some revs. This
-- player is put at its wheel; the throttle is held down and the car is kept on the line by steering, through the
-- gears by whatever drives them on the road. Every SAMPLE_MS a line goes to F8 (and the client log), for the fit:
--   CAL H|n|name|field=value;...   the car: its figures as the game has them now
--   CAL S|n|t|v|along|side|rpm|gear|next|throttle|clutch|power   a moment of its run
--   CAL E|n|why|seconds|top|t60|t100|metres   how it ended
-- Nothing here is part of the shop, and none of it runs until typed.

DynoCalibrate = {}

local KVP = 'whip_autos:dyno_calibrate'
local SAMPLE_MS = 50
local MAX_S = 75                  -- the longest a run goes on
local PAST_100_S = 1.0            -- how long a run goes on once past 100 mph
-- At top speed: on the limiter in its top gear for LIMITER_S, or gaining less than PLATEAU_MS over PLATEAU_S with the
-- throttle down all that time and no gear change in it (a change loses speed while the clutch is in), after MIN_S.
local PLATEAU_S = 4.0
local PLATEAU_MS = 0.3
local LIMITER_R, LIMITER_S = 0.985, 1.5
local MIN_S = 8.0
-- Slowed by something (it hit something, or left the tarmac): losing SLOWED_MS2 with the throttle down and no change
-- under way; a sample SHOCK_MS slower than the last, a hit outright.
local SLOWED_MS2, SHOCK_MS = 2.0, 3.0
-- The line ahead looked along for anything in the way, every PROBE_MS: as far as it would take to stop, and more.
-- It runs level above the car's origin, high enough that a runway rising a little over its length is not in the way.
local PROBE_MS, PROBE_SPARE, PROBE_RADIUS, PROBE_UP = 250, 25.0, 0.5, 1.0
local BRAKE_DECEL = 5.0           -- m/s² the car is reckoned to stop at, to brake before the straight's end
local SIDE_LIMIT, TURN_LIMIT = 12.0, 35.0   -- metres off the line, degrees off its heading: the run is called off
local ACCELERATE, BRAKE, STEER = 71, 72, 59
local MPH = Dyno.MPH
local START_MS = 10000            -- how long the engine is given to start: the key reaches the ignition from the server
local CALIBRATION_KEY = 'calibration'

--- The test cars. engine: GTA's engine upgrade 0 (stock) to 4; gtaTurbo: GTA's own turbo part; psi: a Whiplash turbo
--- stage ('low' or 'high': the smallest or biggest sold); swap: an engine from the engine list; torque: a multiplier
--- held the whole run, like a turbo at full boost; nitrous: the Nitrous torque above `nitrousAt` revs (0.2-1.0).
local CARS = {
    { model = 'blista' },
    { model = 'issi2' },
    { model = 'asea' },
    { model = 'premier' },
    { model = 'sultan' },
    { model = 'kuruma' },
    { model = 'elegy2' },
    { model = 'futo' },
    { model = 'dominator' },
    { model = 'gauntlet' },
    { model = 'buffalo' },
    { model = 'banshee' },
    { model = 'comet2' },
    { model = 'zentorno' },
    { model = 'adder' },
    { model = 't20' },
    { model = 'baller' },
    { model = 'granger' },
    { model = 'speedo' },
    { model = 'mesa' },
    { model = 'futo', engine = 4, gtaTurbo = true },
    { model = 'blista', psi = 'low', gtaTurbo = true },
    { model = 'dominator', psi = 'high', gtaTurbo = true },
    { model = 'sultan', torque = 1.5 },
    { model = 'elegy2', nitrous = true, nitrousAt = 0.6 },
    { model = 'gauntlet', engine = 4, nitrous = true, nitrousAt = 0.75 },
    { model = 'asea', swap = 'dominator' },
    { model = 'issi2', swap = 'zentorno' },
}

--- The handling the fit reads, as the game has it on the car now (with every layer on it).
local FLOATS = {
    'fMass', 'fInitialDriveForce', 'fInitialDriveMaxFlatVel', 'fInitialDragCoeff', 'fDriveInertia', 'fDriveBiasFront',
    'fTractionCurveMax', 'fTractionCurveMin', 'fTractionCurveLateral', 'fLowSpeedTractionLossMult', 'fTractionBiasFront',
    'fClutchChangeRateScaleUpShift', 'fClutchChangeRateScaleDownShift', 'fDownforceModifier', 'fRollingResistance',
}

local busy = false
local stopAsked = false

local function has(name) return type(_G[name]) == 'function' end
local function yes(v) return v == true or v == 1 end
local function notify(text, kind) Whip.core:Notify(text, kind or 'info', 8000) end
local function line(fmt, ...) print(fmt:format(...)) end

--- A handling float, or nil where this game does not have the field.
local function handling(veh, field)
    local ok, v = pcall(GetVehicleHandlingFloat, veh, 'CHandlingData', field)
    return ok and type(v) == 'number' and v or nil
end

-- ============================================
-- The straight
-- ============================================

local function savedStart()
    local s = GetResourceKvpString(KVP)
    local ok, t = pcall(json.decode, s or '')
    if ok and type(t) == 'table' and tonumber(t.x) and tonumber(t.h) then return t end
    return nil
end

local function setStart(metres)
    local ped = PlayerPedId()
    local veh = GetVehiclePedIsIn(ped, false)
    local e = veh ~= 0 and veh or ped
    local p, h = GetEntityCoords(e), GetEntityHeading(e)
    local found, ground = GetGroundZFor_3dCoord(p.x, p.y, p.z + 2.0, false)
    local t = { x = p.x, y = p.y, z = (yes(found) and ground or p.z) + 0.5, h = h, len = tonumber(metres) or 2500.0 }
    SetResourceKvp(KVP, json.encode(t))
    notify(('Calibration start set: heading %.0f, %d m of straight'):format(h, math.floor(t.len)), 'success')
end

-- ============================================
-- One car
-- ============================================

--- The car's figures, one line.
local function header(n, c, veh, made)
    local parts = {}
    local function add(k, v) parts[#parts + 1] = ('%s=%s'):format(k, tostring(v)) end
    add('class', GetVehicleClass(veh))
    add('force', has('GetVehicleAcceleration') and ('%.5f'):format(GetVehicleAcceleration(veh)) or 'nil')
    for _, f in ipairs(FLOATS) do
        local v = handling(veh, f)
        add(f, v and ('%.5f'):format(v) or 'nil')
    end
    add('gears', GetVehicleHandlingInt(veh, 'CHandlingData', 'nInitialDriveGears'))
    if has('GetVehicleHighGear') and has('GetVehicleGearRatio') then
        local high, ratios = GetVehicleHighGear(veh), {}
        for g = 1, (type(high) == 'number' and high or 0) do ratios[g] = ('%.4f'):format(GetVehicleGearRatio(veh, g)) end
        add('ratios', table.concat(ratios, ','))
    end
    if has('GetVehicleEstimatedMaxSpeed') then add('estMax', ('%.3f'):format(GetVehicleEstimatedMaxSpeed(veh))) end
    add('engine', c.engine or 0)
    add('gtaTurbo', c.gtaTurbo == true)
    add('psi', made.psi or 0)
    add('swap', made.swap or 'none')
    add('torque', c.torque or 1.0)
    add('nitrous', c.nitrous and ('%.2f@%.2f'):format(PowerNitrous.torque, c.nitrousAt) or 'none')
    add('platform', Whip.core:GetPlatform())
    line('CAL H|%d|%s|%s', n, c.model, table.concat(parts, ';'))
end

--- The car stopped, gently, on the straight.
local function brakeToStop(veh)
    local until_ = GetGameTimer() + 12000
    while DoesEntityExist(veh) and GetEntitySpeed(veh) > 0.5 and GetGameTimer() < until_ do
        SetControlNormal(0, BRAKE, 1.0)
        Wait(0)
    end
end

--- One car's result, for the player.
local function showResult(n, c, top, t60, t100, why)
    Whip.core:ShowText(('Calibration %d/%d  %s  top %.0f mph  0-60 %s  0-100 %s  (%s)'):format(n, #CARS, c.model, top * MPH,
        t60 and ('%.2fs'):format(t60) or '-', t100 and ('%.2fs'):format(t100) or '-', why))
end

--- One car's run: made, driven, timed, taken away. False to stop the whole calibration.
---@async
local function runOne(n, c, start)
    local ped = PlayerPedId()
    -- out of the way of where the car is made
    SetEntityCoords(ped, start.x + math.cos(math.rad(start.h)) * 6.0, start.y + math.sin(math.rad(start.h)) * 6.0, start.z, false, false, false, false)
    Wait(300)
    local psi = 0
    if c.psi and PowerTurbo.stages and #PowerTurbo.stages > 0 then
        psi = c.psi == 'high' and PowerTurbo.stages[#PowerTurbo.stages].psi or PowerTurbo.stages[1].psi
    end
    local made, why = Whip.core:Callback('whip_autos:calibrationCar', c.model, { x = start.x, y = start.y, z = start.z, h = start.h }, c.swap, psi)
    if type(made) ~= 'table' then
        line('CAL E|%d|not made: %s|0|0|0|0|0', n, tostring(why))
        return true
    end
    local veh, until_ = 0, GetGameTimer() + 8000
    while GetGameTimer() < until_ and not stopAsked do
        if made.netId ~= 0 and NetworkDoesNetworkIdExist(made.netId) then
            veh = NetworkGetEntityFromNetworkId(made.netId)
            if veh ~= 0 and DoesEntityExist(veh) then break end
        end
        Wait(100)
    end
    local function done()
        PowerHandling.clear(CALIBRATION_KEY)
        if DoesEntityExist(ped) and veh ~= 0 and GetVehiclePedIsIn(ped, false) == veh then
            ClearPedTasksImmediately(ped)
            SetEntityCoords(ped, start.x + math.cos(math.rad(start.h)) * 6.0, start.y + math.sin(math.rad(start.h)) * 6.0, start.z, false, false, false, false)
        end
        TriggerServerEvent('whip_autos:server:calibrationDone', made.vehicleId)
    end
    if veh == 0 then
        line('CAL E|%d|never arrived|0|0|0|0|0', n)
        done()
        return not stopAsked
    end

    -- at its wheel, on the line, its parts on
    SetPedIntoVehicle(ped, veh, -1)
    Wait(200)
    SetEntityCoords(veh, start.x, start.y, start.z, false, false, false, false)
    SetEntityHeading(veh, start.h)
    SetVehicleOnGroundProperly(veh)
    SetVehicleModKit(veh, 0)
    SetVehicleMod(veh, 11, (c.engine or 0) - 1, false)
    ToggleVehicleMod(veh, PowerTurbo.GTA_SLOT, c.gtaTurbo == true)
    -- Started as its driver starts it, with the ignition (scroll up): whip_core owns the engine of the car this player
    -- sits in, keeps it off until the server's key is in, and turns a native start off again on its next pass.
    local startBy = GetGameTimer() + START_MS
    while not yes(GetIsVehicleEngineRunning(veh)) and GetGameTimer() < startBy and not stopAsked do
        ExecuteCommand('+whip_ignition_on')
        Wait(500)
    end
    if not yes(GetIsVehicleEngineRunning(veh)) then
        line('CAL E|%d|engine would not start|0|0|0|0|0', n)
        done()
        return not stopAsked
    end
    Wait(1500)      -- whip's layers (an engine swap, the top speed bonus) and the turbo stage land on the driven car
    header(n, c, veh, made)

    local h = math.rad(start.h)
    local fx, fy = -math.sin(h), math.cos(h)        -- the line's way
    local rx, ry = math.cos(h), math.sin(h)         -- its right
    local t0 = GetGameTimer()
    local nextAt, probeAt, probe, history = 0, 0, nil, {}
    local t60, t100, top, ended = nil, nil, 0.0, 'top speed'
    local lastGear, changedAt, limiterSince = -1, 0.0, nil
    local high = has('GetVehicleHighGear') and GetVehicleHighGear(veh) or 0
    local canClutch, canPower, canNext = has('GetVehicleClutch'), has('GetVehicleCheatPowerIncrease'), has('GetVehicleNextGear')
    while true do
        if stopAsked then ended = 'stopped' break end
        if not DoesEntityExist(veh) or GetVehiclePedIsIn(ped, false) ~= veh or yes(IsEntityDead(ped)) then ended = 'lost the car' break end
        local now = GetGameTimer()
        local t = (now - t0) / 1000.0
        local p = GetEntityCoords(veh)
        local dx, dy = p.x - start.x, p.y - start.y
        local along, side = dx * fx + dy * fy, dx * rx + dy * ry
        local v = GetEntitySpeed(veh)
        local turn = (GetEntityHeading(veh) - start.h + 540.0) % 360.0 - 180.0     -- + turned left
        if math.abs(side) > SIDE_LIMIT or math.abs(turn) > TURN_LIMIT then ended = 'off the line' break end
        if along + v * v / (2.0 * BRAKE_DECEL) >= start.len then ended = 'end of the straight' break end
        if t > MAX_S then ended = 'time' break end

        -- anything in the way ahead, as far as it takes to stop: looked for a few times a second, answered a frame on
        if probe then
            local state, hit = GetShapeTestResult(probe)
            if state ~= 1 then
                probe = nil
                if yes(hit) then ended = 'something ahead' break end
            end
        elseif now >= probeAt then
            probeAt = now + PROBE_MS
            local reach = v * v / (2.0 * BRAKE_DECEL) + PROBE_SPARE
            probe = StartShapeTestCapsule(p.x + fx * 3.0, p.y + fy * 3.0, p.z + PROBE_UP,
                p.x + fx * (3.0 + reach), p.y + fy * (3.0 + reach), p.z + PROBE_UP, PROBE_RADIUS, 1 + 2 + 16, veh, 7)
        end

        -- flat out, steered back onto the line (the car right of it steers left): more gently the faster it goes
        SetControlNormal(0, ACCELERATE, 1.0)
        local steer = (turn * 0.035 - side * 0.12) / math.max(1.0, v / 12.0)
        SetControlNormal(0, STEER, math.max(-0.7, math.min(0.7, steer)))
        local rpm = GetVehicleCurrentRpm(veh)
        local gear = GetVehicleCurrentGear(veh)
        if gear ~= lastGear then lastGear, changedAt = gear, t end
        local power = c.torque or 1.0
        if c.nitrous and rpm >= c.nitrousAt then power = power * PowerNitrous.torque end
        PowerHandling.set(CALIBRATION_KEY, veh, power)

        if v > top then top = v end
        if not t60 and v * MPH >= 60.0 then t60 = t end
        if not t100 and v * MPH >= 100.0 then t100 = t end
        -- the dyno's road run is 0-30, 0-60 and 0-100: a little past 100 is all the fit needs
        if t100 and t - t100 >= PAST_100_S then ended = 'reached 100' break end
        if now >= nextAt then
            nextAt = now + SAMPLE_MS
            local throttle = GetVehicleThrottleOffset(veh)
            line('CAL S|%d|%.3f|%.3f|%.2f|%.2f|%.4f|%d|%d|%.3f|%.3f|%.3f', n, t, v, along, side, rpm,
                gear, canNext and GetVehicleNextGear(veh) or -1, throttle,
                canClutch and GetVehicleClutch(veh) or -1.0, canPower and GetVehicleCheatPowerIncrease(veh) or -1.0)
            local prev = history[#history]
            history[#history + 1] = { t = t, v = v, thr = throttle }
            -- slowed by something: a hit outright, or losing speed with the throttle down and no change under way
            if prev and prev.v - v > SHOCK_MS then ended = 'hit something' break end
            local recent = history[#history - 6]
            if recent and throttle > 0.9 and t - changedAt > 1.0 and (recent.v - v) / (t - recent.t) > SLOWED_MS2 then
                ended = 'slowed by something' break
            end
            -- at top speed: on the limiter in its top gear, or no more to gain with no change in the way
            if gear == high and rpm >= LIMITER_R then limiterSince = limiterSince or t else limiterSince = nil end
            if limiterSince and t - limiterSince >= LIMITER_S then ended = 'top speed (limiter)' break end
            if t > MIN_S and t - changedAt > PLATEAU_S + 1.0 then
                local back = history[#history - math.floor(PLATEAU_S * 1000 / SAMPLE_MS)]
                local held = back ~= nil
                for i = #history, math.max(1, #history - math.floor(PLATEAU_S * 1000 / SAMPLE_MS)), -1 do
                    if history[i].thr < 0.9 then held = false break end
                end
                if held and v - back.v < PLATEAU_MS then ended = 'top speed' break end
            end
        end
        Wait(0)
    end
    local seconds = (GetGameTimer() - t0) / 1000.0
    PowerHandling.clear(CALIBRATION_KEY)
    local p = DoesEntityExist(veh) and GetEntityCoords(veh) or vector3(start.x, start.y, start.z)
    local metres = (p.x - start.x) * fx + (p.y - start.y) * fy
    line('CAL E|%d|%s|%.2f|%.3f|%s|%s|%.1f', n, ended, seconds, top, t60 and ('%.3f'):format(t60) or 'nil',
        t100 and ('%.3f'):format(t100) or 'nil', metres)
    showResult(n, c, top, t60, t100, ended)
    if DoesEntityExist(veh) then brakeToStop(veh) end
    done()
    Wait(500)
    return not stopAsked
end

-- ============================================
-- The whole calibration
-- ============================================

local function runAll(from)
    local start = savedStart()
    if not start then
        notify('Stand at the start of a long straight, facing along it: /whiplashdyno calibrate here [metres]', 'error')
        return
    end
    busy, stopAsked = true, false
    CreateThread(function()
        line('CAL BEGIN|%d|%d|%.2f,%.2f,%.2f,%.1f,%.0f', from, #CARS, start.x, start.y, start.z, start.h, start.len)
        local ok, err = pcall(function()
            for n = from, #CARS do
                if not runOne(n, CARS[n], start) then break end
            end
        end)
        if not ok then line('CAL ERROR|%s', tostring(err)) end
        line('CAL DONE')
        Whip.core:HideText()
        PowerHandling.clear(CALIBRATION_KEY)
        notify(stopAsked and 'Calibration stopped' or 'Calibration done: the runs are in F8 and the client log', 'success')
        busy, stopAsked = false, false
    end)
end

--- /whiplashdyno calibrate [here [metres] | from]
---@param option string|nil
---@param extra string|nil
function DynoCalibrate.command(option, extra)
    if option == 'here' then
        if busy then notify('A calibration is running: /whiplashdyno stop ends it', 'error') return end
        setStart(extra)
        return
    end
    if busy then notify('A calibration is running: /whiplashdyno stop ends it', 'error') return end
    local from = math.tointeger(tonumber(option) or 1) or 1
    runAll(math.max(1, math.min(#CARS, from)))
end

--- Is a calibration running? /whiplashdyno stop asks it to stop.
---@return boolean
function DynoCalibrate.stop()
    if not busy then return false end
    stopAsked = true
    return true
end

-- This resource stopping mid-run: the torque ask goes. (The test car is the server's: it goes with the resource.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() and busy then PowerHandling.clear(CALIBRATION_KEY) end
end)
