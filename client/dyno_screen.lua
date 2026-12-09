-- ============================================
-- whip_autos — the dyno's screens (client)
-- ============================================
-- The picture on each dyno's screen stand, drawn over the stand's dark panel each frame (WorldQuad, whip_core's).
-- Every dyno's run is shown on its own stand, whoever drives it (client/dyno_live.lua says what each one shows):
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

local PHASE = { [Dyno.SPIN] = 'spin', [Dyno.HOLD] = 'hold', [Dyno.PULL] = 'pull', [Dyno.COAST] = 'coast' }

local dui, up = nil, false
local refusedAt = -RETRY_MS
local wantedAt = 0
--- The ready picture: true once made, false when this game could not make it, nil before the first stand.
local still = nil
--- The stands up: [prop] = { quad = its picture in the world (centre, right and up, nine numbers), key = its dyno }.
local stands = {}
--- What each dyno's screen was told, as JSON, to tell a browser made later: [key] = { start, trace, finish }. No
--- entry: it stands ready.
local told = {}
--- Which dyno is in which cell: [key] = cell, and the cells' dynos as the page was last told.
local cellOf, sentCells = {}, nil
local liveAt = {}
local drawing = false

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
    local ok, made = pcall(CreateDui, ('nui://%s/html/dyno/screen.html'):format(GetCurrentResourceName()), PAGE_W, PAGE_H)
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
        for _, t in pairs(told) do
            if t.start then SendDuiMessage(made, t.start) end
            if t.trace then SendDuiMessage(made, t.trace) end
            if t.finish then SendDuiMessage(made, t.finish) end
        end
        sentCells = nil
        sendCells()
    end)
end

--- The ready picture made, once.
local function makeStill()
    if still ~= nil then return end
    still = false
    if type(CreateRuntimeTextureFromImage) ~= 'function' then return end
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
        if told[n.key] and not wanted[n.key] then wanted[#wanted + 1] = n.key; wanted[n.key] = true end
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
                for n = 1, #near do
                    local s = stands[near[n].entity]
                    if s then
                        local q, cell = s.quad, up and CELLS[cellOf[s.key] or 0]
                        if cell then
                            WorldQuad.draw(TXD, TEX, q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], w, h,
                                cell.u0, cell.v0, cell.u1, cell.v1, 255, 255, 255, 255)
                        elseif still then
                            WorldQuad.draw(STILL_TXD, STILL_TEX, q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9], w, h,
                                0.0, 0.0, 1.0, 1.0, 255, 255, 255, 255)
                        end
                    end
                end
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

--- A stand (a whip_dyno_screen prop) is up for the dyno `key`.
---@param entity number
---@param key string
function DynoScreen.put(entity, key)
    stands[entity] = { quad = quadOf(entity), key = key }
    makeStill()
    draw()
end

--- A stand is gone. With the last one the browser goes too.
---@param entity number
function DynoScreen.take(entity)
    stands[entity] = nil
end

--- A run begins on the dyno `key`.
---@param key string
---@param run table  Dyno.begin's
---@param car table  the model's car
function DynoScreen.start(key, run, car)
    local start = json.encode({ type = 'start', bay = key, from = run.rpmFrom, to = run.rpmTo, turbo = car.turbo and car.turbo.psi or 0 })
    told[key] = { start = start }
    liveAt[key] = 0
    send(start)
end

--- The pull so far, up to reading `i`: for a game that came in mid-run.
---@param key string
---@param run table
---@param i integer
function DynoScreen.trace(key, run, i)
    local t = told[key]
    if not t then return end
    local points, last = {}, nil
    for n = 1, i do
        if run.phase[n] == Dyno.PULL and (not last or run.rpm[n] >= last + 4) then
            last = run.rpm[n]
            points[#points + 1] = { math.floor(run.rpm[n] + 0.5), round(run.hp[n]), round(run.tq[n]), round(run.psi[n]), run.nitrous[n] and 1 or 0 }
        end
    end
    if #points == 0 then return end
    t.trace = json.encode({ type = 'trace', bay = key, points = points })
    send(t.trace)
end

--- The run's reading `i` on the dyno `key`, at most every LIVE_MS.
---@param key string
---@param run table
---@param i integer
function DynoScreen.live(key, run, i)
    if not (dui and up and cellOf[key]) then return end
    local now = GetGameTimer()
    if now - (liveAt[key] or 0) < LIVE_MS then return end
    liveAt[key] = now
    send(json.encode({
        type = 'live', bay = key, phase = PHASE[run.phase[i]], gear = run.gear[i], rpm = math.floor(run.rpm[i] + 0.5),
        hp = round(run.hp[i]), tq = round(run.tq[i]), psi = round(run.psi[i]), n2o = run.nitrous[i] == true,
    }))
end

--- The run on the dyno `key` is over: its curve and its peaks, when it was played to its end. They stay on its stand.
---@param key string
---@param run table  finished (its curve and peaks worked out)
---@param finished boolean
function DynoScreen.finish(key, run, finished)
    local t = told[key]
    if not t then return end
    local msg = { type = 'end', bay = key, finished = false }
    local peak = run.peak
    if finished and peak and peak.hp and peak.tq and run.curve then
        local curve = {}
        for n, p in ipairs(run.curve) do curve[n] = { p.rpm, round(p.hp), round(p.tq), round(p.psi), p.nitrous and 1 or 0 } end
        msg.finished, msg.curve = true, curve
        msg.peak = { hp = round(peak.hp.hp), hpRpm = peak.hp.rpm, tq = round(peak.tq.tq), tqRpm = peak.tq.rpm, psi = round(peak.psi) }
    end
    t.finish = json.encode(msg)
    t.trace = nil
    send(t.finish)
end

--- The dyno `key` has nothing to show: it stands ready.
---@param key string
function DynoScreen.clear(key)
    if not told[key] then return end
    told[key] = nil
    send(json.encode({ type = 'clear', bay = key }))
end

-- This resource stopping: the browser goes with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then
        stands = {}
        release()
    end
end)
