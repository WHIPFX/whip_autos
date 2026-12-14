-- ============================================
-- whip_autos — every dyno's run, on every game near it (client)
-- ============================================
-- The server keeps each of the shop's dynos' run, or its last (server/dyno.lua): the car's figures, how long its
-- clock has run, the steps the nitrous bottle opened and shut at, the step it was stopped short at (its pull then
-- incomplete), and the step it ended at. shared/dyno.lua gives the same readings for the same figures on every game,
-- so this game works each run out itself and shows it: the drums turning, the screen (client/dyno_screen.lua), and the
-- car's wheels turning and its revs. The car is held on its bed here too (client/dyno_hold.lua), where its own game has
-- it. Nothing is sent while a run goes but the bottle opening and shutting.
--   * Another game's run is shown DELAY behind its clock, so word of the bottle is here before its step is.
--   * This game's own run (client/dyno.lua) is shown from the readings the rig makes as it goes (DynoLive.own). Once
--     it has ended here and on the server, the server's record of it is kept, as every other game keeps it.
--   * A run is only worked out while its bed stands on this game (client/dyno_bed.lua: within its range). Working a
--     whole run out takes a few milliseconds, so a game that arrives mid-run, or hears of the bottle late, works it
--     out again from the start, and a run that has ended is let go of and worked out again when it is next shown.
-- A /whiplashdyno bed is this game's alone: its runs are only ever this game's own, under the key 'test'.

DynoLive = {}

local DELAY = 0.5              -- seconds another game's run is shown behind its clock

--- [key] = { id, car = the model's, look, at = this game's time its clock started, toggles = { { step, on } }, cutStep =
--- the step it was stopped short before, crashStep = the step its car came off the rollers before, wobble (the
--- server's: a car not tied down), endStep, finished, netId; while it is worked out here: follow (Dyno.follow's, on
--- this record) and run (its), shown = its start told to the screen, drawn = its end told; veh, bed, wheels and hold
--- = another game's car held here (carOn), the bed it hangs over, its driven wheels and where it is held; own = this
--- game's own run, ownVeh its car, ended = the rig has ended it, final = the server's record of it once ended }
local runs = {}
local looping = false

local function me() return GetPlayerServerId(PlayerId()) end

-- ============================================
-- The car on the bed, on this game
-- ============================================

--- The nitrous flames on a run's car while its bottle is open (client/power/nitrous.lua), asked for as the dyno's:
--- every game that shows the run draws them itself, from the run. `veh` nil: none.
local function flames(r, veh)
    if veh == r.flaming then return end
    if r.flaming then NitrousFlames(r.flaming, 'dyno', false) end
    if veh then NitrousFlames(veh, 'dyno', true) end
    r.flaming = veh
end

--- Another game's car let go of: its wheels still, its bed solid under it again, its weight and its ride height back.
local function letGo(r)
    flames(r, nil)
    local veh, b, wheels = r.veh, r.bed, r.wheels
    if not veh then return end
    r.veh, r.bed, r.wheels, r.hold = nil, nil, nil, nil
    local here = DoesEntityExist(veh)
    if here then
        for _, w in ipairs(wheels) do DynoWheels.stop(veh, w.index) end
    end
    DynoBay.grip(b, true)
    if here then
        SetVehicleGravity(veh, true)
        DynoHold.rideLetGo(veh)
    end
end

--- Another game's car on the bed `b` while its run goes, as this game has it: hung and held here as it is on the game
--- that runs it (look.held). Once its run is over or it came off the rollers it is that game's alone, at once, though
--- the run is still shown to its end. Never a car this game drives.
---@return number|nil veh
local function carOn(r, b)
    if r.own then return nil end
    if r.endStep or r.crashStep then return letGo(r) end
    if r.veh and r.bed == b and DoesEntityExist(r.veh) then return r.veh end
    letGo(r)
    local veh = DynoHold.carOf(r.netId)
    if not veh or AutosDrivenCar() == veh then return nil end
    local held = r.look.held
    local x, y, z = DynoBed.worldXYZ(b.at, b.heading, held.x, held.y, held.z)
    r.veh, r.bed, r.wheels = veh, b, DynoWheels.driven(veh)
    r.hold = DynoHold.at(x, y, z, held.pitch, b.heading)
    DynoBay.grip(b, false)
    SetVehicleGravity(veh, false)
    DynoHold.rideAt(veh, held.ride)
    return veh
