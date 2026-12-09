-- ============================================
-- whip_autos — every dyno's run, on every game near it (client)
-- ============================================
-- The server keeps each of the shop's dynos' run, or its last (server/dyno.lua): the car's figures, how long its
-- clock has run, the steps the nitrous bottle opened and shut at, and the step it ended at. shared/dyno.lua gives the
-- same readings for the same figures on every game, so this game works each run out itself and shows it: the drums
-- turning, the screen (client/dyno_screen.lua), and the car's wheels turning and its revs. Nothing is sent while a
-- run goes but the bottle opening and shutting.
--   * Another game's run is shown DELAY behind its clock, so word of the bottle is here before its step is.
--   * This game's own run (client/dyno.lua) is shown from the readings the rig makes as it goes (DynoLive.own).
--   * A run is only worked out while its bed stands on this game (client/dyno_bed.lua: within its range). Working a
--     whole run out takes a few milliseconds, so a game that arrives mid-run, or hears of the bottle late, works it
--     out again from the start.
-- A /whiplashdyno bed is this game's alone: its runs are only ever this game's own, under the key 'test'.

DynoLive = {}

local DELAY = 0.5              -- seconds another game's run is shown behind its clock
local PLACES = { 'rwd', 'awd', 'fwd' }
local FORWARD = -1             -- the sign of a wheel turning forward (client/dyno.lua's)

--- [key] = { id = the server's for it, car = the model's, look, at = this game's time its clock started, toggles = { { step, on } },
--- endStep, finished, netId, own = this game's own run, sim, run, p = the next toggle, on = the bottle now,
--- shown = the run's start told to the screen, drawn = its end told, veh, wheels = its driven wheels,
--- light = its weight taken away here }
local runs = {}
local looping = false

-- ============================================
-- The car, as the model takes it
-- ============================================

--- The figures a run is worked out from, as sent to the server: plain numbers, nothing else.
---@param car table  DynoRig.read's
---@return table
function DynoLive.figures(car)
    local ratios = {}
    for i, r in ipairs(car.ratios) do ratios[i] = r + 0.0 end
    return {
        force = car.force + 0.0, mass = car.mass + 0.0, flatVel = car.flatVel + 0.0, inertia = (car.inertia or 1.0) + 0.0,
        idle = car.idle + 0.0, limiter = car.limiter + 0.0, psi = (car.turbo and car.turbo.psi or 0) + 0.0,
        nitrous = (car.nitrous or 1.0) + 0.0, rollerKg = car.rollerKg + 0.0, ratios = ratios,
    }
end

--- The car as the model takes it, from those figures. Every game builds it this one way, the driver's too, so every
--- game works out the same run.
---@param f table  DynoLive.figures'
---@return table
function DynoLive.carOf(f)
    local ratios = {}
    for i, r in ipairs(f.ratios) do ratios[i] = r end
    return {
        force = f.force, mass = f.mass, flatVel = f.flatVel, inertia = f.inertia, idle = f.idle, limiter = f.limiter,
        turbo = f.psi > 0 and TuningTurboStage({ psi = f.psi }) or nil, nitrous = f.nitrous, rollerKg = f.rollerKg,
        ratios = ratios, gear = #ratios, ratio = ratios[#ratios],
    }
end

-- ============================================
-- The car on the bed, on this game
-- ============================================

--- A frame's length, smoothed: frames come a few milliseconds apart either way, and a limit taken from each one's own
--- length made the wheel's drawn speed jump from frame to frame.
local smoothDt, smoothFrame = 1 / 60, -1
local function frameTime()
    local n = GetFrameCount()
    if n ~= smoothFrame then
        smoothFrame = n
        smoothDt = smoothDt + (math.min(GetFrameTime(), 0.1) - smoothDt) * 0.05
    end
    return math.max(smoothDt, 1 / 240)
end

--- A wheel's turning speed (radians a second) as it is drawn: no more than Config.Dyno.WheelSpinCap degrees a frame.
--- Faster, a spoked wheel strobes, as in film: it looks to slow down, stop or run backwards as it speeds up. The drums
--- have no spokes to strobe, and they, the revs and the readings keep the run's true speed.
---@param speed number
---@return number
function DynoLive.drawnSpin(speed)
    local cap = tonumber(type(Config.Dyno) == 'table' and Config.Dyno.WheelSpinCap) or 0
    if cap <= 0 then return speed end
    local most = math.rad(cap) / frameTime()
    return math.max(-most, math.min(most, speed))
end

-- How this game's FiveM takes SetVehicleWheelRotationSpeed. On GTA V Legacy it sets the wheel's turning speed. On
-- FiveM for GTA V Enhanced it was found to set the wheel's ANGLE: the game folds the value into half a turn either
-- side every frame (a value past pi reads back one turn, 2 pi, nearer zero), and a wheel given the same value each
-- frame is drawn standing still. Which it is is tried once (wheelMode), not taken from the game's name, so a FiveM
-- that is put right turns the wheels by their speed again by itself.
local TWO_PI = 2 * math.pi
local PROBE = 5.0                 -- written once and read back on the next frame: past pi, short of two pi
local mode = nil                  -- 'speed' | 'angle' once found
local probing = nil               -- { veh, index, frame } while the try is out
local angles = {}                 -- [veh] = { [wheel index] = its angle }, while turned by angle

--- How SetVehicleWheelRotationSpeed takes a wheel on this game: 'speed' or 'angle', or nil while that is being found
--- out (two frames, on the first wheel asked about).
---@param veh number
---@param index integer
---@return 'speed'|'angle'|nil
function DynoLive.wheelMode(veh, index)
    if mode then return mode end
    local frame = GetFrameCount()
    if probing then
        if probing.veh == veh and probing.index == index then
            if frame == probing.frame then return nil end
            local got = GetVehicleWheelRotationSpeed(veh, index)
            probing = nil
            mode = math.abs(got - (PROBE - TWO_PI)) < 0.05 and 'angle' or 'speed'
            SetVehicleWheelRotationSpeed(veh, index, 0.0)
            print(('[whip_autos] the dyno turns a wheel by its %s on this game (a %.1f read back as %.3f)'):format(mode, PROBE, got))
            return mode
        end
        if frame - probing.frame < 30 then return nil end     -- another wheel's try is out; a stale one is dropped
    end
    SetVehicleWheelRotationSpeed(veh, index, PROBE)
    probing = { veh = veh, index = index, frame = frame }
    return nil
end

--- The way this game turns a wheel, once found: 'speed' or 'angle', or nil.
---@return 'speed'|'angle'|nil
function DynoLive.mode() return mode end

--- A wheel turned at `speed` (radians a second) for this frame, the way this game takes it, drawn no faster than
--- Config.Dyno.WheelSpinCap degrees a frame. Answers what was written, or nil while the way is being found out.
---@param veh number
---@param index integer
---@param speed number
---@return number|nil
function DynoLive.spinWheel(veh, index, speed)
    local m = DynoLive.wheelMode(veh, index)
    if not m then return nil end
    if m == 'speed' then
        local v = DynoLive.drawnSpin(speed)
        SetVehicleWheelRotationSpeed(veh, index, v)
        return v
    end
    -- by its angle: moved on by this frame's turn, at most the cap
    local a = angles[veh]
    if not a then
        a = {}
        angles[veh] = a
    end
    local step = speed * GetFrameTime()
    local cap = math.rad(tonumber(type(Config.Dyno) == 'table' and Config.Dyno.WheelSpinCap) or 0)
    if cap > 0 then step = math.max(-cap, math.min(cap, step)) end
    local angle = ((a[index] or 0.0) + step + math.pi) % TWO_PI - math.pi
    a[index] = angle
    SetVehicleWheelRotationSpeed(veh, index, angle)
    return angle
end

--- A wheel let go of: stopped where it turns by speed; where it turns by angle, left at the angle it has.
---@param veh number
---@param index integer
function DynoLive.stopWheel(veh, index)
    local a = angles[veh]
    if a then
        a[index] = nil
        if next(a) == nil then angles[veh] = nil end
    end
    if mode ~= 'angle' then SetVehicleWheelRotationSpeed(veh, index, 0.0) end
end

--- Another game's car, as this game has it, while its run goes: its weight taken away (or it sags onto the bed
--- between the updates that hold it up), and its driven wheels found.
local function carOn(r)
    if r.own or not r.netId or r.netId == 0 then return nil end
    if r.veh and DoesEntityExist(r.veh) then return r.veh end
    if not NetworkDoesNetworkIdExist(r.netId) then return nil end
    local veh = NetworkGetEntityFromNetworkId(r.netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return nil end
    r.veh, r.wheels = veh, {}
    for _, w in ipairs(DynoBay.wheels(veh) or {}) do
        if w.driven then r.wheels[#r.wheels + 1] = w end
    end
    if AutosDrivenCar() ~= veh then
        SetVehicleGravity(veh, false)
        r.light = true
    end
    return veh
end

--- Another game's car let go of: its weight back, its wheels still.
local function letGo(r)
    if r.veh and DoesEntityExist(r.veh) and r.light then
        SetVehicleGravity(r.veh, true)
        for _, w in ipairs(r.wheels or {}) do DynoLive.stopWheel(r.veh, w.index) end
    end
    r.veh, r.wheels, r.light = nil, nil, nil
end

-- ============================================
-- Working a run out
-- ============================================

--- The step this game shows a run at now.
local function target(r)
    if r.endStep then return r.endStep end
    local seconds = (GetGameTimer() - r.at) / 1000.0 - (r.own and 0.0 or DELAY)
    return math.max(0, math.floor(seconds / Dyno.STEP))
end

--- Another game's run brought up to `upTo` steps, the bottle opened and shut at the steps it was. False once the model
--- has played to its end.
local function catchUp(r, upTo)
    if not r.sim then
        r.sim = Dyno.begin(r.car)
        r.run, r.p, r.on = r.sim.run, 1, false
    end
    local run, toggles = r.run, r.toggles
    while run.count < upTo do
        local k = run.count + 1
        while toggles[r.p] and toggles[r.p].step <= k do
            r.on = toggles[r.p].on
            r.p = r.p + 1
        end
        if not r.sim.step(r.on) then return false end
    end
    return true
end

--- A run's end told to the screen, once.
local function drawEnd(key, r)
    if r.drawn then return end
    r.drawn = true
    letGo(r)
    if r.own then return end     -- the rig tells its own (DynoLive.ownEnd)
    local ok, err = pcall(r.sim.finish)
    if not ok then print(('[whip_autos] a dyno run could not be worked out: %s'):format(tostring(err))) end
    if ok then DynoScreen.finish(key, r.run, r.finished == true) end
end

--- One run, a frame's worth: worked out to now, and shown on its bed.
---@param dt number  seconds since the last frame
local function show(key, r, b, dt)
    local own = r.own
    if not own then
        local upTo = target(r)
        local going = catchUp(r, upTo)
        if not r.shown then
            r.shown = true
            DynoBay.arrange(b, r.look)
            DynoScreen.start(key, r.run, r.car)
            DynoScreen.trace(key, r.run, r.run.count)    -- the pull so far, for a game that came in mid-run
        end
        if r.endStep and (not going or r.run.count >= r.endStep) then return drawEnd(key, r) end
        if not going then
            r.finished = true     -- played to its end here before the server said so
            return drawEnd(key, r)
        end
    end
    local run = r.run
    local i = run.count
    if i < 1 then return end
    local speed = run.roll[i] * r.look.tyre
    DynoBay.turn(b, (r.look.spin == FORWARD and 1.0 or -1.0) * speed, dt)
    DynoScreen.live(key, run, i)
    local veh = carOn(r)
    if veh then
        for _, w in ipairs(r.wheels) do DynoLive.spinWheel(veh, w.index, r.look.spin * speed / w.radius) end
        SetVehicleCurrentRpm(veh, run.r[i] + 0.0)
    end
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

--- A dyno's run as the server has it now (nil: none). Replaces what this game had for that dyno.
local function set(key, info)
    local old = runs[key]
    if old and old.own then
        -- this game's own run: it knows it already; once it has ended, the server's word is the same run
        if not (info and info.endStep and old.ended) then return end
        old.own, old.netId = false, nil
        return
    end
    local toggles = {}
    for i, t in ipairs(type(info) == 'table' and type(info.toggles) == 'table' and info.toggles or {}) do
        toggles[i] = { step = tonumber(t.step) or 0, on = t.on == true }
    end
    if old and type(info) == 'table' and old.id == info.id then
        -- the same run, now ended (or a game's late view of it): what changed is taken, and it is worked out again
        -- if this game went past where it changed
        old.endStep, old.finished = tonumber(info.endStep), info.finished == true
        if #toggles > #old.toggles then old.toggles = toggles end
        if old.run and old.endStep and old.run.count > old.endStep then old.sim, old.run, old.shown, old.drawn = nil, nil, false, false end
        loop()
        return
    end
    if old then letGo(old) end
    if type(info) ~= 'table' or type(info.car) ~= 'table' or type(info.look) ~= 'table' then
        runs[key] = nil
        DynoScreen.clear(key)
        return
    end
    runs[key] = {
        id = info.id, car = DynoLive.carOf(info.car), look = info.look, at = GetGameTimer() - (tonumber(info.ago) or 0),
        toggles = toggles, endStep = tonumber(info.endStep), finished = info.finished == true,
        netId = tonumber(info.netId),
    }
    loop()
end

--- The beds stood here again (this player came back to the dynos): every run is shown on them from the start.
function DynoLive.wake()
    for _, r in pairs(runs) do
        if not r.own then r.sim, r.run, r.shown, r.drawn = nil, nil, false, false end
    end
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

--- Every dyno's run, from the server: when a character comes in, and when this resource starts under one.
local function fetch()
    CreateThread(function()
        if not Whip.ready(30000) then return end
        local list = Whip.core:Callback('whip_autos:dynoRuns')
        if type(list) ~= 'table' then return end
        for _, key in ipairs(PLACES) do
            local info = list[key]
            set(key, type(info) == 'table' and info or nil)
        end
    end)
end

AddEventHandler('whip_core:player:loaded', fetch)
CreateThread(function()
    if Whip.ready(30000) and Whip.core:IsPlayerLoaded() then fetch() end
end)

-- ============================================
-- This game's own run (client/dyno.lua)
-- ============================================

--- This game's run starts its clock on the bed `key`: shown from the rig's own readings as they come.
---@param key string
---@param run table  the rig's (Dyno.begin's), filled as it goes
---@param car table  the model's car (DynoLive.carOf)
---@param look table  { tyre, spin, drums, carriage, turns }
function DynoLive.own(key, run, car, look)
    local old = runs[key]
    if old then letGo(old) end
    runs[key] = { own = true, run = run, car = car, look = look, at = GetGameTimer(), toggles = {}, shown = true }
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
    DynoScreen.finish(key, run, finished)
end

-- This resource stopping: every other game's car this game took the weight from gets it back. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    for _, r in pairs(runs) do letGo(r) end
end)
