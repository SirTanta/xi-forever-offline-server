-----------------------------------
-- Gambits Revamped: the BACKGROUND HATE SERVICE ("Hate levels, detected in the background", "Hidden enmity stats count too").
-- It is not a behavior. It supplies values to the hate conditions (hate_level, holds_hate, hate_margin, hate_safe, foe_on, hate_stable in
-- gown_rows.lua); the lines that react to them are ordinary visible gambit rows.
--
-- LEVELS (FFXIV style). For one foe the HOLDER (foe:getTarget(), else the highest CE+VE among active entries) is level A. Everyone else on the
-- foe's enmity list gets 3, 2 or 1 by the share of the holder's CE+VE: 3 = two thirds or more (about to take it), 2 = one third up to two
-- thirds, 1 = under one third, 0 = no enmity on this foe. Rank order for comparisons: 0 < 1 < 2 < 3 < A (A = 4).
--
-- A TRUST CANNOT READ ITS OWN ENMITY (getCE / getVE / getEnmityList need a mob). Everything is read THROUGH THE FOE, once per second per
-- foe (HT.update is idempotent inside one second; the per-foe tables are reused, nothing is allocated per tick but the engine's own list).
-- Real-engine facts (u2/realtest/RUNBOOK.md, hate-level and hate prediction probes): the target is the highest CE+VE among active entries,
-- ties keep the current target; CE and VE are each capped at 30000 (map.ENMITY_CAP); VE decays 60 per logic update (48 measured per second);
-- CE never decays.
--
-- PREDICTOR hateAfter(foe, member, action, amount, curedLevel): where an action WILL put a member's enmity (validated against the real
-- engine: CE exact for Stone, Thunder, Cure III, Flash, Provoke; VE within the decay step):
--   multiplier  bonus = (100 + clamp(getMod(xi.mod.ENMITY), -50, 100)) / 100  (merits and Muted Soul are PC only and not readable from Lua)
--   table       spell_list.CE/VE, abilities.CE/VE (gown_hate_data.lua)  ->  +floor(CE * bonus), +floor(VE * bonus)
--   damage      dmgMod = foeLevel * 31 / 50 + 6; CE = floor(80 / dmgMod * dmg), VE = floor(240 / dmgMod * dmg), then * bonus
--   cure        cureMod(L) with L the cured target's level (L <= 10: L + 10; L <= 50: 20 + (L - 10) / 2; else 40 + (L - 50) * 0.6);
--               CE = floor(40 / cureMod * HP * bonus), VE = floor(240 / cureMod * HP * bonus)   (every foe whose list holds the cured target)
--   first hit   a foe with no active entry gives the first actor +200 CE / +900 VE
--   caps        CE and VE each at 30000; existing VE decays 48 per second since the reading
-- Not modelled (documented, not hidden): Tranquility / Equanimity / Divine Benison spell-time reductions, Subtle Sorcery, Divine Emblem,
-- Yonin Utsusemi, shadows that absorb, damage taken lowering CE (ENMITY_LOSS_REDUCTION). The predictor says so in `info.notes` when it matters.
-----------------------------------
local HT = {}

HT.CAP = 30000
HT.VE_DECAY = 48            -- measured per simulated second (60 per logic update in the source)
HT.FIRST_CE, HT.FIRST_VE = 200, 900
HT.MARGIN_PCT = 10          -- default hate_safe margin: stay this percent of the holder's CE+VE below it
HT.STALE = 3                -- a reading older than this many seconds is not served
HT.FORGET = 30              -- a foe not seen for this many seconds is dropped
HT.A = 4                    -- the rank of level A
HT.NAME = { [0] = '0', '1', '2', '3', 'A' }
HT.HEAVY_ABILITY = 1000     -- an ability whose table CE+VE is at least this counts as a heavy hate action for the `heavy` hold scope

local floor, max, min = math.floor, math.max, math.min

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

-- (no closures on the hot path: the method and its object go straight to pcall, so a second of service work allocates next to nothing)
local function idOf(e)
    if e == nil then return nil end
    return try(e.getID, e)
end

