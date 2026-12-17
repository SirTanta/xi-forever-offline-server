-----------------------------------
-- Gambits Revamped job file: WHM. The White Mage is data: her rows (the U1/U2 rows, same ids, keys and order, plus erase, benediction_group,
-- dia, bio, backline_line and pull) are written as target, condition and action tables in gown_jobs/WHM_rows.lua and built here through the
-- interpreter (gown_rows.lua), like the Bard.
--
-- The vocabulary core (gown_rows.lua) does not have the healing ids yet. This file registers them AT LOAD, only where the core has none
-- (a core id of the same name always wins), so the data rows run today. The ids are listed in docs/GAMBIT_VOCABULARY_ADDITIONS.md, "White Mage
-- vocabulary", for the core to adopt:
--   targets     ally_lowest_hp, ally_any, ally_ko, party_area
--   conditions  hp_below, hp_above, mp_below, hit_since_last, has_status, missing_status, allies_hp_below, ally_down, foe_exists
--   actions     cast_family, cast_spell, use_ability
-- A condition that reads "the target" (hp_below, hp_above, hit_since_last, has_status, missing_status) is evaluated per candidate by the action:
-- the row's `when` only asks whether SOME candidate passes (a cheap pre-test), and the action then walks the candidates (most hurt first) and acts
-- on the first one that passes ALL of them, so a failed cast or an out-of-range ally falls through to the next ally. Do not put `neg` on those.
--
-- the player's rules live in the data (WHM_rows.lua). The code here only knows HOW: sizing a cure by the missing HP, the hate step-down, the -na order,
-- the Raise pick. No automatic Dia or Bio: no row that is ON names them, H.castSpell refuses them for a WHM, and the hard rule no_dia_bio (core)
-- keeps the OFF lines off.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/WHM_rows')
local okRZ, RZ = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_raise')       -- who a Raise may go on (a KO'd player, bot or squad mate); nil = the old PC-only test
if not okRZ or type(RZ) ~= 'table' then RZ = nil end

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

-----------------------------------
-- facts (verified server data: sql/spell_list.sql and abilities.sql through gown_common's generated tables; the names are xi.magic.spell /
-- xi.jobAbility / xi.effect keys)
-----------------------------------
-- expected HP restored, only to pick the smallest cure that covers the missing HP (server minimums in scripts/actions/spells/white/cure*.lua
-- are 10/60/130/270/450). Assumed estimates; H.castSpell is still the real gate (level, MP, range, recast).
local SIZES = {
    CURE = { { 'CURE', 30 }, { 'CURE_II', 90 }, { 'CURE_III', 180 }, { 'CURE_IV', 350 }, { 'CURE_V', 550 } },
    CURAGA = { { 'CURAGA', 60 }, { 'CURAGA_II', 130 }, { 'CURAGA_III', 270 }, { 'CURAGA_IV', 450 } },
}

local LADDER = {
    RAISE = { 'RAISE_III', 'RAISE_II', 'RAISE' },
    PROTECTRA = { 'PROTECTRA_V', 'PROTECTRA_IV', 'PROTECTRA_III', 'PROTECTRA_II', 'PROTECTRA' },
    SHELLRA = { 'SHELLRA_V', 'SHELLRA_IV', 'SHELLRA_III', 'SHELLRA_II', 'SHELLRA' },
    REGEN = { 'REGEN_III', 'REGEN_II', 'REGEN' },
}

-- status removal, most urgent first. Sleep is broken with the smallest Cure.
local STATUS = {
    { 'DOOM', 'CURSNA' }, { 'PETRIFICATION', 'STONA' }, { 'SLEEP_I', 'CURE' }, { 'SLEEP_II', 'CURE' }, { 'LULLABY', 'CURE' },
    { 'SILENCE', 'SILENA' }, { 'PARALYSIS', 'PARALYNA' }, { 'CURSE_I', 'CURSNA' }, { 'BLINDNESS', 'BLINDNA' },
    { 'POISON', 'POISONA' }, { 'DISEASE', 'VIRUNA' }, { 'PLAGUE', 'VIRUNA' },
}
local ERASABLE = { 'SLOW', 'WEIGHT', 'ELEGY', 'REQUIEM', 'ADDLE', 'BIND', 'ATTACK_DOWN', 'DEFENSE_DOWN', 'EVASION_DOWN',
    'ACCURACY_DOWN', 'MAGIC_DEF_DOWN', 'MAGIC_ACC_DOWN', 'MAX_HP_DOWN', 'DIA', 'BIO', 'BURN', 'FROST', 'CHOKE', 'RASP', 'SHOCK', 'DROWN' }
