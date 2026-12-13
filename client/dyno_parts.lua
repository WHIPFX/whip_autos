-- ============================================
-- whip_autos — the dyno's moving parts (client)
-- ============================================
-- The parts client/dyno_bed.lua stands with each bed and its screen stand, moved with the run on it:
--   * the stand's six gauges: rpm, boost, hp, torque, oil pressure and the roller's speed, following the run's
--     readings (oil pressure from the revs: the model does not work one out)
--   * the stand's stack light and readout: green and READY, amber and IN PROGRESS while a run goes, red and STOPPED
--     once one is stopped or ends short, until the next starts
--   * the pop-up fan at the bed's front edge: it swings up as a run starts (flat where the car's nose is in its way),
--     its rotors spin up, and once they have wound down after the run it folds away
--   * the lead screw, turned as the carriage moves
-- Every game moves them for every run it shows (client/dyno_live.lua calls DynoParts.run each frame of one), so all
-- see the same. Between runs nothing here runs: once the needles and the fan have settled, the loop stops.

DynoParts = {}

local MPH = Dyno.MPH
local OIL_IDLE, OIL_TOP = 20.0, 65.0   -- psi: the oil pressure with the engine still, and on the limiter
--- How quickly each needle follows its reading: the share of the gap closed each second, as a rate.
local NEEDLE_RATE = { rpm = 12.0, boost = 8.0, hp = 8.0, torque = 8.0, oil = 3.0, speed = 6.0 }
local NEEDLE_MOVE = 0.2         -- degrees a needle must move before it is turned again
local FAN_DPS = 1440.0          -- degrees a second a rotor turns at full speed
local FAN_UP, FAN_DOWN = 1.5, 3.0   -- seconds the fan takes to spin up, and to wind down
local FAN_SWING_DPS = 150.0     -- degrees a second the fan swings up or folds away

local NEEDLE, SCREW, FAN = DynoBed.NEEDLE, DynoBed.SCREW, DynoBed.FAN

-- ============================================
-- Turning a part
-- ============================================

--- The quaternion of a heading, then a tilt about X: what a part's spin about its own Z is turned by.
---@param heading number  degrees
---@param tilt number  degrees
---@return table q  { x, y, z, w }
local function turnBase(heading, tilt)
    local h, t = math.rad(heading) * 0.5, math.rad(tilt) * 0.5
    local ch, sh, ct, st = math.cos(h), math.sin(h), math.cos(t), math.sin(t)
    return { x = ch * st, y = sh * st, z = sh * ct, w = ch * ct }
end

--- A part turned to `deg` about its own Z, from its base (turnBase). No table is made: it runs each frame.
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

-- ============================================
-- The fan
-- ============================================

--- The fan at `angle` on its hinge, and its rotors with it (they turn `spinDeg` in their ducts).
local function placeFan(b, angle, spinDeg)
    if b.fan and DoesEntityExist(b.fan) then
        local q = turnBase(b.heading, angle)
        SetEntityQuaternion(b.fan, q.x, q.y, q.z, q.w)
    end
    local rotorBase = turnBase(b.heading, angle + 90.0)
    local a = math.rad(angle)
    local ca, sa = math.cos(a), math.sin(a)
    for i, o in ipairs(FAN.rotors) do
        local r = b.fanRotors and b.fanRotors[i]
        if r and DoesEntityExist(r) then
            -- the hub on the turned fan: the hinge, and its offset turned about the hinge's axis
            local p = DynoBed.world(b.at, b.heading, vector3(FAN.hinge.x + o.x, FAN.hinge.y + o.y * ca - o.z * sa,
                FAN.hinge.z + o.y * sa + o.z * ca))
            SetEntityCoordsNoOffset(r, p.x, p.y, p.z, false, false, false)
            spin(r, rotorBase, spinDeg)
        end
    end
    b.rotorBase = rotorBase
end

--- The rotors turned to `spinDeg`, the fan where it is.
local function spinRotors(b, spinDeg)
    for i in ipairs(FAN.rotors) do
        local r = b.fanRotors and b.fanRotors[i]
        if r and DoesEntityExist(r) then spin(r, b.rotorBase, spinDeg) end
    end
end

-- ============================================
-- One bed's parts
-- ============================================

--- The stack light and the readout: 'ready', 'run' or 'stop'.
---@param b table
---@param state 'ready'|'run'|'stop'
local function light(b, state)
    if b.lamp == state then return end
    b.lamp = state
    for s, obj in pairs(b.lamps or {}) do
        if DoesEntityExist(obj) then SetEntityVisible(obj, s == state, false) end
    end
    for s, obj in pairs(b.lcds or {}) do      -- the stand's own READY shows under neither
        if DoesEntityExist(obj) then SetEntityVisible(obj, s == state, false) end
    end
