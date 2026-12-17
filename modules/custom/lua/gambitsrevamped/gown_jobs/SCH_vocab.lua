-----------------------------------
-- Gambits Revamped: SCH job pack, the vocabulary the Scholar rows need that gown_rows.lua (the Core) does not have.
-- Every id is registered ONLY WHEN ABSENT from the Core (R.coreIds): a Core id always wins. The ids live in V.vocab, the overlay R.tiers looks up
-- while it builds the Scholar's rows, so the same id may mean something else in another job (PLD hp_below reads the row target, the Scholar's
-- reads each candidate of the target list).
--
-- Targets    ally_lowest_hp (alive members, most hurt first), ally_any (the members in party order), party_area (herself; a cure step goes to
--            the most hurt member), foe_party_target (the party's target), foe_pull_target (the nearest clean mob around the camp spot),
--            camp_spot (the Squads camp spot)
-- Conditions standing_still, hp_below {key, n}, mp_below {key, n}, mp_above {key, n}, allies_hp_below {count, n}, hit_since_last {act, key, gap},
--            missing_status {effect}, has_status {effect, who}, ability_ready {ability}, healer_exists, foes_at_least {n}, pull_target_set,
--            self_pulling
-- Actions    cast_family {family, pick, cap}, cast_spell {spell}, use_ability {ability}, sequence {steps}, move_to {yalms}
--
-- FFXII targeting: a target names a list of candidates in order; the conditions about "the target" (hp_below, missing_status, hit_since_last,
-- has_status without who) are asked per candidate, and the first candidate that passes all of them is the one the action acts on.
-- Every action runs inside its row: H.castSpell and H.useAbility check the real unlock level (main or sub), MP, range, the recast ledger and the
-- hate holds, and write the action log line with the row id. A sequence logs each step with the row id. The human player is never moved.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local host = H.host

local V = {}

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function alive(e) return e ~= nil and try(function() return e:isAlive() end) == true end

-- per mate state: S[mateId] = { memo = { [row:target] = { t, hp } }, seq = { [row] = { i, t } }, pullT, pullMob }
local S = {}
local function st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = { memo = {}, seq = {} }
        S[id] = s
    end

    return s
end

function V.forget(id) S[id] = nil end
V._S = S

-- a setting: args { key = <name>, n = <default> } reads the row's live setting (!gown set), else n: the ONE settings rule (H.limit, design decision 3;
-- it also reads n = '@name', which this copy used to hand back as a string)
local function opt(mob, row, a, default) return H.limit(mob, row, a, default) end

