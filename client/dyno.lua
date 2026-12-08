-- ============================================
-- whip_autos — the dyno's rig (client)
-- ============================================
-- Puts the car this player drives on the dyno and plays a run on it. The run is worked out first, whole, by the
-- model (shared/dyno.lua); here the car is made to do it, every frame:
--   * The car is not held still (frozen): a frozen car keeps the wheel speed it is given, but its wheels do not turn.
--     It hangs LIFT off the ground with its weight taken away, and its own speed is zeroed so it stays there.
--   * Its driven wheels are turned at the roller's speed, in the gear the pull is run in.
--   * Its revs are set (they stay where SetVehicleCurrentRpm puts them) and its pedal is held as far as the run's
--     throttle: the engine only sounds under load with the pedal down.
--   * The pedal alone does not rev a car that cannot move: GTA holds its revs where the clutch bites.
-- /whiplashdyno run (client/dyno_test.lua) starts one; the shop's screen will.

DynoRig = {}

local ACCELERATE, BRAKE, EXIT, HANDBRAKE = 71, 72, 75, 76
local LIFT = 0.25              -- metres the car hangs off the ground
local FORWARD = -1.0           -- the sign of a wheel turning forward
local TYRE_RADIUS = 0.34       -- metres, for a wheel the game cannot size
local SETTLE_MS = 400          -- after the run, the wheels are slowed to a stop over this before the car comes down

--- An engine's rev range in rpm when nothing says it: whip_core's dial has one per engine, but no way to ask for it.
local IDLE_RPM, LIMITER_RPM = 800, 8000

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

--- FiveM's own natives the rig cannot do without. A game missing one runs no dyno.
local rigOk = type(SetVehicleCurrentRpm) == 'function' and type(SetVehicleWheelRotationSpeed) == 'function'
--- The gear natives: with them the car's own gear is held at the pull's, so the game's reading of the revs agrees.
local gearsOk = type(GetVehicleHighGear) == 'function' and type(GetVehicleGearRatio) == 'function'
    and type(SetVehicleCurrentGear) == 'function' and type(SetVehicleNextGear) == 'function'

-- ============================================
-- The car, as the model wants it
-- ============================================

local function handling(veh, field)
    return GetVehicleHandlingFloat(veh, 'CHandlingData', field)
end

--- The gear a pull is run in: the car's own nearest one to one, as a dyno's operator picks. 1 and its ratio for a
--- car with one gear, or a game that cannot say.
---@return number gear, number ratio
local function pullGear(veh)
    local high, ratio = GearboxOwn(veh)        -- the gearbox computer may have the car on one gear
    if not high and gearsOk then
        high, ratio = GetVehicleHighGear(veh), {}
        for g = 1, (type(high) == 'number' and high or 0) do ratio[g] = GetVehicleGearRatio(veh, g) end
    end
    local gear, best = 1, nil
    for g = 1, (type(high) == 'number' and high or 0) do
        local r = ratio and ratio[g]
        if type(r) == 'number' and r > 0 and (not best or math.abs(r - 1.0) < math.abs(best - 1.0)) then gear, best = g, r end
    end
    return gear, best or 1.0
end

--- The roller's weight for this kind of vehicle (Config.Dyno), kept sane.
local function rollerKg(class)
    local d = type(Config.Dyno) == 'table' and Config.Dyno or {}
    local kg = tonumber(class == 8 and d.BikeRollerKg or d.RollerKg) or (class == 8 and 150 or 1000)
    return math.max(20, math.min(20000, kg))
end