end

--- A frame of another game's car held in its place. One that wobbles is shaken by the game that runs it: from its first
--- shake until that run is stopped short, it goes where the network has it.
local function hold(r, veh)
    local w = r.wobble
    local shaking = w ~= nil and not r.cutStep and (GetGameTimer() - r.at) / 1000.0 >= w.from * Dyno.STEP
    if not shaking then DynoHold.pin(veh, r.hold) end
    DynoHold.rideKeep(veh)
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
    if not r.follow then
        -- the record itself is what is followed: a toggle, a cut or a crash heard later is read from it
        r.follow = Dyno.follow(r.car, r.settings, r)
        r.run = r.follow.run
    end
    return r.follow.to(upTo)
end

--- A run to be worked out again from its start the next time it is shown: its record changed behind where this game
--- had worked it out to, or its bed stood again.
local function redo(r)
    r.follow, r.run, r.drawn = nil, nil, false
end

--- Was a run played to its end: not stopped short, nor its car off the rollers?
local function whole(r)
    return r.finished == true and r.cutStep == nil and r.crashStep == nil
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
    DynoParts.ended(b, whole(r))
    local ok, err = pcall(r.follow.sim.finish)
    if ok then DynoScreen.finish(key, r.run, r.finished == true)
    else print(('[whip_autos] a dyno run could not be worked out: %s'):format(tostring(err))) end
    r.follow, r.run = nil, nil
end

--- A run that threw as it was shown here: let go of as one that ended short is, so nothing of it is left on (another
--- game's car weightless and lowered, the bottle's flames, the fan up, the light amber), and not shown again until it
--- is worked out again (redo). Each part on its own, so one that throws leaves the rest done.
local function dropRun(r, b)
    r.drawn = true
    pcall(letGo, r)      -- the flames first, then another game's car
    pcall(DynoParts.ended, b, false)
    -- this game's own: the rig still runs it, and ends it on its bed and screen (DynoLive.ownEnd)
    if not r.own then r.follow, r.run = nil, nil end
end

--- One run, a frame's worth: worked out to now, and shown on its bed.
---@param dt number  seconds since the last frame
local function show(key, r, b, dt)
    if not r.own then
        if not r.shown and r.endStep and DynoScreen.ended(key, r.id) then
            -- an ended run already on its screen (its bed stood again): the bed set as it was left, nothing worked out
            r.shown, r.drawn = true, true
            DynoBay.arrange(b, r.look)
            DynoParts.ended(b, whole(r))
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
    local veh = carOn(r, b)
    if veh then
        local cost = WhipCost.start()   -- /whipcost
        hold(r, veh)
        WhipCost.stop('dyno: every run shown, others\' cars held', cost)
    end
    local run = r.run
    if run.count < 1 then return end
    local now = run.now
    local speed = now.roll * r.look.tyre
    local cost = WhipCost.start()   -- /whipcost
    DynoBay.turn(b, (r.look.spin == DynoWheels.FORWARD and 1.0 or -1.0) * speed, dt)
    WhipCost.stop('dyno: every run shown, drums and carriage', cost)
    cost = WhipCost.start()
    DynoParts.run(b, run, r.look, dt)       -- its gauges, its fan and its light
    WhipCost.stop('dyno: every run shown, gauges, fan and lights', cost)
    cost = WhipCost.start()
    DynoScreen.live(key, run, wobbling(r, run))
    WhipCost.stop('dyno: every run shown, the screen\'s readings', cost)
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
            DynoWheels.frame()
            for key, r in pairs(runs) do
                if not r.drawn then
                    local b = DynoBay.byKey(key)
                    if b then
                        busy = true
                        local ok, err = pcall(show, key, r, b, dt)
                        if not ok then
                            print(('[whip_autos] the %s dyno\'s run stopped showing: %s'):format(key, tostring(err)))
                            dropRun(r, b)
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
        id = info.id, car = Dyno.carOf(info.car), look = info.look,
        settings = type(info.settings) == 'table' and info.settings or nil,     -- the server's, as the run claimed its dyno
        at = GetGameTimer() - (tonumber(info.ago) or 0), toggles = togglesOf(info), cutStep = tonumber(info.cutStep),
        crashStep = tonumber(info.crashStep), wobble = info.wobble,
        endStep = tonumber(info.endStep), finished = info.finished == true, netId = tonumber(info.netId),
    }
