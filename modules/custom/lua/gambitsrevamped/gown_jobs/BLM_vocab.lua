-----------------------------------
-- Gambits Revamped: the vocabulary ids the Black Mage rows need that Core (gown_rows.lua) does not have yet. They are the catalog ids
-- (tools/presets/vocab_ids.json, presets/catalog-text/BLM_<Tier>.gambit.txt) written as evaluators in the same shape as the Core ones:
--   targets     fn who(mob, ctx, foe, targetArgs) -> an entity, a list of entities, or nil
--   conditions  fn(mob, ctx, args, row) -> boolean (neg = true flips it); `valid` returns nil or (field, why)
--   actions     targets = { [rule] = true }, valid, build(row, spec, targetDef) sets row.run
-- Nothing here is a behavior of its own: a row names the id and its arguments, this file only says how to evaluate or run it. An id Core defines
-- later wins (an id is only registered when the table has none). Not in a Core file on purpose (BLM branch rule: Core is not edited here).
-- The list of what was added is V.added, and docs/GAMBIT_VOCABULARY_ADDITIONS.md names the ids Core should adopt.
-- Settings: a condition or action takes `key` + `default` (setting name, default value) like the Core ones; the key must be one `!gown set` accepts.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local os = os
local host = H.host

local V = { added = { targets = {}, conditions = {}, actions = {} } }

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

-- The PLAYER-LIST overlay (V.pc_vocab): the words the player's own rows (PC_ROWS, the rows the client reads) need, in the CLIENT's meaning.
-- The mate vocabulary above is the server's: `mp_above` there means "the row's TARGET's MP" (a drain gate on the foe). The client
-- (gr_player.lua:913) reads the CASTER's own MP for mp_above / mp_below and takes no `who` at all, and its cast_spell names a best-first
-- `spells` ladder where the mate rows name one `spell`. The shared registry keeps whoever registered FIRST, and the White Mage loads
-- before the Black Mage (gambits_own.lua JOB_ORDER), so the White Mage's single-spell cast_spell and the Black Mage's target-MP mp_above are
-- what a PC row meets there. The party run's PC-lane stand-in (tests/realtest/conformance/lib_pc_proxy.lua) builds the player's own rows
-- through this overlay instead, so the stand-in evaluates the row the way the player does.
V.pc_vocab = { targets = {}, actions = {}, conditions = {} }

