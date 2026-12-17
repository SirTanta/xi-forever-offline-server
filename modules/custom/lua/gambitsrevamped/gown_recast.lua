-----------------------------------
-- Gambits Revamped (U2) recast ledger. Pure Lua: the engine's own recast containers are never queried for readiness.
-- R.start(mobId, kind, id, seconds) right after a successful use; R.ready / R.left are table look-ups against os.time().
-- kind: 'ability' (abilityId), 'spell' (spellId), 'ws' (mob skill id). Seconds from gown_recast_data.lua (sql/abilities.sql recastTime,
-- sql/spell_list.sql recastTime) unless given. Scale (percent, gear/trait reductions) and a safety margin (default 1 s) apply.
-- One backstop: a spell or weapon skill that was accepted but shows no evidence on a following tick (no casting state, no MP or TP
-- spent) is marked not-ready for 3 s instead of its full recast.
-- Required by gown_common: require('modules/custom/lua/gambitsrevamped/gown_recast').
-----------------------------------
local R = {}

-- The generated data file (about 60 KB) and the name -> id indexes are built on first use (the first recast look-up, or the first read of
-- R.DATA, R.abilityId or R.spellId), not when the module loads. A server start never pays for them.
local DATA
local function data()
    if DATA == nil then
        local okD, D = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_recast_data')
        if not okD or type(D) ~= 'table' then
            print('[gown] error: gown_recast_data did not load: ' .. tostring(D))
            D = { ability = {}, spell = {} }
        end
        DATA = D
        local abilityId, spellId = {}, {}
        for id, a in pairs(D.ability or {}) do abilityId[a[1]] = id end
        for id, s in pairs(D.spell or {}) do spellId[s[1]] = id end
        rawset(R, 'DATA', D)
        rawset(R, 'abilityId', abilityId)       -- names -> ids (for commands and the UI)
        rawset(R, 'spellId', spellId)
    end
    return DATA
end
setmetatable(R, { __index = function(t, k)
    if k == 'DATA' or k == 'abilityId' or k == 'spellId' then
        data()
        return rawget(t, k)
    end
    return nil
end })

R.margin = 1        -- seconds added to every recast
R.scale = 100       -- percent of the table recast (e.g. 80 with recast-down gear/traits)
R.FAIL_HOLD = 3     -- not-ready time when a use left no evidence

-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local L = keep('recast.L')        -- L[mobId][kind][id] = time it is ready again
local P = keep('recast.P')        -- P[mobId] = { kind, id, at, mp, tp } pending evidence check
R.ledger = L

function R.base(kind, id)
    if kind == 'ability' then local a = data().ability[id] return a and a[4] or 0 end
    if kind == 'spell' then local s = data().spell[id] return s and s[2] or 0 end
    return 0
end

function R.name(kind, id)
    if kind == 'ability' then local a = data().ability[id] return a and a[1] or tostring(id) end
    if kind == 'spell' then local s = data().spell[id] return s and s[1] or tostring(id) end
    return tostring(id)
end

-- (QA 0.1.0) shared recast groups. The server keeps an ability's recast under its recastId (abilities.recastId), and several abilities share one:
-- every Phantom Roll (193), the runes (10), Steps (220), Sambas (216), Jigs (218), the Flourishes (221, 222). Using one puts the whole group on
-- that recast; the ledger keyed by ability id alone let a Corsair with five roll rows ON roll five rolls in ten seconds. S[mobId][id] = { at, from }:
-- a group mate's ready time, kept apart from L so R.list still names only what was used. The ability table (name -> { id, job, level, recast s,
-- range, recastId }) is gown_common's ABILITY, handed in by R.setAbilityTable. recastId 0 (the two-hour abilities) is not a group, and an ability
-- with no recast of its own in the table (charges, pet commands) is never locked by its group.
local S = keep('recast.S')        -- S[mobId][abilityId] = { at = ready time, from = the ability whose use locked it }
local ABIL = nil
function R.setAbilityTable(t) ABIL = t end

