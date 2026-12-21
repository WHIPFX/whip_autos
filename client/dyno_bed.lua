-- ============================================
-- whip_autos — the dyno's beds in the world (client)
-- ============================================
-- Stands dyno beds (shared/dyno_bed.lua has their measurements) with their moving parts, and says which car is on one
-- and where it sits:
--   * the bed, its ramps, and the screen on its stand in front of it, with the screen's face its picture is drawn on
--   * a drum at each axis: its own prop, turned under a driven tyre (DynoBay.turn) by a run (client/dyno_live.lua) or
--     by a tied car its driver revs (client/dyno_tie.lua). The bed carries a car until the rig (client/dyno.lua)
--     switches its collision off (DynoBay.grip): a driven tyre only turns freely with nothing under it.
--   * the carriage, slid under the car's front axle, and its lead screw
--   * the stand's gauges, stack light and readout, and the pop-up fan, moved by client/dyno_parts.lua
--   * the hooks of a tied car's straps, each on its eye (DynoBay.hooks)
-- Made on this player's game only: none of it is networked. The dyno's own places (Config.Dyno, at the foot of this
-- file) stand a bed each while this player is near them; /whiplashdyno bed (client/dyno_test.lua) stands one
-- anywhere. Every bed takes any car: its carriage goes under the front axle, and only a driven axle's drum turns.

DynoBay = {}

local LOAD_MS = 5000
local STAND_AT = DynoBed.STAND_AT

