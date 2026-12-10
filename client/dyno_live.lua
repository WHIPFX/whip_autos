-- ============================================
-- whip_autos — every dyno's run, on every game near it (client)
-- ============================================
-- The server keeps each of the shop's dynos' run, or its last (server/dyno.lua): the car's figures, how long its
-- clock has run, the steps the nitrous bottle opened and shut at, the step it was stopped short at (its pull then
-- incomplete), and the step it ended at. shared/dyno.lua gives the
-- same readings for the same figures on every game, so this game works each run out itself and shows it: the drums
-- turning, the screen (client/dyno_screen.lua), and the car's wheels turning and its revs. Nothing is sent while a
-- run goes but the bottle opening and shutting.
--   * Another game's run is shown DELAY behind its clock, so word of the bottle is here before its step is.
--   * This game's own run (client/dyno.lua) is shown from the readings the rig makes as it goes (DynoLive.own). Once
--     it has ended here and on the server, the server's record of it is kept, as every other game keeps it.
--   * A run is only worked out while its bed stands on this game (client/dyno_bed.lua: within its range). Working a
--     whole run out takes a few milliseconds, so a game that arrives mid-run, or hears of the bottle late, works it
--     out again from the start, and a run that has ended is let go of and worked out again when it is next shown.
-- A /whiplashdyno bed is this game's alone: its runs are only ever this game's own, under the key 'test'.

DynoLive = {}

local DELAY = 0.5              -- seconds another game's run is shown behind its clock

