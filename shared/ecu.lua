-- ============================================
-- whip_autos — the ECU: a car's tune, shared by client and server
-- ============================================
-- An ECU is fitted at Whiplash (the Performance shelf) and tuned on a dyno's screen. Its tune is five sliders, each
-- one trade: pushing it one way gains something and costs something else, so a tune is never better at everything.
-- The server checks a tune's net gain with the dyno's own model before it is written (Ecu.gain, Config.Ecu.MaxGain).
--
-- The tune is the car's ECU_KEY data (whip_core VehicleData, written by server/ecu.lua): { v, timing, fuel, boost,
-- final, shift }, each a whole number from -STEPS to STEPS (0: as the car was). Fitted with every slider at 0.
-- Whoever drives the car gets it (client/ecu.lua): a handling layer for the gearing and the gear changes, a torque ask
-- by the revs for the timing and the fuel, the turbo's boost and spool, and how fast the car burns fuel (the server's
-- SetVehicleStatUseRate). The dyno works a run out with the same functions (shared/dyno.lua: Ecu.car), so a pull reads
-- the tune as the car drives it.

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
local TIMING = 0.12      -- torque: this much more at one end of the revs, this much less at the other
local FUEL_TORQUE = 0.06 -- rich: this much more torque everywhere; lean: this much less
local FUEL_BURN = 0.4    -- rich: this much more fuel burned; lean: this much less
local BOOST_PSI = 0.2    -- more boost: this much more full boost (and the torque it gives) ...
local BOOST_SPOOL = 0.6  -- ... and this much longer to spool; the other way, less of both
local FINAL_SPLIT = 0.08 -- top speed: this much more push in top gear and this much less in the others (acceleration:
                         -- the other way) ...
local FINAL_GEAR = 0.04  -- ... and the gearing this much longer (acceleration: shorter), so a car that tops out on its
                         -- limiter trades too
local SHIFT_RATE = 0.3   -- quick: gear changes this much quicker (smooth: this much slower) ...
local SHIFT_LOSS = 0.6   -- ... each dumping this much more boost (smooth: less) ...
local SHIFT_SHOCK = 0.5  -- ... and quick only: the drive slipping by this much for SHOCK_S after a change
Ecu.SHOCK_S = 0.4

-- The timing's tilt over the revs (GTA's: 0.2 idle .. 1.0 the limiter): all of it at TILT_LOW and below, none at
-- TILT_PIVOT, all the other way at the limiter
local TILT_LOW, TILT_PIVOT = 0.25, 0.55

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

--- The engine's torque at GTA's revs `r` (0.2 idle .. 1.0 the limiter), as a share of its own, from the timing and
--- the fuel: what the driver's game asks whip_core for (SetVehiclePower) and the dyno multiplies its push by.
---@param tune table|nil
---@param r number
---@return number
function Ecu.torque(tune, r)
    local t, f = x(tune, 'timing'), x(tune, 'fuel')
    if t == 0.0 and f == 0.0 then return 1.0 end
    -- tilt: 1 at the low revs, 0 at the pivot, -1 at the limiter; the timing to the right (top end) turns it over
    local tilt
    if r <= TILT_PIVOT then
        tilt = math.min(1.0, (TILT_PIVOT - r) / (TILT_PIVOT - TILT_LOW))
    else
        tilt = -math.min(1.0, (r - TILT_PIVOT) / (1.0 - TILT_PIVOT))
    end
    return (1.0 - TIMING * t * tilt) * (1.0 + FUEL_TORQUE * f)
end

--- How much fuel the car burns, as a share of what it would: the fuel slider (server/ecu.lua asks whip_core for it).
---@param tune table|nil
---@return number
function Ecu.fuelRate(tune)
    return 1.0 + FUEL_BURN * x(tune, 'fuel')
end

--- The gearing: the speed at the limiter in every gear, as a share of the car's own.
---@param tune table|nil
---@return number
function Ecu.gearing(tune)
    return 1.0 + FINAL_GEAR * x(tune, 'final')
end

--- The final drive's push in a gear, as a share of the car's own: top gear against the rest, so acceleration is
--- traded for top speed whichever way it goes (a gearing change alone is not a trade in GTA: most cars never reach
--- their limiter in top gear, and shorter gears there only push harder).
---@param tune table|nil
---@param gear integer
---@param top integer  the car's top gear
---@return number
function Ecu.gearPush(tune, gear, top)
    local f = x(tune, 'final')
    if f == 0.0 then return 1.0 end
    return gear >= top and 1.0 + FINAL_SPLIT * f or 1.0 - FINAL_SPLIT * f
