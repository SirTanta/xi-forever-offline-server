-----------------------------------
-- Gambits Revamped: RDM job pack, the vocabulary the Red Mage rows need that gown_rows.lua (the Core) does not have.
-- Every id below follows the closed vocabulary (tools/presets/vocab_ids.json) and is PRIVATE to the Red Mage: it is registered through `reg`, which
-- never shadows an id the Core defines (R.coreIds) and fills V.vocab, the overlay R.tiers looks up while it builds the RDM rows. Another job may
-- give the same id another meaning (hp_below, cast_spell, use_ability ...) without a clash.
--
-- Targets    ally_any, ally_melee, ally_lowest_hp, ally_lowest_mp { jobs }, foe_party_target, foe_extra_unclaimed, foe_pull_target, camp_spot
-- Conditions hp_below, mp_below, missing_status, has_status, hit_since_last (these five are about the row's target: true when any candidate
--            passes; the action then takes the first candidate that passes all of them), fight_on, foe_exists, ko_count_at_least,
--            allies_hp_below, heal_needed, in_town, self_pulling, pull_target_set
-- Actions    cast_spell, cast_family (CURE smallest_covering, best_known), use_ability, move_to (walk to the camp spot), eat_food (the Core's)
--            every action may carry args.guard (conditions that must hold) and args.with (per candidate conditions): the tests the old rows kept in `when`
--
-- Nothing in here is a behavior of its own: every action runs inside a row and goes through H.castSpell / H.useAbility (real level and sub level,
-- the recast ledger, the busy rule, the hold gates, the log line with the row id). The human player is never moved: move_to refuses a PC.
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
local function isAlive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function isMobEnt(e) return e ~= nil and try(function() return e:isMob() end) == true end
local function zoneOf(e) return try(function() return e:getZoneID() end) end

-- per mate state: S[mateId] = { hits = { ['targetId:act'] = { t, hp } }, pullT, walkT }
local S = {}
local function st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = { hits = {} }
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

-- an effect by name; ERASABLE is the set of effects Erase takes off
local ERASABLE = { 'PARALYSIS', 'SLOW', 'POISON', 'BLINDNESS', 'SILENCE', 'BIND', 'WEIGHT', 'ADDLE', 'DISEASE', 'PLAGUE', 'CURSE_I', 'ELEGY', 'DIA', 'BIO' }
local function has(e, name)
    if name == 'ERASABLE' then
        for _, n in ipairs(ERASABLE) do
            if try(function() return H.hasEffect(e, n) end) == true then return true end
        end

        return false
    end

    return try(function() return H.hasEffect(e, name) end) == true
end

-----------------------------------
-- candidates of a target rule, in the order the action tries them
-----------------------------------
local MELEE = H.ROLE.front      -- the front line, the Corsair in it (design decision 1; gown_common.lua H.ROLE, docs/ENGINE_CONSOLIDATION_NOTES.md)

local function everyone(mob, ctx)
    local out, zone = {}, zoneOf(mob)
    for _, e in ipairs((ctx ~= nil and ctx.list) or H.party(mob)) do
        if isAlive(e) and zoneOf(e) == zone then out[#out + 1] = e end
    end

    return out
end

-- stable sort by a number (the party order breaks ties)
local function sorted(list, key)
    local keyed = {}
    for i, e in ipairs(list) do keyed[i] = { e = e, k = key(e), i = i } end
    table.sort(keyed, function(a, b)
        if a.k ~= b.k then return a.k < b.k end
        return a.i < b.i
    end)

    local out = {}
    for i, x in ipairs(keyed) do out[i] = x.e end
    return out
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

local CAND = {}
CAND.self = function(mob) return { mob } end
CAND.ally_tank = function(mob) local t = H.findByJobs(mob, H.TANK_JOBS) return t and { t } or {} end
CAND.ally_healer = function(mob) local t = H.findByJobs(mob, H.HEALER_JOBS) return t and { t } or {} end
CAND.ally_caster = function(mob) return R.targets.ally_caster.who(mob) end
CAND.ally_any = function(mob, ctx) return everyone(mob, ctx) end
CAND.ally_melee = function(mob, ctx)
    local out = {}
    for _, e in ipairs(everyone(mob, ctx)) do
        if idOf(e) ~= idOf(mob) and MELEE[try(function() return e:getMainJob() end) or 0] then out[#out + 1] = e end
    end

    return out
end
CAND.ally_lowest_hp = function(mob, ctx) return sorted(everyone(mob, ctx), function(e) return H.hpp(e) end) end
-- (design decision 3) an ally MP line: the healer first, then the tank, then the other mages (H.mpOrder: lowest MP first inside each). The row's
-- `jobs` list names who else is a candidate; the party's tank is one whenever she has an MP pool (PLD, RUN, DRK), listed or not.
CAND.ally_lowest_mp = function(mob, ctx, a)
    local want = {}
    for _, n in ipairs(a.jobs or {}) do
        if H.JOB[n] ~= nil then want[H.JOB[n]] = true end
    end

    local out = {}
    for _, e in ipairs(everyone(mob, ctx)) do
        local j = try(function() return e:getMainJob() end) or 0
        local tankWithMp = H.ROLE.has('tank', j) and (try(function() return e:getMaxMP() end) or 0) > 0
        if next(want) == nil or want[j] or tankWithMp then out[#out + 1] = e end
    end

    return H.mpOrder(out)
end
CAND.foe = function(mob, ctx)
    local f = ctx ~= nil and ctx.foe or nil
    if isAlive(f) then return { f } end
    return {}
end
CAND.foe_party_target = CAND.foe
-- a foe some member fights that is not the party target (this server has no claim reading: what the members target, mobs only)
CAND.foe_extra_unclaimed = function(mob, ctx)
    local out, seen = {}, {}
    local pid = ctx ~= nil and idOf(ctx.foe) or nil
    for _, e in ipairs((ctx ~= nil and ctx.list) or {}) do
        local m = try(function() return e:getTarget() end)
        local id = idOf(m)
        if id ~= nil and id ~= pid and not seen[id] and isMobEnt(m) and isAlive(m) then
            seen[id] = true
            out[#out + 1] = m
        end
    end

    return out
end
CAND.foe_pull_target = function(mob, ctx)
    local m = pullTarget(mob, ctx)
    return m ~= nil and { m } or {}
end

local function cands(mob, ctx, tgt)
    local f = CAND[tgt.rule]
    return f ~= nil and f(mob, ctx, tgt.args or {}) or {}
end

-----------------------------------
-- registration: private to this job (V.vocab), never over a Core id; the shared registry slot is only taken when free
-----------------------------------
V.vocab = { targets = {}, actions = {}, conditions = {} }
local CORE = R.coreIds()
-- guard (2026-11-22, the condense proposal): an action may carry conditions the old rows kept in their `when` list. The row's left half is then
-- Target + ONE condition and the rest lives with the action: args.guard = { { cond, args, neg }, ... }  all must hold before the action runs.
local function guardsPass(mob, ctx, list, row)
    for _, g in ipairs(list) do
        local def = V.vocab.conditions[g.cond] or R.conditions[g.cond]
        if def == nil then return false end
        local yes = def.fn(mob, ctx, g.args or {}, row) and true or false
        if yes == (g.neg == true) then return false end
    end

    return true
end

local function reg(kind, id, def)
    if CORE[kind][id] then return end
    if kind == 'actions' and def.build ~= nil then
        local build = def.build
        def.build = function(row, spec, target)
            build(row, spec, target)
            local g = spec.action.args ~= nil and spec.action.args.guard or nil
            if type(g) == 'table' and row.run ~= nil then
                local inner = row.run
                row.run = function(mob, ctx)
                    if not guardsPass(mob, ctx, g, row) then return false end
                    return inner(mob, ctx)
                end
            end
        end
    end

    V.vocab[kind][id] = def
    if R[kind][id] == nil then R[kind][id] = def end
end

for _, id in ipairs({ 'ally_any', 'ally_melee', 'ally_lowest_hp', 'ally_lowest_mp', 'foe_party_target', 'foe_extra_unclaimed', 'foe_pull_target' }) do
    reg('targets', id, { list = true, who = function(mob, ctx, foe, args)
        return CAND[id](mob, ctx or { foe = foe }, args or {})
    end })
end

reg('targets', 'camp_spot', { who = function(mob) return campSpot(mob) end })

-----------------------------------
-- conditions: fn(mob, ctx, args, row)
-----------------------------------
local BOUND = {}      -- conditions about the row's target: test(mob, ctx, args, entity, row)

local function bound(id, valid, test)
    BOUND[id] = test
    reg('conditions', id, { valid = valid, fn = function(mob, ctx, a, row)
        for _, e in ipairs(cands(mob, ctx, row.spec.target)) do
            if test(mob, ctx, a, e, row) then return true end
        end

        return false
    end })
end

local function plain(id, valid, fn) reg('conditions', id, { valid = valid, fn = fn }) end

local function needN(a) return numArg(a, 'n', true) end
local function needEffect(a) return strArg(a, 'effect', true) end

-- hp_below { n } / mp_below { n }: the target is under n percent
-- (design decisions 2 and 3) the ONE percent test (H.pctCond): the candidate is the subject, no default of its own (n is needed)
local HP_BELOW, MP_BELOW = H.pctCond({ stat = 'hp', op = 'below' }), H.pctCond({ stat = 'mp', op = 'below' })
bound('hp_below', needN, function(mob, ctx, a, e, row) return HP_BELOW(mob, row, a, e) end)
bound('mp_below', needN, function(mob, ctx, a, e, row) return MP_BELOW(mob, row, a, e) end)
-- missing_status { effect } / has_status { effect }: the target lacks / has the effect (ERASABLE = anything Erase takes off)
bound('missing_status', needEffect, function(mob, ctx, a, e) return not has(e, a.effect) end)
bound('has_status', needEffect, function(mob, ctx, a, e) return has(e, a.effect) end)
-- hit_since_last { act, gap }: no `act` of mine went to this target yet, or it was hit again since (HP under what it had then), or `gap` s passed
bound('hit_since_last',
    function(a)
        local k, why = strArg(a, 'act')
        if k then return k, why end
        return numArg(a, 'gap')
    end,
    function(mob, ctx, a, e, row)
        local rec = st(mob).hits[tostring(idOf(e)) .. ':' .. (a.act or '')]
        if rec == nil then return true end
        return os.time() - rec.t >= (val(mob, row, a.gap) or 4) or H.hpp(e) < rec.hp
    end)

-- fight_on: the party is fighting
plain('fight_on', nil, function(mob, ctx) return H.fighting(ctx) == true end)
-- foe_exists { kind }: the party has a foe (kind = 'extra_unclaimed': a second foe a member fights)
plain('foe_exists',
    function(a)
        if a.kind ~= nil and a.kind ~= 'extra_unclaimed' then return 'kind', "kind must be 'extra_unclaimed' or left out" end
    end,
    function(mob, ctx, a)
        if a.kind == 'extra_unclaimed' then return #CAND.foe_extra_unclaimed(mob, ctx) > 0 end
        return #CAND.foe(mob, ctx) > 0
    end)
-- ko_count_at_least { n }: n or more members are KO
plain('ko_count_at_least', needN, function(mob, ctx, a, row)
    local n = 0
    for _, e in ipairs(H.party(mob)) do
        if not isAlive(e) then n = n + 1 end
    end

    return n >= val(mob, row, a.n)
end)
-- allies_hp_below { n, count }: `count` or more living members are under n percent HP
plain('allies_hp_below',
    function(a)
        local k, why = numArg(a, 'n', true)
        if k then return k, why end
        return numArg(a, 'count', true)
    end,
    function(mob, ctx, a, row)
        local n, under = 0, val(mob, row, a.n)
        for _, e in ipairs(everyone(mob, ctx)) do
            if H.hpp(e) < under then n = n + 1 end
        end

        return n >= val(mob, row, a.count)
    end)
-- heal_needed { hp, ko }: `ko` or more members are KO, or one is under hp percent: the reason Convert exists (built into the Convert line)
plain('heal_needed', nil, function(mob, ctx, a, row)
    local ko = 0
    for _, e in ipairs(H.party(mob)) do
        if not isAlive(e) then ko = ko + 1 end
    end

    if ko >= (val(mob, row, a.ko) or 1) then return true end
    local under = val(mob, row, a.hp) or 25
    for _, e in ipairs(everyone(mob, ctx)) do
        if H.hpp(e) < under then return true end
    end

    return false
end)
-- convert_safe { hp }: Convert swaps HP and MP (job_utils/red_mage.lua: HP becomes the MP she has now, MP the HP), so it is only safe from a full pool and
-- with MP to swap: her HP is at least hp percent, and she has MP at all (the ability refuses at MP 0 and the row would retry every tick)
plain('convert_safe', nil, function(mob, ctx, a, row)
    local mp = try(function() return mob:getMP() end)
    if type(mp) ~= 'number' or mp <= 0 then return false end
    return H.hpp(mob) >= (val(mob, row, a.hp) or 75)
end)
plain('in_town', nil, function(mob) return H.inTown(mob) == true end)
-- self_pulling: she is out on a pull (the engine's pull, Squads' pull phase, or her own pull line went out and she is not back at camp yet)
plain('self_pulling', nil, function(mob, ctx)
    if (try(function() return mob:getLocalVar('GOWN_PULL') end) or 0) ~= 0 then return true end
    if host ~= nil and host.pullPhase ~= nil and (try(host.pullPhase, H.real(mob)) or 0) ~= 0 then return true end
    local s = st(mob)
    if s.pullT == nil then return false end
    if os.time() - s.pullT > 60 then s.pullT = nil return false end
    return true
end)
plain('pull_target_set', nil, function(mob, ctx) return pullTarget(mob, ctx) ~= nil end)

-----------------------------------
-- actions
-----------------------------------
-- the target conditions of a row: its `when` list plus the per candidate ones its action carries (args.with, the proposal's "built in" tests)
local function condsOf(row)
    local out = {}
    for _, c in ipairs(row.spec.when or {}) do out[#out + 1] = c end
    local w = row.spec.action ~= nil and row.spec.action.args ~= nil and row.spec.action.args.with or nil
    if type(w) == 'table' then
        for _, c in ipairs(w) do out[#out + 1] = c end
    end

    return out
end

-- every candidate of the row's target that passes every target condition of the row, in the order the target gives them
-- ( C1: the actions below used to take only the FIRST one: when that ally was out of her reach (20 yalms) the cast was refused and the row ended, so the
-- next ally who lacked Protect, or who was hurt, was never tried while the first one stood out of range)
local function picks(mob, ctx, row)
    local conds = condsOf(row)
    local out = {}
    for _, e in ipairs(cands(mob, ctx, row.spec.target)) do
        local ok = true
        for _, c in ipairs(conds) do
            local test = BOUND[c.cond]
            if test ~= nil and not CORE.conditions[c.cond] then
                local y = test(mob, ctx, c.args or {}, e, row) and true or false
                if y == (c.neg == true) then ok = false break end
            end
        end

        if ok then out[#out + 1] = e end
    end

    return out
end

-- the first of them
local function pick(mob, ctx, row) return picks(mob, ctx, row)[1] end

local function noteHit(mob, row, e)
    for _, c in ipairs(condsOf(row)) do
        if c.cond == 'hit_since_last' then
            st(mob).hits[tostring(idOf(e)) .. ':' .. ((c.args or {}).act or '')] = { t = os.time(), hp = H.hpp(e) }
        end
    end
end

local function notePull(mob, row)
    if row.spec.target.rule == 'foe_pull_target' then st(mob).pullT = os.time() end
end

local TARGETS = { self = true, ally_tank = true, ally_healer = true, ally_caster = true, ally_any = true, ally_melee = true, ally_lowest_hp = true,
                  ally_lowest_mp = true, foe = true, foe_party_target = true, foe_extra_unclaimed = true, foe_pull_target = true }

-- cast_spell { spell } or { spells = { 'BEST', 'NEXT', ... } }: the spell (or the first of the list she has learned and can cast now: strongest first, a tier she
-- cannot afford or does not have yet falls to the next) on the first target that passes the row's target conditions
reg('actions', 'cast_spell', {
    targets = TARGETS,
    valid = function(a)
        if a.spells ~= nil then
            if type(a.spells) ~= 'table' or #a.spells == 0 then return 'spells', 'spells is a list of spell names' end
            return nil
        end

        return strArg(a, 'spell', true)
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            for _, e in ipairs(picks(mob, ctx, row)) do
                for _, sp in ipairs(a.spells or { a.spell }) do
                    if (a.spells == nil or H.unlocked(mob, 'spell', sp)) and H.castSpell(mob, sp, e) == true then
                        noteHit(mob, row, e)
                        notePull(mob, row)
                        return true
                    end
                end
            end

            return false
        end
    end,
})

-- cast_family { family, pick, cap }
--   pick smallest_covering   the smallest tier she knows (up to cap) that covers the target's missing HP, then down (CURE, CURAGA)
--   pick best_known          the highest tier she knows (up to cap), then down
local FAM = { CURE = { 'CURE', 'CURE_II', 'CURE_III', 'CURE_IV', 'CURE_V' }, CURAGA = { 'CURAGA', 'CURAGA_II', 'CURAGA_III', 'CURAGA_IV' },
              SLEEP = { 'SLEEP', 'SLEEP_II' },
              -- ( C1) the tiers of a single-target buff: she casts the best one she has learned (RDM: Protect I 7, II 27, III 47, IV 63; Shell I 17, II 37, III 57, IV 68)
              PROTECT = { 'PROTECT', 'PROTECT_II', 'PROTECT_III', 'PROTECT_IV' }, SHELL = { 'SHELL', 'SHELL_II', 'SHELL_III', 'SHELL_IV' } }
local HEAL = { CURE = { 30, 90, 180, 350, 550 }, CURAGA = { 60, 130, 270, 450 } }     -- estimates of what each tier restores

reg('actions', 'cast_family', {
    targets = TARGETS,
    valid = function(a)
        if type(a.family) ~= 'string' or FAM[a.family] == nil then return 'family', 'family must be CURE, CURAGA, SLEEP, PROTECT or SHELL' end
        if a.pick ~= nil and a.pick ~= 'smallest_covering' and a.pick ~= 'best_known' then return 'pick', 'pick must be smallest_covering or best_known' end
        if a.cap ~= nil and type(a.cap) ~= 'number' then return 'cap', 'cap must be a number' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local names, heal = FAM[a.family], HEAL[a.family]
            local cap = math.min(a.cap or #names, #names)
            local known = {}
            for i = 1, cap do
                if H.unlocked(mob, 'spell', names[i]) then known[#known + 1] = i end
            end

            if #known == 0 then return false end
            -- every candidate in turn (a failed cast, out of reach or not enough MP, falls through to the next ally: C1)
            for _, e in ipairs(picks(mob, ctx, row)) do
                local start = #known
                if a.pick == 'smallest_covering' and heal ~= nil then
                    local missing = (try(function() return e:getMaxHP() end) or 0) * (100 - H.hpp(e)) / 100
                    for k, i in ipairs(known) do
                        if heal[i] >= missing then start = k break end
                    end
                end

                for k = start, 1, -1 do
                    if H.castSpell(mob, names[known[k]], e) == true then
                        noteHit(mob, row, e)
                        return true
                    end
                end
            end

            return false
        end
    end,
})

-- use_ability { ability }: the job ability on the first target that passes the row's target conditions (herself for a self row)
reg('actions', 'use_ability', {
    targets = TARGETS,
    valid = function(a) return strArg(a, 'ability', true) end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local e = pick(mob, ctx, row)
            if e == nil then return false end
            -- args.cool: seconds between two tries of this ability, a refused try included (an ability that cannot go off is not asked again every tick)
            if a.cool ~= nil then
                local s = st(mob)
                s.cool = s.cool or {}
                local last = s.cool[a.ability]
                if last ~= nil and os.time() - last < a.cool then return false end
                s.cool[a.ability] = os.time()
            end

            return H.useAbility(mob, a.ability, e) == true
        end
    end,
})

-- move_to { yalms }: walk to the Squads camp spot when farther than `yalms` from it (a mate only; the player is never moved). One path order
-- every 3 s at most; arriving ends her own pull (self_pulling).
reg('actions', 'move_to', {
    targets = { camp_spot = true },
    valid = function(a) return numArg(a, 'yalms') end,
    build = function(row, spec)
        row.moves = true
        local a = spec.action.args
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local spot = campSpot(mob)
            local p = try(function() return mob:getPos() end)
            if spot == nil or p == nil then return false end
            local s = st(mob)
            if H.flat(p, spot) <= (val(mob, row, a.yalms) or 3) then
                s.pullT = nil
                return false
            end

            if type(H.busy) == 'function' and H.busy(mob) == true then return false end
            local now = os.time()
            if s.walkT ~= nil and now - s.walkT < 3 then return true end
            s.walkT = now
            mob:setLocalVar('GOWN_PATHING', 1)
            local ok = try(function() mob:pathTo(spot.x, p.y or 0, spot.z) return true end)
            if ok ~= true then return false end
            H.say(string.format('%s walks (move_to camp_spot) to %.0f,%.0f (row %s)', tostring(try(function() return mob:getPacketName() end) or '?'),
                spot.x, spot.z, row.id))
            return true
        end
    end,
})

return V
