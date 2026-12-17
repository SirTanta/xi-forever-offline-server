-----------------------------------
-- Gambits Revamped job file: THF. The Thief is data: her rows (Target + Conditions + Action) are written in gown_jobs/THF_rows.lua and built here
-- through the interpreter (gown_rows.lua), like the Bard. This file holds only what the interpreter has no id for yet (the `_vocab` list below),
-- the debug reasons of the rows, and the tier tables.
-- the player's rules (SPEC section Hard behavior rules, job answers 2026-11-22):
--   * pull: ranged attack at the max safe range WITHOUT engaging, OFF unless this Thief is the puller the camp panel names and START was pressed.
--     No row in this job ever engages. /NIN puts Utsusemi up before leaving; /WAR never Berserk or Provoke (no row names either);
--     /DNC Curing Waltz (Haste Samba is a level 90 line: it cannot fire at the 75 cap).
--   * Trick Attack goes when the party comes in after the pull (the tank holds the foe in front), from behind the tank.
--   * Sneak Attack plus Trick Attack (SATA) are used FOR the SAM: when the SAM has the TP for a weapon skill she stands behind the foe and uses both.
--   * NO TP gate on Sneak Attack and Trick Attack. A weapon skill only after hate level A (the tank holds the foe, stable).
-- Server facts (read only): names/levels in scripts/enum/job_ability.lua + sql/abilities.sql (THF column): SNEAK_ATTACK 15, FLEE 25, TRICK_ATTACK 30,
--   HIDE 45, PERFECT_DODGE 2h. Sub: NIN UTSUSEMI_ICHI 12 / UTSUSEMI_NI 37, DNC CURING_WALTZ 15, CURING_WALTZ_II 30, HASTE_SAMBA 45.
--   Sneak Attack lands only from behind the foe; Trick Attack needs a party member in line between her and the foe.
--   The dormant row does not act. H.rangedPull only hands the selected camp target to the optional native proof route.
-- Weapon skills (data/weapon_skills.yaml, dagger skill levels): WASP_STING 5, GUST_SLASH 40, VIPER_BITE 100, DANCING_EDGE 200, SHARK_BITE 225.
--   Left out on purpose: CYCLONE (AoE), EVISCERATION (quest unlock, cannot be checked from Lua).
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/THF_rows')

local THF, NIN, SAM = 6, 13, 12
local JOBID = { WAR = 1, MNK = 2, WHM = 3, BLM = 4, RDM = 5, THF = 6, PLD = 7, DRK = 8, BST = 9, BRD = 10, RNG = 11, SAM = 12, NIN = 13, DRG = 14,
                SMN = 15, BLU = 16, COR = 17, PUP = 18, DNC = 19, SCH = 20, GEO = 21, RUN = 22 }

local XI = rawget(_G, 'xi') or {}
local SKILL = { DAGGER = (XI.skill and XI.skill.DAGGER) or 2 }      -- enum/skill.codegen.lua

local WINDOW_MAX = 8        -- seconds an opener's chain stays closable (assumed; skillchain window ~3..8 s)
local PULL_TIMEOUT = 45

-----------------------------------
-- small local helpers (only H, R and plain entity methods)
-----------------------------------
local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local S = {}   -- per-mate memory
local function st(mob)
    local id = mob:getID()
    if S[id] == nil then S[id] = {} end
    return S[id]
end

local function sameEnt(a, b) return a ~= nil and b ~= nil and a:getID() == b:getID() end