--- The car as the model wants it (shared/dyno.lua), read from the game, with the gear its pull is run in.
---   force     the drive force as fitted: GTA counts engine upgrades and its own turbo part into it
---   flatVel   the engine's own: without whip's top speed bonus, so the power agrees with the engine swap list's
---@param veh number
---@return table|false car, string|nil why
function DynoRig.read(veh)
    local class = GetVehicleClass(veh)
    if not PowerClasses[class] then return false, 'The dyno takes cars and motorbikes' end

    local force = type(GetVehicleAcceleration) == 'function' and GetVehicleAcceleration(veh) or handling(veh, 'fInitialDriveForce')
    local mass = handling(veh, 'fMass')
    local flatVel = handling(veh, 'fInitialDriveMaxFlatVel') - TopSpeedFlatVel(veh)
    if not (type(force) == 'number' and force > 0 and type(mass) == 'number' and mass > 0 and flatVel > 0) then
        return false, 'This vehicle has no engine to measure'
    end

    local turbo = Whip.core:GetVehicleData({ entity = veh }, TUNING_TURBO_KEY)   -- a local first: nil arrives as no value
    local gear, ratio = pullGear(veh)
    return {
        force = force, mass = mass, flatVel = flatVel,
        idle = IDLE_RPM, limiter = LIMITER_RPM,
        turbo = TuningTurboStage(turbo),
        gear = gear, ratio = ratio,
        rollerKg = rollerKg(class),
    }
end

-- ============================================
-- A run on the car
-- ============================================

--- The run under way: { veh, run, car, opts, turn, startedAt, tyreRedline, spin, driven = { { index, radius } } }, or nil.
local rig = nil
local turns = 0      -- bumped by every start, so an older run's thread stops

--- Is a run under way?
---@return boolean
function DynoRig.running() return rig ~= nil end

