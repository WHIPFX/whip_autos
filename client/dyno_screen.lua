-- ============================================
-- whip_autos — the dyno's screens (client)
-- ============================================
-- The picture on each dyno's screen stand. Every dyno's run is shown on its own stand, whoever drives it
-- (client/dyno_live.lua says what each one shows):
--   * Each stand's picture is drawn each frame onto its screen's face (its place's, DynoBed.PLACES), a prop whose texture is a
--     render target, the way Rockstar's TVs are: the face is part of the world, so the stand's glass is drawn over
--     it. A stand whose face could not be made or linked has its picture drawn over its panel instead (WorldQuad,
--     whip_core's), which draws over the glass.
--   * One browser for every stand: a page of this resource (html/dyno/screen.html) laid out as an atlas of cells.
--     The nearest stand with a run, or a run's result, takes the full-size cell, the others half-size ones.
--   * A stand with nothing to show, or none of the cells, shows the page as it stands ready, from a picture of it
--     (html/dyno/ready.png: made again when the page's look changes). One texture for them all, made with the first
--     stand.
--   * The browser is made when a cell is first wanted and given back IDLE_MS after the last one went. What each
--     dyno's screen was told is kept, and told again to a browser made later.
--   * The page is told only what changed: a run starting, its reading LIVE_MS apart, its end, which dyno is in which
--     cell.
--   * Drawn only on the stands this player is within RANGE of.

DynoScreen = {}

local TXD, TEX = 'whip_dyno_dui', 'screen'
local STILL_TXD, STILL_TEX, STILL_FILE = 'whip_dyno_still', 'ready', 'html/dyno/ready.png'
--- The atlas (pixels), and its cells { x, y, w, h }: the first full size, the others half.
local PAGE_W, PAGE_H = 1280, 1080
local CELLS = { { 0, 0, 1280, 720 }, { 0, 720, 640, 360 }, { 640, 720, 640, 360 } }
for _, c in ipairs(CELLS) do
    c.u0, c.v0, c.u1, c.v1 = c[1] / PAGE_W, c[2] / PAGE_H, (c[1] + c[3]) / PAGE_W, (c[2] + c[4]) / PAGE_H
end
local RANGE = 30.0         -- metres a stand's picture is drawn from
local FAR_MS = 500         -- how often the player's distance is taken, and the cells handed out
local IDLE_MS = 15000      -- the browser is given back this long after the last cell went
local RETRY_MS = 30000     -- a browser that would not come up is not asked for again for this long
local LIVE_MS = 100        -- a run's reading goes to the page this often
-- A page just up may not be listening yet: everything it was told is told again this long after, and after that
-- (each run's messages carry its number, so the page takes each once)
local RETELL_MS = { 500, 1000 }

local PHASE = { [Dyno.SPIN] = 'spin', [Dyno.HOLD] = 'hold', [Dyno.BUILD] = 'build', [Dyno.PULL] = 'pull',
                [Dyno.COAST] = 'coast', [Dyno.ROAD] = 'road', [Dyno.CRASH] = 'crash' }

-- Up close: while this player tunes a dyno's car (client/dyno_ecu.lua: the camera on its screen), the browser is made
-- SHARP times as big (the page draws at that scale), and that stand's picture is drawn straight from it in the world
-- (WorldQuad) instead of onto its face, whose render target is 960 × 540.
local SHARP = 1.5
local sharpKey = nil       -- the dyno this player tunes, or nil
local scale = 1.0          -- the size the browser is made at

local dui, up = nil, false
local refusedAt = -RETRY_MS
local wantedAt = 0
--- The ready picture: true once made, false when this game could not make it, nil before the first stand.
local still = nil
--- The stands up: [prop] = { quad = its picture in the world (centre, right and up, nine numbers), key = its dyno,
--- rt = the render target its face shows, or nil }.
local stands = {}
--- The render targets in use: [name] = { id, users }. Two stands of one face model share one.
local targets = {}
--- What each dyno's screen was told, as JSON, to tell a browser made later: [key] = { start, finish, stale =
--- its pull so far is to be told again: its screen has just come into view, or the browser has just come up; n = the
--- run's number on the page, id = its server id (nil: this game's own, not yet known) }. No entry: it stands ready.
local told = {}
--- The dynos whose car is being tuned (client/dyno_ecu.lua: the ECU program on its screen): [key] = { open = how the
--- program opened (JSON), state = everything changed since (merged), curves = the preview (JSON), cursor = { x, y } }.
--- A dyno being tuned wants a cell as one with a run does, and a browser made later is told it all again.
local tunes = {}
local runs = 0          -- runs numbered as they start here
--- Which dyno is in which cell: [key] = cell, and the cells' dynos as the page was last told.
local cellOf, sentCells = {}, nil
local liveAt = {}
local drawing = false
--- The game's own screen as a render target: drawing goes back to it after the stands' faces. It never changes.
local screenId = GetDefaultScriptRendertargetRenderId()

local function round(v) return math.floor(v * 10 + 0.5) / 10 end

--- The browser given back.
local function release()
    up = false
    if dui then DestroyDui(dui) end
    dui = nil
    sentCells = nil
end

local function send(json_)
    if dui and up then SendDuiMessage(dui, json_) end
end

--- Which dyno each cell shows, to the page, when it changed.
local function sendCells()
    local list = {}
    for i = 1, #CELLS do list[i] = false end
    for key, cell in pairs(cellOf) do list[cell] = key end
    local j = json.encode({ type = 'cells', cells = list })
    if j == sentCells then return end
    sentCells = j
    send(j)
end

--- The browser made (not waited on: the stands show the ready picture until it is up).
local function ensure()
    if dui then return end
    if GetGameTimer() - refusedAt < RETRY_MS then return end
    local ok, made = pcall(CreateDui, ('nui://%s/html/dyno/screen.html?scale=%g'):format(GetCurrentResourceName(), scale),
        math.floor(PAGE_W * scale), math.floor(PAGE_H * scale))
    if not ok or not made then
        refusedAt = GetGameTimer()
        return
    end
    dui, up = made, false
    CreateThread(function()
        local deadline = GetGameTimer() + 5000
        while dui == made and not IsDuiAvailable(made) and GetGameTimer() < deadline do Wait(50) end
        if dui ~= made then return end
        if not IsDuiAvailable(made) then
            refusedAt = GetGameTimer()
            release()
            return
        end
        -- the texture is made once the page is up, or the screen is blank
        CreateRuntimeTextureFromDuiHandle(CreateRuntimeTxd(TXD), TEX, GetDuiHandle(made))
        up = true
        local function tellAll()
            for _, t in pairs(told) do
                if t.start then SendDuiMessage(made, t.start) end
                if t.finish then SendDuiMessage(made, t.finish) else t.stale = true end
            end
            for key, t in pairs(tunes) do
                SendDuiMessage(made, t.open)
                if next(t.state) then
                    local st = { type = 'tuneState', bay = key }
                    for k, v in pairs(t.state) do st[k] = v end
                    SendDuiMessage(made, json.encode(st))
                end
                if t.curves then SendDuiMessage(made, t.curves) end
                if t.cursor then
                    SendDuiMessage(made, ('{"type":"tuneCursor","bay":"%s","x":%d,"y":%d}'):format(key, t.cursor[1], t.cursor[2]))
                end
            end
            sentCells = nil
            sendCells()
        end
        tellAll()
        for _, ms in ipairs(RETELL_MS) do
            Wait(ms)
            if dui ~= made or not up then return end
            tellAll()
        end
    end)
end

--- The ready picture made, once.
local function makeStill()
    if still ~= nil then return end
    still = false
    local ok, tex = pcall(CreateRuntimeTextureFromImage, CreateRuntimeTxd(STILL_TXD), STILL_TEX, STILL_FILE)
    still = ok and tex ~= nil and tex ~= 0
end

--- Where the stand's picture is in the world, from the stand's own space (DynoBed.SCREEN).
local function quadOf(entity)
    -- forward first, then right: read right-first, the picture stands edge-on out of the panel
    local f, r, u, p = GetEntityMatrix(entity)
    local s = DynoBed.SCREEN
    local function turned(v) return r.x * v[1] + f.x * v[2] + u.x * v[3], r.y * v[1] + f.y * v[2] + u.y * v[3], r.z * v[1] + f.z * v[2] + u.z * v[3] end
    local cx, cy, cz = turned(s.centre)
    local rx, ry, rz = turned(s.right)
    local ux, uy, uz = turned(s.up)
    return { p.x + cx, p.y + cy, p.z + cz, rx, ry, rz, ux, uy, uz }
end

--- The render target a face model's texture is (its name without 'face_'), registered and linked to the model. nil
--- when the game gives it no render id.
---@param faceModel string
---@return string|nil name
local function target(faceModel)
    local name = faceModel:gsub('^whip_dyno_face_', 'whip_dyno_')
    local t = targets[name]
    if not t then
        if not IsNamedRendertargetRegistered(name) then RegisterNamedRendertarget(name, false) end
        local hash = GetHashKey(faceModel)
        if not IsNamedRendertargetLinked(hash) then LinkNamedRendertarget(hash) end
        local id = GetNamedRendertargetRenderId(name)
        if not id or id == 0 then
            ReleaseNamedRendertarget(name)
            return nil
        end
        t = { id = id, users = 0 }
        targets[name] = t
    end
    t.users = t.users + 1
    return name
end

--- A stand no longer shows a render target: the last one to go gives it back.
---@param name string
local function untarget(name)
    local t = targets[name]
    if not t then return end
    t.users = t.users - 1
    if t.users > 0 then return end
    targets[name] = nil
    ReleaseNamedRendertarget(name)
end

--- One stand's picture, a frame's worth: a cell of the atlas or the ready picture, onto its face, or over its panel.
local function paint(s, w, h)
    local cell = up and CELLS[cellOf[s.key] or 0]
    local txd, tex = TXD, TEX
    local u0, v0, u1, v1
    if cell then
        u0, v0, u1, v1 = cell.u0, cell.v0, cell.u1, cell.v1
    elseif still then
        txd, tex, u0, v0, u1, v1 = STILL_TXD, STILL_TEX, 0.0, 0.0, 1.0, 1.0
    else
        return
    end
    -- the stand this player tunes at, up close: from the browser itself, not its face's smaller render target
    local t = s.rt and s.key ~= sharpKey and targets[s.rt]
    if t then
        -- the draw order and the screen's own target back are set once a frame (draw)
        SetTextRenderId(t.id)
        DrawSpriteUv(txd, tex, 0.5, 0.5, 1.0, 1.0, u0, v0, u1, v1, 0.0, 255, 255, 255, 255)
    else
        SetTextRenderId(screenId)      -- a stand drawn before this one may have left its face's target set
        local q = s.quad
        WorldQuad.draw(txd, tex, q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], w, h, u0, v0, u1, v1, 255, 255, 255, 255)
    end
end

--- The stands near this player, nearest first, and the cells handed out: the nearest stand with something to show
--- takes the full-size cell, the others keep the half-size cell they had or take a free one.
---@return table near  [n] = { entity, key, d }
local function lookAround()
    local me = GetEntityCoords(PlayerPedId())
    local near = {}
    for entity, s in pairs(stands) do
        if DoesEntityExist(entity) then
            local q = s.quad
            local d = #(me - vector3(q[1], q[2], q[3]))
            if d <= RANGE then near[#near + 1] = { entity = entity, key = s.key, d = d } end
        end
    end
    table.sort(near, function(a, b) return a.d < b.d end)

    local wanted = {}
    for _, n in ipairs(near) do
        if (told[n.key] or tunes[n.key]) and not wanted[n.key] then wanted[#wanted + 1] = n.key; wanted[n.key] = true end
    end
    local was, taken = cellOf, {}
    cellOf = {}
    for i, key in ipairs(wanted) do
        local old = was[key]
        local cell = (i == 1 and 1) or (old and old ~= 1 and not taken[old] and old) or nil
        if cell then cellOf[key], taken[cell] = cell, true end
    end
    for i, key in ipairs(wanted) do
        if not cellOf[key] then
            for cell = 2, #CELLS do
                if not taken[cell] then
                    cellOf[key], taken[cell] = cell, true
                    break
                end
            end
        end
        if i >= #CELLS then break end
    end
    -- a dyno just come into a cell: its readings were not sent while it had none, so its pull so far is told again
    for key in pairs(cellOf) do
        if not was[key] and told[key] and not told[key].finish then told[key].stale = true end
    end
    if #wanted > 0 then
        wantedAt = GetGameTimer()
        ensure()
    elseif dui and GetGameTimer() - wantedAt > IDLE_MS then
        release()
    end
    sendCells()
    return near
end

--- Each frame while a stand is up and this player is near it: its picture over its panel.
local function draw()
    if drawing then return end
    drawing = true
    CreateThread(function()
        local near, lookAt = {}, 0
        while next(stands) do
            local now = GetGameTimer()
            if now >= lookAt then
                lookAt = now + FAR_MS
                near = lookAround()
            end
            if #near > 0 and (up or still) then
                local cost = WhipCost.start()   -- /whipcost
                local w, h = DynoBed.SCREEN.width, DynoBed.SCREEN.height
                SetScriptGfxDrawOrder(4)
                SetScriptGfxDrawBehindPausemenu(true)
                for n = 1, #near do
                    local s = stands[near[n].entity]
                    if s then paint(s, w, h) end
                end
                SetTextRenderId(screenId)
                WhipCost.stop('dyno: the screens drawn on their stands', cost)
                Wait(0)
            else
                Wait(#near > 0 and 50 or FAR_MS)
            end
        end
        drawing = false
        cellOf = {}
        release()
    end)
end

--- A stand (a whip_dyno_screen prop) is up for the dyno `key`, with its screen's face (DynoBed.faceOf) if it has one.
---@param entity number
---@param key string
---@param faceModel string|nil  the face standing with it
function DynoScreen.put(entity, key, faceModel)
    stands[entity] = { quad = quadOf(entity), key = key, rt = faceModel and target(faceModel) or nil }
    makeStill()
    draw()
end

--- A stand is gone. With the last one the browser goes too.
---@param entity number
function DynoScreen.take(entity)
    local s = stands[entity]
    stands[entity] = nil
    if s and s.rt then untarget(s.rt) end
end

--- A run begins on the dyno `key`. `id`: the server's, for a run that may be shown again (the beds stood again): a
--- run already on its screen is not begun again there, and keeps the run before it.
---@param key string
---@param run table  Dyno.begin's
---@param car table  the model's car
---@param id integer|nil
function DynoScreen.start(key, run, car, id)
    local t = told[key]
    if id ~= nil and t and t.id == id then return end
    runs = runs + 1
    local start = json.encode({ type = 'start', bay = key, n = runs, mode = run.mode == 'road' and 'road' or 'power',
                                from = run.rpmFrom, to = run.rpmTo, turbo = car.turbo and car.turbo.psi or 0 })
    told[key] = { start = start, stale = true, n = runs, id = id }
    liveAt[key] = 0
    send(start)
end

--- Has the dyno `key`'s screen been told the end of the run `id` already?
---@param key string
---@param id integer|nil
---@return boolean
function DynoScreen.ended(key, id)
    local t = told[key]
    return id ~= nil and t ~= nil and t.id == id and t.finish ~= nil
end

--- Is the dyno `key`'s pull so far to be told again (DynoScreen.trace)? Only while its screen is in a cell of a
--- browser that is up.
---@param key string
---@return boolean
function DynoScreen.stale(key)
    local t = told[key]
    return t ~= nil and t.stale == true and cellOf[key] ~= nil and dui ~= nil and up
end

--- A pull's readings (its trace) as the page takes them: [[rpm, hp, tq, psi, n2o], ...].
local function pullPoints(tr)
    local points = {}
    for n = 1, tr.count do
        points[n] = { math.floor(tr.rpm[n] + 0.5), round(tr.hp[n]), round(tr.tq[n]), round(tr.psi[n]), tr.nitrous[n] and 1 or 0 }
    end
    return points
end

--- A road run's readings (its trace) as the page takes them: [[seconds, mph, n2o], ...].
local function roadPoints(tr)
    local points = {}
    for n = 1, tr.count do
        points[n] = { math.floor(tr.t[n] * 100 + 0.5) / 100, round(tr.mph[n]), tr.nitrous[n] and 1 or 0 }
    end
    return points
end

--- The pull so far (run.trace) told again: for a screen that has just come into view, or a browser that has just
--- come up.
---@param key string
---@param run table
function DynoScreen.trace(key, run)
    local t = told[key]
    if not t then return end
    t.stale = false
    local tr = run.trace
    if tr.count == 0 then return end
    send(json.encode({ type = 'trace', bay = key, points = run.mode == 'road' and roadPoints(tr) or pullPoints(tr) }))
end

-- The reading now, made in place: no table and encoder ten times a second for each dyno. The keys are the dynos' own
-- (DynoBed.KEYS) and the phases PHASE's, so nothing in it needs escaping. `mph` and `s` (seconds from the launch) are
-- a road run's; `shake` says the car is wobbling.
local LIVE = '{"type":"live","bay":"%s","phase":"%s","gear":%d,"rpm":%d,"hp":%.1f,"tq":%.1f,"psi":%.1f,"n2o":%s,'
    .. '"mph":%.1f,"s":%.2f,"shake":%s}'

--- The run's latest reading on the dyno `key`, at most every LIVE_MS. `shake`: its car is wobbling on the rollers.
---@param key string
---@param run table
---@param shake boolean|nil
function DynoScreen.live(key, run, shake)
    if not (dui and up and cellOf[key]) then return end
    local at = GetGameTimer()
    if at - (liveAt[key] or 0) < LIVE_MS then return end
    liveAt[key] = at
    local now = run.now
    send(LIVE:format(key, PHASE[now.phase] or '', now.gear, math.floor(now.rpm + 0.5), now.hp, now.tq, now.psi,
        now.nitrous and 'true' or 'false', now.mph or 0.0, now.since or 0.0, shake and 'true' or 'false'))
end

--- The run on the dyno `key` is over: its curve and its peaks, when it was played to its end, or as far as its pull
--- got when it was stopped short (run.cut: the sheet says it is incomplete) or its car came off the rollers
--- (run.crash: the sheet says so); a road run's times to its marks the same way. They stay on its stand.
---@param key string
---@param run table  finished (its curve and peaks worked out)
---@param finished boolean
function DynoScreen.finish(key, run, finished)
    local t = told[key]
    if not t then return end
    local short = run.cut ~= nil or run.crash ~= nil or run.capped == true
    local msg = { type = 'end', bay = key, n = t.n, finished = false, incomplete = short or nil,
                  crashed = run.crash ~= nil or nil }
    local peak = run.peak
    if run.mode == 'road' then
        -- the road run: its times to each mark (false: not reached) and its readings, as far as it got
        if (finished or short) and run.road and run.trace.count > 1 then
            local times = {}
            for i, m in ipairs(Dyno.ROAD_MARKS) do
                local secs = run.road[m]
                times[i] = secs and math.floor(secs * 100 + 0.5) / 100 or false
            end
            msg.finished, msg.points = true, roadPoints(run.trace)
            msg.road = { times = times, top = round(run.road.top), psi = round(peak and peak.psi or 0) }
        end
    elseif (finished or short) and peak and peak.hp and peak.tq and run.curve and #run.curve > 1 then
        local curve = {}
        for n, p in ipairs(run.curve) do curve[n] = { p.rpm, round(p.hp), round(p.tq), round(p.psi), p.nitrous and 1 or 0 } end
        msg.finished, msg.curve = true, curve
        msg.peak = { hp = round(peak.hp.hp), hpRpm = peak.hp.rpm, tq = round(peak.tq.tq), tqRpm = peak.tq.rpm, psi = round(peak.psi) }
    end
    t.finish, t.stale = json.encode(msg), false
    send(t.finish)
end

--- The dyno `key` has nothing to show: it stands ready.
---@param key string
function DynoScreen.clear(key)
    if not told[key] then return end
    told[key] = nil
    send(json.encode({ type = 'clear', bay = key }))
end

-- ============================================
-- The ECU program (client/dyno_ecu.lua)
-- ============================================
-- The page draws the program in the dyno's cell in place of its run (html/dyno/screen.js: tune, tuneState, tuneCurves,
-- tuneCursor). It only paints: what it shows is all said here.

--- The ECU program opens on the dyno `key`'s screen: `info` is { car, maxPoints, layout, sliders }.
---@param key string
---@param info table
function DynoScreen.tuneOpen(key, info)
    local msg = { type = 'tune', bay = key, open = true }
    for k, v in pairs(info) do msg[k] = v end
    tunes[key] = { open = json.encode(msg), state = {} }
    send(tunes[key].open)
end

--- What the program shows changed: any of { values, focus, hover, pressed, points, changes, over, dirty, status, view }.
---@param key string
---@param st table
function DynoScreen.tuneState(key, st)
    local t = tunes[key]
    if not t then return end
    local msg = { type = 'tuneState', bay = key }
    for k, v in pairs(st) do t.state[k], msg[k] = v, v end
    send(json.encode(msg))
end

--- The preview: the car's pull without the tune and with it ({ rpm, stockHp, stockTq, tuneHp, tuneTq }).
---@param key string
---@param curves table
function DynoScreen.tuneCurves(key, curves)
    local t = tunes[key]
    if not t then return end
    local msg = { type = 'tuneCurves', bay = key }
    for k, v in pairs(curves) do msg[k] = v end
    t.curves = json.encode(msg)
    send(t.curves)
end

--- The operator's cursor, in the program's pixels (nil: hidden). Made in place: it moves often.
---@param key string
---@param x number|nil
---@param y number|nil
function DynoScreen.tuneCursor(key, x, y)
    local t = tunes[key]
    if not t then return end
    if x and y then
        t.cursor = { math.floor(x), math.floor(y) }
        send(('{"type":"tuneCursor","bay":"%s","x":%d,"y":%d}'):format(key, t.cursor[1], t.cursor[2]))
    else
        t.cursor = nil
        send(('{"type":"tuneCursor","bay":"%s","x":null,"y":null}'):format(key))
    end
end

--- Up close on the dyno `key`'s screen (this player tunes there), or no longer (nil): the browser is made again at
--- the size wanted, and told everything it showed.
---@param key string|nil
function DynoScreen.sharp(key)
    if sharpKey == key then return end
    sharpKey = key
    local want = key and SHARP or 1.0
    if want == scale then return end
    scale = want
    if dui then
        release()
        ensure()
    end
end

--- The program on the dyno `key` closed: its screen shows what it showed before.
---@param key string
function DynoScreen.tuneClose(key)
    if not tunes[key] then return end
    tunes[key] = nil
    send(json.encode({ type = 'tune', bay = key, open = false }))
end

--- The dyno `key`'s screen in the world, for a camera to frame it: its middle, the way it faces (out of the picture),
--- which way is up on it, its width and height in metres, and which way is right on it (the picture's left to right,
--- as it is drawn); nil when its stand is not up here.
---@param key string
---@return vector3|nil centre, vector3 facing, vector3 up, number width, number height, vector3 right
function DynoScreen.where(key)
    for entity, s in pairs(stands) do
        if s.key == key and DoesEntityExist(entity) then
            local q = s.quad
            local rx, ry, rz, ux, uy, uz = q[4], q[5], q[6], q[7], q[8], q[9]
            -- square to the picture (right × up), the way the stand faces (its -Y: away from its forward), so a tilted
            -- face is looked at straight
            local nx, ny, nz = ry * uz - rz * uy, rz * ux - rx * uz, rx * uy - ry * ux
            local len = math.sqrt(nx * nx + ny * ny + nz * nz)
            local fwd = GetEntityForwardVector(entity)
            local sign = (nx * fwd.x + ny * fwd.y + nz * fwd.z > 0.0) and -1.0 or 1.0
            local ulen = math.sqrt(ux * ux + uy * uy + uz * uz)
            local rlen = math.sqrt(rx * rx + ry * ry + rz * rz)
            return vector3(q[1], q[2], q[3]), vector3(sign * nx / len, sign * ny / len, sign * nz / len),
                vector3(ux / ulen, uy / ulen, uz / ulen), DynoBed.SCREEN.width, DynoBed.SCREEN.height,
                vector3(rx / rlen, ry / rlen, rz / rlen)
        end
    end
    return nil, vector3(0, 0, 0), vector3(0, 0, 1), 0.0, 0.0, vector3(1, 0, 0)
end

-- This resource stopping: the browser goes with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then
        stands = {}
        for name in pairs(targets) do ReleaseNamedRendertarget(name) end
        targets = {}
        release()
    end
end)
