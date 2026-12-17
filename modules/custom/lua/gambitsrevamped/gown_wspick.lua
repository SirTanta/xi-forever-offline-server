-----------------------------------
-- Gambits Revamped: the weapon skill PICK LIST ("a selection of weapon skills they can use based on their job").
--
-- One module for every job. It answers three questions and holds no state of its own:
--   1. WHICH weapon skills can this mate use now?  W.usable(mob): the server's own list for a called mate (GetSquadWeaponSkillIds: it already
--      reflects her job, the weapon in her hand, her weapon skill and her level), else the list computed from the generated table
--      (gown_ws_data.lua) and her skill levels (the job's weapon types).
--   2. WHICH one does she use?  W.resolve(...): her saved pick, or AUTO = the best DAMAGE weapon skill she can use. Auto never picks the
--      utility ones (Energy Steal / Energy Drain drain MP, Shadowstitch binds, Flat Blade stuns ...: they did 0 damage on a Dummy, the player's log
--      2026-11-23 15:08:47) unless the MP line is on AND the foe has MP, and it never picks an area weapon skill while the no-area line is on.
--   3. WHAT is saved?  One char var on the player per mate AND per job: GOWN_WSP_<mate id>_<job id> = weapon skill id + 1, 0 or unset = Auto.
--      The Gambits window (the Weapon skill line) and the Squads mate card read and write this same var, so they always agree.
-- A saved pick that she cannot use now (weapon changed, skill too low, the job has no such skill) is KEPT, she uses Auto meanwhile and
-- `note` says why; it applies again by itself when she can use it.
-- Pure Lua, no gown_common dependency, so the Squads profile layer (sq_profile.lua) can load it on its own.
-----------------------------------
local W = { VERSION = 1 }

local okD, D = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_ws_data')
if not okD or type(D) ~= 'table' or type(D.skills) ~= 'table' then
    okD, D = pcall(require, 'gown_ws_data')
end
if not okD or type(D) ~= 'table' or type(D.skills) ~= 'table' then D = { skills = {} } end

-- weapon skills that are not damage lines: Auto skips them (a pick can still name one)
W.UTILITY = {
    energy_steal = 'mp', energy_drain = 'mp',                 -- drain MP (0 damage on a foe without MP)
    shadowstitch = 'bind', flat_blade = 'stun', brainshaker = 'stun', leg_sweep = 'stun', shoulder_tackle = 'stun',
    shield_break = 'debuff', armor_break = 'debuff', weapon_break = 'debuff', full_break = 'debuff',
    dulling_arrow = 'debuff', numbing_shot = 'debuff',
    starlight = 'heal', moonlight = 'heal', myrkr = 'heal', mystic_boon = 'heal', dagan = 'heal', spirit_taker = 'mp',   -- restore MP, little damage
}
-- the one rule for the damage rank: a quest / relic / empyrean weapon skill (level 0 in the table: it is only in her list when she really has
-- it) outranks every skill-level one; otherwise the higher skill level wins
local function rank(e) return e.level == 0 and 100000 or e.level end

local function pretty(key)
    local words = {}
    for w in tostring(key):gmatch('[^_]+') do words[#words + 1] = w:sub(1, 1):upper() .. w:sub(2) end
    return (table.concat(words, ' '):gsub(' S ', "'s "):gsub(' S$', "'s"))
end

local function keyOf(x) return (tostring(x):upper():gsub('[^%w]', '')) end

-- one weapon skill id -> { id, key, name, skill, level, aoe, util } (nil when the table does not know the id)
function W.entry(id, nameFromHost)
    id = tonumber(id)
    if id == nil then return nil end
    local d = D.skills[id]
    if d == nil then
        if nameFromHost == nil then return nil end
        return { id = id, key = tostring(nameFromHost), name = pretty(nameFromHost), skill = '?', level = 0, aoe = false, util = nil }
    end

    return { id = id, key = d.name, name = pretty(d.name), skill = d.skill, level = d.level or 0, aoe = d.aoe == true, util = W.UTILITY[d.name] }
end

-- best first: the damage rank, ties by id (higher first)
local function better(a, b)
    local ra, rb = rank(a), rank(b)
    if ra ~= rb then return ra > rb end
    return a.id > b.id
end

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

-- the skill levels of a mate for the computed list: { dagger = 150, ... } by the table's skill names
local SKILL_KEYS = { 'hand_to_hand', 'dagger', 'sword', 'great_sword', 'axe', 'great_axe', 'scythe', 'polearm', 'katana', 'great_katana', 'club',
                     'staff', 'archery', 'marksmanship' }
function W.skillLevels(mob)
    local out = {}
    local xi_ = rawget(_G, 'xi')
    for _, k in ipairs(SKILL_KEYS) do
        local id = xi_ and xi_.skill and xi_.skill[k:upper()] or nil
        local lv = id ~= nil and try(function() return mob:getSkillLevel(id) end) or nil
        if type(lv) == 'number' and lv > 0 then out[k] = lv end
    end

    return out
end

-- the entries of a plain skill table: every weapon skill of a weapon type she has skill in, whose level her skill reaches (level 0 = quest,
-- relic ... not computable: left out here, the server's own list carries them)
function W.computed(levels)
    local out = {}
    for id, d in pairs(D.skills) do
        local have = levels[d.skill]
        if have ~= nil and d.level ~= nil and d.level > 0 and have >= d.level then out[#out + 1] = W.entry(id) end
    end

    table.sort(out, better)
    return out
end

-- the server's list for a called mate: nil when there is none (not called, an older server)
function W.hostList(mob)
    local f = rawget(_G, 'GetSquadWeaponSkillIds')
    if type(f) ~= 'function' then return nil end
    local ok, list = pcall(f, mob)
    if not ok or type(list) ~= 'table' then return nil end
    local out, seen = {}, {}
    for _, e in pairs(list) do
        local id = type(e) == 'table' and (try(function() return e.id end)) or e
        local nm = type(e) == 'table' and (try(function() return e.name end)) or nil
        local ent = W.entry(id, nm)
        if ent ~= nil and not seen[ent.id] then seen[ent.id] = true out[#out + 1] = ent end
    end

    table.sort(out, better)
    return out
end

-- what she can use now: the server's list, else computed from her skills. Returns entries (best first), source ('server' | 'skills')
function W.usable(mob)
    local list = W.hostList(mob)
    if list ~= nil then return list, 'server' end
    return W.computed(W.skillLevels(mob)), 'skills'
end

-- the best damage weapon skill of a list. opt: noAoe (the no-area line is on), mp (the MP line is on), foeMp (the foe has MP)
function W.best(list, opt)
    opt = opt or {}
    local pick
    for _, e in ipairs(list) do
        local skip = false
        if e.util == 'mp' then skip = not (opt.mp and opt.foeMp) elseif e.util ~= nil then skip = true end
        if opt.noAoe and e.aoe then skip = true end
        -- (live 12/09: Auto gave the Thief Cyclone) an area weapon skill hits whatever stands near: Auto takes one only when she has no single-target one
        if not skip and (pick == nil or (pick.aoe and not e.aoe) or (pick.aoe == e.aoe and better(e, pick))) then pick = e end
    end

    return pick
end

-- ---------------------------------------------------------------- the saved pick
function W.varName(mateId, jobId) return string.format('GOWN_WSP_%d_%d', tonumber(mateId) or 0, tonumber(jobId) or 0) end

-- 0 = Auto (nothing saved), else the weapon skill id
function W.getPick(player, mateId, jobId)
    if player == nil or mateId == nil or mateId == 0 then return 0 end
    local v = try(function() return player:getCharVar(W.varName(mateId, jobId)) end)
    v = tonumber(v) or 0
    if v <= 0 then return 0 end
    return v - 1
end

function W.setPick(player, mateId, jobId, id)
    if player == nil or mateId == nil or mateId == 0 then return false end
    id = tonumber(id) or 0
    local ok = pcall(function() player:setCharVar(W.varName(mateId, jobId), id > 0 and (id + 1) or 0) end)
    return ok
end

-- a pick given as an id or a name (any case, spaces or underscores) -> id, or nil
function W.parse(text, list)
    if text == nil then return nil end
    local n = tonumber(text)
    if n ~= nil then return n end
    local want = keyOf(text)
    for _, e in ipairs(list or {}) do
        if keyOf(e.key) == want or keyOf(e.name) == want then return e.id end
    end

    for id, d in pairs(D.skills) do
        if keyOf(d.name) == want then return id end
    end

    return nil
end

-- ---------------------------------------------------------------- the decision
-- resolve(player, mob, mateId, jobId, opt) -> {
--     id, name      the weapon skill she uses now (nil when she has none)
--     pick          the saved pick id (0 = Auto)
--     auto          true when Auto decided (no pick, or the pick cannot be used now)
--     note          nil | 'unusable' (the pick is not in her list now) | 'area' (the pick is an area skill and the no-area line is on) | 'none' (no weapon skill)
--     list, source  what she can use now
-- }
-- opt: noAoe, mp, foeMp (see W.best), list (a list already read, else W.usable(mob))
function W.resolve(player, mob, mateId, jobId, opt)
    opt = opt or {}
    local list, source = opt.list, opt.source
    if list == nil then list, source = W.usable(mob) end
    local out = { pick = W.getPick(player, mateId, jobId), list = list, source = source, auto = true }
    if out.pick > 0 then
        local found
        for _, e in ipairs(list) do if e.id == out.pick then found = e break end end
        if found == nil then
            out.note = 'unusable'
        elseif opt.noAoe and found.aoe then
            out.note = 'area'
        else
            out.id, out.name, out.auto = found.id, found.name, false
            return out
        end
    end

    local b = W.best(list, opt)
    if b ~= nil then out.id, out.name = b.id, b.name elseif out.note == nil then out.note = 'none' end
    return out
end

-- the id:Name list of a machine line (spaces as underscores)
function W.listText(list)
    local out = {}
    for _, e in ipairs(list or {}) do out[#out + 1] = string.format('%d:%s', e.id, (e.name:gsub(' ', '_'))) end
    if #out == 0 then return '-' end
    return table.concat(out, ',')
end

-- ---------------------------------------------------------------- the machine line (Gambits: [gown-ws], Squads: the panel line wsp|)
local JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
function W.jobName(jobId) return JOBS[tonumber(jobId) or 0] or '-' end

-- the state of one mate as ordered pairs: job, pick (0 = Auto), use (the id she uses now), usename, auto (1 = Auto decided), note, source, list.
-- mob = her entity when she is called (the list is the server's), nil when she is not (no list yet: the pick is still shown and can be changed)
function W.statePairs(player, mob, mateId, jobId, opt)
    opt = opt or {}
    local r
    if mob ~= nil then
        r = W.resolve(player, mob, mateId, jobId, opt)
    else
        r = { pick = W.getPick(player, mateId, jobId), list = {}, auto = true, note = nil, source = '-' }
    end

    return {
        { 'job', W.jobName(jobId) }, { 'pick', r.pick }, { 'use', r.id or 0 }, { 'usename', r.name and (r.name:gsub(' ', '_')) or '-' },
        { 'auto', r.auto and 1 or 0 }, { 'note', r.note or 'none' }, { 'source', r.source or '-' }, { 'list', W.listText(r.list) },
    }, r
end

-- one command: what = 'auto' | 'set' (value = id or name) | nil (read only). Returns ok, why
function W.command(player, mob, mateId, jobId, what, value)
    if what == nil or what == 'status' or what == 'list' then return true end
    if what == 'auto' then return W.setPick(player, mateId, jobId, 0) end
    if what == 'set' then
        local list = mob ~= nil and select(1, W.usable(mob)) or {}
        local id = W.parse(value, list)
        if id == nil or D.skills[id] == nil then return false, 'unknown_weapon_skill' end
        return W.setPick(player, mateId, jobId, id)
    end

    return false, 'usage'
end

return W