end

--- The bed's gauges, fan and screw at rest, its light green: as a bed is stood. Its parts are on `b` (dyno_bed.lua):
--- needles, lamps, lcds = { [name] = prop }, fan, fanRotors = { [i] = prop }, screw.
---@param b table
function DynoParts.rest(b)
    -- the needles are the stand's, which may face its own way (client/dyno_bed.lua DynoBay.stand)
    b.needleBase = turnBase(b.standHeading or b.heading, NEEDLE.tilt)
    b.screwBase = turnBase(b.heading, SCREW.tilt)
    b.gauge, b.needleAt = {}, {}
    for _, g in ipairs(NEEDLE.gauges) do
        b.gauge[g.key] = g.lo
        local obj = b.needles and b.needles[g.key]
        if obj then
            b.needleAt[g.key] = needleDeg(g, g.lo)
            spin(obj, b.needleBase, b.needleAt[g.key])
        end
    end
    b.fanSpeed, b.fanDeg, b.fanAt = 0.0, 0.0, FAN.folded
    placeFan(b, b.fanAt, 0.0)
    DynoParts.screw(b)
    b.lamp = nil
    light(b, 'ready')
end

--- The lead screw turned to where the carriage is.
---@param b table
function DynoParts.screw(b)
    if not (b.screw and b.screwBase and DoesEntityExist(b.screw)) then return end
    local y = b.carriageY or DynoBed.CARRIAGE_REST
    spin(b.screw, b.screwBase, (y - SCREW.zeroAt) / SCREW.lead * 360.0)
end

--- The needles and the fan moved on by `dt` seconds toward `want` (each gauge's reading, nil: rest) and `running`
--- (the fan up at `upTo` and spinning, or winding down and then folding away). True while anything still moves.
local function advance(b, want, running, upTo, dt)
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

    -- the rotors' speed: up while running, down after
    local speed = b.fanSpeed or 0.0
    if running then speed = math.min(1.0, speed + dt / FAN_UP) else speed = math.max(0.0, speed - dt / FAN_DOWN) end
    b.fanSpeed = speed
    if speed > 0.0 then b.fanDeg = (b.fanDeg + math.min(FAN_DPS * speed * dt, FAN.most)) % 360.0 end
    -- the fan up for a run; folded once its rotors have stopped
    local to = running and upTo or (speed > 0.0 and b.fanAt or FAN.folded)
    local at = b.fanAt or FAN.folded
    if at ~= to then
        local step = FAN_SWING_DPS * dt
        at = math.abs(to - at) <= step and to or at + (to > at and step or -step)
        b.fanAt = at
        placeFan(b, at, b.fanDeg)
        moving = true
    elseif speed > 0.0 then
        spinRotors(b, b.fanDeg)
        moving = true
    end
    return moving
end

-- After a run: the needles fall back, the fan winds down and folds, on one thread while any bed has something moving.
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
                if b.gone or b.running or not advance(b, nil, false, FAN.folded, dt) then settling[b] = nil end
            end
            WhipCost.stop('dyno: the gauges and fans settling', cost)
        end
        looping = false
    end)
end

--- Readings now, for the gauges, from a run's latest step (Dyno.begin's run.now). The table is the bed's own, reused.
local function readings(b, run, look)
    local want = b.want
    if not want then
        want = {}
        b.want = want
    end
    local now = run.now
    want.rpm = now.rpm / 1000.0
    want.boost = math.max(0.0, now.psi)
    want.hp = math.max(0.0, now.hp) / 100.0
    want.torque = math.max(0.0, now.tq) / 100.0
    want.oil = OIL_IDLE + (OIL_TOP - OIL_IDLE) * math.max(0.0, math.min(1.0, now.rpm / run.rpmTo))
    want.speed = now.roll * (look.tyre or 0.0) * MPH
    return want
end

-- ============================================
-- A run on a bed
-- ============================================

--- A frame of a run on this bed: the needles follow its readings, the fan is up and running, and the light is amber
--- (red once it is stopped short or the car came off the rollers).
---@param b table
---@param run table  Dyno.begin's, with its latest step in run.now
---@param look table  the run's (DynoBed.checkLook's)
---@param dt number  seconds
function DynoParts.run(b, run, look, dt)
    b.running = true
    settling[b] = nil
    light(b, (run.cut or run.crash) and 'stop' or 'run')
    advance(b, readings(b, run, look), true, look.fan or FAN.standing, dt)
end

--- The run on this bed is over: green when it played to its end, red when it was stopped or ended short. The needles
--- fall back and the fan winds down and folds.
---@param b table
---@param whole boolean
function DynoParts.ended(b, whole)
    b.running = false
    light(b, whole and 'ready' or 'stop')
    settling[b] = true
    settle()
end
