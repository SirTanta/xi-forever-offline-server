-----------------------------------
-- Gambits Revamped: PLD job pack, the vocabulary the Paladin rows need that gown_rows.lua (the Core) does not have yet.
-- PROVISIONAL. Every id below follows the closed vocabulary (tools/presets/vocab_ids.json, docs/GAMBIT_TEXT_FORMAT.md) so the rows in
-- PLD_rows.lua read the same once Core owns them. Each id is registered ONLY WHEN ABSENT (`R.x.id = R.x.id or ...`): when Core adds an id the
-- Core version wins and the entry here is dead code to delete. The Core files are not edited by this pack.
--
-- Targets    foe_extra_aggro (a second mob hitting a party member), ally_lowest_hp (the hurt members, most hurt first), foe_pull_target
-- Conditions opening_step, hit_since_last, hp_below, missing_status, ability_ready, foe_exists, tp_at_least, party_has_job, level_under, hate_close
-- Actions    cast_spell, cast_family, use_ability, engage, weapon_skill, publish_hate, pull_ranged
--
-- Nothing in here is a behavior of its own: every action runs inside a row (the row id is in the action log line), and the logic is the proven
-- U2 PLD code (git show main:core/server/gown_jobs/PLD.lua) moved behind the vocabulary: the opening state, the hit tracking for "cure right after
-- a hit", the add scan (throttled to once every 3 s). The human player is never moved, faced or engaged: every H call used here refuses a PC.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')

local V = {}

local XI = rawget(_G, 'xi') or {}
local TT_ENEMY = (XI.targetType and XI.targetType.ENEMY) or 0x04
local AOE_ROUND = (XI.aoeType and XI.aoeType.ROUND) or 1
local AOE_ATTKR = (XI.aoeRadius and XI.aoeRadius.ATTACKER) or 1

local CURE_GAP = 4          -- seconds: one cure in flight per target; a fresh hit inside the gap waits for it to land
local ADD_EVERY = 3         -- seconds between add scans (getEntitiesInRange is not meant for per-tick use)

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function sameEnt(a, b) return a ~= nil and b ~= nil and idOf(a) == idOf(b) end

-- per mate state: S[mateId] = { openFoe, step, try, hp = { [id] = { hp, hitT } }, below = { ['id:key'] = since }, curedAt = { [id] = t }, adds = { [range] = { t, add } },
--                            cureSettings = { ['row|target|tier|hp|yellow'] = true } }   (: the effective setting already logged)
local S = {}
local function st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = { hp = {}, below = {}, curedAt = {} }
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

local function firstBad(...)
    for _, f in ipairs({ ... }) do
        local k, why = f()
        if k then return k, why end
    end
end

-----------------------------------
-- the foe and the hurt: small reads
-----------------------------------
local function foeOf(ctx)
    local f = ctx ~= nil and ctx.foe or nil
    if f ~= nil and try(function() return f:isAlive() end) then return f end
    return nil
end

local function isList(t) return type(t) == 'table' and rawget(t, 'isList') == true end

local function busyNow(mob)
    local b = H.busy
    return type(b) == 'function' and b(mob) == true
end

-- a hold on this tick (camp_wait_foe, a timed hold) blocks what is aimed at the foe: an opening step that is only held WAITS, it is not used up
local function held(mob, foe, kind, name)
    return type(H.offenseHeld) == 'function' and H.offenseHeld(mob, foe, kind, name) == true
end

-- in spell range of the caster; a distance that cannot be read does not exclude the member
local function inRange(mob, e, range)
    if sameEnt(e, mob) then return true end
    local d = try(function() return mob:checkDistance(e) end)
    if type(d) ~= 'number' then
        local pa, pb = try(function() return mob:getPos() end), try(function() return e:getPos() end)
        if pa == nil or pb == nil then return true end
        d = math.sqrt((pa.x - pb.x) ^ 2 + (pa.z - pb.z) ^ 2)
    end

    return d <= range
end

