-- ============================================
-- whip_autos — starting and stopping a dyno run (client)
-- ============================================
-- Two ways, both whip_core actions:
--   * The F1 wheel, in a car at a dyno: Start Dyno Run, or Stop Dyno Run while a run goes on that car.
-- Each dyno is on its own: a player may have runs going on several at once (one car to each), and starting or stopping
-- one never touches another.
--   * The red button on each dyno's screen stand (its emergency stop), for anyone at it: Start Dyno Run on the car on
--     the dyno, which nobody need sit in (its key in the ignition; this game then runs it: client/dyno.lua, opts.empty),
--     or Stop Dyno Run on whatever run is on it, whoever runs it and whoever owns the car (server/dyno.lua asks the
--     game running it to stop it).
-- Stop is a pull's end: the roller runs down, the engine is revved on the way down, the run ends by itself, and the
-- screen says it is incomplete.

local START, STOP = 'Start Dyno Run', 'Stop Dyno Run'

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

--- An action added, or F8 told why not.
local function add(def)
    local id, why = Whip.core:AddAction(def)
    if not id then print(('[whip_autos] the dyno\'s %s could not be added: %s'):format(def.id, tostring(why))) end
end

Whip.register(function()
    add({
        id = 'dyno_button',
        at = { model = DynoBed.SCREEN.model, offset = PROMPT_AT, heading = PROMPT_HEADING },
        seeFrom = SEEN_FROM,
        reach = USABLE_FROM,
        press = { offset = BUTTON, normal = BUTTON_FACES },     -- the hand goes out to the button
        label = function(ctx)
            local b = ctx.entity and DynoBay.ofScreen(ctx.entity)
            return (b and busy(b)) and STOP or START
        end,
        icon = 'power',
        canInteract = function(ctx) return ctx.entity ~= nil and DynoBay.ofScreen(ctx.entity) ~= nil end,
        onSelect = pressButton,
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
end)
