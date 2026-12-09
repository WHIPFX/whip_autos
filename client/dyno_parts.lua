-- ============================================
-- whip_autos — the dyno's moving parts (client)
-- ============================================
-- The parts client/dyno_bed.lua stands with each bed and its screen stand, moved with the run on it:
--   * the stand's gauges: rpm, boost and AFR needles, following the run's readings (AFR from the pedal: the model
--     does not work a mixture out)
--   * the stand's stack light: green ready, amber while a run goes, red once one is stopped or ends short, until the
--     next starts
--   * the fan at the bed's front edge: its rotors spin up as a run starts and wind down after it
--   * the awd bed's lead screw, turned as its carriage moves
-- Every game moves them for every run it shows (client/dyno_live.lua calls DynoParts.run each frame of one), so all
-- see the same. Between runs nothing here runs: once the needles and the fan have settled, the loop stops.

DynoParts = {}

local AFR_IDLE, AFR_FULL, AFR_NITROUS = 14.7, 12.6, 11.8   -- the mixture with the foot off, flat out, and on nitrous
--- How quickly each needle follows its reading: the share of the gap closed each second, as a rate.
local NEEDLE_RATE = { rpm = 12.0, boost = 8.0, afr = 4.0 }
local NEEDLE_MOVE = 0.2         -- degrees a needle must move before it is turned again
local FAN_DPS = 1440.0          -- degrees a second a rotor turns at full speed
local FAN_UP, FAN_DOWN = 1.5, 3.0   -- seconds the fan takes to spin up, and to wind down

local NEEDLE, SCREW = DynoBed.NEEDLE, DynoBed.SCREW

-- ============================================
-- Turning a part
-- ============================================

--- The quaternion of a part's heading, then its tilt about X: what its spin about its own Z is turned by.
---@param heading number  degrees
---@param tilt number  degrees
---@return table q  { x, y, z, w }
function DynoParts.base(heading, tilt)
    local h, t = math.rad(heading) * 0.5, math.rad(tilt) * 0.5
    local ch, sh, ct, st = math.cos(h), math.sin(h), math.cos(t), math.sin(t)
    return { x = ch * st, y = sh * st, z = sh * ct, w = ch * ct }
end

--- A part turned to `deg` about its own Z, from its base (DynoParts.base). No table is made: it runs each frame.
---@param obj number
---@param q table
---@param deg number
local function spin(obj, q, deg)
    local a = math.rad(deg) * 0.5
    local ca, sa = math.cos(a), math.sin(a)
    SetEntityQuaternion(obj, q.x * ca + q.y * sa, q.y * ca - q.x * sa, q.w * sa + q.z * ca, q.w * ca - q.z * sa)
end

--- The angle a gauge's needle shows `v` at.
local function needleDeg(g, v)
    local share = math.max(0.0, math.min(1.0, (v - g.lo) / (g.hi - g.lo)))
    return 225.0 - 270.0 * share
end

--- The most a rotor may turn in one frame, so it is not seen turning backwards: the wheels' (Config.Dyno). 0: no
--- limit.
local function spinCap()
    local cap = tonumber(Config.Dyno and Config.Dyno.WheelSpinCap) or 0
    return cap > 0 and cap or math.huge
end

-- ============================================
-- One bed's parts
-- ============================================

--- The bed's gauges, fan and screw at rest, its light green: as a bed is stood. Its parts are on `b` (dyno_bed.lua):
--- needles = { [key] = prop }, lamps = { [state] = prop }, rotors = { prop }, screw.
---@param b table
function DynoParts.rest(b)
    b.needleBase = DynoParts.base(b.heading, NEEDLE.tilt)
    b.rotorBase = DynoParts.base(b.heading, 0.0)
    b.screwBase = DynoParts.base(b.heading, SCREW.tilt)
    b.gauge, b.needleAt = {}, {}
    for _, g in ipairs(NEEDLE.gauges) do
        b.gauge[g.key] = g.lo
        local obj = b.needles and b.needles[g.key]
        if obj then
            b.needleAt[g.key] = needleDeg(g, g.lo)
            spin(obj, b.needleBase, b.needleAt[g.key])
        end
    end
    b.fan, b.fanDeg = 0.0, 0.0
    for _, r in ipairs(b.rotors or {}) do spin(r, b.rotorBase, 0.0) end
    DynoParts.screw(b)
    b.lamp = nil
    DynoParts.light(b, 'ready')
