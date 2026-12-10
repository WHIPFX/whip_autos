-- ============================================
-- whip_autos — the dyno's model, shared by client and server
-- ============================================
-- A car's wheel force spinning a weighted roller through one gear, from the first turn of the roller to its stop.
-- No game calls. A run is stepped (Dyno.begin): the client steps it in time with the car on the rig, so what the
-- driver does with the nitrous counts; Dyno.simulate steps one to its end at once.
--
-- A car is { force, mass, flatVel, limiter, idle, turbo, nitrous, ratios, rollerKg, inertia, ecu }:
--   force, mass, flatVel   the engine's drive force as fitted, the car's weight (kg), fInitialDriveMaxFlatVel
--   limiter, idle          the engine's rev range in rpm
--   turbo                  its turbo stage (PowerTurbo.stage: psi, gain, spool), nil for none
--   nitrous                the engine's torque while a nitrous bottle is open: 3 is three times (1 when left out)
--   ratios                 its gears' ratios, first to top ({ 3.333, 1.826, 1.222, 0.9 }); one gear when left out
--   rollerKg               the roller's weight: heavier takes longer to spin up
--   inertia                fDriveInertia, how quickly the engine revs with no load (1 when left out)
--   ecu                    its ECU's tune (shared/ecu.lua), nil for none: the figures above are the car's without it,
--                          and the run puts it on (Ecu.car, Ecu.torque, Ecu.shiftCost)
--
-- A run is four parts:
--   spin up   from rest: the clutch slipped in first, then up through every gear, each change made where the next
--             gear picks up at the cruise's revs
--   hold      top gear, a little above the least revs it will pull from
--   pull      flat out in top gear to the limiter: the part that is measured
--   coast     the clutch in: the roller runs down to a stop by itself, and the engine's revs fall away from the
--             limiter, revved a few times on the way down, as a dyno's operator does after a pull
-- With the dyno's Road run setting, the road run takes the place of the first three: a launch from rest, flat out up
-- through the gears, timed to 30, 60 and 100 mph (simulated from the car's handling; see The road run below).
--
-- GTA's own revs run 0.2 at idle to 1.0 at the limiter, and its wheel force is flat up to FALL_FROM of them, then
-- falls. How far it falls (FALL_TO) is not measured yet: /whiplashdyno pull (client/dyno_test.lua) measures it.

Dyno = {}

local GRAVITY, WATTS_PER_HP, HP_RPM = 9.81, 745.7, 5252
local IDLE_R = 0.2             -- GTA's revs at idle
Dyno.IDLE_R = IDLE_R
local CRUISE_R = 0.3           -- where the pull starts
local FALL_FROM, FALL_TO = 0.8, 0.6
local STEP = 1 / 120           -- seconds a step
Dyno.STEP = STEP                -- the same on every game: a run's step n is the same moment everywhere
local MOST_S = 240             -- seconds a run takes at the most: one that has not ended by then stops (run.capped)
Dyno.MOST_S = MOST_S

--- GTA's gear ratios for each number of gears, first to top: the game works them out from the count alone
--- (handling.meta has no ratios). Read from the game with /whiplashdyno gears; it makes seven at the most, so a count
--- past that has the seven's (Dyno.gearRatios). The dyno uses it for a car nobody sits in whose engine swap changes
--- its gear count (client/dyno.lua): that car's own gearbox is the stock one on any game but its driver's.
Dyno.GEAR_RATIOS = {
    [1] = { 0.9000 },
    [2] = { 3.3333, 0.9000 },
    [3] = { 3.3333, 1.5667, 0.9000 },
    [4] = { 3.3333, 1.8257, 1.2222, 0.9000 },
    [5] = { 3.3333, 1.9245, 1.3580, 1.0541, 0.9000 },
    [6] = { 3.3333, 1.9488, 1.3925, 1.0945, 0.9463, 0.9000 },
    [7] = { 3.3333, 1.9342, 1.3717, 1.0701, 0.9183, 0.8668, 0.9000 },     -- the game's own: its sixth is taller than its top
}

--- The game's gear ratios for a gear count (Dyno.GEAR_RATIOS): a count past the most it makes has that many's, and
--- one under a gear has none.
---@param count integer
---@return number[]|nil ratios
function Dyno.gearRatios(count)
    if type(count) ~= 'number' or count < 1 then return nil end
    return Dyno.GEAR_RATIOS[math.min(math.floor(count), #Dyno.GEAR_RATIOS)]
end

--- GTA's top gear: the last of every count (Dyno.GEAR_RATIOS).
local TOP_RATIO = 0.9
local MPH = 2.236936
Dyno.MPH = MPH                  -- miles an hour in a metre a second
--- An engine's rev range in rpm when whip_core cannot say (before GetVehicleRevRange): idle and the limiter.
Dyno.IDLE_RPM, Dyno.LIMITER_RPM = 800, 8000

--- How fast the tyre turns, m/s at its tread, with the engine on the limiter in a gear of `ratio`, for its
--- fInitialDriveMaxFlatVel (km/h): GTA's top speed is that × 1.2 in its top gear of 0.9 (measured).
---@param flatVel number
---@param ratio number
---@return number
function Dyno.tyreTop(flatVel, ratio)
    return flatVel * 1.2 / (3.6 * ratio)
end

--- An engine's power at its peak as the dyno reads it, hp at the wheels: its drive force (as fitted) × the car's
--- weight × g, through the top gear, at FALL_FROM of its top-gear speed on the limiter, where GTA's flat push starts
--- to fall. The engine list reads engines this way (server/engines.lua).
---@param force number  fInitialDriveForce, as fitted
---@param mass number  kg
---@param flatVel number  fInitialDriveMaxFlatVel, km/h
---@return number hp
function Dyno.peakHp(force, mass, flatVel)
    return force * mass * GRAVITY * TOP_RATIO * FALL_FROM * Dyno.tyreTop(flatVel, TOP_RATIO) / WATTS_PER_HP
end

--- An engine's torque at its power's peak, lb-ft, for a limiter of `limiter` rpm: its push is flat up to FALL_FROM of
--- the revs, so its power there over those rpm. The engine list reads engines this way (client/tuning.lua).
---@param hp number
---@param limiter number  rpm
---@return number lbft
function Dyno.peakTorque(hp, limiter)
    return hp * HP_RPM / (FALL_FROM * limiter)
end

-- The spin up: from rest in first, up through every gear to the top one
local SPIN_THROTTLE = 0.7      -- how far the pedal is down for it
local LAUNCH_R = 0.3           -- the revs the clutch is slipped at, pulling the roller away from rest ...
local LAUNCH_SECONDS = 0.4     -- ... and how long the revs take to get there from idle
local SHIFT_SECONDS = 0.35     -- a change up: the clutch in, the revs falling to the next gear's
local HOLD_SECONDS = 1.0       -- at the cruise in top gear, before the foot goes down
local LIMITER_SECONDS = 0.3    -- held on the limiter before lifting
local LOSS_SHARE = 0.04        -- the roller's own drag, as a share of the engine's flat push

-- How boost builds and goes, as on the road (shared/power.lua PowerTurbo)
local SPOOL_FLOOR, BLOWOFF_SECONDS, SETTLE_SECONDS = PowerTurbo.SPOOL_FLOOR, PowerTurbo.BLOWOFF_S, PowerTurbo.SETTLE_S

-- The coast
local COAST_RATE = 0.36        -- the roller's speed lost a second, as a share of its speed on the limiter
--- The engine's revs through the coast, a leg at a time down from the limiter: the revs each leg ends at (GTA's),
--- the seconds it takes, and whether the pedal is down for it (a rev: its seconds are for a drive inertia of 1).
--- The first rev comes while the revs are still falling, not once they have reached idle.
local COAST_LEGS = {
    { to = 0.45, secs = 0.45 },
    { to = 0.70, secs = 0.22, pedal = true }, { to = 0.42, secs = 0.35 },
    { to = 0.78, secs = 0.22, pedal = true }, { to = 0.40, secs = 0.38 },
    { to = 0.65, secs = 0.22, pedal = true }, { to = IDLE_R, secs = 0.70 },
}

local CURVE_STEP = 50          -- rpm between the curve's points
local SMOOTH = 3               -- points averaged either side
-- rpm between the pull's readings as a screen draws it while it goes (run.trace): a pull to a 10,000 rpm limiter is
-- 700 of them, inside the 900 the screen's page keeps (html/dyno/screen.js TRACE_MAX)
local TRACE_RPM = 10

--- A run's parts, as its `phase` list names them. BUILD is the hold with boost being built (the Build boost setting).
--- CRASH is the emergency stop after a car came off the rollers: the rollers braked hard to a stop.
Dyno.SPIN, Dyno.HOLD, Dyno.PULL, Dyno.COAST, Dyno.BUILD, Dyno.CRASH = 1, 2, 3, 4, 6, 8
local SPIN, HOLD, PULL, COAST, DONE, BUILD, CRASH = 1, 2, 3, 4, 5, 6, 8

-- The emergency stop: the roller's speed lost a second (a share of its speed on the limiter), and how long the revs
-- of an engine no longer on it take to fall to idle on the screen
local BRAKE_RATE = 0.8
local BRAKE_REVS_S = 0.6

--- The revs and the roller in the emergency stop, `secs` into it, from the roller's speed `roll` and the revs `r`.
---@return number roll, number r
local function braking(secs, roll, r)
    return math.max(0.0, roll - BRAKE_RATE * secs), r - (r - IDLE_R) * math.min(1.0, secs / BRAKE_REVS_S)
end

-- Build boost: held in top gear at the cruise's revs, flat out, the roller braked so the revs stay, until the turbo
-- is at full boost (and HOLD_SECONDS at least, BUILD_MOST at most), then the pull.
local BUILD_MOST = 20.0
--- The highest auto nitrous rpm a dyno's settings take (0 is off).
Dyno.MOST_NOS_RPM = 12000

--- A dyno's settings with nothing set.
Dyno.NO_SETTINGS = { buildBoost = false, nosRpm = 0, road = false }

--- A dyno's settings as the server keeps them and every game reads them: build boost, auto nitrous from an rpm (0:
--- off) and the road run.
---@return table settings  { buildBoost, nosRpm, road }
function Dyno.cleanSettings(s)
    s = type(s) == 'table' and s or {}
    return { buildBoost = s.buildBoost == true, road = s.road == true,
             nosRpm = math.max(0, math.min(Dyno.MOST_NOS_RPM, math.floor(tonumber(s.nosRpm) or 0))) }
end

local function torqueShare(r)
    if r <= FALL_FROM then return 1.0 end
    return 1.0 - (1.0 - FALL_TO) * (r - FALL_FROM) / (1.0 - FALL_FROM)
end

--- The engine `t` seconds into the coast: its revs and the pedal, or nil once its last leg is done. Every leg moves
--- quickly at first and eases off; a fall the next rev cuts short is still falling when the pedal comes. The coast
--- starts from the revs the engine had (`from`): the limiter at a pull's end, less for a run cut short, whose first
--- leg still falls (to no more than 0.8 of where it was).
---@param t number
---@param quick number  how quickly this engine revs (its drive inertia, kept sane)
---@param from number
---@return number|nil r, number throttle
local function coastRevs(t, quick, from)
    for n, leg in ipairs(COAST_LEGS) do
        local secs = leg.pedal and leg.secs / quick or leg.secs
        local to = n == 1 and math.max(IDLE_R, math.min(leg.to, from * 0.8)) or leg.to
        if t < secs then
            local x = t / secs
            local eased = 1.0 - (1.0 - x) * (1.0 - x)
            if not leg.pedal and n < #COAST_LEGS then eased = 0.55 * x + 0.45 * eased end
            return from + (to - from) * eased, leg.pedal and 1.0 or 0.0
        end
        t, from = t - secs, to
    end
    return nil, 0.0
end

--- Engine rpm at GTA revs `r`. From the cruise up it is a straight share of the limiter, so flat push reads as flat
--- torque; under the cruise it runs down to the engine's own idle.
---@param car table
---@param r number
---@return number
function Dyno.rpmOf(car, r)
    if r >= CRUISE_R then return math.min(1.0, r) * car.limiter end
    local t = (math.max(IDLE_R, r) - IDLE_R) / (CRUISE_R - IDLE_R)
    return car.idle + t * (CRUISE_R * car.limiter - car.idle)
end

-- ============================================
-- The road run: 0-30, 0-60 and 0-100 mph
-- ============================================
-- A car's road acceleration, simulated: what it would do flat out on a straight from rest, not what the roller can
-- measure. Fitted to /whiplashdyno calibrate's runs (28 cars, stock to swapped, turbo and nitrous; within about 12% of
-- their times), so approximate by design.
--   in a gear   a = force × g × K × torque(revs) × boost × bottle − ROAD_DRAG × fInitialDragCoeff × v² ÷ mass − ROAD_ROLL
--               K: the gear's ratio × ROAD_GEAR[the gear]
--   launch      the clutch biting over ROAD_BITE (at once from the limiter with build boost), and the tyres' grip
--               capping the push below ROAD_GRIP_TO: g × fTractionCurveMax × ROAD_GRIP[layout] × (1 − ROAD_LOW_LOSS ×
--               fLowSpeedTractionLossMult)
--   a change    at ROAD_UP_FIRST revs out of first, ROAD_UP after: no drive for ROAD_OFF_A + ROAD_OFF_B ÷ the clutch
--               rate (whip's shift time is in that rate), losing ROAD_SHIFT_LOSS more
-- It ends ROAD_PAST after 100 mph, or once the car gains nothing more (it fails the marks it did not reach), and the
-- roller then runs down as after a pull.

local ROAD_GEAR = { 1.02, 0.96, 0.86, 0.83, 0.81, 0.67 }   -- each gear's push over its ratio; past the list, the last
local ROAD_DRAG, ROAD_ROLL = 0.12, 0.166
local ROAD_GRIP = { rwd = 0.5, fwd = 0.45, awd = 0.8 }
local ROAD_LOW_LOSS, ROAD_GRIP_TO = 0.3, 12.0
local ROAD_BITE = 0.6
local ROAD_UP_FIRST, ROAD_UP = 0.825, 0.965
local ROAD_OFF_A, ROAD_OFF_B, ROAD_SHIFT_LOSS = 0.061, 0.893, 0.6
local ROAD_PAST = 1.0
local ROAD_STALL_S, ROAD_STALL_MS2 = 2.0, 0.1       -- gaining less than this for this long, flat out: no more to gain
local ROAD_MOST_S = 50.0
local ROAD_LAUNCH_R = 0.55       -- the revs a launch from idle slips the clutch at (shown only)
local ROAD_TRACE_S = 0.1         -- seconds between the run's readings as a screen draws it

--- The marks a road run is timed to, in mph.
Dyno.ROAD_MARKS = { 30, 60, 100 }
--- A road run's part while the car accelerates (its phase list's name for it).
Dyno.ROAD = 7
local ROAD = 7

