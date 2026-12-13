fx_version 'cerulean'
game 'gta5'
lua54 'yes'

name 'whip_autos'
description 'Whiplash — a vehicle customisation shop, and bolt-on power: a turbo that spools, a nitrous bottle, every car\'s top speed and how long its gears take. The worked example of a whip satellite.'
author 'Whippy'
version '1.0.4'
whip_updates 'WHIPFX/whip_autos'   -- whip_core checks this repository's releases for a newer version

-- power (turbo, nitrous, top speed, shift time): client/power/, server/power/, and the Power section
-- at the end of config.lua

shared_script '@whip_core/lib/satellite.lua'
shared_script 'config.lua'
shared_script 'shared/shop.lua'
shared_script 'shared/tuning.lua'
shared_script 'shared/power.lua'      -- the turbo, nitrous and vehicle-class settings
shared_script 'shared/ecu.lua'        -- the ECU's tune: its sliders and what each trades; after tuning.lua and power.lua
shared_script 'shared/dyno.lua'       -- the dyno's model: a run worked out from a car's figures; after tuning.lua and power.lua
shared_script 'shared/dyno_bed.lua'   -- the dyno bed's measurements, where a car sits on it, and what a game says of it; after tuning.lua
shared_script 'shared/settings.lua'   -- config.lua as a page in /whip → Settings; after config, power, ecu, dyno_bed
shared_script 'shared/goals.lua'      -- the Director's Customise Vehicle goal
shared_script 'shared/director.lua'   -- the Director's Force Open Whiplash task

server_scripts {
    'server/main.lua',
    'server/director.lua',  -- the Director's cards (Customise Vehicle, Force Open Whiplash)
    'server/engines.lua',   -- the engine swap list (engines.json)
    'server/tuning.lua',    -- tuning prices, saved on the car
    'server/look.lua',      -- a Director car's Whiplash look; after tuning.lua
    'server/dev.lua',       -- developer tools, not part of the shop
    'server/dyno.lua',      -- one driver to a dyno
    'server/ecu.lua',       -- tuning a car's ECU on a dyno, and the fuel a tune burns; after dyno.lua
    -- power: the turbo and the nitrous bottle
    'server/power/turbo.lua',
    'server/power/nitrous.lua',
}

client_scripts {
    '@whip_core/lib/cost.lua',   -- timing for whip_core's /whipcost
    '@whip_core/client/world_quad.lua',   -- draws the dyno's screen in the world
    'client/boxfit.lua',    -- framing any car for the camera
    'client/camera.lua',
    'client/catalogue.lua',
    'client/tuning.lua',    -- before session.lua
    'client/session.lua',
    'client/director.lua',  -- the Director opening Whiplash, and a goal's checklist
    'client/look.lua',      -- the world builder's Whiplash button
    'client/ui.lua',
    'client/main.lua',
    'client/dyno_screen.lua', -- the pictures on the dynos' screen stands (html/dyno/screen.html)
    'client/dyno_wheels.lua', -- a car's wheels on the dyno: which are driven, and turning them as this game takes it
    'client/dyno_parts.lua', -- the dyno's moving parts: gauge needles, stack light, fan, lead screw; before dyno_bed.lua
    'client/dyno_bed.lua',  -- the dyno's bed stood in the world, with its drums and carriage; after dyno_screen.lua
    'client/dyno_hold.lua', -- a car held where it hangs over the rollers; after tuning.lua, before dyno_live.lua
    'client/dyno_live.lua', -- every dyno's run, worked out and shown on every game near it; after dyno_bed.lua
    'client/dyno.lua',      -- the dyno's rig: a run played on the car; after tuning.lua and dyno_bed.lua
    'client/dyno_tie.lua',  -- a car tied down on the dyno, and held there; after dyno.lua
    'client/dyno_controls.lua', -- starting and stopping a run: the red button on each screen stand
    'client/dyno_ecu.lua',  -- tuning a car's ECU on a dyno's screen
    'client/dev.lua',       -- /whiplash* developer commands, not part of the shop
    'client/dyno_test.lua', -- /whiplashdyno: a dyno run and the dyno's test bench, a developer tool; after dyno.lua
    'client/dyno_calibrate.lua', -- /whiplashdyno calibrate: timed runs in game the road run's 0-30, 0-60 and 0-100 are fitted to; after dyno_test.lua
    -- power
    'client/power/handling.lua',    -- the turbo's and nitrous's torque on the car
    'client/power/turbo.lua',
    'client/power/nitrous.lua',
    'client/power/top_speed.lua',   -- every car's top speed raised (Config.TopSpeedBonusMph)
    'client/power/shift_time.lua',  -- every gear change slower, per vehicle class (Config.ShiftTimeByClass)
    'client/power/gearbox.lua',     -- when it changes gear, from how hard the car is driven (Config.Gearbox)
    'client/power/ecu.lua',         -- the ECU's tune on the car this player drives; after handling.lua
}

-- the Nitrous Bottle item's prop: stream/ for Legacy, stream_enhanced/ for Enhanced
-- no stream/ files in files below
data_file 'DLC_ITYP_REQUEST' 'stream/whip_nitro_bottle.ytyp'
-- the dyno's props (whip_dyno_*, 22 models): the bed (whip_dyno_awd) with its drums, brake rotors, sliding carriage,
-- lead screw, ramps and pop-up fan, the straps with their hooks and ratchets, and the screen stand with its faces,
-- gauge needles, stack light and readout. One type file and one texture dictionary for them all.
-- restarting this resource with players in game leaves their dyno screens dark until they rejoin: the game throws
-- loading a screen face again (its type file goes before the scripts can let go of the face)
data_file 'DLC_ITYP_REQUEST' 'stream/whip_dyno.ytyp'

ui_page 'html/index.html'

-- only this resource's page may call its NUI callbacks
nui_callback_strict_mode 'true'

-- the shop's page; one line per folder, no * in a folder name
files {
    'html/index.html',
    'html/settings.html',   -- the shop as /whip → Settings → Autos previews it (js/preview.js in the game's place)
    'html/js/*.js',
    'html/img/wheels/*.webp',
    'html/img/mods/*.webp',
    'html/img/art/*.webp',
    'html/img/art/*.svg',
    'html/img/pad/*.svg',   -- controller button pictures
    'html/fonts/*.woff2',
    'html/img/items/*.webp',   -- the nitrous bottle's inventory picture
    'html/dyno/screen.html',   -- the dyno's screen: a page of its own, drawn on the stand
    'html/dyno/screen.js',
    'html/dyno/ready.png',     -- the screen as it stands ready: shown by every stand with no run on it
}

-- the WHIPLASH shop building in Burton is the separate resource whip_autos_shop

-- Chameleon paints (161-222) need the separate resource chameleon_paint, or they turn a car black

dependencies { 'whip_core' }
whip_requires '1.0'   -- the whip_core it is built for: the setup report flags an older one
