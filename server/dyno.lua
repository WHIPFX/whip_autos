-- ============================================
-- whip_autos — the shop's dynos (server)
-- ============================================
-- What each of the shop's dynos (DynoBed.PLACES) is doing, for every game:
--   * Who has it. A run asks for its dyno here first (whip_autos:dynoClaim): one driver to a dyno. A claim only counts
--     while its driver is still at the wheel of that car, and for MAX_S at the most, so a game that vanished or never
--     gave it back does not keep a dyno.
--   * Its run, or its last one: the car's figures, when its clock started, the steps the nitrous bottle opened and
--     shut at, and the step it ended at. That is all a game needs to work the run out itself (shared/dyno.lua gives
--     the same readings for the same figures on every game), so every game near the dynos shows the same run with
--     nothing sent while it runs: the driver tells this file when the run starts, each time the bottle opens or
--     shuts, and when it ends, and this file tells everyone (client/dyno_live.lua). A game that arrives later asks
--     for the lot (whip_autos:dynoRuns). The car each game shows it on is the one claimed, never one a game names.
-- Every way a driver goes ends their run and gives their dyno back: a release, leaving the seat, dying, logging out,
-- disconnecting. A driver who disconnects mid-run left their car hung with its weight taken away on their own game;
-- the game that takes the car over is asked to let it down (whip_autos:client:dynoLetDown).

local MAX_S = 300            -- seconds a claim lasts at the most: a run is never longer (the model stops at 240 s)
local LET_DOWN_MS = 2000     -- a dropped driver's car has changed hands by then
local MAX_STEPS = math.floor(240 / Dyno.STEP) + 1
local SLACK_STEPS = math.floor(2 / Dyno.STEP)       -- a driver's step count may run this far ahead of this clock
local MAX_TOGGLES = 400

--- [place] = { source, vehicleId, at = os.time() }
local claims = {}
--- [place] = the run on it now, or its last: { id, source, netId, car = its figures, look, at = GetGameTimer() when
--- its clock started, toggles = { { step, on } }, endStep, finished }. endStep is nil while it runs.
local runs = {}
local lastId = 0

-- ============================================
-- What every game is told
-- ============================================

--- A run as a game gets it: `ago` is how long its clock has run, in ms, as this is sent; `by` its driver.
local function infoOf(r)
    if not r then return nil end
    return { id = r.id, by = r.source, car = r.car, look = r.look, ago = GetGameTimer() - r.at, toggles = r.toggles,
             endStep = r.endStep, finished = r.finished, netId = r.netId }
end

local function tellAll(place)
    TriggerClientEvent('whip_autos:client:dynoRun', -1, place, infoOf(runs[place]))
end

--- The step a run's clock is at now, as this file reckons it.
local function stepNow(r)
    return math.floor((GetGameTimer() - r.at) / 1000 / Dyno.STEP)
end

--- A run ends at `step` (nil: where its clock is now), and every game is told.
local function endRun(place, step, finished)
    local r = runs[place]
    if not r or r.endStep then return end
    local most = math.min(MAX_STEPS, stepNow(r) + SLACK_STEPS)
    r.endStep = math.max(0, math.min(most, math.floor(tonumber(step) or stepNow(r))))
    r.finished = finished == true
    tellAll(place)
end

-- ============================================
-- Who has each dyno
-- ============================================

--- The claim on a dyno that still counts, or nil. One that does not is let go, and its run ended.
---@param place string
---@return table|nil
local function holding(place)
    local c = claims[place]
    if not c then return nil end
    if os.time() - c.at > MAX_S or exports.whip_core:IsPlayerDrivingVehicle(c.source, c.vehicleId) ~= true then
        claims[place] = nil
        endRun(place, nil, false)
        return nil
    end
    return c
end

--- The game that has a car now is asked to let it down, once it has changed hands.
---@param vehicleId number
local function letDownLater(vehicleId)
    local def = exports.whip_core:GetVehicle(vehicleId)
    local netId = def and def.netId
    if not netId then return end
    SetTimeout(LET_DOWN_MS, function()
        local ent = NetworkGetEntityFromNetworkId(netId)
        if not ent or ent == 0 or not DoesEntityExist(ent) then return end
        local owner = NetworkGetEntityOwner(ent)
        if owner and owner > 0 then TriggerClientEvent('whip_autos:client:dynoLetDown', owner, netId) end
    end)
end

--- Every dyno this player has, given back, and their run on it ended. `gone`: they left the game, so their car is
--- let down by another.
---@param src number
---@param gone boolean|nil
local function dropAll(src, gone)
    for place, c in pairs(claims) do
        if c.source == src then
            claims[place] = nil
            endRun(place, nil, false)
            if gone then letDownLater(c.vehicleId) end
        end
    end
end

-- ============================================
-- A run, as its driver tells it
-- ============================================

