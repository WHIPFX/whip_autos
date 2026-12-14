-- ============================================
-- whip_autos — the dyno's model, shared by client and server
-- ============================================
-- A car's wheel force spinning a weighted roller through one gear, from the first turn of the roller to its stop.
-- No game calls. A run is stepped (Dyno.begin): the client steps it in time with the car on the rig, so what the
-- driver does with the nitrous counts; Dyno.simulate steps one to its end at once.
--
-- A car is { force, mass, flatVel, gearFlatVel, limiter, idle, turbo, nitrous, ratios, rollerKg, inertia, drag, grip,
-- lowLoss, bias, clutchUp, ecu }, every field but turbo and ecu there: Dyno.figures fills in any a reading left out,
-- and every game's run is of Dyno.carOf's car.
--   force, mass, flatVel   the engine's drive force as fitted, the car's weight (kg), fInitialDriveMaxFlatVel
--   gearFlatVel            the gearing's fInitialDriveMaxFlatVel (whip's top speed bonus on it): the road run's
--   limiter, idle          the engine's rev range in rpm
--   turbo                  its turbo (PowerTurbo.stage: psi, gain, spool), nil for none
--   nitrous                the engine's torque while a nitrous bottle is open: 3 is three times (1: no bottle's)
--   ratios                 its gears' ratios, first to top ({ 3.333, 1.826, 1.222, 0.9 })
--   rollerKg               the roller's weight: heavier takes longer to spin up
--   inertia                fDriveInertia, how quickly the engine revs with no load
--   drag, grip, lowLoss    the road run's: fInitialDragCoeff, fTractionCurveMax, fLowSpeedTractionLossMult
--   bias, clutchUp         the road run's: fDriveBiasFront, and fClutchChangeRateScaleUpShift over whip's shift time
--   ecu                    its ECU's tune (shared/ecu.lua), nil for none: the figures above are the car's without it,
--                          and the run puts it on (Ecu.car, Ecu.torque, Ecu.jet)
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

--- A figure to one decimal, as the dyno's screens are sent them.
---@param v number
---@return number
function Dyno.tenth(v)
    return math.floor(v * 10 + 0.5) / 10
end

--- An engine's rev range in rpm when whip_core cannot say (before GetVehicleRevRange): idle and the limiter.
Dyno.IDLE_RPM, Dyno.LIMITER_RPM = 800, 8000
--- The drive force GTA's own turbo part (mod slot PowerTurbo.GTA_SLOT) adds on top of the engine upgrades, as the dyno
--- measured it (client/dyno.lua reads a car's engine with it).
Dyno.GTA_TURBO_PART = 0.1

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
-- The pull as a screen draws it while it goes (run.trace): the rpm between its readings, and how its torque follows the
-- roller's, so the roller's shake does not fur the line: this share of what is left each step, but a jump past
-- TRACE_JUMP of it (the bottle opening) taken at once
local TRACE_RPM = 10
local TRACE_EASE, TRACE_JUMP = 0.035, 0.05

--- A run's parts, as its `phase` list names them. BUILD is the hold with boost being built (the Build boost setting).
--- ROAD is the road run's part while the car accelerates (The road run, below). CRASH is the emergency stop after a car
--- came off the rollers: the rollers braked hard to a stop. DONE is a run that has ended (never shown).
local SPIN, HOLD, PULL, COAST, DONE, BUILD, ROAD, CRASH = 1, 2, 3, 4, 5, 6, 7, 8
Dyno.SPIN, Dyno.HOLD, Dyno.PULL, Dyno.COAST, Dyno.BUILD, Dyno.ROAD, Dyno.CRASH = SPIN, HOLD, PULL, COAST, BUILD, ROAD, CRASH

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

--- A dyno's settings as the server keeps them and every game reads them: build boost, auto nitrous from an rpm (0:
--- off) and the road run.
---@return table settings  { buildBoost, nosRpm, road }
function Dyno.cleanSettings(s)
    s = type(s) == 'table' and s or {}
    return { buildBoost = s.buildBoost == true, road = s.road == true,
             nosRpm = math.max(0, math.min(Dyno.MOST_NOS_RPM, math.floor(tonumber(s.nosRpm) or 0))) }
end

--- A dyno's settings with nothing set.
Dyno.NO_SETTINGS = Dyno.cleanSettings(nil)

