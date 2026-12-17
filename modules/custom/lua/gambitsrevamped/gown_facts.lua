-----------------------------------
-- Gambits Revamped: SHARED FACTS (release 1 step 4). One read-only boundary that reports what is TRUE about the player and each
-- mate: identity, effective sub job, current stats and main gear (equipped versus verified owned). No action decision crosses this
-- module: it never casts, moves, equips or writes a variable; rows and the UI read it.
--
-- Sub job (MASTER_REQUIREMENTS #15, "gated on subjob quest"):
--   the server marks the support job quest with bit 0 of the character's unlocked jobs (player:unlockJob(0) on quest completion,
--   read with player:hasJob(0)). There is no key item check: the job bit is what the server itself uses.
--   sub_set      the sub job the entity carries now (getSubJob). For a mate this is what Squads applied at the call. Squads applies it
--                by its OWN rule (its levelsFor: the owner has the quest, OR the owner is main 18+, OR any of the mate's jobs is 18+),
--                so a mate can carry a sub before the player has done the quest.
--   sub_record   the sub job saved in the Squads record (what the player chose with !squad), through the host adapter; '-' unknown
--   sub_unlocked 1 only when the quest bit reads true (for a mate: her OWNER's bit). Unreadable = 0 (missing/stale = sub rows off).
--   sub / sub_level  the EFFECTIVE sub job: sub_set when sub_unlocked and the effective sub level is above 0, else none. Mates use the
--                engine's effective level (min(sub level, floor(main / 2)), from main 18: H.subLvl); the player uses the server's level.
-- Gear:
--   equipped     player: getEquipID(0..15) (PC only in the engine). Mate: the Squads record's gear for her main job (what Squads put
--                on her at the call), through the host adapter.
--   owned        an equipped item is VERIFIED owned when it is found in the player's inventory or wardrobes (hasItem with a container)
--                or, for a mate, in the Squads collection (the gear the player gave the squad). Anything else counts as unverified.
-- Interface (all read-only, never throws):
--   F.subUnlocked(owner) -> true|false        F.effectiveSub(entity, master) -> subJobId, subLevel (0, 0 = none)
--   F.identity(e) F.stats(e) F.sub(e, master) F.gear(e, player, key) F.of(player, key|0) -> facts table
--   F.pairs(player, key|0) -> machine pairs for [gown-facts]
-----------------------------------
local F = {}

local okHost, host = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_host')
if not okHost or type(host) ~= 'table' then host = nil end
F.host = host

local function try(f)
    local ok, v = pcall(f)
    if ok then return v end
    return nil
end

F.SUPPORT_JOB = 0                 -- the job bit the server sets when the support job quest is done
F.SUB_FROM = 18                   -- the engine's own floor for a mate's sub level (H.subLvl)
F.SLOTS = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1',
    'ring2', 'back' }
-- the containers a player's gear can be "owned" in: inventory and the eight wardrobes (xi.inv ids)
F.CONTAINERS = { 0, 8, 10, 11, 12, 13, 14, 15, 16 }
F.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP',
    'DNC', 'SCH', 'GEO', 'RUN' }

function F.jobName(id)
    id = tonumber(id)
    if id == nil or id == 0 then return '-' end
    return F.JOBS[id] or ('job' .. id)
end

-- the support job quest, read once a second per owner (rowActive asks for every sub row of every tick)
-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local QUEST = keep('facts.QUEST')
function F.subUnlocked(owner)
    if owner == nil then return false end
    local id = try(function() return owner:getID() end) or 0
    local c = QUEST[id]
    local now = os.time()
    if c ~= nil and c.t == now then return c.v end
    local v = try(function() return owner:hasJob(F.SUPPORT_JOB) end) == true
    QUEST[id] = { t = now, v = v }
    return v
end

local function isPlayer(e)
    local pc = xi ~= nil and xi.objType ~= nil and xi.objType.PC or 1
    return try(function() return e:getObjType() == pc end) == true
end

local function mainLvl(e) return tonumber(try(function() return e:getMainLvl() end)) or 1 end

-- the sub level that counts: the player's comes from the server; a mate's is min(sub level, floor(main / 2)) from main 18 (H.subLvl)
local function subLevelOf(e, pc)
    local s = tonumber(try(function() return e:getSubLvl() end)) or 0
    if pc then return s end
    local main = mainLvl(e)
    if main < F.SUB_FROM then return 0 end
    return math.min(s, math.floor(main / 2))
end

-- the owner whose quest bit gates this entity: the player herself, or a mate's master
local function ownerOf(e, master)
    if isPlayer(e) then return e end
    return master or try(function() return e:getMaster() end)
end

function F.sub(e, master)
    local pc = isPlayer(e)
    local set = tonumber(try(function() return e:getSubJob() end)) or 0
    local unlocked = F.subUnlocked(ownerOf(e, master))
    local lvl = set ~= 0 and subLevelOf(e, pc) or 0
    local eff = (unlocked and set ~= 0 and lvl > 0) and set or 0
    return { set = set, setLevel = tonumber(try(function() return e:getSubLvl() end)) or 0, unlocked = unlocked, id = eff,
        level = eff ~= 0 and lvl or 0 }
