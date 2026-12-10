-- ============================================
-- whip_autos — the dyno's rig (client)
-- ============================================
-- Puts the car this player drives on the dyno and plays a run on it. The run is the model's (shared/dyno.lua), stepped
-- here in time with the game, so a nitrous bottle the driver opens counts for as long as it is open
-- (client/power/nitrous.lua: its key, its flames and its burn are the road's). The car is made to do each reading,
-- every frame:
--   * The car is not held still (frozen): a frozen car keeps the wheel speed it is given, but its wheels do not turn.
--     It hangs with its weight taken away, held where it hangs by its own speed (DynoRig.pin), its tyres' bottoms on
--     the drum tops of the dyno bed under it (client/dyno_bed.lua). The test bench may run one with no bed, the car
--     hung LIFT off the ground.
--   * Its driven wheels are turned at the roller's speed (client/dyno_wheels.lua).
--   * It is held in the run's gear, first to top, by giving GTA one gear with that gear's ratio. GTA's own box does
--     not stay in a gear it is asked for.
--   * Its revs are set (they stay where SetVehicleCurrentRpm puts them) and its pedal is held as far as the run's
--     throttle: the engine only sounds under load with the pedal down.
--   * The pedal alone does not rev a car that cannot move: GTA holds its revs where the clutch bites.
--   * In the coast the wheels and the revs part ways: the wheels run down with the roller while the engine, its clutch
--     in, is revved a few times on the way down (the model's `roll` and `r`).
-- A run on one of the shop's dynos holds it on the server first (server/dyno.lua): one run to a dyno. Each run asks
-- whether it must end (ending): every frame whether the car is still there or was taken away, every CHECK_MS the rest
-- (its driver out of the seat or dead, someone at an empty car's wheel, the engine stopped, the car towed or wrecked,
-- control of it lost). Every ending lets the car down (release). One thread steps every run this game runs.
-- The drums and the screen show this run the way they show any other game's (client/dyno_live.lua).
-- Started and stopped from the F1 wheel in the car, or the red button on the dyno's screen stand for a car nobody sits
-- in (client/dyno_controls.lua); /whiplashdyno run (client/dyno_test.lua) for the test bench.

DynoRig = {}

local ACCELERATE, BRAKE, HANDBRAKE = 71, 72, 76
local TURBO_SLOT = 18          -- GTA's own turbo part (a mod slot)
local TURBO_PART = 0.1         -- the drive force it adds, on top of the engine upgrades (measured)
local LIFT = 0.25              -- metres the car hangs off the ground, with no bed under it (the test bench's)
local FORWARD = DynoWheels.FORWARD

-- On a bed: the car is put over its seat, then brought down onto the drum tops, its ride height lowered as its wheels
-- drop on their springs (DynoRig.ride).
local HOVER = 0.01             -- metres of air left between a tyre and its drum
local DROOP = 0.04             -- metres above its seat the car starts, for its wheels to drop into
local SETTLE_MS = 1000         -- how long it is brought down for, before the run starts
local SETTLE_GAIN = 0.4        -- the share of what is still out taken up each frame: a wheel's place is read a frame late
local PITCH_MAX = 6.0          -- degrees the car may be tilted to bring both axles' tyres to one height

-- A car not strapped down may wobble on the rollers (server/dyno.lua picks it): its hold is shaken, growing to these
-- at the end of its window, then it comes off them.
local WOBBLE_SIDE = 0.09       -- metres side to side
local WOBBLE_YAW = 3.5         -- degrees of heading
local WOBBLE_ROLL = 2.0        -- degrees of roll
local WOBBLE_HOP = 0.025       -- metres up and down
local WOBBLE_FADE_S = 0.5      -- stopped, it settles in this long
-- Off the rollers: thrown the way the server picked, at the roller's speed (within these), and up
local FLING_LEAST, FLING_MOST, FLING_UP = 8.0, 22.0, 3.5

-- Held by its own speed (DynoRig.pin).
local HOLD_GAIN = 8.0          -- per second: the share of a drift closed in a second, were it closed at that speed
local HOLD_TOP = 1.5           -- m/s, and radians a second, it is steered at most
local SNAP_M, SNAP_DEG = 0.25, 10.0     -- drifted further than this, it is put back outright
local MOVED_M, MOVED_DEG = 1.5, 30.0    -- further than this, something took it away: it is let go, not put back
local FIGHT_SNAPS, FIGHT_MS = 6, 2000   -- put back this often this quickly, something else is holding it: let go
local CONTROL_MS = 1000        -- this long without control of the car (another game has it), the run ends
local CHECK_MS = 100           -- how often a run asks the things that end it that a frame or two late does not matter
local MOVED_WHY = 'The vehicle was moved off the dyno'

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

--- The car's gears: each one's ratio, first to top. One gear of 1.0 for a game that cannot say. Read with the gearbox
--- computer paused (GearboxPause), which gives the car back its own gears.
---@return number[] ratios
local function gearRatios(veh)
    if not gearsOk then return { 1.0 } end
    local high, out = GetVehicleHighGear(veh), {}
    for g = 1, (type(high) == 'number' and high or 0) do
        local r = GetVehicleGearRatio(veh, g)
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

--- The car's engine as its driver has it. whip_autos' engine swap and the top speed bonus are handling layers on the
--- car a player drives (client/tuning.lua, client/power/top_speed.lua): with this player at the wheel the game has
--- them on; a car nobody sits in has its stock handling here, so they are worked out the same way the layers work
--- them (TuningEngineSet, TopSpeedFlatVel), and the run reads the same either way.
---   force       the drive force as fitted: GTA multiplies the handling's by the engine upgrades and adds its own
---               turbo part's on top (measured with /whiplashdyno read)
---   flatVel     the engine's own, without the top speed bonus, so the power agrees with the engine swap list's
---   gearFlatVel the gearing's, with the bonus: the tyre's speed on the limiter
---   gears       the swap's gear count, for a car nobody sits in whose swap has one; nil: the car's own gears
---   set         the swap's handling (TuningEngineSet), for a car nobody sits in that has one
---@return number force, number flatVel, number gearFlatVel, number inertia, integer|nil gears, table|nil set
local function engineOf(veh, mass)
    local driven = AutosDrivenCar() == veh
    local set = not driven and TuningEngineSet(Whip.core:GetVehicleData({ entity = veh }, TUNING_ENGINE_KEY), mass) or nil
    local bonus = TopSpeedFlatVel(veh)
    local live, liveFlat = handling(veh, 'fInitialDriveForce'), handling(veh, 'fInitialDriveMaxFlatVel')
    local fitted = type(GetVehicleAcceleration) == 'function' and GetVehicleAcceleration(veh) or live
    if driven then return fitted, liveFlat - bonus, liveFlat, handling(veh, 'fDriveInertia'), nil, nil end
    if not set then return fitted, liveFlat, liveFlat + bonus, handling(veh, 'fDriveInertia'), nil, nil end
    local turboPart = yes(IsToggleModOn(veh, TURBO_SLOT)) and TURBO_PART or 0.0
    local upgrades = live > 0 and (fitted - turboPart) / live or 1.0
    return set.fInitialDriveForce * upgrades + turboPart, set.fInitialDriveMaxFlatVel,
        set.fInitialDriveMaxFlatVel + bonus, set.fDriveInertia, math.floor(set.nInitialDriveGears + 0.5), set
end

--- What the road run reads of the car (shared/dyno.lua), as its driver has it: drag, grip, how its grip goes at low
--- speed, which wheels drive and how quickly it changes up. The grip setup, the shift time and an engine swap's gearbox
--- are handling layers on the car a player drives; for a car nobody sits in they are worked out here, as engineOf does.
---@param set table|nil  engineOf's
---@return number drag, number grip, number lowLoss, number bias, number clutchUp
local function roadOf(veh, set)
    local grip, clutchUp = handling(veh, 'fTractionCurveMax'), handling(veh, 'fClutchChangeRateScaleUpShift')
    if AutosDrivenCar() ~= veh then
        local setup = Whip.core:GetVehicleData({ entity = veh }, TUNING_SETUP_KEY)   -- a local first: nil arrives as no value
        grip = grip * (TuningSetupScale(TuningCleanSetup(setup)).fTractionCurveMax or 1.0)
        clutchUp = (set and set.fClutchChangeRateScaleUpShift or clutchUp) / PowerShiftTime(veh)
    end
    return handling(veh, 'fInitialDragCoeff'), grip, handling(veh, 'fLowSpeedTractionLossMult'),
        handling(veh, 'fDriveBiasFront'), clutchUp
end

--- The car as the model wants it (shared/dyno.lua), read from the game, as its driver has it (engineOf).
---   idle, limiter   the engine's rev range, whip's rev dial's for it
---   force, flatVel, gearFlatVel, inertia   engineOf's
---   nitrous   the torque a bottle gives while it is open (the Nitrous settings'), whether or not the car has one
---   ratios    its gears (an engine swap's count's, from the game's own table, on a car nobody sits in); the pull is
---             run in the last, `gear`, whose ratio is `ratio`
---   drag, grip, lowLoss, bias, clutchUp   roadOf's, for the road run
---@param veh number
---@return table|false car, string|nil why
function DynoRig.read(veh)
    local class = GetVehicleClass(veh)
    if not PowerClasses[class] then return false, 'The dyno takes cars and motorbikes' end

    local mass = handling(veh, 'fMass')
    if not (type(mass) == 'number' and mass > 0) then return false, 'This vehicle has no engine to measure' end
    local force, flatVel, gearFlatVel, inertia, gears, set = engineOf(veh, mass)
    if not (type(force) == 'number' and force > 0 and flatVel > 0) then
        return false, 'This vehicle has no engine to measure'
    end
    local drag, grip, lowLoss, bias, clutchUp = roadOf(veh, set)

    local turbo = Whip.core:GetVehicleData({ entity = veh }, TUNING_TURBO_KEY)   -- a local first: nil arrives as no value
    -- the swap's gearbox, for a car nobody sits in, from the game's ratios for its gear count (Dyno.gearRatios)
    local ratios = gears and Dyno.gearRatios(gears) or gearRatios(veh)
    local idle, limiter = revRange(veh)
    return {
        force = force, mass = mass, flatVel = flatVel, gearFlatVel = gearFlatVel, inertia = inertia,
        idle = idle, limiter = limiter,
        turbo = TuningTurboStage(turbo), nitrous = PowerNitrous.torque,
        ratios = ratios, gear = #ratios, ratio = ratios[#ratios],
        rollerKg = rollerKg(class),
        drag = drag, grip = grip, lowLoss = lowLoss, bias = bias, clutchUp = clutchUp,
    }
end

-- ============================================
-- A run on the car
-- ============================================

--- The runs this game runs, by car: one to a car and one to a dyno, any number at once (the driver's own, and empty
--- cars started from dynos' buttons). A run:
---   veh, car, opts           the car, as the model has it (DynoRig.read), the start's options
---   empty                    nobody at the wheel: started from the dyno, run by this game
---   cutAsked, cutDone        stopped as a pull's end (DynoRig.cut), and the coast begun for it
---   sim, run                 the model being stepped, and its readings so far
---   claim, key               the shop's dyno held on the server (nil on a /whiplashdyno bed), the bed's key
---   seat, look               where it sits on its bed (DynoBay.seatFor) and how the bed shows it (DynoLive.own)
---   driven, spin, tyreRedline   its driven wheels ({ index, radius }), which way they turn, their m/s on the limiter
---   own, inGear              its gearbox as it was ({ high, first }, put back at the end), the gear it is held in
---   hold, held, settleUntil  where it hangs (DynoRig.place), how far it has drifted, and when it is down on the drums
---   fightSince, fights, lostAt   when it was last put back outright and how often since, when control was lost
---   startedAt, going, n2o    the run's clock, whether it has started, the bottle as last told the server
---   wobble, shake, calmFrom, shaking   the server's wobble for a car not tied down (DynoLive.wobbleOf), the hold it
---                            shakes the car to, the step it was stopped at, and whether the driver's camera shakes
---   crashAsked, flung, carBack   told the car comes off the rollers, thrown off them, its own gearbox given back
---   asked                    the first driven wheel's turning last frame, for /whiplashdyno run debug
local rigs = {}
--- Starts waiting on the server, by car and by dyno: no second start on either meanwhile.
local startingCar, startingBed = {}, {}

--- The run on the dyno `key` this game runs, or nil.
---@param key string
---@return table|nil
local function onBed(key)
    for _, r in pairs(rigs) do
        if r.key == key then return r end
    end
    return nil
end

--- Is this game running, or starting, a run on the dyno `key`?
---@param key string
---@return boolean
function DynoRig.on(key)
    return startingBed[key] == true or onBed(key) ~= nil
end

--- Is the car this player drives on a run (theirs, at its wheel)?
---@return boolean
function DynoRig.driving()
    local veh = AutosDrivenCar()
    return veh ~= nil and rigs[veh] ~= nil
end

--- The car's nose up, in degrees.
---@param veh number
---@return number
function DynoRig.pitchOf(veh)
    return math.deg(math.asin(math.max(-1.0, math.min(1.0, GetEntityForwardVector(veh).z))))
end

--- A run's driven wheels turned with the roller, at `roll` of its speed on the limiter.
local function turnWheels(r, roll)
    local speed = r.spin * roll * r.tyreRedline
    local asked = r.asked
    for n, w in ipairs(r.driven) do
        local wrote = DynoWheels.spin(r.veh, w.index, speed / w.radius)
        if n == 1 then asked.index, asked.trueW, asked.drawnW = w.index, speed / w.radius, wrote or 0.0 end
    end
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

--- A hold's tilt and heading changed, and its axes with them; `roll` (degrees, the right side down) leans it.
---@param hold table
---@param pitch number  degrees, the nose up
---@param heading number
---@param roll number|nil
function DynoRig.aim(hold, pitch, heading, roll)
    hold.pitch, hold.heading, hold.roll = pitch, heading, roll or 0.0
    local p, h = math.rad(pitch), math.rad(heading)
    local cp, sp, ch, sh = math.cos(p), math.sin(p), math.cos(h), math.sin(h)
    local rx, ry, rz = ch, sh, 0.0
    local ux, uy, uz = sh * sp, -ch * sp, cp      -- right crossed with forward
    if roll and roll ~= 0.0 then
        -- turned about forward: right goes down, up goes right
        local c, s = math.cos(math.rad(roll)), math.sin(math.rad(roll))
        rx, ry, rz, ux, uy, uz = rx * c - ux * s, ry * c - uy * s, rz * c - uz * s, ux * c + rx * s, uy * c + ry * s, uz * c + rz * s
    end
    -- the hold's own lists, written over: a hold aimed every frame makes no new ones
    local r, f, u = hold.r or {}, hold.f or {}, hold.u or {}
    r[1], r[2], r[3] = rx, ry, rz
    f[1], f[2], f[3] = -sh * cp, ch * cp, sp
    u[1], u[2], u[3] = ux, uy, uz
    hold.r, hold.f, hold.u = r, f, u
end

local function cross(ax, ay, az, b)
    return ay * b[3] - az * b[2], az * b[1] - ax * b[3], ax * b[2] - ay * b[1]
end

local function dot(a, b) return a.x * b[1] + a.y * b[2] + a.z * b[3] end

--- The car steered back to its hold, a frame's worth. Drifted past SNAP_M or SNAP_DEG, it is put back outright,
--- and its wheels stand still for that frame. Past MOVED_M or MOVED_DEG it is left alone: something took it away.
---@param veh number
---@param hold table  DynoRig.place's
---@return number metres, number degrees, 'held'|'snapped'|'moved' how  how far it was from its hold, and what was done
function DynoRig.pin(veh, hold)
    local p = GetEntityCoords(veh)
    local f = GetEntityForwardVector(veh)
    local u = GetOffsetFromEntityInWorldCoords(veh, 0.0, 0.0, 1.0) - p
    local r = vector3(f.y * u.z - f.z * u.y, f.z * u.x - f.x * u.z, f.x * u.y - f.y * u.x)   -- forward crossed with up
    local dx, dy, dz = hold.x - p.x, hold.y - p.y, hold.z - p.z
    local metres = math.sqrt(dx * dx + dy * dy + dz * dz)
    -- the angle between its axes and the hold's, from the trace of the turn between them: right up to upside down
    local cosine = (dot(r, hold.r) + dot(f, hold.f) + dot(u, hold.u) - 1.0) * 0.5
    local degrees = math.deg(math.acos(math.max(-1.0, math.min(1.0, cosine))))
    if metres > MOVED_M or degrees > MOVED_DEG then return metres, degrees, 'moved' end
    if metres > SNAP_M or degrees > SNAP_DEG then
        SetEntityCoordsNoOffset(veh, hold.x, hold.y, hold.z, false, false, false)
        SetEntityRotation(veh, hold.pitch + 0.0, 0.0, hold.heading + 0.0, 2, true)
        SetEntityVelocity(veh, 0.0, 0.0, 0.0)
        SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
        return metres, degrees, 'snapped'
    end
    -- the turn that brings its axes onto the hold's: half the sum of each axis crossed with the one it should be
    local x1, y1, z1 = cross(r.x, r.y, r.z, hold.r)
    local x2, y2, z2 = cross(f.x, f.y, f.z, hold.f)
    local x3, y3, z3 = cross(u.x, u.y, u.z, hold.u)
    local ex, ey, ez = (x1 + x2 + x3) * 0.5, (y1 + y2 + y3) * 0.5, (z1 + z2 + z3) * 0.5
    local turn = math.sqrt(ex * ex + ey * ey + ez * ez)
    local kv = metres * HOLD_GAIN > HOLD_TOP and HOLD_TOP / metres or HOLD_GAIN
    local kw = turn * HOLD_GAIN > HOLD_TOP and HOLD_TOP / turn or HOLD_GAIN
    SetEntityVelocity(veh, dx * kv, dy * kv, dz * kv)
    SetEntityAngularVelocity(veh, ex * kw, ey * kw, ez * kw)
    ActivatePhysics(veh)
    return metres, degrees, 'held'
end

-- ============================================
-- The ride height while it hangs
-- ============================================
-- A car with its weight taken away lets its wheels down to the end of their travel: hung with its tyres over the
-- drums, its body would stand as much higher than it does on its wheels. While it hangs its drawn ride height is
-- lowered by as much (TuningRideDrop, client/tuning.lua): each frame while it comes down, RIDE_GAIN of how far its
-- wheels hang below where its weight had them (their bones, against the car) is taken up, and the drums are met by
-- the tyres where they are drawn. A game whose wheels do not follow the ride height runs it up to RIDE_MOST: there it
-- is given back, and the car hangs as before. With its weight back, the drop eases off over RIDE_BACK_MS as its
-- springs take the weight again.

local RIDE_GAIN = 0.35
local RIDE_MOST = 0.3          -- metres: a drop this far is not a car's wheels following it
local RIDE_BACK_MS = 400
local rides = {}               -- [veh] = { rest = { { bone, z } }, drop, gave }, while it hangs
local easing = {}              -- [veh] = the token of the thread easing its drop off
local rideOk = type(SetVehicleSuspensionHeight) == 'function' and type(GetVehicleSuspensionHeight) == 'function'
local rideSaid = false
local stopping = false         -- this resource is stopping (its onResourceStop below)

--- A car's ride kept where its wheels are now, with its weight on them (`wheels`: DynoBay.wheels', read before it
--- hangs). A drop already on it (from another hang, or one still easing off) is where it starts.
---@param veh number
---@param wheels table[]
function DynoRig.rideHold(veh, wheels)
    easing[veh] = nil
    if not rideOk then return end
    local rest = {}
    for i, w in ipairs(wheels or {}) do rest[i] = { bone = w.bone, z = w.z } end
    rides[veh] = { rest = rest, drop = TuningRideDropOf(veh), gave = false }
end

--- How far a car's wheels hang below where its weight had them, on the whole: metres.
local function sagOf(veh, rest)
    local sum = 0.0
    for _, w in ipairs(rest) do
        local p = GetWorldPositionOfEntityBone(veh, w.bone)
        sum = sum + (w.z - GetOffsetFromEntityGivenWorldCoords(veh, p.x, p.y, p.z).z)
    end
    return sum / #rest
end

--- A frame of a hung car's ride while it comes down: its wheels' sag taken up.
---@param veh number
function DynoRig.rideSettle(veh)
    local ride = rides[veh]
    if not ride or ride.gave or #ride.rest == 0 then return end
    local drop = math.max(0.0, ride.drop + RIDE_GAIN * sagOf(veh, ride.rest))
    if drop >= RIDE_MOST then
        ride.gave, drop = true, 0.0
        if not rideSaid then
            rideSaid = true
            print('[whip_autos] the dyno cannot hold a hung car\'s ride height on this game: its wheels do not follow it')
        end
    end
    ride.drop = drop
    TuningRideDrop(veh, drop)
end

--- A frame of a hung car's ride once it is down: put back if GTA reset it.
---@param veh number
function DynoRig.rideKeep(veh)
    if rides[veh] then TuningRideKeep(veh) end
end

--- The car has its weight back: its drop eased off.
---@param veh number
function DynoRig.rideLetGo(veh)
    local ride = rides[veh]
    rides[veh] = nil
    if not ride or not rideOk or not DoesEntityExist(veh) or TuningRideDropOf(veh) == 0.0 then return end
    -- this resource stopping: no thread would run, so the car has its own height back now
    if stopping then return TuningRideDrop(veh, nil) end
    local token = {}
    easing[veh] = token
    local from, at = TuningRideDropOf(veh), GetGameTimer()
    CreateThread(function()
        while easing[veh] == token and DoesEntityExist(veh) do
            local x = math.min(1.0, (GetGameTimer() - at) / RIDE_BACK_MS)
            TuningRideDrop(veh, x < 1.0 and from * (1.0 - x) or nil)
            if x >= 1.0 then break end
            Wait(0)
        end
        if easing[veh] == token then easing[veh] = nil end
    end)
end

--- A car brought down onto its bed's drums, a frame's worth: both axles' tyres to one height, HOVER over the drum
--- tops, its ride lowered as its wheels drop on their springs (DynoRig.rideSettle). Its hold is moved from where the
--- tyres are each frame. The rig's, and a tied car's hold's (client/dyno_tie.lua).
---@param veh number
---@param seat table  DynoBay.seatFor's
---@param hold table  DynoRig.place's
---@return boolean moved  something else took the car away
function DynoRig.settle(veh, seat, hold)
    DynoRig.rideSettle(veh)
    local front, rear = DynoBay.bottoms(veh, seat.wheels)
    local tilt = math.deg(math.atan(front - rear, seat.wheelbase))      -- nose up: the front tyres are the higher
    local wantPitch = math.max(-PITCH_MAX, math.min(PITCH_MAX, DynoRig.pitchOf(veh) - tilt))
    local wantZ = GetEntityCoords(veh).z + seat.top + HOVER - math.min(front, rear)
    hold.z = hold.z + (wantZ - hold.z) * SETTLE_GAIN
    DynoRig.aim(hold, hold.pitch + (wantPitch - hold.pitch) * SETTLE_GAIN, hold.heading)
    local _, _, how = DynoRig.pin(veh, hold)
    return how == 'moved'
end

-- ============================================
-- A wobble, and the car off the rollers
-- ============================================

--- The hold a wobbling run's car is steered to this frame, its own shaken; nil while it is not wobbling. It grows to
--- its most as its window ends, and settles in WOBBLE_FADE_S once the run is stopped.
---@return table|nil
local function shaken(r)
    local w, k = r.wobble, r.run.count
    if not w or k < w.from then return nil end
    local amp = 0.35 + 0.65 * math.min(1.0, (k - w.from) / math.max(1, w.crash - w.from))
    if r.calmFrom then
        amp = amp * (1.0 - math.max(0.0, k - r.calmFrom) * Dyno.STEP / WOBBLE_FADE_S)
        if amp <= 0.0 then return nil end
    end
    local t = (k - w.from) * Dyno.STEP
    local tau = 2.0 * math.pi
    local side = math.sin(t * tau * 2.6) * 0.7 + math.sin(t * tau * 4.3 + 1.7) * 0.3
    local yaw = math.sin(t * tau * 2.1 + 0.6) * 0.7 + math.sin(t * tau * 3.7 + 2.9) * 0.3
    local hop = math.sin(t * tau * 5.2 + 0.3)
    local hold, s = r.hold, r.shake
    if not s then
        s = {}
        r.shake = s
    end
    local d = side * WOBBLE_SIDE * amp
    s.x, s.y, s.z = hold.x + hold.r[1] * d, hold.y + hold.r[2] * d, hold.z + hop * WOBBLE_HOP * amp
    DynoRig.aim(s, hold.pitch, hold.heading + yaw * WOBBLE_YAW * amp, side * WOBBLE_ROLL * amp)
    -- the driver feels it
    if not r.empty then
        if not r.shaking then
            r.shaking = true
            ShakeGameplayCam('ROAD_VIBRATION_SHAKE', amp)
        else
            SetGameplayCamShakeAmplitude(amp * 1.5)
        end
    end
    return s
end

--- The driver's camera still again.
local function stopShaking(r)
    if r.shaking then
        r.shaking = nil
        StopGameplayCamShaking(false)
    end
end

--- A run's car kept at its hold for a frame, and how far it drifted noted for the run's end.
---@return string|nil why  the car was taken away, or something else is holding it
local function keep(r)
    local hold = shaken(r)
    if not hold then
        stopShaking(r)
        hold = r.hold
    end
    local metres, degrees, how = DynoRig.pin(r.veh, hold)
    if how == 'moved' then return MOVED_WHY end
    local held = r.held
    if metres > held.metres then held.metres = metres end
    if degrees > held.degrees then held.degrees = degrees end
    if how == 'snapped' then
        held.snaps = held.snaps + 1
        local now = GetGameTimer()
        if now - r.fightSince > FIGHT_MS then r.fightSince, r.fights = now, 0 end
        r.fights = r.fights + 1
        if r.fights >= FIGHT_SNAPS then return MOVED_WHY end
    end
    return nil
end

--- The rev dial shows `gear` (nil: the game's again). Asked at the run's end too, when whip_core may be the reason it
--- ended: a whip_core that is not there is not asked.
local function showGear(veh, gear)
    if not Whip.isReady() then return end
    pcall(function() Whip.core:SetVehicleDialGear({ entity = veh }, gear) end)
end

--- The car held in `gear`, the way the gearbox computer holds one (client/power/gearbox.lua): GTA is given one gear
--- and that gear the wanted one's ratio. Asking GTA's own box for a gear does not hold: it puts its own back within
--- a few frames, and every change it makes is a gear change to the turbo, which dumps boost for it.
local function holdGear(r, gear)
    local veh = r.veh
    if r.inGear ~= gear or GetVehicleHighGear(veh) ~= 1 then
        SetVehicleHighGear(veh, 1)
        SetVehicleGearRatio(veh, 1, r.car.ratios[gear] + 0.0)
        if r.inGear ~= gear then showGear(veh, gear) end
        r.inGear = gear
    end
    if GetVehicleCurrentGear(veh) ~= 1 then
        SetVehicleNextGear(veh, 1)
        SetVehicleCurrentGear(veh, 1)
    end
end

--- The run's car brought down onto its bed's drums, a frame's worth (DynoRig.settle), over SETTLE_MS.
---@return string|nil why  the car was taken away
local function settle(r)
    -- how this game turns a wheel, found while the car comes down, before the run needs it
    if r.driven[1] then DynoWheels.mode(r.veh, r.driven[1].index) end
    if DynoRig.settle(r.veh, r.seat, r.hold) then return MOVED_WHY end
    return nil
end

--- A run's latest reading, put on its car.
---@return string|nil why  the car was taken away, or something else is holding it
local function frame(r)
    local veh, now = r.veh, r.run.now
    if r.opts.beforeFrame then r.opts.beforeFrame(veh) end     -- the car as the game left it, before it is set
    local why = keep(r)
    if why then return why end
    DynoRig.rideKeep(veh)
    if r.own then holdGear(r, now.gear) end
    SetVehicleCurrentRpm(veh, now.r + 0.0)
    -- the pedal is the driver's: an empty car's engine is revved with no foot on it
    if not r.empty and now.throttle > 0.05 then SetControlNormal(0, ACCELERATE, now.throttle + 0.0) end
    turnWheels(r, now.roll)     -- with the revs up to the coast; in it the roller runs down by itself
    -- (the drums and the screen are every game's: client/dyno_live.lua shows this run on them as on any other)
    return nil
end

--- A dyno given back to the server (server/dyno.lua), its run ended at `step`. Never waits.
---@param place string|nil
---@param step integer|nil
---@param finished boolean|nil  played to its end
local function giveBack(place, step, finished)
    if place then TriggerServerEvent('whip_autos:server:dynoRelease', place, step or 0, finished == true) end
end

--- The car given back its own gearbox, its controls and its driver's gearbox computer: at the run's end, or as it
--- comes off the rollers. Once.
---@param r table  the run
---@param here boolean  the car still exists
local function giveCarBack(r, here)
    if r.carBack then return end
    r.carBack = true
    if here and r.own then
        -- its own gearbox back, in first
        SetVehicleGearRatio(r.veh, 1, r.own.first + 0.0)
        SetVehicleHighGear(r.veh, r.own.high)
    end
    -- once the car has its own gears again: the gearbox computer reads them when it takes a car
    if not r.empty then GearboxPause(false) end
    if not r.empty and r.autoNos then NitrousPause(false) end
    if not r.empty then pcall(function() Whip.core:UnblockControls('dyno') end) end
    if here and r.own then showGear(r.veh, nil) end
end

--- The car comes off the rollers (the server judged its wobble not stopped in time): the bed carries it again, it
--- has its weight back and it is thrown the way the server picked, at the roller's speed, with a spin. The run goes
--- on without it: the rollers' emergency stop, until they stand.
local function fling(r)
    r.flung = true
    stopShaking(r)
    local veh = r.veh
    local here = DoesEntityExist(veh)
    if here then
        for _, w in ipairs(r.driven) do DynoWheels.stop(veh, w.index) end
    end
    giveCarBack(r, here)
    if r.seat then DynoBay.grip(r.seat.bay, true) end
    if not here then return end
    SetVehicleGravity(veh, true)
    DynoRig.rideLetGo(veh)
    if r.empty then SetVehicleKeepEngineOnWhenAbandoned(veh, false) end
    local heading = math.rad((r.seat and r.seat.heading or GetEntityHeading(veh)) + (r.wobble and r.wobble.dir or 0.0))
    local speed = math.max(FLING_LEAST, math.min(FLING_MOST, r.run.now.roll * r.tyreRedline))
    SetEntityVelocity(veh, -math.sin(heading) * speed, math.cos(heading) * speed, FLING_UP)
    SetEntityAngularVelocity(veh, (math.random() - 0.5) * 3.0, (math.random() - 0.5) * 3.0, (math.random() - 0.5) * 6.0)
    if not r.empty then
        ShakeGameplayCam('MEDIUM_EXPLOSION_SHAKE', 0.6)
        pcall(function() Whip.core:Notify('The car came off the dyno', 'error', 6000) end)
    end
end

--- Ends a run: the car comes down and is its driver's again. Every exit comes here; safe to call twice, and it never
--- waits. The car is seen to first and whip_core last, each part on its own: whip_core stopping may be why the run
--- ends.
---@param r table|nil  the run
---@param finished boolean|nil  the run played to its end
---@param why string|nil  why it ended, told to the player; '' or nil tells them nothing
local function release(r, finished, why)
    if not r or rigs[r.veh] ~= r then return end
    rigs[r.veh] = nil
    stopShaking(r)
    local veh = r.veh
    local here = DoesEntityExist(veh)
    -- thrown off the rollers already (fling): the car is let be
    local held = here and not r.flung
    if held then
        -- stopped wheels first: a turning wheel set down on the floor throws the car forward
        for _, w in ipairs(r.driven) do DynoWheels.stop(veh, w.index) end
        SetEntityVelocity(veh, 0.0, 0.0, 0.0)
        SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
    end
    giveCarBack(r, here)
    if r.seat then
        -- the bed carries it again, before it has its weight back
        if not r.flung then DynoBay.grip(r.seat.bay, true) end
        r.seat.bay.inUse = nil
    end
    if held then
        SetVehicleGravity(veh, true)
        DynoRig.rideLetGo(veh)
        -- on a bed it is a finger's width over the drums already, and comes down by itself
        if not r.seat then SetVehicleOnGroundProperly(veh) end
    end
    if held and r.empty then SetVehicleKeepEngineOnWhenAbandoned(veh, false) end
    giveBack(r.claim, r.going and r.run.count or 0, finished == true)

    if why and why ~= '' then pcall(function() Whip.core:Notify(why, 'error', 6000) end) end

    local ok, err = pcall(r.sim.finish)     -- the curve and the peaks, from as much as was pulled
    if not ok then print(('[whip_autos] the dyno\'s run could not be worked out: %s'):format(tostring(err))) end
    if r.key and r.going then pcall(DynoLive.ownEnd, r.key, r.run, ok and finished == true) end
    if r.opts.onEnd then
        ok, err = pcall(r.opts.onEnd, r.run, finished == true, r.held, why)
        if not ok then print(('[whip_autos] the dyno\'s onEnd failed: %s'):format(tostring(err))) end
    end
end

-- ============================================
-- What stops a run
-- ============================================

--- Can this player start a run on this car now? A sentence why not, or nil. `empty`: nobody sits at its wheel and the
--- player started it from the dyno; its engine is started for the run once the server has seen its key.
---@return string|nil why
local function refusal(veh, empty)
    if not rigOk then return 'This game cannot run the dyno' end
    if yes(IsEntityDead(PlayerPedId())) or Whip.core:IsPlayerDead() == true then return 'Not while you are down' end
    if not veh or not DoesEntityExist(veh) then return 'There is no car on the dyno' end
    if rigs[veh] then return 'This car is on a run already' end
    if empty then
        if GetPedInVehicleSeat(veh, -1) ~= 0 then return 'Someone is at the wheel' end
    else
        if Session.isActive() then return 'Close Whiplash first' end
        if AutosDrivenCar() ~= veh then return 'Drive the car onto the dyno' end
        if not yes(GetIsVehicleEngineRunning(veh)) then return 'Start the engine first' end
    end
    if yes(IsEntityDead(veh)) then return 'This vehicle is wrecked' end
    if GetEntitySpeed(veh) > 0.5 then return 'The car must be stopped first' end
    if yes(IsEntityAttached(veh)) then return 'Unhook the vehicle first' end
    if yes(IsVehicleAttachedToTrailer(veh)) then return 'Unhook the trailer first' end
    return nil
end

--- Must the run end, this frame? Asked every frame of it, before the car is touched. A sentence to show, '' for an
--- ending the player chose or already knows of, or nil to go on.
--- Every frame only what must be known before the car is touched; the rest every CHECK_MS. (whip_core stopping stops
--- this resource first, which ends every run: the onResourceStop handler below.)
---@param r table  the run
---@param at integer  the game's time now
---@return string|nil why
local function ending(r, at)
    local veh = r.veh
    -- off the rollers: only the rollers' stop is left, whatever becomes of the car
    if r.flung then return (r.seat and r.seat.bay.gone) and '' or nil end
    if not DoesEntityExist(veh) then return 'The vehicle is gone' end
    if r.seat and r.seat.bay.gone then return 'The dyno was taken away' end
    if at < r.checkAt then return nil end
    r.checkAt = at + CHECK_MS
    if r.empty then
        if GetPedInVehicleSeat(veh, -1) ~= 0 then return 'Someone got in at the wheel' end
    else
        if yes(IsEntityDead(PlayerPedId())) then return '' end     -- a dead driver still sits in the seat
        if AutosDrivenCar() ~= veh then return '' end                -- they got out, or moved seat
    end
    if yes(IsEntityDead(veh)) then return 'The vehicle is wrecked' end
    if not yes(GetIsVehicleEngineRunning(veh)) then return 'The engine stopped' end
    if yes(IsEntityAttached(veh)) or yes(IsVehicleAttachedToTrailer(veh)) then return MOVED_WHY end   -- a tow, a flatbed, a trailer
    if NetworkHasControlOfEntity(veh) then
        r.lostAt = nil
    else
        r.lostAt = r.lostAt or at
        if at - r.lostAt > CONTROL_MS then return 'Lost control of the vehicle' end
    end
    return nil
end

-- ============================================
-- Every run, a frame at a time
-- ============================================

--- One frame of a run. True once it has ended, with whether it played to its end and why it ended (release's).
---@param r table  the run
---@param at integer  the game's time now
---@return boolean over, boolean finished, string|nil why
local function tick(r, at)
    local why = ending(r, at)
    if why then return true, false, why end
    local run, sim = r.run, r.sim
    if r.settleUntil then
        -- still being brought down onto the drums: the run's clock starts when that is done
        why = settle(r)
        if why then return true, false, why end
        if at >= r.settleUntil then
            r.settleUntil, r.startedAt, r.going = nil, at, true
            -- down on the drums: its height on the bed
            if r.look and r.seat then r.look.carZ = r.hold.z - r.seat.bay.at.z end
            -- shown on its bed like any other run, and every game told (the car is the claimed one)
            if r.key then DynoLive.own(r.key, run, r.model, r.look, r.veh) end
            if r.claim then TriggerServerEvent('whip_autos:server:dynoGo', r.claim, r.fig, r.look) end
        end
        return false, false, nil
    end
    -- the server's word on whether this car wobbles (a shop dyno's run on a car not tied down)
    if not r.wobble and r.key and not r.flung then r.wobble = DynoLive.wobbleOf(r.key) end
    -- the car came off the rollers (the server judged it): the emergency stop from the next step, every game told
    -- which step that is, and the car thrown
    if r.crashAsked and not r.flung then
        if sim.crash() and r.claim then TriggerServerEvent('whip_autos:server:dynoCrashed', r.claim, run.crash) end
        fling(r)
    end
    -- stopped (DynoRig.cut): the coast from the next step, and every game told which step that is; a wobble settles
    if r.cutAsked and not r.cutDone and not r.flung then
        r.cutDone = true
        r.calmFrom = run.count
        if sim.cut() and r.claim then TriggerServerEvent('whip_autos:server:dynoCut', r.claim, run.cut) end
    end
    -- the model brought up to now, a step at a time, with the bottle as it is this frame (a driver's)
    local t = (at - r.startedAt) / 1000.0
    local nitrous = not r.flung and not r.empty and not r.autoNos and NitrousBoosting(r.veh) == true
    if nitrous ~= r.n2o then
        -- every other game opens and shuts it at the same step
        r.n2o = nitrous
        if r.claim then TriggerServerEvent('whip_autos:server:dynoNitrous', r.claim, run.count + 1, nitrous) end
    end
    while run.length <= t do
        -- played to its end: the roller has stopped, the engine is back at idle (not when the car came off it, or the
        -- run reached the most a run may take)
        if not sim.step(nitrous) then return true, not r.flung and not run.capped, nil end
    end
    if r.flung then return false, false, nil end
    why = frame(r)
    if why then return true, false, why end
    if r.opts.onFrame then r.opts.onFrame(run, t, r.asked) end
    return false, false, nil
end

local looping = false

--- Every run this game runs, stepped on one thread while there is one.
local function loop()
    if looping then return end
    looping = true
    --- A run ended; one whose ending fails is dropped all the same, so the loop goes on for the others.
    local function finish(r, finished, why)
        local ok, err = pcall(release, r, finished, why)
        if not ok then
            print(('[whip_autos] the dyno\'s run did not end cleanly: %s'):format(tostring(err)))
            if rigs[r.veh] == r then rigs[r.veh] = nil end
        end
    end
    CreateThread(function()
        while next(rigs) do
            local cost = WhipCost.start()   -- /whipcost
            local at = GetGameTimer()
            for _, r in pairs(rigs) do
                local ok, over, finished, why = pcall(tick, r, at)
                if not ok then
                    print(('[whip_autos] the dyno stopped on an error: %s'):format(tostring(over)))
                    finish(r, false, 'The dyno stopped on an error')
                elseif over then
                    finish(r, finished, why)
                end
            end
            WhipCost.stop('dyno: the runs on cars', cost)
            Wait(0)
        end
        looping = false
    end)
end

-- ============================================
-- Starting a run
-- ============================================

--- Everything a run needs before the car is touched: the checks, the car read, its seat on a bed, the bed asked of the
--- server, control of the car, and for an empty car its engine. Waits. Answers { car, seat, claim }, or false and why
--- with nothing left changed: the bed is only set for the car (DynoBay.arrange) once the run starts. `pending.claim`
--- holds a dyno asked of the server meanwhile, so a start that fails on an error gives it back too.
---@async
---@param anywhere boolean  no bed needed (the test bench's)
---@param empty boolean  nobody at the wheel: started from the dyno
---@param pending table
---@return table|false ready, string|nil why
local function prepare(veh, anywhere, empty, pending)
    local refused = refusal(veh, empty)
    if refused then return false, refused end

    -- before the gears are read: the gearbox computer hands the driver's car back to GTA's own box (it drives only
    -- the car this player is in)
    if not empty then GearboxPause(true) end
    local function undo(why)
        if not empty then GearboxPause(false) end
        giveBack(pending.claim)
        pending.claim = nil
        return false, why
    end

    local car, why = DynoRig.read(veh)
    if not car then return undo(why or 'This vehicle cannot be measured') end

    -- The bed here: the car goes on it, or is turned away by it. What this game can tell is asked before the server.
    local seat = nil
    local bed = DynoBay.at(veh)
    if not bed and not anywhere then return undo('Drive onto a dyno first') end
    if bed then
        if bed.inUse or onBed(bed.key) or DynoLive.busy(bed.key) then return undo('This dyno is in use') end
        if startingBed[bed.key] and pending.bed ~= bed.key then return undo('This dyno is being started') end
        startingBed[bed.key], pending.bed = true, bed.key
        local fits, whyNot = DynoBay.seatFor(veh, bed)
        if not fits then return undo(whyNot or 'This vehicle cannot go on the dyno') end
        seat = fits
        if DynoBay.blocked(bed, veh) then return undo('Another vehicle is on this dyno') end
        if bed.place then
            -- one run to each of the shop's dynos: the server keeps who runs which, and sees an empty car's key
            local vehicleId, whyId = Whip.core:ResolveVehicle(veh)
            if not vehicleId then return undo(whyId or 'This vehicle cannot go on the dyno') end
            pending.claim = bed.place
            local got, whyClaim = Whip.core:Callback('whip_autos:dynoClaim', vehicleId, bed.place, empty == true)
            if not got then return undo(whyClaim or 'Someone else is using this dyno') end
            -- the dyno's settings for this run, as the server took them (server/dyno.lua settingsFor)
            pending.settings = type(got) == 'table' and got or nil
        end
    end

    -- the driver's game has the car as a rule; for an empty car, or as a fallback, it is asked for
    if not NetworkHasControlOfEntity(veh) and Whip.core:TakeVehicleControl({ entity = veh }, { attempts = 2, wait = 500 }) ~= true then
        return undo('Could not get control of the vehicle: try again')
    end
    if empty and not yes(GetIsVehicleEngineRunning(veh)) then
        -- its key is in the ignition (the server saw it): started as a driver with that key would
        SetVehicleEngineOn(veh, true, true, false)
        Wait(0)
    end

    -- the world may have moved on while this waited
    refused = refusal(veh, empty)
    if refused then return undo(refused) end
    if empty and not yes(GetIsVehicleEngineRunning(veh)) then return undo('The engine would not start') end
    if seat and (seat.bay.gone or seat.bay.inUse) then return undo('The dyno was taken away') end
    local claim = pending.claim
    pending.claim = nil
    return { car = car, seat = seat, claim = claim, settings = pending.settings }
end

--- Starts a run on the dyno bed a car is at (DynoBay.at), or turns it away: the car this player drives, or with
--- opts.empty a car nobody sits in, started from the dyno by this player (this game runs it, and its engine is
--- started if the server sees its key in the ignition). Its readings come as it goes (run.now, the latest; run.count
--- of them so far); its curve and peaks are there once it has ended. It waits on the server: call this from a thread.
---   opts.empty = true               nobody at the wheel: no pedal (an empty car's engine is revved with no load),
---                                   no nitrous, and the run goes on until it ends, is stopped, or someone gets in
---   opts.anywhere = true            with no bed here, the car hung where it stands (the test bench's)
---   opts.onFrame(run, seconds, asked)  every frame of the run, the car at run.now; asked: the first driven wheel's
---                                   { index, trueW = its run speed, drawnW = as drawn }, rad/s
---   opts.beforeFrame(veh)           every frame of the run, before the car is touched (the test bench reads it)
---   opts.onEnd(run, finished, held, why)  once, however it ends. held: how far the car drifted from where it hung
---                                   once it was down, { metres, degrees, snaps = the frames it was put back
---                                   outright }. why: the sentence the driver was told, '' or nil for none
---   opts.spin = -1                  the wheels turned backwards (the test bench's, to tell which way is forward)
--- The driver can get out at any time: the run ends and the car comes down. DynoRig.cut stops it as a pull's end does.
---@async
---@param veh number
---@param opts table|nil
---@return table|false run, table|string car  the run and the car it is worked out from; or false and why not
function DynoRig.start(veh, opts)
    if not veh then return false, 'There is no car on the dyno' end
    if rigs[veh] or startingCar[veh] then return false, 'This car is on a run already' end
    local empty = type(opts) == 'table' and opts.empty == true
    local pending = {}
    startingCar[veh] = true
    local ok, ready, why = pcall(prepare, veh, type(opts) == 'table' and opts.anywhere == true, empty, pending)
    startingCar[veh] = nil
    if pending.bed then startingBed[pending.bed] = nil end
    if not ok then
        print(('[whip_autos] the dyno could not start: %s'):format(tostring(ready)))
        if not empty then GearboxPause(false) end
        giveBack(pending.claim)
        return false, 'The dyno could not start'
    end
    if not ready then return false, why or 'The dyno could not start' end
    local car, seat, settings = ready.car, ready.seat, ready.settings
    -- the run worked out from the figures every other game gets, built the way they build it, so all agree
    local fig = Dyno.figures(car)
    local model = Dyno.carOf(fig)
    local sim = Dyno.begin(model, settings)
    local run = sim.run
    if settings and settings.nosRpm > 0 and not (settings.bottle > 0) then
        pcall(function() Whip.core:Notify('No nitrous in this car: the run goes without', 'info', 5000) end)
    end

    local rig = {
        veh = veh, sim = sim, run = run, car = car, fig = fig, model = model, opts = type(opts) == 'table' and opts or {},
        empty = empty, claim = ready.claim, fightSince = 0, fights = 0, n2o = false,
        autoNos = settings ~= nil and settings.nosRpm > 0,     -- the dyno opens the bottle: the driver's key is not asked
        asked = { index = 0, trueW = 0.0, drawnW = 0.0 },
        key = seat and seat.bay.key or nil,
        driven = DynoWheels.driven(veh),
        spin = (type(opts) == 'table' and opts.spin == -1) and -FORWARD or FORWARD,
        -- m/s at the tyre on the limiter in top gear, by the car's own gearing (the top speed bonus included), so the
        -- revs the game reads off the wheels are the revs set
        tyreRedline = car.gearFlatVel * 1.2 / (3.6 * car.ratio),
        -- the car's gearbox as GTA has it, put back when the run ends; nil for a game that cannot hold a gear
        own = gearsOk and { high = GetVehicleHighGear(veh), first = GetVehicleGearRatio(veh, 1) } or nil,
    }
    if rig.own and not (type(rig.own.high) == 'number' and type(rig.own.first) == 'number' and rig.own.first > 0) then rig.own = nil end
    rigs[veh] = rig

    if empty then
        SetVehicleKeepEngineOnWhenAbandoned(veh, true)      -- nobody at the wheel, and its engine runs on
    else
        Whip.core:BlockControls('dyno', { controls = { BRAKE, HANDBRAKE } })
        -- the dyno opens the bottle: the driver's key stands down, so it is not burned twice
        if rig.autoNos then NitrousPause(true) end
    end
    local at = GetEntityCoords(veh)
    -- a tied car's straps stop pulling on it while the rig holds it (client/dyno_tie.lua)
    DynoTie.handOver(veh)
    SetVehicleGravity(veh, false)
    -- moved into place once; from then on it is steered there (DynoRig.pin)
    if seat then
        -- over its seat, as far above the drum tops as it stands above its own tyres now, and DROOP more
        local front, rear = DynoBay.bottoms(veh, seat.wheels)
        local z = seat.top + (at.z - math.min(front, rear)) + DROOP
        SetEntityCoordsNoOffset(veh, seat.x, seat.y, z, false, false, false)
        SetEntityRotation(veh, 0.0, 0.0, seat.heading, 2, true)
        seat.bay.inUse = true
        DynoBay.arrange(seat.bay, seat)     -- its drums and carriage under the car's axles
        DynoBay.grip(seat.bay, false)       -- nothing under the car from here to the end of the run
        DynoRig.rideHold(veh, seat.wheels)  -- its wheels kept where its weight had them (seatFor read them)
        rig.seat, rig.settleUntil = seat, GetGameTimer() + SETTLE_MS
        rig.hold = DynoRig.place(seat.x, seat.y, z, 0.0, seat.heading)
        rig.look = { tyre = rig.tyreRedline, spin = rig.spin, drums = seat.drums, carriage = seat.carriage, turns = seat.turns,
                     along = seat.along,                                     -- carZ is added once it is down (tick)
                     -- the fan stands for the run, or lies flat where the car's nose reaches into its place
                     fan = seat.nose > DynoBed.FAN.standsFrom and DynoBed.FAN.flat or DynoBed.FAN.standing }
    else
        local pitch = DynoRig.pitchOf(veh)
        SetEntityCoordsNoOffset(veh, at.x, at.y, at.z + LIFT, false, false, false)
        rig.hold = DynoRig.place(at.x, at.y, at.z + LIFT, pitch, GetEntityHeading(veh))
    end
    rig.held = { metres = 0.0, degrees = 0.0, snaps = 0 }
    rig.startedAt, rig.checkAt = GetGameTimer(), 0
    loop()
    return run, car
end

--- Stops the run on this car at once, if there is one: the car comes down.
---@param veh number
---@param why string|nil  told to the player
function DynoRig.stop(veh, why)
    release(rigs[veh], false, why)
end

--- Stops every run this game runs, at once.
function DynoRig.stopAll()
    for _, r in pairs(rigs) do release(r, false) end
end

--- The run on the dyno `key` stopped as if its pull ended now: the roller runs down, the engine is revved on the way
--- down as after any pull, and the run ends by itself, its sheet saying it is incomplete. False when this game runs
--- no run there, or it is already coasting.
---@param key string
---@return boolean
function DynoRig.cut(key)
    local r = onBed(key)
    if not r or r.cutAsked then return false end
    r.cutAsked = true
    return true
end

--- The run on the car this player drives, stopped the same way (DynoRig.cut). False when it is on none.
---@return boolean
function DynoRig.cutDriving()
    local veh = AutosDrivenCar()
    local r = veh and rigs[veh]
    if not r or r.cutAsked then return false end
    r.cutAsked = true
    return true
end

--- Someone at the dyno pressed stop (server/dyno.lua): the run this game runs there is cut short.
RegisterNetEvent('whip_autos:client:dynoCut', function(place)
    for _, r in pairs(rigs) do
        if r.claim == place and not r.cutAsked then r.cutAsked = true end
    end
end)

--- The run this game runs there wobbled and was not stopped in time (server/dyno.lua): its car comes off the rollers.
RegisterNetEvent('whip_autos:client:dynoCrash', function(place)
    for _, r in pairs(rigs) do
        if r.claim == place and r.going then r.crashAsked = true end
    end
end)

--- Does this game run a run on this car now? (One still starting is not yet: it holds nothing.)
---@param veh number
---@return boolean
function DynoRig.has(veh)
    return rigs[veh] ~= nil
end

-- This resource or whip_core stopping mid-run: the car is let down. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    stopping = true      -- nothing eases off from here: the ride heights go back at once
    DynoRig.stopAll()
end)

-- The driver died, or this player went back to character select, mid-run: the car comes down. An empty car's run
-- goes on when the player who started it dies; anyone at the dyno can stop it. (whip_core's events on this game.)
AddEventHandler('whip_core:player:died', function()
    for _, r in pairs(rigs) do
        if not r.empty then release(r, false) end
    end
end)
AddEventHandler('whip_core:player:logout', function() DynoRig.stopAll() end)

--- A driver left the game mid-run, and this game has their car now: it may still hang with its weight taken away.
--- Let down. Sent by the server only (server/dyno.lua).
RegisterNetEvent('whip_autos:client:dynoLetDown', function(netId)
    if type(netId) ~= 'number' or not NetworkDoesNetworkIdExist(netId) then return end
    local veh = NetworkGetEntityFromNetworkId(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) or not NetworkHasControlOfEntity(veh) then return end
    if rigs[veh] then return end     -- this game's own run on it
    SetEntityVelocity(veh, 0.0, 0.0, 0.0)
    SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
    SetVehicleGravity(veh, true)
end)
