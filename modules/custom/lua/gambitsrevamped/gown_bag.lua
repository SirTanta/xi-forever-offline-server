-----------------------------------
-- Gambits Revamped: THE SHARED BAG (its own layer). Everything given to the squad is one collection any mate may wear (Squads keeps it
-- in squad_unlock). This writes that collection, with each piece's stats, and each mate's worn gear to ONE file next to the add-on's
-- settings. The Gear tabs read it directly: nothing is asked over chat to list or compare gear. READ ONLY on Squads data.
--   item|<id>|<level>|<jobs mask>|<slot mask>|<name>|<mod:value;...>
--   mate|<name>|<main job id>|<main job>|<level>|<sub job>|<sub level>
--   eq|<name>|<slot>|<id>
-- Switch off: GOWN_BAG = false.
-----------------------------------
local B = {}
B.DIR = '../Ashita/config/addons/GambitsRevamped/gear/'
B.EVERY = 5
local JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
B.last = {}      -- [char id] = { at = os.time(), text = what the file holds }

local function clean(s) return (tostring(s or ''):gsub('[|;\r\n]', ' ')) end

local function stats_of(view, id)
    local mods = view.item_mods(id) or {}
    local parts = {}
    for _, m in ipairs(view.TRACK) do
        if mods[m] and mods[m] ~= 0 then parts[#parts + 1] = m .. ':' .. mods[m] end
    end
    return table.concat(parts, ';')
end

-- the file's text from Squads data (view = the gear view: item_mods, TRACK, worn_of)
function B.text(view, unlocked, squad)
    local ids, lines = {}, {}
    for id in pairs(unlocked or {}) do ids[#ids + 1] = id end
    for _, mate in ipairs(squad or {}) do
        for _, id in pairs(view.worn_of(mate, nil) or {}) do
            if id ~= 0 and not (unlocked or {})[id] then ids[#ids + 1] = id end
        end
    end
    table.sort(ids)
    local seen = {}
    for _, id in ipairs(ids) do
        local info = not seen[id] and GetSquadItemInfo(id) or nil
        seen[id] = true
        if info and info.valid ~= false then
            lines[#lines + 1] = string.format('item|%d|%d|%d|%d|%s|%s', id, info.level or 0, info.jobs or 0, info.slot or 0, clean(info.name), stats_of(view, id))
        end
    end
    for _, mate in ipairs(squad or {}) do
        local lv = function(job) return (job and mate.jobs and mate.jobs[job] and mate.jobs[job].level) or 0 end
        lines[#lines + 1] = string.format('mate|%s|%d|%s|%d|%s|%d', clean(mate.name), mate.mjob or 0, JOBS[mate.mjob] or '???', lv(mate.mjob),
            JOBS[mate.sjob] or '-', lv(mate.sjob))
        local worn = view.worn_of(mate, nil) or {}
        for e = 0, 15 do
            if worn[e] and worn[e] ~= 0 then lines[#lines + 1] = string.format('eq|%s|%d|%d', clean(mate.name), e, worn[e]) end
        end
    end
    return table.concat(lines, '\n') .. '\n'
end

local function gear_view()
    local ok, gv = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_gearview')
    if not ok or type(gv) ~= 'table' then return nil end
    local view = gv.view_module and gv.view_module() or nil
    if view and gv.track then gv.track(view) end
    return view
end

-- THE INVENTORY LIST, for reading: every piece the squad was given, by slot, with its stats; then what each mate wears
local LABEL = { [1] = 'DEF', [2] = 'HP', [5] = 'MP', [8] = 'STR', [9] = 'DEX', [10] = 'VIT', [11] = 'AGI', [12] = 'INT', [13] = 'MND', [14] = 'CHR',
    [15] = 'Fire res', [16] = 'Ice res', [17] = 'Wind res', [18] = 'Earth res', [19] = 'Thunder res', [20] = 'Water res', [21] = 'Light res', [22] = 'Dark res',
    [23] = 'Attack', [24] = 'Ranged attack', [25] = 'Accuracy', [26] = 'Ranged accuracy', [27] = 'Enmity', [28] = 'Magic attack', [30] = 'Magic accuracy',
    [48] = 'WS accuracy', [68] = 'Evasion', [73] = 'Store TP', [112] = 'Healing skill', [113] = 'Enhancing skill', [114] = 'Enfeebling skill',
    [119] = 'Singing', [120] = 'String', [121] = 'Wind instrument', [165] = 'Crit rate', [170] = 'Fast cast', [288] = 'Double attack',
    [302] = 'Triple attack', [369] = 'Refresh', [370] = 'Regen', [374] = 'Cure potency', [384] = 'Haste', [433] = 'Minne', [434] = 'Minuet',
    [435] = 'Paeon', [436] = 'Requiem', [437] = 'Threnody',
    [29] = 'Magic defense', [31] = 'Magic evasion', [71] = 'MP while healing', [110] = 'Parrying', [289] = 'Subtle blow', [291] = 'Counter', [296] = 'Conserve MP', [365] = 'Snapshot', [453] = 'Max songs',
    [438] = 'Madrigal', [439] = 'Mambo', [440] = 'Lullaby', [441] = 'Etude', [442] = 'Ballad', [443] = 'March', [444] = 'Finale', [445] = 'Carol',
    [446] = 'Mazurka', [447] = 'Elegy', [448] = 'Prelude', [449] = 'Hymnus', [450] = 'Virelai', [451] = 'Scherzo', [452] = 'All songs', [454] = 'Song duration', [455] = 'Song cast time' }
local SLOTS = { [0] = 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Ear 1', 'Ear 2', 'Ring 1', 'Ring 2', 'Back' }
local GROUPS = { { 'Main', 0 }, { 'Sub', 1 }, { 'Range', 2 }, { 'Ammo', 3 }, { 'Head', 4 }, { 'Body', 5 }, { 'Hands', 6 }, { 'Legs', 7 }, { 'Feet', 8 },
    { 'Neck', 9 }, { 'Waist', 10 }, { 'Earrings', 11 }, { 'Rings', 13 }, { 'Back', 15 } }

local function pretty(name) return (clean(name):gsub('_', ' '):gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)) end
local function stats_text(sum, order)
    local out = {}
    for _, m in ipairs(order) do
        if sum[m] and sum[m] ~= 0 then out[#out + 1] = string.format('%s %+d', LABEL[m] or ('stat ' .. m), sum[m]) end
    end
    return #out > 0 and table.concat(out, ', ') or '-'
end
local function jobs_text(mask)
    local out = {}
    for i, j in ipairs(JOBS) do
        if math.floor((mask or 0) / (2 ^ (i - 1))) % 2 == 1 then out[#out + 1] = j end
    end
    return (#out >= #JOBS) and 'All jobs' or table.concat(out, '/')
end

function B.inventory(view, unlocked, squad)
    local ids = {}
    for id in pairs(unlocked or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    local info = {}
    for _, id in ipairs(ids) do
        local i = GetSquadItemInfo(id)
        if i and i.valid ~= false then info[id] = i end
    end
    local out = { 'SQUAD INVENTORY: every piece given to the squad (any mate with the job and level can wear it)', '' }
    for _, g in ipairs(GROUPS) do
        local found = {}
        for _, id in ipairs(ids) do
            local i = info[id]
            if i and math.floor((i.slot or 0) / (2 ^ g[2])) % 2 == 1 then found[#found + 1] = id end
        end
        table.sort(found, function(a, b)
            if (info[a].level or 0) ~= (info[b].level or 0) then return (info[a].level or 0) > (info[b].level or 0) end
            return a < b
        end)
        if #found > 0 then
            out[#out + 1] = g[1]
            for _, id in ipairs(found) do
                out[#out + 1] = string.format('  %s  (Lv%d %s)  %s', pretty(info[id].name), info[id].level or 0, jobs_text(info[id].jobs),
                    stats_text(view.item_mods(id) or {}, view.TRACK))
            end
        end
    end
    for _, mate in ipairs(squad or {}) do
        local worn, total = view.worn_of(mate, nil) or {}, {}
        local lv = mate.jobs and mate.jobs[mate.mjob] and mate.jobs[mate.mjob].level or 0
        out[#out + 1] = ''
        out[#out + 1] = string.format('%s  %s %d', pretty(mate.name), JOBS[mate.mjob] or '???', lv)
        for e = 0, 15 do
            local id = worn[e]
            if id and id ~= 0 then
                local i, mods = GetSquadItemInfo(id), view.item_mods(id) or {}
                for m, v in pairs(mods) do total[m] = (total[m] or 0) + v end
                out[#out + 1] = string.format('  %-7s %s  %s', SLOTS[e], pretty(i and i.name or ('item ' .. id)), stats_text(mods, view.TRACK))
            end
        end
        out[#out + 1] = '  TOTAL   ' .. stats_text(total, view.TRACK)
    end
    return table.concat(out, '\n') .. '\n'
end

-- at most every 5 s per player; the file is rewritten only when something in it changed
function B.ensure(player)
    if rawget(_G, 'GOWN_BAG') == false then return false end
    local who = player:getID()
    local last = B.last[who]
    if last and os.time() - last.at < B.EVERY then return false end
    if type(rawget(_G, 'GetSquad')) ~= 'function' or type(rawget(_G, 'GetSquadUnlocks')) ~= 'function' then return false end
    local view = gear_view()
    if not view then return false end
    last = last or {}
    B.last[who] = last
    last.at = os.time()
    local unlocked, squad = GetSquadUnlocks(who) or {}, GetSquad(who) or {}
    -- nothing to list (zoning, logging out, not loaded yet): the last good files stay
    local have = next(unlocked) ~= nil or next(squad) ~= nil
    if not have then return false end
    local text = B.text(view, unlocked, squad)
    if text == last.text then return false end
    local f = io.open(B.DIR .. 'gear_bag.txt', 'wb')
    if not f then return false end
    f:write(text)
    f:close()
    last.text = text
    local ok, list = pcall(B.inventory, view, unlocked, squad)
    local inv = ok and io.open(B.DIR .. 'inventory.txt', 'wb') or nil
    if inv then inv:write(list) inv:close() end
    return true
end

return B
