-- ============================================
-- whip_autos — a car held where it hangs over the rollers (client)
-- ============================================
-- While a run goes its car hangs over the drums: its weight taken away and the bed no longer solid under it, so its
-- wheels turn freely. Here it is held in its place and at its ride height: on the game that runs it (client/dyno.lua),
-- and on every other game that shows the run (client/dyno_live.lua), which has the car only as the network draws it.
-- Left to itself there, its springs and its engine push a weightless car up and tip it until the network puts it back.
-- The car the server names by its network id is found here too (DynoHold.carOf), for every dyno file told one.

DynoHold = {}

local HOLD_GAIN = 8.0          -- per second: the share of a drift closed in a second, were it closed at that speed
local HOLD_TOP = 1.5           -- m/s, and radians a second, it is steered at most
local SNAP_M, SNAP_DEG = 0.25, 10.0     -- drifted further than this, it is put back outright
local MOVED_M, MOVED_DEG = 1.5, 30.0    -- further than this, something took it away: it is left alone

-- ============================================
-- A car by its network id
-- ============================================

--- The car the server names by its network id, on this game, or nil: this game does not have it (out of its range, or
--- gone). Another game's car on a run (client/dyno_live.lua), a car let down after its driver left (client/dyno.lua),
--- a tied car (client/dyno_tie.lua).
---@param netId number|nil
---@return number|nil veh
function DynoHold.carOf(netId)
    if type(netId) ~= 'number' or netId == 0 or not NetworkDoesNetworkIdExist(netId) then return nil end
    local veh = NetworkGetEntityFromNetworkId(netId)
    if not veh or veh == 0 or not DoesEntityExist(veh) then return nil end
    return veh
end

-- ============================================
-- Holding the car where it hangs
-- ============================================
-- A car moved with SetEntityCoords or SetEntityRotation does not turn its wheels that frame, so a car moved every frame
-- never turns them. It is held instead by its own speed: each frame its speed and its turning are set to close what it
-- has drifted from its place. The engine's pull twists the body a little every frame, and only zeroing its turning
-- leaves those twists to add up.

--- A hold's tilt and heading changed, and its axes with them; `roll` (degrees, the right side down) leans it.
---@param hold table
---@param pitch number  degrees, the nose up
---@param heading number
---@param roll number|nil
function DynoHold.aim(hold, pitch, heading, roll)
    hold.pitch, hold.heading, hold.roll = pitch, heading, roll or 0.0
    local p, h = math.rad(pitch), math.rad(heading)
    local cp, sp, ch, sh = math.cos(p), math.sin(p), math.cos(h), math.sin(h)
    local rx, ry, rz = ch, sh, 0.0
    local ux, uy, uz = sh * sp, -ch * sp, cp      -- right crossed with forward
    if roll and roll ~= 0.0 then
        -- turned about forward: right goes down, up goes right
        local c, s = math.cos(math.rad(roll)), math.sin(math.rad(roll))
        rx, ry, rz, ux, uy, uz = rx * c - ux * s, ry * c - uy * s, rz * c - uz * s, ux * c + rx * s, uy * c + ry * s, uz * c + rz * s
    end
    -- the hold's own lists, written over: a hold aimed every frame makes no new ones
    local r, f, u = hold.r or {}, hold.f or {}, hold.u or {}
    r[1], r[2], r[3] = rx, ry, rz
    f[1], f[2], f[3] = -sh * cp, ch * cp, sp
    u[1], u[2], u[3] = ux, uy, uz
    hold.r, hold.f, hold.u = r, f, u
end

--- Where a car is held, as DynoHold.pin wants it: { x, y, z = its origin; pitch, heading in degrees; r, f, u = its right,
--- forward and up in the world for those }. Level from side to side.
---@return table hold
function DynoHold.at(x, y, z, pitch, heading)
    local hold = { x = x, y = y, z = z }
    DynoHold.aim(hold, pitch, heading)
    return hold
end

local function cross(ax, ay, az, b)
    return ay * b[3] - az * b[2], az * b[1] - ax * b[3], ax * b[2] - ay * b[1]
end

local function dot(a, b) return a.x * b[1] + a.y * b[2] + a.z * b[3] end

--- The car steered back to its hold, a frame's worth. Drifted past SNAP_M or SNAP_DEG, it is put back outright,
--- and its wheels stand still for that frame. Past MOVED_M or MOVED_DEG it is left alone: something took it away.
---@param veh number
---@param hold table  DynoHold.at's
---@return 'held'|'snapped'|'moved' how
function DynoHold.pin(veh, hold)
    local f, r, u, p = GetEntityMatrix(veh)     -- its forward, right and up in the world, and where it is: one call
    local dx, dy, dz = hold.x - p.x, hold.y - p.y, hold.z - p.z
    local metres = math.sqrt(dx * dx + dy * dy + dz * dz)
    -- the angle between its axes and the hold's, from the trace of the turn between them: right up to upside down
    local cosine = (dot(r, hold.r) + dot(f, hold.f) + dot(u, hold.u) - 1.0) * 0.5
    local degrees = math.deg(math.acos(math.max(-1.0, math.min(1.0, cosine))))
    if metres > MOVED_M or degrees > MOVED_DEG then return 'moved' end
    if metres > SNAP_M or degrees > SNAP_DEG then
        SetEntityCoordsNoOffset(veh, hold.x, hold.y, hold.z, false, false, false)
        SetEntityRotation(veh, hold.pitch + 0.0, 0.0, hold.heading + 0.0, 2, true)
        SetEntityVelocity(veh, 0.0, 0.0, 0.0)
        SetEntityAngularVelocity(veh, 0.0, 0.0, 0.0)
        return 'snapped'
    end
    -- the turn that brings its axes onto the hold's: half the sum of each axis crossed with the one it should be
    local x1, y1, z1 = cross(r.x, r.y, r.z, hold.r)
    local x2, y2, z2 = cross(f.x, f.y, f.z, hold.f)
    local x3, y3, z3 = cross(u.x, u.y, u.z, hold.u)
    local ex, ey, ez = (x1 + x2 + x3) * 0.5, (y1 + y2 + y3) * 0.5, (z1 + z2 + z3) * 0.5
    local turn = math.sqrt(ex * ex + ey * ey + ez * ez)
    local kv = metres * HOLD_GAIN > HOLD_TOP and HOLD_TOP / metres or HOLD_GAIN
    local kw = turn * HOLD_GAIN > HOLD_TOP and HOLD_TOP / turn or HOLD_GAIN
    SetEntityVelocity(veh, dx * kv, dy * kv, dz * kv)
    SetEntityAngularVelocity(veh, ex * kw, ey * kw, ez * kw)
    ActivatePhysics(veh)
    return 'held'
