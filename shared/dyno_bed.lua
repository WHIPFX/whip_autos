-- ============================================
-- whip_autos — the dyno's bed: its measurements, and where a car sits on it
-- ============================================
-- The bed is a prop: a deck with a drum under each driven axle (stream/whip_dyno.ytyp). There are three, with one
-- outline and one origin, so one can stand where another stood:
--   rwd   one drum, under the rear axle
--   fwd   one drum, under the front axle
--   awd   the rear drum, and a carriage carrying the front drum that slides to the car's wheelbase
-- Everything here is in the bed's own space: its origin on the floor at its middle, +Y the car's nose, metres.
-- No game calls: client/dyno_bed.lua stands the props and reads the car.

DynoBed = {}

--- The top of the deck and of the drums, above the floor.
DynoBed.TOP = 0.44
--- A drum: its own prop, turned by the rig. `halfFace` is half the width a tyre can run on.
DynoBed.DRUM = { model = 'whip_dyno_drum', radius = 0.20, axisZ = 0.24, halfFace = 1.15 }
DynoBed.RAMPS = 'whip_dyno_ramps'
--- The screen on its stand, and its picture in the stand's own space: its middle, the way its right and top edges
--- run, and its size.
DynoBed.SCREEN = {
    model = 'whip_dyno_screen',
    centre = { 0.0, 0.0069, 1.6146 }, right = { 1.0, 0.0, 0.0 }, up = { 0.0, -0.13917, 0.99027 },
    width = 1.16, height = 0.6525,
}

local REAR_AXIS, FRONT_AXIS = -1.60, 1.70       -- where the rear drum and the fwd bed's drum are
local DECK_FRONT, DECK_REAR = 2.35, -2.12       -- how far forward and back an axle with no drum can stand on deck
local CARRIAGE = { model = 'whip_dyno_carriage', from = 0.50, to = 2.10 }
local SLACK = 0.05                              -- a tyre this far off a drum's axis still sits on its top

--- Each bed's prop.
DynoBed.MODEL = { rwd = 'whip_dyno_rwd', fwd = 'whip_dyno_fwd', awd = 'whip_dyno_awd' }
--- The screen's face for each bed: a prop over the picture, under the stand's glass, at the stand's origin. Its
--- picture is a render target named like it without 'face_' (whip_dyno_rwd), drawn on by the script each frame.
DynoBed.FACE = { rwd = 'whip_dyno_face_rwd', fwd = 'whip_dyno_face_fwd', awd = 'whip_dyno_face_awd' }

-- The moving parts (client/dyno_parts.lua turns them). Each turns about its own Z: in the world it is the bed's or
-- the stand's heading, then `tilt` about X, then its angle about Z.

