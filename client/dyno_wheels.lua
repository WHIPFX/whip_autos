-- ============================================
-- whip_autos — a car's wheels on the dyno (client)
-- ============================================
-- Which of a car's wheels are driven and how big they are, and turning a wheel at a speed for a frame: the rig turns
-- the driver's own car's (client/dyno.lua), and every game turns another player's car's as it shows their run
-- (client/dyno_live.lua).
--
-- How SetVehicleWheelRotationSpeed takes a wheel differs between games. On GTA V Legacy it sets the wheel's turning
-- speed. On FiveM for GTA V Enhanced it was found to set the wheel's ANGLE: the game folds the value into half a turn
-- either side every frame (a value past pi reads back one turn, 2 pi, nearer zero), and a wheel given the same value
-- each frame is drawn standing still. Which it is is tried once (mode), not taken from the game's name, so a FiveM
-- that is put right turns the wheels by their speed again by itself.
--
-- Past about 36 degrees a frame a spoked wheel strobes, as in film: it looks to slow down, stop or run backwards as it
-- speeds up. A wheel is drawn no faster than Config.Dyno.WheelSpinCap degrees a frame; the drums have no spokes to
-- strobe, and they, the revs and the readings keep the run's true speed.

DynoWheels = {}

--- The sign of a wheel turning forward, as the game keeps it: FiveM's GetVehicleWheelSpeed is minus the turning speed
--- times the tyre's radius.
DynoWheels.FORWARD = -1.0
local TYRE_RADIUS = 0.34          -- metres, for a wheel the game cannot size
local TWO_PI = 2 * math.pi
local PROBE = 5.0                 -- written once and read back on the next frame: past pi, short of two pi

local mode = nil                  -- 'speed' | 'angle' once found
local probing = nil               -- { veh, index, frame } while the try is out
local angles = {}                 -- [veh] = { [wheel index] = its angle }, while turned by angle
local smoothDt, smoothFrame = 1 / 60, -1

--- A game yes/no as a boolean: a BOOL native answers 1 or false, never true.
local function yes(v) return v == true or v == 1 end

-- ============================================
-- A car's wheels
-- ============================================

--- Is wheel `index` of `count` driven? A game that cannot say: the rear half (GTA numbers the front wheels first).
---@param veh number
---@param index integer
---@param count integer
---@return boolean
function DynoWheels.isDriven(veh, index, count)
    if type(GetVehicleWheelIsPowered) == 'function' then return yes(GetVehicleWheelIsPowered(veh, index)) end
    return index >= math.floor(count / 2)
end

--- Wheel `index`'s tyre radius in metres.
---@param veh number
---@param index integer
---@return number
function DynoWheels.radius(veh, index)
    local r = type(GetVehicleWheelTireColliderSize) == 'function' and GetVehicleWheelTireColliderSize(veh, index) or nil
    return (type(r) == 'number' and r > 0.1) and r or TYRE_RADIUS
end

--- A car's driven wheels: { { index, radius } }.
---@param veh number
---@return { index: integer, radius: number }[]
function DynoWheels.driven(veh)
    local out, count = {}, GetVehicleNumberOfWheels(veh)
    for i = 0, count - 1 do
        if DynoWheels.isDriven(veh, i, count) then out[#out + 1] = { index = i, radius = DynoWheels.radius(veh, i) } end
    end
    return out
end

-- ============================================
-- Turning a wheel
-- ============================================

--- The most a wheel is drawn turning in a frame, in radians (0: no limit).
local function cap()
    return math.rad(tonumber(type(Config.Dyno) == 'table' and Config.Dyno.WheelSpinCap) or 0)
end

--- A frame's length, smoothed: frames come a few milliseconds apart either way, and a limit taken from each one's own
--- length makes a wheel's drawn speed jump from frame to frame.
local function frameTime()
    local n = GetFrameCount()
    if n ~= smoothFrame then
        smoothFrame = n
        smoothDt = smoothDt + (math.min(GetFrameTime(), 0.1) - smoothDt) * 0.05
    end
    return math.max(smoothDt, 1 / 240)
end

--- How SetVehicleWheelRotationSpeed takes a wheel on this game: 'speed' or 'angle', or nil while that is being found
--- out (two frames, on the first wheel asked about).
---@param veh number
---@param index integer
---@return 'speed'|'angle'|nil
function DynoWheels.mode(veh, index)
    if mode then return mode end
    local frame = GetFrameCount()
    if probing then
        if probing.veh == veh and probing.index == index then
            if frame == probing.frame then return nil end
            local got = GetVehicleWheelRotationSpeed(veh, index)
            probing = nil
            mode = math.abs(got - (PROBE - TWO_PI)) < 0.05 and 'angle' or 'speed'
            SetVehicleWheelRotationSpeed(veh, index, 0.0)
            print(('[whip_autos] the dyno turns a wheel by its %s on this game (a %.1f read back as %.3f)'):format(mode, PROBE, got))
            return mode
        end
        if frame - probing.frame < 30 then return nil end     -- another wheel's try is out; a stale one is dropped
    end
    SetVehicleWheelRotationSpeed(veh, index, PROBE)
    probing = { veh = veh, index = index, frame = frame }
    return nil
end

--- The way this game turns a wheel, once found: 'speed' or 'angle', or nil.
---@return 'speed'|'angle'|nil
function DynoWheels.found() return mode end

--- A wheel turned at `speed` (radians a second) for this frame, the way this game takes it, drawn no faster than the
--- cap. Answers what was written, or nil while the way is being found out.
---@param veh number
---@param index integer
---@param speed number
---@return number|nil
function DynoWheels.spin(veh, index, speed)
    local m = DynoWheels.mode(veh, index)
    if not m then return nil end
    local most = cap()
    if m == 'speed' then
        if most > 0 then
            local top = most / frameTime()
            speed = math.max(-top, math.min(top, speed))
        end
        SetVehicleWheelRotationSpeed(veh, index, speed)
        return speed
    end
    -- by its angle: moved on by this frame's turn, at most the cap
    local a = angles[veh]
    if not a then
        a = {}
        angles[veh] = a
    end
    local step = speed * GetFrameTime()
    if most > 0 then step = math.max(-most, math.min(most, step)) end
    local angle = ((a[index] or 0.0) + step + math.pi) % TWO_PI - math.pi
    a[index] = angle
    SetVehicleWheelRotationSpeed(veh, index, angle)
    return angle
end

--- A wheel let go of: stopped where it turns by speed; where it turns by angle, left at the angle it has.
---@param veh number
---@param index integer
function DynoWheels.stop(veh, index)
    local a = angles[veh]
    if a then
        a[index] = nil
        if next(a) == nil then angles[veh] = nil end
    end
    if mode ~= 'angle' then SetVehicleWheelRotationSpeed(veh, index, 0.0) end
end
