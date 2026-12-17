-----------------------------------
-- Gambits Revamped: answers the mate Gear tab (`!squad profile <slot> gv ...`) without the Squads profile layer.
-- The Gear tab asks through the seam squad.lua already has (SQUAD_PROFILE.command). In a Gambits-only install that global is
-- absent (sq_profile.lua is an empty placeholder), so nothing answered and the tab said "Asking the server..." for ever.
-- This file provides ONLY that one verb: no behavior, tick or spawn hooks, so how the mates play is unchanged.
-- The numbers come from gown_matesheet.lua. A real profile layer, when installed, is left alone.
-----------------------------------
local function load_view()
    local ok, v = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_matesheet')
    if ok and type(v) == 'table' and type(v.command) == 'function' then return v end
    return nil
end

local M = {}

-- INSTANT LOADING: server and game run on one machine, so each mate's whole gear answer (the sheet and every slot's picker,
-- the same `gv|` lines the chat would carry) is also written to a file the Gear tab reads the moment it opens.
M.DIR = '../Ashita/config/addons/GambitsRevamped/gear/'
local JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }

-- the stats the swaps are made for go in each piece's data too, so the Gear tab can preview them
M.EXTRA = { 'FASTCAST', 'CURE_POTENCY', 'MACC', 'MATT', 'ENHANCE', 'ENFEEBLE', 'SINGING', 'STRING', 'WIND', 'ALL_SONGS_EFFECT', 'BALLAD_EFFECT',
    'MARCH_EFFECT', 'MINUET_EFFECT', 'MADRIGAL_EFFECT', 'MINNE_EFFECT', 'PAEON_EFFECT', 'REQUIEM_EFFECT', 'THRENODY_EFFECT', 'MAMBO_EFFECT', 'LULLABY_EFFECT',
    'ETUDE_EFFECT', 'FINALE_EFFECT', 'CAROL_EFFECT', 'MAZURKA_EFFECT', 'ELEGY_EFFECT', 'PRELUDE_EFFECT', 'HYMNUS_EFFECT', 'VIRELAI_EFFECT', 'SCHERZO_EFFECT',
    'MAXIMUM_SONGS_BONUS', 'MDEF', 'MEVA', 'SUBTLE_BLOW', 'PARRY', 'MPHEAL', 'CONSERVE_MP', 'SNAPSHOT', 'COUNTER', 'SONG_DURATION_BONUS', 'SONG_SPELLCASTING_TIME', 'WSACC',
    'CRITHITRATE', 'STORETP', 'DOUBLE_ATTACK', 'TRIPLE_ATTACK', 'HASTE_GEAR', 'ENMITY', 'REFRESH', 'REGEN' }