--- The road run, to be stepped: Dyno.begin's answer for `settings.road`. Its run says mode = 'road' and carries the
--- same readings as a pull's (run.now, with mph and `since`, the seconds from the launch), its trace is { t, mph,
--- nitrous } a list each, a reading every ROAD_TRACE_S from the launch, and finish() gives run.road = { [30] = seconds,
--- [60] = ..., [100] = ..., top = mph } (a mark not reached is nil) and run.peak = { psi } in place of a pull's curve
--- and peaks.
local function roadBegin(car, s)
    local ratios = (type(car.ratios) == 'table' and #car.ratios > 0) and car.ratios or { 1.0 }
    local top = #ratios
    local gearFlat = tonumber(car.gearFlatVel) or car.flatVel
    local function vmaxIn(g) return Dyno.tyreTop(gearFlat, ratios[g]) end
    local vmaxTop = vmaxIn(top)
    local turbo = type(car.turbo) == 'table' and car.turbo or nil
    local gain = turbo and turbo.gain or 0.0
    local spool = turbo and turbo.spool or 1.0
    local shot = math.max(1.0, tonumber(car.nitrous) or 1.0)
    local quick = math.max(0.5, math.min(2.0, tonumber(car.inertia) or 1.0))
    local bias = tonumber(car.bias) or 0.0
    local layout = bias <= 0.05 and 'rwd' or (bias >= 0.95 and 'fwd' or 'awd')
    local cap = GRAVITY * (tonumber(car.grip) or 2.0) * ROAD_GRIP[layout]
        * math.max(0.05, 1.0 - ROAD_LOW_LOSS * (tonumber(car.lowLoss) or 1.0))
    local shiftOff = ROAD_OFF_A + ROAD_OFF_B / math.max(0.05, tonumber(car.clutchUp) or 1.0)
    local dragK = ROAD_DRAG * (tonumber(car.drag) or 8.0) / car.mass
    local building = s.buildBoost == true and turbo ~= nil
    local nosRpm = math.max(0.0, tonumber(s.nosRpm) or 0.0)
    local bottle = math.max(0.0, tonumber(s.bottle) or 0.0)
    local untilTop = s.untilTop == true     -- on past 100 mph, to the car's top speed (Ecu.gain)
    -- a change purges this share of the boost over its time, as whip's turbo does on the road (the middle of its range,
    -- times the tune's), and a quick-shifting tune slips the drive for a moment after it
    local tune = car.ecu
    local lossScale, shock = Ecu.shiftCost(tune)
    local purge = turbo and math.min(0.95,
        ((tonumber(PowerTurbo.lossMin) or 0.2) + (tonumber(PowerTurbo.lossMax) or 0.5)) * 0.5 * lossScale) or 0.0
    local shockLeft = 0.0

    local now = { t = 0.0, phase = building and BUILD or ROAD, r = IDLE_R, rpm = car.idle, throttle = 0.0, hp = 0.0,
                  tq = 0.0, psi = 0.0, roll = 0.0, gear = 1, nitrous = false, mph = 0.0, since = 0.0 }
    local trace = { t = {}, mph = {}, nitrous = {}, count = 0 }
    local run = { step = STEP, gears = top, count = 0, length = 0.0, now = now, trace = trace, autoNitrous = 0.0,
                  mode = 'road', rpmFrom = 0, rpmTo = car.limiter }
    local phase, phaseT, t, n = building and BUILD or ROAD, 0.0, 0.0, 0
    local v, gear, off, launchT, r, boost, offBoost = 0.0, 1, 0.0, 0.0, IDLE_R, 0.0, 0.0
    local bite = building and 0.0 or ROAD_BITE
    local launchR = building and 1.0 or ROAD_LAUNCH_R
    local marks, topMph, stallT, lastV, peakPsi = {}, 0.0, 0.0, 0.0, 0.0
    local coastRoll, coastR, autoUsed, tracedAt = 0.0, 1.0, 0.0, -1.0
    local crashRoll, crashR = 0.0, IDLE_R

    local function step(nitrous)
        if phase == DONE or t >= MOST_S then return false end
        local throttle, revsDone, power = 0.0, false, nitrous and shot or 1.0
        local push, roll = 0.0, v / vmaxTop
        if phase == BUILD then
            -- held still on the limiter, flat out, the turbo spooling against the brake
            throttle, r = 1.0, 1.0
        elseif phase == ROAD then
            -- flat out the whole way, through the changes too (the clutch is in for them)
            throttle = 1.0
            -- the revs: the road's through the gear, or the clutch slipping off the line
            local slip = gear == 1 and launchR * math.max(0.0, 1.0 - launchT / (bite + 0.5)) or 0.0
            r = math.max(IDLE_R, math.min(1.0, math.max(v / vmaxIn(gear), slip)))
        elseif phase == COAST then
            local revs, pedal = coastRevs(phaseT, quick, coastR)
            r, throttle, revsDone = revs or IDLE_R, pedal, revs == nil
            roll = math.max(0.0, coastRoll - COAST_RATE * phaseT)
        elseif phase == CRASH then
            roll, r = braking(phaseT, crashRoll, crashR)
        end
        local rpm = Dyno.rpmOf(car, r)
        local driving = phase == ROAD and off <= 0.0

        -- auto nitrous: driving flat out, from its rpm up, while the bottle lasts
        if nosRpm > 0.0 and driving and autoUsed < bottle and rpm >= nosRpm then
            power = shot
            autoUsed = autoUsed + STEP
            run.autoNitrous = autoUsed
        end
        if turbo then
            if phase == ROAD and off > 0.0 then
                boost = math.max(offBoost * (1.0 - purge), boost - offBoost * purge / shiftOff * STEP)
            elseif throttle <= 0.05 then
                boost = math.max(0.0, boost - STEP / BLOWOFF_SECONDS)
            elseif boost < throttle then
                boost = math.min(throttle, boost + STEP * throttle * (SPOOL_FLOOR + (1.0 - SPOOL_FLOOR) * r * r) / spool)
            else
                boost = math.max(throttle, boost - STEP / SETTLE_SECONDS)
            end
        end

        -- the push: none through a change, and none on the limiter
        if driving and not (gear == top and v >= vmaxIn(gear)) then
            local k = ratios[gear] * ROAD_GEAR[math.min(gear, #ROAD_GEAR)]
            push = car.force * GRAVITY * k * torqueShare(r) * Ecu.torque(tune, r) * Ecu.gearPush(tune, gear, top)
                * (1.0 + gain * boost) * power
            if gear == 1 and bite > 0.0 then push = push * math.min(1.0, launchT / bite) end
            if shockLeft > 0.0 then push = push * (1.0 - shock) end
            if v < ROAD_GRIP_TO then push = math.min(push, cap) end
        end
        if shockLeft > 0.0 and off <= 0.0 then shockLeft = shockLeft - STEP end
        local hp = push * car.mass * v / WATTS_PER_HP
        local tq, n2o = hp * HP_RPM / rpm, power > 1.0
        local psi = 0.0
        if turbo then psi = throttle > 0.05 and boost * turbo.psi or PowerTurbo.PSI_LOW * (1.0 - boost) end
        if psi > peakPsi then peakPsi = psi end
        n = n + 1
        now.t, now.phase, now.r, now.rpm, now.throttle, now.gear = t, phase, r, rpm, throttle, gear
        now.hp, now.tq, now.psi, now.roll, now.nitrous = hp, tq, psi, roll, n2o
        now.mph = ((phase == COAST or phase == CRASH) and roll * vmaxTop or v) * MPH
        if phase == ROAD then now.since = phaseT end
        if phase == ROAD and t - tracedAt >= ROAD_TRACE_S - 1e-9 then
            tracedAt = t
            local c = trace.count + 1
            trace.t[c], trace.mph[c], trace.nitrous[c] = phaseT, v * MPH, n2o
            trace.count = c
        end

        if phase == ROAD then
            local loss = dragK * v * v + (v > 0.5 and ROAD_ROLL or 0.0)
            local a
            if off > 0.0 then
                a = -loss - ROAD_SHIFT_LOSS
                off = off - STEP
            else
                a = push - loss
                -- up a gear at the road's revs (not a launch's slipping clutch)
                if gear < top and v / vmaxIn(gear) >= (gear == 1 and ROAD_UP_FIRST or ROAD_UP) then
                    gear, off, offBoost = gear + 1, shiftOff, boost
                    if shock > 0.0 then shockLeft = Ecu.SHOCK_S end
                end
            end
            v = math.max(0.0, v + a * STEP)
            launchT = launchT + STEP
            local mph = v * MPH
            if mph > topMph then topMph = mph end
            for _, m in ipairs(Dyno.ROAD_MARKS) do
                if not marks[m] and mph >= m then marks[m] = phaseT + STEP end
            end
            -- no more to gain: driving, past the launch, and barely gaining (a change is not counted)
            if driving and launchT > 2.0 and (v - lastV) / STEP < ROAD_STALL_MS2 then
                stallT = stallT + STEP
            elseif driving then
                stallT = 0.0
            end
            lastV = v
        end

        t, phaseT = t + STEP, phaseT + STEP
        if phase == BUILD and phaseT >= HOLD_SECONDS and (boost >= 1.0 or phaseT >= BUILD_MOST) then
            phase, phaseT = ROAD, 0.0
        elseif phase == ROAD and ((not untilTop and marks[100] and phaseT - marks[100] >= ROAD_PAST)
            or stallT >= ROAD_STALL_S or phaseT >= ROAD_MOST_S) then
            phase, phaseT, coastRoll, coastR = COAST, 0.0, v / vmaxTop, r
            run.driveTo = t
        elseif phase == COAST and revsDone and coastRoll - COAST_RATE * phaseT <= 0.0 then
            phase = DONE      -- the engine back at idle and the roller stopped
        elseif phase == CRASH and phaseT >= BRAKE_REVS_S and roll <= 0.0 then
            phase = DONE      -- the rollers stopped
        end
        run.count, run.length = n, t
        if phase ~= DONE and t >= MOST_S then run.capped = true end
        return phase ~= DONE and t < MOST_S
    end

    local function cut()
        if phase ~= BUILD and phase ~= ROAD then return false end
        coastRoll, coastR = v / vmaxTop, r
        phase, phaseT = COAST, 0.0
        run.cut = n + 1
        return true
    end

    local function crash()
        if phase == DONE or phase == CRASH then return false end
        crashRoll = phase == COAST and math.max(0.0, coastRoll - COAST_RATE * phaseT) or v / vmaxTop
        crashR = r
        phase, phaseT = CRASH, 0.0
        run.crash = n + 1
        return true
    end

    local function finish()
        run.road = { top = topMph }
        for _, m in ipairs(Dyno.ROAD_MARKS) do run.road[m] = marks[m] end
        run.peak = { psi = peakPsi }
        return run
    end

    return { run = run, step = step, cut = cut, crash = crash, finish = finish }
end

--- A car's top speed on the road, mph, as the road run has it: flat out in top gear at full boost, where its push meets
--- the drag and the rolling loss, or its limiter in top gear if it gets there first. Worked out, not run: a run's
--- slowing climb near the top ends wherever it stops gaining enough, which a tune can move either way.
---@param car table  the model's car (its tune on it, if it has one)
---@return number mph
function Dyno.topSpeed(car)
    car = Ecu.car(car)
    local ratios = (type(car.ratios) == 'table' and #car.ratios > 0) and car.ratios or { 1.0 }
    local top = #ratios
    local vmax = Dyno.tyreTop(tonumber(car.gearFlatVel) or car.flatVel, ratios[top])
    local turbo = type(car.turbo) == 'table' and car.turbo or nil
    local k = ratios[top] * ROAD_GEAR[math.min(top, #ROAD_GEAR)] * Ecu.gearPush(car.ecu, top, top)
    local boosted = 1.0 + (turbo and turbo.gain or 0.0)
    local dragK = ROAD_DRAG * (tonumber(car.drag) or 8.0) / car.mass
    local function net(v)
        local r = math.max(IDLE_R, math.min(1.0, v / vmax))
        return car.force * GRAVITY * k * torqueShare(r) * Ecu.torque(car.ecu, r) * boosted - dragK * v * v - ROAD_ROLL
    end
    if net(vmax) > 0.0 then return vmax * MPH end
    -- the fastest it still gains at: down from the limiter in steps, then narrowed
    local steps = 200
    for i = steps - 1, 1, -1 do
        local v = vmax * i / steps
        if net(v) > 0.0 then
            local lo, hi = v, vmax * (i + 1) / steps
            for _ = 1, 30 do
                local mid = (lo + hi) * 0.5
                if net(mid) > 0.0 then lo = mid else hi = mid end
            end
            return lo * MPH
        end
    end
    return 0.0
end

--- A run, to be stepped. Answers { run, step, cut, crash, finish }:
---   step(nitrous)   one step of the run: `nitrous` is whether the bottle is open for it. False once the run is over.
---   cut()           the run cut short before its next step: straight into the coast, as if the pull ended there
---                   (`run.cut` is then that step's number). False once the coast has begun
---   crash()         the car came off the rollers before its next step: the emergency stop, the rollers braked to a
---                   stop and nothing more measured (`run.crash` is then that step's number). False once it has ended
---   finish()        works out the curve and the peaks from what has been pulled, and answers the run
---   run             the readings as it goes. A run is thousands of steps, so only the latest is kept whole:
---     step, count           seconds a step, and how many steps so far
---     now                   the latest step's { t, phase, r, rpm, throttle, hp, tq, psi, roll, gear, nitrous }, written
---                           over each step: hp at the wheels, tq in lb-ft, roll the roller's speed as a share of its
---                           speed on the limiter in top gear, gear the gear the car is in, nitrous whether the bottle
---                           was open
---     trace                 the pull so far as a screen draws it, a reading every TRACE_RPM: { rpm, hp, tq, psi,
---                           nitrous } a list each, and their count
---     gears                 how many gears the car has: the pull is run in the last
---     length                the run so far in seconds
---     rpmFrom, rpmTo        the rpm a graph of it spans
---   and from finish():
---     curve                 the pull, a point every 50 rpm: { rpm, t, hp, tq, psi, nitrous }, smoothed as a dyno's
---                           software does
---     peak                  { hp = the curve's point of most power, tq = its point of most torque, psi = the most
---                           boost }; hp and tq are nil for a run stopped before its pull
---     pullFrom, pullTo, seconds   when the foot went down and when the limiter came, and the time between
---     nitrousSeconds        how long the bottle was open in the pull
---   and as it goes: autoNitrous, the seconds auto nitrous has had the bottle open (what it burns of the real one), and
---   driveTo, the seconds at which the engine stopped driving the roller (the coast began), once it has
--- `settings` are the dyno's (server/dyno.lua takes them as a run claims its dyno), nil for none:
---   buildBoost   a car with a turbo builds its full boost held in top gear before the pull (phase BUILD); on a road
---                run, held on the limiter before the launch
---   nosRpm       the bottle opens by itself through the pull from these rpm up (0: off), while `bottle` lasts
---   bottle       the seconds of nitrous the car's bottle holds
---   road         the road run in place of the pull: 0-30, 0-60 and 0-100 mph (roadBegin), timed from the launch
---   untilTop     a road run goes on past 100 mph until the car gains no more: its top speed (Ecu.gain)
---@param car table
---@param settings table|nil
---@return { run: table, step: (fun(nitrous: boolean|nil): boolean), cut: (fun(): boolean), crash: (fun(): boolean), finish: (fun(): table) } sim
function Dyno.begin(car, settings)
    car = Ecu.car(car)      -- its ECU's tune on it, if it has one
    if type(settings) == 'table' and settings.road == true then return roadBegin(car, settings) end
    local tune = car.ecu
    local ratios = (type(car.ratios) == 'table' and #car.ratios > 0) and car.ratios or { 1.0 }
    local top = #ratios
    local base = car.force * car.mass * GRAVITY              -- N at the tyres for each unit of gear ratio: flat part, no boost
    --- m/s at the roller when the engine is on the limiter in gear `g`
    local function redlineIn(g) return Dyno.tyreTop(car.flatVel, ratios[g]) end
    local redline = redlineIn(top)                           -- in top gear, the pull's
    local push = base * ratios[top]
    local drag = LOSS_SHARE * push
    local turbo = type(car.turbo) == 'table' and car.turbo or nil
    local gain = turbo and turbo.gain or 0.0
    local spool = turbo and turbo.spool or 1.0
    local shot = math.max(1.0, tonumber(car.nitrous) or 1.0)
    local quick = math.max(0.5, math.min(2.0, tonumber(car.inertia) or 1.0))
    -- the dyno's settings: build boost only with a turbo to build; auto nitrous while the bottle has some
    local s = type(settings) == 'table' and settings or {}
    local building = s.buildBoost == true and turbo ~= nil
    local nosRpm = math.max(0.0, tonumber(s.nosRpm) or 0.0)
    local bottle = math.max(0.0, tonumber(s.bottle) or 0.0)
    local autoUsed = 0.0

    local now = { t = 0.0, phase = SPIN, r = IDLE_R, rpm = car.idle, throttle = 0.0, hp = 0.0, tq = 0.0, psi = 0.0,
                  roll = 0.0, gear = 1, nitrous = false }
    local trace = { rpm = {}, hp = {}, tq = {}, psi = {}, nitrous = {}, count = 0 }
    local run = { step = STEP, gears = top, count = 0, length = 0.0, now = now, trace = trace, autoNitrous = 0.0 }
    run.rpmFrom = math.floor(Dyno.rpmOf(car, CRUISE_R) / 500) * 500
    run.rpmTo = car.limiter
    local r, boost, t, n = IDLE_R, 0.0, 0.0, 0
    local phase, phaseT, pullFrom, pullTo = SPIN, 0.0, 0.0, nil
    -- the spin up: the gear the car is in, the roller's speed (m/s), and a change up under way (seconds into it,
    -- and the revs it began at)
    local gear, speed, shiftT, shiftFrom = 1, 0.0, nil, 0.0
    -- the coast: the roller's speed (a share of its speed on the limiter) and the revs it starts from; the same for
    -- an emergency stop
    local coastRoll, coastR = 1.0, 1.0
    local crashRoll, crashR = 0.0, IDLE_R

    -- The measured pull, as it goes: its steps counted (and those with the bottle open), and the curve's raw points,
    -- one every CURVE_STEP rpm read between the two steps either side of it (finish smooths them). `a` is the pull's
    -- step before its last, `b` its last: their t, rpm, tq, psi and bottle.
    local pulled, open, raw, nextRpm = 0, 0, {}, 0
    local aT, aRpm, aTq, aPsi, aN2o = 0.0, 0.0, 0.0, 0.0, false
    local bT, bRpm, bTq, bPsi, bN2o = 0.0, 0.0, 0.0, 0.0, false
    local traced = nil      -- the rpm of the trace's last reading

    --- The curve's raw points from `nextRpm` up to `upTo`, read between the pull's steps a (the one before) and b.
    local function rawTo(upTo)
        while nextRpm <= upTo do
            local k = bRpm > aRpm and math.max(0.0, math.min(1.0, (nextRpm - aRpm) / (bRpm - aRpm))) or 0.0
            raw[#raw + 1] = { rpm = nextRpm, t = aT + (bT - aT) * k, tq = aTq + (bTq - aTq) * k,
                              psi = aPsi + (bPsi - aPsi) * k, nitrous = aN2o }
            nextRpm = nextRpm + CURVE_STEP
        end
    end

    --- A step of the pull: kept for the trace, and when it is in the measured part (up to the step the limiter
    --- came on), for the curve.
    local function pullStep(st, rpm, hp, tq, psi, n2o)
        if not traced or rpm >= traced + TRACE_RPM then
            traced = rpm
            local c = trace.count + 1
            trace.rpm[c], trace.hp[c], trace.tq[c], trace.psi[c], trace.nitrous[c] = rpm, hp, tq, psi, n2o
            trace.count = c
        end
        if pullTo and st > pullTo then return end
        pulled = pulled + 1
        if n2o then open = open + 1 end
        if pulled == 1 then
            nextRpm = math.ceil(rpm / CURVE_STEP) * CURVE_STEP
            bT, bRpm, bTq, bPsi, bN2o = st, rpm, tq, psi, n2o
        end
        aT, aRpm, aTq, aPsi, aN2o = bT, bRpm, bTq, bPsi, bN2o
        bT, bRpm, bTq, bPsi, bN2o = st, rpm, tq, psi, n2o
        rawTo(math.min(rpm, car.limiter + 0.5))
    end

    local function step(nitrous)
        if phase == DONE or t >= MOST_S then return false end
        local power = nitrous and shot or 1.0      -- the bottle multiplies whatever the engine is pushing with
        local throttle, revsDone = 0.0, false
        if phase == SPIN then
            if shiftT then
                -- a change up: the clutch in, the pedal up, the revs falling to where the next gear has them
                local x = math.min(1.0, shiftT / SHIFT_SECONDS)
                local to = math.max(IDLE_R, speed / redlineIn(gear + 1))
                r = shiftFrom + (to - shiftFrom) * (1.0 - (1.0 - x) * (1.0 - x))
            else
                -- in gear: the revs are the roller's, but for first gear's clutch slipping away from rest
                throttle = SPIN_THROTTLE
                local bite = IDLE_R + (LAUNCH_R - IDLE_R) * math.min(1.0, phaseT / LAUNCH_SECONDS)
                r = math.max(speed / redlineIn(gear), gear == 1 and bite or IDLE_R)
            end
        elseif phase == HOLD then throttle = LOSS_SHARE          -- just enough to hold the roller's speed
        elseif phase == PULL or phase == BUILD then throttle = 1.0
        elseif phase == COAST then
            local revs, pedal = coastRevs(phaseT, quick, coastR)
            r, throttle, revsDone = revs or IDLE_R, pedal, revs == nil
        elseif phase == CRASH then
            local _
            _, r = braking(phaseT, crashRoll, crashR)
        end
        -- auto nitrous: through the pull, from its rpm up, while the bottle lasts
        if nosRpm > 0.0 and phase == PULL and autoUsed < bottle and Dyno.rpmOf(car, r) >= nosRpm then
            power = shot
            autoUsed = autoUsed + STEP
            run.autoNitrous = autoUsed
        end

        if turbo then
            if throttle <= 0.05 then
                boost = math.max(0.0, boost - STEP / BLOWOFF_SECONDS)
            elseif boost < throttle then
                boost = math.min(throttle, boost + STEP * throttle * (SPOOL_FLOOR + (1.0 - SPOOL_FLOOR) * r * r) / spool)
            else
                boost = math.max(throttle, boost - STEP / SETTLE_SECONDS)
            end
        end

        -- The roller's speed, as a share of its speed on the limiter in top gear, and the push on it. In the coast
        -- the clutch is in: the engine drives nothing, and the roller runs down by itself.
        local roll, force, shown = r, 0.0, top
        if phase == SPIN then
            roll = speed / redline
            force = base * ratios[gear] * torqueShare(r) * Ecu.torque(tune, r) * Ecu.gearPush(tune, gear, top)
                * (1.0 + gain * boost) * throttle * power
            shown = (shiftT and shiftT >= SHIFT_SECONDS * 0.5) and gear + 1 or gear   -- the next gear goes in half way through a change
        elseif phase == COAST then
            roll = math.max(0.0, coastRoll - COAST_RATE * phaseT)
        elseif phase == CRASH then
            roll = braking(phaseT, crashRoll, crashR)
        else
            force = push * torqueShare(r) * Ecu.torque(tune, r) * Ecu.gearPush(tune, top, top)
                * (1.0 + gain * boost) * throttle * power
        end
        local ripple = 1.0 + 0.004 * math.sin(t * 37) + 0.003 * math.sin(t * 91 + 1.3)   -- a roller's reading is never dead still
        local rpm = Dyno.rpmOf(car, r)
        local hp = force * ripple * (roll * redline) / WATTS_PER_HP
        local tq, n2o = hp * HP_RPM / rpm, power > 1.0
        local psi = 0.0
        if turbo then psi = throttle > 0.05 and boost * turbo.psi or PowerTurbo.PSI_LOW * (1.0 - boost) end
        n = n + 1
        now.t, now.phase, now.r, now.rpm, now.throttle, now.gear = t, phase, r, rpm, throttle, shown
        now.hp, now.tq, now.psi, now.roll, now.nitrous = hp, tq, psi, roll, n2o
        if phase == PULL then pullStep(t, rpm, hp, tq, psi, n2o) end

        if phase == SPIN then
            speed = math.max(0.0, speed + (force - drag) / car.rollerKg * STEP)
            if shiftT then
                shiftT = shiftT + STEP
                if shiftT >= SHIFT_SECONDS then gear, shiftT = gear + 1, nil end
            elseif gear < top and r >= CRUISE_R * ratios[gear] / ratios[gear + 1] then
                shiftT, shiftFrom = 0.0, r      -- the next gear picks up at the cruise's revs from here
            end
        elseif phase ~= COAST and phase ~= BUILD and phase ~= CRASH then      -- building boost, the roller is braked: the revs stay
            r = math.max(IDLE_R, math.min(1.0, r + (force - drag) / car.rollerKg / redline * STEP))
        end

        t, phaseT = t + STEP, phaseT + STEP
        if phase == SPIN and gear == top and not shiftT and speed / redline >= CRUISE_R then
            phase, phaseT, r = building and BUILD or HOLD, 0.0, speed / redline
        elseif phase == HOLD and phaseT >= HOLD_SECONDS then
            phase, phaseT, pullFrom = PULL, 0.0, t
        elseif phase == BUILD and phaseT >= HOLD_SECONDS and (boost >= 1.0 or phaseT >= BUILD_MOST) then
            phase, phaseT, pullFrom = PULL, 0.0, t
        elseif phase == PULL and r >= 1.0 then
            if not pullTo then
                pullTo, phaseT = t, 0.0
            elseif phaseT >= LIMITER_SECONDS then
                phase, phaseT, coastRoll, coastR = COAST, 0.0, r, r
                run.driveTo = t
            end
        elseif phase == COAST and revsDone and roll <= 0.0 then
            phase = DONE      -- the engine back at idle and the roller stopped
        elseif phase == CRASH and phaseT >= BRAKE_REVS_S and roll <= 0.0 then
            phase = DONE
        end
        run.count, run.length = n, t
        if phase ~= DONE and t >= MOST_S then run.capped = true end
        return phase ~= DONE and t < MOST_S
    end

    --- The run cut short, as if the pull had ended here: the clutch goes in and the coast starts, the roller running
    --- down from its speed and the engine revved on the way down as after any pull. It still runs to its end. Only
    --- before the coast; the run then says `cut`, the step it was cut before.
    ---@return boolean cut
    local function cut()
        if phase ~= SPIN and phase ~= HOLD and phase ~= PULL and phase ~= BUILD then return false end
        coastRoll = phase == SPIN and speed / redline or r
        coastR = r
        if phase == PULL then pullTo = pullTo or t end
        phase, phaseT = COAST, 0.0
        run.cut = n + 1
        return true
    end

    --- The car came off the rollers before the next step: the emergency stop (CRASH), the rollers braked hard to a
    --- stop and nothing more measured. The run then says `crash`, the step it began before. False once it has ended.
    ---@return boolean crashed
    local function crash()
        if phase == DONE or phase == CRASH then return false end
        if phase == SPIN then crashRoll = speed / redline
        elseif phase == COAST then crashRoll = math.max(0.0, coastRoll - COAST_RATE * phaseT)
        else crashRoll = r end
        crashR = r
        if phase == PULL then pullTo = pullTo or t end
        phase, phaseT = CRASH, 0.0
        run.crash = n + 1
        return true
    end

    local function finish()
        local to = pullTo or t
        run.pullFrom, run.pullTo, run.seconds = pullFrom, to, pulled > 0 and to - pullFrom or 0.0
        run.nitrousSeconds = open * STEP

        -- Its curve: a point every CURVE_STEP rpm, read off the steps as far as the pull got (the last within half an
        -- rpm past its last step) ...
        if pulled > 0 then rawTo(math.min(car.limiter, bRpm) + 0.5) end
        -- ... then smoothed. Torque is what gets smoothed, and power follows from it. The window is the same width
        -- either side of a point, narrowing toward the curve's ends, so a slope is not bent where the curve starts and
        -- stops.
        local curve = {}
        for p = 1, #raw do
            local half = math.min(SMOOTH, p - 1, #raw - p)
            local tq = 0.0
            for q = p - half, p + half do tq = tq + raw[q].tq end
            tq = tq / (2 * half + 1)
            curve[p] = { rpm = raw[p].rpm, t = raw[p].t, hp = tq * raw[p].rpm / HP_RPM, tq = tq, psi = raw[p].psi,
                         nitrous = raw[p].nitrous }
        end
        run.curve = curve

        local peak = { hp = curve[1], tq = curve[1], psi = 0.0 }
        for _, p in ipairs(curve) do
            if p.hp > peak.hp.hp then peak.hp = p end
            if p.tq > peak.tq.tq + 0.05 then peak.tq = p end
            if p.psi > peak.psi then peak.psi = p.psi end
        end
        run.peak = peak
        return run
    end

    return { run = run, step = step, cut = cut, crash = crash, finish = finish }
end

--- A whole run at once, the bottle open from its first step to its last (`nitrous`) or shut, on a dyno with
--- `settings` (Dyno.begin's). Answers the run, as Dyno.begin has it.
---@param car table
---@param nitrous boolean|nil
---@param settings table|nil
---@return table run
function Dyno.simulate(car, nitrous, settings)
    local sim = Dyno.begin(car, settings)
    while sim.step(nitrous) do end
    return sim.finish()
end

--- Another game's run worked out from its record, a step at a time, as every game and the server work it out:
--- `rec` = { toggles = { { step, on } } in order, cutStep, crashStep }, read as it grows. Answers { sim, run, to }:
--- to(upTo) steps the run up to step `upTo`, the bottle opened and shut, the run cut short and the car off the rollers
--- at the steps the record says, and answers false once the run has ended. client/dyno_live.lua shows other games'
--- runs this way, and server/dyno.lua bills what auto nitrous burned of the real bottle.
---@param car table
---@param settings table|nil
---@param rec table
---@return { sim: table, run: table, to: fun(upTo: integer): boolean }
function Dyno.follow(car, settings, rec)
    local sim = Dyno.begin(car, settings)
    local run, p, on = sim.run, 1, false
    local function to(upTo)
        local toggles = rec.toggles
        while run.count < upTo do
            local k = run.count + 1
            while toggles[p] and toggles[p].step <= k do
                on = toggles[p].on == true
                p = p + 1
            end
            if rec.cutStep and k >= rec.cutStep and not run.cut then sim.cut() end
            if rec.crashStep and k >= rec.crashStep and not run.crash then sim.crash() end
            if not sim.step(on) then return false end
        end
        return true
    end
    return { sim = sim, run = run, to = to }
end

-- ============================================
-- A run on a car not strapped down
-- ============================================
-- A car run on the dyno without its straps (DynoTie, client/dyno_tie.lua) may start to wobble on the rollers, WOBBLE
-- of the time. From then the dyno's emergency stop has a few seconds to stop the run (a cut), or the car comes off the
-- rollers (a crash). The server picks it as the run starts (server/dyno.lua), and every game is told.

local WOBBLE = 0.5                  -- the chance of a wobble
local WOBBLE_AFTER = 2.0            -- seconds into the run it may start from
local WOBBLE_WINDOW = { 1.0, 3.0 }  -- seconds from the wobble to the car coming off, the least and the most

--- How long the engine drives the roller in a run of `car` on a dyno with `settings`, seconds, the bottle open
--- (`nitrous`) or shut the whole way.
local function driveOf(car, settings, nitrous)
    local sim = Dyno.begin(car, settings)
    while not sim.run.driveTo and sim.step(nitrous) do end
    return sim.run.driveTo or sim.run.length
end

--- A wobble for a run of `car` on a dyno with `settings`, or nil for none: { from, crash = the steps it starts at and
--- the car comes off at, dir = the way it comes off in degrees from the bed's heading }. `random` is math.random's
--- kind: random() a number from 0 to 1. It starts while the engine still drives the roller, the window inside it,
--- however the driver uses the bottle: inside the shortest the drive can be (the bottle open the whole way).
---@param car table
---@param settings table|nil
---@param random fun(): number
---@return table|nil wobble
function Dyno.wobbleFor(car, settings, random)
    if random() >= WOBBLE then return nil end
    local driveTo = math.min(driveOf(car, settings, false), driveOf(car, settings, true))
    local window = WOBBLE_WINDOW[1] + (WOBBLE_WINDOW[2] - WOBBLE_WINDOW[1]) * random()
    local latest = math.max(WOBBLE_AFTER, driveTo - window)
    local from = WOBBLE_AFTER + (latest - WOBBLE_AFTER) * random()
    return { from = math.floor(from / STEP), crash = math.floor((from + window) / STEP), dir = math.floor(random() * 360.0) }
end

--- A wobble from another game, checked: nil for none or one that does not check out.
---@return table|nil wobble
function Dyno.checkWobble(t)
    if type(t) ~= 'table' then return nil end
    local from, crash, dir = math.tointeger(tonumber(t.from) or -1), math.tointeger(tonumber(t.crash) or -1), tonumber(t.dir)
    if not (from and crash and dir) or from < 0 or crash <= from or crash > MOST_S / STEP then return nil end
    return { from = from, crash = crash, dir = dir % 360.0 }
end

-- ============================================
-- A run's figures, as every game gets them
-- ============================================
-- Another game works a run out from its figures (client/dyno_live.lua), so they travel through the server
-- (server/dyno.lua): plain numbers only, checked there one by one, and turned into the model's car one way on every
-- game, the driver's too, so every game works out the same run.

--- A car's figures: plain numbers, as sent.
---@param car table  the model's car, as the driver's game reads it
---@return table figures
function Dyno.figures(car)
    local ratios = {}
    for i, r in ipairs(car.ratios) do ratios[i] = r + 0.0 end
    return {
        force = car.force + 0.0, mass = car.mass + 0.0, flatVel = car.flatVel + 0.0, inertia = (car.inertia or 1.0) + 0.0,
        idle = car.idle + 0.0, limiter = car.limiter + 0.0, psi = (car.turbo and car.turbo.psi or 0) + 0.0,
        nitrous = (car.nitrous or 1.0) + 0.0, rollerKg = car.rollerKg + 0.0, ratios = ratios,
        gearFlatVel = (car.gearFlatVel or car.flatVel) + 0.0, drag = (car.drag or 8.0) + 0.0, grip = (car.grip or 2.0) + 0.0,
        lowLoss = (car.lowLoss or 1.0) + 0.0, bias = (car.bias or 0.0) + 0.0, clutchUp = (car.clutchUp or 1.0) + 0.0,
        ecu = car.ecu ~= nil and Ecu.checkFigure(car.ecu) or nil,
    }
end

--- The model's car from its figures.
---@param f table  Dyno.figures'
---@return table car
function Dyno.carOf(f)
    local ratios = {}
    for i, r in ipairs(f.ratios) do ratios[i] = r end
    return {
        force = f.force, mass = f.mass, flatVel = f.flatVel, inertia = f.inertia, idle = f.idle, limiter = f.limiter,
        turbo = f.psi > 0 and TuningTurboStage({ psi = f.psi }) or nil, nitrous = f.nitrous, rollerKg = f.rollerKg,
        ratios = ratios, gearFlatVel = f.gearFlatVel, drag = f.drag, grip = f.grip, lowLoss = f.lowLoss, bias = f.bias,
        clutchUp = f.clutchUp, ecu = f.ecu,
    }
end

local function within(v, lo, hi)
    v = tonumber(v)
    if not v or v ~= v or v < lo or v > hi then return nil end
    return v + 0.0
end

--- Figures from another game, each checked: refused whole, never clamped, as a clamped figure would work out a
--- different run from the driver's.
---@return table|nil figures
function Dyno.checkFigures(t)
    if type(t) ~= 'table' or type(t.ratios) ~= 'table' then return nil end
    local ratios = {}
    for i = 1, math.min(#t.ratios, 12) do
        ratios[i] = within(t.ratios[i], 0.05, 20)
        if not ratios[i] then return nil end
    end
    local f = {
        force = within(t.force, 0.001, 20), mass = within(t.mass, 1, 200000), flatVel = within(t.flatVel, 1, 2000),
        inertia = within(t.inertia, 0.01, 10), idle = within(t.idle, 100, 5000), limiter = within(t.limiter, 1000, 30000),
        psi = within(t.psi, 0, 200), nitrous = within(t.nitrous, 1, 20), rollerKg = within(t.rollerKg, 20, 20000),
        ratios = ratios, gearFlatVel = within(t.gearFlatVel, 1, 2000), drag = within(t.drag, 0, 500),
        grip = within(t.grip, 0.01, 20), lowLoss = within(t.lowLoss, 0, 20), bias = within(t.bias, 0, 1),
        clutchUp = within(t.clutchUp, 0.01, 100),
    }
    for _, k in ipairs({ 'force', 'mass', 'flatVel', 'inertia', 'idle', 'limiter', 'psi', 'nitrous', 'rollerKg',
                         'gearFlatVel', 'drag', 'grip', 'lowLoss', 'bias', 'clutchUp' }) do
        if not f[k] then return nil end
    end
    if #ratios == 0 or f.limiter <= f.idle then return nil end
    -- the car's ECU tune, if it has one: one that does not check out refuses the whole
    if t.ecu ~= nil then
        f.ecu = Ecu.checkFigure(t.ecu)
        if not f.ecu then return nil end
    end
    return f
end

local MAX_STRAPS = 4

--- How a run looks on its bed, from another game, checked: the tyres' speed on the limiter (m/s), which way they turn,
--- where the drums and the carriage go and which drums turn, where the car sits on the bed (along it, and its height
--- once down), and how far the fan goes up (DynoBed.FAN: standing or flat).
---@return table|nil look
function Dyno.checkLook(t)
    if type(t) ~= 'table' then return nil end
    local look = { tyre = within(t.tyre, 0.1, 500), spin = (tonumber(t.spin) or -1) > 0 and 1 or -1, drums = {},
                   carriage = within(t.carriage, -5, 5), turns = {},
                   along = within(t.along, -3, 3), carZ = within(t.carZ, 0, 3),
                   fan = (tonumber(t.fan) or 0) < -45 and -90.0 or 0.0 }
    if not look.tyre then return nil end
    for i = 1, 2 do
        look.drums[i] = type(t.drums) == 'table' and within(t.drums[i], -5, 5) or nil
        look.turns[i] = type(t.turns) == 'table' and t.turns[i] == true or false
    end
    return look
end

--- A car's tie-down from another game, checked: its straps (DynoBay.straps: an eye's number each, of the bed's eyes,
--- and the car's end in the car's own space), where it sits along its bed and its height there, and the height of
--- the floor the bed stands on there (the server keeps it near its dyno's place). A strap that does not check out is
--- left off; nil when its place does not check out or no strap does.
---@return table|nil tie  { straps, along, carZ, floor }
function Dyno.checkTie(t)
    if type(t) ~= 'table' then return nil end
    local tie = { straps = {}, along = within(t.along, -3, 3), carZ = within(t.carZ, 0, 3), floor = within(t.floor, -500, 3000) }
    local eyes = #DynoBed.STRAP.eyes       -- (shared/dyno_bed.lua loads after this file: asked when called)
    for i = 1, type(t.straps) == 'table' and MAX_STRAPS or 0 do
        local s = t.straps[i]
        if type(s) == 'table' then
            local eye = math.tointeger(tonumber(s.eye) or 0)
            local x, y, z = within(s.x, -2, 2), within(s.y, -4, 4), within(s.z, -1.5, 2.5)
            if eye and eye >= 1 and eye <= eyes and x and y and z then
                tie.straps[#tie.straps + 1] = { eye = eye, x = x, y = y, z = z }
            end
        end
    end
    if not tie.along or not tie.carZ or not tie.floor or #tie.straps == 0 then return nil end
    return tie
end
