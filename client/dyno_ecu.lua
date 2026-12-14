-- ============================================
-- whip_autos — tuning a car's ECU on a dyno's screen (client)
-- ============================================
-- Tune ECU, on a dyno's stand (client/dyno_controls.lua), for anyone at it while the car on the dyno has an ECU
-- (shared/ecu.lua): the camera frames the stand's screen and it becomes the ECU tuner, full screen, its sliders worked
-- with a cursor. The screen's page only paints (html/dyno/screen.js, through DynoScreen.tune*): this file keeps what the
-- program shows, moves the cursor and works out what is under it, as whip's world screens do.
--   * The mouse is the game's own menu cursor (it moves as the player's Windows pointer does, whatever their GTA mouse
--     sensitivity), its sprite hidden: where it is on the screen's picture is where the program's cursor is drawn. The
--     left button presses and drags, the wheel steps a slider. On a pad the cursor is whip's circle, moved by the left
--     stick, and A presses and, held, drags; the D-pad (or the arrow keys) steps through the sliders and buttons and
--     moves a slider; B (or C, or Esc) leaves. The keys are shown on the screen itself, to this player only
--     (showHints). Getting into a car is held too: the ped would walk off to it.
--   * Up close: the player is hidden from their own camera (others still see them at the stand), and the screen is
--     drawn sharper for them (DynoScreen.sharp).
--   * A slider's change is a draft: the preview (the car's pull without the tune and with it), the points and the list
--     of what the tune changes (peak power and torque, 0-60, top speed, fuel use, boost spool) are
--     worked out WORK_MS after the last change, with the dyno's model. Write to ECU has the server check and keep it
--     (server/ecu.lua); Run pull runs the draft on the dyno (DynoRig.start, opts.ecu) and the screen shows the run:
--     while it goes, Accept stops it (DynoRig.cut) and brings the tuner back, Cancel stops it and leaves; once done, a
--     press brings the tuner back. Reset puts every slider back to 0; Exit leaves without writing.
--   * What the program shows goes to the server and on to every game near the dyno (whip_autos:client:ecuState, the
--     cursor at most every CURSOR_SEND_MS), which paints it on its own screen: others watch the tuning.
--   * One way out for every way out (exitMode): Exit, B or Esc, death, logging out, being knocked down (ragdolled) or
--     taken by the arm, walking off, getting into a car, the car leaving the dyno, this resource stopping.

DynoEcu = {}

--- The program in the page's pixels (its cell is Ecu.PAGE_W × PAGE_H): sent to the page, which draws from it, and read
--- here to work out what the cursor is over.
local LAYOUT = {
    header = { 0, 0, 1280, 72 },
    rows = { { 48, 96, 700, 88 }, { 48, 192, 700, 88 }, { 48, 288, 700, 88 }, { 48, 384, 700, 88 }, { 48, 480, 700, 88 } },
    track = { dy = 40, h = 20 },
    graph = { 800, 96, 432, 228 }, status = { 800, 584, 432, 28 },
    buttons = { reset = { 48, 628, 200, 60 }, exit = { 264, 628, 200, 60 }, run = { 800, 628, 208, 60 }, write = { 1024, 628, 208, 60 } },
}

--- The slider rows of LAYOUT by their slider's key.
local ROWS = {}
for i, sl in ipairs(Ecu.SLIDERS) do ROWS[sl.key] = LAYOUT.rows[i] end

--- The layout the page is sent: the points meter between a shorter graph and the changes list when tunes have a cap
--- (Config.Ecu.Points), no meter when they have none. The list has room for Ecu.MOST_CHANGES lines either way.
local function layoutFor(capped)
    local out = {}
    for k, v in pairs(LAYOUT) do out[k] = v end
    if capped then
        out.graph, out.meter, out.changes = { 800, 96, 432, 168 }, { 800, 276, 432, 64 }, { 800, 348, 432, 220 }
    else
        out.changes = { 800, 340, 432, 228 }
    end
    return out
end
local PAGE_W, PAGE_H = Ecu.PAGE_W, Ecu.PAGE_H
local BUTTONS = Ecu.BUTTONS   -- left to right
local TRACK_GRACE = 14        -- pixels above and below a track that still take it

local FOV = 40.0
local FILL = 0.9              -- the screen's width across this share of the view
local CAMERA_MS = 600
local STICK_PX = 900          -- the program's pixels a second, the stick pushed all the way
local STICK_DEAD = 0.15
local CURSOR_SEND_MS = 100    -- the cursor to the games watching, at most this often
local CHECK_MS = 200          -- how often what ends it is asked (a ragdoll has no event)
local REACH_M = 3.0           -- further than this from the stand's screen, it ends
local WORK_MS = 250           -- the preview and the points, worked out this long after the last change
local POINTS = 40             -- the preview's points a curve

