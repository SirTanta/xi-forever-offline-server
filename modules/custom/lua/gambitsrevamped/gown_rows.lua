-----------------------------------
-- Gambits Revamped: the gambit row interpreter (data rows -> engine rows).
-- the player's rule (MASTER_REQUIREMENTS): every behavior is a gambit line made from a fixed Target + Condition + Action vocabulary; nothing is automatic
-- or hidden; every action maps to a row. A row is DATA:
--   { id, label, on, minLevel, sub, ooc, town, keys,
--     target = { rule = <target id>, args = {...} },
--     when   = { { cond = <condition id>, args = {...}, neg = true|nil }, ... },      -- all must hold, top to bottom
--     action = { type = <action id>, args = {...} } }
-- R.build(spec) turns one into the row table the engine (gambits_own.lua) already runs (move / song / run / when). Each vocabulary id is a tiny
-- function below that calls the proven U1/U2 helpers in gown_common (H.runSong, H.runMove, H.casterLacks, H.phase ...), so behavior stays identical.
-- Ids that exist in gambits_vocab.lua keep their name; new ones are named the same way (marked NEW). An unknown id is refused: the row is not built
-- and one [gown-error] line says which id of which row.
--
-- Add a row = write a table in a job's rows file (see gown_jobs/BRD_rows.lua), nothing else.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local R = {}
local os = os
local host = H.host

-- the hate service and the stand geometry are separate modules, loaded on first use (a missing one only disables its vocabulary)
local function lazy(name)
    local m
    return function()
        if m == nil then
            local ok, v = pcall(require, 'modules/custom/lua/' .. ((name:match('^gown_') or name:match('^party_requests') or name:match('^xk_ready')) and 'gambitsrevamped/' or '') .. name)
            m = (ok and type(v) == 'table') and v or false
        end

        return m or nil
    end
end

local HTm, STm = lazy('gown_hate'), lazy('gown_stand')
local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end

-- argument checks: each `valid` returns nil when the args are fine, or (field, why) for the first bad one
local function needStr(a, k) if type(a[k]) ~= 'string' or a[k] == '' then return k, k .. ' must be a non-empty string' end end
local function needNum(a, k) if type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function optNum(a, k) if a[k] ~= nil and type(a[k]) ~= 'number' then return k, k .. ' must be a number' end end
local function optStr(a, k) if a[k] ~= nil and type(a[k]) ~= 'string' then return k, k .. ' must be a string' end end
local function optBool(a, k) if a[k] ~= nil and type(a[k]) ~= 'boolean' then return k, k .. ' must be true or false' end end
local function first(...)
    for _, f in ipairs({ ... }) do
        local k, why = f()
        if k then return k, why end
    end
end

-----------------------------------
-- targets: who the action is about
-----------------------------------
-- (decided THF-2) with no tank job in the party the OWNER counts as the tank, for the jobs listed here (the Thief: her opening Trick Attack, her line-up and her
-- hold stand behind whoever the foe is on, and with no tank that is the human). Other jobs keep "no tank" (a healer's lines on the tank skip, a caster's
-- spacing uses no tank) until the owner decides for them: widening this table is the one place to change.
local OWNER_COUNTS_AS_TANK = { [6] = true }       -- THF
function R.ownerCountsAsTank(mob)
    local j = try(function() return mob:getMainJob() end)
    return j ~= nil and OWNER_COUNTS_AS_TANK[j] == true and not H.isTank(mob)
end

