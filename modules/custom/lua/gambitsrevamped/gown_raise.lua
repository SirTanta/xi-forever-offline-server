-----------------------------------
-- Gambits Revamped: Raise ("KO'd mates despawn", "Raise won't work with Squads at all"). The engine side is the squad mate patch
-- (tools/engine/geo_blu): a KO'd squad mate stays as a Raisable body in the party and her master's KO no longer sends the squad away. This module is the
-- Lua side, and everything in it is a visible gambit line or a named condition (nothing hidden):
--
--   * the Raise vocabulary: a KO'd squad mate or bot is a valid Raise target (RZ.raisable); `raise_step_in` walks the healer into reach (20 yalms, line of
--     sight) of the body; `raise_step_safe` walks her to a safe spot first
--   * safe-spot Raise (beyond retail; server setting TRUST_RAISE_SAFE_SPOT, default ON): when a foe is near the body, the healer raises from a spot inside
--     18 yalms of the body and at least DETECT + 2 yalms from every foe, or waits for the fight to end
--   * Raise grace (beyond retail; server setting TRUST_RAISE_GRACE, default ON): for GRACE seconds after a Raise is accepted the raised character takes no
--     damage and is not seen (no aggro, hate dropped); it ends at once on any offensive act. The mates' lines see `just_raised` and cure, Sneak / Invisible
--     or Reraise
--
--   * the PLAYER'S OWN KO ("Party leader: KO'd"): with the squad mate engine patch the mates stay when the master falls. Gambit lines for that moment, each
--     one visible (target `ally_leader`, ONE condition, an action): `leader_ko_foe_le_<X>` / `leader_ko_foe_gt_<X>` (X in RZ.KO_HP: 25, 50, 75) with `ko_hold` (keep fighting:
--     engage the foe and let the lines below run) or `ko_back_off` (let go of the foe and walk to a spot inside 18 yalms of the body and out of every foe's detection),
--     and `leader_ko_safe` with `raise_best` (Raise, the best tier she has, from where she stands). On the stock engine the mates despawn when the master is KO'd, so none
--     of these rows is ever evaluated: they cost nothing and change nothing there. Nothing moves, faces or targets the human player.
--
-- Both settings are read like the Buff range (xi.settings.map.<KEY>, set in the launcher); a server without the key means ON. The grace is applied by
-- Lua with modifiers and status effects that run out on their own; nothing here moves, faces or targets the human player.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')

local RZ = { GRACE = 10, DETECT = 15, REACH = 18, SPOT_MARGIN = 2 }

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function flat(a, b)
    local dx, dz = a.x - b.x, a.z - b.z
    return math.sqrt(dx * dx + dz * dz)
end

-----------------------------------
-- settings
-----------------------------------
-- Both settings are read at the moment they are used (no cached copy), so a change is in force from the next tick. Two layers: the server map setting
-- (the admin's default, ON when unset) AND the player's own switch (add-on Options > Revamped overrides, charvar GOWN_SW_OFF, bit 2 = raise; no charvar =
-- ON). `master` is the player whose mate / body it is; nil = the server setting alone. Another player's switch is never read.
local function setting(key, master)
    local v = try(function() return xi.settings.map[key] end)
    if v == false or v == 0 or v == 'off' or v == 'false' then return false end
    if master ~= nil then
        local cvv = tonumber(try(function() return master:getCharVar('GOWN_SW_OFF') end)) or 0
        if math.floor(cvv / 2) % 2 == 1 then return false end
    end
    return true
end

function RZ.graceOn(master) return setting('TRUST_RAISE_GRACE', master) end
function RZ.safeOn(master) return setting('TRUST_RAISE_SAFE_SPOT', master) end

-----------------------------------
-- who can be raised
-----------------------------------
-- a squad mate: a trust that carries a squad id
-- (design decision 4: who can be raised is ONE definition, gown_common.lua H.isSquadMate / H.raisable; these are the same functions)
function RZ.isMate(e) return H.isSquadMate(e) end

local function isDead(e)
    local d = try(function() return e:isDead() end)
    if d == nil then d = try(function() return e:isAlive() end) == false end
    return d == true
end

-- a KO'd player (no open Raise menu), bot or squad mate: the only things a Raise goes on. Never a living target.
function RZ.raisable(e) return H.raisable(e) end

-----------------------------------
-- foes, detection, the safe spot
-----------------------------------
local function liveFoes(body)
    local out = {}
    local mobs = try(function() return body:getZone():getMobs() end)
    for _, m in pairs(mobs or {}) do
        if try(function() return m:isMob() end) ~= false and try(function() return m:isAlive() end) == true
            and (try(function() return m:isEngaged() end) == true or try(function() return m:getTarget() end) ~= nil) then
            out[#out + 1] = m
        end
    end

    return out
end

-- foes within `r` yalms of a point
local function foesNear(foes, p, r)
    local n = 0
    for _, m in ipairs(foes) do
        local mp = try(function() return m:getPos() end)
        if mp ~= nil and flat(mp, p) < r then n = n + 1 end
    end

    return n
end

-- a foe is near the body: the body would be seen the moment she stands up
function RZ.exposed(body)
    if body == nil then return false end
    local bp = try(function() return body:getPos() end)
    return bp ~= nil and foesNear(liveFoes(body), bp, RZ.DETECT) > 0
end

local function spotOk(p, bp, foes)
    return flat(p, bp) <= RZ.REACH and foesNear(foes, p, RZ.DETECT + RZ.SPOT_MARGIN) == 0
end

-- the safe spot for `mob` to raise `body` from: where she stands when that is safe (here = true), else the nearest point inside REACH of the body that is
-- DETECT + SPOT_MARGIN from every foe; nil when there is none
-- (live 12/09: 22 walks to one safe spot over 37 s, never arrived, no Raise) a walk that gains nothing for STUCK_AFTER s gives the safe spot up
RZ.STUCK, RZ.STUCK_AFTER, RZ.STUCK_FOR = {}, 4, 20
function RZ.safeSpot(mob, body)
    local bp, mp = try(function() return body:getPos() end), try(function() return mob:getPos() end)
    if bp == nil or mp == nil then return nil end
    local foes = liveFoes(body)
    if spotOk(mp, bp, foes) then return { x = mp.x, z = mp.z }, true end
    -- she could not get to the last one (see walk): for a while there is none, so the grace lines take over
    local id = try(function() return mob:getID() end)
    if id ~= nil and RZ.STUCK[id] ~= nil and os.time() - RZ.STUCK[id] < RZ.STUCK_FOR then return nil end
    local best, bestD
    for _, r in ipairs({ 6, 10, 14, 17 }) do
        for k = 0, 15 do
            local a = k * math.pi / 8
            local p = { x = bp.x + r * math.cos(a), z = bp.z + r * math.sin(a) }
            if spotOk(p, bp, foes) then
                local d = flat(p, mp)
                if bestD == nil or d < bestD then best, bestD = p, d end
            end
        end
    end

    return best, false
end

-- the first KO'd body of the party the healer could raise
function RZ.bodies(mob, ctx)
    local out = {}
    for _, e in ipairs((ctx ~= nil and ctx.list) or H.party(mob) or {}) do
        if RZ.raisable(e) and try(function() return e:getZoneID() == mob:getZoneID() end) == true then out[#out + 1] = e end
    end

    return out
end

-----------------------------------
-- walking (never the human player)
-----------------------------------
-- The stock trust AI pulls a mate whose master is down back to his body on the next tick, and a path from Lua (mob:pathTo) is only followed by the combat tick, so every walk
-- below stood still or was undone for a mate that is not fighting. gown_mateact.lua holds the answer: SQUAD_IDLE, the dev team's own switch for "the stock AI does nothing for
-- this mate, her Lua movement still acts" (squad_idle.lua), set and given back by A.ko_idle_on / A.ko_idle_off (given back when the master stands, by the row that keeps
-- fighting, or at its time), and one hop per tick on the walking map, A.ko_step. Without gown_mateact.lua the walk is the old path.
local function koSAr()
    local ok, SA = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_mateact')
    if ok and type(SA) == 'table' and SA.ko_idle_on ~= nil and SA.ko_step ~= nil then return SA end
    return nil
end

-- master_down: the hold is for the body of the master (until he stands); otherwise only while the walk is renewed (a KO'd member of the party)
local function koIdle(on, mob, force, master_down)
    local SA = koSAr()
    if SA == nil then return end
    local real = try(function() return H.real(mob) end) or mob
    if on then pcall(SA.ko_idle_on, real, os.time(), master_down) else pcall(SA.ko_idle_off, real, false, force == true, os.time()) end
end
RZ.koIdle = koIdle

local function masterDown(mob)
    local m = try(function() return mob:getMaster() end)
    return m ~= nil and isDead(m)
end

-- (coverage finding) the spot is worked out again from where she stands on every tick, so the goal slid or jumped while she walked (a safe spot 26 yalms away, a range
-- spot 5 yalms off). The goal is LATCHED: the first one of a walk is kept while she is on the way (called again within 3 s, at most 12 s, not yet arrived).
local RLATCH = {}
local function walk(mob, x, z, why, rowId)
    local p = mob:getPos()
    local id, t = mob:getID(), os.time()
    local L = RLATCH[id]
    if L ~= nil and L.why == why and L.row == rowId and t - L.last <= 3 and t - L.t0 <= 12 and flat(p, L) > 1.5 then
        x, z, L.last = L.x, L.z, t
    else
        RLATCH[id] = { why = why, row = rowId, x = x, z = z, t0 = t, last = t }
    end

    if why == 'raise safe spot' then
        local C, d = RLATCH[id], flat(p, { x = x, z = z })
        if C.best == nil or d < C.best - 0.5 then
            C.best, C.bestT = d, t
        elseif t - C.bestT >= RZ.STUCK_AFTER then
            RZ.STUCK[id], RLATCH[id] = t, nil
            return false
        end
    end

    local SA = koSAr()
    if H.hold ~= nil then H.hold(mob, true) end
    if SA ~= nil then
        koIdle(true, mob, false, masterDown(mob))
        pcall(SA.ko_step, try(function() return H.real(mob) end) or mob, x, z)
    else
        pcall(function() H.walkTo(mob, x, p.y or 0, z) end)
    end
    H.say(string.format('%s walks (%s) to %.0f,%.0f%s', tostring(try(function() return mob:getPacketName() end)), why, x, z, rowId and (' (row ' .. rowId .. ')') or ''))
    return true
end

-- into reach of the body: inside REACH yalms and in line of sight. Returns true while she walks, false when she is in place.
function RZ.stepIn(mob, body, rowId)
    local mp, bp = try(function() return mob:getPos() end), try(function() return body:getPos() end)
    if mp == nil or bp == nil then return false end
    local d = flat(mp, bp)
    local los = try(function() return mob:canSee(body) end)
    if d <= RZ.REACH and los ~= false then return false end
    local want = d > RZ.REACH and (RZ.REACH - 3) or math.max(d - 4, 1)
    if d < 0.1 then return false end
    return walk(mob, bp.x + (mp.x - bp.x) / d * want, bp.z + (mp.z - bp.z) / d * want, 'raise range', rowId)
end

-- to the safe spot. true while she walks; false when she stands on one, or there is none.
function RZ.stepSafe(mob, body, rowId)
    local spot, here = RZ.safeSpot(mob, body)
    if spot == nil or here then return false end
    return walk(mob, spot.x, spot.z, 'raise safe spot', rowId)
end

-----------------------------------
-- the grace after a Raise
-----------------------------------
GOWN_PERSIST = GOWN_PERSIST or {}                 -- kept across a hot reload of this module, like the common helper's tables
GOWN_PERSIST['raise.ST'] = GOWN_PERSIST['raise.ST'] or {}
local ST = GOWN_PERSIST['raise.ST']
-- [id] = { dead = bool (was KO'd at the last look), t = grace start, mods = { { mod, value } }, fx = { effect ids we added } }
RZ.ST = ST

local MODS = { 'UDMGPHYS', 'UDMGMAGIC', 'UDMGRANGE', 'UDMGBREATH' }       -- damage taken -100 percent (10000 = 100)
local FX = { 'SNEAK', 'INVISIBLE', 'DEODORIZE' }                           -- no sound, sight or smell: nothing notices her

local function endGrace(e, s, why)
    if s.t == nil then return end
    for _, m in ipairs(s.mods or {}) do try(function() e:delMod(m[1], m[2]) end) end
    for _, f in ipairs(s.fx or {}) do try(function() e:delStatusEffect(f) end) end
    s.mods, s.fx, s.t = nil, nil, nil
    H.dbg(string.format('%s: raise grace ends (%s)', tostring(try(function() return e:getPacketName() end)), tostring(why)))
end

local function startGrace(e, now)
    local s = ST[idOf(e)]
    s.t, s.mods, s.fx = now, {}, {}
    for _, name in ipairs(MODS) do
        local id = xi ~= nil and xi.mod ~= nil and xi.mod[name] or nil
        if id ~= nil then
            try(function() e:addMod(id, -10000) end)
            s.mods[#s.mods + 1] = { id, -10000 }
        end
    end

    for _, name in ipairs(FX) do
        local id = xi ~= nil and xi.effect ~= nil and xi.effect[name] or nil
        if id ~= nil and not H.hasEffect(e, name) then
            try(function() e:addStatusEffect(id, 0, 0, RZ.GRACE) end)
            s.fx[#s.fx + 1] = id
        end
    end

    H.dbg(string.format('%s: raise grace starts (%d s)', tostring(try(function() return e:getPacketName() end)), RZ.GRACE))
end

-- hate dropped: every foe that fights the raised one forgets her
local function dropHate(e)
    for _, m in ipairs(liveFoes(e)) do try(function() m:resetEnmity(e) end) end
end

-- the KO lines took the stock trust AI off a mate (koIdle): it comes back when her master stands again (every second, whatever the grace setting says)
local function koIdleTick(members)
    local ok, SA = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_mateact')
    if not ok or type(SA) ~= 'table' or SA.ko_idle_tick == nil then return end
    local master
    for _, e in ipairs(members or {}) do if try(function() return e:isPC() end) == true then master = e break end end
    for _, e in ipairs(members or {}) do
        if RZ.isMate(e) then pcall(SA.ko_idle_tick, H.real(e), master) end
    end
end

-- A squad mate that is called again is a NEW entity with a new entity id but the same SQUAD_ID: on the upstream engine (v0.3.4 and later) a Raise dismisses the KO'd body and calls
-- the mate again (xi.squad.onRaised), so the table ST, keyed by entity id, would see "a new member, alive" and never start her grace, and the old row would stay for good.
-- The state of the old entity id moves to the new one. The geo_blu patch keeps one entity: nothing moves.
GOWN_PERSIST['raise.SQ'] = GOWN_PERSIST['raise.SQ'] or {}
local SQ = GOWN_PERSIST['raise.SQ']
-- ... but a KO'd mate you SEND HOME and call again is a new entity with the same SQUAD_ID too, and that is no Raise: the Raise itself is noted here
-- (pull-off step 1) installed by the attach registry (gown_attach.lua) only while a player has an Active Gambits mate, and taken off at zero;
-- it used to be installed from RZ.tick for every player. A stacked function above ours is left alone and passes through.
local function installRaiseNote()
    local sqd = rawget(_G, 'xi') ~= nil and xi.squad or nil
    if sqd == nil or type(sqd.onRaised) ~= 'function' then return false end
    local okA, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach')
    if not okA or type(A) ~= 'table' then return false end
    local h = A.field(sqd, 'onRaised', function(stock)
        return function(caster, target, level)
            local sq = try(function() return target:getLocalVar('SQUAD_ID') end)      -- read first: the body leaves inside
            local done = stock(caster, target, level)
            if done and type(sq) == 'number' and sq > 0 then GOWN_PERSIST['raise.did'][sq] = true end
            return done
        end
    end)
    if h == nil then return false end
    GOWN_PERSIST['raise.hook'] = h.wrapper
    return { remove = function() GOWN_PERSIST['raise.hook'] = nil h.remove() end }
end
do
    local okA, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach')
    if okA and type(A) == 'table' and A.register ~= nil then A.register('onRaised', { install = installRaiseNote }) end
end
GOWN_PERSIST['raise.did'] = GOWN_PERSIST['raise.did'] or {}

local function migrateMate(e, id)
    local sq = try(function() return e:getLocalVar('SQUAD_ID') end)
    if type(sq) ~= 'number' or sq <= 0 then return end
    local prev = SQ[sq]
    if prev == id then return end
    if prev ~= nil and prev ~= id and ST[prev] ~= nil and ST[prev].dead and GOWN_PERSIST['raise.hook'] ~= nil and not GOWN_PERSIST['raise.did'][sq] then
        ST[prev] = nil                                  -- sent home and called again: she starts fresh
    end
    GOWN_PERSIST['raise.did'][sq] = nil

    if prev ~= nil and prev ~= id and ST[prev] ~= nil and ST[id] == nil then
        ST[id] = ST[prev]
        ST[prev] = nil
    end

    SQ[sq] = id
end

-- the once-a-second pass over the party: sees a member come back from KO and runs the grace.
-- live = false (nothing of ours acts until Activate): the master has no Active Gambits mate, so neither the grace nor the KO hold
-- runs; a grace still running ends now and the KO record is dropped, so a Raise seen later starts from a fresh state
function RZ.tick(members, now, live)
    if live == false then
        for _, e in ipairs(members or {}) do
            local id = idOf(e)
            local s = id ~= nil and ST[id] or nil
            if s ~= nil then
                if s.t ~= nil then endGrace(e, s, 'no Active Gambits mate') end
                ST[id] = nil
            end
        end

        return
    end
    koIdleTick(members)
    local tickMaster
    for _, e in ipairs(members or {}) do if try(function() return e:isPC() end) == true then tickMaster = e break end end
    if not RZ.graceOn(tickMaster) then
        for _, e in ipairs(members or {}) do
            local s = ST[idOf(e)]
            if s ~= nil and s.t ~= nil then endGrace(e, s, 'setting off') end
        end

        return
    end

    for _, e in ipairs(members or {}) do
        local id = idOf(e)
        if id ~= nil then
            migrateMate(e, id)
            local s = ST[id]
            if s == nil then s = { dead = isDead(e) } ST[id] = s end
            local deadNow = isDead(e)
            if s.dead and not deadNow then startGrace(e, now) end
            if s.t ~= nil then
                if deadNow then
                    endGrace(e, s, 'KO again')
                elseif now - s.t >= RZ.GRACE then
                    endGrace(e, s, 'time')
                elseif try(function() return e:isEngaged() end) == true and try(function() return e:isPC() end) == true then
                    endGrace(e, s, 'the player engaged')
                else
                    dropHate(e)
                end
            end

            s.dead = deadNow
        end
    end
end

-- in grace now? true plus the seconds left
function RZ.justRaised(e)
    local s = e ~= nil and ST[idOf(e)] or nil
    if s == nil or s.t == nil then return false, 0 end
    return true, math.max(RZ.GRACE - (os.time() - s.t), 0)
end

-- any offensive act of a member (a cast, ability or weapon skill at a foe) ends its grace at once; called by the common action helpers
function RZ.offense(e, target)
    local s = e ~= nil and ST[idOf(e)] or nil
    if s == nil or s.t == nil then return end
    if target ~= nil and target ~= e and try(function() return target:isMob() end) == true then endGrace(H.real(e), s, 'offensive act') end
end
H.graceOffense = RZ.offense

-----------------------------------
-- the vocabulary
-----------------------------------
-- the row's target entity list (a target rule gives one entity or a list)
local function rowTargets(R, mob, ctx, row)
    local rule = row ~= nil and row.spec ~= nil and row.spec.target ~= nil and row.spec.target.rule or 'self'
    local def = R.targets[rule]
    if def == nil then return {} end
    local t = def.who(mob, ctx, ctx ~= nil and R.foeOf(mob, ctx) or nil)
    if t == nil then return {} end
    if type(t) == 'table' and t.getID == nil and t.getPos == nil then return t end
    return { t }
end

RZ.KO_HP = { 25, 50, 75 }      -- the foe HP percents of the Party leader KO lines (one id per value, no free number)
RZ.RAISE_LADDER = { 'RAISE_III', 'RAISE_II', 'RAISE' }

RZ.IDS = { conditions = { 'just_raised', 'party_just_raised', 'ko_exposed', 'ko_safe_spot', 'ko_safe_here', 'raise_grace_on', 'raise_safe_on', 'leader_ko',
                          'leader_ko_safe', 'leader_ko_nobody_raise' },
           actions = { 'raise_step_in', 'raise_step_safe', 'ko_hold', 'ko_back_off', 'raise_best' }, targets = { 'ally_just_raised', 'ally_leader' } }
for _, n in ipairs(RZ.KO_HP) do
    RZ.IDS.conditions[#RZ.IDS.conditions + 1] = 'leader_ko_foe_le_' .. n
    RZ.IDS.conditions[#RZ.IDS.conditions + 1] = 'leader_ko_foe_gt_' .. n
end

-- the master (the human player) when he is KO'd in this zone, else nil. Read only.
local function leaderDown(mob, ctx)
    local m = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
    local l = m ~= nil and H.real(m) or nil
    if l == nil or not isDead(l) then return nil end
    if try(function() return l:getZoneID() == mob:getZoneID() end) ~= true then return nil end
    return l
end
RZ.leaderDown = leaderDown

GOWN_PERSIST['raise.TRIED'] = GOWN_PERSIST['raise.TRIED'] or {}
local TRIED = GOWN_PERSIST['raise.TRIED']              -- ['mate:body'] = os.time of her last Raise cast (the failed-cast guard)

function RZ.register(R)
    if R.RAISE ~= nil then return end
    R.RAISE = RZ
    R.targets.ally_just_raised = { who = function(mob, ctx)
        local out = {}
        for _, e in ipairs((ctx ~= nil and ctx.list) or H.party(mob) or {}) do
            if RZ.justRaised(e) then out[#out + 1] = e end
        end

        return out
    end }

    -- the row's target (one or a list) is in grace
    R.conditions.just_raised = { fn = function(mob, ctx, a, row)
        for _, e in ipairs(rowTargets(R, mob, ctx, row)) do
            if RZ.justRaised(e) then return true end
        end

        return false
    end }
    -- somebody of the party is in grace (for a line on herself: Reraise)
    R.conditions.party_just_raised = { fn = function(mob, ctx)
        for _, e in ipairs((ctx ~= nil and ctx.list) or H.party(mob) or {}) do
            if RZ.justRaised(e) then return true end
        end

        return false
    end }
    -- a foe is near the KO'd body (the row's target)
    R.conditions.ko_exposed = { fn = function(mob, ctx, a, row)
        if not RZ.safeOn(ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)) then return false end          -- the safe-spot Raise is off: the old rule (out of combat only) is all that is left
        for _, e in ipairs(rowTargets(R, mob, ctx, row)) do
            if RZ.raisable(e) and RZ.exposed(e) then return true end
        end

        return false
    end }
    -- a spot exists (or she stands on it) inside reach of the body and out of every foe's detection
    R.conditions.ko_safe_spot = { fn = function(mob, ctx, a, row)
        for _, e in ipairs(rowTargets(R, mob, ctx, row)) do
            if RZ.raisable(e) and RZ.safeSpot(mob, e) ~= nil then return true end
        end

        return false
    end }
    -- she stands on such a spot now
    R.conditions.ko_safe_here = { fn = function(mob, ctx, a, row)
        for _, e in ipairs(rowTargets(R, mob, ctx, row)) do
            if RZ.raisable(e) then
                local spot, here = RZ.safeSpot(mob, e)
                if spot ~= nil and here and try(function() return mob:canSee(e) end) ~= false then return true end
            end
        end

        return false
    end }
    R.conditions.raise_grace_on = { fn = function(mob, ctx) return RZ.graceOn(ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)) end }
    R.conditions.raise_safe_on = { fn = function(mob, ctx) return RZ.safeOn(ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)) end }

    local function stepAction(fnStep)
        return {
            targets = { ally_ko = true, ally_any = true, ally_leader = true },
            build = function(row)
                row.moves = true
                row.run = function(mob, ctx)
                    if ctx.isPlayer or H.isPC(mob) then return false end
                    for _, e in ipairs(rowTargets(R, mob, ctx, row)) do
                        if RZ.raisable(e) and fnStep(mob, e, row.id) then return true end
                    end

                    return false
                end
            end,
        }
    end

    R.actions.raise_step_in = stepAction(RZ.stepIn)
    R.actions.raise_step_safe = stepAction(RZ.stepSafe)
    if R.MOVE_ACTIONS ~= nil then
        R.MOVE_ACTIONS.raise_step_in, R.MOVE_ACTIONS.raise_step_safe = true, true
    end

    -----------------------------------
    -- the PLAYER'S OWN KO: target `ally_leader`, the conditions and the three actions (see the header)
    -----------------------------------
    -- the master, the human player (the row target; a row never moves, faces or targets him: the actions below act on the MATE)
    R.targets.ally_leader = { who = function(mob, ctx)
        local m = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
        return m ~= nil and H.real(m) or nil
    end }

    -- the foe of the fight: the tank's engaged target, else the party's target, else a foe already on the party; nil when there is none (a dead master has no target)
    -- No member is engaged yet (the Gambits mates of a player who stands off, or a squad the master's fall took off the foe): the foe is the live fighting mob of the zone
    -- that has the fallen master (or one of his party) on its hate list, the one nearest to her. A stranger's mob never counts: only a party member on its list does.
    -- gown_mateact.lua (the switch SQ_KO_AUTO, the one-raiser latch, the hold constant) when it is installed; nil otherwise
    local function koSA()
        local ok, SA = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_mateact')
        if ok and type(SA) == 'table' and SA.raise_held ~= nil and SA.ko_hold ~= nil then return SA end
        return nil
    end
    -- the host table of gown_mateact.lua A.raise_held / A.ko_hold for a Gambits mate: ko_auto() reads SQ_KO_AUTO on her master.
    -- `line` = true for the host of an enabled ko_hold / ko_back_off LINE: the line is its own switch, so ko_auto() answers true whatever SQ_KO_AUTO says (SQ_KO_AUTO stays the
    -- gate of the one-raiser latch and of the hate-list foe fallback for the raise line and the conditions,)
    local function koHost(mob, ctx, line)
        return {
            id = idOf, alive = function(b) return not isDead(b) end, now = os.time,
            ko_auto = function()
                if line == true then return true end
                local SA = koSA()
                local m = (ctx ~= nil and ctx.master) or try(function() return mob:getMaster() end)
                return SA ~= nil and SA.ko_auto_of(m) == true
            end,
        }
    end
    -- ONE raiser per body for the lines that do not go through raise_best (the WHM's Raise family): another mate has a Raise on its way -> held; she takes the body when she casts.
    -- Nothing happens when the Squads layer is not installed or the switch is off (SQ_KO_AUTO), exactly as raise_best
    function RZ.raiseHeld(mob, ctx, e)
        local SA = koSA()
        return SA ~= nil and SA.raise_held(koHost(mob, ctx), e, mob) == true
    end
    function RZ.raiseTake(mob, ctx, e)
        local SA = koSA()
        if SA ~= nil then SA.raise_take(koHost(mob, ctx), e, mob) end
    end
    local function koFoeByHate(mob, ctx)
        local leader = leaderDown(mob, ctx)
        if leader == nil then return nil end
        local ids = { [idOf(leader)] = true }
        for _, e in ipairs((ctx ~= nil and ctx.list) or {}) do
            local id = idOf(e)
            if id ~= nil then ids[id] = true end
        end
        local mp = try(function() return mob:getPos() end)
        local best, bestD
        for _, f in pairs(try(function() return leader:getZone():getMobs() end) or {}) do
            if try(function() return f:isAlive() end) == true and try(function() return f:isEngaged() end) == true then
                for _, x in ipairs(try(function() return f:getEnmityList() end) or {}) do
                    if x.entity ~= nil and ids[idOf(x.entity)] then
                        local fp = try(function() return f:getPos() end)
                        local d = (mp ~= nil and fp ~= nil) and flat(mp, fp) or 0
                        if bestD == nil or d < bestD then best, bestD = f, d end
                        break
                    end
                end
            end
        end
        return best
    end
    -- `line` = true when an enabled ko_hold / ko_back_off line asks: the hate-list fallback then runs whatever SQ_KO_AUTO says
    local function koFoe(mob, ctx, line)
        local f = R.foeOfTank(mob, ctx, nil)
        if f ~= nil and try(function() return f:isMob() end) == true and try(function() return f:isAlive() end) ~= false then return f end
        -- the hate-list fallback is part of the KO automation: unless the switch SQ_KO_AUTO is explicitly off (default on: with it off nobody engaged means no foe, as before)
        if not koHost(mob, ctx, line).ko_auto() then return nil end
        return koFoeByHate(mob, ctx)
    end
    local function koFoeHpp(mob, ctx)
        local f = koFoe(mob, ctx)
        return f ~= nil and try(function() return f:getHPP() end) or nil
    end

    -- Party leader: KO'd
    R.conditions.leader_ko = { fn = function(mob, ctx) return leaderDown(mob, ctx) ~= nil end }
    -- Party leader: KO'd + foe HP <= X% / > X% (X in RZ.KO_HP). No foe, or a foe whose HP cannot be read: neither line passes (never a guess).
    for _, n in ipairs(RZ.KO_HP) do
        R.conditions['leader_ko_foe_le_' .. n] = { fn = function(mob, ctx)
            if leaderDown(mob, ctx) == nil then return false end
            local hpp = koFoeHpp(mob, ctx)
            return hpp ~= nil and hpp <= n
        end }
        R.conditions['leader_ko_foe_gt_' .. n] = { fn = function(mob, ctx)
            if leaderDown(mob, ctx) == nil then return false end
            local hpp = koFoeHpp(mob, ctx)
            return hpp ~= nil and hpp > n
        end }
    end

    -- Party leader: KO'd and NOBODY of the squad can cast a Raise now (no mate has learned one, or none has the MP for it; the spell data and the MP cost are the Squads ones,
    -- gown_mateact.lua ops). Only the mate with the lowest id passes, so the one line (the shared say row say_nobody_raise) is said once by one mate. Read only, never a guess: a mate whose
    -- Raise cannot be read counts as one who can.
    local function canRaiseNow(e, ops)
        for _, name in ipairs(RZ.RAISE_LADDER) do
            if try(function() return H.unlocked(e, 'spell', name) end) == true then
                local cost = ops ~= nil and try(function() return ops.spell_mp(name) end) or nil
                local mp = try(function() return e:getMP() end)
                if cost == nil or mp == nil or mp >= cost then return true end
            end
        end
        return false
    end
    R.conditions.leader_ko_nobody_raise = { fn = function(mob, ctx)
        if ctx.isPlayer or H.isPC(mob) then return false end
        local leader = leaderDown(mob, ctx)
        if leader == nil then return false end
        local SA = koSA()
        local master = ctx.master or try(function() return mob:getMaster() end)
        local ops = SA ~= nil and SA.ops ~= nil and try(function() return SA.ops(master) end) or nil
        local mates = { mob }
        local seen = { [idOf(mob)] = true }
        for _, e in ipairs(ctx.list or {}) do
            local id = idOf(e)
            if id ~= nil and not seen[id] and RZ.isMate(e) and not isDead(e) then seen[id] = true mates[#mates + 1] = e end
        end
        local low
        for _, e in ipairs(mates) do
            if canRaiseNow(e, ops) then return false end
            local id = idOf(e)
            if low == nil or id < low then low = id end
        end
        return idOf(mob) == low
    end }

    -- Party leader: KO'd and safe: she stands inside reach of the body (18 yalms, in sight) and out of every foe's detection (17 yalms): a Raise from here is not seen
    R.conditions.leader_ko_safe = { fn = function(mob, ctx)
        local body = leaderDown(mob, ctx)
        if body == nil or not RZ.raisable(body) then return false end
        local spot, here = RZ.safeSpot(mob, body)
        return spot ~= nil and here == true and try(function() return mob:canSee(body) end) ~= false
    end }

    -- Keep fighting / hold the mob: she engages the foe when she is not on it; already on it, the row passes nothing and her lines below (abilities, weapon skills,
    -- casts) run on. A mate only.
    R.actions.ko_hold = {
        targets = { ally_leader = true },
        build = function(row)
            row.run = function(mob, ctx)
                if ctx.isPlayer or H.isPC(mob) then return false end
                if leaderDown(mob, ctx) == nil then return false end
                local foe = koFoe(mob, ctx, true)
                if foe == nil or H.isPC(foe) then return false end
                -- this line is its own switch: it runs when the line is ON, whatever the Squads window's "Hold the foe while you are down" says (that switch is for the Squads
                -- mates; here the player switches the line on or off in the Gambit List, and the interpreter does not run a line that is off)
                -- the engine lets go of the foe when the master is not fighting; SQUAD_KO_HOLD (a timestamp, renewed here every tick the line runs) tells the trust AI of a squad
                -- mate with a KO'd master to stay on it (trust_controller.cpp koHold; the stock engine ignores the variable). Written whatever SQ_KO_AUTO says: the host of the line
                -- (koHost(..., true)) answers on, and the hate-list foe fallback runs for the line too.
                try(function()
                    local SA = koSA()
                    if SA ~= nil then SA.ko_hold(koHost(mob, ctx, true), function(k, v) mob:setLocalVar(k, v) end, true) end
                end)
                koIdle(false, mob, true)                                -- a back-off that was on ends: the stock AI fights beside the hold again
                if try(function() return mob:isEngaged() end) == true then return false end
                if type(H.busy) == 'function' and H.busy(mob) == true then return false end
                if H.engage(mob, foe) ~= true then return false end
                H.say(string.format('%s keeps fighting, her leader is down (row %s)', tostring(try(function() return mob:getPacketName() end) or '?'), tostring(row.id)))
                return true
            end
        end,
    }

    -- Back off to a safe spot: she lets go of the foe and walks to the nearest spot inside 18 yalms of the body (inside the 20 yalms of a Raise) and out of every foe's
    -- detection; already on such a spot she lets go and stays. No such spot: she does nothing (never a walk to nowhere). A mate only.
    R.actions.ko_back_off = {
        targets = { ally_leader = true },
        build = function(row)
            row.moves = true
            row.run = function(mob, ctx)
                if ctx.isPlayer or H.isPC(mob) then return false end
                local body = leaderDown(mob, ctx)
                if body == nil or not RZ.raisable(body) or koFoe(mob, ctx, true) == nil then return false end
                local spot, here = RZ.safeSpot(mob, body)
                if spot == nil then return false end
                try(function()
                    local SA = koSA()
                    if SA ~= nil then SA.ko_hold(koHost(mob, ctx, true), function(k, v) mob:setLocalVar(k, v) end, false) end
                end)
                local engaged = try(function() return mob:isEngaged() end) == true
                if engaged then H.disengage(mob) end
                koIdle(true, mob, false, true)                          -- she stays where she is, or walks: the stock AI would take her back to the body
                if here then
                    if engaged then H.say(string.format('%s lets go of the foe, her leader is down (row %s)', tostring(try(function() return mob:getPacketName() end) or '?'), tostring(row.id))) end
                    return engaged
                end

                return walk(mob, spot.x, spot.z, 'back off, her leader is down', row.id)
            end
        end,
    }

    -- Raise (best): the highest Raise she has learned (main or sub job), cast on the body of the row's target from where she stands. The cast itself keeps every guard of
    -- H.castSpell (20 yalms, MP, recast, a living target never). One try per `retry` seconds (default 30) per body.
    R.actions.raise_best = {
        targets = { ally_leader = true, ally_ko = true },
        valid = function(a)
            if a.retry ~= nil and type(a.retry) ~= 'number' then return 'retry', 'retry must be a number' end
        end,
        build = function(row, spec)
            local a = spec.action.args or {}
            row.run = function(mob, ctx)
                if ctx.isPlayer or H.isPC(mob) then return false end
                local retry = H.opt(mob, row, 'retry', a.retry or 30)
                -- ONE raiser per body (gown_mateact.lua A.raise_held / A.raise_take, the table SQUAD_STATE.raising that the Squads rows and the party request router share): once a Raise
                -- is on its way no other mate casts a second one on the same body for A.RAISE_HOLD seconds
                local SA = koSA()
                local lh = koHost(mob, ctx)
                for _, e in ipairs(rowTargets(R, mob, ctx, row)) do
                    local key = tostring(idOf(mob)) .. ':' .. tostring(idOf(e))
                    if RZ.raisable(e) and os.time() - (TRIED[key] or -1000) >= retry then
                        if SA ~= nil and SA.raise_held(lh, e, mob) then return false end
                        for _, name in ipairs(RZ.RAISE_LADDER) do
                            if H.unlocked(mob, 'spell', name) and H.castSpell(mob, name, e) == true then
                                TRIED[key] = os.time()
                                if SA ~= nil then SA.raise_take(lh, e, mob) end
                                return true
                            end
                        end
                    end
                end

                return false
            end
        end,
    }
    if R.MOVE_ACTIONS ~= nil then R.MOVE_ACTIONS.ko_hold, R.MOVE_ACTIONS.ko_back_off = true, true end
end

return RZ
