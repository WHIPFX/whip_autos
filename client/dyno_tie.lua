-- ============================================
-- whip_autos — a car tied down on the dyno (client)
-- ============================================
-- The car on one of the shop's dynos is tied down from the dyno's screen stand (client/dyno_controls.lua): the game
-- of whoever ties it slides it onto its seat on the rollers, and the server puts its straps on and takes them in
-- until they are tight (server/dyno.lua). Every game hangs the straps' hooks on the bed's eyes (DynoBay.hooks).
-- A tied car stays on its seat, through its runs, until it is let go. Its straps are whip_rope ropes like any other:
-- they hold it as a rope tied to the ground holds a car, springing as it strains and stopping it hard past their
-- stretch, on the game of whoever drives it. This file only turns the drums with its driven wheels while this player
-- drives it.
-- A run on a tied car never wobbles (server/dyno.lua). The rig (client/dyno.lua) takes the car as a run starts
-- (DynoTie.handOver), and lets it down onto the rollers when it ends, where the straps hold it again
-- (DynoTie.handBack).

DynoTie = {}

local SEAT_MS = 1500                 -- the most a car is slid onto its seat for, as it is tied down
local SEAT_NEAR_M, SEAT_NEAR_DEG = 0.02, 0.5
local SEAT_DROP_M = 0.03             -- what the slide leaves undone is closed at once, the car this far above where it was
-- Settled on its springs, a car is tied down only this close to its seat (metres across or along the bed, degrees off
-- its heading): the server's straps and every game's hooks are put for where it sits. Wide enough for a car shifting
-- on its springs as it settles.
local SEAT_OFF = { across = 0.15, along = 0.15, deg = 5.0 }
local MOVED_WHY = 'The vehicle was moved off the dyno'
local SLIDE_GAIN, SLIDE_TOP, SLIDE_TURN_TOP = 4.0, 0.8, 0.6     -- per second; m/s and radians a second at the most
local REST_MS = 300                  -- how long it is left on its springs before where it sits is read
local DRUM_LAG = 2.5                 -- per second: the drums follow the wheels as a heavy roller does
local IDLE_R = Dyno.IDLE_R           -- GTA's revs at idle
local ACCELERATE, BRAKE, HANDBRAKE = 71, 72, 76

--- [key] = the car tied down on that dyno, as the server says: { id, netId, look = { straps, along, carZ, floor },
--- state = 'tying' | 'releasing' }
local ties = {}
--- The tied car this player drives, while its drums follow its wheels: { veh, b = its bed, drum = the drums' speed,
--- m/s }; nil for none.
local driven = nil

--- A tie's car on this game, or nil.
local function vehOf(t)
    return t and DynoHold.carOf(t.netId) or nil
end

-- ============================================
-- The drums under a driven tied car
-- ============================================

--- How fast the driven tyres run, m/s, from the revs through the gear the car is in: GTA's revs follow the wheels with
--- the clutch in. None at idle, on the brakes or out of gear.
local function tyreSpeed(veh)
    if IsControlPressed(0, BRAKE) or IsControlPressed(0, HANDBRAKE) then return 0.0 end
    local r, gear = GetVehicleCurrentRpm(veh), GetVehicleCurrentGear(veh)
    if not (gear and gear >= 1) or (GetControlNormal(0, ACCELERATE) < 0.02 and r <= IDLE_R + 0.05) then return 0.0 end
    local ratio = GetVehicleGearRatio(veh, gear)
    if not (type(ratio) == 'number' and ratio > 0) then return 0.0 end
    return r * Dyno.tyreTop(AutosHandling(veh, 'fInitialDriveMaxFlatVel'), ratio)
end

--- A frame of `d` (driven): its drums turned with its wheels.
local function turnDrums(d, dt)
    d.drum = d.drum + (tyreSpeed(d.veh) - d.drum) * math.min(1.0, DRUM_LAG * dt)
    DynoBay.turn(d.b, d.drum, dt)
end

--- Every frame while `d` is the tied car this player drives (follow), and it and its bed are there.
local function loop(d)
    CreateThread(function()
        local last = GetGameTimer()
        while driven == d and not d.b.gone and DoesEntityExist(d.veh) do
            local now = GetGameTimer()
            local dt = math.min(0.1, (now - last) / 1000.0)
            last = now
            local cost = WhipCost.start()   -- /whipcost
            local ok, err = pcall(turnDrums, d, dt)
            WhipCost.stop('dyno: the cars tied down', cost)
            if not ok then
                print(('[whip_autos] the dyno\'s tied car: %s'):format(tostring(err)))
                break
            end
            Wait(0)
        end
        if driven == d then driven = nil end
    end)
end

