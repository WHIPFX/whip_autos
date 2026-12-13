-- ============================================
-- whip_autos — the settings page in /whip
-- ============================================
-- What an owner changes, on a page in /whip → Settings → Autos (Whip.configPage, whip_core's helper):
-- config.lua is the default, what an admin saves there wins, and it is written into Config on both
-- sides, so the rest of autos keeps reading Config. Everything else (the camera, the shelves, the
-- parts' mod slots, the turbo's and the gearbox's figures, how far the sliders go) is config.lua's
-- alone. What autos works out from Config at load is rebuilt beside it, with Whip.onConfigChanged.

local WORLD = { x = { -5000, 5000 }, y = { -7000, 8000 }, z = { -200, 2000 } }
local PLACE = { x = WORLD.x, y = WORLD.y, z = WORLD.z, w = { 0, 360 } }

local function price(key, label, help)
    return { key = key, type = 'int', min = 0, max = 10000000, unit = '$', label = label, help = help }
end

--- A part list's prices (Config.Cosmetics and the like): each row's name and price, and no more or fewer rows
--- than config.lua has. Its mod slots and ids are config.lua's: a new part needs code anyway.
local function priceList(key, label, help)
    local n = #(Config[key] or {})
    return {
        key = key, type = 'records', minItems = n, maxItems = n, label = label, help = help,
        fields = {
            { key = 'name', type = 'string', maxLen = 40, label = 'Name' },
            { key = 'price', type = 'int', min = 0, max = 10000000, unit = '$', label = 'Price' },
        },
    }
end

-- The rows of shared/power.lua and shared/ecu.lua that are on the page: the ones with a label.
local power = {}
for _, rows in ipairs({ PowerTurbo.rows, PowerNitrous.rows, Ecu.rows }) do
    for _, r in ipairs(rows) do
        if r.label then power[#power + 1] = r end
    end
end

Whip.configPage({ label = 'Autos', groups = {
    { label = 'The shop', settings = {
        { key = 'Shop.label', type = 'string', maxLen = 30, label = 'Name', help = 'On the map and the F1 wheel.' },
        { key = 'Shop.coords', type = 'vec3', here = true, limits = WORLD, label = 'Floor',
          help = 'The middle of the car lift. A driver on it opens the shop.' },
        { key = 'Blip.show', type = 'bool', label = 'Shop on the map' },
        { key = 'WhoCanModify', type = 'enum', label = 'Who can modify a car',
          options = {
              { value = 'anyone', label = 'Anyone can modify any vehicle' },
              { value = 'ownerTuning', label = 'Only owners can modify performance and tuning' },
              { value = 'owner', label = 'Only owners can modify at all' },
          },
          help = 'Anyone can still repair it. A car nobody owns is open to whoever drives it.' },
    } },
    { label = 'Prices', settings = {
        { key = 'Tuning', type = 'record', label = 'Tuning',
          help = 'Stance, handling and drivetrain are bought once per car, then adjusted free.',
          fields = {
              { key = 'EngineSwapPrice', type = 'int', min = 0, max = 10000000, unit = '$', label = 'Engine swap' },
              { key = 'StancePrice', type = 'int', min = 0, max = 10000000, unit = '$', label = 'Stance' },
              { key = 'SetupPrice', type = 'int', min = 0, max = 10000000, unit = '$', label = 'Handling setup' },
              { key = 'DrivetrainPrice', type = 'int', min = 0, max = 10000000, unit = '$', label = 'Drivetrain' },
          } },
        price('Ecu.Price', 'ECU', 'Tuning it on a dyno after is free.'),
        priceList('Cosmetics', 'Body parts'),
        priceList('Wheels', 'Wheels'),
        priceList('Performance', 'Performance parts', 'The price of each level.'),
        priceList('Toggles', 'On / off parts', 'Turbo, tyre smoke and xenon lights.'),
        price('TyreSmokeColours.colourPrice', 'Tyre smoke colour', 'On a car that already has tyre smoke.'),
        price('XenonColours.colourPrice', 'Xenon colour', 'On a car that already has xenons.'),
        price('WindowTints.price', 'Window tint', 'Stock is free.'),
        price('Neon.price', 'Neon kit', 'Cars only. Off is free.'),
        price('Neon.colourPrice', 'Neon colour'),
        price('Extras.price', 'Extra switch', 'Each extra switched on or off: light bars, roof racks.'),
        priceList('PaintTargets', 'Paint', 'Each part of the car.'),
        priceList('PaintExtras', 'Livery'),
        priceList('Services', 'Services'),
    } },
    -- The turbo, nitrous and ECU rows, with their limits, are in shared/power.lua and shared/ecu.lua.
    { label = 'Power', settings = power },
    { label = 'Driving', settings = {
        { key = 'TopSpeedBonusMph', type = 'number', min = 0, max = 200, unit = 'mph', label = 'Top speed bonus',
          help = 'Every car, through longer gears: it still needs the power. 0: off.' },
        { key = 'RealisticShifting', type = 'bool', label = 'Realistic shifting',
          help = 'Every car on the server: stock gearboxes shift slowly, and each upgrade makes them quicker.' },
        { key = 'Gearbox.Enabled', type = 'bool', label = 'Gearbox computer',
          help = 'Changes gear like a real automatic. Controller only.' },
    } },
    { label = 'Dyno', settings = {
        { key = 'Dyno.Stands', type = 'bool', label = 'Dynos in the shop' },
        { key = 'Dyno.Place1', type = 'vec4', here = true, limits = PLACE, label = 'Dyno 1',
          help = 'Stand in the middle of the bed, facing the way a car on it faces, and press Here.' },
        { key = 'Dyno.Place2', type = 'vec4', here = true, limits = PLACE, label = 'Dyno 2' },
        { key = 'Dyno.Place3', type = 'vec4', here = true, limits = PLACE, label = 'Dyno 3' },
    } },
} })
