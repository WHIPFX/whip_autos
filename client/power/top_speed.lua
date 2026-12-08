-- ============================================
-- whip_autos power — every car's top speed raised by Config.TopSpeedBonusMph (client)
-- ============================================
-- Top speed in GTA is the gearing: fInitialDriveMaxFlatVel, the speed at redline in top gear. The bonus
-- is ADDED to it (an `add` layer), so the engine is untouched and a car only gets there with the power.

local FLATVEL_PER_MPH = 1.609344 * 0.9 / 1.2   -- redline km/h = fInitialDriveMaxFlatVel × 1.2 ÷ 0.9 (server/engines.lua)

--- The fInitialDriveMaxFlatVel the bonus adds to this car, 0 for none. Also the dyno's (client/dyno.lua), which takes
--- it off to read the engine alone.
---@param veh number
---@return number
function TopSpeedFlatVel(veh)
    local mph = tonumber(Config.TopSpeedBonusMph) or 0
    if mph <= 0 or not PowerClasses[GetVehicleClass(veh)] then return 0.0 end
    return mph * FLATVEL_PER_MPH
end

local layer = PowerHandling.driverLayer('topSpeed', 'top speed', function(veh)
    local add = TopSpeedFlatVel(veh)
    if add <= 0 then return nil end
    return { add = { fInitialDriveMaxFlatVel = add } }
end)

Whip.onConfigChanged('TopSpeedBonusMph', layer.refresh)
