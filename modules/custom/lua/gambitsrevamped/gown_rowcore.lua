-----------------------------------
-- Mate layer: back end 2 of the plan, the neutral row interpreter.
--
-- Rows are DATA: { id, family, params, origin }. A family is one small module that knows how to turn a row into one action for one mate
-- at one moment. A family is registered by name; a row whose family is not registered is skipped and counted (never an error), so a
-- family can be added as one data file plus one register call, hot reloaded, no restart.
--
-- tick(host, mate, rows, now) -> the action taken, or nil. At most ONE action per mate per tick, in row order (the first row that can
-- act, acts: the same priority rule as the lists it replaces). The interpreter never moves, faces, targets or engages the human player.
-- It does nothing unless the owner is `profile` and the behavior is `revamped`: with Original behavior or any other owner it returns nil
-- before reading a row.
--
-- host = { owner = function(mate) -> 'base' | 'profile' | 'advanced', behavior = function() -> 'revamped' | 'original',
--          act = function(mate, action) -> bool, log = function(text) }
-----------------------------------
local R = { VERSION = 1, families = {}, skipped = {}, logged = {} }

-- family(host, mate, params, now) -> action table | nil
function R.register(name, fn)
    if type(name) ~= 'string' or type(fn) ~= 'function' then return false end
    R.families[name] = fn
    return true
end

function R.unregister(name) R.families[name] = nil end
function R.has(name) return R.families[name] ~= nil end
function R.names()
    local out = {}
    for n in pairs(R.families) do out[#out + 1] = n end
    table.sort(out)
    return out
end

-- only_family (optional): the one family a mate that is NOT profile run may still run (owner `base`); every other row is skipped and the owner `advanced` stays out.
-- The host is not touched: the caller names the family, the interpreter decides.
function R.tick(host, mate, rows, now, only_family)
    if host.behavior and host.behavior() ~= 'revamped' then return nil end
    local owner = host.owner and host.owner(mate) or nil
    if owner ~= nil and owner ~= 'profile' and not (only_family ~= nil and owner == 'base') then return nil end
    local list = rows or {}
    if only_family ~= nil and owner ~= 'profile' then
        list = {}
        for _, row in ipairs(rows or {}) do
            if row.family == only_family then list[#list + 1] = row end
        end
    end
    for _, row in ipairs(list) do
        local fn = R.families[row.family]
        if not fn then
            R.skipped[row.family] = (R.skipped[row.family] or 0) + 1
            if host.log and not R.logged[row.id] then
                R.logged[row.id] = true
                host.log('row ' .. tostring(row.id) .. ': family ' .. tostring(row.family) .. ' is not built, skipped')
            end
        else
            local ok, action = pcall(fn, host, mate, row.params or {}, now)
            if ok and type(action) == 'table' then
                if host.act and host.act(mate, action) then return action end
            elseif not ok and host.log and not R.logged[row.id .. '!'] then
                R.logged[row.id .. '!'] = true
                host.log('row ' .. tostring(row.id) .. ' failed: ' .. tostring(action))
            end
        end
    end
    return nil
end

function R.reset()
    R.families, R.skipped, R.logged = {}, {}, {}
end

return R