end

-- the effective sub job id and level (0, 0 = none: no quest, no sub, or a sub level of 0)
function F.effectiveSub(e, master)
    if e == nil then return 0, 0 end
    local s = F.sub(e, master)
    return s.id, s.level
end

function F.identity(e)
    return {
        name = try(function() return e:getPacketName() end) or try(function() return e:getName() end) or '-',
        id = try(function() return e:getID() end) or 0,
        job = F.jobName(try(function() return e:getMainJob() end)),
        jobId = tonumber(try(function() return e:getMainJob() end)) or 0,
        level = mainLvl(e),
    }
end

local STAT_KEYS = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' }
function F.stats(e)
    local s = {
        hp = try(function() return e:getHP() end), mhp = try(function() return e:getMaxHP() end),
        mp = try(function() return e:getMP() end), mmp = try(function() return e:getMaxMP() end),
        tp = try(function() return e:getTP() end),
    }
    for _, k in ipairs(STAT_KEYS) do
        local m = xi ~= nil and xi.mod ~= nil and xi.mod[k] or nil
        s[k:lower()] = m ~= nil and try(function() return e:getStat(m) end) or nil
    end
    return s
end

local function ownedByPlayer(player, itemId)
    if player == nil then return false end
    for _, c in ipairs(F.CONTAINERS) do
        if try(function() return player:hasItem(itemId, c) end) == true then return true end
    end
    return false
end

-- gear: { equipped = { [slot] = itemId }, owned = { [slot] = true }, nEquipped, nOwned, source = 'player'|'squads'|'-' }
function F.gear(e, player, key)
    local out = { equipped = {}, owned = {}, nEquipped = 0, nOwned = 0, source = '-' }
    local worn
    if isPlayer(e) then
        out.source, worn = 'player', {}
        for slot = 0, 15 do
            local id = tonumber(try(function() return e:getEquipID(slot) end)) or 0
            if id ~= 0 then worn[slot] = id end
        end
    elseif host ~= nil and type(host.mateGear) == 'function' and key ~= nil then
        worn = try(function() return host.mateGear(player, key) end)
        if worn ~= nil then out.source = 'squads' end
    end
    if worn == nil then return out end
    local coll = (out.source == 'squads' and host ~= nil and type(host.squadCollection) == 'function')
        and try(function() return host.squadCollection(player) end) or nil
    for slot = 0, 15 do
        local id = tonumber(worn[slot])
        if id ~= nil and id ~= 0 then
            out.equipped[slot] = id
            out.nEquipped = out.nEquipped + 1
            if (coll ~= nil and coll[id]) or ownedByPlayer(player, id) then
                out.owned[slot] = true
                out.nOwned = out.nOwned + 1
            end
        end
    end
    return out
end

-- every fact of one member. key 0 = the player; else a mate key (database id) mapped through the host
function F.of(player, key)
    local e
    if key == 0 then e = player
    elseif host ~= nil then e = try(function() return host.mateOf(player, key) end) end
    if e == nil then return nil end
    local f = { key = key, entity = e, identity = F.identity(e), stats = F.stats(e), sub = F.sub(e, key == 0 and nil or player),
        gear = F.gear(e, player, key) }
    if key ~= 0 and host ~= nil and type(host.mateSubRecord) == 'function' then
        f.subRecord = try(function() return host.mateSubRecord(player, key) end)
    end
    return f
end

local function gearList(g, onlyUnowned)
    local parts = {}
    for slot = 0, 15 do
        local id = g.equipped[slot]
        if id ~= nil and (not onlyUnowned or not g.owned[slot]) then parts[#parts + 1] = F.SLOTS[slot] .. ':' .. id end
    end
    return #parts > 0 and table.concat(parts, ',') or '-'
end

-- the [gown-facts] key list (UI_ENGINE_CONTRACT.md). nil when the member is not out.
function F.pairs(player, key)
    local f = F.of(player, key)
    if f == nil then return nil, nil end
    local st, sb, g = f.stats, f.sub, f.gear
    local p = { { 'slot', key }, { 'name', f.identity.name }, { 'eid', f.identity.id }, { 'job', f.identity.job },
        { 'level', f.identity.level }, { 'sub', F.jobName(sb.id) }, { 'sub_level', sb.level }, { 'sub_set', F.jobName(sb.set) },
        { 'sub_set_level', sb.setLevel }, { 'sub_unlocked', sb.unlocked and 1 or 0 },
        { 'sub_record', key == 0 and '-' or (f.subRecord ~= nil and F.jobName(f.subRecord) or '-') } }
    for _, k in ipairs({ 'hp', 'mhp', 'mp', 'mmp', 'tp', 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr' }) do
        p[#p + 1] = { k, st[k] ~= nil and st[k] or '-' }
    end
    p[#p + 1] = { 'gear_source', g.source }
    p[#p + 1] = { 'gear_equipped', g.nEquipped }
    p[#p + 1] = { 'gear_owned', g.nOwned }
    p[#p + 1] = { 'eq', gearList(g, false) }
    p[#p + 1] = { 'unowned', gearList(g, true) }
    return p, f
end

return F
