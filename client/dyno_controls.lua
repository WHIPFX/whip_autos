-- ============================================
-- whip_autos — starting and stopping a dyno run, and its settings (client)
-- ============================================
-- The red button on each dyno's screen stand (its emergency stop), a whip_core action for anyone at it: Start Dyno Run
-- on the car on the dyno, which nobody may sit at the wheel of (its key in the ignition; this game then runs it:
-- client/dyno.lua, opts.empty), or Stop Dyno Run on whatever run is on it, whoever runs it and whoever owns the car
-- (server/dyno.lua asks the game running it to stop it).
-- Each dyno is on its own: a player may have runs going on several at once (one car to each), and starting or stopping
-- one never touches another. Stop is a pull's end: the roller runs down, the engine is revved on the way down, the run
-- ends by itself, and the screen says it is incomplete.
-- The button also ties the car on the dyno down, or lets it go (client/dyno_tie.lua): a car run without its straps
-- may wobble, and come off the rollers if the run is not stopped in time.
-- And Tune ECU, while the car on the dyno has an ECU: the stand's screen becomes the ECU program (client/dyno_ecu.lua).
-- A run started here is at work on its button from the press to its end (whip_core's `working`, shown to every player
-- near it): Starting run, then Running, its ring filling as the roller speeds up to the limiter (the road run: to its
-- last mark), then Stopping run once it is cut short, and how it went. E held on Running stops it, for anyone at the
-- dyno (`onCancel` with `anyoneCancels`: their game asks the server, which tells the game that runs it). A run started
-- from the ECU program, or one this game sees no work for, is stopped by a press of Stop Dyno Run, as before.
-- Tying down and letting go take a moment too: that option is at work meanwhile. Each keeps the other back (`blocks`:
-- no straps on or off while a run goes, and no run while they go on or off), then flashes how it went. Tune ECU and
-- the settings can still be used meanwhile.
-- The button also has Dyno Settings, a page of the prompt itself: the dyno's own (server/dyno.lua keeps them), the same
-- for whoever starts a run on it. The road run (0-30, 0-60 and 0-100 mph in place of the power pull) and build boost
-- are pressed on or off; the auto nitrous rpm is typed into its row, as a speaker's volume is (ctx.beginInput).

