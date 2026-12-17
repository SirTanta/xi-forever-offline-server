-----------------------------------
-- Mate layer: who drives a mate (one owner per mate, never two drivers).
--
-- Three states:   base      the Squads of the dev team run the mate (the default; nothing of ours acts)
--                 profile   the profile of the Squads window drives the mate (its plan runs on top of the dev behavior)
--                 advanced  the advanced add-on runs the mate (Squads never acts on it)
--
-- Stored per mate on the player as char vars, keyed by the squad id of the mate (the SQUAD_ID the seam hooks read). SQUAD_OWNER_<id>: 0 base, 1 profile, 2 advanced (the neutral name, seam version 2).
-- ADDON_OWN_<id> is the flag of the advanced add-on (1 run, 2 hold, 0 Squads): any value above 0 means advanced. Its old name
-- GAMBITS_OWN_<id> is still READ for a while (the add-on moves a value found there to the new name). Nothing here ever writes either.
--
-- drives(owner): exactly one of  base | profile | advanced  is true. The plan runner acts only when drives('profile').
-----------------------------------
local O = { VERSION = 1, BASE = 0, PROFILE = 1, ADVANCED = 2 }
O.NAMES = { [0] = 'base', [1] = 'profile', [2] = 'advanced' }
O.CODE = { base = 0, profile = 1, advanced = 2 }

local function var(player, name)
    local ok, v = pcall(player.getCharVar, player, name)
    return ok and tonumber(v) or 0
end

-- the owner code of a slot: 0, 1 or 2
function O.get(player, slot)
    if var(player, 'ADDON_OWN_' .. slot) > 0 or var(player, 'GAMBITS_OWN_' .. slot) > 0 then return O.ADVANCED end
    local own = var(player, 'SQUAD_OWNER_' .. slot)
    if own == O.PROFILE or own == O.ADVANCED then return own end
    return O.BASE
end

function O.name(player, slot) return O.NAMES[O.get(player, slot)] end

-- sets the neutral flag. Returns true, or false and why.
function O.set(player, slot, owner)
    local code = O.CODE[owner] or tonumber(owner)
    if code == nil or O.NAMES[code] == nil then return false, 'unknown owner' end
    if code == O.PROFILE and (var(player, 'ADDON_OWN_' .. slot) > 0 or var(player, 'GAMBITS_OWN_' .. slot) > 0) then return false, 'the advanced add-on runs this mate' end
    player:setCharVar('SQUAD_OWNER_' .. slot, code)
    return true
end

-- which of the three drives this slot now (a table with exactly one true), for the exclusivity tests
function O.drives(player, slot)
    local code = O.get(player, slot)
    return { base = code == O.BASE, profile = code == O.PROFILE, advanced = code == O.ADVANCED }
end

-- the plan of a profile runs only when this is true
function O.profile_runs(player, slot) return O.get(player, slot) == O.PROFILE end

-- hook the advanced owner sets when it loads: O.advanced_running(mob, master) is true while that owner still runs the mate (not stopped or held). Unset means false.
O.advanced_running = nil

return O
