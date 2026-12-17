-----------------------------------
-- Gambits Revamped: NIN job pack, the vocabulary the Ninja rows need that gown_rows.lua (the Core) does not have.
-- Every id below follows the closed vocabulary (tools/presets/vocab_ids.json) and is PRIVATE to the Ninja: it is registered through `reg`, which
-- never shadows an id the Core defines (R.coreIds) and fills V.vocab, the overlay R.tiers looks up while it builds the NIN rows. Another job may
-- give the same id another meaning (hp_below, use_ability, weapon_skill ...) without a clash.
--
-- Targets    foe_extra_aggro (a second mob hitting a party member), foe_pull_target (the nearest clean mob around the camp spot), camp_spot
-- Conditions self_is_tank, in_town, no_shadows, missing_status, hp_below, mp_above, tp_at_least, foe_not_on_self, hate_close, self_pulling,
--            pull_target_set
-- Actions    cast_family (UTSUSEMI, KURAYAMI, HOJO, NINJUTSU best_known; ELEMENTAL_NI wheel), use_ability, weapon_skill, engage, move_to
--
-- Nothing in here is a behavior of its own: every action runs inside a row and goes through H.castSpell / H.useAbility / H.weaponSkill / H.engage
-- (real level and sub level, the recast ledger, the busy rule, the hold gates, the log line with the row id). The human player is never moved,
-- faced or engaged: every H call used here refuses a PC, and move_to / engage refuse the player's set.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local host = H.host

local V = {}

local XI = rawget(_G, 'xi') or {}
local TT_ENEMY = (XI.targetType and XI.targetType.ENEMY) or 0x04
local AOE_ROUND = (XI.aoeType and XI.aoeType.ROUND) or 1
local AOE_ATTKR = (XI.aoeRadius and XI.aoeRadius.ATTACKER) or 1
local ADD_EVERY = 3         -- seconds between add scans (getEntitiesInRange is not meant for per-tick use)

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function sameEnt(a, b) return a ~= nil and b ~= nil and idOf(a) == idOf(b) end
local function isAlive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function nameOf(e) return tostring(e ~= nil and try(function() return e:getPacketName() end) or '?') end

-- per mate state: S[mateId] = { adds = { [range] = { t, add } }, pullScanT, pullMob, pullT, walkT, wheel }
local S = {}
local function st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = { adds = {}, wheel = 0 }
        S[id] = s
    end

    return s
end

function V.forget(id) S[id] = nil end
V._S = S

-----------------------------------
-- argument helpers: a number, or '@key' (the row's setting of that name, tuned live with !gown set)
-----------------------------------
local function val(mob, row, v)
    if type(v) == 'string' and v:sub(1, 1) == '@' then
        local k = v:sub(2)
        return H.opt(mob, row, k, row ~= nil and row.keys ~= nil and row.keys[k] or nil)
    end

    return v
end

local function numArg(a, k, need)
    local v = a[k]
    if v == nil then
        if need then return k, k .. ' is needed' end
        return nil
    end

    if type(v) == 'number' or (type(v) == 'string' and v:sub(1, 1) == '@') then return nil end
    return k, k .. " must be a number or '@setting'"
end

local function strArg(a, k, need)
    if a[k] == nil and not need then return nil end
    if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end
end

local function foeOf(ctx)
    local f = ctx ~= nil and ctx.foe or nil
    if isAlive(f) then return f end
    return nil
end

-----------------------------------
-- reads: shadows, adds, the pull target, the camp spot
-----------------------------------
-- the Utsusemi shadows she has: the COPY_IMAGE effect's power is the shadow count (the server's utsusemi scripts set it). The effect up but its
-- power unreadable counts as 2 (some left: only "none left" recasts then), no effect = 0.
function V.shadows(mob)
    local E = XI.effect or {}
    if E.COPY_IMAGE == nil then return 0 end
    local eff = try(function() return mob:getStatusEffect(E.COPY_IMAGE) end)
    if eff ~= nil then
        local p = try(function() return eff:getPower() end)
        if type(p) == 'number' then return p end
        return 2
    end

    if try(function() return mob:hasStatusEffect(E.COPY_IMAGE) end) == true then return 2 end
    return 0
end

-- a second mob that is hitting a party member (not the primary): throttled scan, never per tick
local function findAdd(mob, ctx, foe, range)
    local s = st(mob)
    local now = ctx ~= nil and ctx.now or os.time()
    local c = s.adds[range]
    if c ~= nil and now - c.t < ADD_EVERY then
        local a = c.add
        if isAlive(a) and not sameEnt(a, foe) then return a end
        return nil
    end

    c = { t = now }
    s.adds[range] = c
    local found = try(function() return mob:getEntitiesInRange(mob, AOE_ROUND, AOE_ATTKR, range, 0, TT_ENEMY) end)
    if type(found) ~= 'table' then return nil end
    local ids = {}
    for _, e in ipairs((ctx ~= nil and ctx.list) or {}) do ids[idOf(e)] = true end
    for _, m in ipairs(found) do
        if H.isFoe(m) and isAlive(m) and not sameEnt(m, foe) then
            local t = try(function() return m:getTarget() end)
            if t ~= nil and ids[idOf(t)] and idOf(t) ~= idOf(mob) then c.add = m return m end
        end
    end

    return nil