-----------------------------------
-- the pull target: the nearest clean mob within the camp range of the Squads camp spot (the engine's own pull finder), scanned every 2 s at most
-----------------------------------
local function pullTarget(mob, ctx)
    local s = st(mob)
    local now = os.time()
    if s.pullT ~= nil and now - s.pullT < 2 then
        if alive(s.pullMob) then return s.pullMob end
        return nil
    end

    s.pullT, s.pullMob = now, nil
    local spot = host ~= nil and host.campSpot ~= nil and try(host.campSpot, H.real(mob)) or nil
    if spot == nil or H.pullTarget == nil then return nil end
    s.pullMob = try(H.campPull, mob, spot)      -- gown_common.lua: the camp's pull target (one finder for every job)
    return s.pullMob
end

local function campSpot(mob)
    if host == nil or host.campSpot == nil then return nil end
    return try(host.campSpot, H.real(mob))
end

-----------------------------------
-- candidates of a target rule, in order
-----------------------------------
local CAND = {
    self = function(mob) return { mob } end,
    party_area = function(mob) return { mob } end,
    ally_lowest_hp = function(mob, ctx)
        local out = {}
        for _, e in ipairs(ctx.list or {}) do
            if alive(e) then out[#out + 1] = e end
        end

        table.sort(out, function(a, b) return H.hpp(a) < H.hpp(b) end)
        return out
    end,
    ally_any = function(mob, ctx)
        local out = {}
        for _, e in ipairs(ctx.list or {}) do
            if alive(e) then out[#out + 1] = e end
        end

        return out
    end,
    ally_tank = function(mob)
        local t = H.tankOf(mob)
        return t ~= nil and { t } or {}
    end,
    ally_healer = function(mob)
        local t = H.healerOf(mob)
        return t ~= nil and { t } or {}
    end,
    -- "Foe: party target" on a mate's menu
    foe = function(mob, ctx)
        local f = ctx.foe
        return alive(f) and { f } or {}
    end,
    foe_party_target = function(mob, ctx)
        local f = ctx.foe
        return alive(f) and { f } or {}
    end,
    foe_pull_target = function(mob, ctx)
        local m = pullTarget(mob, ctx)
        return m ~= nil and { m } or {}
    end,
}

V.vocab = V.vocab or { targets = {}, actions = {}, conditions = {} }
local CORE = R.coreIds()
local function reg(kind, id, def)
    if CORE[kind][id] then return end
    V.vocab[kind][id] = def
    if R[kind][id] == nil then R[kind][id] = def end
end

local function ctxOf(mob)
    local s = H.current ~= nil and H.current[mob:getID()] or nil
    return s ~= nil and s.ctx or nil
end

for _, rule in ipairs({ 'ally_lowest_hp', 'ally_any', 'party_area', 'foe_party_target', 'foe_pull_target' }) do
    reg('targets', rule, { who = function(mob, ctx) return CAND[rule](mob, ctx or ctxOf(mob) or {})[1] end })
end

reg('targets', 'camp_spot', { who = function(mob) return campSpot(mob) end })

-----------------------------------
-- conditions: fn(mob, ctx, args, row) answers for the whole row; a `cand` test is asked once per candidate by pick()
-----------------------------------
local CANDC = {}
local yes = function() return true end
local function cond(id, fn, cand, valid)
    if CORE.conditions[id] then return end
    reg('conditions', id, { fn = fn, valid = valid })
    CANDC[id] = cand
end

local function numOrNil(a, k)
    if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end
end

local function keyN(a)
    if a.key ~= nil and type(a.key) ~= 'string' then return 'key', 'key must be a setting name' end
    return numOrNil(a, 'n')
end

local function needStr(k)
    return function(a)
        if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end
    end
end

local function pending(mob, row) return st(mob).seq[row.id] ~= nil end

-- standing_still: she is not walking
cond('standing_still', function(mob) return try(function() return mob:isFollowingPath() end) ~= true end)
-- hp_below { key, n }: the candidate is under n percent HP (setting `key`)
-- (design decisions 2 and 3: the ONE percent test, H.pctCond, the same as G3_pack.lua)
local HP_BELOW = H.pctCond({ stat = 'hp', op = 'below', default = 60 })
local MP_BELOW, MP_ABOVE = H.pctCond({ stat = 'mp', op = 'below', default = 50 }), H.pctCond({ stat = 'mp', op = 'above', default = 50 })
cond('hp_below', yes, function(mob, ctx, c, a, row) return HP_BELOW(mob, row, a, c) end, keyN)
-- mp_below / mp_above { key, n }: her own MP percent
cond('mp_below', function(mob, ctx, a, row) return MP_BELOW(mob, row, a, mob) end, nil, keyN)
cond('mp_above', function(mob, ctx, a, row) return MP_ABOVE(mob, row, a, mob) end, nil, keyN)
-- allies_hp_below { count, n }: at least `count` members are under n percent HP
cond('allies_hp_below', function(mob, ctx, a)
    local n = 0
    for _, e in ipairs(ctx.list or {}) do
        if alive(e) and H.hpp(e) < a.n then n = n + 1 end
    end

    return n >= a.count
end, nil, function(a)
    if type(a.count) ~= 'number' then return 'count', 'count must be a number' end
    if type(a.n) ~= 'number' then return 'n', 'n must be a number' end
end)
-- hit_since_last { act, key, gap }: no cure of this row on the candidate yet, or `gap` seconds passed (setting `key`), or it lost HP since
cond('hit_since_last', yes, function(mob, ctx, c, a, row)
    local m = st(mob).memo[row.id .. ':' .. tostring(idOf(c))]
    if m == nil then return true end
    if os.time() - m.t >= opt(mob, row, { key = a.key, n = a.gap }, 4) then return true end
    return (try(function() return c:getHP() end) or 0) < m.hp
end, function(a) return numOrNil(a, 'gap') end)
-- missing_status { effect }: the candidate lacks the effect
cond('missing_status', yes, function(mob, ctx, c, a) return not H.hasEffect(c, a.effect) end, needStr('effect'))
-- has_status { effect, who = 'self' }: she has it (who = 'self'), else the candidate has it
cond('has_status', function(mob, ctx, a)
    if a.who == 'self' then return H.hasEffect(mob, a.effect) end
    return true
end, function(mob, ctx, c, a)
    if a.who == 'self' then return true end
    return H.hasEffect(c, a.effect)
end, needStr('effect'))
-- ability_ready { ability }: off recast in the ledger (or the row's sequence already used it and is on its next step)
cond('ability_ready', function(mob, ctx, a, row) return pending(mob, row) or H.abilityReady(mob, ctx, a.ability) == true end, nil, needStr('ability'))
-- healer_exists: a healer other than her is in the party
cond('healer_exists', function(mob) return H.healerOf(mob) ~= nil end)
-- foes_at_least { n }: the party's target is alive (n = 1); more than one foe is not counted in this build, so n above 1 is false
cond('foes_at_least', function(mob, ctx, a)
    local n = alive(ctx.foe) and 1 or 0
    return n >= a.n
end, nil, function(a)
    if type(a.n) ~= 'number' then return 'n', 'n must be a number' end
end)
-- pull_target_set: a clean mob is in pull range of the camp spot
cond('pull_target_set', function(mob, ctx) return pullTarget(mob, ctx) ~= nil end)
-- self_pulling: this mate is out on a pull (Gambits' own pull phase or Squads')
cond('self_pulling', function(mob)
    if (try(function() return mob:getLocalVar('GOWN_PULL') end) or 0) ~= 0 then return true end
    if host == nil or host.campState == nil then return false end
    local _, pull = try(host.campState, mob)
    return (pull or 0) ~= 0
end)

-- every candidate of the row's target that passes every per-candidate condition, in the order the target gives them
local function picks(mob, ctx, row)
    local spec = row.spec
    local f = CAND[spec.target.rule]
    local out = {}
    if f == nil then return out end
    for _, c in ipairs(f(mob, ctx)) do
        local ok = true
        for _, w in ipairs(spec.when or {}) do
            local cc = CANDC[w.cond]
            -- a condition about HER (who = 'self') says nothing about a candidate: the row's plain test (with its neg) decides it, never the candidate loop
            -- ( C1: has_status { who = 'self' } with neg = true rejected every candidate)
            if cc ~= nil and not (w.args ~= nil and w.args.who == 'self') then
                local pass = cc(mob, ctx, c, w.args or {}, row) and true or false
                if pass == (w.neg == true) then ok = false break end
            end
        end

        if ok then out[#out + 1] = c end
    end

    return out
end

-- the first of them
local function pick(mob, ctx, row) return picks(mob, ctx, row)[1] end

V.pick = pick
V.picks = picks

-----------------------------------
-- actions
-----------------------------------
-- rough HP a cure restores (smallest_covering picks the first tier that covers what is missing, at 10 HP per percent)
local EST = { CURE = 30, CURE_II = 90, CURE_III = 180, CURE_IV = 350, CURE_V = 550 }
local CURES = { 'CURE', 'CURE_II', 'CURE_III', 'CURE_IV', 'CURE_V' }
local NUKE = { { 'THUNDER', 'BLIZZARD', 'FIRE', 'AERO', 'WATER', 'STONE' }, { 'BLIZZARD_II', 'FIRE_II', 'AERO_II', 'WATER_II', 'STONE_II', 'THUNDER_II' } }      -- Thunder II (SCH 51) last: the order of the others, and the one that is left when theirs are on recast
local LADDER = {
    REGEN = { 'REGEN_III', 'REGEN_II', 'REGEN' }, PROTECT = { 'PROTECT_IV', 'PROTECT_III', 'PROTECT_II', 'PROTECT' },
    SHELL = { 'SHELL_III', 'SHELL_II', 'SHELL' },
    HELIX = { 'LUMINOHELIX', 'NOCTOHELIX', 'IONOHELIX', 'CRYOHELIX', 'PYROHELIX', 'ANEMOHELIX', 'HYDROHELIX', 'GEOHELIX' },
}
local FAMILIES = { CURE = true, NUKE = true, REGEN = true, PROTECT = true, SHELL = true, HELIX = true }

local function cast(mob, name, c) return H.castSpell(mob, name, c) == true end

local function castFamily(mob, a, c)
    if a.family == 'CURE' then
        local cap = math.min(a.cap or 5, 5)
        local missing = (100 - H.hpp(c)) * 10
        local first = cap
        for i = 1, cap do
            if EST[CURES[i]] >= missing then first = i break end
        end

        for i = first, cap do
            if cast(mob, CURES[i], c) then return true end
        end

        for i = first - 1, 1, -1 do
            if cast(mob, CURES[i], c) then return true end
        end

        return false
    elseif a.family == 'NUKE' then
        for t = math.min(a.cap or 2, 2), 1, -1 do
            for _, n in ipairs(NUKE[t]) do
                if cast(mob, n, c) then return true end
            end
        end

        return false
    end

    for _, n in ipairs(LADDER[a.family] or {}) do
        if cast(mob, n, c) then return true end
    end

    return false
end

local function step(mob, stp, c)
    local a = stp.args or {}
    if stp.type == 'cast_family' then return castFamily(mob, a, c) end
    if stp.type == 'cast_spell' then return cast(mob, a.spell, c) end
    if stp.type == 'use_ability' then
        -- Provoke or Steal on a foe line goes to the foe; H.useAbility turns an ability of her own back to herself
        local _, isMob = pcall(function() return c:isMob() end)
        return H.useAbility(mob, a.ability, isMob == true and c or mob) == true
    end
    return false
end

local SEQ_KEEP = 20     -- seconds a started sequence waits for its next step before it starts over

local function runner(row, spec)
    row.sub = spec.sub
    row.offense = spec.offense
    row.run = function(mob, ctx)
        local list = picks(mob, ctx, row)
        if #list == 0 then return false end
        local steps = spec.action.type == 'sequence' and spec.action.args.steps or { spec.action }
        -- a party_area row acts on herself; its cure step goes to the most hurt member (Accession makes it reach the party)
        if spec.target.rule == 'party_area' then list = { CAND.ally_lowest_hp(mob, ctx)[1] or list[1] } end
        local s = st(mob)
        local q = s.seq[row.id]
        local now = os.time()
        if q ~= nil and now - q.t > SEQ_KEEP then q = nil s.seq[row.id] = nil end
        local i = q ~= nil and q.i or 1
        -- ( C1) every candidate in turn: an ally out of her reach, or one the cast refuses, no longer ends the row while the next one is hurt or lacks the
        -- effect. A sequence already under way keeps to the one it started on (its first candidate)
        if #steps > 1 and q ~= nil then list = { list[1] } end
        for _, c in ipairs(list) do
            if step(mob, steps[i], c) then
                for _, w in ipairs(spec.when or {}) do
                    if w.cond == 'hit_since_last' then
                        s.memo[row.id .. ':' .. tostring(idOf(c))] = { t = now, hp = try(function() return c:getHP() end) or 0 }
                    end
                end

                if i >= #steps then s.seq[row.id] = nil else s.seq[row.id] = { i = i + 1, t = now } end
                return true
            end
        end

        return false
    end
end

local ALL = { self = true, ally_tank = true, ally_healer = true, ally_lowest_hp = true, ally_any = true, party_area = true,
              foe = true, foe_party_target = true, foe_pull_target = true }

local function validStep(type_, a)
    if type_ == 'cast_family' then
        if type(a.family) ~= 'string' or not FAMILIES[a.family] then return 'family', 'family must be CURE, NUKE, REGEN, PROTECT, SHELL or HELIX' end
        return numOrNil(a, 'cap')
    elseif type_ == 'cast_spell' then
        return needStr('spell')(a)
    elseif type_ == 'use_ability' then
        return needStr('ability')(a)
    end

    return 'type', 'a step is cast_family, cast_spell or use_ability'
end

local function action(id, valid)
    reg('actions', id, { targets = ALL, valid = valid, build = function(row, spec) runner(row, spec) end })
end

-- cast_family { family, pick, cap }: CURE = the smallest tier that covers what is missing (up to tier `cap`), NUKE = the best tier (up to `cap`),
-- REGEN / PROTECT / SHELL / HELIX = the best she knows. The first spell that goes is the cast (level, MP, range and recast are H.castSpell's).
action('cast_family', function(a) return validStep('cast_family', a) end)
-- cast_spell { spell }: the spell on the row's target
action('cast_spell', function(a) return validStep('cast_spell', a) end)
-- use_ability { ability }: the ability, on herself
action('use_ability', function(a) return validStep('use_ability', a) end)
-- sequence { steps = { { type, args }, ... } }: the steps in order, one action per tick, each logged with the row id (Celerity, then the cure)
action('sequence', function(a)
    if type(a.steps) ~= 'table' or #a.steps < 2 then return 'steps', 'steps must be a list of two or more' end
    for _, s in ipairs(a.steps) do
        if type(s) ~= 'table' then return 'steps', 'a step is { type, args }' end
        local k, why = validStep(s.type, s.args or {})
        if k then return 'steps', why end
    end
end)

-- move_to { yalms }: walk back to the camp spot (the Squads spot) and stay there while the row passes (the shared walker's own arrival
-- tolerance decides when she is there; `yalms` is kept as data for the menu). A mate only: the human player is never moved
-- (R.MOVE_ACTIONS has move_to, so the interpreter refuses it in a player set).
reg('actions', 'move_to', {
    targets = { camp_spot = true },
    valid = function(a) return numOrNil(a, 'yalms') end,
    build = function(row, spec)
        local key = 'sch_spot_' .. spec.id
        H.GOAL[key] = function(mob)
            local spot = campSpot(mob)
            if spot == nil then return nil end
            return { x = spot.x, z = spot.z }
        end
        row.move = key
        row.sub = spec.sub
    end,
})

return V
