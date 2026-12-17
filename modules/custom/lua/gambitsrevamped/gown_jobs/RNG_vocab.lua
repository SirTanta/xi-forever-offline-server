-----------------------------------
-- Gambits Revamped: RNG job pack, the vocabulary the Ranger rows need that gown_rows.lua (the Core) does not have.
-- Every id below is registered ONLY for the Ranger (V.vocab, the overlay R.tiers looks up while it builds RNG's rows) and in the shared registry
-- only where the slot is free. An id the Core defines is never shadowed (R.coreIds): the Ranger rows use the Core's hate, camp, hold, stand and
-- family words as they are.
--
-- Targets    camp_spot (the Squads camp spot), foe_pull_target (the nearest clean mob around the camp spot)
-- Conditions in_town, sub_job_is, no_shadows, missing_status, hp_below, tp_at_least, tp_below, foe_farther, self_pulling, pull_target_set
-- Actions    use_ability, weapon_skill, ranged_attack, pull_ranged, stand_at
--
-- Nothing in here is a behavior of its own: every action runs inside a row and its log line names the row. Spells, abilities and weapon skills go
-- through H.castSpell / H.useAbility / H.weaponSkill only (level and sub level, recast ledger, busy rule, holds). The human player is never moved,
-- faced or engaged: every walk and engage here refuses a PC.
--
-- NO Lua call fires a ranged attack for a mate in this build. `ranged_attack` and the shot of `pull_ranged` use H.rangedAttack(mob, foe) when the
-- core provides it; without it `ranged_attack` does nothing (said once) and `pull_ranged` falls back to walking into range and engaging from
-- there (an engage at range, as the Squads puller does), with one warning line.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')

local V = {}
local host = H.host

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function nameOf(e) return tostring(try(function() return e:getPacketName() end) or '?') end

-- per mate state: S[mateId] = { pullT, pullMob, walkT, walkFor }
local S = {}
local function st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = {}
        S[id] = s
    end

    return s
end

function V.forget(id) S[id] = nil end
V._S = S

-- a number, or the row's setting named by `key` (tuned live with !gown set), else the default
local function keyed(mob, row, a, def)
    if type(a.n) == 'number' then return a.n end
    if a.key ~= nil then return H.opt(mob, row, a.key, row ~= nil and row.keys ~= nil and row.keys[a.key] or def) end
    return def
end

local function keyArgs(a)
    if a.n ~= nil and type(a.n) ~= 'number' then return 'n', 'n must be a number' end
    if a.key ~= nil and (type(a.key) ~= 'string' or a.key == '') then return 'key', 'key must be a setting name' end
end

local function foeOf(ctx)
    local f = ctx ~= nil and ctx.foe or nil
    if f ~= nil and try(function() return f:isAlive() end) then return f end
    return nil
end

local function campSpot(mob)
    if host.campSpot == nil then return nil end
    return try(host.campSpot, H.real(mob))
end

-- the pull target: the nearest clean mob around the camp spot (H.pullTarget: no links, level window), scanned at most every 4 s
local function pullTarget(mob, ctx)
    local s = st(mob)
    local now = ctx ~= nil and ctx.now or os.time()
    if s.pullT ~= nil and now - s.pullT < 4 then
        local m = s.pullMob
        if m ~= nil and try(function() return m:isAlive() end) then return m end
        return nil
    end

    s.pullT, s.pullMob = now, nil
    local spot = campSpot(mob)
    if spot == nil then return nil end
    local m = H.campPull(mob, spot)      -- gown_common.lua: the camp's pull target (one finder for every job)
    s.pullMob = m
    return m
end

-- she is out on a pull: her own (GOWN_PULL, set by pull_ranged) or one Squads runs for her (SQUAD_PULL_PHASE). Her own pull ends here: when the
-- pulled mob is gone, when she is back at the camp spot with it, or after the pull timeout.
local function pulling(mob, ctx)
    if host.pullPhase ~= nil and (host.pullPhase(mob) or 0) ~= 0 then return true end
    if mob:getLocalVar('GOWN_PULL') == 0 then return false end
    local s, now = st(mob), ctx ~= nil and ctx.now or os.time()
    local m, spot = s.pulled, campSpot(mob)
    local why
    if now - mob:getLocalVar('GOWN_PULLT') > ((H.CAMP_DEF or {}).timeout or 60) then why = 'timeout'
    elseif m == nil or not try(function() return m:isAlive() end) then why = 'the mob is gone'
    elseif spot == nil then why = 'the camp is gone'
    else
        local me, mp = try(function() return mob:getPos() end), try(function() return m:getPos() end)
        if me ~= nil and mp ~= nil and H.flat(me, spot) <= 6 and H.flat(mp, spot) <= ((H.CAMP_DEF or {}).range or 25) and try(function() return m:isEngaged() end) then
            why = 'at camp'
        end
    end

    if why == nil then return true end
    s.pulled = nil
    H.endPull(mob, why)
    return false
end

-----------------------------------
-- registration: the Ranger's own words go in V.vocab; the shared registry keeps whoever registered an id first; a Core id is never shadowed
-----------------------------------
V.vocab = V.vocab or { targets = {}, actions = {}, conditions = {} }
local CORE = R.coreIds()
local function reg(kind, id, def)
    if CORE[kind][id] then return end
    V.vocab[kind][id] = def
    if R[kind][id] == nil then R[kind][id] = def end
end

-----------------------------------
-- targets
-----------------------------------
reg('targets', 'camp_spot', { who = function(mob) return campSpot(mob) end })
reg('targets', 'foe_pull_target', { who = function(mob, ctx) return pullTarget(mob, ctx) end })

-----------------------------------
-- conditions: fn(mob, ctx, args, row)
-----------------------------------
local function cond(id, def) reg('conditions', id, def) end

cond('in_town', { fn = function(mob) return H.inTown(mob) end })

-- sub_job_is { job }: her sub job is that job (the sub LEVEL is checked by the action: H.unlocked reads the real unlock level)
cond('sub_job_is', {
    valid = function(a)
        if type(a.job) ~= 'string' or H.JOB[a.job] == nil then return 'job', 'job must be a job name (NIN, WAR, SAM ...)' end
    end,
    fn = function(mob, ctx, a) return H.subJob(mob) == H.JOB[a.job] end,
})

-- no_shadows: no Utsusemi shadow is left on her
local SHADOWS = { 'COPY_IMAGE', 'COPY_IMAGE_2', 'COPY_IMAGE_3', 'COPY_IMAGE_4' }
cond('no_shadows', { fn = function(mob)
    local me = H.real(mob)
    for _, n in ipairs(SHADOWS) do
        if H.hasEffect(me, n) then return false end
    end

    return true
end })

-- missing_status { effect }: she does not have the effect
cond('missing_status', {
    valid = function(a)
        if type(a.effect) ~= 'string' or a.effect == '' then return 'effect', 'effect must be a non-empty string' end
    end,
    fn = function(mob, ctx, a) return not H.hasEffect(H.real(mob), a.effect) end,
})

-- hp_below { who = 'self', n | key }: her HP percent is under the number (or the row's setting)
local HP_BELOW = H.pctCond({ stat = 'hp', op = 'below', default = 30 })
cond('hp_below', {
    valid = function(a)
        if a.who ~= nil and a.who ~= 'self' then return 'who', "who must be 'self'" end
        return keyArgs(a)
    end,
    fn = function(mob, ctx, a, row) return HP_BELOW(mob, row, a, mob) end,      -- the ONE percent test (H.pctCond, design decision 2), default 30
})

cond('tp_at_least', { valid = keyArgs, fn = function(mob, ctx, a, row) return H.tp(mob) >= keyed(mob, row, a, 1000) end })
cond('tp_below', {
    valid = function(a)
        if a.who ~= nil and a.who ~= 'self' then return 'who', "who must be 'self'" end
        return keyArgs(a)
    end,
    fn = function(mob, ctx, a, row) return H.tp(mob) < keyed(mob, row, a, 1000) end,
})

-- foe_farther { n | key }: the party's foe is farther from her than that many yalms
cond('foe_farther', { valid = keyArgs, fn = function(mob, ctx, a, row)
    local f = foeOf(ctx)
    if f == nil then return false end
    local d = try(function() return mob:checkDistance(f) end)
    return d ~= nil and d > keyed(mob, row, a, 8)
end })

cond('self_pulling', { fn = function(mob, ctx) return pulling(mob, ctx) end })
cond('pull_target_set', { fn = function(mob, ctx) return pullTarget(mob, ctx) ~= nil end })

-----------------------------------
-- actions
-----------------------------------
local function action(id, def) reg('actions', id, def) end

-- use_ability { ability }: on herself, or on the party's foe when the row's target is the foe. True only when the call was issued.
action('use_ability', {
    targets = { self = true, foe = true },
    valid = function(a)
        if type(a.ability) ~= 'string' or a.ability == '' then return 'ability', 'ability must be a non-empty string' end
    end,
    build = function(row, spec)
        local a, onFoe = spec.action.args, spec.target.rule == 'foe'
        row.run = function(mob, ctx)
            local t = mob
            if onFoe then
                t = foeOf(ctx)
                if t == nil then return false end
            end

            return H.useAbility(mob, a.ability, t) == true
        end
    end,
})

-- weapon_skill { ws = 'best', range }: the best ranged weapon skill her skill allows (archery and marksmanship ladders, by name through
-- H.weaponSkill: the core owns the mechanism, the hold scopes and the chain rule). A skill that reads 0 is unknown and every name is offered.
local XI = rawget(_G, 'xi') or {}
local LADDER = {
    { 'EMPYREAL_ARROW', 250, 'ARCHERY' }, { 'DETONATOR', 250, 'MARKSMANSHIP' }, { 'ARCHING_ARROW', 225, 'ARCHERY' }, { 'HEAVY_SHOT', 225, 'MARKSMANSHIP' },
    { 'BLAST_ARROW', 200, 'ARCHERY' }, { 'BLAST_SHOT', 200, 'MARKSMANSHIP' }, { 'SIDEWINDER', 175, 'ARCHERY' }, { 'SLUG_SHOT', 175, 'MARKSMANSHIP' },
    { 'DULLING_ARROW', 80, 'ARCHERY' }, { 'SNIPER_SHOT', 80, 'MARKSMANSHIP' }, { 'PIERCING_ARROW', 40, 'ARCHERY' }, { 'SPLIT_SHOT', 40, 'MARKSMANSHIP' },
    { 'FLAMING_ARROW', 5, 'ARCHERY' }, { 'HOT_SHOT', 5, 'MARKSMANSHIP' },
}
local SKILL_ID = { ARCHERY = 25, MARKSMANSHIP = 26 }
V.LADDER = LADDER
action('weapon_skill', {
    targets = { foe = true },
    valid = function(a)
        if a.ws ~= 'best' then return 'ws', "ws must be 'best'" end
        if a.range ~= nil and type(a.range) ~= 'number' then return 'range', 'range must be a number' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.heavy = true
        row.run = function(mob, ctx)
            local f = foeOf(ctx)
            if f == nil then return false end
            local lvl = {}
            for k, id in pairs(SKILL_ID) do
                lvl[k] = try(function() return mob:getSkillLevel((XI.skill and XI.skill[k]) or id) end) or 0
            end

            for _, w in ipairs(LADDER) do
                local have = lvl[w[3]]
                if (have == 0 or have >= w[2]) and H.weaponSkill(mob, w[1], f, { range = a.range or 20 }) then return true end
            end

            return false
        end
    end,
})

-- ranged_attack { how = 'shoot' }: one ranged attack at the party's foe through H.rangedAttack (when the core provides it). Offense: it waits
-- while an offense hold is on (the opening, back off, camp wait). Without the call it does nothing and says so once.
action('ranged_attack', {
    targets = { foe = true },
    valid = function(a)
        if a.how ~= 'shoot' then return 'how', "how must be 'shoot'" end
    end,
    build = function(row)
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local f = foeOf(ctx)
            if f == nil or H.busy(mob) or H.offenseHeld(mob, f, 'ability', 'RANGED_ATTACK') then return false end
            if type(H.rangedAttack) ~= 'function' then
                H.once('rngshoot' .. mob:getID(), string.format('%s: no call fires a ranged attack in this build, so the line does nothing (row %s)', nameOf(mob), row.id))
                return false
            end

            if H.rangedAttack(mob, f) ~= true then return false end
            H.say(string.format('%s shoots %s (row %s)', nameOf(mob), nameOf(f), row.id))
            return true
        end
    end,
})

-- pull_ranged { how = 'shoot', fallback = 'walk_up_engage', key, warn_once }: pull the nearest clean mob around the camp spot. She walks into
-- range (setting `key`, default 20 yalms), then shoots it (H.rangedAttack) or, with no shot call in this build, engages it from there, and walks
-- back to the camp spot. It is a pull gambit (row.pull): the row's own conditions keep it to the puller the Squads dropdown names.
action('pull_ranged', {
    targets = { foe_pull_target = true },
    valid = function(a)
        if a.how ~= 'shoot' then return 'how', "how must be 'shoot'" end
        if a.fallback ~= nil and a.fallback ~= 'walk_up_engage' then return 'fallback', "fallback must be 'walk_up_engage'" end
        if a.key ~= nil and type(a.key) ~= 'string' then return 'key', 'key must be a setting name' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.pull = true
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end           -- the player never pulls here
            local m = pullTarget(mob, ctx)
            if m == nil or H.busy(mob) then return false end
            local s = st(mob)
            local range = a.key ~= nil and H.opt(mob, row, a.key, row.keys ~= nil and row.keys[a.key] or 20) or 20
            local d = try(function() return mob:checkDistance(m) end)
            if d == nil then return false end
            if d > range then
                if s.walkT ~= nil and ctx.now - s.walkT < 3 and s.walkFor == idOf(m) then return true end
                s.walkT = ctx.now
                local p = try(function() return m:getPos() end)
                if p == nil then return false end
                mob:setLocalVar('GOWN_PATHING', 1)
                local ok = try(function() mob:pathTo(p.x, p.y or 0, p.z) return true end)
                if ok == true and s.walkFor ~= idOf(m) then
                    s.walkFor = idOf(m)
                    H.say(string.format('%s walks up to %s to pull it (row %s)', nameOf(mob), nameOf(m), row.id))
                end

                return ok == true
            end

            local how
            if type(H.rangedAttack) == 'function' then
                if H.rangedAttack(mob, m) ~= true then return false end
                how = 'a shot'
            elseif a.fallback == 'walk_up_engage' then
                if a.warn_once then
                    H.once('rngpull' .. mob:getID(), string.format('[warning] no Lua call fires a ranged pull: %s walks into range and engages from there', nameOf(mob)))
                end

                if H.engage(mob, m) ~= true then return false end
                how = 'an engage at range'
            else
                return false
            end

            s.pulled, s.walkFor, s.walkT = m, nil, nil
            mob:setLocalVar('GOWN_PULL', 2)
            mob:setLocalVar('GOWN_PULLMOB', idOf(m) or 0)
            mob:setLocalVar('GOWN_PULLT', ctx.now)
            local spot = campSpot(mob)
            if spot ~= nil then
                mob:setLocalVar('GOWN_PATHING', 1)
                try(function() mob:pathTo(spot.x, spot.y or 0, spot.z) end)
            end

            H.say(string.format('%s pulls %s with %s and brings it to camp (row %s)', nameOf(mob), nameOf(m), how, row.id))
            return true
        end
    end,
})

-- stand_at { yalms }: walk to the row's target spot (the camp spot) when she is farther from it than `yalms`; in and out of a fight. A mate only
-- (the player is never moved). The path is issued again every 3 s while she is on her way, and logged once per walk with the row id.
action('stand_at', {
    targets = { camp_spot = true },
    valid = function(a)
        if a.yalms ~= nil and type(a.yalms) ~= 'number' then return 'yalms', 'yalms must be a number' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.moves = true
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) or H.busy(mob) then return false end
            local spot, me = campSpot(mob), try(function() return mob:getPos() end)
            local s = st(mob)
            if spot == nil or me == nil or H.flat(me, spot) <= (a.yalms or 0) then s.campT = nil return false end
            if s.campT ~= nil and ctx.now - s.campT < 3 then return true end
            local first = s.campT == nil
            s.campT = ctx.now
            mob:setLocalVar('GOWN_PATHING', 1)
            if try(function() mob:pathTo(spot.x, me.y or 0, spot.z) return true end) ~= true then return false end
            if first then
                H.say(string.format('%s walks to the camp spot, %.1f to go (row %s)', nameOf(mob), H.flat(me, spot), row.id))
            end

            return true
        end
    end,
})

return V
