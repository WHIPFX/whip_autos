-- ============================================
-- whip_autos — the dyno's screens (client)
-- ============================================
-- The picture on each dyno's screen stand. Every dyno's run is shown on its own stand, whoever drives it
-- (client/dyno_live.lua says what each one shows):
--   * Each stand's picture is its face's texture, a prop under the stand's glass: the faces' dictionary
--     (whip_dyno_screens) has two textures swapped at run time (AddReplaceTexture, as whip_fuel's dials), the browser's
--     page for the live faces and the still for the ready one. Each live face's UVs take its own cell of the page, so
--     a stand with a cell wears that cell's face (DynoBed.FACES), every other stand READY_FACE. Nothing is drawn each
--     frame, and a swap belongs to no model, so a restart of this resource leaves the faces working.
--   * One browser for every stand: a page of this resource (html/dyno/screen.html) laid out as an atlas of cells.
--     The nearest stand with a run, or a run's result, takes the full-size cell, the others half-size ones.
--   * A stand with nothing to show, or none of the cells, shows the page as it stands ready, from a picture of it
--     (html/dyno/ready.png: made again when the page's look changes). One texture for them all, made with the first
--     stand. So does a stand with a cell until the browser is shown on the live faces: their own texture is black.
--   * The browser is made when a cell is first wanted and given back IDLE_MS after the last one went. What each
--     dyno's screen was told is kept, and told again to a browser made later. It is shown on the live faces once it
--     has been told it all and had time to draw it. Made again at another size (sharp), the one on the faces stays
--     there, told everything, until the new one is shown.
--   * The page is told only what changed: a run starting, its reading LIVE_MS apart with what its trace has gained
--     since the last, its end, which dyno is in which cell. It draws what it is told and works nothing out.
--   * Cells go only to the stands this player is within RANGE of.

DynoScreen = {}

--- The browser's page as a texture: a browser made while another is still on the faces takes the other name.
local TXD, PAGE_TEX = 'whip_dyno_dui', { 'screen', 'screen2' }
local STILL_TXD, STILL_TEX, STILL_FILE = 'whip_dyno_still', 'ready', 'html/dyno/ready.png'
--- The faces' dictionary and the two textures in it that are swapped (the header).
local SCREENS_TXD, LIVE_TEX, READY_TEX = 'whip_dyno_screens', 'whip_dyno_live', 'whip_dyno_ready'
--- The atlas (pixels), and its cells { x, y, w, h }: the first full size, the others half. Face n's UVs are cell n's.
local PAGE_W, PAGE_H = 1280, 1080
local CELLS = { { 0, 0, 1280, 720 }, { 0, 720, 640, 360 }, { 640, 720, 640, 360 } }
local RANGE = 30.0         -- metres a stand is given a cell from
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
-- SHARP times as big (the page draws at that scale), so its face is sharper.
local SHARP = 1.5
local sharpKey = nil       -- the dyno this player tunes, or nil
local scale = 1.0          -- the size the browser is made at

--- The browser: up once its page's texture is made (it is told everything from then), shown once it has had time to
--- draw that (it goes on the live faces), and the name of its texture (PAGE_TEX).
local dui, up, shown, pageTex = nil, false, false, PAGE_TEX[1]
--- The browser on the live faces while a new one at another size comes up (sharp): { dui, tex, scale }, or nil. It is
--- told everything the new one is, and goes once the new one is on the faces in its place.
local kept = nil
local refusedAt = -RETRY_MS
local wantedAt = 0
--- The ready picture: true once made, false when this game could not make it, nil before the first stand.
local still = nil
--- The stands up: [prop] = { quad = its picture in the world (centre, right and up, nine numbers), key = its dyno,
--- setFace = its bed's DynoBay.face (nil: a stand that wears none), face = the face model it wears, swapping = a face
--- on its way }.
local stands = {}
--- The faces' dictionary held in memory (a swap finds its texture only in a loaded one), and the swaps made: the
--- browser's texture on the live faces (PAGE_TEX; nil: none, the faces' own black) and the still on the ready one.
local screensHeld, liveTex, readySwapped = false, nil, false
local screensRefusedAt = -RETRY_MS
local REFUSED_MS = 30000   -- a face model that timed out is asked for again after this long
local QUICK_MS = 1000      -- refused sooner than this: the game refused it, and it is not asked for again
--- [model] = when it could not be made (math.huge: never again). The game may throw on one, so a model not yet made
--- is asked for by one stand (facesAsking) while the others wait.
local facesRefused, facesMade, facesAsking = {}, {}, {}
local lookNow = false      -- a stand just came up: hand out its face at the next frame, not the next look round
--- What each dyno's screen was told: [key] = { start, finish = its run's start and end (JSON), told again to a browser
--- made later; n = the run's number on the page, id = its server id (nil: this game's own, not yet known); run = the
--- run whose readings it is being told, sent = how many of that run's trace the page has, liveAt = when it was last
--- told its reading }. No entry: it stands ready.
local told = {}
--- The dynos whose car is being tuned (client/dyno_ecu.lua: the ECU program on its screen): [key] = { open = how the
--- program opened (JSON), state = everything changed since (merged), curves = the preview (JSON), cursor = where the
--- cursor is (JSON) }. A dyno being tuned wants a cell as one with a run does, and a browser made later is told it all
--- again.
local tunes = {}
local runs = 0          -- runs numbered as they start here
--- Which dyno is in which cell: [key] = cell, and the cells' dynos as the page was last told.
local cellOf, sentCells = {}, nil
local watching = false