--- The bed the car `veh` is tied down on, while its drums are its driver's to turn: the bed stands here, and the car is
--- not being let go of or on a run. Else nil.
local function bedUnder(veh)
    if DynoRig.has(veh) then return nil end
    for key, t in pairs(ties) do
        if t.state ~= 'releasing' and vehOf(t) == veh then return DynoBay.byKey(key) end
    end
    return nil
end

--- The drums set to follow the tied car this player is at the wheel of, from here on, or none. Asked whenever that may
--- have changed: this player's seat, a tie, the beds, a run ended on the car, this player back up.
local function follow()
    local veh = AutosDrivenCar()
    local b = veh and not AutosYes(IsEntityDead(PlayerPedId())) and bedUnder(veh) or nil
    if driven and driven.veh == veh and driven.b == b then return end
    driven = nil
    if not veh or not b then return end
    local seat = DynoBay.seatFor(veh, b)
    if not seat then return end
    DynoBay.arrange(b, seat)     -- the drums its wheels drive set turning
    driven = { veh = veh, b = b, drum = 0.0 }
    loop(driven)
end

--- The drums no longer follow a car.
local function letBe() driven = nil end

-- whip_core's seat events fire again as this player changes seat, so a driver's seat taken or left is always said
AddEventHandler('whip_core:vehicle:entered', follow)
AddEventHandler('whip_core:vehicle:exited', follow)
AddEventHandler('whip_core:player:died', letBe)
AddEventHandler('whip_core:player:revived', follow)     -- brought back in the seat they died in

-- ============================================
-- What the server says
-- ============================================

local function tieOf(info)
    if type(info) ~= 'table' or type(info.look) ~= 'table' then return nil end
    return { id = info.id, netId = tonumber(info.netId), look = info.look,
             state = info.state == 'releasing' and 'releasing' or 'tying' }
end

--- A dyno's tie as the server has it now (nil: none): its hooks on the bed, its car held or let go of.
local function apply(key, info)
    if not DynoBed.PLACE[key] then return end
    local t = tieOf(info)
    local was = ties[key]
    -- the same tie, its state moved on: its look (and the hooks hung for it) kept
    if t and was and was.id == t.id then
        was.state = t.state
    else
        ties[key] = t
        local b = DynoBay.byKey(key)
        if b then DynoBay.hooks(b, t and t.look or nil) end
    end
    follow()
end

RegisterNetEvent('whip_autos:client:dynoTie', function(key, info)
    if type(key) ~= 'string' then return end
    apply(key, info)
end)

--- Every dyno's tie, from the server's list (whip_autos:dynoRuns, client/dyno_live.lua).
---@param list table|nil  [key] = its tie or false
function DynoTie.set(list)
    if type(list) ~= 'table' then return end
    for _, key in ipairs(DynoBed.KEYS) do apply(key, list[key]) end
end

-- The beds stood here again: each tie's hooks hung on its bed (one with its hooks on already keeps them).
DynoBay.onStood(function()
    for key, t in pairs(ties) do
        local b = DynoBay.byKey(key)
        if b then DynoBay.hooks(b, t.look) end
    end
    follow()
end)

-- This player left the dynos.
DynoBay.onGone(letBe)

--- The car tied down on the dyno `key`, or nil: { netId, look, state }.
---@param key string
---@return table|nil
function DynoTie.of(key)
    return ties[key]
end

--- A run starts on this car (client/dyno.lua): the rig has it, and its drums, from here.
---@param veh number
function DynoTie.handOver(veh)
    if driven and driven.veh == veh then letBe() end
end

--- A run has ended and let its car down: tied, the straps hold it again, and its drums follow its wheels again if this
--- player still drives it. Never waits.
function DynoTie.handBack() follow() end

-- ============================================
-- Tying down and letting go (client/dyno_controls.lua)
-- ============================================

--- Why a car settled on its springs is too far off its seat to be tied down, or nil (DynoBay.offSeat, at SEAT_OFF).
---@param seat table  DynoBay.seatFor's
---@return string|nil why, number along  where its origin is along the bed, in the bed's space
local function offSeat(veh, seat)
    return DynoBay.offSeat(veh, seat, SEAT_OFF)
end