--- What a run started from a dyno (its stand's button, the ECU program's Run pull) is told when someone sits at the
--- car's wheel: by the starting game (client/dyno.lua DynoRig.refusal), and by the server if they got in while it was
--- asked.
Dyno.SEAT_TAKEN = 'Failed to start: Driver Seat Occupied'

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
local function rpmOf(car, r)
    if r >= CRUISE_R then return math.min(1.0, r) * car.limiter end
    local t = (math.max(IDLE_R, r) - IDLE_R) / (CRUISE_R - IDLE_R)
    return car.idle + t * (CRUISE_R * car.limiter - car.idle)
end

-- ============================================
-- The road run: 0-30, 0-60 and 0-100 mph
-- ============================================
-- A car's road acceleration, simulated: what it would do flat out on a straight from rest, not what the roller can
-- measure. Fitted to /whiplashdyno calibrate's runs (tests/cars.lua: 28 cars, stock to swapped, turbo and nitrous),
-- so approximate by design: its 0-30, 0-60 and 0-100 times are within about 13% of theirs (rms; tests/run.lua's model
-- test holds it to 13.5%).
--   in a gear   a = force × g × K × torque(revs) × boost × bottle − ROAD_DRAG × fInitialDragCoeff × v² ÷ mass − ROAD_ROLL
--               K: the gear's ratio × ROAD_GEAR[the gear]
--   launch      the clutch biting over ROAD_BITE (at once from the limiter with build boost), and the tyres' grip
--               capping the push below ROAD_GRIP_TO: g × fTractionCurveMax × ROAD_GRIP[layout] × (1 − ROAD_LOW_LOSS ×
--               fLowSpeedTractionLossMult)
--   a change    at ROAD_UP_FIRST revs out of first, ROAD_UP after: no drive for ROAD_OFF_A + ROAD_OFF_B ÷ the clutch
--               rate (whip's shift time is in that rate), losing ROAD_SHIFT_LOSS more
-- It ends ROAD_PAST after its last mark (100 mph), or once the car gains nothing more (it fails the marks it did not
-- reach), and the roller then runs down as after a pull.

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
local LAST_MARK = Dyno.ROAD_MARKS[#Dyno.ROAD_MARKS]

-- ============================================
-- A run
-- ============================================

--- What every run reads of its car and its dyno's settings, worked out once as it begins: the car with its tune on it
--- (Ecu.car), and the settings' build boost (only with a turbo to build) and auto nitrous.
---@param car table
---@param settings table|nil
---@return table
local function prepare(car, settings)
    car = Ecu.car(car)
    local s = type(settings) == 'table' and settings or {}
    local turbo = car.turbo
    return {
        car = car, tune = car.ecu, ratios = car.ratios, top = #car.ratios, turbo = turbo,
        gain = turbo and turbo.gain or 0.0, spool = turbo and turbo.spool or 1.0,
        shot = math.max(1.0, car.nitrous),                        -- the bottle's torque, as a multiple
        quick = math.max(0.5, math.min(2.0, car.inertia)),        -- how quickly the engine revs, kept sane
        building = s.buildBoost == true and turbo ~= nil, road = s.road == true,
        nosRpm = math.max(0.0, tonumber(s.nosRpm) or 0.0), bottle = math.max(0.0, tonumber(s.bottle) or 0.0),
        jetBurn = Ecu.jet(car.ecu),                               -- auto nitrous empties the bottle this much faster
    }
end

--- The engine's push through a gear of `ratio` at the revs `r` with the turbo at `boost` (0 to 1 of its full boost):
--- `base` for each unit of ratio on GTA's flat part, shaped by the revs (torqueShare), the tune (Ecu.torque) and the
--- turbo. A pull's base is newtons at the roller, the road run's an acceleration.
---@param p table  prepare's
---@return number
local function pushAt(p, base, ratio, r, boost)
    return base * ratio * torqueShare(r) * Ecu.torque(p.tune, r) * (1.0 + p.gain * boost)
end

--- The turbo's boost a step on (0 to 1 of its full boost), as on the road: off the throttle the blow-off valve dumps
--- it; on it, it spools toward the throttle (faster with the revs), and easing off the wastegate trims it.
---@return number
local function boostStep(boost, throttle, r, spool)
    if throttle <= 0.05 then return math.max(0.0, boost - STEP / BLOWOFF_SECONDS) end
    if boost < throttle then
        return math.min(throttle, boost + STEP * throttle * (SPOOL_FLOOR + (1.0 - SPOOL_FLOOR) * r * r) / spool)
    end
    return math.max(throttle, boost - STEP / SETTLE_SECONDS)
end

--- The boost gauge's reading, psi: the boost's share of the turbo's full psi on the throttle, a vacuum off it; 0 with
--- no turbo.
---@return number
local function psiOf(turbo, boost, throttle)
    if not turbo then return 0.0 end
    return throttle > 0.05 and boost * turbo.psi or PowerTurbo.PSI_LOW * (1.0 - boost)
end

--- A run, to be stepped: the power pull, or with `settings.road` the road run in its place. Answers { run, step, cut,
--- crash, finish }:
---   step(nitrous)   one step of the run: `nitrous` is whether the bottle is open for it. False once the run is over.
---   cut()           the run cut short before its next step: straight into the coast, as if the pull (or the road
---                   run's drive) ended there (`run.cut` is then that step's number). False once the coast has begun
---   crash()         the car came off the rollers before its next step: the emergency stop, the rollers braked to a
---                   stop and nothing more measured (`run.crash` is then that step's number). False once it has ended
---   finish()        works out what the run measured (below) from as far as it got, and answers the run
---   run             the readings as it goes. A run is thousands of steps, so only the latest is kept whole:
---     count, length         how many steps so far, and the run so far in seconds
---     now                   the latest step's { phase, r, rpm, throttle, hp, tq, psi, roll, gear, nitrous }, written
---                           over each step: hp at the wheels, tq in lb-ft, roll the roller's speed as a share of its
---                           speed on the limiter in top gear, gear the gear the car is in, nitrous whether the bottle
---                           was open. A road run's has { mph, since = the seconds from the launch } too
---     trace                 the run so far as a screen draws it, a list of each reading and their count: a pull's
---                           { rpm, hp, tq, psi, nitrous } every TRACE_RPM, its torque eased (TRACE_EASE) and its power
---                           following from it; a road run's { t, mph, nitrous } every ROAD_TRACE_S from the launch
---     road                  a road run's marks, each as it is reached: { [30] = seconds, [60] = ..., [100] = ...,
---                           top = the fastest so far, mph }; a mark not reached is nil
---     rpmFrom, rpmTo        the rpm a graph of it spans
---     mode                  'road' for the road run; nil for a pull
---     autoNitrous           the seconds auto nitrous has had the bottle open (what it burns of the real one)
---     driveTo               the seconds at which the engine stopped driving the roller (the coast began), once it has
---     capped                true once it has run MOST_S without ending: it stops there
---   and from finish(), a pull's (a road run has measured all it does as it went):
---     curve                 the pull, a point every CURVE_STEP rpm: { rpm, hp, tq, psi, nitrous }, smoothed as a
---                           dyno's software does
---     peak                  { hp = the curve's point of most power, tq = its point of most torque, psi = the most
---                           boost }; hp and tq are nil for a run stopped before its pull
---     seconds               from the foot going down to the limiter
---     nitrousSeconds        how long the bottle was open in the pull
--- `settings` are the dyno's (server/dyno.lua takes them as a run claims its dyno), nil for none:
---   buildBoost   a car with a turbo builds its full boost before it goes (phase BUILD): held in top gear before the
---                pull; on the road run, held on the limiter before the launch
---   nosRpm       the bottle opens by itself from these rpm up (0: off) while the engine drives flat out (the pull, or
---                the road run between changes), while `bottle` lasts
---   bottle       the seconds of nitrous the car's bottle holds
---   road         the road run in place of the pull, timed from the launch
---@param car table
---@param settings table|nil
---@return { run: table, step: (fun(nitrous: boolean|nil): boolean), cut: (fun(): boolean), crash: (fun(): boolean), finish: (fun(): table) } sim
function Dyno.begin(car, settings)
    local p = prepare(car, settings)
    car = p.car
    local ratios, top, turbo, spool, shot = p.ratios, p.top, p.turbo, p.spool, p.shot

    local now = { phase = SPIN, r = IDLE_R, rpm = car.idle, throttle = 0.0, hp = 0.0, tq = 0.0, psi = 0.0, roll = 0.0,
                  gear = 1, nitrous = false }
    local run = { count = 0, length = 0.0, now = now, autoNitrous = 0.0, rpmTo = car.limiter }
    local phase, phaseT, t, n, r, boost = SPIN, 0.0, 0.0, 0, IDLE_R, 0.0
    local autoUsed = 0.0
    -- the coast: the roller's speed (a share of its speed on the limiter) and the revs it starts from; the same for
    -- an emergency stop; and the gear the gauge shows through either
    local coastRoll, coastR, crashRoll, crashR, shown = 1.0, 1.0, 0.0, IDLE_R, 1

    --- Auto nitrous: the bottle opened for this step when the engine `drives` flat out, from the settings' rpm up,
    --- while the bottle lasts. Answers whether it opened.
    local function autoNitrous(drives, rpm)
        if not (drives and p.nosRpm > 0.0 and autoUsed < p.bottle and rpm >= p.nosRpm) then return false end
        autoUsed = autoUsed + STEP * p.jetBurn
        run.autoNitrous = autoUsed
        return true
    end

    --- Is the boost built (Build boost): held HOLD_SECONDS at least, until full or BUILD_MOST?
    local function built()
        return phaseT >= HOLD_SECONDS and (boost >= 1.0 or phaseT >= BUILD_MOST)
    end

    --- This step's readings, kept as the latest.
    local function report(rpm, throttle, gear, hp, tq, psi, roll, n2o)
        n = n + 1
        now.phase, now.r, now.rpm, now.throttle, now.gear = phase, r, rpm, throttle, gear
        now.hp, now.tq, now.psi, now.roll, now.nitrous = hp, tq, psi, roll, n2o
    end

    --- Into the coast: the clutch in, the roller running down from `roll`, the revs falling from where they are, and
    --- the gauge showing `gear` through it.
    local function coast(roll, gear)
        phase, phaseT, coastRoll, coastR, shown = COAST, 0.0, roll, r, gear
    end

    -- The run's own part, the pull's or the road run's:
    --   drive(power)   a step of its driving phases (`power`: the bottle's multiple, or 1)
    --   onward()       the phase it goes on to, once the step's time has passed
    --   halt()         the drive stopped here (the coast or the emergency stop next): the roller's speed, as a share,
    --                  and the gear the gauge shows from now
    --   measured()     what finish() works out (the pull's alone)
    -- and for its coast the road run's speed at the roller (`roadTop`, m/s on the limiter in top gear).
    local drive, onward, halt, measured
    local roadTop = nil

    if not p.road then
        -- ============================================ the pull
        local base = car.force * car.mass * GRAVITY            -- N at the tyres for each unit of gear ratio: flat part, no boost
        --- m/s at the roller when the engine is on the limiter in gear `g`
        local function redlineIn(g) return Dyno.tyreTop(car.flatVel, ratios[g]) end
        local redline = redlineIn(top)                         -- in top gear, the pull's
        local drag = LOSS_SHARE * (base * ratios[top])
        local trace = { rpm = {}, hp = {}, tq = {}, psi = {}, nitrous = {}, count = 0 }
        run.trace, run.rpmFrom = trace, math.floor(rpmOf(car, CRUISE_R) / 500) * 500
        local pullFrom, pullTo = 0.0, nil
        -- the spin up: the gear the car is in, the roller's speed (m/s), and a change up under way (seconds into it,
        -- and the revs it began at)
        local gear, speed, shiftT, shiftFrom = 1, 0.0, nil, 0.0

        -- The measured pull, as it goes: its steps counted (and those with the bottle open), and the curve's raw points,
        -- one every CURVE_STEP rpm read between the two steps either side of it (measured() smooths them). `a` is the
        -- pull's step before its last, `b` its last: their rpm, tq, psi and bottle.
        local pulled, open, raw, nextRpm = 0, 0, {}, 0
        local aRpm, aTq, aPsi, aN2o = 0.0, 0.0, 0.0, false
        local bRpm, bTq, bPsi, bN2o = 0.0, 0.0, 0.0, false
        local traced, traceTq = nil, 0.0      -- the rpm of the trace's last reading, and its eased torque

        --- The curve's raw points from `nextRpm` up to `upTo`, read between the pull's steps a (the one before) and b.
        local function rawTo(upTo)
            while nextRpm <= upTo do
                local k = bRpm > aRpm and math.max(0.0, math.min(1.0, (nextRpm - aRpm) / (bRpm - aRpm))) or 0.0
                raw[#raw + 1] = { rpm = nextRpm, tq = aTq + (bTq - aTq) * k, psi = aPsi + (bPsi - aPsi) * k, nitrous = aN2o }
                nextRpm = nextRpm + CURVE_STEP
            end
        end

        --- A step of the pull at `st` seconds: kept for the trace, and when it is in the measured part (up to the step
        --- the limiter came on), for the curve.
        local function pullStep(st, rpm, tq, psi, n2o)
            local off = tq - traceTq
            traceTq = math.abs(off) < traceTq * TRACE_JUMP and traceTq + off * TRACE_EASE or tq
            if not traced or rpm >= traced + TRACE_RPM then
                traced = rpm
                local c = trace.count + 1
                trace.rpm[c], trace.hp[c], trace.tq[c] = rpm, traceTq * rpm / HP_RPM, traceTq
                trace.psi[c], trace.nitrous[c] = psi, n2o
                trace.count = c
            end
            if pullTo and st > pullTo then return end
            pulled = pulled + 1
            if n2o then open = open + 1 end
            if pulled == 1 then
                nextRpm = math.ceil(rpm / CURVE_STEP) * CURVE_STEP
                bRpm, bTq, bPsi, bN2o = rpm, tq, psi, n2o
            end
            aRpm, aTq, aPsi, aN2o = bRpm, bTq, bPsi, bN2o
            bRpm, bTq, bPsi, bN2o = rpm, tq, psi, n2o
            rawTo(math.min(rpm, car.limiter + 0.5))
        end

        drive = function(power)
            local throttle = 0.0
            if phase == SPIN then
                if shiftT then
                    -- a change up: the clutch in, the pedal up, the revs falling to where the next gear has them
                    local x = math.min(1.0, shiftT / SHIFT_SECONDS)
                    local to = math.max(IDLE_R, speed / redlineIn(gear + 1))
                    r = shiftFrom + (to - shiftFrom) * (1.0 - (1.0 - x) * (1.0 - x))
                else
                    -- in gear: the revs are the roller's, but for first gear's clutch slipping away from rest; never
                    -- past the limiter
                    throttle = SPIN_THROTTLE
                    local bite = IDLE_R + (LAUNCH_R - IDLE_R) * math.min(1.0, phaseT / LAUNCH_SECONDS)
                    r = math.min(1.0, math.max(speed / redlineIn(gear), gear == 1 and bite or IDLE_R))
                end
            elseif phase == HOLD then
                throttle = LOSS_SHARE          -- just enough to hold the roller's speed
            else
                throttle = 1.0                 -- the pull, or building boost
            end
            local rpm = rpmOf(car, r)
            if autoNitrous(phase == PULL, rpm) then power = shot end
            if turbo then boost = boostStep(boost, throttle, r, spool) end

            -- The roller's speed, as a share of its speed on the limiter in top gear, and the push on it
            local roll, force, gearNow = r, 0.0, top
            if phase == SPIN then
                roll = speed / redline
                force = pushAt(p, base, ratios[gear], r, boost) * throttle * power
                gearNow = (shiftT and shiftT >= SHIFT_SECONDS * 0.5) and gear + 1 or gear   -- the next gear goes in half way through a change
            else
                force = pushAt(p, base, ratios[top], r, boost) * throttle * power
            end
            local ripple = 1.0 + 0.004 * math.sin(t * 37) + 0.003 * math.sin(t * 91 + 1.3)   -- a roller's reading is never dead still
            local hp = force * ripple * (roll * redline) / WATTS_PER_HP
            local tq, n2o = hp * HP_RPM / rpm, power > 1.0
            local psi = psiOf(turbo, boost, throttle)
            report(rpm, throttle, gearNow, hp, tq, psi, roll, n2o)
            if phase == PULL then pullStep(t, rpm, tq, psi, n2o) end

            if phase == SPIN then
                speed = math.max(0.0, speed + (force - drag) / car.rollerKg * STEP)
                if shiftT then
                    shiftT = shiftT + STEP
                    if shiftT >= SHIFT_SECONDS then gear, shiftT = gear + 1, nil end
                elseif gear < top and r >= math.min(1.0, CRUISE_R * ratios[gear] / ratios[gear + 1]) then
                    -- the next gear picks up at the cruise's revs from here; a gap too wide for that changes up on the
                    -- limiter
                    shiftT, shiftFrom = 0.0, r
                end
            elseif phase ~= BUILD then      -- building boost, the roller is braked: the revs stay
                r = math.max(IDLE_R, math.min(1.0, r + (force - drag) / car.rollerKg / redline * STEP))
            end
        end

        onward = function()
            if phase == SPIN then
                if gear == top and not shiftT and speed / redline >= CRUISE_R then
                    phase, phaseT, r = p.building and BUILD or HOLD, 0.0, speed / redline
                end
            elseif phase == HOLD then
                if phaseT >= HOLD_SECONDS then phase, phaseT, pullFrom = PULL, 0.0, t end
            elseif phase == BUILD then
                if built() then phase, phaseT, pullFrom = PULL, 0.0, t end
            elseif r >= 1.0 then        -- the pull, on the limiter: held there LIMITER_SECONDS, then the coast
                if not pullTo then
                    pullTo, phaseT = t, 0.0
                elseif phaseT >= LIMITER_SECONDS then
                    coast(halt())
                    run.driveTo = t
                end
            end
        end

        halt = function()
            if phase == PULL then pullTo = pullTo or t end
            return phase == SPIN and speed / redline or r, top
        end

        measured = function()
            run.seconds = pulled > 0 and (pullTo or t) - pullFrom or 0.0
            run.nitrousSeconds = open * STEP

            -- Its curve: a point every CURVE_STEP rpm, read off the steps as far as the pull got (the last within half
            -- an rpm past its last step) ...
            if pulled > 0 then rawTo(math.min(car.limiter, bRpm) + 0.5) end
            -- ... then smoothed. Torque is what gets smoothed, and power follows from it. The window is the same width
            -- either side of a point, narrowing toward the curve's ends, so a slope is not bent where the curve starts
            -- and stops.
            local curve = {}
            for i = 1, #raw do
                local half = math.min(SMOOTH, i - 1, #raw - i)
                local tq = 0.0
                for q = i - half, i + half do tq = tq + raw[q].tq end
                tq = tq / (2 * half + 1)
                curve[i] = { rpm = raw[i].rpm, hp = tq * raw[i].rpm / HP_RPM, tq = tq, psi = raw[i].psi,
                             nitrous = raw[i].nitrous }
            end
            run.curve = curve

            local peak = { hp = curve[1], tq = curve[1], psi = 0.0 }
            for _, pt in ipairs(curve) do
                if pt.hp > peak.hp.hp then peak.hp = pt end
                if pt.tq > peak.tq.tq + 0.05 then peak.tq = pt end
                if pt.psi > peak.psi then peak.psi = pt.psi end
            end
            run.peak = peak
        end
    else
        -- ============================================ the road run
        local base = car.force * GRAVITY                       -- m/s² for each unit of gear ratio: flat part, no boost
        --- m/s on the road when the engine is on the limiter in gear `g`
        local function vmaxIn(g) return Dyno.tyreTop(car.gearFlatVel, ratios[g]) end
        local vmaxTop = vmaxIn(top)
        roadTop = vmaxTop
        local bias = car.bias
        local layout = bias <= 0.05 and 'rwd' or (bias >= 0.95 and 'fwd' or 'awd')
        local cap = GRAVITY * car.grip * ROAD_GRIP[layout] * math.max(0.05, 1.0 - ROAD_LOW_LOSS * car.lowLoss)
        local shiftOff = ROAD_OFF_A + ROAD_OFF_B / math.max(0.05, car.clutchUp)
        local dragK = ROAD_DRAG * car.drag / car.mass
        -- a change purges this share of the boost over its time, as whip's turbo does on the road (the middle of its range)
        local purge = turbo and (PowerTurbo.lossMin + PowerTurbo.lossMax) * 0.5 or 0.0
        local trace = { t = {}, mph = {}, nitrous = {}, count = 0 }
        local marks = { top = 0.0 }
        run.trace, run.road, run.mode, run.rpmFrom = trace, marks, 'road', 0
        phase = p.building and BUILD or ROAD
        now.phase, now.mph, now.since = phase, 0.0, 0.0
        -- the car: its speed (m/s), its gear, a change under way (seconds of it left, and the boost it began with), and
        -- the seconds from the launch
        local v, gear, off, offBoost, launchT = 0.0, 1, 0.0, 0.0, 0.0
        local bite = p.building and 0.0 or ROAD_BITE
        local launchR = p.building and 1.0 or ROAD_LAUNCH_R
        local stallT, lastV, tracedAt = 0.0, 0.0, -1.0

        drive = function(power)
            local throttle = 1.0       -- flat out the whole way, through the changes too (the clutch is in for them)
            if phase == BUILD then
                r = 1.0                -- held still on the limiter, the turbo spooling against the brake
            else
                -- the revs: the road's through the gear, or the clutch slipping off the line
                local slip = gear == 1 and launchR * math.max(0.0, 1.0 - launchT / (bite + 0.5)) or 0.0
                r = math.max(IDLE_R, math.min(1.0, math.max(v / vmaxIn(gear), slip)))
            end
            local rpm = rpmOf(car, r)
            local driving = phase == ROAD and off <= 0.0
            if autoNitrous(driving, rpm) then power = shot end
            if turbo then
                if off > 0.0 then
                    boost = math.max(offBoost * (1.0 - purge), boost - offBoost * purge / shiftOff * STEP)
                else
                    boost = boostStep(boost, throttle, r, spool)
                end
            end

            -- the push: none through a change, and none on the limiter
            local push = 0.0
            if driving and not (gear == top and v >= vmaxIn(gear)) then
                push = pushAt(p, base, ratios[gear] * ROAD_GEAR[math.min(gear, #ROAD_GEAR)], r, boost) * power
                if gear == 1 and bite > 0.0 then push = push * math.min(1.0, launchT / bite) end
                if v < ROAD_GRIP_TO then push = math.min(push, cap) end
            end
            local hp = push * car.mass * v / WATTS_PER_HP
            local tq, n2o = hp * HP_RPM / rpm, power > 1.0
            report(rpm, throttle, gear, hp, tq, psiOf(turbo, boost, throttle), v / vmaxTop, n2o)
            now.mph = v * MPH
            if phase == BUILD then return end

            now.since = phaseT
            if t - tracedAt >= ROAD_TRACE_S - 1e-9 then
                tracedAt = t
                local c = trace.count + 1
                trace.t[c], trace.mph[c], trace.nitrous[c] = phaseT, v * MPH, n2o
                trace.count = c
            end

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
                end
            end
            v = math.max(0.0, v + a * STEP)
            launchT = launchT + STEP
            local mph = v * MPH
            if mph > marks.top then marks.top = mph end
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

        onward = function()
            if phase == BUILD then
                if built() then phase, phaseT = ROAD, 0.0 end
            elseif (marks[LAST_MARK] and phaseT - marks[LAST_MARK] >= ROAD_PAST) or stallT >= ROAD_STALL_S
                or phaseT >= ROAD_MOST_S then
                coast(halt())
                run.driveTo = t
            end
        end

        halt = function()
            return v / vmaxTop, gear
        end
    end

    --- A step of the coast or the emergency stop: the engine drives nothing. Answers the roller's speed, and for the
    --- coast whether it has ended (the engine back at idle and the roller stopped).
    ---@return number roll, boolean ended
    local function stopping(power)
        local throttle, revsDone, roll = 0.0, false, 0.0
        if phase == COAST then
            local revs, pedal = coastRevs(phaseT, p.quick, coastR)
            r, throttle, revsDone = revs or IDLE_R, pedal, revs == nil
            roll = math.max(0.0, coastRoll - COAST_RATE * phaseT)
        else
            roll, r = braking(phaseT, crashRoll, crashR)
        end
        if turbo then boost = boostStep(boost, throttle, r, spool) end
        report(rpmOf(car, r), throttle, shown, 0.0, 0.0, psiOf(turbo, boost, throttle), roll, power > 1.0)
        if roadTop then now.mph = roll * roadTop * MPH end
        return roll, revsDone and roll <= 0.0
    end

    local function step(nitrous)
        if phase == DONE or t >= MOST_S then return false end
        local power = nitrous and shot or 1.0      -- the bottle multiplies whatever the engine is pushing with
        local stops = phase == COAST or phase == CRASH
        local roll, ended = 0.0, false
        if stops then roll, ended = stopping(power) else drive(power) end
        t, phaseT = t + STEP, phaseT + STEP
        if not stops then
            onward()
        elseif phase == COAST then
            if ended then phase = DONE end
        elseif phaseT >= BRAKE_REVS_S and roll <= 0.0 then
            phase = DONE      -- the rollers stopped
        end
        run.count, run.length = n, t
        if phase ~= DONE and t >= MOST_S then run.capped = true end
        return phase ~= DONE and t < MOST_S
    end

    --- The run cut short, as if its drive had ended here: the clutch goes in and the coast starts, the roller running
    --- down from its speed and the engine revved on the way down as after any pull. It still runs to its end. Only
    --- before the coast; the run then says `cut`, the step it was cut before.
    ---@return boolean cut
    local function cut()
        if phase == COAST or phase == CRASH or phase == DONE then return false end
        coast(halt())
        run.cut = n + 1
        return true
    end

    --- The car came off the rollers before the next step: the emergency stop (CRASH), the rollers braked hard to a
    --- stop and nothing more measured. The run then says `crash`, the step it began before. False once it has ended.
    ---@return boolean crashed
    local function crash()
        if phase == DONE or phase == CRASH then return false end
        if phase == COAST then
            crashRoll = math.max(0.0, coastRoll - COAST_RATE * phaseT)
        else
            crashRoll, shown = halt()
        end
        crashR = r
        phase, phaseT = CRASH, 0.0
        run.crash = n + 1
        return true
    end

    local function finish()
        if measured then measured() end
        return run
    end

    return { run = run, step = step, cut = cut, crash = crash, finish = finish }
end

--- A whole run at once, the bottle shut, on a dyno with `settings` (Dyno.begin's). Answers the run, as Dyno.begin has
--- it.
---@param car table
---@param settings table|nil
---@return table run
function Dyno.simulate(car, settings)
    local sim = Dyno.begin(car, settings)
    while sim.step(false) do end
    return sim.finish()
end

--- A car's top speed on the road, mph, as the road run has it: flat out in top gear at full boost, where its push meets
--- the drag and the rolling loss, or its limiter in top gear if it gets there first. Worked out, not run: a run's
--- slowing climb near the top ends wherever it stops gaining enough, which a tune can move either way.
---@param car table  the model's car (its tune on it, if it has one)
---@return number mph
function Dyno.topSpeed(car)
    local p = prepare(car, nil)
    car = p.car
    local ratios, top = p.ratios, p.top
    local vmax = Dyno.tyreTop(car.gearFlatVel, ratios[top])
    local base, k = car.force * GRAVITY, ratios[top] * ROAD_GEAR[math.min(top, #ROAD_GEAR)]
    local dragK = ROAD_DRAG * car.drag / car.mass
    local function net(v)
        local r = math.max(IDLE_R, math.min(1.0, v / vmax))
        return pushAt(p, base, k, r, 1.0) - dragK * v * v - ROAD_ROLL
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
-- What a tune adds up to
-- ============================================
-- The ECU program (client/dyno_ecu.lua) lists what a tune changes, and the server caps it (server/ecu.lua), from a
-- model car's summary with the tune and without.

-- The road run a summary takes stops at its last mark, or this long after the launch for a car that never gets there
local SUMMARY_ROAD_S = 30

--- A model car summed up: peak power (hp) and peak torque (lb-ft) on the dyno, 0-60 and 0-100 (seconds on the road
--- run, nil when it never gets there) and top speed (mph, Dyno.topSpeed). `pull`: its pull (Dyno.simulate's), if run
--- already.
---@param car table  the model's car (its tune on it, if it has one)
---@param pull table|nil
---@return table summary  { hp, tq, s60, s100, top }
function Dyno.summary(car, pull)
    pull = pull or Dyno.simulate(car)
    local peak = pull.peak or {}
    local sim = Dyno.begin(car, { road = true })
    local now = sim.run.now
    while not sim.run.driveTo and now.mph < LAST_MARK and now.since < SUMMARY_ROAD_S and sim.step(false) do end
    local road = sim.finish().road
    return { hp = peak.hp and peak.hp.hp or 0.0, tq = peak.tq and peak.tq.tq or 0.0, s60 = road[60], s100 = road[100],
             top = Dyno.topSpeed(car) }
end

--- How far `a` is from `b`, in % of `b` (0 for a `b` of nothing).
---@param a number
---@param b number
---@return number
function Dyno.percent(a, b)
    return b > 0.0 and (a / b - 1.0) * 100.0 or 0.0
end

--- What a tune's summary adds up to against the car's own: each figure's change in % (0-60 and 0-100 quicker is
--- more), added.
---@param own table  Dyno.summary without the tune
---@param tuned table  with it
---@return number points
function Dyno.points(own, tuned)
    local pct = Dyno.percent
    local p = pct(tuned.hp, own.hp) + pct(tuned.tq, own.tq) + pct(tuned.top, own.top)
    for _, k in ipairs({ 's60', 's100' }) do
        if own[k] and tuned[k] then
            p = p + pct(own[k], tuned[k])
        elseif own[k] then
            p = p - 100.0      -- it no longer gets there at all
        end
    end
    return p
end

--- A tune's points on a model car (its own tune taken off): its summary with and without, worked out.
---@param car table
---@param tune table
---@return number points
function Dyno.tunePoints(car, tune)
    return Dyno.points(Dyno.summary(Ecu.withTune(car, nil)), Dyno.summary(Ecu.withTune(car, tune)))
end

-- ============================================
-- A run's figures, as every game gets them
-- ============================================
-- Another game works a run out from its figures (client/dyno_live.lua), so they travel through the server
-- (server/dyno.lua): plain numbers only, checked there one by one, and turned into the model's car one way on every
-- game, the driver's too, so every game works out the same run.

--- A car's figures: plain numbers, as sent. Any field a reading left out is filled in here (the model reads every one).
---@param car table  the model's car, as the driver's game reads it
---@return table figures
function Dyno.figures(car)
    local ratios = {}
    for i, r in ipairs(car.ratios) do ratios[i] = r + 0.0 end
    if #ratios == 0 then ratios[1] = 1.0 end      -- a car whose gears could not be read: one gear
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
        turbo = f.psi > 0 and PowerTurbo.stage(f.psi) or nil, nitrous = f.nitrous, rollerKg = f.rollerKg,
        ratios = ratios, gearFlatVel = f.gearFlatVel, drag = f.drag, grip = f.grip, lowLoss = f.lowLoss, bias = f.bias,
        clutchUp = f.clutchUp, ecu = f.ecu,
    }
end

local within = TuningWithin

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
