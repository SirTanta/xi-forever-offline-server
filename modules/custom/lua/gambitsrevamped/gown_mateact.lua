-----------------------------------
-- Mate layer: what every row family needs to ask the world, in one place. A family never touches an entity itself: it calls
-- host.<op>(...) and the host answers. The real answers are built here (A.ops, over the server API, every call inside pcall and, for spells and
-- abilities, through the row engine's own guarded casters when they are loaded, so the recast ledger, the town rule, the hate gate and the
-- range check of the engine apply to a Squads mate exactly as they do to a Gambits mate). The tests hand the families a fake host with the same ops.
--
-- RETAIL RANGES ("retail ranges are the rule"). A spell or ability reaches a party member within A.RANGE.spell yalms of the caster; an area
-- spell or song counts only the members inside its own radius of its centre. A family never counts a member who is out of reach as covered
-- ("a far member counts as buffed" was the bug), and a caster whose target is out of reach walks into reach first (host.move_into), it
-- never casts at a target it cannot reach and never stands still while a hurt member is a few yalms too far.
--
--   A.RANGE    { spell = 20, ability = 20, aoe = 10, song = 9, melee = 3.5, pad = 2 }   (yalms; `pad` is how far inside the limit a walk stops)
--   A.reach(host, a, b, limit)               true when b is within `limit` yalms of a (false when the distance is unknown)
--   A.in_reach(host, mate, limit)            { entities of the party within limit yalms of the mate, mate included, alive only }
--   A.centre_count(host, mate, centre, radius, ids)    how many of `ids` (a set of entity ids) stand within radius of centre
--   A.step_into(host, mate, target, limit)   true when she is in reach (nothing to do), or false after sending her toward the target
--   A.level_of(host, e), A.job_of(host, e)   plain reads
--   A.ops(master)                            the real host operations for one player's mates (merged into the host by sq_profile)
-----------------------------------
local A = { VERSION = 1 }

-- the ready flags (xk_ready.lua, an earlier fix): A.soon('feature') is true while a whole feature is not ready ("Coming soon") and must stay off
local okReady, Ready = pcall(require, 'modules/custom/lua/gambitsrevamped/xk_ready')
if not okReady or type(Ready) ~= 'table' then Ready = nil end
function A.soon(feature) return Ready ~= nil and Ready.feature_soon(feature) ~= nil end

A.RANGE = { spell = 20, ability = 20, aoe = 10, song = 9, melee = 3.5, pad = 2 }

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end
A.try = try

function A.reach(host, a, b, limit)
    if a == nil or b == nil or host.dist == nil then return false end
    local d = host.dist(a, b)
    return type(d) == 'number' and d <= limit
end

