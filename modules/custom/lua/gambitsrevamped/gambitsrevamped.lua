-----------------------------------
-- Gambits Revamped (U2). Built on U1 gambits_own.lua (md5 b7544272fa930a58ddb84d4269890264, proven in game:
-- Bard cycle). A mate that Gambits owns is run by this module only; Squads builds nothing for her (squad.lua spawn hook, owner > 0).
--   owner charvar ADDON_OWN_<slot> on the master: 1 = Gambits runs the mate, 2 = Gambits owns but holds, 0 = Squads.
--   !gown load <slot|all> [starter|standard|full]   the job's tier rows, defaults set, Gambits owns her (owner 1); all = every mate whose job has a file; one line, never a squad call
--   !gown stop <slot|all> owner stays 1 (Gambits keeps her, idle: no rows), her Squads action switches stay OFF: she follows and does nothing
--   !gown hold <slot>     owner -> 2 (owned, does nothing), switches off the same way
--   !gown release <slot|all>  the ONLY command that gives a mate to Squads (owner 0); her Squads switches stay as they are
--   !gown mode [gambits|squads]  gambits (default once any load happened): every squad mate is owned, idle until a Rule Set is loaded
-- "Nothing should revert until you turn on actions for Squads. NOTHING should automatically roll back over to Squads."
-- Ownership is persistent (logins, zones, restarts, dismiss/call): only a Squad Action turned on (squadWatch) or !gown release hands her back.
--   !gown restore <slot|all>  put back the Squads action switches saved at load (explicit only)
--   !gown <slot> on|off   (U1)    !gown on|off <slot>
--   !gown list   !gown status [slot]   !gown row <slot> <rowId> on|off   !gown set/show <slot> <row> ...   !gown debug
-- Jobs: gown_jobs/<JOB>.lua (BRD WHM BLM THF SAM PLD NIN RNG RDM SCH), each loaded with pcall; a missing file is fine and is logged once.
-- Helpers and the U1 Bard engine: gown_common.lua. Machine replies for the UI: [gown-status] [gown-row] [gown-ack] [gown-error]
-- (docs/UI_ENGINE_CONTRACT.md), to the player and to the server log.
-- One init.txt line: custom/lua/gambitsrevamped/gambitsrevamped.lua (gown_common.lua, gown_host.lua, gown_recast.lua, gown_recast_data.lua and gown_jobs/
-- sit next to it and are required, not listed).
-----------------------------------
require('modules/module_utils')
-----------------------------------
-- hot reload (gown_reload.lua): a re-run of this file checks every gown_* file, then re-requires them; a broken one raises here and the old code stays live
local okRL, RL = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_reload')
if okRL and type(RL) == 'table' then RL.onRun() else RL = nil end
local m = {}      -- (pull-off step 2) a plain table, as upstream's own override-free files do: this file overrides nothing, and a Module:new with no overrides logs "No overrides declared" at error level

GAMBITS_OWN = GAMBITS_OWN or {}
local O = GAMBITS_OWN
-- (pull-off step 3) the neutral global the Squads hooks ask (ADDON_OWNER.owns). Upstream's addon_owner.lua stub defines the table: it is FILLED IN PLACE
-- (owns set, the stub flag cleared), never replaced, so a field their stub gains later and any other holder of the table keep working. Only when no table exists
-- (their tree has no stub) do we define it.
if type(_G.ADDON_OWNER) ~= 'table' then ADDON_OWNER = {} end
O.AO = ADDON_OWNER
O.AO.stub = nil
-- intended: the stub's own `owns` (addon_owner.lua) is overridden in place by this one, on purpose
---@diagnostic disable-next-line: duplicate-set-field
O.AO.owns = function(player, mate) return GAMBITS_OWN.owns(player, mate) end      -- through GAMBITS_OWN: a hot reload swaps the body
O.every = 1000
O.debug = false

-- the engine build id (the package build replaces 'dev' with the git short hash); !gown version prints it with the seam version
O.BUILD = 'dev'
local HELP = {
    'commands:',
    '  !gown load <slot|all> [starter|standard|full]   take a mate (owner 1); no squad call (all: every mate with a gambit file)',
    '  !gown stop <slot|all>                                give her back to Squads (owner 0): Squads runs her now, or after her next call if she was not out; off all = stop all',
    '  !gown hold <slot|all>                                Stopped, still Gambits (owner 2): Squad actions stay off, she only follows; load or Activate her again to run rows',
    '  !gown release <slot|all>                             give her to Squads (owner 0); her Squad Action switches stay as they are',
    '  !gown mode [gambits|squads]                          gambits: every squad mate Gambits-owned (Stopped until a Gambit List is loaded) | squads: Squads defaults for all',
    '  !gown restore <slot|all>                             put back the Squads action switches saved at load',
    '  !gown <slot> on|off | on|off <slot>                  owner switch (U1)',
    '  !gown status [slot] [machine|head]                   one line per mate (machine: no human lines, head: one line)',
    '  !gown list [slot]                                    one line per mate | with a slot: her line and her rows',
    '  !gown <slot>                                         her one line',
    '  !gown push on|off                                    send one [gown-status] line only when a slot changes (the menu asks for it; default off)',
    '  !gown orders                                         does the server have the squad orders (!squad attack, !squad stop)? one [gown-orders] on=0|1 ask=0|1 line',
    '  !gown battle [machine]                               the battlefield you stand in: [gown-battle] in=0|1 and, inside one, its encounter list',
    '  !gown row <slot>|player <row> on|off                 switch one row (eat_food and rest too)',
    '  !gown set <slot> <row> <key> <value|default> | show <slot> <row>   row settings (show lists the defaults too)',
    '  !gown rule set <slot> <row> [action=<id>(k=v) target=<rule> when=<c>(k=v);!<c> on=0|1 level=<n> <arg>=<v>]   change a row live',
    '  !gown rule add <slot> <row> [after=<row>] [from=<row>] [id=<new>] [...] | move <slot> <row> up|down|to=<n> | del|reset <slot> <row>',
    '  !gown rules show|clear <slot> | load <slot> [file]     her stored edits (load: a gambit text file in the server rulesets folder)',
    '  !gown player <JOB> on|off | status | suggest         the player character (advisory only)',
    '  !gown recast <slot> | scale <pct> | margin <s>       recast ledger',
    '  !gown wiring [status] | hygiene on|off | ws on|off   engine wiring switches (default on; off = stock): hygiene = old engine rows come off at take-over and Stop; ws = Squads leaves her weapon skill settings alone (needs the squad.lua seam lines)',
    '  !gown camp [status]   the Squads camp (read only)',
    '  !gown facts <slot|player> [machine]                  shared facts: identity, effective sub job, stats, gear equipped vs owned',
    '  !gown why on|snap|off (why a row did not run: [gown-why] lines in the server log, off after 15 min) | debug | debug report (read only: what the engine sees for your mates) | help | version | reload (GM: syntax check, then the server re-runs the engine files without a restart)',
}

local okH, loadedH = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_common')
if not okH or type(loadedH) ~= 'table' then
    print('[gown] error: gown_common did not load: ' .. tostring(loadedH))
    loadedH = nil
end
local H = loadedH --[[@as table]]

O.H = H
O.reload = RL
-- Durable guard: it prevents automatic snapshot restoration after an explicit
-- Squads Actions OFF. The reload helper includes gown_* modules.
O.SQUAD_OFF = require('modules/custom/lua/gambitsrevamped/gown_squad_actions_latch')
local host = (H ~= nil and H.host or nil) --[[@as table]]

-- the gambit vocabulary (gown_rows.lua): the data row interpreter and the once-a-second hate service pass. Optional: without it nothing
-- below runs. (The built-in shared hold rows wait_for_tank and back_off are retired: Squads owns those holds)
local okV, V = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_rows')
local vocab = (okV and type(V) == 'table') and V or nil
O.vocab = vocab
-- SHARED FACTS (gown_facts.lua, read only): identity, effective sub job (support job quest), stats, gear. Without it no sub row runs.
local okF, loadedFacts = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_facts')
local FACTS = (okF and type(loadedFacts) == 'table') and loadedFacts or nil
O.facts = FACTS
local function effSub(mob, master)
    if FACTS == nil then return 0 end
    return (FACTS.effectiveSub(mob, master))
