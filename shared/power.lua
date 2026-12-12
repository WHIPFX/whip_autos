-- ============================================
-- whip_autos power — what the client and server halves share
-- ============================================
-- The vehicle classes power works on, the turbo's boost scale, and the turbo and nitrous settings.
-- A shared script (loaded on both sides, before shared/settings.lua), so each number is written once
-- and both halves read the same one.

--- GTA's land vehicle classes with an engine, the ones top speed, shifting and nitrous touch: class
--- number → its key in Config.ShiftTimeByClass / PlainShiftTimeByClass and its name on the page. Never
--- touched: 13 bicycles, 14 boats, 15 helicopters, 16 planes, 21 trains.
PowerClasses = {
    [0] = { key = 'Compacts', label = 'Compacts' },        [1] = { key = 'Sedans', label = 'Sedans' },
    [2] = { key = 'SUVs', label = 'SUVs' },                [3] = { key = 'Coupes', label = 'Coupes' },
    [4] = { key = 'Muscle', label = 'Muscle' },            [5] = { key = 'SportsClassics', label = 'Sports classics' },
    [6] = { key = 'Sports', label = 'Sports' },            [7] = { key = 'Super', label = 'Super' },
    [8] = { key = 'Motorcycles', label = 'Motorbikes' },   [9] = { key = 'OffRoad', label = 'Off-road' },
    [10] = { key = 'Industrial', label = 'Industrial' },   [11] = { key = 'Utility', label = 'Utility' },
    [12] = { key = 'Vans', label = 'Vans' },               [17] = { key = 'Service', label = 'Service' },
    [18] = { key = 'Emergency', label = 'Emergency' },     [19] = { key = 'Military', label = 'Military' },
    [20] = { key = 'Commercial', label = 'Commercial' },   [22] = { key = 'OpenWheel', label = 'Open wheel' },
}

-- ============================================
-- The turbo and nitrous settings
-- ============================================
-- Each row below is the setting on the /whip → Settings → Autos page (shared/settings.lua) AND the
-- limits its value is read within. config.lua gives the defaults. A value there outside its row's
-- limits leaves the row off the page (whip_core prints which), so the reads below clamp it.

local function shiftLossCross(get)
    local least, most = tonumber(get('Turbo.ShiftLossMin')), tonumber(get('Turbo.ShiftLossMax'))
    if least and most and most < least then return false, 'Gear change: the most boost lost is below the least' end
    return true
end

local function spoolCross(get)
    local fastest, slowest = tonumber(get('Turbo.SpoolFastest')), tonumber(get('Turbo.SpoolSlowest'))
    if fastest and slowest and slowest < fastest then return false, 'The biggest turbo spools faster than the smallest' end
    return true
end

local function psiCross(get)
    local least, most, fitted = tonumber(get('Turbo.MinPsi')), tonumber(get('Turbo.MaxPsi')), tonumber(get('Turbo.Psi'))
    if least and most and most < least then return false, 'The most boost is below the least' end
    if fitted and least and most and (fitted < least or fitted > most) then return false, 'A fitted turbo\'s boost is outside the range' end
    return true
end

