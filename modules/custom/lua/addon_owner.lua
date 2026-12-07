-- REVAMPED_STUB v1 addon_owner: an empty placeholder (an add-on that runs squad mates replaces this file).
-- ADDON_OWNER is the answer to "does an add-on own this mate?" that the hooks in squad.lua ask. Here the answer is always no.
-- Nothing sets the ADDON_OWN_<slot> character variables, so every hook in squad.lua falls through to the dev team's code.
ADDON_OWNER = ADDON_OWNER or {}
ADDON_OWNER.stub = true
if ADDON_OWNER.owns == nil then
    -- GAMBITS_BRIDGE v1: Gambits answers for the mates it owns (GAMBITS_OWN.owns, looked up at call time; absent or failing = no)
    ADDON_OWNER.owns = function(player, trust)
        local gown = rawget(_G, 'GAMBITS_OWN')
        if type(gown) == 'table' and type(gown.owns) == 'function' then
            local ok, owned = pcall(gown.owns, player, trust)
            return ok and owned == true
        end
        return false
    end
end
return ADDON_OWNER
