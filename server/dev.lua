-- ============================================
-- whip_autos — developer tools, server side
-- ============================================
-- The server half of /whiplashtune (client/dev.lua), and the gate of /whiplashdyno (client/dyno_test.lua).
-- Nothing here is part of the shop.

--- /whiplashdyno <run [back | debug] | bed [ahead | off] | read | gears | road | pull [gear] | calibrate … | stop>:
--- a dyno run, a dyno bed to run it on, the dyno's test bench, and its road calibration.
--- whip.devtools with developer mode on; the tests themselves run in the caller's game.
Whip.command('whiplashdyno', { dev = true, console = false }, function(source, args)
    TriggerClientEvent('whip_autos:client:dynoTest', source, tostring(args[1] or ''):lower(), args[2], args[3])
end)

-- /whiplashdyno calibrate (client/dyno_calibrate.lua): the timed runs the dyno's road run (0-30, 0-60 and 0-100) is
-- fitted to. Each test car is a temporary one, made for the caller with its key in the ignition, its engine swap and
-- turbo written as the shop and an ECU write them, and taken away when its run is done.
local CALIBRATION_TAG = 'whip_autos_calibration'
--- [vehicleId] = the developer each test car was made for: only those are taken away (any resource's temporary car
--- is `temp`)
local made = {}

local function RegisterCalibration()
    Whip.core:SecureCallback('whip_autos:calibrationCar', {
        ace = 'whip.devtools',     -- developer mode on, too
        rateLimit = 1000,
        params = {
            { 'model', 'string', 32 },
            { 'at', 'record', { { 'x', 'number', -20000, 20000 }, { 'y', 'number', -20000, 20000 },
                                { 'z', 'number', -1000, 3000 }, { 'h', 'number', -360, 360 } } },   -- where it is made
            { 'swap', 'string', 64, '' },   -- an engine from the engine list, or '' for its own
            { 'psi', 'int', 0, 100 },       -- a turbo's psi (PowerTurbo.stage takes any in its range), or 0
        },
    }, function(source, _, model, at, swap, psi)
        local vehicleId, why = exports.whip_core:SpawnTempVehicle(model, vector4(at.x, at.y, at.z, at.h), {
            forSource = source, keyInIgnition = true, locked = false, idleDespawn = false, despawnAfter = 900,
            tag = CALIBRATION_TAG, force = true,
        })
        if not vehicleId then return false, why or 'It could not be made' end
        made[vehicleId] = source
        local changes, swapped, fitted = {}, nil, 0
        if swap ~= '' then
            local data = Engines.data(swap)
            if data then
                changes[#changes + 1] = { key = TUNING_ENGINE_KEY, value = data }
                swapped = swap
            end
        end
        local stage = psi > 0 and PowerTurbo.stage(psi) or nil
        if stage then
            changes[#changes + 1] = { key = TUNING_TURBO_KEY, value = { psi = stage.psi } }
            fitted = stage.psi
        end
        if #changes > 0 then
            local ok, err = TuningServer.write(vehicleId, changes)
            if not ok then swapped, fitted = nil, 0; print(('[whip_autos] calibration car #%d: tuning not written: %s'):format(vehicleId, tostring(err))) end
        end
        local def = exports.whip_core:GetVehicle(vehicleId)
        return { vehicleId = vehicleId, netId = def and def.netId or 0, swap = swapped, psi = fitted }
    end)

    Whip.core:SecureEvent('whip_autos:server:calibrationDone', {
        ace = 'whip.devtools',
        rateLimit = 500,
        params = { { 'vehicleId', 'int', 1, 2147483647 } },
    }, function(source, _, vehicleId)
        if made[vehicleId] ~= source then return false, 'Not your test car' end
        made[vehicleId] = nil
        exports.whip_core:DespawnVehicle(vehicleId)
    end)
end

Whip.register(RegisterCalibration)

--- /whiplashtune: puts tuning straight on the car the caller drives, free, through TuningServer.write.
--- whip.devtools only.
---   engine <model|stock> · stance <height> <trackF> <trackR> <camberF> <camberR> [width] [size]
---   setup <springs> <dampers> <antiroll> <steering> <grip> <handbrake> · drive <stock|fwd|rwd|awd> [front %] · clear
local function RegisterWithWhip()
    exports.whip_core:SecureEvent('whip_autos:server:devTune', {
        ace = 'whip.devtools',
        rateLimit = 500,
        params = {
            { 'what', 'enum', { 'engine', 'stance', 'setup', 'drive', 'clear' } },
            { 'args', 'any' },
        },
    }, function(source, _, what, args)
        local vehicleId, notDriving = exports.whip_core:GetPlayerVehicle(source, { driver = true })
        if not vehicleId then return false, notDriving or 'Drive the car you want to tune' end
        args = type(args) == 'table' and args or {}

        local changes
        if what == 'clear' then
            changes = { { key = TUNING_ENGINE_KEY }, { key = TUNING_STANCE_KEY }, { key = TUNING_SETUP_KEY },
                        { key = TUNING_DRIVE_KEY } }
        elseif what == 'drive' then
            local drive, why = TuningCleanDrive({ layout = tostring(args[1] or ''):lower(), front = tonumber(args[2]) })
            if not drive then return false, why end
            changes = { { key = TUNING_DRIVE_KEY, value = drive } }
        elseif what == 'setup' then
            local setup, why = TuningCleanSetup({
                springs = tonumber(args[1]), dampers = tonumber(args[2]), antiroll = tonumber(args[3]),
                steering = tonumber(args[4]), grip = tonumber(args[5]), handbrake = tonumber(args[6]),
            })
            if not setup then return false, why end
            changes = { { key = TUNING_SETUP_KEY, value = setup } }
        elseif what == 'engine' then
            local model = tostring(args[1] or ''):lower()
            if model == 'stock' then
                changes = { { key = TUNING_ENGINE_KEY } }
            else
                local data = Engines.data(model)
                if not data then return false, ('No engine "%s" in the engine list'):format(model) end
                changes = { { key = TUNING_ENGINE_KEY, value = data } }
            end
        else
            local stance, why = TuningCleanStance({
                height = tonumber(args[1]), trackF = tonumber(args[2]), trackR = tonumber(args[3]),
                camberF = tonumber(args[4]), camberR = tonumber(args[5]), width = tonumber(args[6]),
                size = tonumber(args[7]),
            })
            if not stance then return false, why end
            changes = { { key = TUNING_STANCE_KEY, value = stance } }
        end

        local ok, why = TuningServer.write(vehicleId, changes)
        if not ok then return false, why end
        exports.whip_core:NotifyPlayer(source, ('Tuning set on vehicle #%d'):format(vehicleId), 'success')
    end)
end

Whip.register(RegisterWithWhip)
