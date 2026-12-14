-- whip_autos test harness (plain Lua 5.4, no game): stand-ins for FiveM, whip_core and whip_rope, enough to run the
-- resource's config, the shared files the dyno needs, the dyno's server files (server/dyno.lua, server/ecu.lua) and what
-- its screens' page is told (client/dyno_screen.lua). H.load() gives a fresh copy of every file with the clock at
-- nought, H.loadScreen() the screens' after it; H.advance(ms) moves the clock on, running threads and timers as they
-- fall due; H.setConfig changes a setting as an admin's save does.

local H = { passes = 0, failures = 0 }

local here = arg[0]:match('^(.*)[\\/][^\\/]*$') or '.'
H.root = here .. '/..'

--- The stand-ins, made globals by install() below: set through a table, so the language server does not take them for
--- the game's own natives and exports when it checks the resource.
local G = {}
local function install()
    for k, v in pairs(G) do rawset(_G, k, v) end
end

-- ============================================================================
-- vector3 (CfxLua's: arithmetic, # for length, its own type)
-- ============================================================================

local V = {}
V.__index = V
local function vec(x, y, z) return setmetatable({ x = x + 0.0, y = y + 0.0, z = z + 0.0 }, V) end
V.__add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__sub = function(a, b) return vec(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__mul = function(a, b)
    if type(a) == 'number' then a, b = b, a end
    return vec(a.x * b, a.y * b, a.z * b)
end
V.__div = function(a, b) return vec(a.x / b, a.y / b, a.z / b) end
V.__len = function(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end
G.vector3, G.vec3 = vec, vec
G.vector4 = function(x, y, z, w)
    local v = vec(x, y, z)
    v.w = w + 0.0
    return v
end
G.vec4 = G.vector4
H.vec = vec

-- CfxLua's type() says 'vector3' or 'vector4' of one (the server checks what a game sends with it)
local luaType = type
G.type = function(v)
    if getmetatable(v) == V then return rawget(v, 'w') ~= nil and 'vector4' or 'vector3' end
    return luaType(v)
end

G.GetHashKey = function(s) return #s end

-- ============================================================================
-- The clock, threads and timers
-- ============================================================================

local now, threads, waits, timers = 0, {}, {}, {}

G.GetGameTimer = function() return now end
G.CreateThread = function(fn) threads[#threads + 1] = coroutine.create(fn) end
G.Wait = function(ms) coroutine.yield(ms) end
G.SetTimeout = function(ms, fn) timers[#timers + 1] = { at = now + ms, fn = fn } end

--- The game's time now, ms.
function H.time() return now end

--- The clock moved on by `ms` in steps of 50, threads and timers run as they fall due.
function H.advance(ms)
    local to = now + ms
    while now < to do
        now = math.min(to, now + 50)
        for i = #timers, 1, -1 do
            local t = timers[i]
            if t.at <= now then
                table.remove(timers, i)
                t.fn()
            end
        end
        for i = #threads, 1, -1 do
            local co = threads[i]
            if (waits[co] or 0) <= now and coroutine.status(co) ~= 'dead' then
                local ok, w = coroutine.resume(co)
                if not ok then error(w) end
                waits[co] = now + (tonumber(w) or 0)
            end
            if coroutine.status(co) == 'dead' then table.remove(threads, i) end
        end
    end
end

-- ============================================================================
-- Events, entities and the other resources
-- ============================================================================

G.AddEventHandler = function() end
G.RegisterNetEvent = function() end
--- Every TriggerClientEvent, in order: { name, to, args }.
H.sent = {}
G.TriggerClientEvent = function(name, to, ...) H.sent[#H.sent + 1] = { name = name, to = to, args = { ... } } end
G.GetResourceState = function(res) return (res == 'whip_core' or res == 'whip_rope') and 'started' or 'missing' end

--- Where the one car in the world is: on the rwd dyno's deck unless a test moves it.
H.carPos = vec(0, 0, 0.5)
G.NetworkGetEntityFromNetworkId = function() return 99 end
G.DoesEntityExist = function() return true end

--- whip_core's and whip_rope's exports: each test fills in what it calls. Called as exports.res:Name(...), so the
--- first argument is the table itself.
H.core, H.rope = {}, {}

--- An export's answer as FiveM hands it back: cut at the first nil, so a nil alone arrives as no value (and
--- `type(exports.res:Name())` throws, as it does in game).
local function asExported(...)
    local out = table.pack(...)
    for i = 1, out.n do
        if out[i] == nil then return table.unpack(out, 1, i - 1) end
    end
    return ...
end

--- A resource's exports as a file sees them: each stub the test filled in (looked up at the call, as tests replace
--- H.core whole), its answer passed through asExported.
local function exportsOf(stubs)
    return setmetatable({}, { __index = function(_, name)
        local fn = stubs()[name]
        if fn == nil then return nil end
        return function(...) return asExported(fn(...)) end
    end })
end
local coreExports = exportsOf(function() return H.core end)
local ropeExports = exportsOf(function() return H.rope end)
G.exports = setmetatable({}, { __index = function(_, res)
    if res == 'whip_core' then return coreExports end
    if res == 'whip_rope' then return ropeExports end
    return {}
end })

--- The SecureEvent and SecureCallback handlers registered, by name; the vehicle data listeners, by key.
H.handlers, H.dataListeners = {}, {}
local function capture(_, name, _, fn) H.handlers[name] = fn end
local registered = {}
--- [group] = the files' Whip.onConfigChanged listeners for Config[group]
local configListeners = {}
G.Whip = {
    onConfigChanged = function(group, fn)
        configListeners[group] = configListeners[group] or {}
        table.insert(configListeners[group], fn)
    end,
    startProblem = function(fmt, ...) print('    config problem: ' .. fmt:format(...)) end,
    register = function(fn) registered[#registered + 1] = fn end,
    core = setmetatable({
        SecureCallback = capture, SecureEvent = capture,
        OnVehicleDataChanged = function(_, key, fn) H.dataListeners[key] = fn return true end,
    }, {
        -- anything else a file calls through Whip.core: whip_core's export of that name (H.core)
        __index = function(_, name) return coreExports[name] end,
    }),
}

--- The players on the server, and where each stands (their ped is their id).
H.players = { 1, 2 }
H.playerPos = {}
G.GetPlayers = function()
    local out = {}
    for i, p in ipairs(H.players) do out[i] = tostring(p) end
    return out
end
G.GetPlayerPed = function(src) return src end
G.GetEntityCoords = function(ent)
    if type(ent) == 'number' and H.playerPos[ent] then return H.playerPos[ent] end
    return H.carPos
end
install()

-- ============================================================================
-- Dice
-- ============================================================================

local luaRandom = math.random
--- The next math.random() answers, in order; once they run out, 0.99 (no wobble). Only with H.load(true).
H.dice = {}
local function diceRandom(m, n)
    local v = table.remove(H.dice, 1) or 0.99
    if not m then return v end
    local lo, hi = n and m or 1, n or m
    return lo + math.floor(v * (hi - lo + 1))
end

-- ============================================================================
-- Loading
-- ============================================================================

--- A fresh copy of the config and the shared files, in the manifest's order; with `server`, server/dyno.lua and
--- server/ecu.lua too (and their registrations run), the three dynos 10 m apart along x, facing north, on a floor at
--- nought, and math.random thrown by H.dice.
---@param server boolean|nil
function H.load(server)
    now, threads, waits, timers = 0, {}, {}, {}
    H.sent, H.handlers, H.dataListeners, H.dice, H.carPos, H.playerPos = {}, {}, {}, {}, vec(0, 0, 0.5), {}
    registered, configListeners = {}, {}
    rawset(math, 'random', server and diceRandom or luaRandom)
    rawset(_G, 'Config', {})
    dofile(H.root .. '/config.lua')
    dofile(H.root .. '/shared/shop.lua')
    dofile(H.root .. '/shared/tuning.lua')
    dofile(H.root .. '/shared/power.lua')
    dofile(H.root .. '/shared/ecu.lua')
    dofile(H.root .. '/shared/dyno.lua')
    dofile(H.root .. '/shared/dyno_bed.lua')
    if not server then return end
    local d = Config.Dyno
    d.Places = { { at = vector4(0, 0, 0, 0) }, { at = vector4(10, 0, 0, 0) }, { at = vector4(20, 0, 0, 0) } }
    dofile(H.root .. '/server/dyno.lua')
    dofile(H.root .. '/server/ecu.lua')
    assert(#registered > 0, 'the server files registered nothing')
    for _, fn in ipairs(registered) do fn() end
end

--- A value as JSON (a list: a table whose keys are 1 to its length).
local function encode(v)
    if type(v) == 'string' then return ('%q'):format(v) end
    if type(v) ~= 'table' then return tostring(v) end
    local out, n = {}, 0
    for _ in pairs(v) do n = n + 1 end
    if n == #v then
        for i, x in ipairs(v) do out[i] = encode(x) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, x in pairs(v) do out[#out + 1] = ('"%s":%s'):format(k, encode(x)) end
    return '{' .. table.concat(out, ',') .. '}'
end

--- One of the page's messages read back: plain words for its strings, so its brackets and colons are JSON's own.
local function decode(s)
    local lua = s:gsub('%[', '{'):gsub('%]', '}'):gsub('("[%w_]+"):', '[%1]=')
    return assert(load('return ' .. lua))()
end

--- What the screens' page has been told, each message as a table. A test may empty it.
H.page = {}

--- The faces' textures as the game was asked to swap them ([texture] = the runtime dictionary swapped in, nil once
--- taken back; H.swapTex the runtime texture in it), and whether the faces' dictionary is held.
H.swaps, H.swapTex, H.dictHeld = {}, {}, false

--- The browsers: numbered from 1 as they are made, in H.duis until destroyed; one in H.duiDown never comes up.
--- H.pageOf[runtime texture] = the browser drawn into it. H.goneOnFaces counts the browsers destroyed while their page
--- was still on the live faces (which then show black).
H.duis, H.duiDown, H.pageOf, H.goneOnFaces = {}, {}, {}, 0
local duiCount = 0

--- The browser whose page the live faces show now, or nil: no live swap, or its browser is gone.
function H.liveDui()
    local id = H.swaps.whip_dyno_live and H.pageOf[H.swapTex.whip_dyno_live]
    return id and H.duis[id] and id or nil
end

--- The game as client/dyno_screen.lua asks it: browsers up at once, unless told otherwise.
local screenGame = {
    json = { encode = encode },
    GetCurrentResourceName = function() return 'whip_autos' end,
    CreateDui = function()
        duiCount = duiCount + 1
        H.duis[duiCount] = true
        return duiCount
    end,
    IsDuiAvailable = function(id) return H.duis[id] == true and not H.duiDown[id] end,
    DestroyDui = function(id)
        if H.liveDui() == id then H.goneOnFaces = H.goneOnFaces + 1 end
        H.duis[id] = nil
    end,
    GetDuiHandle = function(id) return id end,
    CreateRuntimeTextureFromDuiHandle = function(_, name, handle) H.pageOf[name] = handle end,
    SendDuiMessage = function(_, s) H.page[#H.page + 1] = decode(s) end,
    GetEntityMatrix = function() return vec(0, 1, 0), vec(1, 0, 0), vec(0, 0, 1), vec(0, 0, 0) end,
    PlayerPedId = function() return 1 end,
    WhipCost = { start = function() end, stop = function() end },
    AddReplaceTexture = function(_, tex, runtime, runtimeTex) H.swaps[tex], H.swapTex[tex] = runtime, runtimeTex end,
    RemoveReplaceTexture = function(_, tex) H.swaps[tex], H.swapTex[tex] = nil, nil end,
    SetStreamedTextureDictAsNoLongerNeeded = function() H.dictHeld = false end,
}
for _, name in ipairs({ 'CreateRuntimeTxd', 'CreateRuntimeTextureFromImage' }) do
    screenGame[name] = function() end
end

--- A fresh copy of client/dyno_screen.lua, after H.load. Player 1 looks at its stands.
function H.loadScreen()
    for k, v in pairs(screenGame) do rawset(_G, k, v) end
    H.page, H.swaps, H.swapTex, H.dictHeld = {}, {}, {}, false
    H.duis, H.duiDown, H.pageOf, H.goneOnFaces, duiCount = {}, {}, {}, 0, 0
    H.core.LoadTextureDict = function() H.dictHeld = true return true end   -- the faces' dictionary
    dofile(H.root .. '/client/dyno_screen.lua')
end

--- A setting changed as an admin's save on the settings page changes it: Config[group][name] = value, and every file
--- listening for the group told (Whip.onConfigChanged).
---@param group string
---@param name string
---@param value any
function H.setConfig(group, name, value)
    Config[group][name] = value
    for _, fn in ipairs(configListeners[group] or {}) do fn() end
end

-- ============================================================================
-- Checks
-- ============================================================================

function H.check(cond, what)
    if cond then
        H.passes = H.passes + 1
    else
        H.failures = H.failures + 1
        print('    FAIL: ' .. what)
    end
end

--- Every TriggerClientEvent of `name` so far.
function H.sentOf(name)
    local out = {}
    for _, s in ipairs(H.sent) do
        if s.name == name then out[#out + 1] = s end
    end
    return out
end

return H
