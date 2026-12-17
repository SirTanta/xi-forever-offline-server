-----------------------------------
-- Gambits Revamped: the fighter pack of WAR, MNK, DRK and DRG (group G1). Their rows are data (gown_jobs/<JOB>_rows.lua); this file holds the few words the Core
-- (gown_rows.lua) does not have for a melee mate: use_ability on herself or on the foe, weapon_skill with a ladder, cast_spell, the assist engage, the
-- hate gate helpers (a damage dealer waits for the tank), the party's damage dealers (the chain), a pet (the Dragoon's wyvern).
--
-- Every id is registered ONLY for the job that asks (`new(job, ...)` returns the overlay R.tiers looks up while it builds that job's rows) and in the shared
-- registry only where the slot is free; an id the Core defines is never shadowed (R.coreIds). So another job's `use_ability` (herself only) never meets
-- this one, and the same id may mean something else in another pack. Nothing here is a behavior of its own: every action runs inside a row and its log
-- line names the row (H.useAbility, H.castSpell, H.weaponSkill do the level, sub level, recast ledger, busy and hold checks). The human player is never
-- moved, faced, engaged or targeted: every call here refuses a PC.
--
-- Conditions  has_status, missing_status, hp_below, mp_below, tp_at_least, ability_ready, foe_exists, fight_age_under, ability_used_on_foe,
--             ws_done_on_foe, is_designated_opener, partner_tp_at_least, partners_at_most, chain_opened_by, ws_about_to_fire, self_is_tank,
--             pet_missing, pet_present, pet_hp_below
-- Actions     use_ability, weapon_skill, cast_spell, engage (the assist, gown_rows R.assistEngage)
--
-- Era facts (server data, read only: sql/abilities.sql, sql/spell_list.sql, data/weapon_skills.yaml): level 75 cap.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')

local M = {}

local XI = rawget(_G, 'xi') or {}
local SKILL = { HAND_TO_HAND = 1, GREAT_SWORD = 4, AXE = 5, GREAT_AXE = 6, SCYTHE = 7, POLEARM = 8 }     -- enum/skill.codegen.lua (used when xi.skill lacks the name)
local WINDOW_MAX = 8        -- seconds an opener's chain stays closable (assumed)
-- damage dealer order (who opens first; the tank is never one). The same order the SAM / THF / PLD files use.
local DD_RANK = H.ROLE.ddRank      -- gown_common.lua H.ROLE

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function sameEnt(a, b) return a ~= nil and b ~= nil and idOf(a) == idOf(b) end

local function foeOf(mob, ctx)
    local f = R.foeOf(mob, ctx)
    if f ~= nil and try(function() return f:isAlive() end) then return f end
    return nil
end

local function needStr(a, k, need)
    if a[k] == nil and not need then return nil end
    if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end
end

local function optNum(a, k)
    if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end
end

-- new(job, spec): the overlay of one job. spec = { skill = 'GREAT_AXE' } (the weapon skill's skill name)
function M.new(job, spec)
    local V = { vocab = { targets = {}, actions = {}, conditions = {} } }
    local CORE = R.coreIds()
    local function reg(kind, id, def)
        if CORE[kind][id] then return end
        V.vocab[kind][id] = def
        if R[kind][id] == nil then R[kind][id] = def end
    end

    local function cond(id, def) reg('conditions', id, def) end
    local function action(id, def) reg('actions', id, def) end

    -- per mate memory: the foe, when the fight opened for her, abilities used on it, whether her first weapon skill went
    local S = {}
    local function fight(mob, ctx, foe)
        local id = mob:getID()
        local s = S[id]
        if s == nil or s.foe ~= foe:getID() then
            s = { foe = foe:getID(), openT = ctx.now or os.time(), used = {}, ws = false }
            S[id] = s
        end

        return s
    end

    function V.forget(id) S[id] = nil end

    -- the damage dealers other than the master, the tank and her
    local function partners(mob, ctx)
        local out, tank = {}, H.tankOf(mob)
        for _, e in ipairs(ctx.list or {}) do
            if e:isAlive() and not sameEnt(e, ctx.master) and not sameEnt(e, tank) and not sameEnt(e, mob) and DD_RANK[e:getMainJob()] then out[#out + 1] = e end
        end

        return out
    end

    local function designated(mob, ctx)
        local best, rank = nil, DD_RANK[mob:getMainJob()] or 999
        for _, e in ipairs(partners(mob, ctx)) do
            if DD_RANK[e:getMainJob()] < rank then best, rank = e, DD_RANK[e:getMainJob()] end
        end

        return best == nil
    end

    -- the open chain on this foe as the master's local vars carry it (the weapon skill lines write them): age and opener id, or nil
    local function chainOf(mob, ctx, foe)
        local m = ctx.master
        if m == nil then return nil end
        local t = try(function() return m:getLocalVar('GOWN_SC_T') end) or 0
        if t == 0 then
            -- no mark: a chain the player, a Ninja, a Ranger or a Beastmaster opened writes none. The server's SKILLCHAIN effect on the foe
            -- is then the answer (its age since the last weapon skill; the opener is 0 = not me, unless the effect names her through the same marks)
            local okS, SCm = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
            local st = foe ~= nil and okS and type(SCm) == 'table' and try(SCm.read, foe) or nil
            if st ~= nil and st.present and st.elapsed <= WINDOW_MAX then return st.elapsed, 0 end
            return nil
        end
        local f = try(function() return m:getLocalVar('GOWN_SC_FOE') end) or 0
        if foe ~= nil and f ~= 0 and f ~= foe:getID() then return nil end
        local age = (ctx.now or os.time()) - t
        if age < 0 or age > WINDOW_MAX then return nil end
        return age, try(function() return m:getLocalVar('GOWN_SC_BY') end) or 0
    end

    local function partnerReady(mob, ctx, n)
        for _, e in ipairs(partners(mob, ctx)) do
            if H.tp(e) >= n then return true end
        end

        return false
    end

    -- the row's target: herself, the foe, or what the Core's rule names
    local function targetOf(row, mob, ctx)
        local tg = row.spec ~= nil and row.spec.target or { rule = 'self' }
        local rule = tg.rule or 'self'
        if rule == 'self' then return mob end
        if rule == 'foe' then return foeOf(mob, ctx) end
        local def = R.targets[rule]
        if def ~= nil and def.who ~= nil then return def.who(mob, ctx, ctx.foe) end
        return nil
    end

    -- the member a status / HP condition is about: `who` (default herself)
    local function whoOf(mob, ctx, a)
        if a.who == nil or a.who == 'self' then return mob end
        return R.who(mob, ctx, a.who)
    end

    -----------------------------------
    -- conditions
    -----------------------------------
    cond('has_status', {
        valid = function(a) return needStr(a, 'effect', true) end,
        fn = function(mob, ctx, a)
            local e = whoOf(mob, ctx, a)
            return e ~= nil and H.hasEffect(e, a.effect) == true
        end,
    })

    cond('missing_status', {
        valid = function(a) return needStr(a, 'effect', true) end,
        fn = function(mob, ctx, a)
            local e = whoOf(mob, ctx, a)
            return e ~= nil and H.hasEffect(e, a.effect) ~= true
        end,
    })

    -- hp_below / mp_below { n | key, default, who, inclusive }: the ONE percent test (H.pctCond, gown_common.lua, design decisions 2 and 3); the
    -- subject is `who` (herself when left out), the word's default 50
    local function pctCond(stat)
        local test = H.pctCond({ stat = stat, op = 'below', default = 50 })
        return {
            valid = function(a)
                if a.n == nil and a.key == nil then return 'n', 'give n or key' end
                return optNum(a, 'default')
            end,
            fn = function(mob, ctx, a, row) return test(mob, row, a, whoOf(mob, ctx, a)) end,
        }
    end

    cond('hp_below', pctCond('hp'))
    cond('mp_below', pctCond('mp'))

    cond('tp_at_least', {
        valid = function(a)
            if a.n == nil and a.key == nil then return 'n', 'give n or key' end
            return optNum(a, 'n') or optNum(a, 'default')
        end,
        fn = function(mob, ctx, a, row)
            local n = a.n or H.opt(mob, row, a.key, a.default or 1000)
            return H.tp(mob) >= n
        end,
    })

    -- ability_ready { ability }: not on recast in the core's ledger (H.abilityReady); H.useAbility decides the rest (level, sub level, hold)
    cond('ability_ready', {
        valid = function(a) return needStr(a, 'ability', true) end,
        fn = function(mob, ctx, a)
            if type(H.abilityReady) ~= 'function' then return true end
            return H.abilityReady(mob, ctx, a.ability) ~= false
        end,
    })

    cond('foe_exists', { fn = function(mob, ctx) return foeOf(mob, ctx) ~= nil end })

    cond('fight_age_under', {
        valid = function(a) return optNum(a, 'default') end,
        fn = function(mob, ctx, a, row)
            local foe = foeOf(mob, ctx)
            if foe == nil then return false end
            return (ctx.now or os.time()) - fight(mob, ctx, foe).openT <= H.opt(mob, row, a.key or 'window', a.default or 15)
        end,
    })

    cond('ability_used_on_foe', {
        valid = function(a) return needStr(a, 'ability', true) end,
        fn = function(mob, ctx, a)
            local foe = foeOf(mob, ctx)
            return foe ~= nil and fight(mob, ctx, foe).used[H.norm(a.ability)] == true
        end,
    })

    cond('ws_done_on_foe', { fn = function(mob, ctx)
        local foe = foeOf(mob, ctx)
        return foe ~= nil and fight(mob, ctx, foe).ws == true
    end })

    cond('is_designated_opener', { fn = function(mob, ctx) return designated(mob, ctx) end })

    cond('partner_tp_at_least', {
        valid = function(a) return optNum(a, 'n') end,
        fn = function(mob, ctx, a) return partnerReady(mob, ctx, a.n or 1000) end,
    })

    cond('partners_at_most', {
        valid = function(a) return optNum(a, 'n') end,
        fn = function(mob, ctx, a) return #partners(mob, ctx) <= (a.n or 0) end,
    })

    cond('chain_opened_by', {
        valid = function(a)
            if a.who ~= 'other' and a.who ~= 'self' then return 'who', "who must be 'other' or 'self'" end
        end,
        fn = function(mob, ctx, a)
            local age, by = chainOf(mob, ctx, foeOf(mob, ctx))
            if age == nil then return false end
            local mine = by == mob:getID()
            if a.who == 'self' then return mine end
            return not mine
        end,
    })

    -- partner_can_close { secs = 20 }: the opening weapon skill waits for a partner who can close it (the same condition as SAM.lua; see there)
    cond('partner_can_close', {
        valid = function(a) return optNum(a, 'secs') end,
        fn = function(mob, ctx, a)
            if #partners(mob, ctx) == 0 or partnerReady(mob, ctx, 1000) then return true end
            -- (SAM-2) a partner under 500 TP cannot close: no wait (the clock runs only while one is within reach of 1000)
            local near = false
            for _, e in ipairs(partners(mob, ctx)) do
                if H.tp(e) >= 500 then near = true break end
            end

            local foe = foeOf(mob, ctx)
            if not near or foe == nil then return true end
            local f = fight(mob, ctx, foe)
            local now = ctx.now or os.time()
            f.pwait = f.pwait or now
            return now - f.pwait >= (tonumber(a.secs) or 20)
        end,
    })

    -- ws_about_to_fire: this tick or the next one is hers to weapon-skill (the line a setup ability runs right before)
    cond('ws_about_to_fire', { fn = function(mob, ctx)
        local foe = foeOf(mob, ctx)
        if foe == nil or H.tp(mob) < 1000 then return false end
        local age, by = chainOf(mob, ctx, foe)
        if age ~= nil and by ~= mob:getID() then return true end
        if not designated(mob, ctx) then return false end
        return not fight(mob, ctx, foe).ws or partnerReady(mob, ctx, 1000) or #partners(mob, ctx) == 0
    end })

    -- self_is_tank: the party's tank by the tank order (PLD, NIN, WAR, DRK) is her (a Warrior or Dark Knight holds the foe only when nobody before her is there)
    cond('self_is_tank', { fn = function(mob) return H.isTank(H.real(mob)) == true end })

    -- foe_not_on_player: the foe is not on the human player (the hate rows of a mate who tanks never take a foe off him; H.isTank is unchanged: a Dark Knight
    -- mate counts as the tank beside a Dark Knight player, so the ROW asks this instead). No readable target: true (the foe is on nobody the player is).
    cond('foe_not_on_player', { fn = function(mob, ctx)
        local foe = foeOf(mob, ctx)
        local master = ctx ~= nil and ctx.master or nil
        if foe == nil or master == nil then return true end
        local t = try(function() return foe:getTarget() end)
        return not sameEnt(t, H.real(master))
    end })

    -- lowest_of_job: no other living mate of her main job (the player never counts) has a lower entity id. Two mates of one job tie in H.isTank (both "the tank");
    -- the hate rows ask this so only one of them takes the foe, and they never pass it back and forth.
    cond('lowest_of_job', { fn = function(mob, ctx)
        local me, mine = idOf(H.real(mob)), try(function() return H.real(mob):getMainJob() end)
        if me == nil or mine == nil then return true end
        for _, e in ipairs(ctx ~= nil and ctx.list or {}) do
            if not sameEnt(e, ctx.master) and idOf(e) ~= me and try(function() return e:isAlive() end) == true
               and try(function() return e:getMainJob() end) == mine and (idOf(e) or math.huge) < me then return false end
        end

        return true
    end })

    -- the Dragoon's wyvern: pet_missing = she has no wyvern out; pet_hp_below { n } = the wyvern's HP percent is under n
    local function petOf(mob) return try(function() return H.real(mob):getPet() end) end
    cond('pet_missing', { fn = function(mob)
        local p = petOf(mob)
        return p == nil or try(function() return p:isAlive() end) == false
    end })
    -- pet_present: the wyvern is out (the player path cannot read it: a row that asks it shows 'needs pet_present' and never fires)
    cond('pet_present', { fn = function(mob)
        local p = petOf(mob)
        return p ~= nil and try(function() return p:isAlive() end) ~= false
    end })
    cond('pet_hp_below', {
        valid = function(a)
            if a.n == nil and a.key == nil then return 'n', 'give n or key' end
            return optNum(a, 'default')
        end,
        fn = function(mob, ctx, a, row)
            local p = petOf(mob)
            if p == nil or try(function() return p:isAlive() end) == false then return false end
            return H.pctCond({ stat = 'hp', op = 'below', default = 50 })(mob, row, a, p)      -- the one percent test, the pet as the subject
        end,
    })

    -----------------------------------
    -- actions
    -----------------------------------
    local TARGETS = { self = true, foe = true, ally_tank = true, ally_healer = true, ally_caster = true }

    -- use_ability { ability }: on herself or on the foe (the row's target). Acts only when the call was issued (H.useAbility is the ledger authority);
    -- the use is remembered for ability_used_on_foe.
    action('use_ability', {
        targets = TARGETS,
        valid = function(a) return needStr(a, 'ability', true) end,
        build = function(row, spec2)
            row.sub = spec2.sub
            local name = spec2.action.args.ability
            row.run = function(mob, ctx)
                local t = targetOf(row, mob, ctx)
                if t == nil or (ctx.isPlayer and t ~= mob) then return false end
                if H.useAbility(mob, name, t) ~= true then return false end
                local foe = foeOf(mob, ctx)
                if foe ~= nil then fight(mob, ctx, foe).used[H.norm(name)] = true end
                return true
            end
        end,
    })

    -- weapon_skill { ws = 'BEST' | name, skill, ladder = { { name, skill level }, ... }, chain = 'open' | 'close' }: the best weapon skill of the ladder her
    -- skill level allows (a skill of 0 = unknown offers every name and the core decides), asked of the core by NAME (H.weaponSkill; the trust AI fires it
    -- at TP). `chain` writes the chain marks the closers read (GOWN_SC_T / BY / FOE on the master; never for the human player's entity).
    action('weapon_skill', {
        targets = { foe = true },
        valid = function(a)
            if type(a.ws) ~= 'string' or a.ws == '' then return 'ws', "ws must be a weapon skill name or 'BEST'" end
            if a.ws == 'BEST' and type(a.ladder) ~= 'table' then return 'ladder', "ws = 'BEST' needs a ladder list" end
            if a.chain ~= nil and a.chain ~= 'open' and a.chain ~= 'close' then return 'chain', "chain must be 'open' or 'close'" end
            return needStr(a, 'skill', true)
        end,
        build = function(row, spec2)
            local a = spec2.action.args
            row.run = function(mob, ctx)
                local foe = foeOf(mob, ctx)
                if foe == nil then return false end
                local chosen
                if a.ws == 'BEST' then
                    local lvl = try(function() return mob:getSkillLevel((XI.skill and XI.skill[a.skill]) or SKILL[a.skill] or 0) end) or 0
                    local okSCo, SCo = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
                    local ladder = okSCo and type(SCo) == 'table' and SCo.orderLadder ~= nil and SCo.orderLadder(mob, foe, a.ladder) or a.ladder      -- an open chain: the highest chain level first
                    for _, w in ipairs(ladder) do
                        if (lvl == 0 or lvl >= w[2]) and H.weaponSkill(mob, w[1], foe) then chosen = w[1] break end
                    end
                elseif H.weaponSkill(mob, a.ws, foe) then
                    chosen = a.ws
                end

                if chosen == nil then return false end
                local m = ctx.master
                if m ~= nil and not ctx.isPlayer and a.chain ~= nil then
                    if a.chain == 'open' then
                        m:setLocalVar('GOWN_SC_T', ctx.now or os.time())
                        m:setLocalVar('GOWN_SC_BY', mob:getID())
                        m:setLocalVar('GOWN_SC_FOE', foe:getID())
                    else
                        m:setLocalVar('GOWN_SC_T', 0)
                    end
                end

                fight(mob, ctx, foe).ws = true
                return true
            end
        end,
    })

    -- cast_spell { spell | spells }: the first of the spells that goes, on the row's target (herself or the foe)
    action('cast_spell', {
        targets = TARGETS,
        valid = function(a)
            if a.spell == nil and type(a.spells) ~= 'table' then return 'spell', 'give spell or spells' end
        end,
        build = function(row, spec2)
            row.sub = spec2.sub
            local a = spec2.action.args
            local names = a.spells or { a.spell }
            row.run = function(mob, ctx)
                local t = targetOf(row, mob, ctx)
                if t == nil or (ctx.isPlayer and t ~= mob) then return false end
                for _, n in ipairs(names) do
                    if H.castSpell(mob, n, t) then return true end
                end

                return false
            end
        end,
    })

    -- engage: the damage dealer's assist (gown_rows R.assistEngage), so a tank's own engage never stands in for it
    reg('actions', 'engage', R.assistEngage)

    return V
end

return M
