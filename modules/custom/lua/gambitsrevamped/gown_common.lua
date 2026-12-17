-----------------------------------
-- Gambits Revamped (U2) common helpers H, shared rows, and the U1 Bard machinery (song queue, movement), moved here unchanged.
-- Loaded by gambits_own.lua: require('modules/custom/lua/gambitsrevamped/gown_common'). Job files (gown_jobs/<JOB>.lua) require it too and get the
-- same table. Jobs may use only these helpers plus plain mob methods. Not a Module: it registers nothing and overrides nothing.
--
-- Everything in the "U1" sections is the proven U1 code (gambits_own.lua md5 b7544272fa930a58ddb84d4269890264), copied as is.
-- Additions are marked "U2".
-----------------------------------
local H = {}

-- the host adapter: the only module that touches Squads (identity, owner switch, recall, seam handshake)
local okHost, host = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_host')
if not okHost or type(host) ~= 'table' then
    print('[gown] error: gown_host did not load: ' .. tostring(host))
    host = { slotOf = function() return 0 end, isMate = function() return false end, seamOk = function() return false end,
             keyOf = function() return 0 end, roster = function() return {} end, idForSlot = function() return nil end,
             slotForId = function() return nil end, squadsCampSpot = function() return nil end,
             ownerOf = function() return 0 end, setOwner = function() return 0 end, isOwnedByGambits = function() return false end,
             mates = function() return {} end, mateOf = function() return nil end, recallAll = function() return 0, false end,
             party = function() return {} end, seamInfo = function() return 'gown_host missing' end, hookSeen = function() return false end,
             SEAM_VERSION = 1, caps = {}, wsList = function() return nil end, wsSelect = function() return nil end,
             wsAvailable = function() return false end, pullPhase = function() return 0 end, campNoRest = function() return false end,
             campState = function() return 0, 0 end, camp = function() return { on = false, pull_phase = 0 } end,
             STOCK = { camp = 'SQUAD_CAMP', meal_id = 'SQUAD_FOOD_ID', meal_fx = 'SQUAD_FOOD_FX', meal_until = 'SQUAD_FOOD_UNTIL' } }
end
H.host = host

GAMBITS_OWN = GAMBITS_OWN or {}
local O = GAMBITS_OWN

-- >>> SHARED RULES (0.1.3 consolidation decisions). ONE source: this block of core/server/gown_common.lua. tools/gen_shared_rules.py copies the lines
-- between the two marker lines byte for byte into core/addon/GambitsRevamped/gr_player.lua (the add-on is another Lua state and cannot require a server
-- file), and tests/engine/test_shared_rules.py fails when the copy differs. Pure Lua: no server or client call in here. The reasons for every set and rule
-- are in docs/ENGINE_CONSOLIDATION_NOTES.md ("Owner decisions").
local SHARED = (function()
    local S = {}
    local function setOf(list) local s = {} for _, j in ipairs(list) do s[j] = true end return s end
    -- job ids: WAR 1 MNK 2 WHM 3 BLM 4 RDM 5 THF 6 PLD 7 DRK 8 BST 9 BRD 10 RNG 11 SAM 12 NIN 13 DRG 14 SMN 15 BLU 16 COR 17 PUP 18 DNC 19 SCH 20 GEO 21 RUN 22
    local R = {}
    -- THE tank and THE healer (decision 5): ordered lists, the first one present in the party is the one a line means
    R.tank = { 7, 22, 13, 1, 8 }            -- PLD RUN NIN WAR DRK: the jobs with a hate kit of their own (Flash / runes / Utsusemi / Provoke / Souleater + Provoke)
    R.healer = { 3, 20, 5 }                 -- WHM SCH RDM: the jobs with the Cure ladder, Raise and the -na spells of their own
    R.healerAny = setOf(R.healer)           -- the same members as a set
    R.healerMove = { 3 }                    -- MOVEMENT ONLY (frozen): the Bard's song kind and Ballad trip and a stand line anchored on / next to the healer
                                            -- still mean a WHM, as before the decision (movement and Bard positions are frozen for this release)
    R.caster = setOf({ 3, 4, 5, 15, 20, 21 })               -- WHM BLM RDM SMN SCH GEO
    R.nuker = setOf({ 4, 5, 20, 21 })                       -- the casters that burst (gown_sc.lua)
    R.nonMelee = setOf({ 3, 4, 5, 10, 15, 20, 21 })         -- the casters plus BRD: they do not close to melee
    R.noEngage = setOf({ 3, 4, 15, 20, 21 })                -- the stock engage gate keeps them off the foe
    R.mpMelee = setOf({ 7, 8, 16 })                         -- the melee jobs that spend MP (PLD DRK BLU: the Ballad rule)
    R.ddRank = { [12] = 1, [1] = 2, [8] = 3, [2] = 4, [14] = 5, [13] = 6, [9] = 7, [16] = 8, [17] = 9, [18] = 10, [19] = 11, [11] = 12, [6] = 20 }
    R.dd = {}
    for j in pairs(R.ddRank) do R.dd[j] = true end
    -- the front line (decision 1): COR fights in melee to build TP and steps back to shoot her weapon skills, so she is melee AND ranged. RNG is
    -- ranged (she may melee now and then, no shipped line treats her as melee): not here. `front` is the same table (it used to leave COR out).
    R.melee = setOf({ 1, 2, 6, 7, 8, 9, 12, 13, 14, 16, 17, 18, 19, 22 })
    R.front = R.melee
    S.ROLE = R
    -- is `job` in role set `name`? (the ordered lists and the sets alike)
    function S.has(name, job)
        local s = R[name]
        if type(s) ~= 'table' or job == nil then return false end
        if s == R.ddRank then return s[job] ~= nil end
        if s[job] == true then return true end
        for _, j in ipairs(s) do if j == job then return true end end
        return false
    end
    -- THE SETTINGS READ (decision 3, one rule for every hp_ / mp_ word, server and add-on): the row's live setting, then the row's own saved key, then
    -- the number `n`, then `default` of the line, then the word's own default. `key` names the setting; `n = '@name'` is the same as key = 'name';
    -- a number `n` next to a key is that key's default. read(key, fallback, otherRow) answers the live / saved part (nil read: no settings).
    function S.limit(a, default, read)
        a = a or {}
        local n, key = a.n, a.key
        if type(n) == 'string' and n:sub(1, 1) == '@' then key, n = key or n:sub(2), nil end
        local fb = tonumber(n)
        if fb == nil then fb = tonumber(a.default) end
        if fb == nil then fb = default end
        if key ~= nil and read ~= nil then return tonumber(read(key, fb, a.row)) or fb end
        return fb
    end
    -- THE PERCENT TEST (decision 2): strict (under / over) unless the line says inclusive = true. nil when the value or the limit cannot be read.
    function S.below(v, n, inclusive)
        if v == nil or n == nil then return nil end
        if inclusive then return v <= n end
        return v < n
    end
    function S.above(v, n, inclusive)
        if v == nil or n == nil then return nil end
        if inclusive then return v >= n end
        return v > n
    end
    -- WHOSE MP FIRST (decision 3): a line that reads someone else's MP tries the healer first, then the tank, then the other mages. Within a rank the
    -- lowest MP first, then the party order. jobOf(e) and mpOf(e) read a member.
    function S.mpRank(job)
        if S.has('healer', job) then return 1 end
        if S.has('tank', job) then return 2 end
        return 3
    end
    function S.mpOrder(list, jobOf, mpOf)
        local keyed = {}
        for i, e in ipairs(list) do keyed[i] = { e = e, r = S.mpRank(jobOf(e)), m = mpOf(e) or 100, i = i } end
        table.sort(keyed, function(x, y)
            if x.r ~= y.r then return x.r < y.r end
            if x.m ~= y.m then return x.m < y.m end
            return x.i < y.i
        end)
        local out = {}
        for i, x in ipairs(keyed) do out[i] = x.e end
        return out
    end
    -- WHO IS RAISED FIRST (decision 4): the healers (in the healer order: WHM, SCH, RDM), then everyone else in party order
    function S.koOrder(list, jobOf)
        local keyed = {}
        for i, e in ipairs(list) do
            local r = #R.healer + 1
            for k, j in ipairs(R.healer) do if jobOf(e) == j then r = k break end end
            keyed[i] = { e = e, r = r, i = i }
        end
        table.sort(keyed, function(x, y) if x.r ~= y.r then return x.r < y.r end return x.i < y.i end)
        local out = {}
        for i, x in ipairs(keyed) do out[i] = x.e end
        return out
    end
    return S
end)()
-- <<< SHARED RULES
H.RULES = SHARED      -- the shared rules table (H.SHARED is another thing: the shared rows list)

local BRD = 10
local CASTER_JOBS = SHARED.ROLE.caster      -- WHM BLM RDM SMN SCH GEO
-- ("the bard should cast Ballad no matter what") Ballad is for everyone who spends MP: the mage jobs plus the melee jobs that cast (PLD DRK BLU).
local MP_EXTRA = SHARED.ROLE.mpMelee
local function mpUser(e)
    local job = e:getMainJob()
    if not (CASTER_JOBS[job] or MP_EXTRA[job]) then return false end
    local ok, mx = pcall(function() return e:getMaxMP() end)
    return (not ok) or mx == nil or mx > 0
end

-- song ladders: { level, spell name, fallback id }; the highest the mate's level allows is sung
-- song ladders: spell names and the server DATABASE levels (sql/spell_list.sql), highest level first
local LADDER = {
    MARCH    = { effect = 'MARCH',    { 60, 'VICTORY_MARCH' }, { 29, 'ADVANCING_MARCH' } },
    MINUET   = { effect = 'MINUET',   { 63, 'VALOR_MINUET_IV' }, { 43, 'VALOR_MINUET_III' }, { 23, 'VALOR_MINUET_II' }, { 3, 'VALOR_MINUET' } },
    BALLAD   = { effect = 'BALLAD',   tier = 2, { 55, 'MAGES_BALLAD_II' }, { 25, 'MAGES_BALLAD' } },
    -- the SECOND Ballad on the mages: plain Ballad beside Ballad II, so only from the level Ballad II is learned
    BALLAD1  = { effect = 'BALLAD',   tier = 1, { 55, 'MAGES_BALLAD' } },
    MADRIGAL = { effect = 'MADRIGAL', { 51, 'BLADE_MADRIGAL' }, { 11, 'SWORD_MADRIGAL' } },
    MINNE    = { effect = 'MINNE',    { 61, 'KNIGHTS_MINNE_IV' }, { 41, 'KNIGHTS_MINNE_III' }, { 21, 'KNIGHTS_MINNE_II' }, { 1, 'KNIGHTS_MINNE' } },
    PAEON    = { effect = 'PAEON',    { 45, 'ARMYS_PAEON_IV' }, { 35, 'ARMYS_PAEON_III' }, { 15, 'ARMYS_PAEON_II' }, { 5, 'ARMYS_PAEON' } },
}
-- yalms a buff song reaches from a squad Bard on this server. The real radius is 26 (SquadSongReach: scripts/combat/basic/magic_aoe.lua line 157, `songRadius = math.max(songRadius, 26)`
-- for a squad Bard's Pianissimo-kind songs, and gambits_reach.h line 78; the old 9 was the player's 10 less a margin). The song lands only on mates inside it under the
-- 'retail' buff range (settings map.TRUST_AOE_RANGE, the launcher's Buff range) and on every mate under 'extended'. SONG_MARGIN: members move during the 8 s cast.
-- a Bard Gambits runs sings at the retail 10 yalms (gambits_own.lua takes Squads' 26 off her), so each group keeps its own two songs
H.SONG_RADIUS, H.SONG_MARGIN, H.SONG_ALL = 10, 1, 60
local function songRange()
    local ok, v = pcall(function() return xi.settings.map.TRUST_AOE_RANGE end)
    if ok and v == 'extended' then return H.SONG_ALL end      -- every mate hears every song: nobody is out of reach
    return H.SONG_RADIUS - H.SONG_MARGIN
end
H.songRange = songRange
local MIN_GAP = 40   -- seconds before the same song is sung again, even if someone still lacks it
local RESING = 105  -- seconds between songs of one kind; a song that is gone from someone is sung at once

-- ("It still has ALL that noise, clear it all out.") By default the server log gets ONLY one line per action a mate
-- takes ('<Name> casts|uses|sings|engages|shoots|pulls|goes ... (row <id>)') and errors. Everything else (walks, eats, holds, weapon
-- skill selection, once-notes, warnings) prints only while !gown debug is on.
-- 'cures' is in the list too: a cure row prints the effective threshold it used, so a run shows the setting instead of assuming it.
local ACTION_VERBS = { casts = true, uses = true, sings = true, engages = true, shoots = true, pulls = true, goes = true, cures = true, walks = true, arrives = true }      -- (round 4) walks and arrivals are logged too: a live log shows where a mate is sent
local function loud(text)
    if O.debug then return true end
    text = tostring(text)
    if text:find('^error') then return true end
    local verb = text:match('^%S+ (%a+) ')
    return verb ~= nil and ACTION_VERBS[verb] == true
end
local function say(text) if loud(text) then print('[gown] ' .. text) end end
local function dbg(text) if O.debug then print('[gown] ' .. text) end end
-- every action log line names the gambit row it came from: ' (row <id>)' (the row being evaluated, or the id the caller passes)
local function rowTag(mob, id)
    if id == nil then
        local cur = H ~= nil and H.current ~= nil and mob ~= nil and H.current[mob:getID()] or nil
        local row = cur ~= nil and cur.ctx ~= nil and cur.ctx.row or nil
        id = row ~= nil and row.id or nil
    end
    return id ~= nil and (' (row ' .. tostring(id) .. ')') or ''
end

local function spellFor(kind, level)
    for _, row in ipairs(LADDER[kind]) do
        if level >= row[1] and xi.magic.spell ~= nil and xi.magic.spell[row[2]] ~= nil then
            return xi.magic.spell[row[2]], row[2]
        end
    end

    return nil
end

local function party(mob)
    local out = {}
    local master = mob:getMaster()
    if master == nil then return out end
    local ok, list = pcall(function() return master:getPartyWithTrusts() end)
    for _, e in pairs(ok and list or {}) do out[#out + 1] = e end
    return out
end

-- the ability ids drop an apostrophe (WARRIORS_CHARGE) where the game's effect names write it as _S (WARRIOR_S_CHARGE)
local EFFECT_ALIAS = { WARRIORS_CHARGE = 'WARRIOR_S_CHARGE' }
local function hasEffect(e, name)
    local id = xi.effect[name]
    if id == nil and EFFECT_ALIAS[name] ~= nil then id = xi.effect[EFFECT_ALIAS[name]] end
    return id ~= nil and e:hasStatusEffect(id)
end

H.TWO_BALLADS = 55
function H.isBallad(kind) return kind == 'BALLAD' or kind == 'BALLAD1' end
-- does `e` hold this song of hers? From 55 the two Ballads are one effect at two tiers, so the tier is read (without it: any Ballad counts)
function H.hasSong(mob, e, kind)
    local lad = LADDER[kind]
    if lad.tier ~= nil and mob:getMainLvl() >= H.TWO_BALLADS then
        local id = xi.effect[lad.effect]
        local ok, found = pcall(function()
            for _, st in pairs(e:getStatusEffects()) do
                if st:getEffectType() == id and st:getTier() == lad.tier then return true end
            end
            return false
        end)
        if ok then return found end
    end
    return hasEffect(e, lad.effect)
end

-- SETTINGS you can change live: !gown set <slot> <row> <key> <value>. Stored on the master (GOWN_C_<slot>_<row>_<key> = value*10+1, 0 = not set).
-- Keys: gap, resing, lead (seconds; resing and lead are the estimate, used only when the server cannot report a song's time left), left (seconds
-- of a song left when she sings it again, default 25), range, edge, min (yalms), share (percent of the group in reach), giveup (seconds).
local KEYS = { farstance = true, tank_run = true, gap = true, resing = true, lead = true, left = true, range = true, edge = true, min = true, share = true, giveup = true }
-- (audit) the thresholds the job rows read through their own cfg() (hp, mp, cap, count, retry, hi, kos, dist, yellow, solo, window, dump, by,
-- mp_ko) and the shared rows' H.opt keys (stuck, skip, backoff, recast): !gown set refused every one of them, so Advanced could not tune them
for _, k in ipairs({ 'hp', 'mp', 'mp_ko', 'cap', 'count', 'retry', 'hi', 'kos', 'dist', 'yellow', 'solo', 'window', 'dump', 'by', 'stuck', 'skip',
                     'backoff', 'recast' }) do KEYS[k] = true end
local function cfg(mob, rowId, key, default)
    local master = mob:getMaster()
    local slot = host.keyOf(mob)
    if master == nil or slot == 0 or rowId == nil then return default end
    local cur = H.current and H.current[mob:getID()]
    local r = cur and cur.byId and cur.byId[rowId]
    if r and r.namedOn ~= nil then return (r.keys and r.keys[key]) or default end
    local v = master:getCharVar(string.format('GOWN_C_%d_%s_%s', slot, rowId, key)) or 0
    if v == 0 then return default end
    return (v - 1) / 10
end

-- is anyone in the party fighting?
local function fighting(list)
    for _, e in ipairs(list) do
        if e:isEngaged() then return true end
    end

    return false
end

-- MOVEMENT (same primitives as squad_bard_walk.lua, which was proven in game): hold the mate's own following, path to a sticky spot.
-- local vars are uint32: positions are stored as floor(v * 10) + POS_OFF so negative coordinates do not wrap
local POS_OFF = 10000000
local MOVE = { arrive = 1.5, retarget = 5, logEvery = 10 }
local function flat(a, b)
    local dx, dz = a.x - b.x, a.z - b.z
    return math.sqrt(dx * dx + dz * dz)
end

-- TERRAIN (Cape Teriggan: "no clipping is broken too, I am seeing them run into mountains"). The navmesh checks of the Wall Safe engine
-- (xi.navguard: isNavigablePoint, a straight line ON the walking map) let a hop land on any walkable patch within 2.5 yalms of her height, so a
-- straight hop towards a spot behind a rock or up a hill went on into the slope. The zone also answers two questions about the real ground
-- (lua_zone.cpp, v0.4.15 and later): lineOfSight(a, b), the collision mesh ray entity:canSee uses, and canReach(a, b), a walkable navmesh route.
-- A hop now lands only where the walking map is, the line to it is open on the map AND through the collision mesh, and it gets her closer; the
-- straight hop is tried first (open ground: the same hop as before), then turns of 30 to 90 degrees, then half steps. None: she does not hop.
-- Without the navmesh API she never hops (it was a raw setPos straight through whatever stood there).
H.TERRAIN = { turns = { 0, 30, -30, 60, -60, 90, -90 }, lens = { 1, 0.5 }, dy = { 0, 1.5, -1.5 }, gain = 0.25, low = 1.4 }
-- the zone of an entity, or nil
function H.zoneOf(e)
    local ok, z = pcall(function() return e:getZone() end)
    return ok and z or nil
end
-- the walking-map height at (x, z) within the dy band around y: y found, false (no ground there), or nil (cannot be told)
function H.groundAt(zone, x, y, z, dys)
    if zone == nil or y == nil then return nil end
    local okF, fn = pcall(function() return zone.isNavigablePoint end)
    if not okF or fn == nil then return nil end
    for _, dy in ipairs(dys or H.TERRAIN.dy) do
        local ok, res = pcall(fn, zone, { x = x, y = y + dy, z = z })
        if not ok then return nil end
        if res then return y + dy end
    end
    return false
end
-- is the straight line a -> b open through the real ground (collision mesh)? true / false, nil when the zone cannot tell
function H.losClear(zone, a, b)
    if zone == nil then return nil end
    local okF, fn = pcall(function() return zone.lineOfSight end)
    if not okF or fn == nil then return nil end
    local ok, res = pcall(fn, zone, { x = a.x, y = a.y, z = a.z }, { x = b.x, y = b.y, z = b.z })
    if not ok then return nil end
    return res == true
end
-- lineOfSight raises both ends 2 yalms, so it passes over a low rail. A second ray at about 0.6 yalm above the feet (y grows downward) does not.
function H.lowClear(zone, a, b)
    local d = H.TERRAIN.low
    return H.losClear(zone, { x = a.x, y = a.y + d, z = a.z }, { x = b.x, y = b.y + d, z = b.z })
end
-- the nearest point of the walking map ({ x, y, z }, with its real height), or nil when the zone cannot tell
function H.meshPoint(zone, p)
    if zone == nil then return nil end
    local ok, res = pcall(function() return zone:findClosestNavPoint({ x = p.x, y = p.y, z = p.z }) end)
    if ok and type(res) == 'table' and res.x ~= nil and res.y ~= nil and res.z ~= nil then return res end
    return nil
end
-- the real ground height at (x, z) near y: the band probe of groundAt is a yalm wide, so a hop on a slope left her up to a yalm inside the hill
function H.surfaceY(zone, x, y, z)
    local c = H.meshPoint(zone, { x = x, y = y, z = z })
    if c ~= nil and math.abs(c.x - x) <= 0.6 and math.abs(c.z - z) <= 0.6 and math.abs(c.y - y) <= 1.5 then return c.y end
    return y
end
-- where one hop of at most `step` yalms from p towards goal lands: x, y, z, or nil (no open ground that gets her closer: she stays put)
function H.hopLanding(zone, p, goal, step, nav)
    if zone == nil or p == nil or goal == nil then return nil end
    local dx, dz = goal.x - p.x, goal.z - p.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.05 then return nil end
    local base = math.atan2(dz, dx)
    local seg = nav ~= nil and nav.segClear or nil
    for _, len in ipairs(H.TERRAIN.lens) do
        local s = math.min(d, step) * len
        for _, deg in ipairs(H.TERRAIN.turns) do
            local a = base + math.rad(deg)
            local nx, nz = p.x + math.cos(a) * s, p.z + math.sin(a) * s
            local gy = H.groundAt(zone, nx, p.y, nz)
            if gy == nil then return nil end         -- no navmesh answer at all: never force a position
            local land = { x = nx, y = gy and H.surfaceY(zone, nx, gy, nz) or p.y, z = nz }
            if gy ~= false and (deg == 0 or flat(land, goal) < d - H.TERRAIN.gain)
                and (seg == nil or seg(zone, p, land) ~= false) and H.losClear(zone, p, land) ~= false and H.lowClear(zone, p, land) ~= false then
                return nx, land.y, nz
            end
        end
    end
    return nil
end

-- THE STANCE OF A HELD MATE. A stand line holds her with TRUST_DISTANCE = NO_MOVE so the controller's own following and range keeping stay
-- off. NO_MOVE has one more rule in the controller (trust_controller.cpp, DoCombatTick): a mate farther than its CastingDistance (15 yalms) from her
-- MASTER or from her target is walked to 9 yalms from the target, every tick. With the player standing back (a mage or a ranger playing with a mate
-- tank, 14 yalms from the foe) every spot behind the foe is past 15 from him: the Thief and the Samurai reached their spot, were pulled out to 9
-- yalms, walked back, and so on (in weapon reach 35 of 100 s); a backline 11 yalms behind a tank who stands 4 or more from the foe is past 15 from
-- the foe and went the same way. Where that rule would fire (where she stands NOW is past the 15 yalms, less a yalm of margin), she is held with
-- the controller's own "keep N yalms from the target" stance instead (any positive TRUST_DISTANCE). The controller leaves a mate alone while she is
-- within 2.5 yalms of N and otherwise sends her to a random point of that ring, so N is where she is now, leaning up to `lean` yalms toward her
-- spot: she stays inside the band while she walks, and the stand line owns where on the ring she stands. Inside the 15 yalms nothing changes
-- (NO_MOVE, as before): the controller does not move her at all there, whatever her spot.
H.HOLD = { cast = 15, margin = 1, max = 30, lean = 2 }
local function holdStance(mob, foe, spot)
    local noMove = xi.trust and xi.trust.movementType and xi.trust.movementType.NO_MOVE
    if noMove == nil or foe == nil then return noMove end
    local okM, me = pcall(function() return mob:getPos() end)
    local okF, fp = pcall(function() return foe:getPos() end)
    if not okM or not okF or me == nil or fp == nil then return noMove end
    local goal = (type(spot) == 'table' and spot.x ~= nil and spot.z ~= nil) and spot or me
    local limit = H.HOLD.cast - H.HOLD.margin
    local okP, mp = pcall(function() return mob:getMaster():getPos() end)
    if not okP then mp = nil end
    local dcur = flat(me, fp)
    local far = dcur > limit or (mp ~= nil and flat(me, mp) > limit)
    if not far then return noMove end
    local lean = math.max(-H.HOLD.lean, math.min(H.HOLD.lean, flat(goal, fp) - dcur))
    return math.max(1, math.min(H.HOLD.max, math.floor(dcur + lean + 0.5)))
end
H.holdStance = holdStance

-- WHO GETS THE POSITIVE STANCE. The stance above is's: the Thief, the Samurai, the Ninja and the Ranger need it (a stand line behind the foe
-- past the controller's 15 yalm NO_MOVE pull-back), and they follow after Stop all with it. A caster (WHM BLM RDM SMN SCH GEO) did not: on the engine
-- (MP-036, MP-041) a caster held with a positive TRUST_DISTANCE (22, GOWN_STANCE 122) stayed where she was after Stop all, while with no stance write
-- she followed. So a caster is held as before (NO_MOVE, restored on release) unless the player turns the stance on for her:
-- `!gown set <slot> hold farstance 1` (0 or `default` = off). With it on, a Stop all may leave her standing still: the reply and `!gown status`
-- say so. Held mates inside the 15 yalms are NO_MOVE for everyone, as before.
function H.farStanceOn(mob)
    local ok, v = pcall(cfg, mob, 'hold', 'farstance', 0)
    return ok and type(v) == 'number' and v >= 1
end

function H.stanceAllowed(mob)
    local okJ, job = pcall(function() return mob:getMainJob() end)
    if not okJ or not CASTER_JOBS[job] then return true end
    return H.farStanceOn(mob)
end

local function hold(mob, on, foe, spot)
    local held = mob:getLocalVar('GOWN_HELD') == 1
    if on then
        -- a caller that does not name the foe (H.holdPos, a hold line): the monster she is fighting, so the stance is right from the first tick
        if foe == nil then
            local okT, t = pcall(function() return mob:getTarget() end)
            if okT and t ~= nil then
                local okK, isMob = pcall(function() return t:isMob() end)
                if okK and isMob == true then foe = t end
            end
        end

        local want = holdStance(mob, foe, spot)
        if want == nil then return end
        if want > 0 and not H.stanceAllowed(mob) then want = xi.trust.movementType.NO_MOVE end      -- a caster without the switch: NO_MOVE, as before
        if not held then
            mob:setLocalVar('GOWN_PREV', mob:getMobMod(xi.mobMod.TRUST_DISTANCE))
            mob:setLocalVar('GOWN_HELD', 1)
            H.setMod(mob, xi.mobMod.TRUST_DISTANCE, want)
            mob:setLocalVar('GOWN_STANCE', want + 100)
        elseif foe ~= nil and mob:getLocalVar('GOWN_STANCE') ~= want + 100 then
            -- held already: only a caller that knows the foe (a stand line) changes the stance; a plain hold keeps what the line chose
            if H.setMod(mob, xi.mobMod.TRUST_DISTANCE, want) then mob:setLocalVar('GOWN_STANCE', want + 100) end
        end
    elseif not on and held then
        mob:setLocalVar('GOWN_HELD', 0)
        local stance = mob:getLocalVar('GOWN_STANCE')
        local prev = mob:getLocalVar('GOWN_PREV')
        H.setMod(mob, xi.mobMod.TRUST_DISTANCE, prev, true)
        -- read-back: a stance the guarded writer would not undo (a value it did not recognise) is still taken off, so the follow tick gets her back
        if stance > 100 then
            local okC, cur = pcall(function() return mob:getMobMod(xi.mobMod.TRUST_DISTANCE) end)
            if okC and cur == stance - 100 and cur > 0 and cur ~= prev then pcall(function() mob:setMobMod(xi.mobMod.TRUST_DISTANCE, prev) end) end
            mob:setLocalVar('GOWN_STANCE', 0)
        end
    end
end

local function releaseMove(mob)
    hold(mob, false)
    mob:setLocalVar('GOWN_HAS', 0)
end

-- a held mate's stance follows where she stands, every tick of a fight, whether or not a stand line ran this tick (a line that says "in place"
-- does not run, and she may have arrived past the 15 yalms since it last did)
-- (live 12/14 19:18:55: the owner walked away from the training dummy; the Bard and the Samurai followed, the Black Mage, the Thief and the White Mage stood still) the foe kept fighting a mate, so the
-- party still counted as fighting and every stand line kept its hold (TRUST_DISTANCE NO_MOVE or a stance ring): the stock follow never moved them. The master is out
-- of the fight when he is not engaged and stands more than H.LEFT_FIGHT yalms from the foe (past spell range: a mage standing back to cast is still in it). Then no
-- stand line holds a mate and she follows him. The Bard is left as she is (her song walks are proven in game and she followed).
H.LEFT_FIGHT = 22
function H.leftFight(mob, foe)
    if foe == nil then return false end
    local ok, out = pcall(function()
        if mob:isPC() or mob:getMainJob() == 10 then return false end
        local master = mob:getMaster()
        if master == nil or master:isEngaged() ~= false then return false end
        local mp, fp = master:getPos(), foe:getPos()
        return mp ~= nil and fp ~= nil and flat(mp, fp) > H.LEFT_FIGHT
    end)
    return ok and out == true
end

function H.holdRefresh(mob, foe)
    if foe == nil or H.isPC(mob) or mob:getLocalVar('GOWN_HELD') ~= 1 then return false end
    if H.leftFight(mob, foe) then releaseMove(mob) return false end
    hold(mob, true, foe, nil)
    return true
end

-- goals: each returns a point {x, z} or nil (nothing to do). `foe` is the party's target.
local GOAL = {}
H.GOAL = GOAL      -- (test seam: a harness adds a goal of its own)

-- U2: the bard spot finder, INLINED from squad_bard_walk.lua (SQUAD_BARD_WALK.spot, the player + the author 2026-11-21, proven in game with U1) so
-- Gambits has no runtime dependency on it. Same defaults as its cfg: safe 14, behind 3, range 9, mid 5.
-- group 0 = next to the fighters (the DDs and the tank); group 1 = behind the casters, pulled in until every caster is within range.
local SPOT = { safe = 14, behind = 3, range = 9, mid = 5 }
local SPOT_MAGES = { [3] = true, [4] = true, [5] = true, [15] = true, [20] = true, [21] = true } -- WHM BLM RDM SMN SCH GEO
local function bardSpot(bard, others, foe, group)
    if #others == 0 then return nil end
    local mages, fighters = {}, {}
    for _, p in ipairs(others) do
        if SPOT_MAGES[p:getMainJob()] then mages[#mages + 1] = p else fighters[#fighters + 1] = p end
    end

    local pool = (group == 1 and #mages > 0) and mages or (#fighters > 0 and fighters or others)
    local sx, sz = 0, 0
    for _, p in ipairs(pool) do
        local q = p:getPos()
        sx, sz = sx + q.x, sz + q.z
    end

    local c = { x = sx / #pool, z = sz / #pool }
    local fp = foe:getPos()
    local d = flat(c, fp)
    if d < 0.1 then return nil end

    local ux, uz = (c.x - fp.x) / d, (c.z - fp.z) / d
    if group ~= 1 or #mages == 0 then
        if d >= SPOT.mid then return c end
        return { x = fp.x + ux * SPOT.mid, z = fp.z + uz * SPOT.mid }
    end

    local function ok(s)
        for _, p in ipairs(pool) do
            if flat(s, p:getPos()) > SPOT.range then return false end
        end
        return true
    end

    local want = math.max(SPOT.safe, d + SPOT.behind)
    local s = { x = fp.x + ux * want, z = fp.z + uz * want }
    while not ok(s) and want > d do
        want = want - 1
        s = { x = fp.x + ux * want, z = fp.z + uz * want }
    end

    return s
end

-- ("she moves to a spot from which all of them are in reach") the middle of the fighters (the tank and the damage dealers, the player
-- included), kept out of the foe's front cone and at least SPOT.mid yalms from the foe, and inside her song reach of every one of them. The middle is
-- used when it qualifies; else the point on a ring around the foe (5 to 8 yalms, outside the front cone) from which the farthest fighter is nearest.
local SONG_TRACK, FRONT_CONE = 25, 32       -- fighters farther than SONG_TRACK yalms are not part of the group; the foe's front cone, in units (+-45 degrees)
local function inFront(fp, p)
    if fp.rot == nil then return false end
    local ang = (-math.atan2(p.z - fp.z, p.x - fp.x) * 128 / math.pi - fp.rot) % 256
    if ang > 128 then ang = ang - 256 end
    return math.abs(ang) < FRONT_CONE
end

GOAL.song_spot = function(mob, foe, arg)
    local others, fighters = {}, {}
    local me = mob:getPos()
    for _, e in ipairs(party(mob)) do
        if e ~= mob and e:isAlive() then
            others[#others + 1] = e
            if H.groupOf ~= nil and H.groupOf(e) == 'fighters' and e:getMainJob() ~= 10 and e:getZoneID() == mob:getZoneID() and flat(e:getPos(), me) <= SONG_TRACK then
                fighters[#fighters + 1] = e:getPos()
            end
        end
    end

    if #fighters == 0 then return bardSpot(mob, others, foe, 0) end      -- no fighter: beside whoever is there (the older rule)
    local fp = foe:getPos()
    local sx, sz = 0, 0
    for _, p in ipairs(fighters) do sx, sz = sx + p.x, sz + p.z end
    local c = { x = sx / #fighters, z = sz / #fighters }
    local reach = songRange() - 1.5
    local function worst(p)
        local w = 0
        for _, q in ipairs(fighters) do
            local d = flat(p, q)
            if d > w then w = d end
        end

        return w
    end

    local function usable(p) return flat(p, fp) >= SPOT.mid and not inFront(fp, p) end
    if usable(c) and worst(c) <= reach then return c end
    local best, bestW
    for r = SPOT.mid, SPOT.mid + 3 do
        for k = 0, 17 do
            local a = k * math.pi / 9
            local p = { x = fp.x + r * math.cos(a), z = fp.z + r * math.sin(a) }
            if not inFront(fp, p) then
                local w = worst(p)
                if bestW == nil or w < bestW - 0.01 or (math.abs(w - bestW) <= 0.01 and flat(p, c) < flat(best, c)) then best, bestW = p, w end
            end
        end
    end

    return best or c
end

GOAL.keep_from_foe = function(mob, foe, arg)      -- stand N yalms from the foe on the line to where she is
    local n = tonumber(arg) or 12
    local me, fp = mob:getPos(), foe:getPos()
    local d = flat(me, fp)
    if d < 0.1 then return nil end
    return { x = fp.x + (me.x - fp.x) / d * n, z = fp.z + (me.z - fp.z) / d * n }
end

GOAL.stay_near = function(mob, foe, arg)          -- within N yalms of the master
    local n = tonumber(arg) or 8
    local master = mob:getMaster()
    if master == nil then return nil end
    local me, mp = mob:getPos(), master:getPos()
    local d = flat(me, mp)
    if d <= n then return nil end
    return { x = mp.x + (me.x - mp.x) / d * (n - 1), z = mp.z + (me.z - mp.z) / d * (n - 1) }
end

-- find a party member by job, in priority order (the tank and healer orders of SHARED.ROLE above: PLD RUN NIN WAR DRK; WHM SCH RDM)
local TANK_JOBS = SHARED.ROLE.tank      -- PLD, RUN (the Rune Fencer tanks), NIN, WAR, DRK
local function findByJobs(mob, jobs)
    for _, j in ipairs(jobs) do
        for _, e in ipairs(party(mob)) do
            if e ~= mob and e:isAlive() and e:getMainJob() == j and e:getZoneID() == mob:getZoneID() then return e end
        end
    end
end

-- a point `n` yalms behind a member, seen from the foe (so she stands close but not in the foe's face)
local function behindMember(member, foe, n)
    local p, f = member:getPos(), foe:getPos()
    local d = flat(p, f)
    if d < 0.5 then return { x = p.x, z = p.z } end
    return { x = p.x + (p.x - f.x) / d * n, z = p.z + (p.z - f.z) / d * n }
end

GOAL.near_tank = function(mob, foe, arg)
    local t = findByJobs(mob, TANK_JOBS)
    if t == nil then return GOAL.song_spot(mob, foe, arg) end      -- no tank in the party: beside the fighters
    return behindMember(t, foe, tonumber(arg) or 3)
end

-- Ballad spot: inside song reach of the casters, never on top of them. The mages may stand far away, so she goes to the edge of her reach
-- (SONG_EDGE yalms from the middle of the casters) and stays out of SONG_MIN. A caster that is already in that band needs no step at all.
local SONG_EDGE, SONG_MIN = 7.5, 5
GOAL.near_healer = function(mob, foe, arg, line)
    local rowId = line and line.id
    local range, edge, minD = cfg(mob, rowId, 'range', songRange()), cfg(mob, rowId, 'edge', SONG_EDGE), cfg(mob, rowId, 'min', SONG_MIN)
    local casters, sx, sz = {}, 0, 0
    for _, e in ipairs(party(mob)) do
        if e ~= mob and CASTER_JOBS[e:getMainJob()] and e:isAlive() and e:getZoneID() == mob:getZoneID() then
            casters[#casters + 1] = e
            local p = e:getPos()
            sx, sz = sx + p.x, sz + p.z
        end
    end

    if #casters == 0 then return nil end
    local me = mob:getPos()
    local cx, cz = sx / #casters, sz / #casters
    -- already placed: every caster within reach and none too close
    local placed = true
    for _, e in ipairs(casters) do
        local d = mob:checkDistance(e)
        if d > range - 0.5 or d < minD then placed = false end
    end

    if placed then return nil end
    local d = flat(me, { x = cx, z = cz })
    if d < 0.1 then
        -- standing on the middle of them: step out away from the foe
        local fp = foe:getPos()
        local fd = flat({ x = cx, z = cz }, fp)
        if fd < 0.1 then return nil end
        return { x = cx + (cx - fp.x) / fd * edge, z = cz + (cz - fp.z) / fd * edge }
    end

    return { x = cx + (me.x - cx) / d * edge, z = cz + (me.z - cz) / d * edge }
end

GOAL.mage_spot = function(mob, foe, arg)
    -- beside the casters (the inlined spot finder, group 1): where Ballad is sung
    local others = {}
    for _, e in ipairs(party(mob)) do
        if e ~= mob and e:isAlive() then others[#others + 1] = e end
    end

    return bardSpot(mob, others, foe, 1)
end

-- U2: behind(member): `arg` is the member entity, or { member = e, n = yalms }. Same point as near_tank uses.
-- U2 (round 4): `n` yalms behind the FOE as seen from the tank (the side the foe's back is on while it faces the tank). arg = the
-- tank entity, or { tank = e, n = yalms }. behind(member) with member = the foe gave the foe's own position (she stood on it).
GOAL.behind_foe = function(mob, foe, arg)
    local tank, n = arg, 2.5
    if type(arg) == 'table' and arg.tank ~= nil then tank, n = arg.tank, tonumber(arg.n) or 2.5 end
    if foe == nil or tank == nil or type(tank) ~= 'table' and type(tank) ~= 'userdata' then return nil end
    local f, t = foe:getPos(), tank:getPos()
    local d = flat(f, t)
    if d < 0.5 then return nil end
    return { x = f.x + (f.x - t.x) / d * n, z = f.z + (f.z - t.z) / d * n }
end

GOAL.behind = function(mob, foe, arg)
    local member, n = arg, 3
    if type(arg) == 'table' and arg.member ~= nil then member, n = arg.member, tonumber(arg.n) or 3 end
    if member == nil or type(member) == 'number' or type(member) == 'string' then return nil end
    return behindMember(member, foe, n)
end

-- U2: Ballad MP gate. BRD.lua sets mp = 35 on sing_ballad in every tier (on the MAGES' MP); 0 = no gate (U1). Tune with !gown set <slot> sing_ballad mp <n>, or a tier row's
-- keys.mp default), a caster only counts as needing Ballad when its MP is at or under that percent.
local function rowDefault(mob, rowId, key, fallback)
    local cur = H.current and H.current[mob:getID()]
    local row = cur and cur.byId and cur.byId[rowId]
    if row ~= nil and row.keys ~= nil and row.keys[key] ~= nil then return row.keys[key] end
    return fallback
end

local function mpGateOk(mob, e, kind, line)
    if not H.isBallad(kind) then return true end
    local rowId = (line and line.id) or 'sing_ballad'
    local gate = cfg(mob, rowId, 'mp', (line and line.keys and line.keys.mp) or rowDefault(mob, rowId, 'mp', 0))
    if gate == nil or gate <= 0 then return true end
    local ok, mpp = pcall(function() return e:getMPP() end)
    return (not ok) or mpp == nil or mpp <= gate
end

-- Song slots (the player's two-song rule): a recipient never holds more songs than the Bard has slots. The server gives every Bard 2 (lua_base_entity.cpp
-- addBardSong: maxSongs = 2, +MAXIMUM_SONGS_BONUS), so slots = 2 + the mod, read live (an instrument or Clarion Call that adds a slot changes it at once).
-- Casters get Ballad and March, fighters March and Minuet; a third slot lets casters take Minuet and fighters any other song a row names.
local function songSlots(mob)
    local bonus = 0
    if xi ~= nil and xi.mod ~= nil and xi.mod.MAXIMUM_SONGS_BONUS ~= nil then
        local ok, v = pcall(function() return mob:getMod(xi.mod.MAXIMUM_SONGS_BONUS) end)
        if ok and type(v) == 'number' then bonus = v end
    end

    return 2 + bonus
end

local BASE_SONGS = { MARCH = true, MINUET = true, BALLAD = true, BALLAD1 = true }
-- a wanted song (asked for in chat, or picked by the Tactician) takes the slot of one base song for a while, so her own lines keep it up
-- instead of singing over it. Her spot does not change: it belongs to the line.
H.SWAP_SONGS = { 'MADRIGAL', 'PAEON', 'MINNE' }
H.SONG_SWAPS = { MADRIGAL = 'MINUET', PAEON = 'MINUET', MINNE = 'MARCH' }
function H.wishSong(mob, song, seconds)
    local slot = H.SONG_SWAPS[song]
    if slot == nil then return false end
    for i, name in ipairs(H.SWAP_SONGS) do
        if name == song then mob:setLocalVar('GOWN_SWAP_' .. slot, i) end
    end
    mob:setLocalVar('GOWN_SWAPT_' .. slot, os.time() + (seconds or 60))
    return true
end
-- the song her `slot` line sings now
function H.songNow(mob, slot)
    -- a song the player ordered her to keep (!gown songs, /gambit order <bard> songs ...) holds its place until the order is changed
    local keep = H.SWAP_SONGS[mob:getLocalVar('GOWN_KEEP_' .. slot) or 0]
    if keep ~= nil then return keep end
    if (mob:getLocalVar('GOWN_SWAPT_' .. slot) or 0) <= os.time() then return slot end
    return H.SWAP_SONGS[mob:getLocalVar('GOWN_SWAP_' .. slot) or 0] or slot
end
-- who gets the casters' songs: the mage jobs, who stand at the back. A Paladin, Dark Knight or Blue Mage stands in the melee and gets the fighters' songs
function H.songCaster(e)
    return CASTER_JOBS[e:getMainJob()] == true and mpUser(e)
end
local function songAllowed(mob, e, kind)
    -- Ballad II is the default from 55: plain Ballad is only ever the second one, on a mage who already holds Ballad II
    if kind == 'BALLAD1' and not H.hasSong(mob, e, 'BALLAD') then return false end
    for _, slot in ipairs({ 'MINUET', 'MARCH' }) do
        local now = H.songNow(mob, slot)
        if now ~= slot then
            if kind == now then kind = slot break end
            if kind == slot then return false end
        end
    end
    local caster = H.songCaster(e)
    local slots = songSlots(mob)
    local own, n = caster and { BALLAD = true, MARCH = true } or { MARCH = true, MINUET = true }, 2
    local two = caster and mob:getMainLvl() >= H.TWO_BALLADS
    if two then own = { BALLAD = true, BALLAD1 = true } end
    if caster and slots >= 3 then own[two and 'MARCH' or 'MINUET'], n = true, 3 end
    -- the Paladin holds March and Ballad II from 55, not Minuet
    if not caster and e:getMainJob() == 7 and mob:getMainLvl() >= H.TWO_BALLADS then
        own = { MARCH = true, BALLAD = true }
        if slots >= 3 then own.MINUET, n = true, 3 end
    end
    if own[kind] then return true end
    if BASE_SONGS[kind] then return false end

    return n < slots
end

-- does a caster in the party lack this song (alive, same zone)? Plain look, it changes nothing.
local function casterLacks(mob, list, kind, line)
    if spellFor(kind, mob:getMainLvl()) == nil then return false end
    for _, e in ipairs(list) do
        if e ~= mob and H.songCaster(e) and e:isAlive() and e:getZoneID() == mob:getZoneID() and not H.hasSong(mob, e, kind)
            and songAllowed(mob, e, kind) and mpGateOk(mob, e, kind, line) then
            return true
        end
    end

    return false
end

-- Song queue. Q[mateId][targetId][kind] = { next = time it may be tried again, fails = casts that did not land }.
-- Out of reach: retry in 5 s. After 3 casts that did not land: wait 60 s. After 10: drop that target for this fight.
-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local Q = keep('common.Q')
local QUEUE = { retry = 5, wait = 60, afterFails = 3, drop = 10 }
local TIMER_LEAD = 12   -- seconds before the estimated end that she sings the song again (the estimate: only when the time left cannot be read)
-- she sings a song again when this many seconds of it are left on a member (setting `left`). Fields of H, not locals: this
-- chunk is at Lua's 200-local limit.
H.SONG_LEFT = 25

-- the seconds this song of hers has left on `e`, read live from his status effect list (getStatusEffects, each effect's getEffectType and
-- getTimeRemaining in milliseconds). From 55 the two Ballads are one effect at two tiers: the tier of `kind` is matched (as H.hasSong does).
-- nil = it cannot be read here (no list, no such call, an effect with no running time): the caller keeps the old estimate. Read only for a member
-- who holds the song, inside the song code's own member loop: no new scan.
function H.songLeft(mob, e, kind)
    local lad = LADDER[kind]
    local id = lad ~= nil and xi.effect[lad.effect] or nil
    if id == nil then return nil end
    local tier = lad.tier ~= nil and mob:getMainLvl() >= H.TWO_BALLADS and lad.tier or nil
    local okL, list = pcall(function() return e:getStatusEffects() end)
    if not okL or type(list) ~= 'table' then return nil end
    local best = nil
    for _, st in pairs(list) do
        local okT, t = pcall(function() return st:getEffectType() end)
        if okT and t == id and (tier == nil or select(2, pcall(function() return st:getTier() end)) == tier) then
            local okM, ms = pcall(function() return st:getTimeRemaining() end)
            if not okM or type(ms) ~= 'number' or ms <= 0 then return nil end      -- no running time (0 = no end on this server): not a reading
            best = math.max(best or 0, ms / 1000)
        end
    end

    return best
end
H.LEFTWHY = {}      -- [bard id] = what the last live read decided (for the one debug line after the song goes out)

-- does anyone this row is for (casters only when line.casters) lack the song and is due to be tried? Clears entries of those who have it.
local function due(mob, kind, list, line)
    local mq = Q[mob:getID()]
    if mq == nil then mq = {} Q[mob:getID()] = mq end
    local now, need = os.time(), false
    for _, e in ipairs(list) do
        if e:isAlive() and e:getZoneID() == mob:getZoneID() and ((not line.casters) or H.songCaster(e)) and songAllowed(mob, e, kind) then
            local tq = mq[e:getID()]
            if tq == nil then tq = {} mq[e:getID()] = tq end
            if H.hasSong(mob, e, kind) then
                tq[kind] = nil
                -- sing again by the real time left (25 s, setting `left`) instead of 105 s after the cast, which left an 8 to 10 s gap each
                -- cycle. Only when the server cannot report the time left does the old estimate (the time since she sang it) decide.
                local left = H.songLeft(mob, e, kind)
                if left ~= nil then
                    if left <= cfg(mob, line.id, 'left', H.SONG_LEFT) then
                        need = true
                        H.LEFTWHY[mob:getID()] = string.format('%s has %d s of %s left', e:getPacketName(), math.floor(left), kind)
                    end
                else
                    local at = tq.at and tq.at[kind]
                    if at ~= nil and now - at >= cfg(mob, line.id, 'resing', RESING) - cfg(mob, line.id, 'lead', TIMER_LEAD) then need = true end
                end
            elseif (not line.casters) or mpGateOk(mob, e, kind, line) then
                local q = tq[kind]
                if q == nil then q = { next = 0, fails = 0 } tq[kind] = q end
                if q.fails < QUEUE.drop and q.next <= now then need = true end
            end
        end
    end

    return need
end

-- after a cast: everyone who still lacks the song gets a failed try on their entry, with the retry time that goes with it
local function noteCast(mob, kind, list, line)
    local mq = Q[mob:getID()]
    if mq == nil then return end
    local now = os.time()
    for _, e in ipairs(list) do
        local tq = mq[e:getID()]
        if tq ~= nil and e:isAlive() and mob:checkDistance(e) <= songRange() and songAllowed(mob, e, kind) then
            tq.at = tq.at or {}
            tq.at[kind] = now        -- in reach when she sang: this is the song's start time for that one
        end

        local q = tq ~= nil and tq[kind] or nil
        if q ~= nil and e:isAlive() and not H.hasSong(mob, e, kind) then
            q.fails = q.fails + 1
            if mob:checkDistance(e) > songRange() then
                q.next = now + QUEUE.retry
            elseif q.fails >= QUEUE.afterFails then
                q.next = now + QUEUE.wait
            else
                q.next = now + MIN_GAP
            end
        end
    end
end

local LATCH = keep('common.LATCH')      -- [mateId] = { rk, foe, x, z }: the exact goal an exact row is walking to
local STALL = keep('common.STALL')      -- [mateId] = { key, x, z, t, n, giveUp }: the stalled-walk check of runMove
local MOVED = keep('common.MOVED')      -- [mateId] = { key, d, t, said }: how far from her goal the last walk tick left her (the guard against a second mover)
local SPOTLOG = keep('common.SPOTLOG')      -- [mateId] = { row, x, z, t }: the goal of the last walk decision (!gown spots)
H.SPOTLOG = SPOTLOG
-- (v0.4.16 ideas, approved) OUT OF PLACE: a non-melee mate (healers, the Bard, nukers) walking to a stand, song or step goal more than OOP.yalms away acts only on
-- support rules until she is there (the rowActive gate in gambits_own.lua holds her offensive rows). A hold never lasts more than OOP.maxHold seconds in a row (a goal
-- she cannot reach must not silence her nukes: she is free for OOP.rest seconds). Melee mates are never held (their place is at the foe), nor is a mate with no fresh goal.
-- an offensive row: aimed at a foe and meant to hurt it (nuke, burst, aspir, weapon skill, ranged). Support rows (cure, raise, buffs, songs, rescue) and walks are not.
local OFFENSE_ACTIONS = { cast_spell = true, cast_family = true, weapon_skill = true, ranged_attack = true, mb_element = true, burst = true, sing_foe = false }
function H.rowIsOffense(row)
    if row.offensive or row.offense then return true end
    local sp = row.spec
    if type(sp) ~= 'table' or type(sp.action) ~= 'table' or type(sp.target) ~= 'table' then return false end
    return OFFENSE_ACTIONS[sp.action.type] == true and tostring(sp.target.rule):sub(1, 3) == 'foe'
end
H.ARRIVE_CASTER = 2.5      -- (yd) the arrival radius of a non-melee mate on an exact row; H.OOP.yalms (4) stays larger, so arrived is never out of place
H.OOP = { yalms = 4, maxHold = 10, rest = 10 }
-- QUICK RETURN: a non-melee mate that stood on her spot and drifted off it (1.5 to CALM.tolerance yalms) waits before she walks back: CALM.close seconds when she is too close to the
-- foe (it came to her), CALM.out when she drifted outward (a foe turning on the spot must not set the casters walking). Beyond the tolerance she walks at once.
H.CALM = { tolerance = 4, out = 3, close = 1 }
function H.nonMelee(mob) local ok, j = pcall(function() return mob:getMainJob() end) return ok and SHARED.ROLE.nonMelee[j] == true end     -- WHM BLM RDM BRD SMN SCH GEO

-- THE ROLE TABLE (0.1.3 engine consolidation, design decisions): every job-role set of the server in one place, the SHARED.ROLE table at the
-- top of this file (the add-on runs the same block, tools/gen_shared_rules.py). Job files and gown_rows.lua read these instead of keeping their own copies
-- (tests/engine/test_role_drift.py fails when a copy comes back or a set changes). Who counts, and why: docs/ENGINE_CONSOLIDATION_NOTES.md.
--   tank     ordered list, the tank order (PLD, RUN, NIN, WAR, DRK): H.tankOf picks the first present
--   healer   ordered list, WHM SCH RDM: H.healerOf picks the first present       healerAny  the same members as a set (gown_adapt.lua)
--   healerMove  WHM only: the movement uses (frozen): the Bard's song kind and Ballad trip, a stand anchored on / next to the healer
--   caster   set, the mage jobs (WHM BLM RDM SMN SCH GEO)       nuker  set, the casters that burst (BLM RDM SCH GEO: gown_sc.lua)
--   nonMelee set, the jobs that do not close to melee (the casters plus BRD)
--   ddRank   damage dealer order (who opens a skillchain; THF last, the tank jobs PLD/RUN are none)     dd  set, the keys of ddRank
--   mpMelee  set, the melee jobs that spend MP (PLD DRK BLU: the Ballad rule)
--   noEngage set, the mates whose stock engage the gate keeps off (WHM BLM SMN SCH GEO: gambits_own.lua O.NO_MELEE)
--   melee    set, the front line, Corsair included (she melees for TP and shoots her weapon skills)   front  the same table (RDM ally_melee, BRD front group)
H.ROLE = SHARED.ROLE
H.ROLE.has = SHARED.has
local OOPHELD = keep('common.OOPHELD')      -- [mateId] = { since, off }
local ARRIVED = keep('common.ARRIVED')      -- [mateId] = { rk, calm = { t, kind } }
-- is this mate out of place now? -> true, yalms to go, the row that walks her
function H.outOfPlace(mob)
    if not H.nonMelee(mob) then return false end
    local id = mob:getID()
    local g = SPOTLOG[id]
    local t = os.time()
    if g == nil or t - g.t > 2 then OOPHELD[id] = nil return false end
    local togo = flat(mob:getPos(), g)
    if togo <= H.OOP.yalms then OOPHELD[id] = nil return false, togo end
    local h = OOPHELD[id]
    if h ~= nil and h.off ~= nil then
        if t < h.off then return false, togo end
        h = nil
    end
    if h == nil then h = { since = t } OOPHELD[id] = h end
    if t - h.since >= H.OOP.maxHold then h.off = t + H.OOP.rest return false, togo end
    return true, togo, g.row
end

local WALKLOG = keep('common.WALKLOG')      -- [mateId] = { key = row and target spot of the last 'walks' log line, t = when }

-- (the server's own trust AI paths with PATHFLAG_RUN, every tick, once she is more than 0.6 yalm off her spot) every Gambits
-- walk runs (xi.path.flag.RUN) and goes through the navmesh-safe pathTo of the Wall Safe engine (xi.navguard) when it is there. The navguard keeps a
-- path whose goal moved less than 1.5 yalms; a row that wants snappier turns (`repath`, yalms) lowers that.
local function walkTo(mob, x, y, z, repath)
    -- no walk starts, and none goes on, while a cast, weapon skill or ability is going out
    if H.inFlight ~= nil and H.inFlight(mob) then
        if mob:getLocalVar('GOWN_PATHING') == 1 then H.clearOwnPath(mob) end
        return false
    end
    if H.OM ~= nil then pcall(H.OM.hold, mob) end      -- (own movement) the stock controller stays off while this walk goes on

    H.mover(mob, 'gambits walk path')
    local run = xi ~= nil and xi.path ~= nil and xi.path.flag ~= nil and xi.path.flag.RUN or nil
    if xi ~= nil and xi.navguard ~= nil then
        xi.navguard.pathTo(mob, x, y, z, run, repath ~= nil and { repath = repath } or nil)
    elseif run ~= nil then
        mob:pathTo(x, y, z, run)
    else
        mob:pathTo(x, y, z)
    end
end
H.walkTo = walkTo

-- (live 12/09, Quicksand Caves: 46 logged hops) the engine follows a Lua path only for a mate that is fighting; any other walk is a 4.5 yalm hop. So an owned
-- mate does not take a walk she does not need: the Samurai and the Thief take their flank spot once engaged, and a White or Black Mage already in reach of the
-- tank and clear of the foe stays where she is.
-- the Black Mage's spot is 2 yd farther back than the White Mage's (BLM_rows HEALER_SPOT), so her distances to the tank and the melee may be 2 yd longer
-- before she walks: otherwise she crossed the 18 yd line while the White Mage stayed, and walked round to the far side of the foe, 30 yd from the healer.
H.STAY = { tank = 18, foe = 10, extra = { BLM = 2.0 }, flank = { stand_behind_foe_sam = true, stand_lineup_sa = true, stand_lineup_sata = true }, jobs = { WHM = true, BLM = true } }
function H.noNeedToWalk(mob, foe, line)
    local move = tostring(line.move)
    if H.OM == nil or not (H.STAY.flank[move] or move == 'stand_backline_line') then return false end
    local stay = false
    pcall(function()
        if not H.OM.owned(mob) then return end
        if H.STAY.flank[move] then
            stay = mob:isEngaged() == false
        else
            local job = mob:getMainJob()
            if not ((xi.job.WHM == job and H.STAY.jobs.WHM) or (xi.job.BLM == job and H.STAY.jobs.BLM)) then return end
            local tank = H.OM.tankOf(mob)
            -- the room a mage keeps is counted from the edge of the body, not from its centre
            local okR, RR = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_rows')
            local edge = okR and type(RR) == 'table' and RR.bodyOut ~= nil and RR.bodyOut(foe) or 0
            local extra = (xi.job.BLM == job and H.STAY.extra.BLM) or 0
            stay = tank ~= nil and mob:checkDistance(tank) <= H.STAY.tank + extra and mob:checkDistance(foe) >= H.STAY.foe + edge
            -- (12/10 night, headless fights) and in reach of every melee member: behind a big foe the Thief and the Samurai stand past the tank's 18, so a mage who
            -- only checked the tank stayed (and the caster line hold kept her) 21 yalms from the Thief, out of Cure range. The Bard roams for her songs: not counted.
            if stay and type(party) == 'function' then
                for _, e in ipairs(party(mob)) do
                    if e ~= mob and not H.nonMelee(e) and e:isAlive() and mob:checkDistance(e) > H.STAY.tank + extra then stay = false break end
                end
            end
        end
    end)
    return stay
end

-- (12/10, melee positions were never logged) where a melee mate stands on a stand line, at most once in 10 s: yalms to the foe and degrees off the foe's rear
function H.meleeTrace(mob, foe, line)
    if rawget(_G, 'GOWN_MOVETRACE') == false or foe == nil or H.nonMelee(mob) then return end
    if not (tostring(line.move):find('^stand_') or line.move == 'near_tank') then return end
    local now = os.time()
    if now < (mob:getLocalVar('GOWN_MELEE_AT') or 0) then return end
    pcall(function()
        local mp, fp = mob:getPos(), foe:getPos()
        local d, off = flat(mp, fp), '?'
        if fp.rot ~= nil and d > 0.05 then
            local a = fp.rot * math.pi / 128
            local dot = ((mp.x - fp.x) * math.cos(a) - (mp.z - fp.z) * math.sin(a)) / d
            off = string.format('%.0f', 180 - math.deg(math.acos(math.max(-1, math.min(1, dot)))))
        end
        mob:setLocalVar('GOWN_MELEE_AT', now + 10)
        local function rd(f) local ok, v = pcall(f) return (ok and tonumber(v)) and string.format('%.1f', v) or '?' end
        -- (distance depends on the monster's size) its two sizes and the real melee range, beside where she stands
        print(string.format('[gown-melee] %s row=%s foe=%.1fyd off_rear=%s name=%s model=%s hitbox=%s melee_range=%s', mob:getName(), tostring(line.id or line.move), d, off,
            tostring(select(2, pcall(function() return foe:getName() end))), rd(function() return foe:getModelSize() end), rd(function() return foe:getHitboxSize() end), rd(function() return mob:getMeleeRange(foe) end)))
    end)
end

-- (spacing depends on the monster) the foe you have targeted: its sizes, and how far each member stands from its centre and from the edge of its body
function H.sizeReport(player)
    local function get(f) local ok, v = pcall(f) if ok then return v end end
    local foe = get(function() return player:getCursorTarget() end) or get(function() return player:getTarget() end)
    if foe == nil or get(function() return foe:isMob() end) ~= true then return { 'Target a monster first.' } end
    local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
    local body = R.bodyRadius(foe)
    local out = { string.format('%s: body %.1f yalms, size class %d, mates stand %.1f yalms farther out than usual',
        tostring(get(function() return foe:getName() end)), body, get(function() return foe:getModelSize() end) or 0, R.bodyOut(foe)) }
    local members = get(function() return player:getPartyWithTrusts() end) or { player }
    for _, m in ipairs(members) do
        local d = get(function() return m:checkDistance(foe) end)
        if d ~= nil then
            local reach = get(function() return m:getMeleeRange(foe) end)
            out[#out + 1] = string.format('  %s: %.1f yalms from centre, %.1f from the body%s',
                tostring(get(function() return m:getPacketName() end) or get(function() return m:getName() end)), d, math.max(0, d - body),
                reach and string.format(', melee reach %.1f', reach) or '')
        end
    end
    return out
end

-- Runs one movement line. Returns true while she is still walking (later lines wait), false when she is where she should be.
local function runMove(mob, line, foe)
    local goal = GOAL[line.move]
    if goal == nil or foe == nil then return false end
    -- (live 12/14 19:18:55) the master left the fight: no walk row holds her, she follows him (H.leftFight)
    if H.leftFight(mob, foe) then
        releaseMove(mob)
        if H.OM ~= nil then pcall(H.OM.release, mob) end
        return false
    end
    -- a cast, weapon skill or ability is going out: no walk row moves her now (and none counts as stuck)
    if H.inFlight ~= nil and H.inFlight(mob) then
        if mob:getLocalVar('GOWN_PATHING') == 1 then H.clearOwnPath(mob) end
        return false
    end

    if H.losWalking ~= nil and H.losWalking(mob) then return true end      -- she is walking to see somebody: no other walk
    local s = goal(mob, foe, line.arg, line)
    H.meleeTrace(mob, foe, line)
    if s == nil then
        return false
    end
    -- the foe is on a caster: cover behind the tank or stay, never run (R.coverGoal)
    -- (live 12/14) not for a mate whose rows carry the cover row: the row decides (on: cover, off: her plain walk rows), the hidden stay froze the Black Mage
    if H.coverGoal ~= nil and not (H.hasCoverRow ~= nil and H.hasCoverRow(mob)) then
        local okC, c = pcall(H.coverGoal, mob, foe, s)
        if okC and c ~= nil then s = c end
    end
    if H.noNeedToWalk(mob, foe, line) then
        if H.OM ~= nil then
            -- a mage who needs no walk stays put: the stock follow does not get her back
            if H.station(mob, line) then pcall(H.OM.hold, mob) else pcall(H.OM.release, mob) end
        end
        return false
    end

    -- (tunnels) every walk goal, whatever row made it, is checked once here: a blocked or remembered-bad one is replaced (s.fixed), or she stays
    if H.fixSpot ~= nil then
        local okF, f = pcall(H.fixSpot, mob, foe, s)
        if okF then
            if f == nil then
                if H.OM ~= nil then pcall(H.OM.release, mob) end
                -- (cover row) a cover spot the walk refuses is no cover: she is not marked covered, so her next walk row (the caster line) still runs
                if H.COVERNOW ~= nil then H.COVERNOW[mob:getID()] = nil end
                return false
            end
            s = f
        end
    end

    -- ("the caster placement is still off") a position trace for the casters: one line per 3 s per mate under GOWN_MOVETRACE (on by default for now)
    if rawget(_G, 'GOWN_MOVETRACE') ~= false and H.nonMelee ~= nil and H.nonMelee(mob) then
        local now = os.time()
        if now >= (mob:getLocalVar('GOWN_TRACE_AT') or 0) then
            mob:setLocalVar('GOWN_TRACE_AT', now + 3)
            pcall(function()
                local mp, fp = mob:getPos(), foe:getPos()
                print(string.format('[gown-move] %s row=%s at=(%.1f,%.1f) spot=(%.1f,%.1f) fixed=%s foe=%.1fyd spot_foe=%.1fyd to_spot=%.1fyd',
                    mob:getName(), tostring(line.id or line.move), mp.x, mp.z, s.x, s.z, tostring(s.fixed == true),
                    flat(mp, fp), flat(s, fp), flat(mp, s)))
            end)
        end
    end

    -- sticky: keep the spot she has unless the new one is far from it or the foe changed
    local kx, kz = (mob:getLocalVar('GOWN_SX') - POS_OFF) / 10, (mob:getLocalVar('GOWN_SZ') - POS_OFF) / 10
    -- (a line with `exact`, the backline line, keeps its own sticky slot spot: a 2.5 yalm slot shift must not be swallowed by the 5 yalm keep)
    -- (positioning root cause 3) the kept spot belongs to the ROW that picked it (GOWN_SROW): it was one slot per mate, so a second row whose spot lay within 5 yalms
    -- of the first row's was handed the first row's spot (every spot around one foe is within 5 yalms of every other)
    local rk = 1
    for i, ch in ipairs({ tostring(line.id or line.move):byte(1, -1) }) do rk = (rk * 31 + ch + i) % 1000003 end
    rk = rk + 1
    if line.exact then
        -- (round 4) an exact row (the axis stand, the healers) keeps its EXACT goal in a table, not the 0.1 yalm local vars: the goal stays put while it is walked to, and
        -- is worked out again only when the new one is more than 2.5 yalms away, the foe changed, or she has arrived
        local L = LATCH[mob:getID()]
        local mp = mob:getPos()
        if not s.fixed and L ~= nil and L.rk == rk and L.foe == foe:getID() and flat(L, s) < 2.5 and flat(mp, L) > (line.arrive or MOVE.arrive) then
            s = { x = L.x, z = L.z, out = s.out, near = s.near }
        else
            LATCH[mob:getID()] = { rk = rk, foe = foe:getID(), x = s.x, z = s.z }
        end
        mob:setLocalVar('GOWN_SROW', rk)
        mob:setLocalVar('GOWN_HAS', 1)
        mob:setLocalVar('GOWN_SX', math.floor(s.x * 10) + POS_OFF)
        mob:setLocalVar('GOWN_SZ', math.floor(s.z * 10) + POS_OFF)
        mob:setLocalVar('GOWN_FOE', foe:getID())
    elseif not s.fixed and mob:getLocalVar('GOWN_HAS') == 1 and mob:getLocalVar('GOWN_FOE') == foe:getID() and mob:getLocalVar('GOWN_SROW') == rk
        and flat({ x = kx, z = kz }, s) < MOVE.retarget then
        s = { x = kx, z = kz }
    else
        mob:setLocalVar('GOWN_SROW', rk)
        mob:setLocalVar('GOWN_HAS', 1)
        mob:setLocalVar('GOWN_SX', math.floor(s.x * 10) + POS_OFF)
        mob:setLocalVar('GOWN_SZ', math.floor(s.z * 10) + POS_OFF)
        mob:setLocalVar('GOWN_FOE', foe:getID())
    end

    local me = mob:getPos()
    local togo = flat(me, s)
    -- (test hook, off unless a harness sets the global GOWN_TRACE) the walk decision of this tick: row, spot, distance to go, arrived or walking
    -- (positioning root cause 1) a melee stand marks its spot `out` while she is outside weapon reach: the arrival radius (1.5, the Thief 1.0) is larger than the
    -- margin between her spot (reach - 0.5) and the reach edge, so without the mark she counted as arrived up to a yalm outside reach and never stepped in
    local arrivedAt = (s.out ~= true) and math.min(line.arrive or MOVE.arrive, s.near or 1e9) or 0
    -- (round 14 live: two mates stopped 2.0 yd short of their backline goal and hop/stall-cycled for good) a non-melee mate counts as arrived within H.ARRIVE_CASTER of
    -- an exact-row goal (healers, Bard, nuker, step rows): the stock controller leaves them about that far off. Outside the radius nothing changes (4.5 yd hop, stall give-up).
    if line.exact and s.out ~= true and H.nonMelee(mob) and arrivedAt < H.ARRIVE_CASTER then arrivedAt = H.ARRIVE_CASTER end
    SPOTLOG[mob:getID()] = { row = line.id or line.move, x = s.x, z = s.z, t = os.time() }
    if GOWN_TRACE ~= nil then GOWN_TRACE[mob:getID()] = { row = line.id or line.move, t = os.time(), togo = togo, gx = s.x, gz = s.z, arrived = togo <= arrivedAt } end
    -- (quick return) a non-melee mate that had arrived on this row's spot and drifted a little off it waits a moment before she walks back (see H.CALM)
    local arr = ARRIVED[mob:getID()]
    if togo <= arrivedAt then
        ARRIVED[mob:getID()] = { rk = rk }
    elseif arr ~= nil and arr.rk == rk and togo <= H.CALM.tolerance and H.nonMelee(mob) then
        local nowT = os.time()
        if arr.calm == nil then
            local okF, fp = pcall(function() return foe:getPos() end)
            local close = okF and fp ~= nil and flat(me, fp) < flat(s, fp) - 0.5
            arr.calm = { t = nowT, wait = close and H.CALM.close or H.CALM.out }
        end
        if nowT - arr.calm.t < arr.calm.wait then
            hold(mob, true, foe, s)
            return false
        end
        ARRIVED[mob:getID()] = nil
    else
        ARRIVED[mob:getID()] = nil
    end
    if togo <= arrivedAt then
        hold(mob, true, foe, s)       -- arrived: stand here, her own following stays off
        -- (12/09 live: two casters "arrived", were pulled 4 to 7 yd back a second later and walked again, over and over) a mate that is not fighting is held by NO_MOVE or the
        -- far stance, and the stock controller still pulls her toward its own spot when the goal is past its ring. While the master fights she keeps the idle (OM.hold: same
        -- rules as a walk, off again at the top of her next tick and taken again here), so she stands where the row put her.
        H.station(mob, line)
        if H.OM ~= nil and H.nonMelee(mob) then pcall(H.OM.hold, mob) end      -- casters only: a melee mate keeps the stock controller (spacing, engage), as test_master_not_fighting says
        local wl0 = WALKLOG[mob:getID()]
        if wl0 ~= nil and not wl0.arrived then
            wl0.arrived = true
            say(string.format('%s arrives (%s) at %.0f,%.0f%s', mob:getPacketName(), line.move, s.x, s.z, rowTag(mob, line.id)))
        end
        return false
    end

    -- (round 12, one owner of movement) a mate Gambits walks must only be moved by the walk. If she is farther from the goal than the last walk tick left her, something
    -- else moved her in between (the stock follow or combat tick, a Squads row, a knock-back): said once per 10 s, with the SQUAD_IDLE and camp state that explain it
    do
        local mv = MOVED[mob:getID()]
        local nowT = os.time()
        -- only when the goal stayed put: a goal that jumped also leaves her "farther away" with nobody moving her
        if mv ~= nil and mv.key == rk and nowT - mv.t <= 2 and togo > mv.d + 1.5 and flat(mv.g, s) < 0.5 then
            if nowT - (mv.said or 0) >= 10 then
                mv.said = nowT
                local campV, pullV = 0, 0
                pcall(function() campV, pullV = host.campState(mob) end)
                print(string.format('[gown] %s was moved %.1f yalms away from her walk goal (%s) by something else: SQUAD_IDLE=%s camp=%s pull=%s master engaged=%s',
                    mob:getPacketName(), togo - mv.d, tostring(line.id or line.move), tostring(mob:getLocalVar('SQUAD_IDLE')), tostring(campV), tostring(pullV),
                    tostring(select(2, pcall(function() return mob:getMaster():isEngaged() end)))))
            end
        end
        MOVED[mob:getID()] = { key = rk, d = togo, g = { x = s.x, z = s.z }, t = nowT, said = mv ~= nil and mv.key == rk and mv.said or nil }
    end
    -- (round 4, the owner's Helm Beetle test: the same walk issued every few seconds with the same "to go" for a minute) a walk that does not move her is a stalled walk, not a
    -- walk: after two ticks without progress the path is cleared and asked for again (the engine may be holding a finished or blocked path that a same-goal request
    -- would keep), the state is written to the log once, and after six she gives the walk up for 8 s so the stock follow (SQUAD_IDLE released) has her instead of a
    -- mate frozen in place by a hold that moves nothing.
    local stNow = os.time()
    local stl = STALL[mob:getID()]
    if stl ~= nil and stl.giveUp ~= nil and stNow < stl.giveUp and stl.key == rk then
        if H.OM ~= nil then pcall(H.OM.release, mob) end
        return false
    end
    if stl == nil or stl.key ~= rk or stNow - stl.t > 6 then
        stl = { key = rk, x = me.x, z = me.z, t = stNow, n = 0 }
        STALL[mob:getID()] = stl
    elseif stNow > stl.t then
        if flat(me, stl) < 0.3 then stl.n = stl.n + 1 else stl.n = 0 end
        stl.x, stl.z, stl.t = me.x, me.z, stNow
        if stl.n >= 2 then
            pcall(function() mob:clearPath() end)
            mob:setLocalVar('GOWN_PATHING', 0)
            if stNow - (stl.said or 0) >= 10 then
                stl.said = stNow
                local function rd(f) local ok, v = pcall(f) return ok and tostring(v) or '?' end
                print(string.format('[gown] %s stalled walking (%s) to %.0f,%.0f, %.1f to go: path cleared and asked again (SQUAD_IDLE=%s engaged=%s master engaged=%s)',
                    mob:getPacketName(), line.move, s.x, s.z, togo, rd(function() return mob:getLocalVar('SQUAD_IDLE') end), rd(function() return mob:isEngaged() end),
                    rd(function() return mob:getMaster():isEngaged() end)))
            end
        end
        -- (tunnels) hops that bounce off a wall move her without bringing her closer: 12 s with no gain on the same spot is given up too
        if stl.best == nil or togo < stl.best - 0.5 or flat(stl.bg, s) >= 1 then stl.best, stl.bt, stl.bg = togo, stNow, { x = s.x, z = s.z } end
        if stl.n >= 6 or stNow - stl.bt >= 12 then
            -- that spot is not tried again in this zone
            -- (live 12/14) a goal within a yard is not an unreachable spot: the Thief stood 0.7 yd from hers and it was banned for the zone, so she stayed parked in front of the foe
            if H.markBad ~= nil and togo > 1.0 then pcall(H.markBad, mob, s) end
            LATCH[mob:getID()] = nil
            mob:setLocalVar('GOWN_HAS', 0)
            stl.n, stl.best, stl.giveUp = 0, nil, stNow + 8
            if H.OM ~= nil then pcall(H.OM.release, mob) end
            return false
        end
    end

    H.station(mob, line)
    hold(mob, true, foe, s)
    pcall(function() walkTo(mob, s.x, me.y, s.z, line.repath) end)
    -- (round 11, the owner's live retest 12/08: "stalled walking ... 7.6 to go" asked again and again, never a step) a path set from Lua (mob:pathTo) is only followed by the
    -- stock combat tick, and under SQUAD_IDLE that tick is silent (gown_mateact.lua says it for the KO walks, which therefore hop). So a walk that made no progress last tick
    -- also steps: one hop of at most 4.5 yalms towards the spot on the walking map (the way gown_mateact A.ko_step does, nav_guard setPos), every tick while she is on her way
    -- (hopT keeps it up for 2 s after the last hop; a walk that moves on its own never hops).
    local stH = STALL[mob:getID()]
    if stH ~= nil and stH.key == rk and (stH.n >= 1 or (stH.hopT ~= nil and stNow - stH.hopT <= 2)) and H.OM ~= nil and H.OM.owned(mob) then
        local okR, realM = pcall(function() return H.real(mob) end)
        local real = okR and realM or mob
        local hopped = false
        -- (live 12/10: "6.7 to go" hopped for 20 s) a hop onto the walking map can land her where she stands (a wall between). The stall count above
        -- starts again after every cast, so hops that moved nobody are counted on their own; at the third the spot is given up and not tried again.
        local okP, at = pcall(function() return real:getPos() end)
        if okP and at ~= nil then
            H.DEADHOP = H.DEADHOP or {}
            local goalKey = string.format('%.0f,%.0f', s.x, s.z)
            local D = H.DEADHOP[mob:getID()]
            -- (live 12/10) a goal that swings with the tank must not restart the count: only the Bard keeps the per-spot count
            if D == nil or (mob:getMainJob() == 10 and D.goal ~= goalKey) or stNow - D.t > 30 then D = { goal = goalKey, n = 0, t = stNow } H.DEADHOP[mob:getID()] = D
            elseif stNow > D.t then D.n = (flat(at, D) < 0.3 and togo > 1.0) and D.n + 1 or 0 end
            D.x, D.z, D.t = at.x, at.z, stNow
            if D.n >= 2 then
                H.DEADHOP[mob:getID()] = nil
                if H.markBad ~= nil and togo > 1.0 then pcall(H.markBad, mob, s) end
                LATCH[mob:getID()] = nil
                mob:setLocalVar('GOWN_HAS', 0)
                stH.n, stH.giveUp = 0, stNow + 8
                pcall(H.OM.release, mob)
                return false
            end
        end
        local blocked = false
        pcall(function()
            local p = real:getPos()
            local dx, dz = s.x - p.x, s.z - p.z
            local d = math.sqrt(dx * dx + dz * dz)
            if d >= (s.near and math.min(0.75, s.near - 0.05) or 0.75) then
                -- (terrain) only onto open ground that gets her closer (H.hopLanding); else she stays put, and the dead-hop count above gives the spot up
                local NG = xi ~= nil and xi.navguard or nil
                local nx, ny, nz = H.hopLanding(H.zoneOf(real), p, s, 4.5, NG)
                if nx == nil or NG == nil or NG.setPos == nil then blocked = true return end
                local rot = math.floor((math.atan2(-(nz - p.z), nx - p.x) * 128 / math.pi) + 0.5) % 256
                NG.setPos(real, nx, ny, nz, rot, nil, { x = p.x, y = p.y, z = p.z })
                H.mover(real, 'gambits hop')
                hopped = true
            end
        end)
        if blocked and stNow - (stH.blockSaid or 0) >= 10 then
            stH.blockSaid = stNow
            print(string.format('[gown] %s holds (%s): no open ground towards %.0f,%.0f, %.1f to go (terrain)', mob:getPacketName(), line.move, s.x, s.z, togo))
        end
        if hopped then
            stH.hopT = stNow
            if stNow - (stH.hopSaid or 0) >= 10 then
                stH.hopSaid = stNow
                print(string.format('[gown] %s hops (%s) towards %.0f,%.0f, %.1f to go: the path did not move her', mob:getPacketName(), line.move, s.x, s.z, togo))
            end
        end
    end
    -- (post-test 1) the walk is logged when the row or the target spot changes, else once every MOVE.logEvery (10) s: it was half the log
    local wkey = tostring(line.id or line.move) .. '>' .. string.format('%.0f,%.0f', s.x, s.z)
    local wl = WALKLOG[mob:getID()]
    if wl == nil or wl.key ~= wkey or os.time() - wl.t >= MOVE.logEvery then
        WALKLOG[mob:getID()] = { key = wkey, t = os.time() }
        mob:setLocalVar('GOWN_MLOG', os.time())
        say(string.format('%s walks (%s) to %.0f,%.0f, %.1f to go%s', mob:getPacketName(), line.move, s.x, s.z, togo, rowTag(mob, line.id)))
    end

    return true
end

-- Bard lines, in order. Each returns true when it acted.
-- the Ballad trip is a cycle: while phase is 1 she stays with the healer, until the trip is done (or 25 s pass)
local function phase(mob) return mob:getLocalVar('GOWN_PH') end
local function setPhase(mob, p)
    mob:setLocalVar('GOWN_PH', p)
    mob:setLocalVar('GOWN_PHT', p == 0 and 0 or os.time())
end

-- the player's rule from squad_adapt: sing when 60% of the group is within song reach; after 8 seconds of waiting, sing anyway.
local REACH = { share = 0.6, giveUp = 8 }
local function songReady(mob, line, list)
    local total, inRange = 0, 0
    local range = cfg(mob, line.id, 'range', songRange())
    local share = cfg(mob, line.id, 'share', REACH.share * 100) / 100
    local giveUp = cfg(mob, line.id, 'giveup', REACH.giveUp)
    for _, e in ipairs(list) do
        if e ~= mob and e:isAlive() and e:getZoneID() == mob:getZoneID() and ((not line.casters) or H.songCaster(e)) and songAllowed(mob, e, line.song) then
            total = total + 1
            if mob:checkDistance(e) <= range then inRange = inRange + 1 end
        end
    end

    if total == 0 or inRange >= math.max(1, math.ceil(total * share)) then
        mob:setLocalVar('GOWN_WAIT', 0)
        return true
    end

    local since = mob:getLocalVar('GOWN_WAIT')
    if since == 0 then
        mob:setLocalVar('GOWN_WAIT', os.time())
        return false
    end

    if os.time() - since >= giveUp then
        mob:setLocalVar('GOWN_WAIT', 0)
        return true
    end

    return false
end

-- Ballad reach: only the casters that qualify for the song (at or under the MP gate) count toward the reach share. songReady and runSong are
-- the U1 pieces, unchanged; the exported H.runSong hands them the eligible list.
local function eligibleList(mob, line, list)
    if not line.casters then return list end
    local out = {}
    for _, e in ipairs(list) do
        if e == mob or not mpUser(e) or mpGateOk(mob, e, line.song, line) then out[#out + 1] = e end
    end

    return out
end

-----------------------------------
-- Song GROUPS ("What needs to be detected is all party members are in her range"). A song is for a group: March and Minuet for
-- the fighters (the tank and the damage dealers), Ballad (and March at the back) for the casters and the Ranger on the backline. She sings only when
-- EVERY member of that group is inside her song reach; when one is not she does not sing for part of the group (the old 60 percent share and the 8 s
-- give-up are gone for these songs) and the movement rows walk her to where all of them are in reach.
-----------------------------------
local TRACK = 25            -- a member farther than this is not part of the group (a player who wandered off never holds the Bard in place)
local SONG_FLOOR = 60       -- seconds a song of one group is never sung again (setting gap), whoever still lacks it (March every 10 s forever)
local function groupOf(e)
    local j = e:getMainJob()
    if CASTER_JOBS[j] or j == 11 then return 'casters' end
    return 'fighters'
end

-- BRD-2 (decided 2026-11-27): the default songs follow the stock Squads rule by party kind (squadBardParty in squad.lua): `caster` (casters >= melee)
-- sings Ballad and Minuet, `nohealer` (a tank and no healer) Minuet, otherwise `melee` sings March and Minuet. Of the stock lists only the songs this
-- build has rows for are kept (Paeon and Minne have none). The mates and the master count (the Bard herself does not); a lone Bard is `melee`.
local function partyKind(mob, list)
    local casters, melee, tank, healer = 0, 0, false, false
    for _, e in ipairs(list or party(mob)) do
        if e ~= mob and e:isAlive() and e:getZoneID() == mob:getZoneID() then
            local j = e:getMainJob()
            if CASTER_JOBS[j] then casters = casters + 1 elseif j ~= BRD then melee = melee + 1 end
            for _, t in ipairs(TANK_JOBS) do if t == j then tank = true end end
            for _, h in ipairs(SHARED.ROLE.healerMove) do if h == j then healer = true end end      -- the Bard's song kind: frozen (WHM only)
        end
    end

    if casters > 0 and casters >= melee then return 'caster' end
    if tank and not healer then return 'nohealer' end
    return 'melee'
end
H.partyKind = partyKind

-- the live members of `group` she can still sing `kind` for (alive, in her zone, within TRACK yalms, the song is theirs, a Ballad only for a caster at or
-- under the MP gate); returns them and how many are farther than `range`
local function songTargets(mob, list, group, kind, line, range)
    local out, far = {}, 0
    for _, e in ipairs(list) do
        local isMp = group == 'mp'
        if e ~= mob and (isMp and mpUser(e) or (not isMp and groupOf(e) == group)) and e:isAlive() and e:getZoneID() == mob:getZoneID() and mob:checkDistance(e) <= TRACK
            and songAllowed(mob, e, kind) and (group == 'fighters' or mpGateOk(mob, e, kind, line)) then
            -- Ballad ('mp'): the mage jobs must all be in reach; a PLD or DRK out of reach is left out (never waited for)
            if not (isMp and not CASTER_JOBS[e:getMainJob()] and mob:checkDistance(e) > range) then
                out[#out + 1] = e
                if mob:checkDistance(e) > range then far = far + 1 end
            end
        end
    end

    return out, far
end

-- a fighter lacks March or Minuet (a song she may hold), or one of them is about to run out: `refresh` seconds before the re-sing time of the
-- estimate (a song's time left cannot be read, so it is the time since she sang it: RESING)
local FIGHTER_SONGS = { 'MARCH', 'MINUET' }
local NEEDWHY = {}      -- [bard id] = the last reason logged, so the debug line is one per change (not one per tick)
local function needNote(mob, why)
    local id = mob:getID()
    if NEEDWHY[id] ~= why then
        NEEDWHY[id] = why
        dbg(string.format('%s: fighters %s', mob:getPacketName(), why or 'have their songs: stand with the mages'))
    end
end

local function fightersNeedSongs(mob, list, refresh)
    local now, mq = os.time(), Q[mob:getID()]
    local lvl = mob:getMainLvl()
    for _, e in ipairs(list) do
        if e ~= mob and groupOf(e) == 'fighters' and e:getMainJob() ~= 10 and e:isAlive() and e:getZoneID() == mob:getZoneID() and mob:checkDistance(e) <= TRACK then
            local tq = mq ~= nil and mq[e:getID()] or nil
            for _, kind in ipairs(FIGHTER_SONGS) do
                if songAllowed(mob, e, kind) and spellFor(kind, lvl) ~= nil then
                    if not hasEffect(e, LADDER[kind].effect) then
                        local q = tq ~= nil and tq[kind] or nil
                        if q == nil or q.fails < QUEUE.drop then needNote(mob, string.format('need songs: %s lacks %s', e:getPacketName(), kind)) return true end
                    else
                        local at = tq ~= nil and tq.at ~= nil and tq.at[kind] or nil
                        if at ~= nil and now - at >= RESING - (refresh or 30) then needNote(mob, string.format('need songs: %s has %s but it runs out', e:getPacketName(), kind)) return true end
                    end
                end
            end
        end
    end

    needNote(mob, nil)
    return false
end

-- which group this song row is for: Ballad and `casters` rows the casters, Minuet the fighters, March the fighters while any of them needs a song and
-- the casters once they are all buffed (so she works the group she is standing with); nil = any other song (the old reach rule)
local function songGroup(mob, kind, line, list)
    if H.isBallad(kind) then return 'mp' end
    if line.casters then return 'casters' end
    if kind == 'MINUET' then return 'fighters' end
    -- (the bard stands behind the mages) March goes to the fighters only while every one of them is inside her reach; else it is the casters' March
    if kind == 'MARCH' then
        if not fightersNeedSongs(mob, list, 30) then return 'casters' end
        local _, far = songTargets(mob, list, 'fighters', kind, line, cfg(mob, line.id, 'range', songRange()))
        return far == 0 and 'fighters' or 'casters'
    end
    return nil
end

-- every member of the group a song is for is inside her song reach (true when the group is empty). The 'Party: all in song range' condition.
local function allInSongRange(mob, line, list)
    local group = songGroup(mob, line.song or 'MARCH', line, list)
    if group == nil then return true end
    local targets, far = songTargets(mob, list, group, line.song or 'MARCH', line, cfg(mob, line.id, 'range', songRange()))
    return #targets == 0 or far == 0
end

-- how fast a member moves, yalms a second, from his position one or more seconds ago (a sample is taken at most once a second per member and bard)
local POSH = keep('common.POSH')
function H.memberSpeed(mob, e)
    local mid, eid, t = mob:getID(), e:getID(), os.time()
    local mh = POSH[mid]
    if mh == nil then mh = {} POSH[mid] = mh end
    local s = mh[eid]
    local p = e:getPos()
    if s == nil then mh[eid] = { x = p.x, z = p.z, t = t, v = 0 } return 0 end
    if t - s.t >= 1 then
        local dt = t - s.t
        s.v = dt <= 6 and flat(p, s) / dt or 0
        s.x, s.z, s.t = p.x, p.z, t
    end

    return s.v
end

-- the line as it sings now: a wanted song stands in for the line's own while it lasts and she knows it
function H.wantedLine(mob, line)
    if line.song == nil then return line end
    local song = H.songNow(mob, line.song)
    if song == line.song or spellFor(song, mob:getMainLvl()) == nil then return line end
    return setmetatable({ song = song }, { __index = line })
end

local function runSong(mob, line, list)
    local slot = line.song
    line = H.wantedLine(mob, line)
    local kind = line.song
    local spell, name = spellFor(kind, mob:getMainLvl())
    if spell == nil then return false end
    if H.songWaits ~= nil and H.songWaits(mob) then
        -- a Pianissimo left up would turn her Mazurka into a song on herself only
        if hasEffect(mob, 'PIANISSIMO') and not H.inFlight(mob) then pcall(function() mob:delStatusEffect(xi.effect.PIANISSIMO) end) end
        return false
    end
    -- the fight has just started, the party is still on its way and someone this song is for is just out of reach (gown_rows.lua songBackGoal, at most R.SONG_SETTLE s)
    if mob:getLocalVar('GOWN_SWAIT_' .. (slot == 'BALLAD' and 'c' or slot == 'MINUET' and 'f' or 'm')) == os.time() then return false end
    -- BRD-1 (decided 2026-11-27): she stands at the stock MID_RANGE and a song reaches whoever is near. The walk rows (reach_fighters, backline_line, the Minuet
    -- trip) are retired, so nothing moves her to "every member of the group": the all-in-reach wait and the tight start below belong to those rows and are off.
    -- (H.GROUP_SONGS stays false in the game; the offline tests of the old walk design set it to prove that code is still intact)
    local group = H.GROUP_SONGS and songGroup(mob, kind, line, list) or nil
    local range = cfg(mob, line.id, 'range', songRange())
    -- the speed samples of the group are taken on EVERY call, before the cooldown below returns: a member who runs during the 60 s gap must already have a speed
    -- on the first tick after it
    local targets, far
    if group ~= nil then
        targets, far = songTargets(mob, list, group, kind, line, range)
        for _, e in ipairs(targets) do H.memberSpeed(mob, e) end
    end

    -- (a per-song cooldown per group: the fighters' March does not hold back the casters' March at the back)
    local lastKey = 'GOWN_LAST_' .. kind .. ((kind == 'MARCH' and group == 'casters') and '_C' or '')
    local last = mob:getLocalVar(lastKey)
    if os.time() - last < cfg(mob, line.id, 'gap', line.gap or SONG_FLOOR) then
        return false      -- sung just now: give it time to land, let the next song go first
    end

    local grouped = false
    if group ~= nil then
        if #targets > 0 then
            -- all of them in reach or no song: never for part of the group (and never again for one out of reach: the walk is the movement rows' job)
            local tk = 'GOWN_TIGHT_' .. kind
            if far > 0 then mob:setLocalVar(tk, 0) return false end
            -- (BRD_castviol) a song takes about 8 s to go out and the group moves meanwhile: a member 9 yalms away at the start is beyond 10 at the end. She starts a
            -- song only while every one of them is within TIGHT yalms less than her reach, the movement rows aim at that spot; when the group will not come that close
            -- within TIGHT_WAIT seconds she sings with the full reach (a song that lands on most is better than none).
            local _, farTight = songTargets(mob, list, group, kind, line, range - H.SONG_TIGHT)
            -- (BRD_castviol, MP-033: 6 of 29 songs finished with a member beyond 10) a member who is running away does not stay where he was: his distance counts
            -- with the next 4 s of his own speed added (at most 4 yalms)
            if farTight == 0 then
                for _, e in ipairs(targets) do
                    if mob:checkDistance(e) + math.min(H.memberSpeed(mob, e) * 4, 4) > range - H.SONG_TIGHT then farTight = farTight + 1 end
                end
            end

            if farTight > 0 then
                local since = mob:getLocalVar(tk)
                if since == 0 then mob:setLocalVar(tk, os.time()) return false end
                if os.time() - since < H.SONG_TIGHT_WAIT then return false end
            end

            mob:setLocalVar(tk, 0)
            grouped = true
            targets[#targets + 1] = mob
            list = targets
        end
    end

    if not grouped then
        -- (she sang March every 10 s for mages 14 yalms away) only members inside her song reach count: a song is never
        -- re-sung for someone she cannot reach; walking to them is the movement rows' job
        local near = {}
        for _, e in ipairs(list) do
            if e == mob or (e:getZoneID() == mob:getZoneID() and mob:checkDistance(e) <= range) then near[#near + 1] = e end
        end
        list = near
    end

    H.LEFTWHY[mob:getID()] = nil
    local need = due(mob, kind, list, line)
    -- also sing again when the last cast is old enough that the song is about to run out: the estimate, kept for a member whose time left the
    -- server cannot report (: where it is read, due() above already decided, so a longer song is not sung again early)
    if not need and last ~= 0 and os.time() - last >= cfg(mob, line.id, 'resing', RESING) then
        for _, e in ipairs(list) do
            if e:isAlive() and e:getZoneID() == mob:getZoneID() and songAllowed(mob, e, kind)
                and (not H.hasSong(mob, e, kind) or H.songLeft(mob, e, kind) == nil) then
                need = true
                break
            end
        end
    end

    if not need then return false end
    if not grouped and not songReady(mob, line, list) then return false end
    for _, e in ipairs(list) do
        if e ~= mob and e:isAlive() and songAllowed(mob, e, kind) and (not H.isBallad(kind) or H.mpUser(e)) and H.losHold(mob, e) then return false end
    end
    -- (U2) no hasRecast(MAGIC) read: on a mate the binding deletes the magic recast before every cast, so it always read "ready"
    -- (real-engine report). Songs are paced by U1's gap/resing rules and recorded in the ledger (H.R) for ready_in.
    -- (live 12/10) Pianissimo left up (its one-member cast never went out) turns this area song into a song on herself only: drop it first
    if hasEffect(mob, 'PIANISSIMO') then
        -- a one-member song is about to go out, or is going out (live 12/11: it takes longer than the 6 s)
        if os.time() - mob:getLocalVar('GOWN_PIAN_AT') <= 6 or H.inFlight(mob) then return false end
        pcall(function() mob:delStatusEffect(xi.effect.PIANISSIMO) end)
    end
    if not H.nativeCast(mob, name, spell, mob) then return false end      -- (guard) learned at her real level, live self target
    if H.R ~= nil then pcall(H.R.start, mob:getID(), 'spell', spell) end
    noteCast(mob, kind, list, line)
    mob:setLocalVar(lastKey, os.time())
    mob:setLocalVar('GOWN_NEXT', os.time() + 7)
    say(string.format('%s sings %s%s', mob:getPacketName(), name, rowTag(mob, line.id)))
    if H.LEFTWHY[mob:getID()] ~= nil then dbg(string.format('%s: re-sung by the time left: %s', mob:getPacketName(), H.LEFTWHY[mob:getID()])) end
    return true
end

-- true while this song gambit has nothing to sing: with one spot per song she must not walk to a spot whose song is not due (she ran
-- between the March and Minuet spots all fight). Only at the split reach; with one wide spot for all songs the walk stays as it was.
function H.songIdle(mob, line)
    line = H.wantedLine(mob, line)
    if line.song == nil or songRange() >= 15 then return false end
    if spellFor(line.song, mob:getMainLvl()) == nil then return true end
    local last = mob:getLocalVar('GOWN_LAST_' .. line.song)
    if last ~= 0 and os.time() - last < cfg(mob, line.id, 'gap', line.gap or SONG_FLOOR) then return true end      -- sung just now (runSong's own gap)
    if due(mob, line.song, party(mob), line) then return false end
    if last ~= 0 and os.time() - last >= cfg(mob, line.id, 'resing', RESING) then return false end

    return true
end

-- U1 tickMate's "not fighting" branch, as one call: a new fight starts with a clean queue, her own following comes back, trip over.
local function endFight(mob)
    Q[mob:getID()] = nil
    releaseMove(mob)
    setPhase(mob, 0)
end

-----------------------------------
-- U2: export the U1 pieces (same functions, so the Bard rows in gown_jobs/BRD.lua run the proven code)
-----------------------------------
H.mpUser = mpUser
H.BRD, H.CASTER_JOBS, H.LADDER, H.RANGE, H.MIN_GAP, H.RESING = BRD, CASTER_JOBS, LADDER, H.SONG_RADIUS - H.SONG_MARGIN, MIN_GAP, RESING
H.SONG_TIGHT, H.SONG_TIGHT_WAIT = 1.5, 8       -- yalms inside her reach a song starts at, and seconds after which the full reach is enough
H.TANK_JOBS, H.HEALER_JOBS, H.KEYS, H.GOAL, H.MOVE = TANK_JOBS, SHARED.ROLE.healer, KEYS, GOAL, MOVE
H.say, H.dbg, H.spellFor, H.party, H.hasEffect, H.cfg, H.fighting = say, dbg, spellFor, party, hasEffect, cfg, fighting
H.flat, H.hold, H.releaseMove, H.findByJobs, H.behindMember, H.casterLacks = flat, hold, releaseMove, findByJobs, behindMember, casterLacks
H.due, H.noteCast, H.runMove, H.phase, H.setPhase, H.songReady, H.runSong, H.endFight = due, noteCast, runMove, phase, setPhase, songReady, runSong, endFight
H.songSlots, H.songAllowed = songSlots, songAllowed
H.groupOf, H.songTargets, H.fightersNeedSongs, H.songGroup, H.allInSongRange = groupOf, songTargets, fightersNeedSongs, songGroup, allInSongRange
H.Q = function() return Q end
H.SPOT, H.bardSpot = SPOT, bardSpot
-- the exported movement/song calls refuse a player character (hard guard; the local U1 functions stay as they were)
local function pcGuard(what, f)
    return function(mob, ...)
        if H.isPC ~= nil and H.isPC(mob) then return H.blocked(mob, what) end
        return f(mob, ...)
    end
end
H.hold, H.releaseMove, H.runMove, H.runSong, H.endFight = pcGuard('hold', hold), pcGuard('releaseMove', releaseMove), pcGuard('runMove', runMove),
    pcGuard('runSong', function(mob, line, list)
        local el = eligibleList(mob, line, list)
        -- (diagnostic, debug only) who still lacks this song when she sings: a repeat cast is a row doing its job when someone is out of reach
        local lacks = {}
        pcall(function()
            local known = LADDER[line.song] ~= nil
            for _, e in ipairs(el) do
                if e ~= mob and known and e:isAlive() and e:getZoneID() == mob:getZoneID() and not H.hasSong(mob, e, line.song) then
                    lacks[#lacks + 1] = string.format('%s(%.0fy)', e:getPacketName(), mob:checkDistance(e))
                end
            end
        end)
        local acted = runSong(mob, line, el)
        -- (the cast has just gone out: the effect lands after the cast time, so everyone in `el` still shows as lacking here; this line is a record of who was
        -- in the list and how far, not a sign that anyone is out of reach)
        if acted and #lacks > 0 then dbg(mob:getPacketName() .. ': ' .. string.format('row %s: cast sent, not on yet (lands after the cast time): %s', tostring(line.id), table.concat(lacks, ', '))) end
        if acted and #lacks == 0 then dbg(mob:getPacketName() .. ': ' .. string.format('row %s: everyone has it, re-sing timer (%s)', tostring(line.id), tostring(line.song))) end
        return acted
    end), pcGuard('endFight', endFight)
H.current = keep('common.current')     -- [mateId] = { def, tier, rows, byId } set by the core each tick

-----------------------------------
-- U2 data: spell and ability levels from the server SQL (generated; see tests/gen_gown_data.py)
-----------------------------------
-- GOWN_DATA begin (generated by tests/gen_gown_data.py from sql/spell_list.sql and sql/abilities.sql; do not edit by hand)
-- SPELL[name] = { id, mp, cast ms, range (yalms*10), lv = { [jobId] = level, ... } }   ABILITY[name] = { id, job, level, recast s, range yalms (0 = self), recastId (abilities.recastId) }
local SPELL = {
    ['CURE'] = { 1, 8, 2000, 200, lv = { [3] = 1, [5] = 3, [7] = 5, [20] = 5 } },
    ['CURE_II'] = { 2, 24, 2250, 200, lv = { [3] = 11, [5] = 14, [7] = 17, [20] = 17 } },
    ['CURE_III'] = { 3, 46, 2500, 200, lv = { [3] = 21, [5] = 26, [7] = 30, [20] = 30 } },
    ['CURE_IV'] = { 4, 88, 2500, 200, lv = { [3] = 41, [5] = 48, [7] = 55, [20] = 55 } },
    ['CURE_V'] = { 5, 135, 2500, 200, lv = { [3] = 61 } },
    ['CURAGA'] = { 7, 60, 4500, 200, lv = { [3] = 16 } },
    ['CURAGA_II'] = { 8, 120, 4750, 200, lv = { [3] = 31 } },
    ['CURAGA_III'] = { 9, 180, 5000, 200, lv = { [3] = 51 } },
    ['CURAGA_IV'] = { 10, 260, 5250, 200, lv = { [3] = 71 } },
    ['RAISE'] = { 12, 150, 15000, 200, lv = { [3] = 25, [5] = 38, [7] = 50, [20] = 35 } },
    ['RAISE_II'] = { 13, 150, 14000, 200, lv = { [3] = 56, [20] = 70 } },
    ['POISONA'] = { 14, 8, 1000, 200, lv = { [3] = 6, [20] = 10 } },
    ['PARALYNA'] = { 15, 12, 1000, 200, lv = { [3] = 9, [20] = 12 } },
    ['BLINDNA'] = { 16, 16, 1000, 200, lv = { [3] = 14, [20] = 17 } },
    ['SILENA'] = { 17, 24, 1000, 200, lv = { [3] = 19, [20] = 22 } },
    ['STONA'] = { 18, 40, 1000, 200, lv = { [3] = 39, [20] = 50 } },
    ['VIRUNA'] = { 19, 48, 1000, 200, lv = { [3] = 34, [20] = 46 } },
    ['CURSNA'] = { 20, 30, 1000, 200, lv = { [3] = 29, [20] = 32 } },
    ['HOLY'] = { 21, 100, 750, 200, lv = { [3] = 50, [7] = 55 } },
    ['DIA'] = { 23, 7, 1000, 200, lv = { [3] = 3, [5] = 1 } },
    ['DIA_II'] = { 24, 30, 1500, 200, lv = { [3] = 36, [5] = 31 } },
    ['DIA_III'] = { 25, 45, 2000, 200, lv = { [5] = 75 } },
    ['BANISH'] = { 28, 15, 2000, 200, lv = { [3] = 5, [7] = 7 } },
    ['BANISH_II'] = { 29, 57, 2500, 200, lv = { [3] = 30, [7] = 34 } },
    ['BANISH_III'] = { 30, 96, 3000, 200, lv = { [3] = 65 } },
    ['DIAGA'] = { 33, 12, 1500, 200, lv = { [3] = 18, [5] = 15 } },
    ['DIAGA_II'] = { 34, 60, 1750, 200, lv = { [3] = 18, [5] = 15 } },
    ['BANISHGA'] = { 38, 41, 2750, 200, lv = { [3] = 15, [7] = 30 } },
    ['BANISHGA_II'] = { 39, 120, 4500, 200, lv = { [3] = 40 } },
    ['PROTECT'] = { 43, 9, 1000, 200, lv = { [3] = 7, [5] = 7, [7] = 10, [20] = 10, [22] = 20 } },
    ['PROTECT_II'] = { 44, 28, 1250, 200, lv = { [3] = 27, [5] = 27, [7] = 30, [20] = 30, [22] = 40 } },
    ['PROTECT_III'] = { 45, 46, 1500, 200, lv = { [3] = 47, [5] = 47, [7] = 50, [20] = 50, [22] = 60 } },
    ['PROTECT_IV'] = { 46, 65, 1750, 200, lv = { [3] = 63, [5] = 63, [7] = 70, [20] = 66 } },
    ['SHELL'] = { 48, 18, 1000, 200, lv = { [3] = 17, [5] = 17, [7] = 20, [20] = 20, [22] = 10 } },
    ['SHELL_II'] = { 49, 37, 1250, 200, lv = { [3] = 37, [5] = 37, [7] = 40, [20] = 40, [22] = 30 } },
    ['SHELL_III'] = { 50, 56, 1500, 200, lv = { [3] = 57, [5] = 57, [7] = 60, [20] = 60, [22] = 50 } },
    ['SHELL_IV'] = { 51, 75, 1750, 200, lv = { [3] = 68, [5] = 68, [20] = 71, [22] = 70 } },
    ['BLINK'] = { 53, 20, 6000, 0, lv = { [3] = 19, [5] = 23, [20] = 29, [22] = 35 } },
    ['STONESKIN'] = { 54, 29, 7000, 200, lv = { [3] = 28, [5] = 34, [20] = 44, [22] = 55 } },
    ['AQUAVEIL'] = { 55, 12, 5000, 0, lv = { [3] = 10, [5] = 12, [20] = 13, [22] = 15 } },
    ['SLOW'] = { 56, 15, 2000, 200, lv = { [3] = 13, [5] = 13 } },
    ['HASTE'] = { 57, 40, 3000, 200, lv = { [3] = 40, [5] = 48 } },
    ['PARALYZE'] = { 58, 6, 3000, 200, lv = { [3] = 4, [5] = 6 } },
    ['SILENCE'] = { 59, 16, 3000, 200, lv = { [3] = 15, [5] = 18 } },
    ['BARFIRE'] = { 60, 6, 500, 0, lv = { [5] = 17, [22] = 16 } },
    ['BARBLIZZARD'] = { 61, 6, 500, 0, lv = { [5] = 21, [22] = 20 } },
    ['BARAERO'] = { 62, 6, 500, 0, lv = { [5] = 13, [22] = 12 } },
    ['BARSTONE'] = { 63, 6, 500, 0, lv = { [5] = 5, [22] = 4 } },
    ['BARTHUNDER'] = { 64, 6, 500, 0, lv = { [5] = 25, [22] = 24 } },
    ['BARWATER'] = { 65, 6, 500, 0, lv = { [5] = 9, [22] = 8 } },
    ['BARFIRA'] = { 66, 12, 500, 200, lv = { [3] = 17 } },
    ['BARBLIZZARA'] = { 67, 12, 500, 200, lv = { [3] = 21 } },
    ['BARAERA'] = { 68, 12, 500, 200, lv = { [3] = 13 } },
    ['BARSTONRA'] = { 69, 12, 500, 200, lv = { [3] = 5 } },
    ['BARTHUNDRA'] = { 70, 12, 500, 200, lv = { [3] = 25 } },
    ['BARWATERA'] = { 71, 12, 500, 200, lv = { [3] = 9 } },
    ['BARSLEEP'] = { 72, 7, 2500, 0, lv = { [5] = 7, [22] = 6 } },
    ['BARPOISON'] = { 73, 9, 2500, 0, lv = { [5] = 10, [22] = 9 } },
    ['BARPARALYZE'] = { 74, 11, 2500, 0, lv = { [5] = 12, [22] = 11 } },
    ['BARBLIND'] = { 75, 13, 2500, 0, lv = { [5] = 18, [22] = 17 } },
    ['BARSILENCE'] = { 76, 15, 2500, 0, lv = { [5] = 23, [22] = 22 } },
    ['BARPETRIFY'] = { 77, 20, 2500, 0, lv = { [5] = 43, [22] = 42 } },
    ['BARVIRUS'] = { 78, 25, 2500, 0, lv = { [5] = 39, [22] = 38 } },
    ['SLOW_II'] = { 79, 45, 3000, 200, lv = { [5] = 75 } },
    ['PARALYZE_II'] = { 80, 36, 3000, 200, lv = { [5] = 75 } },
    ['RECALL_JUGNER'] = { 81, 125, 20000, 0, lv = { [3] = 53 } },
    ['RECALL_PASHH'] = { 82, 125, 20000, 0, lv = { [3] = 53 } },
    ['RECALL_MERIPH'] = { 83, 125, 20000, 0, lv = { [3] = 53 } },
    ['BARSLEEPRA'] = { 86, 14, 5000, 200, lv = { [3] = 7 } },
    ['BARPOISONRA'] = { 87, 18, 5000, 200, lv = { [3] = 10 } },
    ['BARPARALYZRA'] = { 88, 22, 5000, 200, lv = { [3] = 12 } },
    ['BARBLINDRA'] = { 89, 26, 5000, 200, lv = { [3] = 18 } },
    ['BARSILENCERA'] = { 90, 30, 5000, 200, lv = { [3] = 23 } },
    ['BARPETRA'] = { 91, 40, 5000, 200, lv = { [3] = 43 } },
    ['BARVIRA'] = { 92, 50, 5000, 200, lv = { [3] = 39 } },
    ['CURA'] = { 93, 30, 3000, 0, lv = { [3] = 40 } },
    ['SACRIFICE'] = { 94, 18, 1000, 200, lv = { [3] = 65 } },
    ['ESUNA'] = { 95, 24, 1000, 0, lv = { [3] = 61 } },
    ['AUSPICE'] = { 96, 48, 3000, 0, lv = { [3] = 55 } },
    ['REPRISAL'] = { 97, 24, 1000, 0, lv = { [7] = 61 } },
    ['REPOSE'] = { 98, 26, 3000, 200, lv = { [3] = 48 } },
    ['SANDSTORM'] = { 99, 30, 2000, 200, lv = { [20] = 41 } },
    ['ENFIRE'] = { 100, 12, 3000, 0, lv = { [5] = 24 } },
    ['ENBLIZZARD'] = { 101, 12, 3000, 0, lv = { [5] = 22 } },
    ['ENAERO'] = { 102, 12, 3000, 0, lv = { [5] = 20 } },
    ['ENSTONE'] = { 103, 12, 3000, 0, lv = { [5] = 18 } },
    ['ENTHUNDER'] = { 104, 12, 3000, 0, lv = { [5] = 16 } },
    ['ENWATER'] = { 105, 12, 3000, 0, lv = { [5] = 27 } },
    ['PHALANX'] = { 106, 21, 3000, 200, lv = { [5] = 33, [22] = 68 } },
    ['PHALANX_II'] = { 107, 42, 3000, 200, lv = { [5] = 75 } },
    ['REGEN'] = { 108, 15, 1500, 200, lv = { [3] = 21, [5] = 21, [20] = 18, [22] = 23 } },
    ['REFRESH'] = { 109, 40, 5000, 200, lv = { [5] = 41, [22] = 62 } },
    ['REGEN_II'] = { 110, 36, 1750, 200, lv = { [3] = 44, [20] = 37, [22] = 48 } },
    ['REGEN_III'] = { 111, 64, 2000, 200, lv = { [3] = 66, [20] = 59, [22] = 70 } },
    ['FLASH'] = { 112, 25, 500, 200, lv = { [3] = 45, [7] = 37, [22] = 45 } },
    ['RAINSTORM'] = { 113, 30, 2000, 200, lv = { [20] = 42 } },
    ['WINDSTORM'] = { 114, 30, 2000, 200, lv = { [20] = 43 } },
    ['FIRESTORM'] = { 115, 30, 2000, 200, lv = { [20] = 44 } },
    ['HAILSTORM'] = { 116, 30, 2000, 200, lv = { [20] = 45 } },
    ['THUNDERSTORM'] = { 117, 30, 2000, 200, lv = { [20] = 46 } },
    ['VOIDSTORM'] = { 118, 30, 2000, 200, lv = { [20] = 47 } },
    ['AURORASTORM'] = { 119, 30, 2000, 200, lv = { [20] = 48 } },
    ['TELEPORT_YHOAT'] = { 120, 100, 20000, 0, lv = { [3] = 38 } },
    ['TELEPORT_ALTEP'] = { 121, 100, 20000, 0, lv = { [3] = 38 } },
    ['TELEPORT_HOLLA'] = { 122, 75, 20000, 0, lv = { [3] = 36 } },
    ['TELEPORT_DEM'] = { 123, 75, 20000, 0, lv = { [3] = 36 } },
    ['TELEPORT_MEA'] = { 124, 75, 20000, 0, lv = { [3] = 36 } },
    ['PROTECTRA'] = { 125, 9, 1000, 0, lv = { [3] = 7 } },
    ['PROTECTRA_II'] = { 126, 28, 1250, 0, lv = { [3] = 27 } },
    ['PROTECTRA_III'] = { 127, 46, 1500, 0, lv = { [3] = 47 } },
    ['PROTECTRA_IV'] = { 128, 65, 1750, 0, lv = { [3] = 63 } },
    ['PROTECTRA_V'] = { 129, 84, 2000, 0, lv = { [3] = 75 } },
    ['SHELLRA'] = { 130, 18, 1000, 0, lv = { [3] = 17 } },
    ['SHELLRA_II'] = { 131, 37, 1250, 0, lv = { [3] = 37 } },
    ['SHELLRA_III'] = { 132, 56, 1500, 0, lv = { [3] = 57 } },
    ['SHELLRA_IV'] = { 133, 75, 1750, 0, lv = { [3] = 68 } },
    ['SHELLRA_V'] = { 134, 93, 2000, 0, lv = { [3] = 75 } },
    ['RERAISE'] = { 135, 150, 8000, 0, lv = { [3] = 25, [20] = 35 } },
    ['INVISIBLE'] = { 136, 15, 3000, 200, lv = { [3] = 25, [5] = 25, [20] = 25 } },
    ['SNEAK'] = { 137, 12, 3000, 200, lv = { [3] = 20, [5] = 20, [20] = 20 } },
    ['DEODORIZE'] = { 138, 10, 2000, 200, lv = { [3] = 15, [5] = 15, [20] = 15 } },
    ['TELEPORT_VAHZL'] = { 139, 100, 20000, 0, lv = { [3] = 42 } },
    ['RAISE_III'] = { 140, 150, 13000, 200, lv = { [3] = 70 } },
    ['RERAISE_II'] = { 141, 150, 7500, 0, lv = { [3] = 56, [20] = 70 } },
    ['RERAISE_III'] = { 142, 150, 7000, 0, lv = { [3] = 70 } },
    ['ERASE'] = { 143, 18, 2500, 200, lv = { [3] = 32, [20] = 39 } },
    ['FIRE'] = { 144, 7, 500, 200, lv = { [4] = 13, [5] = 19, [8] = 23, [20] = 16, [21] = 19 } },
    ['FIRE_II'] = { 145, 26, 1500, 200, lv = { [4] = 38, [5] = 50, [8] = 60, [20] = 42, [21] = 46 } },
    ['FIRE_III'] = { 146, 63, 3000, 200, lv = { [4] = 62, [5] = 71, [20] = 63, [21] = 67 } },
    ['FIRE_IV'] = { 147, 135, 5000, 200, lv = { [4] = 73, [20] = 73 } },
    ['BLIZZARD'] = { 149, 8, 500, 200, lv = { [4] = 17, [5] = 24, [8] = 29, [20] = 20, [21] = 24 } },
    ['BLIZZARD_II'] = { 150, 31, 1500, 200, lv = { [4] = 42, [5] = 55, [8] = 66, [20] = 46, [21] = 50 } },
    ['BLIZZARD_III'] = { 151, 75, 3000, 200, lv = { [4] = 64, [5] = 73, [20] = 66, [21] = 70 } },
    ['BLIZZARD_IV'] = { 152, 162, 5000, 200, lv = { [4] = 74, [20] = 74 } },
    ['AERO'] = { 154, 6, 500, 200, lv = { [4] = 9, [5] = 14, [8] = 17, [20] = 12, [21] = 14 } },
    ['AERO_II'] = { 155, 22, 1500, 200, lv = { [4] = 34, [5] = 45, [8] = 54, [20] = 38, [21] = 42 } },
    ['AERO_III'] = { 156, 54, 3000, 200, lv = { [4] = 59, [5] = 69, [20] = 60, [21] = 64 } },
    ['AERO_IV'] = { 157, 115, 5000, 200, lv = { [4] = 72, [20] = 72 } },
    ['STONE'] = { 159, 4, 500, 200, lv = { [4] = 1, [5] = 4, [8] = 5, [20] = 4, [21] = 4 } },
    ['STONE_II'] = { 160, 16, 1500, 200, lv = { [4] = 26, [5] = 35, [8] = 42, [20] = 30, [21] = 34 } },
    ['STONE_III'] = { 161, 40, 3000, 200, lv = { [4] = 51, [5] = 65, [20] = 54, [21] = 58 } },
    ['STONE_IV'] = { 162, 88, 5000, 200, lv = { [4] = 68, [20] = 70 } },
    ['THUNDER'] = { 164, 9, 500, 200, lv = { [4] = 21, [5] = 29, [8] = 35, [20] = 24, [21] = 29 } },
    ['THUNDER_II'] = { 165, 37, 1500, 200, lv = { [4] = 46, [5] = 60, [8] = 72, [20] = 51, [21] = 54 } },
    ['THUNDER_III'] = { 166, 91, 3000, 200, lv = { [4] = 66, [5] = 75, [20] = 69, [21] = 73 } },
    ['THUNDER_IV'] = { 167, 195, 5000, 200, lv = { [4] = 75, [20] = 75 } },
    ['WATER'] = { 169, 5, 500, 200, lv = { [4] = 5, [5] = 9, [8] = 11, [20] = 8, [21] = 9 } },
    ['WATER_II'] = { 170, 19, 1500, 200, lv = { [4] = 30, [5] = 40, [8] = 48, [20] = 34, [21] = 38 } },
    ['WATER_III'] = { 171, 46, 3000, 200, lv = { [4] = 55, [5] = 67, [20] = 57, [21] = 61 } },
    ['WATER_IV'] = { 172, 99, 5000, 200, lv = { [4] = 70, [20] = 71 } },
    ['FIRAGA'] = { 174, 57, 2000, 200, lv = { [4] = 28 } },
    ['FIRAGA_II'] = { 175, 153, 4000, 200, lv = { [4] = 53 } },
    ['FIRAGA_III'] = { 176, 263, 7000, 200, lv = { [4] = 69 } },
    ['BLIZZAGA'] = { 179, 80, 2000, 200, lv = { [4] = 32 } },
    ['BLIZZAGA_II'] = { 180, 175, 4000, 200, lv = { [4] = 57 } },
    ['BLIZZAGA_III'] = { 181, 297, 7000, 200, lv = { [4] = 71 } },
    ['AEROGA'] = { 184, 45, 2000, 200, lv = { [4] = 23 } },
    ['AEROGA_II'] = { 185, 131, 4000, 200, lv = { [4] = 48 } },
    ['AEROGA_III'] = { 186, 232, 7000, 200, lv = { [4] = 67 } },
    ['STONEGA'] = { 189, 24, 2000, 200, lv = { [4] = 15 } },
    ['STONEGA_II'] = { 190, 93, 4000, 200, lv = { [4] = 40 } },
    ['STONEGA_III'] = { 191, 175, 7000, 200, lv = { [4] = 63 } },
    ['THUNDAGA'] = { 194, 105, 2000, 200, lv = { [4] = 36 } },
    ['THUNDAGA_II'] = { 195, 200, 4000, 200, lv = { [4] = 61 } },
    ['THUNDAGA_III'] = { 196, 332, 7000, 200, lv = { [4] = 73 } },
    ['WATERGA'] = { 199, 34, 2000, 200, lv = { [4] = 19 } },
    ['WATERGA_II'] = { 200, 112, 4000, 200, lv = { [4] = 44 } },
    ['WATERGA_III'] = { 201, 202, 7000, 200, lv = { [4] = 65 } },
    ['FLARE'] = { 204, 315, 8500, 200, lv = { [4] = 60 } },
    ['FLARE_II'] = { 205, 280, 7000, 200, lv = { [4] = 75 } },
    ['FREEZE'] = { 206, 315, 8500, 200, lv = { [4] = 50 } },
    ['FREEZE_II'] = { 207, 280, 7000, 200, lv = { [4] = 75 } },
    ['TORNADO'] = { 208, 315, 8500, 200, lv = { [4] = 52 } },
    ['TORNADO_II'] = { 209, 280, 7000, 200, lv = { [4] = 75 } },
    ['QUAKE'] = { 210, 315, 8500, 200, lv = { [4] = 54 } },
    ['QUAKE_II'] = { 211, 280, 7000, 200, lv = { [4] = 75 } },
    ['BURST'] = { 212, 315, 8500, 200, lv = { [4] = 56 } },
    ['BURST_II'] = { 213, 280, 7000, 200, lv = { [4] = 75 } },
    ['FLOOD'] = { 214, 315, 8500, 200, lv = { [4] = 58 } },
    ['FLOOD_II'] = { 215, 280, 7000, 200, lv = { [4] = 75 } },
    ['GRAVITY'] = { 216, 24, 1500, 200, lv = { [5] = 21 } },
    ['POISON'] = { 220, 5, 1000, 200, lv = { [4] = 3, [5] = 5, [8] = 6 } },
    ['POISON_II'] = { 221, 38, 1000, 200, lv = { [4] = 43, [5] = 46, [8] = 46 } },
    ['POISONGA'] = { 225, 44, 2000, 200, lv = { [4] = 24, [8] = 26 } },
    ['POISONGA_II'] = { 226, 112, 2000, 200, lv = { [4] = 64, [8] = 66 } },
    ['BIO'] = { 230, 15, 1500, 200, lv = { [4] = 10, [5] = 10, [8] = 15 } },
    ['BIO_II'] = { 231, 36, 1500, 200, lv = { [4] = 35, [5] = 36, [8] = 40 } },
    ['BIO_III'] = { 232, 54, 1500, 200, lv = { [5] = 75 } },
    ['BURN'] = { 235, 25, 2500, 200, lv = { [4] = 24 } },
    ['FROST'] = { 236, 25, 2500, 200, lv = { [4] = 22 } },
    ['CHOKE'] = { 237, 25, 2500, 200, lv = { [4] = 20 } },
    ['RASP'] = { 238, 25, 2500, 200, lv = { [4] = 18 } },
    ['SHOCK'] = { 239, 25, 2500, 200, lv = { [4] = 16 } },
    ['DROWN'] = { 240, 25, 2500, 200, lv = { [4] = 27 } },
    ['RETRACE'] = { 241, 150, 5000, 200, lv = { [4] = 55 } },
    ['ABSORB_ACC'] = { 242, 33, 500, 200, lv = { [8] = 61 } },
    ['DRAIN'] = { 245, 21, 3000, 200, lv = { [4] = 12, [8] = 10, [20] = 21, [21] = 15 } },
    ['DRAIN_II'] = { 246, 37, 3000, 200, lv = { [8] = 62 } },
    ['ASPIR'] = { 247, 10, 3000, 200, lv = { [4] = 25, [8] = 20, [20] = 36, [21] = 30 } },
    ['BLAZE_SPIKES'] = { 249, 8, 3000, 0, lv = { [4] = 10, [5] = 20, [20] = 30, [22] = 45 } },
    ['ICE_SPIKES'] = { 250, 16, 3000, 0, lv = { [4] = 20, [5] = 40, [20] = 50, [22] = 65 } },
    ['SHOCK_SPIKES'] = { 251, 24, 3000, 0, lv = { [4] = 30, [5] = 60, [20] = 70 } },
    ['STUN'] = { 252, 25, 500, 200, lv = { [4] = 45, [8] = 37 } },
    ['SLEEP'] = { 253, 19, 2500, 200, lv = { [4] = 20, [5] = 25, [8] = 30, [20] = 30, [21] = 35 } },
    ['BLIND'] = { 254, 5, 2000, 200, lv = { [4] = 4, [5] = 8 } },
    ['BIND'] = { 258, 8, 2000, 200, lv = { [4] = 7, [5] = 11, [8] = 20 } },
    ['SLEEP_II'] = { 259, 29, 3000, 200, lv = { [4] = 41, [5] = 46, [8] = 56, [20] = 65, [21] = 70 } },
    ['DISPEL'] = { 260, 25, 3000, 200, lv = { [5] = 32, [20] = 32 } },
    ['WARP'] = { 261, 100, 4000, 0, lv = { [4] = 17 } },
    ['WARP_II'] = { 262, 150, 5000, 200, lv = { [4] = 40 } },
    ['ESCAPE'] = { 263, 125, 15000, 0, lv = { [4] = 29 } },
    ['TRACTOR'] = { 264, 26, 3000, 200, lv = { [4] = 25, [8] = 32 } },
    ['ABSORB_STR'] = { 266, 33, 500, 200, lv = { [8] = 43 } },
    ['ABSORB_DEX'] = { 267, 33, 500, 200, lv = { [8] = 41 } },
    ['ABSORB_VIT'] = { 268, 33, 500, 200, lv = { [8] = 35 } },
    ['ABSORB_AGI'] = { 269, 33, 500, 200, lv = { [8] = 37 } },
    ['ABSORB_INT'] = { 270, 33, 500, 200, lv = { [8] = 39 } },
    ['ABSORB_MND'] = { 271, 33, 500, 200, lv = { [8] = 31 } },
    ['ABSORB_CHR'] = { 272, 33, 500, 200, lv = { [8] = 33 } },
    ['SLEEPGA'] = { 273, 38, 3000, 200, lv = { [4] = 31 } },
    ['SLEEPGA_II'] = { 274, 58, 3500, 200, lv = { [4] = 56 } },
    ['ABSORB_TP'] = { 275, 33, 500, 200, lv = { [8] = 45 } },
    ['BLIND_II'] = { 276, 31, 3000, 200, lv = { [5] = 75 } },
    ['DREAD_SPIKES'] = { 277, 78, 3000, 0, lv = { [8] = 71 } },
    ['GEOHELIX'] = { 278, 26, 5000, 200, lv = { [20] = 18 } },
    ['HYDROHELIX'] = { 279, 26, 5000, 200, lv = { [20] = 20 } },
    ['ANEMOHELIX'] = { 280, 26, 5000, 200, lv = { [20] = 22 } },
    ['PYROHELIX'] = { 281, 26, 5000, 200, lv = { [20] = 24 } },
    ['CRYOHELIX'] = { 282, 26, 5000, 200, lv = { [20] = 26 } },
    ['IONOHELIX'] = { 283, 26, 5000, 200, lv = { [20] = 28 } },
    ['NOCTOHELIX'] = { 284, 26, 5000, 200, lv = { [20] = 30 } },
    ['LUMINOHELIX'] = { 285, 26, 5000, 200, lv = { [20] = 32 } },
    ['KLIMAFORM'] = { 287, 30, 5000, 200, lv = { [20] = 46 } },
    ['FIRE_SPIRIT'] = { 288, 10, 1000, 0, lv = { [15] = 1 } },
    ['ICE_SPIRIT'] = { 289, 10, 1000, 0, lv = { [15] = 1 } },
    ['AIR_SPIRIT'] = { 290, 10, 1000, 0, lv = { [15] = 1 } },
    ['EARTH_SPIRIT'] = { 291, 10, 1000, 0, lv = { [15] = 1 } },
    ['THUNDER_SPIRIT'] = { 292, 10, 1000, 0, lv = { [15] = 1 } },
    ['WATER_SPIRIT'] = { 293, 10, 1000, 0, lv = { [15] = 1 } },
    ['LIGHT_SPIRIT'] = { 294, 10, 1000, 0, lv = { [15] = 1 } },
    ['DARK_SPIRIT'] = { 295, 10, 1000, 0, lv = { [15] = 1 } },
    ['CARBUNCLE'] = { 296, 5, 5000, 0, lv = { [15] = 1 } },
    ['FENRIR'] = { 297, 15, 5000, 0, lv = { [15] = 1 } },
    ['IFRIT'] = { 298, 7, 5000, 0, lv = { [15] = 1 } },
    ['TITAN'] = { 299, 7, 5000, 0, lv = { [15] = 1 } },
    ['LEVIATHAN'] = { 300, 7, 5000, 0, lv = { [15] = 1 } },
    ['GARUDA'] = { 301, 7, 5000, 0, lv = { [15] = 1 } },
    ['SHIVA'] = { 302, 7, 5000, 0, lv = { [15] = 1 } },
    ['RAMUH'] = { 303, 7, 5000, 0, lv = { [15] = 1 } },
    ['DIABOLOS'] = { 304, 15, 5000, 0, lv = { [15] = 1 } },
    ['ODIN'] = { 305, 0, 1000, 100, lv = { [15] = 75 } },
    ['ALEXANDER'] = { 306, 0, 1000, 0, lv = { [15] = 75 } },
    ['CAIT_SITH'] = { 307, 0, 1000, 0, lv = { [15] = 1 } },
    ['ENFIRE_II'] = { 312, 24, 3000, 0, lv = { [5] = 58 } },
    ['ENBLIZZARD_II'] = { 313, 24, 3000, 0, lv = { [5] = 56 } },
    ['ENAERO_II'] = { 314, 24, 3000, 0, lv = { [5] = 54 } },
    ['ENSTONE_II'] = { 315, 24, 3000, 0, lv = { [5] = 52 } },
    ['ENTHUNDER_II'] = { 316, 24, 3000, 0, lv = { [5] = 50 } },
    ['ENWATER_II'] = { 317, 24, 3000, 0, lv = { [5] = 60 } },
    ['MONOMI_ICHI'] = { 318, 0, 1500, 0, lv = { [13] = 25 } },
    ['KATON_ICHI'] = { 320, 0, 4000, 160, lv = { [13] = 15 } },
    ['KATON_NI'] = { 321, 0, 1500, 160, lv = { [13] = 40 } },
    ['KATON_SAN'] = { 322, 0, 2500, 160, lv = { [13] = 75 } },
    ['HYOTON_ICHI'] = { 323, 0, 4000, 160, lv = { [13] = 15 } },
    ['HYOTON_NI'] = { 324, 0, 1500, 160, lv = { [13] = 40 } },
    ['HYOTON_SAN'] = { 325, 0, 2500, 160, lv = { [13] = 75 } },
    ['HUTON_ICHI'] = { 326, 0, 4000, 160, lv = { [13] = 15 } },
    ['HUTON_NI'] = { 327, 0, 1500, 160, lv = { [13] = 40 } },
    ['HUTON_SAN'] = { 328, 0, 2500, 160, lv = { [13] = 75 } },
    ['DOTON_ICHI'] = { 329, 0, 4000, 160, lv = { [13] = 15 } },
    ['DOTON_NI'] = { 330, 0, 1500, 160, lv = { [13] = 40 } },
    ['DOTON_SAN'] = { 331, 0, 2500, 160, lv = { [13] = 75 } },
    ['RAITON_ICHI'] = { 332, 0, 4000, 160, lv = { [13] = 15 } },
    ['RAITON_NI'] = { 333, 0, 1500, 160, lv = { [13] = 40 } },
    ['RAITON_SAN'] = { 334, 0, 2500, 160, lv = { [13] = 75 } },
    ['SUITON_ICHI'] = { 335, 0, 4000, 160, lv = { [13] = 15 } },
    ['SUITON_NI'] = { 336, 0, 1500, 160, lv = { [13] = 40 } },
    ['SUITON_SAN'] = { 337, 0, 2500, 160, lv = { [13] = 75 } },
    ['UTSUSEMI_ICHI'] = { 338, 0, 4000, 0, lv = { [13] = 12 } },
    ['UTSUSEMI_NI'] = { 339, 0, 1500, 0, lv = { [13] = 37 } },
    ['JUBAKU_ICHI'] = { 341, 0, 4000, 160, lv = { [13] = 30 } },
    ['HOJO_ICHI'] = { 344, 0, 4000, 160, lv = { [13] = 23 } },
    ['HOJO_NI'] = { 345, 0, 1500, 160, lv = { [13] = 48 } },
    ['KURAYAMI_ICHI'] = { 347, 0, 4000, 160, lv = { [13] = 19 } },
    ['KURAYAMI_NI'] = { 348, 0, 1500, 160, lv = { [13] = 44 } },
    ['DOKUMORI_ICHI'] = { 350, 0, 4000, 160, lv = { [13] = 27 } },
    ['TONKO_ICHI'] = { 353, 0, 1500, 0, lv = { [13] = 9 } },
    ['TONKO_NI'] = { 354, 0, 1500, 0, lv = { [13] = 34 } },
    ['SIREN'] = { 355, 7, 5000, 0, lv = { [15] = 1 } },
    ['FOE_REQUIEM'] = { 368, 0, 2000, 160, lv = { [10] = 7 } },
    ['FOE_REQUIEM_II'] = { 369, 0, 2000, 160, lv = { [10] = 17 } },
    ['FOE_REQUIEM_III'] = { 370, 0, 2000, 160, lv = { [10] = 37 } },
    ['FOE_REQUIEM_IV'] = { 371, 0, 2000, 160, lv = { [10] = 47 } },
    ['FOE_REQUIEM_V'] = { 372, 0, 2000, 160, lv = { [10] = 57 } },
    ['FOE_REQUIEM_VI'] = { 373, 0, 2000, 160, lv = { [10] = 67 } },
    ['HORDE_LULLABY'] = { 376, 0, 2000, 160, lv = { [10] = 27 } },
    ['ARMYS_PAEON'] = { 378, 0, 8000, 200, lv = { [10] = 5 } },
    ['ARMYS_PAEON_II'] = { 379, 0, 8000, 200, lv = { [10] = 15 } },
    ['ARMYS_PAEON_III'] = { 380, 0, 8000, 200, lv = { [10] = 35 } },
    ['ARMYS_PAEON_IV'] = { 381, 0, 8000, 200, lv = { [10] = 45 } },
    ['ARMYS_PAEON_V'] = { 382, 0, 8000, 200, lv = { [10] = 65 } },
    ['MAGES_BALLAD'] = { 386, 0, 8000, 200, lv = { [10] = 25 } },
    ['MAGES_BALLAD_II'] = { 387, 0, 8000, 200, lv = { [10] = 55 } },
    ['KNIGHTS_MINNE'] = { 389, 0, 8000, 200, lv = { [10] = 1 } },
    ['KNIGHTS_MINNE_II'] = { 390, 0, 8000, 200, lv = { [10] = 21 } },
    ['KNIGHTS_MINNE_III'] = { 391, 0, 8000, 200, lv = { [10] = 41 } },
    ['KNIGHTS_MINNE_IV'] = { 392, 0, 8000, 200, lv = { [10] = 61 } },
    ['VALOR_MINUET'] = { 394, 0, 8000, 200, lv = { [10] = 3 } },
    ['VALOR_MINUET_II'] = { 395, 0, 8000, 200, lv = { [10] = 23 } },
    ['VALOR_MINUET_III'] = { 396, 0, 8000, 200, lv = { [10] = 43 } },
    ['VALOR_MINUET_IV'] = { 397, 0, 8000, 200, lv = { [10] = 63 } },
    ['SWORD_MADRIGAL'] = { 399, 0, 8000, 200, lv = { [10] = 11 } },
    ['BLADE_MADRIGAL'] = { 400, 0, 8000, 200, lv = { [10] = 51 } },
    ['HUNTERS_PRELUDE'] = { 401, 0, 8000, 200, lv = { [10] = 31 } },
    ['ARCHERS_PRELUDE'] = { 402, 0, 8000, 200, lv = { [10] = 71 } },
    ['SHEEPFOE_MAMBO'] = { 403, 0, 8000, 200, lv = { [10] = 13 } },
    ['DRAGONFOE_MAMBO'] = { 404, 0, 8000, 200, lv = { [10] = 53 } },
    ['FOWL_AUBADE'] = { 405, 0, 8000, 200, lv = { [10] = 33 } },
    ['HERB_PASTORAL'] = { 406, 0, 8000, 200, lv = { [10] = 9 } },
    ['SHINING_FANTASIA'] = { 408, 0, 8000, 200, lv = { [10] = 56 } },
    ['SCOPS_OPERETTA'] = { 409, 0, 8000, 200, lv = { [10] = 19 } },
    ['PUPPETS_OPERETTA'] = { 410, 0, 8000, 200, lv = { [10] = 69 } },
    ['GOLD_CAPRICCIO'] = { 412, 0, 8000, 200, lv = { [10] = 54 } },
    ['WARDING_ROUND'] = { 414, 0, 8000, 200, lv = { [10] = 73 } },
    ['GOBLIN_GAVOTTE'] = { 415, 0, 8000, 200, lv = { [10] = 49 } },
    ['ADVANCING_MARCH'] = { 419, 0, 8000, 200, lv = { [10] = 29 } },
    ['VICTORY_MARCH'] = { 420, 0, 8000, 200, lv = { [10] = 60 } },
    ['BATTLEFIELD_ELEGY'] = { 421, 0, 2000, 200, lv = { [10] = 39 } },
    ['CARNAGE_ELEGY'] = { 422, 0, 2000, 200, lv = { [10] = 59 } },
    ['SINEWY_ETUDE'] = { 424, 0, 8000, 200, lv = { [10] = 34 } },
    ['DEXTROUS_ETUDE'] = { 425, 0, 8000, 200, lv = { [10] = 32 } },
    ['VIVACIOUS_ETUDE'] = { 426, 0, 8000, 200, lv = { [10] = 30 } },
    ['QUICK_ETUDE'] = { 427, 0, 8000, 200, lv = { [10] = 28 } },
    ['LEARNED_ETUDE'] = { 428, 0, 8000, 200, lv = { [10] = 26 } },
    ['SPIRITED_ETUDE'] = { 429, 0, 8000, 200, lv = { [10] = 24 } },
    ['ENCHANTING_ETUDE'] = { 430, 0, 8000, 200, lv = { [10] = 22 } },
    ['HERCULEAN_ETUDE'] = { 431, 0, 8000, 200, lv = { [10] = 74 } },
    ['UNCANNY_ETUDE'] = { 432, 0, 8000, 200, lv = { [10] = 72 } },
    ['VITAL_ETUDE'] = { 433, 0, 8000, 200, lv = { [10] = 70 } },
    ['SWIFT_ETUDE'] = { 434, 0, 8000, 200, lv = { [10] = 68 } },
    ['SAGE_ETUDE'] = { 435, 0, 8000, 200, lv = { [10] = 66 } },
    ['LOGICAL_ETUDE'] = { 436, 0, 8000, 200, lv = { [10] = 64 } },
    ['BEWITCHING_ETUDE'] = { 437, 0, 8000, 200, lv = { [10] = 62 } },
    ['FIRE_CAROL'] = { 438, 0, 8000, 200, lv = { [10] = 44 } },
    ['ICE_CAROL'] = { 439, 0, 8000, 200, lv = { [10] = 46 } },
    ['WIND_CAROL'] = { 440, 0, 8000, 200, lv = { [10] = 42 } },
    ['EARTH_CAROL'] = { 441, 0, 8000, 200, lv = { [10] = 38 } },
    ['LIGHTNING_CAROL'] = { 442, 0, 8000, 200, lv = { [10] = 48 } },
    ['WATER_CAROL'] = { 443, 0, 8000, 200, lv = { [10] = 40 } },
    ['LIGHT_CAROL'] = { 444, 0, 8000, 200, lv = { [10] = 36 } },
    ['DARK_CAROL'] = { 445, 0, 8000, 200, lv = { [10] = 50 } },
    ['FIRE_THRENODY'] = { 454, 0, 2000, 200, lv = { [10] = 20 } },
    ['ICE_THRENODY'] = { 455, 0, 2000, 200, lv = { [10] = 22 } },
    ['WIND_THRENODY'] = { 456, 0, 2000, 200, lv = { [10] = 18 } },
    ['EARTH_THRENODY'] = { 457, 0, 2000, 200, lv = { [10] = 14 } },
    ['LIGHTNING_THRENODY'] = { 458, 0, 2000, 200, lv = { [10] = 24 } },
    ['WATER_THRENODY'] = { 459, 0, 2000, 200, lv = { [10] = 16 } },
    ['LIGHT_THRENODY'] = { 460, 0, 2000, 200, lv = { [10] = 10 } },
    ['DARK_THRENODY'] = { 461, 0, 2000, 200, lv = { [10] = 12 } },
    ['MAGIC_FINALE'] = { 462, 0, 2000, 200, lv = { [10] = 33 } },
    ['FOE_LULLABY'] = { 463, 0, 2000, 200, lv = { [10] = 16 } },
    ['GODDESSS_HYMNUS'] = { 464, 0, 4000, 200, lv = { [10] = 71 } },
    ['CHOCOBO_MAZURKA'] = { 465, 0, 4000, 200, lv = { [10] = 73 } },
    ['MAIDENS_VIRELAI'] = { 466, 0, 4000, 160, lv = { [10] = 75 } },
    ['RAPTOR_MAZURKA'] = { 467, 0, 4000, 200, lv = { [10] = 37 } },
    ['FOE_SIRVENTE'] = { 468, 0, 8000, 200, lv = { [10] = 75 } },
    ['ADVENTURERS_DIRGE'] = { 469, 0, 8000, 200, lv = { [10] = 75 } },
    ['EMBRAVA'] = { 478, 1, 3000, 200, lv = { [20] = 5 } },
    ['KAUSTRA'] = { 502, 1, 5000, 200, lv = { [20] = 5 } },
    ['VENOM_SHELL'] = { 513, 86, 3000, 50, lv = { [16] = 42 } },
    ['MAELSTROM'] = { 515, 162, 6000, 50, lv = { [16] = 61 } },
    ['METALLIC_BODY'] = { 517, 19, 3000, 0, lv = { [16] = 8 } },
    ['SCREWDRIVER'] = { 519, 21, 500, 30, lv = { [16] = 26 } },
    ['MP_DRAINKISS'] = { 521, 20, 4000, 30, lv = { [16] = 42 } },
    ['DEATH_RAY'] = { 522, 49, 4500, 120, lv = { [16] = 34 } },
    ['SANDSPIN'] = { 524, 10, 1500, 50, lv = { [16] = 1 } },
    ['SMITE_OF_RAGE'] = { 527, 28, 500, 30, lv = { [16] = 34 } },
    ['BLUDGEON'] = { 529, 16, 500, 30, lv = { [16] = 18 } },
    ['REFUELING'] = { 530, 29, 1500, 0, lv = { [16] = 48 } },
    ['ICE_BREAK'] = { 531, 142, 5250, 50, lv = { [16] = 50 } },
    ['BLITZSTRAHL'] = { 532, 70, 4500, 120, lv = { [16] = 44 } },
    ['SELF_DESTRUCT'] = { 533, 100, 3250, 50, lv = { [16] = 50 } },
    ['MYSTERIOUS_LIGHT'] = { 534, 73, 3750, 50, lv = { [16] = 40 } },
    ['COLD_WAVE'] = { 535, 37, 4000, 50, lv = { [16] = 52 } },
    ['POISON_BREATH'] = { 536, 22, 3000, 120, lv = { [16] = 22 } },
    ['STINKING_GAS'] = { 537, 37, 4000, 50, lv = { [16] = 44 } },
    ['MEMENTO_MORI'] = { 538, 46, 3500, 0, lv = { [16] = 62 } },
    ['TERROR_TOUCH'] = { 539, 62, 3250, 50, lv = { [16] = 40 } },
    ['SPINAL_CLEAVE'] = { 540, 61, 500, 80, lv = { [16] = 63 } },
    ['BLOOD_SABER'] = { 541, 25, 4000, 50, lv = { [16] = 48 } },
    ['DIGEST'] = { 542, 20, 4000, 30, lv = { [16] = 36 } },
    ['MANDIBULAR_BITE'] = { 543, 38, 500, 30, lv = { [16] = 44 } },
    ['CURSED_SPHERE'] = { 544, 36, 3000, 120, lv = { [16] = 18 } },
    ['SICKLE_SLASH'] = { 545, 41, 500, 30, lv = { [16] = 48 } },
    ['COCOON'] = { 547, 10, 1750, 0, lv = { [16] = 8 } },
    ['FILAMENTED_HOLD'] = { 548, 38, 2000, 80, lv = { [16] = 52 } },
    ['POLLEN'] = { 549, 8, 2000, 0, lv = { [16] = 1 } },
    ['POWER_ATTACK'] = { 551, 5, 500, 30, lv = { [16] = 4 } },
    ['DEATH_SCISSORS'] = { 554, 51, 500, 30, lv = { [16] = 60 } },
    ['MAGNETITE_CLOUD'] = { 555, 86, 4500, 120, lv = { [16] = 46 } },
    ['EYES_ON_ME'] = { 557, 112, 4500, 120, lv = { [16] = 61 } },
    ['FRENETIC_RIP'] = { 560, 61, 500, 30, lv = { [16] = 63 } },
    ['FRIGHTFUL_ROAR'] = { 561, 32, 2000, 50, lv = { [16] = 50 } },
    ['HECATOMB_WAVE'] = { 563, 116, 5250, 120, lv = { [16] = 54 } },
    ['BODY_SLAM'] = { 564, 74, 1000, 50, lv = { [16] = 62 } },
    ['RADIANT_BREATH'] = { 565, 116, 5250, 120, lv = { [16] = 54 } },
    ['HELLDIVE'] = { 567, 16, 500, 30, lv = { [16] = 16 } },
    ['JET_STREAM'] = { 569, 47, 500, 120, lv = { [16] = 38 } },
    ['BLOOD_DRAIN'] = { 570, 10, 4000, 30, lv = { [16] = 20 } },
    ['SOUND_BLAST'] = { 572, 25, 4000, 50, lv = { [16] = 32 } },
    ['FEATHER_TICKLE'] = { 573, 48, 4000, 80, lv = { [16] = 64 } },
    ['FEATHER_BARRIER'] = { 574, 29, 2000, 0, lv = { [16] = 56 } },
    ['JETTATURA'] = { 575, 37, 500, 80, lv = { [16] = 48 } },
    ['YAWN'] = { 576, 55, 3000, 50, lv = { [16] = 64 } },
    ['FOOT_KICK'] = { 577, 5, 500, 30, lv = { [16] = 1 } },
    ['WILD_CARROT'] = { 578, 37, 2500, 200, lv = { [16] = 30 } },
    ['VORACIOUS_TRUNK'] = { 579, 72, 10000, 100, lv = { [16] = 64 } },
    ['HEALING_BREEZE'] = { 581, 55, 4500, 30, lv = { [16] = 16 } },
    ['CHAOTIC_EYE'] = { 582, 13, 3000, 120, lv = { [16] = 32 } },
    ['SHEEP_SONG'] = { 584, 22, 3000, 50, lv = { [16] = 16 } },
    ['RAM_CHARGE'] = { 585, 79, 500, 30, lv = { [16] = 73 } },
    ['CLAW_CYCLONE'] = { 587, 24, 1000, 120, lv = { [16] = 20 } },
    ['LOWING'] = { 588, 66, 7000, 50, lv = { [16] = 71 } },
    ['DIMENSIONAL_DEATH'] = { 589, 48, 500, 30, lv = { [16] = 60 } },
    ['HEAT_BREATH'] = { 591, 169, 7500, 120, lv = { [16] = 71 } },
    ['BLANK_GAZE'] = { 592, 25, 3000, 120, lv = { [16] = 38 } },
    ['MAGIC_FRUIT'] = { 593, 72, 2500, 200, lv = { [16] = 58 } },
    ['UPPERCUT'] = { 594, 31, 500, 30, lv = { [16] = 38 } },
    ['1000_NEEDLES'] = { 595, 350, 12000, 50, lv = { [16] = 62 } },
    ['PINECONE_BOMB'] = { 596, 48, 2500, 200, lv = { [16] = 36 } },
    ['SPROUT_SMACK'] = { 597, 6, 500, 30, lv = { [16] = 4 } },
    ['SOPORIFIC'] = { 598, 38, 3000, 50, lv = { [16] = 24 } },
    ['QUEASYSHROOM'] = { 599, 20, 2000, 120, lv = { [16] = 8 } },
    ['WILD_OATS'] = { 603, 9, 500, 120, lv = { [16] = 4 } },
    ['BAD_BREATH'] = { 604, 212, 8750, 120, lv = { [16] = 61 } },
    ['GEIST_WALL'] = { 605, 35, 3000, 50, lv = { [16] = 46 } },
    ['AWFUL_EYE'] = { 606, 32, 2500, 80, lv = { [16] = 46 } },
    ['FROST_BREATH'] = { 608, 136, 6500, 120, lv = { [16] = 66 } },
    ['INFRASONICS'] = { 610, 42, 3000, 30, lv = { [16] = 65 } },
    ['DISSEVERMENT'] = { 611, 74, 500, 30, lv = { [16] = 72 } },
    ['ACTINIC_BURST'] = { 612, 24, 500, 50, lv = { [16] = 74 } },
    ['REACTOR_COOL'] = { 613, 28, 3000, 0, lv = { [16] = 74 } },
    ['SALINE_COAT'] = { 614, 66, 3000, 0, lv = { [16] = 72 } },
    ['PLASMA_CHARGE'] = { 615, 24, 3000, 0, lv = { [16] = 75 } },
    ['TEMPORAL_SHIFT'] = { 616, 48, 500, 50, lv = { [16] = 73 } },
    ['VERTICAL_CLEAVE'] = { 617, 86, 500, 30, lv = { [16] = 75 } },
    ['BLASTBOMB'] = { 618, 36, 2250, 120, lv = { [16] = 18 } },
    ['BATTLE_DANCE'] = { 620, 12, 1000, 50, lv = { [16] = 12 } },
    ['SANDSPRAY'] = { 621, 43, 3000, 50, lv = { [16] = 66 } },
    ['GRAND_SLAM'] = { 622, 24, 1000, 50, lv = { [16] = 30 } },
    ['HEAD_BUTT'] = { 623, 12, 500, 30, lv = { [16] = 12 } },
    ['BOMB_TOSS'] = { 626, 42, 3750, 120, lv = { [16] = 28 } },
    ['FRYPAN'] = { 628, 65, 1000, 50, lv = { [16] = 63 } },
    ['FLYING_HIP_PRESS'] = { 629, 125, 5750, 50, lv = { [16] = 58 } },
    ['HYDRO_SHOT'] = { 631, 55, 500, 30, lv = { [16] = 63 } },
    ['DIAMONDHIDE'] = { 632, 99, 7000, 100, lv = { [16] = 67 } },
    ['ENERVATION'] = { 633, 48, 3500, 100, lv = { [16] = 67 } },
    ['LIGHT_OF_PENANCE'] = { 634, 53, 3000, 120, lv = { [16] = 58 } },
    ['WARM_UP'] = { 636, 59, 3000, 0, lv = { [16] = 68 } },
    ['FIRESPIT'] = { 637, 121, 6500, 200, lv = { [16] = 68 } },
    ['FEATHER_STORM'] = { 638, 12, 500, 120, lv = { [16] = 12 } },
    ['TAIL_SLAP'] = { 640, 77, 1000, 50, lv = { [16] = 69 } },
    ['HYSTERIC_BARRAGE'] = { 641, 61, 500, 30, lv = { [16] = 69 } },
    ['AMPLIFICATION'] = { 642, 48, 4000, 200, lv = { [16] = 70 } },
    ['CANNONBALL'] = { 643, 66, 500, 200, lv = { [16] = 70 } },
    ['MIND_BLAST'] = { 644, 82, 3000, 100, lv = { [16] = 73 } },
    ['EXUVIATION'] = { 645, 40, 3000, 0, lv = { [16] = 75 } },
    ['MAGIC_HAMMER'] = { 646, 40, 4000, 100, lv = { [16] = 74 } },
    ['ZEPHYR_MANTLE'] = { 647, 31, 4000, 0, lv = { [16] = 65 } },
    ['REGURGITATION'] = { 648, 69, 3000, 200, lv = { [16] = 69 } },
    ['SEEDSPRAY'] = { 650, 61, 2500, 100, lv = { [16] = 61 } },
    ['CORROSIVE_OOZE'] = { 651, 55, 3500, 100, lv = { [16] = 66 } },
    ['SPIRAL_SPIN'] = { 652, 39, 2500, 120, lv = { [16] = 60 } },
    ['ASURAN_CLAWS'] = { 653, 81, 2000, 30, lv = { [16] = 70 } },
    ['SUB_ZERO_SMASH'] = { 654, 44, 1000, 50, lv = { [16] = 72 } },
    ['TRIUMPHANT_ROAR'] = { 655, 36, 1750, 0, lv = { [16] = 71 } },
    ['INDI_REGEN'] = { 768, 37, 2000, 0, lv = { [21] = 15 } },
    ['INDI_POISON'] = { 769, 12, 2000, 0, lv = { [21] = 1 } },
    ['INDI_REFRESH'] = { 770, 63, 2000, 0, lv = { [21] = 30 } },
    ['INDI_STR'] = { 772, 63, 2000, 0, lv = { [21] = 48 } },
    ['INDI_DEX'] = { 773, 63, 2000, 0, lv = { [21] = 45 } },
    ['INDI_VIT'] = { 774, 63, 2000, 0, lv = { [21] = 42 } },
    ['INDI_AGI'] = { 775, 63, 2000, 0, lv = { [21] = 39 } },
    ['INDI_INT'] = { 776, 63, 2000, 0, lv = { [21] = 36 } },
    ['INDI_MND'] = { 777, 63, 2000, 0, lv = { [21] = 33 } },
    ['INDI_CHR'] = { 778, 63, 2000, 0, lv = { [21] = 30 } },
    ['INDI_FURY'] = { 779, 70, 2000, 0, lv = { [21] = 34 } },
    ['INDI_BARRIER'] = { 780, 59, 2000, 0, lv = { [21] = 28 } },
    ['INDI_ACUMEN'] = { 781, 91, 2000, 0, lv = { [21] = 46 } },
    ['INDI_FEND'] = { 782, 80, 2000, 0, lv = { [21] = 40 } },
    ['INDI_PRECISION'] = { 783, 25, 2000, 0, lv = { [21] = 10 } },
    ['INDI_VOIDANCE'] = { 784, 17, 2000, 0, lv = { [21] = 4 } },
    ['INDI_FOCUS'] = { 785, 49, 2000, 0, lv = { [21] = 22 } },
    ['INDI_ATTUNEMENT'] = { 786, 38, 2000, 0, lv = { [21] = 16 } },
    ['INDI_SLIP'] = { 791, 112, 2000, 0, lv = { [21] = 58 } },
    ['INDI_TORPOR'] = { 792, 101, 2000, 0, lv = { [21] = 52 } },
    ['INDI_VEX'] = { 793, 136, 2000, 0, lv = { [21] = 70 } },
    ['INDI_LANGUOR'] = { 794, 124, 2000, 0, lv = { [21] = 64 } },
    ['INDI_SLOW'] = { 795, 94, 2000, 0, lv = { [21] = 48 } },
    ['INDI_PARALYSIS'] = { 796, 107, 2000, 0, lv = { [21] = 68 } },
    ['GEO_REGEN'] = { 798, 74, 2000, 200, lv = { [21] = 19 } },
    ['GEO_POISON'] = { 799, 25, 2000, 200, lv = { [21] = 5 } },
    ['GEO_REFRESH'] = { 800, 126, 2000, 200, lv = { [21] = 34 } },
    ['GEO_STR'] = { 802, 126, 2000, 200, lv = { [21] = 52 } },
    ['GEO_DEX'] = { 803, 126, 2000, 200, lv = { [21] = 49 } },
    ['GEO_VIT'] = { 804, 126, 2000, 200, lv = { [21] = 46 } },
    ['GEO_AGI'] = { 805, 126, 2000, 200, lv = { [21] = 43 } },
    ['GEO_INT'] = { 806, 126, 2000, 200, lv = { [21] = 40 } },
    ['GEO_MND'] = { 807, 126, 2000, 200, lv = { [21] = 37 } },
    ['GEO_CHR'] = { 808, 126, 2000, 200, lv = { [21] = 34 } },
    ['GEO_FURY'] = { 809, 140, 2000, 200, lv = { [21] = 38 } },
    ['GEO_BARRIER'] = { 810, 119, 2000, 200, lv = { [21] = 32 } },
    ['GEO_ACUMEN'] = { 811, 182, 2000, 200, lv = { [21] = 50 } },
    ['GEO_FEND'] = { 812, 161, 2000, 200, lv = { [21] = 44 } },
    ['GEO_PRECISION'] = { 813, 50, 2000, 200, lv = { [21] = 14 } },
    ['GEO_VOIDANCE'] = { 814, 35, 2000, 200, lv = { [21] = 8 } },
    ['GEO_FOCUS'] = { 815, 98, 2000, 200, lv = { [21] = 26 } },
    ['GEO_ATTUNEMENT'] = { 816, 77, 2000, 200, lv = { [21] = 20 } },
    ['GEO_SLIP'] = { 821, 225, 2000, 200, lv = { [21] = 62 } },
    ['GEO_TORPOR'] = { 822, 203, 2000, 200, lv = { [21] = 56 } },
    ['GEO_VEX'] = { 823, 273, 2000, 200, lv = { [21] = 74 } },
    ['GEO_LANGUOR'] = { 824, 249, 2000, 200, lv = { [21] = 68 } },
    ['GEO_SLOW'] = { 825, 189, 2000, 200, lv = { [21] = 52 } },
    ['GEO_PARALYSIS'] = { 826, 215, 2000, 200, lv = { [21] = 72 } },
    ['FIRA'] = { 828, 93, 1500, 100, lv = { [21] = 40 } },
    ['BLIZZARA'] = { 830, 108, 1500, 100, lv = { [21] = 45 } },
    ['AERA'] = { 832, 79, 1500, 100, lv = { [21] = 35 } },
    ['STONERA'] = { 834, 54, 1500, 100, lv = { [21] = 25 } },
    ['STONERA_II'] = { 835, 143, 3000, 100, lv = { [21] = 70 } },
    ['THUNDARA'] = { 836, 123, 1500, 100, lv = { [21] = 50 } },
    ['WATERA'] = { 838, 66, 1500, 100, lv = { [21] = 30 } },
    ['WATERA_II'] = { 839, 163, 3000, 100, lv = { [21] = 75 } },
    ['FOIL'] = { 840, 48, 1000, 0, lv = { [22] = 58 } },
    ['DISTRACT'] = { 841, 32, 3000, 200, lv = { [5] = 35 } },
    ['FRAZZLE'] = { 843, 38, 3000, 200, lv = { [5] = 42 } },
    ['FLURRY'] = { 845, 40, 3000, 200, lv = { [5] = 48 } },
    ['ATOMOS'] = { 847, 50, 5000, 200, lv = { [15] = 75 } },
}
local ABILITY = {
    ['MIGHTY_STRIKES'] = { 16, 1, 0, 3600, 0, 0 },
    ['HUNDRED_FISTS'] = { 17, 2, 0, 3600, 0, 0 },
    ['BENEDICTION'] = { 18, 3, 0, 3600, 0, 0 },
    ['MANAFONT'] = { 19, 4, 0, 3600, 0, 0 },
    ['CHAINSPELL'] = { 20, 5, 0, 3600, 0, 0 },
    ['PERFECT_DODGE'] = { 21, 6, 0, 3600, 0, 0 },
    ['INVINCIBLE'] = { 22, 7, 0, 3600, 0, 0 },
    ['BLOOD_WEAPON'] = { 23, 8, 0, 3600, 0, 0 },
    ['SOUL_VOICE'] = { 25, 10, 0, 3600, 0, 0 },
    ['EAGLE_EYE_SHOT'] = { 26, 11, 0, 3600, 20, 0 },
    ['MEIKYO_SHISUI'] = { 27, 12, 0, 3600, 0, 0 },
    ['MIJIN_GAKURE'] = { 28, 13, 0, 3600, 16, 0 },
    ['SPIRIT_SURGE'] = { 29, 14, 0, 3600, 0, 0 },
    ['BERSERK'] = { 31, 1, 15, 300, 0, 1 },
    ['WARCRY'] = { 32, 1, 35, 300, 0, 2 },
    ['DEFENDER'] = { 33, 1, 25, 180, 0, 3 },
    ['AGGRESSOR'] = { 34, 1, 45, 300, 0, 4 },
    ['PROVOKE'] = { 35, 1, 5, 30, 16, 5 },
    ['FOCUS'] = { 36, 2, 25, 120, 0, 13 },
    ['DODGE'] = { 37, 2, 15, 120, 0, 14 },
    ['CHAKRA'] = { 38, 2, 35, 180, 0, 15 },
    ['BOOST'] = { 39, 2, 5, 60, 0, 16 },
    ['COUNTERSTANCE'] = { 40, 2, 45, 300, 0, 17 },
    ['STEAL'] = { 41, 6, 5, 300, 3, 60 },
    ['FLEE'] = { 42, 6, 25, 300, 0, 62 },
    ['HIDE'] = { 43, 6, 45, 300, 0, 63 },
    ['SNEAK_ATTACK'] = { 44, 6, 15, 60, 0, 64 },
    ['MUG'] = { 45, 6, 35, 300, 3, 65 },
    ['SHIELD_BASH'] = { 46, 7, 15, 60, 3, 73 },
    ['HOLY_CIRCLE'] = { 47, 7, 5, 300, 0, 74 },
    ['SENTINEL'] = { 48, 7, 30, 300, 0, 75 },
    ['SOULEATER'] = { 49, 8, 30, 360, 0, 85 },
    ['ARCANE_CIRCLE'] = { 50, 8, 5, 300, 0, 86 },
    ['LAST_RESORT'] = { 51, 8, 15, 300, 0, 87 },
    ['SCAVENGE'] = { 56, 11, 10, 60, 0, 121 },
    ['SHADOWBIND'] = { 57, 11, 40, 300, 20, 122 },
    ['CAMOUFLAGE'] = { 58, 11, 20, 300, 0, 123 },
    ['SHARPSHOT'] = { 59, 11, 1, 300, 0, 124 },
    ['BARRAGE'] = { 60, 11, 30, 300, 0, 125 },
    ['CALL_WYVERN'] = { 61, 14, 1, 1200, 0, 163 },
    ['THIRD_EYE'] = { 62, 12, 15, 60, 0, 133 },
    ['MEDITATE'] = { 63, 12, 30, 180, 0, 134 },
    ['WARDING_CIRCLE'] = { 64, 12, 5, 300, 0, 135 },
    ['ANCIENT_CIRCLE'] = { 65, 14, 5, 300, 0, 157 },
    ['JUMP'] = { 66, 14, 10, 60, 8, 158 },
    ['HIGH_JUMP'] = { 67, 14, 35, 120, 10, 159 },
    ['SUPER_JUMP'] = { 68, 14, 50, 180, 12, 160 },
    ['DIVINE_SEAL'] = { 74, 3, 15, 600, 0, 26 },
    ['ELEMENTAL_SEAL'] = { 75, 4, 15, 600, 0, 38 },
    ['TRICK_ATTACK'] = { 76, 6, 30, 60, 0, 66 },
    ['WEAPON_BASH'] = { 77, 8, 20, 180, 3, 88 },
    ['COVER'] = { 79, 7, 35, 180, 16, 76 },
    ['SPIRIT_LINK'] = { 80, 14, 25, 90, 0, 162 },
    ['CHI_BLAST'] = { 82, 2, 41, 180, 16, 18 },
    ['CONVERT'] = { 83, 5, 40, 600, 0, 49 },
    ['ACCOMPLICE'] = { 84, 6, 65, 300, 12, 69 },
    ['UNLIMITED_SHOT'] = { 86, 11, 51, 180, 0, 126 },
    ['DISMISS'] = { 87, 14, 1, 300, 0, 161 },
    ['RAMPART'] = { 92, 7, 62, 180, 0, 77 },
    ['WARRIORS_CHARGE'] = { 149, 1, 75, 300, 0, 6 },
    ['TOMAHAWK'] = { 150, 1, 75, 180, 10, 7 },
    ['MANTRA'] = { 151, 2, 75, 600, 0, 19 },
    ['FORMLESS_STRIKES'] = { 152, 2, 75, 600, 0, 20 },
    ['MARTYR'] = { 153, 3, 75, 600, 20, 27 },
    ['DEVOTION'] = { 154, 3, 75, 600, 10, 28 },
    ['ASSASSINS_CHARGE'] = { 155, 6, 75, 300, 0, 67 },
    ['FEINT'] = { 156, 6, 75, 120, 0, 68 },
    ['FEALTY'] = { 157, 7, 75, 600, 0, 78 },
    ['CHIVALRY'] = { 158, 7, 75, 600, 0, 79 },
    ['DARK_SEAL'] = { 159, 8, 75, 300, 0, 89 },
    ['DIABOLIC_EYE'] = { 160, 8, 75, 300, 0, 90 },
    ['NIGHTINGALE'] = { 163, 10, 75, 600, 0, 109 },
    ['TROUBADOUR'] = { 164, 10, 75, 600, 0, 110 },
    ['STEALTH_SHOT'] = { 165, 11, 75, 300, 0, 127 },
    ['FLASHY_SHOT'] = { 166, 11, 75, 600, 0, 128 },
    ['SHIKIKOYO'] = { 167, 12, 75, 300, 10, 136 },
    ['BLADE_BASH'] = { 168, 12, 75, 180, 3, 137 },
    ['DEEP_BREATHING'] = { 169, 14, 75, 300, 0, 164 },
    ['ANGON'] = { 170, 14, 75, 180, 10, 165 },
    ['SANGE'] = { 171, 13, 75, 180, 0, 145 },
    ['HASSO'] = { 173, 12, 25, 60, 0, 138 },
    ['SEIGAN'] = { 174, 12, 35, 60, 0, 139 },
    ['TRANCE'] = { 181, 19, 0, 3600, 0, 0 },
    ['SAMBAS'] = { 182, 19, 5, 0, 0, 216 },
    ['WALTZES'] = { 183, 19, 15, 0, 0, 217 },
    ['DRAIN_SAMBA'] = { 184, 19, 5, 60, 0, 216 },
    ['DRAIN_SAMBA_II'] = { 185, 19, 35, 60, 0, 216 },
    ['DRAIN_SAMBA_III'] = { 186, 19, 65, 60, 0, 216 },
    ['ASPIR_SAMBA'] = { 187, 19, 25, 60, 0, 216 },
    ['ASPIR_SAMBA_II'] = { 188, 19, 60, 60, 0, 216 },
    ['HASTE_SAMBA'] = { 189, 19, 45, 60, 0, 216 },
    ['CURING_WALTZ'] = { 190, 19, 15, 6, 20, 217 },
    ['CURING_WALTZ_II'] = { 191, 19, 30, 8, 20, 186 },
    ['CURING_WALTZ_III'] = { 192, 19, 45, 10, 20, 187 },
    ['CURING_WALTZ_IV'] = { 193, 19, 70, 13, 20, 188 },
    ['HEALING_WALTZ'] = { 194, 19, 35, 8, 20, 215 },
    ['DIVINE_WALTZ'] = { 195, 19, 25, 13, 10, 225 },
    ['SPECTRAL_JIG'] = { 196, 19, 25, 30, 0, 218 },
    ['CHOCOBO_JIG'] = { 197, 19, 55, 60, 0, 218 },
    ['JIGS'] = { 198, 19, 25, 0, 0, 218 },
    ['STEPS'] = { 199, 19, 20, 0, 0, 220 },
    ['FLOURISHES_I'] = { 200, 19, 20, 0, 0, 0 },
    ['QUICKSTEP'] = { 201, 19, 20, 5, 3, 220 },
    ['BOX_STEP'] = { 202, 19, 30, 5, 3, 220 },
    ['STUTTER_STEP'] = { 203, 19, 40, 5, 3, 220 },
    ['ANIMATED_FLOURISH'] = { 204, 19, 20, 30, 16, 221 },
    ['DESPERATE_FLOURISH'] = { 205, 19, 30, 20, 3, 221 },
    ['REVERSE_FLOURISH'] = { 206, 19, 40, 30, 0, 222 },
    ['VIOLENT_FLOURISH'] = { 207, 19, 45, 20, 3, 221 },
    ['BUILDING_FLOURISH'] = { 208, 19, 50, 10, 0, 222 },
    ['WILD_FLOURISH'] = { 209, 19, 60, 30, 3, 222 },
    ['TABULA_RASA'] = { 210, 20, 0, 3600, 0, 0 },
    ['LIGHT_ARTS'] = { 211, 20, 10, 60, 0, 228 },
    ['DARK_ARTS'] = { 212, 20, 10, 60, 0, 232 },
    ['FLOURISHES_II'] = { 213, 19, 40, 0, 0, 222 },
    ['MODUS_VERITAS'] = { 214, 20, 65, 180, 20, 230 },
    ['PENURY'] = { 215, 20, 10, 1, 0, 231 },
    ['CELERITY'] = { 216, 20, 25, 1, 0, 231 },
    ['RAPTURE'] = { 217, 20, 55, 1, 0, 231 },
    ['ACCESSION'] = { 218, 20, 40, 1, 0, 231 },
    ['PARSIMONY'] = { 219, 20, 10, 1, 0, 231 },
    ['ALACRITY'] = { 220, 20, 25, 1, 0, 231 },
    ['EBULLIENCE'] = { 221, 20, 55, 1, 0, 231 },
    ['MANIFESTATION'] = { 222, 20, 40, 1, 0, 231 },
    ['STRATAGEMS'] = { 223, 20, 10, 0, 0, 233 },
    ['VELOCITY_SHOT'] = { 224, 11, 45, 60, 0, 129 },
    ['RETALIATION'] = { 226, 1, 60, 180, 0, 8 },
    ['FOOTWORK'] = { 227, 2, 65, 300, 0, 21 },
    ['PIANISSIMO'] = { 229, 10, 20, 5, 0, 112 },
    ['SEKKANOKI'] = { 230, 12, 40, 300, 0, 140 },
    ['SUBLIMATION'] = { 233, 20, 35, 30, 0, 234 },
    ['ADDENDUM_WHITE'] = { 234, 20, 10, 1, 0, 231 },
    ['ADDENDUM_BLACK'] = { 235, 20, 30, 1, 0, 231 },
    ['COLLABORATOR'] = { 236, 6, 65, 60, 12, 69 },
    ['SABER_DANCE'] = { 237, 19, 75, 180, 0, 219 },
    ['FAN_DANCE'] = { 238, 19, 75, 180, 0, 224 },
    ['NO_FOOT_RISE'] = { 239, 19, 75, 180, 0, 223 },
    ['ALTRUISM'] = { 240, 20, 75, 1, 0, 231 },
    ['FOCALIZATION'] = { 241, 20, 75, 1, 0, 231 },
    ['TRANQUILITY'] = { 242, 20, 75, 1, 0, 231 },
    ['EQUANIMITY'] = { 243, 20, 75, 1, 0, 231 },
    ['ENLIGHTENMENT'] = { 244, 20, 75, 300, 0, 235 },
    ['AFFLATUS_SOLACE'] = { 245, 3, 40, 60, 0, 29 },
    ['AFFLATUS_MISERY'] = { 246, 3, 40, 60, 0, 30 },
    ['COMPOSURE'] = { 247, 5, 50, 300, 0, 50 },
    ['YONIN'] = { 248, 13, 40, 180, 0, 146 },
    ['INNIN'] = { 249, 13, 40, 180, 0, 147 },
    ['KONZEN_ITTAI'] = { 320, 12, 65, 180, 3, 132 },
    ['BOLSTER'] = { 343, 21, 1, 3600, 0, 0 },
    ['SWIPE'] = { 344, 22, 25, 90, 3, 241 },
    ['FULL_CIRCLE'] = { 345, 21, 5, 10, 0, 243 },
    ['LASTING_EMANATION'] = { 346, 21, 25, 300, 0, 244 },
    ['ECLIPTIC_ATTRITION'] = { 347, 21, 25, 300, 0, 244 },
    ['COLLIMATED_FERVOR'] = { 348, 21, 40, 300, 0, 245 },
    ['LIFE_CYCLE'] = { 349, 21, 50, 600, 0, 246 },
    ['BLAZE_OF_GLORY'] = { 350, 21, 60, 600, 0, 247 },
    ['DEMATERIALIZE'] = { 351, 21, 70, 600, 0, 248 },
    ['MENDING_HALATION'] = { 354, 21, 75, 300, 0, 251 },
    ['RADIAL_ARCANA'] = { 355, 21, 75, 300, 0, 252 },
    ['ELEMENTAL_SFORZO'] = { 356, 22, 0, 3600, 0, 0 },
    ['RUNE_ENCHANTMENT'] = { 357, 22, 5, 0, 0, 92 },
    ['IGNIS'] = { 358, 22, 5, 5, 0, 10 },
    ['GELUS'] = { 359, 22, 5, 5, 0, 10 },
    ['FLABRA'] = { 360, 22, 5, 5, 0, 10 },
    ['TELLUS'] = { 361, 22, 5, 5, 0, 10 },
    ['SULPOR'] = { 362, 22, 5, 5, 0, 10 },
    ['UNDA'] = { 363, 22, 5, 5, 0, 10 },
    ['LUX'] = { 364, 22, 5, 5, 0, 10 },
    ['TENEBRAE'] = { 365, 22, 5, 5, 0, 10 },
    ['VALLATION'] = { 366, 22, 10, 180, 0, 23 },
    ['SWORDPLAY'] = { 367, 22, 20, 300, 0, 24 },
    ['LUNGE'] = { 368, 22, 25, 180, 3, 25 },
    ['PFLUG'] = { 369, 22, 40, 180, 0, 59 },
    ['EMBOLDEN'] = { 370, 22, 60, 600, 0, 72 },
    ['VALIANCE'] = { 371, 22, 50, 300, 0, 113 },
    ['GAMBIT'] = { 372, 22, 70, 300, 3, 116 },
    ['RAYKE'] = { 375, 22, 75, 300, 3, 119 },
    ['BATTUTA'] = { 376, 22, 75, 300, 0, 120 },
    ['WARD'] = { 379, 22, 1, 0, 0, 142 },
    ['EFFUSION'] = { 380, 22, 1, 0, 0, 143 },
    ['CHOCOBO_JIG_II'] = { 381, 19, 70, 60, 0, 218 },
    ['VIVACIOUS_PULSE'] = { 383, 22, 65, 60, 0, 242 },
    ['CONTRADANCE'] = { 384, 19, 50, 300, 0, 229 },
    ['ENTRUST'] = { 386, 21, 75, 600, 0, 93 },
    ['CONSUME_MANA'] = { 389, 8, 55, 60, 0, 95 },
    ['SPIRIT_BOND'] = { 393, 14, 65, 60, 4, 149 },
    ['MAJESTY'] = { 394, 7, 70, 60, 0, 150 },
    ['ACID_MIST'] = { 740, 10, 25, 2, 3, 102 },
    ['TP_DRAINKISS'] = { 741, 10, 25, 3, 3, 102 },
}
-- GOWN_DATA end
H.SPELL, H.ABILITY = SPELL, ABILITY

-----------------------------------
-- U2 helpers
-----------------------------------
local function now() return os.time() end
local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local onceSeen = keep('common.onceSeen')
local function once(key, text)
    if onceSeen[key] or not loud(text) then return end      -- a quiet note is not used up: it still prints once under !gown debug
    onceSeen[key] = true
    say(text)
end
H.once = once

local function norm(name)
    if type(name) ~= 'string' then return name end
    return (name:upper():gsub("[%s%-']", '_'):gsub('__+', '_'))
end
H.norm = norm

function H.hpp(e) return try(function() return e:getHPP() end) or 0 end
function H.mpp(e) return try(function() return e:getMPP() end) or 0 end
function H.tp(e) return try(function() return e:getTP() end) or 0 end
function H.level(mob) return try(function() return mob:getMainLvl() end) or 1 end

-- The server's buff range switch (settings map.TRUST_AOE_RANGE, set in the launcher): 'retail' = a party area effect reaches mates only inside
-- its radius, 'extended' = the stock server (every mate at any distance). A server without the key is the stock server, so 'extended'.
-- Read only: nothing in the movement, placement or Bard logic branches on it; only the notice lines of the windows do.
function H.aoeRange()
    local v = try(function() return xi.settings.map.TRUST_AOE_RANGE end)
    return v == 'retail' and 'retail' or 'extended'
end

-- effective sub level: min(sub job level, floor(main / 2)); the sub job is unlocked from main level 18
function H.subLvl(mob)
    local main = H.level(mob)
    if main < 18 then return 0 end
    local s = try(function() return mob:getSubLvl() end) or 0
    return math.min(s, math.floor(main / 2))
end

function H.subJob(mob)
    if H.subLvl(mob) <= 0 then return 0 end
    local j = try(function() return mob:getSubJob() end)
    return tonumber(j) or 0
end

-- unlocked(mob, 'spell'|'ability', NAME): from the SQL tables only, never guessed. Returns true, 'main'|'sub'.
function H.unlocked(mob, kind, name)
    name = norm(name)
    local main, mainJob = H.level(mob), try(function() return mob:getMainJob() end) or 0
    local sub, subJob = H.subLvl(mob), H.subJob(mob)
    if kind == 'spell' then
        local s = SPELL[name]
        if s == nil then return false end
        if s.lv[mainJob] ~= nil and main >= s.lv[mainJob] then return true, 'main' end
        if subJob ~= 0 and s.lv[subJob] ~= nil and sub >= s.lv[subJob] then return true, 'sub' end
        return false
    elseif kind == 'ability' then
        local a = ABILITY[name]
        if a == nil then return false end
        if a[2] == mainJob and main >= a[3] then return true, 'main' end
        if subJob ~= 0 and a[2] == subJob and a[3] > 0 and sub >= a[3] then return true, 'sub' end     -- level 0 = two-hour: main job only
        return false
    end

    return false
end

-- Dia / Bio family (Dia, Dia II, Dia III, Diaga..., Bio, Bio II, Bio III). WHM never casts these automatically.
function H.isDia(name)
    local n = norm(name)
    if type(n) ~= 'string' then return false end
    return n:sub(1, 3) == 'DIA' or n:sub(1, 3) == 'BIO'
end

H.WHM = 3
H.JOB = { WAR = 1, MNK = 2, WHM = 3, BLM = 4, RDM = 5, THF = 6, PLD = 7, DRK = 8, BST = 9, BRD = 10, RNG = 11, SAM = 12, NIN = 13, DRG = 14,
          SMN = 15, BLU = 16, COR = 17, PUP = 18, DNC = 19, SCH = 20, GEO = 21, RUN = 22 }

-- party look-ups
local isFoeEntityLate
-- (same order as U1 findByJobs, but "not me" by id, so it also works for the player proxy)
local function findByJobsId(mob, jobs)
    local me = mob:getID()
    for _, j in ipairs(jobs) do
        for _, e in ipairs(party(mob)) do
            if e:getID() ~= me and e:isAlive() and e:getMainJob() == j and e:getZoneID() == mob:getZoneID() then return e end
        end
    end
end
function H.tankOf(mob) return findByJobsId(mob, TANK_JOBS) end
function H.healerOf(mob) return findByJobsId(mob, SHARED.ROLE.healer) end

-----------------------------------
-- U2: the player character. Gambits never moves, faces, retargets or engages the human player. Rows get a proxy of the PC whose
-- movement/targeting/acting methods are no-ops (logged once), and every H helper refuses them for a PC. Spells/abilities for a PC are only
-- recorded as suggestions (H.SUGGEST); the engine does not drive PC actions (that needs the client-side player path).
-----------------------------------
H.PC_BLOCK = { pathTo = true, clearPath = true, lookAt = true, setTarget = true, engage = true, disengage = true, follow = true,
               castSpell = true, useJobAbility = true, useMobAbility = true, setMobMod = true, setPos = true, teleport = true,
               attack = true, changeTarget = true, setAutoAttackEnabled = true }
H.SUGGEST = keep('common.SUGGEST')     -- [pcId] = { action = text } set by castSpell/useAbility/weaponSkill when the subject is the PC

function H.isPC(e)
    if e == nil then return false end
    if type(e) == 'table' and rawget(e, '__gownPC') then return true end
    local ok, t = pcall(function() return e:getObjType() end)
    return ok and xi.objType ~= nil and t == xi.objType.PC
end

function H.real(e)
    if type(e) == 'table' and rawget(e, '__gownPC') then return rawget(e, '__real') end
    return e
end

function H.blocked(pc, what, row)
    once('pcblock:' .. tostring(what), string.format('a row tried %s on the player (%s); refused: Gambits never moves, faces, retargets or engages the player',
        tostring(what), row or '?'))
    return false
end

-- The PC's scratch local vars (what rows write through the proxy) are kept in a Lua table, never on the human's entity: the advisory
-- rows would otherwise leave GOWN_OPEN, GOWN_SC_T... on the player (mates read those). Per-fight keys are cleared when the party is idle.
H.PCVARS = keep('common.PCVARS')
H.PC_FIGHT_KEYS = { 'GOWN_OPEN', 'GOWN_SAFE0', 'GOWN_HITT', 'GOWN_FD', 'GOWN_PH', 'GOWN_PHT', 'GOWN_SC_T', 'GOWN_SC_BY', 'GOWN_SC_FOE' }
function H.playerProxy(pc)
    local p = { __gownPC = true, __real = pc }
    local pid = try(function() return pc:getID() end) or 0
    H.PCVARS[pid] = H.PCVARS[pid] or {}
    local vars = H.PCVARS[pid]
    setmetatable(p, { __index = function(_, k)
        if k == 'getMaster' then return function() return pc end end          -- so party()/cfg() see the player's own party
        if k == 'setLocalVar' then return function(_, name, v) vars[name] = v end end
        if k == 'getLocalVar' then
            return function(_, name)
                if vars[name] ~= nil then return vars[name] end
                return pc:getLocalVar(name)
            end
        end
        if H.PC_BLOCK[k] then return function() return H.blocked(pc, k) end end
        local f = pc[k]
        if type(f) == 'function' then
            return function(_, ...)
                local args = { ... }
                for i = 1, select('#', ...) do args[i] = H.real(args[i]) end
                return f(pc, (rawget(table, 'unpack') or unpack)(args, 1, select('#', ...)))
            end
        end
        return f
    end })
    if not H.fighting(party(p)) then
        for _, k in ipairs(H.PC_FIGHT_KEYS) do vars[k] = nil end
    end

    return p
end

-- PC: stationary actions on what the player already has targeted (allies: any); records the suggestion, never acts
local function pcSuggest(mob, verb, name, target)
    local pc = H.real(mob)
    if isFoeEntityLate(target) then
        local cur = try(function() return pc:getTarget() end)
        if cur == nil or try(function() return cur:getID() end) ~= try(function() return target:getID() end) then return false end
    end
    H.SUGGEST[pc:getID()] = { action = string.format('%s %s%s', verb, tostring(name), (target ~= nil and H.real(target) ~= pc) and (' on ' .. H.nameOf(target)) or '') }
    return true
end
H.pcSuggest = pcSuggest

-- U2 guarded movement/targeting for rows: mates only; a PC gets false (and one log line)
function H.lookAt(mob, t)
    if H.isPC(mob) then return H.blocked(mob, 'lookAt') end
    return pcall(function() mob:lookAt(t:getPos()) end)
end
-- (live 12/14) a melee mate stood in her spot with her back or side to the foe and never swung: nothing turned her to it. In a fight, when she stands within
-- reach of the foe (not walking to a far spot), she looks at it. Mates only; a mage or a healer keeps her own facing.
function H.faceFoe(mob, foe)
    if mob == nil or foe == nil or H.isPC(mob) or H.nonMelee(mob) then return false end
    local ok = pcall(function()
        local mp, fp = mob:getPos(), foe:getPos()
        if flat(mp, fp) <= 6 then mob:lookAt(fp) end
    end)
    return ok
end
function H.engage(mob, t)
    if H.isPC(mob) then return H.blocked(mob, 'engage') end
    return pcall(function() mob:engage(t:getTargID()) end)
end
function H.disengage(mob)
    if H.isPC(mob) then return H.blocked(mob, 'disengage') end
    return pcall(function() mob:disengage() end)
end
function H.setTarget(mob, t)
    return H.blocked(mob, 'setTarget')     -- no row ever retargets anyone through H
end

-- is this mate the party's tank? (her job is a tank job and nobody with a higher-priority tank job is in the party)
function H.isTank(mob)
    local j = try(function() return mob:getMainJob() end)
    local mine
    for i, t in ipairs(TANK_JOBS) do if t == j then mine = i end end
    if mine == nil then return false end
    local other = H.tankOf(mob)
    if other == nil then return true end
    local theirs
    for i, t in ipairs(TANK_JOBS) do if t == other:getMainJob() then theirs = i end end
    return theirs == nil or mine <= theirs
end

-- (live 12/14, a training dummy: the human Paladin with "Automate my character" OFF) the Samurai and the Thief held their weapon skills for minutes, "the
-- tank does not have a settled hold on the foe", while its hate went from mate to mate: nobody tanked for them. The melee weapon skill waits for the
-- tank's hold only while the party's tank is RUN: a mate (stock or Gambits) or the human with Automate ON (GOWN_PLAYER_<job> = 1). The human with
-- Automate OFF, or no tank at all (the human is only the designated holder): no wait. `!gown set <slot> hold tank_run 0` brings the old wait back.
function H.tankRun(mob)
    local tank = H.isTank(mob) and H.real(mob) or H.tankOf(mob)
    if tank == nil then return false end
    if not H.isPC(tank) then return true end
    local job = try(function() return tank:getMainJob() end)
    return job ~= nil and (try(function() return H.real(tank):getCharVar('GOWN_PLAYER_' .. job) end) or 0) == 1
end

function H.wsWaitsForTank(mob)
    local ok, v = pcall(cfg, mob, 'hold', 'tank_run', 1)
    if ok and type(v) == 'number' and v < 1 then return true end
    return H.tankRun(mob)
end

isFoeEntityLate = function(e) return H.isFoe(e) end
local function isFoeEntity(e)
    if e == nil then return false end
    local ok, v = pcall(function() return e:isMob() end)
    return ok and v == true
end
H.isFoe = isFoeEntity

-- one action per tick, and nothing while a cast is still going (GOWN_NEXT, as U1's wait row)
local function busy(mob)
    local t = now()
    if mob:getLocalVar('GOWN_NEXT') > t then return true, 'casting' end
    if mob:getLocalVar('GOWN_ACT') == t then return true, 'acted this tick' end
    return false
end
H.busy = busy

-- is a cast, a weapon skill, an ability or a ranged attack going out right now? The cast clock (GOWN_NEXT: the cast time
-- and 2 s, every cast and ability a row issues) or the engine's own action state (magic 30, item 28, ability 6, weapon skill 3, ranged 12). No walk of
-- any kind starts while this is true (walkTo and runMove refuse), so a mate never walks under her own cast.
local ACTING = { [30] = true, [28] = true, [6] = true, [3] = true, [12] = true }
function H.inFlight(mob)
    if mob == nil or H.isPC(mob) then return false end
    if mob:getLocalVar('GOWN_NEXT') > now() then return true, 'cast clock' end
    local okA, act = pcall(function() return mob:getCurrentAction() end)
    if okA and ACTING[act] then return true, 'action ' .. tostring(act) end
    return false
end

-- the move-then-act record of a mate: [mateId] = { row, state = idle | moving | in_position | acting | cooldown, t0, untilT, wsHeld, seen }
-- (gambits_own.lua runs it; cleared here by H.stopClear)
H.MA = keep('common.MA')

-- offense gate set by the shared rows for this tick (tank exempt): actions on a foe wait while it is on.
-- The `hold` action (gown_rows.lua) narrows or widens it by SCOPE (docs/GAMBIT_VOCABULARY_ADDITIONS.md): offense (every spell, ability and weapon
-- skill aimed at a foe: what ctx.noOffense always meant), heavy (weapon skills, spells and big hate abilities at a foe), casts (spells at a foe),
-- weapon_skill (weapon skills only), all (everything except heals and rescue). Melee swings and healing are never held. A scope can last
-- `seconds` past the row (GOWN_HOLDT / GOWN_HOLDS on the mate). kind: 'spell' | 'ability' | 'ws'.
H.HOLD_SCOPE = { offense = 1, heavy = 2, casts = 3, weapon_skill = 4, all = 5 }
local function scopeBlocks(scope, kind, name, target)
    if scope == 4 then return kind == 'ws' end
    if scope == 5 then return not (kind ~= 'ws' and H.TOWN_OK ~= nil and H.TOWN_OK[name]) end
    if not isFoeEntity(target) then return false end
    if scope == 3 then return kind == 'spell' end
    if scope == 2 then
        if kind == 'ws' or kind == 'spell' then return true end
        local okH, HT = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_hate')
        return okH and type(HT) == 'table' and HT.isHeavyAbility(name) or false
    end

    return true
end

local function offenseHeld(mob, target, kind, name)
    local st = H.current[mob:getID()]
    local ctx = st and st.ctx
    if ctx ~= nil and ctx.row ~= nil and ctx.row.ignoreHate then return false end
    if ctx ~= nil and ctx.noOffense and scopeBlocks(1, kind, name, target) then return true end
    if ctx ~= nil and ctx.holds ~= nil then
        for code = 2, 5 do
            if ctx.holds[code] and scopeBlocks(code, kind, name, target) then return true end
        end
    end

    -- (own movement) an owned mate's weapon skill waits until the tank has held the foe for OM.HOLD_SECS (the same window as the engine hold bit 2)
    if kind == 'ws' and H.OM ~= nil and H.OM.wsClosed(mob, (ctx ~= nil and ctx.foe) or target) then return true end
    local untilT = mob:getLocalVar('GOWN_HOLDT')
    if untilT ~= 0 and untilT > now() and scopeBlocks(mob:getLocalVar('GOWN_HOLDS'), kind, name, target) then return true end
    return false
end
H.offenseHeld = offenseHeld
-- a timed hold (the `hold` action's `seconds`) of a scope that also skips rows flagged offense (offense, heavy, all)
function H.holdTimed(mob)
    local untilT = mob:getLocalVar('GOWN_HOLDT')
    if untilT == 0 or untilT <= now() then return false end
    local sc = mob:getLocalVar('GOWN_HOLDS')
    return sc == 1 or sc == 2 or sc == 5
end

local function acted(mob, secs)
    local t = now()
    mob:setLocalVar('GOWN_ACT', t)
    if secs ~= nil and secs > 0 then mob:setLocalVar('GOWN_NEXT', t + secs) end
end

local okR_, R = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_recast')
if not okR_ or type(R) ~= 'table' then
    print('[gown] error: gown_recast did not load: ' .. tostring(R))
    R = { ready = function() return true end, left = function() return 0 end, start = function() end, clear = function() end,
          verify = function() end, list = function() return {} end, name = function(_, id) return tostring(id) end, DATA = { ability = {}, spell = {} } }
end
H.R = R
-- (QA 0.1.0) shared recast groups (abilities.recastId): the ledger reads them from this table, the G2 jobs' abilities included once merged in
if type(R.setAbilityTable) == 'function' then R.setAbilityTable(ABILITY) end

-- the row being run for this mate this tick (set by the core), for per-row settings inside the helpers
local function curRow(mob)
    local st = H.current and H.current[mob:getID()]
    return st and st.ctx and st.ctx.row or nil
end
local function rowOpt(mob, key, default)
    local row = curRow(mob)
    if row == nil then return default end
    return H.opt(mob, row, key, default)
end
local function rowRecast(mob)
    local v = rowOpt(mob, 'recast', nil)
    if v ~= nil and v > 0 then return v end
    return nil
end
-- which recast a row's last action started (for ready_in in [gown-row])
H.lastUse = keep('common.lastUse')
local function noteUse(mob, kind, id)
    local row = curRow(mob)
    if row == nil then return end
    H.lastUse[mob:getID()] = H.lastUse[mob:getID()] or {}
    H.lastUse[mob:getID()][row.id] = { kind = kind, id = id }
end

-- enmity action spacing: the time of a mate's last Flash or Provoke (the hate_gap_over condition in gown_rows.lua reads these)
local HATE_VAR = { FLASH = 'GOWN_FLASH_T', PROVOKE = 'GOWN_PROV_T' }
local function noteHate(mob, name)
    local v = HATE_VAR[name]
    if v == nil then return end
    local t = os.time()
    try(function() mob:setLocalVar(v, t) mob:setLocalVar('GOWN_HATE_T', t) end)
end
H.noteHate = noteHate

local townBlocked   -- set in the town section below
local function nameOf(e)
    local n = try(function() return e:getPacketName() end)
    if n == nil or n == '' then n = try(function() return e:getName() end) end      -- the player's packet name is empty (live 12/09: "casts HASTE on  ")
    return n or '?'
end

-----------------------------------
-- U2: the ONE guarded writer for shared mobMods (TRUST_DISTANCE): Squads and the trust controller own these during camp and pull.
--   * no NEW write while the mate is camped (SQUAD_CAMP ~= 0) or pulling (SQUAD_PULL_PHASE ~= 0), and never on a PC
--   * the value before Gambits' first write is snapshotted (GOWN_MS_<mod>_S/_V)
--   * compare-and-set: write only if the current value is the snapshot or the value Gambits wrote last (GOWN_MS_<mod>_L); a value
--     someone else set is left alone (logged once)
--   * an UNDO (undo = true) of Gambits' own write is allowed even while camped: it only removes Gambits' residue
--   * H.restoreMod puts the snapshot back (never a blind 0) if the current value is still Gambits'
-- Local vars are unsigned on the server: values are stored with an offset.
-----------------------------------
local MOD_OFF = 1000
local function modKeys(mod) local k = 'GOWN_MS_' .. tostring(mod) return k .. '_S', k .. '_V', k .. '_L' end

function H.modWritable(mob)
    local camp, pull = host.campState(mob)
    return camp == 0 and pull == 0
end

function H.setMod(mob, mod, value, undo)
    if mod == nil or value == nil or H.isPC(mob) then return false end
    if not undo and not H.modWritable(mob) then return false end
    local okC, cur = pcall(function() return mob:getMobMod(mod) end)
    if not okC then return false end
    local kS, kV, kL = modKeys(mod)
    if mob:getLocalVar(kS) == 0 then
        mob:setLocalVar(kS, 1)
        mob:setLocalVar(kV, cur + MOD_OFF)
    end

    local snap, last = mob:getLocalVar(kV) - MOD_OFF, mob:getLocalVar(kL)
    if cur ~= snap and not (last ~= 0 and cur == last - MOD_OFF) then
        once('modcas' .. mob:getID() .. tostring(mod), string.format('%s: mobMod %s is %s (set by Squads or the controller), Gambits leaves it', nameOf(mob), tostring(mod), tostring(cur)))
        return false
    end

    pcall(function() mob:setMobMod(mod, value) end)
    mob:setLocalVar(kL, value + MOD_OFF)
    return true
end

function H.restoreMod(mob, mod)
    if mod == nil then return false end
    local kS, kV, kL = modKeys(mod)
    if mob:getLocalVar(kS) == 0 then return false end
    local snap, last = mob:getLocalVar(kV) - MOD_OFF, mob:getLocalVar(kL)
    local okC, cur = pcall(function() return mob:getMobMod(mod) end)
    local done = false
    if okC and last ~= 0 and cur == last - MOD_OFF and cur ~= snap then
        pcall(function() mob:setMobMod(mod, snap) end)
        done = true
    end

    mob:setLocalVar(kS, 0) mob:setLocalVar(kV, 0) mob:setLocalVar(kL, 0)
    return done
end

function H.modSnapshot(mob, mod)
    local kS, kV = modKeys(mod)
    if mob:getLocalVar(kS) == 0 then return nil end
    return mob:getLocalVar(kV) - MOD_OFF
end

-- (B4,) THE OWNED MATE'S DEFAULT MOVEMENT. Movement lives in the gambit, by distance: an owned mate always has a follow
-- distance that Gambits wrote, never the stock one by accident. N per job is the Squads spacing (squad_space.lua SQUAD_SPACE: WHM and BLM 15,
-- RDM 9, RNG 12, SCH 14). The jobs without a spacing keep what Gambits already wrote for them: the casting range (MID_RANGE) for BRD, SMN and GEO
-- (applyRange), the melee approach (0, MELEE) for every melee job, so a fighter still closes on the foe. A walk that ends (a melee stance, a follow
-- line, a Stay) goes back to THIS value, not to the stock one; the stock distance is only given back when she is released to Squads
-- (H.restoreMod in undoOwned).
H.FOLLOW_N = { [3] = 15, [4] = 15, [5] = 9, [11] = 12, [20] = 14 }
H.FOLLOW_CASTERS = { [10] = true, [15] = true, [21] = true }
function H.followN(mob)
    local okJ, job = pcall(function() return mob:getMainJob() end)
    if okJ and H.FOLLOW_N[job] then return H.FOLLOW_N[job] end
    if okJ and H.FOLLOW_CASTERS[job] then
        local mt = xi ~= nil and xi.trust ~= nil and xi.trust.movementType or nil
        return (mt ~= nil and mt.MID_RANGE) or 0
    end

    return 0
end

-- write the default follow distance through the one guarded writer. Ending a walk undoes Gambits' own write, so it goes through with undo=true
-- (allowed while camped or pulling; the CAS guard still refuses if Squads or the controller changed the mod meanwhile)
function H.followDefault(mob)
    local td = xi ~= nil and xi.mobMod ~= nil and xi.mobMod.TRUST_DISTANCE or nil
    if td == nil or H.isPC(mob) then return false end
    return H.setMod(mob, td, H.followN(mob), true)
end

-----------------------------------
-- U2: Squads' STOCK state as the interface ("stock switches only"; no squad.lua patch beyond the one ownership hook, the thief
-- gate and the gear loader). See docs/squads/SEPARATION_OPTIONS.md. H.stockSet writes one of Squads' own mate local vars for an OWNED
-- mate, snapshotting the value first (GOWN_SS_<key>_S/_V); H.stockRestore puts every snapshot back on stop/hold.
-----------------------------------
local STOCK_KEYS, MEAL = {}, {}
for _, k in ipairs({ 'camp', 'meal_id', 'meal_fx', 'meal_until' }) do
    local name = type(host.STOCK) == 'table' and host.STOCK[k] or nil
    if name ~= nil then
        STOCK_KEYS[#STOCK_KEYS + 1] = name
        if k ~= 'camp' then MEAL[name] = true end
    end
end
-- The snapshot is refreshed whenever Squads changed the var since Gambits last wrote it (GOWN_SS_<key>_W = Gambits' last write): a camp
-- or meal Squads set while she was owned is what stop/hold must give back, not the value from the first snapshot.
-- the Squads camp spot seen when the camp snapshot was taken (GOWN_SS_<key>_SX/_SZ); stockRestore gives the camp back only while the same spot is there
function H.stockSpot(mob, key, s)
    if key ~= host.STOCK.camp then return end
    local sp = host.squadsCampSpotRaw(mob)
    mob:setLocalVar(s .. 'SX', sp and sp.x or 0)
    mob:setLocalVar(s .. 'SZ', sp and sp.z or 0)
end

function H.stockSet(mob, key, value)
    if H.isPC(mob) then return false end
    local s, v, w = 'GOWN_SS_' .. key .. '_S', 'GOWN_SS_' .. key .. '_V', 'GOWN_SS_' .. key .. '_W'
    local cur = try(function() return mob:getLocalVar(key) end) or 0
    if mob:getLocalVar(s) == 0 then
        mob:setLocalVar(s, 1)
        mob:setLocalVar(v, cur)
        mob:setLocalVar(s .. 'T', os.time())        -- stamp: this snapshot was taken (or refreshed) now, in this session
        H.stockSpot(mob, key, s)
    elseif mob:getLocalVar(w) == 1 and cur ~= mob:getLocalVar(w .. 'V') - 1 then
        mob:setLocalVar(v, cur)        -- Squads wrote it since: that is the value to hand back
        mob:setLocalVar(s .. 'T', os.time())
        H.stockSpot(mob, key, s)
    end

    if cur ~= value then mob:setLocalVar(key, value) end
    mob:setLocalVar(w, 1)
    mob:setLocalVar(w .. 'V', value + 1)
    return true
end

-- give one stock var its snapshot value back for a while (the snapshot stays, so H.stockSet can clear it again later)
function H.stockGive(mob, key)
    if mob:getLocalVar('GOWN_SS_' .. key .. '_S') ~= 1 then return false end
    local v = mob:getLocalVar('GOWN_SS_' .. key .. '_V')
    if (try(function() return mob:getLocalVar(key) end) or 0) ~= v then mob:setLocalVar(key, v) end
    return true
end

-- give Squads' camp back after a relative row held her out of it: only while the camp is still the one that was snapshotted (Squads has not
-- cleared, replaced or moved it since: its camp spot is on her unchanged) and Squads has not written the var itself; else it stays cleared
function H.campGiveBack(mob)
    local key = host.STOCK.camp
    local s = 'GOWN_SS_' .. key .. '_S'
    if key == nil or mob:getLocalVar(s) ~= 1 then return false end
    local v = mob:getLocalVar('GOWN_SS_' .. key .. '_V')
    if v == 0 or (try(function() return mob:getLocalVar(key) end) or 0) ~= 0 then return false end
    local spot = host.squadsCampSpotRaw(mob)
    local sx, sz = mob:getLocalVar(s .. 'SX'), mob:getLocalVar(s .. 'SZ')
    if mob:getLocalVar(s .. 'T') == 0 or (sx ~= 0 and (spot == nil or spot.x ~= sx or spot.z ~= sz)) then return false end
    mob:setLocalVar(key, v)
    return true
end

function H.stockRestore(mob, keepFood)
    for _, key in ipairs(STOCK_KEYS) do
        local s, v, w = 'GOWN_SS_' .. key .. '_S', 'GOWN_SS_' .. key .. '_V', 'GOWN_SS_' .. key .. '_W'
        if mob:getLocalVar(s) == 1 then
            local food = MEAL[key] == true
            -- only a value Gambits wrote is put back: when Squads changed the var since, its value stands
            local mine = mob:getLocalVar(w) ~= 1 or (try(function() return mob:getLocalVar(key) end) or 0) == mob:getLocalVar(w .. 'V') - 1
            -- the camp: Squads clearing its own camp writes the value Gambits already wrote (0), which cannot be told from Gambits' own
            -- write, so the snapshot (SQUAD_CAMP = 1) would bring a cleared camp back. It is given back only when the snapshot carries its
            -- stamp (taken or refreshed in this session) AND the Squads camp spot seen at the snapshot (a real camp always has one) is still on
            -- the mate unchanged.
            if mine and key == host.STOCK.camp and mob:getLocalVar(v) ~= 0 then
                local spot = host.squadsCampSpotRaw(mob)
                local sx, sz = mob:getLocalVar(s .. 'SX'), mob:getLocalVar(s .. 'SZ')
                if mob:getLocalVar(s .. 'T') == 0 or (sx ~= 0 and (spot == nil or spot.x ~= sx or spot.z ~= sz)) then
                    mine = false
                    once('campstale' .. mob:getID(), string.format('%s: the Squads camp was cleared while Gambits owned her; it is not brought back', nameOf(mob)))
                end
            end
            -- a Gambits meal still active stays booked under Squads' meal vars, so Squads does not stack a second food on it
            if mine and not (food and keepFood) then mob:setLocalVar(key, mob:getLocalVar(v)) end
            mob:setLocalVar(s, 0) mob:setLocalVar(v, 0) mob:setLocalVar(w, 0) mob:setLocalVar(w .. 'V', 0) mob:setLocalVar(s .. 'T', 0) mob:setLocalVar(s .. 'SX', 0) mob:setLocalVar(s .. 'SZ', 0)
        end
    end
end

-- Squads' meal bookkeeping (squad.lua eatIfNeeded 473-531): with SQUAD_FOOD_ID ~= 0 and SQUAD_FOOD_FX = 1 it neither eats nor adds
-- food stats directly while the FOOD effect is on; once the effect is gone it books the meal off and may eat again.
function H.bookMeal(mob, f)
    local now_ = (rawget(_G, 'GetSystemTime') and GetSystemTime()) or os.time()
    H.stockSet(mob, host.STOCK.meal_id, f[1])
    H.stockSet(mob, host.STOCK.meal_fx, 1)
    H.stockSet(mob, host.STOCK.meal_until, now_ + f[3])
    mob:setLocalVar('GOWN_FOOD_SU', now_ + f[3])     -- the stock value we wrote: foodTimerLeft knows this booking is ours
end

-- paths: only a path Gambits issued is ever cleared, and never while camped or pulling
function H.clearOwnPath(mob)
    if mob:getLocalVar('GOWN_PATHING') ~= 1 then return false end
    mob:setLocalVar('GOWN_PATHING', 0)
    if not H.modWritable(mob) then return false end
    pcall(function() mob:clearPath() end)
    return true
end
H.nameOf = nameOf

-----------------------------------
-- Crash guards (round 8). A native access violation cannot be caught by pcall, so every call that reaches the server's
-- CLuaBaseEntity::castSpell / useJobAbility / useMobAbility is vetted HERE first, and these three functions are the only place in the
-- engine that makes those calls (tests/engine/test_crash_guards.py greps for it). Vetted: the actor and the target must be real,
-- live, same-zone battle entities (never nil, a proxy table, an NPC or a stale number); the spell or ability must be in the generated
-- tables, with the id the server uses, and learned at the mate's real main or sub level (H.unlocked); a Raise needs a dead PC without a
-- Raise menu open, anything else a living target. A block logs one debug line (with the row id, once per 20 s per cause) and returns
-- false: no native code runs. See docs/verification/crash-notes.md for the two Round 8 crashes this answers.
-----------------------------------
H.GUARD = { blocked = 0, why = {}, last = nil, seenAt = {} }
local ACTOR_KINDS = { trust = true, mob = true, pet = true }
local TARGET_KINDS = { pc = true, trust = true, mob = true, pet = true }

-- 'nil' | 'invalid' (not an entity, or unreadable) | 'pc' | 'mob' | 'trust' | 'pet' | 'fellow' | 'npc' | 'other' (no xi.objType: mocks)
local function kindOf(e)
    if e == nil then return 'nil' end
    if type(e) == 'table' and rawget(e, '__gownPC') then
        e = rawget(e, '__real')
        if e == nil then return 'invalid' end
    end

    if type(e) ~= 'userdata' and type(e) ~= 'table' then return 'invalid' end
    local ok, t = pcall(function() return e:getObjType() end)
    if not ok or type(t) ~= 'number' then return 'invalid' end
    local T = xi ~= nil and xi.objType or nil
    if type(T) ~= 'table' then return 'other' end
    if t == T.PC then return 'pc' end
    if T.MOB ~= nil and t == T.MOB then return 'mob' end
    if T.TRUST ~= nil and t == T.TRUST then return 'trust' end
    if T.PET ~= nil and t == T.PET then return 'pet' end
    if T.FELLOW ~= nil and t == T.FELLOW then return 'fellow' end
    if T.NPC ~= nil and t == T.NPC then return 'npc' end
    return 'other'
end
H.entityKind = kindOf

local function sameEntity(a, b)
    a, b = H.real(a), H.real(b)
    if a == b then return true end
    local ia, ib = try(function() return a:getID() end), try(function() return b:getID() end)
    return ia ~= nil and ia == ib
end

local function guardBlock(mob, verb, name, target, why)
    local G = H.GUARD
    G.blocked = G.blocked + 1
    G.why[why] = (G.why[why] or 0) + 1
    local who = mob ~= nil and try(function() return mob:getID() end) or 0
    local tag = mob ~= nil and rowTag(mob) or ''
    G.last = { mate = who, verb = verb, name = tostring(name), why = why, row = tag }
    -- a ladder tries the strongest tier first (Cure IV at Lv51): a spell or ability she has not learned is skipped silently, counted but never logged
    if why == 'not_learned' then return end
    local key = tostring(who) .. '|' .. verb .. '|' .. tostring(name) .. '|' .. why
    local t = now()
    if G.seenAt[key] ~= nil and t - G.seenAt[key] < 20 then return end
    G.seenAt[key] = t
    local on = ''
    if target ~= nil and (mob == nil or not sameEntity(target, mob)) then on = ' on ' .. tostring(nameOf(target)) end
    dbg(string.format('%s: guard blocked %s %s%s: %s%s', mob ~= nil and nameOf(mob) or '?', verb, tostring(name), on, why, tag))
end
H.guardBlock = guardBlock

local RAISE = { RAISE = true, RAISE_II = true, RAISE_III = true }
local function targetState(mob, target, allowDead)
    local tk = kindOf(target)
    if not TARGET_KINDS[tk] then return false, 'target_' .. tk end
    if not sameEntity(target, mob) then
        local zm, zt = try(function() return mob:getZoneID() end), try(function() return target:getZoneID() end)
        if type(zm) ~= 'number' or zm ~= zt then return false, 'target_other_zone' end
    end

    local dead = try(function() return target:isDead() end)
    if dead == nil then dead = try(function() return target:isAlive() end) == false end
    if allowDead then
        -- a KO'd squad mate stays as a body (the squad mate engine patch): she is a Raise target like a player or a bot
        local mate = tk == 'trust' and H.host.isMate(target) == true
        if tk ~= 'pc' and not mate then return false, 'raise_target_not_pc' end
        if dead ~= true then return false, 'raise_target_alive' end
        if tk == 'pc' and try(function() return target:hasRaiseTractorMenu() end) == true then return false, 'raise_menu_open' end
    elseif dead == true then
        return false, 'target_dead'
    end

    return true
end

-- a mate that was stopped (GOWN_IDLE_<id> on her master) runs no row and casts nothing: whatever path still holds a cast for her (a queued song, a timer,
-- a request) meets this one place every native call goes through
function H.stopped(mob)
    local id = try(function() return mob:getLocalVar('SQUAD_ID') end)
    if type(id) ~= 'number' or id <= 0 then return false end
    local m = try(function() return mob:getMaster() end)
    if m == nil then return false end
    local v = try(function() return m:getCharVar('GOWN_IDLE_' .. tostring(id)) end)
    return type(v) == 'number' and v ~= 0
end

-- the owner-neutral hook Squads code asks "does the advanced owner still run this mate?" through (gown_mateowner.advanced_running): the shared Squads files never name this module
do
    local okO, Own = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_mateowner')
    if not (okO and type(Own) == 'table') then okO, Own = pcall(require, 'gown_mateowner') end
    if okO and type(Own) == 'table' then
        Own.advanced_running = function(mob) return not H.stopped(mob) end
    end
end

local function actorState(mob)
    local ak = kindOf(mob)
    if not ACTOR_KINDS[ak] then return false, 'actor_' .. ak end
    if try(function() return mob:isAlive() end) ~= true then return false, 'actor_dead' end
    if H.stopped(mob) then return false, 'actor_stopped' end
    return true
end

-- (Raptor Mazurka) a spell some zones do not allow: the spell table's zonemisc bit (RAPTOR/CHOCOBO_MAZURKA 8 = xi.zoneMisc.MAZURKA, ESCAPE 1) against the zone's `misc` list
-- (server/data/zones/<zone>/zone.yaml). Asked of the entity (canUseMisc); an engine without it, or an answer that is not false, means allowed.
H.ZONE_SPELLS = { RAPTOR_MAZURKA = 'MAZURKA', CHOCOBO_MAZURKA = 'MAZURKA', ESCAPE = 'ESCAPE' }
function H.zoneAllows(mob, name)
    local flag = H.ZONE_SPELLS[name]
    if flag == nil or type(xi) ~= 'table' or type(xi.zoneMisc) ~= 'table' or xi.zoneMisc[flag] == nil then return true end
    local ok, v = pcall(function() return mob:canUseMisc(xi.zoneMisc[flag]) end)
    return not (ok and v == false)
end

local function vetCast(mob, name, id, target)
    local ok, why = actorState(mob)
    if not ok then return false, why end
    if not H.zoneAllows(mob, name) then
        -- said once per mate, spell and zone at the default level: she did not cast, so nothing is logged as a cast and no recast is booked
        once('zone' .. tostring(try(function() return mob:getID() end)) .. name .. tostring(try(function() return mob:getZoneID() end)),
            string.format('%s: %s refused: this zone does not allow it', tostring(try(function() return mob:getPacketName() end)), name))
        return false, 'zone'
    end
    local data = SPELL[name]
    if data == nil or id == nil or id ~= data[1] then return false, 'spell_table_mismatch' end
    if not H.unlocked(mob, 'spell', name) then return false, 'not_learned' end
    return targetState(mob, target, RAISE[name] == true)
end

local function vetAbility(mob, name, id, target)
    local ok, why = actorState(mob)
    if not ok then return false, why end
    local data = ABILITY[name]
    if data == nil or id == nil or id ~= data[1] then return false, 'ability_table_mismatch' end
    if not H.unlocked(mob, 'ability', name) then return false, 'not_learned' end
    return targetState(mob, target, false)
end

local function vetMobSkill(mob, id, target)
    local ok, why = actorState(mob)
    if not ok then return false, why end
    if type(id) ~= 'number' or id < 1 or id > 65535 or id ~= math.floor(id) then return false, 'skill_id' end
    if type(xi) == 'table' and type(xi.mobSkill) == 'table' then
        local known = false
        for _, v in pairs(xi.mobSkill) do if v == id then known = true break end end
        if not known then return false, 'skill_unknown' end
    end

    return targetState(mob, target, false)
end

-- GUARDED NATIVE CALLS begin (the only direct mob:castSpell / mob:useJobAbility / mob:useMobAbility calls in the engine)
-- each returns true when the native call was issued, else false, <reason> [, <lua error text>]
function H.nativeCast(mob, name, id, target)
    name = norm(name)
    target = H.real(target)
    if target == nil then target = mob end
    local ok, why = vetCast(mob, name, id, target)
    if not ok then guardBlock(mob, 'cast', name, target, why) return false, why end
    local okc, err = pcall(function() mob:castSpell(id, target) end)
    if not okc then return false, 'error', err end
    return true
end

function H.nativeAbility(mob, name, id, target)
    name = norm(name)
    target = H.real(target)
    if target == nil then target = mob end
    local ok, why = vetAbility(mob, name, id, target)
    if not ok then guardBlock(mob, 'ability', name, target, why) return false, why end
    local okc, err = pcall(function() mob:useJobAbility(id, target) end)
    if not okc then return false, 'error', err end
    return true
end

function H.nativeMobSkill(mob, id, target)
    target = H.real(target)
    if target == nil then target = mob end
    local ok, why = vetMobSkill(mob, id, target)
    if not ok then guardBlock(mob, 'mob skill', id, target, why) return false, why end
    local okc, err = pcall(function() mob:useMobAbility(id, target) end)
    if not okc then return false, 'error', err end
    return true
end
-- GUARDED NATIVE CALLS end

-- castSpell(mob, 'CURE_II', target) -> bool. Level from the SQL table (main or unlocked sub), MP, range, one action. Recast: the ledger
-- (gown_recast) only, never the engine's recast container. The native call itself is mob:castSpell(id, target), vetted by H.nativeCast.
-- true when the foe's max or current MP can be read and is 0 (nothing for Aspir or an MP drain to take). Unreadable = false.
function H.foeWithoutMp(foe)
    local mx = try(function() return foe:getMaxMP() end)
    if type(mx) == 'number' and mx <= 0 then return true end
    local mp = try(function() return foe:getMP() end)
    return type(mp) == 'number' and mp <= 0
end

-----------------------------------
-- LINE OF SIGHT (tunnels: a mate cast at somebody behind a wall). entity:canSee is the server's own test between two entities; only a clear `false` holds a
-- cast, so a missing or failing call never does. A blocked mate walks to a spot that sees the target; H.LOS.WAIT seconds after the first refusal she casts anyway.
-----------------------------------
H.LOS = { WAIT = 4, FORGET = 20, RINGS = { 2, 4, 7, 10, 14 }, state = keep('common.LOS') }

function H.sees(mob, target)
    return try(function() return mob:canSee(target) end) ~= false
end

-- a point to stand on that sees `target`: tried nearest to her first. The point test is zone:lineOfSight (the navguard engine patch) or the straight line on the
-- walking map (xi.navguard.segClear); with neither she walks toward the target. nil = no such point.
function H.losSpot(mob, target)
    local me, tp = try(function() return mob:getPos() end), try(function() return target:getPos() end)
    if me == nil or tp == nil then return nil end
    local nav = xi ~= nil and xi.navguard or nil
    local zone = try(function() return mob:getZone() end)
    local ray = zone ~= nil and try(function() return zone.lineOfSight end) or nil
    local function seesFrom(p)
        if nav ~= nil and nav.valid ~= nil and try(function() return nav.valid(mob, p.x, p.y, p.z) end) == false then return false end
        if ray ~= nil then
            local v = try(function() return zone:lineOfSight(p, tp) end)
            if v ~= nil then return v ~= false end
        end
        if nav ~= nil and nav.segClear ~= nil then return try(function() return nav.segClear(mob, tp, p) end) ~= false end
        return true
    end
    if ray == nil and (nav == nil or nav.segClear == nil) then
        local d = H.flat(me, tp)
        if d <= 2 then return nil end
        return { x = tp.x + (me.x - tp.x) / d * 2, y = tp.y, z = tp.z + (me.z - tp.z) / d * 2 }
    end
    local list = {}
    for _, r in ipairs(H.LOS.RINGS) do
        for k = 0, 11 do
            local p = { x = tp.x + r * math.cos(k * math.pi / 6), y = tp.y, z = tp.z + r * math.sin(k * math.pi / 6) }
            list[#list + 1] = { p = p, d = H.flat(me, p) }
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    for _, c in ipairs(list) do
        if seesFrom(c.p) then return c.p end
    end
    return nil
end

local function losStop(mob, S)
    if S.walk == nil then return end
    S.walk = nil
    pcall(function() mob:clearPath() end)
    mob:setLocalVar('GOWN_PATHING', 0)
end

-- true while the cast at `target` waits: she is walking to see it
function H.losHold(mob, target)
    if target == nil or H.isPC(mob) or not H.OM.owned(mob) then return false end      -- a mate Squads runs is left as it is
    local id, tid = mob:getID(), try(function() return target:getID() end) or 0
    local S = H.LOS.state[id]
    if S == nil then
        if H.sees(mob, target) then return false end
        S = { first = {} }
        H.LOS.state[id] = S
    end
    local t = os.time()
    local f = S.first[tid]
    if H.sees(mob, target) then
        if S.walk ~= nil and S.walk.tid == tid then losStop(mob, S) end
        S.first[tid] = nil
        return false
    end
    if f == nil or t - f.last > H.LOS.FORGET then f = { since = t } S.first[tid] = f end
    f.last = t
    if t - f.since >= H.LOS.WAIT then      -- waited long enough: the cast goes
        losStop(mob, S)
        return false
    end
    if S.walk ~= nil and t < S.walk.till then return true end      -- one walk at a time
    local okC, camp = pcall(function() return (host.campState(mob)) end)
    if okC and camp ~= nil and camp ~= 0 then return false end      -- told to hold a spot: no walk
    local p = H.losSpot(mob, target)
    if p == nil then return false end
    S.walk = { tid = tid, target = target, p = p, till = f.since + H.LOS.WAIT }
    H.walkTo(mob, p.x, p.y, p.z)
    mob:setLocalVar('GOWN_PATHING', 1)
    say(string.format('%s walks to see %s (a wall is between them)', nameOf(mob), nameOf(target)))
    return true
end

-- is the walk above still going? It ends when she sees the target or the wait is over (asked by the walker and at the top of her tick)
function H.losWalking(mob)
    local S = H.LOS.state[try(function() return mob:getID() end) or 0]
    if S == nil or S.walk == nil then return false end
    if os.time() >= S.walk.till or H.sees(mob, S.walk.target) then
        losStop(mob, S)
        return false
    end
    H.walkTo(mob, S.walk.p.x, S.walk.p.y, S.walk.p.z)
    return true
end

function H.castSpell(mob, name, target, opts)
    opts = opts or {}
    name = norm(name)
    -- a KO'd player reads isAlive == false on the real server: Raise is the one spell whose target is dead on purpose, and only Raise
    -- (opts.dead from a caller means nothing for any other spell: the guard decides from the spell and the real target state)
    target = target or mob
    if mob:getMainJob() == H.WHM and H.isDia(name) then
        once('dia' .. mob:getID(), string.format('%s: %s refused (WHM never casts Dia/Bio automatically)', nameOf(mob), tostring(name)))
        return false, 'refused_dia'
    end

    -- (Gambit list quality, 2026-11-23) Aspir drains MP: on a foe that has none (a Dummy, a beast) it does nothing, and costs the cast, the MP and
    -- the recast. A foe whose MP cannot be read is treated as one that has MP (the cast goes).
    if tostring(name):find('^ASPIR') and target ~= nil and target ~= mob and H.foeWithoutMp(target) then
        once('aspirnomp' .. mob:getID(), string.format('%s: %s refused (the foe has no MP to drain)', nameOf(mob), tostring(name)))
        return false, 'no_mp_to_drain'
    end

    local id = xi.magic and xi.magic.spell and xi.magic.spell[name]
    local data = SPELL[name]
    if id == nil or data == nil then
        once('nospell' .. tostring(name), 'unknown spell ' .. tostring(name) .. ' (not in xi.magic.spell or the level table)')
        return false, 'unknown_spell'
    end

    if busy(mob) then return false, 'busy' end
    if not H.unlocked(mob, 'spell', name) then guardBlock(mob, 'cast', name, nil, 'not_learned') return false, 'not_learned' end
    -- an EXPLICIT order of the owner (an Ask the Squad request: warp, teleport, escape, sneak, haste, mazurka ...) is never held back by the automatic quiet rules: the town quiet
    -- rule and the offense hold are for rows. opts.explicit comes from party_requests; the log line says 'ordered'.
    if not opts.explicit then
        if offenseHeld(mob, target, 'spell', name) then dbg(nameOf(mob) .. ': ' .. name .. ' waits (hate not safe)') return false, 'held' end
        if townBlocked(mob, name) then return false, 'town' end
    end
    local mp = try(function() return mob:getMP() end)
    if mp ~= nil and mp < data[2] then return false, 'mp' end
    if not R.ready(mob:getID(), 'spell', id) then return false, 'recast' end
    if not H.isPC(mob) then
        -- (guard) a bad actor or target never reaches a native call, and never a distance read on it either
        local okV, whyV = vetCast(mob, name, id, H.real(target))
        if not okV then guardBlock(mob, 'cast', name, target, whyV) return false, whyV end
    elseif target ~= mob and not (try(function() return target:isAlive() end) or RAISE[name]) then
        return false, 'target_state'
    end

    if target ~= mob then
        local range = (opts.range or data[4] / 10)
        if range <= 0 then return false, 'selfonly' end   -- self-only spell
        local d = try(function() return mob:checkDistance(target) end)
        if d == nil or d > range then return false, 'range' end
        -- an ally behind a wall: walk to see him first (an order of the owner and Raise, which has its own walk, are not held)
        if not opts.explicit and not RAISE[name] and try(function() return target:isMob() end) ~= true and H.losHold(mob, H.real(target)) then return false, 'los' end
    end

    if H.isPC(mob) then return pcSuggest(mob, 'cast', name, target) end
    if H.stand then H.stand(mob) end      -- a resting mate stands up before she acts
    local ok, why, err = H.nativeCast(mob, name, id, target)
    if not ok then
        if why == 'error' then say('error: ' .. tostring(err)) end
        return false, why
    end
    R.start(mob:getID(), 'spell', id, rowRecast(mob), { mp = mp })
    noteUse(mob, 'spell', id)
    if H.graceOffense ~= nil then pcall(H.graceOffense, mob, H.real(target)) end      -- (Raise grace) a cast at a foe ends the grace of the caster
    noteHate(mob, name)
    acted(mob, math.ceil(data[3] / 1000) + 2)
    say(string.format('%s casts %s%s%s', nameOf(mob), name, target ~= mob and (' on ' .. nameOf(target)) or '', opts.explicit and ' (ordered)' or rowTag(mob)))
    return true
end

-- Job abilities: plain engine call mob:useJobAbility(id, target); readiness is the recast LEDGER (gown_recast) only, no engine recast
-- query. A not-ready ledger answers false with no engine call. Returns true only when the call was issued and the ledger recorded it.
-- Per-ability backoff (row setting `backoff`, default 2 s) after a refused call (error / out of reach).
local INCAP = { 'SLEEP_I', 'SLEEP_II', 'LULLABY', 'STUN', 'TERROR', 'PETRIFICATION', 'AMNESIA' }
local function incapacitated(mob)
    for _, n in ipairs(INCAP) do
        if try(function() return hasEffect(mob, n) end) then return true end
    end

    return false
end
H.incapacitated = incapacitated
-- A job ability is fire-and-forget, so the use is checked one second later: a mate that is asleep, stunned, terrorized, petrified or
-- amnesiac refused it, and the ledger then keeps it unavailable for R.FAIL_HOLD seconds, not the whole recast.
local JA_PENDING = keep('common.JA_PENDING')
-- Any other refusal (out of reach, no target, wrong state) is read from the engine's own ability recast key: after a use that took, the
-- mate's recast container holds the ability id (hasRecast(xi.recast.ABILITY, id)). The key is trusted only once the engine has shown it
-- for some ability of this build (JA_KEY_SEEN), and not for an ability whose key stayed absent three uses running (JA_KEY_BAD: a
-- recast id that is not the ability id). Unreadable or untrusted = the full ledger recast stays, as before.
local JA_KEY_SEEN, JA_KEY_MISS, JA_KEY_BAD = false, {}, {}
local function abilityRecastKey(mob, id)
    if xi == nil or xi.recast == nil or xi.recast.ABILITY == nil then return nil end
    local ok, v = pcall(function() return mob:hasRecast(xi.recast.ABILITY, id) end)
    if not ok or type(v) ~= 'boolean' then return nil end
    return v
end

function H.verifyAbility(mob)
    local p = JA_PENDING[mob:getID()]
    if p == nil or os.time() <= p.at then return end
    JA_PENDING[mob:getID()] = nil
    local L = R.ledger[mob:getID()]
    local held = L ~= nil and L.ability ~= nil and L.ability[p.id] ~= nil
    if incapacitated(mob) then
        if held then L.ability[p.id] = os.time() + R.FAIL_HOLD end
        if R.unshare then R.unshare(mob:getID(), p.id) end
        dbg(string.format('%s: %s left no effect (incapacitated); retry in %d s', nameOf(mob), p.name, R.FAIL_HOLD))
    elseif held and R.base('ability', p.id) > 0 and not JA_KEY_BAD[p.id] then
        local key = abilityRecastKey(mob, p.id)
        if key == true then
            JA_KEY_SEEN, JA_KEY_MISS[p.id] = true, 0
        elseif key == false and JA_KEY_SEEN then
            JA_KEY_MISS[p.id] = (JA_KEY_MISS[p.id] or 0) + 1
            if JA_KEY_MISS[p.id] >= 3 then
                JA_KEY_BAD[p.id] = true
                once('jakeybad' .. p.id, string.format('%s: the engine shows no ability recast key for %s after 3 uses; the ledger alone decides for it', nameOf(mob), p.name))
            end

            L.ability[p.id] = os.time() + R.FAIL_HOLD
            if R.unshare then R.unshare(mob:getID(), p.id) end
            dbg(string.format('%s: %s did not go on recast (refused); retry in %d s', nameOf(mob), p.name, R.FAIL_HOLD))
        end
    end
end

local BACKOFF = keep('common.BACKOFF')
local function backoff(mob, name, secs)
    BACKOFF[mob:getID()] = BACKOFF[mob:getID()] or {}
    BACKOFF[mob:getID()][name] = now() + (secs or 2)
end

local function backedOff(mob, name)
    local b = BACKOFF[mob:getID()]
    return b ~= nil and b[name] ~= nil and b[name] > now()
end

function H.clearBackoff(mob) BACKOFF[mob:getID()] = nil end

-- abilityReady(mob, ctx, 'SNEAK_ATTACK') -> not on recast in the ledger and not backing off (the readiness authority)
function H.abilityReady(mob, ctx, name)
    name = norm(name)
    if not H.isPC(mob) then
        H.verifyAbility(mob)
        if incapacitated(mob) then return false end
    end

    local id = (xi.jobAbility and xi.jobAbility[name]) or (ABILITY[name] and ABILITY[name][1])
    if id == nil then return false end
    return R.ready(mob:getID(), 'ability', id) and not backedOff(mob, name)
end

function H.useAbility(mob, name, target, opts)
    opts = opts or {}
    name = norm(name)
    target = target or mob
    local id = xi.jobAbility and xi.jobAbility[name]
    local data = ABILITY[name]
    if id == nil or data == nil then
        once('noja' .. tostring(name), 'unknown ability ' .. tostring(name) .. ' (not in xi.jobAbility or the level table)')
        return false, 'unknown'
    end

    -- an ability on herself (range 0 in the table) from a "Foe:" line is still used on herself
    if data[5] == 0 and target ~= mob and try(function() return target:isMob() end) == true then target = mob end
    if not H.isPC(mob) then H.verifyAbility(mob) end
    if busy(mob) then return false, 'busy' end
    if not H.unlocked(mob, 'ability', name) then guardBlock(mob, 'ability', name, nil, 'not_learned') return false, 'locked' end
    if offenseHeld(mob, target, 'ability', name) then dbg(nameOf(mob) .. ': ' .. name .. ' waits (hate not safe)') return false, 'hate' end
    if townBlocked(mob, name) then return false, 'town' end
    if backedOff(mob, name) then return false, 'notready' end
    if H.isPC(mob) then
        if not R.ready(mob:getID(), 'ability', id) then return false, 'notready' end
        return pcSuggest(mob, 'use', name, target), 'suggest'     -- advisory only: the engine never acts for the player
    end

    if not R.ready(mob:getID(), 'ability', id) then return false, 'notready' end
    if incapacitated(mob) then return false, 'incapacitated' end
    -- her weapon skill is held for the 3 s no chain can form: an auto attack in that time would spend Sneak Attack
    if name == 'SNEAK_ATTACK' and H.chainDead ~= nil and H.chainDead(mob) then return false, 'notready' end
    -- the weapon skill selected for her cannot carry Sneak Attack (Tachi: Jinpu): keep it for one that can
    if name == 'SNEAK_ATTACK' and H.saWasted ~= nil and H.saWasted(mob) then return false, 'notready' end
    do     -- (guard) a bad actor or target never reaches a native call, and never a distance read on it either
        local okV, whyV = vetAbility(mob, name, id, H.real(target))
        if not okV then guardBlock(mob, 'ability', name, target, whyV) return false, 'guard' end
    end

    if target ~= mob then
        local range = opts.range or data[5]
        if range ~= nil and range > 0 then
            local d = try(function() return mob:checkDistance(target) end)
            if d == nil or d > range then return false, 'notarget' end
        end
    end

    if H.stand then H.stand(mob) end
    local ok, why, err = H.nativeAbility(mob, name, id, target)
    if not ok then
        if why == 'error' then
            once('ja_err' .. name .. mob:getID(), string.format('%s: %s failed: %s', nameOf(mob), name, tostring(err)))
            backoff(mob, name, rowOpt(mob, 'backoff', 2))
            return false, 'error'
        end

        return false, 'guard'
    end

    R.start(mob:getID(), 'ability', id, rowRecast(mob))
    JA_PENDING[mob:getID()] = { id = id, name = name, at = os.time() }
    noteUse(mob, 'ability', id)
    if H.graceOffense ~= nil then pcall(H.graceOffense, mob, H.real(target)) end
    noteHate(mob, name)
    acted(mob, 2)
    if (name == 'SNEAK_ATTACK' or name == 'TRICK_ATTACK') and H.wsNow ~= nil then H.wsNow(mob, name) end
    say(string.format('%s uses %s%s%s', nameOf(mob), name, target ~= mob and (' on ' .. nameOf(target)) or '', rowTag(mob)))
    return true, 'cast'
end
-- weapon skills: the chain record per foe ([foeId] = { t, by }) and the rule: the tank does not open, a damage dealer opens
local CHAIN = keep('common.CHAIN')
H.CHAIN_WINDOW = 8
function H.lastWs(foe)
    if foe == nil then return nil end
    return CHAIN[foe:getID()]
end

function H.wsAllowed(mob, foe)
    local c = H.lastWs(foe)
    local fresh = c ~= nil and now() - c.t <= H.CHAIN_WINDOW
    -- CHAIN is written only in the native mob skill branch of H.weaponSkill. The real engine takes the host branch (the trust AI fires the
    -- narrowed weapon skill), so CHAIN stayed empty and a tank could never narrow one, not even to close a chain. The server's own SKILLCHAIN effect on the foe
    -- says a chain is on it (whoever opened it): the tank may close it. No effect (nobody opened one) and nothing in CHAIN: the tank still does not open.
    if not fresh and foe ~= nil and H.isTank(mob) then
        local okS, SCm = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
        local okR, st = false, nil
        if okS and type(SCm) == 'table' and SCm.read ~= nil then okR, st = pcall(SCm.read, foe) end
        fresh = okR and st ~= nil and st.present == true
    end

    if H.isTank(mob) and not fresh then return false, 'the tank does not open' end
    return true
end

-- weaponSkill(mob, 'RAGING_AXE', target) -> bool. No native Lua route exists for a squad mate's (player-style) weapon skill: the bindings
-- have no weapon skill call and useMobAbility needs a mob_skills id. EXCEPTION (see DEPENDENCIES.md): with the Squad C++ pair the name is looked up in GetSquadWeaponSkillIds(mate) and
-- SquadApplyWeaponSkills(mate, wsId) narrows the mate's weapon skills to it: the TRUST AI fires it when its TP is ready (timing is the
-- trust AI's, not ours). Acted = the narrowing changed this tick. Restored to all (0) on stop/hold.
-- Without the primitives (tests, mocks): TP >= 1000, in reach, chain rule, mob:useMobAbility(id, target) with a mob skill id.
local WSNARROW, WSDECIDED, NOAOET = {}, {}, {}
H.WSNARROW = WSNARROW
function H.wsIdOf(mob, ws)
    local list = host.wsList(mob)
    if list == nil then return nil end
    local function key(x) return (tostring(x):upper():gsub('[^%w]', '')) end
    local want = key(ws)
    for _, e in pairs(list) do
        local id, name = try(function() return e.id end), try(function() return e.name end)
        if tonumber(ws) ~= nil and tonumber(id) == tonumber(ws) then return id, name end
        if name ~= nil and key(name) == want then return id, name end
    end

    return nil
end

-- ("Sneak Attack > Tachi: Enpi ... it only works with specific weapon skills") the weapon skills that take Sneak / Trick Attack: the list on
-- FFXIclopedia's Sneak Attack page, which owner gave. Narrower than this server's own code, which gives it to every physical weapon skill.
H.SATA = { yes = {}, weak = { shadowstitch = true, tachihobaku = true, energysteal = true, energydrain = true } }     -- weak: utility, never the automatic pick
for w in ([[
combo shoulder_tackle one_inch_punch raging_fists spinning_attack howling_fist dragon_kick asuran_fists
wasp_sting shadowstitch viper_bite dancing_edge shark_bite evisceration mercy_stroke mandalic_stab
fast_blade flat_blade circle_blade vorpal_blade swift_blade savage_blade death_blossom
hard_slash power_slash shockwave crescent_moon sickle_moon spinning_slash ground_strike
brainshaker skullbreaker true_strike judgment hexa_strike black_halo mystic_boon
heavy_swing shell_crusher full_swing spirit_taker retribution
raging_axe smash_axe gale_axe avalanche_axe spinning_axe rampage calamity mistral_axe decimation
shield_break iron_tempest sturmwind armor_break keen_edge weapon_break raging_rush full_break steel_cyclone
slice spinning_scythe vorpal_scythe guillotine cross_reaper spiral_hell
double_thrust leg_sweep penta_thrust vorpal_thrust skewer wheeling_thrust impulse_drive drakesbane
blade_rin blade_retsu blade_jin blade_ten blade_ku
tachi_enpi tachi_kagero tachi_jinpu tachi_yukikaze tachi_gekko tachi_kasha
]]):gmatch('%S+') do H.SATA.yes[(w:gsub('_', ''))] = true end
function H.SATA.key(n) return (tostring(n):lower():gsub('[^%a]', '')) end

function H.wsTakesSata(name) return H.SATA.yes[H.SATA.key(name)] == true end

-- a weapon skill she chose herself (a saved pick) is hers to keep
function H.SATA.ownPick(plan) return plan ~= nil and plan.id ~= nil and not plan.auto end

function H.weaponSkill(mob, ws, target, opts)
    opts = opts or {}
    if townBlocked(mob, '') then return false end
    if H.isPC(mob) then
        target = target or try(function() return H.real(mob):getTarget() end)
        if target == nil or H.tp(mob) < (opts.tp or 1000) then return false end
        return pcSuggest(mob, 'weapon skill', ws, target)
    end

    if host.wsAvailable() then
        -- (advisory) no new selection while the opening gate / back_off holds offense, or while the tank would open the chain; the
        -- trust AI fires whatever is selected at TP, so this shapes the choice but does not enforce ordering
        if offenseHeld(mob, target or try(function() return mob:getMaster():getTarget() end), 'ws', tostring(ws)) then return false end
        if target ~= nil and not H.wsAllowed(mob, target) and not opts.open then return false end
        local id, name = H.wsIdOf(mob, ws)
        -- (a weapon skill pick list for every job) a saved pick she can use now replaces the weapon skill the row names; the
        -- row still decides WHEN (SATA, chain, hate), the pick decides WHICH. A utility one (Energy Steal ...) a row names is never used in Auto.
        local plan = H.wsPlan(mob, target)
        -- opts.exact (a `ws_use_<name>` line): the line names the weapon skill, neither the saved pick nor the utility rule replaces it
        if not opts.exact and plan ~= nil and plan.id ~= nil and not plan.auto then
            id, name = plan.id, plan.name
        elseif not opts.exact and id ~= nil and plan ~= nil then
            for _, e in ipairs(plan.list or {}) do
                if e.id == tonumber(id) and e.util ~= nil and not (e.util == 'mp' and plan.mpOk) then
                    id, name = plan.id, plan.name
                    break
                end
            end
        end

        if id ~= nil and H.noAoe(mob) and H.wsIsAoe(tonumber(id) or id) then      -- the 'no area weapon skills' line is on: a row never picks an AoE one
            once('noaoe' .. tostring(id) .. mob:getID(), string.format('%s: %s is an area weapon skill, the no-area line is on (skipped)', nameOf(mob), tostring(name)))
            return false
        end

        if id ~= nil and (opts.exact or not H.SATA.ownPick(plan)) and try(function() return mob:getLocalVar('GOWN_SATA') end) == 1 and not H.wsTakesSata(name) then
            return false      -- Sneak / Trick Attack is ready or up: the row's next name
        end

        local paired = try(function() return mob:getLocalVar('GOWN_PAIRWS') end) or 0
        if id ~= nil and paired > 0 and tonumber(id) ~= paired then return false, 'selected' end      -- the pair line holds her half of the chain

        if id == nil then
            once('nows' .. tostring(ws) .. mob:getID(), string.format('%s cannot use weapon skill %s now (not in her weapon skill list)', nameOf(mob), tostring(ws)))
            return false
        end

        -- idempotent: the first weapon skill a row asks for this tick is the decision; the narrowing only changes when that changes
        -- (rows that try several names in order used to flip it every tick: real-engine report)
        local mid = mob:getID()
        if WSDECIDED[mid] == now() then return false end
        WSDECIDED[mid] = now()
        if WSNARROW[mid] == id then return false, 'selected' end      -- already narrowed: the trust AI fires it at TP (the 2nd value tells a row its choice is already in force)
        local usable = host.wsSelect(mob, id)
        if usable ~= true then
            once('wsapply' .. tostring(ws) .. mob:getID(), string.format('%s: the weapon skill selection (%s) was refused, she keeps all her weapon skills', nameOf(mob), tostring(name)))
            WSNARROW[mob:getID()] = nil
            return false
        end

        WSNARROW[mob:getID()] = id
        acted(mob, 0)
        if H.graceOffense ~= nil then pcall(H.graceOffense, mob, H.real(target)) end
        say(string.format('%s weapon skill set to %s (the trust AI uses it at TP)', nameOf(mob), tostring(name)))
        return true
    end

    target = target or try(function() return mob:getMaster():getTarget() end)
    if target == nil then return false end
    if type(ws) == 'string' and H.noAoe(mob) and H.wsIsAoe(ws) then return false end
    local id = tonumber(ws)
    if id == nil and type(ws) == 'string' then id = xi.mobSkill and xi.mobSkill[norm(ws)] end
    if id == nil then
        once('nows' .. tostring(ws), 'unknown weapon skill ' .. tostring(ws) .. ' (give a mob skill id or an xi.mobSkill name)')
        return false
    end

    if busy(mob) then return false end
    if H.tp(mob) < (opts.tp or 1000) then return false end
    if offenseHeld(mob, target, 'ws', tostring(ws)) then return false end
    if not R.ready(mob:getID(), 'ws', id) then return false end
    local d = try(function() return mob:checkDistance(target) end)
    if d == nil or d > (opts.range or 6) then return false end
    local okA = H.wsAllowed(mob, target)
    if not okA and not opts.open then return false end
    local tp0 = H.tp(mob)
    local ok, why, err = H.nativeMobSkill(mob, id, target)
    if not ok then
        if why == 'error' then say('error: ' .. tostring(err)) end
        return false
    end

    CHAIN[target:getID()] = { t = now(), by = mob:getID() }
    R.start(mob:getID(), 'ws', id, rowRecast(mob) or 0, { tp = tp0 })
    noteUse(mob, 'ws', id)
    if H.graceOffense ~= nil then pcall(H.graceOffense, mob, H.real(target)) end
    acted(mob, 3)
    say(string.format('%s uses weapon skill %s on %s%s', nameOf(mob), tostring(ws), nameOf(target), rowTag(mob)))
    return true
end

-- (Crawlers' Nest 12/08: Sneak Attack 39 to 110 s before the weapon skill) the trust AI fires at the TP its Squads timing says (a closer holds to 1500 or more),
-- not at the 1000 TP the Sneak / Trick Attack rows test. Once one of them is up, her timing is "now" until the weapon skill goes out (TP drops) or 10 s pass,
-- then her Squads timing is put back: a Custom setting is applied again, otherwise the automatic roles give it at their next run.
H.WSNOW_SECS = 10
-- true when the weapon skill selected for her is one Sneak Attack does nothing for
function H.saWasted(mob)
    local sel = WSNARROW[mob:getID()]
    if sel == nil then return false end
    local okS, SC = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
    for _, w in ipairs(okS and type(SC) == 'table' and SC.listOf(mob) or {}) do
        if w.id == sel then return not H.wsTakesSata(w.name) end
    end
    return false
end

function H.wsNow(mob, ability)
    if H.isPC(mob) or H.tp(mob) < 1000 then return false end
    local e = (H.real ~= nil and try(function() return H.real(mob) end)) or mob
    local ok = pcall(function() e:setTrustTPSkillSettings(ai.tp.ASAP, ai.s.HIGHEST, 0) end)
    if ok then
        mob:setLocalVar('GOWN_WSNOW', now())
        -- (live) a swing between Sneak Attack and the weapon skill spends it: no auto attacks until the weapon skill is out.
        -- Not for Trick Attack alone, which is delivered by a swing
        -- H.saholdOff (`!gown sahold off`, a diagnostic for one session, never saved): skip only the auto attack disable. GOWN_SAHOLD is still set, so every gate reads as before.
        if ability == 'SNEAK_ATTACK' and (H.saholdOff == true or pcall(function() e:setAutoAttackEnabled(false) end)) then mob:setLocalVar('GOWN_SAHOLD', 1) end
    end
    return ok
end

function H.wsNowEnd(mob, force)
    local t = try(function() return mob:getLocalVar('GOWN_WSNOW') end) or 0
    if t == 0 then return false end
    if not force and H.tp(mob) >= 1000 and now() - t < H.WSNOW_SECS then return false end
    mob:setLocalVar('GOWN_WSNOW', 0)
    if try(function() return mob:getLocalVar('GOWN_SAHOLD') end) == 1 then
        mob:setLocalVar('GOWN_SAHOLD', 0)
        -- a mate whose melee is off for another reason (stopped, caster) stays off
        if mob:getLocalVar('GOWN_AAOFF') ~= 1 and mob:getLocalVar('GOWN_MELEEOFF') ~= 1 then
            local e = (H.real ~= nil and try(function() return H.real(mob) end)) or mob
            pcall(function() e:setAutoAttackEnabled(true) end)
        end
    end
    pcall(function()
        -- (pull-off step 5) the squad_ws module it used to call is not in their tree: only the reset below ever ran
        if mob:getLocalVar('SQUAD_WSC') <= 0 then
            mob:setLocalVar('SQUAD_SC_ROLE', 0)
            mob:setLocalVar('GOWN_WSROLE', 0)
        end
    end)
    return true
end

-- (Crawlers' Nest 12/08: Squads let the Thief open at 1000 TP and held the Samurai to 1500, the reverse of the Gambits rows, so no chain closed.)
-- One order for the damage dealers Gambits runs: the best DD_RANK among them opens, the others hold their TP to close; a lone one holds for the
-- player's weapon skill. Squads' automatic roles leave owned mates alone; a mate's own Squads weapon skill setting still wins.
-- Returns true while the opener must still wait: a partner is within reach of 1000 TP but not there yet (at most WS_OPEN_WAIT seconds).
H.DD_RANK = H.ROLE.ddRank      -- the role table above
H.WS_OPEN_WAIT = 20
H.WS_CLOSER_TP = 2000     -- a closer weapon skills anyway at this much TP
H.WS_ALONE_TP = 1500      -- a lone damage dealer, holding for the player's weapon skill
local WS_OPENER, WS_CLOSER, WS_ALONE = 1, 2, 3
local OPENWAIT = {}

local function lvar(e, k) return try(function() return e:getLocalVar(k) end) or 0 end

function H.wsRole(mob, ctx)
    if H.isPC(mob) then return false end
    local id, rank = mob:getID(), H.DD_RANK[mob:getMainJob()]
    local tank = H.tankOf(mob)
    local tankId = tank ~= nil and tank:getID() or nil
    if rank == nil or id == tankId or lvar(mob, 'SQUAD_WSC') > 0 or lvar(mob, 'SQUAD_WSTP') > 0 then return false end

    local masterId = ctx.master ~= nil and ctx.master:getID() or nil
    local partners, role = {}, WS_OPENER
    for _, e in ipairs(ctx.list or {}) do
        local eid = e:getID()
        local r = H.DD_RANK[e:getMainJob()]
        if r ~= nil and eid ~= id and eid ~= masterId and eid ~= tankId and H.ownedMark(e) and e:isAlive() then
            partners[#partners + 1] = e
            if r < rank or (r == rank and eid < id) then role = WS_CLOSER end
        end
    end

    if #partners == 0 then role = WS_ALONE end

    if lvar(mob, 'GOWN_WSNOW') ~= 0 then return false end     -- Sneak / Trick Attack is up: her timing is "now"
    if lvar(mob, 'GOWN_WSROLE') ~= role then
        local ok = pcall(function()
            if role == WS_OPENER then
                mob:setTrustTPSkillSettings(ai.tp.ASAP, ai.s.HIGHEST, 0)
            else
                mob:setTrustTPSkillSettings(ai.tp.CLOSER_UNTIL_TP, ai.s.HIGHEST, role == WS_CLOSER and H.WS_CLOSER_TP or H.WS_ALONE_TP)
            end
        end)
        if ok then
            mob:setLocalVar('GOWN_WSROLE', role)
            mob:setLocalVar('SQUAD_SC_ROLE', 0)     -- so Squads sets its own timing again once Gambits lets go
        end
    end

    local near = false
    if role == WS_OPENER and H.tp(mob) >= 1000 then
        for _, e in ipairs(partners) do
            local tp = H.tp(e)
            if tp >= 1000 then near = false break end
            if tp >= 500 then near = true end
        end
    end

    local wait = false
    if near then
        OPENWAIT[id] = OPENWAIT[id] or ctx.now or now()
        wait = (ctx.now or now()) - OPENWAIT[id] < H.WS_OPEN_WAIT
    else
        OPENWAIT[id] = nil
    end

    mob:setLocalVar('GOWN_OPENWAIT', wait and 1 or 0)     -- her Sneak / Trick Attack waits too: an auto attack would spend it
    return wait
end

-- ("ALL skillchain combinations ... depending on what job is in a party with specific weapons") the 'Skillchains with the party' line stamps
-- GOWN_PAIR each tick it is on (stale after 4 s = off). The mates with it are one team. Every tick each of them reads the same two things, the
-- chain on the foe (the server's own skillchain effect: what the chat shows, the player's weapon skills included) and the team's TP and weapon
-- skill lists, so they agree on whose turn it is without talking:
--   a chain is on the foe: the teammate whose weapon skill makes the highest chain of it goes once the window opens (3 s); everyone else holds, so
--       nothing breaks it. A third and fourth weapon skill extend it the same way.
--   no chain: the best opener and closer pair among those with 1000 TP; the opener goes, the others hold. With nobody ready to close, she waits at
--       most PAIR_WAIT seconds. A lone teammate holds to WS_ALONE_TP for the player's weapon skill.
-- the spawn hook marks a mate Gambits runs ADDON_OWNED (GAMBITS_OWNED is the name before the rename): both count
function H.ownedMark(e)
    return try(function() return e:getLocalVar('ADDON_OWNED') == 1 or e:getLocalVar('GAMBITS_OWNED') == 1 end) == true
end
H.PAIR_WAIT = 30
H.PAIR = { wait = {} }
function H.pairOn(mob) return now() - lvar(mob, 'GOWN_PAIR') <= 4 end

-- the weapon skills a teammate offers: one picked by hand only that; else no utility ones, no area ones while that line is on, and only those that
-- take Sneak / Trick Attack when she has a line for it
function H.PAIR.offer(SC, e, foe)
    local list = SC.listOf(e)
    local plan = list ~= nil and H.wsPlan(e, foe) or nil
    local out = {}
    local aimed = H.PAIR.aimOf(e) ~= nil
    for _, w in ipairs(list or {}) do
        local ok
        if H.SATA.ownPick(plan) then
            ok = w.id == plan.id
        else
            ok = not H.SATA.weak[H.SATA.key(w.name)] and (lvar(e, 'GOWN_HASSATA') == 0 or H.wsTakesSata(w.name))
                and not (H.noAoe(e) and H.wsIsAoe(w.id or w.name))
        end

        if ok then
            out[#out + 1] = w
        elseif aimed and H.SATA.weak[H.SATA.key(w.name)] and #w.entry.props > 0 and (lvar(e, 'GOWN_HASSATA') == 0 or H.wsTakesSata(w.name))
            and not (H.noAoe(e) and H.wsIsAoe(w.id or w.name)) then
            -- ("Aim the skillchain at ..."): Shadowstitch and Tachi: Hobaku are the Reverberation and Induration of Fragmentation. They are offered only to a mate
            -- with the aim line, and only ever count in a chain that makes the aimed one (H.PAIR.best, H.chainTurn)
            out[#out + 1] = { id = w.id, name = w.name, entry = w.entry, weak = true }
        end
    end

    return out
end

-- ("Aim the skillchain at Fragmentation") the chain a mate's aim line names (the property id), or nil: the line stamps GOWN_AIM each tick it runs, stale after 4 s
function H.PAIR.aimOf(e)
    local id = lvar(e, 'GOWN_AIM')
    if id ~= 0 and now() - lvar(e, 'GOWN_AIMT') <= 4 then return id end
    return nil
end

function H.PAIR.team(mob, ctx)
    local out = {}
    for _, e in ipairs(ctx.list or {}) do
        if H.ownedMark(e) and H.pairOn(e) and lvar(e, 'SQUAD_WSC') == 0 and lvar(e, 'SQUAD_WSTP') == 0 and e:isAlive()
            and (e:getID() == mob:getID() or try(function() return e:isEngaged() end) == true) then
            out[#out + 1] = e
        end
    end

    table.sort(out, function(x, y) return x:getID() < y:getID() end)
    return out
end

-- the best (opener, closer) of two different teammates; `ready` limits it to those with the TP. Level of the chain first, then what the party's
-- casters can burst, then the stronger closer.
function H.PAIR.best(SC, mob, ctx, team, offers, ready)
    local top, score
    for _, a in ipairs(team) do
        for _, b in ipairs(team) do
            if a:getID() ~= b:getID() and (not ready or (H.tp(a) >= 1000 and H.tp(b) >= 1000)) then
                local aim = H.PAIR.aimOf(a)
                if aim ~= nil and aim ~= H.PAIR.aimOf(b) then aim = nil end      -- both of them ask for it
                for _, o in ipairs(offers[a:getID()]) do
                    for _, c in ipairs(offers[b:getID()]) do
                        local result = SC.form(o.entry.props, c.entry.props)
                        if result ~= nil and (result == aim or not (o.weak or c.weak)) then
                            local s = SC.tierOf(result) * 100000000 + SC.burstWeight(mob, result) * 1000000 + c.id * 1000 + o.id + (result == aim and 10000000000 or 0)
                            if score == nil or s > score then top, score = { by = a, to = b, open = o, close = c, result = result }, s end
                        end
                    end
                end
            end
        end
    end

    return top
end

local function pairSelect(mob, w, why)
    mob:setLocalVar('GOWN_PAIRWS', w ~= nil and w.id or 0)
    local mid = mob:getID()
    if w == nil or WSNARROW[mid] == w.id or host.wsSelect(mob, w.id) ~= true then return end
    WSNARROW[mid] = w.id
    say(string.format('%s weapon skill: %s (%s)', nameOf(mob), tostring(w.name), why))
end

-- (live) the game cannot chain a weapon skill that lands within 3 s of the last one: the partner fired 2 s after the opener and both opened.
-- The moment a mate Gambits runs uses one, every other such mate's weapon skill is held (the engine hold set here, then renewed by her own ticks).
H.CHAIN_DEAD = 4      -- os.time is whole seconds: 4 guarantees at least 3 s
function H.chainDead(mob)
    local t = lvar(mob, 'GOWN_CHAINDEAD')
    return t ~= 0 and now() - t < H.CHAIN_DEAD
end
-- the listener goes on through the attach registry (it is taken off when no player has an Active mate any more, and per body by H.chainUnlisten at her Stop)
local function chainAdd(mob, fn)
    local okA, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach')
    if okA and type(A) == 'table' and A.listen ~= nil then return A.listen(mob, 'WEAPONSKILL_USE', 'GOWN_CHAIN', fn, { { 'GOWN_WSL', 0 } }) end
    return mob:addListener('WEAPONSKILL_USE', 'GOWN_CHAIN', fn)
end
-- a mate stopped, held, released or forgotten: her listener comes off her body and she may be listened to again when Active
function H.chainUnlisten(mob)
    local id = try(function() return mob:getID() end)
    local okA, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach')
    local dropped = okA and type(A) == 'table' and A.dropOne ~= nil and id ~= nil and A.dropOne(id, 'GOWN_CHAIN') == true
    if not dropped and lvar(mob, 'GOWN_WSL') == 1 then try(function() mob:removeListener('GOWN_CHAIN') end) end
    try(function() mob:setLocalVar('GOWN_WSL', 0) end)
end
function H.chainListen(mob)
    if H.isPC(mob) or lvar(mob, 'GOWN_WSL') == 1 then return end
    if not pcall(function()
        chainAdd(mob, function(user)
            pcall(function()
                -- a callback from a body that is stopped or not owned by Gambits writes nothing and logs nothing (it may outlive her Stop)
                if H.stopped(user) or not host.isOwnedByGambits(user) then return end
                local uid = user:getID()
                print(string.format('[chain] %s weapon skill went: %s', tostring(nameOf(user)), H.WHY[uid] or 'no turn rule ran for her (not on the skillchain line, or no partner engaged)'))
                H.traceDone(user)
                for _, e in ipairs(user:getMaster():getPartyWithTrusts()) do
                    -- not a stopped / idle mate: she is stock until Activate, so her weapon skills are not held for ours (a mate stopped mid-session is owner 0 and keeps the spawn mark until her next call: the owner is asked too)
                    if e:getID() ~= uid and H.ownedMark(e) and not H.stopped(e) and host.isOwnedByGambits(e) then
                        e:setLocalVar('GOWN_CHAINDEAD', now())
                        local bits = e:getLocalVar('TRUST_HOLD')
                        if math.floor(bits / H.GATE.WS) % 2 == 0 then bits = bits + H.GATE.WS end
                        e:setLocalVar('TRUST_HOLD', bits)
                        e:setLocalVar('TRUST_HOLD_SEQ', e:getLocalVar('TRUST_HOLD_SEQ') % 1000000 + 1)
                    end
                end
            end)
        end)
    end) then return end
    mob:setLocalVar('GOWN_WSL', 1)
end

-- one log line per decision about a chain (who opens, closes or goes alone, why a burst is skipped), printed at the default log level.
-- The same line for the same mate is not said again for 20 s.
H.CHAINSAID = {}
H.WHY = {}      -- [mate id] = the last decision of her turn, said when her weapon skill goes
function H.chainSay(mob, text)
    local said = H.CHAINSAID[mob:getID()] or {}
    H.CHAINSAID[mob:getID()] = said
    local t = now()
    if said[text] ~= nil and t - said[text] < 20 then return false end
    said[text] = t
    print('[chain] ' .. tostring(nameOf(mob)) .. ' ' .. text)
    return true
end

-- DIAGNOSTIC ONLY (prints, changes nothing): why a close that was decided ("closes with") never became her weapon skill. From the decision until her weapon
-- skill goes or the window ends, one `[chain-trace]` line per tick (at most one per second): her TP, the hold marks, the row that acted this tick, whether a
-- walking or standing row took her turn, seconds since the opener landed and seconds left in the window. At the end `window ended without her WS: last holder X`.
-- Runs only inside H.chainTurn (the pair line is on). Server log only, never chat.
H.TRACE = { on = {}, act = {}, done = {}, CAP = 15 }
function H.traceKey(master, slot) return tostring(master ~= nil and try(function() return master:getID() end) or 0) .. ':' .. tostring(slot) end
-- the row loop (gambits_own.lua noteAct) tells which row acted this tick, what it did, and the action type it ran
function H.traceAct(master, slot, rowId, what, actionType)
    H.TRACE.act[H.traceKey(master, slot)] = { id = tostring(rowId), what = tostring(what), kind = tostring(actionType), t = now() }
end

function H.traceMoves(a)
    if a == nil then return false end
    local RW = package.loaded['modules/custom/lua/gambitsrevamped/gown_rows']
    if type(RW) == 'table' and type(RW.MOVE_ACTIONS) == 'table' and RW.MOVE_ACTIONS[a.kind] then return true end
    return a.kind:find('stand', 1, true) ~= nil or a.kind:find('walk', 1, true) ~= nil or a.kind:find('move', 1, true) ~= nil
        or a.id:find('^stand') ~= nil or a.id:find('^lineup') ~= nil or a.id:find('^behind') ~= nil or a.id:find('_line$') ~= nil
end

-- what holds her weapon skill right now, the first that applies
function H.traceHolder(mob, waits, tp, act, t)
    if tp < 1000 then return 'tp below 1000' end
    if H.chainDead(mob) then return 'chain_dead (4 s after another mate weapon skill)' end
    if waits then return 'chain turn wait (opening gate or not her turn)' end
    if lvar(mob, 'GOWN_WSHELD') == 1 then return 'ws_held (a hold line)' end
    if lvar(mob, 'GOWN_HOLDT') > t then return 'hold row (scope ' .. tostring(lvar(mob, 'GOWN_HOLDS')) .. ')' end
    if math.floor(lvar(mob, 'TRUST_HOLD') / H.GATE.WS) % 2 == 1 then return 'TRUST_HOLD weapon skill bit' end
    if lvar(mob, 'GOWN_SATA') == 1 and lvar(mob, 'GOWN_WSNOW') == 0 then return 'Sneak/Trick Attack first (GOWN_SATA, not up yet)' end
    -- a walk or stand row that waited only skips the Lua rows after it this tick; it holds nothing in the engine (live 12/16: TRUST_HOLD 0, the weapon skill still did not go)
    if act ~= nil and H.traceMoves(act) and t - act.t <= 4 then return 'none in Lua (row ' .. act.id .. ' waited; a row wait does not hold the engine)' end
    return 'none (the trust AI decides)'
end

-- what the engine's own weapon skill trigger looks at, read-only: her action, target, reach to the foe, the narrowed weapon skill and the cast clock
function H.traceEngine(mob, ctx, t)
    local foe = ctx ~= nil and ctx.foe or nil
    local on = try(function() return mob:getTarget() end)
    return string.format('engine: action %s engaged %s target %s foe %s yd | selected ws %s pair ws %s | cast clock %s s | held %s idle %s',
        tostring(try(function() return mob:getCurrentAction() end)), tostring(try(function() return mob:isEngaged() end)),
        on ~= nil and tostring(try(function() return on:getID() end)) or 'none',
        foe ~= nil and string.format('%.1f', try(function() return mob:checkDistance(foe) end) or -1) or '?',
        tostring(WSNARROW[mob:getID()]), tostring(lvar(mob, 'GOWN_PAIRWS')), tostring(math.max(0, lvar(mob, 'GOWN_NEXT') - (t or now()))),
        tostring(lvar(mob, 'GOWN_HELD')), tostring(lvar(mob, 'SQUAD_IDLE')))
end

-- one trace per chain: the chain's landing time (now minus the seconds since its last weapon skill) names it, so a window that already ended is not traced again
function H.traceStart(mob, t, st)
    local mid = mob:getID()
    local landed = (t or now()) - ((st ~= nil and st.elapsed) or 0)
    local done = H.TRACE.done[mid]
    if done ~= nil and math.abs(done - landed) <= 2 then return end
    if H.TRACE.on[mid] == nil then H.TRACE.on[mid] = { t0 = t or now(), said = 0, last = 'none', landed = landed } end
end

function H.traceDone(mob, why)
    local mid = try(function() return mob:getID() end)
    local tr = mid ~= nil and H.TRACE.on[mid] or nil
    if tr == nil then return end
    H.TRACE.on[mid] = nil
    H.TRACE.done[mid] = tr.landed
    print(string.format('[chain-trace] %s %s', tostring(nameOf(mob)), why or ('weapon skill went ' .. tostring(now() - tr.t0) .. ' s after the decision')))
end

function H.traceTick(mob, ctx, st, waits)
    local mid = mob:getID()
    local tr = H.TRACE.on[mid]
    if tr == nil then return end
    local t = ctx.now or now()
    local tp = H.tp(mob)
    local act = H.TRACE.act[H.traceKey(ctx.master, ctx.slot)]
    local holder = H.traceHolder(mob, waits, tp, act, t)
    local live = st ~= nil and st.present and st.left ~= nil and st.left >= 1
    if holder ~= 'none (the trust AI decides)' then tr.last = holder end
    if not live or t - tr.t0 > H.TRACE.CAP then
        H.traceDone(mob, 'window ended without her WS: last holder ' .. tostring(tr.last))
        return
    end

    if tr.said == t then return end
    tr.said = t
    local moved = act ~= nil and H.traceMoves(act) and t - act.t <= 4
    print(string.format('[chain-trace] %s +%d s after the decision | opener landed %.1f s ago, window left %.1f s | TP %d | WSNOW %d SAHOLD %d SAHOLDSW %s TRUST_HOLD %d | row %s (%s, %d s ago) | walk/stand preempted: %s | holder: %s | %s',
        tostring(nameOf(mob)), t - tr.t0, st.elapsed or 0, st.left or 0, tp, lvar(mob, 'GOWN_WSNOW'), lvar(mob, 'GOWN_SAHOLD'), H.saholdOff == true and 'off' or 'on', lvar(mob, 'TRUST_HOLD'),
        act ~= nil and act.id or '-', act ~= nil and act.what or '-', act ~= nil and (t - act.t) or 0, moved and 'yes' or 'no', holder, H.traceEngine(mob, ctx, t)))
end

-- (live 12/09) the opener's weapon skill pulls the foe off the tank, and the "tank holds the foe" wait then held the partner past the window.
-- While it IS her turn to close, that wait does not apply (hold lines still do), as long as the foe is not on her.
function H.closing(mob, foe)
    local t = lvar(mob, 'GOWN_CLOSING')
    if t == 0 or now() - t > 1 or foe == nil then return false end
    local on = try(function() return foe:getTarget() end)
    return on == nil or try(function() return on:getID() end) ~= mob:getID()
end

-- true while it is not her turn (the caller holds her weapon skill)
-- is a mate on the skillchain line here (alive, same zone, within 30 yalms) who has not joined the fight yet?
function H.partnerComing(mob)
    local ok, yes = pcall(function()
        for _, e in ipairs(H.party(mob)) do
            if e:getID() ~= mob:getID() and not H.isPC(e) and H.pairOn(e) and e:isAlive() and e:getZoneID() == mob:getZoneID()
                and not e:isEngaged() and mob:checkDistance(e) <= 30 then
                return true
            end
        end
        return false
    end)
    return ok and yes == true
end

function H.chainTurn(mob, ctx)
    if H.isPC(mob) then return false end
    mob:setLocalVar('GOWN_TURNTP', H.tp(mob) >= 1000 and 1 or 0)
    local okS, SC = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
    local team = okS and H.pairOn(mob) and host.wsAvailable() and H.PAIR.team(mob, ctx) or {}
    local mid, mine = mob:getID(), false
    for _, e in ipairs(team) do mine = mine or e:getID() == mid end
    mob:setLocalVar('GOWN_CLOSING', 0)
    if not mine then
        H.WHY[mid] = 'no turn rule: she is not on the skillchain line or not engaged'
        mob:setLocalVar('GOWN_PAIRWS', 0)
        H.PAIR.wait[mid] = nil
        return false
    end

    -- the team times itself: the trust AI fires as soon as the hold lifts
    if lvar(mob, 'GOWN_WSROLE') ~= WS_OPENER and lvar(mob, 'GOWN_WSNOW') == 0
        and pcall(function() mob:setTrustTPSkillSettings(ai.tp.ASAP, ai.s.HIGHEST, 0) end) then
        mob:setLocalVar('GOWN_WSROLE', WS_OPENER)
        mob:setLocalVar('SQUAD_SC_ROLE', 0)
    end

    local offers = {}
    for _, e in ipairs(team) do offers[e:getID()] = H.PAIR.offer(SC, e, ctx.foe) end
    local st = ctx.foe ~= nil and SC.read(ctx.foe) or nil
    local waits = true
    if st ~= nil and st.present then
        H.PAIR.wait[mid] = nil
        local top, topId, score
        for _, e in ipairs(team) do
            if H.tp(e) >= 1000 then
                for _, w in ipairs(offers[e:getID()]) do
                    local result = SC.form(st.props, w.entry.props)
                    local aim = H.PAIR.aimOf(e)
                    if result ~= nil and (result == aim or not w.weak) then
                        local s = SC.tierOf(result) * 100000000 + SC.burstWeight(mob, result) * 1000000 + w.id + (result == aim and 10000000000 or 0)
                        if score == nil or s > score then top, topId, score = { w = w, result = result }, e:getID(), s end
                    end
                end
            end
        end

        if topId == mid then
            pairSelect(mob, top.w, 'next in the chain: ' .. tostring(SC.propName(top.result)))
            mob:setLocalVar('GOWN_CLOSING', now())
            H.chainSay(mob, string.format('closes with %s = %s', tostring(top.w.name), tostring(SC.propName(top.result))))
            H.traceStart(mob, ctx.now or now(), st)
            H.WHY[mid] = 'closing the chain on the foe'
            waits = not st.open
        else
            pairSelect(mob, nil)
            waits = SC.canGrow(st)
            H.WHY[mid] = waits and 'a chain is on the foe and it is not her turn' or 'the chain on the foe cannot grow'
            if topId == nil and H.tp(mob) >= 1000 then H.chainSay(mob, 'holds: a chain is on the foe and no teammate with 1000 TP can extend it') end
        end
    elseif #team < 2 then
        pairSelect(mob, nil)
        -- (live 12/10: she fired at 2000 TP two seconds before the Samurai engaged) a partner who is here but not yet in the fight is waited for
        if H.partnerComing(mob) then
            if H.tp(mob) >= 1000 then H.PAIR.wait[mid] = H.PAIR.wait[mid] or ctx.now or now() end
            waits = H.PAIR.wait[mid] == nil or (ctx.now or now()) - H.PAIR.wait[mid] < H.PAIR_WAIT
            H.WHY[mid] = waits and 'waiting for a partner to engage' or 'alone: waited the full time for a partner'
            if H.tp(mob) >= 1000 then H.chainSay(mob, waits and 'waits for a partner to engage' or 'is alone: waited 30 s for a partner') end
        else
            waits = H.tp(mob) < H.WS_ALONE_TP
            H.WHY[mid] = 'alone: no other engaged mate has the skillchain line'
            if H.tp(mob) >= 1000 then H.chainSay(mob, 'is alone: no other engaged mate has the skillchain line (holds to 1500 TP)') end
        end
    else
        local pair = H.PAIR.best(SC, mob, ctx, team, offers, true)
        if pair ~= nil then
            H.PAIR.wait[mid] = nil
            local why = string.format('%s then %s = %s', tostring(pair.open.name), tostring(pair.close.name), tostring(SC.propName(pair.result)))
            if pair.by:getID() == mid then
                pairSelect(mob, pair.open, why)
                H.WHY[mid] = 'opening for ' .. why
                H.chainSay(mob, 'opens: ' .. why)
                waits = false
            else
                pairSelect(mob, pair.to:getID() == mid and pair.close or nil, why)
            end
        else
            local later = H.PAIR.best(SC, mob, ctx, team, offers, false)
            local half = later ~= nil and ((later.by:getID() == mid and later.open) or (later.to:getID() == mid and later.close)) or nil
            pairSelect(mob, half or nil, 'waits for a partner')
            if later == nil then
                waits = false
                H.WHY[mid] = 'alone: no weapon skill of hers chains with a teammate'
                if H.tp(mob) >= 1000 then H.chainSay(mob, 'is alone: no weapon skill of hers chains with a teammate') end
            elseif H.tp(mob) >= 1000 then
                H.PAIR.wait[mid] = H.PAIR.wait[mid] or ctx.now or now()
                waits = (ctx.now or now()) - H.PAIR.wait[mid] < H.PAIR_WAIT
                H.WHY[mid] = waits and 'waiting for a partner' or 'alone: waited the full time for a partner'
                H.chainSay(mob, waits and 'waits for a partner to reach 1000 TP' or 'is alone: waited 30 s for a partner')
            else
                H.PAIR.wait[mid], waits = nil, false
                H.WHY[mid] = 'under 1000 TP: nothing to hold'
            end
        end
    end

    mob:setLocalVar('GOWN_OPENWAIT', waits and 1 or 0)
    H.traceTick(mob, ctx, st, waits)
    return waits
end

-- true while her weapon skill cannot go yet, so Sneak Attack must not go up: it would be spent on an auto attack. The rows run before the chain turn of
-- the same tick (gambits_own.lua), so on the tick she reaches 1000 TP the turn is not decided yet (GOWN_TURNTP).
function H.wsHeld(mob)
    if H.isPC(mob) then return false end
    if H.chainDead(mob) or lvar(mob, 'GOWN_OPENWAIT') == 1 then return true end
    if H.pairOn(mob) and lvar(mob, 'GOWN_TURNTP') == 0 then return true end
    local scope = lvar(mob, 'GOWN_HOLDS')
    return lvar(mob, 'GOWN_HOLDT') > now() and (scope == 1 or scope == 2 or scope == 4 or scope == 5)
end

-- ("Sneak attack should be before the weapon skill") true while the weapon skill must wait for Sneak / Trick Attack to go up first: she has
-- an active line for it, it is ready, and the trust AI is about to fire (her TP threshold is reached, or a chain is on the foe to close).
-- Never longer than SATA_WAIT seconds, SATA_WAIT + 3 for a closer (a chain opens to join 3 s after the opening).
H.SATA_WAIT = 4
local SATAWAIT = {}
function H.sataWait(mob, ctx, abilities)
    if H.isPC(mob) then return false end
    local id, tp, role = mob:getID(), H.tp(mob), lvar(mob, 'GOWN_WSROLE')
    local chain = ctx.foe ~= nil and xi.effect ~= nil and try(function() return ctx.foe:getStatusEffect(xi.effect.SKILLCHAIN) end) ~= nil
    local at = (role == WS_CLOSER and H.WS_CLOSER_TP) or (role == WS_ALONE and H.WS_ALONE_TP) or 1000
    local isDue = false
    if tp >= 1000 and (tp >= at or chain) and lvar(mob, 'GOWN_WSNOW') == 0 then
        for _, a in ipairs(abilities) do
            if H.abilityReady(mob, ctx, a) then isDue = true break end
        end
    end

    if chain and try(function() return mob:hasStatusEffect(xi.effect.SNEAK_ATTACK) end) == true then isDue = false end      -- (live 12/09) Sneak Attack is up and the window is open: no waiting
    if not isDue then SATAWAIT[id] = nil return false end
    SATAWAIT[id] = SATAWAIT[id] or ctx.now or now()
    -- closing a chain, the window comes first: at most 2 s for the attack (it waited out the window and went 8 to 9 s in, too late live)
    return (ctx.now or now()) - SATAWAIT[id] < (chain and 2 or H.SATA_WAIT)
end

-- while Sneak / Trick Attack is ready or up for a mate with a line for it (`abilities`), her weapon skill is one that takes it: the one that
-- closes the chain on the foe, else the current one if it fits, else the highest. Marks GOWN_SATA so no row narrows her back to another.
function H.sataPrepare(mob, ctx, abilities)
    if H.isPC(mob) then return false end
    local on = false
    for _, a in ipairs(abilities) do
        local eff = xi.effect ~= nil and xi.effect[a] or nil
        if (eff ~= nil and try(function() return mob:hasStatusEffect(eff) end) == true) or H.abilityReady(mob, ctx, a) then on = true break end
    end

    mob:setLocalVar('GOWN_SATA', on and 1 or 0)
    mob:setLocalVar('GOWN_HASSATA', #abilities > 0 and 1 or 0)
    if not on or not host.wsAvailable() or H.SATA.ownPick(H.wsPlan(mob, ctx.foe)) then return false end
    local okS, SC = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_sc')
    local list = okS and type(SC) == 'table' and SC.listOf(mob) or nil
    if list == nil then return false end

    local function fits(w)
        return H.wsTakesSata(w.name) and not H.SATA.weak[H.SATA.key(w.name)] and not (H.noAoe(mob) and H.wsIsAoe(w.id or w.name))
    end

    local mid, cur = mob:getID(), WSNARROW[mob:getID()]
    -- the pair line holds a utility half of an aimed chain (Shadowstitch for Fragmentation): it takes Sneak Attack, so it stays
    if cur ~= nil and cur == lvar(mob, 'GOWN_PAIRWS') then
        for _, w in ipairs(list) do
            if w.id == cur and H.SATA.weak[H.SATA.key(w.name)] and H.wsTakesSata(w.name) then return false end
        end
    end

    local st = SC.read(ctx.foe)
    local close = st ~= nil and st.present and SC.bestCloser(mob, st, { skip = function(w) return not fits(w) end }) or nil
    local pick = close
    if pick == nil then
        for _, w in ipairs(list) do
            if fits(w) then
                if w.id == cur then return false end
                if pick == nil or w.id > pick.id then pick = w end
            end
        end
    end

    if pick == nil or pick.id == cur or host.wsSelect(mob, pick.id) ~= true then return false end
    WSNARROW[mid] = pick.id
    say(string.format('%s weapon skill: %s (takes Sneak / Trick Attack)', nameOf(mob), tostring(pick.name)))
    return true
end

-- give a mate all her weapon skills back (stop/hold/end of ownership)
function H.wsRestore(mob)
    H.wsNowEnd(mob, true)
    if lvar(mob, 'GOWN_WSROLE') ~= 0 then
        mob:setLocalVar('GOWN_WSROLE', 0)
        mob:setLocalVar('SQUAD_SC_ROLE', 0)
        mob:setLocalVar('GOWN_PAIRWS', 0)
        OPENWAIT[mob:getID()] = nil
        H.PAIR.wait[mob:getID()] = nil
    end
    mob:setLocalVar('GOWN_NOAOE', 0)
    mob:setLocalVar('GOWN_NOAOESEL', 0)
    NOAOET[mob:getID()] = nil
    if WSNARROW[mob:getID()] == nil then return end
    WSNARROW[mob:getID()] = nil
    host.wsSelect(mob, 0)
end

-- ('the bard is doing AOE weapon skills. We need a gambit that says AOE weapon skills off.') The line ws_no_aoe: while it
-- is ON for a mate (its row runs, H.noAoeOn stamps GOWN_NOAOE each tick; stale after 4 s = the line is off) (1) H.weaponSkill never picks an
-- area weapon skill and (2) the trust AI's own choice is narrowed to a weapon skill that is not one. The server only offers
-- SquadApplyWeaponSkills(mate, id) = ONE id (squad.cpp limitWeaponSkills, no list form), so the narrowing is the best weapon skill
-- she has that is not area (highest skill level); a row's own choice (H.weaponSkill) replaces it with another non-area one.
-- The area ids come from gown_ws_data.lua (generated from the server's weapon_skills.yaml `aoe:` blocks, tools/gen_gown_ws_data.py).
local okWSD, WSD = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_ws_data')
if not okWSD or type(WSD) ~= 'table' or type(WSD.skills) ~= 'table' then WSD = nil end
local WSKEY
function H.wsIsAoe(ws)
    if WSD == nil or ws == nil then return false end
    if type(ws) == 'number' then
        local e = WSD.skills[ws]
        return e ~= nil and e.aoe == true
    end

    if WSKEY == nil then
        WSKEY = {}
        for _, e in pairs(WSD.skills) do WSKEY[(e.name:upper():gsub('[^%w]', ''))] = e end
    end

    local e = WSKEY[(tostring(ws):upper():gsub('[^%w]', ''))]
    return e ~= nil and e.aoe == true
end

function H.noAoe(mob)
    local t = try(function() return mob:getLocalVar('GOWN_NOAOE') end) or 0
    return t > 0 and now() - t <= 4
end

-- the weapon skill PICK LIST (gown_wspick.lua): which weapon skill she uses now, from her saved pick (per mate and job) or Auto = the best DAMAGE one
local okWP, WP = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_wspick')
if not okWP or type(WP) ~= 'table' or type(WP.resolve) ~= 'function' then WP = nil end
H.WSPICK = WP

-- plan = { id, name, pick, auto, note, list, source, mpOk } or nil (no pick module, or no master / mate key). Never raises.
function H.wsPlan(mob, foe)
    if WP == nil or H.isPC(mob) then return nil end
    local ok, plan = pcall(function()
        local master = mob:getMaster()
        local key = host.keyOf(mob)
        if master == nil or key == nil or key == 0 then return nil end
        foe = foe or try(function() return master:getTarget() end)
        local foeMp = foe ~= nil and (tonumber(try(function() return foe:getMaxMP() end)) or 0) > 0
        local mp = (tonumber(try(function() return mob:getLocalVar('GOWN_WS_MP') end)) or 0) ~= 0
        local p = WP.resolve(master, mob, key, mob:getMainJob(), { noAoe = H.noAoe(mob), mp = mp, foeMp = foeMp })
        p.mpOk = mp and foeMp
        return p
    end)
    if ok then return plan end
    return nil
end

-- every tick (cheap: re-read at most every 5 s unless the pick changed): the trust AI is narrowed to the weapon skill she should use. Without this the
-- engine's own choice (HIGHEST) fires whatever has the top id, Energy Steal on a Dummy (the player's log 2026-11-23), whenever no row narrowed it.
local AUTOT, AUTOKEY, AUTOPICK = {}, {}, {}
function H.wsAutoApply(mob)
    if not host.wsAvailable() or WP == nil then return false end
    -- a skillchain line (gown_sc_rows.lua) chose this weapon skill a moment ago: it keeps the narrowing until the chain is over
    if (try(function() return mob:getLocalVar('GOWN_SC_HOLD') end) or 0) > now() then return false end
    local mid = mob:getID()
    local plan = H.wsPlan(mob)
    if plan == nil then return false end
    local sig = tostring(plan.pick) .. ':' .. tostring(plan.id) .. ':' .. tostring(H.noAoe(mob))
    if AUTOKEY[mid] == sig and AUTOT[mid] ~= nil and now() - AUTOT[mid] < 5 then return false end
    AUTOKEY[mid], AUTOT[mid] = sig, now()
    local pickNow = tostring(plan.pick)
    local pickChanged = AUTOPICK[mid] ~= nil and AUTOPICK[mid] ~= pickNow
    AUTOPICK[mid] = pickNow
    if plan.note ~= nil and plan.pick > 0 then
        once('wsnote' .. mid .. tostring(plan.pick) .. plan.note, string.format('%s: her weapon skill pick is not usable now (%s), she uses Auto (%s) until it is',
            nameOf(mob), plan.note, tostring(plan.name)))
    end

    if plan.id == nil then return false end
    local cur = WSNARROW[mid]
    if pickChanged then cur = nil end          -- she was just given another pick (or Auto): decide again
    -- the pair line holds her half of a chain (Shadowstitch, Tachi: Hobaku for Fragmentation): Auto does not take it back
    if plan.auto and cur ~= nil and cur == lvar(mob, 'GOWN_PAIRWS') then return false end
    if plan.auto then
        -- Auto: a row's own ladder choice stays while it is a usable damage weapon skill (the rows choose WHEN); else the best one
        if cur ~= nil then
            for _, e in ipairs(plan.list) do
                if e.id == cur and (e.util == nil or (e.util == 'mp' and plan.mpOk)) and not (H.noAoe(mob) and e.aoe) then return false end
            end
        end
    elseif cur == plan.id then
        return false
    end

    if host.wsSelect(mob, plan.id) ~= true then
        once('wsautosel' .. mid, string.format('%s: the weapon skill selection (%s) was refused, she keeps all her weapon skills', nameOf(mob), tostring(plan.name)))
        return false
    end

    WSNARROW[mid] = plan.id
    say(string.format('%s weapon skill: %s%s (the trust AI uses it at TP)', nameOf(mob), tostring(plan.name), plan.auto and ' (auto, best damage)' or ' (her pick)'))
    return true
end

-- narrow the trust AI to her best non-area weapon skill when her current choice is "all" or an area one; re-read at most every 10 s
function H.noAoeApply(mob)
    if not host.wsAvailable() then return false end
    if WP ~= nil then       -- the pick list decides (best damage weapon skill that is not an area one, or her pick); GOWN_NOAOESEL lets the release give them back
        mob:setLocalVar('GOWN_NOAOESEL', 1)
        return H.wsAutoApply(mob)
    end
    local mid = mob:getID()
    if NOAOET[mid] ~= nil and now() - NOAOET[mid] < 10 then return false end
    NOAOET[mid] = now()
    local list = host.wsList(mob)
    if list == nil then NOAOET[mid] = nil return false end
    local hasAoe, best, bestLv = false, nil, -1
    for _, e in pairs(list) do
        local id = try(function() return tonumber(e.id) end)
        if id ~= nil then
            if H.wsIsAoe(id) then
                hasAoe = true
            else
                local d = WSD ~= nil and WSD.skills[id] or nil
                local lv = d ~= nil and d.level or 0
                if lv > bestLv then best, bestLv = id, lv end
            end
        end
    end

    local cur = WSNARROW[mid]
    if cur ~= nil and not H.wsIsAoe(cur) then return false end          -- already on a non-area weapon skill
    if not hasAoe and cur == nil then return false end                   -- nothing to avoid
    if best == nil then
        once('noaoeall' .. mid, string.format('%s: every weapon skill she has is an area one, the no-area line cannot narrow her', nameOf(mob)))
        return false
    end

    if host.wsSelect(mob, best) ~= true then
        once('noaoesel' .. mid, string.format('%s: the weapon skill selection was refused, she keeps all her weapon skills', nameOf(mob)))
        return false
    end

    WSNARROW[mid] = best
    mob:setLocalVar('GOWN_NOAOESEL', 1)
    local nm = WSD ~= nil and WSD.skills[best] and WSD.skills[best].name or tostring(best)
    say(string.format('%s: no area weapon skills, the trust AI uses %s', nameOf(mob), nm))
    return true
end

-- the line's run: switch it on for this tick and narrow
function H.noAoeOn(mob)
    mob:setLocalVar('GOWN_NOAOE', now())
    return H.noAoeApply(mob)
end

-- the line went off (or the mate stopped): she gets all her weapon skills back
function H.noAoeRelease(mob)
    if try(function() return mob:getLocalVar('GOWN_NOAOESEL') end) == 1 and not H.noAoe(mob) then H.wsRestore(mob) end
end

-- THE ENGINE HOLD (the stock trust controller's own hook, trust_controller.cpp; tools/engine/trust_ai/README.md). The trust AI engages the master's foe
-- and fires weapon skills at TP by itself, before any row runs; no Lua call stops it (real engine, round 3: setMobAbilityEnabled(false) and the CLOSER TP
-- trigger held nothing). The stock controller reads two local vars on the mate, and Gambits writes ONLY these two:
--   TRUST_HOLD      bit 1 = the stock engage is held, bit 2 = the stock weapon skills (and the 3000 TP release) are held
--   TRUST_HOLD_SEQ  a counter raised on every renewal. The C++ honors the hold only while the counter keeps moving and lets go 3 s after the
--                   last renewal, so a stop, a reload, `!gown stop` or a crash never leaves a mate frozen.
-- Gambits no longer writes GOWN_GATE / GOWN_GATE_SEQ (the names of the retired patched build, tools/engine/trust_ai/engine_trustai.patch): the v0.3.10
-- engine ignores them. UNVERIFIED here: that the shipped v0.3.10 trust_controller.cpp reads TRUST_HOLD (the source is not in this repo; the dev-team hook
-- is recorded in tools/nobreak/retired_patches.json and TOUCH_POINTS.md); an engine run owes the proof (conf_gate_ctl).
-- Only a mate Gambits owns, only while one of her own VISIBLE lines says "not yet" (the Engage and Weapon skill lines that wait for the tank,
-- or a hold line). Never the human player (a PC has no trust AI and is refused here), never the tank. Without the hook the vars are ignored
-- and nothing breaks: the lines simply cannot hold the stock AI, as before.
-- A hold that nothing lifts runs out (H.GATE.CAP, seconds): an opening engage hold after 20 s, a weapon skill hold after 60 s, so a party with
-- no tank, or a tank that died, never leaves a mate idle forever. It comes back only after the line has passed once (the episode is over).
-- GOWN_GATE1T / GOWN_GATE2T are Gambits' own cap clocks (nothing in the engine reads them).
H.GATE = { ENGAGE = 1, WS = 2, CAP = { [1] = 20, [2] = 60 } }
local GATE_BITS = { 1, 2 }
H.GATE.ENGINE_VARS = { 'TRUST_HOLD_ENGINE' }
local function engineHold(mob, bits)
    if bits ~= 0 then
        mob:setLocalVar('TRUST_HOLD', bits)
        mob:setLocalVar('TRUST_HOLD_SEQ', mob:getLocalVar('TRUST_HOLD_SEQ') % 1000000 + 1)
    elseif mob:getLocalVar('TRUST_HOLD') ~= 0 then
        -- a clear writes the mask 0 AND a fresh counter value: the engine (trust_hold.h State::Active) lets go the moment the mask has no bit, and
        -- a counter that moved is a renewal it has seen, so the clear can never read as a stale hold
        mob:setLocalVar('TRUST_HOLD', 0)
        mob:setLocalVar('TRUST_HOLD_SEQ', mob:getLocalVar('TRUST_HOLD_SEQ') % 1000000 + 1)
    end
end

-- 'built_in' when this engine build honors the hold (either marker on the mate), else 'not_seen'
function H.gateEngine(mob)
    for _, k in ipairs(H.GATE.ENGINE_VARS) do
        if try(function() return mob:getLocalVar(k) end) == 1 then return 'built_in' end
    end

    return 'not_seen'
end

-- armed = true (no fight yet): the holds are written but their 20 s / 60 s clocks do not start; they start with the fight
function H.gateSet(mob, want, armed)
    if H.isPC(mob) then return H.blocked(mob, 'gate') end
    local t, bits = now(), 0
    for _, b in ipairs(GATE_BITS) do
        local key = 'GOWN_GATE' .. b .. 'T'
        if math.floor(want / b) % 2 == 1 then
            local t0 = mob:getLocalVar(key)
            if t0 == 0 and not armed then t0 = t mob:setLocalVar(key, t0) end
            if armed or t - t0 < H.GATE.CAP[b] then
                bits = bits + b
            else
                once('gatecap' .. b .. mob:getID(), string.format('%s: the %s hold ran out after %d s (the tank never held the foe): the stock trust AI runs her until the line passes once',
                    nameOf(mob), b == 1 and 'engage' or 'weapon skill', H.GATE.CAP[b]))
            end
        elseif mob:getLocalVar(key) ~= 0 then
            mob:setLocalVar(key, 0)
            onceSeen['gatecap' .. b .. mob:getID()] = nil
        end
    end

    engineHold(mob, bits)      -- the one writer of the stock hold: TRUST_HOLD / TRUST_HOLD_SEQ

    return bits ~= 0
end

-- every hold off, every episode over (the fight ended, she was stopped, released or put on hold)
function H.gateClear(mob)
    engineHold(mob, 0)
    for _, k in ipairs({ 'GOWN_GATE1T', 'GOWN_GATE2T' }) do
        if mob:getLocalVar(k) ~= 0 then mob:setLocalVar(k, 0) end
    end

    for _, b in ipairs(GATE_BITS) do onceSeen['gatecap' .. b .. mob:getID()] = nil end
end

-- hold weapon skills (the stock trust AI's, at TP): on = true holds them until a later call (or a stop, or the fight's end) lets go. Real with the
-- engine patch: returns true when a hold is set, false when it was already as asked. The hold lines keep their own timing; this is the manual one.
function H.holdWs(mob, on)
    if H.isPC(mob) then return H.blocked(mob, 'holdWs') end
    local held = mob:getLocalVar('GOWN_WSHELD') == 1
    if on == held then return false end
    mob:setLocalVar('GOWN_WSHELD', on and 1 or 0)
    if on then
        H.gateSet(mob, 2 + (mob:getLocalVar('TRUST_HOLD') % 2))
    else
        H.gateSet(mob, mob:getLocalVar('TRUST_HOLD') % 2)
    end

    return on
end

-----------------------------------
-- OWN MOVEMENT (Lua only, no engine change). A mate Gambits runs (owner 1) is silent for the stock trust controller: SQUAD_IDLE = 1 stops its follow, engage,
-- camp ring, flank and position code (trust_controller.cpp), and the Gambits ACTION does the movement and the act itself. This block is the shared ground
-- of those actions:
--   OM.owned(mob)       a mate that Gambits runs (owner 1); never the human player
--   OM.hygiene(mob)     once a tick for an owned mate: SQUAD_POSITION = 0, SQUAD_RESTFIGHT = 0, SQUAD_REST_FIGHT_ON = 0 (written only when different)
--   OM.heldFor(mob, foe)  whole seconds the foe's own target has been the tank (the party's tank, else the master), 0 when it is not
--   OM.gateBits(mob, foe) the TRUST_HOLD bits an owned mate needs now: engage (1) while she is not engaged and the tank has held the foe under HOLD_SECS, weapon
--                         skills (2) in the same window while the tank is run (H.wsWaitsForTank). 0 for a tank mate and for a mate that is not owned.
--   OM.wsClosed(mob, foe) true while an owned mate's weapon skill must wait for the tank
-- The holds are written through H.gateSet (one writer of TRUST_HOLD / TRUST_HOLD_SEQ), which renews the counter each second and lets go after a cap.
-----------------------------------
local OM = { HOLD_SECS = 3, STAMP = 'GOWN_OMT0' }
H.OM = OM
local OWN_VARS = { SQUAD_POSITION = 0, SQUAD_RESTFIGHT = 0, SQUAD_REST_FIGHT_ON = 0 }

function OM.owned(mob)
    if mob == nil or H.isPC(mob) then return false end
    local yes = try(function() return host.isOwnedByGambits(mob) end)
    if yes ~= true then return false end
    -- a stopped mate, or one with no Rule Set loaded (GOWN_IDLE_<slot> on her master), runs no row: the stock controller runs her (follow), so she is not "run" now
    local master, key = try(function() return mob:getMaster() end), try(function() return host.keyOf(mob) end)
    if master ~= nil and key ~= nil and (try(function() return master:getCharVar('GOWN_IDLE_' .. tostring(key)) end) or 0) ~= 0 then return false end
    return true
end

-- give the stock controller back to a mate that stopped being run (stop, hold, release): SQUAD_IDLE goes back to 0 when we put it there
function OM.release(mob)
    if mob == nil or H.isPC(mob) then return false end
    local on = try(function() return mob:getLocalVar('SQUAD_IDLE') end) == 1
    -- (0.1.5, live 12/16) the mark comes off only when the release really happens or there is no idle left to mark: a holder that keeps the idle must not lose it
    if on and (mob:getLocalVar('SQUAD_BW_IDLE') == 1 or mob:getLocalVar('SQUAD_ACT_OFF') == 1) then return false end   -- the bard walk's or Actions OFF's own idle
    if on then
        -- the player's !idle on holds the idle of a mate Squads runs. A mate Revamped runs is skipped by squad_idle.lua (ADDON_OWNED), so there it holds nothing
        local master = try(function() return mob:getMaster() end)
        if not OM.owned(mob) and master ~= nil and (try(function() return master:getCharVar('SQUAD_IDLE_ALL') end) or 0) == 1 then return false end
    end
    if mob:getLocalVar('GOWN_OMIDLE') ~= 0 then mob:setLocalVar('GOWN_OMIDLE', 0) end
    if not on then return false end
    mob:setLocalVar('SQUAD_IDLE', 0)
    return true
end

-- the hand-back to Squads (Stop, Release, the login migration of an old Ready save): SQUAD_IDLE goes back to 0 only when Revamped itself set it (GOWN_OMIDLE, or
-- the KO line's SQUAD_KO_IDLE mark) and nobody else holds it: the master's !idle on (SQUAD_IDLE_ALL), the bard walk (SQUAD_BW_IDLE) and Actions OFF (SQUAD_ACT_OFF)
-- keep it. Our marks come off either way: after the hand-back the idle, if any is left, is not ours.
function OM.handback(mob)
    if mob == nil or H.isPC(mob) then return false end
    local ours = try(function() return mob:getLocalVar('GOWN_OMIDLE') end) == 1 or (tonumber(try(function() return mob:getLocalVar('SQUAD_KO_IDLE') end)) or 0) ~= 0
    if mob:getLocalVar('GOWN_OMIDLE') ~= 0 then mob:setLocalVar('GOWN_OMIDLE', 0) end
    if (tonumber(try(function() return mob:getLocalVar('SQUAD_KO_IDLE') end)) or 0) ~= 0 then
        mob:setLocalVar('SQUAD_KO_IDLE', 0)
        mob:setLocalVar('SQUAD_KO_IDLE_MD', 0)
    end
    if not ours then return false end
    if try(function() return mob:getLocalVar('SQUAD_IDLE') end) ~= 1 then return false end
    if mob:getLocalVar('SQUAD_BW_IDLE') == 1 or mob:getLocalVar('SQUAD_ACT_OFF') == 1 then return false end
    local master = try(function() return mob:getMaster() end)
    -- (the player's !idle on holds only a mate Revamped does not run: after a Stop or a Release she is not run, squad_idle.lua parks her again)
    if not OM.owned(mob) and master ~= nil and (try(function() return master:getCharVar('SQUAD_IDLE_ALL') end) or 0) == 1 then return false end
    mob:setLocalVar('SQUAD_IDLE', 0)
    return true
end

-- SQUAD_IDLE is held only on the ticks a Gambits action walks her (H.walkTo, the SATA step): the stock controller would path her back to its own spot against the
-- walk. Every other tick it is released (OM.settle, at the top of her tick) so the stock follow, spacing and positioning run. GOWN_OMIDLE marks that WE set it.
function OM.hold(mob)
    if not OM.owned(mob) then return false end
    local camp, pull = host.campState(mob)
    if camp ~= 0 or pull ~= 0 then return false end
    -- under SQUAD_IDLE a mate that is engaged lets go the moment her MASTER is not engaged: with the master out of the fight the stock controller keeps her
    if try(function() return mob:getMaster():isEngaged() end) ~= true then return false end
    -- (Crawlers' Nest 12/08: mates "walking" in hops and never arriving) only the trust controller follows a path, and SQUAD_IDLE switches it off. A mate that
    -- is fighting and held by a stand line (hold(): NO_MOVE or the far ring, so the controller does not re-aim her) keeps the controller, which runs her along
    -- our path. A mate that is not fighting still takes the idle: the roam tick would walk her after the player.
    if mob:getLocalVar('GOWN_HELD') == 1 and try(function() return mob:isEngaged() end) == true then
        OM.settle(mob)
        return false
    end
    if try(function() return mob:getLocalVar('SQUAD_IDLE') end) == 1 then return true end   -- already held (ours or another owner's)
    mob:setLocalVar('SQUAD_IDLE', 1)
    mob:setLocalVar('GOWN_OMIDLE', 1)
    return true
end

-- top of her tick: let go of the idle this module set last tick (a walk that still goes on takes it again within the same tick)
function OM.settle(mob)
    if mob == nil or H.isPC(mob) then return false end
    if mob:getLocalVar('GOWN_OMIDLE') ~= 1 then return false end
    if H.stationed(mob) then return false end
    return OM.release(mob)
end

-- (live 12/10: two mages "keep moving, they are not staying still") the walk to the caster line was dropped on every tick where she cast instead, the stock follow
-- dragged her back to the master, and the row walked her out again. A mage who has taken her place keeps the hold while the master fights; it lapses STATION_SECS
-- after the caster line row last placed her.
H.STATION_SECS = 20
function H.station(mob, line)
    if tostring(line.move) ~= 'stand_backline_line' or not H.nonMelee(mob) then return false end
    mob:setLocalVar('GOWN_STATION', os.time())
    return true
end

function H.stationed(mob)
    local at = mob:getLocalVar('GOWN_STATION')
    if at == 0 or os.time() - at > H.STATION_SECS then return false end
    -- (12/10 night) Squads' camp and its pull run on the stock controller (OM.hold refuses them too): a camp set or a pull started mid-fight lets her go at once,
    -- not up to STATION_SECS later (a pulling mage stood frozen under the idle meanwhile)
    local okC, camp, pull = pcall(function() return host.campState(mob) end)
    if okC and ((camp or 0) ~= 0 or (pull or 0) ~= 0) then return false end
    return try(function() return mob:getMaster():isEngaged() end) == true
end

-- A tag means that Gambits issued a movement request since the last sample.
-- Continued motion, including a later step on our own path, may have no new tag.
H.LASTPOSE = {}
function H.resetMoveTrace(id)
    H.LASTPOSE[id] = nil
    if GOWN_MOVER ~= nil then GOWN_MOVER[id] = nil end
end

function H.mover(mob, tag)
    if rawget(_G, 'GOWN_MOVETRACE') == false then return end
    local id = try(function() return mob:getID() end)
    if id == nil then return end
    GOWN_MOVER = GOWN_MOVER or {}
    local last = H.LASTPOSE[id]
    if last and GOWN_MOVER[id] and GOWN_MOVER[id] ~= tag then last.mixed = true end
    GOWN_MOVER[id] = tag
end

-- Windows are (start, start + 60]. Count each observed interval by its end time.
-- Gaps over the engine's three-second watchdog and identity changes start a new track.
function H.moveMinute(id, track)
    print(string.format('[gown-mover] minute body=%s mate=%s start=%s samples=%d tagged=%d untagged=%d mixed_tags=%d path_samples=%d',
        tostring(id), tostring(track.mate), tostring(track.start), track.samples,
        track.tagged, track.untagged, track.mixedTags, track.pathSamples))
    track.start = track.start + 60
    track.samples, track.tagged, track.untagged, track.mixedTags, track.pathSamples = 0, 0, 0, 0, 0
end

function H.moveTrace(mob)
    local id = mob:getID()
    if rawget(_G, 'GOWN_MOVETRACE') == false then return H.resetMoveTrace(id) end
    local p, zone = mob:getPos(), H.zoneOf(mob)
    local zid = try(function() return mob:getZoneID() end)
    local owner = try(function() return mob:getMaster():getID() end)
    local mate = try(function() return mob:getLocalVar('SQUAD_ID') end)
    local job = try(function() return mob:getMainJob() end)
    local live = try(function() return mob:getLocalVar('GOWN_LIVE') end)
    if not p or not p.y or not zid or not owner or not mate or not job then return H.resetMoveTrace(id) end
    local at = os.time()
    local last = H.LASTPOSE[id]
    if not last or last.zone ~= zid or last.owner ~= owner or last.mate ~= mate or last.job ~= job
        or (last.live == 1 and live ~= 1) or at < last.at or at - last.at > 3 then
        H.resetMoveTrace(id)
        H.LASTPOSE[id] = { x = p.x, y = p.y, z = p.z, zone = zid, mate = mate, job = job, owner = owner,
            at = at, start = at, live = live, samples = 0, tagged = 0, untagged = 0, mixedTags = 0, pathSamples = 0 }
        return
    end
    if at == last.at then return end -- coalesce callbacks in one clock second, including pending tags
    local tag = GOWN_MOVER ~= nil and GOWN_MOVER[id] or nil
    if GOWN_MOVER ~= nil then GOWN_MOVER[id] = nil end
    if at > last.start + 60 then H.moveMinute(id, last) end
    local before = { x = last.x, y = last.y, z = last.z }
    local mixed = last.mixed
    last.x, last.y, last.z, last.at, last.live, last.mixed = p.x, p.y, p.z, at, live, nil
    last.samples = last.samples + 1
    local moved = flat(before, p) >= 0.3 or math.abs(p.y - before.y) >= 0.3
    if moved then
        if tag then last.tagged = last.tagged + 1 else last.untagged = last.untagged + 1 end
        if mixed then last.mixedTags = last.mixedTags + 1 end
        if try(function() return mob:isFollowingPath() end) == true then last.pathSamples = last.pathSamples + 1 end
    end
    if at == last.start + 60 then H.moveMinute(id, last) end
    if not moved then return end
    local c = H.meshPoint(zone, p)
    local under = (c ~= nil and flat(c, p) <= 1) and string.format('%+.1f', p.y - c.y) or (c ~= nil and 'off_map' or '?')
    local open = H.lowClear(zone, before, p)
    print(string.format('[gown-mover] %s by=%s from=(%.1f,%.1f,%.1f) to=(%.1f,%.1f,%.1f) under_ground=%s through=%s idle=%s engaged=%s',
        mob:getName(), tag or 'untagged', before.x, before.y, before.z, p.x, p.y, p.z, under,
        open == false and 'yes' or (open and 'no' or '?'), tostring(try(function() return mob:getLocalVar('SQUAD_IDLE') end)),
        tostring(try(function() return mob:isEngaged() end))))
end

-- the recovery. Cut off = no straight line on the walking map to her owner AND (another level, or no route, or off the map). A mate that is
-- cut off for `after` seconds, gets no closer and has hardly moved is put on the owner's own spot (ground he stands on). Open ground never counts:
-- the straight line is open there. The owner is only read, never moved. Not at a camp or on a pull.
H.RESCUE = { after = 8, level = 2.5, near = 3, closer = 1.5, still = 6 }
H.CUT = {}
function H.cutOff(mob, zone, p, o)
    local NG = xi ~= nil and xi.navguard or nil
    if NG == nil or NG.segClear == nil or NG.segClear(zone, o, p) ~= false then return nil end
    if math.abs(p.y - o.y) > H.RESCUE.level then return 'on another level' end
    if try(function() return zone:canReach(p, o) end) == false then return 'no route' end
    if H.groundAt(zone, p.x, p.y, p.z) == false then
        local c = H.meshPoint(zone, p)
        if c == nil or flat(c, p) > 1 then return 'off the walking map' end
    end
    return nil
end
function H.rescue(mob)
    if H.isPC(mob) then return false end
    local id = mob:getID()
    local master = try(function() return mob:getMaster() end)
    local zone = H.zoneOf(mob)
    local camp, pull = host.campState(mob)
    if master == nil or zone == nil or (camp or 0) ~= 0 or (pull or 0) ~= 0
        or try(function() return master:getZoneID() == mob:getZoneID() end) ~= true
        or try(function() return mob:isAlive() and master:isAlive() end) ~= true
        or (try(function() return master:getCharVar('SQUAD_IDLE_ALL') end) == 1 and not OM.owned(mob)) then      -- !idle on parks a mate Squads runs; squad_idle.lua skips one Revamped runs (she follows, so she may be cut off)
        H.CUT[id] = nil
        return false
    end
    local p, o = mob:getPos(), master:getPos()
    if p == nil or o == nil or p.y == nil or o.y == nil then return false end
    local gap = flat(p, o)
    local why = (gap > H.RESCUE.near or math.abs(p.y - o.y) > H.RESCUE.level) and H.cutOff(mob, zone, p, o) or nil
    local tnow, C = os.time(), H.CUT[id]
    if why == nil then H.CUT[id] = nil return false end
    if C == nil or tnow - C.seen > 3 or gap < C.gap - H.RESCUE.closer or flat(p, C) > H.RESCUE.still then
        H.CUT[id] = { t = tnow, seen = tnow, gap = gap, x = p.x, z = p.z }
        return false
    end
    C.seen = tnow
    if tnow - C.t < H.RESCUE.after or (H.inFlight ~= nil and H.inFlight(mob)) then return false end
    H.CUT[id] = nil
    pcall(function() mob:clearPath() end)
    mob:setLocalVar('GOWN_PATHING', 0)
    mob:setLocalVar('GOWN_HAS', 0)
    mob:setPos(o.x, o.y, o.z, o.rot or 0)
    H.mover(mob, 'gambits recovery')
    print(string.format('[gown] %s was cut off from her owner (%s) at (%.1f,%.1f,%.1f) for %d s: brought to (%.1f,%.1f,%.1f)',
        mob:getName(), why, p.x, p.y, p.z, H.RESCUE.after, o.x, o.y, o.z))
    return true
end

-- returns the number of variables it had to change
function OM.hygiene(mob, inFight)
    if not OM.owned(mob) then
        if host.isOwnedByGambits ~= nil and H.ownedMark(mob) then OM.release(mob) end
        return 0
    end
    H.wsNowEnd(mob)
    -- Squads' camp and its pull run on the stock controller (the run-out, the hold): the mate is Squads' for that stretch, nothing is written
    local camp, pull = host.campState(mob)
    if camp ~= 0 or pull ~= 0 then return 0 end
    -- trust_controller.cpp: under SQUAD_IDLE a mate that is engaged lets go the moment her MASTER is not engaged. A party fought by a mate tank while the master
    -- stands by would have every owned mate disengage each tick, so then the stock controller keeps her (SQUAD_IDLE 0, as before) until the master fights or the fight ends.
    if inFight == true and try(function() return mob:getMaster():isEngaged() end) ~= true then
        OM.release(mob)
        return 0
    end

    local n = 0
    for k, v in pairs(OWN_VARS) do
        if try(function() return mob:getLocalVar(k) end) ~= v then
            mob:setLocalVar(k, v)
            n = n + 1
        end
    end

    return n
end

local function omId(e) return e ~= nil and try(function() return e:getID() end) or nil end

function OM.tankOf(mob)
    return H.tankOf(mob) or try(function() return mob:getMaster() end)
end

function OM.heldFor(mob, foe)
    local tank = OM.tankOf(mob)
    local t = foe ~= nil and try(function() return foe:getTarget() end) or nil
    -- (live 12/14) a foe that fights nobody (a training dummy: no target) never gives the tank a hold, so the weapon skills waited a minute. After three hold
    -- times without a target, while the player is engaged on it, it counts as held. A real mob takes a target at once and keeps the normal rule.
    if foe ~= nil and t == nil and try(function() return mob:getMaster():isEngaged() end) == true then
        local s0 = mob:getLocalVar('GOWN_IDLE0M')
        if s0 == 0 then s0 = now() mob:setLocalVar('GOWN_IDLE0M', s0) end
        return (now() - s0 >= OM.HOLD_SECS * 3) and OM.HOLD_SECS or 0
    end
    if mob:getLocalVar('GOWN_IDLE0M') ~= 0 then mob:setLocalVar('GOWN_IDLE0M', 0) end
    if tank == nil or t == nil or omId(t) == nil or omId(t) ~= omId(tank) then
        if mob:getLocalVar(OM.STAMP) ~= 0 then mob:setLocalVar(OM.STAMP, 0) end
        return 0
    end

    local since = mob:getLocalVar(OM.STAMP)
    if since == 0 then since = now() mob:setLocalVar(OM.STAMP, since) end
    return now() - since
end

function OM.gateBits(mob, foe)
    if not OM.owned(mob) or H.isTank(mob) then return 0 end
    local sata = now() - mob:getLocalVar('GOWN_OMSATA') <= OM.SATA_WSHOLD and mob:getLocalVar('GOWN_OMSATA') ~= 0
    -- (live 12/14) no wait for a tank nobody runs (H.wsWaitsForTank); heldFor still runs first so its clock stays true to the fight
    if OM.heldFor(mob, foe) >= OM.HOLD_SECS or not H.wsWaitsForTank(mob) or H.closing(mob, foe) then return sata and H.GATE.WS or 0 end
    -- weapon skills only: the stock engage is already silent for an owned mate (SQUAD_IDLE 1) and her own engage row waits for hate_stable; holding bit 1 too
    -- changed nothing but the rows' evaluator view of her
    return H.GATE.WS
end

function OM.wsClosed(mob, foe)
    return OM.gateBits(mob, foe) >= H.GATE.WS and math.floor(OM.gateBits(mob, foe) / H.GATE.WS) % 2 == 1
end

-----------------------------------
-- SNEAK / TRICK ATTACK with its own walk. The stock thief walk (squadThiefTick, SQUAD_FLANK) is silent for an owned mate (SQUAD_IDLE 1), so the action
-- walks itself, then acts:
--   Sneak Attack  stand straight behind the foe (OM.SA_YALMS from it on its rear axis), wait for mob:isBehind(foe) and a distance under 4, then use it.
--   Trick Attack  stand OM.TA_YALMS (0.7) behind the TANK on the line foe -> tank (trust_controller.cpp 614-650: valid while the tank is 0.5 to 3.5 yalms
--                 from the foe), then use it when she is within 1 yalm of that spot and the foe is within 4.
--   Refused       when she holds the foe's hate (her own target is the foe's target) or there is no tank or foe: nothing is walked or used.
-- OM.sataStep returns 'refuse', 'walk' (a path was issued or is running) or 'ready' (use the ability now). While it walks, her weapon skills are held
-- (OM.gateBits adds bit 2 for OM.SATA_WSHOLD seconds after the last step) so the stock weapon skill cannot go off mid-sequence.
-----------------------------------
OM.SA_YALMS, OM.TA_YALMS, OM.SATA_WSHOLD = 2.0, 0.7, 2
OM.TA_MIN, OM.TA_MAX = 0.5, 3.5

local function posOf(e)
    local p = try(function() return e:getPos() end)
    if type(p) ~= 'table' then return nil end
    return { x = p.x or 0, y = p.y or 0, z = p.z or 0, rot = p.rot or 0 }
end

-- the spot straight behind a foe on its rear axis (rotation is 0..255, 256 a full turn; the world axes are the stand code's: x + cos, z - sin)
function OM.behindSpot(fp, yalms)
    local r = 2 * math.pi * ((fp.rot + 128) % 256) / 256
    return { x = fp.x + yalms * math.cos(r), y = fp.y, z = fp.z - yalms * math.sin(r) }
end

-- nil when the tank is not between 0.5 and 3.5 yalms from the foe (the line foe -> tank has no meaning then)
-- `extra`: the foe's hitbox radius (coverage finding: a big foe keeps the tank more than 3.5 yalms from its centre, and the row refused silently for ever)
function OM.trickSpot(fp, tp, extra)
    local dx, dz = tp.x - fp.x, tp.z - fp.z
    local apart = math.sqrt(dx * dx + dz * dz)
    if apart <= OM.TA_MIN or apart >= OM.TA_MAX + (extra or 0) then return nil end
    local k = OM.TA_YALMS / apart
    return { x = tp.x + dx * k, y = tp.y, z = tp.z + dz * k }
end

local function dist2(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2) end

function OM.sataStep(mob, kind, foe, tank)
    if not OM.owned(mob) or foe == nil or tank == nil or omId(tank) == omId(mob) then return 'refuse' end
    local ft = try(function() return foe:getTarget() end)
    if omId(ft) == omId(mob) then return 'refuse', 'she holds the foe' end
    local fp, tp, mp = posOf(foe), posOf(tank), posOf(mob)
    if fp == nil or tp == nil or mp == nil then return 'refuse' end
    local spot, ready
    if kind == 'sa' then
        spot = OM.behindSpot(fp, OM.SA_YALMS)
        ready = try(function() return mob:isBehind(foe) end) == true and (try(function() return mob:checkDistance(foe) end) or 99) < 4
    else
        local okR, RR = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_rows')
        local hb = okR and type(RR) == 'table' and RR.hitbox ~= nil and (try(function() return RR.hitbox(foe) end) or 0) or 0
        spot = OM.trickSpot(fp, tp, hb)
        if spot == nil then return 'refuse', 'the tank is not at the foe' end
        ready = dist2(mp, spot) <= 1.0 and (try(function() return mob:checkDistance(foe) end) or 99) <= 4
    end

    if ready then
        if mob:getLocalVar('GOWN_OMSATA_HELD') == 1 then mob:setLocalVar('GOWN_OMSATA_HELD', 0) H.hold(mob, false) end
        mob:setLocalVar('GOWN_OMSATA', 0)           -- in place: the hold ends, her weapon skill follows the ability
        if mob:getLocalVar('GOWN_PATHING') == 1 then H.clearOwnPath(mob) end
        return 'ready'
    end

    mob:setLocalVar('GOWN_OMSATA', now())          -- the weapon skill hold runs while she walks to the spot
    -- a fighting mate must be held before the walk, else OM.hold takes SQUAD_IDLE and the controller that follows the path is off
    if mob:getLocalVar('GOWN_HELD') ~= 1 and try(function() return mob:isEngaged() end) == true then
        H.hold(mob, true, foe, spot)
        mob:setLocalVar('GOWN_OMSATA_HELD', 1)
    end
    -- one path per goal: a new one only when the spot moved 1.5 yalms or nothing runs (xi.navguard keeps a path whose goal moved less)
    local last = mob:getLocalVar('GOWN_OMSATA_X')
    local lx, lz = mob:getLocalVar('GOWN_OMSATA_X') / 100 - 10000, mob:getLocalVar('GOWN_OMSATA_Z') / 100 - 10000
    local moved = last == 0 or dist2({ x = lx, z = lz }, spot) > 1.5
    local running = try(function() return mob:isFollowingPath() end) == true
    if moved or not running then
        H.walkTo(mob, spot.x, spot.y, spot.z)
        mob:setLocalVar('GOWN_OMSATA_X', math.floor((spot.x + 10000) * 100))
        mob:setLocalVar('GOWN_OMSATA_Z', math.floor((spot.z + 10000) * 100))
        mob:setLocalVar('GOWN_PATHING', 1)
    end

    return 'walk'
end

-- hateState(mob[, foe]) -> { safe, reason }. Safe = stable tank hate: tank engaged, the foe on the tank, no recent direct hit on me,
-- the foe not coming at me, my hate (getEnmityList, else getCE/getVE) clearly under the tank's. Splash/AoE does not count: only the
-- foe's own target is a direct hit.
H.HATE = { calm = 6, ratio = 0.8, approach = 1.0 }
local function hateOf(foe, e)
    if foe == nil or e == nil then return nil end
    -- (guard) getEnmityList / getCE / getVE are mob-only calls: a PC, trust, pet or NPC "foe" is never asked
    local fk = kindOf(foe)
    if fk == 'pc' or fk == 'trust' or fk == 'pet' or fk == 'npc' or fk == 'fellow' then
        guardBlock(nil, 'hate read', 'enmity', foe, 'foe_' .. fk)
        return nil
    end

    local okL, list = pcall(function() return foe:getEnmityList() end)
    if okL and type(list) == 'table' then
        for _, x in pairs(list) do
            local okE, ent = pcall(function() return x.entity end)
            if okE and ent ~= nil and try(function() return ent:getID() end) == e:getID() then
                return (tonumber(x.ce) or 0) + (tonumber(x.ve) or 0)
            end
        end

        return 0
    end

    local ce = try(function() return foe:getCE(e) end)
    local ve = try(function() return foe:getVE(e) end)
    if ce == nil and ve == nil then return nil end
    return (ce or 0) + (ve or 0)
end
H.hateOf = hateOf

local hateNow
function H.hateState(mob, foe)
    if foe == nil then
        local master = mob:getMaster()
        foe = master ~= nil and try(function() return master:getTarget() end) or nil
    end

    -- once per tick per mate: the shared rows and the job rows see the same answer
    local st = H.current[mob:getID()]
    local ctx = st and st.ctx
    if ctx ~= nil and ctx.now == now() and ctx.hate ~= nil and ctx.hateFoe == foe then return ctx.hate end
    local hs = hateNow(mob, foe)
    if ctx ~= nil and ctx.now == now() then ctx.hate, ctx.hateFoe = hs, foe end
    return hs
end

hateNow = function(mob, foe)
    if foe == nil then return { safe = false, reason = 'no foe' } end
    local t = now()
    local tgt = try(function() return foe:getTarget() end)
    local onMe = tgt ~= nil and tgt == mob or (tgt ~= nil and try(function() return tgt:getID() end) == mob:getID())
    if onMe then mob:setLocalVar('GOWN_HITT', t) end
    -- distance trend (foe coming at me): kept per mate, in tenths of a yalm
    local d = try(function() return mob:checkDistance(foe) end)
    local prev = mob:getLocalVar('GOWN_FD')
    if d ~= nil then mob:setLocalVar('GOWN_FD', math.floor(d * 10) + 1) end
    if onMe then return { safe = false, reason = 'foe targets me' } end
    local hitT = mob:getLocalVar('GOWN_HITT')
    if hitT ~= 0 and t - hitT < H.HATE.calm then return { safe = false, reason = 'hit recently' } end
    local tank = H.tankOf(mob)
    if tank == nil then
        return { safe = true, reason = 'no tank in the party; the foe is not on me' }
    end

    if not (try(function() return tank:isEngaged() end)) then return { safe = false, reason = 'tank not engaged' } end
    local onTank = tgt ~= nil and (tgt == tank or try(function() return tgt:getID() end) == tank:getID())
    if not onTank then return { safe = false, reason = 'foe not on the tank' } end
    local mine, theirs = hateOf(foe, mob), hateOf(foe, tank)
    if mine ~= nil and theirs ~= nil then
        if theirs <= 0 and mine > 0 then return { safe = false, reason = 'my hate is over the tank' } end
        if theirs > 0 and mine >= theirs * H.HATE.ratio then return { safe = false, reason = 'my hate near the tank' } end
    end

    if d ~= nil and prev ~= 0 and (prev - 1) / 10 - d >= H.HATE.approach then
        local td = try(function() return tank:checkDistance(foe) end)
        if td ~= nil and td > 3 then return { safe = false, reason = 'foe coming at me' } end
    end

    return { safe = true, reason = 'tank holds hate' }
end

-- movement primitives (U1): holdPos stops/gives back her own following; goal walks to a named goal. Mates only, never the player.
function H.holdPos(mob, on)
    if H.isPC(mob) then return H.blocked(mob, 'holdPos') end
    if try(function() return mob:getObjType() end) ~= (xi.objType and xi.objType.TRUST) then return false end
    hold(mob, on)
end

local GOALPROG = keep('common.GOALPROG')
function H.goal(mob, name, arg, foe)
    if H.isPC(mob) then return H.blocked(mob, 'goal ' .. tostring(name)) end
    if try(function() return mob:getObjType() end) ~= (xi.objType and xi.objType.TRUST) then return false end
    if foe == nil then
        local master = mob:getMaster()
        foe = master ~= nil and try(function() return master:getTarget() end) or nil
    end

    local gid = 'goal_' .. tostring(name)
    local G = GOALPROG[mob:getID()] or {}
    GOALPROG[mob:getID()] = G
    local g = G[gid]
    if g ~= nil and g.skip ~= nil and g.skip > now() then return false end
    local walking = runMove(mob, { id = gid, move = name, arg = arg }, foe)
    if not walking then G[gid] = nil return false end
    mob:setLocalVar('GOWN_PATHING', 1)
    local p = mob:getPos()
    if g == nil or g.skip ~= nil or flat(p, g) > 0.2 then
        G[gid] = { x = p.x, z = p.z, n = 1 }
        return true
    end

    g.n = g.n + 1
    if g.n <= 3 then return true end
    G[gid] = { x = p.x, z = p.z, n = 0, skip = now() + 10 }
    H.clearOwnPath(mob)
    once('goalstuck' .. mob:getID() .. gid, string.format('%s makes no progress walking (%s): given up for a while, the next rows run', nameOf(mob), tostring(name)))
    return false
end

-- per-row setting with the row's default: H.opt(mob, row, 'hp', 60) -> live value (!gown set) or row.keys.hp or 60
function H.opt(mob, row, key, default)
    local d = default
    if row ~= nil and row.keys ~= nil and row.keys[key] ~= nil then d = row.keys[key] end
    return cfg(mob, row and row.id, key, d)
end

-- THE SHARED CONDITION RULES on the server (decisions 2, 3, 4; the pure parts are SHARED at the top, the same code the add-on runs)
-- H.limit(mob, row, a, default): a line's number, read by the one settings rule (SHARED.limit): live setting, the row's saved key, n, default, the word's
-- default. `a.row` names ANOTHER row whose setting is read (WHM divine_seal reads cure_red's): through that built row's keys, else its live setting.
function H.limit(mob, row, a, default)
    return SHARED.limit(a, default, function(key, fb, other)
        if other ~= nil then
            local cur = H.current and H.current[mob:getID()] or nil
            local o = cur and cur.byId and cur.byId[other] or nil
            if o ~= nil then return H.opt(mob, o, key, fb) end
            return cfg(mob, other, key, fb)
        end
        return H.opt(mob, row, key, fb)
    end)
end
-- H.pctCond{ stat = 'hp' | 'mp', op = 'below' | 'above', default = n }: the ONE hp_below / mp_below / mp_above test. Returns test(mob, row, a, e): is
-- member `e` (the subject the job's line machinery picked: the row target, a candidate, or herself for who = 'self') under / over the line's number?
-- Strict unless a.inclusive. Each job passes its word's own default (G1 50, G3 and SCH 60 / 50, BLM 50, RNG 30, THF 50, WHM 0).
function H.pctCond(spec)
    local read = spec.stat == 'mp' and H.mpp or H.hpp
    local cmp = spec.op == 'above' and SHARED.above or SHARED.below
    return function(mob, row, a, e)
        if e == nil then return false end
        return cmp(read(e), H.limit(mob, row, a or {}, spec.default), (a or {}).inclusive == true) == true
    end
end
-- whose MP first (decision 3): healer, then tank, then the other mages; lowest MP first inside a rank (SHARED.mpOrder)
function H.mpOrder(list)
    return SHARED.mpOrder(list, function(e) return try(function() return e:getMainJob() end) end, function(e) return H.mpp(e) end)
end
-- a row's candidates in the MP order when one of its conditions reads the CANDIDATE's MP (mp_below / mp_above without who = 'self'), else as they are
function H.mpFirst(spec, list)
    for _, w in ipairs((spec ~= nil and spec.when) or {}) do
        if (w.cond == 'mp_below' or w.cond == 'mp_above') and (w.args == nil or w.args.who == nil) then return H.mpOrder(list) end
    end
    return list
end

-- WHO CAN BE RAISED (decision 4, one definition for every Raise line: WHM, SCH, BLM, the generic core action, gown_raise.lua and the PC lane): a KO'd
-- PLAYER whose Raise menu is not already open (a second Raise would be wasted), or a KO'd squad mate (the engine patch keeps her body: gown_raise.lua).
-- A trust that is not a squad mate despawns and is never a target. Only in the raiser's zone.
function H.isSquadMate(e)
    if e == nil then return false end
    if H.host ~= nil and H.host.isMate ~= nil then return H.host.isMate(e) == true end
    local T = xi ~= nil and xi.objType ~= nil and xi.objType.TRUST or nil
    return T ~= nil and try(function() return e:getObjType() end) == T and (try(function() return e:getLocalVar('SQUAD_ID') end) or 0) ~= 0
end
function H.raisable(e)
    if e == nil then return false end
    local dead = try(function() return e:isDead() end)
    if dead == nil then dead = try(function() return e:isAlive() end) == false end
    if dead ~= true then return false end
    if try(function() return e:isPC() end) == true then return try(function() return e:hasRaiseTractorMenu() end) ~= true end
    return H.isSquadMate(e)
end
-- the Raise targets of `mob` now, in order: the healers first (WHM, SCH, RDM), then the party order. A raiser who is no healer herself (the Black
-- Mage) is the BACKUP: while a living healer stands she only takes a KO'd healer (the healer raises the rest).
function H.koTargets(mob, ctx)
    local zone = try(function() return mob:getZoneID() end)
    local list = {}
    for _, e in ipairs(party(mob) or {}) do      -- the whole party (a tick's ctx.list may hold the living only)
        if H.raisable(e) and try(function() return e:getZoneID() end) == zone then list[#list + 1] = e end
    end
    local function jobOf(e) return try(function() return e:getMainJob() end) end
    list = SHARED.koOrder(list, jobOf)
    if SHARED.has('healer', jobOf(mob)) or H.healerOf(mob) == nil then return list end
    local out = {}
    for _, e in ipairs(list) do if SHARED.has('healer', jobOf(e)) then out[#out + 1] = e end end
    return out
end

-- per-fight state: cleared by the core when the party stops fighting
function H.clearFight(mob)
    -- GOWN_FIGHT0 is the fight-start stamp of the party buffs (fight_or_camp_start): the fight is over, the window is closed
    for _, k in ipairs({ 'GOWN_OPEN', 'GOWN_SAFE0', 'GOWN_HITT', 'GOWN_FD', 'GOWN_HOLDT', 'GOWN_HOLDS', 'GOWN_FIGHT0' }) do mob:setLocalVar(k, 0) end
    -- the engine gate (the stock engage and weapon skill holds) ends with the fight
    H.gateClear(mob)
    -- the SQUAD_FLANK var a `stand` row set (only when the host says it works for an owned mate): the fight is over, the controller lets go
    if mob:getLocalVar('GOWN_FLANK') ~= 0 then
        if host.flank ~= nil then pcall(host.flank, mob, 0) end
        mob:setLocalVar('GOWN_FLANK', 0)
    end
end

-----------------------------------
-- U2 shared hate rows: RETIRED ("These rule holds should be legacy now. I think they were part of squads."). The built-in
-- wait_for_tank and back_off rows are no longer shipped or run by Gambits; Squads owns those holds. A job's own data rows can still hold
-- offense through the vocabulary (opening_over, hate_stable, backing_off, the hold action). H.SHARED stays, empty, so callers that list it
-- keep working.
-----------------------------------
H.SHARED = keep('common.SHARED')

-----------------------------------
-- U2 town and travel (ENGINE_SPEC "Town and travel behavior = movement speed"). Plain server API only.
-- in town: the zone's type mask (zone:getTypeMask(), lua_zone.cpp) has xi.zoneType.CITY (0x1). Unknown/unreadable = not town.
-- master moving: the core records the master's position every tick (GOWN_MMOVED on the master = last time it changed).
-----------------------------------
function H.inTown(mob)
    local subject = H.real(mob)
    local ok, mask = pcall(function() return subject:getZone():getTypeMask() end)
    if not ok or type(mask) ~= 'number' then return false end
    local city = (xi.zoneType and xi.zoneType.CITY) or 1
    return math.floor(mask / city) % 2 == 1
end

local function masterOf(mob)
    if H.isPC(mob) then return H.real(mob) end
    return try(function() return mob:getMaster() end)
end

function H.masterMoving(mob, secs)
    local m = masterOf(mob)
    if m == nil then return false end
    local t = try(function() return m:getLocalVar('GOWN_MMOVED') end) or 0
    return t ~= 0 and now() - t <= (secs or 3)
end

-- (live 12/11, "my squad mates are disappearing and reappearing") no new song on the way: her master is on the move, no camp, nobody engaged. The engine's
-- mates follow one another in a file and a mate who casts stands still, so the mates behind her stand with her for the 8 s of the song, fall more than
-- 30 yalms back and are warped forward. Mazurka is not asked here (its own line): it is the song for the road.
function H.songWaits(mob)
    if H.isPC(mob) or not H.masterMoving(mob, 3) then return false end
    local camp = try(function() return host.campState(mob) end)
    if camp ~= nil and camp ~= 0 then return false end
    if try(function() return mob:getMaster():isEngaged() end) == true then return false end
    for _, m in ipairs(H.party(mob) or {}) do
        if try(function() return m:isEngaged() end) == true then return false end
    end
    return true
end

-- does any alive party member have this effect (e.g. 'MAZURKA')?
function H.partyHas(list, effect)
    for _, e in ipairs(list or {}) do
        local ok, yes = pcall(function() return e:isAlive() and hasEffect(e, effect) end)
        if ok and yes then return true end
    end

    return false
end
function H.partyLacksSpeed(list) return not H.partyHas(list, 'MAZURKA') end
-- nobody in the party has MAZURKA, not counting `except` (the Bard: her own effect must not suppress the cast, the master is who needs it)
function H.partyLacksSpeedExcept(list, except)
    local others = {}
    local id = except ~= nil and try(function() return except:getID() end) or nil
    for _, e in ipairs(list or {}) do
        if id == nil or try(function() return e:getID() end) ~= id then others[#others + 1] = e end
    end

    return not H.partyHas(others, 'MAZURKA')
end

-- town_quiet allows only heal/rescue actions (and rows flagged town = true, heal = true or rescue = true)
local TOWN_OK = { CURE = true, CURE_II = true, CURE_III = true, CURE_IV = true, CURE_V = true, CURE_VI = true, CURAGA = true, CURAGA_II = true,
                  CURAGA_III = true, CURAGA_IV = true, CURAGA_V = true, RAISE = true, RAISE_II = true, RAISE_III = true, POISONA = true,
                  PARALYNA = true, BLINDNA = true, SILENA = true, STONA = true, VIRUNA = true, CURSNA = true, ERASE = true, BENEDICTION = true }
H.TOWN_OK = TOWN_OK
townBlocked = function(mob, name)
    local st = H.current and H.current[mob:getID()]
    local ctx = st and st.ctx
    if ctx == nil or not ctx.townQuiet then return false end
    local row = ctx.row
    if row ~= nil and (row.town or row.heal or row.rescue) then return false end
    return not TOWN_OK[name]
end

-----------------------------------
-- Camp: ONE camp record, Squads'. Squads owns the spot, START and the puller (xi.squad.campInfo, read only
-- through host.campInfo); Gambits keeps NO spot record and writes none (the GOWN_CAMP_* charvars, their load-time import and the
-- `!gown camp set|clear|range|puller|start|stop|import` commands are retired). What Gambits keeps is a per-mate hold: a camp exists and she is
-- owned -> campHoldMod (gambits_own.lua) holds her at it, and a relative row (stand) wins over the hold. Without campInfo (the accessor is
-- missing) the record falls back to the Squads camp flag on a party mate (spot only: no START, no puller, so no pull).
-----------------------------------
local CAMP_ENC = 10000000
local function cenc(v) return math.floor(v * 100 + 0.5) + CAMP_ENC end
local function cdec(n) return (n - CAMP_ENC) / 100 end
H.campEncode, H.campDecode = cenc, cdec
H.CAMP_DEF = { range = 25, radius = 3, ready_hp = 60, ready_mp = 30, below = 6, above = 2, links = 8, engage = 10, runpast = 3,
               timeout = 60, gap = 4, wait = 10 }
-- (0.1.3) THE pull target of a camp spot, for every job's foe_pull_target (BLM NIN PLD RDM RNG SCH had one copy each): the nearest clean mob within
-- CAMP_DEF.range of the spot, by the engine's own finder H.pullTarget, with the camp's level band (below/above) and link limit
function H.campPull(mob, spot)
    local d = H.CAMP_DEF
    return H.pullTarget(mob, { x = spot.x, y = spot.y, z = spot.z, range = d.range }, { below = d.below, above = d.above, links = d.links })
end

local function masterOfMob(mob)
    if H.isPC(mob) then return H.real(mob) end
    return try(function() return mob:getMaster() end)
end

-- The camp record of a master: Squads' record, read only. Same shape as before (on, x, y, z, zone, range, puller = mate database id, started).
-- started = START was pressed (campInfo.paused == false); range is Squads' when it publishes one, else the default.
function H.campRecord(master)
    local off = { on = false, x = 0, y = 0, z = 0, range = H.CAMP_DEF.range, puller = 0, started = false, zone = 0 }
    if master == nil then return off end
    local c = host.campInfo ~= nil and try(host.campInfo, master) or nil
    if type(c) == 'table' then
        if type(c.x) ~= 'number' or type(c.z) ~= 'number' then return off end
        local r = tonumber(c.range) or 0
        return { on = true, x = c.x, y = type(c.y) == 'number' and c.y or nil, z = c.z, zone = tonumber(c.zone) or 0,
                 range = r > 0 and r or H.CAMP_DEF.range, puller = tonumber(c.puller) or 0, started = c.paused == false }
    end

    -- no readable record: a party mate whose SQUAD_CAMP flag is on still says where the camp is (spot only)
    for _, e in ipairs(host.mates(master)) do
        local sc = try(host.camp, e)
        if sc ~= nil and sc.on then return { on = true, x = sc.x, y = sc.y, z = sc.z, zone = 0, range = H.CAMP_DEF.range, puller = 0, started = false } end
    end

    return off
end

-- camp state for a mate (or the PC: never camping)
function H.camp(mob)
    local master = masterOfMob(mob)
    local c = H.campRecord(master)
    local pullPhase = H.isPC(mob) and 0 or (try(function() return mob:getLocalVar('GOWN_PULL') end) or 0)
    local anyone = false
    if master ~= nil then
        for _, e in ipairs(host.mates(master)) do
            if (try(function() return e:getLocalVar('GOWN_PULL') end) or 0) ~= 0 then anyone = true end
        end
    end

    local norest = host.campNoRest(master)
    c.pull_phase, c.anyone_pulling, c.norest = pullPhase, anyone, norest
    if H.isPC(mob) then c.on = false end
    return c
end

function H.isCamping(mob) return H.camp(mob).on end

-- flat distance from a point (or an entity) to the camp spot; nil when not camping
function H.campDist(mob, what)
    local c = H.camp(mob)
    if not c.on then return nil end
    local p = what
    if what == nil then p = try(function() return mob:getPos() end)
    elseif type(what) ~= 'table' or what.x == nil then p = try(function() return what:getPos() end) end
    if p == nil then return nil end
    return flat(p, c)
end

function H.atCamp(mob, r)
    local d = H.campDist(mob)
    return d ~= nil and d <= (r or 4)
end

function H.pullerOut(mob) return H.camp(mob).anyone_pulling end
function H.foeNearCamp(mob, foe, range)
    if foe == nil then return false end
    local d = H.campDist(mob, foe)
    return d ~= nil and d <= (range or H.camp(mob).range)
end

-- formation at camp by role: tank and melee at the centre, mages and healers on one side, ranged on the other; mates of one role
-- side by side (by id order) so they do not stack
function H.campSpot(mob)
    local c = H.camp(mob)
    if not c.on then return nil end
    local role = H.roleOf and H.roleOf(mob) or 'melee'
    local dx = (role == 'mage' or role == 'healer') and -4 or (role == 'ranged' and 4 or 0)
    local master = masterOfMob(mob)
    local same = {}
    for _, e in ipairs(master and host.mates(master) or {}) do
        local r = H.roleOf and H.roleOf(e) or 'melee'
        local side = (r == 'mage' or r == 'healer') and -4 or (r == 'ranged' and 4 or 0)
        if side == dx then same[#same + 1] = e:getID() end
    end

    table.sort(same)
    local idx = 0
    for i, id in ipairs(same) do if id == mob:getID() then idx = i - 1 end end
    local dz = (idx % 2 == 0 and 1 or -1) * math.floor((idx + 1) / 2) * 1.5
    return { x = c.x + dx, z = c.z + dz }
end

GOAL.camp = function(mob, foe, arg) return H.campSpot(mob) end

-----------------------------------
-- RANGE-AWARE HELPERS (docs/release/proposals/AI_RANGE_ASSUMPTIONS.md, "Fix list: ours"). The rule: movement and positioning are built
-- for RETAIL range only (a roll reaches 8 yalms, an -ra spell and a Curaga 10, an Indi bubble 6): no branch on the Buff range setting. An area spell or
-- ability counts only the members inside its radius, minus H.AREA_MARGIN yalms so a step of lag never makes a line count a member the server will not reach.
-- A member outside the radius is never "satisfied" and never "needing": a line that waits for the radius to hold waits, it does not cast again.
--   H.inArea(mob, radius, who)    `who` stands within `radius` yalms of `mob` (a pure test, no margin)
--   H.areaCount(mob, spec)        inside, total, center, members: the members of `spec.group` ('fighters' = not casters, not the Bard; default 'party')
--                                 that are inside `spec.radius - spec.margin` of the center (`spec.center`: 'self' | 'most_hurt' | 'best'); with
--                                 `spec.below` only members under that HP percent count (she counts herself then)
--   GOAL.area_spot(mob, foe, spec) the spot in the middle of the fighters from which the farthest of them is inside the reach (stand angle 'fighters'
--                                 with a `radius`): the same method as GOAL.song_spot, with its own reach instead of the song reach
-----------------------------------
H.AREA_TRACK, H.AREA_MARGIN = 25, 0.5      -- members farther than AREA_TRACK from her are not part of the group (a wanderer never holds a line in place)

function H.inArea(mob, radius, who)
    if mob == nil or who == nil then return false end
    if who == mob then return true end
    local d = try(function() return mob:checkDistance(who) end)
    return type(d) == 'number' and d <= radius
end

local function sameEnt(a, b)
    if a == b then return true end
    local ia, ib = try(function() return a:getID() end), try(function() return b:getID() end)
    return ia ~= nil and ia == ib
end

-- the members a group of the area is meant for (alive, in her zone, within AREA_TRACK of her); she is in it only when `below` is given
local function areaPool(mob, group, below)
    local out = {}
    local me = try(function() return mob:getPos() end)
    local zone = try(function() return mob:getZoneID() end)
    if me == nil then return out end
    for _, e in ipairs(party(mob)) do
        local isMe = sameEnt(e, mob)
        local ok = try(function() return e:isAlive() and e:getZoneID() == zone end) == true
        if ok and isMe and below == nil then ok = false end
        if ok and group == 'fighters' and (isMe or H.groupOf(e) ~= 'fighters' or e:getMainJob() == BRD) then ok = false end
        if ok and below ~= nil and H.hpp(e) >= below then ok = false end
        if ok and not isMe then
            local p = try(function() return e:getPos() end)
            if p == nil or flat(p, me) > H.AREA_TRACK then ok = false end
        end

        if ok then out[#out + 1] = e end
    end

    return out
end

H.areaPool = areaPool

local function insideOf(center, pool, reach)
    local inside = {}
    for _, e in ipairs(pool) do
        if H.inArea(center, reach, e) then inside[#inside + 1] = e end
    end

    return inside
end

function H.areaCount(mob, spec)
    spec = spec or {}
    local reach = (spec.radius or 10) - (spec.margin or H.AREA_MARGIN)
    local pool = areaPool(mob, spec.group or 'party', spec.below)
    local center, inside = mob, nil
    local mode = spec.center or 'self'
    if mode ~= 'self' then
        -- the centre is a member she can target (`spec.cast` yalms, Curaga 20)
        local eligible = {}
        for _, e in ipairs(pool) do
            local ok = spec.cast == nil or H.inArea(mob, spec.cast, e)
            if ok and spec.only ~= nil then      -- `only`: the list the row's own tests let through (its candidates)
                ok = false
                for _, c in ipairs(spec.only) do
                    if sameEnt(c, e) then ok = true break end
                end
            end

            if ok then eligible[#eligible + 1] = e end
        end

        if #eligible == 0 then return 0, #pool, nil, {} end
        local function lessHurt(a, b)
            local ha, hb = H.hpp(a), H.hpp(b)
            if ha ~= hb then return ha < hb end
            return (try(function() return a:getID() end) or 0) < (try(function() return b:getID() end) or 0)
        end

        if mode == 'most_hurt' then
            center = eligible[1]
            for _, e in ipairs(eligible) do if lessHurt(e, center) then center = e end end
            inside = insideOf(center, pool, reach)
        else        -- 'best': the member whose area holds the most of the group, the more hurt first on a tie
            local bestN
            for _, e in ipairs(eligible) do
                local list = insideOf(e, pool, reach)
                if bestN == nil or #list > bestN or (#list == bestN and lessHurt(e, center)) then center, inside, bestN = e, list, #list end
            end
        end
    end

    inside = inside or insideOf(center, pool, reach)
    return #inside, #pool, center, inside
end

-- the spot in the middle of the fighters from which every one of them is inside `spec.radius - spec.margin` (default margin AREA_MARGIN): the middle when
-- it qualifies (at least SPOT.mid yalms from the foe, outside the foe's front cone), else the point on a ring around the foe (SPOT.mid to SPOT.mid + 3
-- yalms, outside the front cone) from which the farthest fighter is nearest. nil with no fighter around (the next line decides where she stands).
GOAL.area_spot = function(mob, foe, spec)
    if foe == nil then return nil end
    spec = spec or {}
    local pool = areaPool(mob, spec.group or 'fighters', nil)
    if #pool == 0 then return nil end
    local fighters = {}
    for _, e in ipairs(pool) do fighters[#fighters + 1] = e:getPos() end
    local fp = foe:getPos()
    local sx, sz = 0, 0
    for _, p in ipairs(fighters) do sx, sz = sx + p.x, sz + p.z end
    local c = { x = sx / #fighters, z = sz / #fighters }
    local reach = (spec.radius or 10) - (spec.margin or H.AREA_MARGIN)
    local function worst(p)
        local w = 0
        for _, q in ipairs(fighters) do
            local d = flat(p, q)
            if d > w then w = d end
        end

        return w
    end

    -- (round 12, the owner's live log: a mate's -ra step goal sat between the tank and the foe) a healer's step spot never lies on the tank's side of the foe: the spot
    -- must be level with the foe or behind it on the foe -> tank axis (the fighters' middle is skewed by a party that has not reached its spots)
    local tk = (H.tankOf ~= nil and H.tankOf(mob)) or try(function() return mob:getMaster() end)
    local tpos = tk ~= nil and try(function() return tk:getPos() end) or nil
    local ux, uz = 0, 0
    if tpos ~= nil then
        local dd = flat(tpos, fp)
        if dd > 0.5 then ux, uz = (tpos.x - fp.x) / dd, (tpos.z - fp.z) / dd end
    end
    local function tankSide(p) return ((p.x - fp.x) * ux + (p.z - fp.z) * uz) > 0.5 end
    local function usable(p) return flat(p, fp) >= SPOT.mid and not inFront(fp, p) and not tankSide(p) end
    if usable(c) and worst(c) <= reach then return c end
    local best, bestW
    for r = SPOT.mid, SPOT.mid + 3 do
        for k = 0, 17 do
            local a = k * math.pi / 9
            local p = { x = fp.x + r * math.cos(a), z = fp.z + r * math.sin(a) }
            if not inFront(fp, p) and not tankSide(p) then
                local w = worst(p)
                if bestW == nil or w < bestW - 0.01 or (math.abs(w - bestW) <= 0.01 and flat(p, c) < flat(best, c)) then best, bestW = p, w end
            end
        end
    end

    return best or c
end

-- party ready for the next pull: everyone alive and at least ready_hp HP%, ready_mp MP% (those with MP), nobody resting... (CAMP_READY idea)
function H.partyReady(mob, ctx, hp, mp)
    for _, e in ipairs(ctx.list or {}) do
        local ok = pcall(function()
            if not e:isAlive() then error('ko') end
            if H.hpp(e) < hp then error('hp') end
            local mmp = try(function() return e:getMaxMP() end) or 0
            if mmp > 0 and H.mpp(e) < mp then error('mp') end
        end)
        if not ok then return false end
    end

    return true
end

-- the pull target: the nearest clean mob within camp range of the spot (same floor), in the level window around the master's level,
-- not engaged, not targeting anyone (not claimed), not an NM, and with no other live mob within `links` yalms (no links)
function H.pullTarget(mob, c, opt)
    local master = masterOfMob(mob)
    local zone = master and try(function() return master:getZone() end)
    local mobs = zone and try(function() return zone:getMobs() end) or {}
    local lvl = master and H.level(master) or H.level(mob)
    local best, bestD
    local alive = {}
    -- only mobs that can matter (within the camp range plus the link distance of the spot) are kept: the links loop runs over those
    for _, m in ipairs(mobs) do
        local near = try(function() return m:isAlive() and flat(m:getPos(), c) <= c.range + opt.links end)
        if near then alive[#alive + 1] = m end
    end
    for _, m in ipairs(alive) do
        local ok, use = pcall(function()
            if m:isEngaged() or m:getTarget() ~= nil then return false end
            if try(function() return m:isNM() end) then return false end
            local ml = m:getMainLvl()
            if ml < lvl - opt.below or ml > lvl + opt.above then return false end
            local p = m:getPos()
            if c.y ~= nil and math.abs((p.y or 0) - c.y) > 8 then return false end
            local d = flat(p, c)
            if d > c.range then return false end
            for _, o in ipairs(alive) do
                if o ~= m and o:getID() ~= m:getID() and flat(o:getPos(), p) < opt.links then return false end
            end
            return d
        end)
        if ok and use and (bestD == nil or use < bestD) then best, bestD = m, use end
    end

    return best
end

local function pathToward(mob, p)
    local me = mob:getPos()
    mob:setLocalVar('GOWN_PATHING', 1)
    pcall(function()
        if xi.navguard then xi.navguard.pathTo(mob, p.x, me.y, p.z) else mob:pathTo(p.x, me.y, p.z) end
    end)
end

local PULLENT = keep('common.PULLENT')      -- [mateId] = the entity she is pulling
local function endPull(mob, why)
    PULLENT[mob:getID()] = nil
    mob:setLocalVar('GOWN_PULL', 0)
    mob:setLocalVar('GOWN_PULLMOB', 0)
    mob:setLocalVar('GOWN_PULLEND', now())
    H.clearOwnPath(mob)
    if why then dbg(nameOf(mob) .. ': pull ends: ' .. why) end
end
H.endPull = endPull

-- Camp group (shared rows, every owned mate incl. the tank, by tier). camp_pull runs only for the designated puller after START.
-- The built-in camp_hold and camp_wait rows are RETIRED (the rule holds are Squads legacy, Squads owns them); the camp
-- conditions (camp_started, i_am_puller, foe_near_camp ...) stay in the vocabulary so a job's own lines can still read camp state.
H.CAMP = {
    { id = 'camp_pull', label = 'Camp: the designated puller pulls the nearest clean mob (no links, level window) and brings it to camp. '
        .. 'OFF by default: after engage the trust controller combat tick paths her to her target (trust_controller.cpp), which may override '
        .. 'the walk back; unverified on the real engine', shared = true, group = 'camp', ooc = 'both', on = false,
      keys = { ready_hp = 60, ready_mp = 30, below = 6, above = 2, links = 8, engage = 10, runpast = 3, timeout = 60, gap = 4, wait = 10 },
      tiers = { Beginner = true, Intermediate = true, Advanced = true },
      run = function(mob, ctx)
          if ctx.isPlayer or H.isPC(mob) then return false end
          local c = H.camp(mob)
          local key = host.keyOf(mob)
          if not c.on or c.puller == 0 or c.puller ~= key then return false end
          if not H.modWritable(mob) then return false end            -- Squads still camps/pulls her: hands off
          local o = {}
          for k, v in pairs(H.CAMP_DEF) do o[k] = H.opt(mob, ctx.row, k, v) end
          local pullPhase, t = mob:getLocalVar('GOWN_PULL'), now()
          if pullPhase == 0 then
              if not c.started then dbg(nameOf(mob) .. ': camp_pull: waiting for START on the Squads camp') return false end
              if H.fighting(ctx) then return false end
              if t - mob:getLocalVar('GOWN_PULLEND') < o.gap then return false end
              if not H.atCamp(mob, 6) then return false end            -- she pulls from the camp spot only
              if not H.partyReady(mob, ctx, o.ready_hp, o.ready_mp) then dbg(nameOf(mob) .. ': camp_pull: party not ready (HP/MP low)') return false end
              if t - mob:getLocalVar('GOWN_PSCAN') < 4 then return false end     -- no clean mob last time: scan again in 4 s, not every tick
              mob:setLocalVar('GOWN_PSCAN', t)
              local target = H.pullTarget(mob, c, o)
              if target == nil then dbg(nameOf(mob) .. ': camp_pull: no clean mob in range') return false end
              mob:setLocalVar('GOWN_PULL', 1)
              mob:setLocalVar('GOWN_PULLMOB', target:getID())
              PULLENT[mob:getID()] = target
              mob:setLocalVar('GOWN_PULLT', t)
              pathToward(mob, target:getPos())
              say(string.format('%s goes to pull %s', nameOf(mob), nameOf(target)))
              return true
          end

          -- the pull target is kept from the moment the pull starts: no zone walk per tick (a zone scan only when it was not kept)
          local target = PULLENT[mob:getID()]
          if target ~= nil and try(function() return target:getID() end) ~= mob:getLocalVar('GOWN_PULLMOB') then target = nil end
          if target == nil then
              for _, m in ipairs(try(function() return masterOfMob(mob):getZone():getMobs() end) or {}) do
                  if try(function() return m:getID() end) == mob:getLocalVar('GOWN_PULLMOB') then target = m end
              end
          end

          if t - mob:getLocalVar('GOWN_PULLT') > o.timeout then endPull(mob, 'timeout') return false end
          if target == nil or not try(function() return target:isAlive() end) then endPull(mob, 'the mob is gone') return false end
          if pullPhase == 1 then
              local tt = try(function() return target:getTarget() end)
              if tt ~= nil and try(function() return tt:getID() end) ~= mob:getID() then endPull(mob, 'someone else has it') return false end
              local d = try(function() return mob:checkDistance(target) end) or 999
              if d <= o.engage then
                  H.engage(mob, target)                                   -- an engage at range, as Squads' C++ puller does
                  mob:setLocalVar('GOWN_PULL', 2)
                  mob:setLocalVar('GOWN_PULLT', t)
                  local cp, tp = c, target:getPos()
                  local dd = flat(cp, tp)
                  local back = dd > 0.1 and { x = cp.x + (cp.x - tp.x) / dd * o.runpast, z = cp.z + (cp.z - tp.z) / dd * o.runpast } or { x = cp.x, z = cp.z }
                  mob:setLocalVar('GOWN_PULLBX', cenc(back.x))
                  mob:setLocalVar('GOWN_PULLBZ', cenc(back.z))
                  pathToward(mob, back)
                  return true
              end

              if t % 3 == 0 then pathToward(mob, target:getPos()) end
              return true
          end

          -- phase 2: back to camp, running past the spot so the mob reaches the camp
          local back = { x = cdec(mob:getLocalVar('GOWN_PULLBX')), z = cdec(mob:getLocalVar('GOWN_PULLBZ')) }
          if flat(mob:getPos(), back) > 1.5 then
              if t % 3 == 0 then pathToward(mob, back) end
              return true
          end

          if H.foeNearCamp(mob, target, c.range) and flat(target:getPos(), c) <= o.wait then endPull(mob, 'at camp') return false end
          if t - mob:getLocalVar('GOWN_PULLT') > o.wait + 20 then endPull(mob, 'the mob did not follow') return false end
          return true                                                   -- wait for it past the spot
      end },
}
H.CAMP[#H.CAMP + 1] = { id = 'town_quiet', label = 'Town: nobody casts or buffs in town except heals/rescue and the Bard speed song (quiet 0 = off, e.g. Besieged)',
    shared = true, group = 'town', ooc = 'both', keys = { quiet = 1 }, tiers = { Beginner = true, Intermediate = true, Advanced = true },
    run = function(mob, ctx)
        if H.opt(mob, ctx.row, 'quiet', 1) > 0 and H.inTown(mob) then ctx.townQuiet = true end
        return false
    end }
for _, r in ipairs(H.SHARED) do r.group = r.group or 'hate' end

-----------------------------------
-- U2 resting and food (ENGINE_SPEC "Resting and food adapt to the mob"). Plain engine calls only, mates only (never a PC):
-- rest = mob:setAnimation(xi.animation.HEALING / NONE) plus Squads' pacing idea (10% of max HP/MP every 10 s, via addHP/addMP);
-- food = mob:addStatusEffect(xi.effect.FOOD, { duration, origin = mob, sourceType = xi.effectSourceType.FOOD, sourceTypeParam = itemId })
-- (the item scripts' own call; the engine then runs that item's onEffectGain). Food data: gown_food_data.lua (generated).
-----------------------------------
local ANIM_HEAL = function() return (xi.animation and xi.animation.HEALING) or 33 end
local ANIM_NONE = function() return (xi.animation and xi.animation.NONE) or 0 end

function H.resting(mob)
    local a = try(function() return mob:getAnimation() end)
    return a ~= nil and a == ANIM_HEAL()
end

-- hurt: HP or MP under `pct` percent of max (pct 100 = any missing HP/MP)
function H.hurt(mob, pct)
    pct = pct or 100
    local hp, mhp = try(function() return mob:getHP() end), try(function() return mob:getMaxHP() end)
    local mp, mmp = try(function() return mob:getMP() end), try(function() return mob:getMaxMP() end)
    if hp ~= nil and mhp ~= nil and mhp > 0 and hp < mhp and hp * 100 < mhp * pct + (pct >= 100 and 1 or 0) then return true end
    if mp ~= nil and mmp ~= nil and mmp > 0 and mp < mmp and mp * 100 < mmp * pct + (pct >= 100 and 1 or 0) then return true end
    return false
end

function H.stand(mob)
    if H.isPC(mob) then return false end
    if H.resting(mob) then pcall(function() mob:setAnimation(ANIM_NONE()) end) return true end
    return false
end

-- a foe near the party (the master's target within `r` yalms of the mate)
local function foeNear(mob, r)
    local m = try(function() return mob:getMaster() end)
    local t = m and try(function() return m:getTarget() end)
    if t == nil then return false end
    local d = try(function() return mob:checkDistance(t) end)
    return d ~= nil and d <= (r or 20)
end

local REST = { every = 10, hpPct = 10, mpPct = 10 }
H.REST = REST

-- food data and the per-mob choice. The data file (about 700 foods) and its by-id index are built on the first read of H.FOODS or
-- H.FOOD_BY_ID, not when the module loads: a server start never pays for them, a mate that eats pays once.
local function loadFoods()
    local okF, FOODS = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_food_data')
    if not okF or type(FOODS) ~= 'table' then
        print('[gown] error: gown_food_data did not load: ' .. tostring(FOODS))
        FOODS = {}
    end
    local byId = {}
    for _, f in ipairs(FOODS) do byId[f[1]] = f end
    rawset(H, 'FOODS', FOODS)
    rawset(H, 'FOOD_BY_ID', byId)
end
setmetatable(H, { __index = function(t, k)
    if k == 'FOODS' or k == 'FOOD_BY_ID' then
        loadFoods()
        return rawget(t, k)
    end
    return nil
end })

local ROLE = { [1] = 'melee', [2] = 'melee', [3] = 'healer', [4] = 'mage', [5] = 'mage', [6] = 'melee', [7] = 'tank', [8] = 'melee', [9] = 'melee',
               [10] = 'mage', [11] = 'ranged', [12] = 'melee', [13] = 'melee', [14] = 'melee', [15] = 'mage', [16] = 'melee', [17] = 'ranged',
               [18] = 'melee', [19] = 'melee', [20] = 'mage', [21] = 'mage', [22] = 'tank' }
H.FOOD_ROLE = ROLE
local BASE_WANT = {
    melee  = { att = 1, acc = 1, storetp = 0.5, haste = 1 },
    tank   = { def = 1, hp = 1, enmity_up = 0.5, enmity_down = -2 },
    healer = { mp = 1, mpp = 1.5, mnd = 1.5, mdef = 0.3 },
    mage   = { mp = 1, mpp = 1, int = 1.5, macc = 0.7, mab = 0.7 },
    ranged = { racc = 1, rattk = 1, acc = 0.3 },
}

local function roleOf(mob)
    local j = try(function() return mob:getMainJob() end) or 1
    if H.isTank(mob) then return 'tank' end
    return ROLE[j] or 'melee'
end
H.roleOf = roleOf

local function modOf(e, name)
    local id = xi.mod and xi.mod[name]
    if id == nil then return nil end
    return try(function() return e:getMod(id) end)
end

local function statOf(e, name)
    local id = xi.mod and xi.mod[name]
    if id == nil then return nil end
    return try(function() return e:getStat(id) end)
end

-- the foe profile from plain engine reads; anything unreadable counts as neutral (false)
function H.foeProfile(mob, foe)
    local p = { evasive = false, hard = false, magic = false, resist = false, known = false }
    if foe == nil then return p end
    local lvF, lvM = try(function() return foe:getMainLvl() end), try(function() return mob:getMainLvl() end)
    local diff = (lvF and lvM) and (lvF - lvM) or 0
    local eva = try(function() return foe:getEVA() end)
    local acc = statOf(mob, 'ACC')
    local att, def = statOf(foe, 'ATT'), statOf(mob, 'DEF')
    local matt, mdef = modOf(foe, 'MATT'), modOf(foe, 'MDEF')
    local fmp = try(function() return foe:getMaxMP() end)
    p.known = lvF ~= nil or eva ~= nil or att ~= nil
    p.evasive = (eva ~= nil and acc ~= nil and eva >= acc + 20) or diff >= 5
    p.hard = (att ~= nil and def ~= nil and def > 0 and att >= def * 1.2) or diff >= 3
    p.magic = (fmp ~= nil and fmp > 0 and (matt or 0) >= 0 and (fmp > 0)) or ((matt or 0) >= 20)
    p.resist = ((mdef or 0) >= 20) or diff >= 5
    return p
end

function H.foeEvasive(mob, foe) return H.foeProfile(mob, foe).evasive end
function H.foeHitsHard(mob, foe) return H.foeProfile(mob, foe).hard end
function H.foeMagicHeavy(mob, foe) return H.foeProfile(mob, foe).magic end

local function wantFor(mob, foe)
    local role = roleOf(mob)
    local w = {}
    for k, v in pairs(BASE_WANT[role]) do w[k] = v end
    local p = H.foeProfile(mob, foe)
    if p.evasive and (role == 'melee' or role == 'ranged') then w.acc = (w.acc or 0) + 3 w.racc = role == 'ranged' and (w.racc or 0) + 3 or w.racc end
    if p.hard and role == 'tank' then w.def = (w.def or 0) + 2 w.hp = (w.hp or 0) + 2 end
    if p.magic then w.mdef = (w.mdef or 0) + (role == 'tank' and 3 or 2) end
    if p.resist and (role == 'mage' or role == 'healer') then w.macc = (w.macc or 0) + 3 end
    return w, p
end

-- foods she may eat at her level: duration 30 min or more, power within the level band (setting `power`, default max(30, level))
function H.foodPool(mob, cap)
    local lv = H.level(mob)
    cap = cap or math.max(30, lv)
    local out = {}
    for _, f in ipairs(H.FOODS) do
        if f[3] >= 1800 and f[4] <= cap then out[#out + 1] = f end
    end

    return out
end

function H.bestFood(mob, foe, cap)
    local w, p = wantFor(mob, foe)
    local best, bestScore
    for _, f in ipairs(H.foodPool(mob, cap)) do
        local s = 0
        for tag, v in pairs(f.tags) do s = s + (w[tag] or 0) * v end
        if best == nil or s > bestScore or (s == bestScore and f[1] < best[1]) then best, bestScore = f, s end
    end

    return best, p, bestScore
end

-- A read fault or unsupported effect is not evidence that a slot is empty.
function H.foodEffectAbsent(mob)
    local effect = xi.effect and xi.effect.FOOD
    if effect == nil then return false end
    return try(function() return mob:hasStatusEffect(effect) end) == false
end

function H.foodWornOff(mob)
    return try(function() return mob:hasStatusEffect(xi.effect.FOOD) end) ~= true
end

function H.foodFits(mob, foe, cap)
    local cur = mob:getLocalVar('GOWN_FOOD')
    if cur == 0 or H.foodWornOff(mob) then return false end
    local best = H.bestFood(mob, foe, cap)
    return best ~= nil and best[1] == cur
end

function H.eat(mob, f, noReplace)
    if H.isPC(mob) or f == nil or xi.effect == nil or xi.effect.FOOD == nil then return false end
    local src = (xi.effectSourceType and xi.effectSourceType.FOOD) or 4
    if noReplace then
        if not H.foodEffectAbsent(mob) then return false end
    else
        -- Other existing callers keep their explicit replacement semantics.
        pcall(function() if mob:hasStatusEffect(xi.effect.FOOD) then mob:delStatusEffect(xi.effect.FOOD) end end)
    end
    local ok, inserted = pcall(function()
        return mob:addStatusEffect(xi.effect.FOOD, { duration = f[3], origin = mob, sourceType = src, sourceTypeParam = f[1] })
    end)
    if not ok then return false end
    if noReplace and (inserted == false or try(function() return mob:hasStatusEffect(xi.effect.FOOD) end) ~= true) then
        return false
    end
    mob:setLocalVar('GOWN_FOOD', f[1])
    H.bookMeal(mob, f)          -- Squads' own meal bookkeeping: it will not eat or add stats on top of this
    return true
end

-- (post-test 1) eating is visible: ONE plain chat line to the owner, 'the bard eats Pumpkin Pie +1'. It goes through player:printToPlayer (the
-- system channel, like the other [gown] replies), never party chat, and it is not a machine line ([gown-...] is the UI channel). Rate
-- limited so it never spams: one line per mate per CHAT.mate seconds and at most CHAT.max lines per owner per CHAT.window seconds.
-- O.chat = false silences it (tests, debugging).
local CHAT = { mate = 20, max = 4, window = 60 }
H.CHAT = CHAT
local CHATLOG = keep('common.CHATLOG')       -- [ownerId] = { time, time, ... } lines told inside the window
-- ("Wow can we please get rid of all these system messages.") an eat line is autonomous, so it reaches the chat only
-- under !gown debug (or O.chat = true); the server log keeps its own [gown] line either way.
function H.tellOwner(mob, text)
    if O.chat == false or H.isPC(mob) then return false end
    if O.chat ~= true and not O.debug then return false end
    local master = try(function() return mob:getMaster() end)
    if master == nil then return false end
    local t = now()
    local last = mob:getLocalVar('GOWN_CHATT')
    if last ~= 0 and t - last < CHAT.mate then return false end
    local oid = try(function() return master:getID() end) or 0
    local log, kept = CHATLOG[oid] or {}, {}
    for _, at in ipairs(log) do if t - at < CHAT.window then kept[#kept + 1] = at end end
    CHATLOG[oid] = kept
    if #kept >= CHAT.max then return false end
    if not pcall(function() master:printToPlayer(text) end) then return false end
    kept[#kept + 1] = t
    mob:setLocalVar('GOWN_CHATT', t)
    return true
end

-- 'pumpkin_pie_+1' -> 'Pumpkin Pie +1'
function H.foodDisplay(f)
    local small = { of = true, the = true, ['and'] = true, with = true, au = true, de = true }
    local s = tostring(f[2]):gsub('_', ' ')
    s = s:gsub("(%a)([%w']*)", function(a, b)
        if small[a .. b] then return a .. b end
        return a:upper() .. b
    end)
    return (s:gsub('^%l', string.upper))
end

-- (2026-11-22) the hidden shared food row (food_for_foe) is gone: food is a visible gambit line per job now (eat_food in each <JOB>_rows.lua;
-- condition camping_or_fight + food_worn_off, action eat_food in gown_rows.lua). The food data and the chooser above (H.bestFood, H.eat) stay.
H.LATE = {
    { id = 'rest', label = 'Rest when hurt, out of combat, not pulling, master not moving, no foe near; stand up when that changes',
      shared = true, group = 'rest', ooc = 'both', keys = { below = 100 }, tiers = { Beginner = true, Intermediate = true, Advanced = true },
      run = function(mob, ctx)
          if ctx.isPlayer or H.isPC(mob) then return false end
          local camp = H.camp(mob)
          local should = not H.fighting(ctx) and not (try(function() return mob:isEngaged() end)) and camp.pull_phase == 0
              and not H.masterMoving(mob, 3) and not foeNear(mob, 20) and H.hurt(mob, H.opt(mob, ctx.row, 'below', 100))
              and not (camp.on and camp.norest)
          local sitting = H.resting(mob)
          if should and O.squadsRest ~= false then
              -- Squads' rest tick (squad.lua 2524-2549) stands her up every tick unless the master /heals, and then it rests her
              -- itself: Gambits does not sit her (no fight with Squads, no double regen). Not coverable without a patch.
              return false
          end
          if not should then
              if sitting then H.stand(mob) end
              return false
          end

          local t = now()
          if not sitting then
              pcall(function() mob:setAnimation(ANIM_HEAL()) end)
              mob:setLocalVar('GOWN_REST_AT', t + REST.every)
              return true
          end

          if t >= mob:getLocalVar('GOWN_REST_AT') then
              mob:setLocalVar('GOWN_REST_AT', t + REST.every)
              local lvl = H.level(mob)
              pcall(function() if mob:getHP() < mob:getMaxHP() then mob:addHP(math.max(10 + lvl, math.floor(mob:getMaxHP() * REST.hpPct / 100))) end end)
              pcall(function() if mob:getMaxMP() > 0 and mob:getMP() < mob:getMaxMP() then mob:addMP(math.max(12 + math.floor(lvl / 2), math.floor(mob:getMaxMP() * REST.mpPct / 100))) end end)
          end

          return true
      end },
}

-- late rows: run only when no job row really acted (a row that only waits does not block them); whyNot = the debug reason
local function restWhyNot(mob, ctx)
    if ctx.isPlayer or H.isPC(mob) then return 'the player is never rested' end
    local camp = H.camp(mob)
    if H.fighting(ctx) then return 'fighting' end
    if try(function() return mob:isEngaged() end) then return 'engaged' end
    if camp.pull_phase ~= 0 then return 'pull phase' end
    if H.masterMoving(mob, 3) then return 'master moving' end
    if foeNear(mob, 20) then return 'foe near (the master has a target within 20 yalms)' end
    if not H.hurt(mob, H.opt(mob, ctx.row, 'below', 100)) then return 'not hurt' end
    if camp.on and camp.norest then return "camp rest is off (the backend's camp rest switch)" end
    if O.squadsRest ~= false then return "Squads' rest tick owns resting (it stands her up unless you /heal; not coverable without a patch)" end
    return 'resting'
end
local function foodWhyNot(mob, ctx)
    if ctx.isPlayer or H.isPC(mob) then return 'the player is never fed' end
    if H.level(mob) < H.opt(mob, ctx.row, 'minlv', 10) then return 'level under minlv' end
    local worn = H.foodWornOff(mob)
    if H.fighting(ctx) and not worn then return 'in a fight and the food is still on' end
    local t = ctx.master and try(function() return ctx.master:getTarget() end)
    if not worn and t == nil then return 'food on and no target selected' end
    return 'the current food already fits (or this foe was judged)'
end
for _, r in ipairs(H.LATE) do rawset(r, 'late', true) end
rawset(H.LATE[1], 'whyNot', restWhyNot)
H.restWhyNot, H.foodWhyNot = restWhyNot, foodWhyNot

-----------------------------------
-- (post-test 1) pruning: the per-mate tables above and in the job files grow with every mate id that ever ran. The core calls
-- H.forget(mateId) for a mate that has not been ticked for O.pruneAfter seconds (she is gone: called away, zoned, party left); the next
-- tick of the same id simply starts a fresh record. Job files register their own tables through H.FORGET.
-----------------------------------
H.FORGET = {}          -- hooks function(mateId), registered by job files
function H.forget(id)
    if id == nil then return end
    H.resetMoveTrace(id)
    Q[id], BACKOFF[id], JA_PENDING[id], WSNARROW[id], WSDECIDED[id], GOALPROG[id], PULLENT[id], WALKLOG[id] = nil, nil, nil, nil, nil, nil, nil, nil
    NOAOET[id] = nil
    do local okA, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach'); if okA and type(A) == 'table' and A.dropOne ~= nil then pcall(A.dropOne, id, 'GOWN_CHAIN') end end   -- a mate who is gone: her chain listener goes with her
    H.lastUse[id], H.current[id] = nil, nil
    if H.R ~= nil and H.R.clear ~= nil then pcall(H.R.clear, id) end         -- recast ledger and its pending evidence check
    local needle = tostring(id)
    for k in pairs(onceSeen) do                                          -- the once-only log keys that carry her id
        if tostring(k):find(needle, 1, true) then onceSeen[k] = nil end
    end

    for _, f in ipairs(H.FORGET) do pcall(f, id) end
end

-- STOP: everything a row left on a mate that is stopped, held, turned off or released, so the stock trust AI has her and she follows the player.
-- Rows keep a walk goal (GOWN_HAS / SX / SZ / FOE, the walk in flight, a navguard path), a stance (GOWN_STANCE), a song queue and retry clocks, a trip phase,
-- the cast clock (GOWN_NEXT) and the timed holds. releaseMove only gives the distance back; none of this was cleared, so a caster that stood on a backline
-- spot kept the goal and the queue, and a Bard kept the song she had queued.
function H.stopClear(mob, keepRows)
    if mob == nil or H.isPC(mob) then return false end
    local id = mob:getID()
    H.chainUnlisten(mob)
    local hadNarrow = WSNARROW[id] ~= nil      -- her weapon skill is narrowed in the server: a stopped mate gets all of them back (a stopped mate keeps nothing a row set)
    H.resetMoveTrace(id)
    Q[id], BACKOFF[id], JA_PENDING[id], WSNARROW[id], WSDECIDED[id], GOALPROG[id], WALKLOG[id], NOAOET[id] = nil, nil, nil, nil, nil, nil, nil, nil
    if hadNarrow and host ~= nil and host.wsSelect ~= nil then pcall(host.wsSelect, mob, 0) end
    -- a move-then-act gambit in flight: its walk goal and its weapon skill hold go with the rest
    local ma = H.MA[id]
    if ma ~= nil and ma.wsHeld then mob:setLocalVar('GOWN_WSHELD', 0) end
    H.MA[id] = nil
    mob:setLocalVar('GOWN_MAMELEE', 0)      -- (the stance itself goes back with undoOwned's restoreMod)
    mob:setLocalVar('GOWN_CAMPOVR', 0)      -- the camp itself goes back with stockRestore
    if mob:getLocalVar('GOWN_FLANK') ~= 0 then
        if host ~= nil and host.flank ~= nil then pcall(host.flank, mob, 0) end
        mob:setLocalVar('GOWN_FLANK', 0)
    end
    -- the stock thief walk is Gambits' while her rows run: a stopped, held, idle, released or Squad-Action mate gives ADDON_THIEF, SQUAD_SATA_MANAGED, the request and SQUAD_FLANK back
    if host ~= nil and host.stockThief ~= nil and host.setStockThief ~= nil then
        pcall(function() if host.stockThief(mob) then host.setStockThief(mob, false) end end)
    end
    for _, k in ipairs({ 'GOWN_HAS', 'GOWN_SX', 'GOWN_SZ', 'GOWN_FOE', 'GOWN_STANCE', 'GOWN_PH', 'GOWN_PHT', 'GOWN_NEXT', 'GOWN_HOLDT', 'GOWN_HOLDS',
                         'GOWN_TRIPQ', 'GOWN_NEEDQ', 'GOWN_NEEDS', 'GOWN_FOLLOW', 'GOWN_FOLLOWT', 'GOWN_MADIST', 'GOWN_PULL', 'GOWN_PULLMOB', 'GOWN_GATE1T', 'GOWN_GATE2T', 'GOWN_ENDT', 'GOWN_ENDT0', 'GOWN_SWEPT', 'GOWN_IDLE0' }) do
        if mob:getLocalVar(k) ~= 0 then mob:setLocalVar(k, 0) end
    end

    -- the engine hold, in this same call (before anything below that could fail): mask 0 and a moved counter (see engineHold)
    mob:setLocalVar('TRUST_HOLD', 0)
    mob:setLocalVar('TRUST_HOLD_SEQ', mob:getLocalVar('TRUST_HOLD_SEQ') % 1000000 + 1)
    -- the walk in flight: her own path goes whatever the camp state (a stopped mate has no Gambits camp), so the roam tick of the stock AI walks her
    mob:setLocalVar('GOWN_PATHING', 0)
    pcall(function() mob:clearPath() end)
    if H.R ~= nil and H.R.clear ~= nil then pcall(H.R.clear, id) end
    H.current[id] = nil
    -- (Wiring step 1, audit step 2, W9) the engine container rows: whatever sits in the stock container of a stopped mate is performed by the ENGINE, and no Lua gate reaches
    -- it (the stopped Bard that still sang through a Squads event). keepRows = she goes back to Squads (release): her rows are left alone.
    if not keepRows then
        H.stripRows(mob, 'stopped', true)
    else
        -- she goes back to Squads, which builds new rows: the take-over mark must not outlive the release, or the next take-over keeps them
        pcall(function() mob:setLocalVar('GOWN_STRIPPED', 0) end)
    end
    return true
end

-- (Wiring step 1, audit step 2, W9) take-over hygiene. A mate Squads built before Gambits took her carries engine container rows (addGambit: job rules, bard songs, a Rule Set).
-- The container ticks in combat and performs them whatever Gambits does. removeAllGambits() takes them all off, once per entity at take-over (GOWN_STRIPPED)
-- and again at every Stop. Switch (default ON): master charvar GOWN_HYGIENE_OFF = 1 turns it off, and then nothing here calls removeAllGambits (stock).
-- `!gown wiring hygiene on|off`. OFF restores stock for the next take-over; rows already removed come back at the next call of her (Squads builds them then).
function H.hygieneOn(mob)
    local m = try(function() return mob:getMaster() end)
    if m == nil then return true end
    local v = try(function() return m:getCharVar('GOWN_HYGIENE_OFF') end)
    return not (type(v) == 'number' and v ~= 0)
end

-- force = true (a Stop) removes again whatever the mark says; false (a take-over) only once per entity. Returns true when removeAllGambits ran.
function H.stripRows(mob, why, force)
    if mob == nil or H.isPC(mob) then return false end
    if not force and try(function() return mob:getLocalVar('GOWN_STRIPPED') end) == 1 then return false end
    if not H.hygieneOn(mob) then return false end
    -- a build whose entity has no container call: nothing to remove, and no log line (an engine always has it; the fake mobs of the offline tests do not)
    if try(function() return type(mob.removeAllGambits) end) ~= 'function' then return false end

    local ok, err = pcall(function() mob:removeAllGambits() end)
    if not ok then
        once('strip' .. tostring(try(function() return mob:getID() end)), string.format('error: removeAllGambits on %s failed (%s): her engine rows stay',
            tostring(try(function() return mob:getPacketName() end)), tostring(err)))
        return false
    end

    try(function() mob:setLocalVar('GOWN_STRIPPED', 1) end)
    once('stripok' .. tostring(try(function() return mob:getID() end)) .. why, string.format('%s: engine rows removed (%s)', tostring(try(function() return mob:getPacketName() end)), why))
    return true
end

-- weapon-skill chain records are per FOE: drop the old ones (the chain window is 8 s)
function H.pruneChain(maxAge)
    local t, n = now(), 0
    for id, c in pairs(CHAIN) do
        if t - (c.t or 0) > (maxAge or 60) then CHAIN[id] = nil n = n + 1 end
    end

    return n
end
H.walkLog = function() return WALKLOG end
H.chainRecords = function() return CHAIN end

return H