-- the ability ids that share `id`'s recast (without `id` itself)
function R.groupOf(id)
    local out = {}
    if type(ABIL) ~= 'table' then return out end
    local gid
    for _, a in pairs(ABIL) do
        if type(a) == 'table' and a[1] == id then gid = a[6] break end
    end
    if type(gid) ~= 'number' or gid <= 0 then return out end
    for _, a in pairs(ABIL) do
        if type(a) == 'table' and a[6] == gid and type(a[1]) == 'number' and a[1] ~= id then out[#out + 1] = a[1] end
    end
    return out
end

local function share(mobId, id, readyAt)
    for _, other in ipairs(R.groupOf(id)) do
        if R.base('ability', other) > 0 then
            S[mobId] = S[mobId] or {}
            local cur = S[mobId][other]
            if cur == nil or cur.at < readyAt then S[mobId][other] = { at = readyAt, from = id } end
        end
    end
end

-- the use of `id` did not take (refused, incapacitated): the group mates it locked are free again
function R.unshare(mobId, id)
    local m = S[mobId]
    if m == nil then return end
    for other, v in pairs(m) do
        if v.from == id then m[other] = nil end
    end
end

-- start a recast: seconds = override or table value; scaled, plus the margin. 0 s (and no override) = nothing to wait for.
function R.start(mobId, kind, id, seconds, evidence)
    local base = seconds or R.base(kind, id)
    local t = os.time()
    L[mobId] = L[mobId] or {}
    L[mobId][kind] = L[mobId][kind] or {}
    if base > 0 then
        L[mobId][kind][id] = t + math.ceil(base * R.scale / 100) + R.margin
        if kind == 'ability' then share(mobId, id, L[mobId][kind][id]) end
    else
        L[mobId][kind][id] = nil
    end

    if evidence ~= nil then P[mobId] = { kind = kind, id = id, at = t, mp = evidence.mp, tp = evidence.tp } end
end

function R.left(mobId, kind, id)
    local m = L[mobId]
    local at = m and m[kind] and m[kind][id]
    if kind == 'ability' then
        local s = S[mobId] and S[mobId][id]
        if s ~= nil and (at == nil or s.at > at) then at = s.at end
    end
    if at == nil then return 0 end
    local left = at - os.time()
    return left > 0 and left or 0
end

function R.ready(mobId, kind, id) return R.left(mobId, kind, id) <= 0 end

function R.clear(mobId)
    L[mobId] = nil
    P[mobId] = nil
    S[mobId] = nil
end

-- every running recast of a mob: { { kind, id, name, left }, ... } sorted by time left
function R.list(mobId)
    local out = {}
    for kind, ids in pairs(L[mobId] or {}) do
        for id in pairs(ids) do
            local left = R.left(mobId, kind, id)
            if left > 0 then out[#out + 1] = { kind = kind, id = id, name = R.name(kind, id), left = left } end
        end
    end

    table.sort(out, function(a, b) if a.left ~= b.left then return a.left < b.left end return tostring(a.name) < tostring(b.name) end)
    return out
end

-- the backstop, run by the core once per tick per mate: no evidence one tick later -> not ready for FAIL_HOLD s
local CASTING = { [30] = true, [3] = true }
function R.verify(mob)
    local id = mob:getID()
    local p = P[id]
    if p == nil or os.time() <= p.at then return end
    P[id] = nil
    local act, mp, tp
    pcall(function() act = mob:getCurrentAction() end)
    pcall(function() mp = mob:getMP() end)
    pcall(function() tp = mob:getTP() end)
    local seen = (act ~= nil and CASTING[act]) or (p.mp ~= nil and mp ~= nil and mp < p.mp) or (p.tp ~= nil and tp ~= nil and tp < p.tp)
    if not seen then
        L[id] = L[id] or {}
        L[id][p.kind] = L[id][p.kind] or {}
        L[id][p.kind][p.id] = os.time() + R.FAIL_HOLD
        return false
    end

    return true
end

return R
