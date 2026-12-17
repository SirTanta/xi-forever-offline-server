-----------------------------------
-- Mate layer: the gear view of a mate (the Gear panel of the window), the SERVER half.
--
-- WHAT IT DOES. The window shows the gear of one mate the way the game's own equipment window does: her name, jobs and levels, HP and MP, the
-- sixteen slots, and the stats block (STR DEX VIT AGI INT MND CHR with the bonus of the gear, Attack, Defense, Accuracy, Evasion, the ranged
-- pair, the elemental resists). THE NUMBERS ARE COMPUTED HERE, from the mate's real stats: the live reading of the mate who is out, less what
-- the gear she wears gives, plus what the SELECTED gear gives. The window sends the selection (`try`) while the player swaps pieces and gets
-- the new stats block back, so the numbers move live. Nothing is equipped until `apply`.
--
-- THE LINES (answers, hidden machine lines, one per line, tag `squadpanel:`):
--   gv|<slot>|hdr|<name>|<main job>|<main lv>|<sub job or ->|<sub lv>|<out 0/1>|<job id>|<live 0/1/2>   live: 1 numbers read from the mate,
--                                                    2 the last reading of an earlier call, 0 none (the stats block then shows the gear bonus only)
--   gv|<slot>|vit|HP|<now>|<max>     gv|<slot>|vit|MP|<now>|<max>
--   gv|<slot>|eq|<equip slot>|<item id>|<name>|<mods>  one per worn slot (the outfit of her main job, the one the call dresses her in)
--   gv|<slot>|pend|<equip slot>|<item id>|<name>|<mods>  one per slot of the selection that differs from what she wears (id 0 = take it off)
--   gv|<slot>|st|<key>|<base or ->|<bonus>           STR..CHR, Attack, Defense, Accuracy, Evasion, Ranged attack, Ranged accuracy, HP, MP, FIRE..DARK
--   gv|<slot>|it|<equip slot>|<item id>|<level>|<ok 0/1>|<name>|<mods>   one piece of the picker; mods = "<mod>:<value>;..."
--   gv|<slot>|ite|<equip slot>|<count>               the picker answer ends
--   gv|<slot>|applied|<changed>|<refused>|<live>     the answer of `apply`;  gv|<slot>|refuse|<equip slot>|<why>
--   gv|<slot>|end
--
-- THE COMMANDS (`!squad profile <slot> gv <verb> <arg>`):
--   open                     the whole view, the selection cleared
--   try <e>:<id>,<e>:<id>    the selection (replaces it); try+ adds to it. An id of 0 takes the slot off. Answers the stats block and `pend`.
--   pick <e> [flags]         the picker of one slot: flags a = every piece of the slot (not only what was given), u = also pieces she cannot wear yet
--   apply                    wears the selection through the dev team's own equip command (so every one of its checks stands), puts her
--                            Gear on Off (what the player chose is not undone by Auto) and, for a mate who is out, changes the stats of
--                            the armor and accessories at once (weapons and the look change when she is called again)
--   clear                    drops the selection
--
-- ITEM STATS. From the generated table `squad_item_mods` when the server has it (the player's data), else from the item data of the server
-- (`GetItemByID(id):getMod(mod)`, every mod id scanned once per item and kept). An item neither can answer adds nothing and is counted.
-- Never moves, faces, targets or engages; nothing here runs on a timer.
-----------------------------------

local V = { VERSION = 1 }

-- the slots of the game's equipment data (bit order of the item table): the numbers the dev team's tables use
V.SLOT_NAME = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
V.SLOT_ID = {}
for i = 0, 15 do V.SLOT_ID[V.SLOT_NAME[i]] = i end
-- the 4 x 4 grid of the game's own equipment window
V.GRID = { { 0, 1, 2, 3 }, { 4, 9, 11, 12 }, { 5, 6, 13, 14 }, { 15, 10, 7, 8 } }

-- the mod ids that matter (the server's modifier enum; checked against scripts/enum/mod.codegen.lua of v0.1.59)
V.MOD = { DEF = 1, HP = 2, MP = 5, STR = 8, DEX = 9, VIT = 10, AGI = 11, INT = 12, MND = 13, CHR = 14,
    FIRE = 15, ICE = 16, WIND = 17, EARTH = 18, THUNDER = 19, WATER = 20, LIGHT = 21, DARK = 22,
    ATT = 23, RATT = 24, ACC = 25, RACC = 26, EVA = 68 }
V.ATTRS = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' }
V.RESISTS = { 'FIRE', 'ICE', 'WIND', 'EARTH', 'THUNDER', 'WATER', 'LIGHT', 'DARK' }
-- the order of the stats block
V.ORDER = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR', 'Attack', 'Defense', 'Accuracy', 'Evasion', 'Ranged attack', 'Ranged accuracy',
    'HP', 'MP', 'FIRE', 'ICE', 'WIND', 'EARTH', 'THUNDER', 'WATER', 'LIGHT', 'DARK' }
-- the mods the stats block reads from an item
V.TRACK = {}
for _, id in pairs(V.MOD) do V.TRACK[#V.TRACK + 1] = id end
table.sort(V.TRACK)
-- the mod ids scanned when an item is read from the item data of the server (all of them, so a live change moves every effect of the piece)
V.SCAN_MAX = 1300

-- how a derived stat follows an attribute: floor(attribute * factor); the formulas of the server's own entity code for a trust
V.FACTOR = { Attack = { 'STR', 0.5 }, Accuracy = { 'DEX', 0.5 }, Evasion = { 'AGI', 0.5 }, ['Ranged attack'] = { 'STR', 0.5 }, ['Ranged accuracy'] = { 'AGI', 0.75 } }
V.VIT_DEF = 1.5     -- main.PLAYER_ALLIES_VIT_DEF_MULTIPLIER of the stock settings
V.FLOOR_ATT = 8     -- Attack and Defense start at 8

local function fl(x) return math.floor(x + 1e-9) end

-- ---------------------------------------------------------------- item stats
local cache = {}
V.stat = { sourced = 0, missed = 0 }
V.source = nil                      -- tests (and a host with its own item data) replace this: function(id) -> { [mod] = value } or nil

local function from_table(id)
    local data = package.loaded['modules/custom/lua/squad_item_mods']      -- (pull-off step 5) only a table a host already loaded: no file is looked for in their tree; else the item data answers
    if type(data) ~= 'table' then return nil end
    local list = data[id]
    if type(list) ~= 'table' then return nil end
    local out = {}
    for i = 1, #list, 2 do out[list[i]] = (out[list[i]] or 0) + (list[i + 1] or 0) end
    return out
end

local function from_item(id)
    local get = rawget(_G, 'GetItemByID')
    if type(get) ~= 'function' then return nil end
    local ok, item = pcall(get, id)
    if not ok or item == nil then return nil end
    local out, any = {}, false
    for mod = 1, V.SCAN_MAX do
        local okM, v = pcall(function() return item:getMod(mod) end)
        if not okM then return any and out or nil end
        v = tonumber(v) or 0
        if v ~= 0 then out[mod] = v any = true end
    end
    return out
end

-- every mod of one item as { [mod id] = value }; {} when nothing can answer (counted in V.stat.missed)
function V.item_mods(id)
    id = tonumber(id) or 0
    if id <= 0 then return {} end
    if cache[id] then return cache[id] end
    local out
    if V.source then out = V.source(id) end
    if out == nil then out = from_table(id) end
    if out == nil then out = from_item(id) end
    if out == nil then V.stat.missed = V.stat.missed + 1 return {} end
    V.stat.sourced = V.stat.sourced + 1
    cache[id] = out
    return out
end
function V.forget() cache = {} V.stat.sourced, V.stat.missed = 0, 0 end

-- the summed mods of an outfit { [equip slot] = item id }
function V.sum(outfit)
    local out = {}
    for _, id in pairs(outfit or {}) do
        for mod, v in pairs(V.item_mods(id)) do out[mod] = (out[mod] or 0) + v end
    end
    return out
end

-- ---------------------------------------------------------------- the stats block (pure)
-- live = nil, or { attr = { STR = n, ... }, mod = { [mod id] = n }, acc, eva, ratt, racc, hp, maxhp, mp, maxmp }  (readings of the mate who is out,
-- gear she wears included); worn, sel = summed item mods { [mod id] = n }. Returns a list of { key, base, bonus } in V.ORDER, base nil without live.
function V.compute(live, worn, sel)
    worn, sel = worn or {}, sel or {}
    local M = V.MOD
    local function w(m) return worn[m] or 0 end
    local function s(m) return sel[m] or 0 end
    local rows = {}
    local function gear_only(key, m) rows[#rows + 1] = { key = key, bonus = s(m) } end

    if not live then
        for _, k in ipairs(V.ORDER) do
            local m = M[k]
            if m then
                gear_only(k, m)
            elseif k == 'Attack' then rows[#rows + 1] = { key = k, bonus = s(M.ATT) + fl(0.5 * s(M.STR)) }
            elseif k == 'Defense' then rows[#rows + 1] = { key = k, bonus = s(M.DEF) + fl(V.VIT_DEF * s(M.VIT)) }
            elseif k == 'Accuracy' then rows[#rows + 1] = { key = k, bonus = s(M.ACC) + fl(0.5 * s(M.DEX)) }
            elseif k == 'Evasion' then rows[#rows + 1] = { key = k, bonus = s(M.EVA) + fl(0.5 * s(M.AGI)) }
            elseif k == 'Ranged attack' then rows[#rows + 1] = { key = k, bonus = s(M.RATT) + fl(0.5 * s(M.STR)) }
            elseif k == 'Ranged accuracy' then rows[#rows + 1] = { key = k, bonus = s(M.RACC) + fl(0.75 * s(M.AGI)) }
            end
        end
        return rows
    end

    local base, new = {}, {}
    for _, k in ipairs(V.ATTRS) do
        base[k] = (live.attr[k] or 0) - w(M[k])
        new[k] = base[k] + s(M[k])
    end
    local by = {}
    local function put(key, b, t) by[key] = { key = key, base = b, bonus = t - b } end
    for _, k in ipairs(V.ATTRS) do put(k, base[k], new[k]) end
    -- Attack and Defense come from the mods and the attributes (the server stores them as mods only)
    local modA = live.mod[M.ATT] or 0
    put('Attack', fl(V.FLOOR_ATT + (modA - w(M.ATT)) + 0.5 * base.STR), fl(V.FLOOR_ATT + (modA - w(M.ATT) + s(M.ATT)) + 0.5 * new.STR))
    local modD = live.mod[M.DEF] or 0
    put('Defense', V.FLOOR_ATT + fl(V.VIT_DEF * base.VIT) + (modD - w(M.DEF)), V.FLOOR_ATT + fl(V.VIT_DEF * new.VIT) + (modD - w(M.DEF) + s(M.DEF)))
    -- the four the game computes itself: anchored on the reading, moved by the change of the gear and of the attribute behind them
    local function anchored(key, reading, modid)
        local a, f = V.FACTOR[key][1], V.FACTOR[key][2]
        local live_part = fl(f * (live.attr[a] or 0))
        local at_base = (reading or 0) - w(modid) - live_part + fl(f * base[a])
        put(key, math.max(0, at_base), math.max(0, at_base + s(modid) + (fl(f * new[a]) - fl(f * base[a]))))
    end
    anchored('Accuracy', live.acc, M.ACC)
    anchored('Evasion', live.eva, M.EVA)
    anchored('Ranged attack', live.ratt, M.RATT)
    anchored('Ranged accuracy', live.racc, M.RACC)
    put('HP', (live.maxhp or 0) - w(M.HP), (live.maxhp or 0) - w(M.HP) + s(M.HP))
    put('MP', (live.maxmp or 0) - w(M.MP), (live.maxmp or 0) - w(M.MP) + s(M.MP))
    for _, k in ipairs(V.RESISTS) do
        local b = (live.mod[M[k]] or 0) - w(M[k])
        put(k, b, b + s(M[k]))
    end
    for _, k in ipairs(V.ORDER) do rows[#rows + 1] = by[k] end
    return rows
end

-- ---------------------------------------------------------------- reading the mate
local function pc(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

local function num(v)
    local n = tonumber(v) or 0
    if n >= 2147483648 and n < 4294967296 then n = n - 4294967296 end    -- (12/10) a negative read as unsigned
    return n
end

-- the live reading of a mate who is out (nil when she is not)
function V.read_live(mob)
    if mob == nil then return nil end
    local function get(method, arg)
        local fn = mob[method]
        if type(fn) ~= 'function' then return 0 end
        local v
        if arg == nil then v = pc(fn, mob) else v = pc(fn, mob, arg) end
        return num(v)
    end
    local live = { attr = {}, mod = {} }
    for _, k in ipairs(V.ATTRS) do live.attr[k] = get('getStat', V.MOD[k]) end
    live.mod[V.MOD.ATT] = get('getMod', V.MOD.ATT)
    live.mod[V.MOD.DEF] = get('getMod', V.MOD.DEF)
    for _, k in ipairs(V.RESISTS) do live.mod[V.MOD[k]] = get('getMod', V.MOD[k]) end
    live.acc, live.eva, live.ratt, live.racc = get('getACC'), get('getEVA'), get('getRATT'), get('getRACC')
    live.hp, live.maxhp, live.mp, live.maxmp = get('getHP'), get('getMaxHP'), get('getMP'), get('getMaxMP')
    return live
end

-- what she wears in effect, as { [equip slot] = item id }: the outfit of her main job in the squad record, limited to her level (the call's rule)
function V.worn_of(mate, level)
    local out = {}
    local worn = (mate.equip and mate.equip[mate.mjob]) or {}
    local GI = rawget(_G, 'GetSquadItemInfo')
    for slot = 0, 15 do
        local id = worn[slot]
        if id ~= nil and id ~= 0 then
            local keep = true
            if level and GI then
                local ok, info = pcall(GI, id)
                if ok and type(info) == 'table' and info.valid and (tonumber(info.level) or 0) > level then keep = false end
            end
            if keep then out[slot] = id end
        end
    end
    return out
end

-- the live gear layer's baseline of THIS body (nil when it has none). The baseline is kept per squad id, and the spawn hook that reads it does not run for a
-- mate another add-on owns: one left from an earlier call is not what the body that is out now carries, so the gear layer answers only for a marked body.
function V.tracked(mob, Gear)
    if mob == nil or not Gear then return nil end
    if type(Gear.tracked) == 'function' then
        local t = pc(Gear.tracked, mob)
        return type(t) == 'table' and t or nil
    end
    if not (Gear.state and Gear.state.worn and mob.getLocalVar) then return nil end
    local id = pc(mob.getLocalVar, mob, 'SQUAD_ID')
    local t = id and Gear.state.worn[id]
    return type(t) == 'table' and t or nil
end

-- what the mate who is out actually carries in the stats (armor and accessories: the live gear layer's baseline; weapons from the record). With no
-- baseline for her body it is the record: what the call dressed her in.
function V.effective(mate, mob, level, Gear)
    local out = V.worn_of(mate, level)
    local tracked = V.tracked(mob, Gear)
    if tracked then
        for slot = 4, 15 do out[slot] = tracked[slot] end
    end
    return out
end

local function clean(text) return (tostring(text or '?'):gsub('|', '/'):gsub('[%c]', ' ')) end

local function name_of(id)
    local GI = rawget(_G, 'GetSquadItemInfo')
    if not GI then return tostring(id) end
    local ok, info = pcall(GI, id)
    if ok and type(info) == 'table' and info.valid then return clean(info.name) end
    return tostring(id)
end

-- ---------------------------------------------------------------- the selection (per player and mate, in memory only)
local PENDING = {}
V.PENDING = PENDING
local function key_of(player, mate)
    local ok, id = pcall(player.getID, player)
    return tostring(ok and id or 0) .. ':' .. tostring(mate.id)
end
local LAST = {}                      -- the last live reading of a mate (an earlier call), so a mate who is away still has a base
V.LAST = LAST

-- the outfit with the selection laid over it
local function overlaid(outfit, pending)
    local out = {}
    for k, v in pairs(outfit) do out[k] = v end
    for slot, id in pairs(pending or {}) do
        if id == 0 then out[slot] = nil else out[slot] = id end
    end
    return out
end

function V.parse_selection(text)
    local out = {}
    if text == nil or text == '' or text == '-' then return out end
    for e, id in tostring(text):gmatch('(%d+):(%d+)') do
        e, id = tonumber(e), tonumber(id)
        if e >= 0 and e <= 15 then out[e] = id end
    end
    return out
end

-- ---------------------------------------------------------------- the answer
function V.lines_stats(slot, rows)
    local out = {}
    for _, r in ipairs(rows) do
        out[#out + 1] = string.format('gv|%d|st|%s|%s|%d', slot, r.key, r.base ~= nil and tostring(r.base) or '-', r.bonus or 0)
    end
    return out
end

-- stat ids that are plumbing, not something a player reads (the add-effect machinery, Aftermath, the weapon skill a weapon adds, the race
-- a piece is for): left out of the line so it stays short. Every other stat the piece carries goes to the Gear tab (the owner).
local PLUMBING = { [256] = true, [276] = true, [278] = true, [280] = true, [355] = true, [431] = true, [499] = true, [500] = true, [501] = true,
    [506] = true, [507] = true, [950] = true, [951] = true, [952] = true, [953] = true, [1180] = true, [1181] = true }
local function packed(id)
    local parts, ids = {}, {}
    local mods = V.item_mods(id)
    for m, v in pairs(mods) do if v ~= 0 and not PLUMBING[m] then ids[#ids + 1] = m end end
    table.sort(ids)
    for _, m in ipairs(ids) do parts[#parts + 1] = m .. ':' .. mods[m] end
    return table.concat(parts, ';')
end

local function job_name(env, id)
    local names = env.jobNames
    return names and names[id] or '???'
end

-- the numbers: returns rows, live flag (1 live, 2 last reading, 0 none), the live table
function V.stats_of(mate, mob, level, pending, Gear)
    local live, flag = V.read_live(mob), 1
    if live then
        local first = V.effective(mate, mob, level, Gear)
        live.worn = first
        LAST[mate.id] = live
    elseif LAST[mate.id] then
        live, flag = LAST[mate.id], 2
    else
        flag = 0
    end
    local worn_outfit = live and live.worn or V.worn_of(mate, level)
    local worn = V.sum(worn_outfit)
    local sel = V.sum(overlaid(worn_outfit, pending))
    if live and flag == 2 then
        -- the earlier reading had its own worn gear; the base is that reading less that gear
        worn = V.sum(live.worn or {})
    end
    return V.compute(live, worn, sel), flag, live
end

function V.view(env, player, squad, mate, what)
    local say = env.say
    local slot = mate.slot
    local mob = env.summonedMate and env.summonedMate(player, mate.id) or nil
    local main = (mate.jobs and mate.jobs[mate.mjob] and mate.jobs[mate.mjob].level) or 0
    local level = mob and num(pc(mob.getMainLvl, mob)) or main
    local pending = PENDING[key_of(player, mate)] or {}
    local rows, flag, live = V.stats_of(mate, mob, level, pending, env.Gear)
    if what ~= 'stats' then
        local sub, sublv = '-', 0
        if mate.sjob and mate.sjob ~= 0 and mate.sjob ~= mate.mjob then
            sub = job_name(env, mate.sjob)
            sublv = (mate.jobs and mate.jobs[mate.sjob] and mate.jobs[mate.sjob].level) or 0
        end
        if mob then
            local sl = num(pc(mob.getSubLvl, mob))
            if sl > 0 then sublv = sl end
        end
        say(string.format('gv|%d|hdr|%s|%s|%d|%s|%d|%d|%d|%d', slot, clean(mate.name), job_name(env, mate.mjob), level, sub, sublv, mob and 1 or 0, mate.mjob, flag))
        if live and flag == 1 then    -- HP and MP are shown only for a mate who is out: the numbers of an earlier call would mislead
            say(string.format('gv|%d|vit|HP|%d|%d', slot, live.hp or 0, live.maxhp or 0))
            say(string.format('gv|%d|vit|MP|%d|%d', slot, live.mp or 0, live.maxmp or 0))
        end
        local worn = V.worn_of(mate, nil)
        for e = 0, 15 do
            if worn[e] then say(string.format('gv|%d|eq|%d|%d|%s|%s', slot, e, worn[e], name_of(worn[e]), packed(worn[e]))) end
        end
        -- a Puppetmaster mate: her own automaton, one read-only line (the record is sq_automaton.lua's; editing it comes later)
        local Auto = rawget(_G, 'SQUAD_AUTOMATON')
        if mate.mjob == 18 and Auto then
            local okA, rec = pcall(Auto.record, player, mate.id, level)
            if okA and rec then say(string.format('gv|%d|au|%s', slot, clean(Auto.describe(rec)))) end
        end
    end
    for e = 0, 15 do
        if pending[e] ~= nil then say(string.format('gv|%d|pend|%d|%d|%s|%s', slot, e, pending[e], pending[e] == 0 and '-' or name_of(pending[e]), pending[e] == 0 and '' or packed(pending[e]))) end
    end
    for _, line in ipairs(V.lines_stats(slot, rows)) do say(line) end
    say(string.format('gv|%d|end', slot))
end

-- ---------------------------------------------------------------- the picker
local function bit(mask, n) return math.floor((tonumber(mask) or 0) / (2 ^ n)) % 2 == 1 end
V.bit = bit

function V.picker(env, player, mate, eq, flags)
    local say = env.say
    local slot = mate.slot
    eq = tonumber(eq)
    if eq == nil or eq < 0 or eq > 15 then say(string.format('gv|%d|ite|-1|0', slot)) return 0 end
    flags = tostring(flags or '')
    local everything, unwearable = flags:find('a', 1, true) ~= nil, flags:find('u', 1, true) ~= nil
    local mob = env.summonedMate and env.summonedMate(player, mate.id) or nil
    local own = (mate.jobs and mate.jobs[mate.mjob] and mate.jobs[mate.mjob].level) or 0
    local level = mob and num(pc(mob.getMainLvl, mob)) or own
    local GI, GU = rawget(_G, 'GetSquadItemInfo'), rawget(_G, 'GetSquadUnlocks')
    local found, listed = {}, {}
    local function consider(id, info)
        if listed[id] or not (info and info.valid) then return end
        if not bit(info.slot, eq) then return end
        local job_ok = bit(info.jobs, mate.mjob - 1)
        local lv_ok = (tonumber(info.level) or 0) <= level
        if not unwearable and not (job_ok and lv_ok) then return end
        if not job_ok then return end                      -- never offered, whatever the filter: it can never be worn
        listed[id] = true
        found[#found + 1] = { id = id, level = tonumber(info.level) or 0, name = info.name, ok = (job_ok and lv_ok) and 1 or 0 }
    end
    if GU and GI then
        local ok, unlocked = pcall(GU, player:getID())
        if ok and type(unlocked) == 'table' then
            for id in pairs(unlocked) do
                local okI, info = pcall(GI, id)
                if okI then consider(id, info) end
            end
        end
    end
    if everything and GI and type(rawget(_G, 'GetSquadGearChoices')) == 'function' then
        local ok, choices = pcall(GetSquadGearChoices, eq, mate.mjob, unwearable and 99 or level, 80)
        if ok and type(choices) == 'table' then
            for _, c in ipairs(choices) do
                local okI, info = pcall(GI, c.id)
                if okI then consider(c.id, info) end
            end
        end
    end
    table.sort(found, function(a, b) return a.level > b.level or (a.level == b.level and tostring(a.name) < tostring(b.name)) end)
    local n = 0
    for _, f in ipairs(found) do
        if n >= 40 then break end
        n = n + 1
        say(string.format('gv|%d|it|%d|%d|%d|%d|%s|%s', slot, eq, f.id, f.level, f.ok, clean(f.name), packed(f.id)))
    end
    say(string.format('gv|%d|ite|%d|%d', slot, eq, n))
    return n
end

-- ---------------------------------------------------------------- apply
local function fresh_record(env, player, mate)
    local ok, squad = pcall(rawget(_G, 'GetSquad'), player:getID())
    if ok and type(squad) == 'table' then
        for _, m in ipairs(squad) do if m.id == mate.id then return m end end
    end
    return mate
end

function V.apply(env, player, mate)
    local say = env.say
    local slot = mate.slot
    local keyp = key_of(player, mate)
    local pending = PENDING[keyp] or {}
    local before = fresh_record(env, player, mate)
    local was = {}
    for e, id in pairs((before.equip and before.equip[before.mjob]) or {}) do was[e] = id end   -- a copy: the record may be the same table after the change
    local mob = env.summonedMate and env.summonedMate(player, mate.id) or nil
    local main = (mate.jobs and mate.jobs[mate.mjob] and mate.jobs[mate.mjob].level) or 0
    local level = mob and num(pc(mob.getMainLvl, mob)) or main
    local effective = V.effective(before, mob, level, env.Gear)
    local autoequip = pc(player.getCharVar, player, 'SQUAD_AUTOEQUIP')
    local changed, refused, live_n = 0, 0, 0
    local order = {}
    for e in pairs(pending) do order[#order + 1] = e end
    table.sort(order)
    for _, e in ipairs(order) do
        local id = pending[e]
        local old = was[e] or 0
        if id ~= old then
            if env.dev then
                if id == 0 then pcall(env.dev, 'unequip', mate.slot, V.SLOT_NAME[e]) else pcall(env.dev, 'equip', mate.slot, tostring(id), V.SLOT_NAME[e]) end
            end
        end
    end
    -- what stuck is what the record says now (the dev team's checks decide)
    local after = fresh_record(env, player, mate)
    local now = (after.equip and after.equip[after.mjob]) or {}
    for _, e in ipairs(order) do
        local want = pending[e]
        if (now[e] or 0) == want then
            if want ~= (was[e] or 0) then
                changed = changed + 1
                -- a mate who is out: armor and accessories change her stats at once (the same add and take away as the live gear layer)
                if mob and e >= 4 then
                    local gone, gain = effective[e], (want ~= 0) and want or nil
                    local okL = true
                    if gone then for m, v in pairs(V.item_mods(gone)) do okL = pcall(mob.delMod, mob, m, v) and okL end end
                    if gain then for m, v in pairs(V.item_mods(gain)) do okL = pcall(mob.addMod, mob, m, v) and okL end end
                    if okL then
                        live_n = live_n + 1
                        local tracked = V.tracked(mob, env.Gear)
                        if tracked then tracked[e] = gain end
                        -- (12/10) a gear swap layer, when one is loaded, goes back to this piece after an action and keeps its swap piece on meanwhile
                        local rebase = rawget(_G, 'MATE_GEAR_REBASE')
                        if type(rebase) == 'function' then pcall(rebase, mob, e, gone, gain) end
                    end
                end
            end
        else
            refused = refused + 1
            say(string.format('gv|%d|refuse|%d|%s', slot, e, want == 0 and 'it could not be taken off' or 'not wearable here (level, job, a pair, or not given yet)'))
        end
    end
    -- the dev team's equip command turns the squad wide Auto-equip off ("you chose gear by hand"): give it back, and keep her own choice instead
    if autoequip == 1 and pc(player.getCharVar, player, 'SQUAD_AUTOEQUIP') ~= 1 then pc(player.setCharVar, player, 'SQUAD_AUTOEQUIP', 1) end
    if changed > 0 and env.gearOff then pcall(env.gearOff, player, mate) end
    PENDING[keyp] = nil
    say(string.format('gv|%d|applied|%d|%d|%d', slot, changed, refused, live_n))
    return changed, refused, live_n
end

-- ---------------------------------------------------------------- the command
-- env = { say, dev, summonedMate, jobNames, Gear, gearOff(player, mate) }; verb and the two arguments come from the command line
function V.command(env, player, squad, mate, verb, a, b)
    verb = tostring(verb or ''):lower()
    local keyp = key_of(player, mate)
    if verb == 'open' or verb == 'refresh' then
        if verb == 'open' then PENDING[keyp] = nil end
        V.view(env, player, squad, mate)
        return true
    elseif verb == 'clear' then
        PENDING[keyp] = nil
        V.view(env, player, squad, mate, 'stats')
        return true
    elseif verb == 'try' or verb == 'add' then
        local sel = V.parse_selection(a)
        if verb == 'try' then PENDING[keyp] = sel else
            PENDING[keyp] = PENDING[keyp] or {}
            for e, id in pairs(sel) do PENDING[keyp][e] = id end
        end
        -- a slot set back to what she wears is not a change
        local was = (fresh_record(env, player, mate).equip or {})[mate.mjob] or {}
        for e, id in pairs(PENDING[keyp]) do if (was[e] or 0) == id then PENDING[keyp][e] = nil end end
        V.view(env, player, squad, mate, 'stats')
        return true
    elseif verb == 'pick' then
        V.picker(env, player, mate, a, b)
        return true
    elseif verb == 'apply' then
        V.apply(env, player, mate)
        V.view(env, player, squad, mate)
        return true
    end
    env.say('Use: !squad profile <slot> gv open|try|add|pick|apply|clear')
    return true
end

-- ---------------------------------------------------------------- the note of a mate (what the vault writes: stats snapshot, gear)
-- plain data for the notes folder: { name, job, level, worn = { [slot name] = item name }, stats = { key = total } }
function V.snapshot(env, player, mate)
    local mob = env.summonedMate and env.summonedMate(player, mate.id) or nil
    local main = (mate.jobs and mate.jobs[mate.mjob] and mate.jobs[mate.mjob].level) or 0
    local level = mob and num(pc(mob.getMainLvl, mob)) or main
    local rows, flag = V.stats_of(mate, mob, level, nil, env.Gear)
    local out = { name = mate.name, level = level, live = flag, worn = {}, stats = {} }
    for e, id in pairs(V.worn_of(mate, nil)) do out.worn[V.SLOT_NAME[e]] = name_of(id) end
    for _, r in ipairs(rows) do out.stats[r.key] = r.base ~= nil and (r.base + r.bonus) or nil end
    return out
end

SQUAD_GEARVIEW = V
return V
