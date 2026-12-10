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
-- How far each slider goes is a setting (Config.Ecu, /whip → Settings → Autos → ECU tuning), read as it is used.
-- Config.Ecu.Points can cap what a tune adds up to (Ecu.points: each % of peak power, peak torque, 0-60 and top speed);
-- 0 is no cap.
--
-- The tune is the car's ECU_KEY data (whip_core VehicleData, written by server/ecu.lua): { v, ignition, cam, fuel,
-- nitrous }, each a whole number from -STEPS to STEPS (0: as the car was). Fitted with every slider at 0. The boost
-- slider is the car's turbo itself: its turbo data's psi (TUNING_TURBO_KEY), the middle of the slider being the psi a
-- turbo is fitted at (Ecu.psiOf). The nitrous jet is kept whether or not the car has a bottle.
-- Whoever drives the car gets it (client/power/ecu.lua): a torque ask by the revs for the timing and the mixture, the
-- nitrous shot (client/power/nitrous.lua), and how fast the car burns fuel and nitrous (server/ecu.lua, whip_core's
-- SetVehicleStatUseRate). The dyno works a run out with the same functions (shared/dyno.lua: Ecu.car), so a pull reads
-- the tune as the car drives it.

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

-- The ignition's knee: full gain (or loss) up to IGN_KNEE of GTA's revs, as much the other way at the limiter (none
-- half way between), so advancing it is torque now for the top end
local IGN_KNEE = 0.6
-- The cam tilts the torque about CAM_PIVOT of GTA's revs: toward the top end the full gain at the limiter and the full
-- loss from CAM_LOW down, the low end the other way. Most whip cars reach their top speed in top gear below the pivot
-- and live above it through the gears, so the top end is quicker through the gears and the low end faster at the top.
local CAM_PIVOT, CAM_LOW = 0.7, 0.3

local function finite(n) return type(n) == 'number' and n == n and n ~= math.huge and n ~= -math.huge end

--- A setting of Config.Ecu as a share (its % over 100), `fallback` when it is not a number.
local function share(name, fallback)
    local v = tonumber(Config.Ecu and Config.Ecu[name])
    return (v and v == v and v or fallback) / 100
end

--- A tune, checked: every slider a whole number from -STEPS to STEPS. Missing: 0, but the boost, which stays missing (the
--- car's turbo says it). `can` = { turbo, fuel }: a slider the car cannot use is 0 (the boost: missing). Answers the
--- clean tune, or nil and why.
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
            if can and ((s.turbo and not can.turbo) or (s.fuel and not can.fuel)) then
                v = not s.turbo and 0 or nil
            end
            out[s.key] = v
        end
    end
    return out
end

--- The tune with every slider at 0: an ECU just fitted.
---@return table
function Ecu.stock()
    local out = { v = 1 }
    for _, s in ipairs(Ecu.SLIDERS) do
        if not s.turbo then out[s.key] = 0 end
    end
    return out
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
    local m = 1.0 + share('Mixture', 10) * f
    if i ~= 0.0 then
        local along = math.max(0.0, math.min(1.0, (r - IGN_KNEE) / (1.0 - IGN_KNEE)))
        m = m * (1.0 + share('Ignition', 15) * i * (1.0 - 2.0 * along))
    end
    if c ~= 0.0 then
        local tilt = r >= CAM_PIVOT and (r - CAM_PIVOT) / (1.0 - CAM_PIVOT)
            or -math.min(1.0, (CAM_PIVOT - r) / (CAM_PIVOT - CAM_LOW))
        m = m * (1.0 + share('Cam', 15) * c * tilt)
    end
    return m
end

--- The nitrous jet: the shot's extra torque, and how fast the bottle empties, as shares of whip's own (Config.Nitrous).
---@param tune table|nil
---@return number
function Ecu.jet(tune)
    return math.max(0.05, 1.0 + share('NitrousJet', 50) * x(tune, 'nitrous'))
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
    local per = share('FuelPerNotch', 10)
    local notches = 0
    for _, s in ipairs(Ecu.SLIDERS) do
        local v = type(tune) == 'table' and tonumber(tune[s.key]) or 0
        if v and v > 0 and not s.moves then notches = notches + math.min(Ecu.STEPS, v) end
    end
    local lean = math.max(0.0, -x(tune, 'fuel'))
    return math.max(0.0, (1.0 + per * notches) * (1.0 - share('LeanSave', 40) * lean))
end

--- The dyno model's car (shared/dyno.lua) with its tune on it: a copy with the boost slider's turbo (when the tune says
--- one and the car has a turbo) and the jet's nitrous, carrying the tune for its torque by the revs. The car itself
--- when the tune changes nothing.
---@param car table
---@return table
function Ecu.car(car)
    local tune = car.ecu
    if type(tune) ~= 'table' then return car end
    local turbo = car.turbo
    if tune.boost ~= nil and type(turbo) == 'table' then turbo = PowerTurbo.stage(Ecu.psiOf(tune.boost)) or turbo end
    local jet = Ecu.jet(tune)
    if turbo == car.turbo and jet == 1.0 then return car end
    local out = {}
    for k, v in pairs(car) do out[k] = v end
    out.turbo = turbo
    out.nitrous = Ecu.nitrous(tune, tonumber(car.nitrous) or 1.0)
    return out
end

-- ============================================
-- What a tune adds up to
-- ============================================

-- The road run the figures take stops at 100 mph, or this long after the launch for a car that never gets there
local FIGURES_ROAD_S = 30

--- A model car's figures, as the screen lists them: dyno peak power (hp) and peak torque (lb-ft), 0-60 and 0-100
--- (seconds, nil when the road run never gets there) and top speed (mph, Dyno.topSpeed). `pull`: its pull, if run
--- already.
---@param car table  the model's car (its tune on it, if it has one)
---@param pull table|nil  Dyno.simulate's run of it
---@return table figures  { hp, tq, s60, s100, top }
function Ecu.figures(car, pull)
    pull = pull or Dyno.simulate(car, false, nil)
    local peak = pull.peak or {}
    local sim = Dyno.begin(car, { road = true })
    local run = sim.run
    while not run.driveTo and (run.now.mph or 0.0) < 100.5 and (run.now.since or 0.0) < FIGURES_ROAD_S
        and sim.step(false) do end
    local road = sim.finish().road or {}
    return { hp = peak.hp and peak.hp.hp or 0.0, tq = peak.tq and peak.tq.tq or 0.0, s60 = road[60], s100 = road[100],
             top = Dyno.topSpeed(car) }
end

--- What a tune's figures add up to against the car's own: each figure's change in % (0-60 and 0-100 quicker is more),
--- added.
---@param own table  Ecu.figures without the tune
---@param tuned table  with it
---@return number points
function Ecu.points(own, tuned)
    local function pct(a, b) return b > 0.0 and (a / b - 1.0) * 100.0 or 0.0 end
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

--- The most points a tune may add up to (Config.Ecu.Points); 0 is no cap.
---@return number
function Ecu.mostPoints()
    return math.max(0, tonumber(Config.Ecu and Config.Ecu.Points) or 0)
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
