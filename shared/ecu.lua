-- ============================================
-- whip_autos — the ECU: a car's tune, shared by client and server
-- ============================================
-- An ECU is fitted at Whiplash (the Performance shelf) and tuned on a dyno's screen. Its tune is five sliders, each
-- paid for in the only two things a tune costs:
--   * Power or torque given up somewhere in the revs: ignition timing (low and mid against the top), cam timing (the
--     top end against the bottom), the fuel mixture (lean gives power up for fuel), the boost (more boost builds slower).
--   * Fuel: every notch a slider that adds is to the right of the middle burns Config.Ecu.FuelPerNotch % more (the cam
--     only moves torque: it burns none); the fuel mixture's lean side burns less (where fuel is used up: whip_fuel).
-- The nitrous jet trades the other way: a bigger shot empties the bottle faster.
-- How far each slider goes is a setting (Config.Ecu, /whip → Settings → Autos → ECU tuning), read within its limits
-- on that page, and again whenever an admin changes one. Config.Ecu.Points can cap what a tune adds up to (each % of
-- peak power, peak torque, 0-60 and top speed: worked out with the dyno's model, shared/dyno.lua Dyno.tunePoints);
-- 0 is no cap.
--
-- The tune is the car's ECU_KEY data (whip_core VehicleData, written by server/ecu.lua): { v, ignition, cam, fuel,
-- nitrous }, each a whole number from -STEPS to STEPS (0: as the car was). Fitted with every slider at 0. The boost
-- slider is the car's turbo itself: its turbo data's psi (TUNING_TURBO_KEY), the middle of the slider being the psi a
-- turbo is fitted at (Ecu.psiOf). The nitrous jet is kept whether or not the car has a bottle.
-- Whoever drives the car gets it (client/power/ecu.lua): a torque ask by the revs for the timing and the mixture, the
-- nitrous shot (client/power/nitrous.lua), and how fast the car burns fuel and nitrous (server/ecu.lua, whip_core's
-- SetVehicleStatUseRate). The dyno's model works a run out with the same functions (shared/dyno.lua: Ecu.car), so a
-- pull reads the tune as the car drives it. This file is the tune alone: it asks nothing of the model.

Ecu = {}

--- The VehicleData key the tune lives under.
ECU_KEY = 'ecu'

--- A slider's steps either side of the middle.
Ecu.STEPS = 10

--- The sliders, in the order the screen shows them. `left` and `right` name each end; a positive value is the right.
--- `turbo`: only on a car with a turbo; `fuel`: only where fuel is used up (whip_fuel); `moves`: its right side moves
--- torque rather than adding it, so it burns no more fuel.
Ecu.SLIDERS = {
    { key = 'ignition', label = 'Ignition timing', left = 'Retard: top end',  right = 'Advance: low and mid' },
    { key = 'cam',      label = 'Cam timing',      left = 'Low-end torque',   right = 'Top-end power', moves = true },
    { key = 'fuel',     label = 'Fuel mixture',    left = 'Lean: saves fuel', right = 'Rich: more power', fuel = true },
    { key = 'boost',    label = 'Boost',           left = 'Less: quick spool', right = 'More: slow spool', turbo = true },
    { key = 'nitrous',  label = 'Nitrous jet',     left = 'Small shot: lasts', right = 'Big shot: empties fast' },
}

--- The program's buttons, left to right: every slider back to 0, leave, run the draft on the dyno, write it to the ECU
--- (client/dyno_ecu.lua; html/dyno/screen.js draws them).
Ecu.BUTTONS = { 'reset', 'exit', 'run', 'write' }

--- The program's screen in its own pixels: what it is laid out in, and how far its cursor goes (client/dyno_ecu.lua,
--- server/ecu.lua).
Ecu.PAGE_W, Ecu.PAGE_H = 1280, 720

--- The most lines the list of what a tune changes can have (client/dyno_ecu.lua writes them, server/ecu.lua passes them
--- on).
Ecu.MOST_CHANGES = 8

