-- ============================================
-- whip_autos — the ECU: a car's tune, shared by client and server
-- ============================================
-- An ECU is fitted at Whiplash (the Performance shelf) and tuned on a dyno's screen. Its tune is five sliders. A tune
-- is paid for twice:
--   * In points: each of the figures a player reads (dyno peak power and torque, 0-60, top speed) counts its change in %,
--     better as more, worse as less, and a tune may add up to Config.Ecu.Points at the most (Ecu.points). A gain is
--     bought with a loss somewhere else; the points left over are what the ECU is worth.
--   * In fuel: every notch a slider is to the right of the middle burns Config.Ecu.FuelPerNotch % more (the fuel
--     mixture's lean side burns less), on a server whose fuel is used up (whip_fuel).
-- The server works the points out with the dyno's own model before a tune is written (server/ecu.lua).
--
-- The tune is the car's ECU_KEY data (whip_core VehicleData, written by server/ecu.lua): { v, timing, fuel, boost,
-- final, shift }, each a whole number from -STEPS to STEPS (0: as the car was). Fitted with every slider at 0.
-- Whoever drives the car gets it (client/power/ecu.lua): a handling layer for the gearing and the gear changes, a torque
-- ask by the revs for the timing, the fuel and the shift speed, the turbo's boost and spool, and how fast the car burns
-- fuel (the server's SetVehicleStatUseRate). The dyno works a run out with the same functions (shared/dyno.lua:
-- Ecu.car), so a pull reads the tune as the car drives it.

Ecu = {}

--- The VehicleData key the tune lives under.
ECU_KEY = 'ecu'

--- A slider's steps either side of the middle.
Ecu.STEPS = 10

--- The sliders, in the order the screen shows them. `left` and `right` name each end; a positive value is the right.
--- `turbo`: only on a car with a turbo; `fuel`: only where fuel is used up (whip_fuel).
Ecu.SLIDERS = {
    { key = 'timing', label = 'Ignition timing', left = 'Low-end torque', right = 'Top-end power' },
    { key = 'fuel',   label = 'Fuel mixture',    left = 'Lean: saves fuel', right = 'Rich: more power', fuel = true },
    { key = 'boost',  label = 'Boost target',    left = 'Quick spool',    right = 'More boost', turbo = true },
    { key = 'final',  label = 'Final drive',     left = 'Acceleration',   right = 'Top speed' },
    { key = 'shift',  label = 'Shift speed',     left = 'Smooth',         right = 'Quick' },
}

-- How far each slider goes at its end (x = ±1):
local TIMING_LEVEL = 0.08  -- top end: the flat torque this much lower ...
local TIMING_FALL = 0.1    -- ... and its fall past the top of the revs this much later (GTA's revs: Dyno.FALL_FROM),
                           -- so peak torque drops and peak power rises; low end the other way
local FUEL_TORQUE = 0.06   -- rich: this much more torque everywhere; lean: this much less
local LEAN_SAVE = 0.4      -- lean: this much less fuel burned
local BOOST_PSI = 0.2      -- more boost: this much more full boost (and the torque it gives) ...
local BOOST_SPOOL = 0.6    -- ... and this much longer to spool; the other way, less of both
local FINAL = 0.12         -- top speed: the gearing this much longer (the wheels' push as much less: the engine's power
                           -- is the same, spread over more speed); acceleration: shorter
local SHIFT_RATE = 0.5     -- quick: gear changes this much quicker (smooth: this much slower) ...
local SHIFT_LOSS = 0.6     -- ... each dumping this much more boost (smooth: less) ...
local SHIFT_TORQUE = 0.03  -- ... and quick only: the torque held this much lower, to spare the gearbox

local function finite(n) return type(n) == 'number' and n == n and n ~= math.huge and n ~= -math.huge end

--- A tune, checked: every slider a whole number from -STEPS to STEPS (missing: 0). `can` = { turbo, fuel }: a slider
--- the car cannot use is 0 (no turbo, no fuel used up). Answers the clean tune, or nil and why.
---@param t any
---@param can table|nil  { turbo = boolean, fuel = boolean }; nil keeps every slider
---@return table|nil tune, string|nil why
function Ecu.clean(t, can)
    if type(t) ~= 'table' then return nil, 'A tune is a table' end
    local out = { v = 1 }
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = t[s.key]
        if v == nil then v = 0 end
        if not finite(v) then return nil, ('%s must be a number'):format(s.key) end
        v = math.max(-Ecu.STEPS, math.min(Ecu.STEPS, math.floor(v + 0.5)))
        if can and ((s.turbo and not can.turbo) or (s.fuel and not can.fuel)) then v = 0 end
        out[s.key] = v
    end
    return out
end

--- The tune with every slider at 0: an ECU just fitted.
---@return table
function Ecu.stock()
    local out = { v = 1 }
    for _, s in ipairs(Ecu.SLIDERS) do out[s.key] = 0 end
    return out
end

--- A slider's position from -1 to 1. A tune that is not a table reads as all 0.
local function x(tune, key)
    local v = type(tune) == 'table' and tonumber(tune[key]) or nil
    if not v then return 0.0 end
    return math.max(-1.0, math.min(1.0, v / Ecu.STEPS))
end

--- Is every slider at 0?
function Ecu.isStock(tune)
    for _, s in ipairs(Ecu.SLIDERS) do
        if x(tune, s.key) ~= 0.0 then return false end
    end
    return true
end

--- GTA's push at revs `r` as a share of its flat part, falling from `from` (the shape Dyno.FALL_FROM / FALL_TO
--- measured; Dyno is asked when this is called: shared/dyno.lua loads after this file).
local function shareAt(r, from)
    if r <= from then return 1.0 end
    return 1.0 - (1.0 - Dyno.FALL_TO) * (r - from) / (1.0 - from)
