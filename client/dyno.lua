-- ============================================
-- whip_autos — the dyno's rig (client)
-- ============================================
-- Puts the car this player drives on the dyno and plays a run on it. The run is the model's (shared/dyno.lua), stepped
-- here in time with the game, so a nitrous bottle the driver opens counts for as long as it is open
-- (client/power/nitrous.lua: its key, its flames and its burn are the road's). The car is made to do each reading,
-- every frame:
--   * The car is not held still (frozen): a frozen car keeps the wheel speed it is given, but its wheels do not turn.
--     It hangs with its weight taken away, held where it hangs by its own speed (DynoRig.pin). With a dyno bed
--     standing under it (client/dyno_bed.lua) it hangs with its tyres' bottoms on the drum tops, and the drums turn
--     with them; with none it hangs LIFT off the ground.
--   * Its driven wheels are turned at the roller's speed.
--   * It is held in the run's gear, first to top, by giving GTA one gear with that gear's ratio. GTA's own box does
--     not stay in a gear it is asked for.
--   * Its revs are set (they stay where SetVehicleCurrentRpm puts them) and its pedal is held as far as the run's
--     throttle: the engine only sounds under load with the pedal down.
--   * The pedal alone does not rev a car that cannot move: GTA holds its revs where the clutch bites.
--   * In the coast the wheels and the revs part ways: the wheels run down with the roller while the engine, its clutch
--     in, is revved a few times on the way down (the model's `roll` and `r`).
-- /whiplashdyno run (client/dyno_test.lua) starts one; the shop's screen will.

DynoRig = {}

local ACCELERATE, BRAKE, EXIT, HANDBRAKE = 71, 72, 75, 76
local LIFT = 0.25              -- metres the car hangs off the ground, with no bed under it
local FORWARD = -1.0           -- the sign of a wheel turning forward

-- On a bed: the car is put over its seat, then brought down onto the drum tops as its wheels drop on their springs.
local HOVER = 0.01             -- metres of air left between a tyre and its drum
local DROOP = 0.15             -- metres above its seat the car starts, for its wheels to drop into
local SETTLE_MS = 1000         -- how long it is brought down for, before the run starts
local SETTLE_GAIN = 0.4        -- the share of what is still out taken up each frame: a wheel's place is read a frame late
local PITCH_MAX = 6.0          -- degrees the car may be tilted to bring both axles' tyres to one height
local TYRE_RADIUS = 0.34       -- metres, for a wheel the game cannot size

-- Held by its own speed (DynoRig.pin).
local HOLD_GAIN = 8.0          -- per second: the share of a drift closed in a second, were it closed at that speed
local HOLD_TOP = 1.5           -- m/s, and radians a second, it is steered at most
local SNAP_M, SNAP_DEG = 0.25, 10.0     -- drifted further than this, it is put back outright

--- An engine's rev range in rpm when whip_core cannot say it: one from before GetVehicleRevRange.
local IDLE_RPM, LIMITER_RPM = 800, 8000

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

--- FiveM's own natives the rig cannot do without. A game missing one runs no dyno.
local rigOk = type(SetVehicleCurrentRpm) == 'function' and type(SetVehicleWheelRotationSpeed) == 'function'
--- The gear natives. With them the run goes up through the car's own gears; without, the car is one gear to the rig.
local gearsOk = type(GetVehicleHighGear) == 'function' and type(SetVehicleHighGear) == 'function'
    and type(GetVehicleGearRatio) == 'function' and type(SetVehicleGearRatio) == 'function'
    and type(SetVehicleCurrentGear) == 'function' and type(SetVehicleNextGear) == 'function'
    and type(GetVehicleCurrentGear) == 'function'

-- ============================================
-- The car, as the model wants it
-- ============================================

local function handling(veh, field)
    return GetVehicleHandlingFloat(veh, 'CHandlingData', field)
end

--- The car's gears: each one's ratio, first to top. One gear of 1.0 for a game that cannot say.
---@return number[] ratios
local function gearRatios(veh)
    local high, ratio = GearboxOwn(veh)        -- the gearbox computer may have the car on one gear
    if not high and gearsOk then
        high, ratio = GetVehicleHighGear(veh), {}
        for g = 1, (type(high) == 'number' and high or 0) do ratio[g] = GetVehicleGearRatio(veh, g) end
    end
    local out = {}
    for g = 1, (type(high) == 'number' and high or 0) do
        local r = ratio and ratio[g]
        if type(r) ~= 'number' or r <= 0 then return { 1.0 } end
        out[g] = r
    end
    return #out > 0 and out or { 1.0 }
end

--- The engine's rev range in rpm, as whip's rev dial has it: by the engine, so an engine swap moves it, and worked
--- out whether or not a dial is on screen.
---@return number idle, number limiter
local function revRange(veh)
    if Whip.has('GetVehicleRevRange') then
        local range = Whip.core:GetVehicleRevRange({ entity = veh })
        if type(range) == 'table' and type(range.max) == 'number' and range.max > 0 and type(range.idle) == 'number' then
            return range.idle * 1000, range.max * 1000
        end
    end
    return IDLE_RPM, LIMITER_RPM
end

--- The roller's weight for this kind of vehicle (Config.Dyno), kept sane.
local function rollerKg(class)
    local d = type(Config.Dyno) == 'table' and Config.Dyno or {}
    local kg = tonumber(class == 8 and d.BikeRollerKg or d.RollerKg) or (class == 8 and 600 or 4000)
    return math.max(20, math.min(20000, kg))
end

--- The car as the model wants it (shared/dyno.lua), read from the game.
---   idle, limiter   the engine's rev range, whip's rev dial's for it
---   force     the drive force as fitted: GTA counts engine upgrades and its own turbo part into it
---   flatVel   the engine's own: without whip's top speed bonus, so the power agrees with the engine swap list's
---   nitrous   the torque a bottle gives while it is open (the Nitrous settings'), whether or not the car has one
---   ratios    its gears; the pull is run in the last, `gear`, whose ratio is `ratio`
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
    local ratios = gearRatios(veh)
    local idle, limiter = revRange(veh)
    return {
        force = force, mass = mass, flatVel = flatVel, inertia = handling(veh, 'fDriveInertia'),
        idle = idle, limiter = limiter,
        turbo = TuningTurboStage(turbo), nitrous = PowerNitrous.torque,
        ratios = ratios, gear = #ratios, ratio = ratios[#ratios],
        rollerKg = rollerKg(class),
    }
end

-- ============================================
-- A run on the car
-- ============================================

--- The run under way: { veh, sim = the model being stepped, run = its readings, car, opts, turn, startedAt, tyreRedline,
--- spin, driven = { { index, radius } }, own = the car's gearbox as it was { high, first }, inGear = the gear the car
--- is held in, seat = where it sits on a bed (DynoBay.take's) or nil, hold = where it hangs (DynoRig.place's),
--- held = how far it has drifted from there, settleUntil = when it has been brought down onto the drums (nil once it
--- has) }, or nil.
local rig = nil
local turns = 0      -- bumped by every start, so an older run's thread stops
local starting = false   -- a start is waiting on the bed: no second one meanwhile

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

--- The driven wheels turned with the roller, at `roll` of its speed on the limiter.
local function turnWheels(roll)
    ---@cast rig -nil
    local speed = rig.spin * roll * rig.tyreRedline
    for _, w in ipairs(rig.driven) do SetVehicleWheelRotationSpeed(rig.veh, w.index, speed / w.radius) end
end

-- ============================================
-- Holding the car where it hangs
-- ============================================
-- A car moved with SetEntityCoords or SetEntityRotation does not turn its wheels that frame, so a car moved every frame
-- never turns them. It is held instead by its own speed: each frame its speed and its turning are set to close what it
-- has drifted from its place. The engine's pull twists the body a little every frame, and only zeroing its turning
-- leaves those twists to add up.

--- Where a car is held, as DynoRig.pin wants it: { x, y, z = its origin; pitch, heading in degrees; r, f, u = its
--- right, forward and up in the world for those }. Level from side to side.
---@return table hold
function DynoRig.place(x, y, z, pitch, heading)
    local hold = { x = x, y = y, z = z }
    DynoRig.aim(hold, pitch, heading)
    return hold
end

--- A hold's tilt and heading changed, and its axes with them.
---@param hold table
---@param pitch number  degrees, the nose up
---@param heading number
function DynoRig.aim(hold, pitch, heading)
    hold.pitch, hold.heading = pitch, heading
    local p, h = math.rad(pitch), math.rad(heading)
    local cp, sp, ch, sh = math.cos(p), math.sin(p), math.cos(h), math.sin(h)
    hold.r = { ch, sh, 0.0 }
    hold.f = { -sh * cp, ch * cp, sp }
    hold.u = { sh * sp, -ch * sp, cp }      -- right crossed with forward
end

local function cross(ax, ay, az, b)
    return ay * b[3] - az * b[2], az * b[1] - ax * b[3], ax * b[2] - ay * b[1]
end

--- The car steered back to its hold, a frame's worth. Drifted past SNAP_M or SNAP_DEG, it is put back outright,
--- and its wheels stand still for that frame.
---@param veh number
---@param hold table  DynoRig.place's
---@return number metres, number degrees, boolean snapped  how far it was from its hold, and whether it was put back
function DynoRig.pin(veh, hold)
    local p = GetEntityCoords(veh)
    local r = GetOffsetFromEntityInWorldCoords(veh, 1.0, 0.0, 0.0) - p
    local f = GetOffsetFromEntityInWorldCoords(veh, 0.0, 1.0, 0.0) - p
    local u = GetOffsetFromEntityInWorldCoords(veh, 0.0, 0.0, 1.0) - p
    -- the turn that brings its axes onto the hold's: half the sum of each axis crossed with the one it should be. Its
    -- length is the sine of the angle between them.
    local x1, y1, z1 = cross(r.x, r.y, r.z, hold.r)
    local x2, y2, z2 = cross(f.x, f.y, f.z, hold.f)
    local x3, y3, z3 = cross(u.x, u.y, u.z, hold.u)
    local ex, ey, ez = (x1 + x2 + x3) * 0.5, (y1 + y2 + y3) * 0.5, (z1 + z2 + z3) * 0.5
    local dx, dy, dz = hold.x - p.x, hold.y - p.y, hold.z - p.z
    local metres, turn = math.sqrt(dx * dx + dy * dy + dz * dz), math.sqrt(ex * ex + ey * ey + ez * ez)
    local degrees = math.deg(math.asin(math.min(1.0, turn)))
    if metres > SNAP_M or degrees > SNAP_DEG then
        SetEntityCoordsNoOffset(veh, hold.x, hold.y, hold.z, false, false, false)
        SetEntityRotation(veh, hold.pitch + 0.0, 0.0, hold.heading + 0.0, 2, true)
        SetEntityVelocity(veh, 0.0, 0.0, 0.0)
        SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
        return metres, degrees, true
    end
    local kv = metres * HOLD_GAIN > HOLD_TOP and HOLD_TOP / metres or HOLD_GAIN
    local kw = turn * HOLD_GAIN > HOLD_TOP and HOLD_TOP / turn or HOLD_GAIN
    SetEntityVelocity(veh, dx * kv, dy * kv, dz * kv)
    SetEntityAngularVelocity(veh, ex * kw, ey * kw, ez * kw)
    ActivatePhysics(veh)
    return metres, degrees, false
end

--- The car kept at its hold for a frame of the run, and how far it drifted noted for the run's end.
local function keep()
    ---@cast rig -nil
    local metres, degrees, snapped = DynoRig.pin(rig.veh, rig.hold)
    local held = rig.held
    if metres > held.metres then held.metres = metres end
    if degrees > held.degrees then held.degrees = degrees end
    if snapped then held.snaps = held.snaps + 1 end
end

--- The rev dial shows `gear` (nil: the game's again).
local function showGear(veh, gear)
    if GetResourceState('whip_core') ~= 'started' then return end
    pcall(function() exports.whip_core:SetVehicleDialGear({ entity = veh }, gear) end)
end

--- The car held in `gear`, the way the gearbox computer holds one (client/power/gearbox.lua): GTA is given one gear
--- and that gear the wanted one's ratio. Asking GTA's own box for a gear does not hold: it puts its own back within
--- a few frames, and every change it makes is a gear change to the turbo, which dumps boost for it.
local function holdGear(gear)
    ---@cast rig -nil
    local veh = rig.veh
    if rig.inGear ~= gear or GetVehicleHighGear(veh) ~= 1 then
        SetVehicleHighGear(veh, 1)
        SetVehicleGearRatio(veh, 1, rig.car.ratios[gear] + 0.0)
        if rig.inGear ~= gear then showGear(veh, gear) end
        rig.inGear = gear
    end
    if GetVehicleCurrentGear(veh) ~= 1 then
        SetVehicleNextGear(veh, 1)
        SetVehicleCurrentGear(veh, 1)
    end
end

--- The car brought down onto its bed's drums, a frame's worth: both axles' tyres to one height, HOVER over the drum
--- tops. Its wheels drop on their springs once it hangs, so its hold is moved over SETTLE_MS, from where the tyres
--- are each frame.
local function settle()
    ---@cast rig -nil
    local veh, seat, hold = rig.veh, rig.seat, rig.hold
    local front, rear = DynoBay.bottoms(veh, seat.wheels)
    local nose = GetEntityForwardVector(veh).z
    local pitch = math.deg(math.asin(math.max(-1.0, math.min(1.0, nose))))
    local tilt = math.deg(math.atan(front - rear, seat.wheelbase))      -- nose up: the front tyres are the higher
    local wantPitch = math.max(-PITCH_MAX, math.min(PITCH_MAX, pitch - tilt))
    local wantZ = GetEntityCoords(veh).z + seat.top + HOVER - math.min(front, rear)
    hold.z = hold.z + (wantZ - hold.z) * SETTLE_GAIN
    DynoRig.aim(hold, hold.pitch + (wantPitch - hold.pitch) * SETTLE_GAIN, hold.heading)
    DynoRig.pin(veh, hold)
end

--- The run's reading `i`, put on the car.
local function frame(i)
    ---@cast rig -nil
    local veh, run = rig.veh, rig.run
    keep()
    if rig.own then holdGear(run.gear[i]) end
    SetVehicleCurrentRpm(veh, run.r[i] + 0.0)
    if run.throttle[i] > 0.05 then SetControlNormal(0, ACCELERATE, run.throttle[i] + 0.0) end
    turnWheels(run.roll[i])     -- with the revs up to the coast; in it the roller runs down by itself
    if rig.seat then
        -- the drums with the tyres, the way the wheels are turned
        DynoBay.turn(rig.seat.bay, (rig.spin == FORWARD and 1.0 or -1.0) * run.roll[i] * rig.tyreRedline, GetFrameTime())
        DynoScreen.live(run, i)
    end
end

--- Ends the run: the car comes down and is the driver's again. Every exit comes here; safe to call twice, and it
--- never waits.
---@param finished boolean|nil  the run played to its end
local function release(finished)
    local r = rig
    if not r then return end
    rig = nil
    Whip.core:UnblockControls('dyno')
    if DoesEntityExist(r.veh) then
        if r.own then
            -- its own gearbox back, in first
            SetVehicleGearRatio(r.veh, 1, r.own.first + 0.0)
            SetVehicleHighGear(r.veh, r.own.high)
            showGear(r.veh, nil)
        end
        -- stopped wheels first: a turning wheel set down on the floor throws the car forward
        for _, w in ipairs(r.driven) do SetVehicleWheelRotationSpeed(r.veh, w.index, 0.0) end
        SetEntityVelocity(r.veh, 0.0, 0.0, 0.0)
        SetEntityAngularVelocity(r.veh, 0.0, 0.0, 0.0)
    end
    if r.seat then DynoBay.grip(r.seat.bay, true) end     -- the bed carries it again, before it has its weight back
    if DoesEntityExist(r.veh) then
        SetVehicleGravity(r.veh, true)
        -- on a bed it is a finger's width over the drums already, and comes down by itself
        if not r.seat then SetVehicleOnGroundProperly(r.veh) end
    end
    GearboxPause(false)     -- once the car has its own gears again: the gearbox computer reads them when it takes a car
    local ok, err = pcall(r.sim.finish)     -- the curve and the peaks, from as much as was pulled
    if not ok then print(('[whip_autos] the dyno\'s run could not be worked out: %s'):format(tostring(err))) end
    if r.seat then DynoScreen.finish(r.run, ok and finished == true) end
    if r.opts.onEnd then
        ok, err = pcall(r.opts.onEnd, r.run, finished == true, r.held)
        if not ok then print(('[whip_autos] the dyno\'s onEnd failed: %s'):format(tostring(err))) end
    end
end

--- Starts a run on the car this player drives. Its readings fill as it goes (run.count of them so far); its curve and
--- peaks are there once it has ended. With a dyno bed standing at the car (DynoBay.at), the car is put on it, or
--- turned away by it: that can wait on the bed's models, so call this from a thread.
---   opts.onFrame(run, i, seconds)   every frame of the run, with the reading the car is at
---   opts.onEnd(run, finished, held) once, however it ends. held: how far the car drifted from where it hung once
---                                   it was down, { metres, degrees, snaps = the frames it was put back outright }
---   opts.spin = 1                   the wheels turned the other way (the test bench's, to tell which way is forward)
---@async
---@param veh number
---@param opts table|nil
---@return table|false run, table|string car  the run and the car it is worked out from; or false and why not
function DynoRig.start(veh, opts)
    if rig or starting then return false, 'A run is under way' end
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

    -- A bed standing here: the car goes on it, or is turned away by it.
    local seat = nil
    local bed = DynoBay.at(veh)
    if bed then
        starting = true
        local ok, took, whyNot = pcall(DynoBay.take, veh, bed)     -- waits when the bed is changed
        starting = false
        if not ok or not took or not DoesEntityExist(veh) or AutosDrivenCar() ~= veh then
            GearboxPause(false)
            if not ok then print(('[whip_autos] the dyno\'s bed could not be readied: %s'):format(tostring(took))) end
            return false, (ok and whyNot) or 'This vehicle cannot go on the dyno'
        end
        seat = took
    end
    local sim = Dyno.begin(car)
    local run = sim.run

    turns = turns + 1
    local me = turns
    rig = {
        veh = veh, sim = sim, run = run, car = car, opts = type(opts) == 'table' and opts or {}, turn = me,
        driven = drivenWheels(veh),
        spin = (type(opts) == 'table' and opts.spin == 1) and 1.0 or FORWARD,
        -- m/s at the tyre on the limiter in top gear, by the car's own gearing (the top speed bonus included), so the
        -- revs the game reads off the wheels are the revs set
        tyreRedline = handling(veh, 'fInitialDriveMaxFlatVel') * 1.2 / (3.6 * car.ratio),
        -- the car's gearbox as GTA has it, put back when the run ends; nil for a game that cannot hold a gear
        own = gearsOk and { high = GetVehicleHighGear(veh), first = GetVehicleGearRatio(veh, 1) } or nil,
    }
    if rig.own and not (type(rig.own.high) == 'number' and type(rig.own.first) == 'number' and rig.own.first > 0) then rig.own = nil end

    Whip.core:BlockControls('dyno', { controls = { BRAKE, EXIT, HANDBRAKE } })
    local at = GetEntityCoords(veh)
    SetVehicleGravity(veh, false)
    -- moved into place once; from then on it is steered there (DynoRig.pin)
    if seat then
        -- over its seat, as far above the drum tops as it stands above its own tyres now, and DROOP more
        local front, rear = DynoBay.bottoms(veh, seat.wheels)
        local z = seat.top + (at.z - math.min(front, rear)) + DROOP
        SetEntityCoordsNoOffset(veh, seat.x, seat.y, z, false, false, false)
        SetEntityRotation(veh, 0.0, 0.0, seat.heading, 2, true)
        DynoBay.grip(seat.bay, false)     -- nothing under the car from here to the end of the run
        rig.seat, rig.settleUntil = seat, GetGameTimer() + SETTLE_MS
        rig.hold = DynoRig.place(seat.x, seat.y, z, 0.0, seat.heading)
        DynoScreen.start(seat.bay.screen, run, car)
    else
        local nose = GetEntityForwardVector(veh).z
        SetEntityCoordsNoOffset(veh, at.x, at.y, at.z + LIFT, false, false, false)
        rig.hold = DynoRig.place(at.x, at.y, at.z + LIFT, math.deg(math.asin(math.max(-1.0, math.min(1.0, nose)))), GetEntityHeading(veh))
    end
    rig.held = { metres = 0.0, degrees = 0.0, snaps = 0 }
    rig.startedAt = GetGameTimer()

    CreateThread(function()
        local finished = false
        local ok, err = pcall(function()
            while rig and rig.turn == me do
                if not DoesEntityExist(veh) or AutosDrivenCar() ~= veh or GetResourceState('whip_core') ~= 'started' then return end
                local now = GetGameTimer()
                if rig.settleUntil then
                    -- still being brought down onto the drums: the run's clock starts when that is done
                    settle()
                    if now >= rig.settleUntil then rig.settleUntil, rig.startedAt = nil, now end
                else
                    -- the model brought up to now, a step at a time, with the bottle as it is this frame
                    local t = (now - rig.startedAt) / 1000.0
                    local nitrous = NitrousBoosting(veh)
                    while run.length <= t do
                        if not sim.step(nitrous) then
                            finished = true     -- played to its end: the roller has stopped, the engine is back at idle
                            return
                        end
                    end
                    frame(run.count)
                    if rig.opts.onFrame then rig.opts.onFrame(run, run.count, t) end
                end
                Wait(0)
            end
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
