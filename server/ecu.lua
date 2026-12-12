-- ============================================
-- whip_autos — the ECU on the server: tuning on a dyno, and the fuel a tune burns
-- ============================================
-- A car's ECU (shared/ecu.lua) is fitted at Whiplash and tuned on a dyno's screen (client/dyno_ecu.lua) by anyone at
-- the dyno its car is on:
--   * One tuner to a dyno (whip_autos:ecuOpen), let go when they close the program, die, log out or drop. The tuner is
--     kept in the dyno's own record (server/dyno.lua, DynoServer.dyno), so while they tune the dyno's runs are theirs
--     only, and nothing is opened or written while a run is going (DynoServer.busy).
--   * The tune is written only when the tuner says so (whip_autos:ecuSave), each slider checked (Ecu.clean), with the
--     boost slider as the car's turbo psi in the same write; with Config.Ecu.Points set, its points are worked out with
--     the dyno's model (Dyno.tunePoints) against it. The figures they are worked out from are the tuner's game's
--     reading of the car, as every run's are: whatever they say, a tune is bounded by its sliders.
--   * What the program shows goes to every game near the dyno (whip_autos:client:ecuState), so others watch it: a game
--     that comes near is told how it opened first, then what has changed since; one that goes away is told it closed,
--     and starts over when it comes back.
--   * What a tune burns is asked of whip_core for every car with an ECU, as a use rate: its fuel (on a server whose
--     fuel is used up) and its nitrous (the jet). Again as its tune or its turbo changes; OnVehicleDataChanged with
--     `now` covers those tuned before this resource started. The ECU coming off puts the turbo back to the boost it was
--     fitted at.

local WATCH_M = 40.0        -- players this near a dyno see its program
local CURSOR_MAX = { 1280, 720 }

-- A dyno's tuner (its record's `tuner`): { source, vehicleId, figures, can, open = what the program opened with,
-- last = everything sent since, seen = [src] = true for each game near it shown it }

--- The tuner at `place`'s dyno, or nil.
local function tunerAt(place)
    return DynoServer.dyno(place).tuner
end

--- The players near `place`'s dyno, but its tuner, as a set.
local function watchers(place, except)
    local at = DynoServer.placeOf(place)
    local out = {}
    if not at then return out end
    for _, s in ipairs(GetPlayers()) do
        local src = tonumber(s)
        if src and src ~= except then
            local ped = GetPlayerPed(src)
            if ped and ped ~= 0 and #(GetEntityCoords(ped) - at) <= WATCH_M then out[src] = true end
        end
    end
    return out
end

--- A change to the program (nil: none, only games new to it), passed to every game near the dyno. One that has not
--- seen this tuning yet, or has come back near it, is told how it opened and everything since first. One shown it
--- that is no longer near is told it closed, so it is shown it whole when it comes back.
local function relay(place, t, st)
    local near = watchers(place, t.source)
    for src in pairs(near) do
        if not t.seen[src] then
            t.seen[src] = true
            TriggerClientEvent('whip_autos:client:ecuState', src, place, t.open)
            if next(t.last) then TriggerClientEvent('whip_autos:client:ecuState', src, place, t.last) end
        elseif st then
            TriggerClientEvent('whip_autos:client:ecuState', src, place, st)
        end
    end
    for src in pairs(t.seen) do
        if not near[src] then
            t.seen[src] = nil
            TriggerClientEvent('whip_autos:client:ecuState', src, place, { open = false })
        end
    end
end

--- The tuning on `place` ended: every game shown it is told.
local function closeAt(place)
    local d = DynoServer.dyno(place)
    local t = d.tuner
    if not t then return end
    d.tuner = nil
    for src in pairs(t.seen) do TriggerClientEvent('whip_autos:client:ecuState', src, place, { open = false }) end
end

--- What a car's ECU can tune here: a turbo for the boost slider, fuel used up for the fuel one.
local function canOf(vehicleId)
    local turbo = exports.whip_core:GetVehicleData(vehicleId, TUNING_TURBO_KEY)   -- a local first: nil arrives as no value
    local fuel = exports.whip_core:GetVehicleStat(vehicleId, 'fuel')
    return { turbo = TuningTurboStage(turbo) ~= nil, fuel = type(fuel) == 'number' }
end

--- The car's tune, cleaned, with the boost slider where its turbo is; nil for no ECU.
local function tuneOf(vehicleId, can)
    local tune = exports.whip_core:GetVehicleData(vehicleId, ECU_KEY)
    if not ShopHasEcu(tune) then return nil end
    local clean = Ecu.clean(tune, can)
    local turbo = exports.whip_core:GetVehicleData(vehicleId, TUNING_TURBO_KEY)
    local stage = TuningTurboStage(turbo)
    if clean and stage then clean.boost = Ecu.notchOf(stage.psi) end
    return clean
end

