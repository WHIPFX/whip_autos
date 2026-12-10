-- ============================================
-- whip_autos power — the ECU's tune on the car this player drives (client)
-- ============================================
-- A car's ECU tune (shared/ecu.lua, its ECU_KEY data) is put on by the game of whoever drives it, as physics belongs to
-- the driver: whip_core's WatchVehicleData with driverOnly tells this file as they take the wheel and leave it.
--   * The gearing and the gear changes: a handling layer (Ecu.layer) scaling what the other layers make of the car.
--   * The timing, the fuel and the final drive: a torque ask by the revs (Ecu.torque) and the gear (Ecu.gearPush),
--     TICK_MS apart, multiplied with the turbo's and the nitrous's by whip_core (PowerHandling.set). A quick-shifting
--     tune slips the drive for Ecu.SHOCK_S after each change.
--   * The boost slider and what a change dumps: the turbo reads the tune with its stage (client/power/turbo.lua).
--   * The fuel slider: the server asks whip_core for the rate the car burns fuel at (server/ecu.lua).

local TICK_MS = 100

local tuned = nil       -- { veh, tune } while this player drives a car with a tune
local turn = 0          -- bumped by every start and stop, so an older loop ends

--- Is the car changing gear now? The gearbox computer says when it drives (GearboxShift); otherwise GTA's own box names
--- the gear it is going to while it changes.
---@return boolean
local function changing(veh)
    local computer = GearboxShift(veh)
    if computer ~= nil then return computer end
    local gear, nextGear = GetVehicleCurrentGear(veh), GetVehicleNextGear(veh)
    return gear >= 1 and nextGear >= 1 and gear ~= nextGear
end

local function loop(me, veh, tune)
    local _, shock = Ecu.shiftCost(tune)
    local shockUntil, wasChanging, lastGear = 0, false, nil
    while turn == me and DoesEntityExist(veh) do
        local now = GetGameTimer()
        -- the gear: the gearbox computer's when it drives (GTA's box is then held in its first), else GTA's own
        local gear, high = GearboxGear(veh)
        if not gear then gear, high = GetVehicleCurrentGear(veh), GetVehicleHighGear(veh) end
        local m = Ecu.torque(tune, GetVehicleCurrentRpm(veh)) * Ecu.gearPush(tune, math.max(1, gear), math.max(1, high))
        if shock > 0.0 then
            -- a change just done: the drive slips for a moment as it bites (a change quicker than a tick shows only as
            -- the gear having moved)
            local isChanging = changing(veh)
            local movedOnly = lastGear ~= nil and gear ~= lastGear and not wasChanging
            if (wasChanging and not isChanging) or movedOnly then shockUntil = now + math.floor(Ecu.SHOCK_S * 1000) end
            wasChanging, lastGear = isChanging, gear
            if now < shockUntil then m = m * (1.0 - shock) end
        end
        PowerHandling.set('ecu', veh, m)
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

--- The tune on the car this player drives, or nil (for the turbo: client/power/turbo.lua).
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