local function register(kind, id, def)
    if R[kind][id] ~= nil then return end            -- Core has it: Core's wins
    R[kind][id] = def
    V.added[kind][#V.added[kind] + 1] = id
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function isAlive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function isMobEnt(e) return e ~= nil and try(function() return e:isMob() end) == true end
local function zoneOf(e) return try(function() return e:getZoneID() end) end
local function isList(t) return type(t) == 'table' and t.getPos == nil and t.getID == nil end

-- argument checks (nil = fine, else field, why)
local function optNum(a, k) if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function optStr(a, k) if a[k] ~= nil and type(a[k]) ~= 'string' then return k, k .. ' must be a string' end end
local function needStr(a, k) if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end end
local function needNum(a, k) if type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function first(...)
    for _, f in ipairs({ ... }) do
        local k, why = f()
        if k then return k, why end
    end
end

-- the ONE settings rule (H.limit, design decision 3): the live setting, the row's own key ('@setting' is a key too), n, default, the word's default
local function limit(mob, row, a, default) return H.limit(mob, row, a, default) end

-- an effect by name; ERASABLE is the set of effects Erase takes off
local ERASABLE = { 'PARALYSIS', 'SLOW', 'POISON', 'BLINDNESS', 'SILENCE', 'BIND', 'WEIGHT', 'ADDLE', 'DISEASE', 'PLAGUE', 'CURSE_I' }
local function hasEffect(e, name)
    if name == 'ERASABLE' then
        for _, n in ipairs(ERASABLE) do
            if try(function() return H.hasEffect(e, n) end) == true then return true end
        end

        return false
    end

    return try(function() return H.hasEffect(e, name) end) == true
end

-----------------------------------
-- targets
-----------------------------------
local function koList(mob)
    local out, zone = {}, zoneOf(mob)
    for _, e in ipairs(H.party(mob)) do
        if try(function() return e:isDead() end) == true and zoneOf(e) == zone then out[#out + 1] = e end
    end

    return out
end

-- the foes the party fights, the party target first: the party target, then what each member targets (mobs only)
local function foeList(mob, ctx)
    local out, seen = {}, {}
    local function add(m)
        local id = idOf(m)
        if id ~= nil and not seen[id] and isMobEnt(m) and isAlive(m) then seen[id] = true out[#out + 1] = m end
    end

    add(ctx.foe)
    for _, e in ipairs(ctx.list or {}) do add(try(function() return e:getTarget() end)) end
    return out
end

-- the party target, as the catalog names it (Core's `foe` is the same entity)
register('targets', 'foe_party_target', { who = function(mob, ctx, foe) return foe end })
-- foe_any: the party target (a row that casts an area spell on it)
register('targets', 'foe_any', { who = function(mob, ctx, foe) return foe end })
-- a foe some member fights that is not the party target. `lacking` (target args) = effects the foe must not have (it is not already asleep ...).
-- This server has no claim reading, so foe_extra_unclaimed and foe_extra_aggro are the same list.
local function extraFoes(mob, ctx, foe, targs)
    local out = {}
    local pid = idOf(foe)
    for _, m in ipairs(foeList(mob, ctx)) do
        if idOf(m) ~= pid then
            local skip = false
            for _, eff in ipairs(targs and targs.lacking or {}) do
                if hasEffect(m, eff) then skip = true end
            end

            if not skip then out[#out + 1] = m end
        end
    end

    return out
end

register('targets', 'foe_extra_aggro', { who = extraFoes })
register('targets', 'foe_extra_unclaimed', { who = extraFoes })

-- the living member with the lowest HP percent
register('targets', 'ally_lowest_hp', { who = function(mob, ctx)
    local best, bestP
    for _, e in ipairs(ctx.list or {}) do
        if isAlive(e) and zoneOf(e) == zoneOf(mob) then
            local p = H.hpp(e)
            if bestP == nil or p < bestP then best, bestP = e, p end
        end
    end

    return best
end })

-- every living member (a condition asks about any of them, an action takes the first that fits)
register('targets', 'ally_any', { who = function(mob, ctx)
    local out = {}
    for _, e in ipairs(ctx.list or {}) do
        if isAlive(e) and zoneOf(e) == zoneOf(mob) then out[#out + 1] = e end
    end

    return out
end })

-- ally_ko: the core's target (gown_rows.lua, H.koTargets: design decision 4). The Black Mage is no healer, so she is the backup raiser: while a living
-- healer (WHM, SCH, RDM) stands she only takes a KO'd healer; the healers first. Her own copy (players only, WHM-only backup) is gone.

-- the members within 10 yalms of her (herself included): an area spell cast on herself reaches them. The action casts on herself.
register('targets', 'party_area', { area = true, who = function(mob, ctx)
    local out = {}
    for _, e in ipairs(ctx.list or {}) do
        if isAlive(e) and (idOf(e) == idOf(mob) or (zoneOf(e) == zoneOf(mob) and (try(function() return mob:checkDistance(e) end) or 99) <= 10)) then
            out[#out + 1] = e
        end
    end

    return out
end })

-- the pull target: the nearest clean mob within the camp range of the Squads camp spot (the engine's own pull finder, H.pullTarget)
register('targets', 'foe_pull_target', { who = function(mob, ctx)
    if host == nil or host.campSpot == nil then return nil end
    local spot = try(host.campSpot, H.real(mob))
    if spot == nil or H.pullTarget == nil then return nil end
    return try(H.campPull, mob, spot)      -- gown_common.lua: the camp's pull target, H.CAMP_DEF range/links/level band (it had its own literals)
end })

-- what a row's target rule names this tick, as a list of entities
local function targetsOf(mob, ctx, row)
    local tg = row.spec ~= nil and row.spec.target or { rule = 'self' }
    local def = R.targets[tg.rule]
    if def == nil then return {}, nil end
    local t = def.who(mob, ctx, ctx.foe, tg.args)
    if t == nil then return {}, def end
    if isList(t) then return t, def end
    return { t }, def
end

-- the entities a condition looks at: args.who = 'self' for herself, else the row's target
local function subjects(mob, ctx, row, a)
    if a.who == 'self' then return { mob } end
    local t = targetsOf(mob, ctx, row)
    return t
end

-----------------------------------
-- conditions
-----------------------------------
-- n is a number, or '@setting' (the player list's spelling of a row key)
local function optLimit(a) if type(a.n) == 'string' and a.n:sub(1, 1) == '@' and #a.n > 1 then return end return optNum(a, 'n') end
local limitValid = function(a) return first(function() return optLimit(a) end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end

-- Read the foe's actual holder now, rather than trusting a cached hate sample.
local function otherHolds(mob, foe)
    local holder = idOf(try(function() return foe:getTarget() end))
    return holder ~= nil and holder ~= idOf(mob)
end

register('conditions', 'self_mp_at_least', { valid = limitValid, fn = function(mob, ctx, a, row)
    local mp = try(function() return mob:getMPP() end)
    return type(mp) == 'number' and mp >= limit(mob, row, a, 40)
end })

register('conditions', 'convert_safe', { fn = function(mob, ctx)
    if not H.unlocked(mob, 'ability', 'CONVERT') or H.fighting(ctx) then return false end
    if try(function() return mob:getMP() > 0 end) ~= true then return false end
    -- A quiet party with a target selected nearby is not a safe place to swap HP.
    local master = try(function() return mob:getMaster() end)
    if master == nil then return false end
    local ok, target = pcall(function() return master:getTarget() end)
    if not ok then return false end
    return target == nil or (try(function() return mob:checkDistance(target) > 20 end) == true)
end })

-- ko_count_at_least { n | key, default }: that many members are KO'd (in her zone)
register('conditions', 'ko_count_at_least', { valid = limitValid, fn = function(mob, ctx, a, row)
    return #koList(mob) >= limit(mob, row, a, 2)
end })

-- hp_below / mp_below / mp_above { n | key, default, who, inclusive }: the target's (or any listed target's) HP / MP percent is under / over n: the ONE
-- percent test (H.pctCond, design decisions 2 and 3), the word's default 50. The subject is the row's TARGET (mp_above on the foe: a drain gate);
-- who = 'self' is herself. A list of allies is tried healer first, then tank, then the other mages (H.mpOrder).
local function pctWord(spec)
    local test = H.pctCond(spec)
    return { valid = limitValid, fn = function(mob, ctx, a, row)
        local list = subjects(mob, ctx, row, a)
        if spec.stat == 'mp' then list = H.mpOrder(list) end
        for _, e in ipairs(list) do
            if isAlive(e) and test(mob, row, a, e) then return true end
        end

        return false
    end }
end
register('conditions', 'hp_below', pctWord({ stat = 'hp', op = 'below', default = 50 }))
register('conditions', 'mp_below', pctWord({ stat = 'mp', op = 'below', default = 50 }))
register('conditions', 'mp_above', pctWord({ stat = 'mp', op = 'above', default = 50 }))

-- foe_has_mp: the row's target HAS MP to drain. The foe's max and current MP are above 0: a Dummy, a beast or a drained foe has
-- no MP, so an MP drain on it does nothing but still costs the cast, the MP and the recast. A foe whose MP cannot be read counts as one that
-- has MP (the cast goes): H.foeWithoutMp is false for an unreadable foe. No target means no foe to drain.
register('conditions', 'foe_has_mp', { fn = function(mob, ctx, a, row)
    for _, e in ipairs(subjects(mob, ctx, row, a)) do
        if isAlive(e) and not H.foeWithoutMp(e) then return true end
    end

    return false
end })

-- missing_status { effect, who }: the target (any of a list: a member in a party area) lacks the effect
register('conditions', 'missing_status', { valid = function(a) return first(function() return needStr(a, 'effect') end, function() return optStr(a, 'who') end) end,
    fn = function(mob, ctx, a, row)
        for _, e in ipairs(subjects(mob, ctx, row, a)) do
            if isAlive(e) and not hasEffect(e, a.effect) then return true end
        end

        return false
    end })

-- has_status { effect, who }: the target (any of a list) has the effect. ERASABLE = any effect Erase takes off
register('conditions', 'has_status', { valid = function(a) return first(function() return needStr(a, 'effect') end, function() return optStr(a, 'who') end) end,
    fn = function(mob, ctx, a, row)
        for _, e in ipairs(subjects(mob, ctx, row, a)) do
            if isAlive(e) and hasEffect(e, a.effect) then return true end
        end

        return false
    end })

-- foes_at_least { n }: the party fights that many foes (the party target and what the members target)
register('conditions', 'foes_at_least', { valid = function(a) return needNum(a, 'n') end, fn = function(mob, ctx, a)
    return #foeList(mob, ctx) >= a.n
end })

-- foe_readying: the party target is readying a move or casting a spell (R.foeDoing, gown_rows.lua).
register('conditions', 'foe_readying', { fn = function(mob, ctx) return R.foeDoing(ctx.foe) ~= nil end })

register('conditions', 'healer_exists', { fn = function(mob) return H.healerOf(mob) ~= nil end })

-- ally_down: the row's target rule (ally_ko) names a KO'd player this mate may raise
register('conditions', 'ally_down', { fn = function(mob, ctx, a, row) return #targetsOf(mob, ctx, row) > 0 end })

-- party_has_job { job, within }: a living member of that main job is in her zone (not herself). With `within` (yalms) only one that close to her counts:
-- BLM-4, a WHM mate who is out of range does not cover the party.
register('conditions', 'party_has_job', { valid = function(a) return first(function() return needStr(a, 'job') end, function() return optNum(a, 'within') end) end, fn = function(mob, ctx, a)
    local want = H.JOB[a.job:upper()]
    if want == nil then return false end
    for _, e in ipairs(H.party(mob)) do
        if idOf(e) ~= idOf(mob) and isAlive(e) and zoneOf(e) == zoneOf(mob) and try(function() return e:getMainJob() end) == want
            and (a.within == nil or try(function() return mob:checkDistance(e) end) <= a.within) then
            return true
        end
    end

    return false
end })

-- foe_hp_phase { lo, hi | hi_key + hi }: the party target's HP percent is in [lo, hi]. hi_key = the setting for the upper end (the burst's `hi`).
register('conditions', 'foe_hp_phase', {
    valid = function(a) return first(function() return needNum(a, 'lo') end, function() return optNum(a, 'hi') end, function() return optStr(a, 'hi_key') end) end,
    fn = function(mob, ctx, a, row)
        local foe = ctx.foe
        if foe == nil or not isAlive(foe) then return false end
        local hi = a.hi_key ~= nil and H.opt(mob, row, a.hi_key, a.hi or 50) or a.hi or 100
        local p = H.hpp(foe)
        return p >= a.lo and p <= hi
    end })

-- self_pulling: this mate is out on a pull (Gambits' own pull phase or Squads')
register('conditions', 'self_pulling', { fn = function(mob)
    if (try(function() return mob:getLocalVar('GOWN_PULL') end) or 0) ~= 0 then return true end
    if host == nil or host.campState == nil then return false end
    local _, pull = host.campState(mob)
    return (pull or 0) ~= 0
end })

-- pull_target_set: the row's target rule (foe_pull_target) found a mob
register('conditions', 'pull_target_set', { fn = function(mob, ctx, a, row) return #targetsOf(mob, ctx, row) > 0 end })

-----------------------------------
-- actions
-----------------------------------
local ALLOWED = { self = true, foe = true, foe_party_target = true, foe_any = true, foe_extra_aggro = true, foe_extra_unclaimed = true, foe_pull_target = true,
                  ally_lowest_hp = true, ally_any = true, ally_ko = true, ally_tank = true, ally_healer = true, party_area = true }

-- per mate and key: when it last acted (retry gaps), pruned with the mate
local RETRY = {}
local function retryOk(mob, key, secs)
    local r = RETRY[mob:getID()]
    local t = r ~= nil and r[key] or nil
    return secs == nil or secs <= 0 or t == nil or os.time() - t >= secs
end

local function noteRetry(mob, key)
    local id = mob:getID()
    RETRY[id] = RETRY[id] or {}
    RETRY[id][key] = os.time()
end

function V.forget(id) RETRY[id] = nil end

local function retrySecs(mob, row, a)
    if a.retry_key ~= nil then return H.opt(mob, row, a.retry_key, a.retry or 0) end
    return a.retry
end

-- the entities an action works on: the row's target, or herself for a party area (an area spell is cast on herself). A list target is narrowed by the
-- row's own status conditions (has_status / missing_status on the target, not on herself): the row that asks for Paralyna on "an ally with Paralysis"
-- casts on the ally that has it, not on the first living ally.
local function castTargets(mob, ctx, row)
    local list, def = targetsOf(mob, ctx, row)
    if def ~= nil and def.area then return { mob }, list end
    local out = {}
    for _, e in ipairs(list) do
        local keep = true
        for _, c in ipairs(row.spec.when or {}) do
            if (c.cond == 'has_status' or c.cond == 'missing_status') and c.args ~= nil and c.args.who ~= 'self' then
                local wantHas = (c.cond == 'has_status') ~= (c.neg == true)
                if hasEffect(e, c.args.effect) ~= wantHas then keep = false end
            end
        end

        if keep then out[#out + 1] = e end
    end

    return out, list
end

local retryValid = function(a) return first(function() return optNum(a, 'retry') end, function() return optStr(a, 'retry_key') end) end

-- the recast ledger (gown_recast): the base recast of a spell and the margin it adds. Read here for the min_gap of a spell.
local RC = try(require, 'modules/custom/lua/gambitsrevamped/gown_recast')

-- min_gap { 'spell' | seconds }: the minimum seconds between two casts of this spell by this mate.
--   'spell' reads the number from the spell table: the cast time (the spell's cast ms) plus the recast (the ledger's base recast for the
--   spell, plus the ledger's margin). It is the gap the owner's Q39 decision asks for on Aspir ("minimum gap between casts at least cast time +
--   recast (to be set from the spell table)"). The gap holds between ATTEMPTS, not only between casts that landed: a cast that was refused
--   (the foe moved out of range, the recast was not ready) still spends the time, so the row waits before it tries again.
local GAP_SPELL = 'spell'
local function gapValid(a)
    if a.min_gap == nil then return nil end
    if a.min_gap == GAP_SPELL then return nil end
    if type(a.min_gap) ~= 'number' then return 'min_gap', "min_gap must be 'spell' or a number of seconds" end
    if a.min_gap < 0 then return 'min_gap', 'min_gap must not be negative' end
end

-- the gap in seconds for a spell, read from the spell table: the cast time plus the recast. 0 when the spell is not in the table (no gap).
local function spellGap(spell)
    local data = type(H.SPELL) == 'table' and H.SPELL[spell] or nil
    if data == nil then return 0 end
    local cast = math.ceil((data[3] or 0) / 1000)                       -- the cast time in seconds
    local recast = 0
    if type(RC) == 'table' and type(RC.base) == 'function' then recast = RC.base('spell', data[1]) or 0 end
    local margin = (type(RC) == 'table' and RC.margin) or 0
    return cast + recast + margin
end

-- cast_spell { spell, retry | retry_key, min_gap }: cast the spell on the first target that fits (a target cast on within the retry gap is
-- skipped). A row with `offensive = true` is an offensive row: it waits while the offense hold is on (the `hold` rows of the job, the
-- "holds all nukes while she holds hate" rule).
local CAST_SPELL = { targets = ALLOWED,
    valid = function(a)
        -- the player list names a ladder `spells` (best first) where a mate row names one `spell`: either is a legal spelling
        if a.spell == nil and type(a.spells) == 'table' then
            if #a.spells == 0 then return 'spells', 'spells must be a non-empty list' end
            for _, n in ipairs(a.spells) do
                if type(n) ~= 'string' or n == '' then return 'spells', 'spells must be spell names' end
            end

            return first(function() return retryValid(a) end, function() return gapValid(a) end)
        end

        return first(function() return needStr(a, 'spell') end, function() return retryValid(a) end, function() return gapValid(a) end)
    end,
    build = function(row, spec)
        local a = spec.action.args
        local ladder = a.spell ~= nil and { a.spell } or a.spells
        if spec.offensive == true then row.offensive = true end
        local minGap = nil
        if a.min_gap == GAP_SPELL then minGap = spellGap(a.spell) elseif type(a.min_gap) == 'number' then minGap = a.min_gap end
        row.run = function(mob, ctx)
            local gap = retrySecs(mob, row, a)
            for _, t in ipairs((castTargets(mob, ctx, row))) do
                local key = row.id .. ':' .. tostring(idOf(t))
                if retryOk(mob, key, gap) then
                    for _, name in ipairs(ladder) do
                        if H.castSpell(mob, name, t) then
                            if gap ~= nil and gap > 0 then noteRetry(mob, key) end
                            return true
                        end
                    end
                end
            end

            return false
        end
        if minGap ~= nil and minGap > 0 then
            local attempt = row.id .. ':attempt'
            local run = row.run
            row.run = function(mob, ctx)
                if not retryOk(mob, attempt, minGap) then return false end
                local ok = run(mob, ctx)
                noteRetry(mob, attempt)
                return ok
            end
        end
    end }

register('actions', 'cast_spell', CAST_SPELL)

-- the strongest Tier I elements first (BLM unlock levels Thunder 21, Blizzard 17, Fire 13, Aero 9, Water 5, Stone 1): what she casts without a weakness
local LADDER = { 'THUNDER', 'BLIZZARD', 'FIRE', 'AERO', 'WATER', 'STONE' }

-- nuke: the families to try, the foe's weakness first when the server shows it (HT.weakness, NEEDS REAL ENGINE VERIFICATION), then the ladder
local function nukeFamilies(foe, a)
    local out, seen = {}, {}
    local function add(f)
        if f ~= nil and not seen[f] then seen[f] = true out[#out + 1] = f end
    end

    if a.element == 'weakness' or a.element == 'best' or a.element == nil then
        local okH, HT = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_hate')
        if a.element == 'weakness' and okH and type(HT) == 'table' and foe ~= nil then add(try(HT.weakness, foe)) end
    else
        add(tostring(a.element):upper())
    end

    for _, f in ipairs(LADDER) do add(f) end
    return out
end

local NUKELOG = {}
local NUKESTEP = {}      -- [mate id] = { foe, fight, tier }: the highest tier cast this fight (the climb of the `step` nuke)
local function nuke(mob, ctx, row, a)
    local cands = castTargets(mob, ctx, row)
    local foe = cands[1]
    if foe == nil then return false end
    if a.hate ~= false and (not otherHolds(mob, foe) or H.hasEffect(mob, 'ELEMENTAL_SEAL')) then return false end
    local cap = a.cap or 1
    if a.pick == 'by_foe_level' then
        local foeLevel = try(function() return foe:getMainLvl() end)
        local ownLevel = try(function() return mob:getMainLvl() end)
        if not foeLevel or not ownLevel or foeLevel <= 0 or ownLevel <= 0 then cap = 1
        elseif foeLevel < ownLevel or H.mpp(mob) <= 50 then cap = math.min(cap, 2) end
    end
    local mark, gap = a.mark, a.gap_key ~= nil and H.opt(mob, row, a.gap_key, a.gap or 0) or a.gap
    if mark ~= nil and gap ~= nil and gap > 0 and os.time() - mob:getLocalVar(mark) < gap then return false end
    -- `step`: every fight opens with Tier I and climbs ONE tier per nuke (never straight to the foe-level cap). The fight is the foe plus the fight-start stamp of
    -- this mate (GOWN_FIGHT0); a new foe or a new fight starts at Tier I again. Low MP keeps her at the tier she can afford (the climb only raises the ceiling).
    local stepSt
    if a.step == true then
        local fid, fight = try(function() return foe:getID() end), mob:getLocalVar('GOWN_FIGHT0')
        stepSt = NUKESTEP[mob:getID()]
        if stepSt == nil or stepSt.foe ~= fid or stepSt.fight ~= fight then
            stepSt = { foe = fid, fight = fight, tier = 0 }
            NUKESTEP[mob:getID()] = stepSt
        end

        cap = math.min(cap, stepSt.tier + 1)
    end

    local gate = a.hate ~= false
    local HT, st
    if gate then
        local okH, h, _, s = pcall(R.hate, mob, ctx)
        if okH then HT, st = h, s end
    end

    local lvl = try(function() return mob:getMainLvl() end) or 1
    for _, family in ipairs(nukeFamilies(foe, a)) do
        for _, t in ipairs(R.spellTiers(mob, family, cap, a.min or 1)) do
            local ok = true
            if gate and HT ~= nil and st ~= nil and st.ok then
                ok = HT.safe(foe, H.real(mob), 'damage', a.amount or (lvl * 2 * t.n), nil, { margin = a.margin, pct = a.pct }) == true
            end

            if ok then
                if H.castSpell(mob, t.name, foe) then
                    if mark ~= nil then mob:setLocalVar(mark, os.time()) end
                    if stepSt ~= nil then stepSt.tier = t.n end
                    if NUKELOG[mob:getID()] ~= t.name then
                        NUKELOG[mob:getID()] = t.name
                        H.dbg(string.format('%s nuke tier: %s (row %s)', tostring(mob:getPacketName()), t.name, row.id))
                    end

                    return true
                end
            elseif NUKELOG[mob:getID()] ~= 'wait' then
                NUKELOG[mob:getID()] = 'wait'
                H.dbg(string.format('%s nuke waits: %s would take the foe from the tank (row %s)', tostring(mob:getPacketName()), t.name, row.id))
            end
        end
    end

    return false
end

-- The editable Lua host cannot invoke the native Trust chooser on this base.
-- Use only the real skillchain effect and SQL cast times. In particular never
-- substitute SC marks, an HP phase, TP, a default element, or an assumed timer.
local SC = try(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
local function burstWindow(foe)
    local st = type(SC) == 'table' and SC.read(foe) or nil
    if not st or not st.formed or not st.chain then return nil end
    local left = try(function() return foe:getStatusEffect(xi.effect.SKILLCHAIN):getTimeRemaining() end)
    if type(left) ~= 'number' or left <= 0 or st.elapsed < 1 then return nil end
    left = math.min(left, (10 - st.elapsed) * 1000)
    if left <= 500 then return nil end
    return SC.burstFamilies(st.chain), left
end

register('conditions', 'mb_available', { fn = function(mob, ctx)
    local families = burstWindow(ctx.foe)
    return families ~= nil and #families > 0 and otherHolds(mob, ctx.foe)
end })

register('actions', 'mb_element', { targets = { foe_party_target = true }, build = function(row)
    row.run = function(mob, ctx)
        local foe = ctx.foe
        local families, left = burstWindow(foe)
        if not families or not otherHolds(mob, foe) or H.hasEffect(mob, 'ELEMENTAL_SEAL') then return false end
        local ht, _, state = R.hate(mob, ctx)
        if not ht or not state or not state.ok then return false end
        local choices = {}
        local weak = ht.weakness(foe)
        for order, family in ipairs(families) do
            for _, tier in ipairs(R.spellTiers(mob, family, 3, 1)) do
                local ms = H.SPELL[tier.name][3]
                if type(ms) == 'number' and ms > 0 and ms + 500 <= left then
                    choices[#choices + 1] = { name = tier.name, tier = tier.n, weak = weak == family, ms = ms, order = order }
                end
            end
        end
        table.sort(choices, function(a, b)
            if a.weak ~= b.weak then return a.weak end
            if a.tier ~= b.tier then return a.tier > b.tier end
            if a.ms ~= b.ms then return a.ms < b.ms end
            return a.order < b.order
        end)
        for _, c in ipairs(choices) do
            if ht.safe(foe, H.real(mob), 'damage', H.level(mob) * 2 * c.tier) and H.castSpell(mob, c.name, foe) then return true end
        end
        return false
    end
end })

-- Optional row owns both steps. Only prime Seal for an awake add actually in
-- range of an affordable, learned, off-recast Sleep; never prime it on burst.
register('actions', 'sealed_sleep', { targets = { foe_extra_aggro = true }, build = function(row)
    row.run = function(mob, ctx)
        for _, add in ipairs((castTargets(mob, ctx, row))) do
            for _, spell in ipairs({ 'SLEEP_II', 'SLEEP' }) do
                local data = H.SPELL[spell]
                if type(RC) == 'table' and data and H.unlocked(mob, 'spell', spell) and RC.ready(mob:getID(), 'spell', data[1])
                    and try(function() return mob:getMP() >= data[2] and mob:checkDistance(add) <= data[4] / 10 end) then
                    if not H.hasEffect(mob, 'ELEMENTAL_SEAL') and H.abilityReady(mob, ctx, 'ELEMENTAL_SEAL')
                        and H.useAbility(mob, 'ELEMENTAL_SEAL', mob) then return true end
                    return H.castSpell(mob, spell, add)
                end
            end
        end
        return false
    end
end })

-- the smallest cure that covers the missing HP: estimates of what Cure I to VI heal, then up from there, then down
local CURE_EST = { 30, 90, 180, 350, 600, 900 }

local function cureNames(mob, family, target, cap)
    local missing = (try(function() return target:getMaxHP() - target:getHP() end)) or 0
    local top = math.min(cap or 3, #CURE_EST)
    local pick = top
    for i = 1, top do
        if CURE_EST[i] >= missing then pick = i break end
    end

    local out = {}
    for i = pick, top do out[#out + 1] = R.tierName(family, i) end
    for i = pick - 1, 1, -1 do out[#out + 1] = R.tierName(family, i) end
    return out
end

-- cast_family { family, pick, cap, min, element, gap | gap_key, mark, hate, step, retry | retry_key }
--   step = true (NUKE)   the first nuke of a fight (or of a new foe) is Tier I, then one tier higher per nuke, up to the foe-level cap
--   family NUKE   the best tier (up to cap) of the foe's weakness, else of the strongest Tier I element she has, with the hate predictor checked
--                 tier by tier from the top; gap = seconds since the last nuke of this row family (mark = the local var that remembers it)
--   pick smallest_covering   the smallest tier that covers the target's missing HP (CURE: up to cap), then up, then down
--   pick best_known          the highest tier she has unlocked (up to cap, default 6)
register('actions', 'cast_family', { targets = ALLOWED,
    valid = function(a)
        if type(a.family) ~= 'string' or a.family == '' then return 'family', 'family must be a non-empty string' end
        if a.pick ~= nil and a.pick ~= 'smallest_covering' and a.pick ~= 'best_known' and a.pick ~= 'by_foe_level' then return 'pick', 'unknown family tier policy' end
        if a.element ~= nil and type(a.element) ~= 'string' then return 'element', 'element must be weakness, best or a spell family' end
        return first(function() return optNum(a, 'cap') end, function() return optNum(a, 'min') end, function() return optNum(a, 'gap') end,
            function() return optStr(a, 'gap_key') end, function() return optStr(a, 'mark') end, function() return optNum(a, 'retry') end,
            function() return optStr(a, 'retry_key') end)
    end,
    build = function(row, spec)
        local a = spec.action.args
        local family = a.family:upper()
        row.run = function(mob, ctx)
            if family == 'NUKE' then return nuke(mob, ctx, row, a) end
            local gap = retrySecs(mob, row, a)
            for _, t in ipairs((castTargets(mob, ctx, row))) do
                local key = row.id .. ':' .. tostring(idOf(t))
                if retryOk(mob, key, gap) then
                    local names = {}
                    if a.pick == 'smallest_covering' then
                        names = cureNames(mob, family, t, a.cap)
                    else
                        for _, x in ipairs(R.spellTiers(mob, family, a.cap or 6, a.min or 1)) do names[#names + 1] = x.name end
                    end

                    for _, n in ipairs(names) do
                        if H.castSpell(mob, n, t) then
                            if gap ~= nil and gap > 0 then noteRetry(mob, key) end
                            return true
                        end
                    end
                end
            end

            return false
        end
    end })

-- use_ability { ability }: the job ability on the target (herself for a self row)
register('actions', 'use_ability', { targets = ALLOWED,
    valid = function(a) return needStr(a, 'ability') end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            for _, t in ipairs((castTargets(mob, ctx, row))) do
                if H.useAbility(mob, a.ability, t) then return true end
            end

            return false
        end
    end })

-----------------------------------
-- The PLAYER-LIST overlay (V.pc_vocab): the words the player's own rows need, in the CLIENT's meaning.
-- The client's mp_above / mp_below (gr_player.lua:912-913) read the CASTER's own MP and take no `who` at all; the server's mate words read the
-- row's TARGET's MP (a drain gate on the foe). The player's rows are read by the client, so the PC lane is scored against the client's meaning:
-- a stand-in that read the foe's MP would see "my MP >= 50 percent" as "the foe's MP > 50 percent" and never act on a foe with no MP.
-- The number is read the client's way too: '@mp' is the row's own key (gr_player.lua:846 val), a bare number is that number.
V.pc_vocab.actions.cast_spell = CAST_SPELL

-- (design decision 3) the ONE percent test (H.pctCond), herself as the subject: the client's meaning
local PC_MP_ABOVE, PC_MP_BELOW = H.pctCond({ stat = 'mp', op = 'above', default = 50 }), H.pctCond({ stat = 'mp', op = 'below', default = 50 })
V.pc_vocab.conditions.mp_above = { valid = limitValid, fn = function(mob, ctx, a, row) return PC_MP_ABOVE(mob, row, a, mob) end }
V.pc_vocab.conditions.mp_below = { valid = limitValid, fn = function(mob, ctx, a, row) return PC_MP_BELOW(mob, row, a, mob) end }

return V