local START, STOP, SETTINGS = 'Start Dyno Run', 'Stop Dyno Run', 'Dyno Settings'
local TIE, RELEASE = 'Tie Down Vehicle', 'Release Vehicle'
local TUNE = 'Tune ECU'
-- What the button says while it works (whip_core's `working`), and how it went.
local STARTING, RUNNING, RUNNING_DOWN = 'Starting run', 'Running', 'Running down'
local STOPPING, STOPPED = 'Stopping run', 'Run stopped'
local EMERGENCY, CAME_OFF = 'Emergency stop', 'Came off the rollers'
local FINISHED, ENDED = 'Run complete', 'Run ended'
local RUN_LOOK_MS = 100          -- how often a run at work on the button is looked at, for its words and its ring
local TYING, TIED = 'Tying down', 'Tied down'
local RELEASING, RELEASED = 'Releasing', 'Released'
local RELEASE_WAIT_MS = 3000     -- the most letting go is waited on: the straps let out (0.6 s), then taken off
local STOP_WAIT_MS = 15000       -- the most a stopped run is waited on: the roller runs down, then the run ends

-- The red button in the stand's own space (whip_dyno_screen faces -Y): the top of its cap, and which way it faces.
-- The prompt is a sign just off the cap, facing whoever stands at the stand (180: the stand's back to its front).
local BUTTON = vector3(0.0, 0.058, 1.14)
local BUTTON_FACES = vector3(0.0, -1.0, 0.0)
local PROMPT_AT = BUTTON + BUTTON_FACES * 0.03
local PROMPT_HEADING = 180.0
local SEEN_FROM, USABLE_FROM = 3.5, 1.0      -- metres: seen from as far as a fuel pump, used from closer

DynoControls = {}

--- The bed whose screen stand the prompt is on, or nil.
---@return table|nil bed
local function bedOf(ctx)
    return ctx.entity and DynoBay.ofScreen(ctx.entity) or nil
end

--- Is the prompt on the stand of one of the shop's dynos? A bed stood by /whiplashdyno has no straps and no settings.
---@return boolean
local function atShopDyno(ctx)
    local b = bedOf(ctx)
    return b ~= nil and b.place ~= nil
end

--- How far a run has got, 0 to 1, for its ring: the roller's speed against its speed on the limiter (where a pull ends),
--- or the road run's against its last mark.
---@param run table  DynoRig.start's
---@return number
local function runShare(run)
    local now = run.now
    if run.mode == 'road' then
        return math.min(1.0, (tonumber(now.mph) or 0.0) / Dyno.ROAD_MARKS[#Dyno.ROAD_MARKS])
    end
    return math.max(0.0, math.min(1.0, tonumber(now.roll) or 0.0))
end

--- What a run at work on the button says now: Starting run until it is down on the rollers, Running while the engine
--- drives the roller, then Stopping run for one cut short, Running down for one played out, Emergency stop for a car off
--- the rollers.
---@return string text, boolean driving
local function runWords(run)
    if (run.count or 0) == 0 then return STARTING, false end
    local phase = run.now.phase
    if phase == Dyno.CRASH then return EMERGENCY, false end
    if phase == Dyno.COAST then return run.cut and STOPPING or RUNNING_DOWN, false end
    return RUNNING, true
end

--- A run started from the button, at work on it to its end: its words and its ring kept current (shown to the players
--- near it too), cut short once the player cancels (one still starting, as soon as it holds the car), then how it went.
---@async
local function watchRun(ctx, b, veh, run, ended)
    local said, share = STARTING, nil      -- pressButton said Starting run (a cancel since says Cancelling: kept)
    while not ended.how and not b.gone and DynoRig.has(veh) do
        if ctx.isCancelled() and not ended.cut then ended.cut = DynoRig.cut(b.key) end
        local text, driving = runWords(run)
        if text ~= said then
            said = text
            ctx.working(text)
        end
        local p = driving and runShare(run) or nil
        if p ~= share and (p == nil or share == nil or math.abs(p - share) >= 0.01) then
            share = p
            ctx.progress(p)
        end
        Wait(RUN_LOOK_MS)
    end
    if not ended.how then return end            -- the dyno went from under it: nothing to say
    if run.crash then return ctx.fail(CAME_OFF) end
    if run.cut then return ctx.succeed(STOPPED) end
    if ended.how == 'finished' then return ctx.succeed(FINISHED) end
    ctx.fail((ended.why and ended.why ~= '') and ended.why or ENDED)
end

--- E held on a run at work on the button stops it (`onCancel`), for anyone at the dyno (`anyoneCancels`): the run this
--- game runs is cut short here (pressButton's wait cuts one still starting), another game's by the server asking it.
local function stopRun(ctx)
    local b = bedOf(ctx)
    if not b then return end
    if DynoRig.on(b.key) then
        DynoRig.cut(b.key)
    elseif b.place then
        TriggerServerEvent('whip_autos:server:dynoStop', b.place)
    end
end

--- The red button: start a run on the car on the dyno, or stop the run on it. Only this dyno matters: any other run,
--- this player's included, goes on.
---@async
local function pressButton(ctx)
    local b = bedOf(ctx)
    if not b then return ctx.refuse('This dyno is not ready') end
    if DynoRig.busy(b.key) then
        -- at work until the run has run down and ended, here or on the game that runs it
        ctx.working(STOPPING)
        if DynoRig.on(b.key) then
            -- this game runs it: cut short, unless it is stopped already (running down) or still being started (one
            -- starting holds no car yet, and is not on the dyno's screen)
            if not DynoRig.cut(b.key) then
                local veh = DynoBay.carOn(b)
                local held = (veh ~= nil and DynoRig.has(veh)) or DynoLive.busy(b.key)
                return ctx.refuse(held and 'The run is stopping' or 'The run is starting')
            end
        elseif b.place then
            TriggerServerEvent('whip_autos:server:dynoStop', b.place)   -- another game runs it: the server asks it
        else
            return
        end
        local untilAt = GetGameTimer() + STOP_WAIT_MS
        while DynoRig.busy(b.key) and not b.gone and GetGameTimer() < untilAt do Wait(100) end
        if not DynoRig.busy(b.key) then ctx.succeed(STOPPED) end
        return
    end
    local veh = DynoBay.carOn(b)
    if not veh then return ctx.refuse('There\'s no car on the dyno') end
    -- at work from here to the run's end (watchRun)
    ctx.working(STARTING)
    local ended = {}        -- how: 'finished' or 'ended', and why; cut: cut short once cancelled
    local run, why = DynoRig.start(veh, {
        empty = true,
        onEnd = function(_, finished, endWhy) ended.how, ended.why = finished and 'finished' or 'ended', endWhy end,
    })     -- refused with someone at the wheel: Dyno.SEAT_TAKEN
    if not run then return ctx.refuse(tostring(why)) end
    watchRun(ctx, b, veh, run, ended)
end

--- Is the car on this stand's dyno tied down (and not being let go)?
---@return boolean
local function tiedAt(ctx)
    local b = bedOf(ctx)
    local t = b and DynoTie.of(b.key)
    return t ~= nil and t.state ~= 'releasing'
end

--- What the tie down says while it works: tying down, or letting go.
---@return string
local function tieWorking(ctx)
    return tiedAt(ctx) and RELEASING or TYING
end

--- The stand's tie down: the car on the dyno tied down onto the rollers, or let go. The prompt is at work meanwhile
--- (`working`, tieWorking): tying, until the server has put the straps on; letting go, until it has taken them off.
---@async
local function pressTie(ctx)
    local b = bedOf(ctx)
    if not b then return ctx.refuse('This dyno is not ready') end
    if not tiedAt(ctx) then
        local ok, why = DynoTie.tie(b)
        if not ok then return ctx.refuse(tostring(why)) end
        return ctx.succeed(TIED)
    end
    local ok, why = DynoTie.release(b)
    if not ok then return ctx.refuse(tostring(why)) end
    -- the straps are let out, then taken off: the server says so, and the tie is gone from this game
    local untilAt = GetGameTimer() + RELEASE_WAIT_MS
    while DynoTie.of(b.key) and not b.gone and GetGameTimer() < untilAt do Wait(100) end
    if not DynoTie.of(b.key) then ctx.succeed(RELEASED) end
end

--- Does the car on this stand's dyno have an ECU to tune (client/dyno_ecu.lua)?
---@return boolean
local function ecuAt(ctx)
    local b = bedOf(ctx)
    local veh = b and b.place and DynoBay.carOn(b)
    if not veh then return false end
    local tune = Whip.core:GetVehicleData({ entity = veh }, ECU_KEY)   -- a local first: nil arrives as no value
    return ShopHasEcu(tune)
end

--- The stand's ECU program, on the car on its dyno.
---@async
local function pressTune(ctx)
    local b = bedOf(ctx)
    if not b then return ctx.refuse('This dyno is not ready') end
    local ok, why = DynoEcu.open(b)
    if not ok then ctx.refuse(tostring(why)) end
end

-- ============================================
-- Dyno Settings, a page of the button's prompt
-- ============================================

local settings = {}     -- [place] = { buildBoost, nosRpm, road }, for the runs to come, as the server last said

local function keepSettings(place, s)
    if not DynoBed.PLACE[place] or type(s) ~= 'table' then return end
    settings[place] = Dyno.cleanSettings(s)
end

RegisterNetEvent('whip_autos:client:dynoSettings', keepSettings)

--- Every dyno's settings, from the server's list (whip_autos:dynoRuns, client/dyno_live.lua).
---@param list table|nil  [place] = its settings
function DynoControls.set(list)
    if type(list) ~= 'table' then return end
    for _, place in ipairs(DynoBed.KEYS) do keepSettings(place, list[place]) end
end

--- The dyno at `place`'s settings now.
---@return table settings  { buildBoost, nosRpm (0: off), road }
local function settingsOf(place)
    return settings[place] or Dyno.NO_SETTINGS
end

--- The shop's dyno whose stand the prompt is on, and its settings now; nil for a stand of none.
---@return table|nil bed, table|nil settings
local function settingsAt(ctx)
    local b = bedOf(ctx)
    if not (b and b.place) then return nil, nil end
    return b, settingsOf(b.place)
end

--- The dyno's settings, as the server is to keep them (it tells every game, these rows' labels with them).
local function saveSettings(b, buildBoost, nosRpm, road)
    TriggerServerEvent('whip_autos:server:dynoSettings', b.place, buildBoost == true,
        math.max(0, math.min(Dyno.MOST_NOS_RPM, math.floor(nosRpm))), road == true)
end

--- An rpm with its thousands marked, as the shop writes a price (without its $).
local function rpmText(rpm) return ShopGoal.money(rpm):sub(2) end

--- The rows of the settings page: the road run and build boost pressed on or off, and the auto nitrous rpm typed into
--- its row.
local SETTINGS_PAGE = {
    {
        id = 'road', icon = 'timer', stay = true,
        label = function(ctx)
            local _, s = settingsAt(ctx)
            return 'Road run  ' .. ((s and s.road) and 'On' or 'Off')
        end,
        onSelect = function(ctx)
            local b, s = settingsAt(ctx)
            if not (b and s) then return ctx.refuse('Only the shop\'s dynos have settings') end
            saveSettings(b, s.buildBoost, s.nosRpm, not s.road)
        end,
    },
    {
        id = 'build', icon = 'turbo', stay = true,
        label = function(ctx)
            local _, s = settingsAt(ctx)
            return 'Build boost  ' .. ((s and s.buildBoost) and 'On' or 'Off')
        end,
        onSelect = function(ctx)
            local b, s = settingsAt(ctx)
            if not (b and s) then return ctx.refuse('Only the shop\'s dynos have settings') end
            saveSettings(b, not s.buildBoost, s.nosRpm, s.road)
        end,
    },
    {
        id = 'nitrous', icon = 'target', stay = true,
        label = function(ctx)
            if ctx.typed then return 'Auto nitrous  ' .. ctx.typed .. ' rpm' end
            local _, s = settingsAt(ctx)
            return 'Auto nitrous  ' .. ((s and s.nosRpm > 0) and (rpmText(s.nosRpm) .. ' rpm') or 'Off')
        end,
        onSelect = function(ctx)
            local b, s = settingsAt(ctx)
            if not (b and s) then return ctx.refuse('Only the shop\'s dynos have settings') end
            -- typed into the row, as a speaker's volume is: 0 turns it off
            local typing = ctx.beginInput({
                max = 5, commas = true, title = 'Auto nitrous from rpm (0: off)',
                value = s.nosRpm > 0 and tostring(s.nosRpm) or nil,
                onSubmit = function(text)
                    local rpm = tonumber((tostring(text or ''):gsub('[^%d]', '')))
                    if not rpm then return end
                    local now = settingsOf(b.place)
                    saveSettings(b, now.buildBoost, rpm, now.road)
                end,
            })
            -- Not done until the typing is: the page is drawn again once this returns (`stay`), and drawing a
            -- prompt's options again ends any typing on it.
            if typing then
                repeat Wait(100) until ctx.inputText() == nil
            end
        end,
    },
}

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
        label = 'Dyno',
        icon = 'power',
        canInteract = function(ctx) return bedOf(ctx) ~= nil end,
        options = {
            {
                id = 'run',
                label = function(ctx)
                    local b = bedOf(ctx)
                    return (b and DynoRig.busy(b.key)) and STOP or START
                end,
                icon = 'power',
                press = { offset = BUTTON, normal = BUTTON_FACES },     -- the hand goes out to the button
                blocks = { 'tie' },         -- no tying down or letting go while a run goes
                onSelect = pressButton,
                onCancel = stopRun,         -- E held on Running stops it...
                anyoneCancels = true,        -- ...whoever holds it: the dyno's emergency stop
            },
            {
                id = 'tie',
                label = function(ctx) return tiedAt(ctx) and RELEASE or TIE end,
                icon = 'lock',
                canInteract = atShopDyno,
                working = tieWorking,
                blocks = { 'run' },         -- no run started while the car is tied down or let go
                onSelect = pressTie,
            },
            {
                id = 'tune',
                label = TUNE,
                icon = 'devtools',
                canInteract = function(ctx) return not DynoEcu.active() and ecuAt(ctx) end,
                onSelect = pressTune,
            },
            -- a page of the prompt: its rows in place of these, with Back first
            {
                id = 'settings',
                label = SETTINGS,
                icon = 'devtools',
                canInteract = atShopDyno,
                options = SETTINGS_PAGE,
            },
        },
    })
end)
