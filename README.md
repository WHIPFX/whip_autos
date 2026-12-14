# whip_autos

Whiplash, the car customisation shop for [WHIP](https://github.com/WHIPFX/txAdmin-recipe). Players drive onto the
lift, try parts on and pay in cash or by bank. It also adds turbos, a nitrous bottle, and top speed and gear-change
settings for every car on the server.

The shop building in Burton is a separate resource, [whip_autos_shop](https://github.com/WHIPFX/whip_autos_shop).

## Features

- **Looks.** Body parts (Benny's included), wheels from 13 ranges, tyre smoke, xenon lights, neon underglow, window
  tint, extras, liveries, and every GTA paint, the colour-shifting Chameleon paints included.
- **Performance.** Engine, brakes, transmission, suspension and armour upgrades, and a turbo, tuned by an ECU from
  5 to 30 psi.
- **Tuning.** Engine swaps from other vehicles, stance (ride height, track, camber, wheel size and width),
  handling (springs, dampers, anti-roll, steering lock, grip, handbrake) and drivetrain (FWD, RWD or AWD).
- **Try before you buy.** Parts go on the car as the player browses. Leaving without paying puts the car back.
- **Repairs.** Panels, engine and tyres, with a wash.
- **Nitrous.** A Nitrous Bottle item, fitted from the inventory in a car or on a motorbike.
- **Every car.** A top speed bonus, gear changes timed by class that transmission upgrades make quicker, and a
  gearbox computer that shifts like an automatic for players on a controller.
- **Dyno.** Three dynos in the shop's hall measure a car's power and torque on the rollers, or time its 0-30, 0-60
  and 0-100 mph (simulated), on a screen everyone nearby sees. Cars are tied down from the dyno's stand; one run
  without its straps may wobble off the rollers.
- **ECU tuning.** An ECU from the Tuning shelf, tuned on a dyno's screen: ignition timing, cam timing, fuel
  mixture, the turbo's boost and the nitrous jet. Each is a trade: torque given up somewhere in the revs, fuel burned,
  a slower spool or a shorter bottle. The tune stays with the car for whoever drives it, the nitrous jet with or
  without a bottle fitted.
- **Ownership rules.** Let anyone work on any car, or keep performance and tuning, or everything but repairs, to the
  car's owner.
- **Safe payments.** The server prices every order from its own config and refunds the payment if fitting fails.
- **Director.** A goal card that asks a player to customise a car, a card that opens Whiplash for them, and a
  Whiplash look for scenario cars.
- **Controller support** throughout the shop.

## Requirements

- `whip_core`.
- [whip_autos_shop](https://github.com/WHIPFX/whip_autos_shop) for the shop building. Without it, move the shop floor
  in the settings.
- [chameleon_paint](https://github.com/WHIPFX/chameleon_paint) for the Chameleon paints' colour ramps. Without it those
  paints turn a car black.
- [whip_rope](https://github.com/WHIPFX/whip_rope) for the dyno's straps. Without it a car cannot be tied down.
- [whip_fuel](https://github.com/WHIPFX/whip_fuel) for the ECU's fuel costs (a tune burns more fuel; the fuel mixture
  trades power for fuel). Without it the fuel mixture slider is off.

## Installation

WHIP's txAdmin recipe installs it, with whip_autos_shop.

By hand, put `whip_autos` and `whip_autos_shop` in your `resources` folder and add these lines to `server.cfg`,
after `ensure whip_core`:

```cfg
ensure whip_autos
ensure whip_autos_shop
```

There's no SQL to import.

**Updating:** if you've run `/whiplashengines`, copy `engines.json` out before you replace the folder. Values saved in
`/whip` for settings that are no longer on the page (shift times by class and by model, turbo spool and shift loss,
nitrous fitting time, swapped engines' power limits, stance travel, the floor's size, the camera following parts) don't
apply: `config.lua`'s do. A shop entry location or repair price saved there needs setting again.

## For players

Drive onto the lift inside Whiplash (marked on the floor with a wrench; it lights once you're on it), open the **F1**
wheel and pick **Enter Whiplash**. Only the driver can.

| Key | Controller | Does |
| --- | --- | --- |
| **Scroll** or **← →** | D-pad | Browse |
| Hold **right mouse** | Right stick | Turn the camera |
| **C** | **RB** | Standard camera: stays on the car instead of moving to each part |
| **Esc** | **B** | Back |
| **Backspace** | | Leave the shop |

**Nitrous:** use a Nitrous Bottle from the inventory while sitting in the car. Then hold **Shift** (**A** on a
controller) to boost. Players can rebind Shift in GTA's **Settings > Key Bindings > FiveM**.

**Dyno:** drive onto a dyno and get out with the key left in the ignition, then pick **Start Dyno Run** on the red
button at the dyno's stand. Nobody may sit at the wheel. The button also stops a run, ties the car down or lets it
go, and has the dyno's settings: build boost, auto nitrous from an rpm, and the road run.

**ECU:** fit one on Whiplash's Tuning shelf, put the car on a dyno and pick **Tune ECU** at its stand. Move the
cursor with the mouse (left stick), drag a slider or step it with the wheel (D-pad), **Run pull** to try the tune on
the dyno and **Write to ECU** to keep it. **C** or **Esc** (**B**) leaves. Anyone at the dyno can tune the car on it.

## Configuration

The settings an owner usually changes are on **/whip > Settings > Autos**, in tabs that follow the shop's shelves:
the shop's name, entry location and map blip, who can modify a car, every price, which engines a swap offers, how
far the tuning sliders go, how strong turbos and nitrous are, the ECU power cap, top speed, shifting, and where
the dynos stand. Beside them is the shop itself as players see it, on a stock car: a change shows there before you
apply it, pointing at a setting shows where it is, and clicking a shelf or part brings its settings up. `config.lua`
holds the defaults and the rest: camera shots, shelves, mod slots, the turbo's boost range and spool, shift times
and the gearbox's figures. A value saved in game wins over `config.lua`; **Reset** goes back to it.

**Dynos** are a list on the Dyno tab, up to 10. **Add a dyno** puts you in a free camera with a see-through dyno: hold
the right mouse button to fly (WASD) and look, drag its arrows to move it and its ring to turn it, then **Place**. On a
controller the sticks fly, X brings it to where you look, the D-pad turns, raises and lowers it, A places it and B
cancels. **Place** on a row moves that dyno the same way. Apply to keep them.

A dyno's screen stand is placed apart from it, up to 20 m away. It starts in front of the bed and stays where it is
when you move the bed: press **Tab** (Y) while placing to move the arrows to the stand, and **Tab** again to go back to
the dyno. The **Stand** column shows where each stand is; empty means in front of its dyno.

Three settings change every car on the server, police cars included. If players say cars feel slow, check these
first:

| Setting | Default | Does |
| --- | --- | --- |
| Top speed bonus | 35 mph | Lengthens the gearing of every car and motorbike. A car still needs the power to reach it. 0 turns it off. |
| Realistic shifting | On | Stock gear changes take 1.6 to 5 times GTA's time, by class. Each transmission upgrade makes them quicker. |
| Gearbox computer | On | Shifts like an automatic, from how hard the player drives. Controller only. |

**The turbo** is sold on or off at its own price, **Turbo** on the Performance tab (`Config.Turbo.Price`; the Turbo row
of the on / off parts isn't used), fitted at `Config.Turbo.Psi`. An ECU tunes its boost between `MinPsi` and `MaxPsi`.
A car keeps the psi it has: narrowing the range past it gives that car no boost until it's tuned back inside.

**Engine sounds:** an add-on car whose sound is named differently from its model goes in
`Config.Tuning.EngineSoundOverrides`.

The nitrous bottle is the item `nitro`. No shop sells it until you stock it in one. In the hand and on the ground it is
the prop `whip_nitro_bottle`, which whip_autos streams.

## Admin tools

These need `whip.devtools` with developer mode on in `/w`.

| Command | Does |
| --- | --- |
| `/whiplash` | Opens the shop on the car you're driving, wherever you are. Again closes it. |
| `/whiplashtune` | Puts an engine, stance, handling setup or drivetrain on the car you're driving, free. Type it alone for the usage. |
| `/whiplashengines` | Rebuilds the engine swap list (`engines.json`) by measuring every vehicle in the game. Run it after adding add-on cars; it takes a few minutes. |

The Object Viewer (`/w`, **G** on a saved car) has **Open Whiplash**, which opens the shop on that car.

In developer mode the basket has a third way to pay, **Free**: the parts go on and nothing is charged. The activity log
lists each free order as `whiplash_free`, with what it would have cost.

## Troubleshooting

| Problem | Check |
| --- | --- |
| The shop won't open | The car is on the lift (**Shop entry location**, and `Config.Shop.radius`) and the player is driving it. Someone else may be working on it. |
| Only Repair, or no Performance and Tuning | **Who can modify a car**: the player doesn't own it. |
| Paid, but the part isn't on | The server console prints `refunded` or `COULD NOT REFUND`. The activity log lists each sale as "Whiplash customisation". |
| Chameleon paints come out black | `chameleon_paint` isn't started, or another resource streams `vehicle_paint_ramps.ytd` too. |
| A turbo does nothing | Its psi is outside `Config.Turbo.MinPsi` to `MaxPsi`, or **Turbo strength** is 0. |
| The engine list is missing add-on cars | Run `/whiplashengines`. |
| Players crash on `restart whip_autos` | A car was strapped to a dyno. Let it go first, or restart the whole server. |

## For developers

whip_autos is WHIP's worked example of a shop that takes money for work on a car. **Learning from whip_autos** in
WHIP's docs (`whip_core/docs.html`) walks through it file by file.

The turbo's boost and the nitrous bottle are the vehicle stats `boost` and `nitro`. Read or react to them with
whip_core's vehicle stat exports (**Hearing a stat change: OnVehicleStatChanged** in the docs). On the server,
`exports.whip_autos:GetOpenSessions()` lists who is in the shop.

### Tests

`lua54 tests/run.lua [model|tie|bill|ecu|limits|claims|tuner|screen|faces|live|prices]` runs the dyno's and the
shop's real files with no game, against stand-ins (`tests/harness.lua`); with no name it runs them all:

- `model`: every run of the cars the road model was fitted to (`tests/cars.lua`) reads as `tests/dyno_expected.lua` has
  it; a crash brakes and replays the same; a wobble falls inside the drive.
- `tie`: straps, wobbles and crashes on the server.
- `bill`: auto nitrous comes off the bottle as it burns, and settles exactly at the run's end.
- `ecu`: a tune's checks, what each slider does (on every test car: the cam trades peak power for 0-60, the boost is
  the turbo's psi, the nitrous jet empties the bottle faster), and the server's tuning: one tuner to a dyno, the tune
  and the turbo's psi written together, the fuel and nitrous rates asked.
- `limits`: fuel and torque at the ECU sliders' ends; a two-gear car's spin-up kept to its limiter.
- `claims`: a driven run only from the deck, one go a claim, the bottle's toggles never back in time.
- `tuner`: who may tune a car, and a tune scored with the turbo wherever its figures put it.
- `screen`: what the screens' page is told of a run adds up to the run as the model has it, as it goes and once it is
  over, whenever the screen comes into view.
- `faces`: each stand wears its cell's face or the ready one, and never a live face before the screens' browser is
  shown on it, a new browser included.
- `live`: a run shown on its own screen keeps the server's id, and one whose showing fails lets go of its car.
- `prices`: the turbo and the ECU at their own prices, never free when `config.lua` lacks one.

After a change to the model's readings that is meant, `lua54 tests/run.lua --record model` records them again.

## License

whip_autos is licensed under the GNU LGPL 3.0; see `COPYING.LESSER`, and `COPYING` for the GPL 3.0 it builds on.
`NOTICE.md` says what the licence doesn't cover, including three.js (MIT) and the Inter and Rajdhani fonts (SIL Open
Font License 1.1); `whip_core`'s `NOTICE.md` is the full list.

The Chameleon paints' colour ramps aren't in whip_autos: they're the separate resource
[chameleon_paint](https://github.com/WHIPFX/chameleon_paint), WildBrick142's
[Chameleon Paint [Add-On] 2.0](https://www.gta5-mods.com/misc/chameleon-paint-add-on) under its author's terms. It must
never be sold or monetised, so a paid bundle must leave it out, and take the Chameleon paints out of `config.lua` too.
