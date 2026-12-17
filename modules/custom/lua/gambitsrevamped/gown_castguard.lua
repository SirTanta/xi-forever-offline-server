-----------------------------------
-- Mate layer: the guarded native calls. The row families never call the server's cast or ability functions themselves; they ask this module,
-- which vets the call first (the same vetting the older server layer applies, so a mate of this layer is as safe with it as without it):
--   * the actor is alive and is a trust, a mob or a pet; the target is a living member of the same zone (a raise needs a dead player);
--   * the spell or ability exists in the level tables (gown_spells.lua) and the mate has learned it (main job at its level, or the sub job; a
--     two hour ability only on the main job);
--   * a native call that raises is caught and reported, never thrown.
-- Each call answers true when it was issued, else false and a short reason ('not_learned', 'target_dead', ...).
--
--   G.unlocked(mate, kind, name)   kind = 'spell' | 'ability': has she learned it (and from which job)
--   G.cast(mate, name, target)     one spell, vetted
--   G.ability(mate, name, target)  one job ability, vetted
--   G.blocked                      how many calls the guard refused, by reason (G.why)
-----------------------------------
local function req(name)
    local ok, m = pcall(require, 'modules/custom/lua/' .. ((name:match('^gown_') or name:match('^party_requests') or name:match('^xk_ready')) and 'gambitsrevamped/' or '') .. name)
    if ok and type(m) == 'table' then return m end
    ok, m = pcall(require, name)
    if ok and type(m) == 'table' then return m end
    return nil
end
local Data = req('gown_spells') or { SPELL = {}, ABILITY = {} }
local SPELL, ABILITY = Data.SPELL, Data.ABILITY

local G = { VERSION = 1, blocked = 0, why = {} }

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local RAISE = { RAISE = true, RAISE_II = true, RAISE_III = true }
local ACTOR_KINDS = { trust = true, mob = true, pet = true }
local TARGET_KINDS = { pc = true, trust = true, mob = true, pet = true }

local function kind_of(e)
    if e == nil then return 'nil' end
    if type(e) ~= 'userdata' and type(e) ~= 'table' then return 'invalid' end
    local t = try(function() return e:getObjType() end)
    if type(t) ~= 'number' then return 'invalid' end
    local T = rawget(_G, 'xi') and xi.objType
    if type(T) ~= 'table' then return 'other' end
    if t == T.PC then return 'pc' end
    if t == T.TRUST then return 'trust' end
    if t == T.MOB then return 'mob' end
    if t == T.PET then return 'pet' end
    return 'other'
end

local function same(a, b)
    if a == b then return true end
    local ia, ib = try(function() return a:getID() end), try(function() return b:getID() end)
    return ia ~= nil and ia == ib
end

local function refuse(why)
    G.blocked = G.blocked + 1
    G.why[why] = (G.why[why] or 0) + 1
    return false, why
end

function G.unlocked(mate, kind, name)
    local main = try(function() return mate:getMainLvl() end) or 0
    local mainJob = try(function() return mate:getMainJob() end) or 0
    local sub = try(function() return mate:getSubLvl() end) or 0
    local subJob = try(function() return mate:getSubJob() end) or 0
    if kind == 'spell' then
        local s = SPELL[name]
        if s == nil then return false end
        if s.lv[mainJob] ~= nil and main >= s.lv[mainJob] then return true, 'main' end
        if subJob ~= 0 and s.lv[subJob] ~= nil and sub >= s.lv[subJob] then return true, 'sub' end
        return false
    elseif kind == 'ability' then
        local a = ABILITY[name]
        if a == nil then return false end
        if a[2] == mainJob and main >= a[3] then return true, 'main' end
        if subJob ~= 0 and a[2] == subJob and a[3] > 0 and sub >= a[3] then return true, 'sub' end -- level 0 = two hour: main job only
        return false
    end
    return false
end

local function vet_target(mate, target, allow_dead)
    local tk = kind_of(target)
    if not TARGET_KINDS[tk] then return false, 'target_' .. tk end
    if not same(target, mate) then
        local zm, zt = try(function() return mate:getZoneID() end), try(function() return target:getZoneID() end)
        if type(zm) ~= 'number' or zm ~= zt then return false, 'target_other_zone' end
    end
    local dead = try(function() return target:isDead() end)
    if dead == nil then dead = try(function() return target:isAlive() end) == false end
    if allow_dead then
        -- a KO'd squad mate stays as a body (the squad mate engine patch): she is a Raise target like a player or a bot
        local koMate = tk == 'trust' and (try(function() return target:getLocalVar('SQUAD_ID') end) or 0) ~= 0
        if tk ~= 'pc' and not koMate then return false, 'raise_target_not_pc' end
        if dead ~= true then return false, 'raise_target_alive' end
        if tk == 'pc' and try(function() return target:hasRaiseTractorMenu() end) == true then return false, 'raise_menu_open' end
    elseif dead == true then
        return false, 'target_dead'
    end
    return true
end

local function vet_actor(mate)
    if not ACTOR_KINDS[kind_of(mate)] then return false, 'actor_' .. kind_of(mate) end
    if try(function() return mate:isAlive() end) ~= true then return false, 'actor_dead' end
    return true
end

-- GUARDED NATIVE CALLS begin (the only direct mob:castSpell / mob:useJobAbility calls of the Squads layer)
function G.cast(mate, name, target)
    target = target or mate
    local ok, why = vet_actor(mate)
    if not ok then return refuse(why) end
    local data = SPELL[name]
    if data == nil then return refuse('spell_table_mismatch') end
    if not G.unlocked(mate, 'spell', name) then return refuse('not_learned') end
    ok, why = vet_target(mate, target, RAISE[name] == true)
    if not ok then return refuse(why) end
    local okc, err = pcall(function() mate:castSpell(data[1], target) end)
    if not okc then return false, 'error', err end
    return true
end

function G.ability(mate, name, target)
    target = target or mate
    local ok, why = vet_actor(mate)
    if not ok then return refuse(why) end
    local data = ABILITY[name]
    if data == nil then return refuse('ability_table_mismatch') end
    if not G.unlocked(mate, 'ability', name) then return refuse('not_learned') end
    ok, why = vet_target(mate, target, false)
    if not ok then return refuse(why) end
    local okc, err = pcall(function() mate:useJobAbility(data[1], target) end)
    if not okc then return false, 'error', err end
    return true
end
-- GUARDED NATIVE CALLS end

return G