-- THE STOCK THIEF WALK (step 5, host.stockThief in gown_host.lua): when it runs for her, squad.lua's squadThiefTick walks her and serves a REQUEST for
-- Sneak Attack / Trick Attack; the rows below only ask (SQUAD_SATA_REQ) and use the ability when the tick says she stands right (SQUAD_SATA_READY).
-- `stockWalk(mob)` is true while it runs for this mate; `modeTick(mob, ctx)` (set once `cond` exists, called from every row's `when`) decides it each second.
local HOST = H.host
local STOCK_ID = { SNEAK_ATTACK = 44, TRICK_ATTACK = 76 }       -- squad_jobs.lua J.SA, J.TA
local stockWalk, modeTick

local function foeOf(ctx)
    local f = ctx.foe
    if f ~= nil and f:isAlive() then return f end
    return nil
end

local function dist2(a, b)
    local pa, pb = a:getPos(), b:getPos()
    local dx, dz = pa.x - pb.x, pa.z - pb.z
    return math.sqrt(dx * dx + dz * dz)
end

local function shadows(e)
    return H.hasEffect(e, 'COPY_IMAGE') or H.hasEffect(e, 'COPY_IMAGE_2') or H.hasEffect(e, 'COPY_IMAGE_3')
        or H.hasEffect(e, 'COPY_IMAGE_4') or H.hasEffect(e, 'BLINK')
end

-- lowest HP member (self included) within 20 yalms; a player character only ever looks at itself
local function lowest(mob, ctx)
    local low, lowP
    for _, e in ipairs(ctx.isPlayer and { mob } or ctx.list or {}) do
        local p = H.hpp(e)
        if e:isAlive() and (lowP == nil or p < lowP) and dist2(mob, e) <= 20 then low, lowP = e, p end
    end

    return low, lowP
end

-----------------------------------
-- skillchain coordination (same block in SAM.lua and PLD.lua; state lives on the master's local vars so the files share it):
-- GOWN_SC_T = os.time of the opener WS (0 = none), GOWN_SC_BY = opener id, GOWN_SC_FOE. Damage dealers open; the tank never opens; THF closes.
-----------------------------------
local DD_RANK = H.ROLE.ddRank   -- SAM, WAR, DRK, MNK, DRG, NIN, BST, BLU, COR, PUP, DNC, RNG ... THF last (gown_common.lua H.ROLE)
local CH = {}
function CH.dds(mob, ctx)   -- damage-dealer mates (not the master, not the tank), list order
    local out = {}
    local tank = H.tankOf(mob)
    for _, e in ipairs(ctx.list or {}) do
        if e:isAlive() and not sameEnt(e, ctx.master) and not sameEnt(e, tank) and DD_RANK[e:getMainJob()] then
            out[#out + 1] = e
        end
    end

    return out
end

function CH.designated(mob, ctx)   -- the mate that opens
    local best, rank = nil, 999
    for _, e in ipairs(CH.dds(mob, ctx)) do
        local r = DD_RANK[e:getMainJob()]
        if r < rank then best, rank = e, r end
    end

    return best
end

-- the chain window is shared by the mates through the master's local vars. The PC proxy (advisory suggestions: no weapon skill is really fired)
-- keeps its own state in this per-engine table instead and never writes a fake opener to the player's entity.
local PC_CHAIN = {}
local function chainOf(ctx)
    local m = ctx.master
    if ctx.isPlayer then
        local id = m:getID()
        PC_CHAIN[id] = PC_CHAIN[id] or { t = 0, by = 0, foe = 0 }
        local c = PC_CHAIN[id]
        return c, function(k) return c[k] end, function(k, v) c[k] = v end
    end

    local keys = { t = 'GOWN_SC_T', by = 'GOWN_SC_BY', foe = 'GOWN_SC_FOE' }
    return m, function(k) return m:getLocalVar(keys[k]) end, function(k, v) m:setLocalVar(keys[k], v) end
end

function CH.window(ctx, foe)   -- age (s) and opener id of an open chain on this foe, or nil
    local _, get = chainOf(ctx)
    local t = get('t')
    if t == 0 or (foe and get('foe') ~= foe:getID()) then return nil end
    local age = ctx.now - t
    if age < 0 or age > WINDOW_MAX then return nil end
    return age, get('by')
end

function CH.open(ctx, mob, foe)
    local _, _, set = chainOf(ctx)
    set('t', ctx.now)
    set('by', mob:getID())
    set('foe', foe:getID())
end

function CH.close(ctx) local _, _, set = chainOf(ctx) set('t', 0) end

-- THF's turn to weapon skill: an open chain by someone else (close it), or THF is the opener / the only DD
local function closing(mob, ctx, foe)
    local age, by = CH.window(ctx, foe)
    if age ~= nil and by ~= mob:getID() then return age end
    return nil
end

-- her weapon skill is held (H.wsHeld). A chain known only from the marks (the server's state cannot be read) has no chain turn to ask
local function heldNow(mob, ctx, foe)
    local okSC, SCm = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
    if foe ~= nil and closing(mob, ctx, foe) ~= nil and okSC and SCm.read(foe) == nil then return false end
    return H.wsHeld(mob)
end

local function opener(mob, ctx)
    local d = CH.designated(mob, ctx)
    return d == nil or sameEnt(d, mob)
end

-----------------------------------
-- pull state: the Gambits camp pull of THIS mate (gown_common camp_pull: GOWN_PULL 1 = out pulling, 2 = bringing the mob back), her own ranged
-- pull (GOWN_THF_PULL = foe id) or the native camp pull returning (SQUAD_PULL_PHASE 2). Read only: this file never starts the native pull.
-----------------------------------
local function endPull(mob)
    if mob:getLocalVar('GOWN_THF_PULL') ~= 0 then mob:setLocalVar('GOWN_THF_PULL', 0) end
    st(mob).pullT = nil
end

local function gambitsPull(mob) return mob:getLocalVar('GOWN_PULL') ~= 0 end

-- by = 'any' (default) | 'gambits' (the Gambits camp pull) | 'squads' (her own pull or the native one)
local function pulling(mob, ctx, by)
    local s = st(mob)
    if gambitsPull(mob) then return by ~= 'squads' end
    if H.fighting(ctx.list) then endPull(mob); return false end   -- the tank has it: the pull is over
    if s.pullT ~= nil and ctx.now - s.pullT > PULL_TIMEOUT then s.pullT = nil; mob:setLocalVar('GOWN_THF_PULL', 0) end
    if by == 'gambits' then return false end
    return mob:getLocalVar('GOWN_THF_PULL') ~= 0 or ((H.host and H.host.pullPhase and H.host.pullPhase(mob)) or 0) == 2
end

local function pullFoe(mob, ctx)
    if gambitsPull(mob) then   -- out of combat ctx.foe is nil: the mob she pulls is GOWN_PULLMOB in her zone
        local id = mob:getLocalVar('GOWN_PULLMOB')
        local mobs = try(function() return mob:getZone():getMobs() end)
        for _, m in ipairs(mobs or {}) do
            if m:getID() == id and m:isAlive() then return m end
        end

        return nil
    end

    local id = mob:getLocalVar('GOWN_THF_PULL')
    local f = foeOf(ctx)
    if f ~= nil and (id == 0 or f:getID() == id) then return f end
    return nil
end

-----------------------------------
-- VOCABULARY THIS JOB NEEDS THAT CORE (gown_rows.lua) LACKS. Registered here, never over a Core id: when Core gets the same id its own wins and
-- the entry below is skipped. `_vocab.added` lists what this file really added; docs/GAMBIT_VOCABULARY_ADDITIONS.md is Core's, not edited here.
-----------------------------------
local ADDED = {}
local MINE = { targets = {}, actions = {}, conditions = {} }     -- THF's own words, whatever another job registered under the same id first
local function add(kind, id, def)
    MINE[kind][id] = def
    if R[kind][id] ~= nil then return end
    R[kind][id] = def
    ADDED[#ADDED + 1] = kind .. ':' .. id
end

local function optStr(a, k) if a[k] ~= nil and type(a[k]) ~= 'string' then return k, k .. ' must be a string' end end
local function optNum(a, k) if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function needStr(a, k) if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end end
local function first(...)
    for _, f in ipairs({ ... }) do
        local k, why = f()
        if k then return k, why end
    end
end

-- targets
-- the lowest HP member in reach (the Curing Waltz target); the HP threshold is the row's `hp_below { who = 'lowest' }` condition
add('targets', 'ally_lowest_hp', { who = function(mob, ctx) if ctx == nil then return nil end return (lowest(mob, ctx)) end })
-- the SAM of the party (Sneak Attack plus Trick Attack are used for her weapon skill)
add('targets', 'ally_sam', { who = function(mob)
    for _, e in ipairs(H.party(mob)) do
        if e:getID() ~= mob:getID() and e:isAlive() and e:getMainJob() == SAM and e:getZoneID() == mob:getZoneID() then return e end
    end
end })
if R.actions.stand ~= nil and R.actions.stand.targets.ally_sam == nil then
    R.actions.stand.targets.ally_sam = true
    ADDED[#ADDED + 1] = 'actions:stand.targets.ally_sam'
end

-- conditions
add('conditions', 'no_shadows', { fn = function(mob) return not shadows(mob) end })
-- no Utsusemi is owed first: not a /NIN with the spell, or the shadows are already up
add('conditions', 'shadows_ready', { fn = function(mob)
    if H.subJob(mob) == NIN and H.subLvl(mob) >= 12 and not shadows(mob) then return false end
    return true
end })
-- hp_below { who = 'self' | 'lowest', n | key + default }: the member's HP percent is under n (setting `key`, default `default`)
add('conditions', 'hp_below', {
    valid = function(a)
        if a.who ~= nil and a.who ~= 'self' and a.who ~= 'lowest' then return 'who', "who must be 'self' or 'lowest'" end
        return first(function() return optNum(a, 'n') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end)
    end,
    -- the ONE percent test (H.pctCond, design decision 2), the word's default 50. (The old copy read the setting `hp` when the line named no key; every
    -- shipped THF line names its key, so nothing changes for them.)
    fn = function(mob, ctx, a, row)
        local e = mob
        if a.who == 'lowest' then e = lowest(mob, ctx) end
        return H.pctCond({ stat = 'hp', op = 'below', default = 50 })(mob, row, a, e)
    end,
})
-- tp_at_least { n }: her own TP is at least n
add('conditions', 'tp_at_least', { valid = function(a) return optNum(a, 'n') end, fn = function(mob, ctx, a) return H.tp(mob) >= (a.n or 1000) end })
-- tp_spare { cost, reserve, near, red }: she can pay `cost` TP and still keep the TP a chain needs: she keeps `reserve` after paying, or is nowhere near it
-- (under `near`), or somebody is in the red (under `red` percent)
add('conditions', 'tp_spare', {
    valid = function(a) return first(function() return optNum(a, 'cost') end, function() return optNum(a, 'reserve') end,
        function() return optNum(a, 'near') end, function() return optNum(a, 'red') end) end,
    fn = function(mob, ctx, a)
        local tp, cost = H.tp(mob), a.cost or 200
        if tp < cost then return false end
        local _, p = lowest(mob, ctx)
        return (p ~= nil and p < (a.red or 25)) or tp - cost >= (a.reserve or 1000) or tp < (a.near or 800)
    end,
})
-- member_tp { job, at_least | key + default }: a party member of that job (not her) has at least that TP: her weapon skill is about to land
add('conditions', 'member_tp', {
    valid = function(a)
        if JOBID[a.job] == nil then return 'job', 'job must be a job name like SAM' end
        return first(function() return optNum(a, 'at_least') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end)
    end,
    fn = function(mob, ctx, a, row)
        local need = a.at_least or H.opt(mob, row, a.key or 'ptp', a.default or 1000)
        for _, e in ipairs(ctx.list or {}) do
            if e:getID() ~= mob:getID() and e:isAlive() and e:getMainJob() == JOBID[a.job] and H.tp(e) >= need then return true end
        end

        return false
    end,
})
-- member_holds_hate { job }: a party member of that job (not her) holds the foe's attention (hate level A). The SAM holds it: the
--SATA to the tank (sata_tank, behind_tank_sata) is the owner's rule ('if the SAM has hate, the THF can come behind the tank to do
--SATA'), so the holder must BE the SAM: the older guard accepted any member who was neither the tank nor the Thief, so it also fired
--with the foe on a WHM or a BLM (docs/research/jobs/THF.md:47). The enmity table must be readable: without it only the foe's own
--target is known, and that is never a guess about a job.
add('conditions', 'member_holds_hate', {
    valid = function(a)
        if JOBID[a.job] == nil then return 'job', 'job must be a job name like SAM' end
    end,
    fn = function(mob, ctx, a)
        local _, foe, state = R.hate(mob, ctx)
        if state == nil or not state.ok or foe == nil then return false end
        local job = JOBID[a.job]
        for i = 1, state.n do
            local e = state.list[i]
            if e.live and e.level == 4 and e.entity ~= nil then
                local ok, mj = pcall(function() return e.entity:getMainJob() end)
                if ok and mj == job then return true end
            end
        end

        return false
    end,
})
-- foe_target_job { job }: the foe's own target is a member of that job (the SAM has really TAKEN the foe: hate level A on the list is not enough, the foe
-- may still be on the tank; Trick Attack from behind the tank is for the foe being on the SAM)
add('conditions', 'foe_target_job', {
    valid = function(a)
        if JOBID[a.job] == nil then return 'job', 'job must be a job name like SAM' end
    end,
    fn = function(mob, ctx, a)
        local foe = R.foeOf(mob, ctx)
        local t = foe ~= nil and pcall(function() return foe:getTarget() end) and foe:getTarget() or nil
        if t == nil then return false end
        local ok, mj = pcall(function() return t:getMainJob() end)
        return ok and mj == JOBID[a.job]
    end,
})
-- ability_ready { ability }: she has learned it (main or sub job level) and it is not on recast (the core's recast ledger)
add('conditions', 'ability_ready', {
    valid = function(a) return needStr(a, 'ability') end,
    fn = function(mob, ctx, a)
        if not H.unlocked(mob, 'ability', a.ability) then return false end
        local f = H.abilityReady
        if type(f) ~= 'function' then return true end           -- no ledger yet: let H.useAbility decide
        return f(mob, ctx, a.ability) ~= false
    end,
})
-- sata_lineup_due { key, ptp }: a SATA line-up is due ("the bard still not standing behind the foe"): the SAM is about to
-- weapon skill (member_tp), her Trick Attack and Sneak Attack are not up and Sneak Attack is ready. It is the test of the lineup_sata row (without the foe
-- on the tank), so her home row lineup_sa can say "not sata_lineup_due": while it is true lineup_sata walks her behind the SAM; when it is false (Trick
-- Attack still up because she has not hit yet, Sneak Attack up or on recast) she is not left where she stood, out of weapon reach: lineup_sa walks her in.
add('conditions', 'sata_lineup_due', {
    valid = function(a) return first(function() return optNum(a, 'ptp') end, function() return optStr(a, 'key') end) end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return false end
        local ptp = { job = 'SAM', key = a.key or 'ptp', default = a.ptp or 800 }
        if MINE.conditions.member_tp.fn(mob, ctx, ptp, row) ~= true then return false end
        if H.hasEffect(mob, 'TRICK_ATTACK') == true or H.hasEffect(mob, 'SNEAK_ATTACK') == true then return false end
        return MINE.conditions.ability_ready.fn(mob, ctx, { ability = 'SNEAK_ATTACK' }, row) == true
    end,
})
-- ta_for_tank { }: Trick Attack is up and she stands behind the tank (as seen from the foe): the line is set up, the next hit hands its hate to the tank.
-- Her home row must not walk her off it first (she would put the SAM in line instead and give him the hate)
add('conditions', 'ta_for_tank', {
    fn = function(mob, ctx, a, row)
        return H.hasEffect(mob, 'TRICK_ATTACK') == true
            and R.conditions.is_behind.fn(mob, ctx, { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 }, row) == true
    end,
})
-- ta_close_due { ptp }: from level 60 she closes with Trick Attack from directly behind the tank (not Sneak Attack from the foe's rear):
-- Trick Attack is up or ready, her TP is at or near the weapon skill (ptp) and a closing weapon skill is coming (a chain is on the foe, or the SAM is about
-- to open one). The foe on her: false.
add('conditions', 'ta_close_due', {
    valid = function(a) return optNum(a, 'ptp') end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer or (H.level(mob) or 1) < 60 then return false end
        local s = st(mob)
        local foe = foeOf(ctx)
        -- she walks only once HER weapon skill is ready, and Trick Attack is up or off recast
        local can = foe ~= nil and H.tp(mob) >= 1000
            and (H.hasEffect(mob, 'TRICK_ATTACK') == true or MINE.conditions.ability_ready.fn(mob, ctx, { ability = 'TRICK_ATTACK' }, row) == true)
        local on = can and try(function() return foe:getTarget() end) or nil
        if not can or (on ~= nil and on:getID() == mob:getID()) then s.taCloseT = nil return false end
        if closing(mob, ctx, foe) ~= nil or MINE.conditions.member_tp.fn(mob, ctx, { job = 'SAM', default = a.ptp or 900 }, row) == true then
            s.taCloseT = ctx.now
        end
        -- held for 10 s once due: the Samurai's TP crossing the line again must not send her back and forth
        return s.taCloseT ~= nil and ctx.now - s.taCloseT <= 10
    end,
})
-- ws_held { }: her weapon skill cannot go now (heldNow: not her turn in the chain, or a hold is on it)
add('conditions', 'ws_held', { fn = function(mob, ctx) return heldNow(mob, ctx, foeOf(ctx)) end })
-- sata_due { key, ptp }: it is time to spend Sneak Attack / Trick Attack ON HER OWN hit ("SA and TA were spent separately, on auto-attacks,
-- minutes away from any weapon skill"): her TP is at or near the weapon skill threshold (setting `key`, default 800 = "about to", the same lead the SAM
-- line-up uses: the stock AI fires the weapon skill the moment it reaches 1000), or she has NO weapon skill she can use (then they are plain damage).
add('conditions', 'sata_due', {
    valid = function(a) return first(function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end,
    fn = function(mob, ctx, a, row)
        if H.tp(mob) >= H.opt(mob, row, a.key or 'ptp', a.default or 800) then return true end
        local plan = H.wsPlan and H.wsPlan(mob, ctx.foe) or nil
        return plan ~= nil and plan.id == nil          -- she cannot weapon skill at all: nothing to wait for
    end,
})
-- waits_for_sam { near, cap }: (the Thief fired Viper Bite 26 s after the Samurai's Tachi) a SAM mate is in the party, alive, engaged and at or near the weapon skill TP (`near`, default 700), and no
-- chain is open yet: her weapon skills wait for the SAM's opener so she CLOSES (Sneak Attack then goes before her closer). Never forever: she waits at most `cap` seconds (default 20) from the
-- first moment she waited, then goes plain; the wait starts over once the SAM has no TP, is gone, or a chain is open (the closing rows have their own 4 to 8 s band). The order is one way:
-- the SAM waits for a partner only while that partner has 500+ TP and for 20 s at most (partner_can_close), the Thief waits for the SAM only while the SAM can open (700+ TP) and for 20 s at most.
-- Both at 1000: the SAM's partner is ready at once so she opens at once, and the Thief closes: no mutual waiting.
add('conditions', 'waits_for_sam', {
    valid = function(a) return first(function() return optNum(a, 'near') end, function() return optNum(a, 'cap') end) end,
    fn = function(mob, ctx, a)
        if ctx.isPlayer then return false end
        local s = st(mob)
        local sam
        for _, e in ipairs(ctx.list or {}) do
            if e:getID() ~= mob:getID() and e:getMainJob() == 12 and e:isAlive() and not sameEnt(e, ctx.master) and e:isEngaged() and H.tp(e) >= (a.near or 700) then sam = e break end
        end

        local foe = foeOf(ctx)
        -- (the Thief closes what the Samurai opens) the chain is open but young (under 4 s: the 3 s opening delay): the stock trust AI would fire her narrowed weapon skill the moment
        -- the hold lifts, into a chain that is not open to join yet. She keeps waiting until the closer band starts (age 4), then the closing rows and the trust AI go.
        local age = foe ~= nil and closing(mob, ctx, foe) or nil
        if age ~= nil then s.samWaitT = nil return age < (a.band or 4) end
        if sam == nil or foe == nil then s.samWaitT = nil return false end
        s.samWaitT = s.samWaitT or ctx.now
        return ctx.now - s.samWaitT <= (a.cap or 20)
    end,
})
-- the chain on the foe is still too young to be joined and she is the one picked to close it (chain_turn wrote GOWN_CLOSING)
local function closerWaits(mob, ctx)
    if ctx.isPlayer or mob:getLocalVar('GOWN_CLOSING') == 0 then return nil end
    local ok, SCm = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
    local state = ok and foeOf(ctx) ~= nil and SCm.read(foeOf(ctx)) or nil
    if not state or not state.present or state.elapsed >= SCm.OPEN_AFTER then return nil end
    return state
end
add('conditions', 'sc_closer_waits', { fn = function(mob, ctx) return closerWaits(mob, ctx) ~= nil end })
-- sc_sa_time { }: Sneak Attack for a closer goes 1 s after the opener lands, so its animation is over when the window opens and the weapon
-- skill follows at once. Failing that (picked late, not behind yet) it still goes while the window is open.
add('conditions', 'sc_sa_time', { fn = function(mob, ctx, a, row)
    local early = closerWaits(mob, ctx)
    if early ~= nil then return early.elapsed >= 1 end
    return R.conditions.sc_window_open.fn(mob, ctx, {}, row) == true and not heldNow(mob, ctx, foeOf(ctx))
end })

-- sa_for_close { min, max, tp }: (the first weapon skill of a pair is plain, the one that CLOSES gets Sneak Attack right before it) Sneak Attack is due only when a closing weapon
-- skill will follow at once: her TP is at the weapon skill threshold AND either a partner's chain is open and its age is inside min..max (3 to 6 s: the closer lands in the 4 to 8 s band), or
-- she has already weapon skilled in this fight (her second round: her own first was plain). Never before an opener: with no partner chain and no weapon skill of hers yet it is false.
add('conditions', 'sa_for_close', {
    valid = function(a) return first(function() return optNum(a, 'min') end, function() return optNum(a, 'max') end, function() return optNum(a, 'tp') end) end,
    fn = function(mob, ctx, a)
        if ctx.isPlayer then return false end
        if H.tp(mob) < (a.tp or 1000) then return false end
        local foe = foeOf(ctx)
        if foe == nil then return false end
        local age = closing(mob, ctx, foe)
        if heldNow(mob, ctx, foe) then return false end
        if age ~= nil then return age >= (a.min or 3) and age <= (a.max or 6) end
        return mob:getLocalVar('GOWN_THF_WSF') == mob:getLocalVar('GOWN_FIGHT0') and mob:getLocalVar('GOWN_THF_WSN') >= 1
    end,
})
-- sa_first { }: Sneak Attack should go BEFORE this weapon skill (sa_for_close, she has it ready, is not under it and stands behind the foe). The weapon skill rows wait for it, but never
-- longer than 3 s from the first time they waited (the Sneak Attack rows have their own tank gates: a gate that stays shut must not hold the weapon skill for good).
add('conditions', 'sa_first', {
    fn = function(mob, ctx, a, row)
        local s = st(mob)
        local yes = false
        if not ctx.isPlayer and (H.level(mob) or 1) >= 15 and H.hasEffect(mob, 'SNEAK_ATTACK') ~= true
            and MINE.conditions.sa_for_close.fn(mob, ctx, {}, row) and MINE.conditions.ability_ready.fn(mob, ctx, { ability = 'SNEAK_ATTACK' }, row) == true
            and R.conditions.is_behind.fn(mob, ctx, { who = 'self', of = 'foe' }, row) == true then
            yes = true
        end

        if not yes then s.saWaitT = nil return false end
        s.saWaitT = s.saWaitT or ctx.now
        return ctx.now - s.saWaitT <= 3
    end,
})
-- ta_spent { cap }: the weapon skill under Sneak Attack need not wait for Trick Attack: it is up, she cannot use it (level, recast), or she has waited `cap`
-- seconds (default 2) with Sneak Attack up: the Trick Attack rows have gates of their own (the tank holds the foe, a closing turn), and one that stays shut
-- must not leave Sneak Attack to wear off unused
add('conditions', 'ta_spent', {
    fn = function(mob, ctx, a, row)
        local s = st(mob)
        if H.hasEffect(mob, 'SNEAK_ATTACK') ~= true then s.taWaitT = nil end
        if H.hasEffect(mob, 'TRICK_ATTACK') == true then return true end
        -- (audit item) below R.TA_LEVEL no row uses Trick Attack: it is spent by design
        if (try(function() return mob:getMainLvl() end) or 1) < (R.TA_LEVEL or 30) then return true end
        if MINE.conditions.ability_ready.fn(mob, ctx, { ability = 'TRICK_ATTACK' }, row) ~= true then return true end
        if H.hasEffect(mob, 'SNEAK_ATTACK') ~= true then return false end
        if closing(mob, ctx, foeOf(ctx)) ~= nil then return true end      -- (live 12/09) closing a chain with Sneak Attack up: go now, the window comes first
        s.taWaitT = s.taWaitT or ctx.now
        return ctx.now - s.taWaitT >= ((a and a.cap) or 2)
    end,
})
-- sata_pending { }: the stock thief tick is preparing Sneak Attack or Trick Attack for her (a request is made and not served or cancelled yet). Her
-- weapon skill waits for it, so the Sneak Attack lands on the weapon skill and not the other way round. False when she does not run the stock walk.
add('conditions', 'sata_pending', {
    fn = function(mob)
        if HOST == nil or not HOST.stockThief(mob) then return false end
        return HOST.sataPending(mob) ~= 0 or HOST.sataReady(mob) ~= 0
    end,
})
-- has_status { who = 'self', effect | any = { effect, ... } }: the member has the effect (any of them)
add('conditions', 'has_status', {
    valid = function(a)
        if a.effect == nil and type(a.any) ~= 'table' then return 'effect', 'give effect or any' end
        return first(function() return optStr(a, 'effect') end, function() return optStr(a, 'who') end)
    end,
    fn = function(mob, ctx, a)
        local who = R.who(mob, ctx, a.who or 'self')
        if who == nil then return false end
        if a.effect ~= nil and H.hasEffect(who, a.effect) then return true end
        for _, n in ipairs(a.any or {}) do
            if H.hasEffect(who, n) then return true end
        end

        return false
    end,
})
-- chain_open { by = 'other', key + default, early_age, early_below }: another damage dealer's weapon skill opened a chain on this foe at least `key`
-- seconds ago (default 4: "about 4 s after the opener") and the window is still open (8 s). Under level `early_below` there is no Sneak Attack to wait
-- for, so `early_age` seconds do
add('conditions', 'chain_open', {
    valid = function(a) return first(function() return optStr(a, 'by') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end,
        function() return optNum(a, 'early_age') end, function() return optNum(a, 'early_below') end) end,
    fn = function(mob, ctx, a, row)
        local foe = foeOf(ctx)
        if foe == nil then return false end
        local age = closing(mob, ctx, foe)
        if age == nil then return false end
        if age >= H.opt(mob, row, a.key or 'by', a.default or 4) then return true end
        return a.early_below ~= nil and H.level(mob) < a.early_below and age >= (a.early_age or 2)
    end,
})
-- chain_turn { close, open, min_age, dump_key + dump_default }: it is her turn to weapon skill: `close` = another damage dealer's chain is open,
-- `open` = she is the designated opener (the only damage dealer, or the first by rank: THF is last), dump = her TP is capped (setting `dump_key`,
-- default 3000). With `min_age`, a chain by someone else must be that old first (let the opener's weapon skill finish)
add('conditions', 'chain_turn', {
    valid = function(a) return first(function() return optNum(a, 'min_age') end, function() return optStr(a, 'dump_key') end, function() return optNum(a, 'dump_default') end) end,
    fn = function(mob, ctx, a, row)
        local foe = foeOf(ctx)
        if foe == nil then return false end
        local age = closing(mob, ctx, foe)
        if age ~= nil and a.min_age ~= nil and age < a.min_age then return false end
        if a.close and age ~= nil then return true end
        if a.open and opener(mob, ctx) then return true end
        if a.dump_key ~= nil then return H.tp(mob) >= H.opt(mob, row, a.dump_key, a.dump_default or 3000) end
        return false
    end,
})
-- self_pulling { by = 'any' | 'gambits' | 'squads' }: she is out on a pull (the Gambits camp pull, her own ranged pull, or the native one coming back)
add('conditions', 'self_pulling', { valid = function(a) return optStr(a, 'by') end, fn = function(mob, ctx, a) return pulling(mob, ctx, a.by) end })
-- pull_foe_on { who = 'self' | 'tank' }: the foe she pulled is on that member (self: it targets her, or is engaged and has no target yet; tank: it targets the tank)
add('conditions', 'pull_foe_on', {
    valid = function(a) return optStr(a, 'who') end,
    fn = function(mob, ctx, a)
        local f = pullFoe(mob, ctx)
        if f == nil then return false end
        if a.who == 'tank' then
            local t, tgt = R.who(mob, ctx, 'tank'), try(function() return f:getTarget() end)      -- (THF-2) no tank job: the owner
            return t ~= nil and tgt ~= nil and tgt:getID() == t:getID()
        end

        -- self: the pulled foe is coming for her: it targets her, or it is engaged and has not picked anybody else yet
        local tgt = try(function() return f:getTarget() end)
        if tgt == nil then return f:isEngaged() end
        return tgt:getID() == mob:getID()
    end,
})

-- actions
local function abilityList(a) return a.abilities or { a.ability } end
-- use_ability { ability | abilities = { ... } }: the first ability of the list she has not got up and can use now (learned, off recast). The target is
-- the row's: self, or the lowest HP member for a Waltz. Acts only when the call was issued.
add('actions', 'use_ability', {
    targets = { self = true, ally_lowest_hp = true },
    valid = function(a)
        if a.ability == nil and type(a.abilities) ~= 'table' then return 'ability', 'give ability or abilities' end
        return optStr(a, 'ability')
    end,
    build = function(row, spec)
        local list, rule = abilityList(spec.action.args), spec.target.rule
        row.run = function(mob, ctx)
            local who = mob
            if rule ~= 'self' then who = (MINE.targets[rule] or R.targets[rule]).who(mob, ctx, ctx.foe) end
            if who == nil then return false end
            for _, name in ipairs(list) do
                if not H.hasEffect(mob, name) then
                    local id = STOCK_ID[name]
                    if id ~= nil and stockWalk(mob) then
                        -- the stock tick walks her: ask for the ability, use it when it answers READY. One request at a time, so stop at the first
                        if HOST.sataReady(mob) == id then
                            if H.useAbility(mob, name, who) == true then return true end
                        else
                            HOST.sataRequest(mob, id)
                        end

                        return false
                    elseif H.useAbility(mob, name, who) == true then
                        return true
                    end
                end
            end

            return false
        end
    end,
})
-- cast_first { spells = { ... } }: casts the first spell of the list she can cast now on herself (Utsusemi: Ni, else Ichi). A spell that is learned but
-- on recast hands over to the next one (Core's `family` stops at the first learned spell)
add('actions', 'cast_first', {
    targets = { self = true },
    valid = function(a)
        if type(a.spells) ~= 'table' or #a.spells == 0 then return 'spells', 'spells must be a non-empty list' end
        return nil
    end,
    build = function(row, spec)
        local list = spec.action.args.spells
        row.run = function(mob)
            for _, name in ipairs(list) do
                if H.castSpell(mob, name, mob) then return true end
            end

            return false
        end
    end,
})
-- weapon_skill { ladder = { { name, skill needed }, ... }, skill = 'DAGGER' }: the best weapon skill her skill allows (by name through H.weaponSkill, the
-- core owns the mechanism; a skill that reads 0 is unknown and every name is offered), then the chain window: she closes one that is open, else she opens.
add('actions', 'weapon_skill', {
    targets = { foe = true },
    valid = function(a)
        if type(a.ladder) ~= 'table' or #a.ladder == 0 then return 'ladder', 'ladder must be a non-empty list of { name, skill }' end
        for _, w in ipairs(a.ladder) do
            if type(w) ~= 'table' or type(w[1]) ~= 'string' or type(w[2]) ~= 'number' then return 'ladder', 'ladder entries are { name, skill needed }' end
        end

        return optStr(a, 'skill')
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.heavy = true
        row.run = function(mob, ctx)
            local foe = foeOf(ctx)
            if foe == nil then return false end
            local age = closing(mob, ctx, foe)
            local lvl = try(function() return mob:getSkillLevel(SKILL[a.skill or 'DAGGER'] or 2) end) or 0
            local did
            -- (THF-4 decided (a)) whatever closes the open chain first (the engine chooser, gown_sc); else the ladder, Shark Bite first
            if not ctx.isPlayer then
                local okSC, SCm = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
                if okSC and type(SCm) == 'table' and SCm.preferred ~= nil then
                    local okP, names, closer = pcall(SCm.preferred, mob, foe)
                    if okP and type(names) == 'table' then
                        for _, nm in ipairs(names) do
                            if H.weaponSkill(mob, nm, foe, closer and { open = true } or nil) then did = nm break end
                        end
                    end
                end
            end

            for _, w in ipairs(a.ladder) do
                if did ~= nil then break end
                if (lvl == 0 or lvl >= w[2]) and H.weaponSkill(mob, w[1], foe) then did = w[1] break end
            end

            if did == nil then return false end
            if age ~= nil then CH.close(ctx) else CH.open(ctx, mob, foe) end
            -- her weapon skills of this fight (sa_for_close: the second round gets Sneak Attack); mate local vars so a harness can set them
            local fight = mob:getLocalVar('GOWN_FIGHT0')
            if mob:getLocalVar('GOWN_THF_WSF') ~= fight then mob:setLocalVar('GOWN_THF_WSF', fight) mob:setLocalVar('GOWN_THF_WSN', 0) end
            mob:setLocalVar('GOWN_THF_WSN', mob:getLocalVar('GOWN_THF_WSN') + 1)
            H.dbg(string.format('%s weapon skill %s (row %s)', tostring(try(function() return mob:getPacketName() end)), did, row.id))
            return true
        end
    end,
})
-- pull_ranged { }: a ranged shot at the foe from the farthest safe point (setting `range`, default 13), NEVER engaging. Needs H.rangedPull(mob, foe, range)
-- from the core; with none the row does nothing and says so once. It is a pull gambit (row.pull) for the puller warning.
add('actions', 'pull_ranged', {
    targets = { foe = true },
    build = function(row)
        row.pull = true
        row.run = function(mob, ctx)
            if ctx.isPlayer then return false end                                   -- the player never pulls
            local f = R.foeOf(mob, ctx)
            if f == nil or f:isEngaged() then return false end
            if type(H.rangedPull) ~= 'function' then
                H.once('thfpull' .. mob:getID(), string.format('%s: the pull has no ranged shot to fire in this build, so nothing is pulled (row %s)',
                    tostring(try(function() return mob:getPacketName() end)), row.id))
                return false
            end

            if not H.rangedPull(mob, f, H.opt(mob, row, 'range', 13)) then return false end      -- never mob:engage here
            mob:setLocalVar('GOWN_THF_PULL', f:getID())
            st(mob).pullT = ctx.now
            H.say(string.format('%s pulls (row %s)', tostring(try(function() return mob:getPacketName() end)), row.id))
            return true
        end
    end,
})

-----------------------------------
-- debug reasons (!gown debug): why a row did not fire, logged by the core when the reason changes
-----------------------------------
local function cond(name, mob, ctx, args, row) return (MINE.conditions[name] or R.conditions[name]).fn(mob, ctx, args or {}, row) end

-- the SAM has hate and the tank does not (the owner's spike rule): Trick Attack must then go from behind the TANK so its hate lands on the tank, and the
-- stock walk cannot do that (SQUAD_FLANK 2 stands behind the foe's own target, the SAM): our own rows walk her then (sata_tank, behind_tank_sata)
local SPIKE = {
    { cond = 'foe_on', args = { who = 'tank' }, neg = true },
    { cond = 'foe_on', args = { who = 'self' }, neg = true },
    { cond = 'member_holds_hate', args = { job = 'SAM' } },
}
local function samHasHate(mob, ctx)
    for _, c in ipairs(SPIKE) do
        local yes = cond(c.cond, mob, ctx, c.args) and true or false
        if yes == (c.neg == true) then return false end
    end

    return true
end

stockWalk = function(mob) return HOST ~= nil and HOST.stockThief(mob) end

-- once per second and mate: the stock walk is on for a Thief who can run it (owned, main THF, the seam marked) unless the SAM has hate and the tank does
-- not; switching it off hands every stock variable back (host.setStockThief)
modeTick = function(mob, ctx)
    if HOST == nil or ctx == nil or ctx.isPlayer or not HOST.canStockThief(mob) then return end
    local s = st(mob)
    if s.modeT == ctx.now then return end
    s.modeT = ctx.now
    local want = not (ctx.foe ~= nil and samHasHate(mob, ctx))
    if want ~= HOST.stockThief(mob) then HOST.setStockThief(mob, want) end
end
local function tankWhy(mob, ctx, f)
    local tank = R.who(mob, ctx, 'tank')      -- (THF-2) no tank job in the party: the owner counts as the tank
    if tank == nil then return 'no tank in the party' end
    if sameEnt(tank, mob) then return 'I am the tank' end
    local t = f:getTarget()
    if t == nil or t:getID() ~= tank:getID() then return 'the foe is not on the tank' end
    if not cond('is_in_front', mob, ctx, { who = 'tank', of = 'foe' }) then return 'tank not in front of the foe' end
    return nil, tank
end

local WHY = {}
WHY.sneak_attack = function(mob, ctx)
    local f = foeOf(ctx)
    if f == nil then return 'no foe (not engaged)' end
    local r = tankWhy(mob, ctx, f) if r then return r end
    if not cond('is_behind', mob, ctx, { who = 'self', of = 'foe' }) then return 'not behind the foe' end
    if H.hasEffect(mob, 'SNEAK_ATTACK') then return 'Sneak Attack already up' end
    if not cond('ability_ready', mob, ctx, { ability = 'SNEAK_ATTACK' }) then return 'Sneak Attack recast' end
    return 'ready (another row acted first)'
end
WHY.trick_attack = function(mob, ctx)
    local f = foeOf(ctx)
    if f == nil then return 'no foe (not engaged)' end
    local r = tankWhy(mob, ctx, f) if r then return r end
    if not cond('is_behind', mob, ctx, { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 }) then return 'not lined up behind the tank' end
    if H.hasEffect(mob, 'TRICK_ATTACK') then return 'Trick Attack already up' end
    if not cond('ability_ready', mob, ctx, { ability = 'TRICK_ATTACK' }) then return 'Trick Attack recast' end
    if cond('ability_ready', mob, ctx, { ability = 'SNEAK_ATTACK' }) then return 'Sneak Attack not used yet (the row waits for it on recast)' end
    if not cond('ta_opening', mob, ctx, { key = 'window', window = 10 }) then return 'the opening window is over' end
    return 'ready (another row acted first)'
end
WHY.sata_sam_sneak = function(mob, ctx)
    local f = foeOf(ctx)
    if f == nil then return 'no foe (not engaged)' end
    if not cond('member_tp', mob, ctx, { job = 'SAM', at_least = 1000 }) then return 'the SAM is not about to weapon skill (no SAM, or under the TP)' end
    if not cond('is_behind', mob, ctx, { who = 'self', of = 'foe' }) then return 'not behind the foe' end
    return 'Sneak Attack and Trick Attack are up or on recast'
end
WHY.sata_sam_trick = WHY.sata_sam_sneak
local function lineWhy(mob, ctx)
    local f = foeOf(ctx)
    if f == nil then return 'no foe (not engaged)' end
    if ctx.isPlayer then return 'the player is never moved' end
    local r = tankWhy(mob, ctx, f) if r then return r end
    return 'in place, or nothing to line up for (Sneak Attack and Trick Attack up or on recast)'
end
WHY.lineup, WHY.lineup_sa = lineWhy, lineWhy
WHY.lineup_sata = function(mob, ctx)
    if foeOf(ctx) == nil then return 'no foe (not engaged)' end
    if ctx.isPlayer then return 'the player is never moved' end
    if not cond('member_tp', mob, ctx, { job = 'SAM', at_least = 1000 }) then return 'the SAM is not about to weapon skill (no SAM, or under the TP)' end
    return 'in place, or Sneak Attack is up or on recast'
end
local function wsWhy(mob, ctx)
    local f = foeOf(ctx)
    if f == nil then return 'no foe (not engaged)' end
    if H.tp(mob) < 1000 then return string.format('TP %d under 1000', H.tp(mob)) end
    return nil
end
WHY.ws = function(mob, ctx)
    local r = wsWhy(mob, ctx) if r then return r end
    if cond('sata_pending', mob, ctx) then return 'waits for the Sneak / Trick Attack the stock thief walk is preparing' end
    if not cond('chain_turn', mob, ctx, { open = true, dump_key = 'dump', dump_default = 3000 }) then return 'not the opener and TP not capped (waits for the chain)' end
    return ctx.hateWhy and ('waits for the tank to hold the foe: ' .. tostring(ctx.hateWhy)) or 'waits for the tank to hold the foe'
end
WHY.ws_sata_sneak = function(mob, ctx)
    local r = wsWhy(mob, ctx) if r then return r end
    if not cond('has_status', mob, ctx, { any = { 'SNEAK_ATTACK', 'TRICK_ATTACK' } }) then return 'no Sneak Attack / Trick Attack up (or the opener\'s weapon skill is still going)' end
    return 'waits for the tank to hold the foe, or it is not her turn in the chain'
end
WHY.ws_sata_trick = WHY.ws_sata_sneak
WHY.close_chain = function(mob, ctx)
    local r = wsWhy(mob, ctx) if r then return r end
    return 'no open chain to close yet, or the tank does not hold the foe'
end
WHY.pull = function(mob, ctx)
    if ctx.isPlayer then return 'the player never pulls' end
    if not cond('i_am_puller', mob, ctx) then return 'not the puller the camp panel names' end
    if type(H.rangedPull) ~= 'function' then return 'no ranged pull call (the Gambits camp_pull row does pulls)' end
    return 'no foe to pull, or already pulling'
end
WHY.pull_flee = function(mob, ctx) return pulling(mob, ctx) and 'the foe is not coming yet, or Flee is up / on recast' or 'not pulling' end
WHY.pull_prime_ta = function(mob, ctx) return pulling(mob, ctx) and 'the tank does not have the pulled foe yet, or Trick Attack is up / on recast' or 'not pulling' end
WHY.pull_return = function() return 'not pulling' end

-----------------------------------
-- the tiers, built through the interpreter. The interpreter does not copy `sub` and `late` from the data, and a late row runs WITHOUT its `when`
-- (the runner calls `run` straight after a waiting camp row), so for late rows the conditions move into `run`.
-----------------------------------
-- `engage` is the damage dealer's assist (gown_rows R.assistEngage), handed in as the overlay so a tank's own `engage` never stands in for it
-- (audit item) her weapon_skill is HER overlay word (the registry is first-wins: with the Samurai loaded first her rows ran his action)
R.TA_LEVEL = data.taLevel or R.TA_LEVEL      -- the level her Trick Attack rows, the opener and ta_spent start from (THF_rows.lua)
local tiers = R.tiers(data, { actions = { engage = R.assistEngage, weapon_skill = MINE.actions.weapon_skill } })
-- step 5: the rows that ask the stock thief tick for Sneak / Trick Attack, and the line-up rows that tick replaces while it runs
local STOCK_ASK = { sneak_attack = true, trick_attack = true, ta_open = true, sata_sam_sneak = true, sata_sam_trick = true }
local STOCK_YIELD = { lineup = true, ta_hold = true, lineup_sata = true }
-- own movement: for a THF Gambits runs (SQUAD_IDLE 1: the stock thief tick is silent) the rows that use Sneak / Trick Attack walk to the spot themselves, then use it
-- (positioning) only the OPENER (ta_open) walks behind the tank, once per fight. The later Trick Attacks (trick_attack, sata_sam_trick) go from behind the foe, behind the SAM
-- (lineup_sa / lineup_sata); behind_tank_sata is the one exception, the SAM holding the foe.
local OWN_KIND = { sneak_attack = 'sa', sata_sam_sneak = 'sa', ta_open = 'ta' }
local function ownWalk(mob) return H.OM ~= nil and H.OM.owned(mob) and not stockWalk(mob) end
-- one built row of this job gets the THF wrapping (also what an edited row gets: gown_rules.lua calls def.postBuild)
local function postBuild(row)
    local spec = row.spec or {}
    if spec.sub ~= nil then row.sub = spec.sub end
    -- a `stand` row that runs out of combat has no foe in the row's ctx: the walk back asks the core for the party's target (as H.goal does), never for the
    -- player, and it holds still at a camp like every walking row
    if spec.ooc and row.move ~= nil then
        local goal, arg, id = row.move, row.arg, row.id
        row.move, row.arg, row.moves = nil, nil, true
        row.run = function(mob, ctx)
            local foe = R.foeOf(mob, ctx)
            if ctx.isPlayer or foe == nil then return false end
            if H.runMove(mob, { id = id, move = goal, arg = arg }, foe) then       -- the walk log names this row
                mob:setLocalVar('GOWN_PATHING', 1)
                return true
            end

            mob:setLocalVar('GOWN_PATHING', 0)
            return false
        end
    end

    row.whyNot = WHY[row.id]
    -- (the new sets) a row shows ONE condition (spec.when); the old extra tests live in spec.guard (THF_rows.lua) and still have to hold. They are checked
    -- before the visible condition so its onPass side effect only runs when the whole row passes. An edited row keeps its guard (the edit copies the spec).
    if spec.guard ~= nil and #spec.guard > 0 then
        local shown, guards = row.when, spec.guard
        row.when = function(mob, ctx)
            for _, c in ipairs(guards) do
                local yes = cond(c.cond, mob, ctx, c.args, row) and true or false
                if yes == (c.neg == true) then return false end
            end

            return shown == nil or shown(mob, ctx)
        end
    end

    -- the stock thief walk (step 5). Every row's `when` first settles the mode for this second. The rows that ASK for Sneak / Trick Attack stop requiring
    -- that she already stands behind (the stock tick walks her there once asked); the line-up rows that tick replaces stand down while it runs; her
    -- home row stands down while a request is being served
    do
        local inner, id = row.when, row.id
        if STOCK_ASK[id] then
            local conds = {}
            for _, list in ipairs({ spec.guard or {}, spec.when or {} }) do
                for _, c in ipairs(list) do conds[#conds + 1] = c end
            end

            row.when = function(mob, ctx)
                modeTick(mob, ctx)
                if not stockWalk(mob) and not (OWN_KIND[id] and ownWalk(mob)) then return inner == nil or inner(mob, ctx) end
                for _, c in ipairs(conds) do
                    if not (c.cond == 'is_behind' and (c.args or {}).who == 'self') then
                        local yes = cond(c.cond, mob, ctx, c.args, row) and true or false
                        if yes == (c.neg == true) then return false end
                    end
                end

                return true
            end
        else
            row.when = function(mob, ctx)
                modeTick(mob, ctx)
                if STOCK_YIELD[id] and stockWalk(mob) then return false end
                if id == 'lineup_sa' and stockWalk(mob) and (HOST.sataPending(mob) ~= 0 or HOST.sataReady(mob) ~= 0
                    or H.hasEffect(mob, 'SNEAK_ATTACK') == true or H.hasEffect(mob, 'TRICK_ATTACK') == true) then
                    return false
                end

                return inner == nil or inner(mob, ctx)
            end
        end
    end

    -- own movement: the walk and the act are one row. is_behind is not asked in `when` (above); the row walks her until she stands right, then uses the ability
    if OWN_KIND[row.id] ~= nil and row.run ~= nil then
        local act, kind = row.run, OWN_KIND[row.id]
        row.moves = true
        row.run = function(mob, ctx)
            if ctx.isPlayer or not ownWalk(mob) then return act(mob, ctx) end
            -- already standing where the row's own test wants her (behind the foe, or in the cone behind the tank): no walk, the ability goes out as it always did
            local placed = true
            for _, list in ipairs({ spec.guard or {}, spec.when or {} }) do
                for _, c in ipairs(list) do
                    if c.cond == 'is_behind' and (c.args or {}).who == 'self' and not (cond(c.cond, mob, ctx, c.args, row) and true or false) then placed = false end
                end
            end

            if placed then return act(mob, ctx) end
            local foe = R.foeOf(mob, ctx)
            local step = H.OM.sataStep(mob, kind, foe, R.who(mob, ctx, 'tank'))
            if step == 'ready' then return act(mob, ctx) end
            return step == 'walk'
        end
    end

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

local done = {}
for _, rows in pairs(tiers) do
    for _, row in ipairs(rows) do
        if not done[row] then
            done[row] = true
            postBuild(row)
        end
    end
end

-- the optional proof kit asks this only after the named Squads camp chooses its actual target.
-- True means that the native controller accepted the request, not that a shot landed or the mob followed.
local RANGED_PROOF_ROUTE = {}
function H.rangedPull(mob, target, route)
    if not rawequal(route, RANGED_PROOF_ROUTE) then return false end -- the legacy row passes a numeric range, not this token
    return try(function() return mob:armGambitsRangedPull(target) end) == true
end

GOWN_THF_RANGE_ROUTE = function(master, mob, target)
    if target == nil or master == nil or mob == nil or not HOST.isMate(mob) or mob:getMainJob() ~= xi.job.THF or
        mob:getMainLvl() < 20 or not sameEnt(mob:getMaster(), master) or
        master:getLocalVar('GOWN_THF_RANGED_PROOF') ~= 1 or not HOST.isOwnedByGambits(mob) then return false end
    local puller, kind = HOST.pullerKey(master)
    if kind ~= 'mate' or puller ~= HOST.keyOf(mob) or HOST.campStarted(master) ~= true then return false end
    return H.rangedPull(mob, target, RANGED_PROOF_ROUTE)
end

return {
    job = 'THF', jobId = THF,
    tiers = tiers,
    postBuild = postBuild,
    forget = function(id) S[id] = nil end,      -- (post-test 1) the core prunes a mate that is gone
    _vocab = { added = ADDED },
    _test = { CH = CH, S = S, STOCK_ASK = STOCK_ASK, STOCK_YIELD = STOCK_YIELD },
}
