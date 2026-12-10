-- ============================================
-- whip_autos — a car tied down on the dyno (client)
-- ============================================
-- The car on one of the shop's dynos is tied down from the dyno's screen stand (client/dyno_controls.lua): the game
-- of whoever ties it slides it onto its seat on the rollers, and the server puts its straps on and takes them in
-- until they are tight (server/dyno.lua). Every game hangs the straps' hooks on the bed's eyes (DynoParts.straps).
-- A tied car stays on its seat, through its runs, until it is let go, held by whichever game has it:
--   * Nobody at the wheel: it rests on the rollers, and is put back on its seat if something pushes it off.
--   * Its driver at the wheel (their game has it): it stays on the rollers with its weight on them, and the straps
--     pull it back toward its seat as it strains against them (strain): two pulls, near its front and rear wheels,
--     each a stiff spring on how far that end of the car is off its place across the floor, and a damper on how fast
--     it moves. It lunges a few centimetres and rocks on its springs; it goes nowhere. Up and down, pitch and roll
--     are its own. The drums turn with its driven wheels.
-- A run on a tied car never wobbles (server/dyno.lua). The rig (client/dyno.lua) takes the car as a run starts
-- (DynoTie.handOver), and lets it down onto the rollers when it ends, where the straps hold it again.

DynoTie = {}

local SEAT_MS = 1500                 -- the most a car is slid onto its seat for, as it is tied down
local SEAT_NEAR_M, SEAT_NEAR_DEG = 0.02, 0.5
local SLIDE_GAIN, SLIDE_TOP, SLIDE_TURN_TOP = 4.0, 0.8, 0.6     -- per second; m/s and radians a second at the most
local REST_MS = 300                  -- how long it is left on its springs before where it sits is read
local PUSHED_M, PUSHED_DEG = 0.3, 6.0     -- a resting tied car pushed further than this is put back on its seat
local LOOK_MS = 125                  -- how often the tied cars are looked at while none is driven here
local DRUM_LAG = 2.5                 -- per second: the drums follow the wheels as a heavy roller does
local IDLE_R = 0.2                   -- GTA's revs at idle
local ACCELERATE, BRAKE, HANDBRAKE = 71, 72, 76

-- The straps' pull on a driven tied car (strain): flat out against them, a car moves STRAP_K's worth: about 5 cm
-- for a pull of 1 g
local STRAP_K = 220.0                -- per second squared, for each metre an end of the car is off its place
local STRAP_C = 26.0                 -- per second: the damper, about critical for STRAP_K
local STRAP_MOST = 1.5               -- m/s: the most an end's speed is changed in a frame
local IMPULSE_FELT = 0.5             -- a car feels half of an impulse ApplyForceToEntity gives it (measured)

--- [key] = the car tied down on that dyno, as the server says: { id, netId, vehicleId, look = { straps, along,
--- carZ }, state = 'tying' | 'held' | 'releasing' }
local ties = {}
--- [veh] = this game's hold on a tied car it drives: { key, ends = { { y = along the car, tx, ty = its place on the
--- floor, px, py = where it was last frame } }, drum = the drums' speed, m/s }
local holds = {}
local looping = false

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