local tenth = Dyno.tenth
local function hundredth(v) return math.floor(v * 100 + 0.5) / 100 end

--- A message for the page about the dyno `key`, as JSON: `fields`, with its type and its dyno.
local function message(kind, key, fields)
    local msg = { type = kind, bay = key }
    for k, v in pairs(fields) do msg[k] = v end
    return json.encode(msg)
end

--- The browser given back, and one kept on the faces with it: the live swap first (the texture it swapped in goes
--- with its browser).
local function release()
    if liveTex then
        RemoveReplaceTexture(SCREENS_TXD, LIVE_TEX)
        liveTex = nil
    end
    up, shown = false, false
    if dui then DestroyDui(dui) end
    if kept then DestroyDui(kept.dui) end
    dui, kept = nil, nil
    sentCells = nil
end

--- A new browser that did not come up goes; the one kept on the faces (sharp) is the browser again, at its own size.
--- With none kept, everything goes (release).
local function dropNew()
    if not kept then return release() end
    if dui then DestroyDui(dui) end
    dui, pageTex, scale, up, shown, sentCells = kept.dui, kept.tex, kept.scale, true, true, nil
    kept = nil
end

local function send(json_)
    if dui and up then SendDuiMessage(dui, json_) end
    if kept then SendDuiMessage(kept.dui, json_) end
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

