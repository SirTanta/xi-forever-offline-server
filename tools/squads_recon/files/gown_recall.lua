-----------------------------------
-- Gambits recall: calls the squad mates that are out again, WITHOUT any code inside squad.lua.
-- Uses only the public surface Squads registers itself: the !squad command table (xi.commands.squad, filled by the server's
-- module loader) and its 'reapply' action (the Squad menu's "Apply now": clearTrusts, then every mate that was out is called
-- again, one at a time). Present in Squads 0.1.54 and 0.1.58. Nothing here depends on a local of squad.lua.
-- Fail-safe: if the command is missing or errors, nothing happens and the caller gets nil, reason.
-----------------------------------
local R = {}

-- How many squad mates (trusts with SQUAD_ID > 0 that belong to this player) are out right now.
function R.out(player)
    local seen, n = {}, 0
    local ok, party = pcall(function() return player:getPartyWithTrusts() end)
    if not ok or type(party) ~= 'table' then
        return 0
    end

    for _, m in pairs(party) do
        if m:getObjType() == xi.objType.TRUST then
            local id = m:getLocalVar('SQUAD_ID')
            local mine = id > 0 and (xi.squad == nil or type(xi.squad.mine) ~= 'function' or xi.squad.mine(player, m))
            if mine and not seen[id] then
                seen[id] = true
                n = n + 1
            end
        end
    end

    return n
end

-- Call the mates that are out again. Returns count (0 = none were out, nothing done) or nil, reason.
function R.all(player)
    local cmd = xi ~= nil and xi.commands ~= nil and xi.commands.squad or nil
    if type(cmd) ~= 'table' or type(cmd.onTrigger) ~= 'function' then
        return nil, 'no_squad_command'
    end

    local n = R.out(player)
    if n == 0 then
        return 0
    end

    local ok, err = pcall(cmd.onTrigger, player, 'reapply')
    if not ok then
        return nil, 'reapply_failed: ' .. tostring(err)
    end

    return n
end

return R