local function nameOf(e)
    return try(e.getPacketName, e) or try(e.getName, e) or '?'
end

-----------------------------------
-- level from the numbers (pure)
-----------------------------------
function HT.rank(total, holderTotal, isHolder)
    if isHolder then return HT.A end
    if total <= 0 then return 0 end
    if holderTotal <= 0 then return 3 end
    if total * 3 >= holderTotal * 2 then return 3 end
    if total * 3 >= holderTotal then return 2 end
    return 1
end

-- 'A', 'a', 4 -> 4;  0..3 or '0'..'3' -> number;  anything else -> nil
function HT.parseLevel(v)
    if v == nil then return nil end
    if type(v) == 'string' then
        local u = v:upper()
        if u == 'A' then return 4 end
        v = tonumber(u)
    end

    if type(v) == 'number' and v >= 0 and v <= 4 and v == floor(v) then return v end
    return nil
end

-----------------------------------
-- the service state, per foe
-----------------------------------
-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local FOES = keep('hate.FOES')                 -- [foeId] = state
HT.FOES = FOES
local PARTYFOES = keep('hate.PARTYFOES')            -- [masterId] = { t, n, [1..n] = foe }
local lastSweep = 0
local hostMod

local function getHost()
    if hostMod == nil then
        local ok, h = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_host')
        hostMod = (ok and type(h) == 'table') and h or false
    end

    return hostMod or nil
end

local function token(v)
    return (tostring(v == nil and '-' or v):gsub('%s+', '_'))
end

local function newEnt(id, entity)
    return { id = id, name = nameOf(entity), ce = 0, ve = 0, total = 0, level = 0, holder = false, cap = false, live = false, sinceA = 0,
             pubLevel = -1, pubCap = -1, share = 0, margin = 0, lastSeen = 0, isMate = false, slot = nil, entity = entity }
end

-- HT.loud: may [gown-hate] lines be printed at all? The core sets it once a second (R.tick): only while the master has a mate with a loaded
-- Rule Set, or !gown debug is on (hundreds of lines a minute with nothing loaded). True when the module is used alone.
HT.loud = true

local function publish(st, ent, now)
    -- only a real reading is published: with the table unreadable only the holder is known, which is not news
    if not st.ok then return end
    -- only on a change, per foe and member (the last published level and cap are kept even while quiet, so nothing old floods out later)
    if ent.pubLevel == ent.level and ent.pubCap == (ent.cap and 1 or 0) then return end
    ent.pubLevel, ent.pubCap = ent.level, ent.cap and 1 or 0
    if HT.loud == false then return end
    local slot = ''
    if ent.entity ~= nil then
        local h = getHost()
        if h ~= nil and h.isMate ~= nil and try(h.isMate, ent.entity) then
            local s = try(h.slotOf, ent.entity)
            if s ~= nil then slot = ' slot=' .. token(s) end
        end
    end

    print(string.format('[gown-hate] foe=%s who=%s%s level=%s cap=%d share=%d', token(st.name), token(ent.name), slot, HT.NAME[ent.level], ent.cap and 1 or 0,
        floor(ent.share * 100 + 0.5)))
end

