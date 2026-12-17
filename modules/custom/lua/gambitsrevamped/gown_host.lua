-----------------------------------
-- Gambits Revamped (U2) host adapter: the ONLY place the engine touches Squads (the host). Nothing else in Gambits reads Squad
-- globals or local vars. The surface is small on purpose, so upstream Squad updates cannot change what Gambits relies on:
--   identity   a mate = objType TRUST with local var SQUAD_ID ~= 0 (her squad slot); job/level/sub/stats come from the entity itself
--   roster     the master's party (getPartyWithTrusts)
--   owner      master charvar ADDON_OWN_<slot> (the old name GAMBITS_OWN_<slot> is still read) (1 = Gambits runs her, 2 = Gambits holds her, 0 = Squads); the squad.lua spawn hook
--              (the seam) reads it and builds nothing for an owned mate (it sets local var ADDON_OWNED = 1 on her)
--   seam       the seam declares itself: global SQUAD_SEAM_V1 = { version = 1 } (the old name GAMBITS_SEAM is still read). If it is missing or another version, Gambits FAILS SAFE:
--              it takes no mate (owner charvars are not set to 1, the loop runs no mate) and says seam_missing_or_mismatch
--   recall     gown_recall.lua R.all(player): the !squad command's own 'reapply' action (xi.commands.squad), no code in squad.lua;
--              feature-detected (pcall require); without it the mate must be called again by hand
--   spawn-only ownership: the seam marks a mate ADDON_OWNED = 1 only when she is called while the owner switch is on. A mate that
--              was already out is NOT owned until she is called again; the engine runs only marked mates.
-- The seam check is lazy: SQUAD_SEAM_V1 is read at every use (squad.lua may finish loading after this module).
-- Required by gown_common: require('modules/custom/lua/gambitsrevamped/gown_host').
-----------------------------------
local host = {}