-- The ignition's knee: full gain (or loss) up to IGN_KNEE of GTA's revs, as much the other way at the limiter (none
-- half way between), so advancing it is torque now for the top end
local IGN_KNEE = 0.6
-- The cam tilts the torque about CAM_PIVOT of GTA's revs: toward the top end the full gain at the limiter and the full
-- loss from CAM_LOW down, the low end the other way. Most whip cars reach their top speed in top gear below the pivot
-- and live above it through the gears, so the top end is quicker through the gears and the low end faster at the top.
local CAM_PIVOT, CAM_LOW = 0.7, 0.3

local finite = TuningFinite

-- ============================================
-- The settings
-- ============================================

--- Each row is the setting on the /whip → Settings → Autos page (shared/settings.lua, ECU tuning: how far each slider
--- goes at its end, and what a tune costs) AND the limits its value is read within, as shared/power.lua's are.
Ecu.rows = {
    { key = 'Ecu.Ignition', type = 'number', min = 0, max = 100, unit = '%', label = 'Ignition timing',
      help = 'Advanced all the way: this much more torque through the low and middle revs, and as much less at the top. Retarded: the other way.' },
    { key = 'Ecu.Cam', type = 'number', min = 0, max = 100, unit = '%', label = 'Cam timing',
      help = 'Toward top-end power: this much more torque at the limiter and as much less low down. Toward low-end torque: the other way. Burns no more fuel either way.' },
    { key = 'Ecu.Mixture', type = 'number', min = 0, max = 100, unit = '%', label = 'Fuel mixture: power',
      help = 'Rich all the way: this much more torque everywhere. Lean: this much less.' },
    { key = 'Ecu.LeanSave', type = 'number', min = 0, max = 90, unit = '%', label = 'Fuel mixture: lean saving',
      help = 'Lean all the way: this much less fuel burned. Only with whip_fuel.' },
    { key = 'Ecu.NitrousJet', type = 'number', min = 0, max = 90, unit = '%', label = 'Nitrous jet',
      help = 'A big shot all the way: this much more nitrous torque, and the bottle empties as much faster. A small shot: less, and it lasts longer. The car keeps it with or without a bottle.' },
    { key = 'Ecu.FuelPerNotch', type = 'number', min = 0, max = 100, unit = '%', label = 'Fuel a notch',
      help = 'More fuel burned for every notch a slider is right of the middle (the cam timing aside: it only moves torque): 10 is 10% a notch, so a tune five notches up burns half as much again. Only with whip_fuel.' },
    { key = 'Ecu.Points', type = 'number', min = 0, max = 200, label = 'Most points',
      help = 'A cap on what a tune adds up to: every 1% it moves peak power, peak torque, 0-60 or top speed is a point, plus when better and minus when worse. 0: no cap, the sliders\' own trades and the fuel are the cost.' },
}
local ROW = {}
for _, r in ipairs(Ecu.rows) do ROW[r.key] = r end