-- foe:getEnmityList() once, fill the reused tables, give the levels, publish the changes. Returns the state (st.ok = false when the list
-- could not be read: then only the holder from foe:getTarget() is known).
function HT.update(foe, now)
    local fid = idOf(foe)
    if fid == nil then return nil end
    now = now or os.time()
    local st = FOES[fid]
    if st == nil then
        st = { id = fid, t = -1, seen = 0, ok = false, holderId = 0, holderTotal = 0, holderCE = 0, holderVE = 0, second = 0, active = 0, n = 0,
               ents = {}, list = {}, name = nameOf(foe), lvl = 0 }
        FOES[fid] = st
    end

    if st.t == now then return st end
    st.t, st.seen = now, now
    st.name = nameOf(foe)
    st.lvl = try(foe.getMainLvl, foe) or st.lvl
    for i = 1, st.n do st.list[i].live = false end

    local list = try(foe.getEnmityList, foe)
    st.ok = type(list) == 'table'
    st.active = 0
    local n = 0
    if st.ok then
        for _, x in pairs(list) do
            local entity = type(x) == 'table' and x.entity or nil
            local id = idOf(entity)
            if id ~= nil then
                local ent = st.ents[id]
                if ent == nil then
                    ent = newEnt(id, entity)
                    st.ents[id] = ent
                end

                ent.entity = entity
                if ent.lastSeen == 0 or ent.name == '?' then ent.name = nameOf(entity) end
                ent.ce, ent.ve = tonumber(x.ce) or 0, tonumber(x.ve) or 0
                ent.total = ent.ce + ent.ve
                local act = x.active
                ent.activeFlag = not (act == false or act == 0)
                if ent.activeFlag then st.active = st.active + 1 end
                ent.live, ent.lastSeen = true, now
                n = n + 1
                st.list[n] = ent
            end
        end
    end

    -- compact: the live entries first (the array part is reused; entries that are not live stay in st.ents for their last publish)
    st.n = n

    -- the holder: the foe's own target, else the highest CE+VE among active entries
    local tgt = try(foe.getTarget, foe)
    local hid = idOf(tgt) or 0
    if hid ~= 0 and st.ents[hid] == nil then
        local e = newEnt(hid, tgt)
        st.ents[hid] = e
    end

    local hent = hid ~= 0 and st.ents[hid] or nil
    if hent ~= nil and not hent.live then
        -- the target has no entry (claim only): known as the holder with nothing in the table
        hent.ce, hent.ve, hent.total, hent.live, hent.lastSeen, hent.activeFlag = 0, 0, 0, true, now, true
        n = n + 1
        st.list[n] = hent
        st.n = n
    end

    if hent == nil then
        local best, bt = nil, -1
        for i = 1, st.n do
            local e = st.list[i]
            if e.activeFlag and e.total > bt then best, bt = e, e.total end
        end

        hent = best
        hid = best ~= nil and best.id or 0
    end

    st.holderId = hid
    st.holderTotal = hent ~= nil and hent.total or 0
    st.holderCE, st.holderVE = hent ~= nil and hent.ce or 0, hent ~= nil and hent.ve or 0
    local second = 0
    for i = 1, st.n do
        local e = st.list[i]
        if e.id ~= hid and e.activeFlag and e.total > second then second = e.total end
    end

    st.second = second
    for i = 1, st.n do
        local e = st.list[i]
        e.holder = e.id == hid
        if e.activeFlag == false and not e.holder then
            e.level, e.share, e.margin = 0, 0, st.holderTotal
        else
            local was = e.level
            e.level = HT.rank(e.total, st.holderTotal, e.holder)
            if st.ok and e.level > was then e.roseAt = now end      -- moved up a step (foe_hate_rising reads it)
            e.share = st.holderTotal > 0 and e.total / st.holderTotal or (e.total > 0 and 1 or 0)
            e.margin = e.holder and (e.total - second) or (st.holderTotal - e.total)
        end

        e.cap = e.ce >= HT.CAP or e.ve >= HT.CAP
        if e.level == HT.A then
            if e.sinceA == 0 then e.sinceA = now end
        else
            e.sinceA = 0
        end

        publish(st, e, now)
    end

    -- a member who left the list: level 0, published once, forgotten after a while
    for id, e in pairs(st.ents) do
        if not e.live then
            if e.level ~= 0 or e.sinceA ~= 0 then
                e.level, e.sinceA, e.cap, e.share, e.margin, e.holder = 0, 0, false, 0, 0, false
                e.ce, e.ve, e.total = 0, 0, 0
                publish(st, e, now)
            end

            if now - e.lastSeen > HT.FORGET then st.ents[id] = nil end
        end
    end

    if now - lastSweep >= 10 then HT.sweep(now) end
    return st
end

function HT.sweep(now)
    now = now or os.time()
    lastSweep = now
    for id, st in pairs(FOES) do
        if now - st.seen > HT.FORGET then FOES[id] = nil end
    end

    for id, pf in pairs(PARTYFOES) do
        if now - pf.t > HT.FORGET then PARTYFOES[id] = nil end
    end
