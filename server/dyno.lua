-- ============================================
-- whip_autos — the shop's dynos (server)
-- ============================================
-- What each of the shop's dynos (DynoBed.PLACES) is doing, for every game, kept in one record a dyno (dynos, below):
--   * Who runs it. A run asks for its dyno here first (whip_autos:dynoClaim): one run to a dyno. The game that runs
--     it is its driver's, or, for a car nobody sits in (started from the dyno's red button), the game of whoever
--     pressed it. A claim only counts while that still holds: the driver at the wheel of that car, or nobody at the
--     wheel of an empty one; and for MAX_S at the most, so a game that vanished or never gave it back does not keep
--     a dyno. An empty car is only started with a key that fits it in its ignition, as a driver with that key could.
--   * Its run, or its last one: the car's figures, when its clock started, the steps the nitrous bottle opened and
--     shut at, the step it was cut short at, and the step it ended at. That is all a game needs to work the run out
--     itself (shared/dyno.lua gives the same readings for the same figures on every game), so every game near the
--     dynos shows the same run with nothing sent while it runs: the game running it tells this file when the run
--     starts, each time the bottle opens or shuts, when it is cut short and when it ends, and this file tells
--     everyone (client/dyno_live.lua). A game that arrives later asks for the lot (whip_autos:dynoRuns). The car each
--     game shows it on is the one claimed, never one a game names.
--   * Anyone at a dyno can stop its run (whip_autos:server:dynoStop): the game running it is asked to cut it short.
--   * Anyone at a dyno can tie down the car on it, or let it go, between runs (The straps, below). A run on a car not
--     tied down may wobble (wobbleFor, picked here as it starts): stopped within its window it is a cut like any
--     other; not stopped, the game running it is told the car comes off the rollers (whip_autos:client:dynoCrash),
--     and every game shows the emergency stop.
--   * Its settings (whip_autos:server:dynoSettings, set by anyone at it): build boost, auto nitrous from an rpm, and
--     the road run (0-30, 0-60 and 0-100 mph, simulated) in place of the power pull.
--     A run takes them as it claims the dyno, with the seconds the car's real bottle holds, and every game works the
--     run out with them. What auto nitrous burns comes off the bottle as it burns: this file steps its own copy of
--     the run a little behind its clock and bills it every BILL_MS, and settles it exactly at the run's end.
--   * Who tunes the car on it (server/ecu.lua keeps its tuner in the dyno's record): while someone tunes, its runs are
--     theirs only.
-- Every way a run's game goes ends it and gives the dyno back: a release, the driver leaving the seat or dying,
-- logging out, disconnecting. A game that disconnects mid-run left the car hung with its weight taken away; the game
-- that takes the car over is asked to let it down (whip_autos:client:dynoLetDown).

local MAX_S = 300            -- seconds a claim lasts at the most: a run is never longer (the model stops at Dyno.MOST_S)
local LET_DOWN_MS = 2000     -- a dropped game's car has changed hands by then
local MAX_STEPS = math.floor(Dyno.MOST_S / Dyno.STEP) + 1
local SLACK_STEPS = math.floor(2 / Dyno.STEP)       -- a game's step count may run this far ahead of this clock
local MAX_TOGGLES = 400
local MAX_REDOS = 20         -- a run's toggles heard after it was billed past them, at the most: each works it out anew

--- [place] = everything about one of the shop's dynos, a record for each of DynoBed.KEYS (every event's `place` is
--- one of them):
---   claim     who runs it now: { source = the game running it, vehicleId, at = os.time(), empty = nobody sits at the
---             car's wheel, settings = the run's (its dyno's as it claimed it: settingsFor), started = its run has
---             begun (one to a claim: onGo) }; nil for nobody
---   run       the run on it now, or its last: { id, source, netId, vehicleId, car = its figures, look, settings, at =
---             GetGameTimer() when its clock started, toggles = { { step, on } }, cutStep, endStep, finished, wobble (a
---             car not tied down: wobbleFor's), stopStep = this clock's step when someone at the dyno first pressed
---             stop, crashAsked, crashStep = the step the car came off the rollers, bill (startBill's), redos = the
---             toggles heard after it was billed past them }. endStep is nil while it runs
---   tie       the car tied down on it (The straps, below); nil for none
---   settings  its settings, as whoever was last at it set them: { buildBoost, nosRpm (0: off), road (the road run in
---             place of the power pull) }. Kept while the server runs; a run takes them as it claims its dyno, so a
---             change goes to the next run
---   tuner     who tunes the car on it (server/ecu.lua's); nil for nobody
local dynos = {}
for _, place in ipairs(DynoBed.KEYS) do dynos[place] = { settings = Dyno.NO_SETTINGS } end
local lastId = 0

--- A dyno's place as /whip has it now: where its bed stands and which way it faces, or nil.
---@return vector3|nil at, number heading
local function placeOf(place)
    return DynoBed.placeOf(DynoBed.PLACE[place])
end

--- Where a car is now, or nil.
local function carAt(vehicleId)
    local def = exports.whip_core:GetVehicle(vehicleId)
    local ent = def and def.netId and NetworkGetEntityFromNetworkId(def.netId)
    if not ent or ent == 0 or not DoesEntityExist(ent) then return nil end
    return GetEntityCoords(ent)
end

--- Is that car on the deck of `place`'s dyno now (not its ramps, not the next dyno)?
---@param place string
---@param vehicleId number
---@return boolean
local function carOnDeck(place, vehicleId)
    local at, heading = placeOf(place)
    local p = at and carAt(vehicleId)
    return p ~= nil and DynoBed.onDeck(at, heading, p)
end

-- ============================================
-- What every game is told
-- ============================================

--- A run as a game gets it: `ago` is how long its clock has run, in ms, as this is sent; `by` the game running it.
local function infoOf(r)
    if not r then return nil end
    return { id = r.id, by = r.source, car = r.car, look = r.look, settings = r.settings, ago = GetGameTimer() - r.at,
             toggles = r.toggles, cutStep = r.cutStep, endStep = r.endStep, finished = r.finished, netId = r.netId,
             wobble = r.wobble, crashStep = r.crashStep }
end

local function tellAll(place)
    TriggerClientEvent('whip_autos:client:dynoRun', -1, place, infoOf(dynos[place].run))
end

--- The step a run's clock is at now, as this file reckons it.
local function stepNow(r)
    return math.floor((GetGameTimer() - r.at) / 1000 / Dyno.STEP)
end

--- A step a game names, kept to what this file's clock allows.
local function stepOf(r, step)
    return math.max(0, math.min(MAX_STEPS, stepNow(r) + SLACK_STEPS, math.floor(tonumber(step) or stepNow(r))))
end

-- ============================================
-- The straps
-- ============================================
-- Anyone at a dyno ties the car on it down (whip_autos:dynoTie), or lets it go (whip_autos:dynoUntie), between runs.
-- Their game has put the car on its seat on the rollers first (client/dyno_tie.lua); here its straps are made by
-- whip_rope, slack, and taken in until they are tight (SetRopeLength), as a ratchet strap is. The bed is every game's
-- own prop, so the bed's end of each strap is a fixed point in the world, worked out here from the dyno's place on
-- the floor its bed stands on there (each game finds that floor and stands its bed on it; the tie says how high it
-- is), as every game works out the hook it hangs from (DynoBed.strapLine); the car's end is on the car. The car stays
-- tied through its runs, held by its straps alone (they are whip_rope ropes like any other), until it is let go: the
-- straps are let out and taken off. A tied car that has gone, left its dyno's deck, or lost its straps is let go of.

local STRAP_LOOSE, STRAP_SPARE = 1.12, 0.05     -- a strap as it is put on: the gap, this much longer, and this much more
local STRAP_TIGHT = 0.99      -- taken in to a little under the gap: tight
local TIGHTEN_S, LOOSEN_S = 1.6, 0.6
local TIE_CHECK_MS = 2000
local FLOOR_M = 1.5           -- the floor a tie names is this near its dyno's place's height at the most

-- A dyno's tie: { id, vehicleId, netId, look = { straps, along, carZ, floor }, state = 'tying' (its straps on, and
-- taken in) | 'releasing' (let out, then taken off), ropes = { { id, gap } } }
local lastTie = 0
local watchingTies = false

--- A tie as a game gets it.
local function tieInfo(t)
    if not t then return nil end
    return { id = t.id, netId = t.netId, look = t.look, state = t.state }
end

local function tellTie(place)
    TriggerClientEvent('whip_autos:client:dynoTie', -1, place, tieInfo(dynos[place].tie))
end

--- Is the car on `place`'s dyno tied down (and not being let go)?
local function tiedDown(place, vehicleId)
    local t = dynos[place].tie
    return t ~= nil and t.vehicleId == vehicleId and t.state ~= 'releasing'
end

--- Is a car tied down on any dyno?
local function anyTie()
    for _, d in pairs(dynos) do
        if d.tie then return true end
    end
    return false
end

--- A tie's straps made, slack, and taken in. Its presser's game builds them first (`source`), as whip_rope does a
--- player's.
local function strapsOn(place, t, source)
    local at, heading = placeOf(place)
    if not at then return end
    at = vector3(at.x, at.y, t.look.floor)      -- the bed stands on the floor there
    for _, s in ipairs(t.look.straps) do
        local eye, _, from, to = DynoBed.strapLine(at, heading, s, t.look)
        if eye then
            local gap = #(to - from)
            local ok, id = pcall(function()
                return exports.whip_rope:CreateRope({
                    origin = { type = 'fixed', pos = { x = from.x, y = from.y, z = from.z } },
                    tail = { type = 'vehicle', netId = t.netId, offset = { x = s.x, y = s.y, z = s.z } },
                    length = gap * STRAP_LOOSE + STRAP_SPARE,
                    player = source, kind = 'dyno_strap', locked = true, look = DynoBed.STRAP.look,
                    -- a strap runs taut from the bed to its own car: it probes the ground only, so a still one costs
                    -- nothing for the cars and props beside it
                    collide = { vehicles = false, props = false },
                    -- its ratchet rides on it, where it hangs (a whip_rope without `attach` draws it without)
                    attach = { { model = GetHashKey(DynoBed.STRAP.ratchet), at = DynoBed.STRAP.ratchetAt, from = 'origin' } },
                })
            end)
            if ok and id then
                t.ropes[#t.ropes + 1] = { id = id, gap = gap }
                -- a whip_rope without SetRopeLength leaves it slack
                pcall(function() exports.whip_rope:SetRopeLength(id, gap * STRAP_TIGHT, TIGHTEN_S) end)
            end
        end
    end
end

--- A tie's straps let out (`now`: taken off at once).
local function strapsOff(t, now)
    for _, rope in ipairs(t.ropes) do
        if now then
            pcall(function() exports.whip_rope:RemoveRope(rope.id) end)
        else
            pcall(function() exports.whip_rope:SetRopeLength(rope.id, rope.gap * STRAP_LOOSE + STRAP_SPARE, LOOSEN_S) end)
        end
    end
    if now then t.ropes = {} end
end

--- A tie let go of at once: its straps off, and every game told.
local function untieNow(place)
    local d = dynos[place]
    local t = d.tie
    if not t then return end
    strapsOff(t, true)
    d.tie = nil
    tellTie(place)
end

-- ============================================
-- Auto nitrous, billed
-- ============================================
-- What auto nitrous burned of the car's real bottle, taken off it: the run worked out again here from what every
-- game has (never the client's count), as the bottle's own burn is billed on the road. An emptied bottle comes off
-- the car, as one burned dry on the road does.

local BILL_MS = 250
local BILL_LAG = math.floor(0.4 / Dyno.STEP)    -- steps behind the run's clock: a stop is heard before it is billed past
local billing = false

--- Seconds of nitrous taken off a car's bottle (negative: put back). An emptied bottle comes off the car, as one burned
--- dry on the road does; nothing is put back on a car whose bottle has gone.
local function bottleTake(vehicleId, seconds)
    if seconds == 0 or exports.whip_core:HasVehicleStat(vehicleId, 'nitro') ~= true then return end
    local amount = seconds * PowerNitrous.burnPerSec
    local had = exports.whip_core:GetVehicleStat(vehicleId, 'nitro')   -- a local first: nil arrives as no value
    local left = (tonumber(had) or 0) - amount
    if left <= 0.01 then
        exports.whip_core:ClearVehicleStat(vehicleId, 'nitro')
    else
        exports.whip_core:AddVehicleStat(vehicleId, 'nitro', -amount, 'whip_autos:dyno')
    end
end

--- Has a run's own copy been worked out past `step` already?
local function billedPast(r, step)
    return r.bill ~= nil and r.bill.f.run.count >= step
end

--- A change to a run heard at `step` (a toggle, a cut, a crash): its own copy, if worked out past that step already,
--- is worked out again from its start at the next bill (billTo).
local function rebillFrom(r, step)
    if billedPast(r, step) then r.bill.redo = true end
end

--- What a run's auto nitrous has burned up to `upTo`, taken off the bottle less what was taken already. Its own copy
--- is stepped from its record as every game steps it (Dyno.follow); one marked `redo`, or past `upTo`, is worked out
--- again from its start first.
local function billTo(r, upTo)
    local b = r.bill
    if b.redo or b.f.run.count > upTo then b.f, b.redo = Dyno.follow(Dyno.carOf(r.car), r.settings, r), false end
    b.f.to(upTo)
    local used = b.f.run.autoNitrous
    bottleTake(r.vehicleId, used - r.bill.billed)
    r.bill.billed = used
end

--- Every BILL_MS while a run with auto nitrous goes: each billed up to BILL_LAG behind its clock.
local function billLoop()
    if billing then return end
    billing = true
    CreateThread(function()
        while true do
            Wait(BILL_MS)
            local any = false
            for place, d in pairs(dynos) do
                local r = d.run
                if r and r.bill and not r.endStep then
                    any = true
                    local ok, err = pcall(billTo, r, stepNow(r) - BILL_LAG)
                    if not ok then
                        print(('[whip_autos] the %s dyno\'s nitrous could not be billed: %s'):format(place, tostring(err)))
                        r.bill = nil
                    end
                end
            end
            if not any then break end
        end
        billing = false
    end)
end

--- A run's auto nitrous billed as it burns, from its start (onGo).
local function startBill(r)
    local s = r.settings
    if not (s and s.nosRpm > 0 and s.bottle > 0 and r.vehicleId) then return end
    r.bill = { f = Dyno.follow(Dyno.carOf(r.car), s, r), billed = 0.0 }
    billLoop()
end

--- The run's end: its auto nitrous billed to the end exactly, and the difference settled.
local function billNitrous(r)
    if not r.bill then return end
    local ok, err = pcall(billTo, r, r.endStep)
    if not ok then print(('[whip_autos] a dyno run\'s nitrous could not be billed: %s'):format(tostring(err))) end
    r.bill = nil
end

--- A run ends at `step` (nil: where its clock is now), and every game is told.
local function endRun(place, step, finished)
    local r = dynos[place].run
    if not r or r.endStep then return end
    r.endStep = stepOf(r, step)
    r.finished = finished == true
    billNitrous(r)
    tellAll(place)
end

-- ============================================
-- Who runs each dyno
-- ============================================

--- Does a claim still hold: the driver at the wheel of that car, or nobody at the wheel of an empty one?
local function holds(c)
    if os.time() - c.at > MAX_S then return false end
    if c.empty then
        if not exports.whip_core:GetVehicle(c.vehicleId) then return false end
        local driver = exports.whip_core:GetVehicleDriver(c.vehicleId)     -- a local first: nil arrives as no value
        return driver == nil
    end
    return exports.whip_core:IsPlayerDrivingVehicle(c.source, c.vehicleId) == true
end

--- The claim on a dyno that still holds, or nil. One that does not is let go, and its run ended.
---@param place string
---@return table|nil
local function holding(place)
    local d = dynos[place]
    local c = d.claim
    if not c then return nil end
    if not holds(c) then
        d.claim = nil
        endRun(place, nil, false)
        return nil
    end
    return c
end

--- Is `place`'s dyno busy with a run: one going, or claimed for one? Nothing else is done on a dyno then (a tie, an
--- ECU opened or written: server/ecu.lua asks too).
---@param place string
---@return boolean
local function busy(place)
    local r = dynos[place].run
    return holding(place) ~= nil or (r ~= nil and not r.endStep)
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

--- Every dyno this game runs, given back, and its run there ended. `gone`: it left the game, so the car is let down
--- by another. `driving`: only the runs it drives (it left the seat, or died at the wheel); an empty car's run goes on.
---@param src number
---@param gone boolean|nil
---@param driving boolean|nil
local function dropAll(src, gone, driving)
    for place, d in pairs(dynos) do
        local c = d.claim
        if c and c.source == src and not (driving and c.empty) then
            d.claim = nil
            endRun(place, nil, false)
            if gone then letDownLater(c.vehicleId) end
        end
    end
end

--- A run's settings, taken as it claims its dyno: the dyno's, and for auto nitrous the seconds the car's bottle holds
--- now (none with no bottle: it never opens).
---@return table settings  { buildBoost, nosRpm, bottle, road }
local function settingsFor(place, vehicleId)
    local s = dynos[place].settings
    local bottle = 0.0
    if s.nosRpm > 0 and exports.whip_core:HasVehicleStat(vehicleId, 'nitro') == true then
        local had = exports.whip_core:GetVehicleStat(vehicleId, 'nitro')   -- a local first: nil arrives as no value
        bottle = (tonumber(had) or 0) / PowerNitrous.burnPerSec
    end
    return { buildBoost = s.buildBoost, nosRpm = s.nosRpm, bottle = bottle, road = s.road == true }
end

--- 'whip_autos:dynoClaim': this game runs the dyno at `place` on that car, or is told why not. `empty`: nobody sits
--- at its wheel, and this player started it from the dyno. Answers the run's settings (settingsFor).
local function onClaim(source, _, v, place, empty)
    -- one of the ten with no place in Config.Dyno.Places stands nowhere
    if not placeOf(place) then return false, 'This dyno is not in the shop' end
    -- a car being tuned is run by its tuner only
    local tuner = dynos[place].tuner
    if tuner and tuner.source ~= source then return false, 'Someone is tuning the car on this dyno' end
    if empty then
        local driver = exports.whip_core:GetVehicleDriver(v.vehicleId)
        if driver then return false, Dyno.SEAT_TAKEN end
        if not carOnDeck(place, v.vehicleId) then return false, 'There is no car on the dyno' end
        local ok, inIgnition = pcall(function() return exports.whip_core:IsVehicleKeyInIgnition(v.vehicleId) end)
        if not ok then return false, 'This server cannot tell whether the key is in the ignition' end
        if inIgnition ~= true then return false, 'The key is not in the ignition' end
    elseif exports.whip_core:IsPlayerDrivingVehicle(source, v.vehicleId) ~= true then
        return false, 'Only the driver can run the dyno'
    elseif not carOnDeck(place, v.vehicleId) then
        return false, 'Drive onto the dyno first'
    end
    local c = holding(place)
    if c and c.source ~= source then return false, 'Someone else is using this dyno' end
    -- a game runs any number of dynos, one car to each: only this car's claim on another dyno matters
    for other, d in pairs(dynos) do
        local o = other ~= place and holding(other)
        if o and o.vehicleId == v.vehicleId then
            if o.source ~= source then return false, 'This car is on another dyno' end
            d.claim = nil      -- never given back: let go now
            endRun(other, nil, false)
        end
    end
    -- this game's own claim here, never given back, and its run: ended first, so a new run is never put over one that
    -- goes on (its nitrous never settled)
    dynos[place].claim = nil
    endRun(place, nil, false)
    local runSettings = settingsFor(place, v.vehicleId)
    dynos[place].claim = { source = source, vehicleId = v.vehicleId, at = os.time(), empty = empty == true,
                           settings = runSettings }
    return runSettings
end

-- ============================================
-- Tying down and letting go
-- ============================================

--- Are a tie's straps still out? Asked of whip_rope; one that cannot say (stopped, or an error) has none.
local function strapped(t)
    if GetResourceState('whip_rope') ~= 'started' or not t.ropes[1] then return false end
    local ok, rope = pcall(function() return exports.whip_rope:GetRope(t.ropes[1].id) end)
    return ok and type(rope) == 'table'
end

--- Every TIE_CHECK_MS while a car is tied down: one that has gone, or left its dyno's deck, or lost its straps
--- (whip_rope stopped, or took them away), is let go of.
local function watchTies()
    if watchingTies then return end
    watchingTies = true
    CreateThread(function()
        while anyTie() do
            Wait(TIE_CHECK_MS)
            for place, d in pairs(dynos) do
                local t = d.tie
                if t and t.state ~= 'releasing' and (not carOnDeck(place, t.vehicleId) or not strapped(t)) then
                    untieNow(place)
                end
            end
        end
        watchingTies = false
    end)
end

--- 'whip_autos:dynoTie': the car on `place`'s dyno, put on its seat by the presser's game, tied down: `look` is where
--- it sits, where its straps go and the floor its bed stands on (DynoBed.checkTie). Only a car on that dyno's deck,
--- nobody at its wheel, on no run.
local function onTie(source, _, v, place, look)
    look = DynoBed.checkTie(look)
    if not look then return false, 'The dyno could not read this vehicle' end
    if GetResourceState('whip_rope') ~= 'started' then return false, 'This server has no straps for the dyno' end
    local d = dynos[place]
    if d.tie then
        return false, d.tie.vehicleId == v.vehicleId and 'This car is tied down already' or 'A car is tied down on this dyno already'
    end
    if busy(place) then return false, 'Not while a run is going' end
    for _, o in pairs(dynos) do
        if o.tie and o.tie.vehicleId == v.vehicleId then return false, 'This car is tied down on another dyno' end
    end
    for other, o in pairs(dynos) do
        if o.claim and o.claim.vehicleId == v.vehicleId and holding(other) then return false, 'This car is on a run' end
    end
    if exports.whip_core:GetVehicleDriver(v.vehicleId) then return false, 'Someone is at the wheel' end
    local at = placeOf(place)
    if not at or math.abs(look.floor - at.z) > FLOOR_M then return false, 'The dyno could not read this vehicle' end
    if not carOnDeck(place, v.vehicleId) then return false, 'There is no car on the dyno' end
    local def = exports.whip_core:GetVehicle(v.vehicleId)
    if not (def and def.netId) then return false, 'There is no car on the dyno' end
    lastTie = lastTie + 1
    local t = { id = lastTie, vehicleId = v.vehicleId, netId = def.netId, look = look, state = 'tying', ropes = {} }
    d.tie = t
    strapsOn(place, t, source)
    if #t.ropes == 0 then
        d.tie = nil
        return false, 'The straps could not be put on'
    end
    tellTie(place)
    watchTies()
    return true
end

--- 'whip_autos:dynoUntie': the car on `place`'s dyno let go: its straps let out, then taken off.
local function onUntie(_, _, place)
    local d = dynos[place]
    local t = d.tie
    if not t or t.state == 'releasing' then return false, 'Nothing is tied down on this dyno' end
    if busy(place) then return false, 'Not while a run is going' end
    t.state = 'releasing'
    strapsOff(t, false)
    tellTie(place)
    SetTimeout(math.floor(LOOSEN_S * 1000) + 100, function()
        if d.tie == t then untieNow(place) end
    end)
    return true
end

-- ============================================
-- A run on a car not tied down
-- ============================================
-- A car run on the dyno without its straps may start to wobble on the rollers, WOBBLE of the time. From then the
-- dyno's emergency stop has a few seconds to stop the run (a cut), or the car comes off the rollers (a crash). Picked
-- here as the run starts (onGo), and every game is told with the run.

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

--- A wobble for a run of `car` (the model's) on a dyno with `settings`, or nil for none: { from, crash = the steps it
--- starts at and the car comes off at, dir = the way it comes off in degrees from the bed's heading }. `random` is
--- math.random's kind: random() a number from 0 to 1. It starts while the engine still drives the roller, the window
--- inside it, however the driver uses the bottle: inside the shortest the drive can be (the bottle open the whole way).
---@param car table
---@param settings table|nil
---@param random fun(): number
---@return table|nil wobble
local function wobbleFor(car, settings, random)
    if random() >= WOBBLE then return nil end
    local driveTo = math.min(driveOf(car, settings, false), driveOf(car, settings, true))
    local window = WOBBLE_WINDOW[1] + (WOBBLE_WINDOW[2] - WOBBLE_WINDOW[1]) * random()
    local latest = math.max(WOBBLE_AFTER, driveTo - window)
    local from = WOBBLE_AFTER + (latest - WOBBLE_AFTER) * random()
    return { from = math.floor(from / Dyno.STEP), crash = math.floor((from + window) / Dyno.STEP),
             dir = math.floor(random() * 360.0) }
end

-- A wobble's end: the stop counts if it was pressed (or the run cut) by the step the car comes off; this file looks
-- JUDGE_MS after that step on its clock, for a stop on its way to be heard. The game running the run then has
-- CRASH_WAIT_MS to say which step its car came off at, or it is taken to be that step.
local JUDGE_MS = 500
local CRASH_WAIT_MS = 1500

--- A wobbling run's end: stopped in time, or the car comes off the rollers.
local function judge(place, r)
    if dynos[place].run ~= r or r.endStep or r.crashStep then return end
    local w = r.wobble
    if (r.cutStep and r.cutStep <= w.crash) or (r.stopStep and r.stopStep <= w.crash) then return end
    r.crashAsked = true
    TriggerClientEvent('whip_autos:client:dynoCrash', r.source, place, r.id)
    SetTimeout(CRASH_WAIT_MS, function()
        if dynos[place].run ~= r or r.crashStep or r.endStep then return end
        r.crashStep = w.crash
        rebillFrom(r, r.crashStep)
        tellAll(place)
    end)
end

-- ============================================
-- A run, as the game running it tells it
-- ============================================

--- 'whip_autos:server:dynoGo': the run has started its clock, on the car it was claimed with: once a claim. A car not
--- tied down may wobble (wobbleFor): judged when its window is up.
local function onGo(source, _, place, figures, look)
    local c = holding(place)
    if not c or c.source ~= source then return false, 'You are not on this dyno' end
    -- a run is begun once: its wobble is worked out once, and the run going is never put over
    if c.started then return false, 'This run has started already' end
    figures, look = Dyno.checkFigures(figures), DynoBed.checkLook(look)
    if not figures or not look then return false, 'The dyno could not read this vehicle' end
    c.started = true
    local def = exports.whip_core:GetVehicle(c.vehicleId)
    local wobble = nil
    if not tiedDown(place, c.vehicleId) then
        local ok, w = pcall(wobbleFor, Dyno.carOf(figures), c.settings, math.random)
        if ok then wobble = w else print(('[whip_autos] a dyno run\'s wobble could not be worked out: %s'):format(tostring(w))) end
    end
    lastId = lastId + 1
    local r = { id = lastId, source = source, netId = def and def.netId or nil, vehicleId = c.vehicleId, car = figures,
                look = look, settings = c.settings, at = GetGameTimer(), toggles = {}, wobble = wobble }
    dynos[place].run = r
    startBill(r)
    tellAll(place)
    if wobble then
        SetTimeout(math.max(0, math.floor(wobble.crash * Dyno.STEP * 1000) + JUDGE_MS), function() judge(place, r) end)
    end
    return true
end

--- 'whip_autos:server:dynoCrashed': the game running the run took its car off the rollers before step `step`, as it
--- was told to (judge).
local function onCrashed(source, _, place, step)
    local r = dynos[place].run
    if not r or r.endStep or r.source ~= source or r.crashStep or not r.crashAsked then return end
    r.crashStep = math.max(r.wobble.crash, stepOf(r, step))
    rebillFrom(r, r.crashStep)
    tellAll(place)
end

--- Is `place`'s run going, and run by this game?
local function ownRun(source, place)
    local r = dynos[place].run
    if not r or r.endStep or r.source ~= source then return nil end
    return r
end

--- 'whip_autos:server:dynoNitrous': the bottle opened or shut, from step `step` on. Quietly dropped when it is not
--- this game's run going: the run has ended, or the word came late. A game's steps only go on: a toggle before the
--- last one's step is dropped, and one at the same step stands in for it (the model takes the last toggle at a step,
--- Dyno.follow). One heard after the run was billed past it works the run out again: MAX_REDOS of those a run.
local function onNitrous(source, _, place, step, on)
    local r = ownRun(source, place)
    if not r or #r.toggles >= MAX_TOGGLES then return end
    local last = r.toggles[#r.toggles]
    step = stepOf(r, step)
    if last and (step < last.step or (step == last.step and on == last.on)) then return end
    local redo = billedPast(r, step)
    if redo then
        if (r.redos or 0) >= MAX_REDOS then return end
        r.redos = (r.redos or 0) + 1
    end
    if last and step == last.step then
        last.on = on
    else
        r.toggles[#r.toggles + 1] = { step = step, on = on }
    end
    if redo then r.bill.redo = true end
    TriggerClientEvent('whip_autos:client:dynoNitrous', -1, place, step, on)
end

--- 'whip_autos:server:dynoCut': the run was cut short before step `step`: the coast from there, its pull incomplete.
local function onCut(source, _, place, step)
    local r = ownRun(source, place)
    if not r or r.cutStep then return end
    r.cutStep = stepOf(r, step)
    -- its nitrous billed past the cut: worked out again (what it took past it goes back)
    rebillFrom(r, r.cutStep)
    tellAll(place)
end

--- 'whip_autos:server:dynoStop': anyone at the dyno stops its run: the game running it cuts it short.
local function onStop(_, _, place)
    local c = holding(place)
    local r = dynos[place].run
    if not c or not r or r.endStep or r.source ~= c.source then return false, 'No run is going on this dyno' end
    -- a wobble is stopped by the press, as this clock has it, whenever the cut is made
    r.stopStep = r.stopStep or stepNow(r)
    TriggerClientEvent('whip_autos:client:dynoCut', c.source, place)
    return true
end

--- 'whip_autos:server:dynoRelease': the run ended at `step` (played to its end, or stopped), and the dyno is free.
local function onRelease(source, _, place, step, finished)
    local d = dynos[place]
    local c = d.claim
    if not c or c.source ~= source then return end
    d.claim = nil
    local r = d.run
    if r and r.source == source then endRun(place, step, finished) end
end

--- 'whip_autos:server:dynoSettings': whoever is at a dyno sets its settings for the runs to come; every game is told.
local function onSettings(_, _, place, buildBoost, nosRpm, road)
    local d = dynos[place]
    d.settings = Dyno.cleanSettings({ buildBoost = buildBoost, nosRpm = nosRpm, road = road })
    TriggerClientEvent('whip_autos:client:dynoSettings', -1, place, d.settings)
    return true
end

--- At the dyno: within reach of its place as /whip has it now, the place being the `n`th of the message's values.
local function atDyno(n)
    return {
        -- The dyno is its bed and its screen stand, which may stand apart (DynoBed.standOf): whichever is nearer.
        at = function(source, _, ...)
            local place = (select(n, ...))
            local at = placeOf(place)
            if not at then return nil end
            local stand = DynoBed.standOf(DynoBed.PLACE[place])
            local ped = GetPlayerPed(source)
            if stand and ped and ped ~= 0 then
                local me = GetEntityCoords(ped)
                if #(me - stand) < #(me - at) then at = stand end
            end
            return at.x, at.y, at.z
        end,
        range = 10.0,
        message = 'Go to the dyno first',
    }
end
local AT_DYNO = atDyno(1)

--- What server/ecu.lua asks of the dynos:
---   dyno(place)              the dyno's record (dynos, above), where server/ecu.lua keeps its tuner
---   placeOf(place)           where it stands and which way it faces, or nil
---   onDeck(place, vehicleId) is that car on its deck now?
---   busy(place)              a run going on it, or claimed for one?
---   atDyno(n)                `near` for an event whose `n`th value is a dyno's place
--- and wobbleFor(car, settings, random), the wobble a run on a car not tied down is given (tests/run.lua reads it).
DynoServer = {
    dyno = function(place) return dynos[place] end,
    placeOf = placeOf, onDeck = carOnDeck, busy = busy, atDyno = atDyno, wobbleFor = wobbleFor,
}

Whip.register(function()
    Whip.core:SecureCallback('whip_autos:dynoClaim', {
        rateLimit = 1000, burst = 2,
        near = atDyno(2),
        params = {
            { 'vehicle', 'vehicle', { anyOwner = true, session = true } },   -- any car, street cars too
            { 'place', 'enum', DynoBed.KEYS },
            { 'empty', 'bool', false },
        },
    }, onClaim)

    Whip.core:SecureEvent('whip_autos:server:dynoGo', {
        rateLimit = 1000,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'figures', 'any' },     -- checked whole (Dyno.checkFigures): a clamped figure would work out another run
            { 'look', 'any' },        -- the same (DynoBed.checkLook)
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

    Whip.core:SecureEvent('whip_autos:server:dynoCut', {
        rateLimit = 500, burst = 2,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'step', 'int', 0, MAX_STEPS },
        },
    }, onCut)

    Whip.core:SecureEvent('whip_autos:server:dynoCrashed', {
        rateLimit = 500, burst = 2,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'step', 'int', 0, MAX_STEPS },
        },
    }, onCrashed)

    Whip.core:SecureCallback('whip_autos:dynoTie', {
        rateLimit = 1000, burst = 2,
        near = atDyno(2),
        params = {
            { 'vehicle', 'vehicle', { anyOwner = true, session = true } },   -- any car, street cars too
            { 'place', 'enum', DynoBed.KEYS },
            { 'look', 'any' },        -- checked whole (DynoBed.checkTie)
        },
    }, onTie)

    Whip.core:SecureCallback('whip_autos:dynoUntie', {
        rateLimit = 1000, burst = 2,
        near = AT_DYNO,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
        },
    }, onUntie)

    Whip.core:SecureEvent('whip_autos:server:dynoStop', {
        rateLimit = 1000, burst = 2,
        near = AT_DYNO,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
        },
    }, onStop)

    Whip.core:SecureEvent('whip_autos:server:dynoRelease', {
        whileDead = true,          -- dying mid-run still gives the dyno back
        requirePlayer = false,     -- and so does logging out (the player is closing then)
        -- a game leaving the dynos gives back every one it runs at once (client/dyno.lua stopAll)
        rateLimit = 500, burst = DynoBed.MOST,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'step', 'int', 0, MAX_STEPS },
            { 'finished', 'bool' },
        },
    }, onRelease)

    Whip.core:SecureEvent('whip_autos:server:dynoSettings', {
        rateLimit = 500, burst = 3,
        near = AT_DYNO,
        params = {
            { 'place', 'enum', DynoBed.KEYS },
            { 'buildBoost', 'bool' },
            { 'nosRpm', 'int', 0, Dyno.MOST_NOS_RPM },     -- 0: off
            { 'road', 'bool' },
        },
    }, onSettings)

    -- a game arriving: every dyno's run, or its last, every dyno's settings, and the car tied down on each
    Whip.core:SecureCallback('whip_autos:dynoRuns', {
        rateLimit = 2000, burst = 2, whileDead = true,
    }, function()
        ---@type table<string, any>  [place] = its run's info or false, settings = [place] = its settings, ties =
        ---[place] = its tie or false
        local out = { settings = {}, ties = {} }
        for _, place in ipairs(DynoBed.KEYS) do
            local d = dynos[place]
            if d.run then holding(place) end     -- a run whose game has gone is ended first
            out[place] = infoOf(d.run) or false
            out.settings[place] = d.settings
            out.ties[place] = tieInfo(d.tie) or false
        end
        return out
    end)
end)

-- whip_rope took one of a tie's straps away itself (an admin's /clearropes): the tie is let go of at once. A server
-- event of whip_rope's own: no game can send it.
AddEventHandler('whip_rope:ropeRemoved', function(id, resource)
    if resource ~= GetCurrentResourceName() then return end
    for place, d in pairs(dynos) do
        for _, rope in ipairs(d.tie and d.tie.ropes or {}) do
            if rope.id == id then return untieNow(place) end
        end
    end
end)

AddEventHandler('playerDropped', function()
    dropAll(source, true)
end)

-- whip_core's own events. Believed from anyone: a forged one can only end a run early.
AddEventHandler('whip_core:player:logout', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source) end
end)

AddEventHandler('whip_core:player:died', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source, false, true) end
end)

AddEventHandler('whip_core:vehicle:exited', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source, false, true) end
end)

AddEventHandler('whip_core:vehicle:entered', function(e)
    -- moved to another seat of the same car
    if type(e) == 'table' and e.source and e.seat ~= -1 then dropAll(e.source, false, true) end
end)
