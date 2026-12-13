-- ============================================
-- whip_autos — the dyno's bed: its measurements, and where a car sits on it
-- ============================================
-- The bed is a prop (stream/whip_dyno.ytyp): a deck with the rear drum under the rear axle, and a carriage carrying
-- the front drum that slides to the car's wheelbase. It takes any car: only a driven axle's drum turns. Everything
-- here is in the bed's own space: its origin on the floor at its middle, +Y the car's nose, metres. No game calls:
-- client/dyno_bed.lua stands the props and reads the car; client/dyno_parts.lua moves its parts.

DynoBed = {}

--- The top of the deck and of the drums, above the floor.
DynoBed.TOP = 0.44
--- The bed's prop.
DynoBed.MODEL = 'whip_dyno_awd'
--- A drum: its own prop, turned with the tyre on it (DynoBay.turn). `halfFace` is half the width a tyre can run on.
DynoBed.DRUM = { model = 'whip_dyno_drum', radius = 0.20, axisZ = 0.24, halfFace = 1.30 }
--- A drum's brake rotors, one at each end of its shaft: one prop on every drum, its origin the drum's, moving and
--- turning with it (the carriage's rides with the carriage). Their 24 vanes repeat every 15 degrees, so they turn at
--- most `most` degrees a frame or are seen turning backwards.
DynoBed.BRAKE = { model = 'whip_dyno_brake_rotor', most = 6.8 }
DynoBed.RAMPS = 'whip_dyno_ramps'
--- The screen on its stand, and its picture in the stand's own space: its middle, the way its right and top edges
--- run, and its size.
DynoBed.SCREEN = {
    model = 'whip_dyno_screen',
    centre = { 0.0, 0.0069, 1.6146 }, right = { 1.0, 0.0, 0.0 }, up = { 0.0, -0.13917, 0.99027 },
    width = 1.16, height = 0.6525,
}

local REAR_AXIS = -1.60                         -- where the rear drum is
local CARRIAGE = { model = 'whip_dyno_carriage', from = 0.50, to = 2.10 }
local SLACK = 0.05                              -- a tyre this far off a drum's axis still sits on its top

--- Where a bed's screen stands, in the bed's space: ahead of the nose, facing the car (made at the bed's heading).
DynoBed.STAND_AT = { 0.0, 3.45 }

--- The most dynos a shop has: Config.Dyno.Places holds up to this many, and each has a place below.
DynoBed.MOST = 10

--- The shop's dynos, in the order they stand: each one's key, its row of Config.Dyno.Places (`index`: { at = a
--- vector4, the middle of its bed and, as w, the way a car on it faces }, read by DynoBed.placeOf), and its screen's
--- face. A dyno whose row is not there does not stand. A face is a prop over the picture, under the stand's glass, at
--- the stand's origin; its picture is the render target named like it without 'face_' (whip_dyno_1), drawn on each
--- frame (client/dyno_screen.lua). One face to a place, so each screen shows its own; a face that is not on the server
--- leaves its screen without a picture. DynoBed.PLACE has the same by key.
DynoBed.PLACES = {}
DynoBed.PLACE = {}
DynoBed.KEYS = {}
for i = 1, DynoBed.MOST do
    local p = { key = 'dyno' .. i, index = i, face = 'whip_dyno_face_' .. i }
    DynoBed.PLACES[i] = p
    DynoBed.PLACE[p.key] = p
    DynoBed.KEYS[i] = p.key
end
DynoBed.CARRIAGE = CARRIAGE.model

--- The screen face a bed stands with: its place's, or the first place's for a bed stood anywhere (the test bench's).
---@param where string|nil
---@return string
function DynoBed.faceOf(where)
    local p = where and DynoBed.PLACE[where]
    return p and p.face or DynoBed.PLACES[1].face
end

--- A dyno's place as Config.Dyno.Places has it now: the middle of its bed and the way a car on it faces, or nil when
--- the list has no such row (or its row is not a place).
---@param p table  one of DynoBed.PLACES
---@return vector3|nil at, number heading
function DynoBed.placeOf(p)
    local d = type(Config.Dyno) == 'table' and Config.Dyno or {}
    local row = p and type(d.Places) == 'table' and d.Places[p.index]
    local v = type(row) == 'table' and row.at or nil
    local x, y, z, w = v and tonumber(v.x), v and tonumber(v.y), v and tonumber(v.z), v and tonumber(v.w)
    if not (x and y and z and w) then return nil, 0.0 end
    return vector3(x, y, z), w
end

--- Where a dyno's screen stand is: its own place in its row (`stand`: a vector4, where it stands and which way it
--- faces), else where it belongs, ahead of its bed (STAND_AT) and facing as the bed does. Nil when the dyno itself has
--- no place.
---@param p table  one of DynoBed.PLACES
---@return vector3|nil at, number heading, boolean own  own: it has a place of its own
function DynoBed.standOf(p)
    local at, heading = DynoBed.placeOf(p)
    if not at then return nil, 0.0, false end
    local row = Config.Dyno.Places[p.index]
    local v = row.stand
    local x, y, z, w = v and tonumber(v.x), v and tonumber(v.y), v and tonumber(v.z), v and tonumber(v.w)
    if x and y and z and w then return vector3(x, y, z), w, true end
    return vector3(DynoBed.worldXYZ(at, heading, DynoBed.STAND_AT[1], DynoBed.STAND_AT[2], 0.0)), heading, false
end

-- ============================================
-- The moving parts (client/dyno_parts.lua)
-- ============================================
-- Each turns about one of its own axes: in the world, the bed's or the stand's heading first.

--- The stand's gauges, two rows of three from the front (rpm, torque, hp over oil, speed, boost): a needle each, its
--- pivot in the stand's space, tilted back
--- with the desk. A value `v` reads at 225 - 270 (v - lo) / (hi - lo) degrees from the needle's +X, about its Z.
DynoBed.NEEDLE = {
    model = 'whip_dyno_needle', tilt = 21.24,
    gauges = {
        { key = 'rpm', at = vector3(-0.305, 0.0542, 1.0359), lo = 0.0, hi = 8.0 },        -- thousands
        { key = 'torque', at = vector3(-0.225, 0.0542, 1.0359), lo = 0.0, hi = 8.0 },     -- lb-ft, hundreds
        { key = 'hp', at = vector3(-0.145, 0.0542, 1.0359), lo = 0.0, hi = 10.0 },        -- hundreds
        { key = 'oil', at = vector3(-0.305, -0.0147, 1.0091), lo = 0.0, hi = 100.0 },     -- psi
        { key = 'speed', at = vector3(-0.225, -0.0147, 1.0091), lo = 0.0, hi = 240.0 },   -- mph at the roller
        { key = 'boost', at = vector3(-0.145, -0.0147, 1.0091), lo = 0.0, hi = 30.0 },    -- psi
    },
}
--- The stand's stack light: a lit shell for each state, at the stand's origin; one shows at a time.
DynoBed.LAMP = { ready = 'whip_dyno_lamp_green', run = 'whip_dyno_lamp_amber', stop = 'whip_dyno_lamp_red' }
--- The stand's readout, over its printed READY: IN PROGRESS or STOPPED, at the stand's origin; neither when ready.
DynoBed.LCD = { run = 'whip_dyno_lcd_run', stop = 'whip_dyno_lcd_stop' }
--- The pop-up fan at the bed's front edge, on a hinge across the bed: folded down at rest (-180), flat and pointing
--- away from the car at -90, standing at 0, turned about its own X. Standing, it fills the bed from `standsFrom`
--- forward: a car whose nose reaches that far gets it flat. Its two rotors sit at `rotors` in its own frame, each
--- turned a further quarter about X, and spin about their own Z: their five blades repeat every 72 degrees, so they
--- turn at most `most` degrees a frame or are seen turning backwards.
DynoBed.FAN = {
    model = 'whip_dyno_fan', hinge = vector3(0.0, 2.515, 0.44),
    folded = -180.0, flat = -90.0, standing = 0.0, standsFrom = 2.455,
    rotor = 'whip_dyno_fan_rotor', rotors = { vector3(-0.205, 0.0, 0.21), vector3(0.205, 0.0, 0.21) }, most = 32.0,
}
--- The lead screw, turned as the carriage moves: `lead` metres a turn, square at the carriage's `zeroAt`.
DynoBed.SCREW = { model = 'whip_dyno_screw', at = vector3(0.0, 1.185, 0.115), tilt = -90.0, lead = 0.12, zeroAt = 1.30 }

-- ============================================
-- The straps
-- ============================================

--- The straps that tie a car down for a run, made by whip_rope when it is running (server/dyno.lua): their look, the
--- bed's tie-down eyes (on bars along the bed), the hook every game puts on each eye (client/dyno_bed.lua), and the
--- ratchet whip_rope carries on each strap where it hangs (CreateRope's attach). A strap starts at its hook's strap
--- eye, `hookEye` from the bar toward the car.
DynoBed.STRAP = {
    -- whip_rope takes its pieces as model hashes (a name would be dropped and its own rope drawn instead)
    look = { model = GetHashKey('whip_dyno_strap'), modelNoShadow = GetHashKey('whip_dyno_strap_ns'), thickness = 1.0 },
    eyes = {},
    hook = 'whip_dyno_hook', hookEye = 0.06,
    ratchet = 'whip_dyno_ratchet', ratchetAt = 0.3,     -- metres along the strap from its start
}
do
    local Z = 0.499
    for _, y in ipairs({ -2.08, -1.05, -0.45, 0.08 }) do     -- the rear half only: the front axle rides the carriage
        DynoBed.STRAP.eyes[#DynoBed.STRAP.eyes + 1] = vector3(-1.51, y, Z)
        DynoBed.STRAP.eyes[#DynoBed.STRAP.eyes + 1] = vector3(1.51, y, Z)
    end
end

--- A point (x, y, z) of a bed's space in the world, the bed at `at` facing `heading`, as three numbers: no vector made,
--- for what moves every frame.
---@return number x, number y, number z
function DynoBed.worldXYZ(at, heading, x, y, z)
    local h = math.rad(heading)
    local c, s = math.cos(h), math.sin(h)
    return at.x + x * c - y * s, at.y + x * s + y * c, at.z + z
end

--- A point of a bed's space in the world, the bed at `at` facing `heading`.
---@return vector3
function DynoBed.world(at, heading, p)
    return vector3(DynoBed.worldXYZ(at, heading, p.x, p.y, p.z))
end

--- A point of the world in a bed's space, the bed at `at` facing `heading`: across it, along it, and up.
---@return number x, number y, number z
function DynoBed.toBed(at, heading, p)
    local h = math.rad(heading)
    local c, s = math.cos(h), math.sin(h)
    local dx, dy = p.x - at.x, p.y - at.y
    return dx * c + dy * s, dy * c - dx * s, p.z - at.z
end

--- Where a vehicle on a bed is looked for, in the bed's space: its origin within halfWidth of the middle, from rear
--- (the ramps' foot) or deckRear (the deck's back end) to front, and within height of the floor.
DynoBed.OUTLINE = { halfWidth = 1.6, rear = -4.7, deckRear = -2.6, front = 2.6, height = 3.0 }

--- Where a point `p` is on a bed at `at` facing `heading`, when it is inside the bed's outline as far back as `rear`
--- (OUTLINE.deckRear: the deck's back end; OUTLINE.rear: the ramps' foot): across the bed and along it, or nil.
---@param rear number
---@return number|nil x, number|nil y
function DynoBed.inOutline(at, heading, p, rear)
    local x, y, z = DynoBed.toBed(at, heading, p)
    local o = DynoBed.OUTLINE
    if math.abs(x) <= o.halfWidth and y >= rear and y <= o.front and math.abs(z) <= o.height then return x, y end
    return nil
end

--- Is a vehicle whose origin is at `p` on the deck of a bed at `at` facing `heading` (not on its ramps)?
---@return boolean
function DynoBed.onDeck(at, heading, p)
    return DynoBed.inOutline(at, heading, p, DynoBed.OUTLINE.deckRear) ~= nil
end

--- A strap on a bed at `at` facing `heading`, in the world: its eye bar's middle, the way its hook hangs (toward the
--- car, square to the bar), where the strap starts (the hook's strap eye), and the car's end. The server makes the
--- strap from it, and every game hangs the hook and ratchet on the same line.
---@param s table  a tie's strap: { eye, x, y, z = the car's end in the car's own space }
---@param look table  the tie's (DynoBed.checkTie): { along, carZ = the car's origin in the bed's space }
---@return vector3|nil eye, vector3 hookY, vector3 from, vector3 to
function DynoBed.strapLine(at, heading, s, look)
    local e = DynoBed.STRAP.eyes[s.eye]
    if not e then return nil, vector3(0, 0, 0), vector3(0, 0, 0), vector3(0, 0, 0) end
    local eye = DynoBed.world(at, heading, e)
    local to = DynoBed.world(at, heading, vector3(s.x, look.along + s.y, look.carZ + s.z))
    -- the hook turns about the bar (the bed's Y): toward the car with the bar's own way taken out
    local h = math.rad(heading)
    local bar = vector3(-math.sin(h), math.cos(h), 0.0)
    local d = to - eye
    local along = d.x * bar.x + d.y * bar.y
    local y = vector3(d.x - bar.x * along, d.y - bar.y * along, d.z)
    local len = #y
    y = len > 0.001 and y / len or vector3(0.0, 0.0, 1.0)
    return eye, y, eye + y * DynoBed.STRAP.hookEye, to
end

-- ============================================
-- A bed as another game tells it, checked
-- ============================================
-- What a game says of a car on its bed travels through the server (server/dyno.lua), which checks it here and passes
-- on what it kept.

local within = TuningWithin
local MAX_STRAPS = 4
local FAN_HALF_WAY = (DynoBed.FAN.flat + DynoBed.FAN.standing) / 2

--- How a run looks on its bed, from another game, checked: the tyres' speed on the limiter (m/s), which way they turn,
--- where the drums and the carriage go and which drums turn, how far the fan goes up (FAN: flat or standing), and where
--- the car hangs (`held`: its origin in the bed's space, its nose up in degrees, and how many metres lower it rides).
--- nil when its tyres or where it hangs do not check out.
---@return table|nil look  { tyre, spin, drums, carriage, turns, fan, held = { x, y, z, pitch, ride } }
function DynoBed.checkLook(t)
    if type(t) ~= 'table' then return nil end
    local look = { tyre = within(t.tyre, 0.1, 500), spin = (tonumber(t.spin) or -1) > 0 and 1 or -1, drums = {},
                   carriage = within(t.carriage, -5, 5), turns = {},
                   fan = (tonumber(t.fan) or 0) < FAN_HALF_WAY and DynoBed.FAN.flat or DynoBed.FAN.standing }
    local held = type(t.held) == 'table' and t.held or {}
    local x, y, z = within(held.x, -2, 2), within(held.y, -5, 5), within(held.z, -1, 4)
    local pitch, ride = within(held.pitch, -15, 15), within(held.ride, 0, 0.5)
    if not look.tyre or not (x and y and z and pitch and ride) then return nil end
    look.held = { x = x, y = y, z = z, pitch = pitch, ride = ride }
    for i = 1, 2 do
        look.drums[i] = type(t.drums) == 'table' and within(t.drums[i], -5, 5) or nil
        look.turns[i] = type(t.turns) == 'table' and t.turns[i] == true or false
    end
    return look
end

--- A car's tie-down from another game, checked: its straps (an eye's number each, of STRAP.eyes, and the car's end in
--- the car's own space), where it sits along its bed and its height there, and the height of the floor the bed stands
--- on there (the server keeps it near its dyno's place). A strap that does not check out is left off; nil when its
--- place does not check out or no strap does.
---@return table|nil tie  { straps, along, carZ, floor }
function DynoBed.checkTie(t)
    if type(t) ~= 'table' then return nil end
    local tie = { straps = {}, along = within(t.along, -3, 3), carZ = within(t.carZ, 0, 3), floor = within(t.floor, -500, 3000) }
    local eyes = #DynoBed.STRAP.eyes
    for i = 1, type(t.straps) == 'table' and MAX_STRAPS or 0 do
        local s = t.straps[i]
        if type(s) == 'table' then
            local eye = math.tointeger(tonumber(s.eye) or 0)
            local x, y, z = within(s.x, -2, 2), within(s.y, -4, 4), within(s.z, -1.5, 2.5)
            if eye and eye >= 1 and eye <= eyes and x and y and z then
                tie.straps[#tie.straps + 1] = { eye = eye, x = x, y = y, z = z }
            end
        end
    end
    if not tie.along or not tie.carZ or not tie.floor or #tie.straps == 0 then return nil end
    return tie
end

-- ============================================
-- Where a car sits
-- ============================================

--- Where a car sits on the bed: its rear axle on the rear drum, the carriage under its front axle.
---   car.frontY, car.rearY   its axles, forward of its own origin (the rear's is negative)
---   car.halfWidth           the outer edge of its widest driven tyre, from its middle
---   car.axles               how many axles it has
---   car.driven              whether it has a driven axle
--- Answers { y = the car's origin on the bed, drums = { each drum's y }, carriage = the carriage's y }, or false and
--- why this car cannot go on.
---@param car { frontY: number, rearY: number, halfWidth: number, axles: integer, driven: boolean }
---@return table|false seat, string|nil why
function DynoBed.seat(car)
    if car.axles ~= 2 then return false, 'The dyno takes two axles' end
    if not car.driven then return false, 'This vehicle has no driven wheels' end
    local wheelbase = car.frontY - car.rearY
    if not (wheelbase > 0.3) then return false, 'This vehicle\'s wheels could not be measured' end
    if car.halfWidth > DynoBed.DRUM.halfFace + SLACK then return false, 'This vehicle is too wide for the dyno' end
    local y = REAR_AXIS - car.rearY
    local front = y + car.frontY
    if front < CARRIAGE.from - SLACK then return false, 'This vehicle is too short for the dyno' end
    if front > CARRIAGE.to + SLACK then return false, 'This vehicle is too long for the dyno' end
    local carriage = math.max(CARRIAGE.from, math.min(CARRIAGE.to, front))
    return { y = y, drums = { REAR_AXIS, carriage }, carriage = carriage }
end

--- Where the carriage rests with no car on the bed.
DynoBed.CARRIAGE_REST = (CARRIAGE.from + CARRIAGE.to) / 2
--- The drums' places with no car on the bed: the rear's, and the carriage's at rest.
DynoBed.REST_DRUMS = { REAR_AXIS, DynoBed.CARRIAGE_REST }