end

function HT.reset()
    for k in pairs(FOES) do FOES[k] = nil end
    for k in pairs(PARTYFOES) do PARTYFOES[k] = nil end
    lastSweep = 0
end

-----------------------------------
-- the foes a party fights (once per second per master)
-----------------------------------
local function isFoe(e)
    return try(e.isMob, e) == true
end

local function addFoe(pf, n, f)
    if f == nil or not isFoe(f) then return n end
    local id = idOf(f)
    for i = 1, n do
        if pf[i] == f or idOf(pf[i]) == id then return n end
    end

    n = n + 1
    pf[n] = f
    return n
end

-- list: the party (array of entities); extra: a foe the caller already knows (ctx.foe). Returns the cached array, `n` foes in [1..n].
function HT.partyFoes(masterId, list, extra, now)
    now = now or os.time()
    local pf = PARTYFOES[masterId]
    if pf == nil then
        pf = { t = -1, n = 0 }
        PARTYFOES[masterId] = pf
    end

    if pf.t == now and (extra == nil or pf.extra == extra) then return pf end
    pf.t, pf.extra = now, extra
    local n = addFoe(pf, 0, extra)
    for _, e in ipairs(list or {}) do
        if try(e.isEngaged, e) == true then n = addFoe(pf, n, try(e.getTarget, e)) end
    end

    for i = n + 1, pf.n do pf[i] = nil end
    pf.n = n
    return pf
end

-- the once-a-second pass for a party: update every foe it fights
function HT.tick(masterId, list, extra, now)
    now = now or os.time()
    local pf = HT.partyFoes(masterId, list, extra, now)
    for i = 1, pf.n do HT.update(pf[i], now) end
    return pf
end

-----------------------------------
-- reads (the state must have been updated this second: HT.update / HT.tick)
-----------------------------------
function HT.state(foe, now)
    local id = idOf(foe)
    local st = id ~= nil and FOES[id] or nil
    if st == nil then return nil end
    now = now or os.time()
    if now - st.t > HT.STALE then return nil end
    return st
end

function HT.ent(foe, member, now)
    local st = HT.state(foe, now)
    if st == nil then return nil, nil end
    local mid = idOf(member)
    if mid == nil then return nil, st end
    return st.ents[mid], st
end

-- the member's rank (0..4) on this foe, or nil when there is no reading
function HT.level(foe, member, now)
    local e, st = HT.ent(foe, member, now)
    if st == nil then return nil end
    if e == nil or not e.live then return 0, st end
    return e.level, st
end

function HT.holds(foe, member, now)
    local lv = HT.level(foe, member, now)
    return lv == HT.A
end

-- seconds the member has been at level A (0 when not at A)
function HT.stableFor(foe, member, now)
    local e = HT.ent(foe, member, now)
    if e == nil or e.sinceA == 0 then return 0 end
    return (now or os.time()) - e.sinceA
end

