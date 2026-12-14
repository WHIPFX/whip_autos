-- ============================================
-- whip_autos — the way in
-- ============================================
-- The floor marker, the radial entry that opens the shop, and the fallback Backspace exit.

-- ============================================
-- The shop floor
-- ============================================

--- Why whip_core last refused the mark, said once until the mark is shown or the reason changes.
local floorRefused = nil

--- The lift marked on the ground (Config.Shop.marker): whip_core's bay with a wrench, lit once a car is on it. Being on
--- the floor is Session.canEnter's to say. whip_core refuses a mark it cannot draw (a radius outside 0.5 to 10 m):
--- the shop still opens, unmarked, and the console says why.
local function markFloor()
    local shop = Config.Shop
    if shop.marker == false then
        Whip.core:HideGroundBay('floor')
        floorRefused = nil
        return
    end
    -- its heading is the entry's w
    local shown, why = Whip.core:ShowGroundBay('floor', { coords = shop.coords, icon = 'wrench', radius = shop.radius })
    if shown then
        floorRefused = nil
    elseif why ~= floorRefused then
        floorRefused = why
        print(('[whip_autos] the shop floor is not marked (Config.Shop): %s'):format(tostring(why)))
    end
end

Whip.register(markFloor)
Whip.onConfigChanged('Shop', markFloor)

-- ============================================
-- Radial entry
-- ============================================

--- Registers the radial entry with whip_core, once it is ready (Whip.register).
local function RegisterWithWhip()
    local added, why = exports.whip_core:AddAction({
        id    = 'enter',   -- an id makes re-registering a replace
        at    = { radial = true },
        label = 'Enter ' .. Config.Shop.label,
        icon  = 'turbo',
        description = 'Tune, paint and fit parts to this car',
        group = 'whip_autos',

        -- Runs every time the wheel opens, so it must not block: Session.canEnter is natives only. A car a
        -- Director goal has let them into opens anywhere (client/director.lua).
        canInteract = function()
            local ok = Session.canEnter(Goals.here())
            return ok
        end,

        -- Runs in its own thread, so Session.open may wait for the server.
        onSelect = function(ctx)
            local ok, reason = Session.open({ director = Goals.here() })
            if not ok and reason then ctx.refuse(reason) end
        end,
    })
    if not added then print('[whip_autos] could not add the wheel entry: ' .. tostring(why)) end
end

Whip.register(RegisterWithWhip)

-- The entry says the shop's name: renamed in /whip, it is added again (same id, so it replaces).
Whip.onConfigChanged('Shop.label', function()
    if Whip.isReady() then RegisterWithWhip() end
end)

-- ============================================
-- Leaving
-- ============================================

--- Fallback exit for when the page failed to load. Normally the page owns Backspace (and asks about an
--- unpaid basket), so this stands down once UI.pageDrew() is true. A key binding, not a polled control:
--- control 177 is also right mouse, which orbits the camera.
RegisterCommand('+whiplash_leave', function()
    if not Session.isActive() then return end
    if UI.pageDrew() then return end
    Session.close(false)
end, false)

--- The release half of the binding. FiveM calls `-name` on key up; without it the press falls through to
--- chat as the text "-whiplash_leave". Register both halves of every `+` binding.
RegisterCommand('-whiplash_leave', function() end, false)

RegisterKeyMapping('+whiplash_leave', 'Whiplash Autos: Leave (fallback)', 'keyboard', 'BACK')
