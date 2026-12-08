-- ============================================
-- whip_autos — the dyno's screen (client)
-- ============================================
-- The picture on the dyno's screen stand: a page of this resource (html/dyno/screen.html) drawn by a browser of its
-- own into a texture, and that texture drawn over the stand's dark panel each frame (WorldQuad, whip_core's).
--   * One browser, made when a stand is put up and given back IDLE_MS after the last one went. Every stand shows
--     the same picture: this player's own run.
--   * The page is told only what changed: a run starting, its reading LIVE_MS apart, its end.
--   * Drawn only on the stands this player is within RANGE of.

DynoScreen = {}

local TXD, TEX = 'whip_dyno_dui', 'screen'
local PAGE_W, PAGE_H = 1280, 720
local RANGE = 30.0         -- metres the picture is drawn from
local FAR_MS = 500         -- how often the player's distance is taken
local IDLE_MS = 20000      -- the browser is given back this long after the stand went
local RETRY_MS = 30000     -- a browser that would not come up is not asked for again for this long
local LIVE_MS = 100        -- a run's reading goes to the page this often

local PHASE = { [Dyno.SPIN] = 'spin', [Dyno.HOLD] = 'hold', [Dyno.PULL] = 'pull', [Dyno.COAST] = 'coast' }

local dui, up = nil, false
local refusedAt = -RETRY_MS
--- The stands the picture is on: [prop] = its picture in the world (centre, right and up, nine numbers).
local stands = {}
local drawing = false
--- What the page was last told of a run's start and its end, as JSON: sent again to a browser made later.
local told = { start = nil, finish = nil }
local liveAt = 0

local function round(v) return math.floor(v * 10 + 0.5) / 10 end

--- The browser given back.
local function release()
    up = false
    if dui then DestroyDui(dui) end
    dui = nil
end

--- The browser made (not waited on: the picture draws once it is up).
local function ensure()
    if dui then return end
    if GetGameTimer() - refusedAt < RETRY_MS then return end
    local made = CreateDui(('nui://%s/html/dyno/screen.html'):format(GetCurrentResourceName()), PAGE_W, PAGE_H)
    if not made then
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
        if told.start then SendDuiMessage(made, told.start) end
        if told.finish then SendDuiMessage(made, told.finish) end
    end)
end

local function send(json_)
    if dui and up then SendDuiMessage(dui, json_) end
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

--- Each frame while a stand is up and this player is near it: the picture over its panel.
local function draw()
    if drawing then return end
    drawing = true
    CreateThread(function()
        local near, lookAt = {}, 0       -- the stands in range, looked for again every FAR_MS
        while next(stands) do
            local now = GetGameTimer()
            if now >= lookAt then
                lookAt = now + FAR_MS
                near = {}
                local me = GetEntityCoords(PlayerPedId())
                for entity, q in pairs(stands) do
                    if DoesEntityExist(entity) and #(me - vector3(q[1], q[2], q[3])) <= RANGE then near[#near + 1] = q end
                end
            end
            if #near > 0 and up then
                local cost = WhipCost.start()   -- /whipcost
                for n = 1, #near do
                    local q = near[n]
                    WorldQuad.draw(TXD, TEX, q[1], q[2], q[3], q[4], q[5], q[6], q[7], q[8], q[9],
                        DynoBed.SCREEN.width, DynoBed.SCREEN.height, 0.0, 0.0, 1.0, 1.0, 255, 255, 255, 255)
                end
                WhipCost.stop('dyno: the screens drawn on their stands', cost)
                Wait(0)
            else
                Wait(#near > 0 and 50 or FAR_MS)
            end
        end
        drawing = false
    end)
end

--- The picture goes on this stand (a whip_dyno_screen prop) too.
---@param entity number
function DynoScreen.put(entity)
    stands[entity] = quadOf(entity)
    ensure()
    draw()
end

--- A stand is gone. With the last one the browser is given back, if no other is put up meanwhile.
---@param entity number
function DynoScreen.take(entity)
    stands[entity] = nil
    if next(stands) then return end
    SetTimeout(IDLE_MS, function()
        if not next(stands) then release() end
    end)
end

--- A run begins.
---@param run table  the rig's (Dyno.begin's)
---@param car table  DynoRig.read's
function DynoScreen.start(run, car)
    told.start = json.encode({ type = 'start', from = run.rpmFrom, to = run.rpmTo, turbo = car.turbo and car.turbo.psi or 0 })
    told.finish = nil
    liveAt = 0
    send(told.start)
end

--- The run's reading `i`, at most every LIVE_MS.
---@param run table
---@param i integer
function DynoScreen.live(run, i)
    local now = GetGameTimer()
    if now - liveAt < LIVE_MS then return end
    liveAt = now
    if not (dui and up) then return end
    send(json.encode({
        type = 'live', phase = PHASE[run.phase[i]], gear = run.gear[i], rpm = math.floor(run.rpm[i] + 0.5),
        hp = round(run.hp[i]), tq = round(run.tq[i]), psi = round(run.psi[i]), n2o = run.nitrous[i] == true,
    }))
end

--- The run is over: its curve and its peaks, when it was played to its end.
---@param run table
---@param finished boolean
function DynoScreen.finish(run, finished)
    local msg = { type = 'end', finished = false }
    local peak = run.peak
    if finished and peak and peak.hp and peak.tq and run.curve then
        local curve = {}
        for n, p in ipairs(run.curve) do curve[n] = { p.rpm, round(p.hp), round(p.tq), round(p.psi), p.nitrous and 1 or 0 } end
        msg.finished, msg.curve = true, curve
        msg.peak = { hp = round(peak.hp.hp), hpRpm = peak.hp.rpm, tq = round(peak.tq.tq), tqRpm = peak.tq.rpm, psi = round(peak.psi) }
    end
    told.finish = json.encode(msg)
    send(told.finish)
end

-- This resource stopping: the browser goes with it. (Nothing here waits.)
AddEventHandler('onResourceStop', function(res)
    if res == GetCurrentResourceName() then
        stands = {}
        release()
    end
end)
