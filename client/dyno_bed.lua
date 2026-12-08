-- ============================================
-- whip_autos — the dyno's bed in the world (client)
-- ============================================
-- Stands a dyno bed (shared/dyno_bed.lua has its measurements) with its moving parts, and says where a car sits on
-- it:
--   * the bed, its ramps, and the screen on its stand
--   * a drum at each axis: its own prop, turned by the rig during a run (client/dyno.lua). A drum carries a car's
--     tyre until the rig switches its collision off (DynoBay.grip): a driven tyre only turns freely with nothing
--     under it.
--   * the awd bed's carriage, slid under the car's front axle
-- One bed at a time, on this player's game only: none of it is networked. The dyno's own place (Config.Dyno, at the
-- foot of this file) stands one while this player is near it; /whiplashdyno bed (client/dyno_test.lua) stands one
-- anywhere.

DynoBay = {}

local NEAR = 8.0               -- metres from the bed's middle a car still counts as at it
local LOAD_MS = 5000
local SCREEN_AT = { -2.6, 3.2 }    -- where the screen stands, in the bed's space, turned to face the bed's middle
local TYRE_RADIUS, TYRE_WIDTH = 0.34, 0.24      -- for a wheel the game cannot size
--- A vehicle's wheel bones, in the game's own wheel order: a car's, and a motorbike's.
local WHEEL_BONES = { [4] = { 'wheel_lf', 'wheel_rf', 'wheel_lr', 'wheel_rr' }, [2] = { 'wheel_lf', 'wheel_lr' } }

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

