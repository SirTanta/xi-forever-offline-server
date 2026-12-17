-----------------------------------
-- Gambits Revamped: the shared kit of the four jobs Beastmaster, Summoner, Blue Mage and Corsair (BST SMN BLU COR).
-- Each job file (BST.lua ...) builds its rows through gown_rows.lua with the words of its own <JOB>_vocab.lua; those four files are three lines
-- each and call K.vocab() here, which hands every job its OWN copy of the vocabulary overlay (a job's words are private to its load, see
-- gambits_own.lua loadJob), so the same id can mean the same thing in all four without sharing a slot.
--
-- Data     gown_g2_data.lua (generated from the server SQL by tools/gen_g2_data.py) is merged into H.SPELL / H.ABILITY on load: the level, MP, cast
--          time and range of every era spell and ability of the four jobs. H.unlocked, H.castSpell and H.useAbility then work for them like for the others.
-- Targets  ally_any, ally_melee, ally_lowest_hp, self_pet, camp_spot   (the Core's self, ally_tank, ally_healer, ally_caster, foe, foe_of_tank stay)
-- Conditions (about the row's target) hp_below, mp_below, missing_status, has_status
--          (plain) sub_job_is, no_shadows, tp_at_least, tp_below, has_pet, no_pet, pet_hp_below, pet_is, roll_total_below, roll_total_lucky
-- Actions  cast_spell, cast_family (CURE), use_ability, weapon_skill (ladder), engage, stand_at, eat_food (the Core's),
--          pet_summon, pet_attack, pet_blood_pact, pet_tend, pet_ready
--
-- Pets. A mate has no player pet API: the engine calls the Squads C++ pet functions (SquadSpawnPet, SquadHasPet, SquadPetAttack, docs/DEPENDENCIES.md,
-- "reserved") and pet:usePetAbility, exactly as squad.lua's petTick does for a Squads mate. Squads' own pet tick is gated off for a mate Gambits runs
-- (squadMayAct), so these actions are the only thing that acts for her pet. Without those functions (a test, an older build) a pet line does nothing and
-- says so once. The pet ids come from pets_data.lua (the server's own file) when it loads, else Carbuncle (8) and Courier Carrie (24).
--
-- Nothing here is a behavior of its own: every action runs inside a row and its log line names the row. Spells and abilities go through
-- H.castSpell / H.useAbility (level and sub level, recast ledger, busy rule, holds). The human player is never moved, faced, retargeted or engaged.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local host = H.host
local K = {}

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

-----------------------------------
-- data: merged once into the shared tables
-----------------------------------
local okD, G = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_g2_data')
if not okD or type(G) ~= 'table' then G = { spell = {}, ability = {}, pact = {} } end
K.data = G
if H.SPELL ~= nil and H.ABILITY ~= nil then
    for name, s in pairs(G.spell) do
        local cur = H.SPELL[name]
        if cur == nil then
            H.SPELL[name] = s
        else
            for j, l in pairs(s.lv) do cur.lv[j] = l end
        end
    end

    for name, a in pairs(G.ability) do
        if H.ABILITY[name] == nil then H.ABILITY[name] = a end
    end
end

-----------------------------------
-- small helpers
-----------------------------------
local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function nameOf(e) return tostring(try(function() return e:getPacketName() end) or '?') end
local function isAlive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function zoneOf(e) return try(function() return e:getZoneID() end) end
local function sameEnt(a, b) return a ~= nil and b ~= nil and idOf(a) ~= nil and idOf(a) == idOf(b) end

-- per mate state
local S = {}
local function st(mob)
    local id = mob:getID()
    local s = S[id]
    if s == nil then
        s = { bp = {} }
        S[id] = s
    end

    return s
end

function K.forget(id) S[id] = nil end
K._S = S

-- a number, or '@key' (the row's setting, tuned live with !gown set)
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

local function campSpot(mob)
    if host == nil or host.campSpot == nil then return nil end
    return try(host.campSpot, H.real(mob))
end

-----------------------------------
-- pets (Squads' own C++ pet calls, feature detected)
-----------------------------------
local function petOf(mob) return try(function() return H.real(mob):getPet() end) end
local function pets_data()
    local ok, d = pcall(require, 'modules/custom/lua/pets_data')
    if ok and type(d) == 'table' then return d end
    return nil
end

local function hasPet(mob)
    local f = rawget(_G, 'SquadHasPet')
    if type(f) == 'function' then
        local v = try(f, H.real(mob))
        if v ~= nil then return v == true end
    end

    return petOf(mob) ~= nil
end

local function petIdFor(mob, kind, which)
    local XI = rawget(_G, 'xi') or {}
    local PD = pets_data()
    local lvl = H.level(mob)
    if kind == 'avatar' then
        if which ~= nil and which ~= 'AUTO' then return XI.petId and XI.petId[which] or nil end
        if PD ~= nil then
            local id = try(PD.avatarFor, lvl)
            if id ~= nil then return id end
        end

        return (XI.petId and XI.petId.CARBUNCLE) or 8
    end

    if PD ~= nil then
        local id = try(PD.jugFor, lvl)
        if id ~= nil then return id end
    end

    return (XI.petId and XI.petId.COURIER_CARRIE) or 24
end

local function avatarName(pet)
    local XI = rawget(_G, 'xi') or {}
    local pid = try(function() return pet:getPetID() end)
    local PD = pets_data()
    if PD ~= nil and pid ~= nil then
        local n = try(PD.avatarName, pid)
        if n ~= nil then return n end
    end

    for n, v in pairs(XI.petId or {}) do
        if v == pid then return n end
    end

    return nil
end

local function offensive(mob, foe, what)
    return type(H.offenseHeld) == 'function' and H.offenseHeld(mob, foe, 'ability', what) == true
end

-----------------------------------
-- candidates of a target rule, in the order an action tries them
-----------------------------------
local MELEE = H.ROLE.melee      -- the front line WITH Corsair (gown_common.lua H.ROLE)

local function everyone(mob, ctx)
    local out, zone = {}, zoneOf(mob)
    for _, e in ipairs((ctx ~= nil and ctx.list) or H.party(mob)) do
        if isAlive(e) and zoneOf(e) == zone then out[#out + 1] = e end
    end

    return out
end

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
CAND.self_pet = function(mob) local p = petOf(mob) return p ~= nil and { p } or {} end
CAND.foe = function(mob, ctx)
    local f = foeOf(ctx)
    return f ~= nil and { f } or {}
end
CAND.foe_of_tank = function(mob, ctx)
    local f = R.foeOfTank(mob, ctx, foeOf(ctx))
    return isAlive(f) and { f } or {}
end

local function cands(mob, ctx, tgt)
    local f = CAND[tgt.rule]
    return f ~= nil and f(mob, ctx, tgt.args or {}) or {}
end

-----------------------------------
-- the vocabulary: a fresh overlay per job (K.vocab), the definitions are shared
-----------------------------------
local DEF = { targets = {}, actions = {}, conditions = {} }
local BOUND = {}      -- conditions about the row's target: test(mob, ctx, args, entity, row)
local CORE = R.coreIds()

-- guard: an action may carry conditions the old rows kept in their `when` list. The visible left half is then Target + ONE condition and the rest
-- lives with the action: args.guard = { { cond, args, neg }, ... }, all must hold before the action runs.
local function guardsPass(mob, ctx, list, row)
    for _, g in ipairs(list) do
        local def = DEF.conditions[g.cond] or R.conditions[g.cond]
        if def == nil then return false end
        local yes = def.fn(mob, ctx, g.args or {}, row) and true or false
        if yes == (g.neg == true) then return false end
    end

    return true
end

local function def(kind, id, d)
    if CORE[kind][id] then return end
    if kind == 'actions' and d.build ~= nil then
        local build = d.build
        d.build = function(row, spec, target)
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

    DEF[kind][id] = d
end

for _, id in ipairs({ 'ally_any', 'ally_melee', 'ally_lowest_hp', 'self_pet' }) do
    def('targets', id, { list = true, who = function(mob, ctx, foe, args) return CAND[id](mob, ctx or { foe = foe }, args or {}) end })
end

def('targets', 'camp_spot', { who = function(mob) return campSpot(mob) end })

-- conditions about the row's target: true when any candidate passes; the action then takes the first candidate that passes all of them
-- `who = 'self'` reads HER, not the row's target: a row aimed at the foe ("Foe: ... MP > 30%") asked the foe for its MP (a mob without MP reads 0, so the
-- negated test blocked the Blue Mage's magic nuke for ever) and asked the foe for her own Burst Affinity. With who = 'self' the test runs on the mate.
local function bound(id, valid, rawTest)
    local function test(mob, ctx, a, e, row)
        if a.who == 'self' then return rawTest(mob, ctx, a, H.real(mob), row) end
        return rawTest(mob, ctx, a, e, row)
    end

    BOUND[id] = test
    def('conditions', id, { valid = valid, fn = function(mob, ctx, a, row)
        if a.who == 'self' then return test(mob, ctx, a, nil, row) end
        for _, e in ipairs(cands(mob, ctx, row.spec.target)) do
            if test(mob, ctx, a, e, row) then return true end
        end

        return false
    end })
end

local function plain(id, valid, fn) def('conditions', id, { valid = valid, fn = fn }) end
local function needN(a) return numArg(a, 'n', true) end
local function needEffect(a) return strArg(a, 'effect', true) end
local function has(e, name) return try(function() return H.hasEffect(e, name) end) == true end

-- (design decisions 2 and 3) the ONE percent test (H.pctCond): the candidate is the subject, no default of its own (n is needed)
local HP_BELOW, MP_BELOW = H.pctCond({ stat = 'hp', op = 'below' }), H.pctCond({ stat = 'mp', op = 'below' })
bound('hp_below', needN, function(mob, ctx, a, e, row) return HP_BELOW(mob, row, a, e) end)
bound('mp_below', needN, function(mob, ctx, a, e, row) return MP_BELOW(mob, row, a, e) end)
bound('missing_status', needEffect, function(mob, ctx, a, e) return not has(e, a.effect) end)
bound('has_status', needEffect, function(mob, ctx, a, e) return has(e, a.effect) end)

plain('sub_job_is', function(a)
    if type(a.job) ~= 'string' or H.JOB[a.job] == nil then return 'job', 'job must be a job name (NIN, WAR, WHM ...)' end
end, function(mob, ctx, a) return H.subJob(mob) == H.JOB[a.job] end)

local SHADOWS = { 'COPY_IMAGE', 'COPY_IMAGE_2', 'COPY_IMAGE_3', 'COPY_IMAGE_4' }
plain('no_shadows', nil, function(mob)
    local me = H.real(mob)
    for _, n in ipairs(SHADOWS) do
        if has(me, n) then return false end
    end

    return true
end)

-- tp_at_least { n } / tp_below { n }: her own TP
plain('tp_at_least', needN, function(mob, ctx, a, row) return H.tp(mob) >= val(mob, row, a.n) end)
plain('tp_below', needN, function(mob, ctx, a, row) return H.tp(mob) < val(mob, row, a.n) end)

plain('has_pet', nil, function(mob) return hasPet(mob) end)
plain('no_pet', nil, function(mob) return not hasPet(mob) end)
-- pet_hp_below { n }: she has a pet and its HP percent is under n
plain('pet_hp_below', needN, function(mob, ctx, a, row)
    local p = petOf(mob)
    return p ~= nil and isAlive(p) and H.hpp(p) < val(mob, row, a.n)
end)
-- pet_is { name }: the pet is that avatar (CARBUNCLE, IFRIT ...)
plain('pet_is', function(a) return strArg(a, 'name', true) end, function(mob, ctx, a)
    local p = petOf(mob)
    return p ~= nil and avatarName(p) == a.name
end)

-- roll_total_below { n }: a Double-Up is open (the DOUBLE_UP_CHANCE effect, 45 s after a roll) and the running roll total is under n. The total is the
-- server's own corsairRollTotal local var (scripts/globals/job_utils/corsair.lua); six is the die, so a total under 6 cannot bust.
plain('roll_total_below', needN, function(mob, ctx, a, row)
    local me = H.real(mob)
    if not has(me, 'DOUBLE_UP_CHANCE') then return false end
    local total = try(function() return me:getLocalVar('corsairRollTotal') end) or 0
    return total > 0 and total < val(mob, row, a.n)
end)

-- roll_total_lucky: a Double-Up is open and the running total IS the lucky number of the roll she just made. Double-Up from there can only lower the
-- roll's power (a fresh die takes it off the peak), so the Double-Up line never fires on it. The server has no lucky field: corsair.lua rollData[...].powers
-- peaks at the lucky total (index 1 to 10; the table is the retail one), and tests/engine/test_job_g2.py checks this table against that file when the
-- server folder is there. Keys are the roll EFFECT names (the DOUBLE_UP_CHANCE effect carries the roll's effect in the local var corsairDuEffect).
local LUCKY = { CORSAIRS_ROLL = 5, NINJA_ROLL = 4, HUNTERS_ROLL = 4, CHAOS_ROLL = 4, MAGUSS_ROLL = 2, HEALERS_ROLL = 3, DRACHEN_ROLL = 4, CHORAL_ROLL = 2, MONKS_ROLL = 3,
            BEAST_ROLL = 4, SAMURAI_ROLL = 2, EVOKERS_ROLL = 5, ROGUES_ROLL = 5, WARLOCKS_ROLL = 4, FIGHTERS_ROLL = 5, GALLANTS_ROLL = 3, WIZARDS_ROLL = 5,
            DANCERS_ROLL = 3, SCHOLARS_ROLL = 2 }
plain('roll_total_lucky', nil, function(mob)
    local me = H.real(mob)
    if not has(me, 'DOUBLE_UP_CHANCE') then return false end
    local total = try(function() return me:getLocalVar('corsairRollTotal') end) or 0
    local eff = try(function() return me:getLocalVar('corsairDuEffect') end) or 0
    for name, lucky in pairs(LUCKY) do
        if xi.effect[name] ~= nil and xi.effect[name] == eff then return total == lucky end
    end

    return false
end)

-----------------------------------
-- actions
-----------------------------------
local function condsOf(row)
    local out = {}
    for _, c in ipairs(row.spec.when or {}) do out[#out + 1] = c end
    local w = row.spec.action ~= nil and row.spec.action.args ~= nil and row.spec.action.args.with or nil
    if type(w) == 'table' then
        for _, c in ipairs(w) do out[#out + 1] = c end
    end

    return out
end

-- the first candidate of the row's target that passes every target condition of the row
-- `within` = { from = entity, radius = yalms }: only a candidate inside that radius of the entity is taken (a blood pact's reach from the avatar)
local function pick(mob, ctx, row, within)
    local conds = condsOf(row)
    for _, e in ipairs(cands(mob, ctx, row.spec.target)) do
        local ok = within == nil or H.inArea(within.from, within.radius, e)
        for _, c in ipairs(conds) do
            local test = BOUND[c.cond]
            if test ~= nil and not CORE.conditions[c.cond] then
                local y = test(mob, ctx, c.args or {}, e, row) and true or false
                if y == (c.neg == true) then ok = false break end
            end
        end

        if ok then return e end
    end
end

local TARGETS = { self = true, ally_tank = true, ally_healer = true, ally_caster = true, ally_any = true, ally_melee = true, ally_lowest_hp = true,
                  foe = true, foe_of_tank = true, self_pet = true }

-- Blue magic. A squad Blue Mage casts only what is SET (trustutils.cpp gives her slots and points; squad.lua `!squad blu`; the set is her local vars
-- SQUAD_BLU_COUNT and SQUAD_BLU_<n> = spell ids), and she learns spells from defeated monsters. A blue spell that is not in her set cannot be cast
-- (the call is accepted and nothing happens), so a line skips it: the line reads her set, never the level alone.
local function isBlue(name)
    local s = H.SPELL ~= nil and H.SPELL[name] or nil
    return s ~= nil and s.lv ~= nil and s.lv[16] ~= nil
end

local function blueSet(mob)
    local me, out = H.real(mob), {}
    local n = try(function() return me:getLocalVar('SQUAD_BLU_COUNT') end) or 0
    for i = 1, n do
        local id = try(function() return me:getLocalVar('SQUAD_BLU_' .. i) end)
        if id ~= nil and id ~= 0 then out[id] = true end
    end

    return out
end
K.blueSet = blueSet

-- cast_spell { spell } or { spells = { 'BEST', 'NEXT', ... } }: the spell (or the first of the list she knows and can cast now) on the first target that
-- passes the row's target conditions. A list is a blue magic set: strongest first, a spell she cannot afford or has not set falls to the next.
def('actions', 'cast_spell', {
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
            local e = pick(mob, ctx, row)
            if e == nil then return false end
            local set
            for _, sp in ipairs(a.spells or { a.spell }) do
                local skip = false
                if isBlue(sp) then
                    set = set or blueSet(mob)
                    skip = not set[H.SPELL[sp][1]]
                end

                if not skip and H.castSpell(mob, sp, e) == true then return true end
            end

            return false
        end
    end,
})

-- cast_family { family = 'CURE', pick, cap }: the smallest Cure she knows (up to cap) that covers the missing HP (the WHM sub's Cure)
local FAM = { CURE = { 'CURE', 'CURE_II', 'CURE_III', 'CURE_IV', 'CURE_V' } }
local HEAL = { CURE = { 30, 90, 180, 350, 550 } }
def('actions', 'cast_family', {
    targets = TARGETS,
    valid = function(a)
        if FAM[a.family] == nil then return 'family', 'family must be CURE' end
        if a.cap ~= nil and type(a.cap) ~= 'number' then return 'cap', 'cap must be a number' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local e = pick(mob, ctx, row)
            if e == nil then return false end
            local names, heal = FAM[a.family], HEAL[a.family]
            local cap = math.min(a.cap or #names, #names)
            local known = {}
            for i = 1, cap do
                if H.unlocked(mob, 'spell', names[i]) then known[#known + 1] = i end
            end

            if #known == 0 then return false end
            local start = #known
            local missing = (try(function() return e:getMaxHP() end) or 0) * (100 - H.hpp(e)) / 100
            for k, i in ipairs(known) do
                if heal[i] >= missing then start = k break end
            end

            for k = start, 1, -1 do
                if H.castSpell(mob, names[known[k]], e) == true then return true end
            end

            return false
        end
    end,
})

def('actions', 'use_ability', {
    targets = TARGETS,
    valid = function(a) return strArg(a, 'ability', true) end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local e = pick(mob, ctx, row)
            if e == nil then return false end
            return H.useAbility(mob, a.ability, e) == true
        end
    end,
})

-- weapon_skill { ws = 'BEST', ladder = { { NAME, skill level, 'SKILL' }, ... } }: the best weapon skill of the ladder at her skill (a skill that reads 0
-- is unknown and every name is offered). The hate gate is the row's own condition; the core's "the tank does not open a chain" holds.
local SKILL_ID = { DAGGER = 2, SWORD = 3, AXE = 5, CLUB = 11, STAFF = 12, ARCHERY = 25, MARKSMANSHIP = 26 }
def('actions', 'weapon_skill', {
    targets = { foe = true },
    valid = function(a)
        if a.ws ~= 'BEST' then return 'ws', "ws must be 'BEST'" end
        if a.range ~= nil and type(a.range) ~= 'number' then return 'range', 'range must be a number' end
        if type(a.ladder) ~= 'table' or #a.ladder == 0 then return 'ladder', 'ladder is a list of { NAME, skill level, SKILL }' end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.offensive, row.heavy = true, true
        row.run = function(mob, ctx)
            local f = foeOf(ctx)
            if f == nil then return false end
            local XI = rawget(_G, 'xi') or {}
            local have = {}
            local okSCo, SCo = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
            local ladder = okSCo and type(SCo) == 'table' and SCo.orderLadder ~= nil and SCo.orderLadder(mob, f, a.ladder) or a.ladder      -- an open chain: the highest chain level first
            for _, w in ipairs(ladder) do
                local sk = w[3] or 'SWORD'
                if have[sk] == nil then
                    have[sk] = try(function() return mob:getSkillLevel((XI.skill and XI.skill[sk]) or SKILL_ID[sk] or 3) end) or 0
                end

                if (have[sk] == 0 or have[sk] >= w[2]) and H.weaponSkill(mob, w[1], f, a.range ~= nil and { range = a.range } or nil) then return true end
            end

            return false
        end
    end,
})

-- engage: engage the party's foe (a mate only; the player is never engaged). foe_of_tank is the DD assist line.
def('actions', 'engage', {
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

-- stand_at { yalms }: walk to the Squads camp spot when farther than `yalms`; a mate only. One path order every 3 s, logged once per walk.
def('actions', 'stand_at', {
    targets = { camp_spot = true },
    valid = function(a) return numArg(a, 'yalms') end,
    build = function(row, spec)
        local a = spec.action.args
        row.moves = true
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) or H.busy(mob) then return false end
            local spot, me = campSpot(mob), try(function() return mob:getPos() end)
            local s = st(mob)
            if spot == nil or me == nil or H.flat(me, spot) <= (val(mob, row, a.yalms) or 0) then s.campT = nil return false end
            if s.campT ~= nil and ctx.now - s.campT < 3 then return true end
            local first = s.campT == nil
            s.campT = ctx.now
            mob:setLocalVar('GOWN_PATHING', 1)
            if try(function() mob:pathTo(spot.x, me.y or 0, spot.z) return true end) ~= true then return false end
            if first then H.say(string.format('%s walks to the camp spot, %.1f to go (row %s)', nameOf(mob), H.flat(me, spot), row.id)) end
            return true
        end
    end,
})

-----------------------------------
-- pet actions
-----------------------------------
local RESUMMON = 120          -- seconds before a lost pet is called again (squad.lua PET_RESUMMON_SECONDS)
local BLOOD_PACT = 60         -- seconds between two blood pacts of one kind
local WARD_REACH = 10          -- yalms: a ward pact reaches an ally this far from the avatar (sql/mob_skills.sql, Healing Ruby 894 to 896, 906)
local TEND = 90               -- seconds between two tends (Reward)

-- pet_summon { kind = 'avatar' | 'jug', which = 'AUTO' | 'IFRIT' ... }: she has no pet; call one (avatar: spends the summon's MP; jug: needs Call Beast)
def('actions', 'pet_summon', {
    targets = { self = true },
    valid = function(a)
        if a.kind ~= 'avatar' and a.kind ~= 'jug' then return 'kind', "kind must be 'avatar' or 'jug'" end
        return strArg(a, 'which')
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local call = rawget(_G, 'SquadSpawnPet')
            if type(call) ~= 'function' then
                H.once('nopet' .. mob:getID(), string.format('%s: this build has no pet call (SquadSpawnPet), so the pet line does nothing (row %s)', nameOf(mob), row.id))
                return false
            end

            if hasPet(mob) or H.busy(mob) or offensive(mob, mob, 'PET_SUMMON') then return false end
            local s, now = st(mob), ctx.now or os.time()
            if s.petNext ~= nil and now < s.petNext then return false end
            local cost = 0
            if a.kind == 'jug' then
                if not H.unlocked(mob, 'ability', 'CALL_BEAST') then return false end
            else
                local spellName = (a.which ~= nil and a.which ~= 'AUTO') and a.which or 'CARBUNCLE'
                if not H.unlocked(mob, 'spell', spellName) then return false end
                cost = (H.SPELL[spellName] or {})[2] or 0
                if (try(function() return mob:getMP() end) or 0) < cost then return false end
            end

            local id = petIdFor(mob, a.kind, a.which)
            if id == nil then return false end
            s.petNext = now + RESUMMON
            -- (2026-12-11) SquadSpawnPet answers false when it does nothing (v0.4.20 squad.cpp: the mate still holds a pet object, a dead
            -- avatar or jug not yet despawned, or the id is out of range): no MP is spent and no call is claimed; try again in 10 s
            local okCall, spawned = pcall(call, H.real(mob), id)
            if not okCall or spawned == false then
                s.petNext = now + 10
                H.once('petrefused' .. mob:getID(), string.format('%s: the server refused the pet call (a fallen pet not yet gone?), retrying (row %s)', nameOf(mob), row.id))
                return false
            end
            if cost > 0 then try(function() mob:delMP(cost) end) end
            if a.kind == 'jug' then
                H.say(string.format('%s uses Call Beast (row %s)', nameOf(mob), row.id))
            else
                H.say(string.format('%s casts %s (row %s)', nameOf(mob), (a.which ~= nil and a.which ~= 'AUTO') and a.which or 'an avatar', row.id))
            end
            return true
        end
    end,
})

-- pet_attack: send the pet at the party's foe (Fight / Assault). Offense: it waits while a hold is on. At most one order every 8 s per foe.
def('actions', 'pet_attack', {
    targets = { foe = true },
    build = function(row)
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local f, pet = foeOf(ctx), petOf(mob)
            if f == nil or pet == nil or not isAlive(pet) then return false end
            local call = rawget(_G, 'SquadPetAttack')
            if type(call) ~= 'function' then
                H.once('nopetatk' .. mob:getID(), string.format('%s: this build has no pet attack call (SquadPetAttack), so the line does nothing (row %s)', nameOf(mob), row.id))
                return false
            end

            if offensive(mob, f, 'PET_ATTACK') then return false end
            local s, now = st(mob), ctx.now or os.time()
            local cur = try(function() return pet:getTarget() end)
            if sameEnt(cur, f) and try(function() return pet:isEngaged() end) == true then return false end
            if s.atkFor == idOf(f) and s.atkT ~= nil and now - s.atkT < 8 then return false end
            s.atkFor, s.atkT = idOf(f), now
            call(H.real(mob), f)
            H.say(string.format('%s uses %s on %s (row %s)', nameOf(mob), H.level ~= nil and try(function() return H.real(mob):getMainJob() end) == 15 and 'Assault' or 'Fight', nameOf(f), row.id))
            return true
        end
    end,
})

-- pet_blood_pact { kind = 'rage' | 'ward', pact = 'BEST' | NAME }: the avatar uses a blood pact. BEST = the highest pact of that kind the avatar has at her
-- level (gown_g2_data pact table). Rage goes at the party's foe (offense: held like any attack), ward at the row's target. Costs MP as squad.lua does
-- (8 + 1.2 per level), one pact of a kind per minute.
def('actions', 'pet_blood_pact', {
    targets = { foe = true, self = true, ally_any = true, ally_lowest_hp = true, ally_tank = true, ally_healer = true, ally_caster = true },
    valid = function(a)
        if a.kind ~= 'rage' and a.kind ~= 'ward' then return 'kind', "kind must be 'rage' or 'ward'" end
        return strArg(a, 'pact')
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) or H.busy(mob) then return false end
            local pet = petOf(mob)
            if pet == nil or not isAlive(pet) then return false end
            local av = avatarName(pet)
            if av == nil then return false end
            local lvl, best = H.level(mob), nil
            for name, p in pairs(G.pact) do
                if p[3] == av and p[4] == a.kind and p[2] <= lvl then
                    if a.pact == nil or a.pact == 'BEST' then
                        if best == nil or p[2] > best[2] or (p[2] == best[2] and name < best[1]) then best = { name, p[2], p[1] } end
                    elseif a.pact == name then
                        best = { name, p[2], p[1] }
                    end
                end
            end

            if best == nil then return false end
            -- (2026-12-11) usePetAbility silently drops the order unless the avatar's state stack is empty (getCurrentAction 16) or it is
            -- auto-attacking (1) (v0.4.20 lua_base_entity.cpp): a pact sent while it is mid-skill or casting cost MP and the 60 s timer for nothing
            local pact = try(function() return pet:getCurrentAction() end)
            if pact ~= nil and pact ~= 0 and pact ~= 1 and pact ~= 16 then return false end
            -- retail range: a ward pact (Healing Ruby) is single target within WARD_REACH of the AVATAR; an ally farther away is skipped, the next one is tried
            local e = a.kind == 'rage' and foeOf(ctx) or pick(mob, ctx, row, { from = pet, radius = WARD_REACH })
            if e == nil then return false end
            if offensive(mob, e, a.kind == 'rage' and 'BLOOD_PACT' or best[1]) then return false end
            local s, now = st(mob), ctx.now or os.time()
            if s.bp[a.kind] ~= nil and now < s.bp[a.kind] then return false end
            local cost = 8 + math.floor(lvl * 1.2)
            if (try(function() return mob:getMP() end) or 0) < cost then return false end
            local XI = rawget(_G, 'xi') or {}
            local id = (XI.jobAbility and XI.jobAbility[best[1]]) or best[3]
            s.bp[a.kind] = now + BLOOD_PACT
            try(function() mob:delMP(cost) end)
            if try(function() pet:usePetAbility(id, e) return true end) ~= true then return false end
            H.say(string.format('%s uses Blood Pact: %s on %s (row %s)', nameOf(mob), best[1], nameOf(e), row.id))
            return true
        end
    end,
})

-- pet_tend: Reward. The real Reward needs pet food and no Lua call gives a mate that item use, so (as squad.lua's BST tend does) the pet gets back 30
-- percent of its HP, once every 90 s, and only from the level Reward unlocks at (the server's table).
def('actions', 'pet_tend', {
    targets = { self_pet = true, self = true },
    build = function(row)
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) or H.busy(mob) then return false end
            local pet = petOf(mob)
            if pet == nil or not isAlive(pet) or not H.unlocked(mob, 'ability', 'REWARD') then return false end
            local s, now = st(mob), ctx.now or os.time()
            if s.tendT ~= nil and now - s.tendT < TEND then return false end
            s.tendT = now
            try(function() pet:addHP(math.floor(pet:getMaxHP() * 0.3)) end)
            H.say(string.format('%s uses Reward on %s (row %s)', nameOf(mob), nameOf(pet), row.id))
            return true
        end
    end,
})

-- pet_ready: Ready / Sic, the jug pet's own special move, through the Sic ability (BST 25): the server queues the pet's TP move for when it has 1000 TP.
-- Sent only while the pet has a target of its own (the server refuses it otherwise).
def('actions', 'pet_ready', {
    targets = { foe = true },
    build = function(row)
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local f, pet = foeOf(ctx), petOf(mob)
            if f == nil or pet == nil or not isAlive(pet) then return false end
            if try(function() return pet:getTarget() end) == nil or offensive(mob, f, 'SIC') then return false end
            return H.useAbility(mob, 'SIC', mob) == true
        end
    end,
})

-----------------------------------
-- K.vocab(): the overlay of one job, registered in the shared slots only where they are free
-----------------------------------
function K.vocab()
    local V = { targets = {}, actions = {}, conditions = {} }
    for _, kind in ipairs({ 'targets', 'actions', 'conditions' }) do
        for id, d in pairs(DEF[kind]) do
            V[kind][id] = d
            if R[kind][id] == nil then R[kind][id] = d end
        end
    end

    return V
end

return K