--- The driven wheels, each with its tyre's radius.
local function drivenWheels(veh)
    local out = {}
    local sized = type(GetVehicleWheelTireColliderSize) == 'function'
    local powered = type(GetVehicleWheelIsPowered) == 'function'
    for i = 0, GetVehicleNumberOfWheels(veh) - 1 do
        if not powered or yes(GetVehicleWheelIsPowered(veh, i)) then
            local radius = sized and GetVehicleWheelTireColliderSize(veh, i) or nil
            out[#out + 1] = { index = i, radius = (type(radius) == 'number' and radius > 0.1) and radius or TYRE_RADIUS }
        end
    end
    return out
end

--- The driven wheels turned as at GTA revs `r` in the pull's gear.
local function turnWheels(r)
    ---@cast rig -nil
    local speed = rig.spin * r * rig.tyreRedline
    for _, w in ipairs(rig.driven) do SetVehicleWheelRotationSpeed(rig.veh, w.index, speed / w.radius) end
end

--- The car kept hanging where it is.
local function hang(veh)
    SetEntityVelocity(veh, 0.0, 0.0, 0.0)
    SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
    ActivatePhysics(veh)
end

--- The run's reading `i`, put on the car.
local function frame(i)
    ---@cast rig -nil
    local veh, run = rig.veh, rig.run
    hang(veh)
    if gearsOk then
        SetVehicleNextGear(veh, rig.car.gear)
        SetVehicleCurrentGear(veh, rig.car.gear)
    end
    local r = run.r[i]
    SetVehicleCurrentRpm(veh, r + 0.0)
    if run.throttle[i] > 0.05 then SetControlNormal(0, ACCELERATE, run.throttle[i] + 0.0) end
    turnWheels(r)
end

--- Ends the run: the car comes down and is the driver's again. Every exit comes here; safe to call twice, and it
--- never waits.
---@param finished boolean|nil  the run played to its end
local function release(finished)
    local r = rig
    if not r then return end
    rig = nil
    Whip.core:UnblockControls('dyno')
    GearboxPause(false)
    if DoesEntityExist(r.veh) then
        -- stopped wheels first: a turning wheel set down on the floor throws the car forward
        for _, w in ipairs(r.driven) do SetVehicleWheelRotationSpeed(r.veh, w.index, 0.0) end
        SetEntityVelocity(r.veh, 0.0, 0.0, 0.0)
        SetVehicleGravity(r.veh, true)
        SetVehicleOnGroundProperly(r.veh)
    end
    if r.opts.onEnd then
        local ok, err = pcall(r.opts.onEnd, r.run, finished == true)
        if not ok then print(('[whip_autos] the dyno\'s onEnd failed: %s'):format(tostring(err))) end
    end
end

--- Starts a run on the car this player drives. The whole run is worked out before the first frame.
---   opts.onFrame(run, i, seconds)   every frame, with the reading the car is at
---   opts.onEnd(run, finished)       once, however it ends
---   opts.spin = 1                   the wheels turned the other way (the test bench's, to tell which way is forward)
---@param veh number
---@param opts table|nil
---@return table|false run, table|string car  the run and the car it was worked out from; or false and why not
function DynoRig.start(veh, opts)
    if rig then return false, 'A run is under way' end
    if not rigOk then return false, 'This game cannot run the dyno' end
    if not veh or not DoesEntityExist(veh) or AutosDrivenCar() ~= veh then return false, 'Drive the car onto the dyno' end
    if not yes(GetIsVehicleEngineRunning(veh)) then return false, 'Start the engine first' end
    if GetEntitySpeed(veh) > 0.5 then return false, 'Stop the car first' end

    GearboxPause(true)      -- before the gears are read: it hands the car back to GTA's own box
    local car, why = DynoRig.read(veh)
    if not car then
        GearboxPause(false)
        return false, why or 'This vehicle cannot be measured'
    end
    local run = Dyno.simulate(car)

    turns = turns + 1
    local me = turns
    rig = {
        veh = veh, run = run, car = car, opts = type(opts) == 'table' and opts or {}, turn = me,
        driven = drivenWheels(veh),
        spin = (type(opts) == 'table' and opts.spin == 1) and 1.0 or FORWARD,
        -- m/s at the tyre on the limiter in the pull's gear, by the car's own gearing (the top speed bonus included),
        -- so the revs the game reads off the wheels are the revs set
        tyreRedline = handling(veh, 'fInitialDriveMaxFlatVel') * 1.2 / (3.6 * car.ratio),
    }

    Whip.core:BlockControls('dyno', { controls = { BRAKE, EXIT, HANDBRAKE } })
    local at = GetEntityCoords(veh)
    SetVehicleGravity(veh, false)
    SetEntityCoordsNoOffset(veh, at.x, at.y, at.z + LIFT, false, false, false)
    rig.startedAt = GetGameTimer()

    CreateThread(function()
        local finished = false
        local ok, err = pcall(function()
            while rig and rig.turn == me do
                if not DoesEntityExist(veh) or AutosDrivenCar() ~= veh or GetResourceState('whip_core') ~= 'started' then return end
                local t = (GetGameTimer() - rig.startedAt) / 1000.0
                if t >= run.length then break end
                local i = math.min(run.count, math.floor(t / run.step) + 1)
                frame(i)
                if rig.opts.onFrame then rig.opts.onFrame(run, i, t) end
                Wait(0)
            end
            -- played to its end: the wheels slow to a stop at idle before the car comes down
            local from = GetGameTimer()
            while rig and rig.turn == me and DoesEntityExist(veh) and GetGameTimer() - from < SETTLE_MS do
                hang(veh)
                SetVehicleCurrentRpm(veh, run.r[run.count] + 0.0)
                turnWheels(run.r[run.count] * (1.0 - (GetGameTimer() - from) / SETTLE_MS))
                Wait(0)
            end
            finished = rig ~= nil and rig.turn == me
        end)
        if not ok then print(('[whip_autos] the dyno stopped on an error: %s'):format(tostring(err))) end
        if rig and rig.turn == me then release(finished) end
    end)
    return run, car
end

--- Stops the run under way, if any: the car comes down at once.
function DynoRig.stop()
    release(false)
end

-- This resource stopping mid-run: the car is let down. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then release(false) end
end)