-----------------------------------
-- HOLDS: does the member really HOLD the foe? (the top of the enmity list AND the foe's live target)
--
-- Level A on its own is NOT enough: the hate service names the foe's own target the holder (HT.rank: isHolder -> A), so A only says
-- "the foe is on this member". A member the foe is pointing at while another member carries more CE+VE is being PASSED: the foe
-- turns back the moment the totals move, and the member does not hold anything.
--
-- The real hold is the member on TOP of the enmity list: its CE+VE is the highest of the active entries (the holder's margin over
-- the next member, `ent.margin`, is its lead). The server picks the foe's target by that same number (the header of this file),
-- so "the target AND the top of the list" is the reading of one fact, not two.
--
-- Why it matters: the hate conditions that ask "does the tank hold the foe" (hate_stable and its hold clock) must start counting
-- the hold at the moment the tank really holds it. Counting from "the foe is on the tank" alone started the clock while the tank
-- was still being passed, so the gate opened a hold early (the tank had held for 1 s of real hold when the gate let the row act).
--
-- The enmity table has to be readable: with the table unreadable the only thing known is the foe's target, and "the target" is
-- not a hold. The answer is then false, never a guess.
-----------------------------------
function HT.holdsFoe(foe, member, now)
    local e, st = HT.ent(foe, member, now)
    if st == nil or not st.ok or e == nil or not e.live then return false end
    if e.id ~= st.holderId then return false end                     -- the foe's live target (the holder)
    return e.margin >= 0                                           -- and the top of the enmity list (its lead over the next member)
end

-----------------------------------
-- hidden enmity stats
-----------------------------------
local DATA
local function data()
    if DATA == nil then
        local ok, d = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_hate_data')
        DATA = (ok and type(d) == 'table') and d or { spell = {}, ability = {} }
    end

    return DATA
end

-- the multiplier from the member's ENMITY mod (-50..100 percent), readable on trusts and players
function HT.bonus(member)
    local m = 0
    local mod = xi ~= nil and xi.mod ~= nil and xi.mod.ENMITY or nil
    if mod ~= nil and member ~= nil then m = try(function() return member:getMod(mod) end) or 0 end
    if m < -50 then m = -50 elseif m > 100 then m = 100 end
    return (100 + m) / 100, m
end

function HT.cureMod(L)
    if L <= 10 then return L + 10 end
    if L <= 50 then return 20 + (L - 10) / 2 end
    return 40 + (L - 50) * 0.6
end

function HT.damageEnmity(dmg, foeLevel, bonus)
    local dm = (foeLevel or 0) * 31 / 50 + 6
    local ce, ve = floor(80 / dm * dmg), floor(240 / dm * dmg)
    return floor(ce * (bonus or 1)), floor(ve * (bonus or 1))
end

function HT.cureEnmity(hp, curedLevel, bonus, tranquil)
    local cm = HT.cureMod(curedLevel or 1)
    local k = (bonus or 1) * (1 - (tranquil or 0))
    return floor(40 / cm * hp * k), floor(240 / cm * hp * k)
end

function HT.tableEnmity(name, bonus)
    local d = data()
    local t = type(name) == 'string' and (d.spell[name:upper()] or d.ability[name:upper()]) or nil
    if t == nil then return nil end
    return floor(t[1] * (bonus or 1)), floor(t[2] * (bonus or 1))
end

function HT.isHeavyAbility(name)
    local t = type(name) == 'string' and data().ability[name:upper()] or nil
    return t ~= nil and t[1] + t[2] >= HT.HEAVY_ABILITY
end

-- A default damage guess for a damage action whose `amount` the row did not give: level * 4 (tune with the row's `amount`)
function HT.guessDamage(member)
    local lv = try(function() return member:getMainLvl() end) or 1
    return lv * 4
end

-- hateAfter(foe, member, action, amount, curedLevel)
--   action: 'damage' (amount = damage), 'cure' (amount = HP restored, curedLevel = the cured member's level), a spell or ability NAME from the
--           tables ('FLASH', 'PROVOKE'), or { ce = n, ve = n } (final values, no multiplier)
-- returns after (the member's CE+VE once the action lands), ce, ve, info { bonus, holder, holderTotal, notes }   (nil when it cannot be predicted)
function HT.hateAfter(foe, member, action, amount, curedLevel, now)
    now = now or os.time()
    local st = HT.state(foe, now)
    local mid = idOf(member)
    if foe == nil or mid == nil then return nil end
    local ce0, ve0, age = 0, 0, 0
    local active = 0
    if st ~= nil then
        local e = st.ents[mid]
        if e ~= nil and e.live then ce0, ve0 = e.ce, e.ve end
        age = max(0, now - st.t)
        active = st.active
    else
        local c = try(function() return foe:getCE(member) end)
        local v = try(function() return foe:getVE(member) end)
        if c == nil and v == nil then return nil end
        ce0, ve0 = c or 0, v or 0
    end

    ve0 = max(0, ve0 - HT.VE_DECAY * age)
    local bonus, mod = HT.bonus(member)
    local addCE, addVE
    if type(action) == 'table' then
        addCE, addVE = tonumber(action.ce) or 0, tonumber(action.ve) or 0
    elseif action == 'damage' then
        local foeLvl = (st ~= nil and st.lvl) or try(function() return foe:getMainLvl() end) or 0
        addCE, addVE = HT.damageEnmity(amount or HT.guessDamage(member), foeLvl, bonus)
    elseif action == 'cure' then
        local L = curedLevel or try(function() return member:getMainLvl() end) or 1
        local tq = 0
        local tqMod = xi ~= nil and xi.mod ~= nil and xi.mod.TRANQUIL_HEART or nil
        if tqMod ~= nil then tq = (try(function() return member:getMod(tqMod) end) or 0) / 100 end
        addCE, addVE = HT.cureEnmity(amount or 0, L, bonus, tq)
    elseif type(action) == 'string' then
        addCE, addVE = HT.tableEnmity(action, bonus)
        if addCE == nil then return nil end
    else
        return nil
    end

    if active == 0 and ce0 == 0 and ve0 == 0 then addCE, addVE = addCE + HT.FIRST_CE, addVE + HT.FIRST_VE end
    local ce, ve = min(ce0 + addCE, HT.CAP), min(ve0 + addVE, HT.CAP)
    local holderTotal = 0
    if st ~= nil then holderTotal = st.holderCE + max(0, st.holderVE - HT.VE_DECAY * age) end
    return ce + ve, ce, ve, { bonus = bonus, mod = mod, holderTotal = holderTotal, holder = st ~= nil and st.holderId or 0, age = age }
end

-- hate_safe: would this action leave the member short of the holder by the margin? Returns safe, after, holderTotal.
-- The holder is always safe (nothing to pass). Unknown action or no reading: not safe (the row waits).
function HT.safe(foe, member, action, amount, curedLevel, opts, now)
    opts = opts or {}
    local after, _, _, info = HT.hateAfter(foe, member, action, amount, curedLevel, now)
    if after == nil then return false, nil, nil end
    local st = HT.state(foe, now)
    if st == nil then return false, after, nil end
    if idOf(member) == st.holderId then return true, after, info.holderTotal end
    local holder = info.holderTotal
    local need = max(opts.margin or 0, holder * (opts.pct or HT.MARGIN_PCT) / 100)
    return holder - after >= need, after, holder
end

-----------------------------------
-- weakness (where the server exposes it)
-----------------------------------
-- Spell damage taken per element is a foe mod; the exact mod names are a real-engine question (NEEDS REAL ENGINE VERIFICATION). The service
-- tries these names in xi.mod and returns the element with the highest damage taken, or nil when none is readable.
HT.WEAK_MODS = { FIRE = { 'SDT_FIRE', 'FIRE_SDT' }, BLIZZARD = { 'SDT_ICE', 'ICE_SDT' }, AERO = { 'SDT_WIND', 'WIND_SDT' },
                 STONE = { 'SDT_EARTH', 'EARTH_SDT' }, THUNDER = { 'SDT_THUNDER', 'THUNDER_SDT', 'SDT_LIGHTNING' }, WATER = { 'SDT_WATER', 'WATER_SDT' } }

-- the damage-taken mod of one element's family on the foe (higher = takes more), 0 when it cannot be read
function HT.taken(foe, family)
    if foe == nil or xi == nil or xi.mod == nil then return 0 end
    for _, n in ipairs(HT.WEAK_MODS[family] or {}) do
        if xi.mod[n] ~= nil then return try(function() return foe:getMod(xi.mod[n]) end) or 0 end
    end

    return 0
end

function HT.weakness(foe)
    if foe == nil or xi == nil or xi.mod == nil then return nil end
    local best, bv, tied
    for fam, names in pairs(HT.WEAK_MODS) do
        for _, n in ipairs(names) do
            local mod = xi.mod[n]
            if mod ~= nil then
                local v = try(function() return foe:getMod(mod) end)
                if v ~= nil then
                    if bv == nil or v > bv then best, bv, tied = fam, v, false elseif v == bv then tied = true end
                end

                break
            end
        end
    end

    -- a weakness is ONE element that takes more than the rest: all elements equal (nothing set, or all average) is no reading
    if tied then return nil end
    return best, bv
end

return HT
