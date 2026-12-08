-- ============================================
-- whip_autos — the dyno's model, shared by client and server
-- ============================================
-- A car's wheel force spinning a weighted roller through one gear, from the first turn of the roller to its stop.
-- No game calls: the client plays a run back on its screen, and the server can work the same run out for itself.
--
-- A car is { force, mass, flatVel, limiter, idle, turbo, ratio, rollerKg, inertia }:
--   force, mass, flatVel   the engine's drive force as fitted, the car's weight (kg), fInitialDriveMaxFlatVel
--   limiter, idle          the engine's rev range in rpm
--   turbo                  its turbo stage (PowerTurbo.stage: psi, gain, spool), nil for none
--   ratio                  the gear the pull is run in
--   rollerKg               the roller's weight: heavier takes longer to spin up
--   inertia                fDriveInertia, how quickly the engine revs with no load (1 when left out)
--
-- A run is five parts: the roller is spun up to a cruise, held there, pulled flat out to the limiter, and left to
-- coast down; then, the roller stopped, the engine is revved a few times, as a dyno's operator does after a pull.
--
-- GTA's own revs run 0.2 at idle to 1.0 at the limiter, and its wheel force is flat up to FALL_FROM of them, then
-- falls. How far it falls (FALL_TO) is not measured yet: /whiplashdyno pull (client/dyno_test.lua) measures it.

Dyno = {}

local GRAVITY, WATTS_PER_HP, HP_RPM, MPH = 9.81, 745.7, 5252, 2.23694
local IDLE_R = 0.2             -- GTA's revs at idle
local CRUISE_R = 0.3           -- where the pull starts
local FALL_FROM, FALL_TO = 0.8, 0.6
local STEP = 1 / 120           -- seconds a step