end
-- the server log by default: errors only; every other [gown] note prints under !gown debug (see gown_common's say)
local say = function(text)
    text = tostring(text)
    if O.debug or text:find('^error') then print('[gown] ' .. text) end
end

-- live rule edits per mate (`!gown rule ...`, `!gown rules ...`): gown_rules.lua lays the stored edits over the job's shipped rows. Optional.
local okGR, GR = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_rules')
if not okGR or type(GR) ~= 'table' or vocab == nil then
    if not okGR then print('[gown] error: gown_rules did not load: ' .. tostring(GR)) end
    GR = nil
end
O.rules = GR

-- the mates adjust their own rows to the party's make-up (gown_adapt.lua, docs/design/PARTY_ADAPTATION.md). Optional: without it nothing adapts.
do
    local okAD, AD = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_adapt')
    if okAD and type(AD) == 'table' and H ~= nil then O.ADAPT = AD.init(H)
    elseif H then H.ADAPT = nil end
end

-- the battlefield read and the encounter lists (gown_battle.lua, docs/BATTLEFIELD_GAMBITS.md). Optional: without it no encounter list runs.
local okBF, loadedBF = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_battle')
local BF = (okBF and type(loadedBF) == 'table' and vocab ~= nil) and loadedBF or nil
if BF ~= nil then BF.init({ R = vocab, H = H }) end
O.battle = BF

-- the Squad Speaker (gown_speak.lua, docs/SQUAD_SPEAKER.md): the mates speak in party chat from `say` gambit rows. The speech rows are shared by every
-- job, listed in the Speech tab, all OFF; nothing is said unless one is switched on AND the mate's speech switch is on (`!gown speak <slot> on`).
local okSP, loadedSPK = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_speak')
local SPK = (okSP and type(loadedSPK) == 'table') and loadedSPK or nil
O.speak = SPK
local SPEECH = {}
if SPK ~= nil and vocab ~= nil then
    local okB, built = pcall(vocab.buildAll, SPK.rowSpecs())
    if okB and type(built) == 'table' then SPEECH = built end
end

-- the party request lines (party_requests.lua, docs/design/PARTY_REQUESTS.md): "Party request: cast Sneak on whoever asks for it." and its kin, shared by
-- the casters, ON by default (a request is the player's own words). Condition party_request is true only while the request router gave this mate one.
-- Optional: without the module there are no such lines.
local okPR, PRQ = pcall(require, 'modules/custom/lua/gambitsrevamped/party_requests')
PRQ = (okPR and type(PRQ) == 'table' and PRQ.rowSpecs ~= nil) and PRQ or nil
O.requests = PRQ
local REQUEST = {}
if PRQ ~= nil and vocab ~= nil and H ~= nil then
    pcall(PRQ.register, vocab, H)
    local okB, built = pcall(vocab.buildAll, PRQ.rowSpecs())
    if okB and type(built) == 'table' then REQUEST = built end
end

-- the host layer without gown_common: gown_host.lua does not depend on it, so stop/off/hold can still hand a mate back when the engine
-- is dead (review: with H == nil every command was refused and an owned mate stayed an inert trust)
local fallbackHost
local function getHost()
    if host ~= nil then return host end
    if fallbackHost == nil then
        local ok, h = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_host')
        fallbackHost = (ok and type(h) == 'table' and type(h.idForSlot) == 'function' and type(h.setOwner) == 'function') and h or false
    end

    return fallbackHost or nil
end

-- setLocalVar stores a uint32: a negative value wraps to about 4.29e9. Every position kept in a local var is stored with a positive
-- offset (coordinates*10 are far inside +-1e6) and decoded on read. Same idea as CAMP_ENC and MOD_OFF.
local POS_OFF = 10000000
local function posDec(n) return (n or 0) - POS_OFF end
local dbg = function(text) if O.debug then print('[gown] ' .. text) end end

-- Squads' per-mate action switches (host adapter only): Gambits runs her, so they are off for her; stop gives the snapshot back.
-- The words come from host.switchesOff / switchesRestore; an old host or no Squads is a no-op with a debug note, never an error.
-- (declared here so the restore helper below can see it; squadWatch reads it)
local SWSEEN = {}      -- ['<player id>:<mate key>'] = the Squads switch state squadWatch saw last ('on' | 'off' | '?'), runtime only; ['<..>#raw'] = the stored number (B11)
-- A restore Gambits does itself (an older build's snapshot put back) changes SQUAD_SW from all-off to the old value. squadWatch must not read
-- that as the player turning an Action on, so record the restored state as already seen.
local function swSeenRestored(player, key)
    local h = getHost()
    if h == nil or type(h.switchesRaw) ~= 'function' then return end
    pcall(function()
        local sk = tostring(player:getID()) .. ':' .. tostring(key)
        SWSEEN[sk] = 'on'
        SWSEEN[sk .. '#raw'] = h.switchesRaw(player, key)
    end)
end

local function swOff(player, key)
    -- Never replay a saved switch snapshot over an explicit Squads Actions OFF.
    -- Unknown latch storage is fail-closed for this automatic path.
    local latch = O.SQUAD_OFF.is_off(player, key)
    if latch == true then return 'latched' end
    if latch == nil then return 'unreadable' end
    local h = getHost()
    if h == nil or type(h.switchesOff) ~= 'function' then return 'unavailable' end
    local ok, r = pcall(h.switchesOff, player, key)
    r = ok and tostring(r) or 'unreadable'
    if r == 'restored' then swSeenRestored(player, key) end
    if r == 'untouched' then dbg(string.format('slot %s: Squads action switches left untouched (Gambits marks her with GOWN_IDLE only)', tostring(key)))
    elseif r == 'restored' then dbg(string.format('slot %s: Squads action switches restored from an older Gambits snapshot (one time)', tostring(key)))
    else dbg(string.format('slot %s: Squads action switches not changed (%s)', tostring(key), r)) end
    return r
end

local function swRestore(player, key)
    -- restore and mode changes are not Actions ON. They must not undo the
    -- player's explicit OFF latch; only !gown squads on (or a confirmed Squads
    -- Actions ON observed by squadWatch) clears it.
    local latch = O.SQUAD_OFF.is_off(player, key)
    if latch == true then return 'latched' end
    if latch == nil then return 'unreadable' end
    local h = getHost()
    if h == nil or type(h.switchesRestore) ~= 'function' then return 'unavailable' end
    local ok, r = pcall(h.switchesRestore, player, key)
    r = ok and tostring(r) or 'unreadable'
    if r == 'restored' then swSeenRestored(player, key) end
    if r == 'restored' then dbg(string.format('slot %s: Squads action switches restored to what they were before Gambits', tostring(key)))
    elseif r == 'left' then dbg(string.format('slot %s: Squads action switches were changed after Gambits took her; left as the player set them', tostring(key)))
    else dbg(string.format('slot %s: Squads action switches not restored (%s)', tostring(key), r)) end
    return r
end

-- Squad Actions OFF belongs to the mates SQUADS runs. An owned mate that is not Active (Ready, Stopped, dismissed) behaves like stock XI Forever:
-- no OFF latch, no snapshot, her four switches at the stock all-on value. This is the one way back: the explicit `!gown squads on`, Stop,
-- Dismiss all (forget), a mate taken Ready, and the once-a-second migration of an old latch all call it. It never changes ownership: the
-- written value is recorded as already seen, so squadWatch does not read it as the player turning an Action on (that would resume or release her).
-- Returns the latch word ('off_cleared' | 'already' | 'unreadable' ...) and the switch word ('on' | 'already' | 'unreadable' | 'unavailable').
function O.squadStock(player, key)
    local cleared, why = O.SQUAD_OFF.set_off(player, key, false)
    if not cleared then return why, 'unchanged' end
    local h = getHost()
    local r = 'unavailable'
    if h ~= nil and type(h.switchesAllOn) == 'function' then
        local raw = type(h.switchesRaw) == 'function' and h.switchesRaw(player, key) or nil
        local snap = 0
        pcall(function() snap = tonumber(player:getCharVar('GOWN_SWSNAP_' .. tostring(key))) or 0 end)
        -- only a mate that is all-off or still carries a snapshot is touched: any other switch value is the player's own and stays
        if raw == 1 or snap ~= 0 then
            local ok, w = pcall(h.switchesAllOn, player, key)
            r = ok and tostring(w) or 'unreadable'
        else
            r = 'already'
        end
        swSeenRestored(player, key)
    end
    dbg(string.format('slot %s: Squad Actions stock again (latch %s, switches %s)', tostring(key), tostring(why), r))
    return why, r
end

-- "When I turn off a gambit, they should do NOTHING until we re-enable a Squad Action." Stop, hold, off and the UI Stop
-- leave her four Squads action switches (melee, ranged, ja, magic: bits 0..3 of SQUAD_SW_<id>) OFF and never put the
-- snapshot back by themselves. There is no follow bit: following the master is the C++ trust controller's roam tick, which no switch
-- gates, so she still follows. The mark GOWN_IDLE_<id> = 1 (master charvar) says "owned, idle"; squadWatch drops it (and gives her to
-- Squads) once the player turns a Squad Action on. `!gown restore` puts the old switches back on request. Melee off is applied in place
-- (setAutoAttackEnabled(false), localvar GOWN_AAOFF), since a stop no longer calls the squad again. There is no login handback any more.
local IDLE_TEXT = '%s: Stopped (still Gambits): follows you, nothing else until you load a Gambit List or turn a Squad Action on'
-- Stop hands her back to Squads; what happens next, in plain words
O.STOCK_TEXT = 'GambitsRevamped: %s Stopped. Squads runs her again after your next call.'
O.STOCK_NOW = 'GambitsRevamped: %s Stopped. Squads runs her again now.'
O.STOCK_NORULES = 'GambitsRevamped: %s Stopped. Squads has no rules for her job, so nothing was built: dismiss her and call her once (her, not the squad) for Squads to run her.'
local function idleName(player, key)
    local h = getHost()
    local mate = (h ~= nil and h.mateOf(player, key) or nil) --[[@as table]]
    local ok, n = pcall(function() return mate:getPacketName() end)
    if mate ~= nil and ok and n ~= nil then return n, mate end
    local slot = h ~= nil and h.slotForId(player, key) or nil
    return 'slot ' .. tostring(slot or key), mate
end

local function meleeOffInPlace(mate)
    if mate == nil then return end
    pcall(function()
        mate:setAutoAttackEnabled(false)
        mate:setLocalVar('GOWN_AAOFF', 1)
    end)
end

-- Ready is not an active row's time-limited wait. Renew the existing native
-- engage/WS gate without using SQUAD_IDLE (which also stops stock following).
local function readyGate(mate, hold)
    if H == nil or mate == nil then return end
    pcall(function()
        if not hold then
            if mate:getLocalVar('GOWN_READYGATE') == 1 then
                H.gateClear(mate)
                mate:setLocalVar('GOWN_READYGATE', 0)
            end
        elseif mate:getLocalVar('SQUAD_ID') ~= 0 and H.gateEngine(mate) == 'built_in' then
            if H.gateSet(mate, H.GATE.ENGAGE + H.GATE.WS, true) then
                mate:setLocalVar('GOWN_READYGATE', 1)
            end
        end
    end)
end

local function idleMate(player, key)
    -- a mate that is only Ready/Stopped is never latched Squad Actions OFF (see O.squadStock)
    if O.SQUAD_OFF.is_off(player, key) == true then O.squadStock(player, key) end
    local word = swOff(player, key)
    pcall(function() player:setCharVar('GOWN_IDLE_' .. tostring(key), 1) end)
    pcall(function() if (player:getCharVar('GOWN_WANT_' .. tostring(key)) or 0) ~= 0 then player:setCharVar('GOWN_WANT_' .. tostring(key), 0) end end)   -- a stop cancels a pending "come out Active"
    pcall(function() player:setLocalVar('GOWN_LSR_' .. tostring(key), 0) end)   -- a stop (or any Ready) cancels the login restore of this session
    pcall(function() if (player:getCharVar('GOWN_ACTSNAP_' .. tostring(key)) or 0) ~= 0 then player:setCharVar('GOWN_ACTSNAP_' .. tostring(key), 0) end end)   -- a stop (Stop all, Deactivate Gambits Revamped, one mate's Stop) forgets the durable Active note
    local name, mate = idleName(player, key)
    meleeOffInPlace(mate)
    if mate ~= nil and H ~= nil and H.OM ~= nil then pcall(H.OM.release, mate) end       -- (own movement) a stopped mate follows by the stock controller again
    if mate ~= nil and H ~= nil then pcall(H.stripRows, mate, 'take-over') end      -- (Wiring step 1, audit step 2) a mate taken Stopped never reaches setupOwned: her old engine rows go here
    if O.owns(player, mate) then readyGate(mate, true) end
    if mate ~= nil then pcall(function() mate:setLocalVar('GOWN_SEEN', 1) end) end   -- this entity already came out Ready (see readyOnCall)
    return word, name, mate
end

local function idleClear(player, key)
    pcall(function()
        if (player:getCharVar('GOWN_IDLE_' .. tostring(key)) or 0) ~= 0 then player:setCharVar('GOWN_IDLE_' .. tostring(key), 0) end
    end)
    local ok, idle = pcall(function() return player:getCharVar('GOWN_IDLE_' .. tostring(key)) end)
    if ok and (idle or 0) == 0 then
        local _, mate = idleName(player, key)
        readyGate(mate, false)
    end
end

-- persistent ownership. GOWN_IDLE_<id> = 1 now also means "owned by Gambits, no rows" (stop, a mate taken in gambits
-- mode that has no Rule Set loaded yet, every owned mate at login until a load in that session: loginIdle): the loop runs no row for her, the seam still marks her owned at every call. GOWN_REL_<id> = 1:
-- she was explicitly given to Squads (!gown release, or a Squad Action turned on), so gambits mode does not take her again until she is
-- loaded. GOWN_MODE (master charvar): 0 never set (fresh install: Squads until the first load), 1 gambits, 2 squads.
local function isIdle(player, key)
    local ok, v = pcall(function() return player:getCharVar('GOWN_IDLE_' .. tostring(key)) end)
    return ok and (v or 0) ~= 0
end

local function released(player, key)
    local ok, v = pcall(function() return player:getCharVar('GOWN_REL_' .. tostring(key)) end)
    return ok and (v or 0) ~= 0
end

local function setReleased(player, key, on)
    pcall(function()
        local want = on and 1 or 0
        if (player:getCharVar('GOWN_REL_' .. tostring(key)) or 0) ~= want then player:setCharVar('GOWN_REL_' .. tostring(key), want) end
    end)
end

local function modeOf(player)
    local ok, v = pcall(function() return player:getCharVar('GOWN_MODE') end)
    return (ok and v == 1) and 'gambits' or 'squads'
end

-- the first load (or Activate) switches a fresh install to gambits mode; an explicit `!gown mode squads` (2) is kept
local function modeOnLoad(player)
    pcall(function() if (player:getCharVar('GOWN_MODE') or 0) == 0 then player:setCharVar('GOWN_MODE', 1) end end)
end
O.isIdle, O.modeOf = isIdle, modeOf

-----------------------------------
-- job registry
-----------------------------------
local JOB_ORDER = { 'BRD', 'WHM', 'BLM', 'THF', 'SAM', 'PLD', 'NIN', 'RNG', 'RDM', 'SCH', 'WAR', 'MNK', 'DRK', 'DRG', 'BST', 'SMN', 'BLU', 'COR', 'DNC', 'GEO', 'RUN' }
local JOB_IDS = { BRD = 10, WHM = 3, BLM = 4, THF = 6, SAM = 12, PLD = 7, NIN = 13, RNG = 11, RDM = 5, SCH = 20, WAR = 1, MNK = 2, DRK = 8, DRG = 14, BST = 9, SMN = 15, BLU = 16, COR = 17, DNC = 19, GEO = 21, RUN = 22 }
local JOB_NAMES = {}
for k, v in pairs(JOB_IDS) do JOB_NAMES[v] = k end
local TIERS = { 'Beginner', 'Intermediate', 'Advanced' }
local TIER_N = { beginner = 1, intermediate = 2, advanced = 3, starter = 1, standard = 2, full = 3 }   -- typed words: the old and the new level words both work
-- what the player READS for a level: Starter / Standard / Full. The data keys (tiers.Beginner ..., tier=) keep their names.
local TIER_SHOW = { Beginner = 'Starter', Intermediate = 'Standard', Advanced = 'Full' }
local function tierShow(t) return TIER_SHOW[tostring(t)] or tostring(t) end
O.tierShow = tierShow

O.jobs = {}        -- [jobId] = definition
O.missing = {}     -- [JOB] = reason ('not installed' or 'broken: ...')
O.lines = {}       -- [JOB] = Advanced rows (U1 name, kept for anything that reads GAMBITS_OWN.lines)
local loggedMissing = {}

local function validRow(r)
    return type(r) == 'table' and type(r.id) == 'string' and (type(r.run) == 'function' or r.move ~= nil or r.song ~= nil)
end

local function loadJob(name)
    if H == nil then O.missing[name] = 'broken: gown_common missing' return end
    -- A job's own vocabulary (targets, actions, conditions it adds on top of the core) is private to its load: the same id may mean something else in
    -- another job (use_ability on herself vs on the foe, hp_below with a key vs with a setting). Ids earlier jobs added are set aside while this job
    -- loads and builds its rows, then put back; this job's new ids are put back only where free (the first job to add an id keeps the shared slot).
    local okR, R = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_rows')
    local core, set, mine = nil, {}, {}
    if okR and type(R) == 'table' then R._capture = nil end
    if okR and type(R) == 'table' and type(R.coreIds) == 'function' then
        core = R.coreIds()
        for _, kind in ipairs({ 'targets', 'actions', 'conditions' }) do
            set[kind] = {}
            for id, d in pairs(R[kind]) do
                if not core[kind][id] then set[kind][id] = d end
            end

            for id in pairs(set[kind]) do R[kind][id] = nil end
        end
    end

    H.loadingJob = JOB_IDS[name]      -- gown_rows.lua R.standKey: stand goals are per job
    pcall(require, 'modules/custom/lua/gambitsrevamped/gown_jobs/' .. name)
    H.loadingJob = nil
    if core ~= nil then
        for _, kind in ipairs({ 'targets', 'actions', 'conditions' }) do
            mine[kind] = {}
            for id, d in pairs(R[kind]) do
                if not core[kind][id] then mine[kind][id] = d end
            end

            for id in pairs(mine[kind]) do R[kind][id] = nil end
            for id, d in pairs(set[kind]) do R[kind][id] = d end
            for id, d in pairs(mine[kind]) do
                if R[kind][id] == nil then R[kind][id] = d end
            end
        end
    end

    local ok, def = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_jobs/' .. name)
    if not ok then
        local err = tostring(def)
        if err:find('not found', 1, true) then
            O.missing[name] = 'not installed'
        else
            O.missing[name] = 'broken: ' .. err
            say('error: job file ' .. name .. ' did not load: ' .. err)
            loggedMissing[name] = true
        end

        return
    end

    if type(def) ~= 'table' or type(def.tiers) ~= 'table' then
        O.missing[name] = 'broken: no tiers table'
        say('error: job file ' .. name .. ' returned no tiers table')
        loggedMissing[name] = true
        return
    end

    def.job = def.job or name
    def.jobId = def.jobId or JOB_IDS[name]
    -- (live rule edits) the words this job's rows were built with: its own registered ids plus the overlay it handed R.tiers, so an edited row
    -- (gown_rules.lua) is built exactly as the shipped one was
    if def.overlay == nil and okR and type(R) == 'table' then
        local ov = {}
        for _, kind in ipairs({ 'targets', 'actions', 'conditions' }) do
            ov[kind] = {}
            for id, d in pairs(mine[kind] or {}) do ov[kind][id] = d end
            for id, d in pairs((R._capture or {})[kind] or {}) do ov[kind][id] = d end
        end
        def.overlay = ov
        R._capture = nil
    end
    for _, t in ipairs(TIERS) do
        local rows = def.tiers[t]
        if rows ~= nil then
            local keep = {}
            for i, r in ipairs(rows) do
                if validRow(r) and type(r.label) == 'string' and (r.id:find('ws') or r.id:find('chain')) and not r.label:find('advisory', 1, true) then
                    r.label = r.label .. ' [advisory unless the trust gate engine is built in (!gown version: trust_gate=built_in): weapon skills are the trust AI\'s]'
                end
                if validRow(r) then keep[#keep + 1] = r
                else say(string.format('error: job %s tier %s row %d is not a valid row (needs id and run/move/song), skipped', name, t, i)) end
            end

            def.tiers[t] = keep
        end
    end

    O.jobs[def.jobId] = def
    O.lines[def.job] = def.tiers.Advanced or def.tiers.Intermediate or def.tiers.Beginner
    O.missing[name] = nil
end

function O.loadJobs()
    O.jobs, O.lines = {}, {}
    for _, name in ipairs(JOB_ORDER) do loadJob(name) end
end

O.loadJobs()

-- a job file that is not there is logged once, the first time a mate of that job needs it
local function noteMissing(jobId)
    local name = JOB_NAMES[jobId]
    if name == nil or loggedMissing[name] then return end
    loggedMissing[name] = true
    say(string.format('job %s: %s, mates of this job do nothing', name, O.missing[name] or 'not installed'))
end

-----------------------------------
-- tiers, rows, row switches (all stored on the master)
-----------------------------------
local function tierName(def, want)
    if def == nil then return want end
    if def.tiers[want] ~= nil then return want end
    for _, t in ipairs({ 'Advanced', 'Intermediate', 'Beginner' }) do if def.tiers[t] ~= nil then return t end end
    return want
end

-- one time per character and mate (GOWN_STD_<key> = 1): a stored Starter or Full goes back to Standard; what is chosen after that sticks
function O.standardOnce(master, slot)
    if master == nil or slot == nil or slot == 0 or (master:getCharVar('GOWN_STD_' .. slot) or 0) ~= 0 then return end
    local v = master:getCharVar('GOWN_TIER_' .. slot) or 0
    if v ~= 0 and v ~= TIER_N.standard then master:setCharVar('GOWN_TIER_' .. slot, TIER_N.standard) end
    master:setCharVar('GOWN_STD_' .. slot, 1)
end

-- tier for a slot: GOWN_TIER_<slot> 1..3 when chosen by !gown load; else Standard (Intermediate) for a squad mate, and by level for you (slot 0)
local function tierOf(master, slot, mob, def)
    local named = O.namedRead(master,slot,mob,def)
    if named and named.tier then return named.tier, true end
    O.standardOnce(master, slot)
    local v = master ~= nil and (master:getCharVar('GOWN_TIER_' .. slot) or 0) or 0
    if v >= 1 and v <= 3 then return tierName(def, TIERS[v]), true end
    if slot ~= nil and slot ~= 0 then return tierName(def, 'Intermediate'), false end
    local lv = 75
    if mob ~= nil then lv = mob:getMainLvl() end
    return tierName(def, lv < 30 and 'Beginner' or lv < 60 and 'Intermediate' or 'Advanced'), false
end

function O.namedRead(master,slot,mob,def)
    if not (O.named and master and slot and slot > 0 and mob and def) then return nil end
    local job = JOB_NAMES[mob:getMainJob()]
    if job then return O.named.current(master,slot,job,def) end
end

-- master, slot: whose stored rule edits to lay over the job rows (gown_rules.lua); nil = the shipped rows as they are
local function rowsFor(mob, def, tier, master, slot)
    local named = O.namedRead(master,slot,mob,def)
    if named and named.broken then return {} end
    local out = {}
    -- the speech rows (Squad Speaker): first, so they are read every tick; a `say` row never acts (returns false), so no row after it waits. Mates only.
    if #SPEECH > 0 and not (H ~= nil and H.isPC(mob)) then
        local jn = JOB_NAMES[mob:getMainJob()]
        for _, r in ipairs(SPEECH) do
            local jobs = r.spec ~= nil and r.spec.jobs or nil
            if jobs == nil or jobs[jn] then out[#out + 1] = r end
        end
    end

    -- the party request lines: right after the speech rows. They act only while the router gave her a request (their condition), so nothing else waits.
    if #REQUEST > 0 and not (H ~= nil and H.isPC(mob)) then
        local jn = JOB_NAMES[mob:getMainJob()]
        for _, r in ipairs(REQUEST) do
            local jobs = r.spec ~= nil and r.spec.jobs or nil
            if jobs == nil or jobs[jn] then out[#out + 1] = r end
        end
    end

    -- the ENCOUNTER LIST (Battlefield Gambits): while this mate stands in a battlefield that has a list, its lines come first (priority), for her
    -- job only. Mates only; the player's own lines are the addon's. Nothing here outside a battlefield: B.rowsFor answers nil.
    if BF ~= nil and not (H ~= nil and H.isPC(mob)) then
        local okB, enc = pcall(BF.rowsFor, mob, master, def, JOB_NAMES[mob:getMainJob()])
        if okB and type(enc) == 'table' then
            for _, r in ipairs(enc) do out[#out + 1] = r end
        end
    end

    -- the camp group first, for every mate (tank too), filtered by tier; then the hate rows (tank exempt); then the job rows
    if H ~= nil and H.CAMP ~= nil then
        for _, r in ipairs(H.CAMP) do if r.tiers == nil or r.tiers[tier] then out[#out + 1] = r end end
    end

    if H ~= nil and not H.isTank(mob) then
        for _, r in ipairs(H.SHARED) do out[#out + 1] = r end
    end

    -- the player character reads the job's own player set when it has one (def.playerTiers, e.g. PLD-PC), else the mates' rows
    local tiers = def.tiers
    local isPC = H ~= nil and H.isPC(mob)
    if def.playerTiers ~= nil and isPC then tiers = def.playerTiers end
    local jobRows = tiers[tier] or {}
    if named and named.rows then jobRows = named.rows
    elseif GR ~= nil and master ~= nil and slot ~= nil then
        local okE, list = pcall(GR.rows, master, slot, def, tier, jobRows, (slot == 0 or isPC) and 'player' or nil)
        if okE and type(list) == 'table' then jobRows = list
        elseif not okE then say('error: rule edits of slot ' .. tostring(slot) .. ': ' .. tostring(list) .. ' (the shipped rows run)') end
    end
    for _, r in ipairs(jobRows) do out[#out + 1] = r end
    -- the late shared rows (rest): only when no job row acted this tick (food is a job line now: eat_food)
    if H ~= nil and H.LATE ~= nil then
        for _, r in ipairs(H.LATE) do if r.tiers == nil or r.tiers[tier] then out[#out + 1] = r end end
    end

    return out
end

-- THE READY FLAGS (xk_ready.lua, an earlier fix): a row that is listed there as not ready ("Coming soon") is never ON, whatever its switch, its default or an
-- old saved profile says, so it never runs and never shows ON. Without the module nothing is held back.
local okRD, RDmod = pcall(require, 'modules/custom/lua/gambitsrevamped/xk_ready')
O.READY = (okRD and type(RDmod) == 'table') and RDmod or nil      -- read through O every time (the offline tests swap the table)

-- the job code of the mate (or of the player, slot 0) whose row this is; nil when she is not out (then any job's flag counts)
local function jobCodeOf(master, slot)
    local ok, code = pcall(function()
        local mob = slot == 0 and master or (host ~= nil and host.mateOf(master, slot) or nil)
        return mob ~= nil and JOB_NAMES[mob:getMainJob()] or nil
    end)
    return ok and code or nil
end

-- the ready-flag entry that keeps this row off for this slot, or nil
local function soonEntry(master, slot, row)
    local RD = O.READY
    if RD == nil or row == nil or row.id == nil then return nil end
    -- the lane of the row: slot 0 is the player's own list (gambits_pc), every other slot a mate (gambits_mate). A flag narrowed to the mate lane
    -- (xk_ready.lua R.LANES) does not hold the player's row: the findings behind it are mate findings.
    local lane = slot == 0 and 'pc' or 'mate'
    if row.src ~= nil and RD.row_soon(nil, row.src) ~= nil then return RD.row_soon(jobCodeOf(master, slot), row.src, lane) end   -- a copy of a not-ready row
    if RD.row_soon(nil, row.id) == nil then return nil end         -- the common case: no job of that id is held back (no lookup of the mate)
    return RD.row_soon(jobCodeOf(master, slot), row.id, lane)
end
O.soonEntry = soonEntry

-- `gateOnly` (the engine gate asks): a row held back by a ready flag still counts as a line for the gate. It never runs, but the stock engage and weapon
-- skill must still wait for the tank; without this the lock let the stock AI engage 5 to 6 s early and weapon skill before the tank held (MP-072)
local function rowOn(master, slot, row, gateOnly)
    if not gateOnly and soonEntry(master, slot, row) ~= nil then return false end
    if row.namedOn ~= nil then return row.namedOn end
    local v = master ~= nil and (master:getCharVar(string.format('GOWN_R_%d_%s', slot, row.id)) or 0) or 0
    if v == 1 then return true end
    if v == 2 then return false end
    -- never set by the player: the party's make-up may flip the default (gown_adapt.lua)
    if O.ADAPT ~= nil then
        local a = O.ADAPT.rowDefault(master, slot, row)
        if a ~= nil then return a end
    end
    return row.on ~= false
end
if H then H.rowOn = rowOn end             -- read by gown_rows.lua (the town restock line counts the ON item lines of the master's mates)

-- per slot revision (GOWN_REV_<slot>): goes up on load, stop, hold, on/off, row and set, so the UI can tell a fresh state from a stale one
-- slot 0 is the player character: its revision is GOWN_REV_PLAYER (what !gown player status reports)
local function revName(slot) return slot == 0 and 'GOWN_REV_PLAYER' or ('GOWN_REV_' .. slot) end
local function rev(player, slot) return player:getCharVar(revName(slot)) or 0 end
local function bump(player, slot) player:setCharVar(revName(slot), rev(player, slot) + 1) end

-- last action per slot and row, and the loop's last tick per slot (for !gown status and active=1)
local LAST, TICK = {}, {}
O.LAST, O.TICK = LAST, TICK
local function slotKey(master, slot) return tostring(master ~= nil and master:getID() or 0) .. ':' .. tostring(slot) end
-- (post-test 1) pruning: every per-mate table (LAST, TICK, SKIP, STUCK, PROG, WHY here; H.current, the recast ledger, the walk log and
-- the rest in gown_common; S in the job files) is dropped for a mate that has not been ticked for O.pruneAfter seconds (she is gone:
-- called away, zoned, party left). A mate that comes back starts a fresh record, as a new entity does anyway.
O.pruneAfter, O.pruneEvery = 120, 30
O.CAMP_OVR_HOLD = 3      -- seconds after the last relative row that held her out of the Squads camp, before the camp is given back
local SEEN, SEENK, SWEPT = {}, {}, { t = 0 }       -- [mateId] = last tick, [LAST/TICK key] = last tick, last sweep time
local SKIP, STUCK, PROG, WHY
O.SEEN, O.SEENK = SEEN, SEENK
local function noteAct(master, slot, row, what)
    local k = slotKey(master, slot)
    LAST[k] = LAST[k] or {}
    LAST[k][row.id] = { t = os.time(), what = what }
    LAST[k]._last = row.id
    if H.traceAct ~= nil then H.traceAct(master, slot, row.id, what, row.spec ~= nil and row.spec.action ~= nil and row.spec.action.type or nil) end
end

-- pcall per row: an error logs once and skips that row for 30 s
SKIP = {}
local function rowError(mob, row, err)
    SKIP[mob:getID()] = SKIP[mob:getID()] or {}
    SKIP[mob:getID()][row.id] = os.time() + 30
    say(string.format('error: %s row %s: %s (row skipped for 30 s)', mob:getPacketName(), row.id, tostring(err)))
end

-- the camp hold of an owned mate is a default: a walking row of her own (a stand row, a move-first action, a goal row) beats it. Squads' own hold
-- (SQUAD_CAMP on her, a pull in progress: ctx.camped) is not ours to override and still stops every walking row. UNVERIFIED on the real engine whether the controller lets
-- a Gambits path through while TRUST_DISTANCE is NO_MOVE: flip this to false to bring back the old rule (all walking rows hold still at the Gambits camp).
local CAMP_ROWS_WIN = true
local function holdsStill(ctx) return ctx.camped == true or (ctx.gcamp == true and not CAMP_ROWS_WIN) end

local OOPSAID = {}      -- [mate id] = { [row id] = when the hold was last said }
local function isSkipped(mob, row)
    local s = SKIP[mob:getID()]
    return s ~= nil and s[row.id] ~= nil and s[row.id] > os.time()
end

-- may this row run now? (switch, level, sub job, error skip, in/out of combat, offense gate)
local function rowActive(master, slot, mob, row, ctx, inFight, gateOnly)
    if not rowOn(master, slot, row, gateOnly) then return false end
    -- out of combat only ooc rows run; ooc rows also run in a fight (they check combat in their own `when`, e.g. Raise, Convert)
    if not inFight and row.ooc ~= true and row.ooc ~= 'both' then return false end
    if row.minLevel ~= nil and mob:getMainLvl() < row.minLevel then return false end
    if row.sub ~= nil then
        local want = H.JOB[row.sub] or tonumber(row.sub)
        if want == nil or effSub(mob, master) ~= want then return false end      -- the effective sub job (shared facts: quest gated)
    end

    if isSkipped(mob, row) then return false end
    -- a row that walks through H.goal (row.moves) holds still at a camp, like the line.move rows
    if row.moves and not ctx.isPlayer and holdsStill(ctx) then return false end
    if ctx.townQuiet and row.song ~= nil then return false end      -- U1 song rows cast directly: quiet in town
    if (row.offensive or row.offense) and (ctx.noOffense or (ctx.holds ~= nil and ctx.holds[2]) or H.holdTimed(mob)) then
        dbg(string.format('%s: %s waits (%s)', mob:getPacketName(), row.id, tostring(ctx.why)))
        return false
    end

    -- (v0.4.16, out of place) a non-melee mate walking to a goal more than H.OOP.yalms away acts on support rows only: her offensive rows (nukes, bursts, aspir,
    -- weapon skills, ranged) wait until she is there. Cure, Raise, buffs, songs, the rescue and walking rows never wait. Melee mates are never held.
    -- a row with its own movement (row.pos, MOVEMENT_IN_ACTION) is held by that record (moving, timeout, cooldown), so the out of place hold leaves it alone
    if not ctx.isPlayer and H.OOP ~= nil and row.pos == nil and H.rowIsOffense(row) then
        local out, togo, goalRow = H.outOfPlace(mob)
        if out then
            if row.id == 'burst' and H.chainSay ~= nil and V.conditions ~= nil and V.conditions.burst_open ~= nil and V.conditions.burst_open.fn(mob, ctx) then
                H.chainSay(mob, 'skips the burst: out of place, walking to her spot')
            end
            local oh = OOPSAID[mob:getID()] or {}
            OOPSAID[mob:getID()] = oh
            if os.time() - (oh[row.id] or -100) >= 10 then
                oh[row.id] = os.time()
                say(string.format('%s holds %s: out of place, %.0f yalms from her spot (%s)', mob:getPacketName(), row.id, togo or 0, tostring(goalRow)))
            end
            return false
        end
    end

    return true
end

-- one row: U1 kinds (move, song) through the U1 engine, else row.run(mob, ctx)
-- (real-engine report, P1) a walk that makes no progress must not count as an action: after `stuckTicks` (3) ticks with her position
-- unchanged while that row walks, the row is skipped for `stuck` seconds (row setting, default 10), logged once, and the later rows
-- (songs, nukes) run. A walk that progresses behaves exactly as U1.
local whyLate, dbgActs
STUCK, PROG = {}, {}
local stuckSkip, resetProgress, noProgress
O.stuckTicks = 3
local function posOf(mob) local p = mob:getPos() return math.floor(p.x * 10), math.floor(p.z * 10) end
stuckSkip = function(mob, line)
    local s = STUCK[mob:getID()]
    return s ~= nil and s[line.id] ~= nil and s[line.id] > os.time()
end
resetProgress = function(mob, line) local p = PROG[mob:getID()] if p then p[line.id] = nil end end
noProgress = function(mob, line)
    PROG[mob:getID()] = PROG[mob:getID()] or {}
    local p = PROG[mob:getID()][line.id]
    local x, z = posOf(mob)
    if p == nil or math.abs(p.x - x) > 2 or math.abs(p.z - z) > 2 then
        PROG[mob:getID()][line.id] = { x = x, z = z, n = 1 }
        return false
    end

    p.n = p.n + 1
    if p.n <= O.stuckTicks then return false end
    PROG[mob:getID()][line.id] = nil
    STUCK[mob:getID()] = STUCK[mob:getID()] or {}
    STUCK[mob:getID()][line.id] = os.time() + H.cfg(mob, line.id, 'stuck', 10)
    H.clearOwnPath(mob)
    H.once('stuck' .. mob:getID() .. line.id, string.format('%s makes no progress walking (%s): skipped for a while, the next rows run (row %s)',
        mob:getPacketName(), line.move, line.id))
    return true
end

local function runLineBody(mob, line, ctx, foe)
    if ctx.isPlayer then
        -- the player character: rows that walk are skipped; a song row is only a suggestion of the missing song (U1 queue untouched)
        if line.move ~= nil then return false end
        if line.song ~= nil then
            local lad = H.LADDER[line.song]
            local spell, name = H.spellFor(line.song, mob:getMainLvl())
            if spell == nil or lad == nil or H.hasEffect(mob, lad.effect) then return false end
            if H.castSpell(mob, name, mob) then return true, 'suggests ' .. name end
            return false
        end

        if line.run(mob, ctx) then return true, 'suggests' end
        return false
    end

    if line.move ~= nil then
        if holdsStill(ctx) then return false end   -- camped (Squads') or, with CAMP_ROWS_WIN off, at the Gambits camp: no walking rows
        if stuckSkip(mob, line) then return false end
        -- (BRD_castviol / BRD_landed) a Bard stands still while a song is going out: walking under a cast takes her, and the group's spot, out of reach before the
        -- song lands (5 of 11 songs finished with a member beyond 10 yalms on the engine). The walk rows used to sit above the wait row and never saw the cast.
        if mob:getMainJob() == 10 and mob:getLocalVar('GOWN_NEXT') > os.time() then return false end
        -- (live 12/14) the cover row put her behind the tank this tick: no later walk row takes her back to her backline spot
        if ctx.covered then return false end
        if line.cover and H.COVERNOW ~= nil then H.COVERNOW[mob:getID()] = nil end
        if H.runMove(mob, line, foe) then
            mob:setLocalVar('GOWN_PATHING', 1)
            if noProgress(mob, line) then return false end
            dbgActs(mob, line)
            return true, 'walks (' .. line.move .. ')'
        end

        resetProgress(mob, line)
        mob:setLocalVar('GOWN_PATHING', 0)
        if line.cover and H.COVERNOW ~= nil and H.COVERNOW[mob:getID()] then ctx.covered = true end
        return false
    elseif line.song ~= nil then
        if H.runSong(mob, line, ctx) then return true, 'sings ' .. line.song end
        return false
    elseif line.run(mob, ctx) then
        dbgActs(mob, line)
        return true, 'acted'
    end

    return false
end

-----------------------------------
-- MOVEMENT IS PART OF THE ACTION. A row with a `pos` (gown_rows.lua R.posCompile) is ONE unit: when its
-- condition passes she walks to the spot first (the same runMove walker as a stand row), the action waits until she is in position, then it runs.
-- States of her record (H.MA[mateId]): idle, moving, in_position, acting, cooldown.
--   moving       out of position: she walks, the action does not run, a weapon skill row holds the engine's weapon skill (GOWN_WSHELD)
--   in_position  the goal says she is there (or she is camped, or there is nothing to measure): the action runs
--   acting       the action went out; while it is in flight (H.inFlight) nothing walks her and this row keeps the tick
--   cooldown     the walk timed out or made no progress: for `cooldown` s the action runs from where she stands (fallback 'act'), or the row is
--                skipped (fallback 'skip'); she is never silenced and never held for ever
-- No walk of any row starts while a cast, weapon skill or ability is going out (H.inFlight, enforced in walkTo and runMove). Stop all and Actions OFF
-- (H.stopClear), a row that stops passing (O.maSweep, 3 s), a KO and the player rule (never a PC) end it. The human player is never moved: the wrapper
-- is not entered for the player's list, and runMove refuses a player.
-----------------------------------
local MA = (H ~= nil and H.MA) or {}
O.MA, O.MA_CFG = MA, { timeout = 8, cooldown = 6, stale = 3 }

local function maRelease(mob, r)
    if r.wsHeld then
        if mob:getLocalVar('GOWN_WSHELD') == 1 then pcall(H.holdWs, mob, false) end
        r.wsHeld = false
    end
end

-- the engine's own mechanisms a gambit triggers (see gown_rows.lua R.posCompile): the controller's SQUAD_FLANK var and TRUST_DISTANCE MELEE. Both are written
-- through the guarded writers (host.flank refuses while the engine has not been seen to honor it; H.setMod refuses while camped or pulling). true = the engine has her.
local function maStockOn(mob, kind, line)
    if kind == 'stay' or kind == 'follow' then
        -- (B4) the gambit's own movement setting: Stay = NO_MOVE, Follow = its distance (her job's default when it names none), written through the guarded writer
        local noMove = xi.trust and xi.trust.movementType and xi.trust.movementType.NO_MOVE
        local want
        if kind == 'stay' then
            want = noMove      -- nil when the engine has no NO_MOVE: Stay writes nothing, it never turns into Follow
        else
            want = (line ~= nil and line.pos ~= nil and line.pos.yalms) or H.followN(mob)
        end
        if want == nil or mob:getLocalVar('GOWN_HELD') == 1 then return false end      -- a stand line holds her: her stance is not ours to change
        if mob:getLocalVar('GOWN_MADIST') == want + 1000 then return true end
        if H.setMod(mob, xi.mobMod.TRUST_DISTANCE, want) then mob:setLocalVar('GOWN_MADIST', want + 1000) return true end
        return false
    end

    if kind == 'melee' then
        if mob:getLocalVar('GOWN_MAMELEE') == 1 then return true end
        if mob:getLocalVar('GOWN_HELD') == 1 then return false end      -- a stand line holds her: her stance is not ours to change
        if H.setMod(mob, xi.mobMod.TRUST_DISTANCE, 0) then mob:setLocalVar('GOWN_MAMELEE', 1) return true end
        return false
    end

    local mode = kind == 'flank2' and 2 or 1
    if mob:getLocalVar('GOWN_FLANK') == mode then return true end
    if host.flank ~= nil and host.flank(mob, mode) then mob:setLocalVar('GOWN_FLANK', mode) return true end
    return false
end

local function maStockOff(mob)
    if mob:getLocalVar('GOWN_MADIST') ~= 0 then
        mob:setLocalVar('GOWN_MADIST', 0)
        pcall(H.followDefault, mob)      -- (B4) Stay or Follow ends: back to her default follow row
    end

    if mob:getLocalVar('GOWN_MAMELEE') == 1 then
        mob:setLocalVar('GOWN_MAMELEE', 0)
        pcall(H.followDefault, mob)      -- (B4) her own default follow distance, never the stock one (that goes back only on release to Squads)
    end

    if mob:getLocalVar('GOWN_FLANK') ~= 0 then
        if host.flank ~= nil then pcall(host.flank, mob, 0) end
        mob:setLocalVar('GOWN_FLANK', 0)
    end
end

-- her walk for this gambit ends: path, stance and weapon skill hold go back
local function maEnd(mob, r)
    maRelease(mob, r)
    if r.stock then maStockOff(mob) end
    if r.state == 'moving' then pcall(H.clearOwnPath, mob) end
    if r.walked and mob:getLocalVar('GOWN_HELD') == 1 then pcall(H.releaseMove, mob) end
    r.walked = false
    MA[mob:getID()] = nil
end

-- once per tick before the rows: a record whose row has not passed for O.MA_CFG.stale s (switched off, condition false, fight over) or whose mate is down ends
function O.maSweep(mob, master, slot, lines)
    local r = MA[mob:getID()]
    if r == nil then return end
    local okA, alive = pcall(function() return mob:isAlive() end)
    local off = false
    for _, l in ipairs(lines or {}) do
        -- the row's On/Off toggle: OFF ends the gambit's walk and gives the stock state back on the very next tick (no recall)
        if l.id == r.row and not rowOn(master, slot, l) then off = true end
    end

    if off or (okA and alive == false) or os.time() - (r.seen or 0) >= O.MA_CFG.stale then maEnd(mob, r) end
end

local function maAct(mob, line, ctx, foe, r)
    local acted, what = runLineBody(mob, line, ctx, foe)
    if acted then r.state = 'acting' end
    return acted, what
end

-- a relative row (row.relative: a stand, or a gambit that moves first) overrides the Squads camp hold while it passes: her SQUAD_CAMP is cleared
-- through the stock writer (snapshot kept, given back by H.campGiveBack after O.CAMP_OVR_HOLD s without one, or by Stop) and the row runs as if she were not camped.
-- A pull in progress, the player and every other row keep the hold.
local function campOverride(mob, line, ctx)
    if ctx.isPlayer or not line.relative then return end
    if mob:getLocalVar('GOWN_CAMPOVR') ~= 0 then mob:setLocalVar('GOWN_CAMPOVR', os.time()) end      -- still passing: the override goes on
    if not ctx.camped or mob:getLocalVar('GOWN_GAVECAMP') ~= 0 or (host.campState(mob)) == 0 then return end
    if H.stockSet(mob, host.STOCK.camp, 0) then
        mob:setLocalVar('GOWN_CAMPOVR', os.time())
        ctx.camped = false
        H.once('sqcampovr' .. mob:getID(), string.format('%s: the row %s overrides the Squads camp hold (relative gambit wins, the camp is given back after %d s without one)',
            mob:getPacketName(), tostring(line.id), O.CAMP_OVR_HOLD))
    end
end

local function runLine(mob, line, ctx, foe)
    campOverride(mob, line, ctx)
    if line.move ~= nil and not ctx.isPlayer and not holdsStill(ctx) and H.inFlight(mob) then
        -- a standalone movement row never walks her under a cast, weapon skill or ability, and no other movement row walks instead: this tick is the action's
        return true, 'waits (in flight)'
    end

    if line.pos == nil or line.move ~= nil or ctx.isPlayer or H.isPC(mob) then return runLineBody(mob, line, ctx, foe) end
    local pos, id, now = line.pos, mob:getID(), os.time()
    if not mob:isAlive() then return false end      -- a KO'd mate walks nowhere (her record ends as stale when she is raised)
    local r = MA[id]
    if r ~= nil and r.row ~= line.id then maEnd(mob, r) r = nil end      -- another gambit takes her over: its walk ends
    if r == nil then r = { row = line.id, state = 'idle' } MA[id] = r end
    r.seen = now
    if H.inFlight(mob) then
        -- a cast, weapon skill or ability is going out: no walk starts, one that is going is stopped
        if r.state == 'moving' then pcall(H.clearOwnPath, mob) r.state = 'idle' end
        if r.state == 'acting' then return true, 'waits (acting)' end
        return false
    end

    if r.state == 'acting' then r.state, r.t0 = 'idle', nil end
    local function fallback(why)
        maRelease(mob, r)
        pcall(H.clearOwnPath, mob)
        if r.walked and mob:getLocalVar('GOWN_HELD') == 1 then pcall(H.releaseMove, mob) end
        r.walked, r.state, r.t0 = false, 'cooldown', nil
        r.untilT = now + (pos.cooldown or O.MA_CFG.cooldown)
        H.once('mafall' .. id .. line.id, string.format('%s: %s: %s, she acts from where she stands (row %s)', mob:getPacketName(), tostring(pos.spot), why, line.id))
        if pos.fallback == 'skip' then return false end
        return maAct(mob, line, ctx, foe, r)
    end

    if holdsStill(ctx) then r.state = 'in_position' return maAct(mob, line, ctx, foe, r) end      -- camped: no walking, she acts where she is
    if r.untilT ~= nil then
        if now < r.untilT then
            if pos.fallback == 'skip' then return false end
            return maAct(mob, line, ctx, foe, r)
        end

        r.untilT, r.state, r.t0 = nil, 'idle', nil
    end

    if line.posStock == 'stay' or line.posStock == 'follow' then
        -- (B4) the movement setting of this gambit: no walk, she is always in position; the action goes out where she stands
        if maStockOn(mob, line.posStock, line) then r.stock = true end
        r.state, r.t0 = 'in_position', nil
        return maAct(mob, line, ctx, foe, r)
    end

    if line.song ~= nil and H.songIdle ~= nil and select(2, pcall(H.songIdle, mob, line)) == true then
        if r.state == 'moving' then pcall(H.clearOwnPath, mob) end
        r.state, r.t0 = 'idle', nil
        return false
    end

    if r.t0 ~= nil and now - r.t0 >= (pos.timeout or O.MA_CFG.timeout) then return fallback('did not get into position in time') end
    local f = foe
    if f == nil and pos.spot == 'reach_of_target' then f = mob end      -- out of combat: the spot is measured from the target, no foe needed
    -- the engine already walks this spot (SQUAD_FLANK, TRUST_DISTANCE MELEE): we set it and hand back; our own walker is the fallback
    local kind = line.posStock
    if kind ~= nil and f ~= nil and not ctx.camped and maStockOn(mob, kind) then
        r.stock = true
        local g = H.GOAL[line.posMove.move](mob, f)
        if g == nil then
            r.state, r.t0 = 'in_position', nil
        else
            r.state, r.t0 = 'moving', r.t0 or now
            -- melee: the engine's weapon skill keeps its TP until she is in weapon skill range; flank: the ability waits for the spot
            if kind ~= 'melee' then return true, 'moves first (engine flank)' end
        end

        return maAct(mob, line, ctx, foe, r)
    end

    local walking = f ~= nil and H.runMove(mob, line.posMove, f)
    if walking then
        if noProgress(mob, line.posMove) then return fallback('makes no progress walking') end
        mob:setLocalVar('GOWN_PATHING', 1)
        r.state, r.walked, r.t0 = 'moving', true, r.t0 or now
        if line.posHoldWs and mob:getLocalVar('GOWN_WSHELD') == 0 and not r.wsHeld then
            if pcall(H.holdWs, mob, true) then r.wsHeld = true end
        end

        dbgActs(mob, line)
        return true, 'moves first (' .. tostring(pos.spot) .. ')'
    end

    resetProgress(mob, line.posMove)
    if r.state == 'moving' then mob:setLocalVar('GOWN_PATHING', 0) end
    maRelease(mob, r)
    r.state, r.t0 = 'in_position', nil
    return maAct(mob, line, ctx, foe, r)
end

-- debug: why a late row (rest) did not act; logged when the reason changes.
-- (round 8b: the bard 85 lines a minute) the change is keyed on the row id and the reason KIND: numbers and the parts in brackets are not part
-- of it ('TP 0 under 1000' and 'TP 150 under 1000' are one kind, 'a job row (lineup) acted' and '(hasso) acted' too), and the 'another row
-- acted this tick' note only goes to the late rows: a job row's own reason is not overwritten by it every tick (that made it print every tick).
local function reasonKind(reason)
    return (tostring(reason):gsub('%b()', '()'):gsub('%-?%d+%.?%d*', '#'))
end

WHY = {}
whyLate = function(mob, rows, reason, acted)
    if not O.debug then return end
    local kind = reasonKind(reason)
    for _, r in ipairs(rows) do
        if r.late or (r.whyNot and not acted) then
            WHY[mob:getID()] = WHY[mob:getID()] or {}
            if WHY[mob:getID()][r.id] ~= kind then
                WHY[mob:getID()][r.id] = kind
                dbg(string.format('%s: %s: %s', mob:getPacketName(), r.id, reason))
            end
        end
    end
end

-- debug: the row that acts, once when it changes for that mate (a walk is one action over many ticks; it was a line every tick)
local ACTDBG = {}
dbgActs = function(mob, line)
    if not O.debug then return end
    local id = mob:getID()
    if ACTDBG[id] == line.id then return end
    ACTDBG[id] = line.id
    dbg(mob:getPacketName() .. ': ' .. line.id)
end

-- (a mage kept standing beside the player) why the caster line row did not move her, once per reason
local function standNote(mob, line, why)
    if line.id == 'backline_line' then H.once('stand' .. mob:getID() .. why, mob:getPacketName() .. ': caster line not used: ' .. why) end
end

-- ROW LEVEL REASONS (`!gown why on|snap|off`): why a row of a mate did not run in one decision (one runRows call), per row in list order. OFF unless the player
-- asked: O.WHYON is false and runRows only reads that one field. Everything is in memory (never a charvar, never a Squads key), keyed by the player's id, gone after
-- 15 minutes and on a server restart, so it is off at every login. `on` also prints [gown-why] lines to the server log (changed reasons only, 20 a 10 s window);
-- `snap` (30 s) only keeps the decision for the add-on's Debug report.
O.WHYP, O.WHYREC, O.WHYON = {}, {}, false
O.WHY_SECS, O.WHY_SNAP_SECS, O.WHY_BUDGET, O.WHY_WINDOW = 900, 30, 20, 10
do
    local function tok(v) return (tostring(v == nil and '-' or v):gsub('[%s=]+', '_')) end
    local function sync()
        local any = false
        local now = os.time()
        for pid, e in pairs(O.WHYP) do
            if e.untilT <= now then O.WHYP[pid] = nil else any = true end
        end
        O.WHYON = any
        if H ~= nil then H.WHYON = any end
    end
    O.whySync = sync

    -- !gown why [on|snap|off]: arms or clears this player's entry; answers one [gown-why] line. Writes nothing but that table.
    function O.whyCmd(player, mode)
        local pid = player:getID()
        if mode == 'on' or mode == 'snap' then
            local secs = mode == 'on' and O.WHY_SECS or O.WHY_SNAP_SECS
            O.WHYP[pid] = { untilT = os.time() + secs, log = (mode == 'on'), spent = 0, winAt = 0 }
        elseif mode == 'off' then
            O.WHYP[pid] = nil
        end
        sync()
        local e = O.WHYP[pid]
        player:printToPlayer(string.format('[gown-why] set mode=%s secs=%d log=%d', e == nil and 'off' or (e.log and 'on' or 'snap'), e == nil and 0 or e.untilT - os.time(), (e ~= nil and e.log) and 1 or 0))
    end

    -- one runRows call: a fresh record for this mate, or nil when the player did not ask
    function O.whyStart(mob, master, lines)
        local e = master ~= nil and O.WHYP[master:getID()] or nil
        if e == nil then return nil end
        if e.untilT <= os.time() then sync() return nil end
        local order = {}
        for i, l in ipairs(lines) do order[i] = l.id end
        local rec = { at = os.time(), order = order, rows = {}, ent = e, name = mob:getPacketName(), mid = mob:getID() }
        O.WHYREC[mob:getID()] = rec
        return rec
    end

    -- the first reason rowActive said no, in its own order (only called while recording)
    function O.whyOff(master, slot, mob, row, ctx, inFight)
        if O.soonEntry(master, slot, row) ~= nil then return 'coming_soon', 'not_built_yet' end
        if not rowOn(master, slot, row) then return 'off', 'row_switch_off' end
        if not inFight and row.ooc ~= true and row.ooc ~= 'both' then return 'out_of_fight', 'runs_only_in_a_fight' end
        if row.minLevel ~= nil and mob:getMainLvl() < row.minLevel then return 'level', 'needs_level_' .. tostring(row.minLevel) end
        if row.sub ~= nil then return 'sub_job', 'needs_sub_job_' .. tostring(row.sub) end
        if isSkipped(mob, row) then return 'error_skip', 'the_row_failed_and_rests_30_s' end
        if row.moves and not ctx.isPlayer and holdsStill(ctx) then return 'camp', 'held_still_at_a_camp' end
        if ctx.townQuiet and row.song ~= nil then return 'town', 'songs_are_quiet_in_town' end
        if (row.offensive or row.offense) and (ctx.noOffense or (ctx.holds ~= nil and ctx.holds[2]) or H.holdTimed(mob)) then
            return 'offense_wait', tostring(ctx.why)
        end
        if not ctx.isPlayer and H.OOP ~= nil and row.pos == nil and H.rowIsOffense(row) then
            local out = H.outOfPlace(mob)
            if out then return 'out_of_place', 'walking_to_her_spot_first' end
        end
        return 'unknown', 'rowActive_said_no'
    end

    -- the false condition of a row (name and its arguments) or the row's own why text
    function O.whyCond(row, ctx, mob)
        local f = row.whyFailed
        row.whyFailed = nil
        if f ~= nil then
            local args = {}
            for k, v in pairs(f.args or {}) do args[#args + 1] = tok(k) .. '=' .. tok(v) end
            table.sort(args)
            local text = (f.neg and 'not_' or '') .. tok(f.name)
            if #args > 0 then text = text .. '(' .. table.concat(args, ',') .. ')' end
            return 'cond', text:sub(1, 60)
        end
        if row.whyNot ~= nil then
            local okN, w = pcall(row.whyNot, mob, ctx)
            if okN and w ~= nil then return 'cond', tok(w):sub(1, 60) end
        end
        return 'cond', 'a_condition_was_false'
    end

    -- the row said yes to `when` and had nothing to do
    function O.whyIdle(row, ctx, mob)
        if row.move ~= nil and not ctx.isPlayer and holdsStill(ctx) then return 'camp', 'held_still_at_a_camp' end
        if row.move ~= nil and stuckSkip(mob, row) then return 'stuck', 'walk_made_no_progress' end
        return 'nothing', 'no_valid_target_in_range_or_recast_not_ready'
    end

    function O.whyNote(rec, row, kind, detail)
        rec.rows[row.id] = { k = kind, d = detail }
        if kind == 'ran' then rec.winner = row.id return end
        local e = rec.ent
        if not e.log then return end
        local key = kind .. ':' .. tostring(detail)
        local said = O.WHYSAID[rec.mid]
        if said == nil then said = {} O.WHYSAID[rec.mid] = said end
        if said[row.id] == key then return end
        said[row.id] = key
        local now = os.time()
        if now - e.winAt >= O.WHY_WINDOW then e.winAt, e.spent = now, 0 end
        if e.spent < O.WHY_BUDGET then
            e.spent = e.spent + 1
            print(string.format('[gown-why] mate=%s row=%s skip=%s %s', tok(rec.name), tok(row.id), kind, tok(detail)))
        elseif e.spent == O.WHY_BUDGET then
            e.spent = e.spent + 1
            print('[gown-why] capped: more than ' .. O.WHY_BUDGET .. ' lines in ' .. O.WHY_WINDOW .. ' s, the rest are not printed')
        end
    end
    O.WHYSAID = {}
end

local function runRows(mob, master, slot, lines, ctx, foe, inFight)
    O.maSweep(mob, master, slot, lines)
    local rec = O.WHYON and O.whyStart(mob, master, lines) or nil      -- nil unless the player asked (!gown why)
    for _, line in ipairs(lines) do
        if rowActive(master, slot, mob, line, ctx, inFight) then
            ctx.row = line
            local okW, w = true, true
            if line.when ~= nil then okW, w = pcall(line.when, mob, ctx) end
            if not okW then
                rowError(mob, line, w)
                if rec then O.whyNote(rec, line, 'error', 'the_condition_raised_an_error') end
            elseif w then
                local okR, acted, what = pcall(runLine, mob, line, ctx, foe)
                if not okR then
                    rowError(mob, line, acted)
                    if rec then O.whyNote(rec, line, 'error', 'the_row_raised_an_error') end
                elseif acted then
                    noteAct(master, slot, line, what)
                    if rec then O.whyNote(rec, line, 'ran', what) end
                    local real = line.late or what ~= 'acted' or mob:getLocalVar('GOWN_ACT') == os.time()
                    if real then
                        if not line.late then whyLate(mob, lines, 'a job row (' .. line.id .. ') acted this tick', true) end
                        return true
                    end

                    ctx.waitedBy = line.id      -- a row that only waits: later job rows wait too, the late rows still run
                else
                    if rec then O.whyNote(rec, line, O.whyIdle(line, ctx, mob)) end
                    standNote(mob, line, holdsStill(ctx) and 'held still at a camp' or (stuckSkip(mob, line) and 'it was making no progress' or 'no walk needed or possible'))
                    if line.late then whyLate(mob, { line }, line.whyNot and line.whyNot(mob, ctx) or 'nothing to do') end
                end
            else
                if rec then O.whyNote(rec, line, O.whyCond(line, ctx, mob)) end
                standNote(mob, line, 'its condition is false (no WHM in the party, not in combat, or a camp is set)')
                if line.late or line.whyNot then whyLate(mob, { line }, line.whyNot and line.whyNot(mob, ctx) or 'its condition is false') end
            end
        else
            if rec then O.whyNote(rec, line, O.whyOff(master, slot, mob, line, ctx, inFight)) end
            standNote(mob, line, 'switched off, or level, sub job or error skip')
            if line.late then whyLate(mob, { line }, 'switched off, level, sub job or error skip') end
        end

        if ctx.waitedBy ~= nil then
            -- skip the remaining job rows this tick; only late rows are evaluated
            local rest = {}
            local seen = false
            for _, l in ipairs(lines) do
                if seen and l.late then rest[#rest + 1] = l end
                if l == line then seen = true end
            end

            local waited = ctx.waitedBy
            ctx.waitedBy = nil
            for _, l in ipairs(rest) do
                if rowActive(master, slot, mob, l, ctx, inFight) then
                    ctx.row = l
                    local okR, acted, what = pcall(runLine, mob, l, ctx, foe)
                    if okR and acted then noteAct(master, slot, l, what) if rec then O.whyNote(rec, l, 'ran', what) end return true end
                    if not okR then rowError(mob, l, acted) end
                end
            end

            noteAct(master, slot, { id = waited }, 'waits')
            return true
        end
    end

    ctx.row = nil
    return false
end

local function alive(list, mob)
    local out = {}
    for _, e in ipairs(list) do
        local ok, yes = pcall(function() return e:isAlive() and e:getZoneID() == mob:getZoneID() end)
        if ok and yes then out[#out + 1] = e end
    end

    return out
end

-- caster jobs do not melee (what Squads' melee-off/stance setup does for them at a normal call; the spawn hook skips it for an owned
-- mate): auto-attack off and, if her job keeps no distance, casting range. Weapon skills: the trust AI's TP trigger set explicitly
-- (ASAP, highest, 1000), the narrowing comes from H.weaponSkill. Undone by undoOwned on stop/hold.
local setupOwned, undoOwned, applyRange

-- the stock thief walk (ADDON_THIEF, SQUAD_SATA_MANAGED, the request, SQUAD_FLANK) belongs to Gambits only while her THF rows run: given back whenever they stop
local function giveBackStockThief(mob)
    if host ~= nil and host.stockThief ~= nil and host.setStockThief ~= nil then
        pcall(function() if host.stockThief(mob) then host.setStockThief(mob, false) end end)
    end
end
local CASTERS = H ~= nil and H.ROLE.nonMelee or {}   -- WHM BLM RDM BRD SMN SCH GEO (gown_common.lua H.ROLE)
-- WHM BLM SMN SCH GEO never melee. setupOwned switches it off once; this holds it every tick, so nothing that turns it back on later sticks,
-- and a mate left on melee distance (she would walk up to the foe) is moved out to casting range. The Bard and Red Mage are not touched here
O.NO_MELEE, O.CAST_YALMS = H ~= nil and H.ROLE.noEngage or {}, 15      -- gown_common.lua H.ROLE (no gown_common: no mate runs anyway)
function O.keepBack(mob)
    if not O.NO_MELEE[mob:getMainJob()] then return end
    pcall(function() mob:setAutoAttackEnabled(false) end)
    local td = xi.mobMod ~= nil and xi.mobMod.TRUST_DISTANCE or nil
    if td ~= nil and mob:getLocalVar('GOWN_MAMELEE') ~= 1 and mob:getMobMod(td) == 0 and H.setMod(mob, td, O.CAST_YALMS) then      -- a move-in line of yours still wins
        H.once('keepback' .. mob:getID(), string.format('%s was set to melee distance: held at casting range', mob:getPacketName()))
    end
end

setupOwned = function(mob)
    pcall(H.OM.hygiene, mob)       -- (own movement) at ownership time too, before the first row
    -- (Wiring step 1, audit step 2) the engine container rows Squads built before Gambits took her come off, once per entity (H.stripRows: switch GOWN_HYGIENE_OFF, default on)
    pcall(H.stripRows, mob, 'take-over')
    -- loaded again after a stop (same entity, no recall): the in-place melee off of the idle stop is lifted; casters get theirs below
    if mob:getLocalVar('GOWN_AAOFF') == 1 then
        mob:setLocalVar('GOWN_AAOFF', 0)
        if not CASTERS[mob:getMainJob()] then pcall(function() mob:setAutoAttackEnabled(true) end) end
    end
    -- (live 12/14) a melee mate takes over with her melee ON. Melee switched off by Squads (the Squad actions OFF button writes
    -- setAutoAttackEnabled(false) without GOWN_AAOFF) used to survive into Activate: she engaged and dropped the foe every two to three seconds.
    -- The Ready (idle) path below turns it off again each tick for a mate who is only following.
    if not CASTERS[mob:getMainJob()] and mob:getLocalVar('GOWN_ROWSOFF') ~= 1 and not (mob:getMaster() ~= nil and isIdle(mob:getMaster(), host.keyOf(mob))) then
        pcall(function() mob:setAutoAttackEnabled(true) end)
    end

    if CASTERS[mob:getMainJob()] then
        pcall(function() mob:setAutoAttackEnabled(false) end)
        mob:setLocalVar('GOWN_MELEEOFF', 1)
    end

    -- (B4,) take-over: every owned mate gets the default movement row, follow at N yards for her job (H.followN), written now through the guarded
    -- writer (tried again each tick while she is camped or pulling). She is never left to the stock follow distance; it comes back only on release.
    if not applyRange(mob) then mob:setLocalVar('GOWN_RANGEWANT', 1) end

    pcall(function()
        local tp, sel = (ai and ai.tp and ai.tp.ASAP) or 0, (ai and ai.s and ai.s.HIGHEST) or 0
        mob:setTrustTPSkillSettings(tp, sel, 1000)
    end)

    -- the 'no area weapon skills' line (ws_no_aoe) is on by default: her own weapon skill choice is narrowed to a non-area one at load
    pcall(function()
        local cur = H.current[mob:getID()]
        local r = cur ~= nil and cur.byId.ws_no_aoe or nil
        if r ~= nil and rowOn(mob:getMaster(), host.keyOf(mob), r) then H.noAoeOn(mob) end
    end)
end

undoOwned = function(mob, toSquads)
    if mob:getLocalVar('GOWN_MELEEOFF') == 1 then
        mob:setLocalVar('GOWN_MELEEOFF', 0)
        pcall(function() mob:setAutoAttackEnabled(true) end)
    end

    mob:setLocalVar('GOWN_RANGEWANT', 0)
    mob:setLocalVar('GOWN_RANGESET', 0)
    mob:setLocalVar('GOWN_CAMPTD', 0)
    mob:setLocalVar('GOWN_LIVE', 0)          -- owned again later (on after off/hold, no recall): setupOwned runs again
    mob:setLocalVar('GOWN_ROWSOFF', 0)       -- GOWN_AAOFF stays: the idle stop keeps melee off; setupOwned lifts it on the next load
    -- Keep the snapshot through Stop/Hold: restoring here would hand back the stock distance without changing owner.
    if toSquads then
        H.restoreMod(mob, xi.mobMod.TRUST_DISTANCE)
        pcall(function() if H.OM ~= nil then H.OM.handback(mob) end end)       -- (own movement) back to Squads: the idle WE set comes off (never the player's !idle on, the bard walk's or Actions OFF's), its stock movement runs her again
        -- (2026-12-11, v0.4.20) OM.hygiene zeroed SQUAD_POSITION and SQUAD_RESTFIGHT while she was ours; Squads copies them from the player's
        -- choice (SQUAD_POS_<id>, SQUAD_RESTFIGHT_<id>) only at a call, so back to Squads she ran on "normal" (not Behind, Behind the tank,
        -- With you) until called again. Give the player's choice back now, as squad.lua squadSpawn does.
        pcall(function()
            local master, sid = mob:getMaster(), mob:getLocalVar('SQUAD_ID')
            if master ~= nil and sid ~= 0 then
                mob:setLocalVar('SQUAD_POSITION', master:getCharVar('SQUAD_POS_' .. sid))
                mob:setLocalVar('SQUAD_RESTFIGHT', master:getCharVar('SQUAD_RESTFIGHT_' .. sid))
            end
        end)
    end
    if mob:getLocalVar('GOWN_WSHELD') == 1 then mob:setLocalVar('GOWN_WSHELD', 0) end
    H.gateClear(mob)                         -- the stock engage and weapon skills are the trust AI's again (engine gate, tools/engine/trust_ai)
    -- the handoff gives the stock thief walk back too (ADDON_THIEF, SQUAD_SATA_MANAGED, the request, SQUAD_FLANK)
    giveBackStockThief(mob)
end

-- (B4,) the default movement row of an owned mate: follow at N yards for her job (H.followN: WHM and BLM 15, RDM 9, RNG 12, SCH 14, the casting range
-- for BRD, SMN and GEO, the melee approach for the melee jobs). Only through the guarded writer (refused while camped or pulling). Undone when camp turns on
-- (Squads holds her then), applied again when it turns off.
applyRange = function(mob)
    if not H.modWritable(mob) then return false end
    if H.followDefault(mob) then
        mob:setLocalVar('GOWN_RANGESET', 1)
        mob:setLocalVar('GOWN_MADIST', 0)      -- the default row now sits in TRUST_DISTANCE: a Stay or Follow value remembered here is stale, so maStockOn rewrites it
        return true
    end
    return false
end

local function campHoldMod(mob, on)
    local noMove = xi.trust and xi.trust.movementType and xi.trust.movementType.NO_MOVE
    if noMove == nil or xi.mobMod == nil then return end
    local TD = xi.mobMod.TRUST_DISTANCE
    if on and mob:getLocalVar('GOWN_CAMPTD') == 0 and H.modWritable(mob) then
        local ok, cur = pcall(function() return mob:getMobMod(TD) end)
        if ok and H.setMod(mob, TD, noMove) then
            mob:setLocalVar('GOWN_CAMPTD', 1)
            mob:setLocalVar('GOWN_CAMPTDP', cur + 1000)
        end
    elseif not on and mob:getLocalVar('GOWN_CAMPTD') == 1 then
        H.setMod(mob, TD, mob:getLocalVar('GOWN_CAMPTDP') - 1000, true)
        mob:setLocalVar('GOWN_CAMPTD', 0)
    end
end

local function campRange(mob, camped)
    if camped and mob:getLocalVar('GOWN_RANGESET') == 1 then
        local snap = H.modSnapshot(mob, xi.mobMod.TRUST_DISTANCE)
        if snap ~= nil then H.setMod(mob, xi.mobMod.TRUST_DISTANCE, snap, true) end   -- undo our write: Squads holds her now
        mob:setLocalVar('GOWN_RANGESET', 0)
        mob:setLocalVar('GOWN_MADIST', 0)      -- the Stay/Follow value is gone with the write: the next tick writes it again
        mob:setLocalVar('GOWN_RANGEWANT', 1)
    elseif not camped and mob:getLocalVar('GOWN_RANGEWANT') == 1 and H.modWritable(mob) then
        if applyRange(mob) then mob:setLocalVar('GOWN_RANGEWANT', 0) end
    end
end

-- drop everything kept for one mate id
function O.forgetMate(id)
    SKIP[id], STUCK[id], PROG[id], WHY[id], SEEN[id] = nil, nil, nil, nil, nil
    ACTDBG[id] = nil
    O.WHYREC[id], O.WHYSAID[id] = nil, nil
    if H ~= nil and H.forget ~= nil then pcall(H.forget, id) end
    for _, def in pairs(O.jobs) do
        if type(def) == 'table' and type(def.forget) == 'function' then pcall(def.forget, id) end
    end
end

-- the sweep: at most once per O.pruneEvery seconds; returns how many mates and status keys it dropped
function O.sweep(force)
    local t = os.time()
    if not force and t - SWEPT.t < O.pruneEvery then return 0 end
    SWEPT.t = t
    local n = 0
    for id, at in pairs(SEEN) do
        if t - at > O.pruneAfter then O.forgetMate(id) n = n + 1 end
    end

    for k, at in pairs(SEENK) do
        if t - at > O.pruneAfter then LAST[k], TICK[k], SEENK[k] = nil, nil, nil n = n + 1 end
    end

    if H ~= nil and H.pruneChain ~= nil then pcall(H.pruneChain, O.pruneAfter) end
    if SPK ~= nil then pcall(SPK.prune, t) end
    if PRQ ~= nil and PRQ.attach ~= nil then pcall(PRQ.attach) end     -- the typed-order hook again after a reload of squad_logic.lua
    return n
end

-- THE ENGINE GATE (tools/engine/trust_ai/README.md; H.gateSet in gown_common.lua). Once a second, in a fight, for a mate Gambits runs: the stock
-- trust AI engages the foe and fires her weapon skills by itself, so a line that says "Engage / Weapon skill, once the tank holds" could never
-- keep the order. Her own lines now tell the engine to wait: stock ENGAGE is held while she is not engaged and every active Engage line that
-- waits for the tank has a failing hate test, stock WEAPON SKILLS are held while the same is true of her Weapon skill lines, or while a hold
-- line (scope offense, heavy, weapon_skill, all) passes. Both let go the moment the lines' own test passes. A mate with no such line is not
-- held at all (the tank, casters, everything on Squads), and without the engine patch the vars are ignored (nothing changes).
local GATEDBG = {}
-- a line that names the tank's own role (dd_engage: `self_is_tank` negated) cannot be a gate for a mate who IS the tank: it would hold her stock engage on a
-- hate test she can only pass by fighting. Such a line never counts while it is held back by a ready flag.
local function namesTankRole(line)
    local spec = line.spec
    if type(spec) ~= 'table' then return false end
    for _, list in ipairs({ spec.when or {}, spec.guard or {} }) do
        for _, c in ipairs(list) do
            if type(c) == 'table' and c.cond == 'self_is_tank' then return true end
        end
    end
    return false
end

local function gateApply(mob, master, slot, lines, ctx, armed)
    if V == nil or V.gateKind == nil or H == nil or H.gateSet == nil then return end
    local seen = {}
    for _, line in ipairs(lines) do
        local kind = V.gateKind(line)
        local held = kind and soonEntry(master, slot, line) ~= nil
        if kind and seen[kind] ~= true and rowActive(master, slot, mob, line, ctx, true, true) and not (held and namesTankRole(line)) then
            seen[kind] = V.gateHateOk(mob, ctx, line, held)
        end
    end

    local want = 0
    if seen.engage == false and select(2, pcall(function() return mob:isEngaged() end)) ~= true then want = want + H.GATE.ENGAGE end
    local holds = ctx.holds or {}
    local timed = mob:getLocalVar('GOWN_HOLDT') > os.time() and ({ [1] = true, [2] = true, [4] = true, [5] = true })[mob:getLocalVar('GOWN_HOLDS')]
    -- whose turn it is: with 'Skillchains with the party' on, the team's shared turn order (H.chainTurn), else the opener / closer roles (H.wsRole)
    local openWait
    if H.chainTurn ~= nil and H.pairOn(mob) then
        openWait = select(2, pcall(H.chainTurn, mob, ctx)) == true
    else
        openWait = H.wsRole ~= nil and select(2, pcall(H.wsRole, mob, ctx)) == true
    end

    -- Sneak / Trick Attack goes up before the weapon skill (H.sataWait)
    local sata = {}
    for _, line in ipairs(lines) do
        local act = line.spec ~= nil and line.spec.action or nil
        local name = act ~= nil and act.type == 'use_ability' and act.args ~= nil and act.args.ability or nil
        if (name == 'SNEAK_ATTACK' or name == 'TRICK_ATTACK') and rowActive(master, slot, mob, line, ctx, true, true) then sata[#sata + 1] = name end
    end

    if H.sataPrepare ~= nil then pcall(H.sataPrepare, mob, ctx, sata) end      -- and the weapon skill is one that takes it
    local sataWait = not openWait and #sata > 0 and H.sataWait ~= nil and select(2, pcall(H.sataWait, mob, ctx, sata)) == true
    if H.chainListen ~= nil then H.chainListen(mob) end
    local tankWait = seen.ws == false and not (H.closing ~= nil and H.closing(mob, ctx.foe))      -- closing a chain does not wait for the tank
    -- Sneak Attack is up and her melee is paused for it: no turn or tank wait may hold the weapon skill now (hold lines still do)
    if H.wsNowEnd ~= nil then pcall(H.wsNowEnd, mob) end
    local saUp = mob:getLocalVar('GOWN_SAHOLD') == 1
    -- ... except a closer whose chain cannot be joined yet (Sneak Attack goes ahead of the window): her weapon skill still waits for it
    local early = saUp and openWait == true and mob:getLocalVar('GOWN_CLOSING') ~= 0
    if saUp and not early then openWait, tankWait = false, false end
    if openWait or sataWait or (H.chainDead ~= nil and H.chainDead(mob)) or tankWait or ctx.noOffense or holds[1] or holds[2] or holds[4] or holds[5] or timed or mob:getLocalVar('GOWN_WSHELD') == 1 then
        want = want + H.GATE.WS
    end

    -- (own movement) an owned mate also waits for the tank on her own: the foe's target must have been the tank for OM.HOLD_SECS (engage bit 1 while she is out of the fight, weapon skill bit 2)
    local om = H.OM ~= nil and H.OM.gateBits(mob, ctx.foe) or 0
    if saUp and math.floor(om / 2) % 2 == 1 then om = om - 2 end
    for _, b in ipairs({ 1, 2 }) do
        if math.floor(want / b) % 2 == 0 and math.floor(om / b) % 2 == 1 then want = want + b end
    end

    if not armed and H.chainSay ~= nil and not openWait and (tankWait or math.floor(om / 2) % 2 == 1) and (H.tp(mob) or 0) >= 1000 then
        H.chainSay(mob, 'holds the weapon skill: the tank does not have a settled hold on the foe')
    end

    -- (live 12/09) a mage with no engage line still drew her weapon: the stock AI engages for her. Held (the cap clock renewed each tick) and put
    -- away, unless a line of yours engages her or moves her in. Only where the server honors the hold, or she would draw and sheathe forever
    if O.NO_MELEE[mob:getMainJob()] and seen.engage == nil and mob:getLocalVar('GOWN_MAMELEE') ~= 1 and H.gateEngine(mob) == 'built_in' then
        if want % 2 == 0 then want = want + H.GATE.ENGAGE end
        mob:setLocalVar('GOWN_GATE1T', os.time())
        pcall(function() if mob:isEngaged() then mob:disengage() end end)
    end

    -- armed (no fight yet): the engage hold is already on when the master engages, so the stock AI cannot win the first tick before Lua sees the fight
    H.gateSet(mob, want, armed)
    local id = mob:getID()
    local sig = want .. (seen.engage == nil and 'n' or (seen.engage and 'y' or 'f')) .. (seen.ws == nil and 'n' or (seen.ws and 'y' or 'f'))
    if GATEDBG[id] ~= sig then
        GATEDBG[id] = sig
        dbg(string.format('%s: engine gate %d (engage line %s, weapon skill line %s)%s', mob:getPacketName(), want,
            seen.engage == nil and 'none' or (seen.engage and 'passes' or 'waits for the tank'), seen.ws == nil and 'none' or (seen.ws and 'passes' or 'waits for the tank'),
            armed and ' [armed]' or ''))
    end
end

-- (0.1.5, live 12/15 Cape Teriggan) THE POST-FIGHT SWEEP. After a random fight the Thief, the White Mage and the Black Mage stood at the fight spot while the owner walked off:
-- a fight can leave the stock follow switched off on a mate. Two things do that: SQUAD_IDLE stays 1 (OM.settle only gives it back when GOWN_OMIDLE says it is ours, and OM.hold does
-- not set that mark when the idle was already on), or TRUST_DISTANCE stays at the hold value (hold() clears GOWN_HELD before its undo write, and a NO_MOVE hold has no read-back).
-- Once, O.SWEEP_WAIT seconds after the last fight tick (a foe that dies and a next one that engages inside the wait is one fight), this gives control back: the idle off unless somebody
-- else holds it, her follow distance back to her default with a read-back, her walk state cleared. It moves nobody: the stock follow does the walking. Skipped for a camp, a pull, a
-- dead mate and any mate Gambits does not run; a Stay or Follow row and a stand hold keep their distance; her animation (a rest) is never touched.
O.SWEEP_WAIT = 3
O.SWEEP_RETRY = 1       -- seconds between two tries while another holder keeps the idle
O.SWEEP_RETRY_MAX = 30  -- ... and how long after the first try Gambits keeps trying

-- who else holds this mate's SQUAD_IDLE now (nil when nobody): the bard walk, Actions OFF, a KO line that is still running, a Stay or Follow row, a stand hold
function O.idleHolder(mob)
    if mob:getLocalVar('SQUAD_BW_IDLE') == 1 then return 'bard walk' end
    if mob:getLocalVar('SQUAD_ACT_OFF') == 1 then return 'Actions OFF' end
    -- (0.1.5, live 12/16) no '!idle on' here: squad_idle.lua skips every mate an add-on runs (ADDON_OWNED), so for a mate Revamped runs it holds nothing
    -- (and Pause XI Forever Gambits leaves it on for good). Callers only reach this for an owned mate.
    local ko = tonumber(mob:getLocalVar('SQUAD_KO_IDLE')) or 0
    if ko ~= 0 and os.time() <= ko then return 'KO line' end
    if mob:getLocalVar('GOWN_FOLLOW') == 1 or mob:getLocalVar('GOWN_MADIST') ~= 0 or mob:getLocalVar('GOWN_HELD') ~= 0 then return 'Stay, Follow or stand row' end
    return nil
end

-- (live 12/15 19:17) the idle is released only when the fight did not start with it: GOWN_IDLE0 is 1 when SQUAD_IDLE was 0 (or ours) at the first fight tick and 2 when it was
-- already on, then it is somebody's and not ours to clear. A holder that is only temporary does not use up the sweep: it is tried again every O.SWEEP_RETRY seconds
-- for O.SWEEP_RETRY_MAX seconds.
function O.postFightSweep(mob, fightEnded, ctx)      -- (a field, not a local: the chunk is at Lua's 200 locals)
    if H.isPC(mob) then return false end
    local t = mob:getLocalVar('GOWN_ENDT')
    if fightEnded then
        t = os.time()
        mob:setLocalVar('GOWN_ENDT', t)
        mob:setLocalVar('GOWN_ENDT0', t)
        mob:setLocalVar('GOWN_SWEPT', 0)
    end

    if t == 0 or os.time() - t < O.SWEEP_WAIT then return false end
    mob:setLocalVar('GOWN_ENDT', 0)
    local retry, retried = false, mob:getLocalVar('GOWN_SWEPT') == 1
    local idle0 = mob:getLocalVar('GOWN_IDLE0')
    local function over()
        if not retry then
            mob:setLocalVar('GOWN_ENDT0', 0)
            mob:setLocalVar('GOWN_SWEPT', 0)
            mob:setLocalVar('GOWN_IDLE0', 0)
        end
    end
    if not H.OM.owned(mob) or ctx.camped or ctx.gcamp or mob:getLocalVar('GOWN_PULL') ~= 0 then over() return false end
    local camp, pull = host.campState(mob)
    if camp ~= 0 or pull ~= 0 or mob:isAlive() ~= true then over() return false end
    local did = {}
    -- the idle: only one the fight itself left (GOWN_IDLE0 = 1: it was 0, or ours, when the fight began) and nobody else holds
    -- (0.1.5, live 12/16) idle0 = 2 (on before the fight, no mark of ours) is released too when the owner's !idle on is on and nobody holds it: squad_idle.lua never sets the idle of
    -- a mate Revamped runs, so it is the latch of an earlier fight (the mark was wiped) and not anybody's. Without !idle on an idle that was already on stays somebody's.
    if idle0 == 2 and mob:getLocalVar('GOWN_OMIDLE') == 0 then
        local okM, master = pcall(function() return mob:getMaster() end)
        if okM and master ~= nil and (select(2, pcall(function() return master:getCharVar('SQUAD_IDLE_ALL') end)) or 0) == 1 then idle0 = 1 end
    end
    if mob:getLocalVar('SQUAD_IDLE') == 1 and idle0 == 1 then
        local why = O.idleHolder(mob)
        if why == nil then
            if H.OM.release(mob) then
                if (tonumber(mob:getLocalVar('SQUAD_KO_IDLE')) or 0) ~= 0 then mob:setLocalVar('SQUAD_KO_IDLE', 0) mob:setLocalVar('SQUAD_KO_IDLE_MD', 0) end
                did[#did + 1] = 'SQUAD_IDLE 1 to 0'
            end
        elseif os.time() - mob:getLocalVar('GOWN_ENDT0') < O.SWEEP_WAIT + O.SWEEP_RETRY_MAX then
            retry = true      -- somebody else holds it for now: keep the sweep and ask again
        end
    end

    -- the follow distance: her default row, unless a row of hers wants another one (a stand hold, Stay or Follow, the melee stance, a Gambits camp) or the write is already pending
    local td = xi.mobMod ~= nil and xi.mobMod.TRUST_DISTANCE or nil
    if not retried and td ~= nil and mob:getLocalVar('GOWN_HELD') == 0 and mob:getLocalVar('GOWN_MADIST') == 0 and mob:getLocalVar('GOWN_MAMELEE') ~= 1 and mob:getLocalVar('GOWN_FOLLOW') ~= 1
        and mob:getLocalVar('GOWN_CAMPTD') == 0 and mob:getLocalVar('GOWN_RANGEWANT') == 0 then
        local want = H.followN(mob)
        local okC, cur = pcall(function() return mob:getMobMod(td) end)
        if okC and cur ~= want then
            applyRange(mob)
            local okB, back = pcall(function() return mob:getMobMod(td) end)
            if okB and back == want then
                did[#did + 1] = string.format('TRUST_DISTANCE %d to %d', cur, want)
            else
                print(string.format('[gown] %s: after the fight her follow distance is %s and her default is %d: Squads or the controller changed it, Gambits leaves it', mob:getPacketName(), tostring(okB and back or '?'), want))
            end
        end
    end

    -- the walk state of the fight: the goal and the path she was given
    if not retried and (mob:getLocalVar('GOWN_HAS') ~= 0 or mob:getLocalVar('GOWN_PATHING') ~= 0) then
        mob:setLocalVar('GOWN_HAS', 0)
        pcall(H.clearOwnPath, mob)
        did[#did + 1] = 'walk state cleared'
    end

    if retry then
        mob:setLocalVar('GOWN_SWEPT', 1)
        mob:setLocalVar('GOWN_ENDT', os.time() - O.SWEEP_WAIT + O.SWEEP_RETRY)
    else
        over()
    end

    if #did > 0 then print(string.format('[gown] %s: after the fight the stock follow is hers again (%s)', mob:getPacketName(), table.concat(did, ', '))) end
    return #did > 0
end

local function tickMate(mob)
    local job = mob:getMainJob()
    local def = O.jobs[job]
    if def == nil then noteMissing(job) return end
    local master = mob:getMaster()
    local slot = host.keyOf(mob)        -- the mate key (database id); all storage is keyed by it
    SEEN[mob:getID()] = os.time()
    local tier = tierOf(master, slot, mob, def)
    local lines = rowsFor(mob, def, tier, master, slot)
    -- the party changed and settled: her rows switch (before anything reads them) and the window gets the new list
    if O.ADAPT ~= nil and select(2, pcall(O.ADAPT.update, mob, master, slot, lines)) == true and O.pushRows ~= nil then pcall(O.pushRows, master, slot) end
    if mob:getLocalVar('GOWN_NOAOESEL') == 1 then pcall(H.noAoeRelease, mob) end      -- the no-area line went off: all her weapon skills back
    pcall(H.wsAutoApply, mob)      -- the weapon skill pick list: her pick, or Auto = the best damage weapon skill (never Energy Steal on a foe without MP)
    local byId = {}
    for _, r in ipairs(lines) do byId[r.id] = r end
    local list = H.party(mob)
    pcall(H.OM.settle, mob); pcall(H.losWalking, mob); pcall(H.OM.hygiene, mob, H.fighting(list))       -- (own movement) the stock movement stays silent for a mate Gambits runs: SQUAD_IDLE 1, no position, no rest-in-fight
    pcall(H.moveTrace, mob); pcall(H.rescue, mob)       -- what moved her since her last tick, and back to the owner when she is cut off
    -- ctx: the raw party list (array part, as U1 rows expect) plus the SPEC fields
    local ctx = list
    ctx.list, ctx.master, ctx.now, ctx.slot, ctx.tier, ctx.H, ctx.job = alive(list, mob), master, os.time(), slot, tier, H, def.job
    H.current[mob:getID()] = { def = def, tier = tier, rows = lines, byId = byId, ctx = ctx }
    pcall(function()
        -- a new entity (called again, zoned) starts with an empty ledger; then the one evidence backstop
        local _, pullNow = host.campState(mob)
        if mob:getLocalVar('GOWN_LIVE') == 0 and pullNow == 0 then
            H.R.clear(mob:getID()) H.clearBackoff(mob)
            local okS, errS = pcall(setupOwned, mob)
            if okS then
                mob:setLocalVar('GOWN_LIVE', 1)
            else
                H.once('setup' .. mob:getID(), string.format('error: %s setup: %s (retried every tick)', mob:getPacketName(), tostring(errS)))
            end
        end

        H.R.verify(mob)
    end)
    pcall(O.keepBack, mob)
    -- every row of her loaded Rule Set switched off = she does nothing: no shared row (food, rest), no camp or hate
    -- row, no stand-up, no camp or distance write, and melee off in place; the trust controller still has her follow the master.
    -- The first row switched on lifts it (auto-attack back for non-casters; casters keep setupOwned's).
    local anyOn = false
    for _, r in ipairs(lines) do
        if rowOn(master, slot, r) then anyOn = true break end
    end

    if not anyOn then
        local k0 = slotKey(master, slot)
        TICK[k0] = { t = os.time(), rev = master ~= nil and rev(master, slot) or 0 }
        SEENK[k0] = os.time()
        giveBackStockThief(mob)       -- every row off: nothing asks the stock tick any more
        if mob:getLocalVar('GOWN_ROWSOFF') == 0 then
            mob:setLocalVar('GOWN_ROWSOFF', 1)
            meleeOffInPlace(mob)
            if mob:getLocalVar('GOWN_HELD') == 1 then pcall(H.releaseMove, mob) end
            pcall(H.clearOwnPath, mob)
            H.once('rowsoff' .. mob:getID(), string.format('%s: every row is off, she follows you and does nothing else', mob:getPacketName()))
        end
        return
    elseif mob:getLocalVar('GOWN_ROWSOFF') == 1 then
        mob:setLocalVar('GOWN_ROWSOFF', 0)
        if mob:getLocalVar('GOWN_AAOFF') == 1 then
            mob:setLocalVar('GOWN_AAOFF', 0)
            if not CASTERS[job] then pcall(function() mob:setAutoAttackEnabled(true) end) end
        end
    end

    -- (real-engine report) pulling: Gambits does nothing at all for her; camped: no movement or hold writes (Squads holds her)
    local campV, pullV = host.campState(mob)
    if (pullV ~= 0 or H.fighting(list) or H.masterMoving(mob, 3)) and H.resting(mob) then H.stand(mob) end
    -- (real-engine round 3) the Squads pull of an owned mate who is Squads' camp puller: the C++ controller runs the pull only while
    -- she has a camp (trust_controller.cpp 198-202), so for the duration of the pull her SQUAD_CAMP is GIVEN BACK (snapshot value) and
    -- Gambits yields; when the pull phase is back to 0 and she is back at Squads' camp spot (or 10 s later) it is cleared again.
    -- A pull that does not progress (phase and position unchanged for 12 s) is not yielded to any longer (logged once).
    local now_ = os.time()
    if pullV ~= 0 and mob:getLocalVar('GOWN_PSTALL') == 0 then
        if mob:getLocalVar('GOWN_HELD') == 1 then H.releaseMove(mob) end
        if H.stockGive(mob, host.STOCK.camp) then mob:setLocalVar('GOWN_GAVECAMP', 1) end
        local p = mob:getPos()
        local px, pz = math.floor(p.x * 10), math.floor(p.z * 10)
        local qx, qz = posDec(mob:getLocalVar('GOWN_PPX')), posDec(mob:getLocalVar('GOWN_PPZ'))
        if mob:getLocalVar('GOWN_PPH') ~= pullV + 1 or math.abs(px - qx) > 10 or math.abs(pz - qz) > 10
            or mob:getLocalVar('GOWN_PPT') == 0 then
            mob:setLocalVar('GOWN_PPH', pullV + 1) mob:setLocalVar('GOWN_PPX', px + POS_OFF) mob:setLocalVar('GOWN_PPZ', pz + POS_OFF) mob:setLocalVar('GOWN_PPT', now_)
            qx, qz = px, pz
        end

        local since = now_ - mob:getLocalVar('GOWN_PPT')
        if since > 0 and since % 5 == 0 then
            dbg(string.format('%s: Squads pull watch: phase %d, %.1f yalms from the reference point, no progress for %d s', mob:getPacketName(), pullV,
                math.sqrt((px - qx) ^ 2 + (pz - qz) ^ 2) / 10, since))
        end
        if since >= 12 then
            mob:setLocalVar('GOWN_PSTALL', 1)
            H.once('pstall' .. mob:getID(), string.format('%s: the Squads pull is not progressing (phase %d unchanged and under 1 yalm moved for 12 s); Gambits stops yielding to it',
                mob:getPacketName(), pullV))
            -- (real-engine round 6) the release also takes back the camp it handed over for the pull (handed over by us: GOWN_GAVECAMP).
            -- Left on, the C++ controller kept running the stuck pull (trust_controller.cpp 198-202) next to Gambits' own rows. SQUAD_PULL_PHASE
            -- is Squads' own var and is never written here (it stays until Squads resets it); the guarded writers keep refusing while it is
            -- non-zero (a stalled pull is still a pull as far as Squads is concerned), her rows act as before
            if mob:getLocalVar('GOWN_GAVECAMP') == 1 then
                mob:setLocalVar('GOWN_GAVECAMP', 0) mob:setLocalVar('GOWN_GAVEEND', 0)
                campV = (host.campState(mob))
            end
        else
            giveBackStockThief(mob)       -- Squads' pull runs her: no stock thief walk next to it
            H.once('yield' .. mob:getID(), string.format('%s yields to the Squads pull (she is the Squads camp puller)', mob:getPacketName()))
            return
        end
    elseif pullV == 0 then
        mob:setLocalVar('GOWN_PSTALL', 0) mob:setLocalVar('GOWN_PPT', 0)
        if mob:getLocalVar('GOWN_GAVECAMP') == 1 then
            local spot = host.squadsCampSpot(mob)
            local back = spot == nil or H.flat(mob:getPos(), spot) <= 6
            if mob:getLocalVar('GOWN_GAVEEND') == 0 then mob:setLocalVar('GOWN_GAVEEND', now_) end
            if back or now_ - mob:getLocalVar('GOWN_GAVEEND') >= 10 then
                mob:setLocalVar('GOWN_GAVECAMP', 0) mob:setLocalVar('GOWN_GAVEEND', 0)
                -- falls through: her SQUAD_CAMP is cleared again below and Gambits runs her
            else
                return                                                -- still walking home from the pull: Squads' controller has her
            end
        end
    end

    -- ( option A, positioning root cause 4) SQUAD CAMP IS SQUADS' SPOT. It used to be cleared for every owned mate on her first tick (the camp spot was
    -- lost the moment a Gambits row owned her, and the camp state was written by both). Now Gambits only reads it: a camped mate is held by Squads, the plain
    -- walking rows keep still, and a RELATIVE row (a stand, or a gambit that moves first: row.relative) overrides the hold for as long as it passes. The override
    -- clears her SQUAD_CAMP (snapshot kept, runLine below) and stamps GOWN_CAMPOVR; O.CAMP_OVR_HOLD s after the last such row the camp is given back and
    -- Squads' controller walks her home. A pull (GOWN_GAVECAMP) is handled above and is unchanged.
    local ovr = mob:getLocalVar('GOWN_CAMPOVR')
    if ovr ~= 0 and mob:getLocalVar('GOWN_GAVECAMP') == 0 and now_ - ovr > O.CAMP_OVR_HOLD then
        mob:setLocalVar('GOWN_CAMPOVR', 0)
        if campV == 0 and H.campGiveBack(mob) then
            H.once('sqcampback' .. mob:getID() .. ovr, string.format('%s: no relative row for %d s, the Squads camp is given back to her', mob:getPacketName(), O.CAMP_OVR_HOLD))
            campV = (host.campState(mob))
        end
    end

    -- (movement is lines) a follow line that stopped passing gives the controller's distance back after 2 s
    if mob:getLocalVar('GOWN_FOLLOW') == 1 and os.time() - mob:getLocalVar('GOWN_FOLLOWT') >= 2 and H.followEnded ~= nil then pcall(H.followEnded, mob) end
    ctx.camped = campV ~= 0
    if ctx.camped and mob:getLocalVar('GOWN_HELD') == 1 then H.releaseMove(mob) end
    campRange(mob, ctx.camped)      -- (B4) every owned mate has the default follow row, not only the casters
    -- the Gambits camp: no walking rows and TRUST_DISTANCE NO_MOVE (what Squads' own setup leaves on a
    -- camped caster: -1) through the guarded writer; given back when the camp ends
    ctx.gcamp = not ctx.camped and H.isCamping(mob) and mob:getLocalVar('GOWN_PULL') == 0
    campHoldMod(mob, ctx.gcamp)
    -- camped or pulling: her THF rows are not evaluated, so the stock thief walk must not keep waiting in MANAGED mode
    if ctx.camped or ctx.gcamp or mob:getLocalVar('GOWN_PULL') ~= 0 then giveBackStockThief(mob) end
    local k = slotKey(master, slot)
    TICK[k] = { t = os.time(), rev = master ~= nil and rev(master, slot) or 0 }
    SEENK[k] = os.time()
    -- the camp-start stamp: the first tick the party can act on the started camp. The gate fight_or_camp_start reads it, so the party buffs go up at
    -- the camp start and not for the whole camp; a camp that is stopped and started again stamps a new window. The stamp is per mate.
    -- The camp start is the tick AFTER the one that first sees the camp running: the START button flips the camp record in the middle of a tick, so a row that
    -- fires on that very tick acts before the party has had a second of the camp. The conformance counts the camp start the same way (the START command is
    -- followed by one tick, and the camp phase starts there), so the Utsusemi and the party buffs land inside the camp-start window and not one second
    -- before it. GOWN_CAMPSAW is the "the camp was running on the previous tick" marker.
    if host.campStarted ~= nil and host.campStarted(master) == true then
        if mob:getLocalVar('GOWN_CAMP0') == 0 then
            -- not stamped yet: stamp it on the tick after the one that first saw the camp running (the START button flips the camp record in the
            -- middle of a tick, so a row that fires on that very tick acts before the party has had a second of the camp)
            if mob:getLocalVar('GOWN_CAMPSAW') ~= 0 then
                mob:setLocalVar('GOWN_CAMP0', now_)
                mob:setLocalVar('GOWN_CAMPSAW', 0)
            else
                mob:setLocalVar('GOWN_CAMPSAW', 1)
            end
        end
    else
        mob:setLocalVar('GOWN_CAMPSAW', 0)
        mob:setLocalVar('GOWN_CAMP0', 0)
    end
    if not H.fighting(list) then
        local fightEnded = mob:getLocalVar('GOWN_FIGHT0') ~= 0      -- the first tick after a fight (clearFight below zeroes the stamp)
        H.endFight(mob)          -- U1: clean queue, her own following back, trip over
        H.clearFight(mob)
        pcall(O.postFightSweep, mob, fightEnded, ctx)     -- (0.1.5) what the fight left on her that keeps the stock follow off
        SKIP[mob:getID()] = nil
        ctx.foe = nil
        runRows(mob, master, slot, lines, ctx, nil, false)   -- only rows with ooc = true
        pcall(gateApply, mob, master, slot, lines, ctx, true)   -- engage hold armed for the fight to come
        return
    end
    -- the fight-start stamp: the first tick the party is fighting. Cleared with the rest of the per-fight state when the fight ends
    -- (H.clearFight), so every fight opens its own window for the party buffs (fight_or_camp_start).
    if mob:getLocalVar('GOWN_FIGHT0') == 0 then
        -- (live 12/15) was the idle already on before this fight? A sweep still waiting from the fight before keeps its answer (the next foe came inside the wait)
        if not (mob:getLocalVar('GOWN_ENDT') ~= 0 and mob:getLocalVar('GOWN_IDLE0') == 1) then
            local on = mob:getLocalVar('SQUAD_IDLE') == 1
            mob:setLocalVar('GOWN_IDLE0', (not on or mob:getLocalVar('GOWN_OMIDLE') == 1) and 1 or 2)
        end
        mob:setLocalVar('GOWN_FIGHT0', now_) mob:setLocalVar('GOWN_ENDT', 0) mob:setLocalVar('GOWN_ENDT0', 0) mob:setLocalVar('GOWN_SWEPT', 0)
    end

    local foe = master ~= nil and master:getTarget() or nil
    -- (the melee mates stood far off or on the wrong side) the player's target is not always the fight: a cure or a buff targets an ally,
    -- a corpse or nothing is targeted after a kill. The foe of the stand and fight rows is then the foe the tank is fighting (never an ally).
    if H.partyFoe ~= nil then
        local okP, f2 = pcall(H.partyFoe, mob, ctx, foe)
        if okP then foe = f2 end
    end

    ctx.foe = foe
    pcall(H.holdRefresh, mob, foe)                        -- a mate held on her spot: the stance the controller will not fight
    runRows(mob, master, slot, lines, ctx, foe, true)
    pcall(H.faceFoe, mob, foe)                            -- (live 12/14) a melee mate within reach of the foe turns to it
    pcall(gateApply, mob, master, slot, lines, ctx)       -- the stock engage and weapon skills wait for her own lines (engine gate)
end

-- the seam handshake failed: logged once (machine line + human line); no mate is run
local seamLogged = false
local function seamFail(player)
    if seamLogged then return end
    seamLogged = true
    print('[gown-error] cmd=seam slot=- reason=seam_missing_or_mismatch')
    say('the Squads seam is ' .. host.seamInfo() .. ': Gambits takes no mate (they stay with Squads) until the seam is installed')
end

local function owned(player)
    local out = {}
    for _, e in ipairs(host.mates(player)) do
        -- spawn-only ownership: run her only if the seam marked her when she was called (ADDON_OWNED = 1)
        -- an idle mate (stopped, or taken in gambits mode with no Rule Set loaded) is owned but runs no row
        local k = host.keyOf(e)
        if host.ownerOf(player, k) == 1 and host.hookSeen(e) and not isIdle(player, k) then out[#out + 1] = e end
    end

    if #out > 0 and not host.seamOk() then
        seamFail(player)
        return {}          -- fail safe: never half-work without the seam
    end

    return out
end

-- a mate that is no longer run (owner 0 or 2) never stays frozen: her own following comes back
local function releaseUnowned(player)
    for _, e in ipairs(host.mates(player)) do
        pcall(function()
            local k = host.keyOf(e)
            if e:getLocalVar('GOWN_HELD') == 1 and (host.ownerOf(player, k) ~= 1 or isIdle(player, k) or not host.seamOk()) then
                H.releaseMove(e)
            end
            -- owner 0 = Squads' again (set behind our back): her stock follow distance comes back exactly as Stop gives it (the snapshot taken before Gambits wrote
            -- its own default), not the default Gambits had written, held or not. A no-op when Gambits wrote nothing, or when the value is no longer ours.
            -- Owner 2 and the idle / no-seam cases stay ours: only the hold comes off.
            if host.ownerOf(player, k) == 0 then H.restoreMod(e, xi.mobMod.TRUST_DISTANCE) end
        end)
    end
end

local applyRecastSettings
local releaseMate   -- undo the live setup of one mate (defined with the commands below)
local squadWatch, claimAll, idleHold, readyOnCall, loginState, markKnown    -- persistent ownership (defined after pass)
local DEADLOGGED = {}  -- [mate key] = true: the engine-down stop/off/hold was logged once (debug)
local ERRSEEN, ERRN = {}, 0  -- [mate id .. error] = true: an exception in a mate's tick is logged once, she is never handed to Squads for it
local tickPlayer    -- the player character (advisory only), defined with the commands below
local pushCheck     -- the status push (!gown push on), defined with the commands below

-- there is no Gambits camp record to drop any more (Squads owns the camp). What is left of "the camp ends" is the Gambits pull: when the last
-- mate Gambits ran is stopped or released, a pull in progress is ended.
local function dropCamp(player, why)
    if H == nil or H.endPull == nil then return false end
    local any = false
    for _, e in ipairs(host.mates(player)) do
        if e:getLocalVar('GOWN_PULL') ~= 0 then H.endPull(e, 'camp dropped') any = true end
    end

    if any then say('the Gambits pull was ended: ' .. why) end
    return any
end

-- true when no roster mate is run by Gambits any more (owner 1 and not idle: a stopped mate stays owned but runs nothing)
local function noOwnedLeft(player)
    local r = host.roster(player, true)
    if r == nil then return false end                       -- no roster map: nothing is dropped on a guess
    for _, id in ipairs(r.ids) do
        if host.ownerOf(player, id) == 1 and not isIdle(player, id) then return false end
    end

    return true
end

-- true when a roster mate is Active (owner 1, no idle mark); false on any doubt (no roster)
function O.anyActive(player)
    local r = host.roster(player)
    if r == nil then return false end
    for _, id in ipairs(r.ids) do
        if host.ownerOf(player, id) == 1 and not isIdle(player, id) then return true end
    end

    return false
end

-- (review 12/15) owner 2 (!gown hold) is ours only when the player deliberately held an Active mate: the hold writes GOWN_HOLD_<id> = 1. An owner-2
-- mate without it (a hold taken on a stock mate by an older build, a legacy save) was never activated: Squads' again. Login, Forget and a replacement body run this;
-- it returns how many were handed back.
function O.normalizeHeld(player)
    local r = host.roster(player)
    if r == nil then return 0 end
    local n = 0
    for _, id in ipairs(r.ids) do
        if host.ownerOf(player, id) == 2 and (player:getCharVar('GOWN_HOLD_' .. tostring(id)) or 0) ~= 1 and O.toStock(player, id) then n = n + 1 end
    end

    return n
end

local function pass(player)
    if player == nil then return end
    player:setLocalVar('GOWN_RUN', os.time())
    player:setLocalVar('GOWN_LOOPQ', 0)      -- a start O.ensure queued has arrived: the loop itself is running (GOWN_RUN)
    -- the master's movement (for `master moving`): last time her position changed by more than 0.3 yalm
    pcall(function()
        local p = player:getPos()
        local x, z = math.floor(p.x * 10), math.floor(p.z * 10)
        if player:getLocalVar('GOWN_MSEEN') == 1 and (math.abs(x - posDec(player:getLocalVar('GOWN_MX'))) > 3 or math.abs(z - posDec(player:getLocalVar('GOWN_MZ'))) > 3) then
            player:setLocalVar('GOWN_MMOVED', os.time())
        end
        player:setLocalVar('GOWN_MX', x + POS_OFF)
        player:setLocalVar('GOWN_MZ', z + POS_OFF)
        player:setLocalVar('GOWN_MSEEN', 1)
    end)
    if player:getLocalVar('GOWN_LS_PENDING') == 1 then pcall(loginState, player) end
    pcall(squadWatch, player)
    pcall(idleHold, player)
    local live = select(2, pcall(O.anyActive, player)) == true      -- (12/15) declared before its first use: it was read here as a nil global, so the bag file was never written
    if live then pcall(function() require('modules/custom/lua/gambitsrevamped/gown_bag').ensure(player) end) end      -- the shared gear bag file: only while the player has an Active mate (pull-off step 6)
    if H ~= nil then
        -- the recast scale and margin are the ledger's module globals: set them from THIS player's charvars right before her mates run
        -- (one pass is one synchronous call), so two players with different settings never pace each other
        pcall(applyRecastSettings, player)
        local mates = owned(player)
        for _, e in ipairs(mates) do
            local ok, err = pcall(tickMate, e)
            pcall(function() require('modules/custom/lua/gambitsrevamped/gown_gearview').ensure(e) end)      -- her gear file and gear swaps
            -- (dressed when called, bare later) the look goes out with the spawn and a client that redraws her from a later
            -- partial update loses the armor; the server's own resend goes out 3 times, 10 s apart, after she comes out.
            -- not for ever: each resend makes the client redraw her, which looked like the squad respawning
            pcall(function()
                local sent = e:getLocalVar('GOWN_LOOK_N')
                local refreshLook = rawget(_G, 'SquadRefreshLook')      -- a Squads global: not there without Squads' look refresh
                if refreshLook ~= nil and sent < 3 and e:isAlive() and os.time() - e:getLocalVar('GOWN_LOOK_AT') >= 10 then
                    e:setLocalVar('GOWN_LOOK_AT', os.time())
                    e:setLocalVar('GOWN_LOOK_N', sent + 1)
                    refreshLook(e)
                end
            end)
            -- an exception never hands her to Squads: she stays Gambits', the error is logged once per mate and message
            if not ok then
                local ek = tostring(e:getID()) .. ':' .. tostring(err)
                if not ERRSEEN[ek] then
                    if ERRN >= 200 then ERRSEEN, ERRN = {}, 0 end
                    ERRSEEN[ek], ERRN = true, ERRN + 1
                    say('error: ' .. tostring(err))
                end
            end
        end

        releaseUnowned(player)
        -- (nothing of ours acts until Activate) the Raise grace and KO hold (gown_raise.lua) run only while this player has an Active
        -- Gambits mate
        live = O.anyActive(player)      -- read again after this pass's ticks
        if vocab ~= nil then vocab.RAISE_LIVE = live end
        -- (pull-off step 2) the [ws] log listener on the player exists only while he has an Active mate
        if live and player:getLocalVar('GOWN_WSL') ~= 1 then
            player:setLocalVar('GOWN_WSL', 1)
            O.logPlayerWs(player)
        elseif not live and player:getLocalVar('GOWN_WSL') == 1 then
            player:setLocalVar('GOWN_WSL', 0)
            pcall(function() player:removeListener('GOWN_WSLOG') end)
        end
        if O.AT ~= nil and O.AT.note ~= nil then pcall(O.AT.note, player:getID(), live) end       -- the wrappers of ours in upstream's paths: only while this is true somewhere
        -- the hate service (once a second per foe) and the puller warning; its [gown-hate] lines only under !gown debug
        if vocab ~= nil then pcall(vocab.tick, player, O.debug == true) end
        pcall(O.sweep)
        local okP, errP = pcall(tickPlayer, player)
        if not okP then say('error: player: ' .. tostring(errP)) end
        local okU, errU = pcall(pushCheck, player)      -- once a second, in this pass: one [gown-status] per changed slot, only when !gown push is on
        if not okU then say('error: push: ' .. tostring(errU)) end
    end

    O.QUIET = O.QUIET or {}
    local qid = player:getID()
    if O.wanted(player) then
        O.QUIET[qid] = nil
        player:timer(O.every, O.passLoop)
    else
        -- (pull-off step 2) nothing of ours is owned, the add-on is not attached: after a short grace (a hand-back finishing its releases) the loop ends;
        -- the next owned mate, `!gown` command or add-on boot starts it again (O.begin)
        local q = (O.QUIET[qid] or 0) + 1
        O.QUIET[qid] = q
        if q < O.QUIET_PASSES then
            player:timer(O.every, O.passLoop)
        else
            O.QUIET[qid] = nil                  -- GOWN_RUN goes stale on its own: O.ensure starts the loop again
            player:setLocalVar('GOWN_LOOPQ', 0)
        end
    end
end
-- the loop calls through GAMBITS_OWN, so a re-run of this file (hot reload) swaps the code the next second
O.passFn = pass
O.passLoop = O.passLoop or function(p) return O.passFn(p) end

-- One loop per player: GOWN_LOOPQ holds the second a start was queued. It is set before the timer is scheduled, so a second Load All, the login's five-second ensure
-- and a spawn wake inside the 100 ms window find it and schedule nothing. The first pass clears it. A queued start that never arrives (zone change, replacement body,
-- logout: the local var goes with the body) goes stale after 3 s, the same as GOWN_RUN.
O.LOOPQ_STALE = 3
function O.ensure(player)
    local now = os.time()
    if now - player:getLocalVar('GOWN_RUN') > 3 then
        local queued = player:getLocalVar('GOWN_LOOPQ')
        if queued ~= 0 and now - queued <= O.LOOPQ_STALE then return end
        player:setLocalVar('GOWN_LOOPQ', now)
        player:timer(100, O.passLoop)
    end
end

-- (pull-off step 2) the per-player loop runs only for a player who has something of ours: an owned mate (owner 1 or 2), or the add-on attached (the
-- push lease). It used to start at every login (the xi.player.onGameIn override, now gone) and ran for every player on the server.
O.QUIET_PASSES = 20
function O.wanted(player)
    local at = O.LEASE ~= nil and O.LEASE[player:getID()] or nil
    if at ~= nil and os.time() - at < (O.PUSH_LEASE or 60) then return true end
    local r = host.roster(player)
    if r == nil then return true end                      -- unreadable: keep going, never drop a mate on a guess
    local peek = host.ownerPeek or host.ownerOf
    for _, id in ipairs(r.ids) do
        if peek(player, id) ~= 0 then return true end
    end

    return false
end

-- start for this player: the login steps once per session (what the xi.player.onGameIn override did at every login: mode, remembered state, squad watch), then the loop
function O.begin(player)
    if player == nil then return end
    -- the login steps ran this session when GOWN_LS_DONE / GOWN_LS_PENDING say so (player local vars: gone at logout, kept across a zone)
    if player:getLocalVar('GOWN_LS_DONE') ~= 1 and player:getLocalVar('GOWN_LS_PENDING') ~= 1 then
        O.gameIn(player, true, false)
    end
    O.ensure(player)
end

-- called from O.owns (their spawn hook asks it for every mate): the first owned mate of a player starts him. Cheap, and the work runs on a timer, not in the hook
function O.wake(player)
    if os.time() - player:getLocalVar('GOWN_RUN') <= 3 or player:getLocalVar('GOWN_WAKE') == os.time() then return end
    player:setLocalVar('GOWN_WAKE', os.time())
    player:timer(100, function(p) pcall(O.begin, p) end)
end

-- "Nothing should revert until you turn on actions for Squads. NOTHING should automatically roll back over to
-- Squads." The login handback (PR #53: owned and held mates went back to owner 0 at every login) is REMOVED. The owner charvar
-- ADDON_OWN_<id> stays 1 (or 2) across logins, zones, restarts and dismiss/call, so the seam's spawn hook reads it at every call (a
-- charvar, no timing dependency) and Squads builds nothing for her. Her rows and row switches persist in charvars; a mate with no Rule Set
-- loaded (GOWN_IDLE_<id> = 1) runs no row. Only two things hand a mate to Squads: the player turns a Squad Action on for her (squadWatch)
-- or types !gown release <slot|all>. Kept for old readers: O.forgetEarlierOwners does nothing and returns 0.
local function forgetEarlierOwners() return 0 end

-- one mate to Squads: owner 0, idle mark off, GOWN_REL_<id> = 1 (gambits mode does not take her again until she is loaded). Her Squads
-- action switches are not touched. The live setup Gambits put on her (held movement, own path, weapon skills, range) is undone.
-- The explicit marker distinguishes a loaded, level-selected list (GOWN_TIER = 0)
-- from a mate which has never had a list.  Pre-marker Active mates are migrated at
-- the only safe general boundary: the player turns a Squad Action on and gives her
-- to Squads.  An idle mate is deliberately not stamped.
local function markSavedList(player, key)
    if key ~= nil then player:setCharVar('GOWN_LIST_' .. tostring(key), 1) end
end

-- Stop (and a release) on the body that is out: she was called owned, so Squads built nothing for her. Her mark comes off and Squads builds her stock
-- rules once now (xi.squad.spawnRules = squadSpawn, which reads the owner switch, already 0 here). What happened is the return value, and O.stockLast[key]:
--   'built'   spawnRules answered true: Squads' rules are on her now
--   'norules' it answered false: Squads has no rules for her job (SCH, DNC, RUN, GEO). A call would fall through to the trust template's own spawn, which a body
--             that is already out never runs again, so nothing runs for her until HER next call. Her mark is kept (as she was)
--   'failed'  no export, or it threw: she is left as she was (mark kept) and Squads runs her after her next call
--   'stock'   nothing to rebuild: she is not out, or Squads built her at her call already
-- Only 'built' and 'stock' are "Squads runs her". The two others ask for one call of HER (dismiss, then call her).
O.stockLast = O.stockLast or {}
function O.stockRulesOnce(player, key)   -- a field, not a local: this file is at the limit of 200 file-level locals
    local status = 'stock'
    pcall(function()
        local hh = getHost()
        local mate = hh ~= nil and hh.mateOf(player, key) or nil
        local sq = rawget(_G, 'xi') ~= nil and xi.squad or nil
        if hh == nil or mate == nil or not hh.hookSeen(mate) then return end
        if hh.ownerOf(player, key) ~= 0 then return end
        if type(sq) ~= 'table' or type(sq.spawnRules) ~= 'function' then status = 'failed' return end
        local old = { mate:getLocalVar('ADDON_OWNED'), mate:getLocalVar('GAMBITS_OWNED') }
        -- the two marks come off inside the same pcall as the call: a write that throws half way still reaches the restore below
        local ok, built = pcall(function()
            mate:setLocalVar('ADDON_OWNED', 0)
            mate:setLocalVar('GAMBITS_OWNED', 0)
            return sq.spawnRules(mate)
        end)
        if ok and built then status = 'built' return end
        status = ok and 'norules' or 'failed'
        pcall(mate.setLocalVar, mate, 'ADDON_OWNED', old[1])
        pcall(mate.setLocalVar, mate, 'GAMBITS_OWNED', old[2])
    end)
    O.stockLast[tostring(key)] = status
    return status
end

local function releaseToSquads(player, key, bySwitch)
    local hh = getHost()
    if hh == nil then return false end
    local wasActive = bySwitch and hh.ownerOf(player, key) == 1 and not isIdle(player, key)
    if hh.setOwner(player, key, 0) ~= 0 then return false end
    if wasActive then markSavedList(player, key) end
    if releaseMate ~= nil then pcall(releaseMate, player, key, true) end      -- confirmed handoff: leave her engine rows alone
    idleClear(player, key)
    pcall(function() if (player:getCharVar('GOWN_HOLD_' .. tostring(key)) or 0) ~= 0 then player:setCharVar('GOWN_HOLD_' .. tostring(key), 0) end end)
    O.stockRulesOnce(player, key)
    setReleased(player, key, true)
    -- GOWN_SAREL_<id>: she went to Squads because a Squad Action was turned on (not !gown release): turning them all off again returns her (squadWatch)
    pcall(function()
        local want = bySwitch and 1 or 0
        if (player:getCharVar('GOWN_SAREL_' .. tostring(key)) or 0) ~= want then player:setCharVar('GOWN_SAREL_' .. tostring(key), want) end
    end)
    bump(player, key)
    return true
end
O.releaseToSquads = releaseToSquads

-- ("Ready behaves exactly like stock XI Forever; the engine claims nothing until he presses Activate") a mate Gambits does not run
-- Active belongs to Squads (owner 0). Squads' spawn seam reads her owner switch at every call: 0 = Squads builds her stock rows, > 0 = Squads
-- builds nothing for her. So Stop, Deactivate, Dismiss all, a call with no Active note and the login migration of an old Ready save all
-- hand her back here. Her saved Gambit List marker (GOWN_LIST_) and level stay, so Activate takes her back with the same list. An entity that
-- is out keeps what Squads built at its call (nothing, if Gambits ran her) until her next call. true when owner 0 reads back.
function O.toStock(player, key)
    local hh = getHost()
    if hh == nil then return false end
    if hh.ownerOf(player, key) ~= 0 then
        if hh.setOwner(player, key, 0) ~= 0 then return false end
        -- the body that is out: the rows Gambits set come off, and the stock distance, position choice and movement are Squads' again
        if releaseMate ~= nil then pcall(releaseMate, player, key, true, true) end
    end
    pcall(function()      -- an older Ready turned her melee off in place: stock melee again
        local mate = hh.mateOf(player, key)
        if mate ~= nil and mate:getLocalVar('GOWN_AAOFF') == 1 then
            mate:setAutoAttackEnabled(true)
            mate:setLocalVar('GOWN_AAOFF', 0)
        end
    end)
    idleClear(player, key)
    O.stockRulesOnce(player, key)
    pcall(function()
        for _, v in ipairs({ 'GOWN_ACTSNAP_', 'GOWN_WANT_', 'GOWN_SAREL_', 'GOWN_HOLD_' }) do
            if (player:getCharVar(v .. tostring(key)) or 0) ~= 0 then player:setCharVar(v .. tostring(key), 0) end
        end
        player:setLocalVar('GOWN_LSR_' .. tostring(key), 0)
    end)
    if O.SQUAD_OFF.is_off(player, key) == true then O.squadStock(player, key) end
    bump(player, key)
    return true
end

-- A marker is written by loadOne and migrated on an Active Actions-ON handoff.
-- This forward declaration keeps the switch watcher above the command helpers.
local resumeFromSquadActions

-- GOWN_SQMODE (master charvar): unset or 1 = an Actions ON on a Squads card keeps the mate with Gambits (default); 2 = the old hand-over to Squads.
function O.squadsKeep(player)
    local ok, v = pcall(function() return player:getCharVar('GOWN_SQMODE') end)
    return not ok or (tonumber(v) or 0) ~= 2
end

-- Actions ON seen for an owned mate in keep mode: drop the saved switch snapshot (so it does not fire again), then bring her back to her saved Gambit
-- List when she was stopped, else her default list. A mate who runs Gambits already is left as she is. Her switches stay as the player set them.
function O.keepOnActionsOn(player, id, hh, name)
    pcall(function() player:setCharVar('GOWN_SWSNAP_' .. tostring(id), 0) end)
    local state = 'still Gambits'
    if isIdle(player, id) then
        local active = resumeFromSquadActions(player, id, hh)
        if not active and O.loadOneKey ~= nil then
            active = select(1, pcall(O.loadOneKey, player, id)) and not isIdle(player, id)
        end
        state = active and 'Active (Gambit List)' or 'Stopped (no list could be loaded; Activate her)'
    end
    print(string.format('[gown] %s (slot %s): Squad Action on: Gambits keeps her, %s (!gown squadsmode release gives these to Squads)',
        tostring(name), tostring(hh.slotForId(player, id) or id), state))
end

-- the ONLY automatic way to Squads, and it is the player's own act: a Squad Action turned on for a mate Gambits owns (Squads menu or
-- !squad sw). Once a second: an owned (1), held (2) or idle mate whose switches read 'on' is released (one transition, one line). Gambits
-- never calls the squad again (no !squad reapply), so if Squads only builds her actions at a call, the line says so. The
-- engine never turns a switch on. An unreadable switch ('?') changes nothing.
squadWatch = function(player)
    local hh = getHost()
    if hh == nil then return end
    local r = hh.roster(player)
    if r == nil then return end
    local pid = 0
    pcall(function() pid = player:getID() end)
    for _, id in ipairs(r.ids) do
        local own = hh.ownerOf(player, id)
        markKnown(player, id)
        -- A mate Squads took because a Squad Action went on comes back Active only when this build has
        -- recorded a saved Gambit List and the out mate still has Gambits rows. Otherwise she is deliberately
        -- Ready with the reason; no stock fallback, recall, reapply, or list reset occurs here.
        if own == 0 and released(player, id) and (player:getCharVar('GOWN_SAREL_' .. tostring(id)) or 0) ~= 0 and modeOf(player) == 'gambits'
            and hh.switchesState(player, id) == 'off' then
            local name = idleName(player, id)
            local active, why = resumeFromSquadActions(player, id, hh)
            local ready = false
            if not active then
                -- not Active is Squads': she stays with Squads (owner 0); only the switch mark goes, so this runs once
                pcall(function() player:setCharVar('GOWN_SAREL_' .. tostring(id), 0) end)
                ready, why = true, why or 'no saved Gambit List'
            end
            -- Match the old retry behavior on an unconfirmed owner write: leave the marker in place
            -- and do not claim either Active or Ready until the next pass can read back owner 1.
            if active or ready then
                SWSEEN[tostring(pid) .. ':' .. tostring(id)] = nil
                local state = active and 'back to Gambits, Active' or ('she stays with Squads (' .. tostring(why) .. '; Activate her for Gambits)')
                print(string.format('[gown] %s (slot %s): Squad Actions off again: %s', tostring(name), tostring(hh.slotForId(player, id) or id), state))
            end
        end
        -- a Ready/Stopped mate is never latched Squad Actions OFF: one migration for an old latch (and any path that still sets one)
        if own ~= 0 and isIdle(player, id) and O.SQUAD_OFF.is_off(player, id) == true then O.squadStock(player, id) end
        local st = (own == 1 or own == 2 or isIdle(player, id)) and hh.switchesState(player, id) or nil
        local sk = tostring(pid) .. ':' .. tostring(id)
        local was = SWSEEN[sk]
        SWSEEN[sk] = st
        -- turned on BY THE PLAYER: seen off a moment ago, or Gambits turned them off itself (its snapshot GOWN_SWSNAP_<id> is there). An
        -- owner written with the switches never turned off (no snapshot, never seen off) is not a Squad Action turned on.
        -- B11: Gambits no longer writes the switches, so the player's act is also a change of the stored number since the last pass
        local raw = st ~= nil and type(hh.switchesRaw) == 'function' and hh.switchesRaw(player, id) or nil
        local rawWas = SWSEEN[sk .. '#raw']
        SWSEEN[sk .. '#raw'] = raw
        local byPlayer = was == 'off' or (player:getCharVar('GOWN_SWSNAP_' .. tostring(id)) or 0) ~= 0 or (rawWas ~= nil and raw ~= nil and raw ~= rawWas)
        if st == 'on' and byPlayer then
            -- A player action (the Squads card or !squad sw) is authoritative
            -- confirmation of ON. Clear the durable OFF latch before any
            -- ownership transition; if that write cannot be confirmed, do
            -- nothing further and let the next pass retry rather than making an
            -- automatic restore possible.
            local cleared, why = O.SQUAD_OFF.set_off(player, id, false)
            if not cleared then
                dbg(string.format('slot %s: Squad Action ON seen but OFF latch was not cleared (%s); ownership unchanged', tostring(id), tostring(why)))
            else
                SWSEEN[sk] = nil
                SWSEEN[sk .. '#raw'] = nil
                local name = idleName(player, id)
                if O.squadsKeep(player) then
                    -- Actions ON on a Squads card keeps her with Gambits by default.
                    O.keepOnActionsOn(player, id, hh, name)
                else
                    releaseToSquads(player, id, true)
                    -- autonomous, not a reply to a command (quiet chat): one server log line
                    print(string.format('[gown] %s (slot %s): Squad Action on: Squads runs her now, Gambits released her (owner 0; call her again if Squads built nothing for her)',
                        tostring(name), tostring(hh.slotForId(player, id) or id)))
                end
            end
        end
    end
end

-- gambits mode takes nobody: Ready is stock XI Forever and the engine claims a mate only when the player presses Activate. This
-- once took every roster mate as owner 1 + idle, so Squads built nothing for them at their next call. `!gown mode gambits` (clearRel) only drops
-- the released marks now. Returns how many mates were taken: always 0.
claimAll = function(player, clearRel, fresh)
    if not clearRel then return 0 end
    local hh = getHost()
    local r = hh ~= nil and hh.roster(player, fresh) or nil
    if r == nil then return 0 end
    for _, id in ipairs(r.ids) do setReleased(player, id, false) end
    return 0
end

-- GOWN_WANT_<id> = os.time() of a load for a mate that was not marked by the seam yet: the call that follows comes out Active. Runs out after WANT_SECS.
local WANT_SECS = 300
local function wantActive(player, key)
    local ok, t = pcall(function() return player:getCharVar('GOWN_WANT_' .. tostring(key)) end)
    t = ok and tonumber(t) or 0
    return t ~= 0 and os.time() - t <= WANT_SECS
end

-- the login state is REMEMBERED. loginState (at login) sets the player localvar GOWN_LSR_<id> = 1 for every owned mate that was
-- Active when he logged out (owner 1, idle mark off: the charvars are the saved state, last write wins, crash included). The first fresh entity
-- of that mate in this session consumes it and comes out Active; a mate that was Ready or off has no mark and follows the Ready-on-call rule.
local function restorePending(player, key)
    local ok, v = pcall(function() return player:getLocalVar('GOWN_LSR_' .. tostring(key)) end)
    return ok and (tonumber(v) or 0) == 1
end

-- EVERY time an owned mate is called or respawns (dismiss/call, Call squad, zone recall, re-summon) she comes out READY:
-- owned, idle (switches off, follows, no rows), until Activate Gambits Revamped / !gown load. A new entity of an owned (owner 1) mate that carries no
-- GOWN_SEEN mark (set by idleMate and by a load on the entity that is out) is a fresh call: idle her exactly like login. A zone change
-- that keeps the same entity keeps her active (the mark stays on the entity).
readyOnCall = function(player, hh)
    local n, restored, byZone = 0, 0, 0
    local zoneChanged = false
    pcall(function()
        local z, was = player:getZoneID(), player:getCharVar('GOWN_ACTZ') or 0
        zoneChanged = was ~= 0 and was ~= z
    end)
    for _, e in ipairs(hh.mates(player)) do
        local k = hh.keyOf(e)
        if k ~= nil and k ~= 0 and hh.ownerOf(player, k) == 1 and e:getLocalVar('GOWN_SEEN') == 1 and not isIdle(player, k) then
            -- (recall) an Active mate that is out: remember it, so a recall (owner KO'd, !squad call all, zone recall) brings her back Active
            -- (round 19: Active again after every zone change) the note is a CHARVAR, so it survives the zone change that replaces the player's entity; it is written only when it changes
            pcall(function()
                if (player:getCharVar('GOWN_ACTSNAP_' .. tostring(k)) or 0) ~= 1 then player:setCharVar('GOWN_ACTSNAP_' .. tostring(k), 1) end
                local z = player:getZoneID()
                if (player:getCharVar('GOWN_ACTZ') or 0) ~= z then player:setCharVar('GOWN_ACTZ', z) end
            end)
        end
        if k ~= nil and k ~= 0 and hh.ownerOf(player, k) == 1 and e:getLocalVar('GOWN_SEEN') ~= 1 then
            if isIdle(player, k) then
                -- owned but not Active (an older build's Ready): Squads' from now on
                e:setLocalVar('GOWN_SEEN', 1)
                if O.toStock(player, k) then n = n + 1 end
            elseif restorePending(player, k) then
                -- she was Active when he logged out: the first call of this session brings her back Active, once
                e:setLocalVar('GOWN_SEEN', 1)
                pcall(function() player:setLocalVar('GOWN_LSR_' .. tostring(k), 0) end)
                bump(player, k)
                restored = restored + 1
            elseif (function() local ok, v = pcall(function() return player:getCharVar('GOWN_ACTSNAP_' .. tostring(k)) end); return ok and v == 1 end)() then
                -- she was Active when she went out (owner KO'd and recalled, a zone change, !squad call all): she comes back Active; only an explicit stop clears the note
                if zoneChanged then byZone = byZone + 1 end
                e:setLocalVar('GOWN_SEEN', 1)
                bump(player, k)
                restored = restored + 1
            elseif wantActive(player, k) then
                -- loaded just before this call (Activate Gambits Revamped, first click, mates called before the load): she comes out Active, once
                e:setLocalVar('GOWN_SEEN', 1)
                pcall(function() player:setCharVar('GOWN_WANT_' .. tostring(k), 0) end)
                bump(player, k)
            else
                -- no Active note: she is not Active, so she is Squads'
                e:setLocalVar('GOWN_SEEN', 1)
                if O.toStock(player, k) then n = n + 1 end
            end
        end
    end

    n = n + O.normalizeHeld(player)
    if n > 0 then print(string.format('[gown] call: %d mate(s) that were not Active handed back to Squads (Squads runs them after their next call)', n)) end
    if restored > 0 then
        print(string.format('[gown] call: %d owned mate(s) came back Active %s', restored,
            byZone > 0 and 'after a zone change' or '(the state remembered from the last logout or before the recall)'))
    end
    return n
end

-- an idle owned mate who is out: melee off in place once per entity (a fresh call clears the local var), so she only follows
idleHold = function(player)
    local hh = getHost()
    if hh == nil then return end
    pcall(readyOnCall, player, hh)
    for _, e in ipairs(hh.mates(player)) do
        local k = hh.keyOf(e)
        if hh.ownerOf(player, k) ~= 0 and isIdle(player, k) then
            if e:getLocalVar('GOWN_AAOFF') ~= 1 then meleeOffInPlace(e) end
            readyGate(e, hh.seamOk())
            -- the stop reaches her movement too: the job's default follow row (N per job), the row the stop
            -- writes for the entity that is out when the stop is given. A mate whose entity is
            -- replaced after the stop (a call, a zone recall, a respawn: every fresh entity of an owned mate comes out
            -- idle through readyOnCall) and a mate stopped while she was not out came out with the STOCK distance: the
            -- stop never reached her. The same writer and the same bookkeeping as an active mate (applyRange through the
            -- guarded writer, campRange for the camp and the pull), so the row is written once per entity, given back
            -- while Squads camps or pulls her and written again when they stop.
            if e:getLocalVar('GOWN_RANGESET') == 0 and e:getLocalVar('GOWN_RANGEWANT') == 0 then
                e:setLocalVar('GOWN_RANGEWANT', 1)     -- the row is wanted on this entity (it is not on her yet)
            end
            local campV, pullV = hh.campState(e)
            campRange(e, campV ~= 0 or pullV ~= 0)
        else
            readyGate(e, false)
        end
    end
end

local function modeInit(player)
    -- no longer promotes an older install to gambits mode at login: nothing is Gambits-owned until the player presses
    -- Activate (modeOnLoad sets the mode then). Mates stay with XI Forever's Squads until that.
    if true then return end
end
O.forgetEarlierOwners = forgetEarlierOwners

-- the seam asks this before Squads' reapply (Apply now) touches a mate: true = Gambits owns her (owner 1 run or 2 held),
-- so Squads skips her (no dismiss, no call, no Rule Set). Nil-safe for any caller; false on any doubt, so Squads works unchanged.
function O.owns(player, mate)
    if O.AO ~= nil and O.AO.stub ~= nil then O.AO.stub = nil end        -- their stub file loaded after ours puts `stub = true` on the shared table: it must never mark Gambits as "not loaded" (load order); cleared at the first ask
    local hh = getHost()
    if hh == nil or player == nil or mate == nil then return false end
    local ok, v = pcall(function()
        local key = hh.keyOf(mate)
        if key == nil or key == 0 then return false end
        if hh.ownedBy(player, mate) ~= true then return false end      -- another player's Trust, or a body with no master
        local own = (hh.ownerPeek or hh.ownerOf)(player, key)      -- ownerPeek: the hook lookup writes nothing (ownerOf moves a legacy owner name)
        return own == 1 or own == 2
    end)
    if ok and v == true then pcall(O.wake, player) end
    return ok and v == true
end

-- (replaces "every login starts every owned mate idle") NOTHING runs until Squads or Gambits is ACTIVATED, and the first
-- login is OFF; after that the on/off state is REMEMBERED across logout and login: what was active comes back active, what was Ready, Stopped
-- or off stays so. The state is the charvars that already hold it (owner ADDON_OWN_<id>, idle mark GOWN_IDLE_<id>, the Squads switches
-- SQUAD_SW_<id>, her level GOWN_TIER_<slot>, the PC switch GOWN_PLAYER_<job>), written when it changes, so a crash keeps the last one.
-- GOWN_KNOWN_<id> = 1 says the login rule has seen this mate: a mate never seen (first login, or one just added) is put OFF here (Gambits:
-- Ready; a Squads-owned mate is only marked known, her Squad Actions are never written here,), a known one is left exactly as saved. GOWN_LSR_<id> (player localvar) marks an owned mate that
-- was Active, for readyOnCall. The roster can be unreadable at the very login: GOWN_LS_PENDING makes the pass try again until it is read.
-- After it ran (GOWN_LS_DONE) a mate that joins the roster is marked known with the state she has (the Squads default or the player's choice).
loginState = function(player)
    local hh = getHost()
    local r = host.roster(player, true)
    if hh == nil or r == nil then return false end
    local handed, back = 0, 0
    for _, id in ipairs(r.ids) do
        local known = (player:getCharVar('GOWN_KNOWN_' .. tostring(id)) or 0) ~= 0
        local own = host.ownerOf(player, id)
        if not known then player:setCharVar('GOWN_KNOWN_' .. tostring(id), 1) end
        -- a mate Squads owns (own 0) is left exactly as saved: her four Squad Actions are the player's, and a stock Squads player who never opens Gambits must not
        -- find them switched off at the first login
        if own == 1 and (isIdle(player, id) or not known) then
            -- the one-time migration of an older save: owned but not Active (the old Ready/Stopped, or a mate never seen) goes back to
            -- Squads. It runs at every login and does nothing once no such mate is left; the saved Gambit List marker stays for Activate.
            player:setLocalVar('GOWN_LSR_' .. tostring(id), 0)
            if O.toStock(player, id) then handed = handed + 1 end
        else
            local active = own == 1
            player:setLocalVar('GOWN_LSR_' .. tostring(id), active and 1 or 0)
            if active then back = back + 1 end
        end
    end

    handed = handed + O.normalizeHeld(player)
    player:setLocalVar('GOWN_LS_DONE', 1)
    player:setLocalVar('GOWN_LS_PENDING', 0)
    if handed > 0 then
        print(string.format('[gown] login: %d mate(s) that were not Active handed back to Squads (Ready is stock XI Forever; Activate takes them with their saved Gambit List)', handed))
    end
    -- (round 4) every bot of the server logs in through here: only a player with a roster has anything to say
    if #r.ids > 0 then print(string.format('[gown] login: %d mate(s) remembered Active (they come back Active when called)', back)) end
    return true
end
O.loginState = loginState

-- a mate that joins the roster after the login rule ran is known from then on, in whatever state she has
markKnown = function(player, id)
    if player:getLocalVar('GOWN_LS_DONE') ~= 1 then return end
    if (player:getCharVar('GOWN_KNOWN_' .. tostring(id)) or 0) == 0 then player:setCharVar('GOWN_KNOWN_' .. tostring(id), 1) end
end

-- per-player override switches (add-on Options > Revamped overrides; `!gown switch <name> on|off`). ONE charvar per player, GOWN_SW_OFF: a bit mask of the
-- switches turned OFF, so no charvar = every switch ON (the default) and a new player needs no setup. It is read live at the point of use (nothing is cached),
-- so a stored OFF is in force from the first tick after login, before the add-on has said a word, and another player's mates are never looked at.
-- The same bit values are read inline by gown_raise.lua (raise = 2), gown_swap.lua (swap = 4) and gown_wearrows.lua (gear = 8).
O.SW = { order = { 'bard', 'raise', 'swap', 'gear' }, bit = { bard = 1, raise = 2, swap = 4, gear = 8 }, CV = 'GOWN_SW_OFF' }
function O.swOff(player, key)
    local bit = O.SW.bit[key]
    if player == nil or bit == nil then return false end
    local ok, v = pcall(function() return player:getCharVar(O.SW.CV) end)
    return ok and math.floor((tonumber(v) or 0) / bit) % 2 == 1
end
function O.swSet(player, key, on)
    local bit = O.SW.bit[key]
    if player == nil or bit == nil then return false end
    local was = O.swOff(player, key)
    if was == (on ~= true) then return true end
    local ok = pcall(function()
        local v = tonumber(player:getCharVar(O.SW.CV)) or 0
        player:setCharVar(O.SW.CV, was and v - bit or v + bit)
    end)
    return ok
end

-- the override body is a field of GAMBITS_OWN: a re-run of this file (hot reload) changes it even where the loader keeps the first override
-- ("the bard range is the biggest problem") Squads gives every squad Bard a 26 yalm buff song radius (scripts/combat/basic/magic_aoe.lua). A Bard
-- Gambits runs keeps the retail radius, so her three songs can be split: March to all, Minuet to the melee, Ballad to the casters.
function O.songRadius(stock, caster, spell)
    local res = stock(caster, spell) --[[@as table]]
    local ok, own = pcall(function()
        -- switch: server setting GOWN_BARD_SONG_RADIUS (xi.settings.map), default ON = the retail radius for a Bard Gambits runs (Active only, below).
        -- OFF = nothing here: the radius is upstream's own (kSquadSongReach, 26 yalms for a squad Bard's March)
        local sw = xi.settings ~= nil and xi.settings.map ~= nil and xi.settings.map.GOWN_BARD_SONG_RADIUS or nil
        if sw == false or sw == 0 or sw == 'off' or sw == 'false' then return nil end
        if spell:getSpellGroup() ~= xi.magic.spellGroup.SONG or spell:getAoE() ~= xi.magic.aoe.PIANISSIMO then return nil end
        if not caster:isTrust() or (res[1] ~= xi.magic.aoe.RADIAL) or not H.ownedMark(caster) then return nil end
        -- the player's own switch (Options > Revamped overrides > Bard song radius): OFF = upstream's reach for HER Bard only
        local okM, owner0 = pcall(function() return caster:getMaster() end)
        if okM and owner0 ~= nil and O.swOff(owner0, 'bard') then return nil end
        -- (inert until Activate) a Bard who is owned but not Active (Ready, idle mark) sings as stock Squads does
        local readyOk, ready = pcall(function()
            local master, id = caster:getMaster(), caster:getLocalVar('SQUAD_ID')
            return isIdle(master, id) or host.ownerOf(master, id) ~= 1
        end)
        if readyOk and ready == true then return nil end
        return xi.combat.magicAoE.calculateSongRadius(caster, spell)
    end)
    if ok and own ~= nil and own < res[2] then
        if caster:getLocalVar('GOWN_SONGR') ~= own then
            caster:setLocalVar('GOWN_SONGR', own)
            print(string.format('[gown] %s sings at %d yalms (Gambits Bard)', tostring(caster:getName()), own))
        end
        return { res[1], own }
    end

    return res
end
-- (pull-off step 1) the override is no longer installed at load: gown_attach.lua puts it in upstream's path while a player has an Active mate
-- and takes it off at zero (a stacked function above ours is left alone and passes through). Same body, same logic as the 12/09 tested one.
O.AT = O.AT or select(2, pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach'))
if type(O.AT) == 'table' and O.AT.register ~= nil then
    O.AT.register('songRadius', { install = function()
        local mag = rawget(_G, 'xi') ~= nil and xi.combat ~= nil and xi.combat.magicAoE or nil
        if type(mag) ~= 'table' then return false end
        return O.AT.field(mag, 'calculateTypeAndRadius', function(stock)
            return function(caster, spell) return O.songRadius(stock, caster, spell) end
        end)
    end })
end

-- your own weapon skills in the same [ws] line the mates get, so a chain you open or close is counted (tools/qa/chain_report.py).
-- Read only: nothing is done to you
function O.logPlayerWs(player)
    pcall(function()
        player:removeListener('GOWN_WSLOG')
        player:addListener('WEAPONSKILL_USE', 'GOWN_WSLOG', function(user, target, skill, tp)
            pcall(function()
                -- log only while this player has an Active Gambits mate; the listener itself is registered at login for everyone
                if O.anyActive ~= nil and not O.anyActive(user) then return end
                local id = type(skill) == 'number' and skill or skill:getID()
                local ok, d = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_ws_data')
                local ws = ok and type(d) == 'table' and d.skills[id] or nil
                local fx = target ~= nil and target:getStatusEffect(xi.effect.SKILLCHAIN) or nil
                print(string.format('[ws] %s used %s at %d TP; chain on foe: %s', user:getName(), ws and ws.name or ('weapon skill ' .. id),
                    tp or 0, fx and ('tier ' .. tostring(fx:getTier())) or 'none'))
            end)
        end)
    end)
end

-- (pull-off step 2) the xi.player.onGameIn override is gone: nothing of ours is in the login path. The login steps run from O.begin.
function O.gameIn(player, firstLogin, zoning)
    -- no login handback and no forced idle: loginState puts a mate never seen OFF and remembers the Active ones (see above);
    -- gambits mode takes the roster mates that are not Squads' (idle). squadWatch: a mate whose Squad Action was turned on is Squads' (released).
    if not zoning then
        pcall(modeInit, player)
        pcall(function() player:setLocalVar('GOWN_LS_DONE', 0) player:setLocalVar('GOWN_LS_PENDING', 1) end)
        pcall(loginState, player)
        pcall(squadWatch, player)
    end
    player:timer(5000, function(playerArg) O.ensure(playerArg) end)
end

-----------------------------------
-- commands
-----------------------------------
local function mateOf(player, slot) return host.mateOf(player, slot) end

-- every mate key we know: the roster (GetSquad) or else the mates in the party
local function rosterKeys(player)
    local r = host.roster(player)
    if r ~= nil then return r.ids end
    local out = {}
    for _, e in ipairs(host.mates(player)) do out[#out + 1] = host.keyOf(e) end
    return out
end
local function owner(player, slot) return host.ownerOf(player, slot) end

-- machine lines (UI_ENGINE_CONTRACT.md): to the player and to the server log. Values have no spaces.
local function token(v)
    v = tostring(v == nil and '-' or v)
    return (v:gsub('%s+', '_'))
end

-- internal `slot` values are mate keys (database ids); a machine line shows the user slot and the id next to it
local function S(player, key)
    if type(key) ~= 'number' then return key end
    if key == 0 then return 'player' end
    local h = getHost()
    return h ~= nil and h.slotForId(player, key) or '?'
end

-- ("clear it all out") the machine lines [gown-ack], [gown-row] and [gown-status] go out only when someone reads
-- them: !gown debug is on, the addon is attached (it turns !gown push on at boot and parses them), the command ended in `machine`, or it
-- is `!gown status ... machine|head`. Server log: acks only under debug. [gown-error] lines always go out.
local MACHINE_CALL = false
-- the push flag is a LEASE, runtime only (never a charvar: a flag that outlived the addon kept the engine printing machine lines into chat
-- after `/addon unload`). `!gown push on` stamps it, the addon renews it with the same line every 20 s while it is loaded, and it ends by
-- itself PUSH_LEASE seconds after the last renewal, at a logout (the table is not saved) and at `push off`. An old GOWN_PUSH charvar is cleared.
O.PUSH_LEASE, O.LEASE = 60, {}
local function pushIsOn(player)
    local pid = player:getID()
    local at = O.LEASE[pid]
    if at ~= nil and os.time() - at < O.PUSH_LEASE then return true end
    O.LEASE[pid] = nil
    local okC, old = pcall(function() return player:getCharVar('GOWN_PUSH') end)
    if okC and (old or 0) ~= 0 then pcall(function() player:setCharVar('GOWN_PUSH', 0) end) end
    return false
end
function O.pushLease(player, on)
    O.LEASE[player:getID()] = on and os.time() or nil
end
local function acksWanted(player)
    if O.debug or MACHINE_CALL then return true end
    return pushIsOn(player)
end

local function emit(player, tag, pairs_, noLog)
    if tag == 'ack' or tag == 'row' or tag == 'status' or tag == 'rule' then
        if not acksWanted(player) then return end
        noLog = noLog or not O.debug
    end
    local parts = { '[gown-' .. tag .. ']' }
    for _, kv in ipairs(pairs_) do
        if kv[1] == 'slot' and kv[2] == 0 then
            parts[#parts + 1] = 'slot=player'
        elseif kv[1] == 'slot' and type(kv[2]) == 'number' then
            parts[#parts + 1] = 'slot=' .. token(S(player, kv[2]))
            parts[#parts + 1] = 'id=' .. token(kv[2])
        else
            parts[#parts + 1] = kv[1] .. '=' .. token(kv[2])
        end
    end
    -- XI's 0x017 chat packet only carries the first 150 bytes. A compact,
    -- checksummed companion precedes its exact status; no writes depend on
    -- tail keys surviving a truncation, or on an earlier occupant of the slot.
    if tag == 'status' and O.named and parts[2] and parts[2]:match('^slot=%d+$') then
        local meta = {}
        for _, kv in ipairs(pairs_) do meta[kv[1]] = kv[2] end
        if meta.mid then
            local flags = (meta.mode == 'gambits' and 'g' or 's') ..
                (meta.squad_actions == 'on' and 'y' or meta.squad_actions == 'off' and 'n' or 'u') ..
                tostring(meta.needs_call) .. tostring(meta.idle) .. tostring(meta.out)
            local body = table.concat({ S(player,meta.slot), meta.slot, meta.job, meta.rev, meta.mid,
                meta.nseq, meta.nlist, meta.ndel, meta.nsig, flags, meta.level, meta.sub, meta.erev }, ':')
            local wire = '[gown-link] b=' .. body
            if #wire <= 119 then
                local hash = 1
                for i = 1, #body do hash = (hash * 257 + body:byte(i)) % 999999937 end
                -- Insert a binding before the variable-length last-action text.
                for i, part in ipairs(parts) do
                    if part:match('^rows=') then
                        table.insert(parts, i + 1, 'nx=' .. hash)
                        player:printToPlayer(wire)
                        break
                    end
                end
            end
        end
    end
    local line = table.concat(parts, ' ')
    player:printToPlayer(line)
    if not noLog then print(line) end
end

local function ack(player, cmd, slot, ok, own)
    emit(player, 'ack', { { 'cmd', cmd }, { 'slot', slot }, { 'ok', ok and 1 or 0 }, { 'owner', own } })
end

local function fail(player, cmd, slot, reason)
    emit(player, 'error', { { 'cmd', cmd }, { 'slot', slot or '-' }, { 'reason', reason } })
end

-----------------------------------
-- the player character (SPEC "Player character automation"). Per-job switch GOWN_PLAYER_<jobId> on the player: 1 = on, else off.
-- Default off; only `!gown player <JOB> on|off` writes it (never login, zone, job change, load or update); pauses never touch it.
-- The engine never acts for the PC: it keeps the switch and reports it ([gown-ack], [gown-status] switch=1 paused=0 reason=-); the
-- client-side player path (core/addon/GambitsRevamped/gr_player.lua) evaluates the rows and sends the actions. The engine still
-- evaluates the job rows on a guarded proxy (no movement, facing, targeting, engaging, acting) for `!gown player suggest` and, under
-- !gown debug only, logs a [gown-suggest] line to the server log. Nothing of this goes to the game chat unless the player typed it.
-----------------------------------
local PSTATE = {}         -- [playerId] = { paused, reason, t, key, row, action }
O.PSTATE = PSTATE
local ACTING = { [30] = true, [28] = true, [6] = true, [3] = true, [12] = true }   -- getCurrentAction: magic, item, ability, WS, ranged

local function playerSwitch(player, jobId) return (player:getCharVar('GOWN_PLAYER_' .. jobId) or 0) == 1 end

-- temporary pauses (never change the switch): dead, cutscene, casting/acting, manual input in the last N s (GOWN_P_IDLE, default 3)
local function playerPause(player)
    local t = os.time()
    local dead = false
    pcall(function() dead = player:isDead() or not player:isAlive() end)
    local pos = nil
    pcall(function() pos = player:getPos() end)
    local tgt = nil
    pcall(function() local x = player:getTarget() tgt = x ~= nil and x:getID() or 0 end)
    -- manual input: the player moved or changed target since the last look
    local px, pz, pt = posDec(player:getLocalVar('GOWN_PX')), posDec(player:getLocalVar('GOWN_PZ')), player:getLocalVar('GOWN_PT')
    local nx, nz = pos and math.floor(pos.x * 10) or 0, pos and math.floor(pos.z * 10) or 0
    local seen = player:getLocalVar('GOWN_PSEEN') == 1
    if seen and (math.abs(nx - px) > 3 or math.abs(nz - pz) > 3 or (tgt or 0) ~= pt) then player:setLocalVar('GOWN_PIN', t) end
    player:setLocalVar('GOWN_PX', nx + POS_OFF)
    player:setLocalVar('GOWN_PZ', nz + POS_OFF)
    player:setLocalVar('GOWN_PT', tgt or 0)
    player:setLocalVar('GOWN_PSEEN', 1)
    if dead then return true, 'dead' end
    local st = nil
    pcall(function() st = player:getStatus() end)
    if st ~= nil and st == ((xi.status and xi.status.CUTSCENE_ONLY) or 6) then return true, 'cutscene' end
    local act = nil
    pcall(function() act = player:getCurrentAction() end)
    if act ~= nil and ACTING[act] then player:setLocalVar('GOWN_PIN', t) return true, 'casting' end
    local idle = player:getCharVar('GOWN_P_IDLE') or 0
    if idle <= 0 then idle = 3 end
    local pin = player:getLocalVar('GOWN_PIN')
    if pin ~= 0 and t - pin < idle then return true, 'manual' end
    return false, nil
end

-- evaluate the player's job rows once, without acting: returns { row, action } or nil
local function playerEvaluate(player, def)
    local pc = H.playerProxy(player)
    local tier = tierOf(nil, 0, player, def)
    local lines = rowsFor(pc, def, tier, player, 0)
    local byId = {}
    for _, r in ipairs(lines) do byId[r.id] = r end
    local list = H.party(pc)
    local ctx = list
    ctx.list, ctx.master, ctx.now, ctx.slot, ctx.tier, ctx.H, ctx.job, ctx.isPlayer = alive(list, player), player, os.time(), 0, tier, H, def.job, true
    H.current[player:getID()] = { def = def, tier = tier, rows = lines, byId = byId, ctx = ctx }
    H.SUGGEST[player:getID()] = nil
    local inFight = H.fighting(list)
    ctx.foe = inFight and player:getTarget() or nil
    local found
    for _, line in ipairs(lines) do
        if found == nil and rowActive(player, 0, pc, line, ctx, inFight) then
            ctx.row = line
            local okW, w = true, true
            if line.when ~= nil then okW, w = pcall(line.when, pc, ctx) end
            if not okW then
                rowError(pc, line, w)
            elseif w then
                local okR, acted = pcall(runLine, pc, line, ctx, ctx.foe)
                if not okR then rowError(pc, line, acted)
                elseif acted then
                    local s = H.SUGGEST[player:getID()]
                    found = { row = line.id, action = s and s.action or 'wait' }
                end
            end
        end
    end

    return found, tier, #lines
end

-- typed = the player asked (!gown player suggest): the line goes to him. Otherwise (the tick) it is server log only, under !gown debug.
local function suggestLine(player, jobName, s, typed)
    local pairs_ = { { 'job', jobName }, { 'row', s and s.row or '-' }, { 'action', s and s.action or 'none' } }
    if typed then emit(player, 'suggest', pairs_) return end
    if not O.debug then return end
    local parts = { '[gown-suggest]' }
    for _, kv in ipairs(pairs_) do parts[#parts + 1] = kv[1] .. '=' .. token(kv[2]) end
    print(table.concat(parts, ' '))
end

tickPlayer = function(player)
    local job = player:getMainJob()
    local def = O.jobs[job]
    if def == nil or not playerSwitch(player, job) then return end
    local st = PSTATE[player:getID()] or {}
    PSTATE[player:getID()] = st
    st.t = os.time()
    st.paused, st.reason = playerPause(player)
    if st.paused then return end
    local s = playerEvaluate(player, def)
    local k = s and (s.row .. '|' .. s.action) or ''
    if s ~= nil and k ~= st.key then suggestLine(player, def.job, s) end
    st.key, st.row = k, s and s.row or nil
end

local function playerStatus(player)
    local job = player:getMainJob()
    local def = O.jobs[job]
    local jobName = JOB_NAMES[job] or (H.JOB and (function() for n, id in pairs(H.JOB) do if id == job then return n end end end)()) or tostring(job)
    local on = playerSwitch(player, job)
    local st = PSTATE[player:getID()] or {}
    local paused, reason = false, nil
    -- only the engine-side pauses the addon cannot see itself (dead, cutscene) are reported: manual input and casting are the addon's
    -- own pauses (it pauses for 2 s on any input of yours), and its own casts must not make the engine say paused
    if on and st.paused and (st.reason == 'dead' or st.reason == 'cutscene') then paused, reason = true, st.reason end
    local tier, rows = '-', 0
    if def ~= nil then tier = tierOf(nil, 0, player, def) rows = #rowsFor(H.playerProxy(player), def, tier, player, 0) end
    local active = on and def ~= nil and not paused
    emit(player, 'status', { { 'slot', 'player' }, { 'job', jobName }, { 'tier', tier }, { 'owner', 0 }, { 'active', active and 1 or 0 },
        { 'rev', player:getCharVar('GOWN_REV_PLAYER') or 0 }, { 'rows', rows }, { 'last', st.row or '-' }, { 'target', 'player' },
        { 'switch', on and 1 or 0 }, { 'paused', paused and 1 or 0 }, { 'reason', paused and reason or '-' } }, not O.debug)   -- a poll: player only, like the mates' status
    if MACHINE_CALL then return end      -- the addon asked: the machine line only, nothing in the chat
    local ons = {}
    for n, id in pairs(H.JOB) do if playerSwitch(player, id) then ons[#ons + 1] = n end end
    table.sort(ons)
    player:printToPlayer(string.format('[gown] player %s: automation %s%s%s. Jobs switched on: %s.',
        jobName, on and 'ON' or 'OFF', paused and (' (paused: ' .. (reason == 'dead' and 'KOed' or tostring(reason)) .. ')') or '', def == nil and ' (no job file)' or '',
        #ons > 0 and table.concat(ons, ' ') or 'none'))
end

-- every setting key a row can have: the U1 keys plus each row's own keys
local function isKey(k)
    if H == nil then return false end
    if H.KEYS[k] then return true end
    for _, r in ipairs(H.SHARED) do if r.keys and r.keys[k] ~= nil then return true end end
    for _, r in ipairs(H.CAMP or {}) do if r.keys and r.keys[k] ~= nil then return true end end
    for _, r in ipairs(H.LATE or {}) do if r.keys and r.keys[k] ~= nil then return true end end
    for _, def in pairs(O.jobs) do
        for _, rows in pairs(def.tiers) do
            for _, r in ipairs(rows) do if r.keys and r.keys[k] ~= nil then return true end end
        end
    end

    return false
end

local function allKeys()
    local out = {}
    for k in pairs(H.KEYS) do out[k] = true end
    for _, r in ipairs(H.SHARED) do for k in pairs(r.keys or {}) do out[k] = true end end
    for _, r in ipairs(H.CAMP or {}) do for k in pairs(r.keys or {}) do out[k] = true end end
    for _, r in ipairs(H.LATE or {}) do for k in pairs(r.keys or {}) do out[k] = true end end
    for _, def in pairs(O.jobs) do
        for _, rows in pairs(def.tiers) do
            for _, r in ipairs(rows) do for k in pairs(r.keys or {}) do out[k] = true end end
        end
    end

    return out
end

-- every row id of a job (all tiers) plus the shared rows
local function allRows(def)
    local out, seen = {}, {}
    for _, r in ipairs(H.CAMP or {}) do if not seen[r.id] then seen[r.id] = true out[#out + 1] = r end end
    for _, r in ipairs(H.SHARED) do if not seen[r.id] then seen[r.id] = true out[#out + 1] = r end end
    for _, r in ipairs(SPEECH) do if not seen[r.id] then seen[r.id] = true out[#out + 1] = r end end
    for _, r in ipairs(REQUEST) do if not seen[r.id] then seen[r.id] = true out[#out + 1] = r end end
    if def ~= nil then
        for _, t in ipairs(TIERS) do
            for _, r in ipairs(def.tiers[t] or {}) do if not seen[r.id] then seen[r.id] = true out[#out + 1] = r end end
        end
    end

    for _, r in ipairs(H.LATE or {}) do if not seen[r.id] then seen[r.id] = true out[#out + 1] = r end end
    return out
end

do
    local ok, n = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_named')
    O.named = nil
    if ok and type(n) == 'table' and GR then
        O.named, n.rules, n.keyAllowed = n, GR, isKey
        n.reserved = function(id)
            for _,row in ipairs(allRows(nil)) do if row.id == id then return true end end
            return false
        end
    end
end

local function minLevelOf(row)
    if row.minLevel ~= nil then return row.minLevel end
    if row.song ~= nil and H.LADDER[row.song] ~= nil then
        local lad, lo = H.LADDER[row.song], nil
        for _, x in ipairs(lad) do if lo == nil or x[1] < lo then lo = x[1] end end
        return lo or 1
    end

    return 1
end

-- seconds until the recast the row's last action started is over (ledger), 0 when ready or unknown
local function readyIn(mate, row)
    if mate == nil or row == nil then return 0 end
    local u = H.lastUse[mate:getID()] and H.lastUse[mate:getID()][row.id]
    if u == nil then return 0 end
    return H.R.left(mate:getID(), u.kind, u.id)
end

-- job abbreviation of a job id ('-' for none): the status line's sub=
local function subName(id)
    if id == nil or id == 0 then return '-' end
    for n, v in pairs(H.JOB) do if v == id then return n end end
    return '-'
end

-- status for one slot: [gown-status] then one [gown-row] per row, then the human lines
-- mode: nil = machine lines and the human lines; 'machine' = machine lines only; 'head' = the [gown-status] line only. The [gown-status] and
-- [gown-row] lines of a poll go to the player only (the server log gets them when !gown debug is on)
-- a mate's name for the status line ('-' when not out or unreadable)
local function nameOf(mate)
    if mate == nil then return '-' end
    local ok, n = pcall(function() return mate:getPacketName() end)
    return (ok and type(n) == 'string' and n ~= '') and n or '-'
end

-- the [gown-status] key list of one slot (also what the push compares); returns pairs, mate, own, tier, chosen, lines, def, jobName
local function statusPairs(player, slot)
    local mate = mateOf(player, slot)
    local own = owner(player, slot)
    local def = mate ~= nil and O.jobs[mate:getMainJob()] or nil
    local jobName = mate ~= nil and (JOB_NAMES[mate:getMainJob()] or ('job' .. tostring(mate:getMainJob()))) or '-'
    local tier, chosen = '-', false
    if def ~= nil then tier, chosen = tierOf(player, slot, mate, def) end
    local lines = (def ~= nil and mate ~= nil) and rowsFor(mate, def, tier, player, slot) or {}
    local k = slotKey(player, slot)
    local tk = TICK[k]
    local r = rev(player, slot)
    local active = own == 1 and def ~= nil and tk ~= nil and os.time() - tk.t <= 3 and tk.rev == r
    local last = LAST[k] and LAST[k]._last or '-'
    local camp = mate ~= nil and H.camp(mate) or { on = false, pull_phase = 0 }
    local atCamp = mate ~= nil and camp.on and H.atCamp(mate, 4) or false
    local pairs_ = { { 'slot', slot }, { 'job', jobName }, { 'tier', tier }, { 'owner', own }, { 'active', active and 1 or 0 },
        { 'rev', r }, { 'rows', #lines }, { 'last', last }, { 'camp', camp.on and 1 or 0 }, { 'at_camp', atCamp and 1 or 0 },
        { 'pulling', camp.pull_phase ~= 0 and 1 or 0 }, { 'town', H.inTown(mate or player) and 1 or 0 },
        { 'food', mate ~= nil and (not H.foodWornOff(mate)) and mate:getLocalVar('GOWN_FOOD') or 0 },
        { 'food_fit', (mate ~= nil and H.foodFits(mate, player:getTarget())) and 1 or 0 },
        -- (audit) the keys the UI reads from the status line: resting (party strip), level and the effective sub job (the editor is level
        -- aware and shows sub rows only for the real sub job). '-' = unknown / none; appended after food_fit so the documented order holds
        { 'resting', (mate ~= nil and H.resting(mate)) and 1 or 0 },
        { 'level', mate ~= nil and H.level(mate) or '-' },
        { 'sub', mate ~= nil and subName(effSub(mate, player)) or '-' },
        -- idle = owned but runs no row (stopped, or no Rule Set loaded yet); mode = gambits|squads (the Squad bar shows it)
        { 'idle', (own ~= 0 and isIdle(player, slot)) and 1 or 0 },
        { 'mode', modeOf(player) },
        { 'aoe', H.aoeRange() },
        -- Squads' action switches for this mate: off (Gambits turned them off), on, ? (unreadable). Appended last; keys are order independent
        { 'squad_actions', (getHost() ~= nil and type(getHost().switchesState) == 'function') and getHost().switchesState(player, slot) or '?' },
        -- needs_call=1: Gambits owns her (owner 1 or 2) but she was called before the load (no ADDON_OWNED mark), so
        -- Squads still runs her until she is called again. The window's Activate Gambits Revamped reads it and recalls the squad once.
        { 'needs_call', (own > 0 and mate ~= nil and not host.hookSeen(mate)) and 1 or 0 },
        -- (shared facts) the sub job she carries (Squads' rule) and whether the support job quest unlocks it; sub= above is the effective one
        { 'sub_set', mate ~= nil and subName(FACTS ~= nil and FACTS.sub(mate, player).set or 0) or '-' },
        { 'sub_unlocked', (FACTS ~= nil and FACTS.subUnlocked(player)) and 1 or 0 },
        -- (2026-11-22) the window's roster without !gsq (gambits_squad.lua is off): out=1 while she is in the party, and her name
        -- (spaces as _). Appended last, so an older addon and a cut line keep every key before them.
        { 'out', mate ~= nil and 1 or 0 },
        { 'name', nameOf(mate) },
        -- the edit revision of her stored rule edits (`!gown rule ...`): the window compares it with the revision in the file it saved
        { 'erev', GR ~= nil and GR.erev(player, slot) or 0 },
        -- the Squad Speaker's switch for this mate (0 = silent, the default); the details are `!gown speak <slot>` -> [gown-speak]
        { 'speak', (SPK ~= nil and SPK.enabled(player, slot)) and 1 or 0 } }
    -- (mate gear ON) gear=N: equipment slots that carry stats on her now (the Squads call dresses owned and Squads-run mates alike);
    -- gear_src=squads (the Squads loader at the call) or - when unreadable. Display only; appended last (keys are order independent)
    local hg = getHost()
    local gn, gsrc = nil, '-'
    if hg ~= nil and type(hg.mateGearCount) == 'function' and slot ~= 0 then
        -- `slot` here is the mate's database key (emit prints the user-facing slot through S): the Squads record is looked up by it
        local okG, a, b = pcall(hg.mateGearCount, player, slot, mate)
        if okG then gn, gsrc = a, b or '-' end
    end
    pairs_[#pairs_ + 1] = { 'gear', gn ~= nil and gn or '-' }
    pairs_[#pairs_ + 1] = { 'gear_src', gsrc }
    local named = O.namedRead(player,slot,mate,def)
    if named and not named.broken then
        pairs_[#pairs_+1] = {'mid',player:getID()}
        pairs_[#pairs_+1] = {'nseq',named.seq}
        pairs_[#pairs_+1] = {'nlist',named.id}
        pairs_[#pairs_+1] = {'ndel',named.del}
        pairs_[#pairs_+1] = {'nsig',named.sig}
    elseif named then
        pairs_[#pairs_+1] = {'reason','bad_bank'}
    end
    return pairs_, mate, own, tier, chosen, lines, def, jobName, k
end

-- ONE human line for one mate (what !gown status, !gown list and !gown <slot> print): slot, name, job, tier, owner, active|idle, rows on/total
function O.mateLine(player, slot, pairs_, mate, own, tier, _, lines, def, jobName)
    if mate == nil then
        return string.format('[gown] slot %s: not in the party, owner %s (%s)', S(player, slot), own == 0 and 'Squads' or 'Gambits', own == 0 and 'Squads runs her' or 'Gambits keeps the slot')
    end
    local active = false
    for _, p in ipairs(pairs_) do if p[1] == 'active' then active = p[2] == 1 end end
    local state = own == 0 and 'Squads' or own == 2 and 'Stopped' or isIdle(player, slot) and 'Ready' or active and 'Active' or 'Ready'
    local on = 0
    for _, row in ipairs(lines) do if rowOn(player, slot, row) then on = on + 1 end end
    return string.format('[gown] slot %s: %s %s %s, owner %s, %s, rows %d/%d on%s%s', S(player, slot), mate:getPacketName(), jobName, tierShow(tier), own == 0 and 'Squads' or 'Gambits', state,
        on, #lines, def == nil and ('; job ' .. tostring(O.missing[jobName] or 'not installed')) or '',
        (own > 0 and not host.hookSeen(mate)) and '; called before Gambits: call her again once' or '')
end

local function status(player, slot, mode, rows)
    local noLog = not O.debug
    local pairs_, mate, own, tier, chosen, lines, def, jobName, k = statusPairs(player, slot)
    emit(player, 'status', pairs_, noLog)
    if mode == 'head' then return end
    local order = 0
    for _, row in ipairs(lines) do
        local fields = { { 'slot', slot }, { 'row', row.id }, { 'on', rowOn(player, slot, row) and 1 or 0 } }
        if row.shared then
            fields[#fields + 1] = { 'order', 0 }
        else
            order = order + 1
            fields[#fields + 1] = { 'order', order }
        end

        fields[#fields + 1] = { 'minLevel', minLevelOf(row) }
        fields[#fields + 1] = { 'ready_in', readyIn(mate, row) }
        -- a use_item line whose item the master does not carry: needs=<Item_name> (the window shows 'needs: Item in your inventory')
        if row.needs ~= nil and mate ~= nil and rowOn(player, slot, row) then
            local okN, need = pcall(row.needs, mate)
            if okN and type(need) == 'string' then fields[#fields + 1] = { 'needs', (need:gsub(' ', '_')) } end
        end
        if row.shared then fields[#fields + 1] = { 'shared', 1 } end
        fields[#fields + 1] = { 'group', row.group or 'job' }
        emit(player, 'row', fields, noLog)
    end

    -- the stored rule edits, one [gown-rule] line each (what the window reads back after a save)
    if mate ~= nil and O.ruleLines ~= nil then pcall(O.ruleLines, player, slot) end
    if mode ~= nil then return end
    -- typed replies are terse: ONE line per mate. The row list only comes with `!gown list <slot>` (rows = true).
    player:printToPlayer(O.mateLine(player, slot, pairs_, mate, own, tier, chosen, lines, def, jobName))
    if mate ~= nil and H.farStanceOn ~= nil and H.farStanceOn(mate) then player:printToPlayer('[gown] WARNING: the far-hold stance is ON for this mate. After Stop all she may stay where she is instead of following you (found on the engine for casters). Turn it off with: !gown set <slot> hold farstance default') end
    if not rows or mate == nil then return end
    order = 0
    for _, row in ipairs(lines) do
        local lr = LAST[k] and LAST[k][row.id]
        local n = row.shared and '-' or tostring(order + 1)
        if not row.shared then order = order + 1 end
        player:printToPlayer(string.format('[gown]   %s. %s %s%s', n, row.id, rowOn(player, slot, row) and 'on' or 'off',
            lr and string.format(' (last: %s, %d s ago)', lr.what or 'acted', os.time() - lr.t) or ''))
    end
end

-- the status push (`!gown push on|off`, default off, per player, a runtime lease). The menu used to poll `!gown status` every few
-- seconds, which filled the chat. Now it asks once, and with the push on the engine sends ONE [gown-status] line for a slot when its
-- state changed: owner, active, job, tier, rows, rev, camp / at_camp / pulling. Checked once a second in `pass`; at most one line per
-- slot per PUSH_GAP seconds (a change inside the gap waits and is sent once with the newest state: coalesced; a change that goes back
-- to the last sent state sends nothing). The first check after `push on` only records the baseline (the menu asks for the state itself).
-- The line goes to the player only; the server log gets it when !gown debug is on. PUSH is runtime only (not saved).
local PUSH, PUSH_GAP = {}, 2
local PUSH_KEYS = { job = true, tier = true, owner = true, active = true, rev = true, rows = true, camp = true, at_camp = true, pulling = true,
    needs_call = true, idle = true, mode = true }
O.PUSH = PUSH

-- her rows switched by themselves (gown_adapt.lua): the window gets her status and every row line, so its list shows what runs
function O.pushRows(player, slot) if pushIsOn(player) then status(player, slot, 'machine') end end

local function pushSig(pairs_)
    local out = {}
    for _, kv in ipairs(pairs_) do
        if PUSH_KEYS[kv[1]] then out[#out + 1] = kv[1] .. '=' .. tostring(kv[2]) end
    end

    return table.concat(out, ' ')
end

pushCheck = function(player)
    local pid = player:getID()
    if not pushIsOn(player) then
        PUSH[pid] = nil
        return
    end

    local st = PUSH[pid]
    local fresh = st == nil
    if fresh then st = {} PUSH[pid] = st end
    local now = os.time()
    for _, i in ipairs(rosterKeys(player)) do
        if owner(player, i) ~= 0 or mateOf(player, i) ~= nil then
            local pairs_ = statusPairs(player, i)
            local sig = pushSig(pairs_)
            local rec = st[i]
            if rec == nil then
                st[i] = { sig = sig, at = fresh and -1000000 or now }       -- a new slot after the baseline is a change: sent at once
                if not fresh then emit(player, 'status', pairs_, not O.debug) end
            elseif sig ~= rec.sig and now - rec.at >= PUSH_GAP then
                rec.sig, rec.at = sig, now
                emit(player, 'status', pairs_, not O.debug)
            end
        end
    end

    -- the battlefield line ([gown-battle]): one line when the state the window shows changes (in or out, the fight, the phase, the adds, the form;
    -- the boss HP and the clock only in steps, so a fight is a handful of lines, never one a second)
    if BF ~= nil then
        local okP, bp = pcall(BF.pairs, player)
        if okP and type(bp) == 'table' then
            local parts = {}
            for _, kv in ipairs(bp) do
                local k, v = kv[1], kv[2]
                if k == 'hp' and type(v) == 'number' then v = math.floor(v / 10) * 10 end
                if k == 'left' and type(v) == 'number' then v = math.floor(v / 30) * 30 end
                parts[#parts + 1] = k .. '=' .. tostring(v)
            end

            local sig = table.concat(parts, ' ')
            if st.battle ~= sig then
                local was = st.battle
                st.battle = sig
                if was ~= nil or sig ~= 'in=0' then emit(player, 'battle', bp, not O.debug) end      -- the first look only records the baseline
            end
        end
    end
end

local SCALE_MIN, SCALE_MAX, MARGIN_MAX, SET_MAX = 10, 1000, 600, 100000
applyRecastSettings = function(player)
    local sc = player:getCharVar('GOWN_RSCALE') or 0
    local mg = player:getCharVar('GOWN_RMARGIN') or 0
    H.R.scale = sc > 0 and math.min(math.max(sc, SCALE_MIN), SCALE_MAX) or 100
    H.R.margin = mg > 0 and math.min(mg - 1, MARGIN_MAX) or 1
end

-- clamp a typed number into 0..hi (inf and huge values land on hi); nil for nan or not a number
local function clampNum(v, lo, hi)
    if type(v) ~= 'number' or v ~= v then return nil end
    return math.min(math.max(v, lo), hi)
end

-- a row id or a name typed in a command: letters, digits, underscore, at most 32 (the charvar name is limited to 64 characters)
local function validName(v) return type(v) == 'string' and #v > 0 and #v <= 32 and v:find('^[%w_]+$') ~= nil end

-- does this row id exist (a row of any job, a shared / late row, or a rule added with `!gown rule add`)? Same answer as `!gown row`: true when the job is
-- not known (the mate is not out), so only a real unknown id is refused. A dead id (a row that was removed) must not store a setting nobody reads.
function O.rowIdKnown(player, slot, rowId)   -- on O: the command function is at Lua's 60 upvalue limit
    local mate = slot ~= 0 and mateOf(player, slot) or nil
    local def = mate ~= nil and O.jobs[mate:getMainJob()] or nil
    if slot == 0 then def = O.jobs[player:getMainJob()] end
    if def == nil then return true, nil end
    for _, r in ipairs(allRows(def)) do if r.id == rowId then return true, def end end
    -- a row of another job, or a settings-only id (hold: farstance, tank_run), is not a dead id: only an id no job carries any more is refused
    if rowId == 'hold' then return true, def end
    for _, j in pairs(O.jobs) do
        for _, r in ipairs(allRows(j)) do if r.id == rowId then return true, def end end
    end
    if O.rules ~= nil then
        local cx = O.ruleCtx(player, slot)
        if cx ~= nil and O.rules.find(cx, rowId) ~= nil then return true, def end
    end
    return false, def
end

-- Gambits never calls the squad again: no !squad reapply from load, stop, hold, off, the login handback
-- or a Squad Action turned back on. That call made Squads apply its own Rule Set to the mates. When a mate needs a new call (she was
-- called while Squads ran her) the reply says so in one line and the player calls her. O.recall stays as an empty record for old readers.
O.recall = { last = {}, pending = {} }

-- strip (Stop = back to Squads): a hand-back of a mate Gambits ran on this body; Squads built nothing for it, so the engine rows are ours and go too
releaseMate = function(player, slot, toSquads, strip)
    local mate = mateOf(player, slot)
    if mate == nil or H == nil then return end
    pcall(function() H.releaseMove(mate) end)
    pcall(function() H.clearOwnPath(mate) end)
    pcall(function() H.stopClear(mate, toSquads and not strip) end)          -- goal, stance, queue, clocks: nothing a row left stays on a stopped mate; (step 2) nor an engine row (not when she goes back to Squads)
    pcall(function() H.wsRestore(mate) end)
    pcall(function() undoOwned(mate, toSquads) end)
    pcall(function() H.stockRestore(mate, not H.foodWornOff(mate)) end)
    pcall(function() H.R.clear(mate:getID()) H.clearBackoff(mate) end)
end

-- the first load takes the whole squad (gambits mode): how many OTHER roster mates are Gambits' and idle after this
-- load (owned and idle, or about to be taken idle by claimAll). skip = { [key] = true } for the mates this load ran.
local function othersIdle(player, skip)
    local n = 0
    local gm = modeOf(player) == 'gambits'
    for _, id in ipairs(rosterKeys(player)) do
        if not skip[id] then
            local own = host.ownerOf(player, id)
            if (own == 1 and isIdle(player, id)) or (gm and own == 0 and not released(player, id)) then n = n + 1 end
        end
    end
    return n
end

-- !gown load <slot>: one mate. batch = part of !gown load all (the caller prints the one line). Never calls the squad again.
local function loadOne(player, slot, tw, batch)
    local mate = mateOf(player, slot)
    -- (a mate who is not out yet is judged by her squad record)
    local mjob = mate ~= nil and mate:getMainJob() or (host.mjobOfId ~= nil and host.mjobOfId(player, host.idForSlot(player, slot)) or nil)
    local def = mjob ~= nil and O.jobs[mjob] or nil
    -- a mate whose job has no Gambits rows is never taken: she stays on Squads, so nobody is left doing nothing
    if mjob ~= nil and mjob > 0 and def == nil then
        local jn = JOB_NAMES[mjob]
        player:printToPlayer(string.format('[gown] slot %s: nothing to load. There are no Gambits rows for her job yet (%s); she stays on Squads.', S(player, slot), jn and (jn .. ' ' .. tostring(O.missing[jn] or 'not installed')) or 'job not supported'))
        fail(player, 'load', slot, 'job_unsupported')
        ack(player, 'load', slot, false, owner(player, slot))
        return false, false
    end
    local named = O.namedRead(player,slot,mate,def)
    if named and (named.broken or (named.id ~= 0 and tw ~= nil)) then
        fail(player, 'load', slot, 'named_in_use')
        return false, false
    end
    -- no level word (load all, a hand back): the stored level stays
    O.standardOnce(player, slot)
    if tw ~= nil and TIER_N[tw] ~= nil then player:setCharVar('GOWN_TIER_' .. slot, TIER_N[tw]) end
    -- one bulk DELETE per prefix (the row ids are not enumerated: a mate that is not in the party has no job, but her job rows'
    -- switches and settings are cleared all the same)
    -- a load with no level word on a mate that already has a saved Gambit List (GOWN_LIST_) keeps her saved ON / OFF
    -- switches and settings. A first load, or a load WITH a level word resets to the level's shipped pattern as before.
    local savedKey = mate ~= nil and host.keyOf(mate) or host.idForSlot(player, slot) or slot
    local keepSw = tw == nil and (player:getCharVar('GOWN_LIST_' .. tostring(savedKey)) or 0) ~= 0
    local okC = not keepSw and type(player.clearVarsWithPrefix) == 'function'
    if okC then
        okC = pcall(function()
            player:clearVarsWithPrefix(string.format('GOWN_C_%d_', slot))
            player:clearVarsWithPrefix(string.format('GOWN_R_%d_', slot))
        end)
    end

    if not okC and not keepSw then
        -- no bulk call: only the vars that exist are written (each setCharVar is a database round trip)
        local keys = allKeys()
        local rows = allRows(def)
        if def == nil then
            -- she is not out: no job to enumerate, so every loaded job's rows are covered
            local seen = {}
            for _, r in ipairs(rows) do seen[r.id] = true end
            for _, d in pairs(O.jobs) do
                for _, r in ipairs(allRows(d)) do if not seen[r.id] then seen[r.id] = true rows[#rows + 1] = r end end
            end
        end

        for _, line in ipairs(rows) do
            for k in pairs(keys) do
                local cn = string.format('GOWN_C_%d_%s_%s', slot, line.id, k)
                if (player:getCharVar(cn) or 0) ~= 0 then player:setCharVar(cn, 0) end
            end

            local rn = string.format('GOWN_R_%d_%s', slot, line.id)
            if (player:getCharVar(rn) or 0) ~= 0 then player:setCharVar(rn, 0) end
        end
    end

    -- A tier of 0 is a valid level-selected list, so keep an explicit durable marker for
    -- the Actions-OFF handback instead of inferring "no list" from GOWN_TIER.
    local listKey = mate ~= nil and host.keyOf(mate) or host.idForSlot(player, slot) or slot
    markSavedList(player, listKey)
    host.setOwner(player, slot, 1)
    idleClear(player, slot)
    if mate ~= nil then pcall(function() mate:setLocalVar('GOWN_SEEN', 1) end) end   -- this entity is loaded: not a fresh call
    -- (Wiring step 1, audit step 2) the take-over itself: the engine rows Squads built when she was called (job rules, songs, a Rule Set) come off now, once per entity. A mate the seam
    -- never marked is not ticked by Gambits until she is called again, so the first tick (setupOwned) is too late for her.
    if mate ~= nil and H ~= nil then pcall(H.stripRows, mate, 'take-over') end
    -- (Activate Gambits Revamped, first click) a mate whose entity the seam never marked (called while Squads ran her, or not out yet) is recalled or called
    -- AFTER this load: that new entity must come out Active, not Ready. readyOnCall honors the stamp once, within WANT_SECS.
    if mate == nil or not host.hookSeen(mate) then pcall(function() player:setCharVar('GOWN_WANT_' .. tostring(slot), os.time()) end) end
    setReleased(player, slot, false)
    modeOnLoad(player)           -- the first load ever switches a fresh install to gambits mode
    bump(player, slot)
    local swWord = owner(player, slot) == 1 and swOff(player, slot) or 'skipped'
    dbg(string.format('slot %s: load, Squads action switches %s', tostring(slot), tostring(swWord)))
    O.begin(player)
    -- a load NEVER calls the squad again: !squad reapply made Squads apply its own Rule Set to the mate
    -- ("So it's still pulling Squads?"). Ownership is spawn-only (the seam marks ADDON_OWNED at the call), so a mate that is out and
    -- was called while Squads ran her keeps what Squads built at that call until the player calls her again; one line says so and
    -- Gambits does nothing else. A mate already marked (loaded, stopped, loaded again in the same spawn) is set up in place by the next
    -- tick (setupOwned); a mate who is not out needs nothing.
    local needsCall = mate ~= nil and not host.hookSeen(mate)
    local tail = (not batch and needsCall) and ' She was called while Squads ran her: call her again once so Gambits takes her.' or ''

    local tier = def ~= nil and tierOf(player, slot, mate, def) or nil
    if not batch and not MACHINE_CALL then            -- `!gown load <slot> machine` (the window): the ack only, no chat line
        local name = mate ~= nil and mate:getPacketName() or ('slot ' .. tostring(S(player, slot)))
        if def ~= nil then
            local rest = othersIdle(player, { [slot] = true }) > 0 and '; the others Stopped' or ''
            player:printToPlayer(string.format('GambitsRevamped: %s is Active, %s %s%s.%s', name, JOB_NAMES[mate ~= nil and mate:getMainJob() or 0] or '', tierShow(tier), rest, tail))
        else
            player:printToPlayer(string.format('GambitsRevamped: %s set to Gambits; her rows load when she is called.%s', name, tail))
        end
    end

    local own = owner(player, slot)
    emit(player, 'ack', { { 'cmd', 'load' }, { 'slot', slot }, { 'ok', own == 1 and 1 or 0 }, { 'owner', own },
        { 'recall', batch and 'batch' or (needsCall and 'needed' or 0) }, { 'needs_call', needsCall and 1 or 0 },
        { 'name', mate ~= nil and mate:getPacketName() or '-' }, { 'tier', tier ~= nil and tostring(tier) or '-' } })
    return own == 1, def ~= nil, needsCall, tier
end

-- A pre-marker selected tier (1..3) is durable evidence from !gown load, so it can
-- recover an already-released legacy mate. Tier 0 remains deliberately ambiguous:
-- it is both a valid level-selected list and a never-loaded default. Those lists are
-- migrated safely at the later Active -> Actions-ON boundary above.
local function hasSavedList(player, key, hh)
    if (player:getCharVar('GOWN_LIST_' .. tostring(key)) or 0) ~= 0 then return true end
    local function selectedTier(k)
        local v = player:getCharVar('GOWN_TIER_' .. tostring(k)) or 0
        return v >= 1 and v <= 3
    end
    if selectedTier(key) then
        markSavedList(player, key)
        return true
    end
    local publicSlot = hh.slotForId ~= nil and hh.slotForId(player, key) or nil
    if publicSlot ~= nil and publicSlot ~= key and selectedTier(publicSlot) then
        markSavedList(player, key)
        return true
    end
    return false
end

O.loadOneKey = function(player, key) return loadOne(player, key, nil, true) end

-- F2: Actions OFF is a non-destructive resume. A marker or the conservative
-- pre-marker tier recovery still requires an out mate with installed rows.
resumeFromSquadActions = function(player, key, hh)
    if not hasSavedList(player, key, hh) then
        return false, 'no saved Gambit List'
    end
    local mate = hh.mateOf(player, key)
    if mate == nil then return false, 'mate is not out' end
    local job = mate:getMainJob()
    if O.jobs[job] == nil then
        return false, 'no Gambits rows for ' .. tostring(JOB_NAMES[job] or job)
    end
    if hh.setOwner(player, key, 1) ~= 1 then return false, 'owner could not be set' end
    setReleased(player, key, false)
    pcall(function() player:setCharVar('GOWN_SAREL_' .. tostring(key), 0) end)
    idleClear(player, key)
    pcall(function() mate:setLocalVar('GOWN_SEEN', 1) end)
    bump(player, key)
    return true
end

-- !gown stop|hold <slot>: one mate (a = 'stop' or 'hold'). batch = part of the all form. returns ok, changed, needsCall
-- both leave her Squads action switches OFF (never restored by themselves) and print one line; neither calls the squad
-- again (no !squad reapply). stop: owner STAYS 1 with the idle mark (Gambits keeps her, no rows, so the seam still marks her owned at the
-- next call and Squads builds nothing); hold: owner 2. She follows you (the trust controller's roam tick) and does nothing else until a
-- Squad Action is turned on (squadWatch releases her), !gown release, or she is loaded again.
local function stopOne(player, slot, a, batch)
    local prev = owner(player, slot)
    local stopMate = mateOf(player, slot)
    if a == 'stop' and prev == 0 and not (stopMate ~= nil and host.hookSeen(stopMate)) then
        -- Gambits never had her: nothing to stop, and her Squads switches are not touched
        player:printToPlayer(string.format('GambitsRevamped: %s is not run by Gambits, nothing changed.', (idleName(player, slot))))
        emit(player, 'ack', { { 'cmd', 'stop' }, { 'slot', slot }, { 'ok', 1 }, { 'owner', 0 }, { 'recall', 0 }, { 'name', (idleName(player, slot)) } })
        return true, false, false
    end
    if a == 'stop' then
        -- Stop = Squads' again (owner 0). The entity that is out keeps what Squads built at its call (nothing, Gambits ran her), so
        -- Squads runs her after her next call; nothing calls her here.
        local name = idleName(player, slot)
        local ok = O.toStock(player, slot)
        local back = owner(player, slot)
        if not ok then
            player:printToPlayer(string.format('[gown] slot %s (id %d): stop FAILED: her owner switch (ADDON_OWN_%d) reads back %d, not 0.', S(player, slot), slot, slot, back))
            fail(player, a, slot, 'readback_' .. tostring(back))
            ack(player, a, slot, false, back)
            return false, false, false
        end
        if not batch and noOwnedLeft(player) then pcall(dropCamp, player, 'the last mate Gambits ran was stopped') end
        local rules = O.stockLast[tostring(slot)] or '-'
        local recall = rules == 'norules' or rules == 'failed'
        if not batch then
            player:printToPlayer(string.format(rules == 'built' and O.STOCK_NOW or (rules == 'norules' and O.STOCK_NORULES or O.STOCK_TEXT), name))
        end
        emit(player, 'ack', { { 'cmd', a }, { 'slot', slot }, { 'ok', 1 }, { 'owner', back }, { 'recall', batch and 'batch' or (recall and 'needed' or 0) },
            { 'rules', rules }, { 'name', name or '-' } })
        return true, true, recall
    end
    -- (review 12/15) a hold never acquires: only a mate Gambits runs Active can be held
    if a == 'hold' and (prev == 0 or (prev == 1 and isIdle(player, slot))) then
        player:printToPlayer(string.format('GambitsRevamped: %s is not Active, so there is nothing to hold (Activate her first).', (idleName(player, slot))))
        fail(player, a, slot, 'not_active')
        ack(player, a, slot, false, prev)
        return false, false, false
    end
    local want = 2
    local back = host.setOwner(player, slot, want)
    bump(player, slot)
    if back == want and a == 'hold' then pcall(function() player:setCharVar('GOWN_HOLD_' .. tostring(slot), 1) end) end
    if back ~= want then
        player:printToPlayer(string.format('[gown] slot %s (id %d): %s FAILED: her owner switch (ADDON_OWN_%d) reads back %d, not %d.', S(player, slot), slot, a, slot, back, want))
        fail(player, a, slot, 'readback_' .. tostring(back))
        ack(player, a, slot, false, back)
        return false, false, false
    end

    -- (review 12/15) a Hold never clears an explicit Squad Actions OFF (no ON was asked for), and with it set Hold changes only the owner: no idle mark,
    -- no melee off in place, no follow row (distance, auto attack stay as they are)
    local keepOff = a == 'hold' and O.SQUAD_OFF.is_off(player, slot) == true
    releaseMate(player, slot)
    local swWord, name
    if keepOff then
        swWord, name = 'latched', idleName(player, slot)
    else
        swWord, name = idleMate(player, slot)
        -- A row's stance is gone, but this mate still belongs to Gambits. Apply the job default and preserve the original
        -- snapshot for handoff; the normal range guard leaves another writer (or an active Squads camp/pull) alone.
        if stopMate ~= nil then pcall(applyRange, stopMate) end
    end
    setReleased(player, slot, false)
    local changed = prev ~= 0 or (stopMate ~= nil and host.hookSeen(stopMate))
    -- out, but called while Squads ran her (no ADDON_OWNED mark): what Squads built at that call stays until she is called again
    local needsCall = stopMate ~= nil and not host.hookSeen(stopMate)
    dbg(string.format('slot %s: %s, owner reads back %d, Squads action switches %s', tostring(slot), a, back, tostring(swWord)))
    if a == 'stop' and not batch and noOwnedLeft(player) then pcall(dropCamp, player, 'the last mate Gambits ran was stopped') end
    -- terse: a stop|hold all prints ONE summary line (stopAll), not a line per mate
    if not batch then
        player:printToPlayer(string.format(IDLE_TEXT, name) .. (needsCall and ' (call her again once: Squads set her up when she was called)' or ''))
    end
    emit(player, 'ack', { { 'cmd', a }, { 'slot', slot }, { 'ok', 1 }, { 'owner', back }, { 'recall', batch and 'batch' or (needsCall and 'needed' or 0) },
        { 'name', name or '-' } })
    return true, changed, needsCall
end

-- !gown load all [tier]: every roster mate whose job has a gown_jobs file, ONE line, no recall. Mates that are not out (job unknown)
-- or whose job has no file are skipped and named on that line.
local function loadAll(player, tw)
    if not host.seamOk() then
        seamFail(player)
        player:printToPlayer(string.format('[gown] load all: not done. The Squads seam is %s, so Gambits does not take any mate (they stay with Squads).', host.seamInfo()))
        fail(player, 'load', 'all', 'seam_missing_or_mismatch')
        return
    end

    local done, skipped, failed, calls, out = 0, 0, 0, 0, 0
    local any = false
    local tiers, nTiers, firstTier = {}, 0, nil
    local skipNotes = {}
    local loadedKeys = {}
    for _, key in ipairs(rosterKeys(player)) do
        any = true
        local mate = mateOf(player, key)
        local def = mate ~= nil and O.jobs[mate:getMainJob()] or nil
        if mate ~= nil then out = out + 1 end
        if mate == nil then
            skipped = skipped + 1
            skipNotes[#skipNotes + 1] = string.format('slot %s not out', tostring(S(player, key)))
        elseif def == nil then
            skipped = skipped + 1
            local jn = JOB_NAMES[mate:getMainJob()]
            skipNotes[#skipNotes + 1] = string.format('%s (%s, no Gambit List)', mate:getPacketName(), jn or 'job not supported')
        else
            local ok, _, needsCall, tier = loadOne(player, key, tw, true)
            if ok then done = done + 1 loadedKeys[key] = true else failed = failed + 1 end
            if ok and needsCall then calls = calls + 1 end
            if ok and tier ~= nil and not tiers[tier] then tiers[tier], nTiers, firstTier = true, nTiers + 1, tier end
        end
    end

    local text
    if not any then
        text = 'GambitsRevamped: no squad mates found.'
    else
        local tierText = nTiers == 1 and tierShow(firstTier) or 'mixed Starter, Standard and Full'
        text = string.format('GambitsRevamped: %d mate%s Active (%s)', done, done == 1 and '' or 's', tierText)
        if done > 0 and othersIdle(player, loadedKeys) > 0 then text = text .. '; the others Stopped' end
        if failed > 0 then text = text .. string.format(', %d failed', failed) end
        if skipped > 0 then text = text .. ', skipped: ' .. table.concat(skipNotes, ', ') end
        text = text .. '.'
        if calls > 0 then text = text .. string.format(' %d of them were called while Squads ran them: call the squad again once so Gambits takes them.', calls) end
    end
    -- the window's Activate Gambits Revamped (`... machine`) reads the ack and says the outcome itself: no chat line then
    if not MACHINE_CALL then player:printToPlayer(text) end
    -- out = mates in the party now; needs_call = how many of the loaded ones were called before the load (Squads still runs them)
    emit(player, 'ack', { { 'cmd', 'load' }, { 'slot', 'all' }, { 'ok', (done > 0 and failed == 0) and 1 or 0 }, { 'loaded', done }, { 'skipped', skipped },
        { 'failed', failed }, { 'out', out }, { 'recall', calls > 0 and 'needed' or 0 }, { 'needs_call', calls },
        { 'tier', any and (nTiers == 1 and tostring(firstTier) or 'tier_by_level') or '-' } })
end

-- !gown stop|hold|off all: every roster mate that Gambits owns or marked; one line per mate, no recall
local function stopAll(player, a)
    if a == 'hold' and not host.seamOk() then
        seamFail(player)
        player:printToPlayer(string.format('[gown] hold all: not done. The Squads seam is %s, so Gambits does not take any mate.', host.seamInfo()))
        fail(player, 'hold', 'all', 'seam_missing_or_mismatch')
        return
    end

    local done, skipped, failed, calls = 0, 0, 0, 0
    for _, key in ipairs(rosterKeys(player)) do
        local prev = owner(player, key)
        if a == 'stop' and prev == 0 then
            skipped = skipped + 1
            dbg(string.format('slot %s: already Squads own, nothing to stop', tostring(S(player, key))))
        elseif a == 'hold' and (prev ~= 1 or isIdle(player, key)) then
            skipped = skipped + 1          -- already held, or Squads' own (hold all keeps what Gambits runs; it does not take new mates)
        else
            local ok, _, needsCall = stopOne(player, key, a, true)
            if ok then done = done + 1 else failed = failed + 1 end
            if ok and needsCall then calls = calls + 1 end
        end
    end

    if a == 'stop' and done > 0 and noOwnedLeft(player) then pcall(dropCamp, player, 'the last mate Gambits ran was stopped') end
    if done == 0 and failed == 0 then
        player:printToPlayer(string.format('GambitsRevamped: %s all, nobody to change.', a))
    else
        player:printToPlayer(string.format('GambitsRevamped: %s %d mate%s%s.%s', a == 'stop' and 'Stopped' or 'Held', done, done == 1 and '' or 's',
            failed > 0 and string.format(', %d failed', failed) or '',
            a == 'stop' and (' Squads runs them again: now when they are out, otherwise after their next call.' .. (calls > 0 and string.format(' %d of them need an individual recall: dismiss her and call her once (no rules were built for her).', calls) or ''))
                or (calls > 0 and string.format(' %d were called while Squads ran them: call the squad again once.', calls) or '')))
    end
    emit(player, 'ack', { { 'cmd', a }, { 'slot', 'all' }, { 'ok', failed == 0 and 1 or 0 }, { 'done', done }, { 'skipped', skipped },
        { 'failed', failed }, { 'recall', calls > 0 and 'needed' or 0 } })
end
-- the command helpers of persistent ownership, outside onTrigger (LuaJIT's 60 upvalue limit)
-- !gown <slot> on: Gambits owns her (owner 1), idle mark and release mark off, switches off
local function takeOn(player, slot)
    host.setOwner(player, slot, 1)
    bump(player, slot)
    O.begin(player)
    swOff(player, slot)
    idleClear(player, slot)
    setReleased(player, slot, false)
    modeOnLoad(player)
    player:printToPlayer(string.format('[gown] slot %s: Gambits OWNS it.', S(player, slot)))
end

-- stop, off, hold, release while gown_common is dead: only the host layer
local function deadCmd(player, fh, slotS, want, cmdName)
    local key = fh.idForSlot(player, tonumber(slotS))
    if key == nil then
        emit(player, 'error', { { 'cmd', cmdName }, { 'slot', slotS }, { 'id', '-' }, { 'reason', 'slot_unmapped' } })
        return
    end

    if cmdName ~= 'release' and fh.ownerOf(player, key) == 0 then
        player:printToPlayer(string.format('GambitsRevamped: %s is not run by Gambits, nothing changed.', (idleName(player, key))))
        emit(player, 'ack', { { 'cmd', cmdName }, { 'slot', key }, { 'ok', 1 }, { 'owner', 0 } })
        return
    end

    local back
    if want == 0 then
        -- (review 12/15) Stop and Off are Release: the same cleanup path (owner 0, idle mark off, the stock rebuild, the release mark), so the
        -- acknowledgement is true even with the engine down
        O.releaseToSquads(player, key, false)
        back = fh.ownerOf(player, key)
    else
        back = fh.setOwner(player, key, want)
    end
    -- switches stay off, no snapshot restore, no squad call
    if want ~= 0 and back == want then
        if cmdName == 'hold' then pcall(function() player:setCharVar('GOWN_HOLD_' .. tostring(key), 1) end) end
        idleMate(player, key)
        if not DEADLOGGED[key] then
            DEADLOGGED[key] = true
            dbg(string.format('engine down: slot %s left idle and still Gambits (owner %d), not handed to Squads', tostring(slotS), back))
        end
    end
    bump(player, key)
    player:printToPlayer(string.format('[gown] slot %s (id %d): %s with Gambits OFF (gown_common did not load): owner switch reads back %d.', slotS, key, cmdName, back))
    if back == want and want ~= 0 then player:printToPlayer(string.format(IDLE_TEXT, (idleName(player, key)))) end
    emit(player, 'ack', { { 'cmd', cmdName }, { 'slot', key }, { 'ok', back == want and 1 or 0 }, { 'owner', back } })
end

-- !gown release <slot|all>
local function releaseCmd(player, b, bLow)
    -- !gown release <slot|all>: the explicit way to give a mate to Squads. owner 0, idle mark off, her Squads action
    -- switches stay exactly as they are (turn them on in the Squads menu, or !gown restore), gambits mode does not take her back
    -- until she is loaded. One echo line.
    local keys = {}
    if bLow == 'all' then
        for _, k in ipairs(rosterKeys(player)) do
            if owner(player, k) ~= 0 or isIdle(player, k) then keys[#keys + 1] = k end
        end
    elseif tonumber(b) ~= nil then
        keys = { tonumber(b) }
    else
        player:printToPlayer('[gown] use: !gown release <slot|all> (gives her to Squads; her Squad Action switches stay as they are)')
        fail(player, 'release', nil, 'no_slot')
        return
    end

    local names = {}
    for _, k in ipairs(keys) do
        local name = idleName(player, k)
        local ok = releaseToSquads(player, k)
        names[#names + 1] = name
        local rules = O.stockLast[tostring(k)] or '-'
        emit(player, 'ack', { { 'cmd', 'release' }, { 'slot', k }, { 'ok', ok and 1 or 0 }, { 'owner', owner(player, k) },
            { 'recall', (rules == 'norules' or rules == 'failed') and 'needed' or 0 }, { 'rules', rules } })
    end
    if bLow == 'all' and noOwnedLeft(player) then pcall(dropCamp, player, 'every mate was released to Squads') end
    player:printToPlayer(#names == 0 and 'GambitsRevamped: release all, nobody to release.'
        or string.format('GambitsRevamped: released %s to Squads (Squad Action switches left as they are).', table.concat(names, ', ')))
end

-- !gown squads off|on [all|<slot>]: Squads' own four action switches (melee, ranged, ja, magic = SQUAD_SW_<id>, the Actions OFF/ON of
-- the Squads card) for the mates SQUADS runs, so a Gambits test sees only Gambits actions. Follow and movement stay stock. Off keeps the old value once
-- (GOWN_SWSNAP_), on sets all four switches ON (the Squads Actions ON button; no snapshot is replayed). A mate Gambits owns is skipped: Squads builds nothing for her, and a switch turned back on would hand her to Squads.
function O.squadsCmd(player, b, c)
    local want, who = tostring(b or ''):lower(), tostring(c or 'all'):lower()
    if who == '' or who == 'machine' then who = 'all' end
    if want ~= 'on' and want ~= 'off' then
        player:printToPlayer('[gown] use: !gown squads off|on [all|<slot>] (Squads actions off for the mates Squads runs; Gambits-owned mates are left alone)')
        fail(player, 'squads', nil, 'usage')
        return
    end
    local keys = {}
    if who == 'all' then
        keys = rosterKeys(player)
    elseif tonumber(who) ~= nil then
        local k = host.idForSlot(player, tonumber(who))
        if k ~= nil then keys = { k } end
    end
    if #keys == 0 then
        player:printToPlayer('[gown] squads ' .. want .. ': no such mate.')
        fail(player, 'squads', nil, 'no_slot')
        return
    end
    local h, done, skipped = getHost(), 0, 0
    for _, k in ipairs(keys) do
        if owner(player, k) ~= 0 and not released(player, k) and want == 'on' then
            -- an owned mate (Active or Ready) is not Squads-run, but a latch or all-off switches an older build left must go: explicit ON is the one
            -- way back. Ownership is not touched (O.squadStock records the write as seen, so squadWatch neither resumes nor releases her).
            local lw, sw = O.squadStock(player, k)
            local ok = lw == 'off_cleared' or lw == 'already'
            if ok then done = done + 1 end
            emit(player, 'ack', { { 'cmd', 'squads' }, { 'slot', k }, { 'ok', ok and 1 or 0 }, { 'state', want }, { 'result', ok and (sw == 'on' and 'on' or 'already') or 'unreadable' } })
        elseif owner(player, k) ~= 0 and not released(player, k) then
            skipped = skipped + 1
        elseif h ~= nil and type(h.switchesAllOff) == 'function' then
            local r
            if want == 'off' then
                r = h.switchesAllOff(player, k)
                -- Squad actions are ACTIONS: engaging and following are not switched off here, so the mate's melee stays as it is
            else
                -- on = the Squads Actions ON button: every switch on (SQUAD_SW_<id> = 0), melee auto-attack back on for a mate that is out
                -- (what `!squad sw <slot> all on` does); no stored snapshot is replayed
                r = type(h.switchesAllOn) == 'function' and h.switchesAllOn(player, k) or h.switchesRestore(player, k)
                local mate = h.mateOf(player, k)
                if mate ~= nil then pcall(function() mate:setAutoAttackEnabled(true) end) end
            end
            -- The raw Squads switch is not enough: preserve an explicit OFF
            -- separately so Gambits lifecycle paths cannot replay its snapshot.
            -- If that latch cannot be confirmed, the acknowledgement fails.
            local changed = r == 'off' or r == 'already' or r == 'restored' or r == 'on' or r == 'none' or r == 'left'
            if changed and not select(1, O.SQUAD_OFF.set_off(player, k, want == 'off')) then r = 'unreadable' end
            if r == 'off' or r == 'already' or r == 'restored' or r == 'on' then done = done + 1 end
            emit(player, 'ack', { { 'cmd', 'squads' }, { 'slot', k }, { 'ok', (r == 'off' or r == 'on' or r == 'already' or r == 'restored' or r == 'none' or r == 'left') and 1 or 0 }, { 'state', want }, { 'result', r} })
        end
    end
    player:printToPlayer(string.format('GambitsRevamped: Squad actions %s for %d mate%s%s.%s', want:upper(), done, done == 1 and '' or 's',
        skipped > 0 and string.format(', %d Gambits-owned left alone', skipped) or '',
        want == 'on' and ' Melee is back on for the mates that are out.' or ' Following is unchanged.'))
end

-- !gown songs <slot> <song> [song ...] [on <member>] [once] | off   (/gambit order <bard> songs ..., the old GearSwap "keep singing")
-- Her own lines sing March, Minuet and Ballad; Madrigal, Paeon and Minne take the place of one of them (H.SONG_SWAPS). The order is kept on
-- her (GOWN_KEEP_<place>, read by H.songNow before the Tactician's picks) until a new order or `off`; `once` asks for it for 300 s only.
-- Songs reach everyone near her: `on <member>` is accepted and named in the answer, she does not walk to him. Her spot is not touched.
O.SONG_WORDS = { madrigal = 'MADRIGAL', mad = 'MADRIGAL', acc = 'MADRIGAL', paeon = 'PAEON', minne = 'MINNE', def = 'MINNE', march = 'MARCH',
    minuet = 'MINUET', min = 'MINUET', att = 'MINUET', ballad = 'BALLAD', ballad1 = 'BALLAD', ballad2 = 'BALLAD', ballad3 = 'BALLAD', mp = 'BALLAD' }
function O.songsCmd(player, RW)
    local tell = function(t) player:printToPlayer(t) end
    local slotN = tonumber(RW[1])
    local key = slotN ~= nil and host.idForSlot(player, slotN) or nil
    local mate = key ~= nil and mateOf(player, key) or nil
    if mate == nil or H == nil then
        tell('[gown] use: !gown songs <slot> <song> [song ...] [on <member>] [once], or !gown songs <slot> off (no squad mate in that slot)')
        fail(player, 'songs', RW[1] or '-', 'no_slot')
        return
    end
    local name = (idleName(player, key))
    if mate:getMainJob() ~= 10 then
        tell(string.format('GambitsRevamped: %s is not a Bard; nothing changed.', name))
        fail(player, 'songs', key, 'not_a_bard')
        return
    end
    local places = { 'MINUET', 'MARCH' }
    local words, member, once = {}, nil, false
    local i = 2
    while RW[i] ~= nil do
        local w = tostring(RW[i]):lower()
        if w == 'on' and RW[i + 1] ~= nil then
            member, i = tostring(RW[i + 1]), i + 1
        elseif w == 'once' then
            once = true
        else
            words[#words + 1] = w
        end
        i = i + 1
    end
    -- a new order replaces the one before (one song order per Bard, as the old GearSwap kept one per target)
    for _, p in ipairs(places) do mate:setLocalVar('GOWN_KEEP_' .. p, 0) end
    if words[1] == nil or words[1] == 'off' or words[1] == 'clear' or words[1] == 'stop' then
        tell(string.format('GambitsRevamped: %s sings her own songs again.', name))
        return
    end
    local function word(s) return s:sub(1, 1) .. s:sub(2):lower() end
    local sung, unknown, given = {}, {}, {}
    for _, w in ipairs(words) do
        local song = O.SONG_WORDS[w]
        local place = song ~= nil and H.SONG_SWAPS[song] or nil
        if song == nil then
            unknown[#unknown + 1] = w
        elseif place ~= nil and given[place] then
            unknown[#unknown + 1] = w .. ' (' .. word(given[place]) .. ' has that place)'
        elseif place ~= nil then
            local idx = 0
            for n, s in ipairs(H.SWAP_SONGS) do if s == song then idx = n end end
            if once then H.wishSong(mate, song, 300) else mate:setLocalVar('GOWN_KEEP_' .. place, idx) end
            given[place] = song
            sung[#sung + 1] = word(song) .. ' (in place of ' .. word(place) .. ')'
        else
            sung[#sung + 1] = song          -- one of her own lines: named below unless an ordered song took its place
        end
    end
    for n = #sung, 1, -1 do
        local s = sung[n]
        if not s:find(' ', 1, true) then
            if given[s] then
                table.remove(sung, n)
                unknown[#unknown + 1] = word(s):lower() .. ' (' .. word(given[s]) .. ' sings in its place)'
            else
                sung[n] = word(s)
            end
        end
    end
    tell(string.format('GambitsRevamped: %s %s %s.%s%s', name, once and 'sings once:' or 'keeps singing', #sung > 0 and table.concat(sung, ', ') or 'her own songs',
        #unknown > 0 and (' Not taken: ' .. table.concat(unknown, ', ') .. '.') or '',
        member ~= nil and (' Songs reach everyone near her, ' .. member .. ' too when close.') or ''))
end

-- !gown squadsmode keep|release (default keep: Actions ON on a Squads card keeps her with Gambits)
-- !gown squadsrules off <slot|all>: their Squads Rule Set (squad_rulesets.lua) is cleared for the mate's main job and Gambits takes her, Stopped until her list loads
function O.squadsModeCmd(player, b, c)
    local w = tostring(b or ''):lower()
    if w == 'keep' then player:setCharVar('GOWN_SQMODE', 1)
    elseif w == 'release' then player:setCharVar('GOWN_SQMODE', 2)
    elseif w == 'rules' then
        local who = tostring(c or 'all'):lower()
        local ok, R = pcall(require, 'modules/custom/lua/squad_rulesets')
        local keys = who == 'all' and rosterKeys(player) or { host.idForSlot(player, tonumber(who) or -1) }
        local n = 0
        for _, k in ipairs(keys) do
            local mate = mateOf(player, k)
            if ok and type(R) == 'table' and type(R.select) == 'function' and mate ~= nil then pcall(R.select, player, k, mate:getMainJob(), nil) end
            if host.setOwner(player, k, 1) == 1 then
                setReleased(player, k, false)
                if released ~= nil then pcall(function() player:setCharVar('GOWN_SAREL_' .. tostring(k), 0) end) end
                if not isIdle(player, k) and owner(player, k) == 1 then n = n + 1 else idleMate(player, k) n = n + 1 end
                bump(player, k)
            end
        end
        player:printToPlayer(string.format('GambitsRevamped: Squads Rule Sets cleared and Gambits owns %d mate(s) (Stopped until you load a Gambit List).', n))
        return
    else
        player:printToPlayer('[gown] squadsmode ' .. (O.squadsKeep(player) and 'keep' or 'release') .. ' (!gown squadsmode keep|release, !gown squadsmode rules <slot|all>)')
        return
    end
    player:printToPlayer(w == 'keep' and 'GambitsRevamped: Actions ON on a Squads card keeps the mate with Gambits.'
        or 'GambitsRevamped: Actions ON on a Squads card hands the mate to Squads (the old way).')
end

-- !gown mode [gambits|squads]
local function modeCmd(player, bLow)
    -- !gown mode [gambits|squads]. gambits: every squad mate is Gambits-owned (owner 1), the ones with no Rule Set
    -- idle, and mates given to Squads are taken back. squads: every mate back on Squads defaults (owner 0, no idle mark) and her
    -- Squads action switches put back from the snapshot (the existing restore). No argument: report. Fresh installs start as squads
    -- and turn gambits at the first load.
    if bLow == 'gambits' then
        if not host.seamOk() then
            seamFail(player)
            player:printToPlayer(string.format('[gown] mode gambits: not set. The Squads seam is %s, so Gambits does not take any mate.', host.seamInfo()))
            fail(player, 'mode', 'all', 'seam_missing_or_mismatch')
            return
        end

        player:setCharVar('GOWN_MODE', 1)
        local n = claimAll(player, true, true)
        O.begin(player)
        player:printToPlayer(string.format('Gambits mode: on. Squads runs every mate until you Activate her (%d taken).', n))
    elseif bLow == 'squads' then
        player:setCharVar('GOWN_MODE', 2)
        local n = 0
        for _, k in ipairs(rosterKeys(player)) do
            if owner(player, k) ~= 0 or isIdle(player, k) then
                if host.setOwner(player, k, 0) == 0 then
                    releaseMate(player, k, true)
                    n = n + 1
                end
            end
            if owner(player, k) == 0 then
                idleClear(player, k)
                setReleased(player, k, false)
                swRestore(player, k)
                bump(player, k)
            end
        end
        if noOwnedLeft(player) then pcall(dropCamp, player, 'mode squads') end
        player:printToPlayer(string.format('Squads mode: %d mate(s) back on Squads; any explicitly latched Squad Actions OFF stays off. Call the squad again so Squads sets them up.', n))
    elseif bLow == '' then
        player:printToPlayer('[gown] mode ' .. modeOf(player) .. ' (!gown mode gambits|squads)')
    else
        player:printToPlayer('[gown] use: !gown mode gambits|squads')
        fail(player, 'mode', nil, 'usage')
        return
    end

    -- the UI reads the mode from the [gown-status] line: one head line per roster mate (only when the addon reads them)
    for _, k in ipairs(rosterKeys(player)) do
        if owner(player, k) ~= 0 or mateOf(player, k) ~= nil then status(player, k, 'head') end
    end
end

-----------------------------------
-- live rule edits (gown_rules.lua): !gown rule set|add|move|del|reset|order <slot> <row> ...   !gown rules show|clear|load <slot> [file]
-- Stored on the master per mate key, laid over the shipped rows on the next tick; every change bumps the slot's rev and its edit revision
-- (erev). The answer is one [gown-ack] cmd=rule (machine) and, typed by hand, one plain line. Refused: [gown-error] cmd=rule reason=...
-----------------------------------
O.RULES_DIR = O.RULES_DIR or 'modules/custom/lua/gambitsrevamped/gown_rulesets/'     -- where `!gown rules load` looks (the server's own folder)

-- a custom row that is deleted leaves no switch or setting behind (each key by name: a prefix would also hit a row whose id starts the same)
local function clearRowVars(player, slot, id)
    local rn = string.format('GOWN_R_%d_%s', slot, id)
    if (player:getCharVar(rn) or 0) ~= 0 then player:setCharVar(rn, 0) end
    for k in pairs(allKeys()) do
        local cn = string.format('GOWN_C_%d_%s_%s', slot, id, k)
        if (player:getCharVar(cn) or 0) ~= 0 then player:setCharVar(cn, 0) end
    end
end

-- (live 12/14) retired: the tombstone of a line removed for good for this job (xk_ready.lua), so a saved copy of it is dropped once, not warned about every load
if GR ~= nil then
    GR.init({ R = vocab, H = H, say = say, clearRow = clearRowVars, retired = function(job, id)
        local RD = O.READY
        local e = RD ~= nil and job ~= nil and RD.row_soon(job, id) or nil
        return (e ~= nil and e.retired) and e or nil
    end, jobs = function() return O.jobs end })     -- jobs: a copy is removed only when no loaded job ships its source (slot 0 changes jobs)
end

local function ruleCtx(player, slot)
    local mob, def, tier, tiers
    if slot == 0 then
        mob = player
        def = O.jobs[player:getMainJob()]
        if def == nil then return nil, 'no_job_file' end
        tier = tierOf(nil, 0, player, def)
        tiers = def.playerTiers or def.tiers
    else
        mob = mateOf(player, slot)
        if mob == nil then return nil, 'not_in_party' end
        def = O.jobs[mob:getMainJob()]
        if def == nil then return nil, 'job_unsupported' end
        tier = tierOf(player, slot, mob, def)
        tiers = def.tiers
    end

    return { owner = player, slot = slot, mob = mob, def = def, tier = tier, base = tiers[tier] or {}, actor = slot == 0 and 'player' or nil,
             soon = function(id) return soonEntry(player, slot, { id = id }) end,
             setSwitch = function(id, on)
                 -- a row that is not ready is never stored ON (a rule set / add / load line that says on=1 is turned into off)
                 if on and soonEntry(player, slot, { id = id }) ~= nil then on = false end
                 player:setCharVar(string.format('GOWN_R_%d_%s', slot, id), on and 1 or 2)
             end }
end

local function ruleAck(player, op, slot, row, ok, info)
    info = info or {}
    local own = slot == 0 and 0 or owner(player, slot)
    local fields = { { 'cmd', 'rule' }, { 'op', op }, { 'slot', slot }, { 'row', row or '-' }, { 'ok', ok and 1 or 0 }, { 'owner', own },
        { 'rev', rev(player, slot) }, { 'erev', GR ~= nil and GR.erev(player, slot) or 0 } }
    if info.order ~= nil then fields[#fields + 1] = { 'order', info.order } end
    if not ok then fields[#fields + 1] = { 'reason', info.reason or 'refused' } end
    emit(player, 'ack', fields)
end

-- the [gown-rule] lines of a slot: what each stored edit makes the row (the window reads them back to confirm a save)
local function ruleLines(player, slot, ctx)
    if GR == nil then return 0 end
    ctx = ctx or ruleCtx(player, slot)
    if ctx == nil then return 0 end
    local list = GR.describe(ctx)
    for _, d in ipairs(list) do
        emit(player, 'rule', { { 'slot', slot }, { 'row', d.row }, { 'custom', d.custom }, { 'src', d.src }, { 'after', d.after },
            { 'target', d.target }, { 'action', d.action }, { 'when', d.when }, { 'level', d.level } }, not O.debug)
    end
    return #list
end

O.ruleLines, O.ruleCtx = ruleLines, ruleCtx

local function ruleCommand(player, group, words)
    local op = tostring(words[1] or ''):lower()
    local slotWord = tostring(words[2] or '')
    if GR == nil then
        fail(player, 'rule', nil, 'rules_unavailable')
        player:printToPlayer('[gown] rule edits are not available (gown_rules.lua did not load); see the server log.')
        return
    end

    local slot
    if slotWord:lower() == 'player' then slot = 0
    elseif tonumber(slotWord) ~= nil then
        slot = host.idForSlot(player, tonumber(slotWord))
        if slot == nil then
            emit(player, 'error', { { 'cmd', 'rule' }, { 'slot', slotWord }, { 'id', '-' }, { 'reason', 'slot_unmapped' } })
            if not MACHINE_CALL then player:printToPlayer(string.format('[gown] slot %s: no squad mate in that slot; nothing changed.', slotWord)) end
            return
        end
    end

    if slot == nil then
        if not MACHINE_CALL then
            player:printToPlayer('[gown] use: !gown rule set|add|move|del|reset|order <slot|player> <row> [key=value ...], !gown rules show|clear|load <slot> [file]')
        end
        fail(player, 'rule', nil, 'usage')
        return
    end

    local ctx, why = ruleCtx(player, slot)
    if ctx == nil then
        fail(player, 'rule', slot, why)
        ruleAck(player, op, slot, nil, false, { reason = why })
        if not MACHINE_CALL then player:printToPlayer(string.format('[gown] slot %s: %s; nothing changed.', S(player, slot), why == 'not_in_party' and 'she is not in the party (call her first)' or why)) end
        return
    end

    local named = O.namedRead(player,slot,ctx.mob,ctx.def)
    if named and named.id ~= 0 and not (group == 'rules' and op == 'show') then
        fail(player,'rule',slot,'named_in_use')
        ruleAck(player,op,slot,nil,false,{reason='named_in_use'})
        return
    end
    local row = words[3]
    local rest = {}
    for i = 4, #words do rest[#rest + 1] = words[i] end
    local ok, info
    if group == 'rules' then
        if op == 'show' then
            local n = ruleLines(player, slot, ctx)
            ruleAck(player, 'show', slot, nil, true, {})
            if not MACHINE_CALL then
                player:printToPlayer(string.format('[gown] slot %s: %d stored rule edit(s), edit revision %d.', S(player, slot), n, GR.erev(player, slot)))
                for _, d in ipairs(GR.describe(ctx)) do
                    player:printToPlayer(string.format('[gown]   %s%s: %s -> %s when %s', d.row, d.custom == 1 and ' (added)' or '', d.target, d.action, d.when))
                end
            end
            return
        elseif op == 'clear' then
            ok, info = GR.clear(ctx)
        elseif op == 'load' then
            -- the server's own folder (O.RULES_DIR); the window's exports folder is on the client, so the addon sends the lines itself
            -- when this answers reason=file_unreachable
            local name = tostring(row or '')
            if name == '' and ctx.mob ~= nil then
                local okN, pn = pcall(function() return ctx.mob:getPacketName() end)
                local nm = tostring(okN and pn or 'mate'):gsub('[^%w]', '')
                name = string.format('%s_%s_Custom.gambit.txt', nm, tostring(ctx.def.job))
            end
            if not name:find('^[%w_%-%.]+$') or name:find('%.%.') then ok, info = false, { reason = 'bad_file_name' }
            else
                if not name:find('%.txt$') then name = name .. '.gambit.txt' end
                local text
                if io ~= nil and type(io.open) == 'function' then
                    local f = io.open(O.RULES_DIR .. name, 'rb')
                    if f ~= nil then text = f:read('*a') f:close() end
                end
                if text == nil then ok, info = false, { reason = 'file_unreachable' }
                else
                    local model = GR.parseText(text)
                    if #model.errors > 0 then
                        ok, info = false, { reason = 'file_errors' }
                        if not MACHINE_CALL then for _, e in ipairs(model.errors) do player:printToPlayer('[gown] ' .. name .. ' ' .. e) end end
                    else
                        local inTier = {}
                        for _, r in ipairs(ctx.base) do inTier[r.id] = true end
                        local lines = GR.toCommands(model, '-', function(id) return GR.specOf(ctx.def, id) end, function(id) return inTier[id] == true end, 100000)
                        local bad = 0
                        for _, l in ipairs(lines) do
                            local w = {}
                            for t in l:gmatch('%S+') do w[#w + 1] = t end
                            -- w = { '!gown', 'rule'|'rules'|'set', op, '-', row, ... }
                            local okL, infoL = true, nil
                            if w[2] == 'rules' then okL, infoL = GR.clear(ctx)
                            elseif w[2] == 'set' then
                                local k, v = tostring(w[5] or ''), tonumber(w[6])
                                if isKey(k) and v ~= nil then player:setCharVar(string.format('GOWN_C_%d_%s_%s', slot, w[4], k), math.floor(v * 10 + 0.5) + 1) end
                            else
                                local args = {}
                                for i = 6, #w do args[#args + 1] = w[i] end
                                if w[3] == 'set' then okL, infoL = GR.set(ctx, w[5], args)
                                elseif w[3] == 'add' then okL, infoL = GR.add(ctx, w[5], args)
                                elseif w[3] == 'order' then okL, infoL = GR.order(ctx, w[5]) end
                            end
                            if not okL then
                                bad = bad + 1
                                if not MACHINE_CALL then player:printToPlayer(string.format('[gown] %s: %s (%s)', name, l:gsub('^!gown ', ''), tostring(infoL and infoL.reason))) end
                            end
                        end
                        ok, info = bad == 0, { reason = bad > 0 and 'some_rows_refused' or nil, erev = GR.erev(player, slot) }
                    end
                end
            end
        else
            ok, info = false, { reason = 'usage' }
        end
    else
        if row == nil or not validName(row) then
            ok, info = false, { reason = op == '' and 'usage' or 'bad_row' }
        elseif op == 'set' then ok, info = GR.set(ctx, row, rest)
        elseif op == 'add' then ok, info = GR.add(ctx, row, rest)
        elseif op == 'move' then ok, info = GR.move(ctx, row, rest[1])
        elseif op == 'del' or op == 'delete' or op == 'remove' then ok, info = GR.del(ctx, row)
        elseif op == 'reset' then ok, info = GR.reset(ctx, row)
        elseif op == 'order' then ok, info = GR.order(ctx, row)
        else ok, info = false, { reason = 'usage' } end
    end

    info = info or {}
    local rowOut = info.row or row
    if group == 'rules' then rowOut = nil end
    if ok then bump(player, slot) else fail(player, 'rule', slot, info.reason or 'refused') end
    ruleAck(player, group == 'rules' and ('rules_' .. op) or op, slot, rowOut, ok, info)
    if ok and op ~= 'del' and rowOut ~= nil and group ~= 'rules' then ruleLines(player, slot, ctx) end
    if not MACHINE_CALL then
        if ok then
            player:printToPlayer(string.format('[gown] slot %s %s%s: %s, edit revision %d (live at the next tick).', S(player, slot),
                group == 'rules' and 'rules ' or 'rule ', op, rowOut or 'all', GR.erev(player, slot)))
        else
            player:printToPlayer(string.format('[gown] slot %s %s %s%s: refused (%s); nothing changed.', S(player, slot), group, op, rowOut and (' ' .. rowOut) or '',
                tostring(info.reason)))
        end
    end
end

O.ruleCommand = ruleCommand

-- !gown switch [bard|raise|swap|gear [on|off]]   (the override switches live in the add-on Options, not in the launcher)
-- Per player (charvar GOWN_SW_OFF, see O.SW). No argument or a name alone = report. Answer: one machine line to the player only,
-- [gown-switch] bard=0|1 raise=0|1 swap=0|1 gear=0|1 (1 = ON; ON by default). It never touches another player's mates and never moves,
-- targets or engages the player. Turning swap off puts the player's own mates back into what they were called in.
function O.switchCmd(player, name, want)
    local bit = O.SW.bit[name]
    if name ~= '' and bit == nil then
        fail(player, 'switch', nil, 'usage')
        return
    end
    if bit ~= nil and want ~= '' then
        if want ~= 'on' and want ~= 'off' then
            fail(player, 'switch', nil, 'usage')
            return
        end
        if not O.swSet(player, name, want == 'on') then
            fail(player, 'switch', nil, 'not_saved')
            return
        end
        if name == 'swap' and want == 'off' then
            local okS, swap = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_swap')
            if okS and type(swap) == 'table' and type(swap.release) == 'function' then
                for _, mate in ipairs(host.mates(player)) do pcall(swap.release, mate) end
            end
        end
    end
    O.switchReport(player)
end
function O.switchReport(player)
    local out = {}
    for _, k in ipairs(O.SW.order) do out[#out + 1] = { k, O.swOff(player, k) and 0 or 1 } end
    emit(player, 'switch', out)
end

-- `!gown debug report` (gown_debugcmd.lua): the read only answer of the add-on's Debug report. Everything handed over here only reads: no charvar or local
-- var is written, the old GOWN_PUSH clean-up of pushIsOn is not used, and no module is required that is not loaded already.
-- (this file is at the limit of local variables of a chunk: no new local here)
O.debugcmd = select(2, pcall(require, 'modules/custom/lua/gambitsrevamped/gown_debugcmd'))
if type(O.debugcmd) ~= 'table' then O.debugcmd = nil end
function O.debugEnv()
    local function loaded(name) return package.loaded['modules/custom/lua/' .. ((name:match('^gown_') or name:match('^party_requests') or name:match('^xk_ready')) and 'gambitsrevamped/' or '') .. name] ~= nil end
    return {
        build = O.BUILD, host = host, debug = O.debug == true, now = os.time,
        owner = owner, isIdle = isIdle, modeOf = modeOf, rev = rev,
        pushOn = function(player)
            local at = O.LEASE[player:getID()]
            return at ~= nil and os.time() - at < O.PUSH_LEASE
        end,
        swOff = function(player, name) return O.swOff(player, name) end,
        swVar = function(player)
            local okC, cv = pcall(function() return player:getCharVar(O.SW.CV) end)
            return okC and cv or 0
        end,
        jobName = function(id) return JOB_NAMES[id] or ('job' .. tostring(id)) end,
        hasJobFile = function(id) return O.jobs[id] ~= nil end,
        tick = function(player, key) return TICK[slotKey(player, key)] end,
        last = function(player, key)
            local l = LAST[slotKey(player, key)]
            local id = l ~= nil and l._last or nil
            return id, (id ~= nil and l[id] ~= nil) and l[id].t or nil
        end,
        why = function(mate) return WHY ~= nil and WHY[mate:getID()] or nil end,
        rowrec = function(mate)
            local rec = O.WHYREC[mate:getID()]
            if rec ~= nil and os.time() - rec.at <= 30 then return rec end
            return nil
        end,
        gate = function(mate) return H.gateEngine(mate) end,
        hooks = function()
            return { named = O.named ~= nil, reload = O.reload ~= nil, raise = loaded('gown_raise'), swap = loaded('gown_swap'), wear = loaded('gown_wearrows'),
                castguard = loaded('gown_castguard'), attach = loaded('gown_attach') }
        end,
    }
end

-- !gown gear <slot|party>   (/gambit order <mate|party> gear ...; docs/design/mate-gear-scopes.md)
-- The add-on has written the order into the mates' set file; this reads it again for the mate (or every mate of yours that is out), puts on at
-- once what it changes when she stands or fights (only the slots that differ), and says what is in force and where it comes from. Behind the
-- mate gear switch (GOWN_SWAP): switched off, the orders are kept and nothing is worn. Never touches another player's mates.
function O.gearCmd(player, RW)
    local tell = function(t) player:printToPlayer(t) end
    local okS, swap = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_swap')
    if not okS or type(swap) ~= 'table' or type(swap.reorder) ~= 'function' then
        tell('Gambits gear: gown_swap.lua is not loaded; the order is kept in the file.')
        fail(player, 'gear', RW[1] or '-', 'no_swap')
        return
    end
    local who = tostring(RW[1] or ''):lower()
    local keys = {}
    if who == 'party' then
        local r = host.roster(player, true)
        local slots = {}
        for slot in pairs((r and r.bySlot) or {}) do slots[#slots + 1] = slot end
        table.sort(slots)
        for _, slot in ipairs(slots) do
            local k = r.bySlot[slot]
            if k ~= nil and mateOf(player, k) ~= nil then keys[#keys + 1] = k end
        end
    else
        local k = tonumber(who) ~= nil and host.idForSlot(player, tonumber(who)) or nil
        if k == nil then
            tell('[gown] use: !gown gear <slot|party> (no squad mate in that slot)')
            fail(player, 'gear', RW[1] or '-', 'no_slot')
            return
        end
        keys[1] = k
    end
    local on = rawget(_G, 'GOWN_SWAP') ~= false and not O.swOff(player, 'swap')
    if not on then tell('Gambits gear: mate gear is off (Options > Revamped overrides, or GOWN_SWAP = false); the orders are kept and used when it is on.') end
    if #keys == 0 then tell('Gambits gear: no mate of yours is out; the party order is kept for the next ones you call.') return end
    local JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
    for _, k in ipairs(keys) do
        local name, mate = idleName(player, k)
        if mate == nil then
            tell(string.format('Gambits gear: %s is not out; her order is kept for her next call.', name))
        else
            local st = swap.state[mate:getID()]
            local job = (st and st.job) or JOBS[mate:getMainJob()] or '?'
            local r = on and swap.reorder(mate) or 'off'
            local said = ({ applied = '', busy = ' (in an action: from its end)', off = '' })[r] or ''
            tell(string.format('Gambits gear: %s (%s): %s%s', (st and st.name) or name, job, swap.explain(swap.text(), (st and st.name) or name, job), said))
        end
    end
end

-- A named list can only be loaded for an already-owned mate. Never claim
-- another actor, silently unhold a mate, or apply a stale slot/roster command.
function O.namedCmd(p,w)
    local key = host.idForSlot(p, tonumber(w[2]) or -1)
    if not (key and O.named) then fail(p,'named',key,'unavailable') return end
    local function valid(slot,k,job,r)
        if host.idForSlot(p,slot) ~= k or rev(p,k) ~= r then return false end
        local mm = mateOf(p,k)
        if not mm or host.keyOf(mm) ~= k or JOB_NAMES[mm:getMainJob()] ~= job then return false end
        return w[1] == 'delete' or (owner(p,k)==1 and host.hookSeen(mm) and modeOf(p) ~= 'squads')
    end
    local ok,next_,why = pcall(O.named.apply,p,w,{
        valid=valid, def=function(k) return O.jobs[mateOf(p,k):getMainJob()] end})
    if not ok or not next_ then
        fail(p,'named',key,ok and why or 'bad_data')
        status(p,key,'head')
        return
    end
    if w[1] == 'off' then stopOne(p,key,'stop',true)
    elseif w[1] == 'on' then
        markSavedList(p,key)
        idleClear(p,key)
        bump(p,key)
    end
    status(p,key,nil,true)
end

if xi ~= nil and xi.module ~= nil and xi.module.registerCommand ~= nil then
    pcall(function()
        -- one word per parameter: the rule commands carry up to 24 (the old ones read the first five)
        local command = { cmdprops = { permission = 0, parameters = string.rep('s', 24) } }
        command.onTrigger = function(player, a, b, c, d, e, ...)
            -- the live rule edits read every word (the slot is mapped inside); `machine` may stand anywhere. Collected here, before the
            -- machine word is taken off b..e below (the inner function is at the upvalue limit: one table only)
            local RW
            local aw = tostring(a or ''):lower()
            if aw == 'rule' or aw == 'rules' or aw == 'songs' or aw == 'gear' or aw == 'named' then
                RW = { machine = false }
                local words, nw = { b, c, d, e, ... }, 4 + select('#', ...)
                for i = 1, nw do
                    local w = words[i]
                    if w ~= nil and tostring(w):lower() == 'machine' then RW.machine = true
                    elseif w ~= nil and tostring(w) ~= '' then RW[#RW + 1] = tostring(w) end
                end
            end
            -- a change command that ends in `machine` asks for its [gown-ack] line(s) (the addon; see acksWanted)
            MACHINE_CALL = false
            local a0 = tostring(a or ''):lower()
            if a0 == 'status' then
                for _, v in ipairs({ b, c, d }) do
                    local w = tostring(v or ''):lower()
                    if w == 'machine' or w == 'head' then MACHINE_CALL = true end
                end
            else
                if tostring(e or ''):lower() == 'machine' then e, MACHINE_CALL = nil, true
                elseif tostring(d or ''):lower() == 'machine' then d, MACHINE_CALL = nil, true
                elseif tostring(c or ''):lower() == 'machine' then c, MACHINE_CALL = nil, true
                elseif tostring(b or ''):lower() == 'machine' then b, MACHINE_CALL = nil, true end
            end
            local okT, errT = pcall(function()
            a = tostring(a or ''):lower()
            if H == nil then
                -- the engine is dead: stop, off, hold and release need only the host layer. Stop, off and release hand her to Squads
                -- (releaseToSquads, as with the engine up); hold keeps a mate Gambits runs held (owner 2), never takes a stock one.
                local fh = getHost()
                local slotS, want, cmdName
                if a == 'stop' then slotS, want, cmdName = b, 0, 'stop'
                elseif a == 'hold' then slotS, want, cmdName = b, 2, 'hold'
                elseif a == 'release' then slotS, want, cmdName = b, 0, 'release'
                elseif a == 'off' and tonumber(b) ~= nil then slotS, want, cmdName = b, 0, 'off'
                elseif tonumber(a) ~= nil and tostring(b or ''):lower() == 'off' then slotS, want, cmdName = a, 0, 'off' end
                if fh ~= nil and slotS ~= nil and tonumber(slotS) ~= nil then
                    deadCmd(player, fh, slotS, want, cmdName)
                    return
                end

                -- the all form of stop and off: every roster mate Gambits holds goes back to Squads, one by one
                if fh ~= nil and (a == 'stop' or a == 'off') and tostring(b or ''):lower() == 'all' then
                    local r = fh.roster(player, true)
                    local n = 0
                    for _, id in ipairs(r ~= nil and r.ids or {}) do
                        if fh.ownerOf(player, id) ~= 0 then
                            deadCmd(player, fh, tostring(fh.slotForId(player, id) or id), 0, a)
                            n = n + 1
                        end
                    end

                    if n == 0 then player:printToPlayer(string.format('GambitsRevamped: %s all, nobody to change.', a)) end
                    return
                end

                player:printToPlayer('[gown] gown_common.lua did not load; Gambits is off (stop, hold and off still work). See the server log.')
                fail(player, a, tonumber(b), 'gown_common_missing')
                return
            end

            pcall(applyRecastSettings, player)      -- recast ledger readings (status, recast) use this player's scale and margin

            if RW ~= nil then
                if RW.machine then MACHINE_CALL = true end
                -- !gown songs <slot> <songs...> [on <member>] [once] | off: the Bard keeps the songs the player ordered
                if a == 'named' then O.namedCmd(player,RW)
                elseif a == 'songs' then O.songsCmd(player, RW)
                elseif a == 'gear' then O.gearCmd(player, RW)       -- (12/10) mate gear orders: read again, put on, say what is in force
                else ruleCommand(player, a, RW) end
                return
            end

            -- the slot argument (user slot) -> the mate key (database id). Unmapped: refuse (fail safe), nothing changes.
            local slotArgIsA = tonumber(a) ~= nil and (b == 'on' or b == 'off')
            local SLOT_CMDS = { load = true, stop = true, hold = true, status = true, row = true, set = true, show = true, recast = true, on = true, off = true,
                release = true, list = true }
            local rawSlot = slotArgIsA and a or ((SLOT_CMDS[a] and tonumber(b) ~= nil) and b or nil)
            if rawSlot ~= nil then
                local key = host.idForSlot(player, tonumber(rawSlot))
                if key == nil then
                    player:printToPlayer(string.format('[gown] slot %s: no squad mate in that slot (or the Squads roster is unavailable); nothing changed.', rawSlot))
                    emit(player, 'error', { { 'cmd', slotArgIsA and b or a }, { 'slot', rawSlot }, { 'id', '-' }, { 'reason', 'slot_unmapped' } })
                    return
                end

                if slotArgIsA then a = tostring(key) else b = tostring(key) end
            end

            if (a == 'row' or a == 'set') and O.named and tonumber(b) then
                local mm = mateOf(player,tonumber(b))
                local n = mm and O.namedRead(player,tonumber(b),mm,O.jobs[mm:getMainJob()])
                if n and n.id ~= 0 then fail(player,a,tonumber(b),'named_in_use') return end
            end
            -- the all form: `load all [tier]`, `stop all`, `hold all`, `off all` (= stop), `all off`
            local bLow = tostring(b or ''):lower()
            if a == 'off' and bLow == 'all' then a = 'stop'
            elseif a == 'all' and bLow == 'off' then a, b, bLow = 'stop', 'all', 'all' end
            if bLow == 'all' and (a == 'load' or a == 'stop' or a == 'hold') then
                pcall(applyRecastSettings, player)
                if a == 'load' then
                    local tw = c ~= nil and tostring(c):lower() or nil
                    if tw ~= nil and tw ~= '' and TIER_N[tw] == nil then
                        player:printToPlayer('[gown] use: !gown load all [starter|standard|full] (unknown level ' .. tostring(c) .. ', nothing changed)')
                        fail(player, 'load', 'all', 'unknown_tier')
                    else
                        loadAll(player, tw)
                    end
                else
                    stopAll(player, a)
                end

                return
            end

            if a == 'help' or a == '?' then
                for _, l in ipairs(HELP) do player:printToPlayer('[gown] ' .. l) end
                return
            elseif a == 'version' then
                local seam = host.seamGlobal()
                -- trust_gate: this engine honors the hold of the stock engage and weapon skills (the v0.3.3a hook stamps TRUST_HOLD_ENGINE = 1 on every
                -- trust; H.gateEngine reads only TRUST_HOLD_ENGINE, the old GOWN_GATE_ENGINE marker is retired):
                -- built_in | not_seen (a mate is out and none carries it) | unknown (no mate is out)
                local gate = 'unknown'
                pcall(function()
                    for _, ent in ipairs(host.mates(player)) do
                        if H.gateEngine(ent) == 'built_in' then gate = 'built_in' break end
                        gate = 'not_seen'
                    end
                end)
                local okRZ, RZv = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_raise')       -- the Raise settings (docs/RAISE.md): on by default
                if not okRZ or type(RZv) ~= 'table' or RZv.graceOn == nil then RZv = nil end
                local line = string.format('[gown-version] engine=%s seam_expected=%d seam_found=%s backend=%s trust_gate=%s aoe_range=%s raise_grace=%s safe_spot=%s', token(O.BUILD), host.SEAM_VERSION,
                    type(seam) == 'table' and tostring(seam.version) or 'missing', token(host.backend or '-'), gate, H.aoeRange(),
                    RZv ~= nil and (RZv.graceOn(player) and 'on' or 'off') or '-', RZv ~= nil and (RZv.safeOn(player) and 'on' or 'off') or '-')
                player:printToPlayer(line)
                print(line)
                return
            elseif a == 'why' and (bLow == '' or bLow == 'on' or bLow == 'off' or bLow == 'snap') then
                -- in-memory only (gown_debugcmd.lua explains it): arms or clears the row level reasons of this player, nothing is stored
                O.whyCmd(player, bLow)
                return
            elseif a == 'sahold' and (bLow == 'off' or bLow == 'on' or bLow == 'status' or bLow == '') then
                -- diagnostic, in memory only (gown_debugcmd.lua D.sahold)
                if O.debugcmd ~= nil then O.debugcmd.sahold(player, bLow, H) end
                return
            elseif a == 'debug' and bLow == 'report' then
                -- read only: gown_debugcmd.lua answers to this player with [gown-debug] lines and writes nothing (the plain `!gown debug` below is the old on/off)
                if O.debugcmd ~= nil then O.debugcmd.reportCmd(player, O.debugEnv()) else fail(player, 'debug', nil, 'debug_missing') end
                return
            elseif a == 'reload' then
                for _, l in ipairs(O.reload ~= nil and O.reload.command(player) or { 'reload: gown_reload.lua is not installed.' }) do player:printToPlayer('[gown] ' .. l) end
                return
            end

            if a == 'debug' then
                O.debug = not O.debug
                player:printToPlayer('[gown] debug ' .. (O.debug and 'ON' or 'OFF'))
            elseif a == 'battle' then
                -- !gown battle [machine]: the battlefield the player stands in. [gown-battle] in=0, or in=1 id= key= name= boss= hp= adds= left= phase= form=
                -- (and the lines of its list for each job as [gown-brow] in the next release; the window reads them from its own copy of the data)
                local BFm = O.battle      -- (one upvalue less: this handler is at LuaJIT's limit of 60)
                if BFm == nil then
                    fail(player, 'battle', '-', 'battle_missing')
                    return
                end
                local okP, bp = pcall(BFm.pairs, player)
                if not okP or type(bp) ~= 'table' then
                    fail(player, 'battle', '-', 'unreadable')
                    return
                end
                emit(player, 'battle', bp, not O.debug)
                if not MACHINE_CALL then
                    local i = BFm.info(player, player)
                    player:printToPlayer(i == nil and '[gown] not in a battlefield' or string.format('[gown] in %s%s', i.name, i.enc ~= nil and ' (an encounter list is on)' or ' (no encounter list for it)'))
                end
            elseif a == 'orders' then
                -- !gown orders: one machine line [gown-orders] on=0|1 (the Ask window shows Attack my target and Stop only on 1). Read only, sends nothing else.
                -- ask=0|1: the party request router (party_requests.lua, our release only) is loaded; the add-on shows the Ask requests and the /say order pass-on only on 1
                emit(player, 'orders', { { 'on', (host.squadOrders ~= nil and host.squadOrders() == true) and 1 or 0 }, { 'ask', O.requests ~= nil and 1 or 0 } }, not O.debug)
            elseif a == 'switch' then
                O.switchCmd(player, bLow, tostring(c or ''):lower())
            elseif a == 'push' then
                -- !gown push on|off   (no argument: report the flag). Per player (a 60 s lease the addon renews), default off. The answer is one machine
                -- line to the player only: [gown-push] on=0|1
                local sw = bLow
                if sw == 'on' or sw == 'off' then
                    local want = sw == 'on' and 1 or 0
                    local was = pushIsOn(player)
                    if want == 1 then O.begin(player) end          -- the add-on is attached: the loop (and the login steps, once) start for this player
                    O.pushLease(player, want == 1)              -- a lease, not a saved flag: the addon renews it, it ends by itself without it
                    if want == 1 and not was then pcall(O.switchReport, player) end   -- (12/15) the player's override switches, as stored, with the first answer
                    if want == 0 or not was then PUSH[player:getID()] = nil end   -- a fresh baseline at the next check (a renewal keeps the old one)
                    emit(player, 'push', { { 'on', want } }, not O.debug)
                elseif sw == '' then
                    emit(player, 'push', { { 'on', pushIsOn(player) and 1 or 0 } }, not O.debug)
                else
                    player:printToPlayer('[gown] use: !gown push on|off')
                    fail(player, 'push', nil, 'usage')
                end
            elseif a == 'list' then
                -- `!gown list` = one line per mate; `!gown list <slot>` = that mate's line plus her rows (the only row dump).
                -- b is already the mate key here (SLOT_CMDS maps it).
                if tonumber(b) ~= nil then
                    status(player, tonumber(b), nil, true)
                elseif b ~= nil and tostring(b) ~= '' then
                    player:printToPlayer('[gown] use: !gown list [slot]')
                else
                    local any = false
                    for _, i in ipairs(rosterKeys(player)) do
                        if owner(player, i) ~= 0 or mateOf(player, i) ~= nil then
                            player:printToPlayer(O.mateLine(player, i, statusPairs(player, i)))
                            any = true
                        end
                    end
                    if not any then player:printToPlayer('[gown] no mates out and no owned slots') end
                end
            elseif a == 'load' then
                -- !gown load <slot> [tier]: the job's tier rows in one go. Gambits owns the mate, old row settings and row switches go back
                -- to the defaults, the loop starts, and the mates are called again so Squads builds nothing for her.
                local slot = tonumber(b)
                local tw = c ~= nil and tostring(c):lower() or nil
                if slot == nil then
                    player:printToPlayer('[gown] use: !gown load <slot|all> [starter|standard|full]')
                    fail(player, 'load', nil, 'no_slot')
                elseif tw ~= nil and tw ~= '' and TIER_N[tw] == nil then
                    player:printToPlayer('[gown] use: !gown load <slot|all> [starter|standard|full] (unknown level ' .. tostring(c) .. ', nothing changed)')
                    fail(player, 'load', slot, 'unknown_tier')
                elseif not host.seamOk() then
                    seamFail(player)
                    player:printToPlayer(string.format('[gown] slot %s: not done. The Squads seam is %s, so Gambits does not take her (she stays with Squads).', S(player, slot), host.seamInfo()))
                    fail(player, 'load', slot, 'seam_missing_or_mismatch')
                    ack(player, 'load', slot, false, owner(player, slot))
                else
                    loadOne(player, slot, tw, false)
                end
            elseif a == 'stop' or a == 'hold' then
                local slot = tonumber(b)
                if slot == nil then
                    player:printToPlayer('[gown] use: !gown ' .. a .. ' <slot|all>')
                    fail(player, a, nil, 'no_slot')
                    return
                end

                if a == 'hold' and not host.seamOk() then
                    seamFail(player)
                    player:printToPlayer(string.format('[gown] slot %s: not done. The Squads seam is %s, so Gambits does not take her.', S(player, slot), host.seamInfo()))
                    fail(player, 'hold', slot, 'seam_missing_or_mismatch')
                    ack(player, 'hold', slot, false, owner(player, slot))
                    return
                end

                stopOne(player, slot, a, false)
            elseif a == 'player' then
                -- !gown player <JOB> on|off   !gown player status   !gown player suggest
                local sub_ = tostring(b or ''):lower()
                if sub_ == 'status' or sub_ == '' then
                    playerStatus(player)
                elseif sub_ == 'suggest' then
                    local def = O.jobs[player:getMainJob()]
                    if def == nil then
                        fail(player, 'player', 'player', 'no_job_file')
                    else
                        local s = playerEvaluate(player, def)
                        suggestLine(player, def.job, s, true)
                    end
                else
                    -- <JOB> or `current` (the main job you are on now)
                    local jobArg = tostring(b):upper()
                    local jobId = jobArg == 'CURRENT' and player:getMainJob() or H.JOB[jobArg]
                    local sw = tostring(c or ''):lower()
                    if jobId == nil or (sw ~= 'on' and sw ~= 'off') then
                        if not MACHINE_CALL then player:printToPlayer('[gown] use: !gown player <JOB|current> on|off, !gown player status, !gown player suggest') end
                        fail(player, 'player', 'player', jobId == nil and 'unknown_job' or 'usage')
                        return
                    end

                    -- persisted per job: it stays on across logins, zones and job changes until you turn it off (nothing else writes it)
                    player:setCharVar('GOWN_PLAYER_' .. jobId, sw == 'on' and 1 or 0)
                    player:setCharVar('GOWN_REV_PLAYER', (player:getCharVar('GOWN_REV_PLAYER') or 0) + 1)
                    local back = playerSwitch(player, jobId)
                    local okSw = back == (sw == 'on')
                    local name = JOB_NAMES[jobId] or jobArg
                    -- a fresh switch starts unpaused: the addon owns the manual-input pause
                    PSTATE[player:getID()] = { t = os.time(), paused = false }
                    if not MACHINE_CALL then
                        player:printToPlayer(string.format('[gown] player %s automation %s%s. It stays %s until you turn it %s.%s', name, back and 'ON' or 'OFF',
                            okSw and '' or ' (WARNING: the switch did not read back)', back and 'on' or 'off', back and 'off' or 'on',
                            back and ' Your addon acts (spells, abilities, weapon skills only); nothing ever moves, faces, targets or engages you.' or ''))
                    end
                    emit(player, 'ack', { { 'cmd', 'player' }, { 'slot', 'player' }, { 'ok', okSw and 1 or 0 }, { 'owner', 0 }, { 'job', name }, { 'on', back and 1 or 0 } })
                    -- the confirmation the addon reads ([gown-status] slot=player ... switch=1 paused=0 reason=-) when that job is the one you are on
                    if jobId == player:getMainJob() and acksWanted(player) then
                        local wasMachine = MACHINE_CALL
                        MACHINE_CALL = true
                        pcall(playerStatus, player)
                        MACHINE_CALL = wasMachine
                    end
                end
            elseif a == 'wiring' then
                -- !gown wiring [status] | hygiene on|off | ws on|off   (Wiring step 1, with audit step 2; docs/wiring/WIRING_STEP1.md). ON = our mechanism, OFF = stock.
                -- hygiene: master charvar GOWN_HYGIENE_OFF (1 = off). ws: master charvar ADDON_WS_STOCK (1 = off: Squads writes her weapon skill settings as stock;
                -- read by the two squad.lua seam lines ws_roles / ws_spawn, tools/squads/patchset.py ws_seam; without those lines the switch has nothing to act on).
                local sub_ = tostring(b or 'status'):lower()
                local sw = tostring(c or ''):lower()
                local function wline()
                    local hy = (tonumber(player:getCharVar('GOWN_HYGIENE_OFF')) or 0) == 0
                    local ws = (tonumber(player:getCharVar('ADDON_WS_STOCK')) or 0) == 0
                    emit(player, 'wiring', { { 'hygiene', hy and 1 or 0 }, { 'ws', ws and 1 or 0 } })
                    player:printToPlayer(string.format('[gown] wiring: hygiene %s (old engine rows come off at take-over and Stop), ws %s (Squads leaves owned weapon skill settings alone; needs the seam lines)',
                        hy and 'ON' or 'OFF', ws and 'ON' or 'OFF'))
                end

                if sub_ == 'status' or sub_ == '' then
                    wline()
                elseif (sub_ == 'hygiene' or sub_ == 'ws') and (sw == 'on' or sw == 'off') then
                    if sub_ == 'hygiene' then
                        player:setCharVar('GOWN_HYGIENE_OFF', sw == 'off' and 1 or 0)
                    else
                        player:setCharVar('ADDON_WS_STOCK', sw == 'off' and 1 or 0)
                        if sw == 'off' then
                            -- stock again: let Squads' role pass write her weapon skill settings at its next look (it writes only when the role changed)
                            for _, ent in ipairs(host.mates(player)) do pcall(function() if ent:getLocalVar('ADDON_OWNED') ~= 0 then ent:setLocalVar('SQUAD_SC_ROLE', 0) end end) end
                        end
                    end

                    wline()
                else
                    if not MACHINE_CALL then player:printToPlayer('[gown] use: !gown wiring [status] | hygiene on|off | ws on|off') end
                    fail(player, 'wiring', '-', 'usage')
                end
            elseif a == 'recast' then
                -- !gown recast <slot>   |   !gown recast scale <percent>   |   !gown recast margin <seconds>
                local sub_ = tostring(b or ''):lower()
                if sub_ == 'scale' or sub_ == 'margin' then
                    local v = clampNum(tonumber(c), 0, sub_ == 'scale' and SCALE_MAX or MARGIN_MAX)
                    if v == nil or (sub_ == 'scale' and v < SCALE_MIN) then
                        fail(player, 'recast', '-', 'bad_value')
                        return
                    end

                    if sub_ == 'scale' then player:setCharVar('GOWN_RSCALE', math.floor(v)) else player:setCharVar('GOWN_RMARGIN', math.floor(v) + 1) end
                    applyRecastSettings(player)
                    player:printToPlayer(string.format('[gown] recast %s = %s (scale %d%%, margin %d s)', sub_, tostring(v), H.R.scale, H.R.margin))
                    return
                end

                local slot = tonumber(b)
                local mate = slot ~= nil and mateOf(player, slot) or nil
                if mate == nil then
                    fail(player, 'recast', slot, slot == nil and 'no_slot' or 'not_in_party')
                    return
                end

                local list = H.R.list(mate:getID())
                for _, x in ipairs(list) do
                    emit(player, 'recast', { { 'slot', slot }, { 'kind', x.kind }, { 'name', x.name }, { 'left', x.left } })
                end

                if #list == 0 then emit(player, 'recast', { { 'slot', slot }, { 'kind', '-' }, { 'name', '-' }, { 'left', 0 } }) end
                player:printToPlayer(string.format('[gown] slot %s: %d recast(s) running (ledger; scale %d%%, margin %d s)', S(player, slot), #list, H.R.scale, H.R.margin))
            elseif a == 'camp' then
                -- !gown camp [status]: the Squads camp, read only. The set|clear|range|puller|start|stop|import forms are retired: the camp is
                -- Squads' (!squad camp, the Camp page); Gambits keeps no record of its own.
                local sub_ = tostring(b or 'status'):lower()
                if sub_ ~= 'status' then
                    player:printToPlayer('[gown] the camp belongs to Squads now: use !squad camp (set, clear, puller, START). !gown camp status shows it.')
                    fail(player, 'camp', nil, 'retired_use_squad_camp')
                    return
                end

                local cc = H.campRecord(player)
                local ps = cc.puller ~= 0 and (host.slotForId(player, cc.puller) or '?') or '-'
                emit(player, 'camp', { { 'on', cc.on and 1 or 0 }, { 'zone', cc.zone }, { 'x', string.format('%.1f', cc.x) }, { 'y', string.format('%.1f', cc.y or 0) },
                    { 'z', string.format('%.1f', cc.z) }, { 'range', cc.range }, { 'puller', ps }, { 'puller_id', cc.puller ~= 0 and cc.puller or '-' },
                    { 'started', cc.started and 1 or 0 } })
                player:printToPlayer(string.format('[gown] camp %s%s', cc.on and string.format('at %.1f, %.1f (range %d)', cc.x, cc.z, cc.range) or 'off',
                    cc.on and string.format(', puller %s, pulls %s', ps == '-' and 'none' or ('slot ' .. tostring(ps)), cc.started and 'started' or 'waiting for START on the Squads camp') or ''))
            elseif a == 'size' then
                for _, line in ipairs(H.sizeReport(player)) do player:printToPlayer('[gown] ' .. line) end
            elseif a == 'status' then
                local slot = tonumber(b)
                -- !gown status [slot] [machine|head]   machine = machine lines only, head = the [gown-status] line only (what a poll needs)
                local mode = nil
                local bw, cw = tostring(b or ''):lower(), tostring(c or ''):lower()
                if slot == nil and (bw == 'machine' or bw == 'head') then mode, b = bw, nil
                elseif cw == 'machine' or cw == 'head' then mode = cw end
                if b ~= nil and tostring(b) ~= '' and slot == nil then
                    fail(player, 'status', nil, 'bad_slot')
                    return
                end

                if not host.seamOk() then
                    fail(player, 'status', slot, 'seam_missing_or_mismatch')
                    player:printToPlayer('[gown] the Squads seam is ' .. host.seamInfo() .. ': Gambits takes no mate until it is installed.')
                end

                if slot ~= nil then
                    status(player, slot, mode)
                else
                    local any = false
                    for _, i in ipairs(rosterKeys(player)) do
                        if owner(player, i) ~= 0 or mateOf(player, i) ~= nil then status(player, i, mode) any = true end
                    end

                    if not any then player:printToPlayer('[gown] no mates out and no owned slots') end
                end
            elseif a == 'facts' then
                -- !gown facts <slot|player> [machine]: the shared facts, read only ([gown-facts], UI_ENGINE_CONTRACT.md)
                local key
                if tostring(b or ''):lower() == 'player' then key = 0
                elseif tonumber(b) ~= nil then key = host.idForSlot(player, tonumber(b)) end
                if key == nil or FACTS == nil then
                    fail(player, 'facts', tostring(b or '-'), FACTS == nil and 'facts_missing' or (tonumber(b) ~= nil and 'slot_unmapped' or 'usage'))
                    if not MACHINE_CALL then player:printToPlayer('[gown] use: !gown facts <slot|player> [machine]') end
                    return
                end
                local fp, f = FACTS.pairs(player, key)
                if fp == nil then
                    fail(player, 'facts', key, 'not_out')
                    return
                end
                emit(player, 'facts', fp, not O.debug)
                if not MACHINE_CALL then
                    local sb, g = f.sub, f.gear
                    player:printToPlayer(string.format('[gown] %s: %s%d, sub %s (carries %s, support job %s), gear %d equipped, %d verified owned',
                        f.identity.name, f.identity.job, f.identity.level, sb.id ~= 0 and (FACTS.jobName(sb.id) .. sb.level) or 'none',
                        FACTS.jobName(sb.set), sb.unlocked and 'unlocked' or 'locked', g.nEquipped, g.nOwned))
                end
            elseif a == 'row' then
                -- !gown row <slot> <rowId> on|off
                local slot, rowId, sw = tonumber(b), tostring(c or ''), tostring(d or ''):lower()
                if tostring(b or ''):lower() == 'player' then slot = 0 end
                if slot == nil or rowId == '' or (sw ~= 'on' and sw ~= 'off') then
                    player:printToPlayer('[gown] use: !gown row <slot> <rowId> on|off')
                    fail(player, 'row', slot, 'usage')
                    return
                end

                if not validName(rowId) then
                    player:printToPlayer('[gown] row ids are letters, digits and underscores, 32 at most')
                    fail(player, 'row', slot, 'unknown_row')
                    return
                end

                local mate = slot ~= 0 and mateOf(player, slot) or nil
                local def = mate ~= nil and O.jobs[mate:getMainJob()] or nil
                if slot == 0 then def = O.jobs[player:getMainJob()] mate = player end
                local found
                for _, r in ipairs(allRows(def)) do if r.id == rowId then found = r end end
                if found == nil and def ~= nil and O.rules ~= nil then
                    -- a row added with `!gown rule add` (her own set)
                    local cx = O.ruleCtx(player, slot)
                    if cx ~= nil then found = O.rules.find(cx, rowId) end
                end
                if found == nil and def ~= nil then
                    player:printToPlayer(string.format('[gown] slot %s: no row %s for %s', S(player, slot), rowId, def.job))
                    fail(player, 'row', slot, 'unknown_row')
                    return
                end

                -- a row that is not ready ("Coming soon", xk_ready.lua) is refused when it is switched ON; switching it OFF is always fine
                if sw == 'on' then
                    local soon = O.soonEntry(player, slot, { id = rowId })
                    if soon ~= nil then
                        player:setCharVar(string.format('GOWN_R_%d_%s', slot, rowId), 2)
                        player:printToPlayer(string.format('[gown] slot %s row %s: %s. It stays off.', S(player, slot), rowId, O.READY.WORD))
                        fail(player, 'row', slot, 'coming_soon')
                        return
                    end
                end

                player:setCharVar(string.format('GOWN_R_%d_%s', slot, rowId), sw == 'on' and 1 or 2)
                bump(player, slot)
                -- the human line only when typed by hand (the addon reads the [gown-row] line instead), or under !gown debug
                if O.debug or not acksWanted(player) then
                    player:printToPlayer(string.format('[gown] slot %s row %s: %s%s', S(player, slot), rowId, sw, found == nil and ' (she is not in the party, the row id is not checked)' or ''))
                end
                ack(player, 'row', slot, true, owner(player, slot))
                local order, minL, shared = 0, 1, false
                if found ~= nil then
                    minL, shared = minLevelOf(found), found.shared == true
                    if def ~= nil and not shared then
                        local tier = tierOf(player, slot, mate, def)
                        for i, r in ipairs(def.tiers[tier] or {}) do if r.id == rowId then order = i end end
                    end
                end

                local fields = { { 'slot', slot }, { 'row', rowId }, { 'on', sw == 'on' and 1 or 0 }, { 'order', order }, { 'minLevel', minL },
                    { 'ready_in', found ~= nil and readyIn(mate, found) or 0 } }
                if shared then fields[#fields + 1] = { 'shared', 1 } end
                fields[#fields + 1] = { 'group', found ~= nil and found.group or 'job' }
                emit(player, 'row', fields)
            elseif a == 'set' or a == 'show' then
                -- !gown set <slot> <row> <key> <value>   /   !gown show <slot> <row>
                local slot, row, key_, val = tonumber(b), tostring(c or ''), tostring(d or ''):lower(), tonumber(e)
                if slot == nil or row == '' then
                    player:printToPlayer('[gown] use: !gown set <slot> <row> <key> <value>, !gown show <slot> <row>   keys: gap resing lead range edge min share giveup')
                elseif a == 'show' then
                    local out = {}
                    for k in pairs(allKeys()) do
                        local v = player:getCharVar(string.format('GOWN_C_%d_%s_%s', slot, row, k)) or 0
                        if v ~= 0 then out[#out + 1] = string.format('%s=%s', k, tostring((v - 1) / 10)) end
                    end

                    table.sort(out)
                    player:printToPlayer(string.format('[gown] slot %s row %s: %s', S(player, slot), row, #out > 0 and table.concat(out, ', ') or 'defaults'))
                    local mate = slot ~= 0 and mateOf(player, slot) or nil
                    local def = mate ~= nil and O.jobs[mate:getMainJob()] or (slot == 0 and O.jobs[player:getMainJob()]) or nil
                    local dflt = {}
                    for _, r in ipairs(allRows(def)) do
                        if r.id == row then
                            local rk = r.keys or {}
                            for k, v in pairs(rk) do dflt[#dflt + 1] = string.format('%s=%s', k, tostring(v)) end
                        end
                    end
                    table.sort(dflt)
                    if #dflt > 0 then player:printToPlayer(string.format('[gown] defaults: slot %s row %s: %s', S(player, slot), row, table.concat(dflt, ', '))) end
                elseif not validName(row) then
                    player:printToPlayer('[gown] row ids are letters, digits and underscores, 32 at most')
                elseif not O.rowIdKnown(player, slot, row) then
                    local _, def = O.rowIdKnown(player, slot, row)
                    player:printToPlayer(string.format('[gown] slot %s: no row %s for %s', S(player, slot), row, def ~= nil and def.job or '?'))
                    fail(player, 'set', slot, 'unknown_row')
                elseif isKey(key_) and clampNum(val, 0, SET_MAX) ~= nil then
                    val = clampNum(val, 0, SET_MAX)       -- the charvar is an int32: value*10+1 stays far inside it
                    player:setCharVar(string.format('GOWN_C_%d_%s_%s', slot, row, key_), math.floor(val * 10 + 0.5) + 1)
                    bump(player, slot)
                    player:printToPlayer(string.format('[gown] slot %s row %s: %s = %s (takes effect at once)', S(player, slot), row, key_, tostring(val)))
                    if row == 'hold' and key_ == 'farstance' and val >= 1 then player:printToPlayer('[gown] WARNING: the far-hold stance is ON for this mate. After Stop all she may stay where she is instead of following you (found on the engine for casters). Turn it off with: !gown set <slot> hold farstance default') end
                elseif isKey(key_) and (d == nil or tostring(e or '') == 'default') then
                    player:setCharVar(string.format('GOWN_C_%d_%s_%s', slot, row, key_), 0)
                    bump(player, slot)
                    player:printToPlayer(string.format('[gown] slot %s row %s: %s back to default', S(player, slot), row, key_))
                else
                    player:printToPlayer('[gown] keys: gap resing lead range edge min share giveup (value 0 or more; "default" clears it)')
                end
            elseif (tonumber(a) ~= nil and (b == 'on' or b == 'off')) or ((a == 'on' or a == 'off') and tonumber(b) ~= nil) then
                local slotS, sw = a, b
                if a == 'on' or a == 'off' then slotS, sw = b, a end
                local slot = tonumber(slotS)
                if sw == 'on' and not host.seamOk() then
                    seamFail(player)
                    player:printToPlayer(string.format('[gown] slot %s: NOT taken. The Squads seam is %s, so Gambits does not take her (she stays with Squads).', S(player, slot), host.seamInfo()))
                    fail(player, 'on', slot, 'seam_missing_or_mismatch')
                    return
                end

                if sw == 'off' then
                    -- off = stop: she stays Gambits' and idle (owner 1), switches stay off, no snapshot restore, no squad call
                    stopOne(player, slot, 'stop', false)
                else
                    takeOn(player, slot)
                end
            elseif a == 'restore' then
                local idleOf = O.isIdle
                -- !gown restore <slot|all>: the ONLY way Gambits puts the Squads action switches from before the load back (the snapshot
                -- GOWN_SWSNAP_<id>), and only on this explicit request. squadWatch then sees a switch on and hands her to Squads.
                local keys = {}
                if bLow == 'all' then keys = rosterKeys(player)
                elseif tonumber(b) ~= nil then
                    local k = host.idForSlot(player, tonumber(b))
                    if k ~= nil then keys = { k } end
                end
                if #keys == 0 then
                    player:printToPlayer('[gown] use: !gown restore <slot|all> (puts back the Squads action switches saved at !gown load)')
                end
                for _, k in ipairs(keys) do
                    if owner(player, k) == 1 and not idleOf(player, k) then
                        player:printToPlayer(string.format('[gown] slot %s: Gambits runs her; !gown stop %s first.', S(player, k), S(player, k)))
                    else
                        local w = swRestore(player, k)
                        player:printToPlayer(string.format('[gown] slot %s: %s', S(player, k), w == 'restored' and 'Squads action switches put back as they were before the load.'
                            or (w == 'latched' and 'Squad Actions remains OFF. Use !gown squads on to turn it back on.'
                            or (w == 'left' and 'switches were changed since the load; left as they are.' or 'no saved switches to put back.'))))
                    end
                end
            elseif a == 'release' then
                releaseCmd(player, b, bLow)
            elseif a == 'speak' then
                -- !gown speak <slot> [on|off|status|test|mute <topic> on|off]   !gown speak refine on|off   (the Squad Speaker, docs/SQUAD_SPEAKER.md)
                if SPK == nil then fail(player, 'speak', nil, 'speak_missing') return end
                local args = {}
                for _, w in ipairs({ b, c, d, e }) do
                    local lw = tostring(w or ''):lower()
                    if lw ~= '' and lw ~= 'machine' then args[#args + 1] = lw end
                end
                if args[1] == 'refine' then
                    if args[2] == 'on' or args[2] == 'off' then SPK.setRefine(player, args[2] == 'on') end
                    emit(player, 'speak', { { 'slot', '-' }, { 'refine', SPK.refineOn(player) and 1 or 0 } })
                    return
                end
                if args[1] == 'at' then     -- auto-translate phrases in the lines (gown_at.lua), default on
                    if args[2] == 'on' or args[2] == 'off' then SPK.setAt(player, args[2] == 'on') end
                    emit(player, 'speak', { { 'slot', '-' }, { 'at', SPK.atOn(player) and 1 or 0 } })
                    return
                end
                local slotN = tonumber(args[1])
                local key = slotN ~= nil and (getHost().idForSlot(player, slotN) or slotN) or nil
                local mate = key ~= nil and mateOf(player, key) or nil
                if key == nil or mate == nil then fail(player, 'speak', args[1] or '-', 'not_in_party') return end
                if H ~= nil and H.isPC(mate) then fail(player, 'speak', key, 'the_player_never_speaks') return end
                local what = args[2] or 'status'
                if what == 'on' or what == 'off' then
                    SPK.setEnabled(player, key, what == 'on')
                elseif what == 'mute' and SPK.TOPIC_BIT[args[3] or ''] ~= nil and (args[4] == 'on' or args[4] == 'off') then
                    SPK.setMuted(player, key, args[3], args[4] == 'on')
                elseif what == 'test' then
                    local ctx = { master = player, job = JOB_NAMES[mate:getMainJob()] }
                    local text, why = SPK.speak(mate, ctx, 'test', { test = true, template = 'test', key = key, H = H })
                    if text == nil then fail(player, 'speak', key, (tostring(why):gsub('%s', '_'))) end
                elseif what ~= 'status' then
                    fail(player, 'speak', key, 'usage')
                    return
                end
                local sp = { { 'slot', key } }
                for _, kv in ipairs(SPK.statusPairs(player, key)) do sp[#sp + 1] = kv end
                emit(player, 'speak', sp)
            elseif a == 'ws' then
                -- !gown ws <slot> [status|auto|set <id or name>]  (the weapon skill pick list, gown_wspick.lua; one pick per mate and job, the Squads
                -- Revamped mate card reads and writes the same char var). Answer: [gown-ws] slot= id= job= pick= use= usename= auto= note= source= list=
                local WSP = H ~= nil and H.WSPICK or nil          -- (a local here would be one more upvalue of onTrigger: LuaJIT allows 60)
                if WSP == nil then fail(player, 'ws', nil, 'ws_missing') return end
                local args = {}
                for _, w in ipairs({ b, c, d, e }) do
                    local lw = tostring(w or ''):lower()
                    if lw ~= '' and lw ~= 'machine' then args[#args + 1] = lw end
                end
                local slotN = tonumber(args[1])
                local key = slotN ~= nil and (getHost().idForSlot(player, slotN) or slotN) or nil
                local mate = key ~= nil and mateOf(player, key) or nil
                if key == nil then fail(player, 'ws', args[1] or '-', 'not_in_party') return end
                if mate ~= nil and H ~= nil and H.isPC(mate) then fail(player, 'ws', key, 'the_player_has_no_pick') return end
                local jobId = mate ~= nil and mate:getMainJob() or (getHost().roster and getHost().roster(player) and getHost().roster(player).mjob[key]) or 0
                local ok, why = WSP.command(player, mate, key, jobId, args[2], args[3])
                if ok == false then fail(player, 'ws', key, tostring(why)) return end
                local pairs_ = WSP.statePairs(player, mate, key, jobId, { noAoe = mate ~= nil and H ~= nil and H.noAoe(mate) or false })
                local out = { { 'slot', key } }
                for _, kv in ipairs(pairs_) do out[#out + 1] = kv end
                emit(player, 'ws', out)
            elseif a == 'forget' then
                -- !gown forget [all]: drop the durable Active note of every mate (the Dismiss all button sends it before !squad dismiss): the next call comes out Ready
                local hh = getHost() --[[@as table]]
                local n = 0
                for _, ent in ipairs(hh ~= nil and hh.mates(player) or {}) do
                    local k = hh.keyOf(ent)
                    if k ~= nil and k ~= 0 and (player:getCharVar('GOWN_ACTSNAP_' .. tostring(k)) or 0) ~= 0 then player:setCharVar('GOWN_ACTSNAP_' .. tostring(k), 0) n = n + 1 end
                end

                for k = 1, 20 do
                    if (player:getCharVar('GOWN_ACTSNAP_' .. tostring(k)) or 0) ~= 0 then player:setCharVar('GOWN_ACTSNAP_' .. tostring(k), 0) n = n + 1 end
                end

                -- Dismiss all also ends a Squad Actions OFF: a dismissed mate is called back Ready, as stock
                local sq = 0
                local seen = {}
                for _, ent in ipairs(hh ~= nil and hh.mates(player) or {}) do
                    local k = hh.keyOf(ent)
                    if k ~= nil and k ~= 0 then seen[k] = true end
                end

                for k = 1, 20 do seen[k] = true end
                for k in pairs(seen) do
                    if O.SQUAD_OFF.is_off(player, k) == true then O.squadStock(player, k) sq = sq + 1 end
                end

                -- Dismiss all: every mate Gambits ran is Squads' again (owner 0); a deliberately held mate (owner 2 with GOWN_HOLD_) stays held
                local handed = 0
                for _, k in ipairs(rosterKeys(player)) do seen[k] = true end
                for k in pairs(seen) do
                    if host.ownerOf(player, k) == 1 and O.toStock(player, k) then handed = handed + 1 end
                end

                handed = handed + O.normalizeHeld(player)     -- a held mate nobody deliberately held (no marker) is Squads' too
                player:printToPlayer(string.format('[gown] Dismiss all: %d mate(s) handed back to Squads: when you call them, Squads runs them until you Activate%s', handed,
                    sq > 0 and string.format('; Squad Actions OFF ended for %d', sq) or ''))
            elseif a == 'spots' then
                -- !gown spots [on|off]: where every mate stands, where her walk wants her, behind or in front of the foe/tank axis, who owns the goal
                local RR = require('modules/custom/lua/gambitsrevamped/gown_rows')
                if bLow == 'on' or bLow == 'off' then
                    RR.spotsSwitch(player, bLow == 'on')
                    player:printToPlayer('[gown] spots printing ' .. bLow)
                end
                RR.spotsRun(player, true)      -- never silent: every line also goes to the server log; an error prints "[gown] spots failed: ..."
            elseif a == 'mode' then
                modeCmd(player, bLow)
            elseif a == 'squadsmode' then
                O.squadsModeCmd(player, bLow, c)
            elseif a == 'squads' then
                O.squadsCmd(player, bLow, c)
            elseif tonumber(a) ~= nil and (b == nil or tostring(b) == '') then
                -- `!gown <slot>`: her one line and where the rows are
                local key = host.idForSlot(player, tonumber(a))
                if key == nil then
                    player:printToPlayer(string.format('[gown] slot %s: no squad mate in that slot; nothing changed.', a))
                else
                    status(player, key, nil, false)
                    player:printToPlayer(string.format('[gown] rows: !gown list %s', a))
                end
            else
                player:printToPlayer('[gown] use: !gown load <slot|all> [starter|standard|full], !gown stop|hold <slot|all>, !gown release <slot|all>, !gown mode [gambits|squads], !gown <slot> on|off, !gown off all, !gown list, !gown status [slot], !gown row <slot>|player <row> on|off, !gown player <JOB> on|off|status|suggest, !gown recast <slot>|scale <pct>|margin <s>, !gown camp ..., !gown debug, !gown set/show <slot> <row> ..., !gown help (the full list), !gown version')
            end
            end)
            MACHINE_CALL = false
            if not okT then
                say('error: command: ' .. tostring(errT))
                pcall(function() player:printToPlayer('[gown] that command failed; see the server log') end)
            end
        end

        -- the registered handler calls through GAMBITS_OWN, so a re-run of this file (hot reload) swaps the command code as well
        O.gownCommand = command.onTrigger
        O.gownCall = O.gownCall or function(...) return O.gownCommand(...) end
        command.onTrigger = O.gownCall
        xi.module.registerCommand('gown', command)
    end)
end

-- !actions: the Squads menu sends it after every switch change, but squad_actions.lua is retired (init.txt, 'one owner per mate'), so the
-- server logged 'cmdhandler::call: Function does not exist (actions)' and the player saw 'A command error occurred'. A harmless stub that
-- only answers with one plain line. Registered ONLY when no command called actions exists (a real squad_actions.lua wins).
local function actionsCommandExists()
    local found = false
    pcall(function()
        if type(xi.commands) == 'table' and xi.commands.actions ~= nil then found = true end
        if type(rawget(_G, 'commands')) == 'table' and rawget(_G, 'commands').actions ~= nil then found = true end
    end)
    return found
end

if xi ~= nil and xi.module ~= nil and xi.module.registerCommand ~= nil and not actionsCommandExists() then
    pcall(function()
        local command = { cmdprops = { permission = 0, parameters = '' } }
        command.onTrigger = function(player)
            pcall(function() player:printToPlayer('Actions are managed in Squads switches (!squad sw) and Gambits (!gown). Nothing to do here.') end)
        end

        xi.module.registerCommand('actions', command)
    end)
end

-- the mate Gear tab is answered by Gambits itself when no Squads profile layer is installed (gown_gearview.lua)
pcall(require, 'modules/custom/lua/gambitsrevamped/gown_gearview')

return m