-- The controls it reads, held from the game while it is up (the cursor's are read, not held)
local CURSOR_X, CURSOR_Y, MOVE_X, MOVE_Y, CLICK = 239, 240, 30, 31, 24
local WHEEL_DOWN, WHEEL_UP = 16, 17
local KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT = 172, 173, 174, 175
local PAD_UP, PAD_DOWN, PAD_LEFT, PAD_RIGHT = 188, 187, 189, 190
local ESC = 200
local ENTER_CAR = 23          -- F / Y: the ped would walk off to a car
local BLOCK = { groups = { 'move', 'combat', 'look', 'weaponWheel' },
                controls = { 26, 45, 140, ESC, 199, ENTER_CAR, KEY_UP, KEY_DOWN, KEY_LEFT, KEY_RIGHT, PAD_UP, PAD_DOWN,
                             PAD_LEFT, PAD_RIGHT },
                mode = true }

---@class WhipAutosEcuSession
---@field b table                the bed (DynoBay)
---@field key string             its screen's key
---@field place string           the shop's dyno
---@field veh number             the car
---@field model table            the dyno model's car, its tune left off
---@field can table              { turbo, fuel }: the sliders this car can use
---@field maxPoints number       the most points a tune may add up to
---@field saved table            the tune the ECU holds
---@field values table           the draft
---@field order string[]         what the D-pad steps through
---@field focus string|nil
---@field hover string|nil
---@field pressed string|nil     a button the mouse is down on
---@field dragging string|nil    a slider the mouse (or a pad's A) is dragging
---@field dragPad boolean        the drag is a pad's
---@field cursor number[]        { x, y } in the program's pixels
---@field padCursor boolean      the cursor last shown was a pad's (whip's circle)
---@field topLeft vector3        the screen's picture in the world: its top left corner ...
---@field bottomRight vector3    ... and its bottom right, for where the mouse is on it
---@field points number|false    the draft's points (Dyno.points); false while they are worked out
---@field over boolean
---@field dirty boolean
---@field status string
---@field view string            'program' | 'run'
---@field changedAt number
---@field worked string|nil      the draft the preview and the points were last worked out for
---@field sentCursorAt number
---@field sentCursor boolean
---@field runEnded boolean
---@field hintsFor number|nil    what the hints on the screen were last made for (hintsKind)
---@field cache table            curvesFor's

--- The tuning this player does, or nil.
---@type WhipAutosEcuSession|nil
local s = nil
--- An open waiting on the server: no second one meanwhile (its answer would take the tuner from the first).
local opening = false
local onPad = false
AddEventHandler('whip_core:pad:deviceChanged', function(d) onPad = type(d) == 'table' and d.pad == true end)

-- ============================================
-- What a tune shows
-- ============================================

--- What the boost slider shows at each of its steps in place of its number: the turbo's psi there.
local function psiWords()
    local out = {}
    for n = -Ecu.STEPS, Ecu.STEPS do out[#out + 1] = ('%d psi'):format(Ecu.psiOf(n)) end
    return out
end

--- The sliders as the page lists them, each said to be usable or why not.
local function slidersFor(can)
    local out = {}
    for i, sl in ipairs(Ecu.SLIDERS) do
        local ok, why = Ecu.usable(sl, can)
        out[i] = { key = sl.key, label = sl.label, left = sl.left, right = sl.right, enabled = ok, why = why,
                   words = sl.turbo and psiWords() or nil }
    end
    return out
end

--- A tune as the page and the server take it: its sliders only.
local function valuesOf(tune)
    local out = {}
    for _, sl in ipairs(Ecu.SLIDERS) do out[sl.key] = math.tointeger(tune[sl.key]) or 0 end
    return out
end

local function same(a, b)
    for _, sl in ipairs(Ecu.SLIDERS) do
        if (a[sl.key] or 0) ~= (b[sl.key] or 0) then return false end
    end
    return true
end

--- A model car's pull (Dyno.simulate), as the preview draws it: POINTS of its curve at most, and the run itself.
---@return number[] rpm, number[] hp, number[] tq, table run
local function pullOf(car)
    local run = Dyno.simulate(car)
    local curve = run.curve
    local every = math.max(1, math.ceil(#curve / POINTS))
    local rpm, hp, tq = {}, {}, {}
    for i = 1, #curve, every do
        local p = curve[i]
        rpm[#rpm + 1], hp[#hp + 1], tq[#tq + 1] = p.rpm, Dyno.tenth(p.hp), Dyno.tenth(p.tq)
    end
    return rpm, hp, tq, run
end

--- The preview for a car (its figures, its tune left off) and a tune: its pull without the tune and with it, and the
--- figures of each (Dyno.summary) when `figures` is asked for. What the car's own are is worked out once (`cache`).
---@return table curves, table|nil own, table|nil tuned
local function curvesFor(model, tune, cache, figures)
    if not cache.stock then
        local rpm, hp, tq, run = pullOf(model)
        cache.stock = { rpm = rpm, hp = hp, tq = tq, run = run }
    end
    local car = Ecu.withTune(model, tune)
    local _, hp, tq, run = pullOf(car)
    local curves = { rpm = cache.stock.rpm, stockHp = cache.stock.hp, stockTq = cache.stock.tq, tuneHp = hp, tuneTq = tq }
    if not figures then return curves end
    cache.own = cache.own or Dyno.summary(model, cache.stock.run)
    return curves, cache.own, Dyno.summary(car, run)
end

--- The changes list under the points: each figure the tune moves, worse in red and better in green.
local function changesOf(me, own, tuned, tune)
    local rows = {}
    local function row(label, text, better)
        rows[#rows + 1] = { label = label, text = text, tone = better == nil and 'even' or (better and 'good' or 'bad') }
    end
    local function tone(d) if math.abs(d) < 0.05 then return nil end return d > 0.0 end
    local hp, tq = Dyno.percent(tuned.hp, own.hp), Dyno.percent(tuned.tq, own.tq)
    row('Peak power', ('%+d hp (%+.1f%%)'):format(math.floor(tuned.hp - own.hp + 0.5), hp), tone(hp))
    row('Peak torque', ('%+d lb-ft (%+.1f%%)'):format(math.floor(tuned.tq - own.tq + 0.5), tq), tone(tq))
    for _, mark in ipairs({ { 's60', '0-60' }, { 's100', '0-100' } }) do
        local a, b = own[mark[1]], tuned[mark[1]]
        if a and b then
            row(mark[2], ('%+.2f s'):format(b - a), tone((a - b) * 10.0))
        elseif a then
            row(mark[2], 'never gets there', false)
        elseif b then
            row(mark[2], ('%.2f s'):format(b), true)
        end
    end
    local dtop = tuned.top - own.top
    row('Top speed', ('%+.1f mph'):format(dtop), tone(dtop))
    if me.can.fuel then
        local burn = (Ecu.fuelRate(tune) - 1.0) * 100.0
        row('Fuel use', ('%+d%%'):format(math.floor(burn + 0.5)), tone(-burn))
    end
    local stage = me.model.turbo
    if stage and tune.boost ~= nil then
        local tunedStage = Ecu.turboOf(tune, stage)
        ---@cast tunedStage -nil
        local d = tunedStage.spool - stage.spool
        row('Boost spool', ('%+.1f s'):format(d), tone(-d * 10.0))
    end
    -- the jet is a trade on its own line: a bigger shot for a bottle that lasts less long, or the other way
    local jet = Ecu.jet(tune)
    if jet ~= 1.0 then
        row('Nitrous', ('%+d%% shot, %+d%% time'):format(math.floor((jet - 1.0) * 100.0 + 0.5),
            math.floor((1.0 / jet - 1.0) * 100.0 + 0.5)), nil)
    end
    return rows
end

--- A car's name, as the game shows it.
local function nameOf(veh)
    if not (veh and DoesEntityExist(veh)) then return 'Vehicle' end
    local display = GetDisplayNameFromVehicleModel(GetEntityModel(veh))
    local label = GetLabelText(display)
    return (label and label ~= 'NULL') and label or display
end

--- The program put up on the dyno `key`'s screen here, for the car on it and a tune of `values`.
---@param veh number|nil  nil: not on this game
---@param can table  { turbo, fuel }: the sliders the car can use
---@param maxPoints number
local function putUp(key, veh, can, maxPoints, values)
    DynoScreen.tuneOpen(key, { car = nameOf(veh), maxPoints = maxPoints, layout = layoutFor(maxPoints > 0),
                               sliders = slidersFor(can), steps = Ecu.STEPS })
    DynoScreen.tuneState(key, { values = values })
end

-- ============================================
-- The program, as this player works it
-- ============================================

--- A change to what the program shows: to this game's screen, and on to the games watching.
---@param me WhipAutosEcuSession
local function show(me, st)
    DynoScreen.tuneState(me.key, st)
    TriggerServerEvent('whip_autos:server:ecuState', me.place, st)
end

--- The keys this player has, on the screen itself (the tuner's header, or over the run): this game's screen only, the
--- games watching see none. Made again only when the view, the run or the device changes.
---@param me WhipAutosEcuSession
---@param runDone boolean
local function showHints(me, runDone)
    -- which set: the tuner, a run going, a run done; on a pad, 3 more
    local kind = (me.view ~= 'run' and 1 or runDone and 3 or 2) + (onPad and 3 or 0)
    if me.hintsFor == kind then return end
    me.hintsFor = kind
    -- the Interact key's name on a keyboard ('[E]' from whip_core), the A button on a pad
    local accept = onPad and { pad = 'a' } or { key = (Whip.core:AcceptHint() or ''):match('^%[(.+)%]$') or 'E' }
    local cancel = onPad and { pad = 'b' } or { key = 'Esc' }
    local list
    if me.view == 'run' then
        list = runDone and { { accept, 'Back to the tuner' } }
            or { { accept, 'Stop run' }, { cancel, 'Stop and leave' } }
    elseif onPad then
        list = { { { pad = 'ls' }, 'Cursor' }, { { pad = 'a' }, 'Select' }, { { pad = 'dpad' }, 'Move' }, { cancel, 'Leave' } }
    else
        list = { { { mouse = 'left' }, 'Select' }, { cancel, 'Leave' } }
    end
    local hints = {}
    for i, h in ipairs(list) do hints[i] = { key = h[1].key, pad = h[1].pad, mouse = h[1].mouse, text = h[2] } end
    DynoScreen.tuneState(me.key, { hints = hints })
end

--- The status line.
---@param me WhipAutosEcuSession
local function say(me, text)
    if me.status == text then return end
    me.status = text
    show(me, { status = text })
end

--- The one way out. Safe to call twice; never waits. `why`: shown red on the hint capsule (knocked down), or nil.
---@param why string|nil
local function exitMode(why)
    local me = s
    if not me then return end
    s = nil
    Whip.core:UnblockControls('dyno_ecu')
    Whip.core:StopCamera()
    SetMouseCursorVisible(true)       -- the game's menus have their cursor back
    DynoScreen.sharp(nil)
    DynoScreen.tuneClose(me.key)
    TriggerServerEvent('whip_autos:server:ecuClose', me.place)
    if why then Whip.core:ShowInterrupted(why, 'ECU tuning') end
end

--- A slider set (kept in its range); the preview and the points are worked out again WORK_MS from now.
---@param me WhipAutosEcuSession
local function setValue(me, key, v)
    v = math.max(-Ecu.STEPS, math.min(Ecu.STEPS, math.floor(v + 0.5)))
    if me.values[key] == v then return end
    me.values[key] = v
    me.changedAt, me.points, me.over = GetGameTimer(), false, false
    me.dirty = not same(me.values, me.saved)
    me.status = ''
    show(me, { values = valuesOf(me.values), points = false, over = false, dirty = me.dirty, status = '' })
end

--- The value at `x` along a slider's track.
local function valueAt(key, x)
    local r = ROWS[key]
    return math.floor(math.max(0, math.min(1, (x - r[1]) / r[3])) * 2 * Ecu.STEPS + 0.5) - Ecu.STEPS
end

--- Is a point inside one of LAYOUT's rectangles?
local function inside(r, x, y)
    return x >= r[1] and x <= r[1] + r[3] and y >= r[2] and y <= r[2] + r[4]
end

--- What the cursor is over: a slider's key (and the value under it, on its track) or a button's, or nil.
---@param me WhipAutosEcuSession
---@return string|nil control, integer|nil value
local function under(me, x, y)
    for _, sl in ipairs(Ecu.SLIDERS) do
        local r = ROWS[sl.key]
        if inside(r, x, y) then
            if not Ecu.usable(sl, me.can) then return nil end
            local ty = r[2] + LAYOUT.track.dy
            local onTrack = y >= ty - TRACK_GRACE and y <= ty + LAYOUT.track.h + TRACK_GRACE
            return sl.key, onTrack and valueAt(sl.key, x) or nil
        end
    end
    for _, key in ipairs(BUTTONS) do
        if inside(LAYOUT.buttons[key], x, y) then return key, nil end
    end
    return nil
end

--- The draft run on the dyno: the screen shows the run until it is stopped, or the next press once it is done.
---@async
---@param me WhipAutosEcuSession
local function runPull(me)
    if s ~= me then return end
    if DynoRig.on(me.key) then return say(me, 'A run is going') end
    me.view, me.runEnded = 'run', false
    show(me, { view = 'run', status = 'Running' })
    local run, why = DynoRig.start(me.veh, {
        empty = true, ecu = valuesOf(me.values),
        -- a run stopped from here ends after the screen went back to the tuner: nothing to say then
        onEnd = function()
            if s ~= me then return end
            me.runEnded = true
            if me.view == 'run' then say(me, 'Run done') end
        end,
    })
    if s ~= me then return end
    if not run then
        me.view = 'program'
        show(me, { view = 'program', status = tostring(why) })
    end
end

--- The draft written to the car's ECU (the server checks it), or why not.
---@async
---@param me WhipAutosEcuSession
local function write(me)
    if s ~= me then return end
    if me.over then return say(me, 'Over the limit: pull a slider back') end
    if not me.dirty then return say(me, 'Nothing to write') end
    if me.points == false then return say(me, 'Working it out: a moment') end
    say(me, 'Writing…')
    local got, why = Whip.core:Callback('whip_autos:ecuSave', me.place, valuesOf(me.values))
    if s ~= me then return end
    if not got then return say(me, tostring(why or 'The tune could not be written')) end
    for k, v in pairs(me.values) do me.saved[k] = v end
    me.dirty = not same(me.values, me.saved)
    me.status = 'Written to the ECU'
    show(me, { dirty = me.dirty, status = me.status })
end

--- A button pressed, or a slider set where the cursor is (a pad's A).
---@param me WhipAutosEcuSession
local function activate(me, control, value)
    if not control then return end
    if control == 'exit' then return exitMode(nil) end
    if control == 'reset' then
        for _, sl in ipairs(Ecu.SLIDERS) do setValue(me, sl.key, 0) end
        return say(me, 'Every slider at 0: Write to keep it')
    end
    if control == 'run' then return CreateThread(function() runPull(me) end) end
    if control == 'write' then return CreateThread(function() write(me) end) end
    if value then setValue(me, control, value) end
end

--- The D-pad's (or the arrow keys') step through the program: up and down through the sliders and to the buttons,
--- left and right along a slider or the buttons.
---@param me WhipAutosEcuSession
local function step(me, dx, dy)
    local order, at = me.order, me.focus
    local n
    for i, k in ipairs(order) do if k == at then n = i end end
    if not n or not at then
        me.focus = order[1]
    elseif dy ~= 0 then
        local isButton = LAYOUT.buttons[at] ~= nil
        if dy > 0 then
            local nextKey = order[n + 1]
            me.focus = isButton and at or ((nextKey and not LAYOUT.buttons[nextKey]) and nextKey or 'write')
        elseif isButton then
            for i = #order, 1, -1 do
                if not LAYOUT.buttons[order[i]] then me.focus = order[i] break end
            end
        else
            me.focus = n > 1 and order[n - 1] or at
        end
    elseif dx ~= 0 then
        if LAYOUT.buttons[at] then
            for i, k in ipairs(BUTTONS) do
                if k == at then me.focus = BUTTONS[math.max(1, math.min(#BUTTONS, i + dx))] break end
            end
        else
            setValue(me, at, (me.values[at] or 0) + dx)
        end
    end
    show(me, { focus = me.focus })
end

--- One frame of the program: the cursor moved, what it is over, presses and drags, the D-pad, leaving.
---@param me WhipAutosEcuSession
local function frame(me)
    -- hidden from their own camera, in front of the screen (a frame at a time: others still see them)
    SetEntityLocallyInvisible(PlayerPedId())
    local dt = GetFrameTime()
    local c = me.cursor
    local x, y = c[1], c[2]
    if onPad then
        local sx, sy = GetDisabledControlNormal(0, MOVE_X), GetDisabledControlNormal(0, MOVE_Y)
        if math.abs(sx) < STICK_DEAD then sx = 0.0 end
        if math.abs(sy) < STICK_DEAD then sy = 0.0 end
        x, y = x + sx * math.abs(sx) * STICK_PX * dt, y + sy * math.abs(sy) * STICK_PX * dt
    else
        -- the game's menu cursor, its sprite hidden, read where the screen's picture is on the player's screen (the
        -- camera still easing in moves it: asked each frame)
        SetMouseCursorThisFrame()
        SetMouseCursorVisible(false)
        local mx, my = GetDisabledControlNormal(0, CURSOR_X), GetDisabledControlNormal(0, CURSOR_Y)
        local tl, br = me.topLeft, me.bottomRight
        local okA, x0, y0 = GetScreenCoordFromWorldCoord(tl.x, tl.y, tl.z)
        local okB, x1, y1 = GetScreenCoordFromWorldCoord(br.x, br.y, br.z)
        if okA and okB and x1 > x0 and y1 > y0 then
            x, y = (mx - x0) / (x1 - x0) * PAGE_W, (my - y0) / (y1 - y0) * PAGE_H
        end
    end
    x, y = math.max(0, math.min(PAGE_W, x)), math.max(0, math.min(PAGE_H, y))
    -- a pad's cursor is whip's circle, the mouse's an arrow: a change of device is a move
    local moved = math.floor(x) ~= math.floor(c[1]) or math.floor(y) ~= math.floor(c[2]) or me.padCursor ~= onPad
    c[1], c[2], me.padCursor = x, y, onPad
    local now = GetGameTimer()
    if moved then
        DynoScreen.tuneCursor(me.key, x, y, onPad)
        me.sentCursor = false
    end
    if not me.sentCursor and now - me.sentCursorAt >= CURSOR_SEND_MS then
        me.sentCursor, me.sentCursorAt = true, now
        TriggerServerEvent('whip_autos:server:ecuState', me.place, { cursor = { math.floor(x), math.floor(y), onPad } })
    end

    -- the run on the screen: while it goes, Accept stops it and brings the tuner back, Cancel stops it and leaves; once
    -- it is over, either brings the tuner back
    if me.view == 'run' then
        local done = me.runEnded or not DynoRig.on(me.key)
        showHints(me, done)
        local accept = exports.whip_core:IsAcceptPressed() or IsDisabledControlJustPressed(0, CLICK)
        local cancel = exports.whip_core:IsCancelPressed() or IsDisabledControlJustPressed(0, ESC)
        if not done and cancel then
            DynoRig.cut(me.key)
            return exitMode(nil)
        end
        if accept or cancel then
            if not done then DynoRig.cut(me.key) end
            me.view = 'program'
            show(me, { view = 'program', status = done and '' or 'Run stopped' })
            showHints(me, false)
        end
        return
    end
    showHints(me, false)

    local control, value = under(me, x, y)
    if control ~= me.hover then
        me.hover = control
        show(me, { hover = control or false })
    end

    -- the mouse: press, drag, let go over the same button
    if not onPad then
        if IsDisabledControlJustPressed(0, CLICK) and control then
            if LAYOUT.buttons[control] then
                me.pressed = control
                show(me, { pressed = control })
            elseif value then
                me.dragging = control
                setValue(me, control, value)
            end
        elseif me.dragging and IsDisabledControlPressed(0, CLICK) then
            setValue(me, me.dragging, valueAt(me.dragging, x))
        elseif IsDisabledControlJustReleased(0, CLICK) then
            local pressed = me.pressed
            me.dragging = nil
            if pressed then
                me.pressed = nil
                show(me, { pressed = false })
                if pressed == control then activate(me, pressed) end
                if s ~= me then return end      -- Exit
            end
        end
        if control and not LAYOUT.buttons[control] then
            if IsDisabledControlJustPressed(0, WHEEL_UP) then setValue(me, control, (me.values[control] or 0) + 1) end
            if IsDisabledControlJustPressed(0, WHEEL_DOWN) then setValue(me, control, (me.values[control] or 0) - 1) end
        end
    end

    -- a pad's A held after it went down on a slider's track drags it, as the mouse's button does; it lets go when A
    -- does, or when the mouse takes over
    if me.dragPad then
        if onPad and exports.whip_core:IsAcceptHeld() then
            setValue(me, me.dragging, valueAt(me.dragging, x))
        else
            me.dragging, me.dragPad = nil, false
        end
    end

    -- Accept (E, or A): what the cursor is over, or what the D-pad has selected
    if exports.whip_core:IsAcceptPressed() then
        if control then activate(me, control, value) else activate(me, me.focus) end
        if s ~= me then return end
        if onPad and control and value then me.dragging, me.dragPad = control, true end
    end
    if exports.whip_core:IsKeyPressed(KEY_UP, PAD_UP) then step(me, 0, -1) end
    if exports.whip_core:IsKeyPressed(KEY_DOWN, PAD_DOWN) then step(me, 0, 1) end
    if exports.whip_core:IsKeyPressed(KEY_LEFT, PAD_LEFT) then step(me, -1, 0) end
    if exports.whip_core:IsKeyPressed(KEY_RIGHT, PAD_RIGHT) then step(me, 1, 0) end
    if exports.whip_core:IsCancelPressed() or IsDisabledControlJustPressed(0, ESC) then exitMode(nil) end
end

--- The preview, the points and the changes list, worked out once the sliders have been still for WORK_MS.
---@param me WhipAutosEcuSession
local function work(me)
    if me.dragging or GetGameTimer() - me.changedAt < WORK_MS then return end
    local tune = valuesOf(me.values)
    local sig = json.encode(tune)
    if me.worked == sig then return end
    me.worked = sig
    local curves, own, tuned = curvesFor(me.model, tune, me.cache, true)
    ---@cast own -nil
    ---@cast tuned -nil
    DynoScreen.tuneCurves(me.key, curves)
    local points = Dyno.points(own, tuned)
    me.points, me.over = points, me.maxPoints > 0 and points > me.maxPoints + 1e-6
    local st = { points = Dyno.tenth(points), over = me.over, changes = changesOf(me, own, tuned, tune) }
    if me.over then st.status = 'Over the limit: pull a slider back' end
    show(me, st)
end

--- What ends it that has no event, every CHECK_MS: down, knocked down, taken by the arm, in a car, walked off, the car
--- gone from the dyno, the stand gone.
---@param me WhipAutosEcuSession
---@return string|false|nil why  a reason to show, false to end quietly, nil to go on
local function ended(me)
    local ped = PlayerPedId()
    if IsEntityDead(ped) or Whip.core:IsPlayerDead() == true then return false end
    if IsPedRagdoll(ped) then return 'You were knocked down' end
    if Whip.core:IsBeingEscorted() == true then return 'You were taken away' end
    if IsPedInAnyVehicle(ped, true) then return false end
    if me.b.gone or DynoBay.carOn(me.b) ~= me.veh then return 'The car left the dyno' end
    local centre = DynoScreen.where(me.key)
    if not centre or #(GetEntityCoords(ped) - centre) > REACH_M then return false end
    return nil
end

--- DynoEcu.open's work, once it is the only open going.
---@async
---@param b table  the bed (DynoBay)
---@return boolean ok, string|nil why
local function openOn(b)
    if not b.place then return false, 'Only the shop\'s dynos tune an ECU' end
    if DynoRig.busy(b.key) then return false, 'Not while a run is going' end
    if IsPedInAnyVehicle(PlayerPedId(), true) then return false, 'Get out of the car first' end
    local veh = DynoBay.carOn(b)
    if not veh then return false, 'There\'s no car on the dyno' end
    local tune = Whip.core:GetVehicleData({ entity = veh }, ECU_KEY)   -- a local first: nil arrives as no value
    if not ShopHasEcu(tune) then return false, 'This car has no ECU: fit one at Whiplash' end
    local centre, facing, upward, width, height, right = DynoScreen.where(b.key)
    if not centre then return false, 'The dyno\'s screen is not up' end
    local car, why = DynoRig.read(veh)
    if not car then return false, why end
    car.ecu = nil
    local fig = Dyno.figures(car)
    -- the car as an ECU with every slider at 0 has it: its turbo (if it has one) at the boost a turbo is fitted at
    if fig.psi > 0 then fig.psi = PowerTurbo.psi + 0.0 end
    local vehicleId, whyId = Whip.core:ResolveVehicle(veh)
    if not vehicleId then return false, whyId or 'This vehicle cannot be tuned' end
    local got, whyOpen = Whip.core:Callback('whip_autos:ecuOpen', vehicleId, b.place, fig)
    if not got then return false, whyOpen or 'The ECU could not be opened' end
    -- the world may have moved on while this waited. A tuning this player has is never closed from here: the server
    -- keeps one tuner a player, and it may be that one's.
    if s then return false, 'You are tuning already' end
    if b.gone or DynoBay.carOn(b) ~= veh then
        TriggerServerEvent('whip_autos:server:ecuClose', b.place)
        return false, 'The car left the dyno'
    end

    -- the camera square to the screen, far enough back that its width fills FILL of the view
    local aspect = GetAspectRatio(false)
    local hfov = 2.0 * math.atan(math.tan(math.rad(FOV) / 2.0) * aspect)
    local dist = (width / 2.0) / math.tan(hfov / 2.0) / FILL
    local pos = centre + facing * dist
    local look = -facing
    local rot = vector3(math.deg(math.asin(math.max(-1.0, math.min(1.0, look.z)))), 0.0, math.deg(math.atan(-look.x, look.y)))
    local ok, camWhy = Whip.core:PlayCamera({ pos = pos, rot = rot, fov = FOV, exitKey = false, async = true,
                                             transitionIn = CAMERA_MS, transitionOut = CAMERA_MS })
    if not ok then
        TriggerServerEvent('whip_autos:server:ecuClose', b.place)
        return false, camWhy == 'busy' and 'The camera is in use' or tostring(camWhy)
    end
    Whip.core:BlockControls('dyno_ecu', BLOCK)

    local saved, can = valuesOf(got.tune), got.can
    ---@type WhipAutosEcuSession
    local me = {
        b = b, key = b.key, place = b.place, veh = veh, model = Dyno.carOf(fig), can = can,
        maxPoints = got.maxPoints, saved = saved, values = valuesOf(saved), order = {},
        focus = nil, hover = nil, pressed = nil, dragging = nil, dragPad = false, cursor = { PAGE_W / 2, PAGE_H / 2 },
        topLeft = centre - right * (width / 2.0) + upward * (height / 2.0),
        bottomRight = centre + right * (width / 2.0) - upward * (height / 2.0),
        points = false, over = false, dirty = false, status = '', view = 'program', changedAt = -WORK_MS,
        worked = nil, sentCursorAt = 0, sentCursor = true, runEnded = false, cache = {}, padCursor = false,
    }
    for _, sl in ipairs(Ecu.SLIDERS) do
        if Ecu.usable(sl, can) then me.order[#me.order + 1] = sl.key end
    end
    for _, k in ipairs(BUTTONS) do me.order[#me.order + 1] = k end
    me.focus = me.order[1]
    s = me
    onPad = Whip.core:IsControllerActive() == true
    SetCursorLocation(0.5, 0.5)       -- the mouse starts on the middle of the screen's picture

    DynoScreen.sharp(me.key)
    putUp(me.key, veh, can, me.maxPoints, valuesOf(me.values))
    DynoScreen.tuneState(me.key, { focus = me.focus })
    me.padCursor = onPad
    DynoScreen.tuneCursor(me.key, me.cursor[1], me.cursor[2], onPad)

    -- the program's frames, under pcall: an error ends the tuning, never leaves the controls held
    CreateThread(function()
        local ran, err = pcall(function()
            while s == me do
                frame(me)
                if s == me then work(me) end
                Wait(0)
            end
        end)
        if not ran then
            print(('[whip_autos] ECU tuning stopped: %s'):format(tostring(err)))
            if s == me then exitMode(nil) end
        end
    end)
    CreateThread(function()
        while s == me do
            Wait(CHECK_MS)
            if s ~= me then return end
            local why2 = ended(me)
            if why2 ~= nil then exitMode(why2 or nil) end
        end
    end)
    return true
end

--- Opens the program on the car on the stand's dyno. Answers true, or false and why. Waits on the server: from a thread
--- (the stand's option). One at a time: a second press while the first waits is refused.
---@async
---@param b table  the bed (DynoBay)
---@return boolean ok, string|nil why
function DynoEcu.open(b)
    if s or opening then return false, 'You are tuning already' end
    opening = true
    local ran, ok, why = pcall(openOn, b)
    opening = false
    if not ran then error(ok, 0) end      -- the guard let go, an error goes on to the caller
    return ok, why
end

--- Is this player tuning, or opening the program?
---@return boolean
function DynoEcu.active() return s ~= nil or opening end

AddEventHandler('whip_core:player:died', function() exitMode(nil) end)
AddEventHandler('whip_core:player:logout', function() exitMode(nil) end)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then exitMode(nil) end
end)

-- ============================================
-- Watching another player tune
-- ============================================
-- The server passes on what a tuner's program shows (server/ecu.lua): this game paints it on that dyno's screen, its
-- preview worked out here from the car's figures and the tune, as the tuner's game works it out.

--- The tunings shown here, by their dyno: [place] = { model = the car's, its tune left off, cache = curvesFor's, values =
--- the tune as last heard }.
local watching = {}

--- The preview of a tuning shown here, worked out from its tune as last heard.
local function preview(place, w)
    DynoScreen.tuneCurves(place, curvesFor(w.model, w.values, w.cache))
end

-- What a tuner's program shows, checked by the server as it came from their game.
RegisterNetEvent('whip_autos:client:ecuState', function(place, st)
    if type(st) ~= 'table' then return end
    if st.open == true then
        local w = { model = Dyno.carOf(st.figures), cache = {}, values = valuesOf(st.values) }
        watching[place] = w
        local veh = st.netId and NetworkDoesNetworkIdExist(st.netId) and NetToVeh(st.netId) or nil
        putUp(place, veh, st.can, st.maxPoints, w.values)
        preview(place, w)
        return
    end
    if st.open == false then
        watching[place] = nil
        DynoScreen.tuneClose(place)
        return
    end
    local w = watching[place]
    if not w then return end
    if st.cursor then DynoScreen.tuneCursor(place, st.cursor[1], st.cursor[2], st.cursor[3] == true) end
    st.cursor = nil
    if st.values then
        local values = valuesOf(st.values)
        st.values, w.values = values, values
        -- worked out once it has been still a moment, as the tuner's is
        SetTimeout(WORK_MS, function() if watching[place] == w and w.values == values then preview(place, w) end end)
    end
    if next(st) then DynoScreen.tuneState(place, st) end
end)
