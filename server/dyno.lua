-- ============================================
-- whip_autos — who is on each dyno (server)
-- ============================================
-- One driver to a dyno. A run on one of the shop's dynos (Config.Dyno's places) asks for it here first
-- (client/dyno.lua) and gives it back when it ends. A claim only counts while its driver is still at the wheel of that
-- car, and for MAX_S at the most, so a game that vanished or never gave it back does not keep a dyno.
-- Every way a driver goes gives their dyno back: a release, leaving the seat, dying, disconnecting. A driver who
-- disconnects mid-run left their car hung with its weight taken away on their own game; the game that takes the car
-- over is asked to let it down (whip_autos:client:dynoLetDown).

local MAX_S = 300            -- seconds a claim lasts at the most: a run is never longer (the model stops at 240 s)
local LET_DOWN_MS = 2000     -- a dropped driver's car has changed hands by then
local PLACE = { rwd = 'RwdCoords', awd = 'AwdCoords', fwd = 'FwdCoords' }

--- [place] = { source, vehicleId, at = os.time() }
local claims = {}

--- The claim on a dyno that still counts, or nil. One that does not is let go.
---@param place string
---@return table|nil
local function holding(place)
    local c = claims[place]
    if not c then return nil end
    if os.time() - c.at > MAX_S or exports.whip_core:IsPlayerDrivingVehicle(c.source, c.vehicleId) ~= true then
        claims[place] = nil
        return nil
    end
    return c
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

--- Every dyno this player has, given back. `gone`: they left the game, so their car is let down elsewhere.
---@param src number
---@param gone boolean|nil
local function dropAll(src, gone)
    for place, c in pairs(claims) do
        if c.source == src then
            claims[place] = nil
            if gone then letDownLater(c.vehicleId) end
        end
    end
end

--- 'whip_autos:dynoClaim': this driver runs the dyno at `place`, or is told why not.
local function onClaim(source, _, v, place)
    if exports.whip_core:IsPlayerDrivingVehicle(source, v.vehicleId) ~= true then
        return false, 'Only the driver can run the dyno'
    end
    local c = holding(place)
    if c and c.source ~= source then return false, 'Someone else is using this dyno' end
    dropAll(source)      -- one dyno to a driver: one never given back is let go now
    claims[place] = { source = source, vehicleId = v.vehicleId, at = os.time() }
    return true
end

--- 'whip_autos:server:dynoRelease': the run ended.
local function onRelease(source, _, place)
    local c = claims[place]
    if c and c.source == source then claims[place] = nil end
end

Whip.register(function()
    exports.whip_core:SecureCallback('whip_autos:dynoClaim', {
        rateLimit = 1000, burst = 2,
        near = {
            -- at that dyno: its place as /whip has it now
            at = function(_, _, _, place)
                local at = type(Config.Dyno) == 'table' and Config.Dyno[PLACE[place]]
                if type(at) ~= 'vector3' then return 0.0, 0.0, -10000.0 end
                return at.x, at.y, at.z
            end,
            range = 10.0,
            message = 'Drive onto the dyno first',
        },
        params = {
            { 'vehicle', 'vehicle', { anyOwner = true, session = true } },   -- any car, street cars too
            { 'place', 'enum', { 'rwd', 'awd', 'fwd' } },
        },
    }, onClaim)

    exports.whip_core:SecureEvent('whip_autos:server:dynoRelease', {
        whileDead = true,     -- dying mid-run still gives the dyno back
        rateLimit = 500, burst = 3,
        params = {
            { 'place', 'enum', { 'rwd', 'awd', 'fwd' } },
        },
    }, onRelease)
end)

AddEventHandler('playerDropped', function()
    dropAll(source, true)
end)

-- whip_core's own events. Believed from anyone: a forged one can only give a dyno back early.
AddEventHandler('whip_core:player:died', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source) end
end)

AddEventHandler('whip_core:vehicle:exited', function(e)
    if type(e) == 'table' and e.source then dropAll(e.source) end
end)

AddEventHandler('whip_core:vehicle:entered', function(e)
    -- moved to another seat of the same car
    if type(e) == 'table' and e.source and e.seat ~= -1 then dropAll(e.source) end
end)
