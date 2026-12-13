-- ============================================
-- whip_autos — the settings page in /whip
-- ============================================
-- What an owner changes, on a page in /whip → Settings → Autos (Whip.configPage, whip_core's helper):
-- config.lua is the default, what an admin saves there wins, and it is written into Config on both
-- sides, so the rest of autos keeps reading Config. The groups follow the shop's shelves, and the shop
-- shows beside them as players see it, each edit in it before it is applied (html/settings.html,
-- html/js/preview.js). Everything else (the camera, the shelves, the parts' mod slots, the turbo's and
-- the gearbox's figures) is config.lua's alone. What autos works out from Config at load is rebuilt
-- beside it, with Whip.onConfigChanged.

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

--- A row of shared/power.lua's or shared/ecu.lua's by its key: the setting and the limits its value is read within.
local function powerRow(rows, key)
    for _, r in ipairs(rows) do
        if r.key == key then return r end
    end
    error('no settings row ' .. key)
end

--- Config's value at a path ('Tuning.Stance.Height'), or nil.
local function configAt(path)
    local t = Config
    for part in path:gmatch('[^%.]+') do
        if type(t) ~= 'table' then return nil end
        t = t[part]
    end
    return t
end

local function onStep(x, step)
    local q = x / step
    return math.abs(q - math.floor(q + 0.5)) < 1e-6
end

--- How far one of Whiplash's sliders goes (Config.Tuning.Stance.Height = { min, max, step }), as its two ends: two
--- fields of the record at `base`, which the panel draws as one line (their `pair`). shared/tuning.lua clamps a value
--- then snaps it to a whole step (config.lua's), so both ends must be whole steps, and `neutral` (no change: 0, or
--- 100 %) one inside them, or every car would be moved off it.
local function ends(base, sub, label, unit, lo, hi, neutral)
    local path = base .. '.' .. sub
    local step = (configAt(path) or {}).step or 1
    local function cross(get)
        local min, max = get(path .. '.min'), get(path .. '.max')
        if min >= max then return false, label .. ': the lowest must be below the highest' end
        if not (onStep(min, step) and onStep(max, step)) then
            return false, ('%s: the lowest and highest must be whole steps of %s'):format(label, tostring(step))
        end
        if neutral < min or neutral > max or not onStep(neutral, step) then
            return false, ('%s: %s (no change) must be in the range, on a whole step'):format(label, tostring(neutral))
        end
        return true
    end
    local function field(endOf)
        return { key = sub .. '.' .. endOf, type = 'number', min = lo, max = hi, step = step, unit = unit,
                 label = label .. (endOf == 'min' and ': lowest' or ': highest'), pair = sub, pairLabel = label,
                 endOf = endOf, neutral = neutral, cross = cross }
    end
    return { field('min'), field('max') }
end

--- Fields one after another, as one list.
local function fields(...)
    local out = {}
    for _, list in ipairs({ ... }) do
        for _, f in ipairs(list) do out[#out + 1] = f end
    end
    return out
end

--- A dyno's stand placed on its own stays within STAND_MOST metres of its dyno: one across the hall still works its
--- dyno (server/dyno.lua's reach takes the nearer of the two), but one further than its screen is drawn from would not.
local STAND_MOST = 20.0
local function standsNear(get)
    for i, row in ipairs(get('Dyno.Places') or {}) do
        local a, s = type(row) == 'table' and row.at, type(row) == 'table' and row.stand
        if a and s then
            local dx, dy, dz = s.x - a.x, s.y - a.y, s.z - a.z
            if math.sqrt(dx * dx + dy * dy + dz * dz) > STAND_MOST then
                return false, ('Dyno %d: its stand is more than %d m from it'):format(i, STAND_MOST)
            end
        end
    end
    return true
end

--- GTA's vehicle classes as the shop's engine list groups them, in its order (html/js/app.js CLASS_ORDER).
local ENGINE_CLASSES = {
    { value = 7, label = 'Super' }, { value = 6, label = 'Sports' }, { value = 5, label = 'Sports Classics' },
    { value = 4, label = 'Muscle' }, { value = 3, label = 'Coupes' }, { value = 1, label = 'Sedans' },
    { value = 0, label = 'Compacts' }, { value = 2, label = 'SUVs' }, { value = 9, label = 'Off-road' },
    { value = 8, label = 'Motorcycles' }, { value = 22, label = 'Open Wheel' }, { value = 12, label = 'Vans' },
    { value = 11, label = 'Utility' }, { value = 10, label = 'Industrial' }, { value = 20, label = 'Commercial' },
    { value = 17, label = 'Service' }, { value = 18, label = 'Emergency' }, { value = 19, label = 'Military' },
    { value = 14, label = 'Boats' }, { value = 15, label = 'Helicopters' }, { value = 16, label = 'Planes' },
}
local CLASS = { type = 'int', min = 0, max = 22 }

Whip.configPage({ label = 'Autos', preview = 'html/settings.html', groups = {
    { id = 'shop', label = 'The shop', settings = {
        { key = 'Shop.label', type = 'string', maxLen = 30, label = 'Name', help = 'On the map and the F1 wheel.' },
        { key = 'Shop.coords', type = 'vec3', here = true, limits = WORLD, label = 'Floor',
          help = 'The middle of the car lift. A driver on it opens the shop.' },
        { key = 'Shop.heading', type = 'number', min = 0, max = 360, step = 1, label = 'Floor heading',
          help = 'The way a car on the lift faces. The mark on the ground follows it.' },
        { key = 'Blip.show', type = 'bool', label = 'Shop on the map' },
        { key = 'WhoCanModify', type = 'enum', label = 'Who can modify a car',
          options = {
              { value = 'anyone', label = 'Anyone can modify any vehicle' },
              { value = 'ownerTuning', label = 'Only owners can modify performance and tuning' },
              { value = 'owner', label = 'Only owners can modify at all' },
          },
          help = 'Anyone can still repair it. A car nobody owns is open to whoever drives it.' },
        priceList('Services', 'Services', 'On the counter, beside Customise.'),
    } },
    { id = 'cosmetics', label = 'Cosmetics', settings = {
        priceList('Cosmetics', 'Body parts', 'A part the car has none of is not shown.'),
        price('WindowTints.price', 'Window tint', 'Stock is free.'),
        price('Neon.price', 'Neon kit', 'Cars only. Off is free.'),
        price('Neon.colourPrice', 'Neon colour'),
        price('Extras.price', 'Extra switch', 'On the Extras shelf, on cars that have extras.'),
    } },
    { id = 'wheels', label = 'Wheels', settings = {
        priceList('Wheels', 'Wheels', 'A rim from any range. Rear Wheels: a motorbike\'s.'),
        price('TyreSmokeColours.colourPrice', 'Tyre smoke colour',
              'On a car that already has tyre smoke. Fitting it is its On / off parts price, under Performance.'),
    } },
    { id = 'performance', label = 'Performance', settings = {
        priceList('Performance', 'Performance parts', 'The price of each level.'),
        priceList('Toggles', 'On / off parts', 'The turbo, tyre smoke (on the Wheels shelf) and xenon lights.'),
        price('XenonColours.colourPrice', 'Xenon colour', 'On a car that already has xenons.'),
        powerRow(PowerTurbo.rows, 'Turbo.TorquePerPsi'),
        powerRow(PowerNitrous.rows, 'Nitrous.Torque'),
        powerRow(PowerNitrous.rows, 'Nitrous.BottleSeconds'),
    } },
    { id = 'paints', label = 'Paints', settings = {
        priceList('PaintTargets', 'Paint', 'Each part of the car.'),
        priceList('PaintExtras', 'Livery'),
    } },
    { id = 'tuning', label = 'Tuning', settings = {
        price('Tuning.EngineSwapPrice', 'Engine swap', 'Each swap.'),
        -- The engines, ticked when the shop offers them; a type switched off or marked sound only is drawn in the same
        -- row. The list is the server's (engines.json), asked each time the page opens.
        { key = 'Tuning.HiddenEngines', type = 'list', maxItems = 2000, widget = 'checklist', label = 'Engines offered',
          item = { type = 'string', maxLen = 40, pattern = '^[%w_%-]+$', patternWhy = 'is a model name' },
          help = 'Untick an engine to leave it out of swaps, or switch a whole type off. Sound only: a swap changes '
              .. 'the sound, not the power.',
          choiceGroups = ENGINE_CLASSES, groupSwitch = 'Tuning.HiddenEngineClasses',
          groupMark = { path = 'Tuning.SoundOnlyEngineClasses', label = 'Sound only' },
          choices = IsDuplicityVersion() and function() return Engines.choices() end or nil },
        { key = 'Tuning.HiddenEngineClasses', type = 'list', item = CLASS, maxItems = 23,
          label = 'Engine types left out' },
        { key = 'Tuning.SoundOnlyEngineClasses', type = 'list', item = CLASS, maxItems = 23,
          label = 'Engine types that swap the sound only' },
        price('Tuning.StancePrice', 'Stance', 'Once per car; adjusting it after is free.'),
        { key = 'Tuning.Stance', type = 'record', label = 'How far the stance sliders go',
          help = 'Each end a whole step of its slider, with no change (0, or 100%) inside.',
          fields = fields(
              ends('Tuning.Stance', 'Height', 'Ride height', 'cm', -50, 50, 0),
              ends('Tuning.Stance', 'Track', 'Track', 'cm', -30, 30, 0),
              ends('Tuning.Stance', 'Camber', 'Camber', '°', -30, 30, 0),
              ends('Tuning.Stance', 'Width', 'Wheel width', '%', 30, 300, 100),
              ends('Tuning.Stance', 'Size', 'Wheel size', '%', 30, 400, 100)
          ) },
        price('Tuning.SetupPrice', 'Handling', 'Once per car; adjusting it after is free.'),
        { key = 'Tuning.Setup', type = 'record', label = 'How far the handling sliders go',
          help = 'Against the car\'s own (100%).',
          fields = fields(
              ends('Tuning.Setup', 'Springs', 'Springs', '%', 5, 500, 100),
              ends('Tuning.Setup', 'Dampers', 'Dampers', '%', 5, 500, 100),
              ends('Tuning.Setup', 'AntiRoll', 'Anti-roll', '%', 0, 500, 100),
              ends('Tuning.Setup', 'Steering', 'Steering lock', '%', 20, 300, 100),
              ends('Tuning.Setup', 'Grip', 'Grip', '%', 20, 300, 100),
              ends('Tuning.Setup', 'Handbrake', 'Handbrake', '%', 5, 500, 100)
          ) },
        price('Tuning.DrivetrainPrice', 'Drivetrain', 'Once per car; adjusting it after is free.'),
        { key = 'Tuning.Drive', type = 'record', label = 'How far the AWD split goes',
          fields = ends('Tuning.Drive', 'Split', 'AWD front share', '%', 1, 99, 50) },
        price('Ecu.Price', 'ECU', 'Tuning it on a dyno after is free.'),
        powerRow(Ecu.rows, 'Ecu.Points'),
    } },
    -- No shelf of the shop shows these: their settings take the page's width.
    { id = 'driving', label = 'Driving', preview = false, settings = {
        { key = 'TopSpeedBonusMph', type = 'number', min = 0, max = 200, unit = 'mph', label = 'Top speed bonus',
          help = 'Every car on the server, through longer gears: it still needs the power. 0: off.' },
        { key = 'RealisticShifting', type = 'bool', label = 'Realistic shifting',
          help = 'Every car on the server: stock gearboxes shift slowly, and each upgrade makes them quicker.' },
        { key = 'Gearbox.Enabled', type = 'bool', label = 'Gearbox computer',
          help = 'Changes gear like a real automatic. Controller only.' },
    } },
    { id = 'dyno', label = 'Dyno', preview = false, settings = {
        { key = 'Dyno.Stands', type = 'bool', label = 'Dynos in the shop' },
        -- Each dyno placed in the world from a free camera, as the furnisher does: a see-through dyno (its bed, ramps
        -- and stand) moved with arrows and turned with a ring (whip_core PlacePoint, `fly`). Its stand is placed apart
        -- (Tab), starting in front of the bed, and kept in the row's `stand` (DynoBed.standOf; empty: in front).
        { key = 'Dyno.Places', type = 'records', minItems = 0, maxItems = DynoBed.MOST, rowLabel = 'Dyno',
          addLabel = 'Add a dyno', addPlaces = true, label = 'Dynos', cross = standsNear,
          help = 'Add a dyno to place it: fly to the spot, then drag the arrows and turn the ring. Tab switches '
              .. 'between the dyno and its stand.',
          fields = {
              { key = 'at', type = 'vec4', here = true, limits = PLACE, label = 'Where',
                place = { model = DynoBed.MODEL, fly = true, parts = {
                    { model = DynoBed.RAMPS },
                    { model = DynoBed.SCREEN.model, x = DynoBed.STAND_AT[1], y = DynoBed.STAND_AT[2],
                      id = 'stand', own = true, label = 'Stand', field = 'stand' },
                } } },
              { key = 'stand', type = 'vec4', nullable = true, here = true, limits = PLACE, label = 'Stand',
                place = { model = DynoBed.SCREEN.model, fly = true } },
          } },
    } },
} })
