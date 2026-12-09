-- ============================================
-- whip_autos — starting and stopping a dyno run, and its settings (client)
-- ============================================
-- Two ways, both whip_core actions:
--   * The F1 wheel, in a car at a dyno: Start Dyno Run, or Stop Dyno Run while a run goes on that car.
--   * The red button on each dyno's screen stand (its emergency stop), for anyone at it: Start Dyno Run on the car on
--     the dyno, which nobody need sit in (its key in the ignition; this game then runs it: client/dyno.lua, opts.empty),
--     or Stop Dyno Run on whatever run is on it, whoever runs it and whoever owns the car (server/dyno.lua asks the
--     game running it to stop it).
-- Each dyno is on its own: a player may have runs going on several at once (one car to each), and starting or stopping
-- one never touches another. Stop is a pull's end: the roller runs down, the engine is revved on the way down, the run
-- ends by itself, and the screen says it is incomplete.
-- Both also have Dyno Settings: the dyno's own (server/dyno.lua keeps them), the same for whoever starts a run on it.

local START, STOP, SETTINGS = 'Start Dyno Run', 'Stop Dyno Run', 'Dyno Settings'

-- The red button in the stand's own space (whip_dyno_screen faces -Y): the top of its cap, and which way it faces.
-- The prompt is a sign just off the cap, facing whoever stands at the stand (180: the stand's back to its front).
local BUTTON = vector3(0.0, 0.058, 1.14)
local BUTTON_FACES = vector3(0.0, -1.0, 0.0)
local PROMPT_AT = BUTTON + BUTTON_FACES * 0.03
local PROMPT_HEADING = 180.0
local SEEN_FROM, USABLE_FROM = 3.5, 1.0      -- metres: seen from as far as a fuel pump, used from closer

--- Is a run going on this bed, on this game's word: its own (starting or under way) or another game's?
---@param b table
---@return boolean
local function busy(b)
    return DynoRig.on(b.key) or DynoLive.busy(b.key)
end

--- The red button: start a run on the car on the dyno, or stop the run on it. Only this dyno matters: any other run,
--- this player's included, goes on.
---@async
local function pressButton(ctx)
    local b = ctx.entity and DynoBay.ofScreen(ctx.entity)
    if not b then return ctx.refuse('This dyno is not ready') end
    if busy(b) then
        if DynoRig.on(b.key) then
            -- this game runs it; still being started, it cannot be stopped yet
            if not DynoRig.cut(b.key) then ctx.refuse('The run is starting') end
        elseif b.place then
            TriggerServerEvent('whip_autos:server:dynoStop', b.place)   -- another game runs it: the server asks it
        end
        return
    end
    local veh = DynoBay.carOn(b)
    if not veh then return ctx.refuse('There\'s no car on the dyno') end
    local atWheel = GetPedInVehicleSeat(veh, -1)
    if atWheel ~= 0 and atWheel ~= PlayerPedId() then
        return ctx.refuse('Someone is at the wheel: they start it from their F1 wheel')
    end
    local run, why = DynoRig.start(veh, { empty = atWheel == 0 })
    if not run then ctx.refuse(tostring(why)) end
end

--- The F1 wheel in a car: start a run on the dyno it is at, or stop the run on this car.
---@async
local function wheelSelect(ctx)
    if DynoRig.driving() then
        DynoRig.cutDriving()
        return
    end
    local veh = AutosDrivenCar()
    if not veh then return ctx.refuse('Drive the car onto the dyno') end
    local run, why = DynoRig.start(veh)
    if not run then ctx.refuse(tostring(why)) end
end

--- A dyno's settings, changed: its form, filled with what it has now, and the server told (it tells every game).
--- Only the shop's dynos have them.
---@async
local function changeSettings(ctx, b)
    if not (b and b.place) then return ctx.refuse('Only the shop\'s dynos have settings') end
    local now = DynoLive.settingsOf(b.place)
    local values = Whip.core:Input(SETTINGS, {
        { label = 'Build boost', type = 'checkbox', default = now.buildBoost },
        { label = 'Auto nitrous from rpm (0: off)', type = 'number', default = now.nosRpm, min = 0, max = Dyno.MOST_NOS_RPM },
    })
    if type(values) ~= 'table' then return end      -- closed, or another screen had the player
    local build = values[1] == true or values[1] == 'true' or values[1] == 1
    local nos = math.max(0, math.min(Dyno.MOST_NOS_RPM, math.floor(tonumber(values[2]) or 0)))
    TriggerServerEvent('whip_autos:server:dynoSettings', b.place, build, nos)
end

--- An action added, or F8 told why not.
local function add(def)
    local id, why = Whip.core:AddAction(def)
    if not id then print(('[whip_autos] the dyno\'s %s could not be added: %s'):format(def.id, tostring(why))) end
end

--- The bed of the shop's dyno the driven car is at, or nil.
local function drivenAtDyno()
    local veh = AutosDrivenCar()
    local b = veh and DynoBay.at(veh)
    return b and b.place and b or nil
end

Whip.register(function()
    add({
        id = 'dyno_button',
        at = { model = DynoBed.SCREEN.model, offset = PROMPT_AT, heading = PROMPT_HEADING },
        seeFrom = SEEN_FROM,
        reach = USABLE_FROM,
        label = 'Dyno',
        icon = 'power',
        canInteract = function(ctx) return ctx.entity ~= nil and DynoBay.ofScreen(ctx.entity) ~= nil end,
        options = {
            {
                id = 'run',
                label = function(ctx)
                    local b = ctx.entity and DynoBay.ofScreen(ctx.entity)
                    return (b and busy(b)) and STOP or START
                end,
                icon = 'power',
                press = { offset = BUTTON, normal = BUTTON_FACES },     -- the hand goes out to the button
                onSelect = pressButton,
            },
            {
                id = 'settings',
                label = SETTINGS,
                icon = 'settings',
                onSelect = function(ctx) changeSettings(ctx, ctx.entity and DynoBay.ofScreen(ctx.entity)) end,
            },
        },
    })

    add({
        id = 'dyno_wheel',
        at = { radial = true },
        label = function() return DynoRig.driving() and STOP or START end,
        description = function() return DynoRig.driving() and 'End the pull: the roller runs down' or 'Run the car on this dyno' end,
        icon = 'power',
        require = { vehicle = 'in' },
        -- the driver, at a dyno, or with a run going on their car
        canInteract = function()
            if DynoRig.driving() then return true end
            local veh = AutosDrivenCar()
            return veh ~= nil and DynoBay.at(veh) ~= nil
        end,
        onSelect = wheelSelect,
    })

    add({
        id = 'dyno_wheel_settings',
        at = { radial = true },
        label = SETTINGS,
        description = 'Build boost and auto nitrous',
        icon = 'settings',
        require = { vehicle = 'in' },
        canInteract = function() return not DynoRig.driving() and drivenAtDyno() ~= nil end,
        onSelect = function(ctx) changeSettings(ctx, drivenAtDyno()) end,
    })
end)