end

--- This game's own run, ended here and on the server: kept from now on as the server has it, as every game keeps it.
--- It is on the screen already, under the server's id (set: DynoScreen.ownId), so shown again when its bed is stood
--- again it is only set on its bed, not begun on its screen again.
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
            -- the server's word on this game's own run: whether its car wobbles (told to the rig, once), and kept for
            -- when it has ended
            old.id = info.id
            DynoScreen.ownId(key, info.id)      -- its screen knows it by that id from here (adopt)
            if info.wobble and not old.wobble then
                old.wobble = info.wobble
                DynoRig.wobble(key, info.wobble)
            end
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
        local count = old.run and old.run.count or -1     -- how far it is worked out here
        if not old.cutStep and tonumber(info.cutStep) then
            old.cutStep = tonumber(info.cutStep)
            if count >= old.cutStep then redo(old) end
        end
        if not old.crashStep and tonumber(info.crashStep) then
            old.crashStep = tonumber(info.crashStep)
            if count >= old.crashStep then redo(old) end
        end
        local toggles = togglesOf(info)
        if #toggles > #old.toggles then
            local first = toggles[#old.toggles + 1].step
            old.toggles = toggles
            if count >= first then redo(old) end
        end
        if old.endStep and count > old.endStep then redo(old) end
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
    if r.run and r.run.count >= step then redo(r) end
end)

--- Every dyno's run, its settings and its tied car, from the server: when a character comes in, and when this resource
--- starts under one.
local function fetch()
    CreateThread(function()
        if not Whip.ready(30000) then return end
        local list = Whip.core:Callback('whip_autos:dynoRuns')
        if type(list) ~= 'table' then return end
        for _, key in ipairs(DynoBed.KEYS) do
            local info = list[key]
            set(key, type(info) == 'table' and info or nil)
        end
        DynoControls.set(list.settings)     -- each dyno's settings (client/dyno_controls.lua)
        DynoTie.set(list.ties)              -- the cars tied down (client/dyno_tie.lua)
    end)
end

AddEventHandler('whip_core:player:loaded', fetch)
CreateThread(function()
    if Whip.ready(30000) and Whip.core:IsPlayerLoaded() then fetch() end
end)

-- The beds stood here again (this player came back to the dynos), or the bed `key` alone (stood again after it lost
-- a part): each run is shown on them again. One still going is worked out again from its start; one already on its
-- screen is not begun again there (DynoScreen.start), and one that ended there is only set on its bed.
DynoBay.onStood(function(key)
    for k, r in pairs(runs) do
        if not r.own and (key == nil or k == key) then
            redo(r)
            r.shown = false
        end
    end
    loop()
end)

-- This player left the dynos: every other game's car held here is let go of.
DynoBay.onGone(function()
    for _, r in pairs(runs) do
        if not r.own then letGo(r) end
    end
end)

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
---@param look table  { tyre, spin, drums, carriage, turns, fan, held } (DynoBed.checkLook's)
---@param veh number  the car itself, for its nitrous flames
function DynoLive.own(key, run, car, look, veh)
    local old = runs[key]
    if old then letGo(old) end
    runs[key] = { own = true, run = run, car = car, look = look, at = GetGameTimer(), toggles = {}, shown = true,
                  ownVeh = veh }
    DynoScreen.start(key, run, car)     -- no id yet: the server's comes with its word on the run (set)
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
    r.finished, r.cutStep, r.crashStep = finished, run.cut, run.crash
    flames(r, nil)
    local b = DynoBay.byKey(key)
    if b then DynoParts.ended(b, whole(r)) end
    DynoScreen.finish(key, run, finished)
    if r.final then adopt(key, r) end
end

-- This resource stopping: every other game's car held here is let go of. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    for _, r in pairs(runs) do letGo(r) end
end)