--- The turbo, sold at Whiplash on or off (priced by its Config.Toggles row, mod slot GTA_SLOT), fitted at
--- Config.Turbo.Psi of full boost; an ECU's boost slider (shared/ecu.lua) moves it anywhere from MinPsi to MaxPsi.
--- A car's turbo is its turbo data { psi }
--- (TUNING_TURBO_KEY), and every whole psi in the range is a stage of its own (PowerTurbo.stage): a bigger one spools
--- slower and gives more torque. The 'boost' stat runs IDLE..MAX, which the gauge reads as PSI_LOW..PSI_HIGH
--- (server/power/turbo.lua registers it with that `display`): a stage's full boost is the level its psi reads at
--- (levelOf).
PowerTurbo = {
    IDLE = 1.0,       -- the 'boost' stat at rest: just above vacuum
    MAX  = 100.0,     -- the top of the gauge
    PSI_LOW  = -3,    -- what the gauge reads at 0 (vacuum: off the throttle) ...
    PSI_HIGH = 30,    -- ... and at MAX
    -- How boost builds and goes, on the road (client/power/turbo.lua) and on the dyno (shared/dyno.lua):
    SPOOL_FLOOR = 0.12,   -- it spools at the stage's rate × the throttle × (this + the rest × revs²): GTA's revs are
                          -- 0.2 at idle, so about six times slower there than at the limiter
    BLOWOFF_S = 0.3,      -- off the throttle, the blow-off valve dumps it all in this long
    SETTLE_S = 1.0,       -- easing off (still on the throttle), the wastegate trims full boost to none in this long
    GTA_SLOT = 18,        -- GTA's own turbo part, a mod slot: on with any stage (client/catalogue.lua)
    rows = {
        { key = 'Turbo.Psi', type = 'int', min = 1, max = 30, unit = 'psi', label = 'Fitted at', cross = psiCross,
          help = 'The full boost a turbo makes when it is fitted at Whiplash. An ECU tunes it up or down from there.' },
        { key = 'Turbo.MinPsi', type = 'int', min = 1, max = 30, unit = 'psi', label = 'Least boost', cross = psiCross,
          help = 'The least full boost an ECU can tune a turbo down to.' },
        { key = 'Turbo.MaxPsi', type = 'int', min = 1, max = 30, unit = 'psi', label = 'Most boost', cross = psiCross,
          help = 'The most full boost an ECU can tune a turbo up to.' },
        { key = 'Turbo.TorquePerPsi', type = 'number', min = 0, max = 0.1, unit = '×', label = 'Torque per psi',
          help = 'Extra engine torque per psi of full boost: 0.03 is 3%, so a 15 psi turbo adds 45% and a 30 psi one 90%. 0: no extra torque; a turbo is then only GTA\'s own small turbo part and its sound.' },
        { key = 'Turbo.SpoolFastest', type = 'number', min = 0.3, max = 30, unit = 's', label = 'Spool time, least boost', cross = spoolCross,
          help = 'Seconds a turbo at the least boost takes from none to full, foot flat at the limiter. At idle revs it takes about six times as long.' },
        { key = 'Turbo.SpoolSlowest', type = 'number', min = 0.3, max = 30, unit = 's', label = 'Spool time, most boost', cross = spoolCross,
          help = 'The same at the most boost. The boosts between are spaced evenly.' },
        { key = 'Turbo.ShiftLossMin', type = 'number', min = 0, max = 90, unit = '%', label = 'Gear change: least lost', cross = shiftLossCross,
          help = 'Each gear change dumps a random share of the boost, between this and the most.' },
        { key = 'Turbo.ShiftLossMax', type = 'number', min = 0, max = 90, unit = '%', label = 'Gear change: most lost', cross = shiftLossCross,
          help = 'The most a gear change can dump, however long it takes.' },
    },
}

--- The boost level a reading of `psi` is, inside IDLE..MAX.
---@param psi number
---@return number
function PowerTurbo.levelOf(psi)
    local level = (psi - PowerTurbo.PSI_LOW) / (PowerTurbo.PSI_HIGH - PowerTurbo.PSI_LOW) * PowerTurbo.MAX
    return math.max(PowerTurbo.IDLE, math.min(PowerTurbo.MAX, level))
end

--- The turbo at `psi` (a whole psi from MinPsi to MaxPsi), or nil: { psi, top (its full-boost level), spool (seconds),
--- spoolPeak (boost a second, flat out at the limiter), gain (extra torque at full boost) }. Worked out by read() below.
---@param psi any
---@return table|nil
function PowerTurbo.stage(psi)
    psi = math.tointeger(tonumber(psi))
    return psi and PowerTurbo.byPsi and PowerTurbo.byPsi[psi] or nil
end