function A.in_reach(host, mate, limit)
    local out = {}
    for _, e in ipairs(host.party(mate) or {}) do
        if host.alive == nil or host.alive(e) then
            if e == mate or A.reach(host, mate, e, limit) then out[#out + 1] = e end
        end
    end
    return out
end

function A.centre_count(host, mate, centre, radius, ids)
    local n = 0
    for _, e in ipairs(host.party(mate) or {}) do
        local id = host.id and host.id(e) or e
        if (ids == nil or ids[id]) and (host.alive == nil or host.alive(e)) and (e == centre or A.reach(host, centre, e, radius)) then n = n + 1 end
    end
    return n
end

function A.step_into(host, mate, target, limit)
    if target == nil or target == mate then return true end
    if A.reach(host, mate, target, limit) then return true end
    if host.move_into then host.move_into(mate, target, math.max(1, limit - A.RANGE.pad)) end
    return false
end

-- the geometry of a Raise on the leader's body (the same numbers as gown_raise.lua): inside REACH of the body (a Raise reaches 20) and at least
-- DETECT + MARGIN from every foe (out of its detection). `foes` is a list of entities. Returns the spot { x, z } and whether she stands on it, or nil when there is none.
A.KO = { REACH = 18, DETECT = 15, MARGIN = 2 }
function A.safe_spot(host, mate, body, foes)
    if host.xz == nil then return nil end
    local bx, bz = host.xz(body)
    local mx, mz = host.xz(mate)
    if bx == nil or mx == nil then return nil end
    local function flat(ax, az, cx, cz) return math.sqrt((ax - cx) ^ 2 + (az - cz) ^ 2) end
    local function ok(x, z)
        if flat(x, z, bx, bz) > A.KO.REACH then return false end
        for _, f in ipairs(foes or {}) do
            local fx, fz = host.xz(f)
            if fx ~= nil and flat(x, z, fx, fz) < A.KO.DETECT + A.KO.MARGIN then return false end
        end
        return true
    end
    if ok(mx, mz) then return { x = mx, z = mz }, true end
    local best, bestD
    for _, r in ipairs({ 6, 10, 14, 17 }) do
        for k = 0, 15 do
            local a = k * math.pi / 8
            local x, z = bx + r * math.cos(a), bz + r * math.sin(a)
            if ok(x, z) then
                local d = flat(x, z, mx, mz)
                if bestD == nil or d < bestD then best, bestD = { x = x, z = z }, d end
            end
        end
    end
    return best, false
end

function A.job_of(host, e) return host.job and host.job(e) or nil end
function A.level_of(host, e) return host.level and host.level(e) or 0 end

-- The switch of the new KO behaviour (default ON with Squads): char var SQ_KO_AUTO on the master; unset (0) or 1 is on, 2 is an explicit off. Everything that this PR added to the stock behaviour (the default Squads mates raise a
-- KO'd player or mate by themselves and say the one honest line, the one-raiser-per-body latch, the SQUAD_KO_HOLD write for the engine) runs while it is on; explicitly off, the
-- stock code paths (party_requests.lua router included) behave exactly as before.
A.KO_AUTO_VAR = 'SQ_KO_AUTO'
function A.ko_auto_of(master)
    if master == nil then return false end
    local ok, v = pcall(function() return master:getCharVar(A.KO_AUTO_VAR) end)
    return not ok or tonumber(v) ~= 2          -- unset counts as on; a failed read keeps the default
end
-- host.ko_auto() is the host's own answer (the profile layer host, the Gambits and router hosts build one with A.ko_auto_of); a host without it stays on the stock path
function A.ko_auto(host)
    return host ~= nil and host.ko_auto ~= nil and host.ko_auto() == true
end

-- A stopped mate does nothing, Raise included: her four Squad Actions are the char var SQUAD_SW_<id> on the master, stored as mask + 1
-- (squad.lua: melee 1, ranged 2, ja 4, magic 8; never set = 0 = all on; all four off = 1). host.actions_off(mate) is the host's own answer (the profile layer host reads this
-- var with A.actions_off_of); a host without it (the Gambits and router hosts: a stopped Gambits mate runs no rows at all) never says off, so nothing changes for it.
A.ACTIONS_VAR = 'SQUAD_SW_'
A.ACTIONS_ALL_OFF = 1
function A.actions_off_of(master, id)
    if master == nil or id == nil then return false end
    local ok, v = pcall(function() return master:getCharVar(A.ACTIONS_VAR .. tostring(id)) end)
    return ok and tonumber(v) == A.ACTIONS_ALL_OFF
end
function A.actions_off(host, mate)
    return host ~= nil and host.actions_off ~= nil and host.actions_off(mate) == true
end

-- The switch of the hold alone ("Hold the foe while you're down"): char var SQ_KO_HOLD on the master, unset or 1 is on, 2 is an explicit off. A separate var from SQ_KO_AUTO
-- (a mate can raise without holding the foe, and the other way round); the hold needs both on. host.ko_hold_on() is the host's own answer; a host without it leaves the hold on.
A.KO_HOLD_SWITCH_VAR = 'SQ_KO_HOLD'
function A.ko_hold_of(master)
    if master == nil then return false end
    local ok, v = pcall(function() return master:getCharVar(A.KO_HOLD_SWITCH_VAR) end)
    return not ok or tonumber(v) ~= 2
end
function A.ko_hold_enabled(host)
    return host == nil or host.ko_hold_on == nil or host.ko_hold_on() == true
end

-- seconds the engine hold SQUAD_KO_HOLD (a timestamp, renewed every tick a keep-fighting line runs) reaches ahead: ONE constant for the Squads line (sq_rows_heal.lua H.ko) and
-- the Gambits row (gown_raise.lua ko_hold). Needs the engine commit e1a6354b of xi-forever-offline-server v033/server-fixes (trust_controller.cpp koHold); the stock engine ignores it.
A.KO_HOLD_SECS = 20
A.KO_HOLD_VAR = 'SQUAD_KO_HOLD'

-- ONE raiser per body ("one mate acts, no double casts between Squads and the request router"), only while SQ_KO_AUTO is on. A Raise that is on its way latches
-- the body for A.RAISE_HOLD seconds, in SQUAD_STATE.raising (a global, so the Squads rows and the party request router read the same table): neither another mate nor the same
-- mate casts a second Raise on him until the latch runs out or he stands. The key is the id of the body. Switch off: never held, never latched.
A.RAISE_HOLD = 30
-- A cast call is fire and forget: the engine may refuse it (the spell on its recast, out of range, silenced, a move). A latch whose caster shows no sign of the cast
-- (no casting state, no MP spent) A.RAISE_CONFIRM seconds after the call lets go of the body, so the next healer, or she herself with another tier, raises without
-- waiting the whole hold (: a refused Raise II held every KO'd body for 30 s). Casting == true, or MP spent, confirms; a host that cannot read the casting state confirms by the MP alone.
A.RAISE_CONFIRM = 3
SQUAD_STATE = SQUAD_STATE or {}
SQUAD_STATE.raising = SQUAD_STATE.raising or {}
local function raise_started(host, latch)
    if latch.seen or latch.who == nil then return true end
    -- unknown is not started: a host with no casting state, or one that cannot read it (nil), confirms nothing by it; only casting == true or MP spent counts as started,
    -- anything else falls to the RAISE_CONFIRM timeout of A.raise_held (a refused Raise must not hold the body from the backup healer)
    local casting = host.casting ~= nil and host.casting(latch.who) or nil
    if casting == true then return true end
    local mp = latch.mp ~= nil and host.mp ~= nil and tonumber(host.mp(latch.who)) or nil
    return mp ~= nil and mp < latch.mp
end
function A.raise_held(host, body, mate)
    if not A.ko_auto(host) then return false end
    local key = host.id and host.id(body) or body
    local latch = SQUAD_STATE.raising[key]
    if latch == nil then return false end
    local now = host.now and host.now() or os.time()
    if now >= latch.till or (host.alive and host.alive(body)) then
        SQUAD_STATE.raising[key] = nil
        return false
    end
    if raise_started(host, latch) then
        latch.seen = true
    elseif now - (latch.at or now) >= A.RAISE_CONFIRM then
        SQUAD_STATE.raising[key] = nil          -- the cast never started: the body is free again
        -- and that caster is passed over for a while (sq_rows_heal.lua H.RAISE_RULE.MISS_SECS), so the next free healer raises
        SQUAD_STATE.raise_miss = SQUAD_STATE.raise_miss or {}
        SQUAD_STATE.raise_miss[tostring(key) .. ':' .. tostring(latch.by)] = now
        return false
    end
    return true
end
function A.raise_take(host, body, mate)
    if not A.ko_auto(host) then return end
    local key = host.id and host.id(body) or body
    local now = host.now and host.now() or os.time()
    -- `who`, `at` and `mp` are what the confirm reads; `mp` is her MP before the call (the cast spends it when it lands)
    local mp = host.mp ~= nil and tonumber(host.mp(mate)) or nil
    SQUAD_STATE.raising[key] = { by = host.id and host.id(mate) or mate, till = now + A.RAISE_HOLD, at = now, who = mate, mp = mp }
end
-- the engine hold, written only while the switch is on (value 0 lets go); `set` is the host's own setter (host.set_var) or a function(name, value)
function A.ko_hold(host, set, on)
    if not A.ko_auto(host) then return false end
    if A.soon('ko_hold_behaviour') then set(A.KO_HOLD_VAR, 0) return false end                 -- keep fighting is Coming soon: the trust AI keeps its stock behaviour
    if on and not A.ko_hold_enabled(host) then set(A.KO_HOLD_VAR, 0) return false end     -- the hold switch is off: let go of what a moment ago held
    set(A.KO_HOLD_VAR, on and ((host.now and host.now() or os.time()) + A.KO_HOLD_SECS) or 0)
    return true
end

-- The stock trust AI undoes, and the engine never finishes, a walk of the KO lines. With her master down a mate that is not engaged is pulled back to within a few yalms of
-- his body on the very next tick (trust_controller.cpp DoRoamTick), and a path set from Lua (mob:pathTo) is only followed by the combat tick: a mate that is not fighting never takes
-- a step of it. So the KO lines (a back-off to a safe spot, a healer's step out of the foe's sight) do two things the dev team's own pieces already allow:
--   * SQUAD_IDLE, the switch of squad_idle.lua and trust_controller.cpp ("the stock trust AI does nothing for this mate: no engage, no following, no range keeping; her own lines
--     and her Lua movement still act"), is on while a KO line holds her. SQUAD_KO_IDLE (our mark) is the time at which we give it back whatever happens, SQUAD_KO_IDLE_MD says
--     it also goes back the moment her master stands. A mate the player stopped with !idle is never touched (nothing is written when SQUAD_IDLE was on before us).
--   * her steps are a short hop towards the spot on the zone's walking map once per tick (A.ko_step: nav_guard.lua setPos, the same helper the bots and the squad placements use).
A.KO_IDLE_VAR = 'SQUAD_KO_IDLE'
A.KO_IDLE_MD = 'SQUAD_KO_IDLE_MD'
A.KO_IDLE_MAX = 120      -- seconds a hold lasts without a renewal when it is for the master's body
A.KO_IDLE_BRIEF = 3      -- and when the master stands (a KO'd member of the party): only while the walk is renewed
A.KO_STEP = 4.5          -- yalms of one hop (a mate runs about 5 yalms a second; the rows tick once a second)
function A.ko_idle_hold(get, set, now, master_down)
    local mine = tonumber(get(A.KO_IDLE_VAR)) or 0
    if mine == 0 and (tonumber(get('SQUAD_IDLE')) or 0) ~= 0 then return false end   -- the player's own !idle: not ours to give back
    if mine == 0 then set('SQUAD_IDLE', 1) end
    set(A.KO_IDLE_VAR, now + (master_down and A.KO_IDLE_MAX or A.KO_IDLE_BRIEF))
    set(A.KO_IDLE_MD, master_down and 1 or 0)
    return true
end
-- gives SQUAD_IDLE back when we set it and (the master stands and the hold is for his body, or `force`, or the time is up); true when it did
function A.ko_idle_release(get, set, now, master_up, force)
    local till = tonumber(get(A.KO_IDLE_VAR)) or 0
    if till == 0 then return false end
    local md = (tonumber(get(A.KO_IDLE_MD)) or 0) == 1
    if not (force or now > till or (master_up and md)) then return false end
    set('SQUAD_IDLE', 0)
    set(A.KO_IDLE_VAR, 0)
    set(A.KO_IDLE_MD, 0)
    return true
end
-- the same on a mate entity (the Gambits rows and the profile tick have no host table to hand)
function A.ko_idle_of(mate)
    local function get(k) local ok, v = pcall(function() return mate:getLocalVar(k) end) return ok and v or 0 end
    local function set(k, v) pcall(function() mate:setLocalVar(k, v) end) end
    return get, set
end
function A.ko_idle_on(mate, now, master_down)
    local get, set = A.ko_idle_of(mate)
    return A.ko_idle_hold(get, set, now or os.time(), master_down ~= false)
end
function A.ko_idle_off(mate, master_up, force, now)
    local get, set = A.ko_idle_of(mate)
    return A.ko_idle_release(get, set, now or os.time(), master_up, force)
end
-- once per tick for every mate (profile tick, Gambits pass): gives the hold back when it is time, or when her master stands
function A.ko_idle_tick(mate, master)
    local get = A.ko_idle_of(mate)
    if (tonumber(get(A.KO_IDLE_VAR)) or 0) == 0 then return false end
    local ok, up = pcall(function() return master ~= nil and master:isAlive() end)
    return A.ko_idle_off(mate, ok and up == true, false)
end
-- one hop of at most A.KO_STEP yalms from where she stands towards (x, z), onto the walking map; true while she is not there yet
function A.ko_step(mate, x, z)
    local ok, p = pcall(function() return mate:getPos() end)
    if not ok or p == nil then return false end
    local dx, dz = x - p.x, z - p.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.75 then return false end
    local step = math.min(d, A.KO_STEP)
    local nx, nz = p.x + dx / d * step, p.z + dz / d * step
    local rot = math.floor((math.atan2(-dz, dx) * 128 / math.pi) + 0.5) % 256        -- server heading: 0 faces +x, the z axis runs the other way
    local NG = rawget(_G, 'xi') and xi.navguard or nil
    local anchor = { x = p.x, y = p.y, z = p.z }
    -- (terrain) never a raw setPos straight through whatever stands there: no navmesh helper, or the real ground (the zone's collision ray) closed
    -- between her and the landing, and she does not step
    if NG == nil or NG.setPos == nil then return false end
    local okZ, zone = pcall(function() return mate:getZone() end)
    if okZ and zone ~= nil then
        -- both the collision ray and one at knee height, which a low rail stops
        for _, lift in ipairs({ 0, 1.4 }) do
            local okL, los = pcall(function() return zone:lineOfSight({ x = p.x, y = p.y + lift, z = p.z }, { x = nx, y = p.y + lift, z = nz }) end)
            if okL and los == false then return false end
        end
    end
    pcall(NG.setPos, mate, nx, p.y, nz, rot, nil, anchor)
    GOWN_MOVER = GOWN_MOVER or {}
    pcall(function() GOWN_MOVER[mate:getID()] = 'squads KO step' end)
    return true
end

-- How intense the fight is: ONE read for every row that saves harder when it is (the Raise reserve of sq_rows_heal.lua, more later).
-- Intense when ANY of:
--   the foe checks Tough or harder against the party (its level TOUGH_LEVELS or more above the party's highest; Very Tough and Incredibly Tough are higher still)
--   more than one foe is on the party (FOES or more: foes a party member is engaged with)
--   HURT or more members are under HURT_HPP at once
--   a member of the party was KO'd in this fight (remembered until nobody of the party fights any more)
--   her own MP is under MP_PCT percent
-- host: party, alive, engaged, target, level, hpp, mpp (and id, master when it has them). opts.ignore_ko: the KO is not a reason (the Raise rules ask
-- whether the fight is intense apart from the KO itself). Returns true or false, and the reason.
A.INTENSE = { TOUGH_LEVELS = 3, FOES = 2, HURT = 2, HURT_HPP = 75, MP_PCT = 40 }
function A.intense(host, mate, opts)
    SQUAD_STATE = SQUAD_STATE or {}
    SQUAD_STATE.fight_ko = SQUAD_STATE.fight_ko or {}
    local party = host.party(mate) or {}
    local ids, foes, seen = {}, {}, {}
    local top, fighting, down, hurt = 0, false, false, 0
    for _, e in ipairs(party) do ids[host.id and host.id(e) or e] = true end
    for _, e in ipairs(party) do
        if host.alive(e) then
            if host.engaged and host.engaged(e) then
                fighting = true
                local f = host.target and host.target(e) or nil
                local fid = f ~= nil and (host.id and host.id(f) or f) or nil
                if f ~= nil and not ids[fid] and not seen[fid] then seen[fid] = true foes[#foes + 1] = f end
            end
            local hp = host.hpp(e)
            if hp > 0 and hp < A.INTENSE.HURT_HPP then hurt = hurt + 1 end
            top = math.max(top, tonumber(host.level and host.level(e)) or 0)
        else
            down = true
        end
    end
    local m = host.master and host.master() or mate
    local key = host.id and host.id(m) or m
    if not fighting and not down then SQUAD_STATE.fight_ko[key] = nil end
    if down and fighting then SQUAD_STATE.fight_ko[key] = true end
    if SQUAD_STATE.fight_ko[key] and not (opts and opts.ignore_ko) then return true, 'ko' end
    if #foes >= A.INTENSE.FOES then return true, 'foes' end
    for _, f in ipairs(foes) do
        if (tonumber(host.level and host.level(f)) or 0) - top >= A.INTENSE.TOUGH_LEVELS then return true, 'tough' end
    end
    if hurt >= A.INTENSE.HURT then return true, 'hurt' end
    if host.mpp and (tonumber(host.mpp(mate)) or 100) < A.INTENSE.MP_PCT then return true, 'mp' end
    return false, nil
end

-- one action table that ended the tick: done = true ends it, kind names what was done (the profile tick reports it)
function A.did(kind, extra)
    local t = { kind = kind, done = true }
    for k, v in pairs(extra or {}) do t[k] = v end
    return t
end

-- ---------------------------------------------------------------- the real operations
local function req(name)
    local ok, m = pcall(require, 'modules/custom/lua/' .. ((name:match('^gown_') or name:match('^party_requests') or name:match('^xk_ready')) and 'gambitsrevamped/' or '') .. name)
    if ok and type(m) == 'table' then return m end
    ok, m = pcall(require, name)
    if ok and type(m) == 'table' then return m end
    return nil
end

-- the helpers of the older server layer (guarded casting, recast ledger), used when that layer is installed
local function helpers() return req('gown_common') end
local Gate = nil
local Gear = nil
local Guard = req('gown_castguard')

local JOB_NAMES = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }

function A.ops(master)
    local H = helpers()
    local ops = {}
    function ops.now() return os.time() end
    function ops.id(e) return try(function() return e:getID() end) or e end
    function ops.alive(e) return try(function() return e:isAlive() end) == true end
    -- the party of a mate: the player and every mate and trust of his party. A trust's own getParty() answers only the trusts (found on the real
    -- engine: the player was not in it), so the list is read from the master, with the mate's own list as the fallback.
    function ops.party(mate)
        local out, seen = {}, {}
        local function add(e)
            local id = ops.id(e)
            if id ~= nil and not seen[id] then seen[id] = true out[#out + 1] = e end
        end
        local list = master and try(function() return master:getPartyWithTrusts() end) or nil
        if type(list) == 'table' then
            local keys = {}
            for k in pairs(list) do keys[#keys + 1] = k end
            table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
            for _, k in ipairs(keys) do add(list[k]) end
        end
        local own = try(function() return mate:getParty() end)
        for _, e in ipairs(type(own) == 'table' and own or {}) do add(e) end
        if master ~= nil then add(master) end
        add(mate)
        return out
    end
    function ops.dist(a, b)
        local d = try(function() return a:checkDistance(b) end)
        return type(d) == 'number' and d or nil
    end
    function ops.hpp(e) return try(function() return e:getHPP() end) or 100 end
    function ops.mpp(e) return try(function() return e:getMPP() end) or 100 end
    function ops.maxhp(e) return try(function() return e:getMaxHP() end) or 0 end
    function ops.hp(e) return try(function() return e:getHP() end) or 0 end
    function ops.mp(e) return try(function() return e:getMP() end) or 0 end
    function ops.maxmp(e) return try(function() return e:getMaxMP() end) or 0 end
    function ops.level(e) return try(function() return e:getMainLvl() end) or 0 end
    function ops.job(e)
        local j = try(function() return e:getMainJob() end)
        return j and JOB_NAMES[j] or nil
    end
    function ops.has_effect(e, name)
        local id = rawget(_G, 'xi') and xi.effect and xi.effect[name]
        return id ~= nil and try(function() return e:hasStatusEffect(id) end) == true
    end
    function ops.engaged(e) return try(function() return e:isEngaged() end) == true end
    function ops.target(e) return try(function() return e:getTarget() end) end
    function ops.master() return master end
    function ops.in_town(e)
        local mask = try(function() return e:getZone():getTypeMask() end)
        local city = (rawget(_G, 'xi') and xi.zoneType and xi.zoneType.CITY) or 1
        return type(mask) == 'number' and math.floor(mask / city) % 2 == 1
    end
    -- busy: she did something that is still going on (a cast takes seconds: found on the real engine, a cure was ordered every second while the
    -- first one was still being cast). mark(e, secs) keeps her busy for that long.
    function ops.busy(e) return (try(function() return e:getLocalVar('SQ_ACT') end) or 0) >= os.time() end
    function ops.mark(e, secs) pcall(function() e:setLocalVar('SQ_ACT', os.time() + (secs or 0)) end) end
    function ops.master_moving(mate, secs)
        if H and H.masterMoving then return try(function() return H.masterMoving(mate, secs or 3) end) == true end
        return false
    end
    -- spells and abilities: through the helpers of the older server layer when it is installed (one recast ledger for both), else through the guard
    -- of this layer (gown_castguard: the same vetting, with the levels of gown_spells). Nothing here calls the server's cast or ability function itself.
    function ops.knows(mate, name)
        if H and H.unlocked then return try(function() return H.unlocked(mate, 'spell', name) end) == true end
        return Guard ~= nil and try(function() return Guard.unlocked(mate, 'spell', name) end) == true
    end
    -- the MP a spell costs, from the generated level tables (gown_spells.lua, the server's own spell data); nil when the table does not know the spell
    function ops.spell_mp(name)
        local D = req('gown_spells')
        local s = D ~= nil and D.SPELL ~= nil and D.SPELL[name] or nil
        return s ~= nil and s[2] or nil
    end
    function ops.cast(mate, name, target)
        local ok
        if H and H.castSpell then ok = try(function() return H.castSpell(mate, name, target) end) == true
        elseif Guard then ok = try(function() return Guard.cast(mate, name, target) end) == true
        else ok = false end
        if ok then
            ops.mark(mate, 3)
            -- precast of the casting moment for Gear: My sets (gown_wearrows clears it when the cast lands or fails)
            Gear = Gear or req('gown_wearrows')
            if Gear and Gear.precast then pcall(Gear.precast, mate, 'casting') end
        end
        return ok
    end
    function ops.ability(mate, name, target)
        local ok
        if H and H.useAbility then ok = try(function() return H.useAbility(mate, name, target) end) == true
        elseif Guard then ok = try(function() return Guard.ability(mate, name, target or mate) end) == true
        else ok = false end
        if ok then ops.mark(mate) end
        return ok
    end
    -- walk toward a target until `yalms` away (the server's own path call; the wall safe walker when it is installed)
    function ops.move_into(mate, target, yalms)
        local p, q = try(function() return mate:getPos() end), try(function() return target:getPos() end)
        if p == nil or q == nil then return false end
        local dx, dz = q.x - p.x, q.z - p.z
        local d = math.sqrt(dx * dx + dz * dz)
        if d <= yalms or d == 0 then return false end
        local k = (d - yalms) / d
        local x, y, z = p.x + dx * k, q.y or p.y, p.z + dz * k
        local run = rawget(_G, 'xi') and xi.path and xi.path.flag and xi.path.flag.RUN or nil
        if rawget(_G, 'xi') and xi.navguard and xi.navguard.pathTo then
            return pcall(function() xi.navguard.pathTo(mate, x, y, z, run) end)
        end
        return pcall(function() if run then mate:pathTo(x, y, z, run) else mate:pathTo(x, y, z) end end)
    end
    local function anim(name, fallback) return (rawget(_G, 'xi') and xi.animation and xi.animation[name]) or fallback end
    function ops.resting(mate) return try(function() return mate:getAnimation() end) == anim('HEALING', 33) end
    function ops.rest(mate, on)
        if on then return pcall(function() mate:setAnimation(anim('HEALING', 33)) end) end
        if ops.resting(mate) then return pcall(function() mate:setAnimation(anim('NONE', 0)) end) end
        return false
    end
    function ops.engage(mate, foe)
        if H and H.engage then return (H.engage(mate, foe)) == true end
        return pcall(function() mate:engage(foe:getTargID()) end)
    end
    -- every live mob of the zone that is fighting (engaged or with a target): the foes a safe spot must hide from
    function ops.foes(mate)
        local out = {}
        local mobs = try(function() return mate:getZone():getMobs() end)
        for _, m in pairs(mobs or {}) do
            if try(function() return m:isMob() end) ~= false and try(function() return m:isAlive() end) == true
                and (try(function() return m:isEngaged() end) == true or try(function() return m:getTarget() end) ~= nil) then
                out[#out + 1] = m
            end
        end
        return out
    end
    function ops.disengage(mate)
        if H and H.disengage then return (H.disengage(mate)) == true end
        return pcall(function() mate:disengage() end)
    end
    function ops.gate(mate, bits, host)
        Gate = Gate or req('gown_trustgate') or rawget(_G, 'SQUAD_GATE')
        if Gate then return Gate.set(mate, bits, host, os.time()) end
        return 0
    end
    -- who the foe is fighting: the member with the most enmity (nil when unknown)
    function ops.hate_top(foe)
        local list = try(function() return foe:getEnmityList() end)
        -- the holder at this moment is the foe's live target; the table total can still name the old holder (Third Eye / Sentinel fired
        -- with the foe on the tank)
        local live = try(function() return foe:getTarget() end)
        local liveId = live ~= nil and try(function() return live:getID() end) or nil
        if liveId ~= nil then
            for _, e in ipairs(type(list) == 'table' and list or {}) do
                if e.entity ~= nil and try(function() return e.entity:getID() end) == liveId then return e.entity end
            end
        end
        local best, top = nil, -1
        for _, e in ipairs(type(list) == 'table' and list or {}) do
            local v = (tonumber(e.ce) or 0) + (tonumber(e.ve) or 0)
            if v > top then best, top = e.entity, v end
        end
        return best
    end
    -- how far the top of the foe's enmity leads the next one (top / next; a lone entry leads by math.huge); nil when it cannot be read
    function ops.hate_lead(foe)
        local list = try(function() return foe:getEnmityList() end)
        local a, b = -1, -1
        for _, e in ipairs(type(list) == 'table' and list or {}) do
            local v = (tonumber(e.ce) or 0) + (tonumber(e.ve) or 0)
            if v > a then a, b = v, a elseif v > b then b = v end
        end
        if a < 0 then return nil end
        if b <= 0 then return math.huge end
        return a / b
    end
    -- does the foe belong to somebody else yet? True when the member with the most enmity is not her and, if the squad has a tank, is a tank
    -- (an unclaimed foe is not held). After 20 seconds of the fight she stops waiting, so a squad whose tank never arrives still fights.
    local TANKS = { PLD = true, NIN = true, WAR = true, DRK = true, RUN = true }
    function ops.tank_holds(mate, foe)
        local t0 = try(function() return mate:getLocalVar('SQ_FIGHT_T') end) or 0
        if t0 > 0 and os.time() - t0 >= 20 then return true end
        local top = ops.hate_top(foe)
        if top == nil or top == mate then return false end
        local has_tank = false
        for _, e in ipairs(ops.party(mate)) do
            local j = ops.job(e)
            if e ~= mate and j and TANKS[j] and ops.alive(e) and not ops.is_pc(e) then has_tank = true end
        end
        if not has_tank then return true end
        local j = ops.job(top)
        return j ~= nil and TANKS[j] == true
    end
    function ops.eat(mate, kind)
        if H and H.eat then return try(function() return H.eat(mate, kind) end) == true end
        return false
    end
    function ops.is_pc(e)
        local t = try(function() return e:getObjType() end)
        local pc = rawget(_G, 'xi') and xi.objType and xi.objType.PC
        return pc ~= nil and t == pc
    end
    -- a Raise is already offered to this body (the "Raise" prompt is up on his screen): a second cast would only spend MP
    -- (a player only: the engine answers true for every other entity, a KO'd mate has no prompt to answer)
    function ops.raise_pending(e) return ops.is_pc(e) == true and try(function() return e:hasRaiseTractorMenu() end) == true end
    -- the engine's magic recast of a spell on her (hasRecast on xi.recast.MAGIC, keyed by the spell id, as party_requests.lua reads it): false while it runs,
    -- true when it is free, nil when it cannot be read (the cast then decides). A cast on recast is refused by the engine without a word to Lua.
    function ops.spell_ready(e, name)
        local x = rawget(_G, 'xi')
        local id = x and x.magic and x.magic.spell and x.magic.spell[name] or nil
        local kind = x and x.recast and x.recast.MAGIC or nil
        if id == nil or kind == nil then return nil end
        local on = try(function() return e:hasRecast(kind, id) end)
        if type(on) ~= 'boolean' then return nil end
        return not on
    end
    -- the cast time in ms she would have for a white magic spell (the Raise tiers) right now: battleutils::CalculateSpellCastTime of the engine for the
    -- white magic group, read from her real mods and effects, so the Fast Cast trait, gear and Chainspell count (: the fastest raiser goes).
    -- Left out as the engine's own estimate does: the Quick Magic proc and the weather bonus of Celerity. nil when the spell is unknown.
    function ops.cast_ms(e, name)
        local x = rawget(_G, 'xi')
        local id = x and x.magic and x.magic.spell and x.magic.spell[name] or nil
        if id == nil then return nil end
        local base = try(function() return GetSpell(id):getCastTime() end)
        if type(base) ~= 'number' then
            local D = req('gown_spells')
            local s = D ~= nil and D.SPELL ~= nil and D.SPELL[name] or nil
            base = s ~= nil and s[3] or nil
        end
        if type(base) ~= 'number' then return nil end
        local function has(n) return ops.has_effect(e, n) end
        local function mod(n)
            local m = x.mod and x.mod[n] or nil
            return m ~= nil and (tonumber(try(function() return e:getMod(m) end)) or 0) or 0
        end
        local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
        if has('CHAINSPELL') or has('SPONTANEITY') then return 0 end
        local cast = base
        if has('HASSO') or has('SEIGAN') then cast = math.floor(cast * 1.5) end
        if has('CELERITY') then
            cast = cast - math.floor(base * 50 / 100)
        elseif has('LIGHT_ARTS') or has('ADDENDUM_WHITE') then
            cast = math.floor(cast * (1 + (mod('WHITE_MAGIC_CAST') + mod('GRIMOIRE_SPELLCASTING')) / 100))
        else
            cast = math.floor(cast * (1 + mod('WHITE_MAGIC_CAST') / 100))
        end
        local fc = clamp(clamp(mod('FASTCAST'), -100, 50), -100, 80)
        local sum = clamp(fc + clamp(mod('UFASTCAST'), -100, 100) + clamp(mod('INSPIRATION_FAST_CAST'), -100, 100), -100, 100)
        return math.max(0, math.floor(cast * (100 - sum) / 100))
    end
    -- she is casting right now (getCurrentAction answers 30 for the magic state); nil when it cannot be read
    function ops.casting(e)
        local act = try(function() return e:getCurrentAction() end)
        if type(act) ~= 'number' then return nil end
        return act == 30
    end
    function ops.set_var(e, name, v) pcall(function() e:setLocalVar(name, v) end) end
    function ops.name(e) return try(function() return e:getPacketName() end) or try(function() return e:getName() end) end
    function ops.tp(e) return try(function() return e:getTP() end) or 0 end
    function ops.xz(e)
        local p = try(function() return e:getPos() end)
        if p == nil then return nil end
        return p.x, p.z
    end
    function ops.has_pet(e) return try(function() return e:getPet() end) ~= nil end
    function ops.pet_hpp(e)
        local pet = try(function() return e:getPet() end)
        return pet and try(function() return pet:getHPP() end) or nil
    end
    -- geometry (server heading: 0..255, 0 faces +x, the z axis runs the other way): the point `yalms` behind a foe, and is she behind it
    local function heading(e)
        local p = try(function() return e:getPos() end)
        local rot = p and p.rot or try(function() return e:getRotPos() end) or 0
        local a = rot * math.pi / 128
        return math.cos(a), -math.sin(a)
    end
    function ops.rear_point(foe, yalms)
        local p = try(function() return foe:getPos() end)
        if p == nil then return nil end
        local fx, fz = heading(foe)
        return p.x - fx * yalms, p.z - fz * yalms
    end
    function ops.is_behind(mate, foe)
        local p, q = try(function() return mate:getPos() end), try(function() return foe:getPos() end)
        if p == nil or q == nil then return false end
        local fx, fz = heading(foe)
        local dx, dz = p.x - q.x, p.z - q.z
        local len = math.sqrt(dx * dx + dz * dz)
        if len == 0 then return true end
        return (dx * fx + dz * fz) / len < -0.5 -- inside the rear 120 degrees
    end
    -- the KO lines' step to a safe spot: a hop on the walking map with the stock trust AI held off (A.ko_idle_hold); a path from Lua is never followed by a mate that is not fighting
    function ops.step_point(mate, x, z) return A.ko_step(mate, x, z) end
    function ops.move_point(mate, x, z)
        local p = try(function() return mate:getPos() end)
        if p == nil then return false end
        local run = rawget(_G, 'xi') and xi.path and xi.path.flag and xi.path.flag.RUN or nil
        if rawget(_G, 'xi') and xi.navguard and xi.navguard.pathTo then return pcall(function() xi.navguard.pathTo(mate, x, p.y, z, run) end) end
        return pcall(function() if run then mate:pathTo(x, p.y, z, run) else mate:pathTo(x, p.y, z) end end)
    end
    -- mounted master: the squad moves at his speed (SQ-J142)
    function ops.mounted(e)
        local id = rawget(_G, 'xi') and xi.effect and xi.effect.MOUNTED
        return id ~= nil and try(function() return e:hasStatusEffect(id) end) == true
    end
    function ops.speed(e) return try(function() return e:getSpeed() end) end
    function ops.move_speed(e)
        local mod = rawget(_G, 'xi') and xi.mod and xi.mod.MOVE_SPEED_OVERRIDE
        return mod and try(function() return e:getMod(mod) end) or 0
    end
    function ops.set_move_speed(e, v)
        local mod = rawget(_G, 'xi') and xi.mod and xi.mod.MOVE_SPEED_OVERRIDE
        if mod == nil then return false end
        pcall(function() e:setMod(mod, v) e:recalculateStats() end)
        return true
    end
    function ops.job_id(e) return try(function() return e:getMainJob() end) end
    function ops.sub_job_id(e) return try(function() return e:getSubJob() end) end
    function ops.gm(e) return (try(function() return e:getGMLevel() end) or 0) > 0 end
    function ops.squad(m)
        local ok, list = pcall(GetSquad, try(function() return m:getID() end))
        return ok and type(list) == 'table' and list or {}
    end
    function ops.set_job_level(mateId, job, level)
        if rawget(_G, 'SetSquadJob') == nil then return false end
        return pcall(SetSquadJob, mateId, job, level, 0)
    end
    function ops.get(mate, name) return try(function() return mate:getLocalVar(name) end) or 0 end
    function ops.set(mate, name, v) pcall(function() mate:setLocalVar(name, v) end) end
    function ops.cv(name) return master and try(function() return master:getCharVar(name) end) or 0 end
    return ops
end

return A
