-- ============================================
-- whip_autos power — the ECU's tune on the car this player drives (client)
-- ============================================
-- A car's ECU tune (shared/ecu.lua, its ECU_KEY data) is put on by the game of whoever drives it, as physics belongs to
-- the driver: whip_core's WatchVehicleData with driverOnly tells this file as they take the wheel and leave it.
--   * The ignition, the cam and the fuel mixture: a torque ask by the revs (Ecu.torque), TICK_MS apart, multiplied with
--     the turbo's and the nitrous's by whip_core (PowerHandling.set).
--   * The nitrous jet: the shot the nitrous key gives (client/power/nitrous.lua asks EcuDriven).
--   * The boost is the turbo's own psi (client/power/turbo.lua reads it); the fuel and the nitrous the car burns are
--     the server's asks of whip_core (server/ecu.lua).

local TICK_MS = 100

local tuned = nil       -- { veh, tune } while this player drives a car with a tune
local turn = 0          -- bumped by every start and stop, so an older loop ends

local function loop(me, veh, tune)
    while turn == me and DoesEntityExist(veh) do
        PowerHandling.set('ecu', veh, Ecu.torque(tune, GetVehicleCurrentRpm(veh)))
        Wait(TICK_MS)
    end
end

local function start(veh, value)
    turn = turn + 1
    local tune = Ecu.clean(value)
    tuned = tune and { veh = veh, tune = tune } or nil
    if not tune then return end
    local me = turn
    CreateThread(function() loop(me, veh, tune) end)
end

local function stop()
    turn = turn + 1
    if not tuned then return end
    tuned = nil
    PowerHandling.clear('ecu')
end

--- The tune on the car this player drives, or nil (the nitrous key's shot: client/power/nitrous.lua).
---@param veh number
---@return table|nil
function EcuDriven(veh)
    return tuned and tuned.veh == veh and tuned.tune or nil
end

Whip.register(function()
    exports.whip_core:WatchVehicleData(ECU_KEY, {
        id = 'ecuDrive',
        driverOnly = true,
        onStart = function(entity, value) start(entity, value) end,
        onStop = function() stop() end,
    })
end)

-- This resource stopping: whip_core puts its torque asks back itself; the loop ends with it.