end

local function campSpot(mob)
    if host == nil or host.campSpot == nil then return nil end
    return try(host.campSpot, H.real(mob))
end

-- the pull target: the nearest clean mob within the camp range of the Squads camp spot (the engine's own pull finder), scanned at most every 4 s
local function pullTarget(mob, ctx)
    local s = st(mob)
    local now = ctx ~= nil and ctx.now or os.time()
    if s.pullScanT ~= nil and now - s.pullScanT < 4 then
        if isAlive(s.pullMob) then return s.pullMob end
        return nil
    end

    s.pullScanT, s.pullMob = now, nil
    local spot = campSpot(mob)
    if spot == nil or H.pullTarget == nil then return nil end
    s.pullMob = try(H.campPull, mob, spot)      -- gown_common.lua: the camp's pull target (one finder for every job)
    return s.pullMob
end

-- the entity the row's target names (nil when there is none)
local function targetOf(row, mob, ctx)
    local rule = row.spec.target.rule
    if rule == 'self' then return mob end
    if rule == 'foe' then return foeOf(ctx) end
    if rule == 'foe_extra_aggro' then return findAdd(mob, ctx, foeOf(ctx), val(mob, row, (row.spec.target.args or {}).range) or 15) end
    if rule == 'foe_pull_target' then return pullTarget(mob, ctx) end
    local def = R.targets[rule]
    if def ~= nil then return def.who(mob, ctx, ctx ~= nil and ctx.foe or nil) end
    return nil
end

-----------------------------------
-- registration: private to this job (V.vocab), never over a Core id; the shared registry slot is only taken when free
-----------------------------------
V.vocab = { targets = {}, actions = {}, conditions = {} }
local CORE = R.coreIds()
local function reg(kind, id, def)
    if CORE[kind][id] then return end
    V.vocab[kind][id] = def
    if R[kind][id] == nil then R[kind][id] = def end
end

reg('targets', 'foe_extra_aggro', { who = function(mob, ctx, foe) return findAdd(mob, ctx, foe, 15) end })
reg('targets', 'foe_pull_target', { who = function(mob, ctx) return pullTarget(mob, ctx) end })
reg('targets', 'camp_spot', { who = function(mob) return campSpot(mob) end })

-----------------------------------
-- conditions: fn(mob, ctx, args, row). The subject of missing_status and hp_below is the row's target (hp_below who = 'self': herself).
-----------------------------------
local function cond(id, valid, fn) reg('conditions', id, { valid = valid, fn = fn }) end

-- self_is_tank: she is the party's tank by the tank order (PLD, NIN, WAR, DRK: H.isTank)
cond('self_is_tank', nil, function(mob) return H.isTank(H.real(mob)) == true end)
-- in_town: the zone is a city (H.inTown)
cond('in_town', nil, function(mob) return H.inTown(mob) == true end)
-- no_shadows { n }: she has n shadows or fewer (0 = none left)
cond('no_shadows', function(a) return numArg(a, 'n', true) end, function(mob, ctx, a, row) return V.shadows(H.real(mob)) <= (val(mob, row, a.n) or 0) end)
-- missing_status { effect }: the row's target lacks the effect
cond('missing_status', function(a) return strArg(a, 'effect', true) end, function(mob, ctx, a, row)
    local e = targetOf(row, mob, ctx)
    return e ~= nil and not H.hasEffect(e, a.effect)
end)
-- hp_below { n, who = 'self', inclusive }: the row's target (or herself) is under n percent HP (at or under with inclusive = true): the ONE percent
-- test (H.pctCond, design decision 2); mp_above below is the same family (decision 3)
local HP_BELOW, MP_ABOVE = H.pctCond({ stat = 'hp', op = 'below' }), H.pctCond({ stat = 'mp', op = 'above' })
cond('hp_below',
    function(a)
        local k, why = numArg(a, 'n', true)
        if k then return k, why end
        if a.who ~= nil and a.who ~= 'self' then return 'who', "who must be 'self' or left out (the row's target)" end
        if a.inclusive ~= nil and type(a.inclusive) ~= 'boolean' then return 'inclusive', 'inclusive must be true or false' end
    end,
    function(mob, ctx, a, row) return HP_BELOW(mob, row, a, (a.who == 'self') and mob or targetOf(row, mob, ctx)) end)
-- mp_above { n }: her MP is over n percent
cond('mp_above',
    function(a)
        local k, why = numArg(a, 'n', true)
        if k then return k, why end
        if a.who ~= nil and a.who ~= 'self' then return 'who', "who must be 'self' or left out" end
    end,
    function(mob, ctx, a, row) return MP_ABOVE(mob, row, a, mob) end)
-- tp_at_least { n }: her TP
cond('tp_at_least', function(a) return numArg(a, 'n', true) end, function(mob, ctx, a, row) return H.tp(mob) >= val(mob, row, a.n) end)
-- foe_not_on_self: the foe targets somebody, and it is not her
cond('foe_not_on_self', nil, function(mob, ctx)
    local f = foeOf(ctx)
    local t = f ~= nil and try(function() return f:getTarget() end) or nil
    return t ~= nil and not sameEnt(t, H.real(mob))
end)
-- hate_close: another member is at hate level 3 on the foe (about to take it). Needs the readable enmity table (never a guess).
cond('hate_close', nil, function(mob, ctx)
    local _, foe, state = R.hate(mob, ctx)
    if state == nil or not state.ok or foe == nil then return false end
    local me = idOf(H.real(mob))
    for i = 1, state.n do
        local e = state.list[i]
        if e.live and not e.holder and e.level == 3 and e.id ~= me then return true end
    end

    return false
end)
-- self_pulling: she is out on a pull (the engine's pull, Squads' pull phase, or her own pull line went out and she is not back at camp yet)
cond('self_pulling', nil, function(mob)
    if (try(function() return mob:getLocalVar('GOWN_PULL') end) or 0) ~= 0 then return true end
    if host ~= nil and host.pullPhase ~= nil and (try(host.pullPhase, H.real(mob)) or 0) ~= 0 then return true end
    local s = st(mob)
    if s.pullT == nil then return false end
    if os.time() - s.pullT > 60 then s.pullT = nil return false end
    return true
end)
-- pull_target_set: a clean mob is there to pull around the camp spot
cond('pull_target_set', nil, function(mob, ctx) return pullTarget(mob, ctx) ~= nil end)

-----------------------------------
-- actions
-----------------------------------
local function action(id, def) reg('actions', id, def) end

local FAM = {
    UTSUSEMI = { 'UTSUSEMI_NI', 'UTSUSEMI_ICHI' },
    KURAYAMI = { 'KURAYAMI_NI', 'KURAYAMI_ICHI' },
    HOJO = { 'HOJO_NI', 'HOJO_ICHI' },
    NINJUTSU = { 'KATON_SAN', 'KATON_NI', 'KATON_ICHI' },    -- San (75) first: the best she has learned
    ELEMENTAL_NI = { 'KATON_NI', 'HYOTON_NI', 'HUTON_NI', 'DOTON_NI', 'RAITON_NI', 'SUITON_NI' },
}
local CAST_TARGETS = { self = true, foe = true, foe_pull_target = true }

local function notePull(mob, row)
    if row.spec.target.rule == 'foe_pull_target' then st(mob).pullT = os.time() end
end

-- cast_family { family, pick }: best_known = the best of the family she has learned (Ni, else Ichi); wheel = the next element of the Ni wheel she
-- knows (Katon, Hyoton, Huton, Doton, Raiton, Suiton), one per cast. Only spells she has learned are ever tried (H.unlocked, H.castSpell).
action('cast_family', {
    targets = CAST_TARGETS,
    valid = function(a)
        if type(a.family) ~= 'string' or FAM[a.family] == nil then return 'family', 'family must be UTSUSEMI, KURAYAMI, HOJO, NINJUTSU or ELEMENTAL_NI' end
        if a.pick ~= nil and a.pick ~= 'best_known' and a.pick ~= 'wheel' then return 'pick', 'pick must be best_known or wheel' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        local names = FAM[a.family]
        if spec.target.rule ~= 'self' then row.offensive = true end
        row.run = function(mob, ctx)
            local t = targetOf(row, mob, ctx)
            if t == nil then return false end
            if a.pick == 'wheel' then
                local s = st(mob)
                for i = 0, #names - 1 do
                    local k = (s.wheel + i) % #names
                    local n = names[k + 1]
                    if H.unlocked(mob, 'spell', n) then
                        local ok = H.castSpell(mob, n, t) == true
                        if ok then s.wheel = (k + 1) % #names end
                        return ok
                    end
                end

                return false
            end

            for _, n in ipairs(names) do
                if H.unlocked(mob, 'spell', n) then
                    local ok = H.castSpell(mob, n, t) == true
                    if ok then notePull(mob, row) end
                    return ok
                end
            end

            return false
        end
    end,
})

-- use_ability { ability }: the job ability on the row's target (herself for a self row); learned at her real main or SUB level (H.useAbility)
action('use_ability', {
    targets = { self = true, foe = true, foe_extra_aggro = true },
    valid = function(a) return strArg(a, 'ability', true) end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local t = targetOf(row, mob, ctx)
            if t == nil then return false end
            return H.useAbility(mob, a.ability, t) == true
        end
    end,
})

-- weapon_skill { ws = 'BEST', skill = 'KATANA', ladder = { { NAME, skill level }, ... } }: the best weapon skill of the ladder at her skill (all of
-- them when the skill reads 0). The hate gate is the row's own condition (dd_weapon_skill_gate); the core's "the tank does not open a chain" holds.
action('weapon_skill', {
    targets = { foe = true },
    valid = function(a)
        if a.ws ~= 'BEST' then return 'ws', "ws must be 'BEST'" end
        if type(a.ladder) ~= 'table' or #a.ladder == 0 then return 'ladder', 'ladder is a list of { NAME, skill level }' end
        return strArg(a, 'skill')
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.offensive = true
        row.run = function(mob, ctx)
            local f = foeOf(ctx)
            if f == nil then return false end
            local lvl = try(function() return mob:getSkillLevel((XI.skill and XI.skill[a.skill or 'KATANA']) or 9) end) or 0
            local okSCo, SCo = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
            local ladder = okSCo and type(SCo) == 'table' and SCo.orderLadder ~= nil and SCo.orderLadder(mob, f, a.ladder) or a.ladder      -- an open chain: the highest chain level first
            for _, w in ipairs(ladder) do
                if (lvl == 0 or lvl >= w[2]) and H.weaponSkill(mob, w[1], f) then return true end
            end

            return false
        end
    end,
})

-- engage: engage the party's foe (a mate only; the player is never engaged). Target foe_of_tank (the DD assist line, 2026-11-22): the foe the
-- tank is engaged with, else the party's foe (gown_rows R.foeOfTank); that line is no walking row, so it is not held at a camp
action('engage', {
    targets = { foe = true, foe_of_tank = true },
    build = function(row, spec)
        local assist = spec ~= nil and spec.target ~= nil and spec.target.rule == 'foe_of_tank'
        row.moves = not assist
        row.run = function(mob, ctx)
            local f = foeOf(ctx)
            if assist then f = R.foeOfTank(mob, ctx, f) end
            if f == nil or ctx.isPlayer or H.isPC(mob) then return false end
            if type(H.busy) == 'function' and H.busy(mob) == true then return false end
            local cur = try(function() return mob:getTarget() end)
            if try(function() return mob:isEngaged() end) and sameEnt(cur, f) then return false end
            if H.engage(mob, f) ~= true then return false end
            H.say(string.format('%s engages %s (row %s)', nameOf(mob), nameOf(f), row.id))
            return true
        end
    end,
})

-- move_to { yalms }: camp_spot = walk to the Squads camp spot when farther than `yalms` from it; foe_pull_target = walk to the point `yalms` in
-- front of the pull target (its facing, the rot byte: 256 units a turn, goal T + X * (cos t, -sin t)). A mate only; one path order every 3 s.
action('move_to', {
    targets = { camp_spot = true, foe_pull_target = true },
    valid = function(a) return numArg(a, 'yalms') end,
    build = function(row, spec)
        row.moves = true
        local a, rule = spec.action.args, spec.target.rule
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local p = try(function() return mob:getPos() end)
            if p == nil then return false end
            local y = val(mob, row, a.yalms) or 3
            local dest, tol
            if rule == 'camp_spot' then
                dest, tol = campSpot(mob), y
            else
                local m = pullTarget(mob, ctx)
                local mp = m ~= nil and try(function() return m:getPos() end) or nil
                if mp ~= nil then
                    local t = (mp.rot or 0) * 2 * math.pi / 256
                    dest, tol = { x = mp.x + y * math.cos(t), y = mp.y, z = mp.z - y * math.sin(t) }, 1
                end
            end

            if dest == nil then return false end
            local s = st(mob)
            if H.flat(p, dest) <= tol then
                if rule == 'camp_spot' then s.pullT = nil end
                return false
            end

            if type(H.busy) == 'function' and H.busy(mob) == true then return false end
            local now = os.time()
            if s.walkT ~= nil and s.walkFor == rule and now - s.walkT < 3 then return true end
            s.walkT, s.walkFor = now, rule
            mob:setLocalVar('GOWN_PATHING', 1)
            local ok = try(function() mob:pathTo(dest.x, p.y or 0, dest.z) return true end)
            if ok ~= true then return false end
            H.say(string.format('%s walks (move_to %s) to %.0f,%.0f (row %s)', nameOf(mob), rule, dest.x, dest.z, row.id))
            return true
        end
    end,
})

return V
