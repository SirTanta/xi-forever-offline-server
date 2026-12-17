-----------------------------------
-- Gambits Revamped job file: SAM. The Samurai is data: her rows are written as target, condition and action tables in gown_jobs/SAM_rows.lua and built
-- here through the interpreter (gown_rows.lua). Job keyed only; never chosen by name.
-- the player's rules (MASTER_REQUIREMENTS "Hard behavior rules", voice call 11-21, Job pairing interview 11-21, 11-22 entries):
--   * Meditate and Hasso are setup: Meditate once per foe at the opening of the fight, Hasso kept up.
--   * Third Eye ONLY while hate is on the SAM (hate level A on the SAM, or the foe is targeting her).
--   * A damage dealer never opens with a weapon skill: every weapon skill line waits until the tank holds the foe (hate_stable).
--   * After the first weapon skill TP is reserved for the chain: open again only when a partner damage dealer can close; close any chain another mate opened.
--   * With a THF sub: Sneak Attack / Trick Attack right before her weapon skill, when the tank is in front.
-- Server facts (from the server's own scripts and data, read-only): names/levels: scripts/enum/job_ability.lua + sql/abilities.sql (SAM col): THIRD_EYE 15, HASSO 25 (TOAU),
--   MEDITATE 30, SEIGAN 35 (TOAU), SEKKANOKI 40 (WOTG), MEIKYO_SHISUI 2h. Sub THF: SNEAK_ATTACK 15, TRICK_ATTACK 30. Third Eye's onAbilityCheck only runs for PCs
--   (ability_state.cpp), so the rows check shadows themselves. Great katana weapon skill levels: data/weapon_skills.yaml.
--
-- JOB-SIDE VOCABULARY. The ids below are what the SAM rows need and the vocabulary core (gown_rows.lua) does not have yet. They are registered here ONLY when the
-- core lacks them (`== nil`), with the argument shapes of the preset catalog (docs/GAMBIT_TEXT_FORMAT.md), so the day the core defines one, the core's wins and
-- the SAM rows keep working. Needed from Core (see the PR): conditions has_status, ability_ready, tp_at_least, foe_exists, fight_age_under,
-- ability_used_on_foe, ws_done_on_foe, is_designated_opener, partner_tp_at_least, partners_at_most, chain_opened_by, ws_about_to_fire; actions use_ability,
-- weapon_skill (args ws = 'BEST', skill, ladder, chain = 'open' | 'close'). Also: R.build should carry `sub` (and `late`, `offense`) from the data row to the
-- engine row (this file copies `sub` over after the build).
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/SAM_rows')

local SAM = 12

-- damage dealer order (who opens first; the tank is never one). The same order the U2 SAM / THF / PLD files used.
local DD_RANK = H.DD_RANK
local SKILL = { GREAT_KATANA = 10 }
local WINDOW_MAX = 8        -- seconds an opener's chain stays closable (assumed)

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function sameEnt(a, b) return a ~= nil and b ~= nil and a:getID() == b:getID() end

local function foeOf(mob, ctx)
    local f = R.foeOf(mob, ctx)
    if f ~= nil and try(function() return f:isAlive() end) then return f end
    return nil
end

-- per-fight memory of a mate: the foe, when the fight opened for her, abilities used on it, whether her first weapon skill went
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
    if t == 0 then return nil end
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

local function cond(id, def) if R.conditions[id] == nil then R.conditions[id] = def end end
local function action(id, def) if R.actions[id] == nil then R.actions[id] = def end end
local function needStr(a, k) if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end end
local function optNum(a, k) if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end

-- has_status { effect, who = 'self' }: the member has the effect
cond('has_status', {
    valid = function(a) return needStr(a, 'effect') end,
    fn = function(mob, ctx, a)
        local e = (a.who == nil or a.who == 'self') and mob or R.who(mob, ctx, a.who)
        return e ~= nil and H.hasEffect(e, a.effect) == true
    end,
})

-- ability_ready { ability }: not on recast in the core's ledger (H.abilityReady); with no ledger the ability counts as ready and H.useAbility decides
cond('ability_ready', {
    valid = function(a) return needStr(a, 'ability') end,
    fn = function(mob, ctx, a)
        if type(H.abilityReady) ~= 'function' then return true end
        return H.abilityReady(mob, ctx, a.ability) ~= false
    end,
})

-- tp_at_least { n | key + default }: her TP is at least n (or the setting `key`)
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

-- foe_exists: the party has a living foe
cond('foe_exists', { fn = function(mob, ctx) return foeOf(mob, ctx) ~= nil end })

-- fight_age_under { key, default }: the fight on this foe opened for her at most that many seconds ago (setting `key`, default seconds)
cond('fight_age_under', {
    valid = function(a) return optNum(a, 'default') end,
    fn = function(mob, ctx, a, row)
        local foe = foeOf(mob, ctx)
        if foe == nil then return false end
        return (ctx.now or os.time()) - fight(mob, ctx, foe).openT <= H.opt(mob, row, a.key or 'window', a.default or 15)
    end,
})

-- ability_used_on_foe { ability }: she already used it on this foe (written by use_ability when the call was issued)
cond('ability_used_on_foe', {
    valid = function(a) return needStr(a, 'ability') end,
    fn = function(mob, ctx, a)
        local foe = foeOf(mob, ctx)
        return foe ~= nil and fight(mob, ctx, foe).used[H.norm(a.ability)] == true
    end,
})

-- ws_done_on_foe: her first weapon skill of this fight is done (written by weapon_skill)
cond('ws_done_on_foe', { fn = function(mob, ctx)
    local foe = foeOf(mob, ctx)
    return foe ~= nil and fight(mob, ctx, foe).ws == true
end })

-- self_engaged: she is engaged (in the fight herself, not only standing by while the others fight)
cond('self_engaged', { fn = function(mob) return try(function() return mob:isEngaged() end) == true end })

-- is_designated_opener: no other damage dealer of the party ranks above her (the tank and the master never count)
cond('is_designated_opener', { fn = function(mob, ctx) return designated(mob, ctx) end })

-- partner_tp_at_least { n }: some other damage dealer has at least n TP, so a chain could close
cond('partner_tp_at_least', {
    valid = function(a) return optNum(a, 'n') end,
    fn = function(mob, ctx, a) return partnerReady(mob, ctx, a.n or 1000) end,
})

-- partners_at_most { n }: the party has at most n other damage dealers (0 = she is the only one)
cond('partners_at_most', {
    valid = function(a) return optNum(a, 'n') end,
    fn = function(mob, ctx, a) return #partners(mob, ctx) <= (a.n or 0) end,
})

-- chain_opened_by { who = 'other' | 'self' }: the open chain on this foe was opened by another member / by her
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

-- partner_can_close { secs = 20 }: the opening weapon skill waits for a partner who can close it (round 4: the owner's live test never chained, the opener fired at 1000 TP while the
-- Thief had 400 and the window shut before the Thief reached 1000). True when there is no partner, or a partner has 1000 TP, or she has waited `secs` for one.
cond('partner_can_close', {
    valid = function(a) return optNum(a, 'secs') end,
    fn = function(mob, ctx, a)
        local ps = partners(mob, ctx)
        if #ps == 0 or partnerReady(mob, ctx, 1000) then return true end
        -- (audit item, SAM-2 decided (a): open after the tank holds hate when no other damage dealer can close) a partner who is nowhere near 1000 TP (under 500, the Thief
        -- at level 50 who cannot reach a weapon skill) cannot close: no wait. The 20 s clock runs only while a partner is within reach of 1000.
        local near = false
        for _, e in ipairs(ps) do
            if H.tp(e) >= 500 then near = true break end
        end

        local foe = foeOf(mob, ctx)
        if not near or foe == nil then return true end
        local f = fight(mob, ctx, foe)
        local now = ctx.now or os.time()
        f.pwait = f.pwait or now
        return now - f.pwait >= (tonumber(a.secs) or 20)
    end })

-- ws_about_to_fire: this tick or the next one is hers to weapon-skill (the line Sneak Attack and Trick Attack run right before): she has the TP and a chain
-- is open for her to close, or she is the opener and (her first weapon skill is not done, a partner can close, or she has no partner)
cond('ws_about_to_fire', { fn = function(mob, ctx)
    local foe = foeOf(mob, ctx)
    if foe == nil or H.tp(mob) < 1000 or H.wsHeld(mob) then return false end
    -- with the party skillchain line on, the turn is already decided there (H.chainTurn): not waiting means her weapon skill is next. The marks below
    -- are written when a weapon skill is only selected, so they never saw the closer's turn and he never used Sneak or Trick Attack.
    if H.pairOn ~= nil and H.pairOn(mob) then return true end
    local age, by = chainOf(mob, ctx, foe)
    if age ~= nil and by ~= mob:getID() then return true end
    if not designated(mob, ctx) then return false end
    return not fight(mob, ctx, foe).ws or partnerReady(mob, ctx, 1000) or #partners(mob, ctx) == 0
end })

-- use_ability { ability }: use the job ability on herself. Acts only when the call was issued (H.useAbility is the ledger authority); the use is
-- remembered for ability_used_on_foe. The line is logged with its row id by H.useAbility.
action('use_ability', {
    targets = { self = true },
    valid = function(a) return needStr(a, 'ability') end,
    build = function(row, spec)
        local name = spec.action.args.ability
        row.run = function(mob, ctx)
            if H.useAbility(mob, name, mob) ~= true then return false end
            local foe = foeOf(mob, ctx)
            if foe ~= nil then fight(mob, ctx, foe).used[H.norm(name)] = true end
            return true
        end
    end,
})

-- weapon_skill { ws = 'BEST' | name, skill, ladder = { { name, skill level }, ... }, chain = 'open' | 'close' }: pick the weapon skill (BEST = the first
-- of the ladder her skill level allows; a skill of 0 = unknown offers every name and the core decides) and ask the core for it by NAME (H.weaponSkill;
-- the trust AI fires it at TP). `chain` writes the chain marks the BLM burst and the closers read (GOWN_SC_T / BY / FOE on the master; never for the
-- human player's entity). The hate gate is the row's own condition (hard rule dd_weapon_skill_gate).
local SAM_WS = {
    targets = { foe = true },
    valid = function(a)
        if type(a.ws) ~= 'string' or a.ws == '' then return 'ws', "ws must be a weapon skill name or 'BEST'" end
        if a.ws == 'BEST' and type(a.ladder) ~= 'table' then return 'ladder', "ws = 'BEST' needs a ladder list" end
        if a.chain ~= nil and a.chain ~= 'open' and a.chain ~= 'close' then return 'chain', "chain must be 'open' or 'close'" end
        return needStr(a, 'skill')
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local foe = foeOf(mob, ctx)
            if foe == nil then return false end
            local chosen, tried, lvl = nil, 0, nil
            -- (SAM-3 decided (a)) the engine chooser first: the best weapon skill that closes an open chain, else Tachi: Kasha when her list has it; the ladder is the rest
            local okSC, SCm = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
            if okSC and type(SCm) == 'table' and SCm.preferred ~= nil and not ctx.isPlayer then
                local names, closer = {}, false
                local okP, n1, c1 = pcall(SCm.preferred, mob, foe, { favourite = 'tachi_kasha' })
                if okP and type(n1) == 'table' then names, closer = n1, c1 end
                for _, nm in ipairs(names) do
                    local ok, why = H.weaponSkill(mob, nm, foe, closer and { open = true } or nil)
                    if ok or why == 'selected' then chosen = nm break end
                end
            end

            if chosen == nil and a.ws == 'BEST' then
                lvl = try(function() return mob:getSkillLevel((rawget(_G, 'xi') and xi.skill and xi.skill[a.skill]) or SKILL[a.skill] or 0) end) or 0
                for _, w in ipairs(a.ladder) do
                    if lvl == 0 or lvl >= w[2] then
                        tried = tried + 1
                        local ok, why = H.weaponSkill(mob, w[1], foe)
                        -- (BIGPARTY-3, SAM ws_first eligible 6 and 9, acted 0) the narrowing is the row's whole effect and it only reports a change: with her
                        -- choice already in force (the per-tick Auto pick or an earlier tick narrowed to the same weapon skill) H.weaponSkill answers false,
                        -- 'selected', the trust AI fires it at TP, and the row never wrote its marks: ws_done_on_foe stayed false, so "first" fired on every
                        -- 1000 TP of the fight and the row never counted as having acted. Her choice in force is the row done.
                        if ok or why == 'selected' then chosen = w[1] break end
                    end
                end
            elseif chosen == nil then
                local ok, why = H.weaponSkill(mob, a.ws, foe)
                if ok or why == 'selected' then chosen = a.ws end
            end

            -- (BIGPARTY-7, SAM ws_first eligible 10 and 11, acted 0 on main after) say once why the row declined, so the next run names the cause: the
            -- skill level she read and how many ladder names the core was asked about (0 = her skill level is under the lowest rung). No behavior change.
            if chosen == nil and type(H.once) == 'function' then
                pcall(H.once, 'samwsdecl' .. mob:getID() .. tostring(lvl) .. ':' .. tostring(tried), string.format('%s: weapon skill row %s declined (skill level %s, %d ladder names asked, the core answered no pick)',
                    tostring(mob:getPacketName()), tostring(row.id), tostring(lvl), tried))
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
}
action('weapon_skill', SAM_WS)

-----------------------------------
-- the tier tables, built through the interpreter
-----------------------------------
-- `engage` is the damage dealer's assist (gown_rows R.assistEngage), handed in as the overlay so a tank's own `engage` never stands in for it
-- (audit item) the SAM's weapon_skill is HER overlay word: the registry is first-wins, so with the Thief loaded first her rows ran his action
local tiers = R.tiers(data, { actions = { engage = R.assistEngage, weapon_skill = SAM_WS } })

-- R.build does not carry `sub` to the engine row yet (the engine runs a row only while that sub job is active and unlocked): copy it from the data
local subOf = {}
for _, spec in ipairs(data.rows) do
    if spec.sub ~= nil then subOf[spec.id] = spec.sub end
end

for _, rows in pairs(tiers) do
    for _, r in ipairs(rows) do
        if subOf[r.id] ~= nil then r.sub = subOf[r.id] end
    end
end

-- `late` rows (the same wrapping the THF job file uses, THF.lua postBuild): the row still runs when the row above it only waited. R.build
-- does not carry `late` from the data row to the engine row yet, so it is copied here. The engine calls `run` for a late row WITHOUT calling
-- `when` (gambits_own.lua: the rows after a waiting camp row are only the late ones, and they go straight to the run), so the row's condition
-- moves into its run. A late row that acts ends the tick, like every other row.
--
-- The SAM's third_eye and seigan react to the hate on the SAM. The engage row above them (assist_engage) only waits once she is engaged, and
-- a waiting row makes the engine skip the job rows below it for that tick: without `late` the two hate rows would never run in a fight (:
-- "Third Eye while the hate is not on the SAM"). The condition itself is unchanged, so the row still fires only with hate level A on the SAM.
--
-- This is a postBuild and not a plain loop over the tiers, because a row edited in the rule editor (or copied into the set) is rebuilt by
-- gown_rules.lua buildOne, which builds it with R.build (no `late`) and then calls def.postBuild on it. Without the postBuild the rebuilt row
-- lost `late`, got its `when` back and was skipped behind the waiting engage row again: the bug came back on every edited row.
local function postBuild(row)
    local spec = row.spec or {}
    if spec.late then
        row.late = true
        local when, run = row.when, row.run
        row.when = nil
        row.run = function(mob, ctx)
            if when ~= nil and not when(mob, ctx) then return false end
            return run ~= nil and run(mob, ctx) or false
        end
    end
end

-- the shipped rows: the same postBuild the edited rows get, once per row (a row can sit in more than one tier)
local done = {}
for _, rows in pairs(tiers) do
    for _, r in ipairs(rows) do
        if not done[r] then
            done[r] = true
            postBuild(r)
        end
    end
end

return {
    job = 'SAM', jobId = SAM,
    tiers = tiers,
    postBuild = postBuild,
    forget = function(id) S[id] = nil end,      -- (post-test 1) the core prunes a mate that is gone
}