--- A tie's car on this game, or nil.
local function vehOf(t)
    if not t or not t.netId or not NetworkDoesNetworkIdExist(t.netId) then return nil end
    local veh = NetworkGetEntityFromNetworkId(t.netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return nil end
    return veh
end

-- ============================================
-- Holding a tied car
-- ============================================

--- A tied car its driver has just taken the wheel of: the places on the floor of its two ends (its axles), from the
--- tie's place along the bed, square to it; and the drums its wheels drive set turning.
local function holdFor(key, veh, b, t)
    local seat = DynoBay.seatFor(veh, b)
    if not seat then return nil end
    DynoBay.arrange(b, seat)
    local front, rear = 1.2, -1.2
    for _, w in ipairs(seat.wheels) do
        if w.front then front = w.y else rear = w.y end
    end
    local ends = {}
    for i, y in ipairs({ front, rear }) do
        local at = DynoBed.world(b.at, b.heading, vector3(0.0, t.look.along + y, 0.0))
        ends[i] = { y = y, tx = at.x, ty = at.y }
    end
    local h = { key = key, ends = ends, drum = 0.0 }
    holds[veh] = h
    return h
end

--- The straps' pull on a driven tied car, a frame's worth: at each end, a stiff spring on how far it is off its place
--- across the floor and a damper on how fast it moves there, given as a push at that end at the car's own height.
--- Half the car's weight is at each end. Up and down, pitch and roll are left to the car and its springs.
local function strain(veh, h, dt)
    if dt <= 0.0 or dt > 0.1 then
        -- a long frame: where its ends were is too old to tell their speed by
        for _, e in ipairs(h.ends) do e.px = nil end
        return
    end
    local fwd, right, up = GetEntityMatrix(veh)
    for _, e in ipairs(h.ends) do
        local p = GetOffsetFromEntityInWorldCoords(veh, 0.0, e.y, 0.0)
        local ux, uy = 0.0, 0.0
        if e.px then ux, uy = (p.x - e.px) / dt, (p.y - e.py) / dt end
        e.px, e.py = p.x, p.y
        local dx = (STRAP_K * (e.tx - p.x) - STRAP_C * ux) * dt * 0.5
        local dy = (STRAP_K * (e.ty - p.y) - STRAP_C * uy) * dt * 0.5
        local d = math.sqrt(dx * dx + dy * dy)
        if d > STRAP_MOST then dx, dy = dx * STRAP_MOST / d, dy * STRAP_MOST / d end
        -- into the car's own axes, scaled so the car feels all of it (ApplyForceToEntity: its weight times this)
        ApplyForceToEntity(veh, 1, (dx * right.x + dy * right.y) / IMPULSE_FELT, (dx * fwd.x + dy * fwd.y) / IMPULSE_FELT,
            (dx * up.x + dy * up.y) / IMPULSE_FELT, 0.0, e.y, 0.0, 0, true, true, true, false, true)
    end
end

--- How fast the driven tyres run, m/s, from the revs through the gear the car is in: GTA's revs follow the wheels with
--- the clutch in. None at idle, on the brakes or out of gear.
local function tyreSpeed(veh)
    if IsControlPressed(0, BRAKE) or IsControlPressed(0, HANDBRAKE) then return 0.0 end
    local r, gear = GetVehicleCurrentRpm(veh), GetVehicleCurrentGear(veh)
    if not (gear and gear >= 1) or (GetControlNormal(0, ACCELERATE) < 0.02 and r <= IDLE_R + 0.05) then return 0.0 end
    local ratio = type(GetVehicleGearRatio) == 'function' and GetVehicleGearRatio(veh, gear) or nil
    if not (type(ratio) == 'number' and ratio > 0) then return 0.0 end
    local flat = GetVehicleHandlingFloat(veh, 'CHandlingData', 'fInitialDriveMaxFlatVel')
    return r * flat * 1.2 / (3.6 * ratio)
end

--- A frame of a driven tied car: the straps' pull on it, and the drums turned with its wheels.
local function heldFrame(veh, h, b, dt)
    strain(veh, h, dt)
    h.drum = h.drum + (tyreSpeed(veh) - h.drum) * math.min(1.0, DRUM_LAG * dt)
    DynoBay.turn(b, h.drum, dt)
end

--- A resting tied car looked at: put back on its seat if something pushed it off.
local function rest(t, veh, b, now)
    if now < (t.lookAt or 0) then return end
    t.lookAt = now + LOOK_MS * 2
    local want = DynoBed.world(b.at, b.heading, vector3(0.0, t.look.along, 0.0))
    local p = GetEntityCoords(veh)
    local off = math.sqrt((p.x - want.x) ^ 2 + (p.y - want.y) ^ 2)
    local turn = math.abs((GetEntityHeading(veh) - b.heading + 180.0) % 360.0 - 180.0)
    if off > PUSHED_M or turn > PUSHED_DEG then
        SetEntityCoordsNoOffset(veh, want.x, want.y, p.z, false, false, false)
        SetEntityHeading(veh, b.heading)
        SetEntityVelocity(veh, 0.0, 0.0, 0.0)
    end
end

--- One look at every tied car: each this game has is held, the straps pulling on it while this player drives it; a
--- hold on a car no longer tied, gone, on a run or another game's is let go of.
local function tick(dt, now)
    local me = PlayerPedId()
    for key, t in pairs(ties) do
        local veh, b = vehOf(t), DynoBay.byKey(key)
        if veh and b and t.state ~= 'releasing' and not DynoRig.has(veh) and NetworkHasControlOfEntity(veh) then
            local h = holds[veh]
            if GetPedInVehicleSeat(veh, -1) == me and not yes(IsEntityDead(me)) then
                h = h or holdFor(key, veh, b, t)
                if h then heldFrame(veh, h, b, dt) end
            else
                holds[veh] = nil
                rest(t, veh, b, now)
            end
        end
    end
    for veh, h in pairs(holds) do
        local t = ties[h.key]
        if not t or t.state == 'releasing' or vehOf(t) ~= veh or DynoRig.has(veh) or not NetworkHasControlOfEntity(veh) then
            holds[veh] = nil
        end
    end
end

--- While a car is tied down anywhere: every frame while this player drives one, every LOOK_MS while not.
local function loop()
    if looping then return end
    looping = true
    CreateThread(function()
        local last = GetGameTimer()
        while next(ties) or next(holds) do
            local now = GetGameTimer()
            local dt = math.min(0.1, (now - last) / 1000.0)
            last = now
            local cost = WhipCost.start()   -- /whipcost
            local ok, err = pcall(tick, dt, now)
            if not ok then print(('[whip_autos] the dyno\'s tied cars: %s'):format(tostring(err))) end
            WhipCost.stop('dyno: the cars tied down', cost)
            Wait(next(holds) and 0 or LOOK_MS)
        end
        looping = false
    end)
end

-- ============================================
-- What the server says
-- ============================================

local function tieOf(info)
    if type(info) ~= 'table' or type(info.look) ~= 'table' then return nil end
    return { id = info.id, netId = tonumber(info.netId), vehicleId = info.vehicleId, look = info.look,
             state = info.state == 'held' and 'held' or info.state == 'releasing' and 'releasing' or 'tying' }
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
        if b then DynoParts.straps(b, t and t.look or nil) end
    end
    loop()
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

--- The beds stood here again: each tie's hooks hung on its bed.
function DynoTie.wake()
    for key, t in pairs(ties) do
        local b = DynoBay.byKey(key)
        if b then DynoParts.straps(b, t.look) end
    end
    loop()
end

--- The car tied down on the dyno `key`, or nil: { netId, look, state }.
---@param key string
---@return table|nil
function DynoTie.of(key)
    return ties[key]
end

--- Every tied car this game holds, let go of: this player left the dynos, or this resource stops. Never waits.
function DynoTie.letAllGo()
    holds = {}
end

--- A run starts on this car (client/dyno.lua): the rig holds it from here. Once the run lets it down onto the rollers,
--- the straps hold it again.
---@param veh number
function DynoTie.handOver(veh)
    holds[veh] = nil
end

-- ============================================
-- Tying down and letting go (client/dyno_controls.lua)
-- ============================================

--- A car slid onto its seat on the rollers, its weight on them, by its own speed: the bed's seat in the middle of the
--- rollers, square to the bed. False when it was taken away meanwhile, or someone got in at the wheel.
---@async
local function slideOn(veh, seat)
    local untilAt = GetGameTimer() + SEAT_MS
    while GetGameTimer() < untilAt do
        if not DoesEntityExist(veh) or GetPedInVehicleSeat(veh, -1) ~= 0 then return false end
        local p = GetEntityCoords(veh)
        local dx, dy = seat.x - p.x, seat.y - p.y
        local dist = math.sqrt(dx * dx + dy * dy)
        local turn = (seat.heading - GetEntityHeading(veh) + 180.0) % 360.0 - 180.0
        if dist < SEAT_NEAR_M and math.abs(turn) < SEAT_NEAR_DEG then break end
        local k = dist * SLIDE_GAIN > SLIDE_TOP and SLIDE_TOP / dist or SLIDE_GAIN
        SetEntityVelocity(veh, dx * k, dy * k, GetEntityVelocity(veh).z)
        SetEntityAngularVelocity(veh, 0.0, 0.0, math.max(-SLIDE_TURN_TOP, math.min(SLIDE_TURN_TOP, math.rad(turn) * SLIDE_GAIN)))
        Wait(0)
    end
    if not DoesEntityExist(veh) then return false end
    SetEntityVelocity(veh, 0.0, 0.0, GetEntityVelocity(veh).z)
    SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
    return true
end

--- The car on the dyno `b` tied down: slid onto its seat on the rollers, left to rest on its springs, and its straps
--- put on by the server (taken in tight there). Nobody may be at its wheel: this game takes it. Waits.
---@async
---@param b table  the bed
---@return boolean ok, string|nil why
function DynoTie.tie(b)
    if not b.place then return false, 'Only the shop\'s dynos have straps' end
    if ties[b.place] then return false, 'A car is tied down on this dyno already' end
    if DynoRig.on(b.key) or DynoLive.busy(b.key) then return false, 'Not while a run is going' end
    local veh = DynoBay.carOn(b)
    if not veh then return false, 'There\'s no car on the dyno' end
    if GetPedInVehicleSeat(veh, -1) ~= 0 then return false, 'Someone is at the wheel' end
    if GetEntitySpeed(veh) > 0.5 then return false, 'The car must be stopped first' end
    if yes(IsEntityAttached(veh)) or yes(IsVehicleAttachedToTrailer(veh)) then return false, 'Unhook the vehicle first' end
    local seat, why = DynoBay.seatFor(veh, b)
    if not seat then return false, why or 'This vehicle cannot go on the dyno' end
    local vehicleId, whyId = Whip.core:ResolveVehicle(veh)
    if not vehicleId then return false, whyId or 'This vehicle cannot be tied down' end
    if not NetworkHasControlOfEntity(veh) and Whip.core:TakeVehicleControl({ entity = veh }, { attempts = 2, wait = 500 }) ~= true then
        return false, 'Could not get control of the vehicle: try again'
    end
    if b.gone then return false, 'The dyno was taken away' end
    -- onto its seat on the rollers, then left to settle on its springs
    if not slideOn(veh, seat) then return false, 'The vehicle was moved off the dyno' end
    Wait(REST_MS)
    if not DoesEntityExist(veh) or b.gone then return false, 'There\'s no car on the dyno' end
    seat, why = DynoBay.seatFor(veh, b)       -- where it sits now
    if not seat then return false, why or 'This vehicle cannot go on the dyno' end
    local straps = DynoBay.straps(seat)
    if #straps == 0 then return false, 'This vehicle has nowhere to put a strap' end
    local look = { straps = straps, along = seat.along, carZ = GetEntityCoords(veh).z - b.at.z }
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
    if DynoRig.on(b.key) or DynoLive.busy(b.key) then return false, 'Not while a run is going' end
    local ok, why = Whip.core:Callback('whip_autos:dynoUntie', b.place)
    if not ok then return false, why or 'The car could not be let go' end
    return true
end