end

--- The stack light: 'ready', 'run' or 'stop'.
---@param b table
---@param state 'ready'|'run'|'stop'
function DynoParts.light(b, state)
    if b.lamp == state then return end
    b.lamp = state
    for s, obj in pairs(b.lamps or {}) do
        if DoesEntityExist(obj) then SetEntityVisible(obj, s == state, false) end
    end
end

--- The awd bed's lead screw turned to where its carriage is.
---@param b table
function DynoParts.screw(b)
    if not (b.screw and b.screwBase and DoesEntityExist(b.screw)) then return end
    local y = b.carriageY or DynoBed.CARRIAGE_REST
    spin(b.screw, b.screwBase, (y - SCREW.zeroAt) / SCREW.lead * 360.0)
end

--- The needles and the fan moved on by `dt` seconds toward `want` (each gauge's reading) and `fanTo` (1 running, 0
--- still). True while anything is still moving.
local function advance(b, want, fanTo, dt)
    local moving = false
    for _, g in ipairs(NEEDLE.gauges) do
        local k = g.key
        local v = b.gauge[k] or g.lo
        local to = want and want[k] or g.lo
        v = v + (to - v) * (1.0 - math.exp(-NEEDLE_RATE[k] * dt))
        b.gauge[k] = v
        local obj = b.needles and b.needles[k]
        if obj then
            local deg = needleDeg(g, v)
            if math.abs(deg - (b.needleAt[k] or 0.0)) >= NEEDLE_MOVE then
                b.needleAt[k] = deg
                spin(obj, b.needleBase, deg)
                moving = true
            end
        end
    end
    local fan = b.fan or 0.0
    if fan < fanTo then fan = math.min(fanTo, fan + dt / FAN_UP)
    elseif fan > fanTo then fan = math.max(fanTo, fan - dt / FAN_DOWN) end
    b.fan = fan
    if fan > 0.0 and b.rotors then
        local step = math.min(FAN_DPS * fan * dt, spinCap())
        b.fanDeg = (b.fanDeg + step) % 360.0
        for _, r in ipairs(b.rotors) do spin(r, b.rotorBase, b.fanDeg) end
        moving = true
    end
    return moving
end

-- After a run: the needles fall back and the fan winds down, on one thread while any bed still has something moving.
local settling = {}     -- [bed] = true
local looping = false

local function settle()
    if looping then return end
    looping = true
    CreateThread(function()
        local last = GetGameTimer()
        while next(settling) do
            Wait(0)
            local now = GetGameTimer()
            local dt = (now - last) / 1000.0
            last = now
            local cost = WhipCost.start()   -- /whipcost
            for b in pairs(settling) do
                if b.gone or b.running or not advance(b, nil, 0.0, dt) then settling[b] = nil end
            end
            WhipCost.stop('dyno: the gauges and fans settling', cost)
        end
        looping = false
    end)
end

--- Readings now, for the gauges, from a run's latest step (Dyno.begin's run.now). The table is the bed's own, reused.
local function readings(b, now)
    local want = b.want
    if not want then
        want = {}
        b.want = want
    end
    local rich = now.nitrous and AFR_NITROUS or AFR_FULL
    want.rpm = now.rpm / 1000.0
    want.boost = math.max(0.0, now.psi)
    want.afr = AFR_IDLE + (rich - AFR_IDLE) * math.max(0.0, math.min(1.0, now.throttle))
    return want
end

--- A frame of a run on this bed: the needles follow its readings, the fan runs, the light is amber (red once it is
--- stopped short).
---@param b table
---@param run table  Dyno.begin's, with its latest step in run.now
---@param dt number  seconds
function DynoParts.run(b, run, dt)
    b.running = true
    settling[b] = nil
    DynoParts.light(b, run.cut and 'stop' or 'run')
    advance(b, readings(b, run.now), 1.0, dt)
end

--- The run on this bed is over: green when it played to its end, red when it was stopped or ended short. The needles
--- fall back and the fan winds down.
---@param b table
---@param whole boolean
function DynoParts.ended(b, whole)
    b.running = false
    DynoParts.light(b, whole and 'ready' or 'stop')
    settling[b] = true
    settle()
end