--- Every bed standing. A bed: { at = its origin on the floor, heading, place = which of the shop's places it stands
--- at (nil for /whiplashdyno bed's), key = its place or 'test', props = every prop it was made with, bed, ramps, screen,
--- carriage, drums = { prop }, drumY = { each drum's place along the bed }, turns = { which drums turn in a run },
--- angle = how far they have turned, degrees, car = the vehicle on its deck and near = the one on its deck or its ramps
--- (watch), gone = it has been taken away; and its moving parts: brakes (each drum's brake rotors, by the drum's
--- number), brakeAngle, needles, lamps, lcds (by name), fan, fanRotors, screw, hooks (a tied car's straps') }.
local bays = {}

--- The bed and its ramps in the bed's own space, with a little to spare: another vehicle in here is in the way.
--- deckRear: where the ramps meet the bed; a car whose origin is ahead of it is on the bed.
local OUTLINE = DynoBed.OUTLINE

--- A point of a bed's space, in the world: three numbers.
local world = DynoBed.worldXYZ

-- ============================================
-- Props
-- ============================================

-- Inside a building, a prop a script makes draws only once it is filed in a room. A prop made in one waits here
-- until this player is in that building within FILE_RANGE of it, and is filed then in the room it stands in, so a
-- player who comes near from an office next door does not file it in the office: the room whose box (the building's
-- own, in its own space) holds the prop's middle, the player's room where theirs is one of those, else the smallest.
-- A prop in no room's box, or in a building whose rooms the game cannot say, is filed in the player's room only while
-- they stand within FILE_NEAR of it in the same building. Looked at every FILE_MS while props wait, never each frame.
local FILE_RANGE = 12.0
local FILE_NEAR = 4.0
local FILE_MS = 500
local unfiled = {}       -- the props still waiting
local filing = false     -- the thread below is running
-- FiveM's room natives: a game may not have them, and one that has may throw (each read is under pcall)
local HAS_ROOMS = GetInteriorRoomCount ~= nil and GetInteriorRoomName ~= nil and GetInteriorRoomExtents ~= nil
    and GetOffsetFromInteriorInWorldCoords ~= nil
local roomsRead = nil    -- { id, rooms } for the building last read, while props wait (rooms: roomsOf's)

--- Are two room keys the same? The game hands one back signed or unsigned.
local function sameKey(a, b)
    local ia, ib = math.tointeger(a), math.tointeger(b)
    return ia ~= nil and ib ~= nil and (ia & 0xFFFFFFFF) == (ib & 0xFFFFFFFF)
end

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

--- A building's rooms from its own room boxes: { o = its origin in the world, ex, ey, ez = its axes there, list = {
--- { key, mn, mx = its box in the building's space, vol } } }, or false when it has none to read.
local function readRooms(id)
    local count = GetInteriorRoomCount(id)
    if type(count) ~= 'number' or count < 2 then return false end
    -- where the game has placed it: its origin, and a metre along each of its own axes
    local o = GetOffsetFromInteriorInWorldCoords(id, 0.0, 0.0, 0.0)
    local ex = GetOffsetFromInteriorInWorldCoords(id, 1.0, 0.0, 0.0) - o
    local ey = GetOffsetFromInteriorInWorldCoords(id, 0.0, 1.0, 0.0) - o
    local ez = GetOffsetFromInteriorInWorldCoords(id, 0.0, 0.0, 1.0) - o
    local list = {}
    for i = 1, count - 1 do      -- room 0 is the building's limbo: its outside
        local name = GetInteriorRoomName(id, i)
        local x1, y1, z1, x2, y2, z2 = GetInteriorRoomExtents(id, i)
        if type(name) == 'string' and name ~= '' and x1 then
            local mn = vector3(math.min(x1, x2), math.min(y1, y2), math.min(z1, z2))
            local mx = vector3(math.max(x1, x2), math.max(y1, y2), math.max(z1, z2))
            list[#list + 1] = { key = GetHashKey(name), mn = mn, mx = mx,
                                vol = (mx.x - mn.x) * (mx.y - mn.y) * (mx.z - mn.z) }
        end
    end
    return { o = o, ex = ex, ey = ey, ez = ez, list = list }
end

--- The rooms of the building `id` (the player's: the room natives answer on that number), read once while props wait:
--- readRooms's, false when the game cannot say them, nil while the building is still loading.
---@return table|false|nil
local function roomsOf(id)
    if roomsRead and roomsRead.id == id then return roomsRead.rooms end
    if not AutosYes(IsInteriorReady(id)) then return nil end
    local ok, rooms = false, nil
    if HAS_ROOMS then ok, rooms = pcall(readRooms, id) end
    roomsRead = { id = id, rooms = ok and rooms or false }
    return roomsRead.rooms
end

--- The room whose box holds the point `p`, of `rooms` (readRooms's): `prefer`'s where its box is one of them (the
--- player's: the game follows them through its doorways, so it knows where boxes overlap), else the smallest (a small
--- room's box can sit inside a big one's). nil: none holds it.
local function roomAt(rooms, p, prefer)
    local d = p - rooms.o
    local x, y, z = dot(d, rooms.ex), dot(d, rooms.ey), dot(d, rooms.ez)
    local best = nil
    for _, room in ipairs(rooms.list) do
        local mn, mx = room.mn, room.mx
        if x >= mn.x and x <= mx.x and y >= mn.y and y <= mx.y and z >= mn.z and z <= mx.z then
            if sameKey(room.key, prefer) then return room.key end
            if not best or room.vol < best.vol then best = room end
        end
    end
    return best and best.key or nil
end

--- A prop's middle in the world: its origin may be on the floor, where the boxes of the rooms above and below meet.
local function middleOf(obj)
    local mn, mx = GetModelDimensions(GetEntityModel(obj))
    return GetOffsetFromEntityInWorldCoords(obj, (mn.x + mx.x) / 2, (mn.y + mx.y) / 2, (mn.z + mx.z) / 2)
end

local function fileProps()
    local ped = PlayerPedId()
    local interior = GetInteriorFromEntity(ped)
    local left = {}
    if interior ~= 0 then
        local mine, at = GetRoomKeyFromEntity(ped), GetEntityCoords(ped)
        local rooms = roomsOf(interior)
        local here = nil     -- the building the game puts at the player, asked as it is at a prop
        for _, obj in ipairs(unfiled) do
            if DoesEntityExist(obj) then
                local p = middleOf(obj)
                local d = #(p - at)
                local room = nil
                if rooms and d <= FILE_RANGE then room = roomAt(rooms, p, mine) end
                if not room and rooms ~= nil and d <= FILE_NEAR and mine ~= 0 then
                    here = here or GetInteriorAtCoords(at.x, at.y, at.z)
                    if here ~= 0 and GetInteriorAtCoords(p.x, p.y, p.z) == here then room = mine end
                end
                if room then ForceRoomForEntity(obj, interior, room) else left[#left + 1] = obj end
            end
        end
    else
        for _, obj in ipairs(unfiled) do
            if DoesEntityExist(obj) then left[#left + 1] = obj end
        end
    end
    unfiled = left
    if #left == 0 then roomsRead = nil end
end

--- A prop just made at this place: filed now if it can be, or when the player comes to it.
local function fileLater(obj, x, y, z)
    if GetInteriorAtCoords(x, y, z + 1.0) == 0 then return end      -- out of doors: nothing to file
    unfiled[#unfiled + 1] = obj
    fileProps()
    if filing or #unfiled == 0 then return end
    filing = true
    CreateThread(function()
        while #unfiled > 0 do
            Wait(FILE_MS)
            fileProps()
        end
        filing = false
    end)
end

--- A prop made at a point of the world, held still: the props are not dynamic. nil: this game does not have the model.
---@async
---@return number|nil obj
local function spawn(model, x, y, z)
    local hash = Whip.core:LoadModel(model, LOAD_MS)     -- a local first: a model that did not load answers no value
    if type(hash) ~= 'number' then return nil end
    local obj = CreateObjectNoOffset(hash, x, y, z, false, false, false)
    SetModelAsNoLongerNeeded(hash)
    if not obj or obj == 0 then return nil end
    FreezeEntityPosition(obj, true)
    fileLater(obj, x, y, z)
    return obj
end

--- One of a bed's props, made at a point of the space of `at` facing `heading` (the bed's, or its stand's), facing as
--- that does. It is the bed's to take away (b.props).
---@async
---@return number|nil obj
local function makeIn(b, at, heading, model, x, y, z)
    local obj = spawn(model, world(at, heading, x, y, z))
    if not obj then return nil end
    SetEntityRotation(obj, 0.0, 0.0, heading, 2, true)
    b.props[#b.props + 1] = obj
    return obj
end

--- One of a bed's props, made at a point of the bed's space.
---@async
local function make(b, model, x, y, z) return makeIn(b, b.at, b.heading, model, x, y, z) end

--- A moving part (client/dyno_parts.lua turns it): made like any prop, and nothing collides with it. In the bed's
--- space, or `at` and `heading`'s (the stand's) when given.
---@async
---@return number|nil obj
local function part(b, model, x, y, z, at, heading)
    local obj = makeIn(b, at or b.at, heading or b.heading, model, x, y, z)
    if obj then SetEntityCollision(obj, false, false) end
    return obj
end

local function drop(obj)
    if obj and DoesEntityExist(obj) then DeleteEntity(obj) end
end

-- ============================================
-- The hooks of a tied car's straps
-- ============================================

--- The quaternion that turns a part's own X, Y and Z onto `x`, `y` and `z` (unit, square to each other, z = x × y).
---@return table q  { x, y, z, w }
local function quatOf(x, y, z)
    local m00, m01, m02 = x.x, y.x, z.x
    local m10, m11, m12 = x.y, y.y, z.y
    local m20, m21, m22 = x.z, y.z, z.z
    local trace = m00 + m11 + m22
    if trace > 0.0 then
        local s = 0.5 / math.sqrt(trace + 1.0)
        return { w = 0.25 / s, x = (m21 - m12) * s, y = (m02 - m20) * s, z = (m10 - m01) * s }
    elseif m00 > m11 and m00 > m22 then
        local s = 2.0 * math.sqrt(1.0 + m00 - m11 - m22)
        return { w = (m21 - m12) / s, x = 0.25 * s, y = (m01 + m10) / s, z = (m02 + m20) / s }
    elseif m11 > m22 then
        local s = 2.0 * math.sqrt(1.0 + m11 - m00 - m22)
        return { w = (m02 - m20) / s, x = (m01 + m10) / s, y = 0.25 * s, z = (m12 + m21) / s }
    end
    local s = 2.0 * math.sqrt(1.0 + m22 - m00 - m11)
    return { w = (m10 - m01) / s, x = (m02 + m20) / s, y = (m12 + m21) / s, z = 0.25 * s }
end

--- Where each strap's hook goes, on its eye bar: { at = vector3, q }. (The ratchet rides on the strap itself, where it
--- hangs: whip_rope carries it, CreateRope's attach in server/dyno.lua.)
local function hookPlaces(b, look)
    local list = {}
    local h = math.rad(b.heading)
    local bar = vector3(-math.sin(h), math.cos(h), 0.0)     -- the eye bars run along the bed
    for _, s in ipairs(look.straps) do
        local eye, hookY = DynoBed.strapLine(b.at, b.heading, s, look)
        if eye then
            -- its X along the bar, its Y toward the car
            local hz = vector3(bar.y * hookY.z - bar.z * hookY.y, bar.z * hookY.x - bar.x * hookY.z, bar.x * hookY.y - bar.y * hookY.x)
            list[#list + 1] = { at = eye, q = quatOf(bar, hookY, hz) }
        end
    end
    return list
end

--- A bed's hooks taken away.
local function unfit(b)
    for _, obj in ipairs(b.hooks or {}) do drop(obj) end
    b.hooks = nil
end

--- A bed's hooks made where `list` says (hookPlaces), nothing colliding with them. Any it had already go first.
---@async
local function fit(b, list)
    unfit(b)
    local made = {}
    b.hooks = made
    for _, p in ipairs(list) do
        local obj = spawn(DynoBed.STRAP.hook, p.at.x, p.at.y, p.at.z)
        if b.gone or b.hooks ~= made then return drop(obj) end      -- the bed went, or the car was let go, meanwhile
        if obj then
            SetEntityQuaternion(obj, p.q.x, p.q.y, p.q.z, p.q.w)
            SetEntityCollision(obj, false, false)
            made[#made + 1] = obj
        end
    end
end

--- The hooks of the straps of the car tied down on this bed (client/dyno_tie.lua), while whip_rope has them out:
--- `look` is its tie's ({ straps, along, carZ }), nil for none (the hooks go).
---@param b table
---@param look table|nil
function DynoBay.hooks(b, look)
    if b.hooksFor == look then return end
    b.hooksFor = look
    if not look or GetResourceState('whip_rope') ~= 'started' or type(look.straps) ~= 'table' or #look.straps == 0
        or not look.along or not look.carZ then
        unfit(b)
        return
    end
    local list = hookPlaces(b, look)
    CreateThread(function() fit(b, list) end)
end

-- ============================================
-- The drums and the carriage
-- ============================================
-- The carriage, and the front drum it carries, slide along the bed to where a car's front axle is (slide):
-- GLIDE metres a second, so it is seen to travel, from as soon as a car is on the bed or its ramps.
local GLIDE = 0.4
local gliding = false

--- A drum put at its place along the bed, and the brake's rotors with it if it has them.
local function drumAt(b, i, y)
    local x, wy, z = world(b.at, b.heading, 0.0, y, DynoBed.DRUM.axisZ)
    for _, obj in ipairs({ b.drums[i] or false, b.brakes[i] or false }) do
        if obj and DoesEntityExist(obj) then SetEntityCoordsNoOffset(obj, x, wy, z, false, false, false) end
    end
    b.drumY[i] = y
end

--- The carriage, and its drum (the second), put at `y` along the bed.
local function carriageAt(b, y)
    if b.carriage and DoesEntityExist(b.carriage) then
        local x, wy, z = world(b.at, b.heading, 0.0, y, 0.0)
        SetEntityCoordsNoOffset(b.carriage, x, wy, z, false, false, false)
    end
    drumAt(b, 2, y)
    b.carriageY = y
    DynoParts.screw(b)      -- the lead screw turns as the carriage travels
end

--- Every frame while a carriage is on its way: moved on by GLIDE a second, until each is there.
local function glide()
    if gliding then return end
    gliding = true
    CreateThread(function()
        local last = GetGameTimer()
        while true do
            Wait(0)
            local now = GetGameTimer()
            local step = GLIDE * (now - last) / 1000.0
            last = now
            local moving = false
            for _, b in ipairs(bays) do
                local to = b.carriageTo
                if to and not b.gone then
                    local y = b.carriageY or to
                    if math.abs(to - y) <= step then
                        carriageAt(b, to)
                        b.carriageTo = nil
                    else
                        carriageAt(b, y + (to > y and step or -step))
                        moving = true
                    end
                end
            end
            if not moving then break end
        end
        gliding = false
    end)
end

--- A bed's carriage sent to `y` along the bed, gliding there.
local function slide(b, y)
    if not b.carriage or b.gone then return end
    if b.carriageY == y then
        b.carriageTo = nil
        return
    end
    b.carriageTo = y
    glide()
end

--- A bed set for a car: its drums (at once) and its carriage with the drum on it (gliding) where the car's axles are,
--- and the drums that car drives turning.
---@param b table
---@param look table  a run's, or a seat (DynoBay.seatFor): { drums = { y }, carriage = y or nil, turns = { bool } }
function DynoBay.arrange(b, look)
    local carriage = tonumber(look.carriage)
    for i = 1, #b.drums do
        local y = type(look.drums) == 'table' and tonumber(look.drums[i]) or b.drumY[i]
        if not (carriage and i == 2) then drumAt(b, i, y) end
    end
    if carriage then slide(b, carriage) end
    if type(look.turns) == 'table' then
        b.turns = {}
        for i = 1, #b.drums do b.turns[i] = look.turns[i] == true end
    end
end

--- Does a bed carry a car? Off for a run: a hung car's wheels drop on their springs, and a tyre that drops onto the
--- bed stops turning and twists the car. On again before the car has its weight back. Its ramps carry a car always.
---@param b table
---@param on boolean
function DynoBay.grip(b, on)
    if b.gone then return end
    for _, d in ipairs(b.drums) do
        if DoesEntityExist(d) then SetEntityCollision(d, on, on) end
    end
    if b.bed and DoesEntityExist(b.bed) then SetEntityCollision(b.bed, on, on) end
    if b.carriage and DoesEntityExist(b.carriage) then SetEntityCollision(b.carriage, on, on) end
end

--- A bed's drums turned for one frame under a tyre running at `speed` m/s, and the brake's rotors with theirs, no
--- faster than DynoBed.BRAKE.most a frame (a smooth drum shows no speed; a vaned rotor past it turns backwards).
--- Their own angles are kept here: a drum's rotation read back from the game is folded past a quarter turn.
---@param b table
---@param speed number  the tyre's, at its tread
---@param dt number     seconds
function DynoBay.turn(b, speed, dt)
    -- a tyre driving forward runs its drum's top backward: pitch rising
    local turn = math.deg(speed / DynoBed.DRUM.radius * dt)
    b.angle = (b.angle + turn + 180.0) % 360.0 - 180.0
    local most = DynoBed.BRAKE.most
    b.brakeAngle = (b.brakeAngle + math.max(-most, math.min(most, turn)) + 180.0) % 360.0 - 180.0
    for i, d in ipairs(b.drums) do
        if b.turns[i] then
            if DoesEntityExist(d) then SetEntityRotation(d, b.angle, 0.0, b.heading, 2, true) end
            local r = b.brakes[i]
            if r and DoesEntityExist(r) then SetEntityRotation(r, b.brakeAngle, 0.0, b.heading, 2, true) end
        end
    end
end

-- ============================================
-- Where a car sits on a bed
-- ============================================

--- A vehicle as the bed takes it: its wheels, its axles' places and width as DynoBed.seat wants them, and which of
--- its axles are driven.
---@return table|nil wheels, table car, boolean front, boolean rear
local function measure(veh)
    local wheels = DynoWheels.of(veh)
    local car = { axles = wheels and 2 or 0, frontY = 0.0, rearY = 0.0, halfWidth = 0.0, driven = false }
    local front, rear = false, false
    for _, w in ipairs(wheels or {}) do
        if w.front then car.frontY = w.y else car.rearY = w.y end
        if w.driven then
            if w.front then front = true else rear = true end
            car.halfWidth = math.max(car.halfWidth, math.abs(w.x) + w.width / 2)
        end
    end
    car.driven = front or rear
    return wheels, car, front, rear
end

--- Where a vehicle sits on a bed, or false and why it cannot go on it. Nothing is moved: DynoBay.arrange sets the bed
--- for it, once the run is sure.
---   { x, y, heading   the vehicle's own origin and heading in the world
---     along           its origin's place along the bed, in the bed's space
---     nose            how far along the bed its front reaches
---     top             the height of the drum tops in the world: where its tyres' bottoms go
---     wheels          its wheels (DynoWheels.of's), wheelbase
---     drums, carriage, turns   where the bed's drums and carriage go for it, and which drums it drives (DynoBay.arrange)
---     bay             the bed }
---@param veh number
---@param b table  the bed (DynoBay.at's)
---@return table|false seat, string|nil why
function DynoBay.seatFor(veh, b)
    if not b or b.gone then return false, 'There is no dyno here' end
    local wheels, car, front, rear = measure(veh)
    local seat, why = DynoBed.seat(car)
    if not seat then return false, why end
    local x, y = world(b.at, b.heading, 0.0, seat.y, 0.0)
    local _, most = GetModelDimensions(GetEntityModel(veh))
    return {
        x = x, y = y, along = seat.y, nose = seat.y + most.y, heading = b.heading, top = b.at.z + DynoBed.TOP,
        wheels = wheels, wheelbase = car.frontY - car.rearY, drums = seat.drums, carriage = seat.carriage,
        -- only a driven axle's drum turns: the first is the rear's, the second (on the carriage) the front's
        turns = { rear, front },
        bay = b,
    }
end

--- How far off its seat a car may be as it was driven on, for a run (moved onto its seat as it starts) or to be tied
--- down (slid onto it): metres across and along the bed, and degrees off its heading. A sideways car is turned away,
--- never swung round onto the rollers.
DynoBay.LINE_UP = { across = 0.35, along = 1.0, deg = 10.0 }

--- Why a car is too far off its seat on its bed, or nil: facing the wrong way, turned, to one side, short of it or past
--- it, by more than `off` allows (DynoBay.LINE_UP's shape). Read from where the car is: a seat only says where it
--- should be.
---@param seat table  DynoBay.seatFor's
---@param off table   { across, along, deg }
---@return string|nil why, number along  its origin's place along the bed, in the bed's space
function DynoBay.offSeat(veh, seat, off)
    local b = seat.bay
    local x, along = DynoBed.toBed(b.at, b.heading, GetEntityCoords(veh))
    local turn = (seat.heading - GetEntityHeading(veh) + 180.0) % 360.0 - 180.0
    if math.abs(turn) > 90.0 then return 'Drive onto the dyno nose first', along end
    if math.abs(turn) > off.deg then return 'Line the car up straight with the rollers', along end
    if math.abs(x) > off.across then return 'Move the car to the middle of the rollers', along end
    if along < seat.along - off.along then return 'Drive the car further onto the rollers', along end
    if along > seat.along + off.along then return 'The car is too far forward on the rollers', along end
    return nil, along
end

-- A car's straps (made by the server through whip_rope: server/dyno.lua). Each runs from the car's body just past a
-- wheel to the eye on that side nearest a little further on, an eye past the tyre so the strap never crosses it: out
-- toward the car's own end first, and back toward its middle where the bed has no eye that way (the front axle, over
-- the carriage).
local STRAP_CLEAR = 0.2       -- metres past the tyre's edge the strap meets the car
local STRAP_REACH = 0.3       -- metres further on the eye is looked for
local STRAP_MIN_X = 0.2       -- a wheel nearer the middle than this (a motorbike's) is not strapped
local WAYS = { front = { 1, -1 }, rear = { -1, 1 } }

--- A seated car's straps: up to one a wheel, each { eye = its index in DynoBed.STRAP.eyes, x, y, z = the car's end
--- in the car's own space }.
---@param seat table  DynoBay.seatFor's
---@return table[] straps
function DynoBay.straps(seat)
    local eyes = DynoBed.STRAP.eyes
    local out = {}
    if not seat.along then return out end
    local used = {}
    for _, w in ipairs(seat.wheels) do
        if math.abs(w.x) >= STRAP_MIN_X then
            local wy = seat.along + w.y       -- the wheel's middle along the bed
            local edge = w.radius + STRAP_CLEAR
            for _, way in ipairs(w.front and WAYS.front or WAYS.rear) do
                local want = wy + way * (edge + STRAP_REACH)
                local best, nearest = nil, math.huge
                for i, e in ipairs(eyes) do
                    if not used[i] and (e.x < 0) == (w.x < 0) and way * (e.y - wy) > w.radius then
                        local d = math.abs(e.y - want)
                        if d < nearest then best, nearest = i, d end
                    end
                end
                if best then
                    used[best] = true
                    out[#out + 1] = { eye = best, x = w.x, y = w.y + way * edge, z = w.z }
                    break
                end
            end
        end
    end
    return out
end

--- How high the tyres' bottoms are in the world, the lower one of each axle: the front's and the rear's.
---@param veh number
---@param wheels table[]  a seat's
---@return number front, number rear
function DynoBay.bottoms(veh, wheels)
    local front, rear = math.huge, math.huge
    for _, w in ipairs(wheels) do
        local z = GetWorldPositionOfEntityBone(veh, w.bone).z - w.radius
        if w.front then front = math.min(front, z) else rear = math.min(rear, z) end
    end
    return front, rear
end

-- ============================================
-- The car on each bed
-- ============================================

--- Is a point inside a bed's outline, its ramps included?
local function onBedOrRamps(b, p)
    return DynoBed.inOutline(b.at, b.heading, p, OUTLINE.rear) ~= nil
end

--- The bed a vehicle is on, its ramps included, or nil.
---@param veh number
---@return table|nil bed
function DynoBay.at(veh)
    local p = GetEntityCoords(veh)
    for _, b in ipairs(bays) do
        if onBedOrRamps(b, p) then return b end
    end
    return nil
end

--- Is a vehicle other than `veh` on a bed or its ramps? It looks at every vehicle: asked as a run starts.
---@param b table
---@param veh number
---@return boolean
function DynoBay.blocked(b, veh)
    for _, other in ipairs(GetGamePool('CVehicle')) do
        if other ~= veh and onBedOrRamps(b, GetEntityCoords(other)) then return true end
    end
    return false
end

local WATCH_MS = 250          -- how often the beds look for a car on them
local REACH2 = 6.0 * 6.0      -- squared: a vehicle further than this from a bed's middle is on neither it nor its ramps
local watching = false
local carriageOf = {}         -- [veh] = { model, y = where the carriage goes for it, or false }: worked out once a car

--- Where the carriage goes for a car (DynoBed.seat's), or nil: measured once for each car and model.
local function carriageFor(veh)
    local model = GetEntityModel(veh)
    local c = carriageOf[veh]
    if not c or c.model ~= model then
        local _, car = measure(veh)
        local seat = DynoBed.seat(car)
        c = { model = model, y = seat and seat.carriage or false }
        carriageOf[veh] = c
    end
    return c.y or nil
end

--- The vehicle on each bed found, the nearest its middle where there are two: on its deck (b.car), and on its deck or
--- its ramps (b.near). One look at every vehicle for all the beds, and only one near a bed is looked at closer.
local function lookAround()
    local deck, near = {}, {}     -- [bed] = how far its vehicle is from its middle, squared
    for _, b in ipairs(bays) do b.car, b.near, deck[b], near[b] = nil, nil, math.huge, math.huge end
    for _, veh in ipairs(GetGamePool('CVehicle')) do
        local p = GetEntityCoords(veh)
        for _, b in ipairs(bays) do
            local dx, dy = p.x - b.at.x, p.y - b.at.y
            if dx * dx + dy * dy <= REACH2 then
                local x, y = DynoBed.inOutline(b.at, b.heading, p, OUTLINE.rear)
                if x and y then
                    local d = x * x + y * y
                    if d < near[b] then b.near, near[b] = veh, d end
                    if y >= OUTLINE.deckRear and d < deck[b] then b.car, deck[b] = veh, d end
                end
            end
        end
    end
end

--- Every WATCH_MS while a bed stands: the car on each found (lookAround), and each bed's carriage sent to where the
--- front axle of a car on the bed or its ramps will be, so it is in place before the front tyres reach the well it
--- slides in, and back to rest when the bed is empty, so every game shows it in the same place. Not while a run is on
--- the bed: the run has set it.
local function watch()
    if watching then return end
    watching = true
    CreateThread(function()
        while #bays > 0 do
            lookAround()
            local seen = {}
            for _, b in ipairs(bays) do
                if not DynoRig.busy(b.key) then
                    if b.near then seen[b.near] = true end
                    slide(b, b.near and carriageFor(b.near) or DynoBed.CARRIAGE_REST)
                end
            end
            for veh in pairs(carriageOf) do
                if not seen[veh] then carriageOf[veh] = nil end
            end
            Wait(WATCH_MS)
        end
        watching = false
    end)
end

--- The vehicle on a bed (not its ramps), or nil: what its screen's red button runs. As the watch last saw it, so a
--- prompt can ask each time it is drawn.
---@param b table
---@return number|nil veh
function DynoBay.carOn(b)
    return b.car and DoesEntityExist(b.car) and b.car or nil
end

-- ============================================
-- Standing a bed, and taking it away
-- ============================================

--- The bed put up at `b`, with its drums, its carriage and its fan at rest.
---@async
---@return boolean ok
local function dress(b)
    b.bed = make(b, DynoBed.MODEL, 0.0, 0.0, 0.0)
    if not b.bed then return false end
    for i, y in ipairs(DynoBed.REST_DRUMS) do
        b.drums[i] = make(b, DynoBed.DRUM.model, 0.0, y, DynoBed.DRUM.axisZ)
        b.drumY[i] = y
        -- its brake rotors, on the drum's own origin (by the drum's number, so drumAt moves them with it)
        b.brakes[i] = part(b, DynoBed.BRAKE.model, 0.0, y, DynoBed.DRUM.axisZ)
    end
    b.carriage = make(b, DynoBed.CARRIAGE, 0.0, DynoBed.CARRIAGE_REST, 0.0)
    b.carriageY = DynoBed.CARRIAGE_REST
    local s = DynoBed.SCREW.at
    b.screw = part(b, DynoBed.SCREW.model, s.x, s.y, s.z)
    -- the pop-up fan on its hinge, and its rotors (put in place by DynoParts.rest)
    local fan = DynoBed.FAN
    b.fan = part(b, fan.model, fan.hinge.x, fan.hinge.y, fan.hinge.z)
    for i in ipairs(fan.rotors) do     -- by its place in FAN.rotors: one that did not load leaves a gap, not a shift
        b.fanRotors[i] = part(b, fan.rotor, fan.hinge.x, fan.hinge.y, fan.hinge.z)
    end
    return true
end

--- Is every prop a bed was made with still there? Something else may have deleted one.
---@param b table
---@return boolean
local function whole(b)
    for _, obj in ipairs(b.props) do
        if not DoesEntityExist(obj) then return false end
    end
    return true
end

--- Takes a bed away, with everything that stands with it. Never waits; safe on one already gone.
---@param b table
function DynoBay.remove(b)
    if b.gone then return end
    b.gone = true
    for i, other in ipairs(bays) do
        if other == b then
            table.remove(bays, i)
            break
        end
    end
    if b.screen then DynoScreen.take(b.screen) end
    for _, obj in ipairs(b.props) do drop(obj) end
    b.props = {}
    unfit(b)
end

--- Swaps the face on a bed's screen for `model`, or takes it off (nil). client/dyno_screen.lua chooses which.
---@async
---@param b table
---@param model string|nil
---@return boolean made  false: none, the model is not on this server, or the bed went meanwhile
function DynoBay.face(b, model)
    if b.face then
        drop(b.face)
        for i, obj in ipairs(b.props) do
            if obj == b.face then table.remove(b.props, i) break end
        end
        b.face = nil
    end
    if not model or b.gone then return false end
    local obj = part(b, model, 0.0, 0.0, 0.0, b.standAt, b.standHeading)
    if obj and b.gone then drop(obj) return false end
    b.face = obj
    return obj ~= nil
end

--- Stands a bed. Waits for its models: call it from a thread.
---@async
---@param at vector3      its origin: on the floor, at its middle
---@param heading number  the way a car on it faces
---@param where string|nil  which of the shop's places it stands at: its runs are every game's. nil: this game's alone
---@param stand table|nil  its screen stand on its own: { at = its origin on the floor, heading }. nil: where it
---                        belongs, ahead of the bed (DynoBed.STAND_AT), facing as the bed does
---@return table|false bed, string|nil why
function DynoBay.stand(at, heading, where, stand)
    local b = { at = at, heading = heading + 0.0, place = where, key = where or 'test', props = {},
                drums = {}, drumY = {}, turns = {}, angle = 0.0, brakes = {}, brakeAngle = 0.0, fanRotors = {},
                needles = {}, lamps = {}, lcds = {} }
    if stand then
        b.standAt, b.standHeading = stand.at, stand.heading + 0.0
    else
        b.standAt, b.standHeading = vector3(world(at, heading, STAND_AT[1], STAND_AT[2], 0.0)), b.heading
    end
    if not dress(b) then return false, 'The dyno\'s models are not on this server' end
    b.ramps = make(b, DynoBed.RAMPS, 0.0, 0.0, 0.0)
    -- the stand and all on it, in the stand's own space (its origin, its heading)
    local sa, sh = b.standAt, b.standHeading
    b.screen = makeIn(b, sa, sh, DynoBed.SCREEN.model, 0.0, 0.0, 0.0)
    if b.screen then
        -- the stand's gauge needles (their pivots in the stand's space), its stack light's lit shells and its readout
        for _, g in ipairs(DynoBed.NEEDLE.gauges) do
            b.needles[g.key] = part(b, DynoBed.NEEDLE.model, g.at.x, g.at.y, g.at.z, sa, sh)
        end
        for state, model in pairs(DynoBed.LAMP) do b.lamps[state] = part(b, model, 0.0, 0.0, 0.0, sa, sh) end
        for state, model in pairs(DynoBed.LCD) do b.lcds[state] = part(b, model, 0.0, 0.0, 0.0, sa, sh) end
        -- its face, which its picture is drawn on, is the screens' to hand out (DynoBay.face)
        DynoScreen.put(b.screen, b.key, function(model) return DynoBay.face(b, model) end)
    end
    DynoParts.rest(b)
    bays[#bays + 1] = b
    watch()
    return b
end

--- The bed standing for a dyno's key (its place, or 'test'), or nil.
---@param key string
---@return table|nil
function DynoBay.byKey(key)
    for i = #bays, 1, -1 do
        if bays[i].key == key then return bays[i] end
    end
    return nil
end

--- The bed a screen stand stands at, or nil.
---@param screen number  the stand's prop
---@return table|nil bed
function DynoBay.ofScreen(screen)
    for _, b in ipairs(bays) do
        if b.screen == screen then return b end
    end
    return nil
end

-- ============================================
-- The dyno's own places (Config.Dyno)
-- ============================================
-- A bed of each kind, each at its own place, stood on this game once this player comes within STAND_RANGE of them and
-- taken away once they are past LEAVE_RANGE, looked at once a LOOK_MS as whip_core's own props are. One that loses a
-- prop meanwhile is stood again (mend). What shows on the beds, and what holds a car on one, hears of it here
-- (DynoBay.onStood, DynoBay.onGone).

local STAND_RANGE = 60.0
local LEAVE_RANGE = 70.0  -- a little past STAND_RANGE, so a player at the edge does not stand the beds and take them away by turns
local LOOK_MS = 1000      -- how often this player's distance from the places is looked at
local MEND_MS = 2000      -- how often the beds are checked for a missing prop
local PLACES = DynoBed.PLACES    -- each one's key, and the Config.Dyno setting with its place and facing
local middle = nil       -- the middle of the places, while there are any
local lookingRound = false   -- the look (lookRound, below) is running
local placesAre = nil    -- the places as last stood (placesNow), so saving them unchanged leaves them be
local here = false       -- this player is at the places: their beds are up, or going up
local placed = {}        -- the places' beds standing
local arriving = 0       -- bumped by every arrival and departure, so an arrival still waiting is called off
local stoodFns, goneFns = {}, {}

--- `fn(key)` runs once the places' beds have been stood: all of them (nil), or the one at `key` again. Registered as a
--- file loads; never waits.
---@param fn fun(key: string|nil)
function DynoBay.onStood(fn) stoodFns[#stoodFns + 1] = fn end

--- `fn()` runs as this player leaves the places, before their beds go. Registered as a file loads; never waits.
---@param fn fun()
function DynoBay.onGone(fn) goneFns[#goneFns + 1] = fn end

local function tell(fns, key)
    for _, fn in ipairs(fns) do fn(key) end
end

--- This player has gone from the places, or the places have: their beds go. Never waits (nor does any onGone).
local function leave()
    arriving = arriving + 1
    here = false
    if #placed == 0 then return end
    tell(goneFns)
    for _, b in ipairs(placed) do DynoBay.remove(b) end
    placed = {}
end

--- One place's bed stood, for this arrival. Waits for its models.
---@async
---@return table|nil bed
local function standAt(p, at, heading, turn, stand)
    local b, why = DynoBay.stand(at, heading, p.key, stand)
    if turn ~= arriving then
        if b then DynoBay.remove(b) end
        return nil
    end
    if not b then
        print(('[whip_autos] the %s dyno could not be stood: %s'):format(p.key, tostring(why)))
        return nil
    end
    return b
end

--- While this player is at the places: a bed missing a prop (something else deleted it) is stood again, unless this
--- game runs, or is starting, a run on it.
---@async
local function mend(turn)
    while turn == arriving do
        Wait(MEND_MS)
        for i = #placed, 1, -1 do
            if turn ~= arriving then return end
            local b = placed[i]
            if not DynoRig.on(b.key) and not whole(b) then
                print(('[whip_autos] the %s dyno lost a part: it is stood again'):format(tostring(b.place)))
                DynoBay.remove(b)
                local again = standAt(DynoBed.PLACE[b.place], b.at, b.heading, turn,
                                      { at = b.standAt, heading = b.standHeading })
                if turn ~= arriving then return end
                if again then placed[i] = again else table.remove(placed, i) end
                tell(stoodFns, b.key)
            end
        end
    end
end

--- The floor under a place, asked from just above it, once the ground there is loaded; the place as it is when none
--- is found (or this arrival was called off meanwhile).
---@async
---@return vector3
local function floorUnder(at, turn)
    local deadline = GetGameTimer() + 10000
    while turn == arriving and GetGameTimer() < deadline do
        local found, z = GetGroundZFor_3dCoord(at.x, at.y, at.z + 0.5, false)
        if AutosYes(found) then return vector3(at.x, at.y, z) end
        Wait(250)
    end
    return at
end

--- This player has come to the places: each one's bed is stood on the floor there, and its stand on the floor where
--- it has a place of its own.
local function arrive()
    if here then return end
    here = true
    arriving = arriving + 1
    local turn = arriving
    CreateThread(function()
        for _, p in ipairs(PLACES) do
            local at, heading = DynoBed.placeOf(p)
            if at then
                local floor = floorUnder(at, turn)
                local standAtOwn, standHeading, own = DynoBed.standOf(p)
                local stand = nil
                if own and standAtOwn then stand = { at = floorUnder(standAtOwn, turn), heading = standHeading } end
                if turn ~= arriving then return end
                local b = standAt(p, floor, heading, turn, stand)
                if turn ~= arriving then return end
                if b then placed[#placed + 1] = b end
            end
        end
        tell(stoodFns)
        mend(turn)
    end)
end

--- The places as Config.Dyno has them now, as one string: each one's place and facing.
local function placesNow()
    local parts = {}
    for _, p in ipairs(PLACES) do
        local at, heading = DynoBed.placeOf(p)
        local sa, sh = DynoBed.standOf(p)
        parts[#parts + 1] = at and ('%.3f,%.3f,%.3f,%.2f'):format(at.x, at.y, at.z, heading) or '-'
        parts[#parts + 1] = sa and ('%.3f,%.3f,%.3f,%.2f'):format(sa.x, sa.y, sa.z, sh) or '-'
    end
    return table.concat(parts, ';')
end

--- This player's distance from the places' middle: within STAND_RANGE their beds are stood, past LEAVE_RANGE they go.
--- Never waits: arrive stands the beds on a thread of its own, and leave takes them away there and then.
local function look()
    if not middle or not Whip.isReady() then return end
    local d = #(GetEntityCoords(PlayerPedId()) - middle)
    if not here and d <= STAND_RANGE then
        arrive()
    elseif here and d > LEAVE_RANGE then
        leave()
    end
end

--- The look, once a LOOK_MS while there are places. One thread at most: it ends once there are none.
local function lookRound()
    if lookingRound then return end
    lookingRound = true
    CreateThread(function()
        local said = false
        while middle do
            local ok, err = pcall(look)
            if not ok and not said then
                said = true
                print(('[whip_autos] looking for the dynos nearby failed: %s'):format(tostring(err)))
            end
            Wait(LOOK_MS)
        end
        lookingRound = false
    end)
end

--- The places as Config has them now: their beds stood again if this player is at them.
local function setPlaces()
    placesAre = placesNow()
    leave()
    middle = nil
    local d = Config.Dyno
    if type(d) ~= 'table' then return end
    -- the middle of the places: the beds stand while this player is near it
    local sum, n = vector3(0.0, 0.0, 0.0), 0
    for _, p in ipairs(PLACES) do
        local at = DynoBed.placeOf(p)
        if at then sum, n = sum + at, n + 1 end
    end
    if n == 0 then return end
    middle = sum / n
    look()      -- here already: stood now, not a look from now
    lookRound()
end

Whip.register(setPlaces)
-- Only a change to the places, or to whether they stand, stands them again: standing the beds again would stop a run
-- on them.
Whip.onConfigChanged('Dyno', function()
    if Whip.isReady() and placesNow() ~= placesAre then setPlaces() end
end)

-- This resource stopping: every bed goes with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    for i = #bays, 1, -1 do DynoBay.remove(bays[i]) end
end)
