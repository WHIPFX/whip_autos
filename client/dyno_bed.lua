-- ============================================
-- whip_autos — the dyno's beds in the world (client)
-- ============================================
-- Stands dyno beds (shared/dyno_bed.lua has their measurements) with their moving parts, and says where a car sits
-- on one:
--   * the bed, its ramps, and the screen on its stand in front of it, with the screen's face its picture is drawn on
--   * a drum at each axis: its own prop, turned by the rig during a run (client/dyno.lua). The bed carries a car
--     until the rig switches its collision off (DynoBay.grip): a driven tyre only turns freely with nothing under it.
--   * the carriage, slid under the car's front axle, and its lead screw
--   * the stand's gauges, stack light and readout, the pop-up fan, and a run's strap hooks, moved by
--     client/dyno_parts.lua
-- Made on this player's game only: none of it is networked. The dyno's own places (Config.Dyno, at the foot of this
-- file) stand a bed each while this player is near them; /whiplashdyno bed (client/dyno_test.lua) stands one
-- anywhere. Every bed takes any car: its carriage goes under the front axle, and only a driven axle's drum turns.

DynoBay = {}

local REACH = 5.0              -- metres from a bed's middle a car still counts as at it
local LOAD_MS = 5000
local STAND_AT = { 0.0, 3.45 } -- where a bed's screen stands, in the bed's space: ahead of the nose, facing the car
local TYRE_WIDTH = 0.24          -- metres, for a wheel the game cannot size
--- A vehicle's wheel bones, in the game's own wheel order: a car's, and a motorbike's.
local WHEEL_BONES = { [4] = { 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr' }, [2] = { 'wheel_lf', 'wheel_lr' } }

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

--- Every bed standing. A bed: { at = its origin on the floor, heading, place = which of the shop's places it stands
--- at (nil for /whiplashdyno bed's), key = its place or 'test', bed, ramps, screen, face = the screen's face its
--- picture is drawn on, carriage, drums = { prop }, drumY = { each drum's place along the bed }, turns = { which drums
--- turn in a run }, angle = how far they have turned, degrees, inUse = a run is on it (the rig's), gone = it has been
--- taken away; and its moving parts: brakes (each drum's brake rotors, by the drum's number),
--- brakeAngle, needles, lamps, lcds (by name), fan, fanRotors, screw, strapParts }.
local bays = {}

--- The bed and its ramps in the bed's own space, with a little to spare: another vehicle in here is in the way.
--- deckRear: where the ramps meet the bed; a car whose origin is ahead of it is on the bed.
local OUTLINE = DynoBed.OUTLINE

--- A point of a bed's space, in the world: three numbers.
local world = DynoBed.worldXYZ

-- Inside a building, a prop a script makes draws only once it is filed in a room. A prop made in one waits here
-- until this player is in the building and within FILE_RANGE of it, and is filed in their room then.
local FILE_RANGE = 12.0
local FILE_MS = 500
local unfiled = {}       -- the props still waiting
local filing = false     -- the thread below is running

local function fileProps()
    local ped = PlayerPedId()
    local interior = GetInteriorFromEntity(ped)
    local left = {}
    if interior ~= 0 then
        local room, at = GetRoomKeyFromEntity(ped), GetEntityCoords(ped)
        for _, obj in ipairs(unfiled) do
            if DoesEntityExist(obj) then
                if #(GetEntityCoords(obj) - at) <= FILE_RANGE then ForceRoomForEntity(obj, interior, room) else left[#left + 1] = obj end
            end
        end
    else
        for _, obj in ipairs(unfiled) do
            if DoesEntityExist(obj) then left[#left + 1] = obj end
        end
    end
    unfiled = left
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

--- One prop of a bed, made at a point of the bed's space. Held still: the props are not dynamic. nil: this game does
--- not have the model.
---@async
local function make(model, at, heading, x, y, z)
    local hash = Whip.core:LoadModel(model, LOAD_MS)     -- a local first: a model that did not load answers no value
    if type(hash) ~= 'number' then return nil end
    local wx, wy, wz = world(at, heading, x, y, z)
    local obj = CreateObjectNoOffset(hash, wx, wy, wz, false, false, false)
    SetModelAsNoLongerNeeded(hash)
    if not obj or obj == 0 then return nil end
    SetEntityRotation(obj, 0.0, 0.0, heading, 2, true)
    FreezeEntityPosition(obj, true)
    fileLater(obj, wx, wy, wz)
    return obj
end

--- A moving part (client/dyno_parts.lua turns it): made like any prop, and nothing collides with it.
---@async
local function part(model, at, heading, x, y, z)
    local obj = make(model, at, heading, x, y, z)
    if obj then SetEntityCollision(obj, false, false) end
    return obj
end

local function drop(obj)
    if obj and DoesEntityExist(obj) then DeleteEntity(obj) end
end

--- A bed's own parts taken away: the bed, its carriage and screw, its drums, its fan and the fan's rotors. Its ramps
--- and its screen stay.
local function clearBed(b)
    drop(b.bed)
    drop(b.carriage)
    for _, d in ipairs(b.drums) do drop(d) end
    for _, r in pairs(b.brakes or {}) do drop(r) end
    for _, r in pairs(b.fanRotors or {}) do drop(r) end
    drop(b.fan)
    drop(b.screw)
    b.bed, b.carriage, b.drums, b.drumY, b.fan, b.fanRotors, b.screw = nil, nil, {}, {}, nil, {}, nil
    b.brakes = {}
end

--- The strap hooks of a car tied down (client/dyno_parts.lua works out where): made for its strap line, each at a
--- point of the world and turned by a quaternion, local and still, nothing colliding with them. Waits for their
--- models: from a thread. Any the bed had already go first.
---@async
---@param b table
---@param list table[]  { model, at = vector3, q = { x, y, z, w } }
function DynoBay.fit(b, list)
    DynoBay.unfit(b)
    local made = {}
    b.strapParts = made
    for _, p in ipairs(list) do
        local hash = Whip.core:LoadModel(p.model, LOAD_MS)     -- a local first: a model that did not load answers no value
        if b.gone or b.strapParts ~= made then return end      -- the bed went, or the run ended, meanwhile
        if type(hash) == 'number' then
            local obj = CreateObjectNoOffset(hash, p.at.x, p.at.y, p.at.z, false, false, false)
            SetModelAsNoLongerNeeded(hash)
            if obj and obj ~= 0 then
                SetEntityQuaternion(obj, p.q.x, p.q.y, p.q.z, p.q.w)
                FreezeEntityPosition(obj, true)
                SetEntityCollision(obj, false, false)
                fileLater(obj, p.at.x, p.at.y, p.at.z)
                made[#made + 1] = obj
            end
        end
    end
end

--- A bed's strap hooks taken away.
---@param b table
function DynoBay.unfit(b)
    for _, obj in ipairs(b.strapParts or {}) do drop(obj) end
    b.strapParts = nil
end

-- The AWD bed's carriage, and the front drum it carries, slide along the bed to where a car's front axle is
-- (DynoBay.slide): GLIDE metres a second, so it is seen to travel, from as soon as a car is on the bed or its ramps.
local GLIDE = 0.4
local gliding = false

--- A drum put at its place along the bed, and the brake's rotors with it if it has them.
local function drumAt(b, i, y)
    local x, wy, z = world(b.at, b.heading, 0.0, y, DynoBed.DRUM.axisZ)
    for _, obj in ipairs({ b.drums[i] or false, b.brakes and b.brakes[i] or false }) do
        if obj and DoesEntityExist(obj) then SetEntityCoordsNoOffset(obj, x, wy, z, false, false, false) end
    end
    b.drumY[i] = y
end

--- The AWD bed's carriage, and its drum (the second), put at `y` along the bed.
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

--- The AWD bed's carriage sent to `y` along the bed, gliding there.
---@param b table
---@param y number
function DynoBay.slide(b, y)
    if not b.carriage or b.gone then return end
    if b.carriageY == y then
        b.carriageTo = nil
        return
    end
    b.carriageTo = y
    glide()
end

--- The drums and the carriage put where `drums` (each one's place along the bed) and `carriage` say: the drums at
--- once, the carriage (and the drum on it) gliding.
local function place(b, drums, carriage)
    for i, y in ipairs(drums) do
        if not (carriage and i == 2) then drumAt(b, i, y) end
    end
    if carriage then DynoBay.slide(b, carriage) end
end

--- The bed put up at `b`, with its drums, its carriage and its fan at rest.
---@async
---@return boolean ok
local function dress(b)
    clearBed(b)
    b.bed = make(DynoBed.MODEL, b.at, b.heading, 0.0, 0.0, 0.0)
    if not b.bed then return false end
    for i, y in ipairs(DynoBed.REST_DRUMS) do
        b.drums[i] = make(DynoBed.DRUM.model, b.at, b.heading, 0.0, y, DynoBed.DRUM.axisZ)
        b.drumY[i] = y
        -- its brake rotors, on the drum's own origin (by the drum's number, so drumAt moves them with it)
        b.brakes[i] = part(DynoBed.BRAKE.model, b.at, b.heading, 0.0, y, DynoBed.DRUM.axisZ)
    end
    b.carriage = make(DynoBed.CARRIAGE, b.at, b.heading, 0.0, DynoBed.CARRIAGE_REST, 0.0)
    b.carriageY, b.carriageTo = DynoBed.CARRIAGE_REST, nil
    local s = DynoBed.SCREW.at
    b.screw = part(DynoBed.SCREW.model, b.at, b.heading, s.x, s.y, s.z)
    -- the pop-up fan on its hinge, and its rotors (put in place by DynoParts.rest)
    local fan = DynoBed.FAN
    b.fan = part(fan.model, b.at, b.heading, fan.hinge.x, fan.hinge.y, fan.hinge.z)
    for i in ipairs(fan.rotors) do     -- by its place in FAN.rotors: one that did not load leaves a gap, not a shift
        b.fanRotors[i] = part(fan.rotor, b.at, b.heading, fan.hinge.x, fan.hinge.y, fan.hinge.z)
    end
    return true
end

--- The bed a vehicle is at: the nearest within REACH, or nil.
---@param veh number
---@return table|nil bed
function DynoBay.at(veh)
    local p = GetEntityCoords(veh)
    local best, nearest = nil, REACH
    for _, b in ipairs(bays) do
        local d = #(p - b.at)
        if d <= nearest then best, nearest = b, d end
    end
    return best
end

--- Where a point is in a bed's space when it is inside the outline from `rear` to `front` along it (and the outline's
--- width and height): x and y, or nil.
local function inOutline(b, p, rear, front)
    local x, y, z = DynoBed.toBed(b.at, b.heading, p)
    if math.abs(x) <= OUTLINE.halfWidth and y >= rear and y <= front and math.abs(z) <= OUTLINE.height then return x, y end
    return nil
end

--- The vehicle nearest a bed's middle whose origin is inside its outline from `rear` to `front`, other than `except`;
--- or nil. It looks at every vehicle: asked as a run starts or a button is pressed.
local function vehicleOn(b, rear, front, except)
    local best, nearest = nil, math.huge
    for _, other in ipairs(GetGamePool('CVehicle')) do
        if other ~= except then
            local x, y = inOutline(b, GetEntityCoords(other), rear, front)
            if x then
                local d = x * x + y * y
                if d < nearest then best, nearest = other, d end
            end
        end
    end
    return best
end

--- Is a vehicle other than `veh` on a bed or its ramps?
---@param b table
---@param veh number
---@return boolean
function DynoBay.blocked(b, veh)
    return vehicleOn(b, OUTLINE.rear, OUTLINE.front, veh) ~= nil
end

--- The vehicle on a bed (not its ramps), or nil: what its screen's red button runs.
---@param b table
---@return number|nil veh
function DynoBay.carOn(b)
    return vehicleOn(b, OUTLINE.deckRear, OUTLINE.front, nil)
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

--- Is every prop a bed was made with still there? Something else may have deleted one.
---@param b table
---@return boolean
local function whole(b)
    if not (b.bed and DoesEntityExist(b.bed)) then return false end
    for _, d in ipairs(b.drums) do
        if not DoesEntityExist(d) then return false end
    end
    -- each on its own: a part that did not load is nil, and a list of them would stop at it
    if b.carriage and not DoesEntityExist(b.carriage) then return false end
    if b.ramps and not DoesEntityExist(b.ramps) then return false end
    if b.screen and not DoesEntityExist(b.screen) then return false end
    if b.face and not DoesEntityExist(b.face) then return false end
    if b.screw and not DoesEntityExist(b.screw) then return false end
    if b.fan and not DoesEntityExist(b.fan) then return false end
    for _, list in ipairs({ b.brakes, b.fanRotors, b.needles, b.lamps, b.lcds }) do
        for _, obj in pairs(list) do
            if not DoesEntityExist(obj) then return false end
        end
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
    clearBed(b)
    drop(b.ramps)
    if b.screen then DynoScreen.take(b.screen) end
    drop(b.screen)
    drop(b.face)
    DynoBay.unfit(b)
    for _, list in ipairs({ b.needles, b.lamps, b.lcds }) do
        for _, obj in pairs(list) do drop(obj) end
    end
    b.needles, b.lamps, b.lcds = {}, {}, {}
end

--- Stands a bed. Waits for its models: call it from a thread.
---@async
---@param at vector3      its origin: on the floor, at its middle
---@param heading number  the way a car on it faces
---@param where string|nil  which of the shop's places it stands at: its runs are every game's. nil: this game's alone
---@return table|false bed, string|nil why
function DynoBay.stand(at, heading, where)
    local b = { at = at, heading = heading + 0.0, place = where, key = where or 'test',
                drums = {}, drumY = {}, turns = {}, angle = 0.0, brakes = {}, brakeAngle = 0.0, fanRotors = {},
                needles = {}, lamps = {}, lcds = {} }
    if not dress(b) then
        clearBed(b)
        return false, 'The dyno\'s models are not on this server'
    end
    b.ramps = make(DynoBed.RAMPS, at, b.heading, 0.0, 0.0, 0.0)
    b.screen = make(DynoBed.SCREEN.model, at, b.heading, STAND_AT[1], STAND_AT[2], 0.0)
    -- the screen's face, which its picture is drawn on: one to a place, so each screen shows its own picture
    local face = DynoBed.faceOf(where)
    b.face = b.screen and part(face, at, b.heading, STAND_AT[1], STAND_AT[2], 0.0) or nil
    if b.screen then
        -- the stand's gauge needles (their pivots in the stand's space), its stack light's lit shells and its readout
        for _, g in ipairs(DynoBed.NEEDLE.gauges) do
            b.needles[g.key] = part(DynoBed.NEEDLE.model, at, b.heading, STAND_AT[1] + g.at.x, STAND_AT[2] + g.at.y, g.at.z)
        end
        for state, model in pairs(DynoBed.LAMP) do
            b.lamps[state] = part(model, at, b.heading, STAND_AT[1], STAND_AT[2], 0.0)
        end
        for state, model in pairs(DynoBed.LCD) do
            b.lcds[state] = part(model, at, b.heading, STAND_AT[1], STAND_AT[2], 0.0)
        end
        DynoScreen.put(b.screen, b.key, b.face and face or nil)
    end
    DynoParts.rest(b)
    bays[#bays + 1] = b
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

--- A bed set for a car another game seated on it: its drums and its carriage where that car's axles are, and the
--- drums that car drives turning.
---@param b table
---@param look table  a run's: { drums = { y }, carriage = y or nil, turns = { bool } }
function DynoBay.arrange(b, look)
    local drums = {}
    for i = 1, #b.drums do drums[i] = type(look.drums) == 'table' and tonumber(look.drums[i]) or b.drumY[i] end
    place(b, drums, tonumber(look.carriage))
    if type(look.turns) == 'table' then
        b.turns = {}
        for i = 1, #b.drums do b.turns[i] = look.turns[i] == true end
    end
end

--- A vehicle's wheels, as a bed needs them: each { index, bone, x, y, z, front, radius, width, driven }, x, y and z
--- (its middle) in the vehicle's own space. nil for a vehicle that is not two axles of wheels the game names.
---@param veh number
---@return table[]|nil wheels
function DynoBay.wheels(veh)
    local names = WHEEL_BONES[GetVehicleNumberOfWheels(veh)]
    if not names then return nil end
    local wide = type(GetVehicleWheelTireColliderWidth) == 'function'
    local out = {}
    for i, name in ipairs(names) do
        local bone = GetEntityBoneIndexByName(veh, name)
        if bone == -1 then return nil end
        local p = GetWorldPositionOfEntityBone(veh, bone)
        local o = GetOffsetFromEntityGivenWorldCoords(veh, p.x, p.y, p.z)
        local index = i - 1
        local width = wide and GetVehicleWheelTireColliderWidth(veh, index) or nil
        out[i] = {
            index = index, bone = bone, x = o.x, y = o.y, z = o.z, front = i <= #names / 2,
            driven = DynoWheels.isDriven(veh, index, #names), radius = DynoWheels.radius(veh, index),
            width = (type(width) == 'number' and width > 0.05 and width < 1.0) and width or TYRE_WIDTH,
        }
    end
    return out
end

--- A vehicle as the bed takes it: its wheels, its axles' places and width as DynoBed.seat wants them, and which of
--- its axles are driven.
---@return table|nil wheels, table car, boolean front, boolean rear
local function measure(veh)
    local wheels = DynoBay.wheels(veh)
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
---     wheels          its wheels (each { index, bone, front, radius, driven }), wheelbase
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

--- Does a bed carry a car? Off for a run: a hung car's wheels drop on their springs, and a tyre that drops onto the
--- bed stops turning and twists the car. On again before the car has its weight back. Its ramps carry a car always.
---@param b table
---@param on boolean
function DynoBay.grip(b, on)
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
    b.brakeAngle = ((b.brakeAngle or 0.0) + math.max(-most, math.min(most, turn)) + 180.0) % 360.0 - 180.0
    for i, d in ipairs(b.drums) do
        if b.turns[i] then
            if DoesEntityExist(d) then SetEntityRotation(d, b.angle, 0.0, b.heading, 2, true) end
            local r = b.brakes and b.brakes[i]
            if r and DoesEntityExist(r) then SetEntityRotation(r, b.brakeAngle, 0.0, b.heading, 2, true) end
        end
    end
end

-- ============================================
-- The dyno's own places (Config.Dyno)
-- ============================================
-- A bed of each kind, each at its own place, stood on this game while this player is within STAND_RANGE of them and
-- taken away when they go. One that loses a prop meanwhile is stood again (mend).

local STAND_RANGE = 60.0
local MEND_MS = 2000      -- how often the beds are checked for a missing prop
local WATCH_MS = 250      -- how often the AWD bed looks for a car coming on (watchCarriages)
local ZONE = 'whip_autos_dyno'
local PLACES = DynoBed.PLACES    -- each one's key (its bed's kind), and its place and facing in Config.Dyno
local zone = nil         -- the zone round the places, while there is one
local placesAre = nil    -- the places as last stood (placesNow), so a change to another Dyno setting leaves them be
local here = false       -- this player is at the places: their beds are up, or going up
local placed = {}        -- the places' beds standing
local arriving = 0       -- bumped by every arrival and departure, so an arrival still waiting is called off

--- This player has gone from the places, or the places have: their beds go.
local function leave()
    arriving = arriving + 1
    here = false
    if #placed == 0 then return end
    DynoRig.stopAll()
    DynoTie.letAllGo()
    DynoLive.letGoAll()       -- another game's car hung on this game has its weight back here
    for _, b in ipairs(placed) do DynoBay.remove(b) end
    placed = {}
end

--- One place's bed stood, for this arrival. Waits for its models.
---@async
---@return table|nil bed
local function standAt(p, at, heading, turn)
    local b, why = DynoBay.stand(at, heading, p.key)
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

--- While this player is at the places: a bed missing a prop (something else deleted it) is stood again, unless a
--- run is on it.
---@async
local function mend(turn)
    while turn == arriving do
        Wait(MEND_MS)
        for i = #placed, 1, -1 do
            if turn ~= arriving then return end
            local b = placed[i]
            if not b.inUse and not whole(b) then
                print(('[whip_autos] the %s dyno lost a part: it is stood again'):format(tostring(b.place)))
                DynoBay.remove(b)
                local again = standAt(DynoBed.PLACE[b.place], b.at, b.heading, turn)
                if turn ~= arriving then return end
                if again then placed[i] = again else table.remove(placed, i) end
                DynoLive.wake(b.key)      -- that bed's run alone: the others' beds and screens are as they were
                DynoTie.wake()
            end
        end
    end
end

local REACH2 = 6.0 * 6.0      -- squared: a vehicle further than this from a bed's middle is on neither it nor its ramps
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

--- While this player is at the places: each bed's carriage goes to where the front axle of a car on the bed or its
--- ramps will be, so it is in place before the front tyres reach the well it slides in, and back to rest when the
--- bed is empty, so every game shows it in the same place. Not while a run is on the bed: the run has set it. One look
--- at every vehicle a tick for all the beds, and only one near a bed is looked at closer.
---@async
local function watchCarriages(turn)
    while turn == arriving do
        Wait(WATCH_MS)
        local free = {}
        for _, b in ipairs(placed) do
            if b.carriage and not b.inUse and not DynoLive.busy(b.key) then free[#free + 1] = b end
        end
        if #free > 0 then
            local best, nearest, seen = {}, {}, {}
            for _, veh in ipairs(GetGamePool('CVehicle')) do
                local p = GetEntityCoords(veh)
                for _, b in ipairs(free) do
                    local dx, dy = p.x - b.at.x, p.y - b.at.y
                    if dx * dx + dy * dy <= REACH2 then
                        local x, y = inOutline(b, p, OUTLINE.rear, OUTLINE.front)
                        if x and x * x + y * y < (nearest[b] or math.huge) then best[b], nearest[b] = veh, x * x + y * y end
                    end
                end
            end
            for _, b in ipairs(free) do
                local veh, to = best[b], nil
                if veh then
                    seen[veh] = true
                    to = carriageFor(veh)
                end
                DynoBay.slide(b, to or DynoBed.CARRIAGE_REST)
            end
            for veh in pairs(carriageOf) do
                if not seen[veh] then carriageOf[veh] = nil end
            end
        end
    end
end

--- This player has come to the places: each one's bed is stood on the floor there.
local function arrive()
    if here then return end
    here = true
    local d = Config.Dyno
    arriving = arriving + 1
    local turn = arriving
    CreateThread(function()
        for _, p in ipairs(PLACES) do
            local at = d[p.coords]
            if type(at) == 'vector3' then
                -- the floor under the place, asked from just above it, once the ground there is loaded
                local ground = nil
                local deadline = GetGameTimer() + 10000
                while turn == arriving and GetGameTimer() < deadline do
                    local found, z = GetGroundZFor_3dCoord(at.x, at.y, at.z + 0.5, false)
                    if yes(found) then
                        ground = z
                        break
                    end
                    Wait(250)
                end
                if turn ~= arriving then return end
                local b = standAt(p, vector3(at.x, at.y, ground or at.z), tonumber(d[p.heading]) or 0.0, turn)
                if turn ~= arriving then return end
                if b then placed[#placed + 1] = b end
            end
        end
        DynoLive.wake()     -- every dyno's run, shown on the beds now standing
        DynoTie.wake()      -- and the straps' hooks of each car tied down
        CreateThread(function() watchCarriages(turn) end)
        mend(turn)
    end)
end

--- The places as Config.Dyno has them now, as one string: whether they stand, and each one's place and facing.
local function placesNow()
    local d = type(Config.Dyno) == 'table' and Config.Dyno or {}
    local parts = { tostring(d.Stands == true) }
    for _, p in ipairs(PLACES) do parts[#parts + 1] = tostring(d[p.coords]) .. '@' .. tostring(d[p.heading]) end
    return table.concat(parts, ';')
end

--- The places as Config has them now: their zone, and their beds if this player is there already.
local function setPlaces()
    placesAre = placesNow()
    if zone then
        Whip.core:RemoveZone(zone)
        zone = nil
    end
    leave()
    local d = Config.Dyno
    if type(d) ~= 'table' or d.Stands ~= true then return end
    -- the middle of the places, for one zone round them all
    local sum, n = vector3(0.0, 0.0, 0.0), 0
    for _, p in ipairs(PLACES) do
        if type(d[p.coords]) == 'vector3' then sum, n = sum + d[p.coords], n + 1 end
    end
    if n == 0 then return end
    local middle = sum / n
    -- its callbacks start their own threads: whip_core runs them, and they wait
    local id, why = Whip.core:RegisterZone({
        type = 'sphere', id = ZONE, pos = middle, radius = STAND_RANGE,
        onEnter = function() arrive() end,
        onExit = function() CreateThread(leave) end,
    })
    if not id then
        print(('[whip_autos] the dynos have no place: %s'):format(tostring(why)))
        return
    end
    zone = id
    -- here already: a zone tells only of coming and going
    if #(GetEntityCoords(PlayerPedId()) - middle) <= STAND_RANGE then arrive() end
end

Whip.register(setPlaces)
-- Only a change to the places themselves stands them again: the other Dyno settings (the roller's weight, the wheels'
-- drawn speed) are read as they are used, and standing the beds again would stop a run on them.
Whip.onConfigChanged('Dyno', function()
    if Whip.isReady() and placesNow() ~= placesAre then setPlaces() end
end)

-- This resource stopping: every bed goes with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res ~= GetCurrentResourceName() then return end
    for i = #bays, 1, -1 do DynoBay.remove(bays[i]) end
end)