--- Config.Ecu's value for a setting, inside its row's limits; `fallback` (config.lua's) when it is not a number.
local function setting(name, fallback)
    local key = 'Ecu.' .. name
    return PowerSetting(key, fallback, ROW[key])
end

--- How far each slider goes and what a tune costs, as shares (each setting's % over 100), and the cap on points: read()
--- fills them, again on any change.
local share, mostPoints = {}, 0

local function read()
    share.Ignition = setting('Ignition', 15) / 100
    share.Cam = setting('Cam', 15) / 100
    share.Mixture = setting('Mixture', 10) / 100
    share.LeanSave = setting('LeanSave', 40) / 100
    share.NitrousJet = setting('NitrousJet', 50) / 100
    share.FuelPerNotch = setting('FuelPerNotch', 10) / 100
    mostPoints = setting('Points', 0)
end
read()
Whip.onConfigChanged('Ecu', read)

--- The most points a tune may add up to (Config.Ecu.Points); 0 is no cap.
---@return number
function Ecu.mostPoints()
    return mostPoints
end

-- ============================================
-- A tune
-- ============================================

--- Can a car use a slider? `can` = { turbo, fuel }: the boost needs a turbo, the fuel mixture fuel that is used up.
--- Answers true, or false and why not, in words the program shows.
---@param slider table  one of Ecu.SLIDERS
---@param can table  { turbo = boolean, fuel = boolean }
---@return boolean ok, string|nil why
function Ecu.usable(slider, can)
    if slider.turbo and not can.turbo then return false, 'No turbo' end
    if slider.fuel and not can.fuel then return false, 'Fuel is not used here' end
    return true
end

--- A tune, checked: every slider a whole number from -STEPS to STEPS. Missing: 0, but the boost, which stays missing (the
--- car's turbo says it). `can` = { turbo, fuel }: a slider the car cannot use (Ecu.usable) is 0 (the boost: missing).
--- Answers the clean tune, or nil and why.
---@param t any
---@param can table|nil  { turbo = boolean, fuel = boolean }; nil keeps every slider
---@return table|nil tune, string|nil why
function Ecu.clean(t, can)
    if type(t) ~= 'table' then return nil, 'A tune is a table' end
    local out = { v = 1 }
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = t[s.key]
        if not (v == nil and s.turbo) then
            if v == nil then v = 0 end
            if not finite(v) then return nil, ('%s must be a number'):format(s.key) end
            v = math.max(-Ecu.STEPS, math.min(Ecu.STEPS, math.floor(v + 0.5)))
            if can and not Ecu.usable(s, can) then
                v = not s.turbo and 0 or nil
            end
            out[s.key] = v
        end
    end
    return out
end

--- The tune with every slider at 0 (the boost missing: the turbo says it): an ECU just fitted.
---@return table
function Ecu.stock()
    local tune = Ecu.clean({})      -- never refused: every slider of an empty tune is missing
    ---@cast tune -nil
    return tune
end

--- What the car keeps under ECU_KEY: the tune without the boost (the turbo's own data keeps that).
---@param tune table
---@return table
function Ecu.kept(tune)
    local out = {}
    for k, v in pairs(tune) do
        if k ~= 'boost' then out[k] = v end
    end
    return out
end

--- A tune from another game, as figures carry it: checked whole, never clamped (a clamped tune would work out a
--- different run from the driver's). The boost may be missing. nil for none or one that does not check out.
---@return table|nil tune
function Ecu.checkFigure(t)
    if type(t) ~= 'table' then return nil end
    local out = { v = 1 }
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = t[s.key]
        if v == nil and not s.turbo then v = 0 end
        if v ~= nil then
            if not finite(v) or v ~= math.floor(v) or v < -Ecu.STEPS or v > Ecu.STEPS then return nil end
            out[s.key] = math.tointeger(v)
        end
    end
    return out
end

--- A slider's position from -1 to 1. A tune that is not a table reads as all 0.
local function x(tune, key)
    local v = type(tune) == 'table' and tonumber(tune[key]) or nil
    if not v then return 0.0 end
    return math.max(-1.0, math.min(1.0, v / Ecu.STEPS))
end

-- ============================================
-- The boost: the slider is the turbo's psi
-- ============================================

--- The psi the boost slider's `notch` is: the middle the psi a turbo is fitted at (PowerTurbo.psi), the ends the least
--- and the most (PowerTurbo.minPsi, maxPsi), whole psi between.
---@param notch number
---@return integer psi
function Ecu.psiOf(notch)
    local n = math.max(-Ecu.STEPS, math.min(Ecu.STEPS, tonumber(notch) or 0))
    local mid, lo, hi = PowerTurbo.psi, PowerTurbo.minPsi, PowerTurbo.maxPsi
    local psi = n >= 0 and mid + n * (hi - mid) / Ecu.STEPS or mid + n * (mid - lo) / Ecu.STEPS
    return math.tointeger(math.floor(psi + 0.5)) or mid
end

--- The boost slider's notch a turbo of `psi` sits at (the nearest).
---@param psi number
---@return integer notch
function Ecu.notchOf(psi)
    psi = tonumber(psi) or PowerTurbo.psi
    local best, bestD = 0, math.huge
    for n = -Ecu.STEPS, Ecu.STEPS do
        local d = math.abs(Ecu.psiOf(n) - psi)
        if d < bestD then best, bestD = n, d end
    end
    return best
end

--- The turbo a car's `turbo` (PowerTurbo.stage's) is with a tune on it: the boost slider's psi, or the car's own when
--- the tune says no boost or the car has no turbo.
---@param tune table|nil
---@param turbo table|nil
---@return table|nil turbo  nil only for a car with none
function Ecu.turboOf(tune, turbo)
    if type(turbo) ~= 'table' or type(tune) ~= 'table' or tune.boost == nil then return turbo end
    return PowerTurbo.stage(Ecu.psiOf(tune.boost)) or turbo
end

-- ============================================
-- What the sliders do
-- ============================================

--- The engine's torque at GTA's revs `r` (0.2 idle .. 1.0 the limiter), as a share of its own: the ignition (low and
--- mid against the top), the cam (the top against the bottom) and the mixture (everywhere). What the driver's game
--- asks whip_core for (SetVehiclePower) and the dyno multiplies its push by.
---@param tune table|nil
---@param r number
---@return number
function Ecu.torque(tune, r)
    local i, c, f = x(tune, 'ignition'), x(tune, 'cam'), x(tune, 'fuel')
    if i == 0.0 and c == 0.0 and f == 0.0 then return 1.0 end
    local m = 1.0 + share.Mixture * f
    if i ~= 0.0 then
        local along = math.max(0.0, math.min(1.0, (r - IGN_KNEE) / (1.0 - IGN_KNEE)))
        m = m * (1.0 + share.Ignition * i * (1.0 - 2.0 * along))
    end
    if c ~= 0.0 then
        local tilt = r >= CAM_PIVOT and (r - CAM_PIVOT) / (1.0 - CAM_PIVOT)
            or -math.min(1.0, (CAM_PIVOT - r) / (CAM_PIVOT - CAM_LOW))
        m = m * (1.0 + share.Cam * c * tilt)
    end
    return m
end

--- The nitrous jet: the shot's extra torque, and how fast the bottle empties, as shares of whip's own (Config.Nitrous).
---@param tune table|nil
---@return number
function Ecu.jet(tune)
    return math.max(0.05, 1.0 + share.NitrousJet * x(tune, 'nitrous'))
end

--- The engine's torque while the bottle is open, as a multiple: whip's own shot (PowerNitrous.torque) through the jet.
---@param tune table|nil
---@param shot number  whip's own (PowerNitrous.torque)
---@return number
function Ecu.nitrous(tune, shot)
    return 1.0 + (shot - 1.0) * Ecu.jet(tune)
end

--- How much fuel the car burns, as a share of what it would: Config.Ecu.FuelPerNotch % more for every notch a slider
--- that adds is to the right of the middle (the boost's from where the car's turbo is: give `tune.boost`; the cam only
--- moves torque), and the fuel mixture's lean side less (the server asks whip_core for it).
---@param tune table|nil
---@return number
function Ecu.fuelRate(tune)
    local per = share.FuelPerNotch
    local notches = 0
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = type(tune) == 'table' and tonumber(tune[s.key]) or 0
        if v and v > 0 and not s.moves then notches = notches + math.min(Ecu.STEPS, v) end
    end
    local lean = math.max(0.0, -x(tune, 'fuel'))
    return math.max(0.0, (1.0 + per * notches) * (1.0 - share.LeanSave * lean))
end

-- ============================================
-- The dyno model's car with a tune
-- ============================================

--- A copy of the dyno model's car (shared/dyno.lua) carrying `tune` (nil: none) in place of its own.
---@param car table
---@param tune table|nil
---@return table
function Ecu.withTune(car, tune)
    local out = {}
    for k, v in pairs(car) do out[k] = v end
    out.ecu = tune
    return out
end

--- The dyno model's car with its tune on it: a copy with the boost slider's turbo (Ecu.turboOf) and the jet's nitrous,
--- carrying the tune for its torque by the revs. The car itself when the tune changes neither.
---@param car table
---@return table
function Ecu.car(car)
    local tune = car.ecu
    if type(tune) ~= 'table' then return car end
    local turbo = Ecu.turboOf(tune, car.turbo)
    local jet = Ecu.jet(tune)
    if turbo == car.turbo and jet == 1.0 then return car end
    local out = Ecu.withTune(car, tune)
    out.turbo = turbo
    out.nitrous = Ecu.nitrous(tune, car.nitrous)
    return out
end