-- BACKEND INTERFACE (docs/DEPENDENCIES.md "Backend interface"). Everything the engine needs from the party system goes through here;
-- this file holds the one backend there is today (Squads). Capability flags say what the backend offers.
--   roster/identity  host.keyOf(mob) host.slotOf(mob) host.idForSlot(player, slot) host.slotForId(player, id) host.mates(player)
--                    host.mateOf(player, key) host.isMate(mob) host.roster(player)
--   owner switch     host.ownerOf(master, key) host.setOwner(master, key, v) host.isOwnedByGambits(mob) host.hookSeen(mob) host.seamOk()
--   summon/recall    host.recallAll(player)
--   status           host.campState(mob) host.camp(mob) host.pullPhase(mob) host.campNoRest(master)
--   stock state      host.STOCK (names of the backend's own mate vars Gambits may set on an owned mate: camp, meal_id, meal_fx, meal_until)
--   weapon skills    host.wsList(mob) host.wsSelect(mob, wsId)   (optional: caps.wsSelect)
--   action switches  host.switchesOff(player, id) host.switchesRestore(player, id) host.switchesState(player, id)   (caps.stockSwitches)
--   stock thief walk host.thiefSeam() host.canStockThief(mate) host.stockThief(mate) host.setStockThief(mate, on) host.sataRequest(mate, ability) host.sataReady(mate)
--                    host.sataPending(mate)   (an owned Thief runs squadThiefTick; Gambits asks with SQUAD_SATA_REQ and never writes SQUAD_FLANK for her)
--   shared facts     host.mateSubRecord(player, id) host.mateGear(player, id) host.squadCollection(player)   (caps.facts; read only)
host.backend = 'squads'
host.caps = { roster = true, recall = true, camp = true, stockCamp = true, stockMeal = true, stockSwitches = true }
host.STOCK = { camp = 'SQUAD_CAMP', meal_id = 'SQUAD_FOOD_ID', meal_fx = 'SQUAD_FOOD_FX', meal_until = 'SQUAD_FOOD_UNTIL' }

host.SEAM_VERSION = 1

-- The version 1 handshake global. The neutral name is SQUAD_SEAM_V1; the old name GAMBITS_SEAM is still read (a tree patched before the
-- rename keeps working until the installer renames its hooks). Nothing here writes either.
local SEAM_NAMES = { 'SQUAD_SEAM_V1', 'GAMBITS_SEAM' }

function host.seamGlobal()
    for _, n in ipairs(SEAM_NAMES) do
        local s = rawget(_G, n)
        if type(s) == 'table' then return s, n end
    end
    return nil
end

function host.seamOk()
    local s = host.seamGlobal()
    return type(s) == 'table' and s.version == host.SEAM_VERSION
end

function host.seamInfo()
    local s = host.seamGlobal()
    if type(s) ~= 'table' then return 'missing' end
    return 'version ' .. tostring(s.version) .. ' (expected ' .. host.SEAM_VERSION .. ')'
end

local function trustType()
    return xi ~= nil and xi.objType ~= nil and xi.objType.TRUST or nil
end

function host.isMate(mob)
    if mob == nil then return false end
    local ok, yes = pcall(function() return mob:getObjType() == trustType() and (mob:getLocalVar('SQUAD_ID') or 0) ~= 0 end)
    return ok and yes == true
end

-- IDENTITY. The entity local var SQUAD_ID is the mate's DATABASE id (squad.cpp spawn), not her squad slot. Everything Gambits
-- stores is keyed by that id (the seam reads ADDON_OWN_<SQUAD_ID>); people, the UI and !gown commands use the SLOT. The map
-- comes from Squads' status primitive GetSquad(charId) -> { { id, slot, ... } } (cached 5 s). No map = fail safe (commands refuse).
function host.keyOf(mob)
    if not host.isMate(mob) then return 0 end
    return mob:getLocalVar('SQUAD_ID') or 0
end

-- hot reload (gown_reload.lua): per-mate runtime state lives in one global table, so a re-required module picks its tables up again
local function keep(n) GOWN_PERSIST = GOWN_PERSIST or {} local t = GOWN_PERSIST[n] if t == nil then t = {} GOWN_PERSIST[n] = t end return t end
local ROSTER = keep('host.ROSTER')
function host.roster(player, fresh)
    if player == nil then return nil end
    local pid = 0
    pcall(function() pid = player:getID() end)
    local c = ROSTER[pid]
    if not fresh and c ~= nil and os.time() - c.t < 5 then return c end
    local f = rawget(_G, 'GetSquad')
    if type(f) ~= 'function' then return nil end
    local ok, list = pcall(f, pid)
    if not ok or type(list) ~= 'table' then return nil end
    c = { t = os.time(), byId = {}, bySlot = {}, ids = {}, mjob = {} }
    for _, e in pairs(list) do
        local id, slot
        pcall(function() id, slot = tonumber(e.id), tonumber(e.slot) end)
        if id ~= nil and slot ~= nil then
            c.byId[id], c.bySlot[slot] = slot, id
            pcall(function() c.mjob[id] = tonumber(e.mjob) end)
            c.ids[#c.ids + 1] = id
        end
    end

    table.sort(c.ids, function(a, b) return c.byId[a] < c.byId[b] end)
    ROSTER[pid] = c
    return c
end

-- the main job of a roster mate (the squad record), out or not: nil when unknown
function host.mjobOfId(player, id)
    local r = host.roster(player)
    return r and r.mjob and r.mjob[id] or nil
end

function host.forgetRoster(player) pcall(function() ROSTER[player:getID()] = nil end) end
-- command-time lookup (!gown load/stop/<slot>): always read the live roster, so a reorder or a new mate is seen at once
function host.idForSlot(player, slot)
    local r = host.roster(player, true)
    return r and r.bySlot[slot] or nil
end
-- tick-time lookup: cached; an id the cache does not know is re-read once (a mate added or moved within the cache window)
function host.slotForId(player, id)
    local r = host.roster(player)
    if r ~= nil and r.byId[id] == nil and os.time() - r.t >= 1 then r = host.roster(player, true) end
    return r and r.byId[id] or nil
end

-- the user-facing slot of a mate (nil when the map is unavailable)
function host.slotOf(mob)
    local id = host.keyOf(mob)
    if id == 0 then return nil end
    local master = nil
    pcall(function() master = mob:getMaster() end)
    return host.slotForId(master, id)
end

-- The owner switch is the master char var ADDON_OWN_<slot>. The old name GAMBITS_OWN_<slot> is still READ: a value found only there is moved
-- to the new name once (new written and read back, then the old one set to 0). Only the new name is ever written otherwise.
local OWN_NEW, OWN_OLD = 'ADDON_OWN_', 'GAMBITS_OWN_'

local function charNum(master, name)
    local ok, v = pcall(function() return master:getCharVar(name) end)
    return ok and tonumber(v) or 0
end

function host.ownerOf(master, slot)
    if master == nil or slot == nil then return 0 end
    local v = charNum(master, OWN_NEW .. slot)
    if v > 0 then return v end
    local old = charNum(master, OWN_OLD .. slot)
    if old > 0 then
        pcall(function() master:setCharVar(OWN_NEW .. slot, old) end)
        if charNum(master, OWN_NEW .. slot) == old then
            pcall(function() master:setCharVar(OWN_OLD .. slot, 0) end)   -- the one-time move is done; the old name is cleared
        end
        return old
    end
    return v
end

-- the same answer as ownerOf with ZERO writes: the old name is read but never moved. The revised squad.lua hooks ask owns() live, on every
-- spawn, possibly before loginState classified an older save, so that lookup must not write (ownerOf's one-time move stays with the callers
-- that act on the mate).
function host.ownerPeek(master, slot)
    if master == nil or slot == nil then return 0 end
    local v = charNum(master, OWN_NEW .. slot)
    if v > 0 then return v end
    local old = charNum(master, OWN_OLD .. slot)
    if old > 0 then return old end
    return v
end

-- write the owner switch and read it back; returns the value read back
function host.setOwner(master, slot, value)
    host.forgetRoster(master)
    pcall(function() master:setCharVar(OWN_NEW .. slot, value) end)
    if charNum(master, OWN_OLD .. slot) ~= 0 then   -- a leftover old value would win over a 0 written here
        pcall(function() master:setCharVar(OWN_OLD .. slot, 0) end)
    end
    return host.ownerOf(master, slot)
end

function host.isOwnedByGambits(mob)
    if not host.isMate(mob) then return false end
    local master = mob:getMaster()
    return master ~= nil and host.ownerOf(master, host.keyOf(mob)) == 1
end

-- the spawn hook marked her (ADDON_OWNED = 1, or the old GAMBITS_OWNED): Squads built nothing for her at the last call
function host.hookSeen(mob)
    local ok, v = pcall(function()
        local n = mob:getLocalVar('ADDON_OWNED')
        if n == 1 then return n end
        return mob:getLocalVar('GAMBITS_OWNED')   -- the old mark, set by a hook that was patched in before the rename
    end)
    return ok and v == 1
end

function host.party(player)
    local ok, list = pcall(function() return player:getPartyWithTrusts() end)
    local out = {}
    for _, e in pairs(ok and list or {}) do out[#out + 1] = e end
    return out
end

-- getPartyWithTrusts spans EVERY human party member: keep only the mates this player owns (getMaster() is the player, compared by
-- id). A nil or unreadable master is not ours.
local function ownedBy(player, e)
    local ok, yes = pcall(function()
        local m = e:getMaster()
        if m == nil then return false end
        local okA, a = pcall(function() return m:getID() end)
        local okB, b = pcall(function() return player:getID() end)
        if okA and okB and a ~= nil and b ~= nil then return a == b end
        return rawequal(m, player)   -- ids unreadable on a stripped-down entity: identity is all there is
    end)
    return ok and yes == true
end

host.ownedBy = ownedBy   -- this master's own body (not another player's Trust): the live-owner check asks it

function host.mates(player)
    local out = {}
    for _, e in ipairs(host.party(player)) do
        if host.isMate(e) and ownedBy(player, e) then out[#out + 1] = e end
    end

    return out
end

-- the mate with this KEY (database id) in the party
function host.mateOf(player, key)
    local mate
    for _, e in ipairs(host.mates(player)) do
        if host.keyOf(e) == key then mate = e end
    end

    return mate
end

-- Squads camp / pull state of a mate (status primitives, read only): SQUAD_CAMP ~= 0 = camped (Squads' controller holds her),
-- SQUAD_PULL_PHASE ~= 0 = she is out pulling or bringing the mob back. Unreadable = 0.
function host.campState(mob)
    local camp, pull = 0, 0
    if host.isMate(mob) then
        pcall(function() camp = mob:getLocalVar('SQUAD_CAMP') or 0 end)
        pcall(function() pull = mob:getLocalVar('SQUAD_PULL_PHASE') or 0 end)
    end

    return camp, pull
end

-- CAMP (status primitives, read only; Squads' C++ trust controller does the holding, run-out and pulling):
--   mate local vars SQUAD_CAMP (1 on), SQUAD_CAMP_X/Y/Z (the spot, encoded by squad.lua campEncode: value * 100 + 10000000, rounded),
--   SQUAD_PULL_PHASE (0 idle, 1 out pulling, 2 returning); master charvar SQUAD_CAMP_NOREST (1 = mates do not rest at camp).
-- Fail safe: anything unreadable or a spot that was never set -> camp off (no camp behavior).
local CAMP_OFFSET = 10000000
local function campDecode(n) return (n - CAMP_OFFSET) / 100 end

local function lvar(mob, k)
    local ok, v = pcall(function() return mob:getLocalVar(k) end)
    if ok and type(v) == 'number' then return v end
    return nil
end

function host.camp(mob)
    local off = { on = false, x = 0, y = 0, z = 0, pull_phase = 0, anyone_pulling = false, norest = false }
    if not host.isMate(mob) then return off end
    local phase = lvar(mob, 'SQUAD_PULL_PHASE') or 0
    local master = nil
    pcall(function() master = mob:getMaster() end)
    local anyone = phase ~= 0
    if master ~= nil and not anyone then
        for _, e in ipairs(host.mates(master)) do
            if (lvar(e, 'SQUAD_PULL_PHASE') or 0) ~= 0 then anyone = true end
        end
    end

    local norest = false
    if master ~= nil then
        local ok, v = pcall(function() return master:getCharVar('SQUAD_CAMP_NOREST') end)
        norest = ok and v == 1
    end

    off.pull_phase, off.anyone_pulling, off.norest = phase, anyone, norest
    local on = lvar(mob, 'SQUAD_CAMP')
    local x, y, z = lvar(mob, 'SQUAD_CAMP_X'), lvar(mob, 'SQUAD_CAMP_Y'), lvar(mob, 'SQUAD_CAMP_Z')
    if on ~= 1 or x == nil or z == nil or x == 0 or z == 0 then return off end
    return { on = true, x = campDecode(x), y = campDecode(y or CAMP_OFFSET), z = campDecode(z), pull_phase = phase, anyone_pulling = anyone, norest = norest }
end

function host.pullPhase(mob)
    local ok, v = pcall(function() return mob:getLocalVar('SQUAD_PULL_PHASE') end)
    return ok and (v or 0) or 0
end

-- Squads' camp spot on a mate, read even while her SQUAD_CAMP flag is cleared (the X/Z vars stay); nil when never set
function host.squadsCampSpot(mob)
    local okX, x = pcall(function() return mob:getLocalVar('SQUAD_CAMP_X') end)
    local okZ, z = pcall(function() return mob:getLocalVar('SQUAD_CAMP_Z') end)
    if not okX or not okZ or (x or 0) == 0 or (z or 0) == 0 then return nil end
    return { x = (x - 10000000) / 100, z = (z - 10000000) / 100 }
end

-- the same spot as the raw encoded vars (nil when never set or cleared), for equality checks
function host.squadsCampSpotRaw(mob)
    local okX, x = pcall(function() return mob:getLocalVar('SQUAD_CAMP_X') end)
    local okZ, z = pcall(function() return mob:getLocalVar('SQUAD_CAMP_Z') end)
    if not okX or not okZ or (x or 0) == 0 or (z or 0) == 0 then return nil end
    return { x = x, z = z }
end

function host.campNoRest(master)
    if master == nil then return false end
    local ok, v = pcall(function() return master:getCharVar('SQUAD_CAMP_NOREST') end)
    return ok and v == 1
end

-- SQUADS' CAMP RECORD (read only). squad.lua keeps the camp in a file-local table `camps[master id]`; the START gate and the Puller dropdown are
-- fields of that record, NOT mate local vars (no mate var carries them). squad.lua exports a read accessor for other modules:
--   xi.squad.campInfo(player) -> { zone, x, y, z, puller, pullerBot, state, paused, pulls, want } or nil (no camp, or another zone)
--   paused  true until START is pressed (!squad camp start / the Start button), false after it; pause sets it true again
--   puller  the puller's mate DATABASE id (SQUAD_ID); 0 = the player pulls himself (unless pullerBot is set: a bot player pulls)
--   state   'idle' | 'pulling' | 'fighting'
-- Found by reading the installed squad.lua (xi.squad.campInfo, camp command handler). The accessor is feature-detected and every call is
-- pcall-guarded; unreadable = nil. Limitation: it is not checked that campInfo is the same table the C++ controller obeys, that `paused`
-- flips on START and back on pause, and that `puller` follows the Puller dropdown.
function host.campInfo(master)
    if master == nil then return nil end
    local sq = rawget(_G, 'xi') ~= nil and xi.squad or nil
    local f = type(sq) == 'table' and sq.campInfo or nil
    if type(f) ~= 'function' then return nil end
    local ok, c = pcall(f, master)
    if ok and type(c) == 'table' then return c end
    return nil
end
host.caps.campInfo = true

-- true when the server has the squad orders of the Ask window (upstream v0.3.2: `!squad attack`, `!squad stop`): the squad command table is there and does not say
-- it lacks them (xi.squad.orders == false). NOT VERIFIED on the real engine: it reads the command table, never the command's own action list. Unknown = false, so
-- the window shows no Orders section rather than a button that does nothing.
function host.squadOrders()
    local ok, cmd = pcall(function() return xi.commands.squad end)
    if not ok or type(cmd) ~= 'table' or type(cmd.onTrigger) ~= 'function' then return false end
    local okO, off = pcall(function() return xi.squad ~= nil and xi.squad.orders == false end)
    return not (okO and off == true)
end
host.caps.squadOrders = true

-- true = a camp exists and START was pressed, false = a camp exists, not started (or paused), nil = unknown (no camp record readable)
function host.campStarted(master)
    local c = host.campInfo(master)
    if c == nil then return nil end
    return c.paused ~= true
end

-- the puller of the camp: key (mate database id), kind 'mate' | 'player' | 'bot', or nil, nil when there is no camp record
function host.pullerKey(master)
    local c = host.campInfo(master)
    if c == nil then return nil, nil end
    if c.pullerBot ~= nil and c.pullerBot ~= 0 then return c.pullerBot, 'bot' end
    local id = tonumber(c.puller) or 0
    if id == 0 then return 0, 'player' end
    return id, 'mate'
end

-- the puller's user slot (the Puller dropdown value): the mate's slot, 0 for the player, nil unknown
function host.pullerSlot(master)
    local key, kind = host.pullerKey(master)
    if key == nil then return nil end
    if kind == 'player' then return 0 end
    if kind == 'bot' then return -1 end
    return host.slotForId(master, key)
end

-- the camp spot: the Squads record when readable (plain numbers), else the encoded vars on the mate; nil when there is no camp
function host.campSpot(mob)
    local master = nil
    pcall(function() master = mob:getMaster() end)
    local c = host.campInfo(master)
    if c ~= nil and type(c.x) == 'number' and type(c.z) == 'number' then return { x = c.x, y = c.y or 0, z = c.z } end
    local cm = host.camp(mob)
    if cm.on then return { x = cm.x, y = cm.y, z = cm.z } end
    return nil
end

-- SQUAD_FLANK: the trust controller's own walk (trust_controller.cpp DoCombatTick, v0.3.10 tag 3a06bc673e lines 290 to 336): mode 1 = behind the foe
-- (nearPosition at RoamDistance * 0.8, about 1.2 yalms, unless already behind within 64 degrees), mode 2 = directly behind the foe's own target
-- (0.7 yalms behind it, when it and the foe are 0.5 to 3.5 apart), 0 = off. CODE READING (not an engine run): the controller reads the var for any
-- trust that has a battle target; it tests neither SQUAD_ID, ADDON_OWNED nor the job. So for an owned mate the var works when exactly one
-- writer sets it, and that is Gambits, because squad.lua gates squadThiefTick (the stock writer) on ADDON_OWNED == 0. The one exception is a
-- Thief that runs the stock walk (ADDON_THIEF == 1, below): squadThiefTick writes SQUAD_FLANK for her every tick, so Gambits must not write it
-- (one writer per variable) and host.flank refuses. The engine check owed (one owned BLM, `stand` behind the foe at 1.2, one owned THF with the
-- stock walk) is listed in the pull request; until it runs this is "set and reached by reading", not "verified in game".
host.caps.flank = true
function host.flank(mate, mode)
    if not host.caps.flank or mode == nil or not host.isMate(mate) then return false end
    if host.stockThief(mate) then return false end                 -- the stock thief tick is the writer of SQUAD_FLANK for her
    local ok = pcall(function() mate:setLocalVar('SQUAD_FLANK', mode) end)
    return ok
end

-- THE STOCK THIEF WALK for a Thief Gambits owns (step 5 of the Squads build-on plan). Stock squadThiefTick (squad.lua, v0.3.10 line 5869) is the
-- thief: it walks her (SQUAD_FLANK 1 behind the foe for Sneak Attack, 2 behind the foe's target for Trick Attack) and, with SQUAD_SATA_MANAGED set,
-- serves a REQUEST for the ability (squad_jobs.lua J.thiefManaged, line 544): the rule asks (SQUAD_SATA_REQ = ability id, SQUAD_SATA_REQ_AT = the second
-- it asked), the tick walks her and answers SQUAD_SATA_READY = the ability id when she stands right, and cancels the request after 8 s (then refuses a
-- new one for 10 s, SQUAD_SATA_BLOCK). Gambits only asks and, on READY, uses the ability: it writes stock variables only (SQUAD_SATA_MANAGED, SQUAD_SATA_REQ,
-- SQUAD_SATA_REQ_AT) and never SQUAD_FLANK for her.
-- squad.lua gates that tick on ADDON_OWNED == 0, so the OPT-IN patch thief_walk (tools/squads/patchset.py, apply_seam.py --only gambits_seam,gear_loader,thief_walk)
-- widens the gate for a mate with ADDON_THIEF == 1 and marks the file with the global SQUAD_SEAM_THIEF = { version = 1 }. Without the mark (the default patch set,
-- or a squad.lua patched before this change) nothing here acts and the Thief keeps her own Lua walk. ADDON_THIEF has one writer: host.setStockThief.
host.THIEF_SEAM_VERSION = 1
host.SA_ID, host.TA_ID = 44, 76                                      -- squad_jobs.lua J.SA, J.TA (xi.ja.SNEAK_ATTACK, xi.ja.TRICK_ATTACK)
local THF_JOB = 6

function host.thiefSeam()
    local s = rawget(_G, 'SQUAD_SEAM_THIEF')
    return type(s) == 'table' and s.version == host.THIEF_SEAM_VERSION
end

-- can this mate run the stock thief walk at all: a main-job Thief, the seam marked
function host.canStockThief(mate)
    if not host.thiefSeam() or not host.isMate(mate) then return false end
    local ok, job = pcall(function() return mate:getMainJob() end)
    return ok and job == THF_JOB
end

-- is the stock thief tick running for her right now (the gate var is set)
function host.stockThief(mate)
    if mate == nil then return false end
    local ok, v = pcall(function() return mate:getLocalVar('ADDON_THIEF') end)
    return ok and v == 1
end

-- switch the stock thief walk on or off for her. On: SQUAD_SATA_MANAGED = 1 (the stock tick then serves requests; no weapon skill hold: Gambits'
-- own weapon skill rows wait for a pending request). Off: everything the stock tick and the requests left is given back (flank, request, answer).
-- Returns true when the state is now as asked.
function host.setStockThief(mate, on)
    if on and not host.canStockThief(mate) then return false end
    if not on and not host.isMate(mate) then return false end
    if on == host.stockThief(mate) then return true end
    local ok = pcall(function()
        if on then
            mate:setLocalVar('SQUAD_SATA_MANAGED', 1)
            mate:setLocalVar('SQUAD_SATA_WSHOLD', 0)
            mate:setLocalVar('ADDON_THIEF', 1)
        else
            mate:setLocalVar('ADDON_THIEF', 0)
            for _, k in ipairs({ 'SQUAD_FLANK', 'SQUAD_SATA_REQ', 'SQUAD_SATA_REQ_AT', 'SQUAD_SATA_READY', 'SQUAD_SATA_TGT', 'SQUAD_SATA_MANAGED',
                                 'SQUAD_SATA_WSHOLD', 'SQUAD_WS_HOLD_UNTIL' }) do
                mate:setLocalVar(k, 0)
            end
        end
    end)
    return ok
end

local function lv(mate, name)
    local ok, v = pcall(function() return mate:getLocalVar(name) end)
    return ok and tonumber(v) or 0
end

-- the ability the stock tick is preparing for her (0 none), and the one she stands ready for (0 none)
function host.sataPending(mate) return lv(mate, 'SQUAD_SATA_REQ') end
function host.sataReady(mate) return lv(mate, 'SQUAD_SATA_READY') end

-- ask the stock tick to prepare an ability (host.SA_ID or host.TA_ID). Refused (false) when she does not run the stock walk, when another request is
-- pending (the first asker keeps it: two rows must not trade the request every tick), or while the stock back-off (SQUAD_SATA_BLOCK) runs.
-- true when the request stands (made now or already there).
function host.sataRequest(mate, ability, now)
    if ability ~= host.SA_ID and ability ~= host.TA_ID then return false end
    if not host.stockThief(mate) then return false end
    now = now or os.time()
    local req = lv(mate, 'SQUAD_SATA_REQ')
    if req == ability then return true end
    if req ~= 0 or now < lv(mate, 'SQUAD_SATA_BLOCK') then return false end
    return pcall(function()
        mate:setLocalVar('SQUAD_SATA_REQ', ability)
        mate:setLocalVar('SQUAD_SATA_REQ_AT', now)
    end)
end

-- ACTION SWITCHES (using Gambits turns Squads' actions off for that mate). Squads keeps four per-mate switches
-- (melee, ranged, ja, magic) as ONE master charvar SQUAD_SW_<mate id> = mask + 1 (bit 0 melee, 1 ranged, 2 ja, 3 magic; 1 = a set bit
-- is ON). A stored 0 means "never set" = all on; the all-off value is therefore 1. This is the number `!squad sw <slot> all off` writes.
-- Gambits writes the same number directly (no !squad call) and keeps the old value in its own charvar GOWN_SWSNAP_<id> as OLD + 1, so
-- that 0 can mean "nothing saved" while an old never-set 0 is still restorable (stored 1, restored to 0).
-- Only the stored number changes. Squads applies melee-off to a live mate only inside its own !squad sw handler, and its spawn setup is
-- skipped for an owned mate, so there is nothing more to apply here; casters' auto-attack is already set by the engine (setupOwned).
-- Unreadable (no Squads, the call fails) = no-op, never an error.
local SW_PREFIX, SW_SNAP_PREFIX, SW_ALL_OFF = 'SQUAD_SW_', 'GOWN_SWSNAP_', 1

local function swRead(player, name)
    if player == nil then return nil end
    local ok, v = pcall(function() return player:getCharVar(name) end)
    if not ok then return nil end
    if v == nil then return 0 end
    if type(v) ~= 'number' then return nil end
    return v
end

local function swWrite(player, name, value)
    return pcall(function() player:setCharVar(name, value) end)
end

-- 'off' every switch is off now, 'on' anything else, '?' unreadable
function host.switchesState(player, id)
    local raw = swRead(player, SW_PREFIX .. tostring(id))
    if raw == nil then return '?' end
    return raw == SW_ALL_OFF and 'off' or 'on'
end

-- the stored switch number as Squads wrote it (nil unreadable); squadWatch compares it between passes to see the player's own change
function host.switchesRaw(player, id)
    return swRead(player, SW_PREFIX .. tostring(id))
end

-- B11: Gambits no longer writes Squads' SQUAD_SW_<id> at all. A stopped or loaded mate is marked by GOWN_IDLE_<id> only, so the
-- Squads Actions switch shows what the player set, Squads never reads Actions OFF for an owned mate (it sets SQUAD_IDLE, which freezes
-- follow) and Stop all leaves her following. This word is kept for the old callers:
--   'untouched' nothing written (the normal case), 'restored' / 'left' a snapshot an older build saved was found: it is put back once
--   (or left alone when the player changed the value since), 'unreadable' no usable switch value
function host.switchesOff(player, id)
    local raw = swRead(player, SW_PREFIX .. tostring(id))
    if raw == nil then return 'unreadable' end
    local snap = swRead(player, SW_SNAP_PREFIX .. tostring(id)) or 0
    if snap ~= 0 then return host.switchesRestore(player, id) end
    return 'untouched'
end

-- `!gown squads off` (the one place Gambits writes Squads' switches): all four off, the old value kept once as OLD + 1 in GOWN_SWSNAP_<id>.
-- Returns 'off' (written), 'already' (was all off, nothing saved) or 'unreadable'. `!gown squads on` is host.switchesRestore.
function host.switchesAllOff(player, id)
    local raw = swRead(player, SW_PREFIX .. tostring(id))
    if raw == nil then return 'unreadable' end
    if raw == SW_ALL_OFF then return 'already' end
    if (swRead(player, SW_SNAP_PREFIX .. tostring(id)) or 0) == 0 then swWrite(player, SW_SNAP_PREFIX .. tostring(id), raw + 1) end
    if not swWrite(player, SW_PREFIX .. tostring(id), SW_ALL_OFF) then return 'unreadable' end
    return 'off'
end

-- `!gown squads on`: all four Squads switches ON, the number Squads' own Actions ON button / `!squad sw <slot> all on` writes (0 = never set =
-- all on). No snapshot is replayed: whatever the player had set before is replaced by all-on, and any snapshot an older build kept is dropped.
-- Returns 'on' (written), 'already' (was all on), 'unreadable'.
function host.switchesAllOn(player, id)
    local raw = swRead(player, SW_PREFIX .. tostring(id))
    if raw == nil then return 'unreadable' end
    if (swRead(player, SW_SNAP_PREFIX .. tostring(id)) or 0) ~= 0 then swWrite(player, SW_SNAP_PREFIX .. tostring(id), 0) end
    if raw == 0 then return 'already' end
    if not swWrite(player, SW_PREFIX .. tostring(id), 0) then return 'unreadable' end
    return 'on'
end

-- put the snapshot back, but only while the value is still the one we wrote. Returns:
--   'restored', 'left' (the player changed it since: left alone, snapshot dropped), 'none' (nothing saved), 'unreadable'
function host.switchesRestore(player, id)
    local name, snapName = SW_PREFIX .. tostring(id), SW_SNAP_PREFIX .. tostring(id)
    local snap = swRead(player, snapName)
    if snap == nil then return 'unreadable' end
    if snap == 0 then return 'none' end
    local raw = swRead(player, name)
    if raw == nil then return 'unreadable' end
    swWrite(player, snapName, 0)
    if raw ~= SW_ALL_OFF then return 'left' end
    swWrite(player, name, snap - 1)
    return 'restored'
end

-- weapon skills of a called mate (Squad C++ pair, the one exception; see DEPENDENCIES.md)
function host.wsList(mob)
    local f = rawget(_G, 'GetSquadWeaponSkillIds')
    if type(f) ~= 'function' then return nil end
    local ok, list = pcall(f, mob)
    if not ok or type(list) ~= 'table' then return nil end
    return list
end

function host.wsSelect(mob, wsId)
    local f = rawget(_G, 'SquadApplyWeaponSkills')
    if type(f) ~= 'function' then return nil end
    local ok, usable = pcall(f, mob, wsId)
    if not ok then return false end
    return usable == true
end

function host.wsAvailable()
    return type(rawget(_G, 'GetSquadWeaponSkillIds')) == 'function' and type(rawget(_G, 'SquadApplyWeaponSkills')) == 'function'
end
host.caps.wsSelect = true

-- call the squad again (so the spawn hook runs) through gown_recall (R.all -> count, or nil, reason). Returns count, available, reason
local recallMod
function host.recaller()
    if recallMod == nil then
        local ok, R = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_recall')
        recallMod = (ok and type(R) == 'table' and type(R.all) == 'function') and R or false
    end

    return recallMod or nil
end

function host.recallAll(player)
    host.forgetRoster(player)
    local R = host.recaller()
    if R == nil then return 0, false, 'gown_recall_missing' end
    local ok, n, why = pcall(R.all, player)
    if not ok then return 0, false, tostring(n) end
    if n == nil then return 0, false, tostring(why) end
    return tonumber(n) or 0, true
end

-- SHARED FACTS (read only, gown_facts.lua): a mate's Squads record (GetSquad entry), her saved sub job, the gear Squads puts on her for
-- her main job, and the squad collection (GetSquadUnlocks: the gear the player gave the squad). nil when unreadable.
local function mateRecord(player, key)
    local f = rawget(_G, 'GetSquad')
    if type(f) ~= 'function' or player == nil then return nil end
    local ok, list = pcall(f, player:getID())
    if not ok or type(list) ~= 'table' then return nil end
    for _, e in pairs(list) do
        local hit = false
        pcall(function() hit = tonumber(e.id) == key end)
        if hit then return e end
    end
    return nil
end

function host.mateSubRecord(player, key)
    local e = mateRecord(player, key)
    if e == nil then return nil end
    local ok, s = pcall(function() return tonumber(e.sjob) end)
    return ok and s or nil
end

function host.mateGear(player, key)
    local e = mateRecord(player, key)
    if e == nil then return nil end
    local out = {}
    local ok = pcall(function()
        local worn = e.equip and e.equip[e.mjob]
        if type(worn) ~= 'table' then return end
        for slot, id in pairs(worn) do
            if type(slot) == 'number' and slot >= 0 and slot <= 15 then out[slot] = tonumber(id) end
        end
    end)
    return ok and out or nil
end

local COLL = keep('host.COLL')
function host.squadCollection(player)
    local f = rawget(_G, 'GetSquadUnlocks')
    if type(f) ~= 'function' or player == nil then return nil end
    local pid = player:getID()
    local c = COLL[pid]
    if c ~= nil and os.time() - c.t < 10 then return c.set end
    local ok, set = pcall(f, pid)
    if not ok or type(set) ~= 'table' then return nil end
    COLL[pid] = { t = os.time(), set = set }
    return set
end
host.caps.facts = true

-- MATE GEAR (read only, display): how many equipment slots carry stats on this mate right now, and where they come from.
-- Every mate, Squads-run or Gambits-owned, idle or active, is dressed by the same Squads call: callMate projects her saved gear for
-- her main job (squad_equipment.projectSpawnGear) and the native SpawnSquadMate applies it (applyEquipment: item mods, weapon damage,
-- delay, hit count, dual wield) BEFORE the onMobSpawn script runs. The owned branch of that script only skips the rows. So the count
-- here mirrors that projection: saved slots 0..15 (the starter mark 255 is not gear), an item the game knows, and under a Level Sync
-- (her level below her own job level, SQUAD_OWN) armour above her level gives no stats while weapons and ammo (0..3) always do.
-- Returns n, 'squads' (the Squads loader) or nil, '-' when unreadable. Cached per mate entity for 30 s (gear changes only at a call).
local GEAR = keep('host.GEAR')
function host.mateGearCount(player, key, mob)
    if player == nil or key == nil then return nil, '-' end
    local eid = 0
    if mob ~= nil then pcall(function() eid = mob:getID() end) end
    local c = GEAR[key]
    if c ~= nil and c.eid == eid and os.time() - c.t < 30 then return c.n, c.src end
    local worn = host.mateGear(player, key)
    if worn == nil then return nil, '-' end
    local lvl, own = nil, nil
    if mob ~= nil then
        pcall(function() lvl, own = mob:getMainLvl(), mob:getLocalVar('SQUAD_OWN') end)
    end
    local synced = lvl ~= nil and own ~= nil and own > 0 and lvl < own
    local info = rawget(_G, 'GetSquadItemInfo')
    local n = 0
    for slot = 0, 15 do
        local id = tonumber(worn[slot])
        if id ~= nil and id > 0 then
            local ok, it = false, nil
            if type(info) == 'function' then ok, it = pcall(info, id) end
            local valid = not ok or type(it) ~= 'table' or it.valid ~= false     -- unreadable item data: count it (Squads applies it)
            local ilvl = (ok and type(it) == 'table' and tonumber(it.level)) or 0
            if valid and (not synced or slot <= 3 or ilvl <= lvl) then n = n + 1 end
        end
    end
    GEAR[key] = { eid = eid, t = os.time(), n = n, src = 'squads' }
    return n, 'squads'
end

return host