--- 'whip_autos:ecuOpen': this player tunes the car on `place`'s dyno. `figures` is their game's reading of it
--- (Dyno.figures, its tune left off), for the points and for the games watching. Answers { tune, can, maxPoints }.
local function onOpen(source, _, v, place, figures)
    local f = Dyno.checkFigures(figures)
    if not f then return false, 'The dyno could not read this vehicle' end
    f.ecu = nil
    local t = tunerAt(place)
    if t and t.source ~= source then return false, 'Someone is tuning the car on this dyno' end
    if DynoServer.busy(place) then return false, 'Not while a run is going' end
    if not DynoServer.onDeck(place, v.vehicleId) then return false, 'There is no car on the dyno' end
    local can = canOf(v.vehicleId)
    local tune = tuneOf(v.vehicleId, can)
    if not tune then return false, 'This car has no ECU: fit one at Whiplash' end
    -- a tuner at another dyno lets it go
    for _, other in ipairs(DynoBed.KEYS) do
        local o = tunerAt(other)
        if o and o.source == source and other ~= place then closeAt(other) end
    end
    if t then closeAt(place) end      -- opened again: watchers start over
    local def = exports.whip_core:GetVehicle(v.vehicleId)
    t = { source = source, vehicleId = v.vehicleId, figures = f, can = can, last = {}, seen = {} }
    t.open = { open = true, netId = def and def.netId or false, figures = f, can = can, maxPoints = Ecu.mostPoints(),
               values = tune }
    DynoServer.dyno(place).tuner = t
    relay(place, t, nil)
    return { tune = tune, can = can, maxPoints = Ecu.mostPoints() }
end

--- 'whip_autos:server:ecuClose': the tuner closed the program.
local function onClose(source, _, place)
    local t = tunerAt(place)
    if t and t.source == source then closeAt(place) end
end

--- 'whip_autos:ecuSave': the tune written to the car's ECU, or why not. Answers true.
local function onSave(source, _, place, tune)
    local t = tunerAt(place)
    if not t or t.source ~= source then return false, 'You are not tuning this car' end
    if DynoServer.busy(place) then return false, 'Not while a run is going' end
    if not DynoServer.onDeck(place, t.vehicleId) then return false, 'The car is no longer on the dyno' end
    if not tuneOf(t.vehicleId, t.can) then return false, 'This car has no ECU' end
    local clean, why = Ecu.clean(tune, t.can)
    if not clean then return false, why end
    local most = Ecu.mostPoints()
    if most > 0 then
        local points = Dyno.tunePoints(Dyno.carOf(t.figures), clean)
        if points > most + 1e-6 then return false, ('Over the limit: %+.1f of %g points'):format(points, most) end
    end
    -- the tune, and the boost slider as the turbo's own psi, in one write
    local values = { [ECU_KEY] = Ecu.kept(clean) }
    if clean.boost ~= nil then values[TUNING_TURBO_KEY] = { psi = Ecu.psiOf(clean.boost) } end
    local written, err = exports.whip_core:SetVehicleData(t.vehicleId, values)
    if not written then return false, err or 'The tune could not be written' end
    return true
end

local TONES = { good = true, bad = true, even = true }

--- The changes list from the tuner, checked: at most 8 rows of { label, text, tone }, short words only.
local function checkChanges(list)
    if type(list) ~= 'table' or #list > 8 then return nil end
    local out = {}
    for i, row in ipairs(list) do
        if type(row) ~= 'table' or type(row.label) ~= 'string' or type(row.text) ~= 'string' or not TONES[row.tone] then
            return nil
        end
        out[i] = { label = row.label:sub(1, 24), text = row.text:sub(1, 32), tone = row.tone }
    end
    return out
end

--- What can be focused, hovered or pressed: a slider or a button.
local CONTROLS = {}
for _, s in ipairs(Ecu.SLIDERS) do CONTROLS[s.key] = true end
for _, b in ipairs(Ecu.BUTTONS) do CONTROLS[b] = true end

