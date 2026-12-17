-----------------------------------
-- Gambits Revamped: G3 base, the vocabulary the Dancer, the Geomancer and the Rune Fencer share (DNC, GEO, RUN).
-- Not a job. Each of the three vocabulary files calls `Base.install(V)` while its own job loads, so every id lands in that job's overlay (V.vocab)
-- and, only where the slot is free, in the shared registry (a Core id is never shadowed: R.coreIds). The same ids mean the same in the three jobs.
--
-- Targets    self, party_area (herself), ally_lowest_hp (alive members, most hurt first), ally_any (the members in party order), ally_tank,
--            ally_healer, ally_caster, foe (the party's target): every one is a LIST of candidates, in order
-- Conditions hp_below {key, n}, mp_below {key, n}, mp_above {key, n}, missing_status {effect}, has_status {effect, who}, ability_ready {ability},
--            tp_at_least {key, n}, tp_below {key, n}, sub_job_is {job}, no_shadows, in_combat is the Core's
-- Actions    cast_spell {spell | spells}, cast_family {family, cap}, use_ability {ability | abilities}, weapon_skill {ws = 'BEST', ladder, skill}
--
-- FFXII targeting: a target names a list of candidates in order; the conditions about "the target" (hp_below, missing_status, has_status without who,
-- status_curable) are asked per candidate, and the first candidate that passes all of them is the one the action acts on. Every action runs inside its
-- row: H.castSpell, H.useAbility and H.weaponSkill check the real unlock level (main or sub), MP, range, the recast ledger and the hate holds, and write
-- the action log line with the row id. The human player is never moved, faced, targeted or engaged: a PC is only ever given a suggestion by the helpers.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')

local B = {}

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function alive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function nameOf(e) return tostring(try(function() return e:getPacketName() end) or '?') end

B.try, B.idOf, B.alive, B.nameOf = try, idOf, alive, nameOf

-- per mate state: S[mateId] = { ... }
local S = {}
function B.st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = {}
        S[id] = s
    end

    return s
end

function B.forget(id) S[id] = nil end
B._S = S

-- a number, or the row's live setting (args.key, or n written '@name': !gown set), else the default: the ONE settings rule (H.limit, design decision 3)
function B.opt(mob, row, a, default) return H.limit(mob, row, a, default) end

local function keyN(a)
    if a.key ~= nil and type(a.key) ~= 'string' then return 'key', 'key must be a setting name' end
    if a.n ~= nil and type(a.n) ~= 'number' and not (type(a.n) == 'string' and a.n:sub(1, 1) == '@') then return 'n', 'n must be a number or @setting' end
end
B.keyN = keyN

local function needStr(k)
    return function(a)
        if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end
    end
end
B.needStr = needStr

-- the TP cost of the Dancer's abilities (the server data has no cost column; these are the retail costs)
B.TPCOST = {
    DRAIN_SAMBA = 100, DRAIN_SAMBA_II = 250, DRAIN_SAMBA_III = 350, ASPIR_SAMBA = 100, ASPIR_SAMBA_II = 250, HASTE_SAMBA = 350,
    CURING_WALTZ = 200, CURING_WALTZ_II = 350, CURING_WALTZ_III = 500, CURING_WALTZ_IV = 650, HEALING_WALTZ = 200, DIVINE_WALTZ = 400,
    QUICKSTEP = 100, BOX_STEP = 100, STUTTER_STEP = 100,
}

-- the spell families a row may name (best first); the first she knows and can cast goes
B.LADDER = {
    PROTECT = { 'PROTECT_IV', 'PROTECT_III', 'PROTECT_II', 'PROTECT' },
    SHELL = { 'SHELL_V', 'SHELL_IV', 'SHELL_III', 'SHELL_II', 'SHELL' },
    REGEN = { 'REGEN_IV', 'REGEN_III', 'REGEN_II', 'REGEN' },
    CURE = { 'CURE_V', 'CURE_IV', 'CURE_III', 'CURE_II', 'CURE' },
    NUKE = { 'THUNDER_III', 'BLIZZARD_III', 'FIRE_III', 'AERO_III', 'WATER_III', 'STONE_III',
             'THUNDER_II', 'BLIZZARD_II', 'FIRE_II', 'AERO_II', 'WATER_II', 'STONE_II',
             'THUNDER', 'BLIZZARD', 'FIRE', 'AERO', 'WATER', 'STONE' },
}

-----------------------------------
-- candidates of a target rule, in order
-----------------------------------
local function livingList(ctx)
    local out = {}
    for _, e in ipairs(ctx.list or {}) do
        if alive(e) then out[#out + 1] = e end
    end

    return out
end

local CAND = {
    self = function(mob) return { mob } end,
    party_area = function(mob) return { mob } end,
    ally_lowest_hp = function(mob, ctx)
        local out = livingList(ctx)
        table.sort(out, function(a, b) return H.hpp(a) < H.hpp(b) end)
        return out
    end,
    ally_any = function(mob, ctx) return livingList(ctx) end,
    ally_tank = function(mob)
        local t = H.tankOf(mob)
        return t ~= nil and { t } or {}
    end,
    ally_healer = function(mob)
        local t = H.healerOf(mob)
        return t ~= nil and { t } or {}
    end,
    ally_caster = function(mob)
        local out = {}
        for _, e in ipairs(H.party(mob)) do
            if e ~= mob and H.CASTER_JOBS[e:getMainJob()] and alive(e) then out[#out + 1] = e end
        end

        return out
    end,
    foe = function(mob, ctx) return alive(ctx.foe) and { ctx.foe } or {} end,
}
B.CAND = CAND

local function ctxOf(mob)
    local s = H.current ~= nil and H.current[mob:getID()] or nil
    return s ~= nil and s.ctx or nil
end

-- the candidate conditions, by id: fn(mob, ctx, c, a, row) asked of ONE candidate (the whole-row test of the same id is the registered fn)
local CANDC = {}
B.CANDC = CANDC

-- the first candidate of the row's target that passes every per-candidate condition
local function pick(mob, ctx, row)
    local spec = row.spec
    local f = CAND[spec.target.rule]
    if f == nil then return nil end
    for _, c in ipairs(f(mob, ctx)) do
        local ok = true
        for _, w in ipairs(spec.when or {}) do
            local cc = CANDC[w.cond]
            if cc ~= nil then
                local pass = cc(mob, ctx, c, w.args or {}, row) and true or false
                if pass == (w.neg == true) then ok = false break end
            end
        end

        if ok then return c end
    end

    return nil
end
B.pick = pick

-----------------------------------
-- registration
-----------------------------------
function B.install(V)
    V.vocab = V.vocab or { targets = {}, actions = {}, conditions = {} }
    local CORE = R.coreIds()
    local function reg(kind, id, def)
        if CORE[kind][id] then return end
        V.vocab[kind][id] = def
        if R[kind][id] == nil then R[kind][id] = def end
    end

    V.reg = reg
    V.pick = pick

    for _, rule in ipairs({ 'party_area', 'ally_lowest_hp', 'ally_any' }) do
        -- who = the list (a status group asks every member), never one member
        reg('targets', rule, { who = function(mob, ctx) return CAND[rule](mob, ctx or ctxOf(mob) or {}) end })
    end

    -- cond(id, fn, cand, valid): fn answers for the whole row, cand (optional) is asked once per candidate by pick()
    local yes = function() return true end
    function V.cond(id, fn, cand, valid)
        reg('conditions', id, { fn = fn, valid = valid })
        CANDC[id] = cand
    end

    local cond = V.cond

    -- (design decisions 2 and 3) the ONE percent test (H.pctCond): hp_below about each candidate (default 60), mp_below / mp_above about herself (50)
    local HP_BELOW = H.pctCond({ stat = 'hp', op = 'below', default = 60 })
    local MP_BELOW, MP_ABOVE = H.pctCond({ stat = 'mp', op = 'below', default = 50 }), H.pctCond({ stat = 'mp', op = 'above', default = 50 })
    cond('hp_below', yes, function(mob, ctx, c, a, row) return HP_BELOW(mob, row, a, c) end, keyN)
    cond('mp_below', function(mob, ctx, a, row) return MP_BELOW(mob, row, a, mob) end, nil, keyN)
    cond('mp_above', function(mob, ctx, a, row) return MP_ABOVE(mob, row, a, mob) end, nil, keyN)
    cond('tp_at_least', function(mob, ctx, a, row) return H.tp(mob) >= B.opt(mob, row, a, 1000) end, nil, keyN)
    cond('tp_below', function(mob, ctx, a, row) return H.tp(mob) < B.opt(mob, row, a, 1000) end, nil, keyN)
    cond('missing_status', yes, function(mob, ctx, c, a) return not H.hasEffect(c, a.effect) end, needStr('effect'))
    -- has_status { effect, who = 'self' }: she has it (who = 'self'), else the candidate has it
    cond('has_status', function(mob, ctx, a)
        if a.who == 'self' then return H.hasEffect(mob, a.effect) end
        return true
    end, function(mob, ctx, c, a)
        if a.who == 'self' then return true end
        return H.hasEffect(c, a.effect)
    end, needStr('effect'))
    cond('ability_ready', function(mob, ctx, a) return H.abilityReady(mob, ctx, a.ability) == true end, nil, needStr('ability'))
    cond('sub_job_is', function(mob, ctx, a) return H.subJob(mob) == H.JOB[a.job] end, nil, function(a)
        if type(a.job) ~= 'string' or H.JOB[a.job] == nil then return 'job', 'job must be a job name (NIN, WAR, WHM ...)' end
    end)
    -- party_has_job { role = 'dd' }: a damage dealer other than the master, the tank and her is in the party (the same jobs as the Paladin's line)
    local DD_JOBS = H.ROLE.dd      -- gown_common.lua H.ROLE
    cond('party_has_job', function(mob, ctx)
        local tank = H.tankOf(mob)
        for _, e in ipairs(ctx.list or {}) do
            if alive(e) and idOf(e) ~= idOf(ctx.master) and idOf(e) ~= idOf(tank) and idOf(e) ~= idOf(mob) and DD_JOBS[try(function() return e:getMainJob() end) or 0] then
                return true
            end
        end

        return false
    end, nil, function(a)
        if a.role ~= 'dd' then return 'role', "role must be 'dd'" end
    end)
    local SHADOWS = { 'COPY_IMAGE', 'COPY_IMAGE_2', 'COPY_IMAGE_3', 'COPY_IMAGE_4' }
    cond('no_shadows', function(mob)
        local me = H.real(mob)
        for _, n in ipairs(SHADOWS) do
            if H.hasEffect(me, n) then return false end
        end

        return true
    end)
    -- the Core's status groups, asked of each candidate (the row passes when ANY member has one; the action goes to the member who does)
    CANDC.status_curable = function(mob, ctx, c) return R.hasGroupEffect ~= nil and R.hasGroupEffect(c, 'CURABLE') end
    CANDC.status_erasable = function(mob, ctx, c) return R.hasGroupEffect ~= nil and R.hasGroupEffect(c, 'ERASABLE') end

    -----------------------------------
    -- actions
    -----------------------------------
    local FAMILIES = {}
    for k in pairs(B.LADDER) do FAMILIES[k] = true end

    local ALL = { self = true, party_area = true, ally_tank = true, ally_healer = true, ally_caster = true, ally_lowest_hp = true, ally_any = true, foe = true }

    local function castFirst(mob, names, c)
        for _, n in ipairs(names) do
            if H.unlocked(mob, 'spell', n) and H.castSpell(mob, n, c) == true then return true end
        end

        return false
    end

    local function listOf(a, one, many)
        if type(a[many]) == 'table' then return a[many] end
        return { a[one] }
    end

    local function useFirst(mob, names, c)
        local tp = H.tp(mob)
        for _, n in ipairs(names) do
            local key = H.norm(n)
            local cost = B.TPCOST[key]
            if (cost == nil or tp >= cost) and H.unlocked(mob, 'ability', key) and H.useAbility(mob, key, c) == true then return true end
        end

        return false
    end

    local function step(mob, a, c, kind)
        if kind == 'cast_family' then
            local names, cap = {}, tonumber(a.cap)
            for i, n in ipairs(B.LADDER[a.family] or {}) do
                if cap == nil or i >= #B.LADDER[a.family] - cap + 1 then names[#names + 1] = n end
            end

            return castFirst(mob, names, c)
        elseif kind == 'cast_spell' then
            return castFirst(mob, listOf(a, 'spell', 'spells'), c)
        end

        return useFirst(mob, listOf(a, 'ability', 'abilities'), c)
    end

    local function action(id, valid, offense)
        reg('actions', id, { targets = ALL, valid = valid, build = function(row, spec)
            row.sub = spec.sub
            row.offense = offense
            row.run = function(mob, ctx)
                local c = pick(mob, ctx, row)
                if c == nil then return false end
                return step(mob, spec.action.args or {}, c, id) == true
            end
        end })
    end

    local function oneOrList(one, many)
        return function(a)
            if a[many] ~= nil then
                if type(a[many]) ~= 'table' or #a[many] == 0 then return many, many .. ' must be a non-empty list of names' end
                return
            end

            return needStr(one)(a)
        end
    end

    -- cast_family { family, cap }: PROTECT, SHELL, REGEN, CURE (the best she knows) or NUKE (tier III, II, I of every element, the first she can cast);
    -- cap = how many of the lowest tiers of the ladder are allowed (nil: all of it)
    action('cast_family', function(a)
        if type(a.family) ~= 'string' or not FAMILIES[a.family] then return 'family', 'family must be PROTECT, SHELL, REGEN, CURE or NUKE' end
        if a.cap ~= nil and type(a.cap) ~= 'number' then return 'cap', 'cap must be a number' end
    end)
    -- cast_spell { spell | spells }: the spell (the first of the list she can cast) on the row's target
    action('cast_spell', oneOrList('spell', 'spells'))
    -- use_ability { ability | abilities }: the ability (the first of the list she has the level, the TP and the recast for) on the row's target
    action('use_ability', oneOrList('ability', 'abilities'))

    -- weapon_skill { ws = 'BEST', ladder = { { NAME, skill level }, ... }, skill = 'DAGGER' }: the best weapon skill of the ladder at her skill; a
    -- row that closes a chain (closes = true) marks the chain spent; open = true waives the Core's "the tank does not open a chain" for this line
    local XI = rawget(_G, 'xi') or {}
    reg('actions', 'weapon_skill', {
        targets = { foe = true },
        valid = function(a)
            if a.ws ~= 'BEST' then return 'ws', "ws must be 'BEST'" end
            if type(a.ladder) ~= 'table' or #a.ladder == 0 then return 'ladder', 'ladder is a list of { NAME, skill level }' end
            if a.open ~= nil and type(a.open) ~= 'boolean' then return 'open', 'open must be true or false' end
            if a.skill ~= nil and type(a.skill) ~= 'string' then return 'skill', 'skill must be a skill name' end
        end,
        build = function(row, spec)
            local a = spec.action.args
            local opts = a.open and { open = true } or nil
            row.sub = spec.sub
            row.heavy = true
            row.run = function(mob, ctx)
                local f = ctx.foe
                if not alive(f) then return false end
                local lvl = try(function() return mob:getSkillLevel((XI.skill and XI.skill[a.skill or 'DAGGER']) or 1) end) or 0
                local okSCo, SCo = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
                local ladder = okSCo and type(SCo) == 'table' and SCo.orderLadder ~= nil and SCo.orderLadder(mob, f, a.ladder) or a.ladder      -- an open chain: the highest chain level first
                for _, w in ipairs(ladder) do
                    if (lvl == 0 or lvl >= w[2]) and H.weaponSkill(mob, w[1], f, opts) then
                        if a.closes and ctx.master ~= nil then try(function() ctx.master:setLocalVar('GOWN_SC_T', 0) end) end
                        return true
                    end
                end

                return false
            end
        end,
    })

    return V
end

return B