R.targets = {
    -- vocab: self (the actor; a song cast on herself lands on the whole party in reach)
    self = { who = function(mob) return mob end },
    -- vocab: ally_tank / ally_healer (the U1 job priority lists)
    -- (THF-2) no tank job in the party: for a Thief the owner counts as the tank (R.ownerCountsAsTank)
    ally_tank = { who = function(mob)
        local t = H.findByJobs(mob, H.TANK_JOBS)
        if t == nil and R.ownerCountsAsTank(mob) then return try(function() return mob:getMaster() end) end
        return t
    end },
    -- (decision 5) the healer is the first of WHM, SCH, RDM present (H.ROLE.healer). A stand line measured from the healer keeps the WHM (R.standGoal)
    ally_healer = { who = function(mob) return H.findByJobs(mob, H.HEALER_JOBS) end },
    -- (decision 4) the KO'd members a Raise may go on, healers first; a raiser who is no healer only takes a KO'd healer while one stands (H.koTargets)
    ally_ko = { who = function(mob, ctx) return H.koTargets(mob, ctx) end },
    -- NEW: foe (the party's target) and ally_foe_target (the party member the foe is targeting): reference points for `stand`
    foe = { who = function(mob, ctx, foe) return foe end },
    ally_foe_target = { who = function(mob, ctx, foe)
        local t = foe ~= nil and try(function() return foe:getTarget() end) or nil
        if t ~= nil and try(function() return t:isMob() end) ~= true then return t end
    end },
    -- NEW (2026-11-22, the DD assist line): the foe the tank is engaged with; else the party's target; else a foe already fighting one of us
    -- (a member's engaged target whose own target is a member: the puller's foe once it is on the party). Always a live mob, never a member.
    foe_of_tank = { who = function(mob, ctx, foe) return R.foeOfTank(mob, ctx, foe) end },
    -- vocab: ally_caster; `casters` makes a song row sing for the casters only (U1 `casters = true`: reach and Ballad MP gate count casters only)
    ally_caster = {
        casters = true,
        who = function(mob)
            local out = {}
            for _, e in ipairs(H.party(mob)) do
                if e ~= mob and H.CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() then out[#out + 1] = e end
            end

            return out
        end,
    },
}

-----------------------------------
-- conditions: fn(mob, ctx, args, row) -> boolean. ctx is the engine ctx (the party array plus .list, .foe ...). neg = true flips the result.
-----------------------------------
R.conditions = {
    -- NEW: the Ballad trip phase is N (0 = at the tank, 1 = at the casters)
    phase_is = { valid = function(a)
        if a.n ~= 0 and a.n ~= 1 and a.n ~= 2 then return 'n', 'n must be 0, 1 or 2 (2 = the Minuet trip)' end
    end, fn = function(mob, ctx, a) return H.phase(mob) == a.n end },
    -- vocab: party_lacks. Someone in reach lacks the song. who = 'caster': the casters of the party, with the row's MP gate for Ballad.
    party_lacks = {
        valid = function(a)
            if a.who ~= 'caster' then return 'who', "who must be 'caster'" end
            return needStr(a, 'song')
        end,
        -- (BRD-1) no walk row waits on ballad_pending any more, so the refresh before it wears off (the song timer inside H.due) has to pass THIS row's gate too:
        -- without it Ballad was only sung again after it ran out (122 s instead of about 94 s)
        fn = function(mob, ctx, a, row)
            -- The two rest songs use their own MP threshold, not the combat Ballad default.
            if row and row.song ~= a.song then row = nil end
            if H.casterLacks(mob, ctx, a.song, row) then return true end
            return a.song == 'BALLAD' and R.conditions.ballad_pending.fn(mob, ctx, nil, row) == true
        end,
    },
    -- vocab: caster_mp_under. A caster is at or under the row's MP gate (setting `key`, default key mp; 0 = no gate). A player-run Bard has no
    -- caster check (it only suggests the missing song), so it passes there exactly as U1 did.
    caster_mp_under = { valid = function(a) return optStr(a, 'key') end, fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return true end
        local gate = H.opt(mob, row, a.key or 'mp', 0)
        if gate == nil or gate <= 0 then return true end
        for _, e in ipairs(ctx) do
            if e ~= mob and H.CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() then
                local ok, mpp = pcall(function() return e:getMPP() end)
                if (not ok) or mpp == nil or mpp <= gate then return true end
            end
        end

        return false
    end },
    -- NEW: the Bard is mid-action: a cast is still going (GOWN_NEXT) or she is walking
    casting_or_walking = { fn = function(mob) return mob:getLocalVar('GOWN_NEXT') > os.time() or mob:isFollowingPath() end },
    -- NEW: the Ballad trip is over: 25 s (args.seconds) passed since it began, or no caster lacks the song any more (the trip is the row's `phase`)
    trip_over = { valid = function(a) return first(function() return needStr(a, 'song') end, function() return needNum(a, 'seconds') end) end, fn = function(mob, ctx, a)
        return H.phase(mob) == 1 and (os.time() - mob:getLocalVar('GOWN_PHT') >= (a.seconds or 25) or not H.casterLacks(mob, H.party(mob), a.song))
    end },
    -- NEW: the Ballad trip is on, or should start now: a caster lacks the song and a healer is in the party. A pure test (no side effect):
    -- the row that enters the trip is the `begin_trip` action.
    ballad_trip = {
        valid = function(a) return needStr(a, 'song') end,
        fn = function(mob, ctx, a)
            -- (the Bard's walk: frozen) "a healer" here is still a WHM (H.ROLE.healerMove), whatever the decision-5 healer set says
            return H.phase(mob) == 1 or (H.casterLacks(mob, ctx, a.song) and H.findByJobs(mob, H.ROLE.healerMove) ~= nil)
        end,
    },
    -- NEW: the Bard has at least `min` song slots: 2 + the MAXIMUM_SONGS_BONUS mod, read live (a recipient never holds more songs than slots)
    song_slots = { valid = function(a) return needNum(a, 'min') end, fn = function(mob, ctx, a) return H.songSlots(mob) >= a.min end },
    -- NEW: the party is in a fight: somebody is engaged. With foe = true (round 8b: Mazurka was sung at t1 because nobody was engaged yet) also
    -- when a foe is already fighting one of us: the party's target or a member's target is an engaged foe whose target is one of us (the pull is in)
    in_combat = { valid = function(a) return optBool(a, 'foe') end,
                  fn = function(mob, ctx, a) return H.fighting(ctx) or (a.foe == true and R.foeOnParty(mob, ctx)) end },
    -- NEW: the master moved within `key` seconds (setting, default args.default or 3)
    master_moving = { valid = function(a) return first(function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end, fn = function(mob, ctx, a, row) return H.masterMoving(mob, H.opt(mob, row, a.key or 'moving', a.default or 3)) end },
    -- NEW: nobody but the Bard has movement speed (the Bard's own Mazurka does not count)
    others_lack_speed = { fn = function(mob, ctx) return H.partyLacksSpeedExcept(ctx.list, mob) end },
    -- vocab: last_sung_over. Seconds since the mark (a local var the action wrote) is at least N.
    last_sung_over = { valid = function(a) return first(function() return needStr(a, 'var') end, function() return needNum(a, 'seconds') end) end, fn = function(mob, ctx, a) return os.time() - mob:getLocalVar(a.var) >= a.seconds end },
}

-- (round 8b) the player: casters get Ballad and March, never Minuet. A song cast on herself lands on everyone in reach, so the Minuet line asks first.
-- caster_in_reach { song, key }: a caster who may not hold that song (two slots: Minuet is not theirs) stands within the Bard's song reach
-- (setting `key`, default range = the song reach)
local function casterBlocks(mob, list, song, range)
    for _, e in ipairs(list) do
        if e ~= mob and H.CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() and not H.songAllowed(mob, e, song)
            and mob:checkDistance(e) <= range then
            return true
        end
    end

    return false
end

-- a fighter (not a caster) lacks the song and may hold it
local function fighterLacks(mob, list, song)
    local effect = H.LADDER[song] and H.LADDER[song].effect
    if effect == nil then return false end
    for _, e in ipairs(list) do
        if e ~= mob and not H.CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() and not H.hasEffect(e, effect)
            and H.songAllowed(mob, e, song) then
            return true
        end
    end

    return false
end

-- fighter_beyond { n | key + default }: an engaged fighter (not a caster, not her) stands more than n yalms from her (out of the song reach she keeps)
R.conditions.fighter_beyond = {
    valid = function(a) return first(function() return optNum(a, 'n') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return false end
        local n = a.n or H.opt(mob, row, a.key or 'n', a.default or 8)
        for _, e in ipairs(H.party(mob)) do
            if e ~= mob and not H.CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() and try(function() return e:isEngaged() end) == true
                and mob:checkDistance(e) > n then
                return true
            end
        end

        return false
    end,
}

R.conditions.caster_in_reach = {
    valid = function(a) return first(function() return needStr(a, 'song') end, function() return optStr(a, 'key') end) end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return false end
        return casterBlocks(mob, H.party(mob), a.song, H.opt(mob, row, a.key or 'range', H.songRange()))
    end,
}

-- party_kind { kinds }: the party kind the stock Squads Bard uses to pick her songs (H.partyKind: caster, nohealer or melee) is one of `kinds`
-- (a list, or a string of words). BRD-2: Ballad is for a caster party, March for a melee party, Minuet for all. A player-run Bard suggests only.
R.conditions.party_kind = {
    valid = function(a)
        if type(a.kinds) ~= 'table' or #a.kinds == 0 then return 'kinds', 'kinds must be a list of caster, nohealer or melee' end
        for _, k in ipairs(a.kinds) do
            if k ~= 'caster' and k ~= 'nohealer' and k ~= 'melee' then return 'kinds', 'kinds are caster, nohealer or melee' end
        end
    end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return true end
        local AD = H.ADAPT                                    -- gown_adapt.lua: the settled kind, and the player's own ON wins
        if AD ~= nil and AD.playerOn(mob, row) then return true end
        local kind = (AD ~= nil and AD.kindOf(mob)) or H.partyKind(mob, H.party(mob))
        for _, k in ipairs(a.kinds) do
            if k == kind then return true end
        end

        return false
    end,
}

-- minuet_trip { song }: the Minuet trip is on (phase 2), or should start now: a fighter lacks the song while a caster who may not hold it is in
-- reach (so she sings it from the fighters' side, away from the casters). A pure test; the row that walks sets the phase (stand `phase`).
R.conditions.minuet_trip = {
    valid = function(a) return needStr(a, 'song') end,
    fn = function(mob, ctx, a)
        if ctx.isPlayer then return false end
        if H.phase(mob) == 2 then return true end
        if H.phase(mob) ~= 0 then return false end
        if os.time() < mob:getLocalVar('GOWN_TRIPQ') then return false end     -- a trip that ended (song did not land): a pause before the next one
        local list = H.party(mob)
        return fighterLacks(mob, list, a.song) and casterBlocks(mob, list, a.song, H.songRange())
    end,
}

-- minuet_trip_over { song, seconds }: the Minuet trip is over: `seconds` passed since it began, or no fighter lacks the song any more
R.conditions.minuet_trip_over = {
    valid = function(a) return first(function() return needStr(a, 'song') end, function() return needNum(a, 'seconds') end) end,
    fn = function(mob, ctx, a)
        return H.phase(mob) == 2 and (os.time() - mob:getLocalVar('GOWN_PHT') >= a.seconds or not fighterLacks(mob, H.party(mob), a.song))
    end,
}

-- ("the bard should move to the mages after she casts buffs for the tank and DDs") fighters_need_songs { refresh }: a fighter (the tank and the
-- damage dealers, not a caster, not the Ranger, not her) lacks March or Minuet (a song she may hold), or one of them runs out within `refresh` seconds
-- (default 30; a song's time left cannot be read, so it is the time since she sang it against the re-sing time, H.RESING). A pure test: the Bard stands
-- beside the tank while it is true and in the backline with the mages while it is false.
R.FIGHTER_VISIT, R.FIGHTER_REST = 40, 60      -- seconds: the longest unbroken visit to the fighters, and the pause after it
R.conditions.fighters_need_songs = {
    valid = function(a) return first(function() return optNum(a, 'refresh') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return false end
        -- A visit that does not end: when a song does not land (out of reach, resisted, a member the engine will not give it to) the fighters "need songs"
        -- for ever and she commutes between them and the mages (MP-026: with the mages in reach 1 of 71 s, 4 to 6 walks a minute). After FIGHTER_VISIT seconds of
        -- unbroken need she lets the fighters be for FIGHTER_REST seconds and goes back to the mages; the song queue keeps its own retries and drops.
        local now = os.time()
        if now < mob:getLocalVar('GOWN_NEEDQ') then return false end
        local need = H.fightersNeedSongs(mob, H.party(mob), a.refresh or H.opt(mob, row, a.key or 'refresh', a.default or 30))
        if not need then mob:setLocalVar('GOWN_NEEDS', 0) return false end
        local since = mob:getLocalVar('GOWN_NEEDS')
        if since == 0 then mob:setLocalVar('GOWN_NEEDS', now) return true end
        if now - since > R.FIGHTER_VISIT then
            mob:setLocalVar('GOWN_NEEDS', 0)
            mob:setLocalVar('GOWN_NEEDQ', now + R.FIGHTER_REST)
            return false
        end
        return true
    end,
}

-- ballad_pending: a caster (an MP user) lacks Ballad, or the one she has is about to run out, and she can still sing it (she knows it, nobody has
-- failed the cast ten times). The test the Bard's walk to the fighters waits on, so Ballad goes first (the player: "cast Ballad no matter what"):
-- she stands with the mages until every one of them has it, then walks to the fighters for March and Minuet, and comes back when Ballad is due again.
-- A pure test: it creates queue entries but writes nothing else. Without a Ballad she knows it is false, so a low level Bard still reaches the fighters.
R.conditions.ballad_pending = {
    fn = function(mob, ctx, _, line)
        if line and line.song ~= 'BALLAD' then line = nil end -- standalone walk checks keep their original gate
        if ctx.isPlayer then return false end
        if H.spellFor('BALLAD', mob:getMainLvl()) == nil then return false end
        -- the mage jobs always count; another MP user (PLD, DRK, BLU) only while she is within song reach of him (runSong leaves him out when he is
        -- not: a Paladin at the front must never keep her at the mages for ever)
        local others = {}
        for _, e in ipairs(H.party(mob)) do
            if e ~= mob and (H.CASTER_JOBS[e:getMainJob()] or mob:checkDistance(e) <= H.songRange()) then others[#others + 1] = e end
        end
        return H.due(mob, 'BALLAD', others, { id = line and line.id or 'sing_ballad', keys = line and line.keys, song = 'BALLAD', casters = true })
    end,
}

-- all_in_song_range: every member of the group the song is for is inside her song reach (fighters for March and Minuet, the casters for Ballad and the
-- casters' March, everyone for any other song). The visible condition 'Party: all in song range'; the song actions also hold their own cast until it is true.
R.conditions.all_in_song_range = {
    valid = function(a) return first(function() return optStr(a, 'song') end, function() return optStr(a, 'key') end) end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return false end
        -- no song named (the left list line has no arguments): the song of the row it sits in, March when it sits in no song row
        local song = a.song or (row ~= nil and row.song) or 'MARCH'
        local casters = song == 'BALLAD' or song == 'BALLAD1' or (row ~= nil and row.spec ~= nil and row.spec.target ~= nil and row.spec.target.rule == 'ally_caster') or nil
        local line = { song = song, casters = casters, id = row ~= nil and row.id or nil }
        return H.allInSongRange(mob, line, H.party(mob))
    end,
}

-----------------------------------
-- RANGE-AWARE CONDITIONS (docs/release/proposals/AI_RANGE_ASSUMPTIONS.md; built for RETAIL range, never a branch on the Buff range
-- setting). Both read the party through H.areaCount / H.areaPool (gown_common.lua), a pure test with no side effect.
--   party_in_area { radius, margin, group, n, below, center }   visible as 'Party: N members in roll area' (radius 8, the fighters) and 'Party: N members in
--       reach' (radius 10, the party). With `n` at least n members, else EVERY member of the group, are inside radius minus margin (default 0.5) of the
--       center (self by default; 'most_hurt' or 'best' = around a hurt member); `below` counts only members under that HP percent (and herself).
--       An empty group is "all inside": a Corsair alone still rolls. A member outside the radius is not counted, so a line that waits for the area waits.
--   member_beyond_lacks { effect, radius, margin, group }       a tracked member of the group (default the fighters) stands OUTSIDE radius minus margin of
--       her and lacks the effect: the -ra step-in line asks it (the cast row below it only ever counts members inside the radius).
-----------------------------------
local AREA_GROUPS = { fighters = true, party = true }
local AREA_CENTERS = { self = true, most_hurt = true, best = true }
local function areaCommon(a)
    return first(function() return optNum(a, 'radius') end, function() return optNum(a, 'margin') end,
                 function()
                     if a.group ~= nil and not AREA_GROUPS[a.group] then return 'group', "group must be 'fighters' or 'party'" end
                 end)
end

R.conditions.party_in_area = {
    valid = function(a)
        return first(function() return areaCommon(a) end, function() return optNum(a, 'n') end, function() return optNum(a, 'below') end,
                     function() return optNum(a, 'cast') end, function() return optStr(a, 'n_key') end, function() return optStr(a, 'below_key') end,
                     function()
                         if a.center ~= nil and not AREA_CENTERS[a.center] then return 'center', "center must be 'self', 'most_hurt' or 'best'" end
                     end)
    end,
    fn = function(mob, ctx, a, row)
        -- n_key / below_key: the number is a setting of the row (H.opt: live !gown set, else the row's keys, else the literal)
        local spec = a
        if (a.n_key ~= nil or a.below_key ~= nil) and row ~= nil then
            spec = setmetatable({}, { __index = a })
            if a.below_key ~= nil then spec.below = H.opt(mob, row, a.below_key, a.below or 0) end
            if a.n_key ~= nil then spec.n = H.opt(mob, row, a.n_key, a.n or 1) end
        end

        local inside, total = H.areaCount(mob, spec)
        local need = spec.n
        if need == nil then need = spec.below ~= nil and 1 or total end
        return inside >= need
    end,
}

-- A step-in is a TRIP: it starts when a fighter beyond the reach lacks the effect, lasts while anybody in the group still lacks it, but at most `trip` seconds
-- (default 30), then `rest` seconds (default 60) with the condition FALSE (no MP, a recast, a spread no spot covers). While it is true the step line
-- walks her to the fighters and the line that walks her home (the backline line, `neg`) stays quiet, so she does not walk there and back; a cast that
-- works (everybody has the effect) ends it at once. The state is per mate and effect, kept across a hot reload.
-- `row` ( C1): the id of the step row this test belongs to. While that row is held back (xk_ready.lua, "Coming soon") nothing walks her to the fighters,
-- so the trip must not start either: a trip that nobody walks only held the backline line back for 30 s of every 90.
local function rowHeld(rowId, job)
    local RD = GAMBITS_OWN ~= nil and GAMBITS_OWN.READY or nil
    return RD ~= nil and RD.row_soon ~= nil and RD.row_soon(job, rowId, 'mate') ~= nil
end

R.conditions.member_beyond_lacks = {
    valid = function(a)
        return first(function() return needStr(a, 'effect') end, function() return areaCommon(a) end, function() return optNum(a, 'trip') end,
                     function() return optNum(a, 'rest') end, function() return optStr(a, 'row') end, function() return optStr(a, 'job') end)
    end,
    fn = function(mob, ctx, a)
        if ctx.isPlayer then return false end
        if a.row ~= nil and rowHeld(a.row, a.job or 'WHM') then return false end
        local reach = (a.radius or 10) - (a.margin or H.AREA_MARGIN)
        local beyond, anyLack = false, false
        for _, e in ipairs(H.areaPool(mob, a.group or 'fighters', nil)) do
            if not H.hasEffect(e, a.effect) then
                anyLack = true
                if not H.inArea(mob, reach, e) then beyond = true end
            end
        end

        GOWN_PERSIST = GOWN_PERSIST or {}
        local all = GOWN_PERSIST['rows.TRIP'] or {}
        GOWN_PERSIST['rows.TRIP'] = all
        local key = tostring(mob:getID()) .. ':' .. tostring(a.effect)
        local t, now = all[key], os.time()
        if t ~= nil and t.rest ~= nil then
            if now - t.rest < (a.rest or 60) then return false end
            t = nil
            all[key] = nil
        end

        if t == nil then
            if not beyond then return false end
            all[key] = { on = now }
            return true
        end

        if not anyLack then all[key] = nil return false end
        if now - t.on >= (a.trip or 30) then t.rest = now return false end
        return true
    end,
}

-----------------------------------
-- NEW (vocabulary core, 2026-11-22): who, hate, facing, camp, party TP. Read-only evaluators: every one of them is a test, none changes the game.
-- `who` / `of` name a member: self | tank (ally_tank) | healer (ally_healer) | master (the player: only ever READ) | foe | foe_target | holder
-- (the member holding the foe's attention). The foe of a test is the party's target (ctx.foe).
-----------------------------------
local WHO = { self = true, tank = true, ally_tank = true, healer = true, ally_healer = true, master = true, player = true, foe = true,
              foe_target = true, holder = true }
local function optWho(a, k)
    if a[k] ~= nil and (type(a[k]) ~= 'string' or not WHO[a[k]]) then
        return k, k .. ' must be one of self, tank, healer, master, foe, foe_target, holder'
    end
end

function R.foeOf(mob, ctx)
    if ctx ~= nil and ctx.foe ~= nil then return ctx.foe end
    local m = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
    return m ~= nil and try(function() return m:getTarget() end) or nil
end

-- a foe is already fighting one of us: the party's target, or a member's target, is a live foe whose own target is a member of the party (the
-- pull is in even though nobody is engaged yet). Read-only.
function R.foeOnParty(mob, ctx)
    local list = (ctx ~= nil and ctx.list) or ctx or {}
    local ids = {}
    for _, e in ipairs(list) do
        local id = idOf(e)
        if id ~= nil then ids[id] = true end
    end

    local function fights(f)
        if f == nil or try(function() return f:isMob() end) ~= true or try(function() return f:isAlive() end) == false then return false end
        if try(function() return f:isEngaged() end) ~= true then return false end         -- an idle foe someone only looked at is no fight
        local t = try(function() return f:getTarget() end)
        return t ~= nil and ids[idOf(t)] == true
    end

    if fights(R.foeOf(mob, ctx)) then return true end
    for _, e in ipairs(list) do
        if fights(try(function() return e:getTarget() end)) then return true end
    end

    return false
end

-- the foe_of_tank target: the tank's engaged target, else the party's target, else a foe already on the party (live mobs only). Read-only.
local function liveFoe(f)
    return f ~= nil and try(function() return f:isMob() end) == true and try(function() return f:isAlive() end) ~= false
end

function R.foeOfTank(mob, ctx, foe)
    local me = idOf(H.real(mob))
    local tank = R.who(mob, ctx, 'tank')
    if tank ~= nil and idOf(tank) ~= me and try(function() return tank:isEngaged() end) == true then
        local t = try(function() return tank:getTarget() end)
        if liveFoe(t) then return t end
    end

    local f = foe or R.foeOf(mob, ctx)
    if liveFoe(f) then return f end
    local list = (ctx ~= nil and ctx.list) or ctx or {}
    local ids = {}
    for _, e in ipairs(list) do
        local id = idOf(e)
        if id ~= nil then ids[id] = true end
    end

    for _, e in ipairs(list) do
        local t = try(function() return e:getTarget() end)
        if liveFoe(t) and try(function() return t:isEngaged() end) == true then
            local tt = try(function() return t:getTarget() end)
            if tt ~= nil and ids[idOf(tt)] == true then return t end
        end
    end

    return nil
end

-- the party's tank BY JOB (the mate herself when she is the tank), nil when no tank job is in the party: the old answer of R.who('tank')
function R.tankByJob(mob)
    if H.isTank(mob) then return H.real(mob) end
    return H.tankOf(mob)
end

-- the entity a `who` names (the real entity, never a proxy), or nil
function R.who(mob, ctx, name)
    name = name or 'self'
    if name == 'self' then return H.real(mob) end
    if name == 'tank' or name == 'ally_tank' then
        local t = R.tankByJob(mob)
        if t ~= nil then return t end
        -- (THF-2, decided) no tank job in the party: for a Thief the owner counts as the tank. Only READ as a reference point, never moved or retargeted
        if not R.ownerCountsAsTank(mob) then return nil end
        return ctx ~= nil and ctx.master ~= nil and H.real(ctx.master) or try(function() return mob:getMaster() end)
    end

    if name == 'healer' or name == 'ally_healer' then return H.healerOf(mob) end
    if name == 'master' or name == 'player' then return ctx ~= nil and ctx.master ~= nil and H.real(ctx.master) or nil end
    local foe = R.foeOf(mob, ctx)
    if name == 'foe' then return foe end
    if name == 'foe_target' then return foe ~= nil and try(function() return foe:getTarget() end) or nil end
    if name == 'holder' then
        local HT = HTm()
        local st = HT ~= nil and foe ~= nil and HT.state(foe) or nil
        if st == nil or st.holderId == 0 then return nil end
        local e = st.ents[st.holderId]
        return e ~= nil and e.entity or nil
    end

    return nil
end

function R.parseLevel(v)
    if type(v) == 'string' then
        local u = v:upper()
        if u == 'A' then return 4 end
        v = tonumber(u)
    end

    if type(v) == 'number' and v >= 0 and v <= 4 and v == math.floor(v) then return v end
    return nil
end

-- the hate service for this row's foe, updated this second (idempotent): HT, foe, state  (state nil: no foe, or the service is missing)
local function hate(mob, ctx)
    local HT = HTm()
    if HT == nil then return nil end
    local foe = R.foeOf(mob, ctx)
    if foe == nil then return HT, nil, nil end
    return HT, foe, HT.update(foe, os.time())
end

R.hate = hate

-- does `who` hold the foe right now (the foe's live target)? true / false, nil when the foe has no target to read
function R.liveHolds(foe, who)
    if foe == nil or who == nil then return nil end
    local t = try(function() return foe:getTarget() end)
    if t == nil then return nil end
    return idOf(t) == idOf(who)
end

-- hate_level { who, level | at_least | at_most }: the member's level on the foe: 'A' (holds it), 3 (about to take it), 2, 1, 0 (none). Order 0 < 1 < 2 < 3 < A.
R.conditions.hate_level = {
    valid = function(a)
        local k, why = optWho(a, 'who')
        if k then return k, why end
        local n = 0
        for _, key in ipairs({ 'level', 'at_least', 'at_most' }) do
            if a[key] ~= nil then
                n = n + 1
                if R.parseLevel(a[key]) == nil then return key, key .. " must be 'A' or a number 0 to 3" end
            end
        end

        if n ~= 1 then return 'level', 'give exactly one of level, at_least, at_most' end
    end,
    fn = function(mob, ctx, a)
        local HT, foe, st = hate(mob, ctx)
        if st == nil then return false end
        local who = R.who(mob, ctx, a.who)
        if who == nil then return false end
        local lv = HT.level(foe, who)
        if lv == nil then return false end
        local key = a.level ~= nil and 'level' or a.at_least ~= nil and 'at_least' or 'at_most'
        local want = R.parseLevel(a[key])
        -- (round 8b: Third Eye fired while the foe was on the THF) level A is the foe's holder AT THE MOMENT of the row: the live
        -- foe:getTarget(), not the reading of earlier in this second (the holder flips within a second when the totals are close)
        if want == 4 and key ~= 'at_most' then
            local live = R.liveHolds(foe, who)
            if live ~= nil then return live end
        end

        -- the enmity table could not be read: only "holds it" is known (foe:getTarget()); every other level answer is false, never a guess
        if not st.ok and want ~= 4 then return false end
        if key == 'level' then return lv == want end
        if key == 'at_least' then return lv >= want end
        return lv <= want
    end,
}

-- no tank job in the party (and the owner does not stand in for one): "nobody else is tanking". True while the foe is engaged and either on her or on nobody.
-- Never true while it is on another member (the owner included), so it never asks a mate to take a foe off the player. Read-only.
function R.nobodyTanks(mob, foe)
    if foe == nil or try(function() return foe:isMob() end) ~= true or try(function() return foe:isAlive() end) == false then return false end
    if try(function() return foe:isEngaged() end) ~= true then return false end
    local t = try(function() return foe:getTarget() end)
    return t == nil or idOf(t) == idOf(H.real(mob))
end

-- holds_hate { who, or_nobody }: level A, the member holds the foe's attention.
-- or_nobody = true (only with who = tank): with NO tank in the party (R.who returns nil) the line is true while nobody else tanks (R.nobodyTanks) instead of
-- never; with a tank in the party it is the same test as without the flag. The offensive lines of the jobs that wait for the tank carry it.
R.conditions.holds_hate = {
    valid = function(a)
        if a.or_nobody ~= nil and type(a.or_nobody) ~= 'boolean' then return 'or_nobody', 'or_nobody must be true or false' end
        if a.run_only ~= nil and type(a.run_only) ~= 'boolean' then return 'run_only', 'run_only must be true or false' end
        return optWho(a, 'who')
    end,
    fn = function(mob, ctx, a)
        -- run_only = true (weapon skill rows, as hate_stable's): the wait is only for a tank that is RUN (a mate, or the owner with "Automate my character"
        -- on); with nobody holding the foe for her it is true. `!gown set <slot> hold tank_run 0` brings the wait back (H.wsWaitsForTank).
        if a.run_only == true and (a.who == 'tank' or a.who == 'ally_tank') and H.wsWaitsForTank ~= nil and not H.wsWaitsForTank(mob) then return true end
        local HT, foe, st = hate(mob, ctx)
        if st == nil then return false end
        local who = R.who(mob, ctx, a.who)
        if who == nil then
            if a.or_nobody == true and (a.who == 'tank' or a.who == 'ally_tank') then return R.nobodyTanks(mob, foe) end
            return false
        end
        -- the holder AT THE MOMENT of the row is the foe's live target (the same rule as hate_level 'A'): the enmity reading of earlier in this second
        -- can still name the old holder while the foe already turned, which made Third Eye, Seigan, Sentinel and Hide fire with the foe on someone else
        local live = R.liveHolds(foe, who)
        if live ~= nil then return live end
        return HT.level(foe, who) == HT.A
    end,
}

-- hate_gap_over { since, seconds | key + default }: enmity action spacing. At least that many seconds have passed since this mate's last Flash or
-- Provoke (since = 'any', the default), since its last Flash ('flash') or since its last Provoke ('provoke'). Never used: it is over. The key
-- defaults to 'gap' (8 s), so the number is editable on the row. The human player's twin lives in gr_player.lua.
R.conditions.hate_gap_over = {
    valid = function(a)
        if a.since ~= nil and a.since ~= 'any' and a.since ~= 'flash' and a.since ~= 'provoke' then return 'since', "since must be 'any', 'flash' or 'provoke'" end
        return first(function() return optNum(a, 'seconds') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end)
    end,
    fn = function(mob, ctx, a, row)
        local secs = a.seconds or H.opt(mob, row, a.key or 'gap', a.default or 8)
        local var = ({ flash = 'GOWN_FLASH_T', provoke = 'GOWN_PROV_T' })[a.since or 'any'] or 'GOWN_HATE_T'
        local t = try(function() return H.real(mob):getLocalVar(var) end) or 0
        return t == 0 or os.time() - t >= secs
    end,
}

-- hate_margin { who, n }: the member's buffer is at least n enmity points. The holder: its CE+VE minus the next member's; anyone else: the
-- holder's CE+VE minus its own (how much more it needs to take the foe). Needs the readable table.
R.conditions.hate_margin = {
    valid = function(a) return first(function() return optWho(a, 'who') end, function() return needNum(a, 'n') end) end,
    fn = function(mob, ctx, a)
        local HT, foe, st = hate(mob, ctx)
        if st == nil or not st.ok then return false end
        local who = R.who(mob, ctx, a.who)
        local e = who ~= nil and HT.ent(foe, who) or nil
        return e ~= nil and e.live == true and e.margin >= a.n
    end,
}

-- hate_safe { who, action, amount, cured_level, margin, pct }: after this action the member is still short of the holder by the margin
-- (max of `margin` points and `pct` percent of the holder's CE+VE, default 10 percent). action: 'damage' (amount = expected damage), 'cure'
-- (amount = HP restored, cured_level), a spell or ability name from the enmity tables ('FLASH'), or { ce, ve }. Uses hateAfter (gown_hate.lua):
-- the Enmity mod, the table values, the damage and cure formulas, the first hit bonus and the VE decay. The holder is always safe. An action
-- the predictor does not know, or no reading of the foe, is NOT safe (the line waits).
R.conditions.hate_safe = {
    valid = function(a)
        local k, why = optWho(a, 'who')
        if k then return k, why end
        if type(a.action) ~= 'string' and type(a.action) ~= 'table' then return 'action', "action must be 'damage', 'cure', a spell or ability name, or { ce = n, ve = n }" end
        return first(function() return optNum(a, 'amount') end, function() return optNum(a, 'cured_level') end, function() return optNum(a, 'margin') end,
            function() return optNum(a, 'pct') end)
    end,
    fn = function(mob, ctx, a)
        local HT, foe, st = hate(mob, ctx)
        if st == nil then return false end
        local who = R.who(mob, ctx, a.who)
        if who == nil then return false end
        local ok = HT.safe(foe, who, a.action, a.amount, a.cured_level, { margin = a.margin, pct = a.pct })
        return ok == true
    end,
}

-- foe_on { who }: the foe is targeting that member right now (foe:getTarget())
R.conditions.foe_on = {
    valid = function(a) return optWho(a, 'who') end,
    fn = function(mob, ctx, a)
        local foe = R.foeOf(mob, ctx)
        local who = R.who(mob, ctx, a.who)
        if foe == nil or who == nil then return false end
        local t = try(function() return foe:getTarget() end)
        return t ~= nil and idOf(t) == idOf(who)
    end,
}

-- foe_held: a foe is in the fight and it is NOT on her: it has no target yet (a Dummy, a foe that has not turned) or it is on one of us (the tank, the
-- player, another mate). (the bard stood in front next to the player on a Dummy, the samurai stood far off) the melee home rows used to need
-- "the foe is on the tank AND the tank stands in its front arc": a foe with no target never passes that, so they never walked. The side is decided by the
-- stand (R.frontOf: the one the foe faces, else the tank), not by this test. False while the foe is on her (her own pull).
R.conditions.foe_held = {
    fn = function(mob, ctx)
        local foe = R.foeOf(mob, ctx)
        if foe == nil or try(function() return foe:isMob() end) ~= true or try(function() return foe:isAlive() end) == false then return false end
        local t = try(function() return foe:getTarget() end)
        if t == nil then return true end
        return idOf(t) ~= idOf(H.real(mob)) and try(function() return t:isMob() end) ~= true
    end,
}

-- opening_over: this mate's opening hold is over for the fight (the tank held level A for the wait; set by hate_stable with latch = true)
R.conditions.opening_over = { fn = function(mob) return mob:getLocalVar('GOWN_OPEN') == 1 end }

-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local NOTANK = keep('rows.NOTANK')
-- hate_stable { who = 'tank', level = 'A', seconds | key + default, latch, margin_pct, self_ok, run_only }: `who` has been at level A for `seconds` seconds in a row
-- (and is the foe's live target; with margin_pct its lead over the next member is at least that percent of its CE+VE: the stable margin).
-- With latch = true a true answer ends this mate's opening for the fight (opening_over). When the enmity table cannot be read, or there is no
-- tank in the party, the older rule answers (H.hateState: tank engaged, foe on the tank, nothing coming at me) with the same timer.
R.conditions.hate_stable = {
    valid = function(a)
        if a.level ~= nil and R.parseLevel(a.level) ~= 4 then return 'level', "level must be 'A'" end
        return first(function() return optWho(a, 'who') end, function() return optNum(a, 'seconds') end, function() return optStr(a, 'key') end,
            function() return optNum(a, 'default') end, function() return optBool(a, 'latch') end, function() return optNum(a, 'margin_pct') end,
            function() return optBool(a, 'self_ok') end, function() return optBool(a, 'run_only') end)
    end,
    fn = function(mob, ctx, a, row)
        local secs = a.seconds or H.opt(mob, row, a.key or 'wait', a.default or 3)
        local stable = false
        local HT, foe, st = hate(mob, ctx)
        local whoName = a.who or 'tank'
        local isTankName = whoName == 'tank' or whoName == 'ally_tank'
        -- the hate service names the holder by job: with no tank job in the party this stays nil here (R.who would answer with the owner)
        local who
        if isTankName then who = R.tankByJob(mob) else who = R.who(mob, ctx, whoName) end      -- not `a and b or c`: a nil tank must stay nil, not fall to R.who
        local noTank = false
        if who == nil and isTankName then
            -- (round 8b) no tank role in the party (no PLD, NIN, WAR or DRK mate, and the human plays none): the gate never passes for "anyone",
            -- it uses the party's designated holder, the human player, and says so once in debug
            who, noTank = R.who(mob, ctx, 'master'), true
        end

        if noTank and who ~= nil and not NOTANK[mob:getID()] then
            NOTANK[mob:getID()] = true
            H.dbg(string.format('%s: no tank in the party: the hate gate uses the player as the holder (row %s)',
                tostring(try(function() return mob:getPacketName() end)), tostring(row and row.id)))
        end

        -- `self_ok`: the named tank IS this mate (a Dark Knight or a Warrior who is the party's tank by the tank order). The tank opens the fight, so
        -- she has no one to wait for: without this she waited for her own hate level A before the engage row ran, and the engine gate held the stock engage
        -- on the same test, so nothing ever started the fight (a deadlock). A damage dealer never reaches this branch (who is then somebody else).
        if a.self_ok and who ~= nil and not noTank and idOf(who) == idOf(H.real(mob)) then
            ctx.hateWhy = 'she is the tank: the tank opens'
            if a.latch then mob:setLocalVar('GOWN_OPEN', 1) end
            return true
        end

        if st ~= nil and st.ok and who ~= nil then
            -- the foe's holder must be the tank (the foe's live target AND the top of the enmity list), for `wait` seconds
            --
            -- level A alone is NOT "the tank holds the foe": the hate service names the foe's own target the holder
            -- (HT.rank: isHolder -> A), so A says only "the foe is on this member". While another member carries more CE+VE the
            -- tank is being PASSED: the foe turns back the moment the totals move, and nothing is held. The hold the gate counts
            -- must be the real one: the tank on TOP of the enmity list (HT.holdsFoe: the live target AND the top CE+VE, its
            -- margin over the next member >= 0). The server picks the foe's target by that same number (gown_hate.lua header),
            -- so this is one fact read twice, not a second rule. The party-one conformance oracle already reads the hold this
            -- way (lib_conf.lua: tankA = tgt == tankId and top == tankId), so this is the runtime catching up with the acceptance
            -- rule, not a new rule.
            --
            -- Counting the hold from "the foe is on the tank" alone started the clock while the tank was still being passed: the
            -- gate opened a hold early and the rows that wait for it (assist_engage of the Thief and the Samurai, the weapon
            -- skills, the SATA rows) acted before the tank had held the foe for 3 s. The party-one conformance run read it as
            -- "engage lines=3/4; before the tank held the foe 3 s: t552 stable=2 holder=PLD" (NEG_engage_gate, NEG_ws_gate) and
            -- "Sneak/Trick Attack uses=13; not due: t548 row=ta_open SAMtp=836 stable=0 sec=0 holder=PL age=10" (NEG_sata_due),
            -- the official LAP-P1G run on pin eb2e6804.
            -- the tick time goes with the read: HT.holdsFoe(foe, member, now) checks the reading's age against
            -- HT.STALE (3 s), and the row's own clock is ctx.now (the tick this evaluation runs in). Without it the
            -- service falls back to its own os.time() and the two clocks are read side by side. Every other read of
            -- the hate service takes the same tick time (HT.state / HT.ent / HT.level / HT.holds / HT.stableFor).
            local holds = HT.holdsFoe(foe, who, ctx.now) and R.liveHolds(foe, who) ~= false

            -- the hold clock is this mate's OWN and it belongs to THIS fight (GOWN_SAFE0, the same clock the no-tank branch and the
            -- older rule below use; cleared with the rest of the per-fight state in H.clearFight). The row asks "the tank has held the foe
            -- for `wait` seconds", and that is seconds of this fight. The hate service's own "at level A since" stamp (HT.stableFor) lives
            -- with the foe, so it survives the end of a fight: the same dummy pulled again, the same tank still holding it. A mate whose tank
            -- is the HUMAN (the party run with the human as the Paladin, owner=PLD) was then eligible on the FIRST tick of the next fight.
            -- The engine gate holds the stock trust AI's engage only while such a line says "not yet" (gambits_own.lua gateApply), so on
            -- that first tick the gate let go, the stock trust AI engaged the mate before her own row ran, and R.assistEngage declined by
            -- design (she is already engaged on that foe): the row was eligible and never acted, and the stage-2 starved check failed
            -- (BIGPARTY: SAM assist_engage starved in the PLD-owner runs B97S4949 and B102S6262; the BLM-owner runs on the same pin were clean).
            --
            -- The clock runs on the RAW hold only (the foe's live target AND the top of the enmity list). The clock is shared by every
            -- hate_stable row of this mate, so it must not be driven by one row's extra test: a margin_pct row that failed the margin
            -- used to clear the shared clock every tick, and the margin-free rows (assist_engage, the behind_foe_* stands, the
            -- gateHateOk engage gate) then never passed at all. The margin is applied below, as an instantaneous check on the result
            -- (the old semantics: the row needs the hold AND the margin).
            if holds then
                local since = mob:getLocalVar('GOWN_SAFE0')
                if since == 0 then since = ctx.now mob:setLocalVar('GOWN_SAFE0', since) end
                stable = ctx.now - since >= secs
            else
                mob:setLocalVar('GOWN_SAFE0', 0)
            end

            if stable and a.margin_pct ~= nil and a.margin_pct > 0 then
                local e = HT.ent(foe, who)
                stable = e ~= nil and e.margin >= st.holderTotal * a.margin_pct / 100
            end

            ctx.hateWhy = stable and 'the tank holds the foe' or 'the tank does not hold the foe yet'
        elseif noTank then
            -- no table: the designated holder holds the foe (its live target) for the wait
            local holds = who ~= nil and R.liveHolds(foe, who) == true
            ctx.hateWhy = holds and 'the player holds the foe (no tank in the party)' or 'the foe is not on the player (no tank in the party)'
            if holds then
                local since = mob:getLocalVar('GOWN_SAFE0')
                if since == 0 then since = ctx.now mob:setLocalVar('GOWN_SAFE0', since) end
                stable = ctx.now - since >= secs
            else
                mob:setLocalVar('GOWN_SAFE0', 0)
            end
        else
            local hs = H.hateState(mob, ctx.foe)
            ctx.hate = hs
            ctx.hateWhy = hs.reason
            if hs.safe then
                local since = mob:getLocalVar('GOWN_SAFE0')
                if since == 0 then since = ctx.now mob:setLocalVar('GOWN_SAFE0', since) end
                stable = ctx.now - since >= secs
            else
                mob:setLocalVar('GOWN_SAFE0', 0)
            end
        end

        -- (live 12/14) `run_only` (the melee weapon skill rows): the wait counts only while the party's tank is run, a mate or the human with Automate
        -- ON (H.wsWaitsForTank, switch `hold tank_run`). The clock above still ran, so a tank that becomes run later is timed from the real hold.
        if not stable and a.run_only and H.wsWaitsForTank ~= nil and not H.wsWaitsForTank(mob) then
            stable = true
            ctx.hateWhy = 'nobody runs the tank: the weapon skill does not wait for its hold'
        end

        if stable and a.latch then mob:setLocalVar('GOWN_OPEN', 1) end
        return stable
    end,
}

-- THE ENGINE GATE reads these (tools/engine/trust_ai/README.md). The trust AI engages the master's foe and fires weapon skills by itself, before
-- any row runs. A line that engages or fires a weapon skill "once the tank holds" (hate_stable) is what tells the gate to hold the stock ones
-- until that same test passes. gateKind: 'engage' | 'ws' | false for a built row; gateHateOk: do all of the row's own hate_stable tests pass now?
local GATE_KIND = { engage = 'engage', weapon_skill = 'ws' }
function R.gateKind(row)
    if row.gateKind ~= nil then return row.gateKind end
    local kind, conds = false, {}
    local spec = row.spec
    local at = spec ~= nil and type(spec.action) == 'table' and spec.action.type or nil
    if at ~= nil and GATE_KIND[at] ~= nil then
        for _, list in ipairs({ spec.when or {}, spec.guard or {} }) do
            for _, c in ipairs(list) do
                if type(c) == 'table' and c.cond == 'hate_stable' and not c.neg then conds[#conds + 1] = c.args or {} end
                -- the tank's step opener (PLD open_engage: Flash, Provoke, then engage): the stock engage waits until the opening is done. The
                -- line's own engage runs while the opening is at its step; the gate lets go once the step has moved past it. The 20 s cap of
                -- H.gateSet bounds it, so a step that never runs cannot hold her for good. (BIGPARTY-A2: the stock AI engaged first, acted=0.)
                if type(c) == 'table' and c.cond == 'opening_step' and not c.neg and at == 'engage' and type(c.args) == 'table'
                    and type(c.args.n) == 'number' and not c.args.or_more then
                    conds[#conds + 1] = { gateOpening = true, n = c.args.n + 1, or_more = true }
                end
            end
        end

        if #conds > 0 then kind = GATE_KIND[at] end
    end

    row.gateKind, row.gateConds = kind, conds
    return kind
end

-- true when every hate_stable test of the row passes right now (the same test the row runs; the mate must already be on `ctx`)
-- `readOnly` (a line held back by a ready flag asks for the engine gate): the test runs without its `latch`, so it never opens the fight for the lines that run
function R.gateHateOk(mob, ctx, row, readOnly)
    if R.gateKind(row) == false then return true end
    local prev = ctx.row
    ctx.row = row
    local ok = true
    for _, args in ipairs(row.gateConds) do
        if readOnly and args.latch then
            local copy = {}
            for k, v in pairs(args) do copy[k] = v end
            copy.latch = nil
            args = copy
        end

        local gate = (args.gateOpening and R.conditions.opening_step) or R.conditions.hate_stable   -- a build without opening_step falls back to the hate gate, never a nil index outside the pcall
        local okC, yes = pcall(gate.fn, mob, ctx, args, row)
        if not okC or yes ~= true then ok = false break end
    end

    ctx.row = prev
    return ok
end

-- backing_off { key + default, seconds }: hate pressure is on this mate: she is at level A or 3 (about to take the foe), or was within the last
-- `seconds` seconds (setting `key`, default 6). When the table cannot be read the older rule answers (the foe targets me, I was hit recently, my
-- hate is near or over the tank's, the foe is coming at me).
R.conditions.backing_off = {
    valid = function(a) return first(function() return optStr(a, 'key') end, function() return optNum(a, 'default') end, function() return optNum(a, 'seconds') end) end,
    fn = function(mob, ctx, a, row)
        local secs = a.seconds or H.opt(mob, row, a.key or 'backoff', a.default or 6)
        local HT, foe, st = hate(mob, ctx)
        local me = R.who(mob, ctx, 'self')
        local lv = (st ~= nil and st.ok and me ~= nil) and HT.level(foe, me) or nil
        if lv ~= nil then
            local t = os.time()
            if lv >= 3 then
                mob:setLocalVar('GOWN_HITT', t)
                ctx.hateWhy = 'my hate is level ' .. HT.NAME[lv]
                return true
            end

            local hit = mob:getLocalVar('GOWN_HITT')
            if hit ~= 0 and t - hit < secs then ctx.hateWhy = 'hit recently' return true end
            return false
        end

        local hs = H.hateState(mob, ctx.foe)
        ctx.hate = hs
        ctx.hateWhy = hs.reason
        local mine = hs.reason == 'foe targets me' or hs.reason == 'hit recently' or hs.reason == 'my hate near the tank'
            or hs.reason == 'my hate is over the tank' or hs.reason == 'foe coming at me'
        return (not hs.safe) and mine
    end,
}

-- foe_hp_between { lo, hi }: the foe's HP percent is inside [lo, hi] (the burst band 40 to 50)
R.conditions.foe_hp_between = {
    valid = function(a) return first(function() return needNum(a, 'lo') end, function() return needNum(a, 'hi') end) end,
    fn = function(mob, ctx, a)
        local foe = R.foeOf(mob, ctx)
        local hpp = foe ~= nil and try(function() return foe:getHPP() end) or nil
        return hpp ~= nil and hpp >= a.lo and hpp <= a.hi
    end,
}

-- foe_weak_to { element }: the foe takes the most damage from that family (STONE, THUNDER, ...). Read from the foe's spell damage taken mods;
-- NEEDS REAL ENGINE VERIFICATION of the mod names (gown_hate.lua HT.weakness). Unreadable = false.
R.conditions.foe_weak_to = {
    valid = function(a) return needStr(a, 'element') end,
    fn = function(mob, ctx, a)
        local HT = HTm()
        local foe = R.foeOf(mob, ctx)
        if HT == nil or foe == nil then return false end
        return HT.weakness(foe) == a.element:upper()
    end,
}

-- FACING (gown_stand.lua; the server's own cone math): who is behind / in front of / beside `of`. facing: rotation (default: the rot byte of
-- `of`) | from_foe | toward_target. tolerance = the full cone width in degrees, default 90 (the server's 64 units).
local FACINGS = { rotation = true, from_foe = true, toward_target = true }
local function facingValid(a)
    if a.facing ~= nil and not FACINGS[a.facing] then return 'facing', 'facing must be rotation, from_foe or toward_target' end
    return first(function() return optWho(a, 'who') end, function() return optWho(a, 'of') end, function() return optNum(a, 'tolerance') end)
end

local function facingCond(kind)
    return { valid = facingValid, fn = function(mob, ctx, a)
        local ST = STm()
        if ST == nil then return false end
        local who, of = R.who(mob, ctx, a.who or 'self'), R.who(mob, ctx, a.of or 'foe')
        if who == nil or of == nil then return false end
        return ST.test(kind, who, of, R.foeOf(mob, ctx), a.facing, a.tolerance)
    end }
end

R.conditions.is_behind = facingCond('behind')
R.conditions.is_in_front = facingCond('front')
R.conditions.is_at_side = facingCond('side')

-- target_facing_me { who = 'self', of = 'foe', tolerance }: `of` is turned toward `who` (the foe faces me)
R.conditions.target_facing_me = {
    valid = function(a) return first(function() return optWho(a, 'who') end, function() return optWho(a, 'of') end, function() return optNum(a, 'tolerance') end) end,
    fn = function(mob, ctx, a)
        local ST = STm()
        if ST == nil then return false end
        local of, who = R.who(mob, ctx, a.of or 'foe'), R.who(mob, ctx, a.who or 'self')
        if of == nil or who == nil then return false end
        return ST.facing(of, who, a.tolerance)
    end,
}

-- CAMP and PULL (read only, through gown_host; Squads keeps the camp, Gambits only reads it)
local function masterOf(mob, ctx)
    if ctx ~= nil and ctx.master ~= nil then return H.real(ctx.master) end
    return try(function() return mob:getMaster() end)
end

local function campSpotOf(mob)
    if host.campSpot == nil then return nil end
    return try(host.campSpot, H.real(mob))
end

local function mePos(mob) return try(function() return H.real(mob):getPos() end) end

-- camping: a camp is set (the Squads camp record, else the mate's SQUAD_CAMP vars)
R.conditions.camping = { fn = function(mob) return campSpotOf(mob) ~= nil end }
-- travelling: the master is moving and no camp is set (in camp the Bard keeps Ballad up even while the master walks about)
R.conditions.on_the_move = { valid = function(a) return first(function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end,
    fn = function(mob, ctx, a, row) return campSpotOf(mob) == nil and H.masterMoving(mob, H.opt(mob, row, a.key or 'moving', a.default or 3)) == true end }
-- camp_started: a camp is set and START was pressed (xi.squad.campInfo(master).paused == false). The field is read as the squad module reports it; its change on START is not checked here.
R.conditions.camp_started = { fn = function(mob, ctx)
    local master = masterOf(mob, ctx)
    -- one camp record, Squads': START is campInfo.paused == false (the retired Gambits camp had its own START)
    return host.campStarted ~= nil and host.campStarted(master) == true
end }
-- at_camp { n }: within n yalms of the camp spot (default 20, Squads' own camp radius)
R.conditions.at_camp = { valid = function(a) return optNum(a, 'n') end, fn = function(mob, ctx, a)
    local spot, p = campSpotOf(mob), mePos(mob)
    return spot ~= nil and p ~= nil and H.flat(p, spot) <= (a.n or 20)
end }
-- foe_near_camp { n }: the foe is within n yalms of the camp spot (default 20)
R.conditions.foe_near_camp = { valid = function(a) return optNum(a, 'n') end, fn = function(mob, ctx, a)
    local spot, foe = campSpotOf(mob), R.foeOf(mob, ctx)
    local p = foe ~= nil and try(function() return foe:getPos() end) or nil
    return spot ~= nil and p ~= nil and H.flat(p, spot) <= (a.n or 20)
end }
-- puller_out: somebody is out on a pull (a mate's SQUAD_PULL_PHASE is not 0, or the camp state is 'pulling')
R.conditions.puller_out = { fn = function(mob, ctx)
    local c = host.campInfo ~= nil and host.campInfo(masterOf(mob, ctx)) or nil
    if c ~= nil and c.state == 'pulling' then return true end
    local cm = host.camp(H.real(mob))
    return cm ~= nil and cm.anyone_pulling == true
end }
-- i_am_puller: this mate is the one the camp panel's Puller dropdown names (the dropdown stays in Squads; Gambits reads it)
R.conditions.i_am_puller = { fn = function(mob, ctx)
    if host.pullerKey == nil then return false end
    local key, kind = host.pullerKey(masterOf(mob, ctx))
    if key == nil then return false end
    if kind == 'player' then return ctx ~= nil and ctx.isPlayer == true end
    return kind == 'mate' and key == host.keyOf(H.real(mob))
end }

-- camping_or_pulling (the THF's Utsusemi only while camping or pulling, never at spawn, on load or idle): the party is camping
-- (the Squads camp record for the master, or the Gambits camp) or this mate is out on a pull (the Gambits camp pull GOWN_PULL, the Thief's own
-- pull GOWN_THF_PULL, or Squads' SQUAD_PULL_PHASE). Read only.
R.conditions.camping_or_pulling = { fn = function(mob, ctx)
    local me = H.real(mob)
    if host.campInfo ~= nil and host.campInfo(masterOf(mob, ctx)) ~= nil then return true end
    if try(function() return H.isCamping(me) end) == true then return true end
    if (try(function() return me:getLocalVar('GOWN_PULL') end) or 0) ~= 0 then return true end
    if (try(function() return me:getLocalVar('GOWN_THF_PULL') end) or 0) ~= 0 then return true end
    return host.pullPhase ~= nil and (try(host.pullPhase, me) or 0) ~= 0
end }

-- camping_or_fight: protectra and shellra, and food, go up when the camp or a fight starts, never at spawn. The camp has STARTED (camp_started: START pressed on the camp panel) or the party is in a
-- fight (in_combat with foe = true: somebody is engaged, or a foe is already on one of us). Never at spawn, on load, on recall or idle with no camp
-- started. Read only.
R.conditions.camping_or_fight = { fn = function(mob, ctx)
    if R.conditions.camp_started.fn(mob, ctx) == true then return true end
    return R.conditions.in_combat.fn(mob, ctx, { foe = true }) == true
end }

-- fight_or_camp_start { seconds | key + default }: the fight or the camp started RECENTLY, not "there is a fight".
-- camping_or_fight is true for the WHOLE fight, so a party buff that used it (the WHM's Protectra, Shellra, Haste, Regen) re-cast every time its
-- effect wore off in the middle of a fight, and its step rows walked the healer to the fighters and back for the whole fight. The row label says
-- "at fight or camp start", so the gate belongs here: the fight start (the first tick the party is fighting, stamped per mate in GOWN_FIGHT0 by the
-- engine tick) or the camp start (the first tick the camp has STARTED, stamped in GOWN_CAMP0) is within `seconds` (default 30) ago. Both stamps are
-- cleared when the fight ends (H.clearFight) and the camp stamp when the camp is not started, so the next fight and the next camp open their own window.
-- Read only (the stamps are written by the engine tick, not here).
R.conditions.fight_or_camp_start = {
    valid = function(a)
        return first(function() return optNum(a, 'seconds') end, function() return optStr(a, 'key') end,
            function() return optNum(a, 'default') end, function() return optNum(a, 'again') end)
    end,
    fn = function(mob, ctx, a, row)
        local secs = a.seconds or H.opt(mob, row, a.key or 'window', a.default or 30)
        local now = os.time()
        -- (audit item, WHM-3 decided (a): at camp start AND after it wears off) `again` = N: the window opens again every N seconds after the start, so a buff that
        -- wore off in a long fight is cast again (at most one burst of `seconds` per N, never the 14 mid-fight casts of conf_p1 NEG_protectra)
        local again = tonumber(a.again)
        local function inWindow(t0)
            if t0 <= 0 then return false end
            local d = now - t0
            if d <= secs then return true end
            return again ~= nil and again > secs and d > 0 and (d % again) <= secs
        end

        if inWindow(try(function() return mob:getLocalVar('GOWN_FIGHT0') end) or 0) then return true end
        return inWindow(try(function() return mob:getLocalVar('GOWN_CAMP0') end) or 0)
    end,
}

-- in_party (party-wide buffs such as Protectra, Shellra and songs only for a real party): this mate is in the player's party
-- (her master is the player and she is on the player's party list) and at least one other member of that party (the player counts) is alive
-- in her zone. For the player's own rows (suggestions) the player is the party. Read only.
R.conditions.in_party = { fn = function(mob, ctx)
    if ctx ~= nil and ctx.isPlayer then return true end
    local me = H.real(mob)
    local master = masterOf(mob, ctx)
    if master == nil or not H.isPC(master) then return false end
    local mine = try(function() return me:getMaster() end)
    if mine == nil or idOf(mine) ~= idOf(master) then return false end
    local list = try(function() return master:getPartyWithTrusts() end)
    if type(list) ~= 'table' then return false end
    local zone, myId, onList, others = try(function() return me:getZoneID() end), idOf(me), false, 0
    for _, e in pairs(list) do
        local id = idOf(e)
        if id == myId then
            onList = true
        elseif id ~= nil and try(function() return e:isAlive() end) == true and try(function() return e:getZoneID() end) == zone then
            others = others + 1
        end
    end

    return onList and others >= 1
end }

-- PARTY TP and the skillchain window, for burst timing
local MELEE_EXCLUDED = { [3] = true, [4] = true, [5] = true, [10] = true, [15] = true, [20] = true, [21] = true }    -- WHM BLM RDM BRD SMN SCH GEO
-- party_tp { at_least, who = 'melee' | 'party', sum }: some member (or, with sum = true, the members together) has at least that much TP, so a
-- weapon skill is about to land. 'melee' (default) = members that are not casters (a Bard counts as a caster here), 'party' = everybody alive.
-- who = 'dd' with count = N: at least N damage dealers other than herself have that much TP (the tank stays out of their skillchain).
local DD_JOBS = H.ROLE.dd      -- gown_common.lua H.ROLE
R.conditions.party_tp = {
    valid = function(a)
        if a.who ~= nil and a.who ~= 'melee' and a.who ~= 'party' and a.who ~= 'dd' then return 'who', "who must be 'melee', 'party' or 'dd'" end
        return first(function() return needNum(a, 'at_least') end, function() return optBool(a, 'sum') end, function() return optNum(a, 'count') end)
    end,
    fn = function(mob, ctx, a)
        if a.who == 'dd' then
            local me, n = idOf(mob), 0
            for _, e in ipairs(ctx.list or {}) do
                local id = idOf(e)
                if id ~= me and DD_JOBS[try(function() return e:getMainJob() end) or 0]
                    and (try(function() return e:getTP() end) or 0) >= a.at_least then
                    n = n + 1
                end
            end

            return n >= (a.count or 1)
        end

        local total, best = 0, 0
        for _, e in ipairs(ctx.list or {}) do
            if a.who == 'party' or not MELEE_EXCLUDED[try(function() return e:getMainJob() end) or 0] then
                local tp = try(function() return e:getTP() end) or 0
                total = total + tp
                if tp > best then best = tp end
            end
        end

        if a.sum then return total >= a.at_least end
        return best >= a.at_least
    end,
}

-- chain_window { max_age = 8, min_age = 0 }: a weapon skill opened a chain on this foe max_age seconds ago or less (the master's GOWN_SC_T / GOWN_SC_FOE
-- marks, written by the weapon skill lines). The skillchain window of the real game is a few seconds, so a burst timed to it uses a small max_age.
R.conditions.chain_window = {
    valid = function(a) return first(function() return optNum(a, 'max_age') end, function() return optNum(a, 'min_age') end) end,
    fn = function(mob, ctx, a)
        -- the server's own SKILLCHAIN effect on the foe is the first source: a chain opened by the player, a Ninja, a Ranger or a Beastmaster
        -- writes no mark (only the G1 and G3 weapon skill lines do, and only when the skill is selected), so the marks alone never saw it. The marks
        -- stay the fallback (an engine whose effect cannot be read, SC.read = nil) and a second source (a chain the lines just selected).
        local foe = R.foeOf(mob, ctx)
        local SCm = foe ~= nil and try(function() return require('modules/custom/lua/gambitsrevamped/gown_sc') end) or nil
        local st = SCm ~= nil and try(SCm.read, foe) or nil
        if st ~= nil and st.present and st.elapsed >= (a.min_age or 0) and st.elapsed <= (a.max_age or 8) then return true end
        local m = masterOf(mob, ctx)
        if m == nil then return false end
        local t = try(function() return m:getLocalVar('GOWN_SC_T') end) or 0
        if t == 0 then return false end
        local f = try(function() return m:getLocalVar('GOWN_SC_FOE') end) or 0
        if foe ~= nil and f ~= 0 and f ~= idOf(foe) then return false end
        local age = os.time() - t
        return age >= (a.min_age or 0) and age <= (a.max_age or 8)
    end,
}

-----------------------------------
-- DEFINED-VALUE CONDITIONS (every value is its own selectable line, never a free N). The values and the status
-- groups below are DATA: the ids are generated from these tables, so a value that is not in a table has no id and no row can name it.
--   skillchain_open                 a skillchain window from the party is open (chain_window with its 8 s window)
--   party_hurt_<count>_<pct>        <count> or more living members (you and the party, in your zone) are under <pct>% HP
--   self_tp_under_<n>               this member's TP is under <n>
--   status_erasable / status_curable  the row's target (any of a list) has one of the effects of that group
--   foe_readying_move               the party target is readying a TP move (what Stun interrupts)
--   foe_casting / foe_action        the party target is casting a spell / casting or readying a TP move
-- tools/condense/data_help.py and gr_menu.lua carry the same lists for the wording and the menus; tests/engine/test_new_conditions.py keeps
-- the three equal.
-----------------------------------
R.DEFINED = {
    party_hurt = { counts = { 2, 3, 4 }, pcts = { 75, 50 } },
    self_tp_under = { 1000, 2000, 3000 },
}

-- effect names are xi.effect keys. ERASABLE = what Erase takes off (the stat downs, the elemental damage over time and the songs that slow:
-- the same list the WHM rows use). CURABLE = what the -na spells take off (Poisona Poison, Paralyna Paralysis, Blindna Blindness, Silena
-- Silence, Stona Petrification, Viruna Disease and Plague, Cursna Curse and Doom).
R.STATUS_GROUPS = {
    ERASABLE = { 'SLOW', 'WEIGHT', 'ELEGY', 'REQUIEM', 'ADDLE', 'BIND', 'ATTACK_DOWN', 'DEFENSE_DOWN', 'EVASION_DOWN', 'ACCURACY_DOWN',
                 'MAGIC_DEF_DOWN', 'MAGIC_ACC_DOWN', 'MAX_HP_DOWN', 'DIA', 'BIO', 'BURN', 'FROST', 'CHOKE', 'RASP', 'SHOCK', 'DROWN' },
    CURABLE = { 'POISON', 'PARALYSIS', 'BLINDNESS', 'SILENCE', 'PETRIFICATION', 'DISEASE', 'PLAGUE', 'CURSE_I', 'DOOM' },
}

-- ids of the defined lines, in menu order: R.DEFINED_IDS = { { id, kind } ... }
R.DEFINED_IDS = {}
local function defined(id, def, kind)
    R.conditions[id] = def
    R.DEFINED_IDS[#R.DEFINED_IDS + 1] = { id = id, kind = kind }
end

-- skillchain_open: the same evaluator as chain_window (a weapon skill of the party opened a chain on the party target 8 s ago or less)
defined('skillchain_open', { fn = function(mob, ctx) return R.conditions.chain_window.fn(mob, ctx, { max_age = 8 }) end }, 'skillchain')

local function livingMembers(mob, ctx)
    local out, zone = {}, try(function() return mob:getZoneID() end)
    for _, e in ipairs((ctx ~= nil and ctx.list) or H.party(mob)) do
        if try(function() return e:isAlive() end) == true and try(function() return e:getZoneID() end) == zone then out[#out + 1] = e end
    end

    return out
end

for _, count in ipairs(R.DEFINED.party_hurt.counts) do
    for _, pct in ipairs(R.DEFINED.party_hurt.pcts) do
        defined(string.format('party_hurt_%d_%d', count, pct), { fn = function(mob, ctx)
            local n = 0
            for _, e in ipairs(livingMembers(mob, ctx)) do
                if H.hpp(e) < pct then n = n + 1 end
            end

            return n >= count
        end }, 'party_hurt')
    end
end

for _, tp in ipairs(R.DEFINED.self_tp_under) do
    defined('self_tp_under_' .. tp, { fn = function(mob)
        local t = try(function() return H.real(mob):getTP() end)
        return t ~= nil and t < tp
    end }, 'tp')
end

-- the effects of a row's target(s): the row's target rule names one entity or a list; any of them having an effect of the group is a yes
local function rowSubjects(mob, ctx, row)
    local tg = row ~= nil and row.spec ~= nil and row.spec.target or { rule = 'self' }
    local def = R.targets[tg.rule]
    if def == nil then return {} end
    local t = def.who(mob, ctx, ctx ~= nil and ctx.foe or nil, tg.args)
    if t == nil then return {} end
    if type(t) == 'table' and t.getID == nil then return t end
    return { t }
end

function R.hasGroupEffect(e, group)
    for _, name in ipairs(R.STATUS_GROUPS[group] or {}) do
        if try(function() return H.hasEffect(e, name) end) == true then return true end
    end

    return false
end

for _, group in ipairs({ 'ERASABLE', 'CURABLE' }) do
    defined('status_' .. group:lower(), { fn = function(mob, ctx, a, row)
        for _, e in ipairs(rowSubjects(mob, ctx, row)) do
            if try(function() return e:isAlive() end) == true and R.hasGroupEffect(e, group) then return true end
        end

        return false
    end }, 'status')
end

-- What the foe is doing now: 'casting' (a spell), 'readying' (a mob TP move) or nil. getCurrentAction answers the server's xi.action.category
-- numbers (scripts/enum/action.lua; the stock mixins compare it with MAGIC_CASTING and MOBABILITY_USING). Unreadable = nil, never a guess.
function R.foeDoing(foe)
    local cat = type(xi) == 'table' and type(xi.action) == 'table' and xi.action.category or nil
    if foe == nil or type(cat) ~= 'table' then return nil end
    local act = try(function() return foe:getCurrentAction() end)
    if act == nil then return nil end
    if act == cat.MAGIC_CASTING then return 'casting' end
    if act == cat.MOBABILITY_START or act == cat.MOBABILITY_USING then return 'readying' end
    return nil
end

-- foe_readying_move: the party target is readying a TP move (a weapon skill of a monster, not a spell).
-- foe_casting: the party target is casting a spell. foe_action: either of the two (what a stun can interrupt).
defined('foe_readying_move', { fn = function(mob, ctx) return R.foeDoing(R.foeOf(mob, ctx)) == 'readying' end }, 'foe')
defined('foe_casting', { fn = function(mob, ctx) return R.foeDoing(R.foeOf(mob, ctx)) == 'casting' end }, 'foe')
defined('foe_action', { fn = function(mob, ctx) return R.foeDoing(R.foeOf(mob, ctx)) ~= nil end }, 'foe')

-----------------------------------
-- ROUND 2 DEFINED CONDITIONS (the 61 'Need <job>' rows; same rule: every value its own line, no free N)
--   foe_near_camp_<n>   the party target is within n yalms of the camp spot, n in R.DEFINED.foe_near_camp (the rows used 12, 15 and 20)
--   in_town             this member is in a city zone (H.inTown; the zone type mask)
--   foe_hate_rising     a member other than the tank moved up one step on the foe's hate list in the last R.DEFINED.hate_rising_secs seconds
--   foe_unclaimed       the party target is a mob nobody has claimed (not engaged and no target of its own: the same test the camp puller uses)
--   pull_target_found   a clean mob is there to pull around the camp spot (H.pullTarget, scanned at most every 3 s per mate)
--   party_ko_<n>        n or more MATES are KO'd in the zone, n in R.DEFINED.party_ko. KO NOTE: when the PLAYER is KO'd the server despawns
--                       every squad mate (CCharEntity::Die calls ClearTrusts), so no row may rely on the player being KO'd while mates are out.
--                       The player is never counted here; the player KO case is "squad despawns".
--   foe_count_<n>       n or more foes are fighting the party (the party target and what each member targets), n in R.DEFINED.foe_count
-- tools/condense/data_help.py, gr_menu.lua V.DEFINED and gr_player.lua P.DEFINED carry the same lists; tests/engine/test_new_conditions.py keeps them equal.
-----------------------------------
R.DEFINED.foe_near_camp = { 12, 15, 20 }
R.DEFINED.party_ko = { 1, 2 }
R.DEFINED.foe_count = { 2, 3 }
R.DEFINED.hate_rising_secs = 3

for _, n in ipairs(R.DEFINED.foe_near_camp) do
    defined('foe_near_camp_' .. n, { fn = function(mob, ctx) return R.conditions.foe_near_camp.fn(mob, ctx, { n = n }) == true end }, 'camp')
end

defined('in_town', { fn = function(mob) return H.inTown(mob) == true end }, 'town')

defined('foe_hate_rising', { fn = function(mob, ctx)
    local _, foe, st = hate(mob, ctx)
    if st == nil or not st.ok or foe == nil then return false end
    local tank = R.who(mob, ctx, 'tank')
    local skip = tank ~= nil and idOf(tank) or st.holderId
    local now = os.time()
    for i = 1, st.n do
        local e = st.list[i]
        if e.live and e.id ~= skip and e.roseAt ~= nil and now - e.roseAt <= R.DEFINED.hate_rising_secs then return true end
    end

    return false
end }, 'hate')

defined('foe_unclaimed', { fn = function(mob, ctx)
    local foe = R.foeOf(mob, ctx)
    if foe == nil or try(function() return foe:isMob() end) ~= true or try(function() return foe:isAlive() end) == false then return false end
    if try(function() return foe:isEngaged() end) == true then return false end
    return try(function() return foe:getTarget() end) == nil
end }, 'foe')

local PULLSCAN = keep('rows.PULLSCAN')
defined('pull_target_found', { fn = function(mob, ctx, _, row)
    if H.isPC(mob) then return false end
    local id, t = idOf(mob), os.time()
    local hit = id ~= nil and PULLSCAN[id] or nil
    if hit ~= nil and t - hit.t < 3 then return hit.found end
    local c = H.camp(mob)
    local found = false
    if c.on then
        local o = {}
        for k, v in pairs(H.CAMP_DEF) do o[k] = H.opt(mob, row, k, v) end
        found = try(function() return H.pullTarget(mob, c, o) end) ~= nil
    end

    if id ~= nil then PULLSCAN[id] = { t = t, found = found } end
    return found
end }, 'pull')

for _, n in ipairs(R.DEFINED.party_ko) do
    defined('party_ko_' .. n, { fn = function(mob, ctx)
        local c, zone = 0, try(function() return mob:getZoneID() end)
        -- (audit, confirmed engine bug) ctx.list holds the LIVING members only (alive() in gambits_own.lua), so a KO'd mate was never in it and the count was always 0: read the raw party
        for _, e in ipairs(H.party(mob)) do
            if not H.isPC(e) and try(function() return e:isDead() end) == true and try(function() return e:getZoneID() end) == zone then c = c + 1 end
        end

        return c >= n
    end }, 'ko')
end

for _, n in ipairs(R.DEFINED.foe_count) do
    defined('foe_count_' .. n, { fn = function(mob, ctx)
        local seen, c = {}, 0
        local function add(m)
            local id = idOf(m)
            if id ~= nil and not seen[id] and try(function() return m:isMob() end) == true and try(function() return m:isAlive() end) ~= false then
                seen[id] = true
                c = c + 1
            end
        end

        add(R.foeOf(mob, ctx))
        for _, e in ipairs((ctx ~= nil and ctx.list) or {}) do add(try(function() return e:getTarget() end)) end
        return c >= n
    end }, 'foes')
end

-----------------------------------
-- FOE FAMILY CONDITIONS ("Holy Circle should only fire when fighting undead"): `Foe: is <family>`, one line per ecosystem.
--   foe_is_<family>   the party target is of that ecosystem (xi.ecosystem, read with foe:getEcosystem()). A foe whose ecosystem cannot be read
--                     (no such call, no xi.ecosystem table, a value the table does not know) is NOT of any family: the line never fires on a guess.
-- The abilities that only help against one family (Holy Circle undead, Arcane Circle arcana, Warding Circle demons, Ancient Circle dragons) carry
-- this condition as their one visible condition, so they fire only in a fight against that family. The names are the xi.ecosystem keys (server
-- scripts/enum/ecosystem.codegen.lua, UNCLASSIFIED left out); tools/condense/data_help.py, gr_menu.lua V.DEFINED and gr_player.lua P.DEFINED carry
-- the same list and tests/engine/test_new_conditions.py keeps them equal.
-----------------------------------
R.DEFINED.foe_family = { 'AMORPH', 'AQUAN', 'ARCANA', 'ARCHAIC_MACHINE', 'BEAST', 'BEASTMEN', 'BIRD', 'DEMON', 'DRAGON', 'ELEMENTAL', 'EMPTY', 'HUMANOID',
                         'LIZARD', 'LUMINIAN', 'LUMINION', 'PLANTOID', 'SUPREME_BEINGS', 'UNDEAD', 'VERMIN', 'VORAGEAN', 'STRUCTURES', 'WEAPONS' }

for _, family in ipairs(R.DEFINED.foe_family) do
    defined('foe_is_' .. family:lower(), { fn = function(mob, ctx)
        local foe = R.foeOf(mob, ctx)
        if foe == nil or try(function() return foe:isAlive() end) == false then return false end
        local eco = type(xi) == 'table' and type(xi.ecosystem) == 'table' and xi.ecosystem[family] or nil
        if eco == nil then return false end
        local seen = try(function() return foe:getEcosystem() end)
        return seen ~= nil and seen == eco
    end }, 'family')
end

-----------------------------------
-- BATTLEFIELD CONDITIONS (the Battlefield Gambits foundation; core/server/gown_battle.lua, gown_battle_data.lua, docs/BATTLEFIELD_GAMBITS.md).
-- Same rule as the defined lines above: every value is its own selectable line, the ids are generated from the data tables, a value that is not in
-- a table has no id. They are NOT in R.DEFINED_IDS (that list is the older defined lines); R.BATTLE_IDS lists these, in menu order.
--   battle_in_any, battle_in_<encounter>   Battle: in a battlefield / in that battlefield (the server's own battlefield object)
--   battle_boss_hp_<n>                     Battle: boss HP < n percent (the encounter's named boss)
--   battle_phase_2, battle_phase_3         Battle: phase (the encounter's own boss HP steps)
--   battle_adds_up, battle_adds_<n>        Battle: adds up (one or more), n or more adds
--   battle_time_left_<s>                   Battle: time left < s seconds
--   foe_changed_form                       Foe: changed form (the boss entity, name or animation changed a moment ago)
--   foe_is_<boss>                          Foe: is <named boss> (the party's foe has that name; works in or out of a battlefield)
--   foe_readying_<move>                    Foe: readying <named mob move> (the party's foe started that mob skill a moment ago)
-- All false for the human player and for anything the server does not answer (never a guess).
-----------------------------------
R.BATTLE_IDS = {}
do
    local okBD, BD = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_battle_data')
    local BM
    local function bm()
        if BM == nil then
            local ok, v = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_battle')
            if ok and type(v) == 'table' then
                if v.init ~= nil then v.init({ R = R, H = H }) end
                BM = v
            else
                BM = false
            end
        end

        return BM or nil
    end

    local function battle(id, kind, test)
        R.conditions[id] = { fn = function(mob, ctx)
            local m = bm()
            if m == nil then return false end
            return test(m, mob, ctx) == true
        end }
        R.BATTLE_IDS[#R.BATTLE_IDS + 1] = { id = id, kind = kind }
    end

    if okBD and type(BD) == 'table' then
        R.BATTLE = BD
        battle('battle_in_any', 'in', function(m, mob, ctx) return m.cond.in_any(mob, ctx) end)
        for _, e in ipairs(BD.ENCOUNTERS) do
            battle('battle_in_' .. e.key, 'in', function(m, mob, ctx) return m.cond.in_encounter(mob, ctx, e.key) end)
        end

        for _, n in ipairs(BD.BOSS_HP) do
            battle('battle_boss_hp_' .. n, 'boss_hp', function(m, mob, ctx) return m.cond.boss_hp_below(mob, ctx, n) end)
        end

        for _, n in ipairs({ 2, 3 }) do
            battle('battle_phase_' .. n, 'phase', function(m, mob, ctx) return m.cond.phase(mob, ctx, n) end)
        end

        battle('battle_adds_up', 'adds', function(m, mob, ctx) return m.cond.adds(mob, ctx, 1) end)
        for _, n in ipairs(BD.ADDS) do
            battle('battle_adds_' .. n, 'adds', function(m, mob, ctx) return m.cond.adds(mob, ctx, n) end)
        end

        for _, s in ipairs(BD.TIME_LEFT) do
            battle('battle_time_left_' .. s, 'time', function(m, mob, ctx) return m.cond.time_left(mob, ctx, s) end)
        end

        battle('foe_changed_form', 'form', function(m, mob, ctx) return m.cond.form_changed(mob, ctx) end)
        for _, b in ipairs(BD.BOSSES) do
            battle('foe_is_' .. b.key, 'foe_is', function(m, mob, ctx) return m.cond.foe_is(mob, ctx, b.key) end)
        end

        for _, mv in ipairs(BD.MOVES) do
            battle('foe_readying_' .. mv.key, 'move', function(m, mob, ctx) return m.cond.foe_readying(mob, ctx, mv.skill) end)
        end
    end
end

-----------------------------------
-- actions: build(row, spec, target) sets the engine fields of the row
-----------------------------------
-- stand { target, angle, yalms, tolerance, facing }: the one positioning primitive. angle is measured from the target's FACING, in degrees (0 front,
-- 90 its right side, 180 behind, 270 its left side) or a name (front, behind, flank_right, flank_left, rear_right, rear_left, any_side = the nearer
-- flank), yalms the distance (default 3), tolerance the half width in degrees she may be off before she walks (default 15), facing the reference:
-- rotation (default, the rot byte of the target), from_foe (the target faces the foe) or toward_target (the target faces what it is fighting). The
-- exact math is gown_stand.lua (rotation uint8, 256 units a turn, goal T + X * (cos t, -sin t)). Two cases run the proven U1 geometry unchanged:
--   ally_tank, angle 180            -> GOAL.near_tank (a point `yalms` behind the tank, seen from the foe)
--   ally_caster, angle 'band'       -> GOAL.near_healer (the Ballad band: inside song reach of the casters, never on top of them)
-- angle 'backline' (target ally_tank, args depth, spacing, tolerance in yalms) is the shared backline line: R.backlineGoal below.
-- Execution: where the request equals what the controller var SQUAD_FLANK expresses (behind the foe at 1.2, behind the tank at 0.7) and the host
-- says the var works for an owned mate (host.caps.flank, UNVERIFIED so false today), the host sets the var; everything else is a Lua pathTo
-- through the shared walker (stuck guard, hold, sticky goal). Never the human player: a player row never walks.
local STAND_FACING = { rotation = true, from_foe = true, toward_target = true }

function R.targetOf(rule, mob, foe)
    local def = R.targets[rule]
    if def == nil then return nil end
    local t = def.who(mob, nil, foe)
    if type(t) == 'table' and t.getPos == nil then return nil end       -- a list (the casters): no single facing to measure from
    return t
end

-- the foe's FRONT for a stand measured from `toward_target`: the one it faces. Its own target when that is one of us (a member or the
-- player: never a mob, never her), else the TANK (the one who holds it: a foe with no target, a Dummy, has no front of its own, and its rotation may point
-- anywhere, even at the party), else nothing (the caller falls back to its rotation). Returns a pose { x, z } or nil. Never raises.
function R.frontOf(mob, foe)
    local ST = STm()
    if ST == nil or foe == nil then return nil end
    local me = idOf(H.real(mob))
    local t = try(function() return foe:getTarget() end)
    if t ~= nil and try(function() return t:isMob() end) ~= true and idOf(t) ~= me then
        local p = ST.pose(t)
        if p ~= nil then return p end
    end

    local tank = try(function() return H.tankOf(mob) end)
    if tank == nil and R.ownerCountsAsTank(mob) then tank = try(function() return mob:getMaster() end) end      -- (THF-2) no tank job: the owner
    if tank ~= nil and idOf(tank) ~= me then return ST.pose(tank) end
    return nil
end

-- the TANK as the party's axis (the line foe -> tank): the tank job, else the owner as tank (no tank job), else what the foe faces (R.frontOf). A pose or nil.
function R.tankPose(mob, foe)
    local ST = STm()
    if ST == nil then return nil end
    local me = idOf(H.real(mob))
    local tank = try(function() return H.tankOf(mob) end)
    -- (round 4, the owner's Helm Beetle test: the SAM, the Bard and both healers all ended on the tank's side) no tank job in the party: the OWNER is the party's axis for every job,
    -- not what the foe happens to be on. The old fallback (R.frontOf, the foe's target) swung to whoever held hate: after a Trick Attack the foe is on the SAM or the Thief,
    -- the axis flipped to the back of the mob and every spot (the SAM's rear spot, the healers behind the damage dealers, the Bard) mirrored to the tank's side.
    if tank == nil then tank = try(function() return mob:getMaster() end) end
    if tank ~= nil and idOf(tank) ~= me and (foe == nil or idOf(tank) ~= idOf(foe)) then
        local p = ST.pose(tank)
        if p ~= nil then return p end
    end

    return R.frontOf(mob, foe)
end

-- ("every melee within real auto-attack reach, measured to the foe's hitbox (model size + reach)") the foe's model radius in yalms: the
-- server's own number (getModelSize, what the melee range test adds to the weapon reach), 0 when the host cannot say. Capped so a bad number never
-- sends her far away.
R.HIT_MAX = 8
-- (a Goblin, model 2, had his Samurai at 3.5 and the Thief behind him at 5) a spot only goes out for the part of the model bigger than a body this
-- size; the reach still counts the whole model
R.HIT_BODY = 2
-- The size class (getModelSize, 0 to 3) is rough: a Behemoth can be class 0 with a body radius of 3.8. The real radius (getHitboxSize) decides when it says more.
R.BODY_RADIUS = 1.5       -- a body this wide or less moves no spot
local function size(foe, name)
    local v = try(function() return foe[name](foe) end)
    if type(v) ~= 'number' or v ~= v or v < 0 then return 0 end
    return math.min(v, R.HIT_MAX)
end
-- the monster files hold tenths of a yalm (13 = 1.3); the largest body is 6.3 yalms, so a number of 9 or more can only be tenths
function R.bodyRadius(foe)
    if foe == nil then return 0 end
    local v = try(function() return foe:getHitboxSize() end)
    if type(v) ~= 'number' or v ~= v or v < 0 then return 0 end
    if v >= 9 then v = v / 10 end
    return math.min(v, R.HIT_MAX)
end
function R.bodyOut(foe)
    if foe == nil then return 0 end
    return math.max(0, size(foe, 'getModelSize') - R.HIT_BODY, R.bodyRadius(foe) - R.BODY_RADIUS)
end
function R.hitbox(foe)
    if foe == nil then return 0 end
    -- the reach: the bigger of the two
    return math.max(size(foe, 'getModelSize'), R.bodyRadius(foe))
end

-- (the stand rows used the PLAYER's target as the foe) the party's foe for the stand rows: the player's target while it is a live
-- mob; else (nothing targeted, an ally or a dead mob targeted: a cure, a buff, a corpse) the foe the tank is fighting, else a foe already on the party.
-- A live mob the player only looked at (not engaged, on nobody) gives way to a foe that is already fighting one of us.
function R.partyFoe(mob, ctx, f)
    if liveFoe(f) then
        local engaged = try(function() return f:isEngaged() end) == true or try(function() return f:getTarget() end) ~= nil
        if engaged then return f end
        local other = R.foeOfTank(mob, ctx, nil)
        if other ~= nil and idOf(other) ~= idOf(f) and try(function() return other:isEngaged() end) == true then return other end
        return f
    end

    return R.foeOfTank(mob, ctx, nil)
end

H.partyFoe = R.partyFoe           -- read by gambits_own.lua (its tick: the foe of every row)

local function clearFlank(mob)
    if mob:getLocalVar('GOWN_FLANK') ~= 0 then
        if host.flank ~= nil then host.flank(mob, 0) end
        mob:setLocalVar('GOWN_FLANK', 0)
    end
end

R.clearFlank = clearFlank

local STICKY = keep('rows.STICKY')                 -- [mateId][row args] = { foe, tp, fp, g, deg }: the stand spot she picked
R.STICKY = STICKY
R.STAND_REPICK, R.STAND_ARRIVE, R.STAND_TURN = 3, 1.5, 45
function R.forgetStand(id) STICKY[id] = nil if R.TAOPEN ~= nil then R.TAOPEN[id] = nil end end

-----------------------------------
-- The STABLE melee stand ("the bard is moving side to side when she should be moving forward and back", "Movement is still sluggish for
-- THF a tad", "the bard and the samurai STACK on the same spot"). Used by every stand that has `reach` (a melee mate: the THF's rear left, the SAM's rear
-- right) or `stable = true`. What the server's own trust AI does (trust_controller.cpp, DoCombatTick): every tick it looks at where the mate is against
-- ONE point behind the target (nearPosition on the target's rotation, never an angle measured again), walks when she is more than 0.6 yalm off it with
-- a run path and takes the step with the same call each tick, and a melee mate only ever closes the distance. The same here:
--   * the spot is a BEARING (a world direction from the target), picked from the target's facing and kept until the facing turns more than `turn`
--     degrees (default 45); the spot is that bearing at `yalms` from the anchor (the target's position when the spot was picked; the anchor moves when
--     the target or the foe has moved `repick` yalms, default R.STAND_REPICK, the THF 1.5)
--   * a mate already on her bearing (inside `tolerance` degrees) is corrected along the line target -> spot only: forward to close into reach, back
--     out when too close, never sideways; off the bearing she walks to the spot
--   * she is in place within `arrive` yalms (default R.STAND_ARRIVE, the THF 1.0) and inside weapon reach of the foe; outside reach she walks at once
--     (the anchor is taken again from the live target: no wait for the re-pick distance)
--   * two mates never take one point: the bearing slides to the next free angle (15 degree steps) when another mate stands, or has her spot, within
--     `sep` yalms (default 1.5); a spot off the navmesh (xi.navguard.valid) is skipped the same way
-----------------------------------
R.STAND_SEP = 1.5
local function mateObstacles(mob, T, yalms, settled)
    local out, now = {}, os.time()
    local me = idOf(mob)
    local tid = T ~= nil and idOf(T) or nil
    -- a mate who stands by ME on purpose (her stand row has me as its target: the Thief's line-up behind the Samurai) is no obstacle: else the two
    -- would chase each other (she steps up to my spot, my spot slides away from her, she follows)
    local follow = {}
    for id, table_ in pairs(STICKY) do
        for _, m in pairs(table_) do
            if type(m) == 'table' and m.anchor == me and m.t ~= nil and now - m.t <= 6 then follow[id] = true end
        end
    end

    for _, e in ipairs(H.party(mob)) do
        local eid = idOf(e)
        -- (12/10) `settled`: a mate who is only walking past does not push a melee mate off her spot (she stepped in and back out again)
        if eid ~= me and not follow[eid] and try(function() return e:isAlive() end) ~= false
            and not (settled and try(function() return e:isFollowingPath() end) == true) then
            local p = STm().pose(e)
            -- the target of a relative stand (behind the Samurai) is an obstacle too, but with less room: the spot is `yalms` from her by design
            if p ~= nil then out[#out + 1] = { x = p.x, z = p.z, id = eid, kind = 'at', sep = (eid == tid and yalms ~= nil) and math.min(R.STAND_SEP, 0.75 * yalms) or nil } end
        end
    end

    -- the spots other mates picked in the last few seconds (a mate who has not arrived yet holds her spot)
    for id, table_ in pairs(STICKY) do
        if id ~= me and not follow[id] then
            for _, m in pairs(table_) do
                if type(m) == 'table' and m.g ~= nil and m.t ~= nil and now - m.t <= 6 then out[#out + 1] = { x = m.g.x, z = m.g.z, id = id, kind = 'spot' } end
            end
        end
    end

    return out
end

-- every other stand pick (the older, non-melee stands): the same minimum separation, applied when the spot is picked. A spot closer than 2.5 yalms to its
-- target (the thief's line right behind the tank, 1.5) cannot slide without leaving its cone, so it keeps its point.
local function separated(mob, T, tp, g)
    local ST = STm()
    if g == nil or tp == nil then return g end
    local y = H.flat(tp, g)
    if y < 2.5 then return g end
    local b = ST.freeBearing(tp, ST.bearingTo(tp, g), y, mateObstacles(mob, T), R.STAND_SEP, 15, 90)
    return ST.pointOn(tp, b, y)
end

local function stableStand(mob, foe, T, a, tt)
    local ST = STm()
    local tp, me = ST.pose(T), ST.pose(mob)
    if tp == nil or me == nil then return nil, 'no position' end
    local fp = foe ~= nil and ST.pose(foe) or nil
    local frame = ST.frameFor(a.facing or 'rotation', tp, fp)
    local rot = ST.rotRef(frame, tp, fp, tt)
    if rot == nil then return nil, 'no facing source' end
    local id, fid = mob:getID(), foe ~= nil and idOf(foe) or 0
    local S = STICKY[id]
    if S == nil then S = {} STICKY[id] = S end
    local m = S[a]
    local repick, reach = a.repick or R.STAND_REPICK, a.reach
    local yalms = a.yalms or 3
    -- real reach = the weapon reach plus the foe's hitbox: a big foe is hit from farther, the spot goes out by the same amount
    local hit = reach ~= nil and R.hitbox(foe) or 0
    if reach ~= nil then reach = reach + hit end
    if idOf(T) == idOf(foe) then yalms = yalms + R.bodyOut(foe) end
    local function inReach(p) return fp == nil or reach == nil or H.flat(p, fp) <= reach end
    local out = reach ~= nil and not inReach(me)

    -- (re)pick the anchor and the bearing
    local turned = m ~= nil and ST.bearingGap(rot, m.rot) > (a.turn or 45)
    if m == nil or m.foe ~= fid or turned then
        local deg = (m ~= nil and m.foe == fid and m.deg) or ST.resolveAngle(a.angle, tp, rot, me)
        if deg == nil then return nil, 'unknown angle' end
        m = { foe = fid, rot = rot, deg = deg, bear0 = (rot + ST.toUnits(deg)) % 256 }
        S[a] = m
        m.tp, m.fp, m.moved = { x = tp.x, z = tp.z }, fp and { x = fp.x, z = fp.z } or nil, true
    elseif out or H.flat(tp, m.tp) >= repick or (fp ~= nil and m.fp ~= nil and H.flat(fp, m.fp) >= repick) then
        m.tp, m.fp, m.moved = { x = tp.x, z = tp.z }, fp and { x = fp.x, z = fp.z } or nil, true
    end

    -- the spot: on the bearing, at `yalms` from the anchor, pulled in to weapon reach of the foe; slid to a free angle when picked
    local function clamp(p)
        if reach == nil or fp == nil then return p end
        local d = H.flat(p, fp)
        if d <= reach - 0.5 or d < 0.1 then return p end
        local k = (reach - 0.5) / d
        return { x = fp.x + (p.x - fp.x) * k, z = fp.z + (p.z - fp.z) * k }
    end

    -- the bearing is slid off the other mates when it is picked, and looked at again every 2 s (a mate who stood on it has gone, or came)
    if m.moved or m.bear == nil or m.g == nil or os.time() - (m.sepAt or 0) >= 2 then
        m.sepAt = os.time()
        local others = mateObstacles(mob, T, yalms)
        local nav = xi ~= nil and xi.navguard ~= nil and type(xi.navguard.valid) == 'function' and xi.navguard or nil
        local function ok(p)
            if nav == nil then return true end
            local good = try(function() return nav.valid(mob, p.x, me.y or 0, p.z) end)
            return good ~= false
        end

        -- a fresh pick starts from the wanted bearing; a look again starts from the bearing she has (it stays when still free: no flip back and forth)
        local from = (m.moved or m.bear == nil) and m.bear0 or m.bear
        local gap = (ST.bearingTo(m.tp, me) - from) % 256              -- which side of the wanted bearing she stands on: slide that way (no crossing over the foe)
        if gap > 128 then gap = gap - 256 end
        m.bear = ST.freeBearing(m.tp, from, yalms, others, a.sep or R.STAND_SEP, 15, 90, ok, clamp, gap >= 0 and 1 or -1)
        if R.isRemembered(mob, clamp(ST.pointOn(m.tp, m.bear, yalms))) then       -- (squad memory) another free bearing first
            local b = ST.freeBearing(m.tp, from, yalms, others, a.sep or R.STAND_SEP, 15, 90, function(p) return not R.isRemembered(mob, p) and ok(p) end, clamp, gap >= 0 and 1 or -1)
            if b ~= from and not R.isRemembered(mob, clamp(ST.pointOn(m.tp, b, yalms))) then m.bear = b end      -- b == from here means none was free
        end
        m.g = clamp(ST.pointOn(m.tp, m.bear, yalms))
        m.moved = false
    end

    m.t = os.time()
    m.anchor = idOf(T)
    local D = H.flat(m.tp, m.g)
    local dist = H.flat(me, m.tp)
    local arrive = a.arrive or R.STAND_ARRIVE
    local tol = a.tolerance or 15
    local onRay = dist >= 0.3 and ST.bearingGap(ST.bearingTo(m.tp, me), m.bear) <= tol
    local goal
    if onRay then
        -- on her line: forward and back only (along target -> spot), never sideways
        if math.abs(dist - D) <= arrive then
            if not out then return nil, 'in place' end
        end

        goal = clamp(ST.pointOn(m.tp, ST.bearingTo(m.tp, me), D))
    else
        goal = m.g
    end

    if H.flat(me, goal) <= math.min(arrive, 0.6) and not out then return nil, 'in place' end
    -- (positioning root cause 1) outside weapon reach the walker must not call her arrived inside its arrival radius: the spot is at most reach - 0.5
    -- from the foe, so the step in is at least 0.5 yalm, less than the arrival radius (1.5): the mark `out` makes runMove walk it (gown_common.lua)
    if out then goal = { x = goal.x, z = goal.z, out = true } end
    return goal
end

-----------------------------------
-- The AXIS stand ("There should only be front and back. She can walk through the mob."; the Thief must be in weapon reach of the foe
-- for 98 percent of the fight). A mate with `axis = true` stands on ONE LINE through the foe's centre and only ever changes her DISTANCE along it:
--   * the line is the foe's rear axis (target = the foe: the bearing opposite to where the foe faces, `angle` 180) or the line from the foe through an
--     ally (target = the tank, the SAM: her spot is beyond that ally on the same line, `yalms` past him)
--   * the spot is a distance r on that line, 1.0 <= r <= reach - 0.5 (the spot is CLAMPED onto the reach ring, never outside it), so every spot she is
--     ever sent to is inside weapon reach; r is slid in (never out) until the spot is 1.5 yalms from every other mate and from the spots they just
--     picked (the anchor ally of a relative stand needs only min(1.5, 0.75 * yalms))
--   * mobs do not block movement: to change sides she walks the straight line through the foe (both ends of that walk are inside reach, so is the walk)
--   * the line is kept until the foe turns more than `turn` degrees (default 45; an ally line: the ally moved more than 20 degrees about the foe); there is
--     no lateral re-pick, no arc, no side step
--   * on her line she corrects forward and back only; inside her distance band (+- `arrive`, never beyond reach - 0.25) she does not move at all
-----------------------------------
R.AXIS_MARGIN, R.AXIS_RMIN = 0.5, 1.0
local function wallLog(S, mob, msg)
    if S.logged == msg then return end
    S.logged = msg
    pcall(function() print(string.format('[gown] %s %s', tostring(try(function() return mob:getName() end) or idOf(mob)), msg)) end)
end
-- (live 12/14, "She was too close to the tank") a training dummy has no body (model 0): the tank stands a yalm in front of it, so the spots behind it
-- (the SAM 1.5 out, the THF 3 out or slid in past a mate) were 2 to 2.5 yalms from the tank. A line on the foe keeps its spot at least `tank_gap` yalms
-- (the row's key, default R.TANK_GAP) from the tank, pushed OUT along the line; weapon reach wins when both cannot hold (said once per foe). 0 = off.
R.TANK_GAP = 3
local GAPLOG = keep('rows.GAPLOG')      -- [mate id] = the foe id the reach-wins line was said for
function R.tankGap(mob, row)
    if row == nil then return R.TANK_GAP end
    return tonumber(H.opt(mob, row, 'tank_gap', R.TANK_GAP)) or R.TANK_GAP
end
-- (live 12/14 20:30 to 20:33, the Thief on a training dummy) her spot behind the foe changed every 10 to 20 s, each walk 2 to 6 yd:
--   * two stand lines with the same stand (the Thief's lineup_sa and lineup_sata) kept a spot each, picked at different moments: the lines now
--     share ONE spot (the memo is keyed by the stand itself, not by the row's args table)
--   * the tank stood 1 yd from the foe, so a half yard step of the tank swung the foe -> tank direction 30 degrees, past the 20 degree re-pick of a line named
--     from the tank: with the tank within R.AXIS_NEAR_TANK yalms of the foe the line is kept while it is within R.AXIS_NEAR_TURN degrees of the line
--     opposite the tank (inside the Sneak Attack cone, 45, of a foe that faces its tank), and past that it turns only as far as it must to be back
--     at that limit, so a tank stepping to and fro about the foe does not swing it back and forth; the tank coming round to her side still moves her
R.AXIS_NEAR_TANK, R.AXIS_NEAR_TURN = 2.5, 40
local function axisKey(a)
    local parts = {}
    for k, v in pairs(a) do parts[#parts + 1] = tostring(k) .. '=' .. tostring(v) end
    table.sort(parts)
    return 'axis:' .. table.concat(parts, ',')
end
function R.axisStand(mob, foe, T, a, tt, gap)
    local ST = STm()
    local fp, me = foe ~= nil and ST.pose(foe) or nil, ST.pose(mob)
    if fp == nil or me == nil then return nil, 'no position' end
    local tp = ST.pose(T)
    local ally = tp ~= nil and idOf(T) ~= idOf(foe)
    local hit = R.hitbox(foe)
    local reach = (a.reach or 3.5) + hit          -- real auto-attack reach: weapon reach plus the foe's hitbox
    local ring = reach - R.AXIS_MARGIN
    local fid = idOf(foe)
    local S = STICKY[mob:getID()]
    if S == nil then S = {} STICKY[mob:getID()] = S end
    local key = axisKey(a)
    local m = S[key]

    -- the bearing of the line, seen from the foe
    local want
    if ally then
        want = ST.bearingTo(fp, tp)
    else
        local frame = ST.frameFor(a.facing or 'rotation', fp, nil)
        local rot = ST.rotRef(frame, fp, nil, tt)
        if rot == nil then return nil, 'no facing source' end
        local deg = ST.angleOf(a.angle)
        if type(deg) ~= 'number' then deg = 180 end
        want = (rot + ST.toUnits(deg)) % 256
    end

    -- (live 12/10, "off by a hair") a line named from the tank follows the foe's back sooner: at 45 she could stand on its side
    local lim = a.turn or ((ally or a.front == 'tank') and 20 or 45)
    local nearTank = a.turn == nil and not ally and a.front == 'tank' and tt ~= nil and H.flat(fp, tt) <= R.AXIS_NEAR_TANK
    if nearTank then lim = R.AXIS_NEAR_TURN end
    if m == nil or m.axis ~= true or m.foe ~= fid or (not nearTank and ST.bearingGap(want, m.bear) > lim) then
        m = { axis = true, foe = fid, bear = want, rot = want }
        S[key] = m
    elseif nearTank and ST.bearingGap(want, m.bear) > lim then
        local d = (m.bear - want) % 256                 -- her line turns to the limit on the side it was on
        m.bear = (want + (d > 128 and -1 or 1) * ST.toUnits(lim)) % 256
        m.rot = m.bear
    end

    local u = ST.pointOn({ x = 0, z = 0 }, m.bear, 1)
    local function at(r) return { x = fp.x + u.x * r, z = fp.z + u.z * r } end
    -- the distance she wants on the line
    local r0 = (a.yalms or 2.5) + (ally and 0 or R.bodyOut(foe))
    local anchorR
    if ally then anchorR = H.flat(fp, tp) r0 = anchorR + (a.yalms or 1.5) end
    r0 = math.max(R.AXIS_RMIN, math.min(r0, ring))
    -- behind an ally means BEHIND it: with the tank at the foe (up to 4 yalms) the reach clamp and the slide-in never pull her to the foe's side of the tank
    local rmin = R.AXIS_RMIN
    if ally and anchorR <= 4 then
        rmin = anchorR + 0.7
        r0, ring, reach = math.max(r0, rmin), math.max(ring, rmin), math.max(reach, rmin + 0.5)
    end

    -- (live 12/14) tank_gap: never on a line named from an ally (the Trick Attack spots stand 0.7 behind the tank on purpose)
    local gapMin = nil
    if not ally and (gap or 0) > 0 then
        local tq = R.tankPose(mob, foe)
        local rgap = tq ~= nil and ST.gapOnRay(fp, u, tq, gap) or 0
        if rgap > ring + 1e-6 then
            r0, rmin = ring, math.max(rmin, ring)
            if GAPLOG[mob:getID()] ~= fid then
                GAPLOG[mob:getID()] = fid
                pcall(function() print(string.format('[gown] %s tank_gap %.1f does not fit inside weapon reach (%.1f from the foe): stands at the edge of reach, %.1f from the tank',
                    tostring(try(function() return mob:getName() end) or idOf(mob)), gap, ring, H.flat(at(ring), tq))) end)
            end
        elseif rgap > 0 then
            r0, rmin, gapMin = math.max(r0, rgap), math.max(rmin, rgap), rgap
        end
    end

    -- one spot per mate: slid IN along the line until it is free
    local others = mateObstacles(mob, T, a.yalms, true)
    local sep = a.sep or R.STAND_SEP
    local function free(r)
        local p = at(r)
        for _, o in ipairs(others) do
            if math.sqrt((p.x - o.x) ^ 2 + (p.z - o.z) ^ 2) < (o.sep or sep) then return false end
        end

        return true
    end

    -- the first free distance going IN from the wanted one; when none is free, the one with the most room (a spot as far from every mate as the line allows)
    local function clearance(r)
        local p, least = at(r), 1e9
        for _, o in ipairs(others) do
            local d = math.sqrt((p.x - o.x) ^ 2 + (p.z - o.z) ^ 2) - (o.sep or sep)
            if d < least then least = d end
        end

        return least
    end

    local rg = r0
    if not free(rg) then
        local r, found, best, bestR = r0 - 0.25, nil, clearance(r0), r0
        while r >= rmin - 1e-6 do
            if free(r) then found = r break end
            local c = clearance(r)
            if c > best + 1e-6 then best, bestR = c, r end
            r = r - 0.25
        end

        rg = found or bestR
    end

    if R.isRemembered(mob, at(rg)) then       -- (squad memory) a free distance closer on the same line first
        for r = rg - 0.5, rmin - 1e-6, -0.5 do
            if free(r) and not R.isRemembered(mob, at(r)) and R.walkable(mob, at(r)) then rg = r break end
        end
    end
    m.rg, m.g, m.t, m.anchor = rg, at(rg), os.time(), idOf(T)
    -- (walls) the spot on the line is not reachable (a wall behind the foe): first closer to the foe on the same line, else the other side of the foe (lateral, then the tank's side,
    -- never the front cone). Kept for 5 s once taken, so a foe shuffling at the wall does not flip her back and forth; asked again when the situation changes.
    local alt
    if not R.walkable(mob, at(rg)) or (m.alt ~= nil and os.time() - m.alt.t < 5 and m.alt.foe == fid) then
        local r = rg
        local closer
        while r > R.AXIS_RMIN + 1e-6 do
            r = r - 0.5
            if R.walkable(mob, at(math.max(r, R.AXIS_RMIN))) then closer = math.max(r, R.AXIS_RMIN) break end
        end
        if closer ~= nil and R.walkable(mob, at(rg)) == false then
            m.g, m.rg, rg = at(closer), closer, closer
            wallLog(m, mob, string.format('the spot behind the foe is blocked (wall): takes %.1f yalms from it on the same line', closer))
        else
            local tq = ally and tp or { x = fp.x - u.x, z = fp.z - u.z }
            if m.alt ~= nil and os.time() - m.alt.t < 5 and m.alt.foe == fid and R.walkable(mob, m.alt) then
                alt = m.alt
            else
                local p, why = R.prefer(mob, function(q) return R.walkable(mob, q) end, function(ok) return ST.otherSide(fp, tq, math.max(rg, 3), ok, me) end)
                if p ~= nil then
                    alt = { x = p.x, z = p.z, t = os.time(), foe = fid, why = why }
                    m.alt = alt
                    wallLog(m, mob, string.format('every spot behind the foe is blocked (wall): takes the %s of the foe at %.1f, %.1f', why, p.x, p.z))
                end
            end
            if alt ~= nil then m.g = { x = alt.x, z = alt.z } end
        end
    else
        m.alt = nil
    end
    if GOWN_TRACE ~= nil then       -- (test hook) what she wanted, what she got and who was in the way
        local near, nd = '-', 1e9
        for _, o in ipairs(others) do local d = math.sqrt((at(rg).x - o.x) ^ 2 + (at(rg).z - o.z) ^ 2) if d < nd then nd, near = d, string.format('%s:%s@%.1f,%.1f', tostring(o.kind), tostring(o.id), o.x - fp.x, o.z - fp.z) end end
        GOWN_TRACE['axis' .. mob:getID()] = string.format('r0=%.2f rg=%.2f ring=%.2f n=%d near=%s nd=%.2f bear=%.1f ally=%s', r0, rg, ring, #others, near, nd, m.bear, tostring(ally))
    end

    -- where she stands now, on the line or not
    local dx, dz = me.x - fp.x, me.z - fp.z
    local dist = math.sqrt(dx * dx + dz * dz)
    local tol = a.tolerance or 25
    local onLine = dist >= 0.3 and ST.bearingGap(ST.bearingTo(fp, me), m.bear) <= tol
    local arrive = a.arrive or R.STAND_ARRIVE
    local inside = dist <= reach - 0.25
    -- (positioning root cause 1) a spot handed out while she is outside weapon reach is marked `out`: the walker walks it even inside its arrival radius
    -- (12/10) a spot close to the foe: the walker's 1 yalm arrival is 35 degrees at 1.5 yalms, so she counted as arrived while still off to the side
    local near = nil
    if not ally then near = math.max(0.5, math.min(arrive, rg * math.sin(math.rad(tol)))) end
    local function spot(p)
        if inside then return { x = p.x, z = p.z, near = near } end
        return { x = p.x, z = p.z, out = true, near = near }
    end

    if alt ~= nil then
        if H.flat(me, m.g) <= arrive then return nil, 'in place' end
        return spot(m.g)
    end

    if onLine then
        -- (live 12/14) inside the arrival band but nearer the tank than tank_gap is not in place: she steps out along her line
        if inside and math.abs(dist - rg) <= arrive and free(dist) and (gapMin == nil or dist >= gapMin - 0.25) then return nil, 'in place' end
        return spot(at(rg))                            -- forward and back along her own line
    end

    if dist < 0.3 and inside then
        return spot(at(rg))
    end

    return spot(m.g)                                   -- the other side of the foe or off the line: straight to the spot, through the foe
end

-- who a stand is NEXT TO: a role (tank, healer, caster, melee) or a job (WHM ...), never a name. The nearest live member of the party that is not her.
function R.nextToEntity(mob, who)
    local ST = STm()
    if ST == nil or who == nil then return nil end
    local best, bd = nil, 1e9
    local me = ST.pose(mob)
    for _, e in ipairs(H.party(mob)) do
        if e ~= mob and idOf(e) ~= idOf(mob) and not H.isPC(e) and try(function() return e:isAlive() end) ~= false then
            local job = try(function() return e:getMainJob() end)
            local yes
            -- (0.1.3) the tank and healer sets are ordered LISTS: they were indexed by job (TANK_JOBS[job] == true) and next_to tank/healer found nobody
            if who == 'tank' then yes = H.ROLE.has('tank', job)
            elseif who == 'healer' then yes = H.ROLE.has('healerMove', job)      -- movement is frozen: next to the healer is next to the WHM
            elseif who == 'caster' then yes = H.CASTER_JOBS[job] == true
            elseif who == 'melee' then yes = not H.CASTER_JOBS[job] and job ~= 10 and job ~= 11
            else yes = ST.NEXT_ROLES[who] == job end
            if yes then
                local p = ST.pose(e)
                local d = (p ~= nil and me ~= nil) and H.flat(p, me) or 0
                if p ~= nil and d < bd then best, bd = e, d end
            end
        end
    end

    return best
end

-- `next to` as part of the pick: the spot `g` (a point `yalms` from the anchor) slides along the circle around the anchor until it is `apart` yalms from the
-- neighbour; the spot stays on the side of the circle it was on. No neighbour in the party (nobody of that role): the plain spot.
local function nextToSpot(mob, tp, g, a)
    local ST = STm()
    if a.next_to == nil or tp == nil or g == nil then return g end
    local N = R.nextToEntity(mob, a.next_to)
    if N == nil then return g end
    local np = ST.pose(N)
    if np == nil then return g end
    local r = H.flat(tp, g)
    if r < 0.1 then return g end
    return ST.circleNear(tp, r, np, a.apart or 2, g), np
end

function R.standGoal(mob, foe, rule, a, row)
    local ST = STm()
    if ST == nil then return nil end
    -- the line names its anchor (the row's own target is then only who the condition is about); else the row target is the anchor
    if a.anchor ~= nil and ST.ANCHORS[a.anchor] ~= nil then rule = ST.ANCHORS[a.anchor] end
    -- movement is frozen: a stand measured from the healer is measured from the WHM (H.ROLE.healerMove), not from the decision-5 healer set
    local T
    if rule == 'ally_healer' then T = H.findByJobs(mob, H.ROLE.healerMove) else T = R.targetOf(rule, mob, foe) end
    if T == nil then return nil end
    local tt = nil
    if a.facing == 'toward_target' then
        -- the foe's front: its own target when that is one of us, else the tank (a Dummy has no target and its rotation may face the party); an ally anchor: its target
        tt = idOf(T) == idOf(foe) and R.frontOf(mob, foe) or try(function() return ST.pose(T:getTarget()) end)
    end
    -- front = 'tank': the foe's front is the TANK's side whatever the foe faces or targets (the damage dealers stand on the line opposite the tank)
    if a.front == 'tank' and idOf(T) == idOf(foe) then tt = R.tankPose(mob, foe) or tt end
    if a.axis == true then return (R.axisStand(mob, foe, T, a, tt, R.tankGap(mob, row))) end
    if a.reach ~= nil or a.stable == true then return (stableStand(mob, foe, T, a, tt)) end
    -- (live 13:52: the BLM's spot flipped every tick, 5 to 14 yalms apart) the spot is STABLE: picked once per anchor, kept while the anchor (the
    -- row's target) and the foe each moved under R.STAND_REPICK yalms since; a re-pick keeps the side it chose (any_side does not flip); a mate
    -- within R.STAND_ARRIVE of her spot does not walk
    local id, tp = mob:getID(), ST.pose(T)
    local fp = foe ~= nil and ST.pose(foe) or nil
    local fid = foe ~= nil and idOf(foe) or 0
    local S = STICKY[id]
    if S == nil then S = {} STICKY[id] = S end
    local m = S[a]
    local g
    local me = ST.pose(mob)
    -- (live: the THF idled 8 to 10 yalms from the foe) reach = weapon reach: the spot is pulled in to within reach of the foe's centre, and she is
    -- only in place while she is within reach of the foe herself
    local reach = a.reach
    if reach ~= nil then reach = reach + R.hitbox(foe) end
    local function inReach(p, r) return fp == nil or p == nil or H.flat(p, fp) <= r end
    local function clamp(p)
        if reach == nil or fp == nil or p == nil then return p end
        local d = H.flat(p, fp)
        if d <= reach - 0.5 or d < 0.1 then return p end
        local k = (reach - 0.5) / d
        return { x = fp.x + (p.x - fp.x) * k, z = fp.z + (p.z - fp.z) * k }
    end

    -- (next to) the neighbour moved: the spot is picked again
    local Nb = a.next_to ~= nil and R.nextToEntity(mob, a.next_to) or nil
    local nbp = Nb ~= nil and ST.pose(Nb) or nil
    local nbMoved = false
    if m ~= nil and a.next_to ~= nil then
        if nbp ~= nil and m.np ~= nil then nbMoved = H.flat(nbp, m.np) >= R.STAND_REPICK else nbMoved = (nbp ~= nil) ~= (m.np ~= nil) end
    end

    -- (positioning root cause 2) the spot is relative to a FACING (behind, a flank, in front): the foe or the tank turning moves the spot without moving
    -- the anchor, so the pick is also taken again when the facing it was picked from has turned more than `turn` degrees (default 45, as the melee stand)
    local rotNow = tp ~= nil and ST.rotRef(ST.frameFor(a.facing or 'rotation', tp, fp), tp, fp, tt) or nil
    local turned = m ~= nil and m.rot ~= nil and rotNow ~= nil and ST.bearingGap(rotNow, m.rot) > (a.turn or R.STAND_TURN)
    if m ~= nil and m.foe == fid and tp ~= nil and H.flat(tp, m.tp) < R.STAND_REPICK and (fp == nil or m.fp == nil or H.flat(fp, m.fp) < R.STAND_REPICK) and not nbMoved and not turned then
        if me ~= nil and m.g ~= nil and H.flat(me, m.g) <= R.STAND_ARRIVE and (reach == nil or inReach(me, reach)) then return nil end
        g = m.g
        if g == nil then
            -- she was in place when it was picked: still in place unless she drifted off it
            g = clamp(ST.goal(mob, T, foe, m.deg ~= nil and setmetatable({ _deg = m.deg }, { __index = a }) or a, tt))
            m.g = g
        end
    else
        local spec = (m ~= nil and m.deg ~= nil) and setmetatable({ _deg = m.deg }, { __index = a }) or a
        local deg, _
        -- next to: the plain spot is wanted even where she already stands by the angle (the slide to the neighbour decides)
        if a.next_to ~= nil then spec = setmetatable({ tolerance = -1 }, { __index = spec }) end
        g, _, deg = ST.goal(mob, T, foe, spec, tt)
        g = separated(mob, T, tp, clamp(g))
        local np
        if a.next_to ~= nil then g, np = nextToSpot(mob, tp, g, a) end
        if tp ~= nil then S[a] = { foe = fid, tp = { x = tp.x, z = tp.z }, fp = fp and { x = fp.x, z = fp.z } or nil, g = g, deg = deg, rot = rotNow, np = np and { x = np.x, z = np.z } or nil } end
    end

    if g == nil and reach ~= nil and me ~= nil and not inReach(me, reach) then
        -- 'in place' by the angle but out of weapon reach: step in on the line to the foe
        g = clamp({ x = me.x, z = me.z })
        if S[a] ~= nil then S[a].g = g end
    end

    local mode = ST.flankMode(rule, ST.angleOf(a.angle), a.yalms, a.facing)
    if mode ~= nil and not a.noFlank and host.caps ~= nil and host.caps.flank then
        if g == nil then clearFlank(mob) return nil end
        if mob:getLocalVar('GOWN_FLANK') == mode or (host.flank ~= nil and host.flank(mob, mode)) then
            mob:setLocalVar('GOWN_FLANK', mode)
            return nil                                                  -- the controller walks her
        end
    end

    return g
end

-----------------------------------
-- stand angle 'backline' (target ally_tank, args depth = 9, spacing = 2.5, tolerance = 1.5 YALMS here): the backline line (gown_stand.lua
-- ST.backlineOrder / ST.backlinePoint). Her slot comes from the live party roster (the jobs, a stable sort: never from where anyone stands);
-- the human player is never in the roster (Gambits never moves her, so she holds no slot). The spot is picked once and kept while the tank and
-- the foe each moved under R.STAND_REPICK (3) yalms and the roster is the same; within the tolerance she does not walk. Skipped (no walk)
-- while the foe is not on the tank or the tank is not between the foe and the line.
-----------------------------------
local function slotOfEntity(e)
    local key = host.keyOf ~= nil and try(function() return host.keyOf(e) end) or 0
    if key ~= nil and key ~= 0 and host.slotForId ~= nil then
        local m = try(function() return e:getMaster() end)
        local s = m ~= nil and try(function() return host.slotForId(m, key) end) or nil
        if s ~= nil then return s end
    end

    return nil
end

-- { order = { ids left to right }, sig = 'id,id,...' } of the backline mates of mob's party (mob herself included when her job is backline)
function R.backlineRoster(mob)
    local ST = STm()
    if ST == nil then return nil end
    local members, seen, zone = {}, {}, try(function() return mob:getZoneID() end)
    local function add(e)
        local id = idOf(e)
        if id == nil or seen[id] then return end
        seen[id] = true
        if H.isPC(e) then return end
        local job = try(function() return e:getMainJob() end)
        if job == nil or ST.BACKLINE_SIDE[job] == nil then return end
        if try(function() return e:isAlive() end) ~= true or try(function() return e:getZoneID() end) ~= zone then return end
        members[#members + 1] = { key = id, job = job, slot = slotOfEntity(e) }
    end

    add(mob)
    for _, e in ipairs(H.party(mob)) do add(e) end
    local order = ST.backlineOrder(members)
    local ids = {}
    for i, k in ipairs(order) do ids[i] = tostring(k) end
    return { order = order, sig = table.concat(ids, ',') }
end

local SIDE_CHOICE = keep('rows.SIDE_CHOICE')      -- [foe id|zone] = 1 or -1: which side of the foe -> tank axis the casters' line stands on
function R.backlineHas(e)
    local ST = STm()
    local job = try(function() return e:getMainJob() end)
    return ST ~= nil and job ~= nil and ST.BACKLINE_SIDE[job] ~= nil and try(function() return e:isAlive() end) == true
end

-- her spot on the line (sticky), or nil + why
function R.backlineSpot(mob, foe, a)
    local ST = STm()
    if ST == nil or foe == nil then return nil, 'no foe' end
    a = a or {}
    local T = try(function() return H.findByJobs(mob, H.TANK_JOBS) end)      -- a tank JOB only: with none, the branch below picks the holder (not the owner as tank)
    local ft = try(function() return foe:getTarget() end)
    if T == nil then
        -- ( C1) no tank job in the party (a squad of THF SAM BRD WHM BLM with a player who plays none): the line used to refuse ('no tank') and the casters
        -- stood wherever they were. The anchor is then whoever holds the foe among the members, else the player (the designated holder, as hate_stable does)
        local master = try(function() return mob:getMaster() end)
        local member = false
        if ft ~= nil and try(function() return ft:isMob() end) ~= true and idOf(ft) ~= idOf(mob) then
            member = idOf(ft) == idOf(master)
            for _, e in ipairs(H.party(mob)) do
                if idOf(e) == idOf(ft) then member = true end
            end
        end

        T = member and ft or ((ft == nil) and master or nil)
        if T == nil then return nil, ft == nil and 'no tank' or 'foe not on a member' end
        ft = T
    end

    -- never into the foe's front: only while the foe is on the tank (its target is the tank). A foe with NO target yet (a Dummy, a foe that has not turned)
    -- faces nobody, so the line behind the tank is safe ( C1: it used to refuse that too, and a Dummy run never saw a caster move)
    if ft ~= nil and idOf(ft) ~= idOf(T) then return nil, 'foe not on the tank' end
    local tp, fp = ST.pose(T), ST.pose(foe)
    if tp == nil or fp == nil then return nil, 'no position' end
    local roster = R.backlineRoster(mob)
    if roster == nil then return nil, 'no roster' end
    local me, i = idOf(mob), nil
    for k, id in ipairs(roster.order) do if id == me then i = k end end
    if i == nil then return nil, 'not in the backline' end

    -- (placement) `yalms` = how far BEHIND THE TANK the line stands (the distance foe -> tank is added, so the line keeps its yalms from the tank);
    -- the older `depth` = yalms from the foe's centre still works for rows and saved lines that carry it
    local depth, spacing = a.depth, a.apart or a.spacing or ST.BACKLINE_SPACING
    if depth == nil and a.yalms ~= nil then depth = H.flat(fp, tp) + a.yalms end
    depth = depth or ST.BACKLINE_DEPTH
    local key = string.format('backline|%s|%s', a.depth ~= nil and tostring(depth) or ('y' .. tostring(a.yalms)), tostring(spacing))
    local S = STICKY[me]
    if S == nil then S = {} STICKY[me] = S end
    local m = S[key]
    local fid = idOf(foe) or 0
    if m ~= nil and m.foe == fid and m.sig == roster.sig and H.flat(tp, m.tp) < R.STAND_REPICK and H.flat(fp, m.fp) < R.STAND_REPICK then
        return m.g
    end

    -- (: the casters' backline gets a SIDE) `side` degrees turns the line off the foe -> tank axis, to the side the party already stands on, so the
    -- casters are beside the foe's front cone and the Bard behind them is outside it too. The side is chosen ONCE per foe for the whole party (the first
    -- caster to ask decides; the others read it), from where the backline mates stand now. Rows without `side` keep the straight line.
    local sideDeg = a.side
    if type(sideDeg) == 'number' and sideDeg ~= 0 then
        local sk = string.format('%s|%s', tostring(fid), tostring(try(function() return mob:getZoneID() end)))
        local now0, ch = os.time(), SIDE_CHOICE[sk]
        local sign = (ch ~= nil and now0 - ch.at < 60) and ch.sign or nil       -- read every tick of a fight; a pause of a minute ends the choice
        if ch ~= nil and sign ~= nil then ch.at = now0 end
        if sign == nil then
            local ux, uz = tp.x - fp.x, tp.z - fp.z
            local cross, cnt = 0, 0
            for _, e in ipairs(H.party(mob)) do
                local p = (not H.isPC(e) and e ~= mob and R.backlineHas(e)) and ST.pose(e) or nil
                if p ~= nil then cross, cnt = cross + (ux * (p.z - fp.z) - uz * (p.x - fp.x)), cnt + 1 end
            end
            local me0 = ST.pose(mob)
            if me0 ~= nil then cross = cross + (ux * (me0.z - fp.z) - uz * (me0.x - fp.x)) end
            sign = cross >= 0 and 1 or -1
            SIDE_CHOICE[sk] = { sign = sign, at = now0 }
        end
        sideDeg = sideDeg * sign
        if a.sideSign ~= nil then sideDeg = a.side * a.sideSign end      -- (positioning) the row names her own side: WHM one side of the tank, BLM the other
    else
        sideDeg = nil
    end

    local alone = a.sideSign ~= nil and sideDeg ~= nil
    local g, why
    if alone then g, why = ST.backlinePoint(fp, tp, 1, 1, depth, spacing, sideDeg, true) else g, why = ST.backlinePoint(fp, tp, i, #roster.order, depth, spacing, sideDeg) end
    if g == nil then S[key] = nil return nil, why end
    S[key] = { foe = fid, sig = roster.sig, tp = { x = tp.x, z = tp.z }, fp = { x = fp.x, z = fp.z }, g = g }
    return g
end

-- (round 3) the healers' spot BEHIND THE DAMAGE DEALERS: ST.healerSpot, one slot per healer, kept while the foe and the tank have not moved more than R.STAND_REPICK
R.HEAL_TURN = 8
local HEALSPOT = keep('rows.HEALSPOT')       -- [mate id] = { foe, tp, fp, g, why }
-- (live 12/14 20:30, Ballad) the casters on the backline share ONE foe -> tank axis per foe: with the tank 1 to 2 yd from the foe that direction swings with
-- every step, and two casters picking 30 s apart stood 20 yd apart on opposite sides (out of one Ballad). A caster picking reuses the axis another one
-- picked while the foe and the tank are each within R.STAND_REPICK of it; otherwise her pick becomes the shared axis.
local HEALAXIS = keep('rows.HEALAXIS')       -- [foe id] = { tp, fp }

-- (cramped areas) can she stand there? The navmesh check the stand lines already use (xi.navguard.valid); without it every point is fine
function R.walkable(mob, p)
    if R.isBad(mob, p) then return false end
    local nav = xi ~= nil and xi.navguard ~= nil and type(xi.navguard.valid) == 'function' and xi.navguard or nil
    if nav == nil then return true end
    local me = STm() ~= nil and STm().pose(mob) or nil
    local good = try(function() return nav.valid(mob, p.x, (me and me.y) or 0, p.z) end)
    return good ~= false
end

-- (tunnels) SPOTS THAT FAILED: a walk that was given up marks its goal, per zone, until the server restarts. Not written to a file.
local BADSPOT = keep('rows.BADSPOT')      -- [zone id] = { { x, z }, ... }
R.BAD_RADIUS, R.BAD_MAX = 1.5, 100
function R.isBad(mob, p)
    local list = BADSPOT[try(function() return mob:getZoneID() end) or 0]
    for _, q in ipairs(list or {}) do
        if (p.x - q.x) ^ 2 + (p.z - q.z) ^ 2 <= R.BAD_RADIUS ^ 2 then return true end
    end
    return false
end

function R.markBad(mob, p)
    -- a mate who cannot move at all says nothing about the spot
    for _, n in ipairs({ 'BIND', 'SLEEP_I', 'SLEEP_II', 'LULLABY', 'PETRIFICATION', 'STUN', 'TERROR' }) do
        local e = xi ~= nil and xi.effect ~= nil and xi.effect[n] or nil
        if e ~= nil and try(function() return mob:hasStatusEffect(e) end) == true then return end
    end
    if R.isBad(mob, p) then return end
    local zone = try(function() return mob:getZoneID() end) or 0
    local list = BADSPOT[zone] or {}
    BADSPOT[zone] = list
    list[#list + 1] = { x = p.x, z = p.z }
    if #list > R.BAD_MAX then table.remove(list, 1) end
    pcall(function() print(string.format('[gown] %s cannot reach %.0f,%.0f (zone %d): not tried again', tostring(mob:getName()), p.x, p.z, zone)) end)
end
H.markBad = R.markBad

-- (squad memory) spots remembered from earlier sessions (tools/memory/squad_memory.py writes the file). They are NOT refused: a standing spot within R.BAD_SOFT
-- yalms of one is only tried after the other choices. Read once per server run into BADSPOT.soft; no file, no change.
R.BAD_SOFT, R.BAD_SHIFT, R.BAD_DAYS, R.BAD_FILE = 4, 6, 14, './modules/custom/lua/squad_badspots.lua'
function R.isRemembered(mob, p)
    if BADSPOT.soft == nil then
        local soft = {}
        BADSPOT.soft = soft
        pcall(function()
            local chunk = loadfile(R.BAD_FILE, 't', {})
            if chunk == nil then return end
            local oldest = os.date('%Y-%m-%d', math.max(0, os.time() - R.BAD_DAYS * 86400))
            for _, q in ipairs(chunk()) do
                if type(q.zone) == 'number' and type(q.x) == 'number' and type(q.z) == 'number' and type(q.date) == 'string' and q.date >= oldest then
                    soft[q.zone] = soft[q.zone] or {}
                    table.insert(soft[q.zone], { x = q.x, z = q.z })
                end
            end
        end)
    end
    for _, q in ipairs(BADSPOT.soft[try(function() return mob:getZoneID() end) or 0] or {}) do
        if (p.x - q.x) ^ 2 + (p.z - q.z) ^ 2 <= R.BAD_SOFT ^ 2 then return true end
    end
    return false
end

-- pick(ok) as before; only when its choice is a remembered spot is it asked again without those. `good(new, old)` may keep the old one. Never returns less than pick(ok).
function R.prefer(mob, ok, pick, good)
    local a, info = pick(ok)
    if a == nil or not R.isRemembered(mob, a) then return a, info end
    local b, other = pick(function(p) return not R.isRemembered(mob, p) and ok(p) end)
    if b ~= nil and not R.isRemembered(mob, b) and (good == nil or good(b, a)) then return b, other end
    return a, info
end

-- a spot with no ranked choices of its own (the backline): the next one is closer to the foe on the same line, at most R.BAD_SHIFT yalms from the wanted one
function R.softSpot(mob, foe, g, good)
    if g == nil or not R.isRemembered(mob, g) then return g end
    local ST = STm()
    local fp = foe ~= nil and ST.pose(foe) or nil
    if fp == nil then return g end
    local p = ST.tunnelSpot(g, fp, {}, function(q)
        return H.flat(q, g) <= R.BAD_SHIFT and not R.isRemembered(mob, q) and R.spotOk(mob, q, fp) and (good == nil or good(q))
    end)
    return p or g
end

-- Walkable, and a straight line on the walking map from `anchor` (the foe) to it: the map has a gap at every wall, so this is the line of sight too. The engine has no
-- path query and no ray to a point (canSee takes two entities), so this is what there is.
function R.spotOk(mob, p, anchor)
    if not R.walkable(mob, p) then return false end
    local nav = xi ~= nil and xi.navguard ~= nil and type(xi.navguard.segClear) == 'function' and xi.navguard or nil
    if nav == nil or anchor == nil then return true end
    local me = STm() ~= nil and STm().pose(mob) or nil
    local y = (me and me.y) or 0
    return try(function() return nav.segClear(mob, { x = anchor.x, y = anchor.y or y, z = anchor.z }, { x = p.x, y = y, z = p.z }) end) ~= false
end

-- a straight line from where she stands to `p` is open on the walking map (true when the map has no such query)
function R.openFromMe(mob, me, p)
    local nav = xi ~= nil and xi.navguard ~= nil and type(xi.navguard.segClear) == 'function' and xi.navguard or nil
    if nav == nil or me == nil then return true end
    return try(function() return nav.segClear(mob, { x = me.x, y = me.y or 0, z = me.z }, { x = p.x, y = me.y or 0, z = p.z }) end) ~= false
end

-- (Cape Teriggan: mates ran into the mountains) can she WALK there? zone:canReach (lua_zone.cpp: a navmesh route that ends at the spot, not a
-- straight line) from where she stands to the spot, at the spot's own ground height (looked for up to 8.5 yalms above and below hers). true / false, nil when the
-- zone cannot tell (no canReach: as before). Kept 3 s per mate and spot (a path query is not free), and at most R.REACH_MAX new queries per fixSpot.
R.REACH_DY = { 0, 1.5, -1.5, 3, -3, 4.5, -4.5, 6, -6, 7.5, -7.5 }
R.REACH_TTL, R.REACH_MAX = 3, 12
local REACH = keep('rows.REACH')       -- [mate id] = { [spot key] = { ok, t } }
local reachBudget = 0
function R.reachable(mob, p)
    local zone = try(function() return mob:getZone() end)
    if zone == nil or try(function() return zone.canReach end) == nil then return nil end
    local ST = STm()
    local me = ST ~= nil and ST.pose(mob) or nil
    if me == nil or me.y == nil then return nil end
    local id, t = idOf(mob) or 0, os.time()
    local key = string.format('%.0f,%.0f', p.x, p.z)
    local C = REACH[id] or {}
    REACH[id] = C
    local c = C[key]
    if c ~= nil and t - c.t <= R.REACH_TTL then return c.ok end
    if reachBudget <= 0 then return nil end
    reachBudget = reachBudget - 1
    local gy = H.groundAt ~= nil and H.groundAt(zone, p.x, me.y, p.z, R.REACH_DY) or nil
    if gy == nil then return nil end
    local ok = false
    if gy ~= false then
        ok = try(function() return zone:canReach({ x = me.x, y = me.y, z = me.z }, { x = p.x, y = gy, z = p.z }) end)
        if ok == nil then return nil end
        ok = ok == true
    end
    for k, v in pairs(C) do if type(v) == 'table' and t - v.t > R.REACH_TTL then C[k] = nil end end
    C[key] = { ok = ok, t = t }
    return ok
end

-- where the party's owner has walked, newest last: ground that is certainly open
local TRAIL = keep('rows.TRAIL')      -- [owner id] = { zone, { x, z }, ... }
local FIXED = keep('rows.FIXED')      -- [mate id] = { want, g, t }
R.FIX_KEEP = 10
R.TRAIL_STEP, R.TRAIL_MAX = 2, 30
local function trailOf(mob)
    local ST = STm()
    local m = try(function() return mob:getMaster() end)
    local mp = m ~= nil and ST.pose(m) or nil
    local out = {}
    if mp ~= nil then
        local zone, id = try(function() return m:getZoneID() end), idOf(m) or 0
        local T = TRAIL[id]
        if T == nil or T.zone ~= zone then T = { zone = zone } TRAIL[id] = T end
        if T[#T] == nil or H.flat(T[#T], mp) >= R.TRAIL_STEP then T[#T + 1] = { x = mp.x, z = mp.z } end
        if #T > R.TRAIL_MAX then table.remove(T, 1) end
        for i = 1, #T do out[#out + 1] = T[i] end
    end
    for _, e in ipairs(H.party(mob)) do
        local pe = idOf(e) ~= idOf(mob) and ST.pose(e) or nil
        if pe ~= nil then out[#out + 1] = { x = pe.x, z = pe.z } end
    end
    return out
end

-- the walk goal `s` as it will be walked: s itself when it is good; else a replacement (marked `fixed`); else s (the path finder may still go round a
-- corner to it), or nil when it has already failed: she stays.
function R.fixSpot(mob, foe, s)
    local ST = STm()
    if ST == nil or foe == nil then return s end
    local trail = trailOf(mob)
    local fp = ST.pose(foe)
    -- a foe half inside a wall cannot be the end of the line: the tank stands in for it
    if fp == nil or not R.walkable(mob, fp) then fp = R.tankPose(mob, foe) end
    reachBudget = R.REACH_MAX
    -- (terrain) a spot that is open from the foe must also be one she can walk to from where she stands: up a hill or past a rock with no
    -- route, it is replaced like a blocked one (open ground: canReach says yes, nothing changes)
    -- the wanted spot is kept when the zone cannot tell; a REPLACEMENT must be known reachable when the zone has canReach (a query budget that ran out is not a yes)
    local canAsk = try(function() return mob:getZone().canReach end) ~= nil
    -- (live 12/14, the Thief) a spot she already stands on is reachable: the route query from her own spot to itself says no, so she left it for the replacement and back, every few seconds
    local here = ST.pose(mob)
    local function onIt(p) return here ~= nil and H.flat(here, p) < 1.0 end
    local function good(p) return R.spotOk(mob, p, fp) and (onIt(p) or R.reachable(mob, p) ~= false) end
    local function goodNew(p) return R.spotOk(mob, p, fp) and (not canAsk or onIt(p) or R.reachable(mob, p) == true) end
    if fp == nil then return s end
    local id, t = idOf(mob) or 0, os.time()
    local F = FIXED[id]
    -- (live 12/14) she stands on the replacement taken for this spot: she keeps it R.FIX_KEEP seconds even if the wanted spot comes good again, so the two do not swap every tick
    if F ~= nil and t - F.t < R.FIX_KEEP and H.flat(F.want, s) < 1 and onIt(F.g) and R.spotOk(mob, F.g, fp) and not onIt(s) then
        return { x = F.g.x, z = F.g.z, out = s.out, fixed = true }
    end
    if good(s) then return s end
    local sReach = R.reachable(mob, s)        -- asked before the replacements spend the query budget
    if F ~= nil and t - F.t < 5 and H.flat(F.want, s) < 1 and goodNew(F.g) then
        return { x = F.g.x, z = F.g.z, out = s.out, fixed = true }
    end
    local g, why = ST.tunnelSpot(s, fp, trail, goodNew)
    if g == nil then
        if R.isBad(mob, s) then return nil end
        -- (terrain) no route there and nothing open near it: she stays where she is rather than run at the slope
        if sReach == false then
            local C = REACH[id] or {}
            if t - (C.said or 0) >= 10 then C.said = t pcall(function() print(string.format('[gown] %s cannot walk to %.0f,%.0f (no route over the ground): stays put', tostring(mob:getName()), s.x, s.z)) end) end
            return nil
        end
        return s
    end
    if F == nil or H.flat(F.g, g) >= 1 then
        pcall(function() print(string.format('[gown] %s spot %.0f,%.0f is blocked: takes %.0f,%.0f (%s)', tostring(mob:getName()), s.x, s.z, g.x, g.z, why)) end)
    end
    FIXED[id] = { want = { x = s.x, z = s.z }, g = g, t = t }
    return { x = g.x, z = g.z, out = s.out, fixed = true }
end
H.fixSpot = R.fixSpot

-- the foe turned on a caster: she does not run. She covers (walks to the far side of the tank, 2.5 yd past him from the foe, when the tank is within 14 yd, the
-- spot is open and the walk does not go within 3 yd of the foe) or, when she cannot, stays exactly where she stands. Either way the walk goal is fixed, so her backline spot
-- is not picked again while the foe is on her. A puller is left alone (the pull row means to hold hate).
R.COVER = { reach = 14, behind = 2.5, clear = 3, say = 10 }
local COVERLOG = keep('rows.COVERLOG')      -- [mate id] = last time said
-- the cover spot: `behind` yalms past the tank from the foe, when the tank is within `reach` of her, the spot is open and the walk to it does not pass
-- within `clear` of the foe; nil when there is none
function R.coverSpot(mob, mp, fp, tp, C)
    if tp == nil or H.flat(mp, tp) > C.reach then return nil end
    local dx, dz = tp.x - fp.x, tp.z - fp.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d <= 0.5 then return nil end
    local g = { x = tp.x + dx / d * C.behind, z = tp.z + dz / d * C.behind }
    -- distance from the foe to the walk from her to the spot
    local sx, sz = g.x - mp.x, g.z - mp.z
    local len2 = sx * sx + sz * sz
    local t = len2 > 0 and math.max(0, math.min(1, ((fp.x - mp.x) * sx + (fp.z - mp.z) * sz) / len2)) or 0
    local near = H.flat(fp, { x = mp.x + sx * t, z = mp.z + sz * t })
    if near >= C.clear and R.spotOk(mob, g, fp) and R.openFromMe(mob, mp, g) then return g end
    return nil
end

-- the foe targets her (foe:getTarget(), by id: a training dummy and a regular mob answer the same way) and she is not the puller: her, foe and tank poses
local function foeOnHer(mob, foe)
    local ST = STm()
    if ST == nil or foe == nil then return nil end
    local me = idOf(H.real(mob))
    local tgt = try(function() return foe:getTarget() end)
    if tgt == nil or me == nil or idOf(tgt) ~= me then return nil end
    local okC, _, pull = pcall(function() return H.host.campState(mob) end)
    if okC and pull ~= nil and pull ~= 0 then return nil end
    local mp, fp = ST.pose(mob), ST.pose(foe)
    if mp == nil or fp == nil then return nil end
    return me, mp, fp, R.tankPose(mob, foe)
end

local function coverSay(mob, id, how)
    local now = os.time()
    if now - (COVERLOG[id] or 0) < R.COVER.say then return end
    COVERLOG[id] = now
    pcall(function() print(string.format('[gown] %s has the foe on her: %s', tostring(try(function() return mob:getName() end) or id), how)) end)
end

-- the hidden rule, kept for a mate whose rows carry no cover row (gown_common runMove asks H.hasCoverRow first)
function R.coverGoal(mob, foe, s)
    if not H.nonMelee(mob) then return nil end
    local me, mp, fp, tp = foeOnHer(mob, foe)
    if me == nil then return nil end
    local g = R.coverSpot(mob, mp, fp, tp, R.COVER)
    local out, how = { x = mp.x, z = mp.z, fixed = true, stay = true }, 'stays where she is'
    if g ~= nil then out, how = { x = g.x, z = g.z, fixed = true, cover = true }, string.format('covers behind the tank at %.0f,%.0f', g.x, g.z) end
    coverSay(mob, me, how)
    return out
end
H.coverGoal = R.coverGoal

-- (live 12/14) the cover ROW (stand angle 'cover', keys tank / cover / clear): the Black Mage had the dummy's hate, the tank was out of cover reach and the hidden
-- rule above froze her ("stays where she is") for minutes. The row walks her behind the tank when there is a cover spot; with none it gives no goal, so
-- the next walk row (her backline row) keeps her spacing from the foe. COVERNOW[mate id] is set while she covers: no later walk row of that tick moves her.
R.COVERNOW = keep('rows.COVERNOW')
H.COVERNOW = R.COVERNOW
function R.coverRowGoal(mob, foe, a, row)
    local me, mp, fp, tp = foeOnHer(mob, foe)
    if me == nil then return nil end
    local C = { reach = H.opt(mob, row, 'tank', a.reach or R.COVER.reach), behind = H.opt(mob, row, 'cover', a.behind or R.COVER.behind),
                clear = H.opt(mob, row, 'clear', a.clear or R.COVER.clear) }
    local g = R.coverSpot(mob, mp, fp, tp, C)
    -- a spot with no route there is no cover (the walker would give it up and she would stand); the spot she stands on is reachable
    if g ~= nil and H.flat(mp, g) >= 1 and R.reachable(mob, g) == false then g = nil end
    if g == nil then
        coverSay(mob, me, string.format('no cover spot (tank %s): her next walk row keeps her spacing (row %s)',
            tp ~= nil and string.format('%.0f yd away', H.flat(mp, tp)) or 'not found', tostring(row and row.id)))
        return nil
    end
    coverSay(mob, me, string.format('covers behind the tank at %.0f,%.0f (row %s)', g.x, g.z, tostring(row and row.id)))
    R.COVERNOW[me] = true
    return { x = g.x, z = g.z, fixed = true, cover = true }
end

-- her rows carry a cover row (on or off): the row decides, the hidden rule above is not used
function H.hasCoverRow(mob)
    local cur = H.current and H.current[try(function() return mob:getID() end) or 0]
    for _, r in ipairs(cur and cur.rows or {}) do if r.cover then return true end end
    return false
end

local function logOnce(S, mob, msg)
    if S.logged == msg then return end
    S.logged = msg
    pcall(function() print(string.format('[gown] %s %s', tostring(try(function() return mob:getName() end) or idOf(mob)), msg)) end)
end

function R.healerGoal(mob, foe, a)
    local ST = STm()
    if ST == nil or foe == nil then return nil end
    local fp, tp, me = ST.pose(foe), R.tankPose(mob, foe), ST.pose(mob)
    if fp == nil or tp == nil or me == nil then return nil end
    local id, fid = idOf(mob) or 0, idOf(foe) or 0
    local S = HEALSPOT[id]
    -- (live 12/10) THE SPOT DOES NOT JUMP ACROSS: when the foe turns right round (the foe -> tank line swings past 90 degrees) she keeps a spot that
    -- is still good for R.HEAL_TURN seconds; only a turn that lasts moves her to the other side
    if S ~= nil and S.g ~= nil and (tp.x - fp.x) * (S.tp.x - S.fp.x) + (tp.z - fp.z) * (S.tp.z - S.fp.z) < 0
        and H.flat(S.g, fp) <= 18 and H.flat(S.g, tp) <= 21 and R.walkable(mob, S.g) then
        S.turned = S.turned or os.time()
        if os.time() - S.turned < R.HEAL_TURN then
            if H.flat(me, S.g) <= (a.tolerance or 1.5) then return nil end
            return S.g
        end
    elseif S ~= nil then
        S.turned = nil
    end
    -- the damage dealers she stays near: not the mages, and not the Bard, who walks from song spot to song spot
    if S == nil or S.foe ~= fid or H.flat(tp, S.tp) >= R.STAND_REPICK or H.flat(fp, S.fp) >= R.STAND_REPICK or (S.g ~= nil and not R.walkable(mob, S.g)) then
        local A = HEALAXIS[fid]
        if A ~= nil and H.flat(tp, A.tp) < R.STAND_REPICK and H.flat(fp, A.fp) < R.STAND_REPICK then
            fp, tp = A.fp, A.tp
        else
            HEALAXIS[fid] = { tp = { x = tp.x, z = tp.z }, fp = { x = fp.x, z = fp.z } }
        end
        local dds, zone = {}, try(function() return mob:getZoneID() end)
        for _, e in ipairs(H.party(mob)) do
            if idOf(e) ~= idOf(mob) and try(function() return e:isAlive() end) == true and try(function() return e:getZoneID() end) == zone and not H.CASTER_JOBS[try(function() return e:getMainJob() end)] and try(function() return e:getMainJob() end) ~= 10 then
                local pe = ST.pose(e)
                if pe ~= nil and H.flat(pe, fp) <= R.SONG_GROUP then dds[#dds + 1] = { x = pe.x, z = pe.z } end
            end
        end
        -- (12/09 test 3: the mages bunched on a cave wall) a goal is first tried only where a straight line from where she stands is open: the hop that moves a stalled walk goes
        -- straight, so a goal past a wall left her against it. When no such spot exists she takes the old choice (the path finder may still go round a corner).
        local function pick(ok) return R.prefer(mob, ok, function(o) return ST.healerSpotFor(fp, tp, a.slot, dds, o, a.yalms, a.apart, a.side, a.sideSign) end) end
        local g, why = pick(function(p) return R.spotOk(mob, p, fp) and R.openFromMe(mob, me, p) end)
        if g == nil then g, why = pick(function(p) return R.spotOk(mob, p, fp) end) end
        -- (tunnels) nothing around the ideal spot: closer on the same line, or back along the way the party came
        if g == nil and why == 'none reachable' then
            local want = ST.healerSpot(fp, tp, a.slot, a.yalms, a.apart, a.side, a.sideSign)
            local f = want ~= nil and R.fixSpot(mob, foe, want) or nil
            if f ~= nil and f.fixed then g, why = { x = f.x, z = f.z }, 'fallback' end
        end
        S = { foe = fid, tp = { x = tp.x, z = tp.z }, fp = { x = fp.x, z = fp.z }, g = g, why = why, logged = S and S.logged or nil }
        HEALSPOT[id] = S
        if g == nil and why == 'none reachable' then logOnce(S, mob, 'no reachable healer spot behind the damage dealers (cramped area): she stays where she is') end
        if why == 'fallback' then logOnce(S, mob, string.format('healer spot blocked, using the nearest reachable one (%.1f, %.1f)', g.x, g.z)) end
        if why == 'lateral side' or why == 'tank side' then
            logOnce(S, mob, string.format('every healer spot behind the foe is blocked (wall): takes the %s of the foe at %.1f, %.1f', why, g.x, g.z))
        end
        -- (round 14: where were the foe and the tank when the healers' goal was picked?) one line per pick, so a goal 8 yd from the damage dealers can be explained
        if g ~= nil then
            pcall(function()
                print(string.format('[gown] %s healer spot: foe %.0f,%.0f tank %.0f,%.0f (%s) -> goal %.0f,%.0f (%s, behind %.1f)', tostring(try(function() return mob:getName() end) or idOf(mob)),
                    fp.x, fp.z, tp.x, tp.z, tostring(try(function() return H.tankOf(mob):getName() end) or 'owner'), g.x, g.z, tostring(why or 'behind_dds'), a.yalms or ST.HEALER_BEHIND_FOE))
            end)
        end
    end
    if S.g == nil then return nil end
    if H.flat(me, S.g) <= (a.tolerance or 1.5) then return nil end
    return S.g
end

function R.backlineGoal(mob, foe, a)
    local g = R.softSpot(mob, foe, (R.backlineSpot(mob, foe, a)))
    if g == nil then return nil end
    local me = STm().pose(mob)
    if me == nil then return nil end
    if H.flat(me, g) <= (a.tolerance or 1.5) then return nil end           -- inside the tolerance: no walking
    return g
end

-- ("she needs to be behind the mages for more range") the mage jobs of her party, alive, in her zone, the human player included as a
-- reference point only (she never moves the player). Her spot: ST.behindMagesPoint. No mage: the older backline spot.
local BM_SPOT = keep('rows.BM_SPOT')       -- [mate id] = { x, z, foe }: the spot behind the mages she keeps while it is still good
function R.behindMagesGoal(mob, foe, a)
    local ST = STm()
    if ST == nil or foe == nil then return nil end
    a = a or {}
    local fp, me = ST.pose(foe), ST.pose(mob)
    if fp == nil or me == nil then return nil end
    local mages, zone = {}, try(function() return mob:getZoneID() end)
    for _, e in ipairs(H.party(mob)) do
        if e ~= mob and H.CASTER_JOBS[try(function() return e:getMainJob() end)] and try(function() return e:isAlive() end) == true and try(function() return e:getZoneID() end) == zone then
            local p = ST.pose(e)
            if p ~= nil then mages[#mages + 1] = { x = p.x, z = p.z } end
        end
    end

    if #mages == 0 then return R.backlineGoal(mob, foe, a) end
    local g = ST.behindMagesPoint(fp, mages, a.yalms, a.reach)
    if g == nil then return nil end
    local reach = a.reach or ST.BEHIND_REACH
    -- (BRD_cone) the spot behind the mages is in the foe's front cone whenever the mages are: take the point nearest to it that still reaches every mage and
    -- is outside the cone, or at the cone's edge when no such point exists (ST.conePick)
    local ex
    g, ex = ST.conePick(fp, g, mages, reach)
    -- (BRD_bounce) the spot is kept while it is still good: same foe, every mage inside reach + 1 (below the 9 yalm song gate) and no more than 3 units worse in
    -- the cone than the new pick. The mages move a yard at a time and the pick is a search, so without this the goal jumped 6 to 8 times with the foe and tank still.
    local fid, me0 = idOf(foe) or 0, idOf(mob)
    local old = BM_SPOT[me0]
    if old ~= nil and old.foe == fid then
        local worst = 0
        for _, m in ipairs(mages) do worst = math.max(worst, H.flat(old, m)) end
        if worst <= reach + 1 and ST.coneExposure(fp, old) <= ex + 3 and H.flat(old, fp) >= 4 then g = { x = old.x, z = old.z } end
    end

    g = R.softSpot(mob, foe, g, function(q)       -- (squad memory) only where every mage still hears her
        for _, m in ipairs(mages) do if H.flat(q, m) > reach then return false end end
        return true
    end)
    BM_SPOT[me0] = { x = g.x, z = g.z, foe = fid }
    if H.flat(me, g) <= (a.tolerance or 1.5) then return nil end
    -- already in song reach of EVERY mage (the song gate is the same reach: gown_common runSong refuses a group song beyond it, so no slack here), not in front of
    -- them and no worse in the cone than the spot: stay (the mages shift a yard at a time as they cast; chasing the ideal point was 4 to 6 walks a minute)
    local farthest, cx, cz = 0, 0, 0
    for _, m in ipairs(mages) do
        farthest = math.max(farthest, H.flat(me, m))
        cx, cz = cx + m.x, cz + m.z
    end
    cx, cz = cx / #mages, cz / #mages
    local dc = H.flat(fp, { x = cx, z = cz })
    if dc > 0.5 and farthest <= reach and ST.coneExposure(fp, me) <= ex + 0.5
        and ((me.x - fp.x) * (cx - fp.x) + (me.z - fp.z) * (cz - fp.z)) / dc >= dc - 0.5 then return nil end
    return g
end

-- backline_reach { n | key + default }: her backline spot is within n yalms (default 8, the song reach she keeps) of every engaged fighter (not a
-- caster, not her). False when she has no backline spot (no foe on the tank, no tank, ...). The Bard's line row needs it; move_tank needs it false.
R.conditions.backline_reach = {
    valid = function(a) return first(function() return optNum(a, 'n') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end,
                                     function() return optNum(a, 'depth') end, function() return optNum(a, 'spacing') end) end,
    fn = function(mob, ctx, a, row)
        if ctx.isPlayer then return false end
        local g = R.backlineSpot(mob, R.foeOf(mob, ctx), a)
        if g == nil then return false end
        local n = a.n or H.opt(mob, row, a.key or 'n', a.default or 8)
        for _, e in ipairs(H.party(mob)) do
            if e ~= mob and not H.CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() and try(function() return e:isEngaged() end) == true then
                local p = STm().pose(e)
                if p ~= nil and H.flat(p, g) > n then return false end
            end
        end

        return true
    end,
}

R.actions = {
    -- vocab: song. Sing it (the U1 queue, reach and gap rules). target self = everyone in reach, ally_caster = the casters only.
    song = {
        targets = { self = true, ally_caster = true },
        valid = function(a) return first(function() return needStr(a, 'song') end, function() return optNum(a, 'gap') end) end,
        build = function(row, spec, target)
            row.song = spec.action.args.song
            row.casters = target.casters or nil
            row.gap = spec.action.args.gap
        end,
    },
    -- NEW (vocab has move_* ids; this is the one primitive that replaces them): stand
    stand = {
        targets = { ally_tank = true, ally_healer = true, ally_caster = true, foe = true, ally_foe_target = true },
        valid = function(a)
            -- (placement) the numbers are dropdown values: yalms 0.5 to 20 in 0.5 steps (never beyond weapon or song reach), apart 1 to 5; anchor and next_to are names
            local ST0 = STm()
            if ST0 ~= nil then
                local bf, bwhy = first(function() return optStr(a, 'anchor') end, function() return optStr(a, 'next_to') end, function() return optStr(a, 'spot') end,
                                       function() return optNum(a, 'apart') end, function() return optNum(a, 'spacing') end)
                if bf then return bf, bwhy end
                local nf, nwhy = ST0.checkNumbers(a)
                if nf then return nf, nwhy end
            end

            if a.angle == 'behind_mages' then
                return first(function() return optNum(a, 'yalms') end, function() return optNum(a, 'reach') end, function() return optNum(a, 'tolerance') end)
            end
            if a.angle == 'behind_dds' then
                return first(function() return optNum(a, 'yalms') end, function() return optNum(a, 'apart') end, function() return optNum(a, 'side') end,
                             function() return optNum(a, 'slot') end, function() return optNum(a, 'sideSign') end, function() return optNum(a, 'tolerance') end)
            end
            if a.angle == 'backline' then
                return first(function() return optNum(a, 'depth') end, function() return optNum(a, 'spacing') end, function() return optNum(a, 'tolerance') end,
                             function() return optNum(a, 'side') end, function() return optNum(a, 'sideSign') end)
            end
            if a.angle == 'cover' then
                return first(function() return optNum(a, 'reach') end, function() return optNum(a, 'behind') end, function() return optNum(a, 'clear') end)
            end
            if a.angle ~= 'band' and a.angle ~= 'fighters' and type(a.angle) ~= 'number' then
                local ST = STm()
                local named = type(a.angle) == 'string' and (a.angle == 'any_side' or (ST ~= nil and ST.ANGLES[a.angle] ~= nil))
                if not named then
                    return 'angle', "angle must be a number of degrees (0 front, 180 behind), a name (front, behind, flank_left, flank_right, rear_left, rear_right, any_side), 'band' or 'backline'"
                end
            end

            if a.facing ~= nil and not STAND_FACING[a.facing] then return 'facing', 'facing must be rotation, from_foe or toward_target' end
            if a.phase ~= nil and a.phase ~= 0 and a.phase ~= 1 and a.phase ~= 2 then return 'phase', 'phase must be 0, 1 or 2' end
            return first(function() return optNum(a, 'yalms') end, function() return optNum(a, 'tolerance') end, function() return optNum(a, 'reach') end,
                         function() return optNum(a, 'repick') end, function() return optNum(a, 'arrive') end, function() return optNum(a, 'turn') end,
                         function() return optNum(a, 'sep') end, function() return optBool(a, 'stable') end, function() return optBool(a, 'axis') end,
                         function() return optNum(a, 'radius') end, function() return optNum(a, 'margin') end)
        end,
        build = function(row, spec)
            local a, rule = spec.action.args, spec.target.rule
            row.relative = true      -- a stand is relative to the foe or an ally: it overrides the Squads camp hold while it passes
            -- the line names its anchor: the geometry is measured from it, the row target is only who the condition is about
            if a.anchor ~= nil and STm() ~= nil and STm().ANCHORS[a.anchor] ~= nil then rule = STm().ANCHORS[a.anchor] end
            -- `phase`: the Bard's trip phase this walk belongs to (2 = the Minuet trip), set when the row's conditions pass, like begin_trip
            if a.phase ~= nil then row.onPass = function(mob) if H.phase(mob) ~= a.phase then H.setPhase(mob, a.phase) end end end
            if a.angle == 'fighters' and a.radius ~= nil then
                -- (range aware) the middle of the fighters, inside `radius` (minus `margin`) of every one of them: a roll (8), an Indi bubble (6), an -ra spell (10)
                local key = R.standKey(spec.id, function(mob, foe) return H.GOAL.area_spot(mob, foe, a) end)
                row.move = key
            elseif rule == 'ally_tank' and a.angle == 180 and a.facing == nil then
                row.move, row.arg = 'near_tank', a.yalms
            elseif rule == 'ally_caster' and a.angle == 'band' then
                row.move = 'near_healer'
            elseif rule == 'ally_tank' and a.angle == 'fighters' then
                row.move = 'song_spot'          -- (round 8b) the middle of the fighters (the tank and the damage dealers), 5 yalms from the foe at least
            elseif a.angle == 'behind_mages' then
                -- behind the mages on the line from the foe: R.behindMagesGoal; the mages' positions move, so no sticky spot (row.exact, tolerance in the goal)
                local key = R.standKey(spec.id, function(mob, foe) return R.behindMagesGoal(mob, foe, a) end)
                row.move, row.exact = key, true
            elseif a.angle == 'behind_dds' then
                -- the healers' spot behind the damage dealers (R.healerGoal): sticky, the walker must not keep an older spot (row.exact)
                local key = R.standKey(spec.id, function(mob, foe) return R.healerGoal(mob, foe, a) end)
                row.move, row.exact = key, true
            elseif a.angle == 'backline' then
                -- the backline line: her own slot spot, already sticky; the walker must not keep an older spot (row.exact)
                local key = R.standKey(spec.id, function(mob, foe) return R.backlineGoal(mob, foe, a) end)
                row.move, row.exact = key, true
            elseif a.angle == 'cover' then
                -- (live 12/14) the foe on a caster: behind the tank (R.coverRowGoal); row.cover replaces the hidden rule for her
                local key = R.standKey(spec.id, function(mob, foe) return R.coverRowGoal(mob, foe, a, row) end)
                row.move, row.cover = key, true
            else
                local key = R.standKey(spec.id, function(mob, foe) return R.standGoal(mob, foe, rule, a, row) end)
                row.move = key
                -- a melee stand (reach / stable) keeps its own spot and arrival (the walker's 5 yalm keep and 1.5 arrival would undo them) and re-paths
                -- at half a yalm (the navguard keeps a path whose goal moved under 1.5)
                if a.reach ~= nil or a.stable == true or a.axis == true then row.exact, row.arrive, row.repath = true, a.arrive or R.STAND_ARRIVE, 0.5 end
            end
        end,
    },
    -- vocab: wait. Do nothing this tick; later rows wait too (one action at a time).
    wait = { targets = { self = true }, build = function(row) row.run = function() return true end end },
    -- NEW: begin_trip. Start the Ballad trip and stand in the Ballad band of the casters. The phase entry (0 -> 1) is this action's own, run when the
    -- row's conditions pass (the U1 move_healer row did it inside its test; the timestamp is only stamped when the trip really starts).
    begin_trip = {
        targets = { ally_caster = true },
        build = function(row)
            row.move = 'near_healer'
            row.onPass = function(mob) if H.phase(mob) ~= 1 then H.setPhase(mob, 1) end end
        end,
    },
    -- NEW: end_trip. The Ballad trip is over: back to phase 0 (the tank). It acts on nothing, so later rows still run.
    end_trip = { targets = { self = true }, build = function(row) row.run = function(mob)
        if H.phase(mob) == 2 then mob:setLocalVar('GOWN_TRIPQ', os.time() + R.FIGHTER_REST) end
        H.setPhase(mob, 0)
        return false
    end end },
    -- vocab: family (the best of a family). Cast the first unlocked spell of `spells` on herself; `mark` is a local var stamped when it was cast.
    family = {
        targets = { self = true },
        valid = function(a)
            if type(a.spells) ~= 'table' or #a.spells == 0 then return 'spells', 'spells must be a non-empty list' end
            for _, n in ipairs(a.spells) do
                if type(n) ~= 'string' then return 'spells', 'spells must be spell names' end
                -- (guard) a family is cast on herself: it must name spells the engine knows, and never Raise (Raise needs a dead player)
                local key = H.norm(n) or n:upper()
                if type(H.SPELL) == 'table' and H.SPELL[key] == nil then return 'spells', 'unknown spell ' .. n end
                if type(key) == 'string' and key:sub(1, 5) == 'RAISE' then return 'spells', 'Raise cannot be a self-cast family' end
            end

            return optStr(a, 'mark')
        end,
        build = function(row, spec)
            local a = spec.action.args
            row.run = function(mob)
                for _, name in ipairs(a.spells) do
                    if H.unlocked(mob, 'spell', name) then
                        local ok = H.castSpell(mob, name, mob)
                        if ok and a.mark then mob:setLocalVar(a.mark, os.time()) end
                        return ok
                    end
                end

                return false
            end
        end,
    },
}

-----------------------------------
-- NEW actions (vocabulary core, 2026-11-22): hold, burst. Both run inside a row, so every effect names its row id.
-----------------------------------
-- hold { scope = 'offense', seconds, reason, away, away_key }: hold back what pulls hate. It never stops melee swings or healing.
--   offense      every spell, ability and weapon skill aimed at a foe (what the shared opening hold and back off always did)
--   heavy        weapon skills, spells and big hate abilities (enmity table CE+VE of 1000 or more) at a foe
--   casts        spells at a foe
--   weapon_skill weapon skills only
--   all          everything except heals and rescue (songs and buffs wait too)
-- It holds while the row passes; `seconds` keeps it going that long after the row last passed (back off for N s). `away` yalms = also walk away
-- from the foe (setting `away_key`, default 0 = stay). The weapon skills the trust AI fires by itself at TP are held too, through the engine gate
-- (H.gateSet, tools/engine/trust_ai) when xi_map.exe carries the patch; without it the hold only shapes the selection and every row-driven action.
local HOLDLOG = keep('rows.HOLDLOG')
local function noteHold(mob, row, scope, why)
    local id = mob:getID()
    local L = HOLDLOG[id]
    if L == nil then L = {} HOLDLOG[id] = L end
    local last = L[row.id]
    local t = os.time()
    L[row.id] = t
    if last == nil or t - last > 2 then
        -- the shared hate rows (opening, back off) are the engine's own gate: their episodes are debug lines; any other hold row is a real
        -- action of a visible line and is said at the default level (one line per episode, not per tick)
        local say = row.shared and H.dbg or H.say
        say(string.format('%s holds %s: %s (row %s)', try(function() return mob:getPacketName() end) or '?', scope, why, row.id))
    end
end

function R.forgetHolds(id) HOLDLOG[id] = nil end

R.actions.hold = {
    targets = { self = true },
    valid = function(a)
        if a.scope ~= nil and (type(a.scope) ~= 'string' or H.HOLD_SCOPE[a.scope] == nil) then
            return 'scope', 'scope must be offense, heavy, casts, weapon_skill or all'
        end

        return first(function() return optNum(a, 'seconds') end, function() return optStr(a, 'reason') end, function() return optNum(a, 'away') end,
            function() return optStr(a, 'away_key') end)
    end,
    build = function(row, spec)
        local a = spec.action.args
        local scope = a.scope or 'offense'
        local code = H.HOLD_SCOPE[scope]
        row.holds = scope
        row.run = function(mob, ctx)
            ctx.holds = ctx.holds or {}
            ctx.holds[code] = true
            if code == 1 or code == 5 then ctx.noOffense = true end
            local why = (a.reason or 'hold') .. ': ' .. tostring(ctx.hateWhy or scope)
            ctx.why = why
            if a.seconds ~= nil and a.seconds > 0 then
                mob:setLocalVar('GOWN_HOLDT', os.time() + a.seconds)
                mob:setLocalVar('GOWN_HOLDS', code)
            end

            noteHold(mob, row, scope, why)
            local away = a.away or (a.away_key and H.opt(mob, row, a.away_key, 0)) or 0
            if away > 0 and ctx.foe ~= nil and not ctx.isPlayer then
                return H.runMove(mob, { id = row.id, move = 'keep_from_foe', arg = away }, ctx.foe)
            end

            return false
        end
    end,
}

-- follow { yalms }: FOLLOW THE MASTER (movement is gambit lines; the controller follows the master only when a line says so). While the row
-- passes she walks with her master to `yalms` (0.5 to 20, the controller's TRUST_DISTANCE, written through the one guarded writer H.setMod: a value
-- Squads or the controller set is never overwritten) and her stand hold is let go. When no follow line passes the engine gives the distance back
-- (her default follow distance, H.followDefault). The row never ends the tick: later lines still run. A mate only, never the human player.
R.actions.follow = {
    targets = { self = true },
    valid = function(a)
        local ST0 = STm()
        if a.yalms ~= nil and (type(a.yalms) ~= 'number' or (ST0 ~= nil and not ST0.stepOk(a.yalms, ST0.YALMS_MIN, ST0.YALMS_MAX, ST0.YALMS_STEP))) then
            return 'yalms', 'yalms must be 0.5 to 20 in steps of 0.5'
        end
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.moves = true
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local yalms = a.yalms or 6
            if mob:getLocalVar('GOWN_HELD') == 1 then H.releaseMove(mob) end
            local td = xi ~= nil and xi.mobMod ~= nil and xi.mobMod.TRUST_DISTANCE or nil
            if td == nil then return false end
            if mob:getLocalVar('GOWN_FOLLOW') ~= 1 then
                if H.setMod(mob, td, yalms) then mob:setLocalVar('GOWN_FOLLOW', 1) end
            end

            mob:setLocalVar('GOWN_FOLLOWT', os.time())
            return false
        end
    end,
}

-- when no follow line passes any more the distance the controller had is given back (called once a tick from the engine pass)
function R.followEnded(mob)
    if mob:getLocalVar('GOWN_FOLLOW') == 1 then
        mob:setLocalVar('GOWN_FOLLOW', 0)
        pcall(function() H.followDefault(mob) end)      -- (B4) back to her default follow distance, not the stock one
    end
end

H.followEnded = R.followEnded

-- engage, the damage dealer's assist (owned melee mates never swung because no line engaged). NOT registered under
-- R.actions: the tanks (PLD_vocab, NIN_vocab) keep their own `engage` (the opening steps), and a Core id would shadow them. A job hands this one
-- to R.tiers as its overlay: R.tiers(data, { actions = { engage = R.assistEngage } }). Engage the row's target (foe_of_tank or foe), once: when
-- she is already engaged on it the row passes nothing (returns false) and the stand and ability lines below run. It is offense (the shared
-- opening hold and back off gate it, like a weapon skill). A mate only: never the human player, never on a party member.
R.assistEngage = {
    targets = { foe = true, foe_of_tank = true },
    build = function(row, spec, target)
        row.offensive = true
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            local f = target.who(mob, ctx, ctx.foe)
            if not liveFoe(f) or H.isPC(f) then return false end
            if type(H.busy) == 'function' and H.busy(mob) == true then return false end
            local cur = try(function() return mob:getTarget() end)
            if try(function() return mob:isEngaged() end) == true and cur ~= nil and idOf(cur) == idOf(f) then return false end
            if H.engage(mob, f) ~= true then return false end
            H.say(string.format('%s engages %s (row %s)', tostring(try(function() return mob:getPacketName() end) or '?'),
                tostring(try(function() return f:getPacketName() end) or '?'), row.id))
            return true
        end
    end,
}

-- burst { element, fallback, cap = 3, min = 1, hate = true, amount, margin, pct }: cast the best nuke tier of the family at the foe. The tier is the
-- highest she has unlocked at her REAL level (H.unlocked over the generated spell table: Tier III from the level that gives it, Tier II or I
-- until then), never above `cap`. With hate on (default) each tier is checked with hate_safe (hateAfter) from the top: the first tier that
-- keeps her short of the holder is cast; none = wait this tick (a lower tier when she is gaining hate, the full tier again when the tank
-- recovers). element = 'weakness' reads the foe's weakness where the server exposes it (HT.weakness: NEEDS REAL ENGINE VERIFICATION), else `fallback`.
-- The timing to the party's TP and the skillchain window is the row's own conditions (party_tp, chain_window), the hate gate is here.
local ROMAN = { 'I', 'II', 'III', 'IV', 'V', 'VI' }
function R.tierName(family, n) return n == 1 and family or (family .. '_' .. ROMAN[n]) end

-- the unlocked tier names of a family, highest first, between min and cap: { { name, n }, ... }
function R.spellTiers(mob, family, cap, min)
    local out = {}
    for n = math.min(cap or 3, #ROMAN), math.max(min or 1, 1), -1 do
        local name = R.tierName(family, n)
        if H.SPELL[name] ~= nil and H.unlocked(mob, 'spell', name) then out[#out + 1] = { name = name, n = n } end
    end

    return out
end

local BURST_SLACK = 500      -- ms a burst spell must be done before the window shuts

-- the burst spells of the formed chain that she has learned and that can finish in time, best first: the foe's weakness, the higher tier, the element
-- the foe takes more of, the stronger spell (the dearer one: Blizzard II over Water II on Distortion), the chain's element order
local function chainChoices(mob, foe, cap, min)
    local SCm = foe ~= nil and try(function() return require('modules/custom/lua/gambitsrevamped/gown_sc') end) or nil
    if SCm == nil then return {} end
    local families, left = SCm.burstNow(foe)
    if families == nil then return {} end
    local HT = HTm()
    local weak = HT ~= nil and HT.weakness(foe) or nil
    local out = {}
    for order, family in ipairs(families) do
        for _, t in ipairs(R.spellTiers(mob, family, cap, min)) do
            local ms = H.SPELL[t.name][3]
            if type(ms) == 'number' and ms + BURST_SLACK <= left * 1000 then
                out[#out + 1] = { name = t.name, n = t.n, weak = weak == family, taken = HT ~= nil and HT.taken(foe, family) or 0,
                                  mp = H.SPELL[t.name][2], order = order }
            end
        end
    end

    table.sort(out, function(x, y)
        if x.weak ~= y.weak then return x.weak end
        if x.n ~= y.n then return x.n > y.n end
        if x.taken ~= y.taken then return x.taken > y.taken end
        if x.mp ~= y.mp then return x.mp > y.mp end
        return x.order < y.order
    end)
    return out
end

-- burst_open: a formed chain is on the foe and one of her spells can still burst it. Each formed chain she looks at goes to the log once.
R.conditions.burst_open = { fn = function(mob, ctx)
    local choices = chainChoices(mob, ctx.foe, 3, 1)
    local SCm = ctx.foe ~= nil and H.chainSay ~= nil and try(function() return require('modules/custom/lua/gambitsrevamped/gown_sc') end) or nil
    local st = SCm ~= nil and SCm.read(ctx.foe) or nil
    if st ~= nil and st.formed then
        H.chainSay(mob, string.format('sees %s on the foe: %s', tostring(SCm.propName(st.chain)),
            #choices > 0 and ('best burst ' .. choices[1].name) or 'nothing of hers can burst it in the time left'))
        local mp, mx = try(function() return mob:getMP() end), try(function() return mob:getMaxMP() end)
        if mp ~= nil and mx ~= nil and mx > 0 and mp * 4 < mx then H.chainSay(mob, 'is under 25% MP for the burst') end
    end

    return #choices > 0
end }

-- burst_pending: keep the cast free for the burst: a weapon skill has opened (a close may follow), or a burst is open now. An ordinary nuke that
-- starts here is still going out when the chain forms, or lands off-element inside the window.
R.conditions.burst_pending = { fn = function(mob, ctx)
    local SCm = ctx.foe ~= nil and try(function() return require('modules/custom/lua/gambitsrevamped/gown_sc') end) or nil
    local st = SCm ~= nil and SCm.read(ctx.foe) or nil
    if st == nil or not st.present then return false end
    if not st.formed then return st.left > 0 end
    return R.conditions.burst_open.fn(mob, ctx)
end }

local BURSTLOG = keep('rows.BURSTLOG')
R.actions.burst = {
    targets = { foe = true, foe_party_target = true },
    valid = function(a)
        if type(a.element) ~= 'string' or a.element == '' then return 'element', "element must be a spell family (THUNDER, BLIZZARD, ...), 'weakness' or 'chain'" end
        return first(function() return optStr(a, 'fallback') end, function() return optNum(a, 'cap') end, function() return optNum(a, 'min') end,
            function() return optBool(a, 'hate') end, function() return optNum(a, 'amount') end, function() return optNum(a, 'margin') end,
            function() return optNum(a, 'pct') end)
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.heavy = true
        row.run = function(mob, ctx)
            local foe = ctx.foe
            if foe == nil then return false end
            local family = a.element:upper()
            local cap = H.opt(mob, row, 'cap', a.cap or 3)
            local tiers
            if family == 'CHAIN' then
                -- only the chain that really formed: no fallback element, and Elemental Seal is kept for Sleep
                if H.hasEffect(mob, 'ELEMENTAL_SEAL') then
                    if H.chainSay ~= nil then H.chainSay(mob, 'skips the burst: Elemental Seal is up (kept for Sleep)') end
                    return false
                end
                -- somebody else must be holding the foe: nobody, or herself, and she does not add damage
                local holder = idOf(try(function() return foe:getTarget() end))
                if holder == nil or holder == idOf(mob) then
                    if H.chainSay ~= nil then H.chainSay(mob, 'skips the burst: ' .. (holder == nil and 'nobody holds the foe' or 'the foe is on her')) end
                    return false
                end
                tiers = chainChoices(mob, foe, cap, a.min or 1)
            else
                if family == 'WEAKNESS' then
                    local HT = HTm()
                    family = (HT ~= nil and HT.weakness(foe)) or (a.fallback and a.fallback:upper())
                end

                if family == nil then return false end
                tiers = R.spellTiers(mob, family, cap, a.min or 1)
            end

            if #tiers == 0 then return false end
            local gate = a.hate ~= false
            local HT, _, st
            if gate then HT, _, st = hate(mob, ctx) end
            local lvl = try(function() return mob:getMainLvl() end) or 1
            for _, t in ipairs(tiers) do
                local ok = true
                if gate and st ~= nil and st.ok then
                    ok = HT.safe(foe, H.real(mob), 'damage', a.amount or (lvl * 2 * t.n), nil, { margin = a.margin, pct = a.pct }) == true
                end

                if ok then
                    if BURSTLOG[mob:getID()] ~= t.name then
                        BURSTLOG[mob:getID()] = t.name
                        H.dbg(string.format('%s burst tier: %s (row %s)', tostring(mob:getPacketName()), t.name, row.id))
                    end

                    -- a chain burst tries the next choice when this one is refused (MP, recast)
                    local cast, why = H.castSpell(mob, t.name, foe)
                    if cast == true then return true end
                    if a.element:upper() ~= 'CHAIN' then return false end
                    if H.chainSay ~= nil then H.chainSay(mob, string.format('cannot burst %s: %s', t.name, tostring(why))) end
                elseif a.element:upper() == 'CHAIN' and H.chainSay ~= nil then
                    H.chainSay(mob, string.format('will not burst %s: it could pull the foe to her', t.name))
                end
            end

            if BURSTLOG[mob:getID()] ~= 'wait' then
                BURSTLOG[mob:getID()] = 'wait'
                H.dbg(string.format('%s burst waits: no tier keeps her under the holder (row %s)', tostring(mob:getPacketName()), row.id))
            end

            return false
        end
    end,
}

-----------------------------------
-- FOOD as a gambit line: food is eaten when a fight starts, not at spawn. The engine's hidden shared food row is gone; every job's rows carry the visible line eat_food:
--   target self, when { camping_or_fight, food_worn_off }, action eat_food
-- food_worn_off: she has no FOOD effect (the primary test) AND the last meal's own duration has run out (the safeguard when the effect read is
-- unreliable: she never eats twice inside one food's duration, across fights and across a recall). The meal time is kept per mate (the master's
-- id + her name, so a recalled mate is the same mate) and on the entity (GOWN_FOOD_UNTIL).
-- eat_food: the food gown_food_data offers for her job (role) and level that fits the party's foe (H.bestFood; row setting power, 0 = by level),
-- eaten with the item's own effect call (H.eat). A mate only: never the human player.
-----------------------------------
local MEALS = keep('rows.MEALS')
R.MEALS = MEALS
local function mealKey(mob)
    local me = H.real(mob)
    local m = try(function() return me:getMaster() end)
    return tostring(idOf(m) or 0) .. ':' .. tostring(try(function() return me:getPacketName() end) or idOf(me) or '?')
end

-- The second return distinguishes a real zero from unreadable state.
-- Gambits uses os.time; Squads writes its booking with GetSystemTime.
function R.foodTimerLeft(mob)
    local t, e = os.time(), H.real(mob)
    local due = try(function() return e:getLocalVar('GOWN_FOOD_UNTIL') end)
    local sid = try(function() return e:getLocalVar('SQUAD_FOOD_ID') end)
    local stockUntil = try(function() return e:getLocalVar('SQUAD_FOOD_UNTIL') end)
    if type(due) ~= 'number' or type(sid) ~= 'number' or type(stockUntil) ~= 'number' then
        return 0, false
    end
    local left = math.max(0, due - t)
    local m = MEALS[mealKey(mob)]
    if m ~= nil and m.untilT > t then left = math.max(left, m.untilT - t) end
    -- A stock booking Gambits wrote itself (H.bookMeal records it in GOWN_FOOD_SU) is on the GetSystemTime clock; the meal's own
    -- os.time timer above already covers it, and mixing the two clocks kept a finished meal alive. Only a stock-made booking counts here.
    local ours = try(function() return e:getLocalVar('GOWN_FOOD_SU') end)
    if (sid ~= 0 or stockUntil ~= 0) and not (type(ours) == 'number' and ours ~= 0 and ours == stockUntil) then
        local nowStock = try(function() return GetSystemTime() end)
        if type(nowStock) ~= 'number' then return left, false end
        left = math.max(left, stockUntil - nowStock)
    end
    return left, true
end

local function mealDue(mob, ctx)
    if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) or not H.foodEffectAbsent(H.real(mob)) then return false end
    local left, known = R.foodTimerLeft(mob)
    return known and left == 0
end

R.conditions.food_worn_off = { fn = mealDue }

R.actions.eat_food = {
    targets = { self = true },
    build = function(row)
        row.run = function(mob, ctx)
            if ctx.townQuiet or not mealDue(mob, ctx) then return false end
            local p0 = H.opt(mob, row, 'power', 0) or 0
            local foe = R.foeOf(mob, ctx)
            if foe ~= nil and not H.isFoe(foe) then foe = nil end          -- an NPC or an ally is not a foe to judge
            local best = H.bestFood(mob, foe, p0 > 0 and p0 or nil)
            -- Recheck at dispatch even for a user-edited row without food_worn_off.
            if best == nil or not mealDue(mob, ctx) or not H.eat(mob, best, true) then return false end
            local t = os.time()
            local untilT = t + (tonumber(best[3]) or 1800)
            mob:setLocalVar('GOWN_FOOD_UNTIL', untilT)
            MEALS[mealKey(mob)] = { food = best[1], untilT = untilT }
            mob:setLocalVar('GOWN_ACT', t)                                -- a real action: it ends the tick like a cast
            local who = tostring(try(function() return mob:getPacketName() end) or '?')
            H.say(string.format('%s eats %s (row %s, %d s)', who, tostring(best[2]), row.id, untilT - t))
            H.tellOwner(mob, string.format('%s eats %s', who, H.foodDisplay(best)))
            return true
        end
    end,
}
-- (0.1.3) eat_food_due was a private copy in G2_kit.lua and RDM_vocab.lua: eat_food behind a food_worn_off test, which eat_food already makes (mealDue,
-- twice). The shipped rows use eat_food; the old name stays an alias so a saved rule edit that names it still builds.
R.actions.eat_food_due = R.actions.eat_food

-----------------------------------
-- ITEM USE ("A mage can have Use: Potion as a gambit"). The action use_item { item = 'POTION' } makes an owned MATE drink
-- or use one of the items below on HERSELF (items are self only). A mate has no inventory, so the item is taken from the MASTER's (the player's) inventory:
--   * the master has none -> the line does not fire (nothing is consumed) and the window shows 'needs: Potion in your inventory' (row.needs)
--   * the effect is the item's own: the server's items/<script>.lua onItemCheck / onItemUse are run on her (so the HP / MP amounts, ITEM_POWER and the
--     status removal are exactly what the real item does, and so is its message). Only if that script cannot be loaded does a built-in copy of the same
--     numbers run (same values as scripts/items/*.lua, 2026-11).
--   * the item animation and the 'uses <item>' line are shown with the same injectActionPacket call Squads' food uses (squad.lua showEating).
--   * a short lock per mate and item (R.ITEM_LOCK, 60 s, like the game's item lock) so she cannot chain-drink; nothing is used when it would do nothing
--     (full HP for a Potion, no Silence for Echo Drops, ...), when she is down, asleep, stunned or mid cast.
-- The human player is never made to use an item here (his own items stay his: the engine never acts for the player).
-- Restock talk: when the party enters a town and a used item is running low, ONE mate says so through the Squad Speaker (condition items_short, topic restock).
-----------------------------------
R.ITEM_LOCK = 60          -- seconds between two uses of one item by one mate
R.ITEM_SHORT = 6          -- fewer than this many of an item PER MATE that has an ON line for it counts as running low
R.RESTOCK_AWAY = 60       -- seconds out of town before a new town visit counts (zoning between town areas stays one visit)
R.RESTOCK_COOL = 120      -- and never twice inside this many seconds
-- key = the action's item argument. id = item id, script = scripts/items/<script>.lua, anim = item_usable.animation, kind = what it needs to be useful
R.ITEMS = {
    POTION     = { id = 4112, name = 'Potion', plural = 'Potions', script = 'potion', anim = 30, kind = 'hp', hp = 50 },
    HI_POTION  = { id = 4116, name = 'Hi-Potion', plural = 'Hi-Potions', script = 'hi-potion', anim = 31, kind = 'hp', hp = 100 },
    X_POTION   = { id = 4120, name = 'X-Potion', plural = 'X-Potions', script = 'x-potion', anim = 31, kind = 'hp', hp = 150 },
    ETHER      = { id = 4128, name = 'Ether', plural = 'Ethers', script = 'ether', anim = 32, kind = 'mp', mp = 20 },
    HI_ETHER   = { id = 4132, name = 'Hi-Ether', plural = 'Hi-Ethers', script = 'hi-ether', anim = 33, kind = 'mp', mp = 50 },
    ELIXIR     = { id = 4145, name = 'Elixir', plural = 'Elixirs', script = 'elixir', anim = 34, kind = 'both' },
    REMEDY     = { id = 4155, name = 'Remedy', plural = 'Remedies', script = 'remedy', anim = 7, kind = 'status',
                   effects = { 'SILENCE', 'BLINDNESS', 'POISON', 'PARALYSIS', 'DISEASE' } },
    ECHO_DROPS = { id = 4151, name = 'Echo Drops', plural = 'Echo Drops', script = 'flask_of_echo_drops', anim = 4, kind = 'status', effects = { 'SILENCE' } },
    ANTIDOTE   = { id = 4148, name = 'Antidote', plural = 'Antidotes', script = 'antidote', anim = 1, kind = 'status', effects = { 'POISON' } },
    EYE_DROPS  = { id = 4150, name = 'Eye Drops', plural = 'Eye Drops', script = 'flask_of_eye_drops', anim = 3, kind = 'status', effects = { 'BLINDNESS' } },
    HOLY_WATER = { id = 4154, name = 'Holy Water', plural = 'Holy Water', script = 'flask_of_holy_water', anim = 7, kind = 'status',
                   effects = { 'CURSE_I', 'CURSE_II', 'BANE', 'DOOM' } },
}
R.ITEM_ORDER = { 'POTION', 'HI_POTION', 'X_POTION', 'ETHER', 'HI_ETHER', 'ELIXIR', 'REMEDY', 'ECHO_DROPS', 'ANTIDOTE', 'EYE_DROPS', 'HOLY_WATER' }

local function itemPower()
    local v = try(function() return xi.settings.main.ITEM_POWER end)
    return tonumber(v) or 1
end

-- how many the master carries (inventory)
function R.itemCount(master, id)
    if master == nil then return 0 end
    local n = try(function() return master:getItemCount(id) end)
    if type(n) == 'number' then return n end
    return try(function() return master:hasItem(id) end) == true and 1 or 0
end

local function itemScript(it)
    if it.loaded == nil then
        local ok, mod = pcall(require, 'scripts/items/' .. it.script)
        it.loaded = (ok and type(mod) == 'table' and type(mod.onItemUse) == 'function') and mod or false
    end

    return it.loaded or nil
end

-- the built-in copy of the item's effect (same numbers as the item script), used only when the script cannot be loaded
local function itemFallback(me, it)
    local p = itemPower()
    if it.kind == 'hp' then
        me:addHP(it.hp * p)
    elseif it.kind == 'mp' then
        me:addMP(it.mp * p)
    elseif it.kind == 'both' then
        me:addHP(me:getMaxHP() * 0.25)
        me:addMP(me:getMaxMP() * 0.25)
    else
        for _, e in ipairs(it.effects) do
            local id = xi.effect ~= nil and xi.effect[e] or nil
            if id ~= nil and try(function() return me:hasStatusEffect(id) end) == true then
                if e ~= 'DISEASE' or math.random(1, 2) == 1 then me:delStatusEffect(id) end
            end
        end
    end
end

-- would the item do something for her right now?
local function itemUseful(me, it)
    if it.kind == 'hp' then return (try(function() return me:getHP() < me:getMaxHP() end)) == true end
    local mpOk = (try(function() return me:getMaxMP() > 0 and me:getMP() < me:getMaxMP() end)) == true
    if it.kind == 'mp' then return mpOk end
    if it.kind == 'both' then return mpOk or (try(function() return me:getHP() < me:getMaxHP() end)) == true end
    for _, e in ipairs(it.effects) do
        if H.hasEffect(me, e) == true then return true end
    end

    return false
end

-- 'needs: Potion in your inventory': the item name when the master has none, else nil
function R.itemNeeds(mob, key)
    local it = R.ITEMS[key]
    local master = it ~= nil and try(function() return H.real(mob):getMaster() end) or nil
    if it == nil or master == nil then return nil end
    return R.itemCount(master, it.id) < 1 and it.name or nil
end

-- one use. Returns true when it was used, else false and the reason (stock | busy | down | lock | useless | player | nomaster | error)
function R.mateUseItem(mob, key, rowId)
    local it = R.ITEMS[key]
    if it == nil or H.isPC(mob) then return false, 'player' end
    local me = H.real(mob)
    local master = try(function() return me:getMaster() end)
    if master == nil then return false, 'nomaster' end
    local t = os.time()
    local lockVar = 'GOWN_IT_' .. tostring(it.id)
    local last = tonumber(try(function() return me:getLocalVar(lockVar) end)) or 0
    if last ~= 0 and t - last < R.ITEM_LOCK then return false, 'lock' end
    if (try(function() return H.busy(me) end)) == true then return false, 'busy' end
    if (try(function() return H.incapacitated(me) end)) == true then return false, 'down' end
    if (try(function() return me:getHP() end) or 0) <= 0 then return false, 'down' end
    if not itemUseful(me, it) then return false, 'useless' end
    local script = itemScript(it)
    if script ~= nil and type(script.onItemCheck) == 'function' then
        local r = try(function() return script.onItemCheck(me, nil, me) end)
        if r ~= nil and r ~= 0 then return false, 'useless' end
    end

    -- take one from the master's inventory; nothing happens without it
    if R.itemCount(master, it.id) < 1 then return false, 'stock' end
    if try(function() return master:delItem(it.id, 1) end) ~= true then return false, 'stock' end
    me:setLocalVar(lockVar, t)
    pcall(function() me:injectActionPacket(me:getID(), 5, it.anim, 0, 0, 28, it.id, it.id) end)      -- 'uses <item>' with the item animation (as Squads' food)
    local ok = false
    if script ~= nil then
        ok = pcall(function() script.onItemUse(me, me, nil, nil) end)
    end

    if not ok then ok = pcall(itemFallback, me, it) end
    if not ok then
        pcall(function() master:addItem(it.id, 1) end)                      -- the effect failed: give the item back
        me:setLocalVar(lockVar, 0)
        return false, 'error'
    end

    me:setLocalVar('GOWN_ACT', t)                                          -- a real action: it ends the tick like a cast
    H.say(string.format('%s uses %s (row %s)', tostring(try(function() return me:getPacketName() end) or '?'), it.name, tostring(rowId)))
    return true
end

-- the conditions of the item lines: about HERSELF only, in the Core so every job has them (a job pack's own hp_below / mp_below / has_status are private to
-- the pack and not every job has them). self_hp_below / self_mp_below { n | key, default }: her HP / MP percent is under n (a row setting `key`, else
-- default). self_has_status { effect }: she carries the effect. All false for the human player and for a mate with no MP.
local function limitOf(mob, row, a, def)
    if type(a.n) == 'number' then return a.n end
    if a.key ~= nil then return H.opt(mob, row, a.key, a.default or def) or def end
    return a.default or def
end

local limitArgs = function(a) return first(function() return optNum(a, 'n') end, function() return optStr(a, 'key') end, function() return optNum(a, 'default') end) end
R.conditions.self_hp_below = { valid = limitArgs, fn = function(mob, ctx, a, row)
    if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
    local pp = try(function() return mob:getHPP() end)
    return pp ~= nil and pp > 0 and pp < limitOf(mob, row, a, 30)
end }
R.conditions.self_mp_below = { valid = limitArgs, fn = function(mob, ctx, a, row)
    if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
    if (try(function() return mob:getMaxMP() end) or 0) <= 0 then return false end
    local pp = try(function() return mob:getMPP() end)
    return pp ~= nil and pp < limitOf(mob, row, a, 30)
end }
R.conditions.self_has_status = {
    valid = function(a) return needStr(a, 'effect') end,
    fn = function(mob, ctx, a)
        if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
        return H.hasEffect(mob, a.effect) == true
    end,
}

R.actions.use_item = {
    targets = { self = true },
    valid = function(a)
        if type(a.item) ~= 'string' or R.ITEMS[a.item:upper()] == nil then
            return 'item', 'item must be one of ' .. table.concat(R.ITEM_ORDER, ', ')
        end
    end,
    build = function(row, spec)
        local key = spec.action.args.item:upper()
        row.itemKey = key
        row.needs = function(mob) return R.itemNeeds(mob, key) end
        row.run = function(mob, ctx)
            if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
            return R.mateUseItem(mob, key, row.id) == true
        end
    end,
}

-----------------------------------
-- the town restock line: when the party ENTERS a town (in_town turns true) and at least one ON use_item line of an owned mate has too
-- little stock in the master's inventory (fewer than R.ITEM_SHORT per mate that uses it), ONE mate (the first whose speech is on) says what is short
-- through the Squad Speaker (topic restock, gown_speak.lua). Once per town visit: the visit is over after R.RESTOCK_AWAY seconds out of town (zoning from
-- one town area to the next stays the same visit), and never twice within R.RESTOCK_COOL seconds. Speech off for every mate = silent.
-----------------------------------
local RESTOCK = keep('rows.RESTOCK')      -- [master id] = { said, seen (last tick in town), at (last time said), tick }
R.RESTOCK = RESTOCK

-- { [item key] = number of fresh mates of this master with an ON line for it }, and the mates { slot, mate }
local function itemUses(master)
    local uses, mates = {}, {}
    local mid, t = idOf(master), os.time()
    for id, cur in pairs(H.current or {}) do
        local c = cur.ctx
        if c ~= nil and c.master ~= nil and idOf(c.master) == mid and c.now ~= nil and t - c.now <= 3 and cur.rows ~= nil then
            mates[#mates + 1] = { slot = c.slot, id = id }
            local seen = {}
            for _, row in ipairs(cur.rows) do
                if row.itemKey ~= nil and not seen[row.itemKey] and H.rowOn ~= nil and H.rowOn(c.master, c.slot, row) then
                    seen[row.itemKey] = true
                    uses[row.itemKey] = (uses[row.itemKey] or 0) + 1
                end
            end
        end
    end

    table.sort(mates, function(a, b) return tostring(a.slot) < tostring(b.slot) end)
    return uses, mates
end

-- the items running low: { { key, name, plural, have, need } ... }, worst first
function R.itemsShort(master)
    local uses = itemUses(master)
    local out = {}
    for _, key in ipairs(R.ITEM_ORDER) do
        local n = uses[key]
        if n ~= nil then
            local it = R.ITEMS[key]
            local have, need = R.itemCount(master, it.id), R.ITEM_SHORT * n
            if have < need then out[#out + 1] = { key = key, name = it.name, plural = it.plural, have = have, need = need } end
        end
    end

    table.sort(out, function(a, b) return (a.need - a.have) > (b.need - b.have) end)
    return out
end

function R.restockText(list)
    local names = {}
    for i = 1, math.min(2, #list) do names[#names + 1] = list[i].plural end
    local text = table.concat(names, ' and ')
    if #list > 2 then text = text .. ' and more' end
    return text
end

local function speaker_()
    local ok, m = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_speak')
    return ok and type(m) == 'table' and m or nil
end

R.conditions.items_short = {
    fn = function(mob, ctx)
        local SPK = speaker_()
        if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) or SPK == nil then return false end
        local master = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
        if master == nil or not H.inTown(mob) then return false end
        local t, mid = os.time(), idOf(master) or 0
        local st = RESTOCK[mid]
        if st == nil then st = { said = false, seen = 0, at = -1000000, tick = 0 } RESTOCK[mid] = st end
        if st.tick ~= t then
            if st.seen ~= 0 and t - st.seen >= R.RESTOCK_AWAY then st.said = false end     -- a new visit
            st.seen, st.tick = t, t
        end

        if st.said or t - st.at < R.RESTOCK_COOL then return false end
        -- the speaker: the first mate (by slot) whose speech is on and whose restock topic is not muted
        local _, mates = itemUses(master)
        local speaker = nil
        for _, m in ipairs(mates) do
            if SPK.enabled(master, m.slot) and not SPK.muted(master, m.slot, 'restock') then speaker = m break end
        end

        local me = ctx ~= nil and ctx.slot or nil
        if speaker == nil or tostring(speaker.slot) ~= tostring(me) then return false end
        local short = R.itemsShort(master)
        if #short == 0 then return false end
        local atItems = {}
        for i = 1, math.min(2, #short) do atItems[#atItems + 1] = short[i].name end     -- the item names the line names (auto-translate, gown_at.lua)
        ctx.speakFacts = { items = R.restockText(short), atItems = atItems }
        return true
    end,
}

-- the line was said: this visit is done
function R.restockSaid(mob, ctx)
    local master = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
    local st = master ~= nil and RESTOCK[idOf(master) or 0] or nil
    if st == nil then return end
    st.said, st.at = true, os.time()
end

-----------------------------------
-- the Speech tab's four conditions (read only; the conditions of the speech rows in gown_speak.lua). Every one is false for the human player.
--   my_status { effect }   I carry the effect (THIRD_EYE)         my_mp_under { pct }   my MP percent is under pct (a mate with no MP never)
--   my_hp_under { pct }    my HP percent is under pct              foe_named { name }    the party's foe has this name (case, spaces and _ ignored)
-----------------------------------
local function squash(v) return (tostring(v or ''):lower():gsub('[%s_]+', '')) end

R.conditions.my_status = {
    valid = function(a) if type(a.effect) ~= 'string' then return 'effect', 'effect must be a status name such as THIRD_EYE' end end,
    fn = function(mob, ctx, a)
        if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
        return H.hasEffect(mob, a.effect) == true
    end,
}

R.conditions.my_mp_under = {
    valid = function(a) if type(a.pct) ~= 'number' then return 'pct', 'pct must be a number' end end,
    fn = function(mob, ctx, a)
        if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
        if (try(function() return mob:getMaxMP() end) or 0) <= 0 then return false end
        local pp = try(function() return mob:getMPP() end)
        return pp ~= nil and pp < a.pct
    end,
}

R.conditions.my_hp_under = {
    valid = function(a) if type(a.pct) ~= 'number' then return 'pct', 'pct must be a number' end end,
    fn = function(mob, ctx, a)
        if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
        local pp = try(function() return mob:getHPP() end)
        return pp ~= nil and pp > 0 and pp < a.pct
    end,
}

R.conditions.foe_named = {
    valid = function(a) if type(a.name) ~= 'string' then return 'name', 'name must be text' end end,
    fn = function(mob, ctx, a)
        if (ctx ~= nil and ctx.isPlayer) or H.isPC(mob) then return false end
        local foe = R.foeOf(mob, ctx)
        if foe == nil or not liveFoe(foe) then return false end
        return squash(try(function() return foe:getName() end)) == squash(a.name)
    end,
}

-----------------------------------
-- say { topic, template?, foe?, cooldown? }: the Squad Speaker (docs/SQUAD_SPEAKER.md, gown_speak.lua). The MATE says one short in-character line
-- in party chat, chosen from the hand-written templates of her job and the topic. It is never the tick's action (the row returns false, so every
-- row after it still runs), it never speaks for the human player, and it says nothing unless this row is ON and the mate's speech switch is ON
-- (`!gown speak <slot> on`). The gates (episode, topic cooldown, 8 s per mate, 3 lines a minute per squad, 80 characters) live in gown_speak.lua.
-----------------------------------
local okSpk, SPK = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_speak')
if not okSpk then SPK = nil end
R.actions.say = {
    targets = { self = true, ally_tank = true, ally_healer = true, foe = true, ally_foe_target = true, master = true },
    valid = function(a)
        local topics = SPK ~= nil and SPK.TOPIC_SET or { callout = true, warning = true, low_mp = true, low_hp = true, encounter = true, finish = true, restock = true }
        if type(a.topic) ~= 'string' or not topics[a.topic] then
            return 'topic', 'topic must be one of callout, warning, low_mp, low_hp, encounter, finish, restock'
        end

        return first(function() return optStr(a, 'template') end, function() return optStr(a, 'foe') end, function() return optNum(a, 'cooldown') end)
    end,
    build = function(row, spec)
        local a = spec.action.args
        row.speaks = a.topic
        row.run = function(mob, ctx)
            if SPK == nil or ctx.isPlayer or H.isPC(mob) then return false end
            return SPK.say(mob, ctx, row, a, H, R)
        end
    end,
}

-----------------------------------
-- ws_no_aoe: the setting line 'Weapon skills: no area-of-effect'. While it is ON (default) she never uses an area weapon skill:
-- the weapon skill actions skip those (H.weaponSkill) and the trust AI's own choice is narrowed to a non-area one (H.noAoeOn). Never acts
-- (returns false, so no row after it waits); switched OFF, the next tick gives her all her weapon skills back. Mates only.
-----------------------------------
R.actions.ws_no_aoe = {
    targets = { self = true },
    valid = function() return nil end,
    build = function(row)
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            H.noAoeOn(mob)
            return false
        end
    end,
}

-----------------------------------
-- sc_partner: the setting line 'Skillchain with partner'. While it is ON the two damage dealers Gambits runs pick their weapon skills as a PAIR
-- (the strongest chain both know, H.pairPick) and the opener waits for the closer's TP. Never acts, like ws_no_aoe. Mates only.
-----------------------------------
-- With `aim = '<chain>'` (the line 'Aim the skillchain at Fragmentation') it also stamps the chain the pair should make (GOWN_AIM, read by
-- H.PAIR in gown_common.lua): the utility weapon skills that form it (Tachi: Hobaku, Shadowstitch) are offered, and that chain wins over a
-- stronger one. Both mates need the line; with it off (or stale after 4 s) the pair is the strongest chain, as before.
local function aimId(a)
    local okS, SC = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
    if not okS or type(SC) ~= 'table' or SC.data == nil then return nil end
    for pid, name in pairs(SC.data.props) do
        if name == a.aim then return pid end
    end

    return nil
end

R.actions.sc_partner = {
    targets = { self = true },
    valid = function(a)
        if a.aim ~= nil and aimId(a) == nil then return 'aim', 'aim must be a skillchain such as fragmentation' end
        return nil
    end,
    build = function(row, spec)
        local a = spec.action.args or {}
        row.run = function(mob, ctx)
            if ctx.isPlayer or H.isPC(mob) then return false end
            mob:setLocalVar('GOWN_PAIR', os.time())
            if a.aim ~= nil then
                mob:setLocalVar('GOWN_AIM', aimId(a) or 0)
                mob:setLocalVar('GOWN_AIMT', os.time())
            end

            return false
        end
    end,
}

-----------------------------------
-- ta_opening { window = 10, key }: the Thief's opening Trick Attack is still due or in flight ("the individual Trick Attack is done
-- at the BEGINNING of the fight with the THF behind the TANK"). True while the fight on this foe is at most `window` seconds old (setting `key`,
-- default window) and her first Trick Attack of the fight has not landed: it is ready and not used yet, or it is up (the hit has not landed). Once it
-- landed, went on recast without being seen, or the window passed, it is false for the rest of that fight and her rear spot takes over.
-----------------------------------
local TAOPEN = keep('rows.TAOPEN')
R.TAOPEN_GAP = 5
R.TA_LEVEL = 30      -- Trick Attack from the level it is learned; below it no row walks, holds or waits for it
R.conditions.ta_opening = {
    valid = function(a) return first(function() return optNum(a, 'window') end, function() return optStr(a, 'key') end) end,
    fn = function(mob, ctx, a, row)
        local foe = R.foeOf(mob, ctx)
        local id, t = mob:getID(), os.time()
        -- (positioning) the opener is ONCE PER FIGHT: the record survives a change of foe while the fight goes on, and ends only when there has been no live foe
        -- for R.TAOPEN_GAP seconds (the fight is over). It used to restart on every new foe id, so a second mob in the pull sent her behind the tank again.
        if not liveFoe(foe) then
            local s0 = TAOPEN[id]
            if s0 ~= nil then
                s0.gone = s0.gone or t
                if t - s0.gone > R.TAOPEN_GAP then TAOPEN[id] = nil end
            end

            return false
        end

        local fid = idOf(foe)
        local s = TAOPEN[id]
        if s == nil then
            s = { foe = fid, t = t, up = false, done = false }
            TAOPEN[id] = s
        end

        s.gone, s.foe = nil, fid

        if s.done then return false end
        if (try(function() return mob:getMainLvl() end) or 1) < R.TA_LEVEL then s.done = true return false end      -- (audit item) no opening Trick Attack before it is learned
        local win = H.opt(mob, row, a.key or 'window', a.window or 10) or 10
        if H.hasEffect(mob, 'TRICK_ATTACK') == true then
            s.up = true
            return t - s.t <= win
        end

        if s.up or t - s.t > win then s.done = true return false end
        if type(H.abilityReady) == 'function' and H.abilityReady(mob, ctx, 'TRICK_ATTACK') == false then s.done = true return false end
        return true
    end,
}
R.TAOPEN = TAOPEN

-----------------------------------
-- tank_swung: the tank has really started the fight. True once the tank (the party leader when no other tank) is engaged on THIS foe and has been for
-- `secs` seconds (default R.TANK_SWING 5: a few melee rounds landed), or the foe is already fighting the tank (its target is the tank) for that long.
-- Sneak Attack and Trick Attack of the Thief wait for it, so the opener never goes before the tank has hit ("did not wait for the actual attack").
-----------------------------------
local TKSWING = keep('rows.TKSWING')
R.TANK_SWING = 5
R.conditions.tank_swung = {
    valid = function(a) return optNum(a, 'secs') end,
    fn = function(mob, ctx, a)
        local foe = R.foeOf(mob, ctx)
        if not liveFoe(foe) then TKSWING[mob:getID()] = nil return false end
        local tank = R.who(mob, ctx, 'tank')
        if tank == nil or idOf(tank) == idOf(mob) then return true end            -- she is the tank herself: nothing to wait for
        local fid = idOf(foe)
        local engaged = try(function() return tank:isEngaged() end) == true
        local ttid = try(function() local t = tank:getTarget() return t ~= nil and idOf(t) or nil end)
        local ftid = try(function() local t = foe:getTarget() return t ~= nil and idOf(t) or nil end)
        local fighting = engaged and (ttid == fid or ftid == idOf(tank))
        local id = mob:getID()
        local s = TKSWING[id]
        if not fighting then TKSWING[id] = nil return false end
        if s == nil or s.foe ~= fid then s = { foe = fid, t = os.time() } TKSWING[id] = s end
        return os.time() - s.t >= (tonumber(a.secs) or R.TANK_SWING)
    end,
}
R.TKSWING = TKSWING

-- tank_engaged: the tank (the party leader when there is no tank job) is engaged. The melee mates engage only after it: with the leader still standing by, the stock
-- controller keeps a mate that engaged early (the own-movement hold cannot take: SQUAD_IDLE lets an engaged mate disengage while her master is not engaged),
-- so the SAM stood where the stock follow left him.
R.conditions.tank_engaged = {
    fn = function(mob, ctx)
        local tank = R.who(mob, ctx, 'tank')
        if tank == nil or idOf(tank) == idOf(H.real(mob)) then return true end
        return try(function() return tank:isEngaged() end) == true
    end,
}

-----------------------------------
-- build
-----------------------------------
local function refuse(spec, what, id)
    local rid = tostring(spec and spec.id)
    print(string.format('[gown-error] cmd=rows slot=- row=%s reason=unknown_%s:%s', rid, what, tostring(id)))
    H.say(string.format('error: row %s: unknown %s id %s (row refused; the vocabulary is in gown_rows.lua)', rid, what, tostring(id)))
    return nil, string.format('unknown %s id %s', what, tostring(id))
end

local function refuseBadArgs(spec, id, field, why)
    local rid = tostring(spec and spec.id)
    print(string.format('[gown-error] cmd=rows slot=- row=%s reason=bad_args:%s.%s', rid, tostring(id), tostring(field)))
    H.say(string.format('error: row %s: %s: %s (row refused)', rid, tostring(id), tostring(why)))
    return nil, why
end

local function refuseArgs(spec, what, id, why)
    local rid = tostring(spec and spec.id)
    print(string.format('[gown-error] cmd=rows slot=- row=%s reason=bad_%s:%s', rid, what, tostring(id)))
    H.say(string.format('error: row %s: %s %s: %s (row refused)', rid, what, tostring(id), tostring(why)))
    return nil, why
end

-- one data row -> the engine row, or nil plus the reason (logged)
-- A job may carry vocabulary of its own that differs from another job's under the SAME id (a `use_ability` that acts on the foe next to one that
-- acts on herself). While that job's rows are built (R.tiers(data, vocab)) its overlay is looked up first; everything else is the shared registry.
-- The overlay only ever holds ids the core itself does not define (R.coreIds), so the core's words are never shadowed.
local function lookup(kind, id)
    local o = R.overlay ~= nil and R.overlay[kind] or nil
    if o ~= nil and o[id] ~= nil then return o[id] end
    return R[kind][id]
end

-- the ids the core defined before any job registered its own (snapshot at the end of this file, before any job registers its own)
function R.coreIds()
    if R._core == nil then
        R._core = {}
        for _, kind in ipairs({ 'targets', 'actions', 'conditions' }) do
            R._core[kind] = {}
            for id in pairs(R[kind]) do R._core[kind][id] = true end
        end
    end

    return R._core
end

-----------------------------------
-- MOVEMENT IS PART OF THE ACTION. A row may carry ONE optional `pos` next to its action:
--   pos = { spot = <kind>, yalms, reach, tolerance, apart, side, timeout, cooldown, fallback = 'act' | 'skip' }
-- When the row's condition passes she is first moved to the spot (the same walk machinery as a stand row), the action waits until she is there (or
-- `timeout` s have gone: then `fallback`), and then it runs. gambits_own.lua (runMoveAct) does the waiting and the walking; this file only checks the
-- data and turns it into a goal function (H.GOAL['pos_<id>']). The spot kinds reuse the stand geometry; a goal of nil means "already in position".
-----------------------------------
R.POS_ORDER = { 'stay', 'follow', 'foe_back', 'foe_side', 'tank_side', 'tank_back', 'backline', 'within_reach_of_group', 'reach_of_target', 'song_back' }
R.POS_SPOTS = { stay = true, follow = true, foe_back = true, foe_side = true, tank_side = true, tank_back = true, backline = true, within_reach_of_group = true, reach_of_target = true, song_back = true }
R.POS_WORDS = { stay = 'stay where she stands', follow = 'follow at a distance', foe_back = 'behind the foe', foe_side = 'beside the foe', tank_side = 'beside the tank', tank_back = 'behind the tank', backline = 'in the backline',
                within_reach_of_group = 'within reach of the group', reach_of_target = 'within reach of the target', song_back = 'in song reach of the most members, tank first' }
R.POS_DEFAULT = { timeout = 8, cooldown = 6, fallback = 'act' }

-- the one validation of a `pos` table: field, why (nil when fine). The editor and gown_rules.lua share it.
function R.posValid(p)
    if type(p) ~= 'table' then return 'pos', 'pos must be a table' end
    if R.POS_SPOTS[p.spot] ~= true then return 'spot', 'spot must be stay, follow, foe_back, foe_side, tank_side, tank_back, backline, within_reach_of_group, reach_of_target or song_back' end
    local ranges = { yalms = { 0.5, 20 }, reach = { 0.5, 25 }, tolerance = { 0, 5 }, apart = { 1, 5 }, side = { -90, 90 }, timeout = { 1, 30 }, cooldown = { 0, 60 } }
    for k, r in pairs(ranges) do
        local v = p[k]
        if v ~= nil and (type(v) ~= 'number' or v ~= v or v < r[1] or v > r[2]) then return k, string.format('%s must be a number from %s to %s', k, tostring(r[1]), tostring(r[2])) end
    end

    if p.fallback ~= nil and p.fallback ~= 'act' and p.fallback ~= 'skip' then return 'fallback', "fallback must be 'act' or 'skip'" end
    return nil
end

-- 'Move first: behind the foe' (what the window shows on the action half of the row); Stay and Follow are the movement itself, not a walk first
function R.posText(p)
    if type(p) ~= 'table' or R.POS_WORDS[p.spot] == nil then return nil end
    if p.spot == 'stay' then return 'Stay: she stands still' end
    if p.spot == 'follow' then return p.yalms ~= nil and string.format('Follow at %s yd', tostring(p.yalms)) or 'Follow at her default distance' end
    return 'Move first: ' .. R.POS_WORDS[p.spot]
end

-- song_back: the Bard's spot on the party axis (foe -> tank), opposite the damage dealers, beyond the healers, inside song reach of everyone (gown_stand.lua
-- ST.bardBack). Members: the living mates and the player in her zone within R.SONG_GROUP of the foe; casters are the healers' line (H.CASTER_JOBS), the rest
-- are fighters. nil = in position, or nothing to measure (no foe, no tank, nobody else).
R.SONG_GROUP = 30      -- (the true song radius is 26, so members up to 30 from the foe are the Bard's group)
R.SONG_REPICK_WALK = 6
R.SONG_SETTLE = 6      -- seconds from the start of the fight the Bard waits for the party to reach its stand goals before she latches a song spot
R.SONG_REAR = 6        -- a member this many yd farther back than at the pick re-picks the spot
R.SONG_DWELL = 4       -- a song spot is kept at least this many seconds (re-picked early only for a new foe or a blocked spot)
R.SONG_SWITCH = 1.5    -- a switch between two song spots (March to Ballad) is walked only when they are farther apart than this
R.SONG_REPICK, R.SONG_ARRIVE, R.SONG_NEAR = 2, 1.5, 1.5      -- (round 2) NEAR was 2.5: a spot level with the healers, 2 yalms short of the goal, counted as arrived
R.SONG_EXACT = 0.8    -- this close to the spot she is on it, whatever a song from here would reach
local SONGBACK = keep('rows.SONGBACK')      -- [mate id] = { foe, all = spot reaching everyone, c = Ballad spot, m = March/Minuet spot }; a spot = { g, at, settled, walking }
function R.songBackGoal(mob, foe, p)
    local ST = STm()
    if ST == nil or foe == nil then return nil end
    local fp, me = ST.pose(foe), ST.pose(mob)
    local tp = R.tankPose(mob, foe)
    if fp == nil or me == nil or tp == nil then return nil end
    local fighters, casters = {}, {}
    local zone = try(function() return mob:getZoneID() end)
    for _, e in ipairs(H.party(mob)) do
        if idOf(e) ~= idOf(mob) and try(function() return e:isAlive() end) == true and try(function() return e:getZoneID() end) == zone then
            local pe = ST.pose(e)
            local job = try(function() return e:getMainJob() end)
            if pe ~= nil and H.flat(pe, fp) <= R.SONG_GROUP and job ~= 10 then
                if H.CASTER_JOBS[job] then casters[#casters + 1] = { x = pe.x, z = pe.z }
                elseif H.flat(pe, tp) >= 0.3 then fighters[#fighters + 1] = { x = pe.x, z = pe.z } end
            end
        end
    end

    if #fighters == 0 and #casters == 0 then return nil end
    -- (positioning, the owner's live test: she traced back and forth after the BLM and never stopped to sing) the goal is STABLE. The spot is worked out from a SNAPSHOT of
    -- the foe, the tank and the others; it is worked out again only when one of them has moved more than R.SONG_REPICK yalms from that snapshot (or the foe
    -- changed). Within R.SONG_ARRIVE yalms of the goal she has arrived and does not move at all; a new goal less than R.SONG_NEAR yalms from where she
    -- stands is not walked to (the healers shuffle a yard at a time as they cast).
    local id, fid = mob:getID(), idOf(foe)
    local targets = { tp }
    for _, q in ipairs(fighters) do targets[#targets + 1] = q end
    for _, q in ipairs(casters) do targets[#targets + 1] = q end
    local reachR = p.reach or H.songRange()      -- the true radius of a squad Bard's song (H.SONG_RADIUS 26) less a margin; every mate under the extended buff range
    local key = p.cover == 'casters' and 'c' or (p.cover == 'fighters' and 'f' or 'm')
    -- at the retail radius each song has its own spot: it must reach only the group it is for
    local avoid = {}
    if reachR < ST.BARD_SPLIT and p.cover ~= nil then
        local group = p.cover == 'casters' and casters or fighters
        if #group == 0 and p.cover == 'casters' then return nil end
        targets = {}
        for _, q in ipairs(group) do targets[#targets + 1] = q end
        if p.cover == 'fighters' then targets[#targets + 1] = tp end
        for _, q in ipairs(p.cover == 'casters' and fighters or casters) do avoid[#avoid + 1] = q end
        if p.cover == 'casters' then avoid[#avoid + 1] = tp end
    end
    -- how many of the other group a song from g would also reach
    local function heard(g)
        local n = 0
        for _, q in ipairs(avoid) do if H.flat(g, q) <= reachR + H.SONG_MARGIN then n = n + 1 end end
        return n
    end
    -- a spot in plain sight of the foe; when there is none (tunnels) any walkable one, which the walk then pulls in (R.fixSpot)
    local function reached(g)
        local n = 0
        for _, q in ipairs(targets) do if H.flat(g, q) <= reachR then n = n + 1 end end
        return n
    end
    local function asGood(new, old) return reached(new) >= reached(old) and heard(new) <= heard(old) end      -- (squad memory) the songs reach the same people
    local function best(ok) return R.prefer(mob, ok, function(f) return ST.bardBack(fp, tp, fighters, casters, nil, reachR, f, p.cover) end, asGood) end
    local function pick()
        local g, info = best(function(q) return R.spotOk(mob, q, fp) end)
        if g ~= nil then return g, info end
        return best(function(q) return R.walkable(mob, q) end)
    end
    local SB = SONGBACK[id]
    if SB == nil or SB.foe ~= fid then SB = { foe = fid } SONGBACK[id] = SB end
    -- (round 16: she re-picked the song spot six times in 13 s) ONE spot serves all songs while it reaches everyone: the latch is per Bard and fight, not per song. A spot is kept until the foe
    -- changes, it is blocked, or (after R.SONG_DWELL seconds) a target has left the song radius of it; the others moving about changes nothing.
    local S = SB.all or SB[key]
    local stale = S == nil
    -- (round 19 live: she picked her spot at the recall, with the party still bunched near the owner, and never moved again) no spot is latched while the party is still on its way:
    -- a mate with a stand goal (the fresh SPOTLOG of her walk) farther from it than her arrival radius means "not settled"; that holds for at most R.SONG_SETTLE seconds from the
    -- start of the fight (GOWN_FIGHT0). The spot is then picked ONCE and latched. A member who has gone more than R.SONG_REAR yd farther back than the party was at the pick re-picks it.
    local nowT = os.time()
    local fightAge = nowT - (mob:getLocalVar('GOWN_FIGHT0') or 0)
    if (mob:getLocalVar('GOWN_FIGHT0') or 0) == 0 then fightAge = 999 end
    local unsettled = false
    for _, e in ipairs(H.party(mob)) do
        if idOf(e) ~= idOf(mob) and not H.isPC(e) then
            local g = H.SPOTLOG ~= nil and H.SPOTLOG[idOf(e)] or nil
            local pe = ST.pose(e)
            if g ~= nil and pe ~= nil and nowT - g.t <= 3 and H.flat(pe, g) > (H.nonMelee(e) and H.ARRIVE_CASTER or 1.5) then unsettled = true break end
        end
    end
    local waiting = unsettled and fightAge < R.SONG_SETTLE
    -- while she waits she sings from where she is; far out of reach (the radius + R.SONG_REAR) she first walks toward the spot of this moment (not latched). Between the
    -- two she neither walks nor starts the song (GOWN_SWAIT_<spot>, read by the song itself): it would miss whoever stands just out of reach
    local function waitGoal()
        local short = 0
        for _, q in ipairs(targets) do
            local d = H.flat(me, q)
            if d > reachR + R.SONG_REAR then return (pick()) end
            if d > H.SONG_RADIUS then short = nowT end
        end
        mob:setLocalVar('GOWN_SWAIT_' .. key, short)
        return nil
    end
    local rearNow = 0
    do
        local d = H.flat(fp, tp)
        if d > 0.01 then
            local ux, uz = (tp.x - fp.x) / d, (tp.z - fp.z) / d
            for _, q in ipairs(targets) do rearNow = math.max(rearNow, -((q.x - fp.x) * ux + (q.z - fp.z) * uz)) end
        end
    end
    if S ~= nil and S.provisional then
        if not waiting then stale = true else return waitGoal() end
    elseif S ~= nil and S.g ~= nil then
        if not R.walkable(mob, S.g) then
            stale = true
        elseif nowT - S.at >= R.SONG_DWELL then
            for _, q in ipairs(targets) do
                if H.flat(S.g, q) > reachR then stale = true break end
            end
            if S.rear ~= nil and rearNow - S.rear > R.SONG_REAR then stale = true end
            -- (owner, live: Ballad reached the damage dealers) a spot latched while they stood elsewhere is given up when a cleaner one exists
            if not stale and nowT - (S.looked or 0) >= R.SONG_DWELL and heard(S.g) > 0 then
                S.looked = nowT
                local g = pick()
                if g ~= nil and heard(g) < heard(S.g) then stale = true end
            end
        end
    end
    if S == nil and waiting then
        SB.all, SB[key] = nil, { provisional = true, at = nowT }
        return waitGoal()
    end

    if stale then
        local g, info = pick()
        -- a new spot less than R.SONG_SWITCH yalms from the one she has, which still reaches everyone, is not walked to
        if g ~= nil and S ~= nil and S.g ~= nil and H.flat(g, S.g) <= R.SONG_SWITCH then
            local stays = R.walkable(mob, S.g) and heard(S.g) <= heard(g)
            for _, q in ipairs(targets) do if H.flat(S.g, q) > reachR then stays = false end end
            if stays then g = S.g end
        end
        -- a target the song of this spot would miss (retail buff range only): said once per pick
        if g ~= nil and reachR < H.SONG_ALL then
            local group = p.cover == 'casters' and casters or fighters
            local worst = 0
            for _, q in ipairs(group) do worst = math.max(worst, H.flat(g, q)) end
            if p.cover ~= 'casters' then worst = math.max(worst, H.flat(g, tp)) end
            if worst > reachR then
                pcall(function()
                    print(string.format('[gown] %s %s: %s at %.1f yd from her spot (%.1f, %.1f), out of the %.0f yd song radius', tostring(try(function() return mob:getName() end) or id),
                        p.cover == 'casters' and 'Ballad' or 'March/Minuet', p.cover == 'casters' and 'a caster' or 'a fighter', worst, g.x, g.z, reachR))
                end)
            end
        end
        S = { g = g, at = os.time(), rear = rearNow }
        if info ~= nil and info.allIn then SB.all, SB.c, SB.m = S, nil, nil else SB.all, SB[key] = nil, S end
        if g == nil and info ~= nil and info.why == 'none reachable' then
            pcall(function() print(string.format('[gown] %s no reachable song spot (cramped area): she stays where she is', tostring(try(function() return mob:getName() end) or id))) end)
        end
    end

    if S.g == nil then return nil end
    local d = H.flat(me, S.g)
    local function logWalk(what)
        -- one [gown] line per walk start and per arrival (the live log shows what she is doing)
        pcall(function()
            print(string.format('[gown] %s %s song spot (%.1f, %.1f) from (%.1f, %.1f): %.1f yalms, tank %.1f from it', tostring(try(function() return mob:getName() end) or id), what,
                S.g.x, S.g.z, me.x, me.z, d, H.flat(S.g, tp)))
        end)
    end
    -- (the walker lets a caster stop H.ARRIVE_CASTER short) a song from where she stands that misses a target the spot reaches, or lands on more of the other group
    -- than the spot does, is not arrived: she goes on to the spot itself (`out` switches the walker's arrival radius off)
    if d > R.SONG_EXACT then
        local worse = heard(me) > heard(S.g)
        for _, q in ipairs(targets) do
            if H.flat(me, q) > H.SONG_RADIUS and H.flat(S.g, q) <= H.SONG_RADIUS then worse = true break end
        end
        if worse then
            S.settled, S.walking = false, true
            return { x = S.g.x, z = S.g.z, out = true }
        end
    end
    if d <= R.SONG_ARRIVE or S.settled then
        if d <= R.SONG_ARRIVE then
            if not S.settled then logWalk('arrived at the') end
            S.settled, S.walking = true, false
        end
        if d <= R.SONG_NEAR then return nil end
    end

    if d <= R.SONG_NEAR and stale then return nil end
    S.settled = false
    -- (one line per walk) the walker already says 'walks (pos_sing_x) to x,z, N to go (row ...)'; the goal says nothing more at the start
    if not S.walking then S.walking = true end
    return S.g
end

-- the goal of a pos: { x, z } to walk to, nil when she is in position (or there is nothing to measure from)
function R.posGoal(mob, foe, p, target, rule)
    local ST = STm()
    if ST == nil then return nil end
    local spot = p.spot
    if spot == 'reach_of_target' then
        local cur = H.current ~= nil and H.current[mob:getID()] or nil
        local T = target ~= nil and target.who ~= nil and try(function() return target.who(mob, cur and cur.ctx or nil, foe) end) or nil
        if type(T) == 'table' and T.getPos == nil then T = T[1] end
        if T == nil or idOf(T) == idOf(mob) then return nil end
        local tp, me = ST.pose(T), ST.pose(mob)
        if tp == nil or me == nil then return nil end
        local hit = (foe ~= nil and idOf(T) == idOf(foe)) and R.hitbox(foe) or 0
        local reach = (p.reach or 3) + hit
        local d = H.flat(me, tp)
        if d <= reach or d < 0.1 then return nil end
        local aim = math.max(0.5, reach - (p.tolerance or 1))
        return { x = tp.x + (me.x - tp.x) / d * aim, z = tp.z + (me.z - tp.z) / d * aim }
    end

    if spot == 'song_back' then return R.songBackGoal(mob, foe, p) end
    if foe == nil then return nil end
    -- one args table per gambit: standGoal keeps its sticky spot under it (a new table each tick lost the spot, so it was picked again every tick)
    R.posArgs = R.posArgs or setmetatable({}, { __mode = 'k' })
    local function keepArgs(a)
        local kept = R.posArgs[p]
        if kept == nil or kept.angle ~= a.angle or kept.yalms ~= a.yalms then R.posArgs[p], kept = a, a end
        return kept
    end
    if spot == 'foe_back' or spot == 'foe_side' then
        local a = { angle = spot == 'foe_back' and 'behind' or 'any_side', yalms = p.yalms or 2.5, reach = p.reach, tolerance = p.tolerance and p.tolerance * 10 or nil }
        return (R.standGoal(mob, foe, 'foe', keepArgs(a)))
    elseif spot == 'tank_side' then
        return (R.standGoal(mob, foe, 'ally_tank', keepArgs({ angle = 'any_side', yalms = p.yalms or 3, facing = 'from_foe' })))
    elseif spot == 'tank_back' then
        -- noFlank: the engine flank var answers nil, which a gambit that moves first reads as "in position"
        return (R.standGoal(mob, foe, 'ally_tank', keepArgs({ angle = 'behind', yalms = p.yalms or 0.7, facing = 'from_foe', noFlank = true })))
    elseif spot == 'backline' then
        return R.backlineGoal(mob, foe, { yalms = p.yalms or 11, apart = p.apart, tolerance = p.tolerance or 1.5, side = p.side })
    elseif spot == 'within_reach_of_group' then
        local g = H.GOAL.area_spot(mob, foe, { angle = 'fighters', radius = p.reach or 8 })
        local me = ST.pose(mob)
        if g == nil or me == nil or H.flat(me, g) <= (p.tolerance or 1.5) then return nil end
        return g
    end

    return nil
end

function R.posCompile(row, spec, target)
    local p = spec.pos
    local key = 'pos_' .. spec.id
    local rule = spec.target ~= nil and spec.target.rule or 'self'
    H.GOAL[key] = function(mob, foe) return R.posGoal(mob, foe, p, target, rule) end
    row.pos = p
    row.relative = true      -- a gambit that moves first is relative to its target: it overrides the Squads camp hold while it passes
    -- reach goals follow a moving target, so the walker must not keep an older spot (exact) and re-paths at half a yalm
    row.posMove = { id = spec.id, move = key, exact = true, arrive = 0.5, repath = 0.5 }
    row.posHoldWs = spec.action ~= nil and spec.action.type == 'weapon_skill'
    -- the ENGINE mechanism that already does this walk (docs/design/MOVEMENT_IN_ACTION.md, Stock capability map): the trust controller's own SQUAD_FLANK var
    -- (1 behind the foe, 2 behind the tank: trust_controller.cpp DoCombatTick) and TRUST_DISTANCE MELEE (it closes to melee range, and the engine's weapon skill
    -- action keeps its TP until it is in weapon skill range). Where no engine mechanism exists (reach of an ally, the backline, the group) this stays nil: our walker.
    -- (B4,) movement lives in the gambit by distance: Stay (TRUST_DISTANCE NO_MOVE) and Follow (TRUST_DISTANCE = yalms, default her job's N) for as long as
    -- this gambit passes; both are written through the guarded writer and given back to her default follow row (gambits_own.lua maStockOff). No walk of ours.
    if p.spot == 'stay' or p.spot == 'follow' then row.posStock = p.spot
    elseif p.spot == 'foe_back' then row.posStock = 'flank1'
    elseif p.spot == 'tank_back' then row.posStock = 'flank2'
    elseif p.spot == 'reach_of_target' and row.posHoldWs then row.posStock = 'melee' end
end

-- A squad mate's menu offers every target with every spell and ability, a job's own action only takes the targets its job lines use. For the rest the
-- Core runs the action: the target's candidates in order, each tested by the menu's per-target conditions, the first one the game accepts wins.
R.ANY_TARGET = { self = true, ally_tank = true, ally_healer = true, ally_caster = true, ally_any = true, ally_lowest_hp = true, ally_ko = true,
                 ally_melee = true, party_area = true, foe = true, foe_party_target = true, foe_pull_target = true, foe_extra_aggro = true,
                 foe_extra_unclaimed = true }
local function needNames(single, list)
    return function(a)
        if type(a[single]) == 'string' or (list ~= nil and type(a[list]) == 'table') then return nil end
        return single, 'give ' .. single
    end
end

local TARGET_COND = {
    hp_below = function(e, a) return H.hpp(e) < (a.n or 0) end,
    mp_below = function(e, a) return H.mpp(e) <= (a.n or 0) end,
    has_status = function(e, a) return H.hasEffect(e, a.effect) == true end,
    missing_status = function(e, a) return H.hasEffect(e, a.effect) ~= true end,
}

-- a sleep line on the adds passes over a foe that is asleep already
function R.asleepSkip(rule, spell, e)
    if tostring(rule):sub(1, 9) ~= 'foe_extra' then return false end
    spell = tostring(spell)
    if spell:find('SLEEP', 1, true) == nil and spell:find('LULLABY', 1, true) == nil then return false end
    return H.hasEffect(e, 'SLEEP_I') == true or H.hasEffect(e, 'SLEEP_II') == true or H.hasEffect(e, 'LULLABY') == true
end

local function anyCandidates(mob, ctx, target, rule, args)
    if rule == 'self' then return { mob } end
    local foe = ctx ~= nil and ctx.foe or nil
    if rule == 'foe' or rule == 'foe_party_target' then return { foe } end
    if rule == 'ally_ko' then return H.koTargets(mob, ctx) end      -- (decision 4) one Raise target rule
    if rule == 'ally_any' or rule == 'ally_lowest_hp' or rule == 'party_area' or rule == 'ally_melee' then
        local out = {}
        for _, e in ipairs(H.party(mob)) do
            local here = try(function() return e:getZoneID() == mob:getZoneID() end) == true
            local alive = try(function() return e:isAlive() end) == true
            local fits = alive and (rule ~= 'ally_melee' or not H.CASTER_JOBS[e:getMainJob()])
            if here and fits then out[#out + 1] = e end
        end

        if rule ~= 'ally_any' then table.sort(out, function(x, y) return H.hpp(x) < H.hpp(y) end) end
        return out
    end

    local who = target.who(mob, ctx, foe, args or {})
    if type(who) == 'table' and who[1] ~= nil then return who end
    if type(who) == 'table' and next(who) == nil and getmetatable(who) == nil then return {} end
    return { who }
end

R.GENERIC = {
    cast_spell = { valid = needNames('spell'), use = function(mob, a, e) return H.castSpell(mob, a.spell, e) end },
    use_ability = {
        valid = needNames('ability', 'abilities'),
        use = function(mob, a, e)
            for _, name in ipairs(a.abilities or { a.ability }) do
                if not H.hasEffect(mob, name) and H.useAbility(mob, name, e) == true then
                    mob:setLocalVar('GOWN_NEXT', 0)
                    return true
                end
            end

            return false
        end,
    },
}

local function anyAction(kind, perTarget)
    local g = R.GENERIC[kind]
    return { targets = R.ANY_TARGET, valid = g.valid, build = function(row, spec, target)
        local rule, a = spec.target.rule, spec.action.args
        local function passing(mob, ctx)
            local out = {}
            for _, e in ipairs(anyCandidates(mob, ctx, target, rule, spec.target.args)) do
                local ok = not R.asleepSkip(rule, a.spell, e)
                for _, c in ipairs(perTarget) do
                    if (TARGET_COND[c.cond](e, c.args) and true or false) == c.neg then ok = false break end
                end

                if ok then out[#out + 1] = e end
            end

            return out
        end

        row.offensive = rule:sub(1, 3) == 'foe' or nil
        row.jointWhen = function(mob, ctx) return #passing(mob, ctx) > 0 end
        row.run = function(mob, ctx)
            for _, e in ipairs(passing(mob, ctx)) do
                if g.use(mob, a, e) == true then return true end
            end

            return false
        end
    end }
end

function R.build(spec)
    if type(spec) ~= 'table' or type(spec.id) ~= 'string' then
        print('[gown-error] cmd=rows slot=- row=- reason=row_without_id')
        H.say('error: a data row has no id (row refused)')
        return nil, 'no id'
    end

    local tg = spec.target or { rule = 'self' }
    local target = R.targets[tg.rule]
    if target == nil then return refuse(spec, 'target', tg.rule) end
    local act = spec.action
    if type(act) ~= 'table' then return refuse(spec, 'action', nil) end
    local action = lookup('actions', act.type)
    if action == nil then return refuse(spec, 'action', act.type) end
    -- a stand that names its own anchor (args.anchor) may sit on any row target: the target is then only who the condition is about
    local anchored = act.type == 'stand' and type(act.args) == 'table' and act.args.anchor ~= nil
    local perTarget
    -- (no job ability goes to a knocked out ally: that one stays refused)
    local koAbility = act.type == 'use_ability' and tg.rule == 'ally_ko'
    if not action.targets[tg.rule] and R.GENERIC[act.type] ~= nil and R.ANY_TARGET[tg.rule] and not koAbility then
        perTarget = {}
        action = anyAction(act.type, perTarget)
    end

    if not action.targets[tg.rule] and not anchored then return refuseArgs(spec, 'action', act.type, 'cannot act on target ' .. tostring(tg.rule)) end
    act.args = act.args or {}
    if action.valid then
        local field, why = action.valid(act.args)
        if field then return refuseBadArgs(spec, act.type, field, why) end
    end

    local conds = {}
    for _, c in ipairs(spec.when or {}) do
        local args = c.args or {}
        if perTarget ~= nil and TARGET_COND[c.cond] ~= nil then
            perTarget[#perTarget + 1] = { cond = c.cond, args = args, neg = c.neg == true }
        else
            local def = lookup('conditions', c.cond)
            if def == nil then return refuse(spec, 'condition', c.cond) end
            if def.valid then
                local field, why = def.valid(args)
                if field then return refuseBadArgs(spec, c.cond, field, why) end
            end

            conds[#conds + 1] = { fn = def.fn, args = args, neg = c.neg == true, name = c.cond }
        end
    end

    if spec.pos ~= nil then
        local pf, pwhy = R.posValid(spec.pos)
        if pf then return refuseBadArgs(spec, 'pos', pf, pwhy) end
        if R.MOVE_ACTIONS[act.type] then return refuseBadArgs(spec, 'pos', 'pos', 'a movement action carries no pos (it is the movement)') end
    end

    if R.humanViolation(spec) then
        print(string.format('[gown-error] cmd=rows slot=- row=%s reason=human_invariant', spec.id))
        H.say(string.format('error: row %s: no row may move, face, target or engage the human player (row refused)', spec.id))
        return nil, 'human'
    end

    local row = { id = spec.id, label = spec.label, on = spec.on, minLevel = spec.minLevel, sub = spec.sub, ooc = spec.ooc, town = spec.town, keys = spec.keys, spec = spec,
                  shared = spec.shared, group = spec.group, pull = spec.pull, heavy = spec.heavy }
    spec.target = tg
    spec.action = act
    action.build(row, spec, target)
    if spec.pos ~= nil then R.posCompile(row, spec, target) end
    if #conds > 0 or row.onPass or perTarget ~= nil then
        row.when = function(mob, ctx)
            for _, c in ipairs(conds) do
                local yes = c.fn(mob, ctx, c.args, row) and true or false
                if yes == c.neg then
                    -- `!gown why`: the first condition that failed, kept for the row level report. Only while the mode is on; nothing else changes.
                    if H.WHYON then row.whyFailed = c end
                    return false
                end
            end

            -- (action dispatch) a job that picks its candidates by several per-target conditions at once (WHM: hp_below AND hit_since_last) hands the row
            -- `jointWhen`: `when` is then only true when ONE candidate passes them together, which is the test the action runs. Each condition asked alone said
            -- "some candidate passes": the hurt ally sat inside the one-cure-per-hit gap while a healthy one had never been cured, both held, `when` was true and
            -- the action found nobody (when above acted in the conformance rows).
            if row.jointWhen ~= nil and not row.jointWhen(mob, ctx) then
                if H.WHYON then row.whyFailed = { name = 'no_candidate_passes_together', neg = false } end
                return false
            end
            if row.onPass then row.onPass(mob, ctx) end

            return true
        end
    end

    return row
end

-- a whole row list -> { rows (in order), byId }; refused rows are left out (each already logged)
function R.buildAll(specs)
    local rows, byId = {}, {}
    for _, spec in ipairs(specs) do
        if type(spec) == 'table' and type(spec.id) == 'string' and byId[spec.id] ~= nil then
            -- the first row with an id wins; a second one is refused, not silently shadowed
            print(string.format('[gown-error] cmd=rows slot=- row=%s reason=duplicate_id', spec.id))
            H.say(string.format('error: row %s: the id is used twice (second row refused)', spec.id))
        else
            local row = R.build(spec)
            if row ~= nil then rows[#rows + 1] = row byId[row.id] = row end
        end
    end

    return rows, byId
end

-- Seven jobs name a row `backline_line` with different spots, so a goal is kept per job: H.loadingJob is set while a job file loads
-- (gambits_own.lua loadJob); a live rule edit has no job and gets a name of its own. 'stand_<id>' picks by the mover's job.
function R.standKey(id, fn)
    local base, job = 'stand_' .. id, H.loadingJob
    H.STAND = H.STAND or {}
    if job == nil then
        H.standN = (H.standN or 0) + 1
        local own = base .. '@e' .. H.standN
        H.GOAL[own] = fn
        return own
    end

    local byJob = H.STAND[base] or {}
    H.STAND[base] = byJob
    byJob[job], byJob.last = fn, fn
    H.GOAL[base] = function(mob, foe) return (byJob[try(function() return mob:getMainJob() end)] or byJob.last)(mob, foe) end
    return base
end

-- the tier tables of a job from its rows file: { rows = { spec... }, tiers = { Beginner = { id... }, ... } }
function R.tiers(data, vocab)
    -- the job's overlay is kept for the live rule edits (gown_rules.lua builds an edited row through the same words); gambits_own reads it
    if vocab ~= nil then R._capture = vocab end
    R.overlay = vocab
    local ok, _, byId = pcall(R.buildAll, data.rows)
    R.overlay = nil
    if not ok then error(_, 0) end
    local out, said = {}, {}
    for tier, ids in pairs(data.tiers) do
        out[tier] = {}
        for _, id in ipairs(ids) do
            if byId[id] ~= nil then
                out[tier][#out[tier] + 1] = byId[id]
            elseif not said[id] then
                -- a tier lists an id no built row has (typo, or the row was refused above): say so once, never drop it silently
                said[id] = true
                print(string.format('[gown-error] cmd=rows slot=- row=%s reason=unknown_tier_row', tostring(id)))
                H.say(string.format('error: tier %s lists row %s but no such row was built (left out)', tostring(tier), tostring(id)))
            end
        end
    end

    return out
end

-----------------------------------
-- No hard-rule checks (docs/requirements/MASTER_REQUIREMENTS.md "The hard-rule checks are dropped"): no row is ever refused,
-- forced OFF or flagged because it breaks a house rule. House rules live only as the default content of the shipped rows. The human player is
-- different: that is a safety INVARIANT, refused at build whatever the row's on state.
-----------------------------------
R.MOVE_ACTIONS = { stand = true, follow = true, face = true, engage = true, disengage = true, move_to = true, pull = true, pull_ranged = true, flank = true }

-- the human player is never moved, faced, targeted or engaged by any row, on or off: a row for the player's own set (actor = 'player') may not
-- carry a movement, facing, engage or pull action. (Player rows are evaluated on a proxy that blocks these calls anyway; this refuses them in the data.)
function R.humanViolation(spec)
    local act = spec.action
    if spec.pos ~= nil and spec.actor == 'player' then return true end      -- a player row never carries a move-first spot
    if act ~= nil and R.MOVE_ACTIONS[act.type] and (spec.actor == 'player' or (spec.target ~= nil and (spec.target.rule == 'player' or spec.target.rule == 'master') and (act.type == 'engage' or act.type == 'disengage'))) then
        return true
    end

    return false
end

-----------------------------------
-- the once-a-second pass (called by the engine's pass for the master): the hate service for every foe the party fights, and the puller warning
-----------------------------------
-- !gown spots: one header line (foe, tank/owner, axis) and one line per mate (where she is, where her walk wants her, how far, her distance to the tank and the foe,
-- behind or in front of the foe/tank axis, the row that owns the goal, SQUAD_IDLE). `!gown spots on|off` prints it every 4 s from the once-a-second pass.
local SPOTS_ON = keep('rows.SPOTS_ON')         -- [masterId] = time of the last print
function R.spotsSwitch(master, on) SPOTS_ON[idOf(master) or 0] = on and 0 or nil end
function R.spotLines(master)
    local out = {}
    local pos = function(e) local p = try(function() return e:getPos() end) return type(p) == 'table' and p or nil end
    local function nm(e) return tostring(try(function() return e:getPacketName() end) or try(function() return e:getName() end) or '?') end
    local function dist(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end
    local mp = pos(master)
    local foe = try(function() return master:getTarget() end)
    if foe ~= nil and (try(function() return foe:isAlive() end) == false or try(function() return foe:getObjType() end) == (xi and xi.objType and xi.objType.PC)) then foe = nil end
    local mates = {}
    for _, e in pairs(try(function() return master:getPartyWithTrusts() end) or {}) do
        if e ~= master and not H.isPC(e) then mates[#mates + 1] = e end
    end
    if foe == nil or pos(foe) == nil then
        foe = nil
        for _, e in ipairs(mates) do
            local f = try(function() return e:getTarget() end)
            if f ~= nil and pos(f) ~= nil and try(function() return f:isAlive() end) ~= false then foe = f break end
        end
    end
    local tank = (mates[1] ~= nil and H.OM ~= nil and H.OM.tankOf(mates[1])) or master
    local fp, tp = foe ~= nil and pos(foe) or nil, pos(tank)
    local ax, az, haveAxis = 0, 0, false
    if fp ~= nil and tp ~= nil then
        local d = dist(fp, tp)
        if d > 0.01 then ax, az, haveAxis = (tp.x - fp.x) / d, (tp.z - fp.z) / d, true end
    end
    -- the header is ALWAYS printed: owner, foe or "no foe", axis or "no axis"
    out[#out + 1] = string.format('[gown-spots] owner %s foe %s tank %s (%s) axis %s',
        mp and string.format('%.1f,%.1f', mp.x, mp.z) or '-', fp and string.format('%.1f,%.1f', fp.x, fp.z) or 'no foe',
        tp and string.format('%.1f,%.1f', tp.x, tp.z) or '-', nm(tank), haveAxis and string.format('foe->tank %.2f,%.2f', ax, az) or 'no axis')
    if #mates == 0 then
        out[#out + 1] = '[gown-spots] no squad mates out'
        return out
    end
    if fp == nil then out[#out + 1] = '[gown-spots] no foe: showing positions only' end
    for _, e in ipairs(mates) do
        local p = pos(e)
        local line = string.format('[gown-spots] %s job %s', nm(e), tostring(try(function() return e:getMainJob() end) or '?'))
        if p == nil then
            out[#out + 1] = line .. ' position unknown'
        else
            line = line .. string.format(' at %.1f,%.1f', p.x, p.z)
            if mp ~= nil then line = line .. string.format(' owner %.1f', dist(p, mp)) end
            if fp ~= nil then
                line = line .. string.format(' foe %.1f', dist(p, fp))
                local vx, vz = p.x - fp.x, p.z - fp.z
                local vd = math.sqrt(vx * vx + vz * vz)
                if vd > 0.1 and haveAxis then
                    local ang = math.deg(math.acos(math.max(-1, math.min(1, (vx * ax + vz * az) / vd))))
                    line = line .. string.format(' side %s (%.0f deg)', ang >= 120 and 'behind foe' or (ang >= 60 and 'beside foe' or (ang >= 48 and 'tank side' or 'FRONT CONE')), ang)
                end
            end
            if tp ~= nil then line = line .. string.format(' tank %.1f', dist(p, tp)) end
            local g = H.SPOTLOG ~= nil and H.SPOTLOG[e:getID()] or nil
            if g ~= nil and os.time() - g.t <= 5 then
                line = line .. string.format(' goal %.1f,%.1f to go %.1f row %s', g.x, g.z, dist(p, g), tostring(g.row))
            end
            line = line .. ' SQUAD_IDLE=' .. tostring(try(function() return e:getLocalVar('SQUAD_IDLE') end))
            -- (0.1.5, the follow gap) what keeps the stock follow off a mate after a fight: the distance, the hold and idle marks, and whether she sits
            line = line .. ' TRUST_DISTANCE=' .. tostring(try(function() return e:getMobMod(xi.mobMod.TRUST_DISTANCE) end))
            line = line .. ' GOWN_HELD=' .. tostring(try(function() return e:getLocalVar('GOWN_HELD') end))
            line = line .. ' GOWN_OMIDLE=' .. tostring(try(function() return e:getLocalVar('GOWN_OMIDLE') end))
            line = line .. ' GOWN_HAS=' .. tostring(try(function() return e:getLocalVar('GOWN_HAS') end))
            line = line .. ' SQUAD_ACT_OFF=' .. tostring(try(function() return e:getLocalVar('SQUAD_ACT_OFF') end))
            line = line .. ' SQUAD_BW_IDLE=' .. tostring(try(function() return e:getLocalVar('SQUAD_BW_IDLE') end))
            line = line .. ' SQUAD_IDLE_ALL=' .. tostring(try(function() return e:getMaster():getCharVar('SQUAD_IDLE_ALL') end))
            line = line .. ' engaged=' .. tostring(try(function() return e:isEngaged() end))
            line = line .. ' anim=' .. tostring(try(function() return e:getAnimation() end))
            out[#out + 1] = line
        end
    end
    return out
end

-- (0.1.5, diagnosis only, 12/16) !gown spots on also traces the stock follow CHAIN for 60 s after the owner's fight ends, once a second per mate: who she follows (the mate in front of her,
-- the owner for the first), whether that lead sits on an idle, and how far everybody is from the owner. Reads only; every read is guarded; it writes and moves nothing.
local FTRACE = keep('rows.FTRACE')                 -- [masterId] = { eng = master was engaged, t0 = time the fight ended, last = last second printed }
function R.followTrace(master)
    local id = idOf(master) or 0
    local st = FTRACE[id]
    if st == nil then st = {} FTRACE[id] = st end
    local now = os.time()
    local engaged = try(function() return master:isEngaged() end) == true
    if engaged then st.eng, st.t0 = true, nil return {} end
    if st.eng then st.eng, st.t0 = false, now end
    if st.t0 == nil or now - st.t0 > 60 or st.last == now then return {} end
    st.last = now
    local out = {}
    local pos = function(e) local p = try(function() return e:getPos() end) return type(p) == 'table' and p.x ~= nil and p or nil end
    local function nm(e) return tostring(try(function() return e:getPacketName() end) or try(function() return e:getName() end) or '?') end
    local function dist(a, b) if a == nil or b == nil then return nil end return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end
    local function f1(v) return v == nil and '?' or string.format('%.1f', v) end
    local mates = {}
    for _, e in pairs(try(function() return master:getPartyWithTrusts() end) or {}) do
        if e ~= master and not H.isPC(e) then mates[#mates + 1] = e end
    end
    local mp = pos(master)
    for i, e in ipairs(mates) do
        local lead = mates[i - 1]
        local p, lp = pos(e), lead ~= nil and pos(lead) or nil
        local dLead, leadOwner, selfOwner = dist(p, lp), dist(lp, mp), dist(p, mp)
        local lost = lead ~= nil and leadOwner ~= nil and selfOwner ~= nil and leadOwner - selfOwner > 3
        local function rel(k) local v = try(function() return e:getLocalVar(k) end) if type(v) ~= 'number' or v == 0 then return tostring(v) end return tostring(v - now) end
        out[#out + 1] = string.format('[follow-trace] %s +%ds idx=%d lead=%s lead_idle=%s d_lead=%s lead_to_owner=%s self_to_owner=%s lead_lost=%s ring=%s join=%s path=%s',
            nm(e), now - st.t0, i, lead ~= nil and nm(lead) or 'owner', lead ~= nil and tostring(try(function() return lead:getLocalVar('SQUAD_IDLE') end)) or '-',
            f1(dLead), f1(lead ~= nil and leadOwner or selfOwner), f1(selfOwner), tostring(lost), rel('SQUAD_RING'), rel('SQUAD_RING_JOIN'), tostring(try(function() return e:isFollowingPath() end)))
    end
    return out
end

-- every line of !gown spots, never silent: an error inside is printed as "[gown] spots failed: <error>" (to the player when given, and to the server log)
function R.spotsRun(master, toPlayer)
    local ok, lines = pcall(R.spotLines, master)
    if not ok then lines = { '[gown] spots failed: ' .. tostring(lines) } end
    for _, ln in ipairs(lines) do
        print(ln)                                                      -- the server log
        if toPlayer then pcall(function() master:printToPlayer(ln) end) end
    end
    return lines
end

local WARN = keep('rows.WARN')                      -- [masterId] = { started, puller }

-- does this mate have a pull gambit switched on? true / false, or nil when it cannot be known yet (owned but her rows were not built this session)
local function hasPullGambit(master, key)
    local mate = host.mateOf(master, key)
    if mate == nil then return false end
    if host.ownerOf(master, key) ~= 1 or not host.hookSeen(mate) then return false end
    local cur = H.current ~= nil and H.current[mate:getID()] or nil
    if cur == nil or cur.rows == nil then return nil end
    local lvl = try(function() return mate:getMainLvl() end) or 1
    for _, r in ipairs(cur.rows) do
        local isPull = r.pull == true or (r.spec ~= nil and r.spec.action ~= nil and r.spec.action.type == 'pull')
        if isPull and (r.minLevel == nil or lvl >= r.minLevel) then
            local v = try(function() return master:getCharVar(string.format('GOWN_R_%d_%s', key, r.id)) end) or 0
            if v == 1 or (v == 0 and r.on ~= false) then return true end
        end
    end

    return false
end

-- Puller <name> has no pull gambit switched on: once when the puller is picked and once when START is pressed, never per pull attempt
function R.pullerWarning(master)
    local mid = idOf(master)
    if mid == nil then return end
    local st = WARN[mid]
    if st == nil then st = { started = false, puller = false } WARN[mid] = st end
    local c = host.campInfo ~= nil and host.campInfo(master) or nil
    if c == nil then st.started, st.puller = false, false return end
    local started = host.campStarted(master) == true
    local key, kind = host.pullerKey(master)
    local events = {}
    if key ~= st.puller then events[#events + 1] = 'pick' end
    if started and not st.started then events[#events + 1] = 'start' end
    if #events == 0 then return end
    if kind ~= 'mate' then
        -- the player or a bot player pulls: nothing of ours to warn about
        st.puller, st.started = key, started
        return
    end

    local has = hasPullGambit(master, key)
    if has == nil then return end                    -- her rows are not up yet: look again next second, the events stay pending
    st.puller, st.started = key, started
    if has then return end
    local mate = host.mateOf(master, key)
    local name = mate ~= nil and (try(function() return mate:getPacketName() end) or '?') or '?'
    local slot = host.slotForId(master, key)
    for _, ev in ipairs(events) do
        H.say(string.format('Puller %s has no pull gambit switched on', name))      -- debug only (H.say keeps action lines and errors)
        if GAMBITS_OWN ~= nil and GAMBITS_OWN.debug then
            print(string.format('[gown-camp] reason=no_pull_gambit event=%s slot=%s name=%s', ev, tostring(slot or '-'), (name:gsub('%s+', '_'))))
        end
    end
end

-- loud: false = no [gown-hate] lines this second (no mate with a loaded Rule Set and !gown debug off); nil = print as before
function R.tick(master, loud)
    if master == nil then return end
    local HT = HTm()
    if HT ~= nil then
        HT.loud = loud ~= false
        local list = try(function() return master:getPartyWithTrusts() end)
        local arr = {}
        for _, e in pairs(list or {}) do arr[#arr + 1] = e end
        HT.tick(idOf(master) or 0, arr, try(function() return master:getTarget() end), os.time())
    end

    -- a member back from KO gets the Raise grace (gown_raise.lua); the master is part of the party list
    if R.RAISE ~= nil then
        local members = {}
        for _, e in pairs(try(function() return master:getPartyWithTrusts() end) or {}) do members[#members + 1] = e end
        pcall(R.RAISE.tick, members, os.time(), R.RAISE_LIVE ~= false)      -- R.RAISE_LIVE: the core says whether the master has an Active mate
    end

    R.pullerWarning(master)
    local so = SPOTS_ON[idOf(master) or 0]
    if so ~= nil then
        local okT, tl = pcall(R.followTrace, master)       -- (diagnosis only) the follow chain after a fight, once a second
        for _, ln in ipairs(okT and tl or {}) do print(ln) end
    end
    if so ~= nil and os.time() - so >= 4 then
        SPOTS_ON[idOf(master)] = os.time()
        R.spotsRun(master, true)
    end
end

-- the skillchain vocabulary (gown_sc_rows.lua: sc_* conditions, ws_* actions), read from the server's skillchain state; a missing file only drops it
do
    local okSC, scRows = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc_rows')
    if okSC and type(scRows) == 'function' then
        local okReg, err = pcall(scRows, R)
        if not okReg then print('[gown-error] cmd=rows slot=- row=- reason=sc_rows:' .. tostring(err)) end
    end

    -- the Raise vocabulary (gown_raise.lua: just_raised, ko_exposed, raise_step_in ...): KO'd mates, the safe spot, the grace after a Raise
    local okRZ, RZ = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_raise')
    if okRZ and type(RZ) == 'table' and RZ.register ~= nil then
        local okReg, err = pcall(RZ.register, R)
        if not okReg then print('[gown-error] cmd=rows slot=- row=- reason=raise_rows:' .. tostring(err)) end
    end
end

R.coreIds()

return R