--- What a state from the tuner may carry, checked: the sliders' values, what is focused, hovered and pressed, the
--- cursor, the points and the changes list, the status line and the view. Anything else is left off (a slider's
--- words, the boost's psi, each game works out from the values).
local function checkState(st)
    if type(st) ~= 'table' then return nil end
    local out = {}
    if st.values ~= nil then
        out.values = Ecu.checkFigure(st.values)
        if not out.values then return nil end
    end
    for _, k in ipairs({ 'focus', 'hover', 'pressed' }) do
        local c = st[k]
        if c ~= nil then
            if c ~= false and not CONTROLS[c] then return nil end
            out[k] = c
        end
    end
    if st.cursor ~= nil then
        if st.cursor == false then
            out.cursor = false
        elseif type(st.cursor) == 'table' then
            local x, y = tonumber(st.cursor[1]), tonumber(st.cursor[2])
            if not (x and y and x >= 0 and y >= 0 and x <= CURSOR_MAX[1] and y <= CURSOR_MAX[2]) then return nil end
            out.cursor = { math.floor(x), math.floor(y) }
        else
            return nil
        end
    end
    if st.points ~= nil then
        local p = tonumber(st.points)
        if st.points ~= false and (not p or p ~= p or p < -1000 or p > 1000) then return nil end
        out.points = st.points == false and false or p
    end
    if st.changes ~= nil then
        out.changes = checkChanges(st.changes)
        if not out.changes then return nil end
    end
    if st.over ~= nil then out.over = st.over == true end
    if st.dirty ~= nil then out.dirty = st.dirty == true end
    if st.status ~= nil then
        if type(st.status) ~= 'string' then return nil end
        out.status = st.status:sub(1, 80)
    end
    if st.view ~= nil then
        if st.view ~= 'program' and st.view ~= 'run' then return nil end
        out.view = st.view
    end
    return out
end

--- 'whip_autos:server:ecuState': what the tuner's program shows now, passed on to every game near the dyno.
local function onState(source, _, place, st)
    local t = tunerAt(place)
    if not t or t.source ~= source then return end
    st = checkState(st)
    if not st or not next(st) then return end
    for k, v in pairs(st) do t.last[k] = v end
    relay(place, t, st)
end

--- Every tuning this player had, ended.
local function dropTuner(src)
    for _, place in ipairs(DynoBed.KEYS) do
        local t = tunerAt(place)
        if t and t.source == src then closeAt(place) end
    end
end

--- A use rate on a car, asked of whip_core (1: the ask taken back, the rest of the asks stand).
local function askRate(vehicleId, stat, rate)
    if rate == 1.0 then
        exports.whip_core:ClearVehicleStatUseRate(vehicleId, stat)
        return
    end
    local ok, why = exports.whip_core:SetVehicleStatUseRate(vehicleId, stat, rate)
    -- a stat this server does not use up (fuel without whip_fuel): nothing to burn faster
    if not ok and not tostring(why):find('unknown vehicle stat', 1, true) then
        print(('[whip_autos] ECU %s rate for vehicle %s: %s'):format(stat, tostring(vehicleId), tostring(why)))
    end
end

--- What a car's tune burns, asked of whip_core: its fuel (every notch right of the middle, the boost's from where its
--- turbo is) and its nitrous (the jet). None without an ECU.
local function askRates(vehicleId)
    local tune = tuneOf(vehicleId, nil)
    askRate(vehicleId, 'fuel', tune and Ecu.fuelRate(tune) or 1.0)
    askRate(vehicleId, 'nitro', tune and Ecu.jet(tune) or 1.0)
end

Whip.register(function()
    Whip.core:SecureCallback('whip_autos:ecuOpen', {
        rateLimit = 1000, burst = 2,
        near = DynoServer.atDyno(2),
        params = {
            { 'vehicle', 'vehicle', { anyOwner = true, session = true } },   -- any car on the dyno, anyone's
            { 'place', 'enum', DynoBed.KEYS },
            { 'figures', 'any' },     -- checked whole (Dyno.checkFigures)
        },
    }, onOpen)

    Whip.core:SecureEvent('whip_autos:server:ecuClose', {
        whileDead = true, requirePlayer = false,     -- dying or logging out closes it too
        rateLimit = 500, burst = 3,
        params = { { 'place', 'enum', DynoBed.KEYS } },
    }, onClose)

    Whip.core:SecureCallback('whip_autos:ecuSave', {
        rateLimit = 1000, burst = 2,
        near = DynoServer.atDyno(1),
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'tune', 'any' },        -- cleaned (Ecu.clean) and its gain checked
        },
    }, onSave)

    Whip.core:SecureEvent('whip_autos:server:ecuState', {
        rateLimit = 40, burst = 30,  -- the cursor, about ten a second while it moves
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'state', 'any' },       -- checked field by field (checkState)
        },
    }, onState)

    -- what every tuned car burns, and each again as its tune or its turbo changes. The ECU coming off takes its boost
    -- with it: the turbo goes back to the boost it was fitted at.
    ---@param change WhipVehicleChange
    Whip.core:OnVehicleDataChanged(ECU_KEY, function(change)
        local vehicleId = change.vehicleId
        if change.cleared then
            local stage = TuningTurboStage(exports.whip_core:GetVehicleData(vehicleId, TUNING_TURBO_KEY))
            if stage and stage.psi ~= PowerTurbo.psi then
                exports.whip_core:SetVehicleData(vehicleId, TUNING_TURBO_KEY, { psi = PowerTurbo.psi })
            end
        end
        askRates(vehicleId)
    end, 'ecuRates', { table = true, now = true })
    ---@param change WhipVehicleChange
    Whip.core:OnVehicleDataChanged(TUNING_TURBO_KEY, function(change) askRates(change.vehicleId) end, 'ecuBoostRate',
        { table = true })
end)

AddEventHandler('playerDropped', function() dropTuner(source) end)

-- whip_core's own events. Believed from anyone: a forged one can only close a tuning early.
AddEventHandler('whip_core:player:logout', function(e)
    if type(e) == 'table' and e.source then dropTuner(e.source) end
end)
AddEventHandler('whip_core:player:died', function(e)
    if type(e) == 'table' and e.source then dropTuner(e.source) end
end)