-----------------------------------
-- the opening on the claimed primary: step 0 Flash, 1 Provoke, 2 engage, 3 done (the player's set has no engage: done is 2)
-----------------------------------
local function opening(mob, foe)
    local s = st(mob)
    local fid = idOf(foe)
    if s.openFoe ~= fid then s.openFoe, s.step, s.try = fid, 0, 0 end
    return s
end

local function legal(mob, ctx, tool)
    if tool.spell ~= nil then return H.unlocked(mob, 'spell', tool.spell) == true end
    if tool.ability ~= nil then
        return H.unlocked(mob, 'ability', tool.ability) == true and H.abilityReady(mob, ctx, tool.ability) ~= false
    end

    return true
end

-- after the row's action was tried: the step moves on (a step that cannot be done is skipped, the opening never stalls)
local function advance(mob, foe, op, ok)
    local s = opening(mob, foe)
    if ok then
        s.step, s.try = op.to, 0
    elseif op.retry ~= nil then
        s.try = (s.try or 0) + 1
        if s.try >= op.retry then s.step, s.try = op.to, 0 end
    else
        s.step = op.to
    end
end

-----------------------------------
-- hit tracking for "cure right after a hit": HP sample per member once per second
-----------------------------------
local function track(mob, ctx)
    local s = st(mob)
    if s.trackT == ctx.now then return end
    s.trackT = ctx.now
    for _, e in ipairs(ctx.list or {}) do
        local id, hp = idOf(e), try(function() return e:getHP() end)
        if id ~= nil and hp ~= nil then
            local h = s.hp[id]
            if h == nil then
                s.hp[id] = { hp = hp, hitT = nil }
            else
                if hp < h.hp then h.hitT = ctx.now end
                h.hp = hp
            end
        end
    end
end

local function hitJustNow(mob, ctx, e)
    local h = st(mob).hp[idOf(e)]
    return h ~= nil and h.hitT ~= nil and ctx.now - h.hitT <= 1
end

-- below a threshold since when (per member and per row); nil when the member is not below it
local function belowSince(mob, ctx, e, key, under)
    local s = st(mob)
    local k = tostring(idOf(e)) .. ':' .. key
    if not under then s.below[k] = nil return nil end
    s.below[k] = s.below[k] or ctx.now
    return ctx.now - s.below[k]
end

local function timed(mob, ctx, e, key, under, waitMax, gap)
    local waited = belowSince(mob, ctx, e, key, under)
    if waited == nil then return false end
    local last = st(mob).curedAt[idOf(e)]
    if last ~= nil and ctx.now - last < gap then return false end
    return hitJustNow(mob, ctx, e) or waited >= waitMax      -- after a hit, but never sit on it
end

local function noteCure(mob, row, target)
    local s = st(mob)
    s.curedAt[idOf(target)] = os.time()
    s.below[tostring(idOf(target)) .. ':' .. tostring(row.id)] = nil
end

-----------------------------------
-- THE EFFECTIVE SETTING, IN THE LOG. A cure row reads two thresholds: `hp` (the member must be under it to be cured) and `yellow`
-- (under it the row casts Cure III, at or above it Cure II). Both come from the row's own `keys` and can be tuned live with `!gown set`, so
-- the file that carries them is not proof of what the engine used. This prints the values that were really in force, with the friendly target
-- and the Cure tier the row chose, so a run shows the setting instead of assuming it. It prints once per (row, target, tier, hp, yellow): the
-- first cure of a fight, and again whenever a value changes (a live `!gown set`).
-----------------------------------
local function noteCureSettings(mob, row, hp, yellow, target, tier)
    local s = st(mob)
    s.cureSettings = s.cureSettings or {}
    local key = tostring(row.id) .. '|' .. tostring(idOf(target)) .. '|' .. tostring(tier) .. '|' .. tostring(hp) .. '|' .. tostring(yellow)
    if s.cureSettings[key] then return end
    s.cureSettings[key] = true
    local who = tostring(try(function() return mob:getPacketName() end) or '?')
    local on = tostring(try(function() return target:getPacketName() end) or '?')
    H.say(string.format('%s cures %s with %s (row %s): hp %s, yellow %s', who, on, tostring(tier), tostring(row.id),
                        tostring(hp), tostring(yellow)))
end

-----------------------------------
-- a second mob that is hitting a party member (not the primary): throttled scan, never per tick
-----------------------------------
local function findAdd(mob, ctx, foe, range)
    local s = st(mob)
    s.adds = s.adds or {}
    local c = s.adds[range]
    if c ~= nil and ctx.now - c.t < ADD_EVERY then
        local a = c.add
        if a ~= nil and try(function() return a:isAlive() end) and not sameEnt(a, foe) then return a end
        return nil
    end

    c = { t = ctx.now }
    s.adds[range] = c
    local found = try(function() return mob:getEntitiesInRange(mob, AOE_ROUND, AOE_ATTKR, range, 0, TT_ENEMY) end)
    if type(found) ~= 'table' then return nil end
    local ids = {}
    for _, e in ipairs(ctx.list or {}) do ids[idOf(e)] = true end
    for _, m in ipairs(found) do
        if H.isFoe(m) and try(function() return m:isAlive() end) and not sameEnt(m, foe) then
            local t = try(function() return m:getTarget() end)
            if t ~= nil and ids[idOf(t)] and idOf(t) ~= idOf(mob) then c.add = m return m end
        end
    end

    return nil
end

-- the hurt members, most hurt first: below `under`, in cure range, and right after a hit (or after `wait` s), not within `gap` s of a cure
-- `skip_self`: this row never takes the ACTOR herself. The party list holds the actor too (ctx.list is the party, the mate is in it), so a
-- party row can pick the tank. The cure she leaves behind stamps the member's ONE cure in flight (curedAt, per MEMBER and not per row, the
-- same stamp the ORIGINAL Trust rows had: tests/jobs/fixtures/PLD_u2.lua:154), and that stamp holds every cure row on that member for its
-- `gap` (4 s). So a party row that cures the tank first delays her OWN rows by up to 4 s.: in the official conf_p1 F2 window the party
-- row cured the tank at 65 percent (under the party threshold 70, above her own yellow 50) and the stamp delayed `cure_self_yellow` by 3 s
-- and `rampart` by 4 s, so both rows failed that run. The Rule Set says the same: priority 2 is the tank's own yellow cure ("do not
-- indefinitely delay urgent help by design"), priority 3 is "lowest eligible ALLY", and the recovery diagram reads "Prioritize the urgent
-- tank". The tank's own rows cover her (cure_self_yellow under 50, cure_self_red under 30), so the party row leaves her to them.
local function candidates(mob, ctx, row, a)
    track(mob, ctx)
    local under = val(mob, row, a.under) or 100
    local wait = val(mob, row, a.wait) or 3
    local gap = val(mob, row, a.gap) or CURE_GAP
    local range = val(mob, row, a.range) or 20
    local out = { isList = true }
    for _, e in ipairs(ctx.list or {}) do
        -- the actor is the tank's own business when the row says so: her own rows cure her, and her cure must not hold her own rows
        local skip = a.skip_self and sameEnt(e, mob)
        if not skip and try(function() return e:isAlive() end) and inRange(mob, e, range) then
            local p = H.hpp(e)
            if timed(mob, ctx, e, row.id, p < under, wait, gap) then out[#out + 1] = { e = e, p = p } end
        end
    end

    table.sort(out, function(x, y) return x.p < y.p end)
    return out
end

-----------------------------------
-- pull target (the nearest clean mob around the camp spot), scanned at most every 4 s
-----------------------------------
local function pullTarget(mob, ctx)
    local s = st(mob)
    if s.pullT ~= nil and ctx.now - s.pullT < 4 then
        local m = s.pullMob
        if m ~= nil and try(function() return m:isAlive() end) then return m end
        return nil
    end

    s.pullT, s.pullMob = ctx.now, nil
    local spot = H.host.campSpot ~= nil and try(H.host.campSpot, H.real(mob)) or nil
    if spot == nil then return nil end
    local m = H.campPull(mob, spot)      -- gown_common.lua: the camp's pull target (one finder for every job)
    s.pullMob = m
    return m
end

-- the entity or list the row's target names (nil when there is none)
local function targetOf(row, mob, ctx)
    local tg = row.spec.target
    local rule = tg.rule
    local a = tg.args or {}
    if rule == 'self' then return mob end
    if rule == 'foe' then return foeOf(ctx) end
    if rule == 'foe_extra_aggro' then return findAdd(mob, ctx, foeOf(ctx), val(mob, row, a.range) or 15) end
    if rule == 'ally_lowest_hp' then return candidates(mob, ctx, row, a) end
    if rule == 'foe_pull_target' then return pullTarget(mob, ctx) end
    local def = R.targets[rule]
    if def ~= nil then return def.who(mob, ctx, ctx.foe) end
    return nil
end

-- one entity, or the first member of a list (conditions about "the target")
local function subject(row, mob, ctx)
    local t = targetOf(row, mob, ctx)
    if isList(t) then return nil end
    return t
end

-----------------------------------
-- targets
-----------------------------------
-- PLD's words that differ from another job's under the same id (hp_below, use_ability, weapon_skill ...) live in V.vocab, an overlay R.tiers looks up
-- while it builds PLD's rows; the shared registry keeps whoever registered first. An id the core itself defines is never shadowed (R.coreIds).
V.vocab = V.vocab or { targets = {}, actions = {}, conditions = {} }
local CORE = R.coreIds()
local function reg(kind, id, def)
    if CORE[kind][id] then return end
    V.vocab[kind][id] = def
    if R[kind][id] == nil then R[kind][id] = def end
end

local function target(rule, def) reg('targets', rule, def) end

target('foe_extra_aggro', { who = function(mob, ctx, foe) return findAdd(mob, ctx, foe, 15) end })
target('ally_lowest_hp', { who = function(mob, ctx) return candidates(mob, ctx, { id = 'ally_lowest_hp', keys = {} }, {}) end })
target('foe_pull_target', { who = function(mob, ctx) return pullTarget(mob, ctx) end })

-----------------------------------
-- conditions: fn(mob, ctx, args, row). The subject of hp_below, missing_status and hit_since_last is the row's target.
-----------------------------------
local function cond(id, def) reg('conditions', id, def) end

-- opening_step { n, next, tool = { spell | ability }, or_more }: the opening on this foe is at step n (or_more: at step n or later).
-- A step whose tool is not legal (not learned, no /WAR, on recast) is skipped to `next`, so the opening never stalls.
cond('opening_step', {
    valid = function(a)
        local k, why = numArg(a, 'n', true)
        if k then return k, why end
        if a.tool ~= nil and (type(a.tool) ~= 'table' or (a.tool.spell == nil and a.tool.ability == nil)) then return 'tool', 'tool is { spell = NAME } or { ability = NAME }' end
        if a.skip_if_held ~= nil and type(a.skip_if_held) ~= 'boolean' then return 'skip_if_held', 'skip_if_held must be true or false' end
        return numArg(a, 'next')
    end,
    fn = function(mob, ctx, a)
        local f = foeOf(ctx)
        if f == nil or not try(function() return f:isEngaged() end) then return false end
        local s = opening(mob, f)
        if a.tool ~= nil and a.next ~= nil and s.step == a.n and not legal(mob, ctx, a.tool) then
            s.step, s.try = a.next, 0
            return false
        end

        -- skip_if_held: this step is a second hate action. When an earlier one (Flash) landed in the last 60 s and the foe is already on me, the step
        -- is skipped (no stacking Provoke on a foe Flash already gave me)
        if a.skip_if_held and a.next ~= nil and s.step == a.n and (try(function() return mob:getLocalVar('GOWN_HATE_T') end) or 0) > 0
            and os.time() - mob:getLocalVar('GOWN_HATE_T') <= 60 and R.conditions.holds_hate.fn(mob, ctx, { who = 'self' }) == true then
            s.step, s.try = a.next, 0
            return false
        end

        if a.or_more then return s.step >= a.n end
        return s.step == a.n
    end,
})

-- hit_since_last { under, wait, gap }: the target is under `under` percent HP and was hit just now, or has waited `wait` s below it (never sit on a
-- heal), and no cure landed on it within `gap` s (one cure in flight per member). The wait starts when it went under.
cond('hit_since_last', {
    valid = function(a) return firstBad(function() return numArg(a, 'under') end, function() return numArg(a, 'wait') end, function() return numArg(a, 'gap') end) end,
    fn = function(mob, ctx, a, row)
        track(mob, ctx)
        local e = subject(row, mob, ctx)
        if e == nil then return false end
        local under = val(mob, row, a.under) or 101
        return timed(mob, ctx, e, row.id, H.hpp(e) < under, val(mob, row, a.wait) or 3, val(mob, row, a.gap) or CURE_GAP)
    end,
})

cond('hp_below', {
    valid = function(a)
        local k, why = numArg(a, 'n', true)
        if k then return k, why end
        if a.inclusive ~= nil and type(a.inclusive) ~= 'boolean' then return 'inclusive', 'inclusive must be true or false' end
    end,
    -- the ONE percent test (H.pctCond, design decision 2): the row's target, strict unless inclusive = true
    fn = function(mob, ctx, a, row) return H.pctCond({ stat = 'hp', op = 'below' })(mob, row, a, subject(row, mob, ctx)) end,
})

-- self_mp_at_least { key | n, default }: her OWN MP is at least that percent (PLD-5, decided 2026-11-27: Flash, Reprisal and the repeats keep 25 percent MP in reserve so
-- Cure III is always there; the cure rows themselves have no such guard). The setting is `reserve` on the row.
cond('self_mp_at_least', {
    valid = function(a)
        if a.n == nil and a.key == nil then return 'n', 'give n or key' end
        if a.n ~= nil and type(a.n) ~= 'number' then return 'n', 'n must be a number' end
        if a.default ~= nil and type(a.default) ~= 'number' then return 'default', 'default must be a number' end
    end,
    fn = function(mob, ctx, a, row)
        local n = a.n ~= nil and a.n or H.opt(mob, row, a.key, a.default or 25)
        return H.mpp(mob) >= n
    end,
})

cond('missing_status', {
    valid = function(a) return strArg(a, 'effect', true) end,
    fn = function(mob, ctx, a, row)
        local e = subject(row, mob, ctx)
        return e ~= nil and not H.hasEffect(e, a.effect)
    end,
})

-- ability_ready { ability }: learned at her real level (main or sub) and off recast in the ledger
cond('ability_ready', {
    valid = function(a) return strArg(a, 'ability', true) end,
    fn = function(mob, ctx, a) return legal(mob, ctx, { ability = a.ability }) end,
})

-- foe_exists { kind = 'extra_aggro' }: a second mob is hitting a party member (the row's target is that mob)
cond('foe_exists', {
    valid = function(a)
        if a.kind ~= 'extra_aggro' then return 'kind', "kind must be 'extra_aggro'" end
    end,
    fn = function(mob, ctx, _, row)
        local tg = row.spec.target
        local range = tg.rule == 'foe_extra_aggro' and val(mob, row, (tg.args or {}).range) or 15
        return findAdd(mob, ctx, foeOf(ctx), range or 15) ~= nil
    end,
})

cond('tp_at_least', {
    valid = function(a) return numArg(a, 'n', true) end,
    fn = function(mob, ctx, a, row) return H.tp(mob) >= val(mob, row, a.n) end,
})

local DD_JOBS = H.ROLE.dd      -- gown_common.lua H.ROLE
-- party_has_job { role = 'dd' }: a damage dealer other than the master and the tank is in the party
cond('party_has_job', {
    valid = function(a)
        if a.role ~= 'dd' then return 'role', "role must be 'dd'" end
    end,
    fn = function(mob, ctx)
        local tank = H.tankOf(mob)
        for _, e in ipairs(ctx.list or {}) do
            if try(function() return e:isAlive() end) and not sameEnt(e, ctx.master) and not sameEnt(e, tank) and not sameEnt(e, mob)
                and DD_JOBS[try(function() return e:getMainJob() end) or 0] then
                return true
            end
        end

        return false
    end,
})

cond('level_under', {
    valid = function(a) return numArg(a, 'n', true) end,
    fn = function(mob, ctx, a, row) return H.level(mob) < val(mob, row, a.n) end,
})

-- hate_close: another member is at hate level 3 on the foe (about to take it). Needs the readable enmity table.
cond('hate_close', {
    fn = function(mob, ctx)
        local _, foe, state = R.hate(mob, ctx)
        if state == nil or not state.ok or foe == nil then return false end
        for i = 1, state.n do
            local e = state.list[i]
            if e.live and not e.holder and e.level == 3 then return true end
        end

        return false
    end,
})

-----------------------------------
-- actions: every one runs inside its row; the H helpers write the action log line with the row id
-----------------------------------
local function action(id, def) reg('actions', id, def) end

local TARGETS = { self = true, foe = true, foe_extra_aggro = true, ally_lowest_hp = true, ally_tank = true, ally_healer = true }

local function openingArg(a)
    local o = a.opening
    if o == nil then return nil end
    if type(o) ~= 'table' or type(o.to) ~= 'number' then return 'opening', 'opening is { to = step, retry = n }' end
end

local function castList(mob, row, names, e)
    for _, n in ipairs(names) do
        if H.castSpell(mob, n, e) then
            noteCure(mob, row, e)
            return true, n
        end
    end

    return false
end

-- cast_spell { spell | spells, opening = { to } }: the first of the spells that goes, on the target (a list: the first member it goes on)
action('cast_spell', {
    targets = TARGETS,
    valid = function(a)
        if a.spell == nil and type(a.spells) ~= 'table' then return 'spell', 'give spell or spells' end
        return openingArg(a)
    end,
    build = function(row, spec)
        row.sub = spec.sub
        local a = spec.action.args
        local names = a.spells or { a.spell }
        row.run = function(mob, ctx)
            local op, f = a.opening, foeOf(ctx)
            if op ~= nil and (f == nil or busyNow(mob) or held(mob, f, 'spell', names[1])) then return false end
            local t, ok = targetOf(row, mob, ctx), false
            if isList(t) then
                for _, c in ipairs(t) do
                    if castList(mob, row, names, c.e) then ok = true break end
                end
            elseif t ~= nil then
                ok = castList(mob, row, names, t)
            end

            if op ~= nil then advance(mob, f, op, ok) end
            return ok
        end
    end,
})

-- cast_family { family = 'CURE', pick = 'by_hp', yellow }: per hurt member, the biggest that fits: in the yellow (under `yellow`) Cure III then II,
-- above it Cure II then Cure. A failed cast falls through to the next member.
-- The row's effective `hp` (who counts as hurt) and `yellow` (where Cure III stops) go into the log with the target and the tier that
-- went, so a run shows the setting that was really in force (the row file alone is not proof: `!gown set` changes it live).
action('cast_family', {
    targets = { self = true, ally_lowest_hp = true },
    valid = function(a)
        if a.family ~= 'CURE' then return 'family', "family must be 'CURE'" end
        return numArg(a, 'yellow')
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local t = targetOf(row, mob, ctx)
            local yellow = val(mob, row, a.yellow) or 50
            local tg = row.spec ~= nil and row.spec.target or nil
            local hp = val(mob, row, (tg ~= nil and tg.args or {}).under)
            if not isList(t) then t = t ~= nil and { { e = t, p = H.hpp(t) } } or {} end
            for _, c in ipairs(t) do
                local names = c.p < yellow and { 'CURE_III', 'CURE_II', 'CURE' } or { 'CURE_II', 'CURE' }      -- (a low level Paladin with only Cure still cures the most hurt member, not the next one)
                local ok, went = castList(mob, row, names, c.e)
                if ok then
                    if hp ~= nil then noteCureSettings(mob, row, hp, yellow, c.e, went) end
                    return true
                end
            end

            return false
        end
    end,
})

-- use_ability { ability, opening = { to, retry } }: on the target; true only when the call was issued (false falls through to the next row)
-- H.useAbility leaves a 2 s CAST clock on the caster (GOWN_NEXT, core/server/gown_common.lua: acted(mob, 2)), so the spell the row
-- above the ability exists for could not go out: Invincible (row invincible, ABOVE cure_self_red in every set) put a two-second clock on the
-- Paladin, the emergency cure below it was refused by busy() for those seconds, and the yellow cure below that (cure_self_yellow, wait 2 s /
-- gap 4 s) took the heal instead - the red cure was then closed by its own gate and never acted. An ability is INSTANT (no cast time), so it
-- must not leave a cast clock: the clock is cleared here, the one-action-per-tick stamp (GOWN_ACT) still ends her tick, and the recast ledger
-- still holds the ability down (Invincible 3600 s, Sentinel 300 s, Warcry 320 s). Nothing else changes: the spell she casts next sets its own
-- clock (cast time + 2 s).
action('use_ability', {
    targets = TARGETS,
    valid = function(a)
        local k, why = strArg(a, 'ability', true)
        if k then return k, why end
        return openingArg(a)
    end,
    build = function(row, spec)
        row.sub = spec.sub
        local a = spec.action.args
        row.run = function(mob, ctx)
            local op, f = a.opening, foeOf(ctx)
            if op ~= nil and (f == nil or busyNow(mob) or held(mob, f, 'ability', a.ability)) then return false end
            local t, ok = targetOf(row, mob, ctx), false
            if t ~= nil and not isList(t) then ok = H.useAbility(mob, a.ability, t) == true end
            if op ~= nil then advance(mob, f, op, ok) end
            if ok then mob:setLocalVar('GOWN_NEXT', 0) end   -- an instant ability leaves no cast clock (see the note above)
            return ok
        end
    end,
})

-- engage { opening = { to } }: engage the primary (a mate only; the player is never engaged)
action('engage', {
    targets = { foe = true },
    valid = function(a) return openingArg(a) end,
    build = function(row, spec)
        row.moves = true
        local a = spec.action.args
        row.run = function(mob, ctx)
            local f = foeOf(ctx)
            if f == nil or ctx.isPlayer or held(mob, f, 'ability', 'ENGAGE') then return false end
            if a.opening ~= nil then advance(mob, f, a.opening, true) end
            local cur = try(function() return mob:getTarget() end)
            if try(function() return mob:isEngaged() end) and sameEnt(cur, f) then return false end
            if H.engage(mob, f) ~= true then return false end
            H.say(string.format('%s engages %s (row %s)', tostring(try(function() return mob:getPacketName() end) or '?'),
                tostring(try(function() return f:getPacketName() end) or '?'), row.id))
            return true
        end
    end,
})

-- weapon_skill { ws = 'BEST', ladder = { { NAME, skill level }, ... }, skill = 'SWORD', closes = true, open = true }: the best weapon skill of the ladder
-- at her skill (all of them when the skill reads 0, the core decides); closes = the chain the master recorded is spent; open = the core's rule
-- "the tank does not open a chain" is waived for this line (the line says so; it is for a party with no damage dealer)
action('weapon_skill', {
    targets = { foe = true },
    valid = function(a)
        if a.ws ~= 'BEST' then return 'ws', "ws must be 'BEST'" end
        if type(a.ladder) ~= 'table' or #a.ladder == 0 then return 'ladder', 'ladder is a list of { NAME, skill level }' end
        if a.open ~= nil and type(a.open) ~= 'boolean' then return 'open', 'open must be true or false' end
        return strArg(a, 'skill')
    end,
    build = function(row, spec)
        local a = spec.action.args
        local opts = a.open and { open = true } or nil
        row.run = function(mob, ctx)
            local f = foeOf(ctx)
            if f == nil then return false end
            local lvl = try(function() return mob:getSkillLevel((XI.skill and XI.skill[a.skill or 'SWORD']) or 3) end) or 0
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

-- publish_hate: the tank says where it stands, for the party's hate lines and the menu. It reads the background hate service (the levels are the
-- service's, not recomputed here), keeps the hit watch running, writes GOWN_TANKA (1 = holds the foe) / GOWN_TANKM (margin in enmity points) /
-- GOWN_TANKT (when) on the tank, and says it once when holding changes. It never ends the tick.
action('publish_hate', {
    targets = { self = true },
    build = function(row)
        row.run = function(mob, ctx)
            track(mob, ctx)
            if ctx.isPlayer then return false end
            local HT, foe, state = R.hate(mob, ctx)
            if state == nil or foe == nil then return false end
            local me = H.real(mob)
            local holds = HT.level(foe, me) == HT.A
            local ent = HT.ent(foe, me)
            local margin = (ent ~= nil and ent.live and state.ok) and ent.margin or 0
            mob:setLocalVar('GOWN_TANKA', holds and 1 or 0)
            mob:setLocalVar('GOWN_TANKM', math.max(0, math.floor(margin)))
            mob:setLocalVar('GOWN_TANKT', os.time())
            local s, fid = st(mob), idOf(foe)
            if s.pubFoe ~= fid or s.pubHolds ~= holds then
                s.pubFoe, s.pubHolds = fid, holds
                H.say(string.format('%s %s %s%s (row %s)', tostring(try(function() return me:getPacketName() end) or '?'),
                    holds and 'holds' or 'does not hold', tostring(try(function() return foe:getPacketName() end) or '?'),
                    (holds and state.ok) and (' with a margin of ' .. tostring(math.max(0, math.floor(margin)))) or '', row.id))
            end

            return false
        end
    end,
})

-- pull_ranged { method = 'spell', spell }: pull the nearest clean mob around the camp spot with the spell, walking into its range first. ON only
-- for the member the Squads Puller dropdown names (the row's own conditions say so); the player never pulls here.
action('pull_ranged', {
    targets = { foe_pull_target = true },
    valid = function(a)
        if a.method ~= 'spell' then return 'method', "method must be 'spell'" end
        return strArg(a, 'spell', true)
    end,
    build = function(row, spec)
        row.moves = true
        row.sub = spec.sub
        local a = spec.action.args
        row.run = function(mob, ctx)
            if ctx.isPlayer then return false end
            local m = pullTarget(mob, ctx)
            if m == nil then return false end
            local data = H.SPELL ~= nil and H.SPELL[H.norm(a.spell)] or nil
            local range = data ~= nil and data[4] / 10 or 20
            local d = try(function() return mob:checkDistance(m) end)
            if d ~= nil and d <= range then return H.castSpell(mob, a.spell, m) == true end
            local s = st(mob)
            if s.walkT ~= nil and ctx.now - s.walkT < 3 then return true end
            s.walkT = ctx.now
            local p = try(function() return m:getPos() end)
            if p == nil then return false end
            mob:setLocalVar('GOWN_PATHING', 1)
            local ok = try(function() mob:pathTo(p.x, p.y or 0, p.z) return true end)
            if ok == true and s.walkFor ~= idOf(m) then
                s.walkFor = idOf(m)
                H.say(string.format('%s walks up to %s to pull it (row %s)', tostring(try(function() return mob:getPacketName() end) or '?'),
                    tostring(try(function() return m:getPacketName() end) or '?'), row.id))
            end

            return ok == true
        end
    end,
})

return V