end

--- How quickly the gears change, as a share of the car's own clutch rate: more is quicker.
---@param tune table|nil
---@return number
function Ecu.shiftRate(tune)
    return 1.0 + SHIFT_RATE * x(tune, 'shift')
end

--- What a gear change costs: the share of the boost it dumps (times whip's own, PowerTurbo.lossMin..lossMax), and the
--- drive lost for SHOCK_S after it (a share of the push; 0 unless quick).
---@param tune table|nil
---@return number lossScale, number shock
function Ecu.shiftCost(tune)
    local s = x(tune, 'shift')
    return 1.0 + SHIFT_LOSS * s, s > 0.0 and SHIFT_SHOCK * s or 0.0
end

--- The handling layer a tune puts on the car its driver drives (whip_core SetVehicleHandlingLayer), scaling what the
--- other layers make of it; nil for none.
---@param tune table|nil
---@return table|nil spec
function Ecu.layer(tune)
    local k, q = Ecu.gearing(tune), Ecu.shiftRate(tune)
    if k == 1.0 and q == 1.0 then return nil end
    return { scale = {
        fInitialDriveMaxFlatVel = k,
        fClutchChangeRateScaleUpShift = q, fClutchChangeRateScaleDownShift = q,
    } }
end

--- A turbo stage (PowerTurbo.stage) as the tune has it: a copy with its full boost and its torque moved by the boost
--- slider, its spool time with them, and `lossScale` for what a gear change dumps (Ecu.shiftCost). The stage itself
--- when the tune leaves it alone; nil for none.
---@param stage table|nil
---@param tune table|nil
---@return table|nil
function Ecu.turbo(stage, tune)
    if type(stage) ~= 'table' then return nil end
    local b = x(tune, 'boost')
    local lossScale = Ecu.shiftCost(tune)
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

--- The dyno model's car (shared/dyno.lua) with its tune on it: a copy whose gearing, clutch rate and turbo are the
--- tune's, carrying the tune for its torque by the revs and the gear, and its gear changes. The car itself when it has
--- none.
---@param car table
---@return table
function Ecu.car(car)
    local tune = car.ecu
    if type(tune) ~= 'table' or Ecu.isStock(tune) then return car end
    local out = {}
    for k, v in pairs(car) do out[k] = v end
    local k = Ecu.gearing(tune)
    out.flatVel = car.flatVel * k
    out.gearFlatVel = (tonumber(car.gearFlatVel) or car.flatVel) * k
    out.clutchUp = (tonumber(car.clutchUp) or 1.0) * Ecu.shiftRate(tune)
    out.turbo = Ecu.turbo(car.turbo, tune)
    return out
end

-- ============================================
-- A tune's net gain
-- ============================================

local ACCEL_S = 10.0     -- how far a car gets from rest in this long is half of the score; its top speed the other

--- A model car's road score: the metres it covers flat out in ACCEL_S from rest (the dyno's road run), and its top
--- speed in mph (Dyno.topSpeed). Dyno is asked when this is called (shared/dyno.lua loads after this file).
local function roadScore(car)
    local sim = Dyno.begin(car, { road = true, untilTop = true })
    local run = sim.run
    while not run.driveTo and (run.now.since or 0.0) < ACCEL_S + 0.2 and sim.step(false) do end
    local trace, metres, lastT = run.trace, 0.0, 0.0
    for i = 1, trace.count do
        local t = trace.t[i]
        if t > ACCEL_S then break end
        metres = metres + trace.mph[i] / Dyno.MPH * (t - lastT)
        lastT = t
    end
    return metres, Dyno.topSpeed(car)
end

--- How much better a tune makes a car on the whole, on the road: 0.03 is 3% (half from how far it gets in ACCEL_S, half
--- from its top speed), negative for worse. The fuel slider's torque is left out: a rich mixture pays for its power in
--- fuel. `car` is the dyno model's (Dyno.carOf), its own tune taken off.
---@param car table
---@param tune table
---@return number gain
function Ecu.gain(car, tune)
    local stock, tuned = {}, {}
    for k, v in pairs(car) do stock[k], tuned[k] = v, v end
    stock.ecu = nil
    local t = {}
    for k, v in pairs(type(tune) == 'table' and tune or {}) do t[k] = v end
    t.fuel = 0
    tuned.ecu = t
    local m0, top0 = roadScore(stock)
    local m1, top1 = roadScore(tuned)
    if m0 <= 0.0 or top0 <= 0.0 then return 0.0 end
    return 0.5 * (m1 / m0) + 0.5 * (top1 / top0) - 1.0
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