--- The stand's gauges, left to right from the front: a needle each, its pivot in the stand's space. A value `v` reads
--- at 225 - 270 (v - lo) / (hi - lo) degrees from the needle's +X. AFR is not worked out by the model: the gauge
--- shows a believable mixture from the pedal (client/dyno_parts.lua).
DynoBed.NEEDLE = {
    model = 'whip_dyno_needle', tilt = 21.24,
    gauges = {
        { key = 'rpm', at = vector3(-0.315, 0.0249, 1.0245), lo = 0.0, hi = 8.0 },     -- thousands
        { key = 'boost', at = vector3(-0.225, 0.0249, 1.0245), lo = 0.0, hi = 30.0 },  -- psi
        { key = 'afr', at = vector3(-0.135, 0.0249, 1.0245), lo = 10.0, hi = 20.0 },   -- air to fuel
    },
}
--- The stand's stack light: a lit shell for each state, at the stand's origin; one shows at a time.
DynoBed.LAMP = { ready = 'whip_dyno_lamp_green', run = 'whip_dyno_lamp_amber', stop = 'whip_dyno_lamp_red' }
--- The fan at every bed's front edge: two rotors turning about the upright, their hubs in the bed's space.
DynoBed.ROTOR = { model = 'whip_dyno_fan_rotor', at = { vector3(-0.45, 2.715, 0.44), vector3(0.45, 2.715, 0.44) } }
--- The awd bed's lead screw, turned as the carriage moves: `lead` metres a turn, square at the carriage's `zeroAt`.
DynoBed.SCREW = { model = 'whip_dyno_screw', at = vector3(0.0, 1.185, 0.115), tilt = -90.0, lead = 0.12, zeroAt = 1.30 }
--- The straps that tie a car down for a run, made by whip_rope when it is running (server/dyno.lua): its look, and
--- each bed's tie-down eyes in the bed's space.
DynoBed.STRAP = {
    look = { model = 'whip_dyno_strap', modelNoShadow = 'whip_dyno_strap_ns', thickness = 0.6 },
    eyes = {},
}
do
    local Z = 0.499
    local alongBy = {
        rwd = { -2.08, -1.05, -0.3, 0.5, 1.3, 2.1 },
        fwd = { -1.9, -1.1, -0.3, 0.5, 1.2, 2.2 },
        awd = { -2.08, -1.05, -0.45, 0.08 },      -- the rear half only: the front axle rides the carriage
    }
    for kind, along in pairs(alongBy) do
        local eyes = {}
        for _, y in ipairs(along) do
            eyes[#eyes + 1] = vector3(-1.36, y, Z)
            eyes[#eyes + 1] = vector3(1.36, y, Z)
        end
        DynoBed.STRAP.eyes[kind] = eyes
    end
end

--- The shop's dynos: each one's key (its bed's kind) and where Config.Dyno keeps its place and its facing. A list, in
--- the order they stand; DynoBed.PLACE has the same by key.
DynoBed.PLACES = {
    { key = 'rwd', coords = 'RwdCoords', heading = 'RwdHeading' },
    { key = 'awd', coords = 'AwdCoords', heading = 'AwdHeading' },
    { key = 'fwd', coords = 'FwdCoords', heading = 'FwdHeading' },
}
DynoBed.PLACE = {}
DynoBed.KEYS = {}
for i, p in ipairs(DynoBed.PLACES) do
    DynoBed.PLACE[p.key] = p
    DynoBed.KEYS[i] = p.key
end
DynoBed.CARRIAGE = CARRIAGE.model

--- Which bed a car needs, from which of its axles are driven.
---@param front boolean
---@param rear boolean
---@return 'rwd'|'fwd'|'awd'|nil kind  nil: no driven axle
function DynoBed.kind(front, rear)
    if front and rear then return 'awd' end
    if front then return 'fwd' end
    if rear then return 'rwd' end
    return nil
end

--- Where a car sits on a bed.
---   car.frontY, car.rearY   its axles, forward of its own origin (the rear's is negative)
---   car.halfWidth           the outer edge of its widest driven tyre, from its middle
---   car.axles               how many axles it has
--- Answers { kind, y = the car's origin on the bed, drums = { each drum's y }, carriage = the carriage's y or nil },
--- or false and why this car cannot go on.
---@param kind 'rwd'|'fwd'|'awd'|nil  nil (no driven axle) is turned away
---@param car { frontY: number, rearY: number, halfWidth: number, axles: integer }
---@return table|false seat, string|nil why
function DynoBed.seat(kind, car)
    if car.axles ~= 2 then return false, 'The dyno takes two axles' end
    if not DynoBed.MODEL[kind] then return false, 'This vehicle has no driven wheels' end
    local wheelbase = car.frontY - car.rearY
    if not (wheelbase > 0.3) then return false, 'This vehicle\'s wheels could not be measured' end
    if car.halfWidth > DynoBed.DRUM.halfFace + SLACK then return false, 'This vehicle is too wide for the dyno' end

    if kind == 'fwd' then
        local y = FRONT_AXIS - car.frontY
        if y + car.rearY < DECK_REAR then return false, 'This vehicle is too long for the dyno' end
        return { kind = kind, y = y, drums = { FRONT_AXIS } }
    end

    local y = REAR_AXIS - car.rearY
    if kind == 'rwd' then
        if y + car.frontY > DECK_FRONT then return false, 'This vehicle is too long for the dyno' end
        return { kind = kind, y = y, drums = { REAR_AXIS } }
    end

    -- awd: the carriage goes under the front axle, as near as its travel lets it
    local front = y + car.frontY
    if front < CARRIAGE.from - SLACK then return false, 'This vehicle is too short for the dyno' end
    if front > CARRIAGE.to + SLACK then return false, 'This vehicle is too long for the dyno' end
    local carriage = math.max(CARRIAGE.from, math.min(CARRIAGE.to, front))
    return { kind = kind, y = y, drums = { REAR_AXIS, carriage }, carriage = carriage }
end

--- Where the carriage rests with no car on the bed.
DynoBed.CARRIAGE_REST = (CARRIAGE.from + CARRIAGE.to) / 2
--- The rear drum's place: where a bed's own drum is before a car is on it (the fwd bed's is the front one).
---@param kind 'rwd'|'fwd'|'awd'
---@return number[] drums  each drum's y
function DynoBed.restDrums(kind)
    if kind == 'fwd' then return { FRONT_AXIS } end
    if kind == 'awd' then return { REAR_AXIS, DynoBed.CARRIAGE_REST } end
    return { REAR_AXIS }
end
