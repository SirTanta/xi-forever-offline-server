-- Durable, per-character/per-mate guard for the Squads Actions OFF command.
--
-- The actual action-switch value stays in SQUAD_SW_<id>.  This separate mark
-- prevents unrelated Gambits load/mode/restore paths from replaying an older
-- snapshot after the player explicitly chose Actions OFF.  It is deliberately
-- a tiny charvar adapter so the server owns the persistence policy.
local M = { VERSION = 1, PREFIX = 'GOWN_SQOFF_' }

local function key(id)
    if type(id) ~= 'number' and type(id) ~= 'string' then return nil end
    local text = tostring(id)
    if text == '' then return nil end
    return M.PREFIX .. text
end

local function read(player, name)
    if player == nil or name == nil then return nil end
    local ok, value = pcall(function() return player:getCharVar(name) end)
    if not ok or type(value) ~= 'number' then return nil end
    return value
end

-- nil is intentionally distinct from false: an unreadable charvar never
-- authorizes an automatic restore.
function M.is_off(player, id)
    local value = read(player, key(id))
    if value == nil then return nil end
    return value ~= 0
end

function M.blocks_restore(player, id)
    -- An unreadable latch is deliberately fail-closed for automatic paths.
    -- Explicit `squads on` remains the sole operation that may clear it.
    return M.is_off(player, id) ~= false
end

-- Returns true only after the desired persistent value can be read back.
function M.set_off(player, id, off)
    local name = key(id)
    local before = read(player, name)
    if before == nil then return false, 'unreadable' end
    local want = off == true and 1 or 0
    if before == want then return true, 'already' end
    local ok = pcall(function() player:setCharVar(name, want) end)
    if not ok then return false, 'write_failed' end
    if read(player, name) ~= want then return false, 'unconfirmed' end
    return true, off == true and 'off_latched' or 'off_cleared'
end

return M