--- 'whip_autos:dynoClaim': this driver runs the dyno at `place`, or is told why not.
local function onClaim(source, _, v, place)
    if exports.whip_core:IsPlayerDrivingVehicle(source, v.vehicleId) ~= true then
        return false, 'Only the driver can run the dyno'
    end
    local c = holding(place)
    if c and c.source ~= source then return false, 'Someone else is using this dyno' end
    dropAll(source)      -- one dyno to a driver: one never given back is let go now
    claims[place] = { source = source, vehicleId = v.vehicleId, at = os.time() }
    return true
end

--- 'whip_autos:server:dynoGo': the driver's run has started its clock, on the car they claimed it with.
local function onGo(source, _, place, figures, look)
    local c = holding(place)
    if not c or c.source ~= source then return false, 'You are not on this dyno' end
    figures, look = Dyno.checkFigures(figures), Dyno.checkLook(look)
    if not figures or not look then return false, 'The dyno could not read this vehicle' end
    local def = exports.whip_core:GetVehicle(c.vehicleId)
    lastId = lastId + 1
    runs[place] = { id = lastId, source = source, netId = def and def.netId or nil, car = figures, look = look,
                    at = GetGameTimer(), toggles = {} }
    tellAll(place)
    return true
end

--- 'whip_autos:server:dynoNitrous': the bottle opened or shut, from step `step` on. Quietly dropped when it is not
--- this driver's run going: the run has ended, or the toggle came late.
local function onNitrous(source, _, place, step, on)
    local r = runs[place]
    if not r or r.endStep or r.source ~= source then return end
    local n = #r.toggles
    if n >= MAX_TOGGLES then return end
    local last = r.toggles[n]
    step = math.min(step, stepNow(r) + SLACK_STEPS)
    if last and step < last.step then step = last.step end
    r.toggles[n + 1] = { step = step, on = on }
    TriggerClientEvent('whip_autos:client:dynoNitrous', -1, place, step, on)
end

--- 'whip_autos:server:dynoRelease': the run ended at `step` (played to its end, or stopped), and the dyno is free.
local function onRelease(source, _, place, step, finished)
    local c = claims[place]
    if not c or c.source ~= source then return end
    claims[place] = nil
    local r = runs[place]
    if r and r.source == source then endRun(place, step, finished) end
end

Whip.register(function()
    Whip.core:SecureCallback('whip_autos:dynoClaim', {
        rateLimit = 1000, burst = 2,
        near = {
            -- at that dyno: its place as /whip has it now
            at = function(_, _, _, place)
                local at = type(Config.Dyno) == 'table' and Config.Dyno[DynoBed.PLACE[place].coords]
                if type(at) ~= 'vector3' then return nil end
                return at.x, at.y, at.z
            end,
            range = 10.0,
            message = 'Drive onto the dyno first',
        },
        params = {
            { 'vehicle', 'vehicle', { anyOwner = true, session = true } },   -- any car, street cars too
            { 'place', 'enum', DynoBed.KEYS },
        },
    }, onClaim)

    Whip.core:SecureEvent('whip_autos:server:dynoGo', {
        rateLimit = 1000,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'figures', 'any' },     -- checked whole (Dyno.checkFigures): a clamped figure would work out another run
            { 'look', 'any' },        -- the same (Dyno.checkLook)
        },
    }, onGo)

    Whip.core:SecureEvent('whip_autos:server:dynoNitrous', {
        -- a driver may tap the nitrous key: a refusal here is a bottle the others see wrong
        rateLimit = 50, burst = 20,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'step', 'int', 0, MAX_STEPS },
            { 'on', 'bool' },
        },
    }, onNitrous)

    Whip.core:SecureEvent('whip_autos:server:dynoRelease', {
        whileDead = true,          -- dying mid-run still gives the dyno back
        requirePlayer = false,     -- and so does logging out (the player is closing then)
        rateLimit = 500, burst = 3,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'step', 'int', 0, MAX_STEPS },
            { 'finished', 'bool' },
        },
    }, onRelease)

    -- a game arriving: every dyno's run, or its last
    Whip.core:SecureCallback('whip_autos:dynoRuns', {
        rateLimit = 2000, burst = 2, whileDead = true,
    }, function()
        local out = {}
        for _, place in ipairs(DynoBed.KEYS) do
            if runs[place] then holding(place) end     -- a run whose driver has gone is ended first
            out[place] = infoOf(runs[place]) or false
        end
        return out
    end)
end)

AddEventHandler('playerDropped', function()
    dropAll(source, true)
end)

-- whip_core's own events. Believed from anyone: a forged one can only end a run early.
AddEventHandler('whip_core:player:logout', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source) end
end)

AddEventHandler('whip_core:player:died', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source) end
end)

AddEventHandler('whip_core:vehicle:exited', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source) end
end)

AddEventHandler('whip_core:vehicle:entered', function(e)
    -- moved to another seat of the same car
    if type(e) == 'table' and e.source and e.seat ~= -1 then dropAll(e.source) end
end)