--- A car slid onto its seat on the rollers, its weight on them, by its own speed: the bed's seat in the middle of the
--- rollers, square to the bed. It was lined up as it was driven on (DynoBay.LINE_UP, asked first), so this is the last
--- of the way. SEAT_NEAR is only what it aims for: a car whose tyres the rollers hold seldom gets that close, so at
--- SEAT_MS whatever is left is closed at once (no more than LINE_UP lets a car be off). False and why when it was taken
--- away meanwhile, someone got in at the wheel, or it was pushed off its line meanwhile.
---@async
---@return boolean ok, string|nil why
local function slideOn(veh, seat)
    local untilAt = GetGameTimer() + SEAT_MS
    while true do
        if not DoesEntityExist(veh) or GetPedInVehicleSeat(veh, -1) ~= 0 then return false, MOVED_WHY end
        local p = GetEntityCoords(veh)
        local dx, dy = seat.x - p.x, seat.y - p.y
        local dist = math.sqrt(dx * dx + dy * dy)
        local turn = (seat.heading - GetEntityHeading(veh) + 180.0) % 360.0 - 180.0
        local there = dist < SEAT_NEAR_M and math.abs(turn) < SEAT_NEAR_DEG
        if there or GetGameTimer() >= untilAt then
            SetEntityVelocity(veh, 0.0, 0.0, GetEntityVelocity(veh).z)
            SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
            if there then return true end
            local off = DynoBay.offSeat(veh, seat, DynoBay.LINE_UP)
            if off then return false, off end
            -- what is left of the way, at once: put down a little above where it is, so its tyres land on the rollers
            SetEntityCoordsNoOffset(veh, seat.x, seat.y, p.z + SEAT_DROP_M, false, false, false)
            SetEntityHeading(veh, seat.heading)
            return true
        end
        local k = dist * SLIDE_GAIN > SLIDE_TOP and SLIDE_TOP / dist or SLIDE_GAIN
        SetEntityVelocity(veh, dx * k, dy * k, GetEntityVelocity(veh).z)
        local spin = math.max(-SLIDE_TURN_TOP, math.min(SLIDE_TURN_TOP, math.rad(turn) * SLIDE_GAIN))
        SetEntityAngularVelocity(veh, 0.0, 0.0, spin)
        Wait(0)
    end
end

--- The car on the dyno `b` tied down: slid onto its seat on the rollers, left to rest on its springs, and its straps
--- put on by the server (taken in tight there). Nobody may be at its wheel: this game takes it. Waits.
---@async
---@param b table  the bed
---@return boolean ok, string|nil why
function DynoTie.tie(b)
    if not b.place then return false, 'Only the shop\'s dynos have straps' end
    if ties[b.place] then return false, 'A car is tied down on this dyno already' end
    if DynoRig.busy(b.key) then return false, 'Not while a run is going' end
    local veh = DynoBay.carOn(b)
    if veh and GetPedInVehicleSeat(veh, -1) ~= 0 then return false, 'Someone is at the wheel' end
    local refused = DynoRig.refusal(veh, true)
    if refused then return false, refused end
    ---@cast veh -nil
    local seat, why = DynoBay.seatFor(veh, b)
    if not seat then return false, why or 'This vehicle cannot go on the dyno' end
    -- lined up as it was driven on: the slide only takes it the last of the way, never swings a sideways car round
    local notLinedUp = DynoBay.offSeat(veh, seat, DynoBay.LINE_UP)
    if notLinedUp then return false, notLinedUp end
    local vehicleId, whyId = Whip.core:ResolveVehicle(veh)
    if not vehicleId then return false, whyId or 'This vehicle cannot be tied down' end
    if not AutosTakeControl(veh, 2, 500) then return false, 'Could not get control of the vehicle: try again' end
    if b.gone then return false, 'The dyno was taken away' end
    -- onto its seat on the rollers, then left to settle on its springs
    local slid, whySlid = slideOn(veh, seat)
    if not slid then return false, whySlid end
    Wait(REST_MS)
    if not DoesEntityExist(veh) or b.gone then return false, 'There\'s no car on the dyno' end
    if GetPedInVehicleSeat(veh, -1) ~= 0 then return false, 'Someone is at the wheel' end
    -- its wheels read again, where its springs hold them now (the seat itself is still the bed's for it)
    seat, why = DynoBay.seatFor(veh, b)
    if not seat then return false, why or 'This vehicle cannot go on the dyno' end
    -- where it came to rest, read from the car: tied down only close to its seat, its straps put for where it is
    local off, along = offSeat(veh, seat)
    if off then return false, off end
    seat.along = along
    local straps = DynoBay.straps(seat)
    if #straps == 0 then return false, 'This vehicle has nowhere to put a strap' end
    -- the floor this game stood the bed on: the server hangs the straps' bed ends from it, as the hooks hang here
    local look = { straps = straps, along = seat.along, carZ = GetEntityCoords(veh).z - b.at.z, floor = b.at.z }
    local ok, whyTie = Whip.core:Callback('whip_autos:dynoTie', vehicleId, b.place, look)
    if not ok then return false, whyTie or 'The car could not be tied down' end
    return true
end

--- The car tied down on the dyno `b` let go: its straps let out and taken off by the server. Waits.
---@async
---@param b table  the bed
---@return boolean ok, string|nil why
function DynoTie.release(b)
    local t = b.place and ties[b.place]
    if not t or t.state == 'releasing' then return false, 'Nothing is tied down on this dyno' end
    if DynoRig.busy(b.key) then return false, 'Not while a run is going' end
    local ok, why = Whip.core:Callback('whip_autos:dynoUntie', b.place)
    if not ok then return false, why or 'The car could not be let go' end
    return true
end