end

--- The engine's torque at GTA's revs `r` (0.2 idle .. 1.0 the limiter), as a share of its own: the timing (the flat
--- torque lower and its fall later, or higher and sooner), the fuel and a quick shift's hold. What the driver's game
--- asks whip_core for (SetVehiclePower) and the dyno multiplies its push by.
---@param tune table|nil
---@param r number
---@return number
function Ecu.torque(tune, r)
    local t, f, q = x(tune, 'timing'), x(tune, 'fuel'), x(tune, 'shift')
    if t == 0.0 and f == 0.0 and q <= 0.0 then return 1.0 end
    local m = (1.0 + FUEL_TORQUE * f) * (q > 0.0 and 1.0 - SHIFT_TORQUE * q or 1.0)
    if t ~= 0.0 then
        local own = Dyno.FALL_FROM
        m = m * (1.0 - TIMING_LEVEL * t) * shareAt(r, own + TIMING_FALL * t) / shareAt(r, own)
    end
    return m
end

--- How much fuel the car burns, as a share of what it would: Config.Ecu.FuelPerNotch % more for every notch any slider
--- is to the right of the middle, and the fuel mixture's lean side less (the server asks whip_core for it).
---@param tune table|nil
---@return number
function Ecu.fuelRate(tune)
    local per = (tonumber(Config.Ecu and Config.Ecu.FuelPerNotch) or 10) / 100
    local notches = 0
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = type(tune) == 'table' and tonumber(tune[s.key]) or 0
        if v and v > 0 then notches = notches + math.min(Ecu.STEPS, v) end
    end
    local lean = math.max(0.0, -x(tune, 'fuel'))
    return math.max(0.0, (1.0 + per * notches) * (1.0 - LEAN_SAVE * lean))
end

--- The gearing: the speed at the limiter in every gear, as a share of the car's own (the push the other way).
---@param tune table|nil
---@return number
function Ecu.gearing(tune)
    return 1.0 + FINAL * x(tune, 'final')
end

--- How quickly the gears change, as a share of the car's own clutch rate: more is quicker.
---@param tune table|nil
---@return number
function Ecu.shiftRate(tune)
    return 1.0 + SHIFT_RATE * x(tune, 'shift')
end

--- What a gear change dumps of the boost, times whip's own (PowerTurbo.lossMin..lossMax).
---@param tune table|nil
---@return number
function Ecu.shiftLoss(tune)
    return 1.0 + SHIFT_LOSS * x(tune, 'shift')
end

--- The handling layer a tune puts on the car its driver drives (whip_core SetVehicleHandlingLayer), scaling what the
--- other layers make of it; nil for none.
---@param tune table|nil
---@return table|nil spec
function Ecu.layer(tune)
    local k, q = Ecu.gearing(tune), Ecu.shiftRate(tune)
    if k == 1.0 and q == 1.0 then return nil end
    return { scale = {
        fInitialDriveMaxFlatVel = k, fInitialDriveForce = 1.0 / k,
        fClutchChangeRateScaleUpShift = q, fClutchChangeRateScaleDownShift = q,
    } }
end