--- The browser made (not waited on: the stands show the ready picture, or the browser kept, until it is shown).
local function ensure()
    if dui then return end
    if GetGameTimer() - refusedAt < RETRY_MS then return end
    local ok, made = pcall(CreateDui, ('nui://%s/html/dyno/screen.html?scale=%g'):format(GetCurrentResourceName(), scale),
        math.floor(PAGE_W * scale), math.floor(PAGE_H * scale))
    if not ok or not made then
        refusedAt = GetGameTimer()
        return
    end
    local name = (kept and kept.tex == PAGE_TEX[1]) and PAGE_TEX[2] or PAGE_TEX[1]
    dui, up, shown, pageTex = made, false, false, name
    CreateThread(function()
        local deadline = GetGameTimer() + 5000
        while dui == made and not IsDuiAvailable(made) and GetGameTimer() < deadline do Wait(50) end
        if dui ~= made then return end
        if not IsDuiAvailable(made) then
            refusedAt = GetGameTimer()
            dropNew()
            return
        end
        -- the texture is made once the page is up, or the screen is blank
        CreateRuntimeTextureFromDuiHandle(CreateRuntimeTxd(TXD), name, GetDuiHandle(made))
        up = true
        local function tellAll()
            for _, t in pairs(told) do
                SendDuiMessage(made, t.start)
                if t.finish then SendDuiMessage(made, t.finish) else t.sent = 0 end
            end
            for key, t in pairs(tunes) do
                SendDuiMessage(made, t.open)
                if next(t.state) then SendDuiMessage(made, message('tuneState', key, t.state)) end
                if t.curves then SendDuiMessage(made, t.curves) end
                if t.cursor then SendDuiMessage(made, t.cursor) end
            end
            sentCells = nil
            sendCells()
        end
        tellAll()
        for i, ms in ipairs(RETELL_MS) do
            Wait(ms)
            if dui ~= made or not up then return end
            tellAll()
            if i == 1 then
                -- told it all twice, with time to draw it: on the live faces at the next look round (swapTextures)
                shown, lookNow = true, true
            end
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

--- The faces' dictionary held, and its textures swapped for the browser's page once it is shown and for the still. A
--- browser kept on the faces (sharp) goes once the new one's page is swapped on in its place, in the same frame.
---@async
local function swapTextures()
    if not screensHeld then
        if GetGameTimer() - screensRefusedAt < RETRY_MS then return end
        screensHeld = Whip.core:LoadTextureDict(SCREENS_TXD, 2000) == true
        if not screensHeld then
            screensRefusedAt = GetGameTimer()
            return
        end
    end
    if shown and liveTex ~= pageTex then
        if liveTex then RemoveReplaceTexture(SCREENS_TXD, LIVE_TEX) end
        AddReplaceTexture(SCREENS_TXD, LIVE_TEX, TXD, pageTex)
        liveTex = pageTex
        lookNow = true   -- the stands with a cell get their live faces at the next look round
    end
    if kept and liveTex == pageTex then
        DestroyDui(kept.dui)
        kept = nil
    end
    if still and not readySwapped then
        AddReplaceTexture(SCREENS_TXD, READY_TEX, STILL_TXD, STILL_TEX)
        readySwapped = true
    end
end

--- Every swap taken back and the dictionary let go: the last stand went, or this resource stops. Never waits.
local function unswap()
    release()
    if readySwapped then
        RemoveReplaceTexture(SCREENS_TXD, READY_TEX)
        readySwapped = false
    end
    if screensHeld then
        SetStreamedTextureDictAsNoLongerNeeded(SCREENS_TXD)
        screensHeld = false
    end
end

--- A stand put in `model`'s face (nil: none), in a thread: the model loads.
local function swap(entity, s, model)
    s.swapping = true
    local first = model ~= nil and not facesMade[model]
    if first then facesAsking[model] = true end
    CreateThread(function()
        local began = GetGameTimer()
        local made = s.setFace(model)
        local gone = stands[entity] ~= s          -- the stand went meanwhile, its face with its bed
        if first then
            facesAsking[model] = nil
            if made then lookNow = true end      -- the stands waiting for it get it next frame
        end
        if model and made then facesMade[model] = true end
        if model and not made and not gone then
            -- at once: the game has no such model, or threw asking for it; slowly: it timed out
            facesRefused[model] = GetGameTimer() - began < QUICK_MS and math.huge or GetGameTimer()
        end
        if gone then return end
        s.face = made and model or nil
        s.swapping = false
    end)
end

--- Which face each stand wears: the face of its cell (DynoBed.FACES) for a stand with one, READY_FACE for every other.
--- Two stands of one dyno (one cell) never both wear its face: the nearer does. No live face before a browser's page is
--- swapped onto them (liveTex): their own texture is black.
---@param near table  lookAround's
local function handOutFaces(near)
    local live, used = {}, {}
    for _, n in ipairs(liveTex and near or {}) do
        local face = DynoBed.FACES[cellOf[n.key] or 0]
        if face and not used[face] then live[n.entity], used[face] = face, true end
    end
    local now = GetGameTimer()
    for entity, s in pairs(stands) do
        local model = live[entity] or DynoBed.READY_FACE
        local refused = facesRefused[model]
        if s.setFace and not s.swapping and s.face ~= model and not facesAsking[model]
            and not (refused and now - refused < REFUSED_MS) then
            swap(entity, s, model)
        end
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
    -- a dyno just come into a cell: it was sent nothing while it had none, so its next reading brings the whole run so far
    for key in pairs(cellOf) do
        if not was[key] and told[key] then told[key].sent = 0 end
    end
    if #wanted > 0 then
        wantedAt = GetGameTimer()
        ensure()
    elseif dui and GetGameTimer() - wantedAt > IDLE_MS then
        release()
    end
    sendCells()
    handOutFaces(near)
    return near
end

--- While a stand is up: a look round every FAR_MS (sooner when a stand comes up, a face is made or a browser is shown).
--- Nothing is drawn each frame: the faces show the swapped textures by themselves.
local function watch()
    if watching then return end
    watching = true
    CreateThread(function()
        local lookAt = 0
        while next(stands) do
            local now = GetGameTimer()
            if now >= lookAt or lookNow then
                lookAt, lookNow = now + FAR_MS, false
                local cost = WhipCost.start()   -- /whipcost
                lookAround()
                WhipCost.stop('dyno: the screens looked round', cost)
                swapTextures()   -- may wait for the dictionary the first time: outside the timing
            end
            Wait(100)
        end
        watching = false
        cellOf = {}
        unswap()
    end)
end

--- A stand (a whip_dyno_screen prop) is up for the dyno `key`. Its face is handed out here (handOutFaces) and put on
--- by `setFace`: its bed's DynoBay.face, which takes a face model or nil and waits.
---@param entity number
---@param key string
---@param setFace (fun(model: string|nil): boolean)|nil  nil: a stand that wears no face
function DynoScreen.put(entity, key, setFace)
    stands[entity] = { quad = quadOf(entity), key = key, setFace = setFace }
    lookNow = true
    makeStill()
    watch()
end

--- A stand is gone, its face with its bed. With the last one the browser and the swaps go too.
---@param entity number
function DynoScreen.take(entity)
    stands[entity] = nil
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
    local road = run.mode == 'road'
    local start = message('start', key, { n = runs, mode = road and 'road' or 'power', from = run.rpmFrom, to = run.rpmTo,
                                          turbo = car.turbo and car.turbo.psi or 0, marks = road and Dyno.ROAD_MARKS or nil })
    told[key] = { start = start, n = runs, id = id, sent = 0, liveAt = 0 }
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

--- A run's readings (its trace) from the `from`th on, as the page takes them: a pull's [[rpm, hp, tq, psi, n2o], ...], a
--- road run's [[seconds, mph, n2o], ...].
local function pointsOf(run, from)
    local tr, road, points = run.trace, run.mode == 'road', {}
    for n = from, tr.count do
        local n2o = tr.nitrous[n] and 1 or 0
        points[#points + 1] = road and { hundredth(tr.t[n]), tenth(tr.mph[n]), n2o }
            or { math.floor(tr.rpm[n] + 0.5), tenth(tr.hp[n]), tenth(tr.tq[n]), tenth(tr.psi[n]), n2o }
    end
    return points
end

--- A road run's seconds to each of Dyno.ROAD_MARKS so far, as the page takes them: false for one not reached.
local function timesOf(run)
    local times = {}
    for i, mark in ipairs(Dyno.ROAD_MARKS) do
        local secs = run.road[mark]
        times[i] = secs and hundredth(secs) or false
    end
    return times
end

-- The reading now, made in place: it is sent ten times a second for each dyno. The keys are the dynos' own
-- (DynoBed.KEYS) and the phases PHASE's, so nothing in it needs escaping. `mph` is a road run's; `shake` says the car is
-- wobbling. Its last `%s` is more fields, or nothing: what the trace has gained, and a road run's times.
local LIVE = '{"type":"live","bay":"%s","phase":"%s","gear":%d,"rpm":%d,"hp":%.1f,"tq":%.1f,"psi":%.1f,"n2o":%s,'
    .. '"mph":%.1f,"shake":%s%s}'

--- The run's latest reading on the dyno `key`, at most every LIVE_MS while its screen is in a cell, with the readings its
--- trace has gained since the last: the whole trace so far for a screen just come into view, a browser just come up, or a
--- run worked out again. `shake`: its car is wobbling on the rollers.
---@param key string
---@param run table
---@param shake boolean|nil
function DynoScreen.live(key, run, shake)
    local t = told[key]
    if not (t and cellOf[key] and ((dui and up) or kept)) then return end   -- a browser kept on the faces still runs
    local at = GetGameTimer()
    if at - t.liveAt < LIVE_MS then return end
    t.liveAt = at
    if t.run ~= run then t.run, t.sent = run, 0 end
    local now, has, more = run.now, t.sent, ''
    t.sent = run.trace.count
    if t.sent > has then more = (',"has":%d,"points":%s'):format(has, json.encode(pointsOf(run, has + 1))) end
    if run.mode == 'road' then more = more .. ',"times":' .. json.encode(timesOf(run)) end
    send(LIVE:format(key, PHASE[now.phase] or '', now.gear, math.floor(now.rpm + 0.5), now.hp, now.tq, now.psi,
        now.nitrous and 'true' or 'false', now.mph or 0.0, shake and 'true' or 'false', more))
end

--- The run on the dyno `key` is over: its curve and its peaks, when it was played to its end, or as far as its pull
--- got when it was stopped short (run.cut: the sheet says it is incomplete) or its car came off the rollers
--- (run.crash: the sheet says so); a road run's readings and its times to its marks the same way. They stay on its stand.
---@param key string
---@param run table  finished (its curve and peaks worked out)
---@param finished boolean
function DynoScreen.finish(key, run, finished)
    local t = told[key]
    if not t then return end
    local short = run.cut ~= nil or run.crash ~= nil or run.capped == true
    local msg = { n = t.n, finished = false, incomplete = short or nil, crashed = run.crash ~= nil or nil }
    if finished or short then
        local points, peak = {}, nil
        if run.mode == 'road' then
            points, peak = pointsOf(run, 1), { times = timesOf(run), top = tenth(run.road.top) }
        elseif run.curve and #run.curve > 1 then
            for n, p in ipairs(run.curve) do points[n] = { p.rpm, tenth(p.hp), tenth(p.tq), tenth(p.psi), p.nitrous and 1 or 0 } end
            local hp, tq = run.peak.hp, run.peak.tq
            peak = { hp = tenth(hp.hp), hpRpm = hp.rpm, tq = tenth(tq.tq), tqRpm = tq.rpm, psi = tenth(run.peak.psi) }
        end
        if #points > 1 then msg.finished, msg.points, msg.peak = true, points, peak end
    end
    t.finish, t.run = message('end', key, msg), nil
    send(t.finish)
end

--- The dyno `key` has nothing to show: it stands ready.
---@param key string
function DynoScreen.clear(key)
    if not told[key] then return end
    told[key] = nil
    send(message('clear', key, {}))
end

--- This game's own run on the dyno `key`, begun with no id, is the server's run `id`: kept under it, so shown again it
--- is not begun again (DynoScreen.start) and its end is known (DynoScreen.ended). A run that has an id keeps it.
---@param key string
---@param id integer|nil
function DynoScreen.ownId(key, id)
    local t = told[key]
    if t and t.id == nil then t.id = id end
end

-- ============================================
-- The ECU program (client/dyno_ecu.lua)
-- ============================================
-- The page draws the program in the dyno's cell in place of its run (html/dyno/screen.js: tune, tuneState, tuneCurves,
-- tuneCursor). It only paints: what it shows is all said here.

--- The ECU program opens on the dyno `key`'s screen: `info` is { car, maxPoints, layout, sliders, steps }.
---@param key string
---@param info table
function DynoScreen.tuneOpen(key, info)
    info.open = true
    tunes[key] = { open = message('tune', key, info), state = {} }
    send(tunes[key].open)
end

--- What the program shows changed: any of { values, labels, focus, hover, pressed, points, changes, over, dirty, status,
--- view, hints }. `hints` ({ key | pad | mouse, text } each) are the keys of the player tuning, on their own screen
--- only.
---@param key string
---@param st table
function DynoScreen.tuneState(key, st)
    local t = tunes[key]
    if not t then return end
    for k, v in pairs(st) do t.state[k] = v end
    send(message('tuneState', key, st))
end

--- The preview: the car's pull without the tune and with it ({ rpm, stockHp, stockTq, tuneHp, tuneTq }).
---@param key string
---@param curves table
function DynoScreen.tuneCurves(key, curves)
    local t = tunes[key]
    if not t then return end
    t.curves = message('tuneCurves', key, curves)
    send(t.curves)
end

--- The operator's cursor, in the program's pixels: whip's circle when they are on a pad, else an arrow. Made in place:
--- it moves often.
---@param key string
---@param x number
---@param y number
---@param pad boolean|nil
function DynoScreen.tuneCursor(key, x, y, pad)
    local t = tunes[key]
    if not t then return end
    t.cursor = ('{"type":"tuneCursor","bay":"%s","x":%d,"y":%d,"pad":%s}'):format(key, math.floor(x), math.floor(y),
        pad == true and 'true' or 'false')
    send(t.cursor)
end

--- Up close on the dyno `key`'s screen (this player tunes there), or no longer (nil): the browser is made again at
--- the size wanted, and told everything it showed. The one on the live faces stays there until the new one is shown
--- (swapTextures); one not on them yet just goes. Nothing waits.
---@param key string|nil
function DynoScreen.sharp(key)
    if sharpKey == key then return end
    sharpKey = key
    local want = key and SHARP or 1.0
    if want == scale then return end
    local was = scale
    scale = want
    if not dui then return end
    -- back to the size of the one still on the faces: it is the browser again
    if kept and kept.scale == want then return dropNew() end
    if liveTex == pageTex then
        kept = { dui = dui, tex = pageTex, scale = was }
    else
        DestroyDui(dui)
    end
    dui, up, shown, sentCells = nil, false, false, nil
    ensure()
    if not dui then dropNew() end   -- refused: the one on the faces stays
end

--- The program on the dyno `key` closed: its screen shows what it showed before.
---@param key string
function DynoScreen.tuneClose(key)
    if not tunes[key] then return end
    tunes[key] = nil
    send(message('tune', key, { open = false }))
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

-- This resource stopping: the browser and the swaps go with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then
        stands = {}
        unswap()
    end
end)
