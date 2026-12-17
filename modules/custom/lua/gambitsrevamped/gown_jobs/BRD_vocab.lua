-----------------------------------
-- Gambits Revamped: the Bard job pack, the vocabulary her rows need that gown_rows.lua (the Core) does not have yet.
-- It is the JOB's own vocabulary (V.vocab), handed to R.tiers as the overlay: while the Bard's rows are built it is looked up FIRST,
-- so the ids below mean the Bard's words and no other job's rows change (the shared registry is left alone; the Core files are not edited here).
-- The two ids:
--   missing_status { effect, who }  the row's TARGET lacks the effect (the foe for a foe row). The stock Squads Bard rule is
--                                   NOT_STATUS ELEGY / REQUIEM on the party's target: the song lands on the foe, so she must not
--                                   sing it again while the foe still carries it.
--   sing_foe { spells, retry }      sing a song ON the foe: the first of `spells` she has unlocked, cast on the row's target, at most
--                                   once every `retry` seconds (the stock rule's retry 30 s). The Core `song` action sings on herself
--                                   (the song lands on everyone in reach), so a song aimed at one foe needs its own action.
-- The list of what was added is V.added, and docs/GAMBIT_VOCABULARY_ADDITIONS.md names the ids Core should adopt.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local os = os

local V = { added = { targets = {}, conditions = {}, actions = {} } }

-- the job's own words: the overlay the Bard's rows are built with (never the shared registry)
V.vocab = V.vocab or { targets = {}, actions = {}, conditions = {} }

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function isAlive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function isList(t) return type(t) == 'table' and t.getPos == nil and t.getID == nil end

-- argument checks (nil = fine, else field, why)
local function optNum(a, k) if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function optStr(a, k) if a[k] ~= nil and type(a[k]) ~= 'string' then return k, k .. ' a string' end end
local function needStr(a, k) if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end end
local function first(...)
    for _, f in ipairs({ ... }) do
        local k, why = f()
        if k then return k, why end
    end
end

local function hasEffect(e, name) return try(function() return H.hasEffect(e, name) end) == true end

-- the entity the row is about: its target (the foe for a foe row), as a list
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
    return targetsOf(mob, ctx, row)
end

-----------------------------------
-- conditions
-----------------------------------
-- missing_status { effect, who }: the target (the foe for a foe row) lacks the effect. The stock Bard rule is NOT_STATUS ELEGY /
-- REQUIEM on the party's target: the song lands on the foe, so she must not sing it again while the foe still carries it.
V.vocab.conditions.missing_status = {
    valid = function(a) return first(function() return needStr(a, 'effect') end, function() return optStr(a, 'who') end) end,
    fn = function(mob, ctx, a, row)
        for _, e in ipairs(subjects(mob, ctx, row, a)) do
            if isAlive(e) and not hasEffect(e, a.effect) then return true end
        end

        return false
    end,
}
V.added.conditions[#V.added.conditions + 1] = 'missing_status'

-- foe_buffed { }: the target (the foe) carries a buff Magic Finale takes off. The server reads a mob's status effects (H.hasEffect on the foe, the way Elegy and
-- Requiem are read), so this needs no engine change; an effect name the engine does not know reads as absent. The list is the usual mob buffs.
V.DISPELLABLE = { 'HASTE', 'PROTECT', 'SHELL', 'BLINK', 'STONESKIN', 'REGEN', 'REFRESH', 'PHALANX', 'ATTACK_BOOST', 'DEFENSE_BOOST', 'EVASION_BOOST', 'MAGIC_ATK_BOOST',
                  'MAGIC_DEF_BOOST', 'ACCURACY_BOOST', 'COUNTERSTANCE', 'BERSERK', 'WARCRY', 'AQUAVEIL', 'ENFIRE', 'ENBLIZZARD', 'ENAERO', 'ENSTONE', 'ENTHUNDER', 'ENWATER', 'MIGHTY_STRIKES' }
-- a buff the game does not mark as removable (flag bit 0) stays on through Magic Finale: singing at it again does nothing
local function removable(e, name)
    if not hasEffect(e, name) then return false end
    local flags = try(function() return e:getStatusEffect(xi.effect[name]):getEffectFlags() end)
    return flags == nil or flags % 2 == 1
end
V.vocab.conditions.foe_buffed = {
    fn = function(mob, ctx, a, row)
        for _, e in ipairs(subjects(mob, ctx, row, a or {})) do
            if isAlive(e) then
                for _, name in ipairs(V.DISPELLABLE) do
                    if removable(e, name) then return true end
                end
            end
        end

        return false
    end,
}
V.added.conditions[#V.added.conditions + 1] = 'foe_buffed'

-----------------------------------
-- actions
-----------------------------------
-- the foe a song is aimed at: the Core `foe` (the party's target). The Bard's foe rows never aim at a member.
-- foe_extra_aggro: a mate's Lullaby on the add
local ALLOWED = { self = true, foe = true, foe_of_tank = true, foe_extra_aggro = true }

-- per mate and key: when it last sang (the retry gap), pruned with the mate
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

local retryValid = function(a) return first(function() return optNum(a, 'retry') end, function() return optStr(a, 'retry_key') end) end

-- the entities an action works on: the row's target, narrowed by the row's own status conditions (missing_status on the target, not on
-- herself): the row that asks for a song on "a foe without Elegy" sings at that foe, and never at a foe that already carries it.
local function songTargets(mob, ctx, row)
    local list = targetsOf(mob, ctx, row)
    local out = {}
    for _, e in ipairs(list) do
        local keep = true
        for _, c in ipairs(row.spec.when or {}) do
            if c.cond == 'missing_status' and c.args ~= nil and c.args.who ~= 'self' then
                if hasEffect(e, c.args.effect) then keep = false end
            end
        end

        if keep then out[#out + 1] = e end
    end

    return out
end

-- sing_foe { spells, retry | retry_key }: sing the first of `spells` she has unlocked, on the row's target, at most once every `retry`
-- seconds (the stock rule's retry 30 s). The spell list is written out (best first) instead of a family name: the Core derives the tiers
-- as FAMILY, FAMILY_II, ... and the Elegy spells are BATTLEFIELD_ELEGY and CARNAGE_ELEGY, the Requiem ones FOE_REQUIEM..FOE_REQUIEM_VI.
V.vocab.actions.sing_foe = {
    targets = ALLOWED,
    valid = function(a)
        if type(a.spells) ~= 'table' or #a.spells == 0 then return 'spells', 'spells must be a non-empty list' end
        for _, n in ipairs(a.spells) do
            if type(n) ~= 'string' or n == '' then return 'spells', 'spells must be spell names' end
        end

        return retryValid(a)
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.run = function(mob, ctx)
            local gap = retrySecs(mob, row, a)
            for _, t in ipairs(songTargets(mob, ctx, row)) do
                local key = row.id .. ':' .. tostring(idOf(t))
                if retryOk(mob, key, gap) then
                    for _, n in ipairs(a.spells) do
                        if not R.asleepSkip(row.spec.target.rule, n, t) and H.unlocked(mob, 'spell', n) and H.castSpell(mob, n, t) then
                            if gap ~= nil and gap > 0 then noteRetry(mob, key) end
                            return true
                        end
                    end
                end
            end

            return false
        end
    end,
}
V.added.actions[#V.added.actions + 1] = 'sing_foe'

-- song_one { song, mp }: Pianissimo, then the song on one caster. Used only when singing it to the whole area would not do: a fighter stands
-- close enough to take it too, or the caster is outside her area reach. Otherwise the ordinary song lines do the work.
V.vocab.actions.song_one = {
    targets = { ally_caster = true, ally_tank = true },
    valid = function(a)
        if type(a.song) ~= 'string' or a.song == '' then return 'song', 'song must be a song name' end
    end,
    build = function(row, spec, target)
        local a = spec.action.args
        local function wants(mob, e)
            if idOf(e) == idOf(mob) then return false end      -- (live 12/10) never on herself: Pianissimo is for one other member
            local lad = H.LADDER[a.song]
            -- a row with `job` is for that job only, and always by Pianissimo: an area song would not give him his own pair
            if a.job ~= nil and e:getMainJob() ~= a.job then return false end
            if lad == nil or mob:checkDistance(e) > 20 then return false end
            local has
            if H.hasSong ~= nil then has = H.hasSong(mob, e, a.song) else has = H.hasEffect(e, lad.effect) end
            if has then return false end
            if a.job ~= nil then return true end
            local mp = try(function() return e:getMPP() end)
            if mp ~= nil and mp > (a.mp or 75) then return false end
            if mob:checkDistance(e) > H.RANGE then return true end
            for _, m in ipairs(H.party(mob)) do
                if m ~= mob and m:isAlive() and not H.mpUser(m) and mob:checkDistance(m) <= H.RANGE then return true end
            end

            return false
        end
        row.run = function(mob, ctx)
            local on = H.hasEffect(mob, 'PIANISSIMO')
            -- on the road (H.songWaits): standing to sing would stop the mates behind her
            if H.songWaits ~= nil and H.songWaits(mob) then
                if on and not (H.inFlight ~= nil and H.inFlight(mob)) then try(function() mob:delStatusEffect(xi.effect.PIANISSIMO) end) end
                return false
            end
            local _, name = H.spellFor(a.song, mob:getMainLvl())
            -- (live 12/10) whose Pianissimo is up: only that row casts into it or drops it, and no area song cancels it meanwhile
            local mine = (a.job or 0) * 10 + (a.song == 'MARCH' and 1 or 2)
            local fresh = os.time() - mob:getLocalVar('GOWN_PIAN_AT') <= 6
            if on and fresh and mob:getLocalVar('GOWN_PIAN_FOR') ~= mine then return false end
            if name ~= nil then
                -- (live 12/10) ally_tank gives ONE member, ally_caster a list
                local who = target.who(mob)
                if who ~= nil and (type(who) ~= 'table' or who.getID ~= nil) then who = { who } end
                for _, e in ipairs(who or {}) do
                    local key = 'GOWN_ONE_' .. tostring(idOf(e)) .. (a.job ~= nil and a.song or '')
                    -- (live 12/10) a job row waits 90 s before it sings the same song on him again (a song lasts 120 s): when the song read as
                    -- missing right after it was sung, March and Ballad II were recast over each other without end
                    if os.time() - mob:getLocalVar(key) >= (a.job ~= nil and 90 or 30) and wants(mob, e) then
                        if not on then
                            if not H.useAbility(mob, 'PIANISSIMO', mob) then return false end
                            mob:setLocalVar('GOWN_PIAN_FOR', mine)
                            mob:setLocalVar('GOWN_PIAN_AT', os.time())
                            return true
                        end
                        if a.job ~= nil then
                            -- what he holds as she starts: tells a song that never landed from one that was pushed off
                            local held = try(function()
                                local t = {}
                                for _, st in pairs(e:getStatusEffects()) do
                                    local id = st:getEffectType()
                                    if id >= xi.effect.REQUIEM and id <= xi.effect.NOCTURNE then t[#t + 1] = id .. ':' .. st:getTier() .. ':' .. st:getTimeRemaining() end
                                end
                                return table.concat(t, ' ')
                            end)
                            print(string.format('[gown-song] %s sings %s on %s; songs held (effect:tier:ms left): %s', mob:getName(), name, e:getName(), tostring(held)))
                        end
                        local cast, why = H.castSpell(mob, name, e, { range = 20 })
                        if cast or why ~= 'busy' then mob:setLocalVar(key, os.time()) end
                        -- (!gown debug on) whether it reached him: the cast itself leaves no line when it ends (a song takes 8 s at most)
                        if cast and a.job ~= nil and H.dbg ~= nil and H.hasSong ~= nil then
                            try(function()
                                mob:timer(11000, function(m)
                                    H.dbg(string.format('[gown-song] %s: %s on %s %s', m:getName(), name, e:getName(),
                                        H.hasSong(m, e, a.song) and 'landed' or 'did not land'))
                                end)
                            end)
                        end
                        if cast or why == 'busy' then return true end      -- Pianissimo is up: nothing else of hers goes in between
                        break      -- refused (recast, a wall, out of reach): drop it below rather than stand there holding it
                    end
                end
            end
            -- nobody to give it to any more: drop it, or her next area song would reach only herself
            -- (live 12/11) never under her own cast: the song on him takes 8 s and this row runs again meanwhile (out of a fight no Wait line
            -- stands above it). Without Pianissimo the song cannot go to him, so she stopped casting and he never got March
            if on and not (H.inFlight ~= nil and H.inFlight(mob)) then try(function() mob:delStatusEffect(xi.effect.PIANISSIMO) end) end

            return false
        end
    end,
}
V.added.actions[#V.added.actions + 1] = 'song_one'

-- soul_voice: her own line for the two hour ability (the general use_ability action is registered by a job file that loads after this one)
V.vocab.actions.soul_voice = {
    targets = { self = true },
    build = function(row) row.run = function(mob) return H.useAbility(mob, 'SOUL_VOICE', mob) end end,
}
V.added.actions[#V.added.actions + 1] = 'soul_voice'

-- tactician: the link to the Squad Tactician (crowds/squad_tactician.py, run by the chat helper). Every few seconds in a fight the line writes
-- what is going on and reads back the advice. Song picks take over her Minuet or March slot while they last; buff picks are asked of the party
-- the same way a typed request is. It never takes her turn.
-- (pull-off step 5) beside the add-on's own files, never in the dev team's server tree; renamed from squad_tact_* (not their prefix)
local TACT_IN, TACT_OUT = '../Ashita/config/addons/GambitsRevamped/gown_tact_in.json', '../Ashita/config/addons/GambitsRevamped/gown_tact_out.txt'
local TACT_BUFFS = { haste = 'HASTE', protect = 'PROTECT', shell = 'SHELL', refresh = 'REFRESH', phalanx = 'PHALANX' }
local T = { writeAt = 0, readAt = 0, seq = nil, buffAt = {} }
V.tactician = T

local function clean(text) return (tostring(text or ''):gsub('[^%w_ ]', '')) end

-- the jobs that stand and swing; their average chance to hit this foe is what the advice is about (the same sum Squads used)
local FRONT = H.ROLE.front      -- gown_common.lua H.ROLE

function T.snapshot(mob, master, foe, now)
    local party, dead, hits, swingers = {}, 0, 0, 0
    for _, m in pairs(try(function() return master:getPartyWithTrusts() end) or {}) do
        if try(function() return m:isAlive() end) then
            local over = FRONT[m:getMainJob()] and try(function() return m:getACC() - foe:getEVA() end) or nil
            if over ~= nil then hits, swingers = hits + math.max(20, math.min(95, 75 + math.floor(over / 2))), swingers + 1 end
            local mmp = try(function() return m:getMaxMP() end) or 0
            party[#party + 1] = string.format('{"n":"%s","j":%d,"hp":%d,"mp":%d}', clean(m:getName()), m:getMainJob(), m:getHPP(),
                mmp > 0 and math.floor(m:getMP() * 100 / mmp) or -1)
        else
            dead = dead + 1
        end
    end
    local on = try(function() return foe:getTarget():getName() end)
    local rate = swingers > 0 and math.floor(hits / swingers) or 0
    return string.format('{"t":%d,"zone":%d,"foe":"%s","flv":%d,"plv":%d,"fhp":%d,"on":"%s","hit":%d,"acc":0,"def":0,"heavy":0,"dead":%d,"mobs":1,"zname":"%s","party":[%s]}',
        now, master:getZoneID(), clean(foe:getName()), foe:getMainLvl(), master:getMainLvl(), foe:getHPP(), clean(on), rate, dead,
        clean(try(function() return master:getZone():getName() end)), table.concat(party, ','))
end

-- seq=<n> songs=<a,b> buffs=<x,y> ttl=<s>: only song and buff names this knows are taken
function T.apply(mob, master, text, now)
    local seq = tonumber(text:match('seq=(%d+)') or '')
    if seq == nil or seq == T.seq then return false end
    local isFirst = T.seq == nil
    T.seq = seq
    if isFirst then return false end      -- what was in the file before this fight is old advice
    local ttl = math.max(5, math.min(90, tonumber(text:match('ttl=(%d+)') or '') or 30))
    for word in (text:match('songs=([%a,]*)') or ''):gmatch('%a+') do
        if H.wishSong(mob, word:upper(), ttl) then print(string.format('[tactician] %s: %s for %d s', mob:getName(), word, ttl)) end
    end
    local PR = rawget(_G, 'PARTY_REQUESTS') or try(require, 'modules/custom/lua/gambitsrevamped/party_requests')
    if type(PR) ~= 'table' or PR.request == nil then return true end
    for _, m in pairs(try(function() return master:getPartyWithTrusts() end) or {}) do
        local mmp = try(function() return m:getMaxMP() end) or 0
        if try(function() return m:getMainJob() end) == 3 and mmp > 0 and m:getMP() * 100 / mmp < 70 then return true end      -- the healer's MP comes first
    end
    for word in (text:match('buffs=([%a,]*)') or ''):gmatch('%a+') do
        local effect = TACT_BUFFS[word]
        local id = effect ~= nil and xi ~= nil and xi.effect ~= nil and xi.effect[effect] or nil
        if id ~= nil and now >= (T.buffAt[word] or 0) then
            for _, m in pairs(try(function() return master:getPartyWithTrusts() end) or {}) do
                -- Refresh only for someone with MP, Haste only for someone who swings
                local fits = (word ~= 'refresh' or (try(function() return m:getMaxMP() end) or 0) > 0) and (word ~= 'haste' or FRONT[try(function() return m:getMainJob() end) or 0])
                if fits and try(function() return m:isAlive() and not m:hasStatusEffect(id) end) then
                    T.buffAt[word] = now + 120
                    try(PR.request, master, word .. ' ' .. m:getName(), true, { ours = true })      -- only our Active mates, never a Squads-run or Ready one
                    break
                end
            end
        end
    end
    return true
end

V.vocab.actions.tactician = {
    targets = ALLOWED,
    build = function(row)
        row.run = function(mob, ctx)
            local master, foe, now = ctx.master, ctx.foe, os.time()
            if master == nil or foe == nil then return false end
            if now >= T.writeAt then
                T.writeAt = now + 8
                local line = try(T.snapshot, mob, master, foe, now)
                local f = line ~= nil and io.open(TACT_IN, 'w') or nil
                if f then f:write(line) f:close() end
            end
            if now >= T.readAt then
                T.readAt = now + 4
                local f = io.open(TACT_OUT, 'r')
                if f then
                    local text = f:read('*l') or ''
                    f:close()
                    try(T.apply, mob, master, text, now)
                end
            end
            return false
        end
    end,
}
V.added.actions[#V.added.actions + 1] = 'tactician'

return V
