-----------------------------------
-- Mate layer: the row family `gear` behind the Gear dropdown of a mate card (Auto, Off, Keep gifts).
--
--   Auto        the dev team's own auto-equip (`!squad autoequip`, SQUAD_AUTOEQUIP) decides what she wears, and the change is LIVE: when new
--               gear is given to the squad, or she levels up, the stats of what she wears change on the mate who is out, with no dismiss and
--               recall (the player's SQ-J63). Weapons and ammo are never swapped; armor and accessories (slots 4 to 15) only.
--               Live gear runs for a mate this layer drives (the owner is `profile`) while the squad wide Auto-equip is ON.
--   Off         she keeps what she wears: the dev team's auto-equip skips her when she is called, and no live change reaches her.
--   Keep gifts  the dev team's own squad wide switch (Rules, "Keep gear you give"); this row only records the choice.
--
-- HOW, without editing a dev file: a wrapper over the dev team's global `squadAutoEquip(player, mate)` (skip a mate whose Gear is Off), and one over
-- `SquadCastSpell` (the casting moment), installed only while a mate is Active (gown_attach.lua) and removed at the last Stop. Keep gifts is the dev
-- team's own server-wide switch (Rules, "Keep gear you give"); nothing of ours wraps it. If a global is not there, nothing is wrapped. The item stats come from the generated table `squad_item_mods` (the player's data, read the first time it is needed): without
-- it live gear does nothing and says why.
--
-- My sets (SquadsGear, the player's "Squads is basic"): the Gear dropdown has a fourth choice. The mate wears the sets she was given for five moments
-- (engaged, casting, idle, weapon skill, resting) from her saved sets. The picks are hidden `Wear: <set>` Starter lines (sq_starter.lua) run by the family
-- `wear` below: one source of truth with every other dropdown. No modes, no Lua or XML import, no Wear row editing here; that is the advanced add-on.
--
-- WHO WINS, in this order, always (G.effective):
--   Off          nothing swaps: auto-equip skips her at the call, no live change reaches her, no set is worn.
--   Auto         the dev team's all-gear auto-equip (the launcher's "Squad gets all gear" decides what it may pick), and live gear as before.
--   My sets      the saved sets decide. Auto-equip stays out of her way at the call, so her armor is the saved outfit and then the set of the moment.
--                A set that is missing (deleted or renamed after it was picked), or no pick at all, makes her fall back to Auto for the whole mate,
--                and the note says which set (G.note). She never ends up half dressed.
--   Keep gifts   as before (squad wide switch of gifts, behaves as Auto for her own dressing).
-- Moments (S.WEAR.priority): weapon skill, then casting, then resting, then engaged, then idle. A moment with no pick wears her saved outfit.
-- Only armor and accessories (slots 4 to 15) change while she is out, with the same item stats table as live gear; weapons, ammo and the look wait for
-- the next call. Casting and weapon skill are read from `SQ_WEAR_CAST` / `SQ_WEAR_WS` (a time stamp: "this moment holds until then"); not tested in the game.
--   WHO WRITES THEM. Precast: the Squads executor (gown_mateact ops.cast) and the dev team's chat cast (the wrapper of `SquadCastSpell`) call G.precast(mate, 'casting')
--   the moment the spell starts. Aftercast: G.watch (from the profile tick) clears the flag when the game's action state of the mate leaves magic (the cast landed or
--   was interrupted), when it never reached it within G.GRACE seconds (the cast failed), or at the latest when the window G.WINDOW ends. For a confirmed trust
--   weapon skill, the trust controller's end-of-decision COMBAT_TICK runs before the skill spends TP; the hit or state exit restores the status set.
--   Same order as GearSwap: precast and midcast are the one `casting` set here (Basic has no Fast Cast split), aftercast = the
--   status moment (resting, engaged, idle) on the next tick. docs/verification/GEAR_WORKFLOWS.md, P10.
--   SAVED PICKS. The picks (set name, missing flag, items) are kept in char vars of the player, one packed group per mate and moment (SQ_WEAR_<mate>_<k> =
--   number of words, SQ_WEAR_<mate>_<k>_<i> = 3 bytes each), restored when the mate spawns (G.on_spawn) or the first time anything reads them (G.ensure).
--   The window still sends its picks once per session: that is a sync, it overwrites the saved ones.
--
-- The rows (from the profile compiler): { id = 'gear_off', params = { auto = false } } and { id = 'keep_gifts', params = { keep = true } }; Auto has
-- no row (it is the dev team's own behavior) and live gear runs from the profile tick (G.tick).
-----------------------------------
local function req(name)
    local ok, m = pcall(require, 'modules/custom/lua/' .. ((name:match('^gown_') or name:match('^party_requests') or name:match('^xk_ready')) and 'gambitsrevamped/' or '') .. name)
    if ok and type(m) == 'table' then return m end
    ok, m = pcall(require, name)
    if ok and type(m) == 'table' then return m end
    return nil
end

local Rows = req('gown_rowcore')
local World = req('gown_mateworld')
local Ready = req('xk_ready')      -- the ready flags (xk_ready.lua, an earlier fix)

local G = { VERSION = 1, GAP = 5, SLOTS = { 4, 15 } }

SQUAD_STATE = SQUAD_STATE or {}
SQUAD_STATE.gear = SQUAD_STATE.gear or { worn = {}, keep = {}, off = {}, last = {}, wrapped = {} }
local ST = SQUAD_STATE.gear
ST.who = ST.who or {}      -- player id -> the player entity that has Keep gifts on (for his own switch; a hot reload keeps it)
-- the weapon skill set is not ready ("Coming soon"): she never wears it (SQ_WEAR_WS is not read) and the window greys the pick out. A pick that is sent
-- anyway is stored like the others (a saved profile keeps it and gives it back after a restart) but never worn; the reply says so.
function G.ws_soon() return Ready ~= nil and Ready.feature_soon('gear_ws_set') ~= nil end
ST.wear = ST.wear or {}    -- [mateId] = { [moment] = { name = 'Set name', items = { [slot] = itemId } | nil, missing = true | nil } }
ST.base = ST.base or {}    -- [mateId] = { [slot] = itemId }: her saved outfit when she appeared (what a moment with no pick wears)
ST.dressed = ST.dressed or {}   -- [mateId] = { [slot] = itemId }: what the swaps put on her now (slots 4 to 15)
G.state = ST
G.status = 'idle'

-- ---------------------------------------------------------------- the item table (read when first needed)
function G.mods()
    if G._mods == nil then
        local data = package.loaded['modules/custom/lua/squad_item_mods']      -- (pull-off step 5) only a table a host already loaded: no file is looked for in their tree
        G._mods = type(data) == 'table' and data or false
    end
    return G._mods or nil
end

-- add (sign > 0) or take away (sign < 0) the stats of one item on the live mate
function G.stats(mob, itemId, sign)
    local mods = G.mods()
    local list = mods and mods[itemId]
    if list == nil then return 0 end
    local n = 0
    for i = 1, #list, 2 do
        local ok
        if sign > 0 then ok = pcall(mob.addMod, mob, list[i], list[i + 1]) else ok = pcall(mob.delMod, mob, list[i], list[i + 1]) end
        if ok then n = n + 1 end
    end
    return n
end

-- ---------------------------------------------------------------- what she wears (armor and accessories her level allows)
-- the squad database's outfit for her job, limited to her level: the same rule that dressed her when she was called
function G.worn_now(master, mob)
    local id, level = mob:getLocalVar('SQUAD_ID'), mob:getMainLvl()
    local gear = {}
    local ok, squad = pcall(GetSquad, master:getID())
    if ok and type(squad) == 'table' then
        for _, mate in ipairs(squad) do
            if mate.id == id then
                local worn = (mate.equip and (mate.equip[mob:getMainJob()] or mate.equip[mate.mjob])) or {}
                for slot, itemId in pairs(worn) do
                    if type(slot) == 'number' and slot >= G.SLOTS[1] and slot <= G.SLOTS[2] and itemId ~= nil and itemId ~= 0 then
                        local okI, info = pcall(GetSquadItemInfo, itemId)
                        if okI and info ~= nil and info.valid and info.level <= level then gear[slot] = itemId end
                    end
                end
            end
        end
    end
    return gear
end

-- the baseline: what the stats of the mate who just appeared already include. The baseline is kept per squad id and outlives the body it was read
-- for, so the body is marked (a local var, gone with the body): a baseline is only good for the body that carries the mark (G.tracked).
G.MARK = 'SQ_GEAR_BASE'
function G.capture(master, mob)
    local id = mob:getLocalVar('SQUAD_ID')
    ST.worn[id] = G.worn_now(master, mob)
    ST.last[id] = os.time()
    local base = {}
    for slot, itemId in pairs(ST.worn[id]) do base[slot] = itemId end
    ST.base[id], ST.dressed[id] = base, nil
    pcall(mob.setLocalVar, mob, G.MARK, 1)
    G.listen_ws(mob)
    return ST.worn[id]
end

-- the baseline of THIS body, or nil: one read for an earlier call of the same mate says nothing about the stats of the body that is out now
function G.tracked(mob)
    local ok, id = pcall(mob.getLocalVar, mob, 'SQUAD_ID')
    if not ok or id == nil or id == 0 then return nil end
    local okM, mark = pcall(mob.getLocalVar, mob, G.MARK)
    if not okM or mark ~= 1 then return nil end
    return ST.worn[id]
end

-- a body with no baseline yet gets one, once. The spawn hook does it for a mate the dev Squads build; the dev file returns before that hook for a mate another
-- add-on owns, so the profile tick calls this for every mate (one local var read a second). Reads the record, changes no stat. Returns true when it captured.
function G.seen(master, mob)
    if G.tracked(mob) ~= nil then return false end
    G.capture(master, mob)
    return true
end

-- one live pass for one mate. Returns the number of slots that changed (0 when nothing did, nil when it did not run)
function G.live(master, mob, now)
    now = now or os.time()
    local id = mob:getLocalVar('SQUAD_ID')
    if not G.mods() then G.status = 'no item table' return nil end
    if G.tracked(mob) == nil then G.capture(master, mob) return 0 end
    if now - (ST.last[id] or 0) < G.GAP then return nil end
    ST.last[id] = now
    local have, want, changed = ST.worn[id], G.worn_now(master, mob), 0
    for slot = G.SLOTS[1], G.SLOTS[2] do
        if have[slot] ~= want[slot] then
            if have[slot] then G.stats(mob, have[slot], -1) end
            if want[slot] then G.stats(mob, want[slot], 1) end
            changed = changed + 1
        end
    end
    ST.worn[id] = want
    G.status = changed > 0 and ('live: ' .. changed .. ' slot(s) changed') or 'live'
    return changed
end

-- ---------------------------------------------------------------- Gear: My sets (the data the window sends, the precedence, the swap)
local MOMENTS = { engaged = true, casting = true, idle = true, ws = true, resting = true }
G.MOMENTS = MOMENTS

-- the picks of one mate. items = the text 'e:id,e:id' | 'empty' | 'missing' (the window could not find the set any more)
function G.set_wear(mateId, moment, name, items, player)
    if not MOMENTS[moment] or type(name) ~= 'string' or name == '' then return false, 'moment' end
    G.ensure(player, mateId)
    local pick = { name = name }
    if items == 'missing' then
        pick.missing = true
    else
        local list = {}
        for e, id in tostring(items or ''):gmatch('(%d+):(%d+)') do
            e, id = tonumber(e), tonumber(id)
            if e >= 0 and e <= 15 and id > 0 then list[e] = id end
        end
        pick.items = list
    end
    ST.wear[mateId] = ST.wear[mateId] or {}
    ST.wear[mateId][moment] = pick
    G.save(player, mateId, moment, pick)
    return true
end

function G.clear_wear(mateId, moment, player)
    G.ensure(player, mateId)
    if ST.wear[mateId] ~= nil then
        if moment == nil then ST.wear[mateId] = nil else ST.wear[mateId][moment] = nil end
    end
    G.save(player, mateId, moment, nil)
end

-- { [moment] = set name } for the profile (the hidden Wear lines)
function G.wear_names(mateId, player)
    G.ensure(player, mateId)
    local out, any = {}, false
    for moment, pick in pairs(ST.wear[mateId] or {}) do out[moment] = pick.name any = true end
    return any and out or nil
end

-- the mode that decides what she wears, and the note when it is not the one she asked for. g = her Gear value ('auto' | 'off' | 'keep' | 'sets' | nil)
function G.effective(mateId, g)
    if g ~= 'sets' then return g or 'auto', nil end
    local picks, any = ST.wear[mateId] or {}, false
    for _, pick in pairs(picks) do
        if pick.missing then return 'auto', string.format('the set %s is missing, so she wears Auto', pick.name) end
        any = true
    end
    if not any then return 'auto', 'no set is picked yet, so she wears Auto' end
    return 'sets', nil
end

-- which moment is she in now. host = the world operations of the tick (optional); the game calls are read inside pcall
function G.moment(host, mate)
    local now = os.time()
    local function var(name) return tonumber(World.try(function() return mate:getLocalVar(name) end)) or 0 end
    if not G.ws_soon() and var('SQ_WEAR_WS') > 0 and var('SQ_WEAR_WS') >= now then return 'ws' end
    if var('SQ_WEAR_CAST') > 0 and var('SQ_WEAR_CAST') >= now then return 'casting' end
    local rest = host and host.resting and host.resting(mate)
    if rest == nil then rest = World.try(function() return mate:getAnimation() end) == 33 end
    if rest then return 'resting' end
    local eng = host and host.engaged and host.engaged(mate)
    if eng == nil then eng = World.try(function() return mate:isEngaged() end) == true end
    return eng and 'engaged' or 'idle'
end

-- ---------------------------------------------------------------- the action moments: precast, aftercast (SQ_WEAR_CAST / SQ_WEAR_WS)
G.WINDOW = { casting = 10, ws = 4 }                    -- the longest a moment holds when nothing ends it sooner (seconds)
G.GRACE = 2                                            -- seconds a started action has to show in the game before it counts as failed
local FLAG = { casting = 'SQ_WEAR_CAST', ws = 'SQ_WEAR_WS' }
local ACTION = { casting = 30, ws = 3 }                -- getCurrentAction: magic, weapon skill (the action numbers the server reports)
ST.act = ST.act or {}                                  -- [mateKey] = { kind, t0, seen }

local function mate_key(mate)
    local id = World.try(function() return mate:getLocalVar('SQUAD_ID') end)
    if id == nil or id == 0 then id = World.try(function() return mate:getID() end) end
    return id or 0
end

-- precast: the action starts now. kind = 'casting' | 'ws'. Returns true when the moment was set.
function G.precast(mate, kind, secs, now)
    local name = FLAG[kind]
    if name == nil or mate == nil or World.isPC(mate) then return false end
    now = now or os.time()
    local ok = pcall(function() mate:setLocalVar(name, now + (secs or G.WINDOW[kind])) end)
    if not ok then return false end
    ST.act[mate_key(mate)] = { kind = kind, t0 = now, seen = false }
    return true
end

-- aftercast: the action landed or failed. Clears the flag (kind nil clears both).
function G.aftercast(mate, kind)
    if mate == nil then return end
    for k, name in pairs(FLAG) do
        if kind == nil or kind == k then pcall(function() mate:setLocalVar(name, 0) end) end
    end
    local key = mate_key(mate)
    local rec = ST.act[key]
    if rec and (kind == nil or rec.kind == kind) then ST.act[key] = nil end
end

-- once per profile tick: end a moment whose action is over, start one the executors did not announce (the trust AI's weapon skill)
function G.watch(mate, now)
    if mate == nil or World.isPC(mate) then return end
    now = now or os.time()
    local act = World.try(function() return mate:getCurrentAction() end)
    local key = mate_key(mate)
    for _, kind in ipairs({ 'ws', 'casting' }) do
        local name = FLAG[kind]
        local limit = tonumber(World.try(function() return mate:getLocalVar(name) end)) or 0
        local rec = ST.act[key]
        if rec and rec.kind ~= kind then rec = nil end
        if limit > 0 then
            if limit < now then
                G.aftercast(mate, kind)                                -- the window ended
            elseif rec and act ~= nil then
                if act == ACTION[kind] then rec.seen = true
                elseif rec.seen then G.aftercast(mate, kind)           -- landed, or interrupted
                elseif now - rec.t0 >= G.GRACE then G.aftercast(mate, kind) end  -- it never started: failed
            end
        elseif act ~= nil and act == ACTION[kind] and not (kind == 'ws' and mate:getLocalVar('SQ_WS_LISTEN') == 1) then
            if G.precast(mate, kind, nil, now) then ST.act[key].seen = true end   -- seen, not announced
        end
    end
end

-- ---------------------------------------------------------------- saved picks (char vars of the player)
local ORDER = { 'engaged', 'casting', 'idle', 'ws', 'resting' }
G.NAME_MAX = 24
ST.loaded = ST.loaded or {}                                -- [mateId] = true once the saved picks were read into memory

local function pvar(player, name)
    local ok, v = pcall(player.getCharVar, player, name)
    return ok and tonumber(v) or 0
end
local function pset(player, name, v) pcall(player.setCharVar, player, name, v) end

-- a pick as bytes: flags (1 present, 3 present and missing), name length, name, item count, then slot / id high / id low per item
local function encode(pick)
    local b = { pick.missing and 3 or 1 }
    local name = tostring(pick.name or ''):sub(1, G.NAME_MAX)
    b[#b + 1] = #name
    for i = 1, #name do b[#b + 1] = name:byte(i) end
    local items = {}
    if not pick.missing then
        for slot = 0, 15 do
            local id = pick.items and pick.items[slot]
            if id and id >= 1 and id <= 65535 then items[#items + 1] = { slot, id } end
        end
    end
    b[#b + 1] = #items
    for _, it in ipairs(items) do b[#b + 1] = it[1] b[#b + 1] = math.floor(it[2] / 256) b[#b + 1] = it[2] % 256 end
    return b
end

local function decode(b)
    if b[1] ~= 1 and b[1] ~= 3 then return nil end
    local n = b[2] or 0
    if n > G.NAME_MAX or #b < 3 + n then return nil end
    local chars = {}
    for i = 1, n do chars[i] = string.char(b[2 + i]) end
    local pick = { name = table.concat(chars) }
    if pick.name == '' then return nil end
    if b[1] == 3 then pick.missing = true return pick end
    local count = b[3 + n] or 0
    if #b < 3 + n + count * 3 then return nil end
    pick.items = {}
    for i = 0, count - 1 do
        local o = 3 + n + i * 3
        pick.items[b[o + 1]] = b[o + 2] * 256 + b[o + 3]
    end
    return pick
end

local function group(mateId, k) return 'SQ_WEAR_' .. tostring(mateId) .. '_' .. k end

local function read_group(player, mateId, k)
    local count = pvar(player, group(mateId, k))
    if count <= 0 or count > 40 then return nil end
    local b = {}
    for i = 1, count do
        local w = pvar(player, group(mateId, k) .. '_' .. i)
        b[#b + 1] = math.floor(w / 65536) % 256
        b[#b + 1] = math.floor(w / 256) % 256
        b[#b + 1] = w % 256
    end
    return decode(b)
end

-- write one moment of one mate (a nil pick erases it); only what changed is written
local function write_group(player, mateId, k, pick)
    local old = pvar(player, group(mateId, k))
    local words = {}
    if pick then
        local b = encode(pick)
        for i = 1, #b, 3 do words[#words + 1] = (b[i] or 0) * 65536 + (b[i + 1] or 0) * 256 + (b[i + 2] or 0) end
    end
    if old ~= #words then pset(player, group(mateId, k), #words) end
    for i = 1, math.max(old, #words) do
        local w = words[i] or 0
        if pvar(player, group(mateId, k) .. '_' .. i) ~= w then pset(player, group(mateId, k) .. '_' .. i, w) end
    end
end

-- the saved picks of a mate into memory, once (memory is the truth afterwards: every change writes through)
function G.ensure(player, mateId)
    if player == nil or mateId == nil or ST.loaded[mateId] then return end
    ST.loaded[mateId] = true
    for k, moment in ipairs(ORDER) do
        local ok, pick = pcall(read_group, player, mateId, k)
        if ok and pick and (ST.wear[mateId] or {})[moment] == nil then
            ST.wear[mateId] = ST.wear[mateId] or {}
            ST.wear[mateId][moment] = pick
        end
    end
end

-- write (or, with a nil pick, erase) the saved pick of one moment; moment nil erases all five. No player: memory only.
function G.save(player, mateId, moment, pick)
    if player == nil then return end
    for k, m in ipairs(ORDER) do
        if moment == nil or m == moment then pcall(write_group, player, mateId, k, pick) end
    end
end

-- put the armor of `target` ({ [slot] = itemId }, slots 4 to 15) on a live mate: the stats of what changes, nothing else. Returns the slots changed.
local function dress(mate, id, target, level)
    local have = ST.dressed[id] or ST.base[id] or {}
    local want, changed = {}, 0
    for slot = G.SLOTS[1], G.SLOTS[2] do
        local itemId = target[slot]
        if itemId ~= nil then
            local okI, info = pcall(GetSquadItemInfo, itemId)
            if okI and info ~= nil and info.valid and info.level <= level then want[slot] = itemId end
        end
    end
    for slot = G.SLOTS[1], G.SLOTS[2] do
        if have[slot] ~= want[slot] then
            if have[slot] then G.stats(mate, have[slot], -1) end
            if want[slot] then G.stats(mate, want[slot], 1) end
            changed = changed + 1
        end
    end
    ST.dressed[id] = want
    return changed
end

-- the swap of one moment: her pick for it, else her saved outfit. A set names only the slots it changes; the others stay as her saved outfit has them.
function G.wear_moment(mate, id, moment)
    local base = ST.base[id]
    if base == nil then return nil end
    local pick = (ST.wear[id] or {})[moment]
    local target = {}
    for slot, itemId in pairs(base) do target[slot] = itemId end
    if pick and pick.items then for slot, itemId in pairs(pick.items) do target[slot] = itemId end end
    if not G.mods() then G.status = 'no item table' return nil end
    local n = dress(mate, id, target, World.try(function() return mate:getMainLvl() end) or 0)
    G.status = n > 0 and string.format('sets: %s, %d slot(s) changed', moment, n) or ('sets: ' .. moment)
    return n
end

-- ---------------------------------------------------------------- the wrappers over two dev functions
-- is this mate's Gear Off (or Keep) on this player? Read through the profile layer, never stored twice.
local function profile_gear(player, mateId)
    local P = rawget(_G, 'SQUAD_PROFILE')
    if type(P) ~= 'table' or type(P.read) ~= 'function' then return nil end
    local Own = req('gown_mateowner')
    -- the profile runs her, or the advanced owner does: the Gear flag that Wear writes is the player's pick and holds for both (a base mate has no flag)
    if Own and not (Own.profile_runs(player, mateId) or Own.get(player, mateId) == Own.ADVANCED) then return nil end
    if type(P.behavior) == 'function' and P.behavior(player) ~= 'revamped' then return nil end
    local ok, p = pcall(P.read, player, { id = mateId })
    return ok and type(p) == 'table' and p.gear or nil
end
G.profile_gear = profile_gear

-- c138d1c6: trust_controller emits COMBAT_TICK after the native trust decision; ai_container then updates the
-- accepted CWeaponSkillState (action 3), spending TP and calculating damage. A list pick alone is not an action.
-- WEAPONSKILL_USE is after damage; WEAPONSKILL_STATE_EXIT also covers a failed action with no USE. A completed
-- action can still look like 3 until the animation ends. Do not re-arm it or depend on a once-per-second Wear row.
local function ws_listen(mob, event, name, fn)
    local ok, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach')
    if ok and type(A) == 'table' and A.listen ~= nil then return A.listen(mob, event, name, fn, { { 'SQ_WS_LISTEN', 0 } }) end
    return mob:addListener(event, name, fn)
end

function G.listen_ws(mob)
    if Ready == nil or G.ws_soon() or World.isPC(mob) or not mob.addListener or mob:getLocalVar('SQ_WS_LISTEN') == 1 then return end
    local id = mob:getLocalVar('SQUAD_ID')
    if not id or id == 0 then return end
    -- Per-body state: on a recall neither the old listeners nor an in-flight action belong to the new body.
    local spent = World.try(function() return mob:getCurrentAction() end) == ACTION.ws
    local before
    local function running(m, master)
        local own = req('gown_mateowner')
        if not own then return false end
        if own.profile_runs(master, id) then
            local act = req('gown_mateact')
            return act and act.actions_off_of and not act.actions_off_of(master, id)
        elseif own.get(master, id) == own.ADVANCED then
            return type(own.advanced_running) == 'function' and own.advanced_running(m, master) == true
        end
        return false
    end
    local function finish(m)
        if before == nil then return end
        local old = before
        before = nil
        G.aftercast(m, 'ws')
        local master = m:getMaster()
        if master and running(m, master) and G.effective(id, profile_gear(master, id)) == 'sets' then
            G.wear_moment(m, id, G.moment(nil, m))
        else
            -- The mode or owner changed mid-action. Remove only our temporary outfit.
            dress(m, id, old, m:getMainLvl())
        end
    end
    ws_listen(mob, 'WEAPONSKILL_USE', 'SQ_WS_LAND', function(m) spent = true finish(m) end)
    ws_listen(mob, 'WEAPONSKILL_STATE_EXIT', 'SQ_WS_END', function(m) finish(m) spent = false end)
    ws_listen(mob, 'COMBAT_TICK', 'SQ_WS_START', function(m)
        if m:getCurrentAction() ~= ACTION.ws then
            if before then finish(m) end
            spent = false
            return
        end
        if spent or before or G.ws_soon() then return end
        local master = m:getMaster()
        if not master or profile_gear(master, id) ~= 'sets' or not running(m, master) then return end
        G.ensure(master, id)
        if not (ST.wear[id] or {}).ws or G.effective(id, 'sets') ~= 'sets' then return end
        local old = ST.dressed[id] or ST.base[id]
        if not old or not G.mods() or not G.precast(m, 'ws') then return end
        before = old
        G.wear_moment(m, id, 'ws')
    end)
    mob:setLocalVar('SQ_WS_LISTEN', 1)
end

-- the note of a mate who asked for My sets and got Auto (nil when she wears what she asked for); the window shows the same words
function G.note(player, mateId)
    G.ensure(player, mateId)
    local _, note = G.effective(mateId, profile_gear(player, mateId))
    return note
end

-- the player's own switch (add-on Options > Revamped overrides > Gear wrappers: charvar GOWN_SW_OFF, bit 8 = gear; no charvar = ON), read live at every call.
-- OFF = the wrapper does nothing for THIS player's mates: her call goes straight to upstream's function, as if the wrapper were not there. The wrapper itself stays
-- installed (the other players on the server may still have the switch ON); the server-wide GOWN_GEAR_WRAPPERS setting below still takes all three off.
local function swOff(player)
    if player == nil then return false end
    local ok, v = pcall(function() return player:getCharVar('GOWN_SW_OFF') end)
    return ok and math.floor((tonumber(v) or 0) / 8) % 2 == 1
end
G.switchOff = swOff

-- (pull-off step 1) the two wrappers below (squadAutoEquip, SquadCastSpell) are installed by the attach registry (gown_attach.lua) only while a
-- player has an Active Gambits mate, and taken off at zero. A stacked function above ours is left alone and passes through to upstream's.
local function attach_mod()
    local ok, A = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_attach')
    return ok and type(A) == 'table' and A.register ~= nil and A or nil
end

local function wrap_auto(A)
    return A.global('squadAutoEquip', function(orig)
        return function(player, mate)
            if swOff(player) then return orig(player, mate) end
            pcall(G.ensure, player, mate and mate.id)
            local okG, g = pcall(profile_gear, player, mate and mate.id)
            if okG and g == 'off' then return 0 end -- Gear: Off, she keeps what she wears
            -- Gear: My sets: the saved sets decide, auto-equip stays out (a missing set or no pick is Auto: G.effective)
            if okG and g == 'sets' and G.effective(mate and mate.id, g) == 'sets' then return 0 end
            return orig(player, mate)
        end
    end)
end

-- (pull-off step 4) Keep gifts is the dev team's own server-wide switch (Rules: "Keep gear you give", squad_keep_gear); the wrapper of
-- squadKeepGear that answered it per player is gone. The Gear row `keep_gifts` still records the choice, so the add-on shows it, and nothing more.

-- the dev team's chat cast: SquadCastSpell(player, mate, spellId, target) answers 'cast' when the spell started. That is the precast of the casting moment.
-- Optional (a server without the binding has nothing to wrap), so it never decides the result of G.wrap.
local function wrap_cast(A)
    return A.global('SquadCastSpell', function(orig)
        return function(player, mate, ...)
            local result = orig(player, mate, ...)
            if result == 'cast' and not swOff(player) then pcall(G.precast, mate, 'casting') end
            return result
        end
    end)
end

-- install (or re-install after the dev file was reloaded). Returns ok, why
-- switch: server setting GOWN_GEAR_WRAPPERS (xi.settings.map), default ON (as before). OFF = none of the three globals is wrapped (an installed wrapper is taken off)
local function wrappersOn()
    local ok, v = pcall(function() return xi.settings.map.GOWN_GEAR_WRAPPERS end)
    if not ok or v == nil then return true end
    return not (v == false or v == 0 or v == 'off' or v == 'false')
end

-- the registry item: both wrappers or none (squadAutoEquip is required, SquadCastSpell is optional: a server without it has nothing to wrap)
local function install_gear()
    local A = attach_mod()
    if A == nil or not wrappersOn() then return false end
    local auto = wrap_auto(A)
    if auto == nil then return false end
    local cast = wrap_cast(A)
    return { remove = function() auto.remove() if cast ~= nil then cast.remove() end end }
end

function G.wrap()
    local A = attach_mod()
    if A ~= nil then
        A.register('gearWrap', { install = install_gear })
        if not wrappersOn() then A.release('gearWrap') end
    end
    return A ~= nil
end

-- put the dev team's own functions back
function G.unwrap()
    local A = attach_mod()
    if A ~= nil then A.release('gearWrap') end
end

-- Keep gifts is the dev team's squad wide switch: it is on while any mate of a player has it. The profile layer calls this after a change.
function G.refresh(player, squad)
    local pid = World.try(function() return player:getID() end) or 0
    local any, off = false, {}
    for _, mate in ipairs(squad or {}) do
        local g = profile_gear(player, mate.id)
        if g == 'keep' then
            any = true
        end
        if g == 'off' then off[mate.id] = true end
    end
    ST.keep[pid] = any or nil
ST.who[pid] = player
    ST.off[pid] = next(off) and off or nil
    return any
end

-- a mate appeared: the stats she starts with are the baseline of live gear; the wrappers are checked
function G.on_spawn(mob)
    local master = World.try(function() return mob:getMaster() end)
    pcall(G.wrap)
    if master ~= nil then
        pcall(G.ensure, master, World.try(function() return mob:getLocalVar('SQUAD_ID') end))
        pcall(G.capture, master, mob)
    end
end

-- ---------------------------------------------------------------- live gear, from the profile tick
-- live only while the squad wide Auto-equip is on: the player's own switch is the gate. Returns the number of slots that changed.
function G.tick(master, mate, now, host)
    if World.isPC(mate) then return nil end
    local id = World.try(function() return mate:getLocalVar('SQUAD_ID') end)
    pcall(G.ensure, master, id)
    pcall(G.watch, mate, now)
    local g = id and G.profile_gear(master, id) or nil
    if g == 'off' then return nil end
    if g == 'sets' and G.effective(id, g) == 'sets' then
        -- the swap itself is the job of the hidden Wear lines; here only a moment with no pick puts her saved outfit back
        local moment = G.moment(host, mate)
        if ((ST.wear[id] or {})[moment]) == nil then return G.wear_moment(mate, id, moment) end
        return nil
    end
    local on = World.try(function() return master:getCharVar('SQUAD_AUTOEQUIP') end)
    if tonumber(on) ~= 1 then return nil end
    return G.live(master, mate, now)
end

-- ---------------------------------------------------------------- the family (the rows of Gear: Off and Keep gifts)
-- params = { auto = false } | { keep = true }. Neither takes the tick: Off is read by the auto-equip wrapper, Keep gifts by the other one.
local function family(host, mate, params, now)
    if World.isPC(mate) then return nil end
    local master = World.try(function() return mate:getMaster() end)
    if master == nil then return nil end
    if params.keep then
        local pid = World.try(function() return master:getID() end) or 0
        ST.keep[pid] = true
        World.try(function() return mate:getLocalVar('SQUAD_ID') end)
        ST.who[pid] = master
    end
    return nil
end

G.family = family
if Rows then Rows.register('gear', family) end

-- the family `wear`: one hidden `Wear: <set>` line. Acts only for a mate whose Gear is My sets (and whose sets are all there), only when she is in the
-- line's moment. Never takes the tick.
local function wear_family(host, mate, params, now)
    if World.isPC(mate) then return nil end
    local master = World.try(function() return mate:getMaster() end)
    if master == nil then return nil end
    local id = World.try(function() return mate:getLocalVar('SQUAD_ID') end)
    if not id then return nil end
    G.ensure(master, id)
    local g = G.profile_gear(master, id)
    if g ~= 'sets' or G.effective(id, g) ~= 'sets' then return nil end
    if G.moment(host, mate) ~= params.state then return nil end
    G.wear_moment(mate, id, params.state)
    return nil
end
G.wear_family = wear_family
if Rows then Rows.register('wear', wear_family) end
pcall(G.wrap)
return G