local NA_CURABLE = {}
for _, s in ipairs(STATUS) do NA_CURABLE[#NA_CURABLE + 1] = s[1] end
local GROUPS = { NA_CURABLE = NA_CURABLE, ERASABLE = ERASABLE }

local HEALER_FIRST = { 3, 20, 5 }     -- WHM, SCH, RDM
local DEFAULT_RADIUS = 10             -- yalms: members counted for Protectra and Shellra (assumed radius)

-----------------------------------
-- per-mate memory: cure = { [targetId] = { t, hp } } (one cure per target in flight), tried = { [key] = t } (failed-cast guards)
-----------------------------------
local S = {}
local function st(mob)
    local id = mob:getID()
    if S[id] == nil then S[id] = { cure = {}, tried = {}, said = {} } end
    return S[id]
end

local function retryOk(mob, key, secs)
    local t = st(mob).tried[key]
    return t == nil or os.time() - t >= secs
end
local function noteTry(mob, key) st(mob).tried[key] = os.time() end

local function idOf(e) return try(function() return e:getID() end) end

-----------------------------------
-- candidates: who a row's conditions and action look at
-----------------------------------
local function alive(mob, e)
    return try(function() return e:isAlive() and e:getZoneID() == mob:getZoneID() end) == true
end

local function livingParty(mob, ctx)
    local out = {}
    local src = (ctx ~= nil and ctx.list) or H.party(mob)
    for _, e in ipairs(src) do
        if alive(mob, e) then out[#out + 1] = e end
    end

    return out
end

local function byHurt(a, b)
    local ha, hb = H.hpp(a), H.hpp(b)
    if ha ~= hb then return ha < hb end
    return (idOf(a) or 0) < (idOf(b) or 0)
end

-- (design decision 4) the Raise targets: ONE rule for every raiser (H.koTargets, gown_common.lua): a KO'd player whose Raise menu is not open, or a
-- KO'd squad mate, in her zone, the healers first
local function koParty(mob, ctx) return H.koTargets(mob, ctx) end

local CAND = {
    ally_lowest_hp = function(mob, ctx)
        local l = livingParty(mob, ctx)
        table.sort(l, byHurt)
        return l
    end,
    ally_any = function(mob, ctx) return livingParty(mob, ctx) end,
    ally_ko = function(mob, ctx) return koParty(mob, ctx) end,
    party_area = function(mob, ctx, spec)
        local radius = (spec.target.args and spec.target.args.radius) or DEFAULT_RADIUS
        local out = {}
        for _, e in ipairs(livingParty(mob, ctx)) do
            local near = e == mob or try(function() return mob:checkDistance(e) <= radius end) == true
            if near then out[#out + 1] = e end
        end

        return out
    end,
}

-- "Ally (healer)" / "Ally (mage)" on a mate's menu: the first healer; the party's casters
CAND.ally_healer = function(mob)
    local t = H.healerOf(mob)
    return t ~= nil and { t } or {}
end
CAND.ally_caster = function(mob, ctx)
    local out = {}
    for _, e in ipairs(livingParty(mob, ctx)) do
        if idOf(e) ~= idOf(mob) and H.CASTER_JOBS[e:getMainJob()] then out[#out + 1] = e end
    end
    return out
end

-- Tank first for Haste, then melee in party order. For routine cures only the
-- designated tank gets the tank threshold; the red row still looks at everyone.
CAND.ally_frontline = function(mob, ctx)
    local out, tank = {}, H.tankOf(mob)
    if tank ~= nil then out[1] = tank end
    for _, e in ipairs(livingParty(mob, ctx)) do
        -- (design decision 1) the front line is H.ROLE.front (the melee jobs, the tanks and the Corsair); it was the food role melee / tank (no COR)
        if idOf(e) ~= idOf(tank) and H.ROLE.has('front', try(function() return e:getMainJob() end)) then out[#out + 1] = e end
    end
    return out
end
CAND.ally_not_tank = function(mob, ctx)
    local out, tank = {}, H.tankOf(mob)
    for _, e in ipairs(CAND.ally_lowest_hp(mob, ctx)) do
        if idOf(e) ~= idOf(tank) then out[#out + 1] = e end
    end
    return out
end

-- the candidate list of a row (a built row carries its spec): the WHM targets above, or whatever the core target returns (one entity or a list)
local candidatesOf
-- (design decision 3) a row that reads its candidates' MP tries them healer first, then the tank, then the other mages (H.mpFirst)
local function candidates(mob, ctx, spec) return H.mpFirst(spec, candidatesOf(mob, ctx, spec)) end
candidatesOf = function(mob, ctx, spec)
    local rule = spec.target ~= nil and spec.target.rule or 'self'
    if CAND[rule] ~= nil then return CAND[rule](mob, ctx, spec) end
    -- a pull row's foe is the clean mob around the camp (the finder pull_target_found uses): nobody has a party target before the pull
    if rule == 'foe' and spec.pull == true then
        local c = H.camp(mob)
        if c ~= nil and c.on then
            local o = {}
            for k, v in pairs(H.CAMP_DEF) do o[k] = H.opt(mob, spec, k, v) end
            local pt = try(function() return H.pullTarget(mob, c, o) end)
            if pt ~= nil then return { pt } end
        end
    end
    local def = R.targets[rule]
    if def == nil then return {} end
    local foe = ctx ~= nil and R.foeOf(mob, ctx) or nil
    local t = def.who(mob, ctx, foe)
    if t == nil then return {} end
    if type(t) == 'table' and t.getID == nil and t.getPos == nil then return t end
    return { t }
end

-- a number argument: literal `n`, or the row's setting `key` (H.opt: live !gown set, else the row's keys, else `default`), or the setting of another row
-- the setting of ANOTHER row is read through that row's own keys first and its live !gown set after (H.opt over the built row of the
-- tier H.current holds), not through the bare live char var (H.cfg), which knows the live set but not the row's own default. The original WHM rows
-- read the red threshold of one row from the other (old rows: redPct(ctx) = cfg(ctx, 'cure_red', 'hp', 25)), so divine_seal and cure_red shared
-- ONE threshold: the row default and a live !gown set cure_red hp N moved both. Reading only the live var left the two rows on two different
-- thresholds the moment the row default was not the number in the code.
-- (design decision 3) the ONE settings rule, H.limit (gown_common.lua): the live setting, the row's own key (or the other row's, `row`), n, default.
--: the PLAYER LIST writes the number as '@setting' (gr_player.lua val), the row's OWN key: read the same way. A line with BOTH a number n and a
-- key now reads the key first (n is its default); no shipped White Mage line has both.
local function num(mob, row, a, default) return H.limit(mob, row, a, default) end

local function effectIn(e, name)
    local group = GROUPS[name]
    if group == nil then return H.hasEffect(e, name) end
    for _, eff in ipairs(group) do
        if H.hasEffect(e, eff) then return true end
    end

    return false
end

-----------------------------------
-- argument checks (a bad row is refused at build with one [gown-error] line, like the core ones)
-----------------------------------
local function needStr(a, k) if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end end
local function optNum(a, k) if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function optStr(a, k) if a[k] ~= nil and type(a[k]) ~= 'string' then return k, k .. ' must be a string' end end
local function first(...)
    for _, f in ipairs({ ... }) do
        local k, why = f()
        if k then return k, why end
    end
end

local function numArgs(a)
    --: the PLAYER LIST writes the number as '@setting' (gr_player.lua:846 val), which is the row's own key. That is a number the
    -- server can read (num() reads it through H.opt), so it is accepted here as well: the player's own rows name their gate that way
    -- (benediction hp 30, regen hp 70) and R.build refused them (bad_args:hp_below.n) before.
    if type(a.n) == 'string' and a.n:sub(1, 1) == '@' then return nil end
    return first(function() return optNum(a, 'n') end, function() return optStr(a, 'key') end, function() return optStr(a, 'row') end,
        function() return optNum(a, 'default') end)
end

local function needNumArg(a)
    local k, why = numArgs(a)
    if k then return k, why end
    if a.n == nil and a.key == nil then return 'n', 'give n, or key with default' end
end

-----------------------------------
-- registration: only what the core does not have
-----------------------------------
local function reg(tbl, id, def)
    if tbl[id] == nil then tbl[id] = def end
end

for _, id in ipairs({ 'ally_lowest_hp', 'ally_any', 'ally_ko', 'party_area', 'ally_frontline', 'ally_not_tank' }) do
    reg(R.targets, id, { who = function(mob, ctx) return CAND[id](mob, ctx, { target = { rule = id } }) end })
end

-- a condition about "the target": with a candidate it tests that one; without (the row's `when`) it asks whether any candidate passes
local function perTarget(def)
    local test = def.test
    return { valid = def.valid, perTarget = true, fn = function(mob, ctx, a, row, cand)
        if cand ~= nil then return test(mob, ctx, a, row, cand) == true end
        for _, e in ipairs(candidates(mob, ctx, row.spec)) do
            if test(mob, ctx, a, row, e) then return true end
        end

        return false
    end }
end

-- who the test is about: the named member (`who`), else the candidate
local function subject(mob, ctx, a, e)
    if a.who ~= nil then return R.who(mob, ctx, a.who) end
    return e
end

-- (design decisions 2 and 3) the ONE percent test (H.pctCond): strict unless inclusive = true. mp_below used to be "at or under" here, the only copy
-- that was; it is "under" now like every other one.
local HP_BELOW, MP_BELOW = H.pctCond({ stat = 'hp', op = 'below', default = 0 }), H.pctCond({ stat = 'mp', op = 'below', default = 0 })
reg(R.conditions, 'hp_below', perTarget({ valid = needNumArg, test = function(mob, ctx, a, row, e)
    return HP_BELOW(mob, row, a, subject(mob, ctx, a, e))
end }))
reg(R.conditions, 'hp_above', perTarget({ valid = needNumArg, test = function(mob, ctx, a, row, e)
    local who = subject(mob, ctx, a, e)
    return who ~= nil and H.hpp(who) >= num(mob, row, a, 0)
end }))
reg(R.conditions, 'mp_below', perTarget({ valid = needNumArg, test = function(mob, ctx, a, row, e)
    return MP_BELOW(mob, row, a, subject(mob, ctx, a, e))
end }))
-- hit_since_last { act = 'cure', key + default (seconds) }: no cure went to this target yet, or the gap passed, or a hit landed since (HP lower than
-- when the last cure went out): one cure per target in flight
reg(R.conditions, 'hit_since_last', perTarget({
    valid = function(a)
        if a.act ~= 'cure' then return 'act', "act must be 'cure'" end
        return needNumArg(a)
    end,
    test = function(mob, ctx, a, row, e)
        local c = st(mob).cure[idOf(e)]
        if c == nil then return true end
        if os.time() - c.t >= num(mob, row, a, 4) then return true end
        return (try(function() return e:getHP() end) or 0) < c.hp
    end }))
reg(R.conditions, 'has_status', perTarget({ valid = function(a) return needStr(a, 'effect') end, test = function(mob, ctx, a, row, e)
    local who = subject(mob, ctx, a, e)
    return who ~= nil and effectIn(who, a.effect)
end }))
reg(R.conditions, 'missing_status', perTarget({ valid = function(a) return needStr(a, 'effect') end, test = function(mob, ctx, a, row, e)
    local who = subject(mob, ctx, a, e)
    return who ~= nil and not H.hasEffect(who, a.effect)
end }))

-- allies_hp_below { count (or count_key), n | key + default (+ row) }: at least `count` living allies are under that HP percent
reg(R.conditions, 'allies_hp_below', {
    valid = function(a)
        local k, why = needNumArg(a)
        if k then return k, why end
        return first(function() return optNum(a, 'count') end, function() return optStr(a, 'count_key') end)
    end,
    fn = function(mob, ctx, a, row)
        local below = num(mob, row, a, 0)
        local want = a.count or 1
        if a.count_key ~= nil then want = H.opt(mob, row, a.count_key, want) end
        local n = 0
        for _, e in ipairs(livingParty(mob, ctx)) do
            if H.hpp(e) < below then n = n + 1 end
        end

        return n >= want
    end,
})
-- ally_down: a party member is KO'd (in this zone)
reg(R.conditions, 'ally_down', { fn = function(mob, ctx) return #koParty(mob, ctx) > 0 end })
reg(R.conditions, 'foe_exists', { fn = function(mob, ctx) return R.foeOf(mob, ctx) ~= nil end })
-- fight_off:. The PLAYER LIST has the condition "not in a fight" (gr_player.lua:900 COND.fight_off: not fight_on(ctx)); the server
-- vocabulary has in_combat and no fight_off, so the player's own rows that name it (WHM raise) were REFUSED at build
-- (unknown_condition:fight_off) and the row never existed. The client's word is the server's own in_combat, negated: the same fight the
-- server reads, read the other way round. Nothing else changes: in_combat is still the server's word and still the only fight state.
reg(R.conditions, 'fight_off', { fn = function(mob, ctx, a, row)
    return R.conditions.in_combat.fn(mob, ctx, a or {}, row) ~= true
end })

-- the candidates of a built row that pass every per-target condition of its `when` (in order, most hurt first for ally_lowest_hp)
local function passing(mob, ctx, row)
    local out = {}
    for _, e in ipairs(candidates(mob, ctx, row.spec)) do
        local ok = true
        for _, c in ipairs(row.spec.when or {}) do
            local def = R.conditions[c.cond]
            if def ~= nil and def.perTarget then
                local yes = def.fn(mob, ctx, c.args or {}, row, e) and true or false
                if yes == (c.neg == true) then ok = false break end
            end
        end

        if ok then out[#out + 1] = e end
    end

    return out
end

-----------------------------------
-- casting
-----------------------------------
-- every WHM cast goes through here: Dia and Bio are refused even if a name slipped in (H.castSpell refuses them for a WHM as well)
local function cast(mob, name, target, emergency)
    -- owns setting/clearing the intensity reserve. Read it at cast time
    -- (MP points of the caster, never the target). Raise/red cures bypass it.
    if not emergency and not name:match('^RAISE') then
        local floor = try(function() return mob:getLocalVar('SQUAD_MP_FLOOR') end)
        if type(floor) ~= 'number' then return false end
        if floor > 0 then
            local mp, spell = try(function() return mob:getMP() end), H.SPELL[name]
            if type(mp) ~= 'number' or not spell or mp - spell[2] < floor then return false end
        end
    end
    if H.isDia(name) then
        H.dbg('WHM refuses ' .. tostring(name) .. ' (no automatic Dia or Bio)')
        return false
    end

    return H.castSpell(mob, name, target) == true
end

-- (round 8b: 14 refused Shellra V..III calls at level 50) only the tiers she has learned are tried: the generated unlock levels and her level
-- (H.unlocked); H.castSpell keeps its own guard as the backstop
local function ladder(mob, list, target)
    for _, name in ipairs(list) do
        if H.unlocked(mob, 'spell', name) and cast(mob, name, target) then return name end
    end

    return nil
end

local function noteCure(mob, e)
    st(mob).cure[idOf(e)] = { t = os.time(), hp = try(function() return e:getHP() end) or 0 }
end

local function said(mob, key, text)
    local s = st(mob).said
    if s[key] == text then return end
    s[key] = text
    H.dbg(text)
end

-- adaptive hate: after this cure is she still short of the holder by the margin? True when it cannot be known (no foe, the enmity table is not
-- readable, nobody holds the foe, no fight): healing never waits on a guess. The red is exempt (the row says hate = false).
local function hateOk(mob, ctx, a, hp, target)
    if a.hate == false then return true end
    if not H.fighting(ctx) then return true end
    local HT, foe, state = R.hate(mob, ctx)
    -- nobody holds the foe yet (the opening, an idle target): there is no level to stay under
    if HT == nil or foe == nil or state == nil or not state.ok or (state.holderId or 0) == 0 then return true end
    local lvl = try(function() return target:getMainLvl() end)
    return HT.safe(foe, H.real(mob), 'cure', hp, lvl, { margin = a.margin, pct = a.pct }) == true
end

-- the smallest cure that covers `missing`, up to `cap`, then the bigger ones up to the cap, then smaller ones as a last resort; each tier
-- the hate gate lets through (a smaller one when the cure would take hate)
local function sized(mob, ctx, row, a, tiers, missing, cap, center, target)
    cap = math.max(1, math.min(cap, #tiers))
    local pick, order = cap, {}
    if a.pick == 'gap_midpoint' then
        -- At the exact midpoint, take the upper tier. A failed / unaffordable
        -- tier steps DOWN: never turn a small wound into a more expensive cast.
        pick = 1
        while pick < cap and missing * 2 >= tiers[pick][2] + tiers[pick + 1][2] do pick = pick + 1 end
        order[1] = pick
    else
        for i = 1, cap do
            if tiers[i][2] >= missing then pick = i break end
        end
        for i = pick, cap do order[#order + 1] = i end
    end
    for i = pick - 1, 1, -1 do order[#order + 1] = i end
    for _, i in ipairs(order) do
        local name, hp = tiers[i][1], math.min(tiers[i][2], math.max(missing, 1))
        -- (round 8b) a tier she has not learned is never asked for
        if H.unlocked(mob, 'spell', name) then
            if hateOk(mob, ctx, a, hp, target) then
                if cast(mob, name, center, row.id == 'cure_red') then return name end
            else
                said(mob, row.id, string.format('%s: %s would take hate: a smaller cure or wait (row %s)', tostring(try(function() return mob:getPacketName() end)), name, row.id))
            end
        end
    end

    return nil
end

local function missingHP(e) return (try(function() return e:getMaxHP() end) or 0) - (try(function() return e:getHP() end) or 0) end

local FAMILY = {}

-- CURE: for each candidate, most hurt first: the cure sized by that ally's missing HP; a failed cast falls through to the next ally
FAMILY.CURE = function(mob, ctx, row, a, cands)
    local cap = math.floor(H.opt(mob, row, 'cap', a.cap or 3))
    for _, e in ipairs(cands) do
        local name = sized(mob, ctx, row, a, SIZES.CURE, missingHP(e), cap, e, e)
        if name ~= nil then
            noteCure(mob, e)
            return true
        end
    end

    return false
end

-- CURAGA: Curaga heals the members within 10 yalms of the one it is cast on (sql/spell_list.sql id 7), so she picks the hurt member whose area holds the most
-- hurt members (the more hurt first on a tie, one she can target: 20 yalms) and counts, sizes and notes ONLY the hurt members inside that area
-- (AI_RANGE_ASSUMPTIONS.md fix 4; retail range, no branch on the Buff range setting). Sized by the average missing HP of those; the big tiers only while
-- somebody inside is in the red (red_cap)
FAMILY.CURAGA = function(mob, ctx, row, a, cands)
    local below = H.opt(mob, row, 'hp', 65)
    local _, _, center, hurt = H.areaCount(mob, { radius = DEFAULT_RADIUS, group = 'party', below = below, center = 'best', cast = 20, only = cands })
    if center == nil or #hurt == 0 then return false end
    table.sort(hurt, byHurt)
    local sum, red = 0, false
    local redLine = H.cfg(mob, a.red_row or row.id, a.red_key or 'hp', a.red_default or 25)
    for _, e in ipairs(hurt) do
        sum = sum + missingHP(e)
        if H.hpp(e) < redLine then red = true end
    end

    local cap = red and (a.red_cap or #SIZES.CURAGA) or math.floor(H.opt(mob, row, 'cap', a.cap or 2))
    local name = sized(mob, ctx, row, a, SIZES.CURAGA, sum / #hurt, cap, center, center)
    if name == nil then return false end
    for _, e in ipairs(hurt) do noteCure(mob, e) end
    return true
end

-- NA: the -na spell for the most urgent effect on any candidate; Sleep and Lullaby are broken with the smallest Cure
FAMILY.NA = function(mob, ctx, row, a, cands)
    for _, s in ipairs(STATUS) do
        for _, e in ipairs(cands) do
            local key = s[2] .. '_' .. tostring(idOf(e))
            if H.hasEffect(e, s[1]) and retryOk(mob, key, 6) then
                if cast(mob, s[2], e) then noteTry(mob, key) return true end
            end
        end
    end

    return false
end

-- RAISE: the KO'd player, bot or squad mate to raise (a KO'd mate stays as a body: the squad mate engine patch), healer jobs first, one body at a time; none
-- while a player's Raise prompt is open, never a living target. She casts only inside 20 yalms (H.castSpell); the rows raise_step_in and raise_step_safe
-- walk her there.
FAMILY.RAISE = function(mob, ctx, row, a, cands)
    local retry = H.opt(mob, row, 'retry', a.retry or 30)
    local best, bestRank
    for _, e in ipairs(cands) do
        local ok
        if RZ ~= nil then ok = RZ.raisable(e) else ok = try(function() return e:isPC() end) == true and try(function() return e:hasRaiseTractorMenu() end) ~= true end
        if ok and retryOk(mob, 'raise_' .. tostring(idOf(e)), retry) then
            local rank = 99
            local job = try(function() return e:getMainJob() end)
            for i, j in ipairs(HEALER_FIRST) do
                if job == j then rank = i break end
            end

            if best == nil or rank < bestRank then best, bestRank = e, rank end
        end
    end

    if best == nil then return false end
    -- (headless QA F1) the SCH and RDM raise any KO'd ally now: one raiser per body, whoever casts first (the latch raise_best already uses)
    if RZ ~= nil and RZ.raiseHeld ~= nil and RZ.raiseHeld(mob, ctx, best) then return false end
    if ladder(mob, LADDER.RAISE, best) then
        noteTry(mob, 'raise_' .. tostring(idOf(best)))
        if RZ ~= nil and RZ.raiseTake ~= nil then RZ.raiseTake(mob, ctx, best) end
        return true
    end
    return false
end

-- REGEN, PROTECTRA, SHELLRA: the best spell of the ladder she has. An area spell (PROTECTRA, SHELLRA) is cast on herself, one guard for the row;
-- Regen goes on the first candidate, one guard per target. The guard is a failed-cast guard, not a refresh timer.
local function bestKnown(aoe)
    return function(mob, ctx, row, a, cands)
        local lad = LADDER[a.family]
        local retry = H.opt(mob, row, 'retry', a.retry or 0)
        if aoe then
            if #cands == 0 or not retryOk(mob, row.id, retry) then return false end
            if ladder(mob, lad, mob) then noteTry(mob, row.id) return true end
            return false
        end

        for _, e in ipairs(cands) do
            local key = row.id .. '_' .. tostring(idOf(e))
            if retryOk(mob, key, retry) then
                if ladder(mob, lad, e) then noteTry(mob, key) return true end
            end
        end

        return false
    end
end
FAMILY.REGEN = bestKnown(false)
FAMILY.PROTECTRA = bestKnown(true)
FAMILY.SHELLRA = bestKnown(true)

local function famValid(a)
    local k, why = needStr(a, 'family')
    if k then return k, why end
    if FAMILY[a.family] == nil then return 'family', 'family must be one of CURE, CURAGA, NA, RAISE, REGEN, PROTECTRA, SHELLRA' end
    return first(function() return optStr(a, 'pick') end, function() return optNum(a, 'cap') end, function() return optNum(a, 'red_cap') end,
        function() return optNum(a, 'retry') end, function() return optNum(a, 'margin') end, function() return optNum(a, 'pct') end)
end

local CAST_TARGETS = { ally_healer = true, ally_caster = true, ally_frontline = true, ally_not_tank = true, self = true, ally_tank = true, ally_lowest_hp = true, ally_any = true, ally_ko = true, ally_just_raised = true, party_area = true, foe = true }

reg(R.actions, 'cast_family', {
    targets = CAST_TARGETS,
    valid = famValid,
    build = function(row, spec)
        local a = spec.action.args
        row.jointWhen = function(mob, ctx) return #passing(mob, ctx, row) > 0 end
        row.run = function(mob, ctx) return FAMILY[a.family](mob, ctx, row, a, passing(mob, ctx, row)) == true end
    end,
})

-- cast_spell { spell, retry }: the spell on the first candidate that passes; `retry` seconds is the failed-cast guard per target
reg(R.actions, 'cast_spell', {
    targets = CAST_TARGETS,
    valid = function(a)
        return first(function() return needStr(a, 'spell') end, function() return optNum(a, 'retry') end)
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.jointWhen = function(mob, ctx) return #passing(mob, ctx, row) > 0 end
        row.run = function(mob, ctx)
            local retry = H.opt(mob, row, 'retry', a.retry or 0)
            for _, e in ipairs(passing(mob, ctx, row)) do
                local key = row.id .. '_' .. tostring(idOf(e))
                if retryOk(mob, key, retry) and cast(mob, a.spell, e) then
                    noteTry(mob, key)
                    return true
                end
            end

            return false
        end
    end,
})

-- use_ability { ability }: a job ability on herself
--: party_area is a target too, the way the PLAYER LIST reads it: the client resolves party_area to SELF (gr_player.lua:1195
-- resolve_target) and casts the ability on herself, because the ability is the party effect (Divine Seal, Benediction). The player's own
-- divine_seal row names party_area and was REFUSED at build (bad_action:use_ability) because this action took self only. The ability still
-- goes to the caster (H.useAbility(mob, ability, mob)): the party effect is the ability's own doing, not a second target.
-- H.useAbility leaves a 2 s CAST clock on the caster (GOWN_NEXT, core/server/gown_common.lua: acted(mob, 2)), so the spell the row above
-- the ability exists for could not go out: Divine Seal (row divine_seal, the row ABOVE cure_red in every set) put a two-second clock on the
-- healer, the red cure below it was refused by busy() for those seconds, and the rows below that (cure_tank, tank under 60 percent) took the heal
-- instead - the red cure was then closed by its own gate and never acted (the conf_p1 run: cure_red evals=411 when=4 acted=0). An ability is
-- INSTANT (no cast time), so it must not leave a cast clock: the clock is cleared here, the one-action-per-tick stamp (GOWN_ACT) still ends her
-- tick, and the recast ledger still holds the ability down (Divine Seal 600 s, Benediction, Convert). Nothing else changes: the spell she casts
-- next sets its own clock (cast time + 2 s).
reg(R.actions, 'use_ability', {
    targets = { self = true, party_area = true },
    valid = function(a) return needStr(a, 'ability') end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob)
            local ok = H.useAbility(mob, a.ability, mob) == true
            if ok then mob:setLocalVar('GOWN_NEXT', 0) end   -- an instant ability leaves no cast clock (see the note above)
            return ok
        end
    end,
})

-----------------------------------
-- the tier tables: each tier is built on its own (a tier entry may override a row's keys or label), then the fields the core does not copy
-- from a data row (sub) are set from the spec
-----------------------------------
local function tierRows(tier)
    local specs = {}
    for _, s in ipairs(data.rows) do specs[s.id] = s end
    local rows, ids = {}, {}
    for _, e in ipairs(data.tiers[tier] or {}) do
        local id = type(e) == 'table' and e.id or e
        local s = specs[id]
        if s ~= nil and type(e) == 'table' then
            local c = {}
            for k, v in pairs(s) do c[k] = v end
            if e.keys ~= nil then
                c.keys = {}
                for k, v in pairs(s.keys or {}) do c.keys[k] = v end
                for k, v in pairs(e.keys) do c.keys[k] = v end
            end

            if e.label ~= nil then c.label = e.label end
            s = c
        end

        if s ~= nil then rows[#rows + 1] = s end
        ids[#ids + 1] = id
    end

    return { rows = rows, tiers = { [tier] = ids } }
end

local tiers = {}
for _, tier in ipairs({ 'Beginner', 'Intermediate', 'Advanced' }) do
    tiers[tier] = R.tiers(tierRows(tier))[tier] or {}
    for _, row in ipairs(tiers[tier]) do
        if row.sub == nil and row.spec ~= nil then row.sub = row.spec.sub end
    end
end

return {
    job = 'WHM', jobId = 3,
    tiers = tiers,
    forget = function(id) S[id] = nil end,      -- the core prunes a mate that is gone
}