end

-- ============================================
-- The ride height while it hangs
-- ============================================
-- A car with its weight taken away lets its wheels down to the end of their travel: hung with its tyres over the
-- drums, its body would stand as much higher than it does on its wheels. While it hangs its drawn ride height is
-- lowered by as much (TuningRideDrop, client/tuning.lua): each frame while it comes down, RIDE_GAIN of how far its
-- wheels hang below where its weight had them (their bones, against the car) is taken up, and the drums are met by
-- the tyres where they are drawn. A game whose wheels do not follow the ride height runs it up to RIDE_MOST: there it
-- is given back, and the car hangs as before. With its weight back, the drop eases off over RIDE_BACK_MS as its
-- springs take the weight again.

local RIDE_GAIN = 0.35
local RIDE_MOST = 0.3          -- metres: a drop this far is not a car's wheels following it
local RIDE_BACK_MS = 400
local rides = {}               -- [veh] = { rest = { { bone, z } }, drop, gave }, while it hangs
local easing = {}              -- [veh] = the token of the thread easing its drop off
local rideSaid = false
local stopping = false         -- this resource is stopping (below)

--- A car's ride kept where its wheels are now, with its weight on them (`wheels`: DynoWheels.of's, read before it
--- hangs). A drop already on it (from another hang, or one still easing off) is where it starts.
---@param veh number
---@param wheels table[]
function DynoHold.ride(veh, wheels)
    easing[veh] = nil
    local rest = {}
    for i, w in ipairs(wheels or {}) do rest[i] = { bone = w.bone, z = w.z } end
    rides[veh] = { rest = rest, drop = TuningRideDropOf(veh), gave = false }
end

--- Another game's hung car ridden as low as it is on the game that hung it: `drop` metres (TuningRideDropOf there, once
--- it was down on the drums).
---@param veh number
---@param drop number
function DynoHold.rideAt(veh, drop)
    easing[veh] = nil
    rides[veh] = { rest = {}, drop = drop, gave = false }
    TuningRideDrop(veh, drop)
end

--- How far a car's wheels hang below where its weight had them, on the whole: metres.
local function sagOf(veh, rest)
    local sum = 0.0
    for _, w in ipairs(rest) do
        local p = GetWorldPositionOfEntityBone(veh, w.bone)
        sum = sum + (w.z - GetOffsetFromEntityGivenWorldCoords(veh, p.x, p.y, p.z).z)
    end
    return sum / #rest
end

--- A frame of a hung car's ride while it comes down: its wheels' sag taken up.
---@param veh number
function DynoHold.rideSettle(veh)
    local ride = rides[veh]
    if not ride or ride.gave or #ride.rest == 0 then return end
    local drop = math.max(0.0, ride.drop + RIDE_GAIN * sagOf(veh, ride.rest))
    if drop >= RIDE_MOST then
        ride.gave, drop = true, 0.0
        if not rideSaid then
            rideSaid = true
            print('[whip_autos] the dyno cannot hold a hung car\'s ride height on this game: its wheels do not follow it')
        end
    end
    ride.drop = drop
    TuningRideDrop(veh, drop)
end

--- A frame of a hung car's ride once it is down: put back if GTA reset it.
---@param veh number
function DynoHold.rideKeep(veh)
    if rides[veh] then TuningRideKeep(veh) end
end

--- The car has its weight back: its drop eased off.
---@param veh number
function DynoHold.rideLetGo(veh)
    local ride = rides[veh]
    rides[veh] = nil
    if not ride or not DoesEntityExist(veh) or TuningRideDropOf(veh) == 0.0 then return end
    -- this resource stopping: no thread would run, so the car has its own height back now
    if stopping then return TuningRideDrop(veh, nil) end
    local token = {}
    easing[veh] = token
    local from, at = TuningRideDropOf(veh), GetGameTimer()
    CreateThread(function()
        while easing[veh] == token and DoesEntityExist(veh) do
            local x = math.min(1.0, (GetGameTimer() - at) / RIDE_BACK_MS)
            TuningRideDrop(veh, x < 1.0 and from * (1.0 - x) or nil)
            if x >= 1.0 then break end
            Wait(0)
        end
        if easing[veh] == token then easing[veh] = nil end
    end)
end

-- This resource stopping: no ride height eases off from here, each goes back at once. (This handler is registered before
-- the ones that let the cars down: client/dyno_live.lua and client/dyno.lua load after this file.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then stopping = true end
end)
