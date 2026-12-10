-- ============================================
-- whip_autos power — the ECU's tune on the car this player drives (client)
-- ============================================
-- A car's ECU tune (shared/ecu.lua, its ECU_KEY data) is put on by the game of whoever drives it, as physics belongs to
-- the driver: whip_core's WatchVehicleData with driverOnly tells this file as they take the wheel and leave it.
--   * The final drive and the shift speed: a handling layer (Ecu.layer) scaling what the other layers make of the car.
--   * The timing, the fuel mixture and a quick shift's held torque: a torque ask by the revs (Ecu.torque), TICK_MS
--     apart, multiplied with the turbo's and the nitrous's by whip_core (PowerHandling.set).
--   * The boost slider and what a change dumps: the turbo reads the tune with its stage (client/power/turbo.lua).
--   * The fuel: the server asks whip_core for the rate the car burns it at (server/ecu.lua).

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
    if not tune or Ecu.isStock(tune) then
        tuned = nil
        return
    end
    tuned = { veh = veh, tune = tune }
    local spec = Ecu.layer(tune)
    if spec then
        -- sent twice: whip_core writes a scaled field only once it moves 5%, or when the same is asked twice running
        exports.whip_core:SetVehicleHandlingLayer({ entity = veh }, 'ecu', spec)
        exports.whip_core:SetVehicleHandlingLayer({ entity = veh }, 'ecu', spec)
    end
    local me = turn
    CreateThread(function() loop(me, veh, tune) end)
end

local function stop()
    turn = turn + 1
    if not tuned then return end
    tuned = nil
    exports.whip_core:ClearVehicleHandlingLayer('ecu')
    PowerHandling.clear('ecu')
end

--- The tune on the car this player drives, or nil (for the turbo, client/power/turbo.lua, and the dyno's reading of
--- the car, client/dyno.lua).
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

-- This resource stopping: whip_core puts its handling layers and torque asks back itself; the loop ends with it.