local SPIN_THROTTLE = 0.45     -- bringing the roller up to the cruise
local HOLD_SECONDS = 1.0       -- at the cruise, before the foot goes down
local LIMITER_SECONDS = 0.3    -- held on the limiter before lifting
local COAST_RATE = 0.3         -- revs (GTA's) lost a second with the roller's brake on
local LOSS_SHARE = 0.04        -- the roller's own drag, as a share of the engine's flat push

-- How boost builds and goes, as client/power/turbo.lua has it on the road (SPOOL_FLOOR, BLOWOFF_RATE, SETTLE_RATE)
local SPOOL_FLOOR, BLOWOFF_SECONDS, SETTLE_SECONDS = 0.12, 0.3, 1.0

-- After the coast: the roller stops, then the engine is revved, each time to one of these (GTA's revs)
local ROLL_STOP = 0.4          -- seconds the roller takes to stop
local BLIPS = { 0.6, 0.72, 0.6 }
local BLIP_UP, BLIP_DOWN, BLIP_GAP = 0.25, 0.45, 0.2   -- seconds up (at a drive inertia of 1), back down, and between two

local CURVE_STEP = 50          -- rpm between the curve's points
local SMOOTH = 3               -- points averaged either side

--- A run's parts, as its `phase` list names them.
Dyno.SPIN, Dyno.HOLD, Dyno.PULL, Dyno.COAST, Dyno.REVS = 1, 2, 3, 4, 5
local SPIN, HOLD, PULL, COAST, REVS, DONE = 1, 2, 3, 4, 5, 6

local function torqueShare(r)
    if r <= FALL_FROM then return 1.0 end
    return 1.0 - (1.0 - FALL_TO) * (r - FALL_FROM) / (1.0 - FALL_FROM)
end

--- The engine revved after the run, `t` seconds after the coast ended: its revs and the pedal, or nil once the last
--- rev is over. A stab of the pedal takes the revs up quickly, easing off toward the top; lifting lets them fall.
---@param t number
---@param up number  seconds a rev takes to its top
---@return number|nil r, number throttle
local function blip(t, up)
    local into = t - ROLL_STOP
    if into < 0 then return IDLE_R, 0.0 end
    local each = up + BLIP_DOWN + BLIP_GAP
    local which = math.floor(into / each) + 1
    local top = BLIPS[which]
    if not top then return nil, 0.0 end
    local x = into - (which - 1) * each
    if x < up then
        local left = 1.0 - x / up
        return IDLE_R + (top - IDLE_R) * (1.0 - left * left), 1.0
    elseif x < up + BLIP_DOWN then
        local left = 1.0 - (x - up) / BLIP_DOWN
        return IDLE_R + (top - IDLE_R) * left * left, 0.0
    end
    return IDLE_R, 0.0
end

--- Engine rpm at GTA revs `r`. From the cruise up it is a straight share of the limiter, so flat push reads as flat
--- torque; under the cruise it runs down to the engine's own idle.
---@param car table
---@param r number
---@return number
function Dyno.rpmOf(car, r)
    if r >= CRUISE_R then return math.min(1.0, r) * car.limiter end
    local t = (math.max(IDLE_R, r) - IDLE_R) / (CRUISE_R - IDLE_R)
    return car.idle + t * (CRUISE_R * car.limiter - car.idle)
end

--- The whole run. Answers:
---   step, count           seconds a step, and how many steps
---   t, phase, r, rpm, throttle, hp, tq, psi, mph, roll   a list each, one reading a step: hp at the wheels, tq in
---                         lb-ft, roll the roller's speed as a share of its speed on the limiter (the revs' share
---                         until the coast is done, then down to 0)
---   curve                 the pull, a point every 50 rpm: { rpm, t, hp, tq, psi }, smoothed as a dyno's software does
---   peak                  { hp = the curve's point of most power, tq = its point of most torque, psi = the most boost }
---   pullFrom, pullTo, seconds   when the foot went down and when the limiter came, and the time between
---   length                the whole run in seconds
---   rpmFrom, rpmTo        the rpm a graph of it spans
---@param car table
---@return table run
function Dyno.simulate(car)
    local ratio = car.ratio or 1.0
    local redline = car.flatVel * 1.2 / (3.6 * ratio)        -- m/s at the roller when the engine is on the limiter
    local push = car.force * car.mass * GRAVITY * ratio      -- N at the tyres: flat part, no boost
    local drag = LOSS_SHARE * push
    local turbo = type(car.turbo) == 'table' and car.turbo or nil
    local gain = turbo and turbo.gain or 0.0
    local spool = turbo and turbo.spool or 1.0
    local blipUp = BLIP_UP / math.max(0.5, math.min(2.0, tonumber(car.inertia) or 1.0))

    local run = { step = STEP, t = {}, phase = {}, r = {}, rpm = {}, throttle = {}, hp = {}, tq = {}, psi = {}, mph = {}, roll = {} }
    local r, boost, t, n = IDLE_R, 0.0, 0.0, 0
    local phase, phaseT, pullFrom, pullTo = SPIN, 0.0, 0.0, nil

    while phase ~= DONE and t < 240 do
        local throttle = 0.0
        if phase == SPIN then throttle = SPIN_THROTTLE
        elseif phase == HOLD then throttle = LOSS_SHARE          -- just enough to hold the roller's speed
        elseif phase == PULL then throttle = 1.0
        elseif phase == REVS then
            local revs, pedal = blip(phaseT, blipUp)
            if not revs then break end
            r, throttle = revs, pedal
        end

        if turbo then
            if throttle <= 0.05 then
                boost = math.max(0.0, boost - STEP / BLOWOFF_SECONDS)
            elseif boost < throttle then
                boost = math.min(throttle, boost + STEP * throttle * (SPOOL_FLOOR + (1.0 - SPOOL_FLOOR) * r * r) / spool)
            else
                boost = math.max(throttle, boost - STEP / SETTLE_SECONDS)
            end
        end

        -- Revved after the run, the engine drives nothing: the roller is stopping, then stopped.
        local roll = phase == REVS and IDLE_R * math.max(0.0, 1.0 - phaseT / ROLL_STOP) or r
        local force = phase == REVS and 0.0 or push * torqueShare(r) * (1.0 + gain * boost) * throttle
        local ripple = 1.0 + 0.004 * math.sin(t * 37) + 0.003 * math.sin(t * 91 + 1.3)   -- a roller's reading is never dead still
        local rpm = Dyno.rpmOf(car, r)
        local hp = force * ripple * (roll * redline) / WATTS_PER_HP
        n = n + 1
        run.t[n], run.phase[n], run.r[n], run.rpm[n], run.throttle[n] = t, phase, r, rpm, throttle
        run.hp[n], run.tq[n], run.mph[n], run.roll[n] = hp, hp * HP_RPM / rpm, roll * redline * MPH, roll
        if turbo then
            run.psi[n] = throttle > 0.05 and boost * turbo.psi or PowerTurbo.PSI_LOW * (1.0 - boost)
        else
            run.psi[n] = 0.0
        end

        if phase == COAST then
            r = math.max(IDLE_R, r - COAST_RATE * STEP)
        elseif phase ~= REVS then
            r = math.max(IDLE_R, math.min(1.0, r + (force - drag) / car.rollerKg / redline * STEP))
        end

        t, phaseT = t + STEP, phaseT + STEP
        if phase == SPIN and r >= CRUISE_R then
            phase, phaseT = HOLD, 0.0
        elseif phase == HOLD and phaseT >= HOLD_SECONDS then
            phase, phaseT, pullFrom = PULL, 0.0, t
        elseif phase == PULL and r >= 1.0 then
            if not pullTo then
                pullTo, phaseT = t, 0.0
            elseif phaseT >= LIMITER_SECONDS then
                phase, phaseT = COAST, 0.0
            end
        elseif phase == COAST and r <= IDLE_R + 0.002 then
            phase, phaseT = REVS, 0.0
        end
    end
    run.count, run.length = n, t
    pullTo = pullTo or t
    run.pullFrom, run.pullTo, run.seconds = pullFrom, pullTo, pullTo - pullFrom

    -- The pull's steps, first to last.
    local first, last = nil, nil
    for i = 1, n do
        if run.phase[i] == PULL and run.t[i] <= pullTo then
            first = first or i
            last = i
        end
    end

    -- Its curve: a point every CURVE_STEP rpm, read off the steps ...
    local raw = {}
    if first then
        local i = first
        local from = math.ceil(run.rpm[first] / CURVE_STEP) * CURVE_STEP
        for rpm = from, car.limiter + 0.5, CURVE_STEP do
            while i < last - 1 and run.rpm[i + 1] < rpm do i = i + 1 end
            local j = math.min(i + 1, last)
            local a, b = run.rpm[i], run.rpm[j]
            local k = b > a and math.max(0.0, math.min(1.0, (rpm - a) / (b - a))) or 0.0
            raw[#raw + 1] = {
                rpm = rpm,
                t = run.t[i] + (run.t[j] - run.t[i]) * k,
                tq = run.tq[i] + (run.tq[j] - run.tq[i]) * k,
                psi = run.psi[i] + (run.psi[j] - run.psi[i]) * k,
            }
        end
    end
    -- ... then smoothed. Torque is what gets smoothed, and power follows from it. The window is the same width either
    -- side of a point, narrowing toward the curve's ends, so a slope is not bent where the curve starts and stops.
    local curve = {}
    for p = 1, #raw do
        local half = math.min(SMOOTH, p - 1, #raw - p)
        local tq = 0.0
        for q = p - half, p + half do tq = tq + raw[q].tq end
        tq = tq / (2 * half + 1)
        curve[p] = { rpm = raw[p].rpm, t = raw[p].t, hp = tq * raw[p].rpm / HP_RPM, tq = tq, psi = raw[p].psi }
    end
    run.curve = curve

    local peak = { hp = curve[1], tq = curve[1], psi = 0.0 }
    for _, p in ipairs(curve) do
        if p.hp > peak.hp.hp then peak.hp = p end
        if p.tq > peak.tq.tq + 0.05 then peak.tq = p end
        if p.psi > peak.psi then peak.psi = p.psi end
    end
    run.peak = peak

    run.rpmFrom = math.floor(Dyno.rpmOf(car, CRUISE_R) / 500) * 500
    run.rpmTo = car.limiter
    return run
end