--- The bed standing: { at = its origin on the floor, heading, kind, bed, ramps, screen, carriage, drums = { prop },
--- drumY = { each drum's place along the bed }, angle = how far the drums have turned, degrees }, or nil.
local bay = nil
--- Is the bed standing the one of the dyno's own place (Config.Dyno), not one /whiplashdyno bed stood?
local placed = false
local stands = 0     -- bumped by every stand and every removal, so a stand still waiting on its models gives way

--- A point of the bed's space, in the world.
local function world(at, heading, x, y, z)
    local h = math.rad(heading)
    local c, s = math.cos(h), math.sin(h)
    return at.x + x * c - y * s, at.y + x * s + y * c, at.z + z
end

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

--- One prop of the bed, made at a point of the bed's space and turned `turn` degrees from the bed's heading. Held
--- still: the props are not dynamic. nil: this game does not have the model.
---@async
local function make(model, at, heading, x, y, z, turn)
    local hash = Whip.core:LoadModel(model, LOAD_MS)     -- a local first: a model that did not load answers no value
    if type(hash) ~= 'number' then return nil end
    local wx, wy, wz = world(at, heading, x, y, z)
    local obj = CreateObjectNoOffset(hash, wx, wy, wz, false, false, false)
    SetModelAsNoLongerNeeded(hash)
    if not obj or obj == 0 then return nil end
    SetEntityRotation(obj, 0.0, 0.0, heading + (turn or 0.0), 2, true)
    FreezeEntityPosition(obj, true)
    fileLater(obj, wx, wy, wz)
    return obj
end

local function drop(obj)
    if obj and DoesEntityExist(obj) then DeleteEntity(obj) end
end

--- The bed's own parts taken away: the bed, its carriage and its drums. The ramps and the screen stay.
local function clearBed(b)
    drop(b.bed)
    drop(b.carriage)
    for _, d in ipairs(b.drums) do drop(d) end
    b.bed, b.carriage, b.drums, b.drumY, b.kind = nil, nil, {}, {}, nil
end

--- The drums and the carriage put where `drums` (each one's place along the bed) and `carriage` say.
local function place(b, drums, carriage)
    for i, y in ipairs(drums) do
        local d = b.drums[i]
        if d and DoesEntityExist(d) then
            local x, wy, z = world(b.at, b.heading, 0.0, y, DynoBed.DRUM.axisZ)
            SetEntityCoordsNoOffset(d, x, wy, z, false, false, false)
        end
        b.drumY[i] = y
    end
    if carriage and b.carriage and DoesEntityExist(b.carriage) then
        local x, wy, z = world(b.at, b.heading, 0.0, carriage, 0.0)
        SetEntityCoordsNoOffset(b.carriage, x, wy, z, false, false, false)
    end
end

--- The bed of this kind put up at the bay, with its drums and its carriage at rest.
---@async
---@return boolean ok
local function dress(b, kind)
    clearBed(b)
    b.bed = make(DynoBed.MODEL[kind], b.at, b.heading, 0.0, 0.0, 0.0)
    if not b.bed then return false end
    b.kind = kind
    local rest = DynoBed.restDrums(kind)
    for i, y in ipairs(rest) do
        b.drums[i] = make(DynoBed.DRUM.model, b.at, b.heading, 0.0, y, DynoBed.DRUM.axisZ)
        b.drumY[i] = y
    end
    if kind == 'awd' then b.carriage = make(DynoBed.CARRIAGE, b.at, b.heading, 0.0, DynoBed.CARRIAGE_REST, 0.0) end
    return true
end

--- The bed standing, or nil for none.
---@return 'rwd'|'fwd'|'awd'|nil kind
function DynoBay.standing() return bay and bay.kind or nil end

--- Is this vehicle at the bed?
---@param veh number
---@return boolean
function DynoBay.near(veh)
    return bay ~= nil and #(GetEntityCoords(veh) - bay.at) <= NEAR
end

--- Takes the bed away, with everything that stands with it. Never waits.
function DynoBay.remove()
    local b = bay
    placed = false
    stands = stands + 1
    if not b then return end
    bay = nil
    clearBed(b)
    drop(b.ramps)
    if b.screen then DynoScreen.take() end
    drop(b.screen)
end

--- Stands a bed, in place of any other. Waits for its models: call it from a thread.
---@async
---@param at vector3      its origin: on the floor, at its middle
---@param heading number  the way a car on it faces
---@param kind 'rwd'|'fwd'|'awd'
---@return boolean ok, string|nil why
function DynoBay.stand(at, heading, kind)
    if not DynoBed.MODEL[kind] then return false, 'No such dyno bed' end
    DynoBay.remove()
    local mine = stands
    local b = { at = at, heading = heading + 0.0, drums = {}, drumY = {}, angle = 0.0 }
    local ok = dress(b, kind)
    if ok then
        b.ramps = make(DynoBed.RAMPS, at, b.heading, 0.0, 0.0, 0.0)
        -- the screen, its face (its own -Y) toward the bed's middle
        local sx, sy = SCREEN_AT[1], SCREEN_AT[2]
        b.screen = make(DynoBed.SCREEN.model, at, b.heading, sx, sy, 0.0, math.deg(math.atan(-sx, sy)))
    end
    if not ok or mine ~= stands then
        -- no models, or another bed was stood (or this one called off) while its models loaded
        clearBed(b)
        drop(b.ramps)
        drop(b.screen)
        return false, ok and 'Another dyno bed was stood meanwhile' or 'The dyno\'s models are not on this server'
    end
    if b.screen then DynoScreen.put(b.screen) end
    bay = b
    return true
end

--- A vehicle's wheels, as the bed needs them: each { index, bone, x, y, front, radius, width, driven }, x and y in
--- the vehicle's own space. nil for a vehicle that is not two axles of wheels the game names.
---@param veh number
---@return table[]|nil wheels
function DynoBay.wheels(veh)
    local names = WHEEL_BONES[GetVehicleNumberOfWheels(veh)]
    if not names then return nil end
    local powered = type(GetVehicleWheelIsPowered) == 'function'
    local sized = type(GetVehicleWheelTireColliderSize) == 'function'
    local wide = type(GetVehicleWheelTireColliderWidth) == 'function'
    local out = {}
    for i, name in ipairs(names) do
        local bone = GetEntityBoneIndexByName(veh, name)
        if bone == -1 then return nil end
        local p = GetWorldPositionOfEntityBone(veh, bone)
        local o = GetOffsetFromEntityGivenWorldCoords(veh, p.x, p.y, p.z)
        local index = i - 1
        local front = i <= #names / 2
        local radius = sized and GetVehicleWheelTireColliderSize(veh, index) or nil
        local width = wide and GetVehicleWheelTireColliderWidth(veh, index) or nil
        local driven = not front      -- a game that cannot say: the rear
        if powered then driven = yes(GetVehicleWheelIsPowered(veh, index)) end
        out[i] = {
            index = index, bone = bone, x = o.x, y = o.y, front = front, driven = driven,
            radius = (type(radius) == 'number' and radius > 0.1) and radius or TYRE_RADIUS,
            width = (type(width) == 'number' and width > 0.05 and width < 1.0) and width or TYRE_WIDTH,
        }
    end
    return out
end

--- Readies the bed for this vehicle: the bed its driven axles need is put up if another stands, and the carriage and
--- the drums go under its axles. Waits when the bed is changed: call it from a thread. Answers where it sits:
---   { x, y, heading   the vehicle's own origin and heading in the world
---     top             the height of the drum tops in the world: where its tyres' bottoms go
---     wheels          its wheels (each { index, bone, front, radius, driven }), wheelbase }
--- or false and why it cannot go on.
---@async
---@param veh number
---@return table|false seat, string|nil why
function DynoBay.take(veh)
    local b = bay
    if not b then return false, 'There is no dyno here' end
    local wheels = DynoBay.wheels(veh)
    local car = { axles = wheels and 2 or 0, frontY = 0.0, rearY = 0.0, halfWidth = 0.0 }
    local front, rear = false, false
    for _, w in ipairs(wheels or {}) do
        if w.front then car.frontY = w.y else car.rearY = w.y end
        if w.driven then
            if w.front then front = true else rear = true end
            car.halfWidth = math.max(car.halfWidth, math.abs(w.x) + w.width / 2)
        end
    end
    local kind = DynoBed.kind(front, rear)
    local seat, why = DynoBed.seat(kind, car)
    if not seat then return false, why end

    if b.kind ~= kind then
        -- another bed: the vehicle is held still for it, or the bed made under it would throw it
        FreezeEntityPosition(veh, true)
        local ok = dress(b, kind)
        if DoesEntityExist(veh) then FreezeEntityPosition(veh, false) end
        if bay ~= b then return false, 'The dyno was taken away' end
        if not ok then return false, 'The dyno\'s models are not on this server' end
    end
    place(b, seat.drums, seat.carriage)

    local x, y = world(b.at, b.heading, 0.0, seat.y, 0.0)
    return { x = x, y = y, heading = b.heading, top = b.at.z + DynoBed.TOP, wheels = wheels, wheelbase = car.frontY - car.rearY }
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

--- Do the drums carry a tyre? Off for a run, so a driven tyre hangs free over its drum; on again before the car has
--- its weight back.
---@param on boolean
function DynoBay.grip(on)
    if not bay then return end
    for _, d in ipairs(bay.drums) do
        if DoesEntityExist(d) then SetEntityCollision(d, on, on) end
    end
end

--- The drums turned for one frame under a tyre running at `speed` m/s. Their own angle is kept here: a drum's
--- rotation read back from the game is folded past a quarter turn.
---@param speed number  the tyre's, at its tread
---@param dt number     seconds
function DynoBay.turn(speed, dt)
    local b = bay
    if not b then return end
    -- a tyre driving forward runs its drum's top backward: pitch rising
    b.angle = (b.angle + math.deg(speed / DynoBed.DRUM.radius * dt) + 180.0) % 360.0 - 180.0
    for _, d in ipairs(b.drums) do
        if DoesEntityExist(d) then SetEntityRotation(d, b.angle, 0.0, b.heading, 2, true) end
    end
end

-- ============================================
-- The dyno's own place (Config.Dyno: Stands, coords, heading)
-- ============================================
-- The bed is stood on this game while this player is within STAND_RANGE of its place, and taken away when they go.
-- Each game makes its own: what stands is the awd bed at rest, until this player's own car goes on it.

local STAND_RANGE = 60.0
local ZONE = 'whip_autos_dyno'
local zone = nil         -- the zone round the place, while there is one
local arriving = 0       -- bumped by every arrival and departure, so an arrival still waiting is called off

--- This player has gone from the place, or the place has: its bed goes.
local function leave()
    arriving = arriving + 1
    if not placed then return end
    placed = false
    if DynoRig.running() then DynoRig.stop() end
    DynoBay.remove()
end

--- This player has come to the place: its bed is stood on the floor there.
local function arrive()
    local d = Config.Dyno
    arriving = arriving + 1
    local turn = arriving
    CreateThread(function()
        -- the floor under the place, asked from just above it, once the ground there is loaded
        local at, ground = d.coords, nil
        local deadline = GetGameTimer() + 10000
        while turn == arriving and GetGameTimer() < deadline do
            local found, z = GetGroundZFor_3dCoord(at.x, at.y, at.z + 0.5, false)
            if yes(found) then
                ground = z
                break
            end
            Wait(250)
        end
        if turn ~= arriving or bay then return end       -- gone again, or a bed stands already
        local ok, why = DynoBay.stand(vector3(at.x, at.y, ground or at.z), tonumber(d.heading) or 0.0, 'awd')
        if turn ~= arriving then
            if ok then DynoBay.remove() end
            return
        end
        if ok then placed = true else print(('[whip_autos] the dyno could not be stood: %s'):format(tostring(why))) end
    end)
end

--- The place as Config has it now: its zone, and its bed if this player is there already.
local function setPlace()
    if zone then
        Whip.core:RemoveZone(zone)
        zone = nil
    end
    leave()
    local d = Config.Dyno
    if type(d) ~= 'table' or d.Stands ~= true or type(d.coords) ~= 'vector3' then return end
    -- its callbacks start their own threads: whip_core runs them, and they wait
    local id, why = Whip.core:RegisterZone({
        type = 'sphere', id = ZONE, pos = d.coords, radius = STAND_RANGE,
        onEnter = function() arrive() end,
        onExit = function() CreateThread(leave) end,
    })
    if not id then
        print(('[whip_autos] the dyno has no place: %s'):format(tostring(why)))
        return
    end
    zone = id
    -- here already: a zone tells only of coming and going
    if #(GetEntityCoords(PlayerPedId()) - d.coords) <= STAND_RANGE then arrive() end
end

Whip.register(setPlace)
Whip.onConfigChanged('Dyno', function()
    if Whip.isReady() then setPlace() end
end)

-- This resource stopping: the bed goes with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then DynoBay.remove() end
end)