--- [key] = { id, by = the server id of the game running it, car = the model's, look, at = this game's time its clock
--- started, toggles = { { step, on } }, cutStep = the step it was stopped short before, crashStep = the step its car
--- came off the rollers before, wobble (Dyno.checkWobble's: a car not tied down), endStep, finished, netId;
--- while it is worked out here: sim, run, p = the next toggle, on = the bottle now, cutDone, crashDone = the cut and
--- the crash made, shown = its start told to the screen, drawn = its end told; veh, wheels, light = another
--- game's car with its weight taken away here; own = this game's own run, ended = the rig has ended it, final = the
--- server's record of it once ended }
local runs = {}
local looping = false

local function me() return GetPlayerServerId(PlayerId()) end

-- ============================================
-- The car on the bed, on this game
-- ============================================

--- Another game's car, as this game has it, while its run goes: its weight taken away (or it sags onto the bed
--- between the updates that hold it up), and its driven wheels found. Never a car this game drives.
local function carOn(r)
    if r.own or not r.netId or r.netId == 0 then return nil end
    if r.veh and DoesEntityExist(r.veh) then return r.veh end
    if not NetworkDoesNetworkIdExist(r.netId) then return nil end
    local veh = NetworkGetEntityFromNetworkId(r.netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) or AutosDrivenCar() == veh then return nil end
    r.veh, r.wheels, r.light = veh, DynoWheels.driven(veh), true
    SetVehicleGravity(veh, false)
    return veh
end

--- The nitrous flames on a run's car while its bottle is open (client/power/nitrous.lua), asked for as the dyno's:
--- every game that shows the run draws them itself, from the run. `veh` nil: none.
local function flames(r, veh)
    if veh == r.flaming then return end
    if r.flaming then NitrousFlames(r.flaming, 'dyno', false) end
    if veh then NitrousFlames(veh, 'dyno', true) end
    r.flaming = veh
end

--- Another game's car let go of: its weight back, its wheels still.
local function letGo(r)
    flames(r, nil)
    if r.veh and DoesEntityExist(r.veh) and r.light then
        SetVehicleGravity(r.veh, true)
        for _, w in ipairs(r.wheels or {}) do DynoWheels.stop(r.veh, w.index) end
    end
    r.veh, r.wheels, r.light = nil, nil, nil
end

-- ============================================
-- Working a run out
-- ============================================

--- The step this game shows another game's run at now: DELAY behind its clock, and no further than its end.
local function target(r)
    local step = math.max(0, math.floor(((GetGameTimer() - r.at) / 1000.0 - DELAY) / Dyno.STEP))
    return r.endStep and math.min(step, r.endStep) or step
end

--- Another game's run brought up to `upTo` steps, the bottle opened and shut at the steps it was. False once the model
--- has played to its end.
local function catchUp(r, upTo)
    if not r.sim then
        r.sim = Dyno.begin(r.car, r.settings)
        r.run, r.p, r.on, r.cutDone, r.crashDone = r.sim.run, 1, false, false, false
    end
    local run, toggles = r.run, r.toggles
    while run.count < upTo do
        local k = run.count + 1
        while toggles[r.p] and toggles[r.p].step <= k do
            r.on = toggles[r.p].on
            r.p = r.p + 1
        end
        -- stopped short where its game stopped it: the coast from that step on
        if r.cutStep and not r.cutDone and k >= r.cutStep then
            r.cutDone = true
            r.sim.cut()
        end
        -- its car off the rollers: the emergency stop from that step on
        if r.crashStep and not r.crashDone and k >= r.crashStep then
            r.crashDone = true
            r.sim.crash()
        end
        if not r.sim.step(r.on) then return false end
    end
    return true
end

--- Is a run's car wobbling at its latest step: past its wobble's start, not stopped or off the rollers?
local function wobbling(r, run)
    local w = r.wobble
    return w ~= nil and run.count >= w.from and not run.cut and not run.crash
end

--- Another game's run has ended here: its end told to the screen and the bed's parts, its car let go of, and the run
--- let go of (it is worked out again if it is shown again).
local function drawEnd(key, r, b)
    r.drawn = true
    letGo(r)
    DynoParts.ended(b, r.finished == true and r.cutStep == nil and r.crashStep == nil)
    local ok, err = pcall(r.sim.finish)
    if ok then DynoScreen.finish(key, r.run, r.finished == true)
    else print(('[whip_autos] a dyno run could not be worked out: %s'):format(tostring(err))) end
    r.sim, r.run = nil, nil
end

--- One run, a frame's worth: worked out to now, and shown on its bed.
---@param dt number  seconds since the last frame
local function show(key, r, b, dt)
    if not r.own then
        if not r.shown and r.endStep and DynoScreen.ended(key, r.id) then
            -- an ended run already on its screen (its bed stood again): the bed set as it was left, nothing worked out
            r.shown, r.drawn = true, true
            DynoBay.arrange(b, r.look)
            DynoParts.ended(b, r.finished == true and r.cutStep == nil and r.crashStep == nil)
            return
        end
        local upTo = target(r)
        local going = catchUp(r, upTo)
        if not r.shown then
            r.shown = true
            DynoBay.arrange(b, r.look)
            DynoScreen.start(key, r.run, r.car, r.id)
        end
        if not going or (r.endStep and r.run.count >= r.endStep) then
            -- played to its end here before the server said so: whole unless its car came off or it ran out of time
            if not going then r.finished = not r.run.capped and not r.run.crash end
            return drawEnd(key, r, b)
        end
    end
    local run = r.run
    if run.count < 1 then return end
    local now = run.now
    if DynoScreen.stale(key) then DynoScreen.trace(key, run) end     -- the pull so far, for a screen just come into view
    local speed = now.roll * r.look.tyre
    DynoBay.turn(b, (r.look.spin == DynoWheels.FORWARD and 1.0 or -1.0) * speed, dt)
    DynoParts.run(b, run, r.look, dt)       -- its gauges, its fan and its light
    DynoScreen.live(key, run, wobbling(r, run))
    -- off the rollers: another game's car has its weight back here, and nothing more is set on it
    if run.crash then
        if r.veh then letGo(r) end
        r.noCar = true
    end
    local veh = not r.noCar and carOn(r) or nil
    if veh then
        for _, w in ipairs(r.wheels) do DynoWheels.spin(veh, w.index, r.look.spin * speed / w.radius) end
        SetVehicleCurrentRpm(veh, now.r + 0.0)
    end
    -- the bottle's flames on the car: another game's (as this game has it) or this game's own
    local car = veh or (r.own and r.ownVeh) or nil
    flames(r, (car and now.nitrous and DoesEntityExist(car)) and car or nil)
end

--- Each frame while a run is going on a bed standing here, or one's end is still to be worked out.
local function loop()
    if looping then return end
    looping = true
    CreateThread(function()
        local last = GetGameTimer()
        while true do
            local busy = false
            local now = GetGameTimer()
            local dt = (now - last) / 1000.0
            last = now
            local cost = WhipCost.start()   -- /whipcost
            for key, r in pairs(runs) do
                if not r.drawn then
                    local b = DynoBay.byKey(key)
                    if b then
                        busy = true
                        local ok, err = pcall(show, key, r, b, dt)
                        if not ok then
                            print(('[whip_autos] the %s dyno\'s run stopped showing: %s'):format(key, tostring(err)))
                            r.drawn = true
                        end
                    elseif r.own then
                        busy = true      -- its bed went: the rig ends the run
                    end
                end
            end
            WhipCost.stop('dyno: every run shown', cost)
            if not busy then break end
            Wait(0)
        end
        looping = false
    end)
end

-- ============================================
-- What the server says
-- ============================================

local function togglesOf(info)
    local out = {}
    for i, t in ipairs(type(info.toggles) == 'table' and info.toggles or {}) do
        out[i] = { step = tonumber(t.step) or 0, on = t.on == true }
    end
    return out
end

--- A run as this game keeps it, from the server's record.
local function recordOf(info)
    return {
        id = info.id, by = info.by, car = Dyno.carOf(info.car), look = info.look,
        settings = type(info.settings) == 'table' and info.settings or nil,     -- the server's, as the run claimed its dyno
        at = GetGameTimer() - (tonumber(info.ago) or 0), toggles = togglesOf(info), cutStep = tonumber(info.cutStep),
        crashStep = tonumber(info.crashStep), wobble = Dyno.checkWobble(info.wobble),
        endStep = tonumber(info.endStep), finished = info.finished == true, netId = tonumber(info.netId),
    }
end

--- This game's own run, ended here and on the server: kept from now on as the server has it, as every game keeps it.
--- It is on the screen already.
local function adopt(key, own)
    local r = recordOf(own.final)
    r.shown, r.drawn = true, true
    runs[key] = r
end

--- A dyno's run as the server has it now (nil: none).
local function set(key, info)
    local valid = type(info) == 'table' and type(info.car) == 'table' and type(info.look) == 'table'
    local old = runs[key]

    if old and old.own then
        if valid and info.by == me() and (old.id == nil or old.id == info.id) then
            -- the server's word on this game's own run: whether its car wobbles (the rig asks: DynoLive.wobbleOf),
            -- and kept for when it has ended
            old.id = info.id
            old.wobble = old.wobble or Dyno.checkWobble(info.wobble)
            if info.endStep then
                old.final = info
                if old.ended then adopt(key, old) end
            end
            return
        end
        -- nothing: this game's run goes on, the server's word on it is coming. Another driver's: the server has
        -- ended this game's run, and the rig ends it too
        if not valid then return end
    end

    if valid and old and not old.own and old.id == info.id then
        -- the same run, now ended or heard late: what changed is taken, and it is worked out again if this game went
        -- past where it changed. An end, once known, stays.
        old.endStep = old.endStep or tonumber(info.endStep)
        old.finished = old.finished or info.finished == true
        if not old.cutStep and tonumber(info.cutStep) then
            old.cutStep = tonumber(info.cutStep)
            if old.run and old.run.count >= old.cutStep then old.sim, old.run, old.drawn = nil, nil, false end
        end
        if not old.crashStep and tonumber(info.crashStep) then
            old.crashStep = tonumber(info.crashStep)
            if old.run and old.run.count >= old.crashStep then old.sim, old.run, old.drawn = nil, nil, false end
        end
        local toggles = togglesOf(info)
        if #toggles > #old.toggles then
            local first = toggles[#old.toggles + 1].step
            old.toggles = toggles
            if old.run and old.run.count >= first then old.sim, old.run, old.drawn = nil, nil, false end
        end
        if old.run and old.endStep and old.run.count > old.endStep then old.sim, old.run, old.drawn = nil, nil, false end
        loop()
        return
    end

    if old then letGo(old) end
    if not valid then
        runs[key] = nil
        DynoScreen.clear(key)
        return
    end
    runs[key] = recordOf(info)
    loop()
end

RegisterNetEvent('whip_autos:client:dynoRun', function(key, info)
    if type(key) ~= 'string' then return end
    set(key, info)
end)

--- The bottle opened or shut, from `step` on, on another game's run. Heard after this game worked that step out: the
--- run is worked out again from the start.
RegisterNetEvent('whip_autos:client:dynoNitrous', function(key, step, on)
    local r = runs[key]
    if not r or r.own or type(step) ~= 'number' then return end
    r.toggles[#r.toggles + 1] = { step = step, on = on == true }
    if r.run and r.run.count >= step then r.sim, r.run = nil, nil end
end)

-- ============================================
-- Each dyno's settings (server/dyno.lua)
-- ============================================

local NO_SETTINGS = { buildBoost = false, nosRpm = 0, road = false }
local dynoSettings = {}     -- [key] = { buildBoost, nosRpm, road }, as the server last said

local function keepSettings(key, s)
    if not DynoBed.PLACE[key] or type(s) ~= 'table' then return end
    dynoSettings[key] = { buildBoost = s.buildBoost == true, nosRpm = math.floor(tonumber(s.nosRpm) or 0),
                          road = s.road == true }
end

--- The dyno `key`'s settings, for the runs to come.
---@param key string
---@return table settings  { buildBoost, nosRpm (0: off), road }
function DynoLive.settingsOf(key)
    return dynoSettings[key] or NO_SETTINGS
end

RegisterNetEvent('whip_autos:client:dynoSettings', keepSettings)

--- Every dyno's run, and its settings, from the server: when a character comes in, and when this resource starts
--- under one.
local function fetch()
    CreateThread(function()
        if not Whip.ready(30000) then return end
        local list = Whip.core:Callback('whip_autos:dynoRuns')
        if type(list) ~= 'table' then return end
        for _, key in ipairs(DynoBed.KEYS) do
            local info = list[key]
            set(key, type(info) == 'table' and info or nil)
            if type(list.settings) == 'table' then keepSettings(key, list.settings[key]) end
        end
        DynoTie.set(list.ties)      -- the cars tied down (client/dyno_tie.lua)
    end)
end

AddEventHandler('whip_core:player:loaded', fetch)
CreateThread(function()
    if Whip.ready(30000) and Whip.core:IsPlayerLoaded() then fetch() end
end)

--- The beds stood here again (this player came back to the dynos), or the bed `key` alone (stood again after it lost
--- a part): each run is shown on them again. One still going is worked out again from its start; one already on its
--- screen is not begun again there (DynoScreen.start), and one that ended there is only set on its bed.
---@param key string|nil
function DynoLive.wake(key)
    for k, r in pairs(runs) do
        if not r.own and (key == nil or k == key) then r.sim, r.run, r.shown, r.drawn = nil, nil, false, false end
    end
    loop()
end

--- This player left the dynos: every other game's car whose weight this game took is given it back.
function DynoLive.letGoAll()
    for _, r in pairs(runs) do
        if not r.own then letGo(r) end
    end
end

--- The wobble the server picked for this game's own run on the dyno `key` (a car not tied down), once it has said:
--- Dyno.checkWobble's, or nil.
---@param key string
---@return table|nil
function DynoLive.wobbleOf(key)
    local r = runs[key]
    return r and r.own and r.wobble or nil
end

--- Is a run going on the dyno `key`, on this game's word?
---@param key string
---@return boolean
function DynoLive.busy(key)
    local r = runs[key]
    if not r then return false end
    if r.own then return not r.ended end
    return r.endStep == nil
end

-- ============================================
-- This game's own run (client/dyno.lua)
-- ============================================

--- This game's run starts its clock on the bed `key`: shown from the rig's own readings as they come.
---@param key string
---@param run table  the rig's (Dyno.begin's), filled as it goes
---@param car table  the model's car (Dyno.carOf)
---@param look table  { tyre, spin, drums, carriage, turns }
---@param veh number  the car itself, for its nitrous flames
function DynoLive.own(key, run, car, look, veh)
    local old = runs[key]
    if old then letGo(old) end
    runs[key] = { own = true, run = run, car = car, look = look, at = GetGameTimer(), toggles = {}, shown = true,
                  ownVeh = veh }
    DynoScreen.start(key, run, car)
    loop()
end

--- This game's run on `key` is over: its end goes to the screen.
---@param key string
---@param run table
---@param finished boolean
function DynoLive.ownEnd(key, run, finished)
    local r = runs[key]
    if not r or not r.own then return end
    r.ended, r.drawn = true, true
    flames(r, nil)
    local b = DynoBay.byKey(key)
    if b then DynoParts.ended(b, finished and run.cut == nil) end
    DynoScreen.finish(key, run, finished)
    if r.final then adopt(key, r) end
end

-- This resource stopping: every other game's car this game took the weight from gets it back. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    for _, r in pairs(runs) do letGo(r) end
end)