--- A turbo stage (PowerTurbo.stage) as the tune has it: a copy with its full boost and its torque moved by the boost
--- slider, its spool time with them, and `lossScale` for what a gear change dumps (Ecu.shiftLoss). The stage itself
--- when the tune leaves it alone; nil for none.
---@param stage table|nil
---@param tune table|nil
---@return table|nil
function Ecu.turbo(stage, tune)
    if type(stage) ~= 'table' then return nil end
    local b = x(tune, 'boost')
    local lossScale = Ecu.shiftLoss(tune)
    if b == 0.0 and lossScale == 1.0 then return stage end
    local psi = math.min(PowerTurbo.PSI_HIGH, stage.psi * (1.0 + BOOST_PSI * b))
    local spool = stage.spool * (1.0 + BOOST_SPOOL * b)
    local top = PowerTurbo.levelOf(psi)
    -- no quicker than the quickest stage climbs: the server's cap on the boost a game reports (server/power/turbo.lua)
    local spoolPeak = math.min((top - PowerTurbo.IDLE) / spool, PowerTurbo.fastestRise or math.huge)
    return {
        index = stage.index, price = stage.price, psi = psi, top = top, spool = (top - PowerTurbo.IDLE) / spoolPeak,
        spoolPeak = spoolPeak, gain = stage.gain * psi / stage.psi, lossScale = lossScale,
    }
end

--- The dyno model's car (shared/dyno.lua) with its tune on it: a copy whose gearing and push, clutch rate and turbo are
--- the tune's, carrying the tune for its torque by the revs. The car itself when it has none.
---@param car table
---@return table
function Ecu.car(car)
    local tune = car.ecu
    if type(tune) ~= 'table' or Ecu.isStock(tune) then return car end
    local out = {}
    for k, v in pairs(car) do out[k] = v end
    local k = Ecu.gearing(tune)
    out.force = car.force / k
    out.flatVel = car.flatVel * k
    out.gearFlatVel = (tonumber(car.gearFlatVel) or car.flatVel) * k
    out.clutchUp = (tonumber(car.clutchUp) or 1.0) * Ecu.shiftRate(tune)
    out.turbo = Ecu.turbo(car.turbo, tune)
    return out
end

-- ============================================
-- Points
-- ============================================

--- A model car's figures, as the screen lists them: dyno peak power (hp) and peak torque (lb-ft), 0-60 (seconds, nil
--- when the road run never gets there) and top speed (mph, Dyno.topSpeed). `pull`: its pull, if run already.
---@param car table  the model's car (its tune on it, if it has one)
---@param pull table|nil  Dyno.simulate's run of it
---@return table figures  { hp, tq, s60, top }
function Ecu.figures(car, pull)
    pull = pull or Dyno.simulate(car, false, nil)
    local peak = pull.peak or {}
    local sim = Dyno.begin(car, { road = true })
    local run = sim.run
    while not run.driveTo and (run.now.mph or 0.0) < 60.5 and sim.step(false) do end
    local road = sim.finish().road or {}
    return { hp = peak.hp and peak.hp.hp or 0.0, tq = peak.tq and peak.tq.tq or 0.0, s60 = road[60], top = Dyno.topSpeed(car) }
end

--- What a tune's figures add up to against the car's own: each figure's change in % (0-60 quicker is more), added.
---@param own table  Ecu.figures without the tune
---@param tuned table  with it
---@return number points
function Ecu.points(own, tuned)
    local function pct(a, b) return b > 0.0 and (a / b - 1.0) * 100.0 or 0.0 end
    local p = pct(tuned.hp, own.hp) + pct(tuned.tq, own.tq) + pct(tuned.top, own.top)
    if own.s60 and tuned.s60 then
        p = p + pct(own.s60, tuned.s60)
    elseif own.s60 then
        p = p - 100.0      -- it no longer gets to 60 at all
    end
    return p
end

--- A tune's points on a car (`car` the model's, its own tune taken off): its figures with and without, worked out.
---@param car table
---@param tune table
---@return number points, table own, table tuned
function Ecu.pointsFor(car, tune)
    local plain, tuned = {}, {}
    for k, v in pairs(car) do plain[k], tuned[k] = v, v end
    plain.ecu, tuned.ecu = nil, tune
    local own, with = Ecu.figures(plain), Ecu.figures(tuned)
    return Ecu.points(own, with), own, with
end

--- The most points a tune may add up to (Config.Ecu.Points).
---@return number
function Ecu.mostPoints()
    return tonumber(Config.Ecu and Config.Ecu.Points) or 5
end

--- A tune from another game, as figures carry it: checked whole, never clamped (a clamped tune would work out a
--- different run from the driver's). nil for none or one that does not check out.
---@return table|nil tune
function Ecu.checkFigure(t)
    if type(t) ~= 'table' then return nil end
    local out = { v = 1 }
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = t[s.key]
        if v == nil then v = 0 end
        if not finite(v) or v ~= math.floor(v) or v < -Ecu.STEPS or v > Ecu.STEPS then return nil end
        out[s.key] = math.tointeger(v)
    end
    return out
end