PowerNitrous = {
    BOTTLE = 100.0,   -- the 'nitro' stat in a full bottle (server/power/nitrous.lua registers it)
    rows = {
        { key = 'Nitrous.Torque', type = 'number', min = 1, max = 10, unit = '×', label = 'Torque while boosting',
          help = 'The engine\'s torque while the button is held: 3 is three times.' },
        { key = 'Nitrous.BottleSeconds', type = 'number', min = 2, max = 120, unit = 's', label = 'Bottle lasts',
          help = 'Seconds of boost in a full bottle.' },
        { key = 'Nitrous.InstallSeconds', type = 'number', min = 1, max = 60, unit = 's', label = 'Time to fit',
          help = 'How long fitting a bottle takes, sitting in the car.' },
    },
}

local ROW = {}
for _, r in ipairs(PowerTurbo.rows) do ROW[r.key] = r end
for _, r in ipairs(PowerNitrous.rows) do ROW[r.key] = r end

--- A setting's value ('Group.Name': config.lua's, or what an admin saved), inside its row's limits on the settings
--- page: `row` ({ min, max }), or the key's own row above; `fallback` when it is not a number. shared/ecu.lua reads
--- Config.Ecu with it too.
---@param key string
---@param fallback number
---@param row { min: number, max: number }|nil
---@return number
function PowerSetting(key, fallback, row)
    local group, name = key:match('^(%w+)%.(%w+)$')
    local t = type(Config[group]) == 'table' and Config[group] or {}
    local v = tonumber(t[name])
    if not v or v ~= v then return fallback end
    row = row or ROW[key]
    return math.max(row.min, math.min(row.max, v))
end
local setting = PowerSetting

--- Fills in the values the power files read: the turbo at every psi in its range (PowerTurbo.stage) and the rest. Again
--- on any change.
local function read()
    -- The range, and the boost a turbo is fitted at, inside it
    local lo = math.floor(setting('Turbo.MinPsi', 5))
    local hi = math.max(lo, math.floor(setting('Turbo.MaxPsi', 30)))
    PowerTurbo.minPsi, PowerTurbo.maxPsi = lo, hi
    PowerTurbo.psi = math.max(lo, math.min(hi, math.floor(setting('Turbo.Psi', 15))))
    -- Each psi's numbers. Spool time runs from SpoolFastest (the least boost) to SpoolSlowest (the most), spaced by psi;
    -- boost a second is its full level over that, flat out at the limiter (client/power/turbo.lua scales it down by the
    -- revs). fastestRise: the quickest any climbs, the server's cap on boost reports.
    local perPsi  = setting('Turbo.TorquePerPsi', 0.033)
    local fastest = setting('Turbo.SpoolFastest', 0.5)
    local slowest = math.max(fastest, setting('Turbo.SpoolSlowest', 3.0))
    local byPsi = {}
    PowerTurbo.fastestRise = 1.0
    for psi = lo, hi do
        local s = { psi = psi, top = PowerTurbo.levelOf(psi), gain = perPsi * psi }
        s.spool     = (hi > lo) and fastest + (psi - lo) / (hi - lo) * (slowest - fastest) or fastest
        s.spoolPeak = (s.top - PowerTurbo.IDLE) / s.spool
        PowerTurbo.fastestRise = math.max(PowerTurbo.fastestRise, s.spoolPeak)
        byPsi[psi] = s
    end
    PowerTurbo.byPsi = byPsi

    PowerTurbo.lossMin    = setting('Turbo.ShiftLossMin', 20) / 100
    PowerTurbo.lossMax    = math.max(PowerTurbo.lossMin, setting('Turbo.ShiftLossMax', 50) / 100)

    PowerNitrous.torque     = setting('Nitrous.Torque', 3.0)
    PowerNitrous.burnPerSec = PowerNitrous.BOTTLE / setting('Nitrous.BottleSeconds', 20)
    PowerNitrous.installMs  = setting('Nitrous.InstallSeconds', 10) * 1000
end
read()
Whip.onConfigChanged('Turbo', read)
Whip.onConfigChanged('Nitrous', read)