function M.track(view)
    local x = rawget(_G, 'xi')
    if not view or type(view.TRACK) ~= 'table' or type(x) ~= 'table' or not x.mod then return end
    local seen = {}
    for _, id in ipairs(view.TRACK) do seen[id] = true end
    for _, name in ipairs(M.EXTRA) do
        local id = x.mod[name]
        if id and not seen[id] then view.TRACK[#view.TRACK + 1] = id seen[id] = true end
    end
end

-- the gear view module itself, for the shared bag layer (gown_bag.lua)
function M.view_module()
    M.view = M.view or load_view()
    return M.view
end

function M.path(mate) return M.DIR .. 'gear_live_' .. tostring(mate.name):gsub('[^%w]', '_') .. '.txt' end

function M.snapshot(player, squad, mate, summonedMate, jobNames)
    local view = M.view or load_view()
    M.view = view
    M.track(view)
    if view == nil or type(view.view) ~= 'function' or type(view.picker) ~= 'function' then return false end
    local lines = {}
    local env = { say = function(text) lines[#lines + 1] = tostring(text):gsub('^squadpanel:', '') end,
        summonedMate = summonedMate, jobNames = jobNames or JOBS }
    local ok = pcall(function()
        view.view(env, player, squad, mate, 'open')
        for e = 0, 15 do view.picker(env, player, mate, e, '') end
    end)
    if not ok or #lines == 0 then return false end
    local f = io.open(M.path(mate), 'wb')
    if not f then return false end
    f:write(table.concat(lines, '\n'), '\n')
    f:close()
    return true
end

-- a mate was called: write her file a few seconds later, when her gear and level are on her
-- ONLY for a mate Gambits runs (Active): a stock mate, or one who is stopped or not activated, gets no file, no listeners
-- and no swaps. A server without the swap module has no Active test, so nothing is written for anyone.
local function mayAct(mob)
    local ok, swap = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_swap')
    return ok and type(swap) == 'table' and type(swap.active) == 'function' and swap.enabled() and swap.active(mob)
end

function M.onSpawn(mob)
    local player = mob and mob.getMaster and mob:getMaster() or nil
    if player == nil or type(rawget(_G, 'GetSquad')) ~= 'function' then return end
    if not mayAct(mob) then return end
    local id = mob:getLocalVar('SQUAD_ID')
    player:timer(3000, function(p)
        pcall(function()
            if not mayAct(mob) then return end      -- she was stopped or dismissed in the three seconds
            local squad = GetSquad(p:getID()) or {}
            for _, mate in ipairs(squad) do
                if mate.id == id then
                    M.snapshot(p, squad, mate, function(_, wanted) if wanted == id then return mob end return nil end)
                    -- gear swaps for what she casts and uses (gown_swap.lua)
                    local okS, swap = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_swap')
                    if okS and type(swap) == 'table' then swap.attach(mob, p, mate) end
                end
            end
        end)
    end)
end

-- a mate Gambits runs never reaches the Squads spawn hook (Squads leaves her early), so Gambits calls this on its tick:
-- once per called mate it writes her gear file and hooks her gear swaps
function M.ensure(mob)
    if mob:getLocalVar('GOWN_GEARV') == 1 then return end
    if not mayAct(mob) then return end      -- not marked: she is looked at again on the tick that follows her Activate
    mob:setLocalVar('GOWN_GEARV', 1)
    M.onSpawn(mob)
end

-- your own character's numbers for the Gear tab: the same sum the mates get, with the worn gear as the bonus
function M.mine(view, player, say)
    local live = view.read_live(player)
    local outfit = {}
    for e = 0, 15 do
        local ok, id = pcall(function() return player:getEquipID(e) end)
        if ok and type(id) == 'number' and id > 0 then outfit[e] = id end
    end
    local gear = view.sum(outfit)
    for _, r in ipairs(view.compute(live, gear, gear)) do
        say(string.format('gv|me|st|%s|%s|%d', r.key, r.base ~= nil and tostring(math.floor(r.base)) or '-', math.floor(r.bonus or 0)))
    end
    say('gv|me|end')
end

function M.command(player, squad, action, a1, a2, a3, a4, a5, ctx)
    if action ~= 'profile' or a2 == nil or tostring(a2):lower() ~= 'gv' then return false end
    ctx = ctx or {}
    local rawsay = ctx.say or function() end
    -- the answers are machine lines: tagged so the add-on reads them and hides them (without the tag they flood the chat
    -- and the Gear tab never hears them)
    local function say(text)
        text = tostring(text)
        if text:sub(1, 3) == 'gv|' then text = 'squadpanel:' .. text end
        rawsay(player, text)
    end
    local view = M.view or load_view()
    M.view = view
    if view == nil then say('The gear view is not installed.') return true end
    if tostring(a1):lower() == 'me' then
        pcall(M.mine, view, player, say)
        return true
    end
    local slot = tonumber(a1)
    local mate = slot and ctx.findMate and ctx.findMate(squad, slot) or nil
    if mate == nil then say(string.format('You have no squad mate in slot %s.', tostring(a1))) return true end
    local env = { say = say, dev = ctx.dev, summonedMate = ctx.summonedMate, jobNames = ctx.jobNames }
    view.command(env, player, squad, mate, a3, a4, a5)
    -- keep the file current after anything that was asked or changed (apply, open)
    local verb = a3 ~= nil and tostring(a3):lower() or 'open'
    if verb == 'open' or verb == 'apply' then pcall(M.snapshot, player, squad, mate, ctx.summonedMate, ctx.jobNames) end
    return true
end

local current = rawget(_G, 'SQUAD_PROFILE')
if type(current) ~= 'table' or type(current.command) ~= 'function' or current.GAMBITS_GEARVIEW then
    SQUAD_PROFILE = { GAMBITS_GEARVIEW = true, command = M.command, onSpawn = M.onSpawn }
end

return M
