-----------------------------------
-- Squad Mates (v1.15): !squad command   (1.7: level sync; 1.8: rest together; 1.9: adventure journal events for squad chat; 1.10: BST Courier Carrie pets; 1.11: pet skill lists + DRG support magic; 1.12: SMN coverage + pet support skills target the mate; 1.13: per-mate on/off switches for melee, ranged, abilities and spells, and melee-off holds the back line; 1.14: !squad sheet, the stats-and-gear sheet behind the panel's Sheet window; 1.15: exp line on the sheet)
--
-- Persistent, customizable Trust-style party members. Each squad mate has its own level and exp for
-- every job, like a real character. Needs modules/custom/cpp/squad.cpp.
-- Squad mates do not go through xi.trust.canCast, so the usual Trust zone/battlefield limits do not apply.
-----------------------------------
require('modules/module_utils')

-- (2026-11-19, from Jon Tanta's Squad Update) the server's Lua print goes through a format string, so a "{" or "}" in a message threw
-- "Encountered logging exception: argument not found" (hundreds of times a session, hiding real errors). Braces are dropped; the rest
-- prints as before. Global, so every module's print is covered.
if SQUAD_PRINT_RAW == nil then
    SQUAD_PRINT_RAW = print
    print = function(...)
        local n, parts = select('#', ...), {}
        for i = 1, n do
            parts[i] = tostring((select(i, ...)))
        end

        SQUAD_PRINT_RAW((table.concat(parts, '\t'):gsub('[{}]', '')))
    end
end
-----------------------------------

-- (2026-11-26, the user) 7 mates to keep, was 6. Only how many you can own: the party still holds 6 (MAX_ACTIVE below).
-- The launcher's New mate uses the same number (MAX_SLOTS in launcher_squad.py): change both together.
local MAX_SLOTS = 9         -- squad mates you can keep (2026-11-29: 9, was 7; Dugahst)
local MAX_ACTIVE = 5        -- a party holds 6 including you
local MAX_LEVEL = 75        -- 75-era server
local SUB_UNLOCK_LEVEL = 18 -- sub job unlocks at main level 18, like retail
local REQUIRE_UNLOCK = true -- gear must be given to the squad once (!squad give) before any mate can wear it

-- Jobs available on this server (the 15 base jobs and the three Treasures of Aht Urhgan jobs)
local jobIds =
{
    WAR = 1, MNK = 2, WHM = 3, BLM = 4, RDM = 5, THF = 6, PLD = 7, DRK = 8,
    BST = 9, BRD = 10, RNG = 11, SAM = 12, NIN = 13, DRG = 14, SMN = 15,
    BLU = 16, COR = 17, PUP = 18, -- v1.17 (Treasures of Aht Urhgan jobs; your character must have unlocked them)
}

local jobNames = {}
for name, id in pairs(jobIds) do
    jobNames[id] = name
end

-- Spoken job names, for the lines that can say what a mate is on ("Ready as {job}").
local jobTitles =
{
    [1] = 'Warrior', [2] = 'Monk', [3] = 'White Mage', [4] = 'Black Mage', [5] = 'Red Mage',
    [6] = 'Thief', [7] = 'Paladin', [8] = 'Dark Knight', [9] = 'Beastmaster', [10] = 'Bard',
    [11] = 'Ranger', [12] = 'Samurai', [13] = 'Ninja', [14] = 'Dragoon', [15] = 'Summoner',
    [16] = 'Blue Mage', [17] = 'Corsair', [18] = 'Puppetmaster',
}

local raceIds =
{
    humem = 1, humef = 2, elvm = 3, elvf = 4, tarum = 5, taruf = 6, mithra = 7, galka = 8,
}

local raceNames = { 'Hume M', 'Hume F', 'Elvaan M', 'Elvaan F', 'Tarutaru M', 'Tarutaru F', 'Mithra', 'Galka' }

-- Equipment slot indexes, same numbering the game uses
local equipSlots =
{
    main = 0, sub = 1, range = 2, ranged = 2, ammo = 3, head = 4, body = 5, hands = 6, legs = 7, feet = 8,
    neck = 9, waist = 10, ear1 = 11, ear2 = 12, ring1 = 13, ring2 = 14, back = 15,
}

local equipSlotNames = { [0] = 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }

-- True if bit n of mask is set (items store allowed jobs and slots as bit masks)
local function hasBit(mask, n)
    return math.floor(mask / (2 ^ n)) % 2 == 1
end

-- Roles and modes of squad mates (v1.5, described under "Roles and modes" further down). Stored on the player as SQUAD_AI_<mate id> = role * 10 + mode.
-- They are defined here, above the !squad command, because a Lua name can only be used below the line that declares it.
local ROLES = { 'auto', 'tank', 'damage', 'healer', 'support' }
local MODES = { 'balanced', 'aggressive', 'conserve' }

local function decodeBehavior(code)
    code = tonumber(code) or 0
    return ROLES[math.floor(code / 10) + 1] or 'auto', MODES[code % 10 + 1] or 'balanced'
end

-- On/off switches per mate (v1.13, the idea borrowed from the TitanXI Gambits window): which kinds of action a mate may use
-- at all, whatever its role says. Stored on the player as SQUAD_SW_<mate id> = mask + 1, so a stored 0 means "never set" (all on)
-- and a stored 1 means every switch is off.
local SWITCHES = { 'melee', 'ranged', 'ja', 'magic' }
local SW_BIT    = { melee = 0, ranged = 1, ja = 2, magic = 3 }
local SW_ALL    = 15

local function withBit(mask, n, on)
    local value = 2 ^ n
    local has   = math.floor(mask / value) % 2 == 1
    if on and not has then
        return mask + value
    elseif not on and has then
        return mask - value
    end

    return mask
end

local function switchesOf(player, mateId)
    local raw = tonumber(player:getCharVar('SQUAD_SW_' .. mateId)) or 0
    if raw <= 0 then
        return SW_ALL
    end

    return raw - 1
end

local function switchSummary(mask)
    local parts = {}
    for _, name in ipairs(SWITCHES) do
        parts[#parts + 1] = name .. ' ' .. (hasBit(mask, SW_BIT[name]) and 'on' or 'off')
    end

    return table.concat(parts, ', ')
end

-- (2026-11-30, the owner) the switches that count for a mate: under a Rule Set only "all off" (the pause) counts; the single
-- switches are ignored there (the set decides). Global: squad.lua is at Lua's limit of local upvalues in places.
SQUAD_SWITCHES = SQUAD_SWITCHES or {}
function SQUAD_SWITCHES.effective(mask, underRuleSet)
    if underRuleSet and mask ~= 0 then
        return SW_ALL
    end

    return mask
end

-- the note for the switch commands when a set is live: nil when nothing is ignored
function SQUAD_SWITCHES.note(mask, underRuleSet)
    if underRuleSet and mask ~= 0 and mask ~= SW_ALL then
        return 'Its Rule Set decides what it does: the single switches are ignored while the set is used (all off still pauses it).'
    end

    return nil
end

local commandObj = {}

commandObj.cmdprops =
{
    permission = 0,
    parameters = 'ssssssssss', -- (2026-11-21) action + 9 words: item names of several words (Light Crossbow +1) plus an equip slot
}

local function say(player, msg)
    player:printToPlayer(msg)
end

-- Dialogue lives in squad_dialogue.lua so you can edit what your squad mates say
local dialogueLoaded, dialogue = pcall(require, 'modules/custom/lua/squad_dialogue')
if not dialogueLoaded or type(dialogue) ~= 'table' then
    print('[squad] could not load squad_dialogue.lua - squad mates will stay quiet')
    dialogue = { voices = {}, voiceOrder = {}, voiceByName = {}, wsShoutChance = 0 }
end

-- More lines from the dialogue pack (squad_pack.lua): variety on call and knock-out, camp acknowledgements, and fight
-- and idle talk while the squad chat AI is quiet. (A field of xi.squad: this file is close to Lua's 200-local limit.)
xi = xi or {}
xi.squad = xi.squad or {}
xi.squad.MAX_ACTIVE = MAX_ACTIVE -- (Call all reads it here: its function is at Lua's 60-upvalue limit)
xi.squad.MAX_SLOTS = MAX_SLOTS   -- (2026-11-29) read by hardcore.lua: a random squad fills every free slot
do
    local okPack, pack = pcall(require, 'modules/custom/lua/squad_pack')
    if okPack and type(pack) == 'table' then
        xi.squad.pack = pack
    else
        xi.squad.pack = false
        print('[squad] pack lines are off: squad_pack.lua could not be loaded: ' .. tostring(pack))
    end
end

-- Used when a voice has no lines for an event (for example an older, edited squad_dialogue.lua)
local fallbackLines =
{
    eat = { 'Time for a bite: {food}.', 'Hold on, I am having some {food}.', 'Let me grab a {food} first.' },
    spellcast = { 'On it: {spell}!', '{spell}, coming up.', 'Casting {spell}.' },
    spellunknown = { 'I have not learned {spell}.', 'I do not know {spell} yet.', '{spell}? That is beyond me for now.' },
    spellnotready = { 'I cannot cast {spell} right now (not enough MP, or it is still recasting).', 'Not ready for {spell} yet.' },
    spellnotarget = { 'There is nothing to cast {spell} on.', 'I need a target for {spell}.' },
    spellbusy = { 'Give me a moment, I am busy.', 'Hold on, I cannot cast that this second.' },
    -- (2026-11-28) the target does not take it (squad.cpp "refused"); spellraisewaiting: a Raise is already waiting on them
    spellrefused = { '{spell} will not take on that target right now.', 'I cannot get {spell} onto them right now.' },
    spellraisewaiting = { 'They already have a Raise waiting, they have to take that one first.', 'Someone already offered them a Raise.' },
    spellrefusedtarget = { 'I cannot target them with {spell}.', '{spell} cannot be aimed at them.' },
    spellrefusedreach = { 'They are too far away for {spell}.' },
    spellrefusedscript = { '{spell} will not work on them right now (the spell itself refuses).' },
    abilitycast = { '{ability}!', 'Using {ability}!', '{ability}, here we go!' },
    abilityunknown = { '{ability} is not one of my abilities.', 'I cannot use {ability} as a {job}.' },
    abilitynotready = { '{ability} is not ready yet, it is still recharging.', 'I already used {ability}. Give it time.' },
    abilitynotarget = { 'I need an enemy for {ability}.', 'Pick a target first for {ability}.' },
    abilitybusy = { 'I could not get {ability} off, try again in a moment.' },
}

-- 'cure_iv' -> 'Cure IV'
local function prettySpellName(name)
    local text = string.gsub(name, '_', ' ')
    text = string.gsub(text, '(%a)([%w\']*)', function(first, rest)
        local word = first .. rest
        if string.match(word, '^[ivxIVX]+$') then
            return string.upper(word)
        end

        return string.upper(first) .. rest
    end)

    return text
end

-- A mate's voice is chosen from their name (or voiceByName in squad_dialogue.lua), so it never changes
local function voiceFor(name)
    local chosen = dialogue.voiceByName[name]
    if chosen ~= nil and dialogue.voices[chosen] ~= nil then
        return chosen
    end

    if #dialogue.voiceOrder == 0 then
        return nil
    end

    local sum = 0
    for i = 1, #name do
        sum = sum + string.byte(name, i)
    end

    return dialogue.voiceOrder[(sum % #dialogue.voiceOrder) + 1]
end

-- (2026-11-29, yuzz: co-op guests see the host talking to the squad but never the squad's answers) a squad line said
-- in party chat goes to the other real players in your party too (co-op guests, the dualbox character); bots are left
-- out. Global: squad.lua is at the 200-local limit.
function squadPartyEcho(player, text, channel, name)
    if channel ~= 4 then
        return
    end

    pcall(function()
        for _, member in pairs(player:getParty() or {}) do
            if member:getObjType() == xi.objType.PC and member:getID() ~= player:getID() and
                member:getCharVar('[Bot]Started') == 0 and not (BotIsBot ~= nil and BotIsBot(member:getID())) then
                member:printToPlayer(text, channel, name)
            end
        end
    end)
end

-- Makes a squad mate say a line for this event in your party chat. The mate's own lines (edited in the launcher's
-- Squad tab) come first; otherwise the lines of their voice are used. vars fills in {item}, {level}, {zone}, {job}, ...
local function speak(player, name, event, vars)
    local voiceName = voiceFor(name)
    local text

    -- pickLine also remembers the last few lines of each kind, so two mates never say the same line together.
    if type(dialogue.pickLine) == 'function' then
        text = dialogue.pickLine(name, event, voiceName)
    end

    if text == nil then
        local voice = dialogue.voices[voiceName or '']
        local lines = voice and voice[event]
        if lines == nil or #lines == 0 then
            lines = fallbackLines[event]
        end

        if lines == nil or #lines == 0 then
            return
        end

        text = lines[math.random(#lines)]
    end

    local values = vars or {}
    values.name = name
    values.master = player:getName()
    values.zone = values.zone or player:getZoneName()

    text = string.gsub(text, '{(%w+)}', function(key)
        return tostring(values[key] or '')
    end)

    player:printToPlayer(text, 4, name) -- shows in party chat as if the mate said it
    squadPartyEcho(player, text, 4, name)
end

-- Same, from the squad mate's own entity (looks the player up by the id saved at spawn when needed)
local function speakFromMob(mob, event, vars)
    local master = mob:getMaster()
    if master == nil then
        master = GetPlayerByID(mob:getLocalVar('MASTER_ID'))
    end

    if master ~= nil then
        speak(master, mob:getPacketName(), event, vars)
    end
end

local jobList = 'WAR MNK WHM BLM RDM THF PLD DRK BST BRD RNG SAM NIN DRG SMN BLU COR PUP'

local function usage(player)
    say(player, '!squad - list your squad mates')
    say(player, '!squad new <name> <job> [level]   e.g. !squad new Bob WAR 10   (a new mate starts at up to level 12, not above yours)')
    say(player, '!squad job <slot> <job>   |   !squad sub <slot> <job or none>')
    say(player, '!squad levels <slot>   - their job levels (mates level up by fighting with you)')
    say(player, '!squad look <slot> <race> <face 1-16>   races: humem humef elvm elvf tarum taruf mithra galka (once: the look is for good)')
    say(player, '!squad size <slot> small | medium | large   (once: the size is for good)')
    say(player, '!squad random on | off   - Randomized characters: your mates roll their own looks and jobs (off by default); !squad random alone lists each mate\'s jobs')
    say(player, '!squad ws <slot> chain | <TP 1000-3000> [weapon_skill | best]   - when and which weapon skill a mate uses')
    say(player, '!squad range <slot> melee | close | near | mid | long | far | auto   - how far a mate stands from the monster (6 / 10 / 15 / 18 / 20 yalms)')
    say(player, '!squad give <item name or id>   - give an item to your squad once; every mate can then wear it')
    say(player, '   item names as the game shows them, any capitals, spaces or underscores: Light Crossbow +1, light_crossbow_+1, or the id 17228')
    say(player, '!squad unlocked   - show what your squad has been given')
    say(player, '!squad equip <slot> <item name or id> [equip slot]   |   !squad unequip <slot> <equip slot or all>')
    say(player, '!squad lockstyle <slot> <item> [equip slot] | set | off [equip slot]   - how a mate looks, whatever it wears')
    say(player, '!squad cipher [mate] [name | off]   - a mate looks like a story character of its own race; trade a Cipher to a mate to unlock one')
    say(player, '!squad gear <slot>   (gear is saved per job; equip slots: head body hands legs feet main sub range ammo neck waist ear1 ear2 ring1 ring2 back)')
    say(player, '!squad rename <slot> <name>   |   !squad delete <slot>')
    say(player, '!squad call [slot or all]   |   !squad dismiss [slot]   |   !squad food   (what they have eaten)')
    say(player, '!squad ls   |   !squad ls <slot | all> on | off   - put squad mates on your linkshell: they talk there, out with you or not')
    say(player, '!squad food <slot>   - choose what that mate eats (a food is unlocked once, for its auction house price)   |   !squad food <slot> auto')
    say(player, '!squad ai   |   !squad role <slot> <auto|tank|damage|healer|support>   |   !squad mode <slot> <balanced|aggressive|conserve>')
    say(player, '!squad engage first | normal   - mates join as soon as you engage (the default), or after your first swing (retail)')
    say(player, '!squad fighton on | off   - mates keep fighting monsters on your party without your weapon drawn (off by default)')
    say(player, '!squad attack   - your squad attacks the monster you have targeted, without you drawing your weapon (also while you rest)   |   !squad stop')
    say(player, '!squad sync <name> | off   - Level Sync to a player, bot or squad mate in your party (party menu works too)')
    say(player, '!squad autoequip on | off   - mates wear the best gear you gave the squad (picked again at each call); with "Squad gets all gear" on, the best their jobs can wear')
    say(player, '!squad autoequip now [slot]   - put the best gear on once, right now, and keep choosing by hand')
    say(player, '!squad gearlock <slot> [<equip slot> | all] [on | off]   - slots auto-equip leaves alone (per job); a piece chosen by hand there keeps auto-equip on')
    say(player, '!squad weapon <slot> main <type> | sub <type>   - the kind of weapon auto-equip uses (per job): it picks the best of that kind')
    say(player, '!squad spells [locked]   - spells your squad learned from scrolls (when the launcher option is on; trade scrolls to a mate); locked = the ones still missing')
    say(player, '!squad juice   - the juices each mate carries (trade juices to a mate: it drinks one when its MP runs low)')
    say(player, '!squad meds    - the medicines each mate carries (trade Echo Drops, Antidotes, Eye Drops, Holy Water, Remedies: used when the healers cannot cure it in time)')
    say(player, '!squad delay <slot> <0-10>   - seconds a mate waits before joining a fight (let the tank get hate first; mages: 3 unless you choose)')
    say(player, '!squad blu <slot> [set | unset <spell>] | clear | auto | save | load <name> | builds   - a Blue Mage mate\'s set blue magic (automatic until you pick)')
    say(player, '!squad follow close | normal | far   - how closely your mates follow you')
    say(player, '!squad town on | off   - on (the default): mates wait outside towns and rejoin you when you leave, no call timer')
    say(player, '!squad mount ride | wait - ride (the default): mates ride along on chocobos; wait: they wait and come back when you get off')
    say(player, '!squad idle on | off   - on (the default): while you stand still out of a fight, mates do an emote now and then and may sit down')
    say(player, '!squad order <slots, e.g. 3,1,2,4,5>   - who "call all" brings out first (and party order)   |   !squad order reset')
    say(player, '!squad camp rest on | off   - mates sit and rest at camp while the pull is out')
    say(player, '!squad camp wait on | off   - on: the puller waits while you rest or are low on MP (off, the default: it keeps pulling)')
    say(player, '!squad camp levels <low> <high> | reset   - monster levels the puller goes for, against yours (e.g. -10 0)')
    say(player, '!squad sw <slot> <melee|ranged|ja|magic|all> <on|off>   - stop one kind of action, e.g. stop a healer from meleeing')
    say(player, '!squad lore <slot>   - write (or rewrite) that mate\'s backstory')
    say(player, '!squad chat [on|off|test]   - in-character party chat with your mates')
    say(player, 'Party chat: /p !note <text>   - add a memory to their adventure journal')
    say(player, '!startergear   - basic level 1 gear for you and every squad mate   (!startergear me | !startergear squad)')
    say(player, 'Jobs: ' .. jobList)
end

local function parseJob(text)
    if text == nil then
        return nil
    end

    return jobIds[string.upper(text)]
end

-- Food: squad mates eat free, modest food once they are level 11 or higher (see squad_food.lua)
local foodLoaded, food = pcall(require, 'modules/custom/lua/squad_food')
if not foodLoaded or type(food) ~= 'table' then
    print('[squad] could not load squad_food.lua - squad mates will not eat')
    food = { enabled = false }
end

-- (2026-11-22, Altair) a mate can be told what to eat: !squad food <slot> (squad_meals.lua)
local mealsLoaded, meals = pcall(require, 'modules/custom/lua/squad_meals')
if not mealsLoaded or type(meals) ~= 'table' then
    print('[squad] could not load squad_meals.lua - squad mates pick their own food')
    meals = nil
end

food.meals = meals -- (the command function below is at LuaJIT's limit of 60 outside names: it reaches this one through food)

do -- (2026-11-23, Frost, Syfin) squad mates drink the juices you trade them (squad_juice.lua); reached as xi.squad.juice
    local okJuice, juiceModule = pcall(require, 'modules/custom/lua/squad_juice')
    xi = xi or {}
    xi.squad = xi.squad or {}
    xi.squad.juice = okJuice and type(juiceModule) == 'table' and juiceModule or nil
    if not xi.squad.juice then
        print('[squad] could not load squad_juice.lua: ' .. tostring(juiceModule))
    end

    -- (2026-11-25, Rysan) and the medicines you trade them, when the healers cannot cure them in time (squad_meds.lua)
    local okMeds, medsModule = pcall(require, 'modules/custom/lua/squad_meds')
    xi.squad.meds = okMeds and type(medsModule) == 'table' and medsModule or nil
    if not xi.squad.meds then
        print('[squad] could not load squad_meds.lua: ' .. tostring(medsModule))
    end

    -- (2026-12-03) squad bags, level 3 of the launcher's choice for the whole world: mates use only what is in their own
    -- bags (squad_bags.lua).
    -- Reached as xi.squad.bags everywhere (a global path: this file is at Lua's limits for locals and outside names).
    -- A module that does not load is stored as false, not left nil (a table with a default __index, as the test
    -- stand-ins use, would otherwise hand back its default for the missing field).
    xi.squad.bagGear = false
    local okBags, bagsModule = pcall(require, 'modules/custom/lua/squad_bags')
    xi.squad.bags = okBags and type(bagsModule) == 'table' and bagsModule or false
    if not xi.squad.bags then
        print('[squad] could not load squad_bags.lua: ' .. tostring(bagsModule))
    end

    -- (2026-12-03, step 2) level 3: gear only out of the mate's own bag (squad_bag_gear.lua). Reached as xi.squad.bagGear.
    -- Its install wraps GetSquad / SetSquadEquip, which hand out and save the level-3 outfit at level 3 only.
    if xi.squad.bags then
        local okGear, gearModule = pcall(require, 'modules/custom/lua/squad_bag_gear')
        xi.squad.bagGear = okGear and type(gearModule) == 'table' and gearModule or false
        if xi.squad.bagGear then
            pcall(xi.squad.bagGear.install)
        else
            print('[squad] could not load squad_bag_gear.lua: ' .. tostring(gearModule))
        end
    end
end

-- (2026-12-03, step 4) jugs, pet food, ninja tools and Quick Draw cards out of the mates' bags at level 3
do
    local okItems, itemsModule = pcall(require, 'modules/custom/lua/squad_bag_items')
    xi.squad.bagItems = okItems and type(itemsModule) == 'table' and itemsModule or false
    if not okItems then
        print('[squad] could not load squad_bag_items.lua: ' .. tostring(itemsModule))
    end

    -- (2026-12-05, the owner) mates keep their effects, meal and pet through a zone change and a re-call (squad_buffs.lua)
    local okBuffs, buffsModule = pcall(require, 'modules/custom/lua/squad_buffs')
    xi.squad.buffs = okBuffs and type(buffsModule) == 'table' and buffsModule or false
    if not okBuffs then
        print('[squad] could not load squad_buffs.lua: ' .. tostring(buffsModule))
    end

    -- (2026-12-04, step 6b, D23) level 3: copies of one-time quest rewards bought into a mate's bag (squad_rewards.lua)
    local okRewards, rewardsModule = pcall(require, 'modules/custom/lua/squad_rewards')
    xi.squad.rewards = okRewards and type(rewardsModule) == 'table' and rewardsModule or false
    if not okRewards then
        print('[squad] could not load squad_rewards.lua: ' .. tostring(rewardsModule))
    end
end

-- the map server (battleutils::HasNinjaTool) after a level-3 mate used `n` of an item it had copied from its bag
xi.squad.onBagItemUsed = function(trust, itemId, n)
    if xi.squad.bagItems then
        local ok, err = pcall(xi.squad.bagItems.spent, trust, itemId, n)
        if not ok then
            print('[squad] squad bags: item not taken from the bag: ' .. tostring(err))
        end
    end
end

-- (2026-12-03, step 3) the map server (battleutils::SquadSpendAmmo) after a level-3 mate fired `spent` shots
xi.squad.onAmmoUsed = function(trust, ammoId, spent, left)
    if xi.squad.bagGear then
        local ok, err = pcall(xi.squad.bagGear.onAmmoUsed, trust, ammoId, spent, left)
        if not ok then
            print('[squad] squad bags: ammunition not taken from the bag: ' .. tostring(err))
        end
    end
end

local function chooseFood(job, level)
    local role = food.roleByJob and food.roleByJob[job]
    if role == nil then
        return nil
    end

    for _, tier in ipairs(food.tiers or {}) do
        if level >= tier.from and level <= tier.to then
            return food.foods[tier.foods[role]]
        end
    end

    return nil
end

local function changeFoodMods(mob, meal, sign)
    for _, entry in ipairs(meal.mods) do
        local modId = xi.mod[entry[1]]
        if modId == nil then
            print(string.format('[squad] unknown stat %s in %s - skipped', entry[1], meal.name))
        elseif sign > 0 then
            mob:addMod(modId, entry[2])
        else
            mob:delMod(modId, entry[2])
        end
    end
end

-- Pets: a dragoon calls a wyvern, a summoner calls Carbuncle, and a beastmaster calls Courier Carrie
-- when a fight starts, and sends the pet at the enemy. The beastmaster pet is a free squad jug, not a jug item;
-- charm and the other avatars are not supported yet. Set ENABLE_PETS to false to turn this off.
local ENABLE_PETS = true
local PET_RESUMMON_SECONDS = 120 -- a pet that dies is called again after this long

local petByJob =
{
    [jobIds.DRG] = 48, -- wyvern
    [jobIds.SMN] = 8,  -- Carbuncle
    [jobIds.BST] = 24, -- Courier Carrie (the classic starter jug pet)
}

-- (in a do-block: this file is close to Lua's limit of 200 local variables at file level, so the new names
--  below must not be added to it)
local petTick
do
    -- v1.16: which pet, by level (modules/custom/lua/pets_data.lua). A Beastmaster gets the jug pet of its level
    -- instead of always Courier Carrie; a Summoner gets Carbuncle until 10, then one of the avatars (kept for as long
    -- as the mate is out), and its avatar uses a Blood Pact: Rage about once a minute, paid for with the mate's MP.
    -- Carbuncle also uses Healing Ruby on you under half health. A Beastmaster tends a pet under half health every
    -- 90 seconds (what Reward does). Without pets_data.lua everything is as before.
    local okPetsData, petsData = pcall(require, 'modules/custom/lua/pets_data')
    if not okPetsData or type(petsData) ~= 'table' then
        print('[squad] pets_data.lua could not be loaded, pets stay as before: ' .. tostring(petsData))
        petsData = nil
    end

    local BLOOD_PACT_SECONDS = 60
    local TEND_SECONDS       = 90

    -- (2026-11-24) the full Summoner: avatar choice, Ward pacts, Astral Flow, party chat orders (squad_summoner.lua)
    local okSmn, smn = pcall(require, 'modules/custom/lua/squad_summoner')
    if not okSmn or type(smn) ~= 'table' then
        print('[squad] squad_summoner.lua could not be loaded, Summoners stay as before: ' .. tostring(smn))
        smn = nil
    end
    xi.squad.summoner = smn

    -- (spells from scrolls on) has(name): you have the pact with that avatar; nil = every avatar its level allows
    xi.squad.avatarHas = function(master)
        if master == nil or not squadScrollsOn(master) or not (xi.magic and type(xi.magic.spell) == 'table') then
            return nil
        end

        return function(name)
            local sid = xi.magic.spell[name]
            return sid ~= nil and master:hasSpell(sid)
        end
    end

    local function squadPetId(mob)
        local job = mob:getMainJob()
        local fixed = petByJob[job]
        if fixed == nil or not petsData or job == jobIds.DRG then
            return fixed
        end

        -- (chosen once per summoned mate; pet ids here are never 0)
        local chosen = mob:getLocalVar('SQUAD_PET_PICK')
        if chosen == 0 then
            local lvl = mob:getMainLvl()
            local okPick, picked = pcall(function()
                if job == jobIds.SMN then
                    -- (spells from scrolls on) a squad Summoner has the avatars you have pacts with: you win them in
                    -- the avatar fights, and the whole squad shares them. Off: every avatar for its level.
                    local master = mob:getMaster()
                    if smn and master then
                        local mine = smn.pickId(mob, master, lvl, xi.squad.avatarHas(master))
                        if mine then
                            return mine -- (your choice: !squad avatar / party chat)
                        end
                    end

                    if squadScrollsOn(master) and master and xi.magic and type(xi.magic.spell) == 'table' then
                        return petsData.avatarFor(lvl, function(name)
                            local sid = xi.magic.spell[name]
                            return sid ~= nil and master:hasSpell(sid)
                        end)
                    end

                    return petsData.avatarFor(lvl)
                end

                return petsData.jugFor(lvl)
            end)
            chosen = (okPick and picked and picked ~= 0) and picked or fixed
            mob:setLocalVar('SQUAD_PET_PICK', chosen)
        end

        return chosen
    end

    -- (F13, 2026-11-25) a squad Summoner out of combat: resting, release between pulls, support out of combat
    xi.squad.summonerIdle = function(mob, owner)
        if ENABLE_PETS and smn and type(smn.idleTick) == 'function' and mob:getMainJob() == jobIds.SMN then
            local okI, errI = pcall(smn.idleTick, mob, owner, GetSystemTime(), xi.squad.avatarHas(owner), squadPetId)
            if not okI then
                print('[squad] summoner idle tick failed: ' .. tostring(errI))
            end
        end
    end

    petTick = function(mob)
        if not ENABLE_PETS then
            return
        end

        -- (F13) a squad Summoner: squad_summoner.lua decides everything (paid summons, switches, pacts, normal attacks)
        if smn and type(smn.combatTick) == 'function' and mob:getMainJob() == jobIds.SMN then
            local master = mob:getMaster()
            local okC, errC = pcall(smn.combatTick, mob, master, mob:getTarget(), GetSystemTime(), xi.squad.avatarHas(master), squadPetId)
            if not okC then
                print('[squad] summoner tick failed: ' .. tostring(errC))
            end

            return
        end

        local petId = squadPetId(mob)
        if petId == nil then
            return
        end

        local now = GetSystemTime()
        if not SquadHasPet(mob) and now >= mob:getLocalVar('SQUAD_PET_NEXT') then
            mob:setLocalVar('SQUAD_PET_NEXT', now + PET_RESUMMON_SECONDS)
            -- (2026-12-03, step 4) level 3: a Beastmaster's pet comes out of a jug in its bag (the best its level
            -- allows), one jug per pet; without one it has no pet (squad_bag_items.lua)
            local spawnId = petId
            local bagItems = xi.squad.bagItems
            if bagItems and bagItems.on(mob) and mob:getMainJob() == jobIds.BST then
                local jug, jugPet = bagItems.jugFor(mob, mob:getMainLvl())
                local freePet = mob:getLocalVar('SQUAD_PET_FREE')
                if freePet ~= 0 then
                    -- (2026-12-05) the pet it had out before a zone change or re-call comes back with it, without a new
                    -- jug, as a player's jug pet follows through a zone (squad_buffs.lua); only once
                    mob:setLocalVar('SQUAD_PET_FREE', 0)
                    spawnId = freePet
                elseif jug and bagItems.take(mob, jug, 1) then
                    spawnId = jugPet
                else
                    spawnId = nil
                    bagItems.tellOnce(mob, 'jug', string.format('%s has no jug pet for its level in its bag, so it fights without a pet. Trade it a jug.',
                        mob:getPacketName()))
                end

                mob:setLocalVar('SQUAD_PET_JUG', spawnId or 0) -- (2026-12-05) which pet it paid a jug for: squad_buffs.lua carries it
            end

            if spawnId then
                SquadSpawnPet(mob, spawnId)
            end
        end

        local target = mob:getTarget()
        if target ~= nil then
            SquadPetAttack(mob, target)
        end

        if not petsData or not SquadHasPet(mob) then
            return
        end

        -- the pet's own actions (never allowed to stop the mate: everything in a pcall)
        pcall(function()
            local pet = mob:getPet()
            if not pet then
                return
            end

            local job, lvl = mob:getMainJob(), mob:getMainLvl()
            if job == jobIds.SMN then
                local cost = 8 + math.floor(lvl * 1.2)
                local master = mob:getMaster()
                local wardDone = false
                if smn then
                    -- avatar swaps, Astral Flow and every Ward pact (heals, debuffs, buffs): squad_summoner.lua
                    local okT, used = pcall(smn.tick, mob, pet, master, target, lvl, now, xi.squad.avatarHas(master))
                    wardDone = okT and used == true
                    if not okT then
                        print('[squad] summoner tick failed: ' .. tostring(used))
                    end
                end

                local ward = (not smn) and petsData.wardFor(pet:getPetID()) or nil
                if wardDone then
                    -- (a pact went off this tick)
                elseif ward and master and master:isAlive() and master:getHPP() < 50 and mob:getMP() >= cost and now >= mob:getLocalVar('SQUAD_WARD_NEXT') then
                    mob:setLocalVar('SQUAD_WARD_NEXT', now + BLOOD_PACT_SECONDS)
                    pet:usePetAbility(ward, master) -- (the pact script charges the mate its MP)
                elseif target ~= nil and target:isAlive() and now >= mob:getLocalVar('SQUAD_BP_NEXT') then
                    local pact = petsData.rageFor(pet:getPetID(), lvl)
                    if pact and mob:getMP() >= cost then
                        mob:setLocalVar('SQUAD_BP_NEXT', now + BLOOD_PACT_SECONDS)
                        pet:usePetAbility(pact, target) -- (the pact script charges the mate its MP)
                    else
                        mob:setLocalVar('SQUAD_BP_NEXT', now + 10)
                    end
                end
            elseif job == jobIds.BST then
                local hpp = pet:getHPP()
                if hpp > 0 and hpp < 50 and now >= mob:getLocalVar('SQUAD_TEND_NEXT') then
                    mob:setLocalVar('SQUAD_TEND_NEXT', now + TEND_SECONDS)
                    -- (2026-12-03, step 4) level 3: tending feeds the pet a biscuit from the bag (the best its level allows)
                    local fed = true
                    local bagItems = xi.squad.bagItems
                    if bagItems and bagItems.on(mob) then
                        local biscuit = bagItems.biscuitFor(mob, lvl)
                        fed = biscuit ~= nil and bagItems.take(mob, biscuit, 1)
                        if not fed then
                            bagItems.tellOnce(mob, 'petfood', string.format('%s has no pet food for its level in its bag and cannot tend its pet. Trade it pet food.',
                                mob:getPacketName()))
                        end
                    end

                    if fed then
                        pet:addHP(math.floor(pet:getMaxHP() * 0.3))
                    end
                end
            end

            -- (job expansion) the pet follows its master's target; a dragoon's Spirit Link (squad_jobs.lua)
            require('modules/custom/lua/squad_jobs').petCare(mob, pet, target, now)
        end)
    end
end

-- the eating animation each dish plays for a player (item_usable.animation), and the "<mate> uses <item>." line
local FOOD_ANIM = { [4456] = 25, [4535] = 25, [4561] = 25, [5166] = 28, [4381] = 28, [5773] = 24, [5701] = 24, [5942] = 29, [5752] = 24,
                    [4538] = 25, [5729] = 24, [5552] = 24, [5144] = 26, [5676] = 27, [5158] = 26, [4371] = 28, [4437] = 28, [5174] = 24 }

local function showEating(mob, meal)
    pcall(function()
        -- category 5 = item use finished, resolution 0 = hit, message 28 = "<actor> uses <item>."
        mob:injectActionPacket(mob:getID(), 5, FOOD_ANIM[meal.id] or 24, 0, 0, 28, meal.id, meal.id)
    end)
end

-- Runs every combat tick: takes off worn-out food, and eats a fresh meal if the mate is not currently eating one
local function eatIfNeeded(mob)
    if not food.enabled or mob:getLocalVar('SQUAD_IDLE') == 1 then -- (Jon Tanta, 2026-11-21) a stopped mate does not eat either
        return
    end

    local level = mob:getMainLvl()
    local now = GetSystemTime()
    local mealId = mob:getLocalVar('SQUAD_FOOD_ID')

    if mealId ~= 0 and now >= mob:getLocalVar('SQUAD_FOOD_UNTIL') then
        -- (a meal eaten as the real Food effect wears off by itself; the older way took its stats off here)
        if mob:getLocalVar('SQUAD_FOOD_FX') == 0 then
            for _, meal in pairs(food.foods) do
                if meal.id == mealId then
                    changeFoodMods(mob, meal, -1)
                end
            end
        end

        mob:setLocalVar('SQUAD_FOOD_ID', 0)
        mob:setLocalVar('SQUAD_FOOD_FX', 0)
        mealId = 0
    end

    -- the Food effect is still on (eaten as a real meal): nothing to do
    if mealId ~= 0 and mob:getLocalVar('SQUAD_FOOD_FX') == 1 and not mob:hasStatusEffect(xi.effect.FOOD) then
        mob:setLocalVar('SQUAD_FOOD_ID', 0)
        mob:setLocalVar('SQUAD_FOOD_FX', 0)
        mealId = 0
    end

    if mealId ~= 0 or level < (food.minLevel or 11) then
        return
    end

    local meal = nil
    local bagOwner = mob:getMaster()
    if xi.squad.bags and bagOwner ~= nil and xi.squad.bags.mode(bagOwner) then
        -- (2026-12-03) bag mode: only food that lies in the mate's own bag, and eating uses one up. Looked at every few
        -- seconds, not every tick; a mate with no food in its bag goes without.
        if now < mob:getLocalVar('SQUAD_BAG_FOOD_AT') then
            return
        end

        mob:setLocalVar('SQUAD_BAG_FOOD_AT', now + 5)
        local why
        meal, why = xi.squad.bags.pickFood(bagOwner, mob, food, meals)
        if meal == nil then
            if why then
                xi.squad.bags.complain(bagOwner, mob, why)
            end

            return
        end

        local took, code = xi.squad.bags.use(bagOwner, mob:getLocalVar('SQUAD_ID'), meal.id)
        if not took then
            xi.squad.bags.complain(bagOwner, mob, code)
            return
        end
    else
        meal = (meals and meals.chosen(mob, food)) or chooseFood(mob:getMainJob(), level)
    end

    if meal == nil then
        return
    end

    -- eat it as the real Food effect (the item's own stats, the food icon on the party list), like a player eating;
    -- if that does not work for some reason, the stats are added directly as before
    local ate = false
    if not mob:hasStatusEffect(xi.effect.FOOD) then
        ate = pcall(function()
            mob:addStatusEffect(xi.effect.FOOD, { duration = meal.duration, origin = mob, sourceType = xi.effectSourceType.FOOD, sourceTypeParam = meal.id })
        end) and mob:hasStatusEffect(xi.effect.FOOD)
    end

    if not ate then
        changeFoodMods(mob, meal, 1)
    end

    mob:setLocalVar('SQUAD_FOOD_FX', ate and 1 or 0)
    mob:setLocalVar('SQUAD_FOOD_ID', meal.id)
    mob:setLocalVar('SQUAD_FOOD_UNTIL', now + meal.duration)
    print(string.format('[squad] %s eats %s (%d min%s)', mob:getPacketName(), meal.name, math.floor(meal.duration / 60), ate and '' or ', stats added directly'))
    if meals and meals.ate then
        pcall(meals.ate, mob, meal) -- (2026-12-04) the food it ate last, for the Squads menu's Food tab
    end

    showEating(mob, meal)

    if food.speakOnEat ~= false and dialogue.speakOnEat ~= false then
        speakFromMob(mob, 'eat', { food = meal.name })
    end
end

-- (v0.3.3, G14) "feed us" in party chat (squad_requests.lua): let a mate eat now if it is not eating, by the same rules as every combat tick
xi = xi or {}
xi.squad = xi.squad or {}
xi.squad.eatNow = eatIfNeeded

-- WAR MNK WHM BLM RDM THF (job ids 1-6) are available from the start. The other jobs are advanced jobs and
-- only work for squad mates once your character has unlocked them (like the job unlock quests in the game).
local STARTER_JOB_MAX = 6

local function jobUnlocked(player, job, mate)
    -- (2026-11-27, Noxaru, Hasuko) with the random squad on, the jobs fate gave a mate need no unlock by the player: the
    -- player is Randomized too and may never have that job, so the mate could not take its own second job, go back to
    -- its first one, or use either as support job. Asked only where the mate is passed (!squad job, !squad sub).
    if
        mate ~= nil and xi.hardcore ~= nil and xi.hardcore.randomSquadOn ~= nil and xi.hardcore.randomSquadJobAllowed ~= nil and
        xi.hardcore.randomSquadOn(player) == true and xi.hardcore.randomSquadJobAllowed(player, mate, job) == true
    then
        return true
    end

    -- (2026-11-23, Randomized mode) a Randomized character's job quests unlock the job for its squad only (hardcore.lua)
    return job <= STARTER_JOB_MAX or player:hasJob(job) or
        (xi.hardcore ~= nil and xi.hardcore.squadJob ~= nil and xi.hardcore.squadJob(player, job) == true)
end

local function lockedMessage(player, job)
    return string.format('%s is an advanced job that %s has not unlocked yet.', jobNames[job], player:getName())
end

local function validName(name)
    return type(name) == 'string' and string.match(name, '^%a+$') ~= nil and #name >= 3 and #name <= 15
end

local function clampLevel(value)
    return math.max(1, math.min(MAX_LEVEL, math.floor(value)))
end

local function findMate(squad, slot)
    for _, mate in ipairs(squad) do
        if mate.slot == slot then
            return mate
        end
    end

    return nil
end

-- A job the mate has never used is level 1, like a fresh job on a real character
local function jobLevel(mate, job)
    local info = mate.jobs[job]
    return info and info.level or 1
end

-- Main level is the main job's own level. The sub job works once YOU have support jobs (your quest, or main level
-- SUB_UNLOCK_LEVEL), or once any of the mate's own jobs has reached SUB_UNLOCK_LEVEL, at any mate level:
-- its level is half the main level, but never higher than the sub job's own level.
-- cap: the highest main level allowed (level sync to your character); nil = the mate's own level
local function levelsFor(mate, cap, player)
    local main = jobLevel(mate, mate.mjob)
    if cap ~= nil and cap >= 1 and main > cap then
        main = cap
    end
    local sub = 0
    local subLevel = 0

    local unlocked = main >= SUB_UNLOCK_LEVEL
    for _, info in pairs(mate.jobs or {}) do -- (any of the mate's own jobs at 18 or more unlocks it for good, Yache)
        if not unlocked and type(info) == 'table' and (info.level or 0) >= SUB_UNLOCK_LEVEL then
            unlocked = true
        end
    end

    if not unlocked and player ~= nil then
        local ok, has = pcall(function()
            return player:hasJob(0) or player:getMainLvl() >= SUB_UNLOCK_LEVEL -- (bit 0 of the unlocked jobs: support jobs)
        end)
        unlocked = ok and has
    end

    -- (2026-11-21, Bob Roberts) the support job follows the server's map.SUBJOB_RATIO like a player's: 0 none, 1 half
    -- (75/37, the default), 2 two thirds (75/50), 3 equal (75/75). It was always half before.
    local ratio = tonumber(xi.settings and xi.settings.map and xi.settings.map.SUBJOB_RATIO) or 1
    local subCap = ratio == 3 and main or ratio == 2 and math.floor(main * 2 / 3) or ratio == 0 and 0 or math.floor(main / 2)
    if ratio ~= 0 and subCap < 1 then
        subCap = 1 -- (as for players: a main level 1 character has a level 1 support job, battle_entity.cpp SetSLevel)
    end

    if mate.sjob ~= 0 and mate.sjob ~= mate.mjob and unlocked and subCap > 0 then
        sub = mate.sjob
        subLevel = math.max(1, math.min(jobLevel(mate, sub), subCap))
    end

    return main, sub, subLevel
end

-- (Gambits v2, 2026-11-20) read-only access for the Squad Rule Set editor (gambits_squad.lua): the same levels a call uses
xi.squad.levelsFor = levelsFor
-- (F12) the gear rules !squad equip uses, for squad_wsset.lua: gear must be given to the squad first (unless all gear)
xi.squad.requireUnlock = REQUIRE_UNLOCK

local function describe(mate, player)
    local main, sub, subLevel = levelsFor(mate, nil, player)
    local subText = sub ~= 0 and string.format('/%s%d', jobNames[sub], subLevel) or ''
    local race = mate.race > 0 and mate.race or 1 -- a mate with no race chosen is a Hume male
    local face = mate.face
    -- (2026-12-03, Hasuko: "it still says Hume M when I summon them") a Randomized squad mate shows its rolled looks
    if xi.hardcore ~= nil and type(xi.hardcore.randomSquadLook) == 'function' then
        local okL, fateRace, fateFace = pcall(xi.hardcore.randomSquadLook, player, mate)
        if okL and fateRace then
            race, face = fateRace, fateFace
        end
    end
    local look = ' - ' .. raceNames[race] .. ' face ' .. (face + 1)
    return string.format('[%d] %s  %s%d%s%s', mate.slot, mate.name, jobNames[mate.mjob] or '???', main, subText, look)
end

local function summonedMate(player, squadId)
    for _, member in pairs(player:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') == squadId then
            return member
        end
    end

    return nil
end

local function isSummoned(player, squadId)
    return summonedMate(player, squadId) ~= nil
end

-----------------------------------
-- Camp and pull (!squad camp, !squad pull): the squad holds a spot while someone pulls monsters to it.
-- This file keeps the camp and picks what to pull. The trust controller (core trust_controller.cpp) does the holding,
-- the run out and back, and the fighting at camp, through the mates' local vars SQUAD_CAMP* and SQUAD_PULL_*.
-----------------------------------
CAMP_MAX_DY = CAMP_MAX_DY or 14 -- (2026-11-19) only monsters within this height of the camp: zones with floors (Crawlers' Nest) stack monsters over each other
local CAMP_PULL_RANGE   = 60        -- yalms from camp the puller goes for a monster: your own area, not the far
                                    -- side of the zone (!squad camp range <10-500> changes yours)
local CAMP_RANGE_LIMITS = { 10, 500 }
local CAMP_WANT_ABOVE   = 25        -- a kind of monster you picked: pulled up to this many levels above you
local CAMP_LIST_MAX     = 80        -- kinds of monster listed in the menu

-- the kinds of monster around the camp (within the pull range), for the menu: { name, lo, hi, count, fits }
local function campKinds(player, c)
    local zone = player:getZone()
    if zone == nil or c == nil then
        return {}
    end

    local lvl, range = player:getMainLvl(), CAMP_PULL_RANGE
    local own = player:getCharVar('SQUAD_PULL_RANGE')
    if own >= CAMP_RANGE_LIMITS[1] and own <= CAMP_RANGE_LIMITS[2] then
        range = own
    end

    local byName = {}
    local kd = { all = 0, flat = 0, high = 0 }
    for _, mob in ipairs(zone:getMobs() or {}) do
        pcall(function()
            if mob:isNM() or (xi.allegiance and xi.allegiance.MOB and mob:getAllegiance() ~= xi.allegiance.MOB) then
                return
            end

            local pos = mob:getPos()
            local dx, dz = pos.x - c.x, pos.z - c.z
            kd.all = kd.all + 1
            if dx * dx + dz * dz > range * range then
                return
            end

            kd.flat = kd.flat + 1
            if math.abs(pos.y - c.y) > CAMP_MAX_DY then
                kd.high = kd.high + 1
                return
            end

            local name, ml = mob:getName(), mob:getMainLvl()
            local k = byName[name]
            if k == nil then
                k = { name = name, lo = ml, hi = ml, count = 0 }
                byName[name] = k
            end

            -- (2026-11-20, Altair: the menu said "Hill Lizard x2" while the puller said none were around) the zone's list
            -- also holds monsters that are defeated and waiting to respawn; the count is now only the ones that are up
            k.lo, k.hi, k.count = math.min(k.lo, ml), math.max(k.hi, ml), k.count + (mob:isAlive() and 1 or 0)
        end)
    end

    local nowK = os.time()
    if nowK - (SQUAD_KINDDIAG or 0) >= 10 then
        SQUAD_KINDDIAG = nowK
        print(string.format('[squad] camp kinds: camp at %.0f,%.0f,%.0f; %d monsters in the zone, %d within %d yalms flat, %d of those on another floor (more than %d up or down)',
            c.x, c.y, c.z, kd.all, kd.flat, range, kd.high, CAMP_MAX_DY))
    end

    local list = {}
    for _, k in pairs(byName) do
        k.fits = k.lo <= lvl + CAMP_WANT_ABOVE
        list[#list + 1] = k
    end

    table.sort(list, function(a, b)
        if a.fits ~= b.fits then
            return a.fits
        end

        return a.lo < b.lo or (a.lo == b.lo and a.name < b.name)
    end)

    while #list > CAMP_LIST_MAX do
        table.remove(list)
    end

    return list
end

local function campRange(player)
    local own = player:getCharVar('SQUAD_PULL_RANGE')
    if own >= CAMP_RANGE_LIMITS[1] and own <= CAMP_RANGE_LIMITS[2] then
        return own
    end

    return CAMP_PULL_RANGE
end
local CAMP_LEVELS       = { -6, 2 } -- monster level against yours (easy prey up to a decent challenge)
-- (!squad camp levels <low> <high>, Velderen) your own window, as levels below/above yours; char vars SQUAD_PULL_LOW /
-- SQUAD_PULL_HIGH hold offset + 100 (0 = not set, the default window). Global: squad.lua is at the local limit.
function squadCampLevels(player)
    local lo, hi = player:getCharVar('SQUAD_PULL_LOW'), player:getCharVar('SQUAD_PULL_HIGH')
    if lo > 0 and hi > 0 then
        return lo - 100, hi - 100, true
    end

    return CAMP_LEVELS[1], CAMP_LEVELS[2], false
end

local CAMP_PULL_TIMEOUT = 300       -- seconds before a pull that did not work is given up (a 400 yalm run out and back)
local CAMP_PULL_GAP     = { 4, 8 }  -- seconds of quiet at camp before the next pull
local CAMP_READY_HP     = 60        -- everyone at least this much HP (%) before a pull
local CAMP_READY_MP     = 30        -- and everyone with MP (you, your second character, the mates) at least this much
local CAMP_PULL_FLEE_HP = 40        -- a puller this hurt while dragging a monster home drops it and runs for camp
local CAMP_OTHERS_SPACE = 10        -- never a monster this close to another player (bots included)
local camps = {}                    -- [player id] = { zone, x, y, z, puller (mate id, 0 = you), state, since, nextPull, nextTick }

local function campEncode(value)
    return math.floor(value * 100 + 0.5) + 10000000
end

local function squadTrusts(player)
    local out = {}
    for _, member in pairs(player:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') > 0 and xi.squad.mine(player, member) then
            out[#out + 1] = member
        end
    end

    return out
end

-- (2026-11-22, squad_shell.lua) { [mate id] = true } for the mates out with you now
xi.squad.outIds = function(player)
    local out = {}
    for _, trust in ipairs(squadTrusts(player)) do
        out[trust:getLocalVar('SQUAD_ID')] = true
    end

    return out
end

-- puts the camp (or no camp) on one mate
local function campApply(player, trust)
    -- GAMBITS_SEAM v1 (move gate): camp_apply
    if trust:getLocalVar('GAMBITS_OWNED') ~= 0 then
        trust:setLocalVar('SQUAD_CAMP', 0)
        trust:setLocalVar('SQUAD_PULL_PHASE', 0)
        trust:setLocalVar('SQUAD_PULL_TARGET', 0)
        return
    end
    local c = camps[player:getID()]
    if c ~= nil and c.zone == player:getZoneID() then
        trust:setLocalVar('SQUAD_CAMP_X', campEncode(c.x))
        trust:setLocalVar('SQUAD_CAMP_Y', campEncode(c.y))
        trust:setLocalVar('SQUAD_CAMP_Z', campEncode(c.z))
        trust:setLocalVar('SQUAD_CAMP', 1)
        -- (2026-12-01) this mate's pull opener (SQUAD_CAMPX.OPENERS; trust_controller.cpp DoCampPullTick)
        trust:setLocalVar('SQUAD_PULL_OPENER', player:getCharVar('SQUAD_PULLOPEN_' .. trust:getLocalVar('SQUAD_ID')))
        -- (2026-12-04) and the spell it opens with, when one was chosen (SQUAD_CAMPX.setOpenerSpell; campPullSpell)
        trust:setLocalVar('SQUAD_PULL_SPELL', player:getCharVar('SQUAD_PULLSPELL_' .. trust:getLocalVar('SQUAD_ID')))
    else
        trust:setLocalVar('SQUAD_CAMP', 0)
        trust:setLocalVar('SQUAD_PULL_PHASE', 0)
        trust:setLocalVar('SQUAD_PULL_TARGET', 0)
    end
end

local function campApplyAll(player)
    for _, trust in ipairs(squadTrusts(player)) do
        campApply(player, trust)
    end
end

local function campDistance(c, pos)
    local dx, dz = pos.x - c.x, pos.z - c.z
    return math.sqrt(dx * dx + dz * dz)
end

local function percentOf(entity, now, max)
    local top = entity[max](entity)
    if top == nil or top <= 0 then
        return 100
    end

    return math.floor(entity[now](entity) * 100 / top)
end

-- (2026-11-22, Hasuko; the user: "make the camp keep pulling while mage players rest (or any player)") Does this
-- player-type party member hold the next pull? A player who rests holds nothing: sit down for MP and the squad
-- carries on. A player on his feet holds it only while hurt (HP under CAMP_READY_HP); his MP no longer counts. A bot
-- player is judged like a mate, by HP and MP, and one that sits only because you do is not waited for.
-- !squad camp wait on brings the old rule back for the players: also wait while one rests or is low on MP.
-- A global: this file is at Lua's limit for locals.
function squadCampWaitsFor(player, member)
    local hp = percentOf(member, 'getHP', 'getMaxHP')
    local mp = member:getMaxMP() > 0 and percentOf(member, 'getMP', 'getMaxMP') or 100
    local resting = member:getAnimation() == xi.animation.HEALING
    local needHp = SQUAD_CAMPX.readyHp(player)
    if BotIsBot and BotIsBot(member:getID()) then
        return hp < needHp or mp < CAMP_READY_MP or (resting and (hp < 100 or mp < 100))
    end

    if player:getCharVar('SQUAD_CAMP_WAIT') == 1 then
        return resting or hp < needHp or mp < CAMP_READY_MP
    end

    return not resting and hp < needHp
end

-- (2026-11-25, community feedback milestone) camp helpers. Globals in one table: this file is at Lua's limit for locals.
SQUAD_CAMPX = SQUAD_CAMPX or {}
SQUAD_CAMPX.READY_MP = CAMP_READY_MP -- (for the !squad command: its function is at Lua's limit of 60 upvalues)
SQUAD_CAMPX.READY_HP = CAMP_READY_HP

-- (2026-12-04, Discord Jaymz: "the camp waits for HP 59% (needs 60%) for minutes") the HP (%) everyone needs before a pull:
-- !squad camp readyhp <0-100>, kept as the value + 1 in SQUAD_CAMP_READY_HP (unset: CAMP_READY_HP). 0 = do not wait for HP.
function SQUAD_CAMPX.readyHp(player)
    local stored = player:getCharVar('SQUAD_CAMP_READY_HP')
    if stored <= 0 then
        return CAMP_READY_HP
    end

    return math.max(0, math.min(100, stored - 1))
end

-- (2026-12-04) while the camp waits for someone's HP, a healer mate cures them: the same request as "cure me" / "cure <name>"
-- in party chat (squad_requests.lua; the mate that fits, its own answer). At most once per TOP_UP_EVERY seconds a person, never
-- for someone who rests. True when the request was taken.
SQUAD_CAMPX.TOP_UP_EVERY = 12

function SQUAD_CAMPX.topUp(player, c, member)
    local req = rawget(_G, 'SQUAD_REQ')
    if req == nil or type(req.pre) ~= 'function' or c == nil or member == nil or not member:isAlive() or
        member:getAnimation() == xi.animation.HEALING then
        return false
    end

    c.topUpAt = c.topUpAt or {}
    local id, now = member:getID(), os.time()
    if (c.topUpAt[id] or 0) > now then
        return false
    end

    c.topUpAt[id] = now + SQUAD_CAMPX.TOP_UP_EVERY
    local name = member:getObjType() == xi.objType.PC and member:getName() or member:getPacketName()
    local text = id == player:getID() and 'cure me' or ('cure ' .. tostring(name))
    local ok, taken = pcall(req.pre, player, text, false)
    return ok and taken == true
end
SQUAD_CAMPX.GEAR_LIST_MAX = 150 -- (2026-12-01) the most pieces !squad gearlist sends for one slot (it was 40)

-- B1: the monsters fighting the party within the camp's reach (links, a monster's pet, the one being fought). Returns count,
-- name of the nearest, its targid. 0 when the engine function is missing (an older xi_map): the camp then works as before.
function SQUAD_CAMPX.foes(player, c)
    local f = rawget(_G, 'SquadPartyFoes')
    if type(f) ~= 'function' or c == nil then
        return 0, '', 0
    end

    local ok, n, name, targ = pcall(f, player, c.x, c.y, c.z, xi.squad.ATTACK_CAMP_REACH or 20)
    if not ok or type(n) ~= 'number' then
        return 0, '', 0
    end

    return n, name or '', targ or 0
end

-- F6: the healers of the squad for the camp's MP check. Mates with the Role Healer (!squad role / the Squads menu); with none
-- set, the White Mages; with neither, nobody (the setting then changes nothing).
function SQUAD_CAMPX.healers(player, trusts)
    local byRole, byJob = {}, {}
    for _, trust in ipairs(trusts) do
        local role = decodeBehavior(player:getCharVar('SQUAD_AI_' .. trust:getLocalVar('SQUAD_ID')))
        if role == 'healer' then
            byRole[#byRole + 1] = trust
        elseif trust:getMainJob() == xi.job.WHM then
            byJob[#byJob + 1] = trust
        end
    end

    return #byRole > 0 and byRole or byJob
end

-- F6: the MP (%) a mate needs before the next pull. Unset (0): CAMP_READY_MP for everyone, as before. Set: the healers need
-- that much instead (higher or lower), everyone else keeps CAMP_READY_MP.
function SQUAD_CAMPX.mpNeed(player, trust, healerSet)
    local want = player:getCharVar('SQUAD_PULL_HEALER_MP')
    if want > 0 and healerSet ~= nil and healerSet[trust:getID()] then
        return math.min(100, want)
    end

    return CAMP_READY_MP
end

-- (B10, 2026-11-27) a person in the party (you, your second character; not a bot player, which keeps its own rule) counts
-- as a healer for the Healer MP setting when their main job is White Mage, the same job rule the mates fall back to.
-- Returns the MP (%) they need, or nil (no setting, not a healer). Resting does not make them ready: it is how the MP
-- comes back, so the puller waits for a resting healer too. `!squad camp wait` is a separate rule and stays as it is.
function SQUAD_CAMPX.personHealerNeed(player, member)
    local want = player:getCharVar('SQUAD_PULL_HEALER_MP')
    if want <= 0 or member:getObjType() ~= xi.objType.PC or (BotIsBot and BotIsBot(member:getID())) then
        return nil
    end

    if member:getMainJob() ~= xi.job.WHM or member:getMaxMP() <= 0 then
        return nil
    end

    return math.min(100, want)
end

-- (B10) the first person who is a healer below the Healer MP setting: name, MP %, need; nil when none
function SQUAD_CAMPX.personHealerShort(player)
    for _, member in pairs(player:getPartyWithTrusts() or {}) do
        local need = SQUAD_CAMPX.personHealerNeed(player, member)
        if need and member:isAlive() and percentOf(member, 'getMP', 'getMaxMP') < need then
            return member:getName(), percentOf(member, 'getMP', 'getMaxMP'), need
        end
    end

    return nil
end

function SQUAD_CAMPX.healerSet(player, trusts)
    if player:getCharVar('SQUAD_PULL_HEALER_MP') <= 0 then
        return nil
    end

    local set = {}
    for _, trust in ipairs(SQUAD_CAMPX.healers(player, trusts)) do
        set[trust:getID()] = true
    end

    return set
end

-- everyone ready for a pull? nil when ready, else a reason (no side effects; the usual pull path says its own lines)
function SQUAD_CAMPX.notReady(player, trusts)
    for _, member in pairs(player:getPartyWithTrusts() or {}) do
        if member:getObjType() == xi.objType.PC and squadCampWaitsFor(player, member) then
            return member:getName() .. ' needs HP'
        end
    end

    local pName, pMp, pNeed = SQUAD_CAMPX.personHealerShort(player)
    if pName then
        return string.format('%s (healer) MP %d%% (needs %d%% MP)', pName, pMp, pNeed)
    end

    local healers = SQUAD_CAMPX.healerSet(player, trusts)
    for _, trust in ipairs(trusts) do
        local need = SQUAD_CAMPX.mpNeed(player, trust, healers)
        local needHp = SQUAD_CAMPX.readyHp(player)
        if not trust:isAlive() or percentOf(trust, 'getHP', 'getMaxHP') < needHp or
            (trust:getMaxMP() > 0 and percentOf(trust, 'getMP', 'getMaxMP') < need) then
            return string.format('%s HP %d%% MP %d%% (needs %d%% HP, %d%% MP)', trust:getPacketName(), percentOf(trust, 'getHP', 'getMaxHP'),
                percentOf(trust, 'getMP', 'getMaxMP'), needHp, need)
        end
    end

    return nil
end

-- F7: the camp's state in one word for the menu: off | paused | pulling | fighting | idle
function SQUAD_CAMPX.state(player)
    local c = camps[player:getID()]
    if c == nil then
        return 'off'
    elseif c.paused then
        return 'paused'
    end

    return (c.state == 'pulling' or c.state == 'fighting') and c.state or 'idle'
end

-- F7: squadpanel:campst|<camp 1/0>|<paused 1/0>|<state>|<pulls>|<next pull at enemy HP %, 0 off>|<healer MP %, 0 default>
function SQUAD_CAMPX.line(player)
    local c = camps[player:getID()]
    return string.format('squadpanel:campst|%d|%d|%s|%d|%d|%d', c and 1 or 0, c and c.paused and 1 or 0, SQUAD_CAMPX.state(player),
        c and c.pulls or 0, player:getCharVar('SQUAD_PULL_AT_HP'), player:getCharVar('SQUAD_PULL_HEALER_MP'))
end

-- F7: tell the menu when the camp changed (state, pause, a setting), so its compact controls stay right without a refresh. Only
-- for a player whose menu asked for the panel in the last half hour (squad.lua 'panel' sets SQUAD_PANEL_SEEN): a player without
-- the menu never sees these lines. force: say it even when nothing changed (after a command).
function SQUAD_CAMPX.push(player, force)
    local ok = pcall(function()
        local seen = player:getLocalVar('SQUAD_PANEL_SEEN')
        if seen == 0 or os.time() - seen > 1800 then
            return
        end

        -- (F23) the pull range, on its own line before campst (an older menu ignores it; adding it to campst would break that
        -- menu's reading)
        local rline = SQUAD_CAMPX.rangeLine(player)
        SQUAD_CAMPX.lastRange = SQUAD_CAMPX.lastRange or {}
        if force or SQUAD_CAMPX.lastRange[player:getID()] ~= rline then
            SQUAD_CAMPX.lastRange[player:getID()] = rline
            say(player, rline)
        end

        -- (2026-12-01) the current puller's opener
        local oline = SQUAD_CAMPX.openerLine(player)
        SQUAD_CAMPX.lastOpener = SQUAD_CAMPX.lastOpener or {}
        if force or SQUAD_CAMPX.lastOpener[player:getID()] ~= oline then
            SQUAD_CAMPX.lastOpener[player:getID()] = oline
            say(player, oline)
        end

        -- (2026-12-03) what the puller waits for, and the link choice: own lines before campst (an older menu ignores them)
        for _, extra in ipairs({ SQUAD_CAMPX.waitLine(player), SQUAD_CAMPX.linksLine(player) }) do
            SQUAD_CAMPX.lastExtra = SQUAD_CAMPX.lastExtra or {}
            local key = player:getID() .. extra:match('^squadpanel:(%a+)')
            if force or SQUAD_CAMPX.lastExtra[key] ~= extra then
                SQUAD_CAMPX.lastExtra[key] = extra
                say(player, extra)
            end
        end

        SQUAD_CAMPX.pushReadySpell(player, force) -- (2026-12-05, servermenu 1.58) Ready HP and Opener spell

        local line = SQUAD_CAMPX.line(player)
        SQUAD_CAMPX.last = SQUAD_CAMPX.last or {}
        if force or SQUAD_CAMPX.last[player:getID()] ~= line then
            SQUAD_CAMPX.last[player:getID()] = line
            say(player, line)
        end
    end)

    return ok
end

-- (2026-12-03, Discord silenthill27: "the puller stops for 10+ minutes although nobody is low") what the puller waits for,
-- named: in party chat when it starts waiting for something new and again every WAIT_REPEAT seconds while it waits, and in the
-- menu's Camp row (squadpanel:campwait|<text, or - when it does not wait>). Before, it said "waiting a bit, need hp/mp" once
-- and the real reason went to the server console only; waiting for monsters to come back was not shown at all.
SQUAD_CAMPX.WAIT_REPEAT = 120

function SQUAD_CAMPX.wait(player, c, puller, key, text)
    local now = os.time()
    if c.waitKey ~= key or now >= (c.waitSaidAt or 0) + SQUAD_CAMPX.WAIT_REPEAT then
        c.waitKey, c.waitSaidAt = key, now
        if SQUAD_CAMPX.say then
            SQUAD_CAMPX.say(player, puller, text) -- (campSay, defined further down)
        end
    end

    c.waitText = text
    squadCampWhy(c, text)
    SQUAD_CAMPX.push(player)
end

function SQUAD_CAMPX.notWaiting(player, c)
    if c.waitText ~= nil or c.waitKey ~= nil then
        c.waitText, c.waitKey, c.waitSaidAt = nil, nil, nil
        SQUAD_CAMPX.push(player)
    end
end

function SQUAD_CAMPX.waitLine(player)
    local c = camps[player:getID()]
    local text = c and not c.paused and c.waitText or nil
    local line = 'squadpanel:campwait|' .. (text and tostring(text):gsub('|', '/') or '-')
    -- (2026-12-05) a game chat line holds at most 150 bytes: a long wait text is cut, not lost
    return #line > 150 and (line:sub(1, 147) .. '...') or line
end

-- (2026-12-03, Discord Fishsticks; the owner: a choice, it can slow the pulls) Avoid links: 0 = as before (a target with
-- neighbours counts as SQUAD_LINK.penalty yalms farther away, so a clean one is preferred, but it can still be pulled);
-- N yalms = never pull a monster with any other monster within N yalms of it (char var SQUAD_LINK_AVOID).
SQUAD_CAMPX.LINK_AVOID = { 0, 8, 12, 16, 20, 25 }

function SQUAD_CAMPX.linkAvoid(player)
    local v = player:getCharVar('SQUAD_LINK_AVOID')
    return (v >= 5 and v <= 50) and v or 0
end

function SQUAD_CAMPX.linksLine(player)
    return string.format('squadpanel:camplinks|%d', SQUAD_CAMPX.linkAvoid(player))
end

-- the number of other living, unengaged monsters within `yalms` of pos (squadLinkPool's list)
function SQUAD_CAMPX.neighbours(pool, mob, pos, yalms)
    local n, id = 0, mob:getID()
    for _, o in ipairs(pool) do
        if o.id ~= id then
            local dx, dz = o.x - pos.x, o.z - pos.z
            if dx * dx + dz * dz <= yalms * yalms then
                n = n + 1
            end
        end
    end

    return n
end

-- (2026-12-01, Discord Josh / FalconX51; the owner's choice: per puller) how a mate puller opens on its monster. Char var
-- SQUAD_PULLOPEN_<mate id>: 0 Auto (a pull spell, else a shot), 1 Ranged, 2 Spell, 3 Provoke. What the mate cannot do falls
-- back to Auto (trust_controller.cpp). squadpanel:pullopen|<the current puller's choice, 0 when you or a bot pull>
SQUAD_CAMPX.OPENERS = { auto = 0, ranged = 1, spell = 2, provoke = 3 }
SQUAD_CAMPX.OPENER_NAMES = { [0] = 'Auto', [1] = 'Ranged', [2] = 'Spell', [3] = 'Provoke' }
function SQUAD_CAMPX.openerLine(player)
    local c = camps[player:getID()]
    local who = c and c.puller or 0
    return string.format('squadpanel:pullopen|%d', who ~= 0 and player:getCharVar('SQUAD_PULLOPEN_' .. who) or 0)
end

-- (2026-12-04, Discord Jaymz: "my BRD pulls with Foe Requiem") which spell a puller opens with: !squad camp opener spell <name>
-- [slot] (words, or one word with underscores: foe_lullaby, dia). Char var SQUAD_PULLSPELL_<mate id> = the spell id, 0 = the
-- usual list. trust_controller.cpp campPullSpell tries it first, when the mate knows it and it is ready; else the list.
function SQUAD_CAMPX.spellIdOf(words)
    local parts = {}
    for _, w in ipairs(words) do
        if w ~= nil and w ~= '' then
            parts[#parts + 1] = string.lower(tostring(w))
        end
    end

    if #parts == 0 then
        return nil
    end

    local joined = table.concat(parts, '_'):gsub('%s+', '_')
    local spaced = joined:gsub('_', ' ')
    local byName = rawget(_G, 'SquadSpellIdByName')
    for _, name in ipairs({ joined, spaced }) do
        if type(byName) == 'function' then
            local ok, id = pcall(byName, name)
            if ok and type(id) == 'number' and id > 0 then
                return id
            end
        end
    end

    local key = string.upper(joined):gsub("'", '')
    local id = xi.magic and xi.magic.spell and xi.magic.spell[key] or nil
    return type(id) == 'number' and id > 0 and id or nil
end

-- the mate (slot) and the spell words from "!squad camp opener spell <words...> [slot]"; who defaults to the puller
function SQUAD_CAMPX.openerSpellArgs(args, puller)
    local words, who = {}, nil
    for i = 1, 4 do
        local w = args[i]
        local n = tonumber(w or '')
        if n ~= nil then
            who = math.floor(n) -- (a number is the slot: spell names have none)
        elseif w ~= nil and w ~= '' then
            words[#words + 1] = w
        end
    end

    return words, who or puller or 0
end

-- set (id) or clear (0) the pull spell of mate `who`, kept for it and put on it now if it is out
function SQUAD_CAMPX.setOpenerSpell(player, who, id)
    player:setCharVar('SQUAD_PULLSPELL_' .. who, id)
    for _, trust in ipairs(squadTrusts(player)) do
        if trust:getLocalVar('SQUAD_ID') == who then
            trust:setLocalVar('SQUAD_PULL_SPELL', id)
        end
    end
end

-- (2026-12-05, servermenu 1.58) the menu's Ready HP and Opener spell. A game chat line holds at most 150 bytes, so the spell
-- list goes in parts. Lines (an older menu ignores them):
--   squadpanel:campreadyhp|<HP % needed, 0 = no wait>|<1 = set by you, 0 = the default>
--   squadpanel:pullspell|<the current puller's chosen spell id, 0 = the usual list>
--   squadpanel:pullspells|<part>/<parts>|<id>=<name>;<id>=<name>...   (0/0 = no puller out, or it knows none)
SQUAD_CAMPX.LINE_MAX = 150

function SQUAD_CAMPX.readyLine(player)
    return string.format('squadpanel:campreadyhp|%d|%d', SQUAD_CAMPX.readyHp(player), player:getCharVar('SQUAD_CAMP_READY_HP') ~= 0 and 1 or 0)
end

function SQUAD_CAMPX.pullSpellLine(player)
    local c = camps[player:getID()]
    local who = c and c.puller or 0
    return string.format('squadpanel:pullspell|%d', who ~= 0 and player:getCharVar('SQUAD_PULLSPELL_' .. who) or 0)
end

-- the spells the current puller (a mate that is out) can open with, from SquadPullSpellChoices (xi_map 2026-12-05)
function SQUAD_CAMPX.pullSpellChoices(player)
    local c = camps[player:getID()]
    local who = c and c.puller or 0
    local choices = rawget(_G, 'SquadPullSpellChoices')
    if who == 0 or type(choices) ~= 'function' then
        return {}
    end

    for _, trust in ipairs(squadTrusts(player)) do
        if trust:getLocalVar('SQUAD_ID') == who then
            local ok, list = pcall(choices, trust)
            return ok and type(list) == 'table' and list or {}
        end
    end

    return {}
end

-- the pullspells lines for a list of { id, name }
function SQUAD_CAMPX.pullSpellsLines(list)
    local entries = {}
    for _, row in ipairs(list) do
        local name = tostring(row.name or ''):gsub('[|;=]', ' ')
        if tonumber(row.id) and name ~= '' then
            entries[#entries + 1] = string.format('%d=%s', row.id, name)
        end
    end

    local parts, cur = {}, {}
    local room = SQUAD_CAMPX.LINE_MAX - #'squadpanel:pullspells|99/99|'
    local used = 0
    for _, e in ipairs(entries) do
        if #cur > 0 and used + 1 + #e > room then
            parts[#parts + 1] = table.concat(cur, ';')
            cur, used = {}, 0
        end

        cur[#cur + 1] = e
        used = used + (#cur > 1 and 1 or 0) + #e
    end

    if #cur > 0 then
        parts[#parts + 1] = table.concat(cur, ';')
    end

    if #parts == 0 then
        return { 'squadpanel:pullspells|0/0|' }
    end

    local lines = {}
    for i, p in ipairs(parts) do
        lines[i] = string.format('squadpanel:pullspells|%d/%d|%s', i, #parts, p)
    end

    return lines
end

-- say the Ready HP / Opener spell lines (all when force, else only what changed)
function SQUAD_CAMPX.pushReadySpell(player, force)
    SQUAD_CAMPX.lastExtra = SQUAD_CAMPX.lastExtra or {}
    for _, extra in ipairs({ SQUAD_CAMPX.readyLine(player), SQUAD_CAMPX.pullSpellLine(player) }) do
        local key = player:getID() .. extra:match('^squadpanel:(%a+)')
        if force or SQUAD_CAMPX.lastExtra[key] ~= extra then
            SQUAD_CAMPX.lastExtra[key] = extra
            say(player, extra)
        end
    end

    local lines = SQUAD_CAMPX.pullSpellsLines(SQUAD_CAMPX.pullSpellChoices(player))
    local joined = table.concat(lines, '\n')
    local key = player:getID() .. 'pullspells'
    if force or SQUAD_CAMPX.lastExtra[key] ~= joined then
        SQUAD_CAMPX.lastExtra[key] = joined
        for _, l in ipairs(lines) do
            say(player, l)
        end
    end
end
-- (F23, 2026-11-27) squadpanel:camprange|<yalms>|<1 = set with !squad camp range or the menu, 0 = the default>: the pull search
-- radius from the camp (flat, CAMP_MAX_DY up or down). Not the camp's fight leash (30) or fight reach (20).
function SQUAD_CAMPX.rangeLine(player)
    local own = player:getCharVar('SQUAD_PULL_RANGE')
    return string.format('squadpanel:camprange|%d|%d', campRange(player), (own >= CAMP_RANGE_LIMITS[1] and own <= CAMP_RANGE_LIMITS[2]) and 1 or 0)
end

-- F5: the puller may fetch the next monster while the squad finishes this one, once it is at or under SQUAD_PULL_AT_HP (%).
-- A handoff is valid only when: the setting is on, the camp is not paused; exactly one monster is on the party at camp (no link
-- or pet left over: B1); it is not on the puller (somebody else holds it); and everyone is ready by the usual rules. Returns the
-- monster that is being finished, or nil and why not.
function SQUAD_CAMPX.earlyPullFoe(player, c, puller, trusts)
    local at = player:getCharVar('SQUAD_PULL_AT_HP')
    if at <= 0 or c.paused then
        return nil, nil
    end

    local n, _, targ = SQUAD_CAMPX.foes(player, c)
    if n ~= 1 then
        return nil, n > 1 and string.format('next pull at %d%%: %d monsters are still on the party', at, n) or nil
    end

    local foe = nil
    pcall(function()
        for _, trust in ipairs(trusts) do
            local t = trust:isEngaged() and trust:getTarget() or nil
            if t ~= nil and t:getTargID() == targ then
                foe = t
            end
        end
    end)

    if foe == nil or not foe:isAlive() then
        return nil, nil
    end

    if foe:getHPP() > at then
        return nil, string.format('next pull at %d%%: %s is at %d%%', at, foe:getName(), foe:getHPP())
    end

    local onPuller = false
    pcall(function()
        local t = foe:getTarget()
        onPuller = t ~= nil and t:getID() == puller:getID()
    end)
    if onPuller then
        return nil, string.format('next pull at %d%%: %s is on the puller', at, foe:getName())
    end

    local why = SQUAD_CAMPX.notReady(player, trusts)
    if why ~= nil then
        return nil, 'next pull at ' .. at .. '%: waiting, ' .. why
    end

    return foe, nil
end

-- What the puller may go for: c.want holds one or more monster names, comma separated.
local function campWants(c)
    local list = {}
    if c == nil or c.want == nil then
        return list
    end

    for name in tostring(c.want):gmatch('[^,]+') do
        name = name:match('^%s*(.-)%s*$')
        if name ~= '' then
            list[#list + 1] = name
        end
    end

    return list
end

local function campNameMatches(a, b)
    return tostring(a):lower():gsub('_', ' ') == tostring(b):lower():gsub('_', ' ')
end

local function campWantLabel(c)
    local list = campWants(c)
    if #list == 0 then
        return nil
    end

    local out = {}
    for _, name in ipairs(list) do
        out[#out + 1] = tostring(name):gsub('_', ' ')
    end

    return table.concat(out, ', ')
end

-- Links: monsters of the same kind close together come as a group when one is pulled. The puller counts the ones around a
-- target and leaves a target with more than `max` of them beside it (global: squad.lua is at the local limit).
SQUAD_LINK = SQUAD_LINK or { on = true }
-- (set every load, so a reload applies them) 2026-11-19: Nishiko kept pulling links. Now a target is skipped when ANY same-kind
-- monster is within `radius`, or any other monster is within `near` (they wake to the fight, or link by family); the nearest clean one wins.
SQUAD_LINK.radius = 20
SQUAD_LINK.max = 0
SQUAD_LINK.near = 12

function squadLinkPool(zone)
    local pool = {}
    pcall(function()
        for _, m in ipairs(zone:getMobs() or {}) do
            if m:isAlive() and not m:isEngaged() then
                local pos = m:getPos()
                pool[#pool + 1] = { id = m:getID(), name = m:getName(), x = pos.x, z = pos.z }
            end
        end
    end)

    return pool
end

function squadLinkCount(pool, mob, pos)
    local n, name, id, R = 0, mob:getName(), mob:getID(), SQUAD_LINK.radius
    for _, o in ipairs(pool) do
        if o.id ~= id then
            local dx, dz = o.x - pos.x, o.z - pos.z
            local d2 = dx * dx + dz * dz
            if (o.name == name and d2 <= R * R) or d2 <= (SQUAD_LINK.near or 12) ^ 2 then
                n = n + 1
            end
        end
    end

    return n
end

-- the next monster for the puller: in range of camp, the right level, nobody else's, nearest to camp first
-- (2026-11-22, Hasuko, FalconX51, Yenkei: "conflicting info from what level it will pull") The level the pull window is
-- counted from: the lowest of you and your living squad mates (since 2026-11-19, so a pull is fair for everyone who
-- has to fight it). The chat lines said "your level" and showed your own, so a party with lower mates looked stuck.
-- Returns the level and whose it is. Global: squad.lua is at the local limit.
function squadCampBase(player)
    local lvl, who = player:getMainLvl(), player:getName()
    -- (2026-12-05, Discord notsensible: a lv53 mate in a lv74 party made the window "up to level 77") !squad camp levels from
    -- you: char var SQUAD_PULL_FROM 1 counts the window from your level; 0 (the default) from the lowest in the party, as before
    if player:getCharVar('SQUAD_PULL_FROM') == 1 then
        return lvl, who
    end

    pcall(function()
        for _, t in ipairs(squadTrusts(player)) do
            if t:isAlive() and t:getMainLvl() > 0 and t:getMainLvl() < lvl then
                lvl, who = t:getMainLvl(), t:getPacketName()
            end
        end
    end)

    return lvl, who
end

-- "level 12-20 (counted from Aster, the lowest in your party at 18)" for the chat lines about the window
function squadCampWindowText(player, low, high)
    local lvl, who = squadCampBase(player)
    if low == nil or high == nil then
        low, high = squadCampLevels(player)
    end

    local text = string.format('level %d-%d', math.max(1, lvl + low), math.max(1, lvl + high))
    if who ~= player:getName() then
        text = text .. string.format(' (counted from %s, the lowest in your party at %d)', who, lvl)
    end

    return text
end

-- (2026-12-05) what the pull window is counted from, for the chat lines: "your level" or "the lowest level in your party"
function SQUAD_CAMPX.fromText(player)
    return player:getCharVar('SQUAD_PULL_FROM') == 1 and 'your level' or 'the lowest level in your party'
end

-- (2026-12-05, servermenu 1.59) plvlfrom|<1 = counted from you, 0 = from the lowest in the party>|<that level>|<whose>
function SQUAD_CAMPX.fromLine(player)
    local lvl, who = squadCampBase(player)
    return string.format('squadpanel:plvlfrom|%d|%d|%s', player:getCharVar('SQUAD_PULL_FROM') == 1 and 1 or 0, lvl,
        (tostring(who or ''):gsub('[|%c]', '')))
end

local function campPick(player, c)
    local zone = player:getZone()
    if zone == nil then
        return nil
    end

    local others = {}
    for _, p in ipairs(zone:getPlayers() or {}) do
        local inParty = false
        for _, member in pairs(player:getPartyWithTrusts()) do
            if member:getID() == p:getID() then
                inParty = true
            end
        end

        if not inParty then
            others[#others + 1] = p:getPos()
        end
    end

    -- 2026-11-19: the level window is measured from the weakest one in the party, not from you (Nishiko pulled a level 46 Doom Scorpion
    -- onto a level 40 squad because you are higher): a pull has to be fair for everyone who has to fight it
    local lvl = squadCampBase(player)

    local range = campRange(player)
    local wants = campWants(c)
    local best, bestD = nil, math.huge
    local avoid = SQUAD_CAMPX.linkAvoid(player)
    local linkPool = (SQUAD_LINK.on or avoid > 0) and squadLinkPool(zone) or {}
    local skippedLinks = 0
    c.avoidedLinks = 0
    local dg = { alive = 0, kind = 0, range = 0, others = 0 }
    for _, mob in ipairs(zone:getMobs() or {}) do
        local ok, usable = pcall(function()
            if not mob:isAlive() or mob:isNM() or mob:isEngaged() then
                return false
            end

            if xi.allegiance and xi.allegiance.MOB and mob:getAllegiance() ~= xi.allegiance.MOB then
                return false
            end

            -- the kinds you picked in the menu (any level up to a little above yours), or the usual level window
            local ml = mob:getMainLvl()
            if #wants > 0 then
                if ml > lvl + CAMP_WANT_ABOVE then
                    return false
                end

                local name = mob:getName()
                for _, wanted in ipairs(wants) do
                    if campNameMatches(name, wanted) then
                        return true
                    end
                end

                return false
            end

            local low, high = squadCampLevels(player)
            return ml >= lvl + low and ml <= lvl + high
        end)
        if ok and usable then
            local pos = mob:getPos()
            local d = campDistance(c, pos)
            if math.abs(pos.y - c.y) > CAMP_MAX_DY then
                d = math.huge -- (another floor)
            end

            dg.kind = dg.kind + 1
            if d <= range then
                dg.range = dg.range + 1
            end

            -- 2026-11-19: a monster whose pull ran far off the leash (a detour round a ledge or wall) is left alone for two minutes
            if c.skip ~= nil and (c.skip[mob:getID()] or 0) > os.time() then
                d = math.huge
            end

            if d <= range then
                local free = true
                for _, op in ipairs(others) do
                    local dx, dz = op.x - pos.x, op.z - pos.z
                    if dx * dx + dz * dz < CAMP_OTHERS_SPACE * CAMP_OTHERS_SPACE then
                        free = false
                    end
                end

                -- 2026-11-19: the puller goes for the CLOSEST monster. One that would link counts as farther away by SQUAD_LINK.penalty yalms
                -- (25), so a clean one is taken only when it is not much farther than the closest; a linked one is never a hard "no".
                local score = d
                -- (2026-12-03) Avoid links on: no monster with another one within that many yalms
                if free and avoid > 0 then
                    local okN, near = pcall(SQUAD_CAMPX.neighbours, linkPool, mob, pos, avoid)
                    if okN and near > 0 then
                        free = false
                        c.avoidedLinks = c.avoidedLinks + 1
                    end
                end

                if free and SQUAD_LINK.on then
                    local okL, links = pcall(squadLinkCount, linkPool, mob, pos)
                    if okL and links > SQUAD_LINK.max then
                        score = score + (SQUAD_LINK.penalty or 25)
                        skippedLinks = skippedLinks + 1
                    end
                end

                -- (2026-11-28, Discord "Squad Members pulling from below ground", Beadeaux) a monster the camp has no walkable
                -- way to, or only a way far longer than the straight line (a room under the floor), is not picked. Only asked of
                -- the one that would be picked (a few path searches per pick); SquadPathLength missing or unsure: as before.
                if free and score < bestD and type(rawget(_G, 'SquadPathLength')) == 'function' then
                    local okP, walk = pcall(SquadPathLength, player, c.x, c.y, c.z, pos.x, pos.y, pos.z)
                    if okP and type(walk) == 'number' and (walk == -1 or (walk >= 0 and walk > math.max(d * 2.5, d + 40))) then
                        free = false
                        dg.unreachable = (dg.unreachable or 0) + 1
                    end
                end

                if free and score < bestD then
                    best, bestD = mob, score
                end
            end
        end
    end

    if best == nil then
        -- (2026-11-19) why nothing was picked: how many monsters matched the kind or level window, and how many of those are inside the range
        local nowT = os.time()
        if nowT - (SQUAD_PICKDIAG or 0) >= 15 then
            SQUAD_PICKDIAG = nowT
            print(string.format('[squad] pull: nothing to pull: %d match the kind or level window (party level %d, window %s), %d of them within %d yalms of camp, %d skipped as links',
                dg.kind, lvl, (#wants > 0) and ('kinds ' .. table.concat(wants, ',') .. ' up to +' .. CAMP_WANT_ABOVE) or table.concat({ squadCampLevels(player) }, '..', 1, 2), dg.range, range, skippedLinks))
        end
    end

    if best == nil and skippedLinks > 0 then
        print(string.format('[squad] pull: %d target(s) skipped, too many of the same kind close together (they link)', skippedLinks))
    end

    return best
end

local function campSay(player, mate, text)
    -- The puller can be gone by the time a line is said (died, dismissed,
    -- zoned out). printToPlayer with a nil name is what threw inside the TICK
    -- listener at 06:18, so a missing mate falls back to an unnamed line.
    local name = nil
    if mate ~= nil then
        pcall(function()
            name = mate:getPacketName()
        end)
    end

    if name then
        player:printToPlayer(text, 4, name)
    else
        player:printToPlayer(text)
    end
end
SQUAD_CAMPX.say = campSay -- (2026-12-03: SQUAD_CAMPX.wait, above, names what the puller waits for)

-----------------------------------
-- Skillchains, the way a party did them: one melee mate opens (only when someone else, you included, has the TP to
-- close), the others hold their TP (up to 2000) for an opening and close it about 3 seconds after it lands, with the
-- best chain they have. Your own weapon skills open for them too. A lone melee mate holds for yours (up to 1500).
-- The opener calls it in party chat, so you can close it yourself. Mages magic burst (their job rules).
-----------------------------------
local SC_MELEE    = { [1] = true, [2] = true, [5] = true, [6] = true, [7] = true, [8] = true, [9] = true, [12] = true, [13] = true,
                      [14] = true, [16] = true, [17] = true, [18] = true }
local SC_HOLD     = 1500  -- a closer weapon skills anyway at this much TP (was 2000)
local SC_HOLD_ONE = 1500  -- a lone melee mate (holding for yours)
local SC_ROLE     = { opener = 1, closer = 2, alone = 3 }
local wsNames     = nil

local function wsName(id)
    if wsNames == nil then
        wsNames = {}
        for key, value in pairs(xi.weaponskill or {}) do
            wsNames[value] = (key:lower():gsub('_', ' '):gsub('(%a)([%w]*)', function(a, b) return a:upper() .. b end))
        end
    end

    return wsNames[id] or 'a weapon skill'
end

-- who opens and who closes (every few seconds while fighting): the first melee mate opens (a Red Mage only if no one
-- else can), the rest close
local function skillchainRoles(player)
    local melee = {}
    local customClosers = 0
    for _, trust in ipairs(squadTrusts(player)) do
        local ownTp = trust:getLocalVar('SQUAD_WSTP') -- set with !squad ws <slot> <tp>: this mate keeps its own timing
        if trust:isAlive() and trust:getLocalVar('SQUAD_WSC') > 0 then
            -- (Gambits weapon skill settings, squad_ws.lua) a Custom mate keeps its own setting; one that closes still lets a
            -- lone melee mate open for it
            if trust:getLocalVar('SQUAD_WSC_CLOSE_TP') > 0 then
                customClosers = customClosers + 1
            end
        elseif trust:isAlive() and ownTp > 0 then
            local role = 100 + math.floor(ownTp / 100)
            if trust:getLocalVar('SQUAD_SC_ROLE') ~= role then
                trust:setLocalVar('SQUAD_SC_ROLE', role)
                pcall(function()
                    if ownTp >= 1500 then
                        trust:setTrustTPSkillSettings(ai.tp.CLOSER_UNTIL_TP, ai.s.HIGHEST, ownTp)
                    else
                        trust:setTrustTPSkillSettings(ai.tp.ASAP, ai.s.HIGHEST, 0) -- (the game's lowest is 1000 TP)
                    end
                end)
            end
        elseif trust:isAlive() and SC_MELEE[trust:getMainJob()] then
            melee[#melee + 1] = trust
        end
    end

    table.sort(melee, function(a, b)
        local ar, br = a:getMainJob() == 5 and 1 or 0, b:getMainJob() == 5 and 1 or 0
        if ar ~= br then
            return ar < br
        end

        return a:getLocalVar('SQUAD_ID') < b:getLocalVar('SQUAD_ID')
    end)

    for i, trust in ipairs(melee) do
        local role = (#melee == 1 and customClosers == 0 and SC_ROLE.alone) or (i == 1 and SC_ROLE.opener) or SC_ROLE.closer
        if trust:getLocalVar('SQUAD_SC_ROLE') ~= role then
            trust:setLocalVar('SQUAD_SC_ROLE', role)
            pcall(function()
                if role == SC_ROLE.opener then
                    trust:setTrustTPSkillSettings(ai.tp.OPENER, ai.s.HIGHEST, 1000)
                elseif role == SC_ROLE.closer then
                    trust:setTrustTPSkillSettings(ai.tp.CLOSER_UNTIL_TP, ai.s.HIGHEST, SC_HOLD)
                else
                    trust:setTrustTPSkillSettings(ai.tp.CLOSER_UNTIL_TP, ai.s.HIGHEST, SC_HOLD_ONE)
                end
            end)
        end
    end
end

local function skillchainTick(mob)
    local player = mob:getMaster()
    if player == nil or player:getObjType() ~= xi.objType.PC then
        return
    end

    local now = os.time()
    if now < mob:getLocalVar('SQUAD_SC_AT') then
        return
    end

    mob:setLocalVar('SQUAD_SC_AT', now + 4)
    skillchainRoles(player)
end

-- a mate's weapon skill landed: it opened a chain (tell the party, so you can close it) or closed one
local function skillchainCall(mob, target, skill)
    local player = mob:getMaster()
    if player == nil or target == nil then
        return
    end

    local ok, tier = pcall(function()
        local effect = target:getStatusEffect(xi.effect.SKILLCHAIN)
        return effect and effect:getTier() or -1
    end)
    if not ok or tier ~= 0 then
        return -- (it closed one: the game itself says "Skillchain: ...")
    end

    local now = os.time()
    if now < mob:getLocalVar('SQUAD_SC_SAID') then
        return
    end

    mob:setLocalVar('SQUAD_SC_SAID', now + 8)
    local name = wsName(skill and skill.getID and skill:getID() or 0)
    campSay(player, mob, ({ 'Opening with %s, close it!', '%s, go!', 'Opener: %s' })[math.random(1, 3)]:format(name))
end

local function campStop(puller)
    puller:setLocalVar('SQUAD_PULL_PHASE', 0)
    puller:setLocalVar('SQUAD_PULL_TARGET', 0)
end

-- A monster that casts or shoots stops short of the camp. far = how far from camp it may stand before the puller runs past the
-- camp to bring it in, past = how far beyond the camp that run goes, near = close enough to the camp, max = tries per pull,
-- timeout = seconds. (global: squad.lua is at the local limit)
SQUAD_HOLD = SQUAD_HOLD or {}
SQUAD_DRAG = SQUAD_DRAG or { on = true, far = 14, past = 16, near = 10, max = 2, timeout = 14 }

-- why the camp is not pulling (map log, at most every 10 s)
function squadCampWhy(c, text)
    local now = os.time()
    if now >= (c.whyAt or 0) then
        c.whyAt = now + 10
        print('[squad] camp: ' .. text)
    end
end

-- once a second (from the mates' ticks): the puller's next pull, when the camp is quiet and everyone is ready
local function campTick(mob)
    -- GAMBITS_SEAM v1 (move gate): camp_tick
    if mob:getLocalVar('GAMBITS_OWNED') ~= 0 then return end
    local player = mob:getMaster()
    if player == nil or player:getObjType() ~= xi.objType.PC then
        return
    end

    local c = camps[player:getID()]
    local now = os.time()
    if c == nil or now < (c.nextTick or 0) then
        return
    end

    c.nextTick = now + 1
    SQUAD_CAMPX.push(player) -- (F7) the menu's compact controls: what changed since the last tick
    if player:getZoneID() ~= c.zone then
        camps[player:getID()] = nil
        player:setLocalVar('SQUAD_CAMP_FOCUS', 0)
        campApplyAll(player)
        say(player, 'Camp lifted: you left the area. Your squad follows you again.')
        SQUAD_CAMPX.push(player, true)
        return
    end

    -- 2026-11-19: a zone with floors (Crawlers' Nest): when you stand on another floor than the camp for a few seconds (not mid pull or fight),
    -- the camp moves to where you are, and the menu's monster list and the pulls follow that floor. Same settings, same Start / Pause state.
    local okF = pcall(function()
        local py = player:getYPos()
        if c.state ~= 'pulling' and not player:isEngaged() and math.abs(py - c.y) > CAMP_MAX_DY then
            c.floorAt = c.floorAt or now
            if now - c.floorAt >= 6 then
                c.x, c.y, c.z = player:getXPos(), py, player:getZPos()
                c.floorAt = nil
                campApplyAll(player)
                say(player, 'Camp moved to the floor you are on. The monsters around you are the ones it pulls now.')
            end
        else
            c.floorAt = nil
        end
    end)

    if c.puller == 0 then
        squadCampWhy(c, 'puller is set to you (!squad camp puller <slot> to give it to a mate)')
        return -- (you pull: the mates hold and fight what you bring)
    end

    local trusts = squadTrusts(player)
    local puller
    for _, trust in ipairs(trusts) do
        if trust:getLocalVar('SQUAD_ID') == c.puller then
            puller = trust
        end
    end

    if puller == nil or not puller:isAlive() then
        c.state = 'idle'
        squadCampWhy(c, string.format('the puller (mate id %s) is not out or is down; mates out: %d', tostring(c.puller), #trusts))
        return
    end

    -- (2026-12-01, Discord Josh / FalconX51) the camp's focus (trust_controller.cpp campFocus): when it is dead or gone, the
    -- monster the last pull brought takes over (an early pull's new one, once the old one is down), else none
    pcall(function()
        local f = c.focusEnt
        if f ~= nil and not (f:isAlive() and f:isEngaged()) then
            local nextF = c.targetEnt
            if nextF ~= nil and nextF ~= f and c.state ~= 'pulling' and nextF:isAlive() and nextF:isEngaged() then
                c.focusEnt = nextF
            else
                c.focusEnt = nil
            end

            player:setLocalVar('SQUAD_CAMP_FOCUS', c.focusEnt ~= nil and c.focusEnt:getTargID() or 0)
        end
    end)

    if c.state == 'pulling' then
        -- (diagnostics for the map log, every 3 seconds: where the puller is and how fast it moves)
        if now >= (c.logAt or 0) then
            pcall(function()
                local pp, t = puller:getPos(), c.targetEnt
                local tp = t and t:getPos()
                local moved = c.lastPos and math.sqrt((pp.x - c.lastPos.x) ^ 2 + (pp.z - c.lastPos.z) ^ 2) or 0
                print(string.format('[squad] pull: %s phase %d, %.0f yalms to %s (engaged %s), %.0f from camp, moved %.1f yalms in %ds, engaged %s',
                    puller:getPacketName(), puller:getLocalVar('SQUAD_PULL_PHASE'), tp and math.sqrt((pp.x - tp.x) ^ 2 + (pp.z - tp.z) ^ 2) or -1,
                    t and t:getName() or '?', t and tostring(t:isEngaged()) or '?', campDistance(c, pp), moved, now - (c.lastLogAt or now),
                    tostring(puller:isEngaged())))
                c.lastPos, c.lastLogAt = pp, now
            end)
            c.logAt = now + 3
        end

        -- 2026-11-19 leash: a puller that has strayed this far past the pull range is taking a long way round (a ledge, a wall, a
        -- drop); that is where mates fell off. Give the pull up, run for camp, and leave that monster alone for two minutes.
        do
            local okL, farL = pcall(function() return campDistance(c, puller:getPos()) end)
            if okL and farL ~= nil and farL > campRange(player) + 25 and puller:getLocalVar('SQUAD_PULL_PHASE') == 1 then
                if c.targetEnt ~= nil then
                    c.skip = c.skip or {}
                    c.skip[c.targetEnt:getID()] = now + 120
                end

                campStop(puller)
                c.state, c.nextPull = 'idle', now + 10
                campSay(player, puller, 'too far round, coming back')
                print(string.format('[squad] pull: %s is %.0f yalms from camp, past the leash; giving this one up', puller:getPacketName(), farL))
                return
            end
        end

        -- Being chewed on while dragging a monster home is what killed the
        -- puller: give the pull up and run for camp instead.
        local hpPct = percentOf(puller, 'getHP', 'getMaxHP')
        if hpPct < CAMP_PULL_FLEE_HP then
            campStop(puller)
            c.state, c.nextPull = 'idle', now + 20
            campSay(player, puller, 'too hurt, dropping it - help')
            print(string.format('[squad] pull: %s at %d%% HP, dropped the pull and headed back', puller:getPacketName(), hpPct))
            return
        end

        -- (2026-12-01, Discord Quaiton; the owner's choice: drop the pull) a monster comes for the party at camp while the
        -- puller is still on its way out: it gives the pull up, comes back and helps; the next pull waits until the camp is
        -- clear, as after any fight. foesBase: the fewest monsters on the party since this pull began (an early pull's monster
        -- being finished counts there), so only a new one counts. On the way back with the monster (phase 2) it carries on.
        local pulledOn = false -- (the pulled monster itself just took the bait: the map server turns that into phase 2)
        pcall(function() pulledOn = c.targetEnt ~= nil and c.targetEnt:isEngaged() end)
        if puller:getLocalVar('SQUAD_PULL_PHASE') == 1 and not c.dragging and not pulledOn then
            local n, name = SQUAD_CAMPX.foes(player, c)
            c.foesBase = math.min(c.foesBase or n, n)
            if n > c.foesBase then
                campStop(puller)
                pcall(function() puller:disengage() end)
                c.state, c.since, c.nextPull, c.foesBase = 'fighting', now, now + 5, nil
                SQUAD_HOLD[player:getID()] = nil
                campSay(player, puller, 'camp is under attack, coming back to help')
                print(string.format('[squad] pull: %s dropped the pull, %s is on the party at camp', puller:getPacketName(), tostring(name)))
                return
            end
        end

        local phase = puller:getLocalVar('SQUAD_PULL_PHASE')
        local D = SQUAD_DRAG
        -- The mates at camp stand their ground until the monster is at camp: nobody runs out to catch it.
        do
            local foe, far = c.targetEnt, true
            pcall(function()
                far = foe ~= nil and foe:isAlive() and campDistance(c, foe:getPos()) > D.near
            end)
            if far then
                SQUAD_HOLD[player:getID()] = { puller = c.puller, untilT = now + 2 }
                -- (F5/B1, 2026-11-25) only a mate that went out for the monster being pulled is called back; a mate still finishing
                -- the last one (an early pull) or fighting a link at camp keeps at it
                for _, trust in ipairs(trusts) do
                    if trust:getLocalVar('SQUAD_ID') ~= c.puller and trust:isEngaged() then
                        local onPulled = true
                        pcall(function()
                            local t = trust:getTarget()
                            onPulled = foe == nil or t == nil or t:getID() == foe:getID()
                        end)
                        if onPulled then
                            pcall(function() trust:disengage() end)
                        end
                    end
                end
            else
                SQUAD_HOLD[player:getID()] = nil
            end
        end
        if c.dragging then
            -- Running past the camp so a monster that stopped short (a ranged or magic one) follows to the party.
            local foe, near = c.targetEnt, false
            pcall(function()
                near = foe == nil or not foe:isAlive() or campDistance(c, foe:getPos()) <= D.near
            end)
            if phase == 0 or near or now - (c.dragSince or now) > D.timeout then
                c.dragging = nil
                campApply(player, puller) -- the real camp again
                puller:setLocalVar('SQUAD_PULL_PHASE', 2) -- and back to it with the monster, then he engages it like after any pull
                print(string.format('[squad] pull: %s finished the drag after %ds (monster near camp: %s), heading back to camp', puller:getPacketName(),
                    now - (c.dragSince or now), tostring(near)))
            end

            return
        end

        if phase == 0 then
            -- back at camp. A monster that stopped short of it (it casts or shoots from a distance) is not brought home
            -- yet: the puller runs past the camp, on the far side from the monster, and it follows to the party.
            local foe, drag = c.targetEnt, false
            pcall(function()
                if D.on and foe ~= nil and foe:isAlive() and foe:isEngaged() and (c.drags or 0) < D.max and now - (c.pullStart or now) < 120 then
                    local fp = foe:getPos()
                    local dx, dz = c.x - fp.x, c.z - fp.z
                    local len = math.sqrt(dx * dx + dz * dz)
                    if len > D.far then
                        local px, pz = c.x + dx / len * D.past, c.z + dz / len * D.past
                        puller:setLocalVar('SQUAD_CAMP_X', campEncode(px))
                        puller:setLocalVar('SQUAD_CAMP_Y', campEncode(c.y))
                        puller:setLocalVar('SQUAD_CAMP_Z', campEncode(pz))
                        puller:setLocalVar('SQUAD_PULL_PHASE', 2)
                        c.dragging, c.dragSince, c.drags, drag = true, now, (c.drags or 0) + 1, true
                        print(string.format('[squad] pull: %s is home but %s stopped %.0f yalms from camp, running past the camp to bring it in',
                            puller:getPacketName(), foe:getName(), len))
                    end
                end
            end)
            if drag then
                return
            end

            c.drags = nil
            c.state, c.since = 'fighting', now -- back at camp with it (or it is gone)
            -- (2026-12-01) the monster brought is the camp's focus, unless the one before (an early pull) is still being fought
            pcall(function()
                local old, foe = c.focusEnt, c.targetEnt
                if (old == nil or not (old:isAlive() and old:isEngaged())) and foe ~= nil and foe:isAlive() then
                    c.focusEnt = foe
                    player:setLocalVar('SQUAD_CAMP_FOCUS', foe:getTargID())
                end
            end)
            -- (2026-11-23, Eureka629; the user's choice: the squad takes what the puller brings) the monster brought to camp is
            -- the squad's fight even while you rest or keep your weapon away: everyone stands up and goes in, the tank
            -- included (it provokes as soon as it is engaged), the same order !squad attack gives
            pcall(function()
                local foe = c.targetEnt
                if foe ~= nil and foe:isAlive() and not player:isEngaged() and player:getLocalVar('SQUAD_ATTACK_TARGET') == 0 then
                    player:setLocalVar('SQUAD_ATTACK_TARGET', foe:getTargID())
                    player:setLocalVar('SQUAD_ATTACK_ZONE', player:getZoneID())
                    player:setLocalVar('SQUAD_ATTACK_SEEN', os.time())
                    for _, trust in ipairs(trusts) do
                        if trust:isAlive() and trust:getAnimation() == xi.animation.HEALING then
                            trust:setAnimation(xi.animation.NONE)
                        end
                    end
                end
            end)
            print(string.format('[squad] pull: %s is back (or the target is gone) after %ds', puller:getPacketName(), now - (c.pullStart or now)))
        elseif now - c.since > CAMP_PULL_TIMEOUT then
            campStop(puller)
            c.state, c.nextPull = 'idle', now + 10
            campSay(player, puller, 'cant get to it, coming back')
            print(string.format('[squad] pull: %s gave up after %ds', puller:getPacketName(), now - (c.pullStart or now)))
        end

        return
    end

    local busy, busyWho = player:isEngaged(), player:isEngaged() and 'you' or nil
    for _, trust in ipairs(trusts) do
        if trust:isEngaged() then
            busy = true
            busyWho = busyWho or trust:getPacketName()
        end
    end

    -- (B1, 2026-11-25) a link or a monster's pet still on the party at camp is a fight too, even with nobody engaged yet:
    -- no new pull until it is dealt with (the mates take it on: CampThreat in trust_controller.cpp)
    local foesN, foeName = SQUAD_CAMPX.foes(player, c)
    if not busy and foesN > 0 then
        busy, busyWho = true, nil
        c.foeName = foeName
    end

    local early = nil
    if busy then
        -- (F5) the next pull may start while the squad finishes this monster (SQUAD_PULL_AT_HP)
        local whyEarly
        early, whyEarly = SQUAD_CAMPX.earlyPullFoe(player, c, puller, trusts)
        if early == nil then
            c.state = 'fighting'
            SQUAD_CAMPX.notWaiting(player, c)
            if busyWho ~= nil then
                squadCampWhy(c, whyEarly or string.format('not pulling: %s is still engaged', tostring(busyWho)))
            else
                squadCampWhy(c, string.format('not pulling: %s is still on the party at camp (%d left)', tostring(c.foeName), foesN))
            end

            return
        end
    end

    if c.state == 'fighting' and early == nil then
        c.state, c.nextPull = 'idle', now + math.random(CAMP_PULL_GAP[1], CAMP_PULL_GAP[2])
    end

    if early == nil and now < (c.nextPull or 0) or c.paused then
        if c.paused then
            squadCampWhy(c, 'not pulling: the camp is paused')
        end

        return
    end

    -- everyone ready? (nobody on his feet hurt, the mates and bot players with MP have some; a player who sits down to
    -- rest is not waited for: squadCampWaitsFor)
    local everyone = {}
    for _, member in pairs(player:getPartyWithTrusts() or {}) do
        everyone[#everyone + 1] = member
    end

    if #everyone == 0 then
        everyone = { player }
    end

    for _, member in ipairs(everyone) do
        if member:getObjType() == xi.objType.PC and squadCampWaitsFor(player, member) then
            local who = member:getID() == player:getID() and 'you' or member:getName()
            local needHp = SQUAD_CAMPX.readyHp(player)
            SQUAD_CAMPX.wait(player, c, puller, 'pc' .. member:getID(), string.format('waiting for %s: HP %d%%%s', who,
                percentOf(member, 'getHP', 'getMaxHP'), player:getCharVar('SQUAD_CAMP_WAIT') == 1
                    and string.format(', MP %d%% (camp wait is on: full HP/MP, not resting)', percentOf(member, 'getMP', 'getMaxMP'))
                    or string.format(' (needs %d%%, !squad camp readyhp)', needHp)))
            if percentOf(member, 'getHP', 'getMaxHP') < needHp then
                SQUAD_CAMPX.topUp(player, c, member) -- (2026-12-04) a healer mate cures them
            end

            c.nextPull = now + 5
            return
        end
    end

    -- (B10, 2026-11-27) you (or your second character) as the healer: White Mage main job, below the Healer MP setting, resting
    -- or not. Before, only the mates counted, so a WHM player at 0 MP got the next pull.
    local hName, hMp, hNeed = SQUAD_CAMPX.personHealerShort(player)
    if hName then
        SQUAD_CAMPX.wait(player, c, puller, 'healer' .. tostring(hName),
            string.format('waiting for %s (healer): MP %d%%, needs %d%% (Healer MP)', hName == player:getName() and 'you' or hName, hMp, hNeed))
        c.nextPull = now + 5
        return
    end

    -- (F6, 2026-11-25) the healers' MP need is SQUAD_PULL_HEALER_MP when it is set (SQUAD_CAMPX.mpNeed); unset, CAMP_READY_MP for all
    local healerSet = SQUAD_CAMPX.healerSet(player, trusts)
    for _, trust in ipairs(trusts) do
        local needMp = SQUAD_CAMPX.mpNeed(player, trust, healerSet)
        local needHp = SQUAD_CAMPX.readyHp(player)
        if not trust:isAlive() or percentOf(trust, 'getHP', 'getMaxHP') < needHp or
            (trust:getMaxMP() > 0 and percentOf(trust, 'getMP', 'getMaxMP') < needMp) then
            local name = trust:getPacketName()
            local text
            if not trust:isAlive() then
                text = string.format('waiting for %s: knocked out (raise, or dismiss and call it)', name)
            else
                text = string.format('waiting for %s: HP %d%% MP %d%% (needs %d%% HP, %d%% MP%s)', name, percentOf(trust, 'getHP', 'getMaxHP'),
                    percentOf(trust, 'getMP', 'getMaxMP'), needHp, needMp, healerSet and healerSet[trust:getID()] and ', Healer MP' or '')
                if percentOf(trust, 'getHP', 'getMaxHP') < needHp then
                    SQUAD_CAMPX.topUp(player, c, trust) -- (2026-12-04) a healer mate cures it
                end
            end

            SQUAD_CAMPX.wait(player, c, puller, 'mate' .. trust:getID(), text)
            c.nextPull = now + 5
            return
        end
    end

    local target = campPick(player, c)
    if target == nil then
        c.nextPull = now + 10
        -- (2026-12-03) the menu showed "Ready" while the camp waited for monsters to come back: now it says so, and party chat
        -- repeats it every few minutes, with the monsters skipped for links when Avoid links is on
        local wantLabel = campWantLabel(c)
        local okBase, baseLvl, baseWho = pcall(squadCampBase, player)
        local okText, window = pcall(squadCampWindowText, player)
        local linksNote = (c.avoidedLinks or 0) > 0
            and string.format(' (%d skipped: another monster within %d yalms, Avoid links)', c.avoidedLinks, SQUAD_CAMPX.linkAvoid(player)) or ''
        local text
        if wantLabel then
            -- (2026-12-05, Discord notsensible) the level is counted from the lowest in the party: say from whom
            local fromWho = (okBase and baseWho and baseWho ~= player:getName()) and string.format(' (from %s, lv%d)', baseWho, baseLvl) or ''
            text = 'waiting for pops: no ' .. wantLabel .. (okBase and string.format(' up to level %d%s', baseLvl + CAMP_WANT_ABOVE, fromWho) or '') ..
                string.format(' within %d yalms', campRange(player)) .. linksNote
        else
            text = 'waiting for pops: nothing to pull within ' .. campRange(player) .. ' yalms' ..
                (okText and (' (looking for ' .. window .. '; !squad camp levels <below> <above> changes that)') or '') .. linksNote
        end

        SQUAD_CAMPX.wait(player, c, nil, 'pops', text)
        return
    end

    SQUAD_CAMPX.notWaiting(player, c)

    -- 2026-11-19: a puller with Ninjutsu (sub job Ninja) puts up Utsusemi: Ichi before the run out. One try per 20 seconds, so a failed cast never stalls the pull.
    local okU, castU = pcall(function()
        if puller:getSubJob() == 13 and puller:getSubLvl() >= 12 and not puller:hasStatusEffect(xi.effect.COPY_IMAGE)
            and puller:getMP() >= 24 and now >= puller:getLocalVar('SQUAD_UTSU_AT')
        then
            puller:setLocalVar('SQUAD_UTSU_AT', now + 20)
            puller:castSpell(338, puller)
            return true
        end

        return false
    end)
    if okU and castU then
        c.nextPull = now + 4
        return
    end

    -- ... and Monomi: Ichi (Sneak) from sub level 25, so the run out is quiet
    local okM, castM = pcall(function()
        if puller:getSubJob() == 13 and puller:getSubLvl() >= 25 and not puller:hasStatusEffect(xi.effect.SNEAK)
            and puller:getMP() >= 20 and now >= puller:getLocalVar('SQUAD_MONOMI_AT')
        then
            puller:setLocalVar('SQUAD_MONOMI_AT', now + 20)
            puller:castSpell(318, puller)
            return true
        end

        return false
    end)
    if okM and castM then
        c.nextPull = now + 4
        return
    end

    if early ~= nil then
        -- (F5) the puller leaves the fight it is not holding; the others finish it
        if puller:isEngaged() then
            pcall(function() puller:disengage() end)
        end

        pcall(function()
            print(string.format('[squad] pull: early pull, %s is at %d%% (setting %d%%)', early:getName(), early:getHPP(), player:getCharVar('SQUAD_PULL_AT_HP')))
        end)
    end

    puller:setLocalVar('SQUAD_PULL_TARGET', target:getTargID())
    -- (2026-11-28, Discord "Squad Puller Range") every pull starts with its own three shots: the count was kept per monster
    -- id, and a respawned monster has the same id, so after three pulls of one spawn the puller never shot it again and
    -- walked in (only a re-call of the mate cleared it)
    puller:setLocalVar('SQUAD_PULL_SHOT_AT', 0)
    puller:setLocalVar('SQUAD_PULL_SHOTS', 0)
    puller:setLocalVar('SQUAD_PULL_PHASE', 1)
    c.state, c.since, c.foesBase = 'pulling', now, nil
    c.pullStart, c.targetEnt, c.lastPos, c.lastLogAt, c.logAt = now, target, nil, nil, now
    c.pulls = (c.pulls or 0) + 1
    pcall(function()
        print(string.format('[squad] pull: %s (job %d, MP %d) goes for %s (level %d), %.0f yalms from camp', puller:getPacketName(), puller:getMainJob(),
            puller:getMP(), target:getName(), target:getMainLvl(), campDistance(c, target:getPos())))
    end)
    campSay(player, puller, string.format('Pulling >> %s <<', target:getName()))
end

local function campStatus(player)
    local c = camps[player:getID()]
    if c == nil then
        return 'No camp: your squad follows you. Set one here with !squad camp.'
    end

    local who = 'you'
    if c.pullerBot then
        local b = GetPlayerByID(c.pullerBot)
        who = b and (b:getName() .. ' (bot)') or 'a bot who left'
    elseif c.puller ~= 0 then
        for _, trust in ipairs(squadTrusts(player)) do
            if trust:getLocalVar('SQUAD_ID') == c.puller then
                who = trust:getPacketName()
            end
        end
        if who == 'you' then
            who = 'a mate who is not out'
        end
    end

    return string.format('Camp: %d yalms from you, %s pulling%s (%d pulls so far, pull range %d yalms).', math.floor(campDistance(c, player:getPos())), who,
        c.paused and ' (paused)' or '', c.pulls or 0, campRange(player)) .. (campWantLabel(c) and (' Pulling only: ' .. campWantLabel(c)) or '')
end

-- The first time a squad mate comes out as a job, they get basic level 1 gear for it. A marker row (slot 255) in
-- the saved gear remembers that this happened, so taking gear off later does not bring the starter set back.
local STARTER_MARK = 255

-- How long to wait between squad mates when they are all called at once (milliseconds)
local CALL_GAP_MS = 1500
RECALL_WAIT_MS = 4000 -- (global: 200-local limit) after sending mates off, wait this long before calling them again: a mate
                      -- called back at once can show up in plain clothes (the game still has the old one on screen)
ZONE_WAIT_MS = 7000   -- after zoning: the game is still loading the area for a few seconds
SQUAD_SETTLE_SECS = 5 -- (2026-11-30) after a mate comes out, "Out of combat" rules wait this long (more than CALL_GAP_MS)
NEW_MATE_MAX_LEVEL = 12   -- (global: this file is near Lua's 200-local limit) the highest level a new mate may start at

-- The basic level 1 sets come from squad_starter_gear.lua (build_starter_gear.py writes it from your database): the game's own
-- weapon for each job plus plain level 1 armor, never rare/ex or event items. If the file is missing the old picker is used.
local starterLoaded, starterSets = pcall(require, 'modules/custom/lua/squad_starter_gear')
if not starterLoaded or type(starterSets) ~= 'table' then
    print('[squad] squad_starter_gear.lua not found - using the old starter gear picker. Run build_starter_gear.py to create it.')
    starterSets = nil
end

-- The starter weapon (and the Monk's White Belt) is fixed; each armor slot is drawn at random from the plain pieces the job can
-- wear at that level (pools from build_starter_gear.py, levels 1-10), so no two mates start out alike.
local STARTER_POOL_MAX_LEVEL = 10

local function starterGearFor(job, level)
    local fixed = (starterSets ~= nil and starterSets[job]) or BuildStarterGear(job)
    local pools = starterSets ~= nil and type(starterSets.pools) == 'table' and starterSets.pools[job] or nil
    if pools == nil then
        return fixed
    end

    local cap  = math.max(1, math.min(level or 1, STARTER_POOL_MAX_LEVEL))
    local gear = {}
    for slot, itemId in pairs(fixed) do
        gear[slot] = itemId
    end

    for slot, list in pairs(pools) do
        local choices = {}
        for _, entry in ipairs(list) do
            if entry[2] <= cap then
                choices[#choices + 1] = entry[1]
            end
        end

        if #choices > 0 then
            gear[slot] = choices[math.random(#choices)]
        end
    end

    return gear
end

local function ensureStarterGear(player, mate)
    local worn = mate.equip[mate.mjob] or {}
    mate.equip[mate.mjob] = worn

    -- (2026-12-03, D21) level 3: the starter gear once per mate, as real items in its bag (nothing is unlocked)
    if xi.squad.bagGear and xi.squad.bagGear.on(player) then
        if xi.squad.bagGear.starter(player, mate, starterGearFor(mate.mjob, jobLevel(mate, mate.mjob))) > 0 then
            mate.equip = xi.squad.bagGear.outfits(player, mate.id)
            say(player, string.format('%s got its starter gear, in its own bag.', mate.name))
        end

        return
    end

    if worn[STARTER_MARK] ~= nil then
        return
    end

    for slot, itemId in pairs(starterGearFor(mate.mjob, jobLevel(mate, mate.mjob))) do
        if worn[slot] == nil then
            SetSquadEquip(mate.id, mate.mjob, slot, itemId)
            UnlockSquadItem(player:getID(), itemId) -- basic gear is free for the whole squad
            worn[slot] = itemId
        end
    end

    SetSquadEquip(mate.id, mate.mjob, STARTER_MARK, 1)
    worn[STARTER_MARK] = 1
end

-----------------------------------
-- Level sync (v1.7): a mate never comes out above YOUR current level. getMainLvl() already follows the game's own Level Sync,
-- so syncing your party in the game syncs the squad too. A mate whose own level is lower keeps it. Like the game's Level Sync,
-- gear above the synced level is left off while synced. Their own levels and exp are kept; a synced mate still earns exp.
-- When your level changes (level up, job change, Level Sync on or off), the squad is called again at the new level as soon as
-- nobody is fighting.
-----------------------------------
local SYNC_TO_PLAYER   = true
local RESYNC_EVERY_SEC = 5

local itemLevels = {}
local function itemLevel(itemId)
    if itemLevels[itemId] == nil then
        local info = GetSquadItemInfo(itemId)
        itemLevels[itemId] = (info and info.valid and info.level) or 0
    end

    return itemLevels[itemId]
end

local function syncCap(player)
    if not SYNC_TO_PLAYER then
        return nil
    end

    return player:getMainLvl()
end

local resyncSquad -- defined after callMate
function squadInTown(player)               -- (global: 200-local limit) the zone is a town (zone_settings type CITY)
    local ok, mask = pcall(function() return player:getZone():getTypeMask() end)
    return ok and type(mask) == 'number' and mask % 2 == 1
end

local zoneOut = {} -- [player id] = { [squad id] = last seen out (os.time()), mh = true while in your Mog House }: called again after zoning
local restTick    -- defined after callMate

-- The squad in "call all" order (!squad order; char var SQUAD_ORDER holds the slots as digits, e.g. 312)
local function orderedSquad(player, list)
    local code = player:getCharVar('SQUAD_ORDER')
    local out = {}
    for k, mate in ipairs(list) do
        out[k] = mate
    end

    if code <= 0 then
        return out
    end

    local rank, i = {}, 0
    for d in tostring(code):gmatch('%d') do
        i = i + 1
        rank[tonumber(d)] = rank[tonumber(d)] or i
    end

    table.sort(out, function(a, b)
        return (rank[a.slot] or (100 + a.slot)) < (rank[b.slot] or (100 + b.slot))
    end)
    return out
end

-----------------------------------
-- Squad chat (Ollama sidecar): in-character party chat and generated backstories.
-- The Python sidecar in <kit>/squad-chat owns the character sheets, memory and the model. The kit folder comes from
-- kit_paths.lua, which the launcher writes every launch (C:/FFXISOLO if it is missing).
-- This file only passes chat out and plays the replies in party chat.
-----------------------------------
local CHAT_DIR = (function()   -- no new file-level locals: this file is close to Lua's limit of 200
    local ok, paths = pcall(require, 'modules/custom/lua/kit_paths')
    if ok and type(paths) == 'table' and type(paths.kit) == 'string' and paths.kit ~= '' then return paths.kit .. 'squad-chat/' end
    return 'C:/FFXISOLO/squad-chat/'
end)()
local CHAT_IN = CHAT_DIR .. 'in.txt'
local CHAT_OUT = CHAT_DIR .. 'out.txt'
local CHAT_POLL_SEC = 1

-- The stand-in tests load this file without a real server: keep them away from the real bridge files.
local CHAT_ACTIVE = rawget(_G, '__SQUAD_TEST') == nil

xi = xi or {}
xi.squad = xi.squad or {}

-- Co-op (modules/custom/late/coop.lua): a friend's character visiting this world brings its own squad. With a visitor
-- in the party each player's squad is its own (camp, pulls, exp), and a visitor's squad never talks to this world's
-- squad-chat sidecar, which knows one leader: the owner. In a world without visitors both answers below are always
-- "mine" and "not a visitor", so nothing changes there. (Kept on xi.squad: no room for more file-level locals.)
xi.squad.mine = function(player, mate)
    local coop = rawget(xi, 'coop')
    if type(coop) ~= 'table' or type(coop.ownMate) ~= 'function' then
        return true
    end

    return coop.ownMate(player, mate)
end

xi.squad.visitor = function(player)
    local coop = rawget(xi, 'coop')
    if type(coop) ~= 'table' or type(coop.isGuest) ~= 'function' then
        return false
    end

    return coop.isGuest(player) == true
end

-- Exp: is this the player a mate earns through? A mate is paid once per kill (and once per finished page), on its own
-- player's share, the way a player in the party is. Before 2026-11-17 every player-type member near the kill paid
-- every mate again: double with a second character in the party, more with bot players.
xi.squad.pays = function(player, mate)
    local ownerId = 0
    local master = mate:getMaster()
    if type(master) == 'userdata' or type(master) == 'table' then -- (an entity; the stand-in tests use tables)
        ownerId = master:getID()
    end

    if ownerId == 0 then
        ownerId = mate:getLocalVar('MASTER_ID')
    end

    return ownerId ~= 0 and ownerId == player:getID()
end

local function chatClean(text)
    text = tostring(text or '')
    text = string.gsub(text, '[\r\n\t]', ' ')
    text = string.gsub(text, '%z', ' ')
    return text
end

local function chatSend(kind, ...)
    if xi.squad.chatMuted == true then -- (a visitor's !squad command is running: see the end of the command)
        return false
    end

    local parts = { kind }
    for i = 1, select('#', ...) do
        parts[#parts + 1] = chatClean(select(i, ...))
    end

    if not CHAT_ACTIVE then
        local test = rawget(_G, '__SQUAD_TEST')
        if test and test.chatSink then
            test.chatSink(table.concat(parts, '\t')) -- (the stand-in tests read what would go to the sidecar)
        end

        return false
    end

    local handle = io.open(CHAT_IN, 'a')
    if handle == nil then
        return false
    end

    handle:write(table.concat(parts, '\t'), '\n')
    handle:close()
    return true
end

local function chatEnabled(player)
    return player:getCharVar('SQUAD_CHAT_OFF') ~= 1
end

local function chatActiveNames(player)
    local names = {}
    for _, member in pairs(player:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') > 0 and member:isAlive() and xi.squad.mine(player, member) then
            names[#names + 1] = member:getPacketName()
        end
    end

    return table.concat(names, ',')
end

local function chatHasActive(player)
    for _, member in pairs(player:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') > 0 and member:isAlive() and xi.squad.mine(player, member) then
            return true
        end
    end

    return false
end

-- What is happening right now (fight awareness) and the bot players in your party (bots.lua).
local chatFightState = { engaged = false, nextFight = 0, calls = {} }
local chatBotsInParty = {} -- [bot name] = { fights = n }

-- A few real adventure beats go into the sidecar's journal, not just zones and levels.
-- The hook is per player and weak-keyed, so a relog or a new character gets its own listeners.
local chatHookedPlayers = setmetatable({}, { __mode = 'k' })
local function chatHookPlayer(player)
    if chatHookedPlayers[player] then
        return
    end

    chatHookedPlayers[player] = true
    player:addListener('DEFEATED_MOB', 'SQUAD_CHAT_KILL', function(mob)
        if mob == nil then
            return
        end

        local ok, notorious = pcall(function() return mob:isNM() end)
        if ok and notorious then
            chatSend('BATTLE', mob:getName(), 1)
        end
    end)

    player:addListener('DEATH', 'SQUAD_CHAT_DEATH', function()
        chatSend('DEATH', player:getZoneName())
        if type(xi.squad.pack) == 'table' then
            pcall(xi.squad.pack.onPlayerDeath, player)
        end
    end)

    -- Your weapon skills: a mate may cheer (or needle) you. At most one every 20 seconds.
    player:addListener('WEAPONSKILL_USE', 'SQUAD_CHAT_WS', function(entity, target, skill, tp, action, damage)
        local now = os.time()
        if now < (chatFightState.wsAt or 0) then
            return
        end

        chatFightState.wsAt = now + 20
        chatSend('ACT', 'ws', player:getName(), target and target:getName() or '', tonumber(damage) or 0)
    end)

    -- Every kill counts towards the fights a bot player shared with you (for the journal when it leaves).
    player:addListener('DEFEATED_MOB', 'SQUAD_CHAT_SHARED', function(mob)
        for name in pairs(chatBotsInParty) do
            chatBotsInParty[name].fights = chatBotsInParty[name].fights + 1
        end

        if mob ~= nil then
            chatFightState.wonName = mob:getName()
        end
    end)
end

local chatLastZone = nil
local chatLastLevel = nil
local chatLastContext = 0

local function chatPushContext(player)
    chatHookPlayer(player)
    local now = os.time()
    local zone = player:getZoneName()
    local level = player:getMainLvl()
    if zone == chatLastZone and level == chatLastLevel and now - chatLastContext < 15 then
        return
    end

    chatSend('CTX', zone, level, player:isEngaged() and 1 or 0, chatActiveNames(player), player:getName(), player:getRace()) -- name and race: who the mates follow
    chatSend('CHAT_STATE', chatEnabled(player) and 1 or 0)
    chatLastContext = now

    -- The first poll only records where you are; the sidecar should not announce the zone you logged in at.
    if chatLastZone ~= nil and zone ~= chatLastZone then
        chatSend('ZONE', zone)
    end

    if chatLastLevel ~= nil and level ~= chatLastLevel then
        chatSend('LEVEL', level)
    end

    chatLastZone = zone
    chatLastLevel = level
end

local function chatPercent(entity, now, max)
    local ok, value = pcall(function()
        local top = entity[max](entity)
        if top == nil or top <= 0 then
            return -1
        end

        return math.floor(entity[now](entity) * 100 / top)
    end)
    return ok and value or -1
end

-- a callout at most every `every` seconds for the same thing ('lowmp:Kasumi')
local function chatCall(key, every, ...)
    local now = os.time()
    if (chatFightState.calls[key] or 0) > now then
        return
    end

    chatFightState.calls[key] = now + every
    chatSend('ACT', ...)
end

-- Once a second from chatTick: the fight as it goes (FIGHT every 5 s), and the moments worth a line.
local function chatFight(player)
    local now = os.time()
    local engaged = player:isEngaged()
    local target = engaged and player:getTarget() or nil
    if engaged and not chatFightState.engaged then
        chatFightState.wonName = nil
        if target ~= nil then
            chatSend('ACT', 'pull', player:getName(), target:getName())
        end
    elseif not engaged and chatFightState.engaged then
        if chatFightState.wonName ~= nil then
            chatSend('ACT', 'won', player:getName(), chatFightState.wonName)
        end

        chatSend('FIGHT', '', -1, -1, -1, '')
        chatFightState.wonName = nil
    end

    chatFightState.engaged = engaged
    if not engaged then
        return
    end

    local mates = {}
    for _, member in pairs(player:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') > 0 and member:isAlive() and xi.squad.mine(player, member) then
            local name = member:getPacketName()
            local hp, mp = chatPercent(member, 'getHP', 'getMaxHP'), chatPercent(member, 'getMP', 'getMaxMP')
            mates[#mates + 1] = string.format('%s:%d:%d', name, hp, mp)
            if mp >= 0 and mp < 25 then
                chatCall('lowmp:' .. name, 180, 'lowmp', name, target and target:getName() or '')
            end

            if hp >= 0 and hp < 30 then
                chatCall('hurt:' .. name, 60, 'hurt', name, target and target:getName() or '')
            end
        end
    end

    local hp = chatPercent(player, 'getHP', 'getMaxHP')
    if hp >= 0 and hp < 35 then
        chatCall('hurt:' .. player:getName(), 45, 'hurt', player:getName(), target and target:getName() or '')
    end

    if now >= chatFightState.nextFight then
        chatFightState.nextFight = now + 5
        chatSend('FIGHT', target and target:getName() or '', target and chatPercent(target, 'getHP', 'getMaxHP') or -1,
            hp, chatPercent(player, 'getMP', 'getMaxMP'), table.concat(mates, ','))
    end
end

-- Every 30 s from chatTick: the bot players around you (bots.lua, when it is installed), and who joined or left
-- your party, so the mates know them and remember them.
local chatNextWorld = 0
local function chatWorld(player)
    local now = os.time()
    if now < chatNextWorld then
        return
    end

    chatNextWorld = now + 10
    local bots = xi.bots
    if bots == nil or bots.worldFor == nil then
        return
    end

    local ok, world = pcall(bots.worldFor, player)
    if not ok or type(world) ~= 'table' then
        return
    end

    local inParty = {}
    for _, b in ipairs(world.party or {}) do
        inParty[b.name] = true
        if chatBotsInParty[b.name] == nil then
            chatBotsInParty[b.name] = { fights = 0 }
            chatSend('BOTJOIN', b.name, b.job or '', b.level or 0, player:getZoneName())
        end
    end

    for name, info in pairs(chatBotsInParty) do
        if not inParty[name] then
            chatBotsInParty[name] = nil
            chatSend('BOTLEAVE', name, info.fights, player:getZoneName())
        end
    end

    if now >= (chatFightState.worldAt or 0) then
        chatFightState.worldAt = now + 30
        local function list(t)
            local out = {}
            for _, b in ipairs(t or {}) do
                out[#out + 1] = b.job and string.format('%s (%s %d)', b.name, b.job, b.level or 0) or b.name
            end

            return table.concat(out, ',')
        end

        chatSend('WORLD', list(world.near), list(world.friends), world.ls or '', list(world.party))
    end
end

-- a bot player said something in your party (bots.lua): the mates hear it
xi.squad.onBotSay = function(player, botName, text)
    if player == nil or xi.squad.visitor(player) or not chatEnabled(player) or not chatHasActive(player) then
        return
    end

    text = chatClean(text)
    if text ~= '' then
        chatSend('BOTSAY', botName, text)
    end
end

local function chatCountLines()
    if not CHAT_ACTIVE then
        return 0
    end

    local handle = io.open(CHAT_OUT, 'r')
    if handle == nil then
        return 0
    end

    local count = 0
    for _ in handle:lines() do
        count = count + 1
    end

    handle:close()
    return count
end

local chatOutCount = chatCountLines()

local function chatRead(player)
    if not CHAT_ACTIVE then
        return
    end

    local handle = io.open(CHAT_OUT, 'r')
    if handle == nil then
        return
    end

    local lines = {}
    for line in handle:lines() do
        lines[#lines + 1] = line
    end

    handle:close()

    -- The sidecar clears the file when it starts; start over if that happened.
    if chatOutCount > #lines then
        chatOutCount = 0
    end

    -- (2026-11-28, Jaymz: a pile of lines on zone / spawn) lines that waited while no mate was out to read them are
    -- not all said at once: only the newest few
    local first, says = chatOutCount + 1, 0
    for index = #lines, chatOutCount + 1, -1 do
        if string.sub(lines[index], 1, 4) == 'SAY\t' then
            says = says + 1
            if says > 3 then
                first = index + 1
                break
            end
        end
    end

    for index = first, #lines do
        local kind, mate, text = string.match(lines[index], '^(%u+)\t([^\t]*)\t(.*)$')
        if text ~= nil then
            -- Windows text-mode writers can leave a carriage return at the end. The client treats control
            -- characters literally, so strip them before the line goes into party chat.
            text = chatClean(text):gsub('^%s+', ''):gsub('%s+$', '')
        end
        if kind == 'SAY' and mate ~= '' and text ~= '' then
            xi.squad.aiSaidAt = os.time() -- (the pack's fight and idle lines stay quiet while the AI talks)
            -- (a member's answer to something you said on the linkshell goes there: squad_shell.lua; else party chat)
            local channel = type(xi.squad.shell) == 'table' and xi.squad.shell.channelForReply(player, mate) or 4
            player:printToPlayer(text, channel, mate)
            squadPartyEcho(player, text, channel, mate)
            print(string.format('[squad] chat %s: %s', mate, text))
        elseif kind == 'NOTE' and text ~= '' then
            player:printToPlayer('[Squad] ' .. text)
        end
    end

    chatOutCount = #lines
end

local chatNextPoll = 0

local function chatTick(mob)
    if not CHAT_ACTIVE then
        return
    end

    local now = os.time()
    if now < chatNextPoll then
        return
    end

    -- co-op: a visitor's mates leave the chat bridge to the owner's (before the poll is counted as done)
    local coop = rawget(xi, 'coop')
    if type(coop) == 'table' and type(coop.isGuestMate) == 'function' and coop.isGuestMate(mob) then
        return
    end

    chatNextPoll = now + CHAT_POLL_SEC

    local master = mob:getMaster()
    if master == nil then
        master = GetPlayerByID(mob:getLocalVar('MASTER_ID'))
    end

    if master == nil or master:getObjType() ~= xi.objType.PC then
        return
    end

    chatPushContext(master)
    pcall(chatFight, master)
    pcall(chatWorld, master)
    chatRead(master)
end

-- Called by squad.cpp for every party-chat line (after auto-translate is decoded).
xi.squad.onPartyChat = function(player, text)
    if xi.squad.visitor(player) or not chatEnabled(player) or not chatHasActive(player) then
        return
    end

    -- (v0.3.3, G19) a request a squad mate just took ("sneak me") is an order, not conversation: the helper does not answer it a second time
    if xi.squad.lineTaken ~= nil and xi.squad.lineTaken(player, text) then
        return
    end

    text = chatClean(text)
    if text == '' then
        return
    end

    chatSend('CHAT', player:getName(), text)
end

-- (2026-11-22; Truth, the user) squad mates on your linkshell: squad_shell.lua. A line you say on the linkshell goes to
-- the chat helper like a party line when the AI can answer it (chat on, a mate out); true = it went.
xi.squad.shellToAI = function(player, text)
    if not CHAT_ACTIVE or xi.squad.visitor(player) or not chatEnabled(player) or not chatHasActive(player) then
        return false
    end

    text = chatClean(text)
    if text == '' or string.sub(text, 1, 1) == '!' then
        return false
    end

    chatSend('CHAT', player:getName(), text)
    return true
end

do
    local okShell, shellMod = pcall(require, 'modules/custom/lua/squad_shell')
    if okShell and type(shellMod) == 'table' then
        xi.squad.shell = shellMod
    else
        print('[squad] could not load squad_shell.lua - no squad mates on the linkshell: ' .. tostring(shellMod))
    end
end

local nationNames = { [0] = "San d'Oria", [1] = 'Bastok', [2] = 'Windurst' }

local function chatNewMate(name, race, job, level, nation)
    chatSend('NEWMATE', name, race or 1, job or 'WAR', level or 1, nation or "San d'Oria")
end

-- A mate made in the launcher's Squad tab is written straight to the database, so it never goes through
-- !squad new. Send the current roster when you list or call the squad; the sidecar generates a sheet for
-- anyone it has not seen, using the job and level the mate has now.
local function chatRoster(player, squad)
    for _, mate in ipairs(squad) do
        chatSend('ROSTER', mate.name, mate.race > 0 and mate.race or 1, jobNames[mate.mjob] or 'WAR',
            jobLevel(mate, mate.mjob), nationNames[mate.nation] or "San d'Oria")
    end
end

-- Auto-equip (SnkSyndicate's suggestion; the user's design, 2026-11-17): one squad-wide switch, !squad autoequip on.
-- On: each mate wears the best gear you have given the squad that its job and level can use (highest item level
-- first), picked again every time it is called (so after a level up or a job change too). Off: back to choosing by
-- hand, and the gear stays as it was. Choosing a piece by hand turns it off. A global (squad.lua is near Lua's
-- 200-local limit). Two-handed weapons get a grip or nothing in the sub slot, hand-to-hand nothing, one-handed a
-- shield (a ninja: a second weapon); arrows and bolts only with a bow or crossbow of the same kind.
-- (2026-11-18, Bob's idea) Lockstyle: how a mate LOOKS, apart from what it wears. Per mate (every job), the visible slots
-- only (main, sub, ranged, head, body, hands, legs, feet). Char vars SQUAD_LS_<mate id>_<slot> = item id (0 = shows the real
-- gear). Any piece given to the squad that fits the slot can be shown, whatever its level or job, like a player's lockstyle.
-- Globals: squad.lua is at Lua's local limit.
SQUAD_LS_SLOTS = { [0] = true, [1] = true, [2] = true, [4] = true, [5] = true, [6] = true, [7] = true, [8] = true }
function squadLockstyleGet(player, mateId)
    local out, any = {}, false
    for slot in pairs(SQUAD_LS_SLOTS) do
        local item = player:getCharVar(string.format('SQUAD_LS_%d_%d', mateId, slot))
        if item > 0 then
            out[slot], any = item, true
        end
    end
    return out, any
end
function squadLockstyleSet(player, mateId, slot, item)
    player:setCharVar(string.format('SQUAD_LS_%d_%d', mateId, slot), item or 0)
end
function squadLockstyleClear(player, mateId)
    for slot in pairs(SQUAD_LS_SLOTS) do
        squadLockstyleSet(player, mateId, slot, 0)
    end
end

-- (2026-11-27) Gear lock: the slots auto-equip leaves alone, per mate and per job (gear is saved per job). Char var
-- SQUAD_GLOCK_<mate id>_<job> = a mask, bit n = equip slot n. A locked slot keeps what it has, also when that is
-- nothing. Choosing (or taking off) a piece by hand never switches Auto-equip off: with it on, that slot is locked. Globals: squad.lua is at Lua's local limit.
function squadGearLocks(player, mateId, job)
    return player:getCharVar(string.format('SQUAD_GLOCK_%d_%d', mateId, job))
end
function squadGearLocked(player, mateId, job, slot)
    return hasBit(squadGearLocks(player, mateId, job), slot)
end
function squadGearLockSet(player, mateId, job, slot, on)
    local mask = squadGearLocks(player, mateId, job)
    if hasBit(mask, slot) ~= (on == true) then
        mask = mask + (on and 1 or -1) * 2 ^ slot
        player:setCharVar(string.format('SQUAD_GLOCK_%d_%d', mateId, job), mask)
    end
end

-- (2026-11-27) Weapon type: the kind of weapon auto-equip puts in Main and what it puts in Sub, per mate and job. Auto-equip
-- still picks the best piece, but only of that kind (a softer lock than the gear lock, which keeps one piece). Char vars
-- SQUAD_WMAIN_<mate id>_<job> = weapon skill (0 any) and SQUAD_WSUB_<mate id>_<job> = 0 any, 1 shield, 2 grip, 3 empty,
-- 10 + weapon skill = a second weapon (Dual Wield). A choice that cannot go with the Main weapon (a shield beside a
-- two-handed weapon, a second weapon without Dual Wield) gives way to the usual choice for that Main.
SQUAD_WTYPE_MAIN = { any = 0, h2h = 1, handtohand = 1, dagger = 2, sword = 3, greatsword = 4, axe = 5, greataxe = 6, scythe = 7,
    polearm = 8, katana = 9, greatkatana = 10, club = 11, staff = 12 }
SQUAD_WTYPE_SUB = { any = 0, shield = 1, grip = 2, empty = 3, none = 3, dagger = 12, sword = 13, axe = 15, katana = 19, club = 21 }
SQUAD_WTYPE_NAME = { [0] = 'any weapon', 'hand-to-hand', 'dagger', 'sword', 'great sword', 'axe', 'great axe', 'scythe', 'polearm',
    'katana', 'great katana', 'club', 'staff' }
function squadWeaponType(player, mateId, job)
    return player:getCharVar(string.format('SQUAD_WMAIN_%d_%d', mateId, job)),
        player:getCharVar(string.format('SQUAD_WSUB_%d_%d', mateId, job))
end
function squadWeaponTypeSet(player, mateId, job, which, code)
    player:setCharVar(string.format(which == 'main' and 'SQUAD_WMAIN_%d_%d' or 'SQUAD_WSUB_%d_%d', mateId, job), code or 0)
end
function squadSubTypeName(code)
    return ({ [0] = 'any', 'a shield', 'a grip', 'nothing' })[code] or ('a second ' .. (SQUAD_WTYPE_NAME[code - 10] or 'weapon'))
end

SQUAD_TWO_HANDED = { [4] = true, [6] = true, [7] = true, [8] = true, [10] = true, [12] = true }

-- (2026-11-22, Ricc: the same Rare earring in both ears; Meli: a Great Katana with a shield; wildthing's investigation)
-- gear chosen by hand was never checked against the rest of the outfit, and every slot's stats were added.
-- squadGearIsRare(itemId): the game's Rare flag (false when it cannot be read)
function squadGearIsRare(itemId)
    local ok, flags = pcall(function() return GetItemFlagsByID(itemId) end)
    local rare = xi.itemFlag and xi.itemFlag.RARE or 0x8000
    return ok and type(flags) == 'number' and bit.band(flags, rare) ~= 0
end

-- (2026-11-26, Tetsu: mates held a second weapon without a Ninja support job) Dual Wield as the era has it: a Ninja of
-- level 10 or more, as the main job or as the support job.
function squadCanDualWield(mjob, mlvl, sjob, slvl)
    return (mjob == 13 and (mlvl or 0) >= 10) or (sjob == 13 and (slvl or 0) >= 10)
end

-- (2026-11-28) A lockstyle look is kept per mate, not per job: a shield look locked while the mate was a Paladin was drawn
-- over the dagger a Thief/Ninja holds in Sub, so a second weapon "reverted to a shield" at every call. The Sub look is
-- used only when it is the same kind of thing as what is held there (shield, grip or weapon); else Sub shows what is held.
-- Returns the looks (a copy when Sub is left out).
function squadLookFitsSub(looks, worn)
    if type(looks) ~= 'table' or looks[1] == nil or type(worn) ~= 'table' or worn[1] == nil or worn[1] == 0 then
        return looks
    end

    local function kind(itemId)
        local ok, info = pcall(GetSquadItemInfo, itemId)
        if not ok or info == nil or not info.valid then
            return nil
        end

        if (info.shield or 0) > 0 then return 'shield' end
        return (info.skill or 0) == 0 and 'grip' or 'weapon'
    end

    local held, look = kind(worn[1]), kind(looks[1])
    if held == nil or look == nil or held == look then
        return looks
    end

    local copy = {}
    for slot, item in pairs(looks) do
        if slot ~= 1 then copy[slot] = item end
    end

    return copy
end

-- (2026-11-28) why a second weapon chosen for Sub (code 10 + skill) is not what auto-equip put on, or nil when it is.
-- levels = { mjob, main level, sjob, sub level, names = jobNames }; worn = the mate's gear for its main job.
-- Used by !squad weapon to say so (servermenu shows the line in the Gear view).
function squadSubWhy(levels, worn, code, locks)
    local skill = code - 10
    local subInfo = worn[1] and GetSquadItemInfo(worn[1]) or nil
    if subInfo and subInfo.valid and (subInfo.shield or 0) == 0 and (subInfo.skill or 0) == skill then
        return nil
    end

    local names = levels.names or {}
    if math.floor((locks or 0) / 2) % 2 == 1 then
        return 'Sub is locked (its padlock): auto-equip leaves it as it is'
    end

    if not squadCanDualWield(levels[1], levels[2], levels[3], levels[4]) then
        local subText = (levels[3] or 0) > 0 and string.format('%s %d', names[levels[3]] or '?', levels[4] or 0) or 'no support job'
        return string.format('no Dual Wield: %s %d / %s. It needs a Ninja of level 10 or more as the main job, or NIN as the support '
            .. 'job at level 10 or more (the support job is at most half the main level, and never above the mate\'s own NIN level)',
            names[levels[1]] or '?', levels[2] or 0, subText)
    end

    local mainInfo = worn[0] and GetSquadItemInfo(worn[0]) or nil
    local mainSkill = mainInfo and mainInfo.valid and (mainInfo.skill or 0) or 0
    if mainSkill == 1 or SQUAD_TWO_HANDED[mainSkill] then
        return string.format('Main holds %s (%s), which takes both hands', mainInfo.name or 'a weapon', SQUAD_WTYPE_NAME[mainSkill] or '?')
    end

    if mainInfo == nil or not mainInfo.valid then
        return 'Main is empty: auto-equip found no weapon for Main'
    end

    return string.format('no %s that this job can wear (and that auto-equip rates as useful) has been given to the squad '
        .. '(the one in Main counts too, unless it is Rare)', SQUAD_WTYPE_NAME[skill] or 'weapon')
end

-- what may go in Sub beside this Main: nil = fine, else the reason (main/sub item infos from GetSquadItemInfo).
-- dual: false = this mate has no Dual Wield (a second weapon is refused); nil or true = not checked / it has.
function squadSubConflict(mainInfo, subInfo, dual)
    if subInfo == nil or not subInfo.valid then
        return nil
    end

    local mainSkill = mainInfo and mainInfo.valid and (mainInfo.skill or 0) or 0
    local grip = (subInfo.shield or 0) == 0 and (subInfo.skill or 0) == 0
    if SQUAD_TWO_HANDED[mainSkill] then
        return not grip and 'a two-handed weapon takes both hands (only a grip goes in Sub)' or nil
    elseif mainSkill == 1 then
        return 'hand-to-hand weapons take both hands'
    elseif grip then
        return 'a grip needs a two-handed weapon in Main'
    elseif dual == false and (subInfo.shield or 0) == 0 and (subInfo.skill or 0) > 0 then
        return 'a second weapon takes Dual Wield (a Ninja of level 10 or more, as the main or the support job)'
    end

    return nil
end

-- (2026-11-30, Jaymz: a Tarutaru squad mate wearing the Mithran RSE set) gear made for some races only fits those: the
-- EQUIPMENT_ONLY_RACE mod, one bit per race and sex (1 Hume male ... 8 Galka), the game's own rule
-- (CItemEquipment::isEquippableByRace). The same bits make the male-only and female-only pieces (TheGreatCacnea).
-- race = the mate's race (0 = none chosen = a Hume male). Checked by !squad equip, !squad lockstyle, auto-equip, the
-- launcher's gear picker, WS sets, and at each call (gear saved before this check is taken off then).
SQUAD_RACE_NAMES = { 'Hume males', 'Hume females', 'Elvaan males', 'Elvaan females', 'Tarutaru males', 'Tarutaru females', 'Mithra', 'Galka' }

function squadRaceOnly(info)
    local mods = type(info) == 'table' and info.mods or nil
    if type(mods) ~= 'table' then
        return 0
    end

    return tonumber(mods[(xi.mod and xi.mod.EQUIPMENT_ONLY_RACE) or 276]) or 0
end

function squadRaceFits(info, race)
    race = (race or 0) > 0 and race or 1
    local only = squadRaceOnly(info)
    return not (only > 0 and math.floor(only / 2 ^ (race - 1)) % 2 == 0)
end

-- by item id, with the item's details kept for the rest of the run (SQUAD_ITEM_INFO, as auto-equip keeps them)
function squadRaceFitsId(itemId, race)
    SQUAD_ITEM_INFO = SQUAD_ITEM_INFO or {}
    local info = SQUAD_ITEM_INFO[itemId]
    if info == nil then
        local ok, got = pcall(GetSquadItemInfo, itemId)
        info = ok and type(got) == 'table' and got or nil
        SQUAD_ITEM_INFO[itemId] = info
    end

    return info == nil or squadRaceFits(info, race)
end

-- "mithran_separates is made for Mithra only", "... is made for Hume males, Elvaan males, Tarutaru males and Galka only"
function squadRaceWhy(info)
    local only, who = squadRaceOnly(info), {}
    for i = 1, 8 do
        if math.floor(only / 2 ^ (i - 1)) % 2 == 1 then
            who[#who + 1] = SQUAD_RACE_NAMES[i]
        end
    end

    local list = #who > 1 and (table.concat(who, ', ', 1, #who - 1) .. ' and ' .. who[#who]) or (who[1] or 'another race')
    return string.format('%s is made for %s only', type(info) == 'table' and info.name or 'that item', list)
end

-- !squad equip check: worn = the mate's gear for the job {slot = itemId}. Returns nil (fine), or the reason it is refused
function squadGearConflict(worn, slot, itemId, info, dual, race)
    worn = worn or {}
    if race ~= nil and not squadRaceFits(info, race) then
        return squadRaceWhy(info)
    end

    if squadGearIsRare(itemId) then
        for s = 0, 15 do
            if s ~= slot and worn[s] == itemId then
                return string.format('%s is Rare: it is already worn in another slot', info.name or 'that item')
            end
        end
    end

    if slot == 1 then
        local mainId = worn[0]
        return squadSubConflict(mainId and GetSquadItemInfo(mainId) or nil, info, dual)
    end

    return nil
end

-- callMate: leaves out pieces that cannot go together (saved before the check existed). Returns the outfit and a note.
-- With race: also pieces (and looks: a lockstyle, or armour shown above a Level Sync) made for another race; those come
-- back as a third value { { slot, id, name, why, look } ... } so the call can take them off for good.
function squadOutfitFix(outfit, dual, race, looks)
    local dropped = {}
    local raceGone = {}
    if race ~= nil then
        local function misfit(id)
            if type(id) ~= 'number' or id == 0 then
                return nil
            end

            local okI, info = pcall(GetSquadItemInfo, id)
            if okI and type(info) == 'table' and info.valid and not squadRaceFits(info, race) then
                return info
            end

            return nil
        end

        for s = 0, 15 do
            local info = misfit(outfit[s])
            if info then
                raceGone[#raceGone + 1] = { slot = s, id = outfit[s], why = squadRaceWhy(info) }
                outfit[s] = nil
            end
        end

        for s, id in pairs(looks or {}) do
            local info = misfit(id)
            if info then
                raceGone[#raceGone + 1] = { slot = s, id = id, why = squadRaceWhy(info), look = true }
                looks[s] = nil
            end
        end
    end

    local seen = {}
    for s = 0, 15 do
        local id = outfit[s]
        if id ~= nil and id ~= 0 then
            if seen[id] and squadGearIsRare(id) then
                outfit[s] = nil
                dropped[#dropped + 1] = s
            end

            seen[id] = true
        end
    end

    if outfit[1] ~= nil and outfit[1] ~= 0 then
        local ok, why = pcall(function()
            return squadSubConflict(outfit[0] and GetSquadItemInfo(outfit[0]) or nil, GetSquadItemInfo(outfit[1]), dual)
        end)
        if ok and why then
            outfit[1] = nil
            dropped[#dropped + 1] = 1
        end
    end

    -- (2026-12-02, Discord Tetsu: a cloak and a hat at once) a piece in a slot another worn piece takes away (rslot: a
    -- cloak the head) is left off, as the game never lets both be worn; the covering piece stays
    for s = 0, 15 do
        local id = outfit[s]
        if id ~= nil and id ~= 0 then
            local okI, info = pcall(GetSquadItemInfo, id)
            local takes = okI and type(info) == 'table' and info.valid and tonumber(info.rslot) or 0
            for t = 0, 15 do
                if t ~= s and hasBit(takes, t) and outfit[t] ~= nil and outfit[t] ~= 0 then
                    outfit[t] = nil
                    dropped[#dropped + 1] = t
                end
            end
        end
    end

    return outfit, #dropped > 0, raceGone
end

-- (2026-12-02, Discord Tetsu: a mate wore a cloak and a hat at once) the game's rule for pieces that take other slots away
-- (rslot: a cloak takes the head, a robe the hands): putting one on takes off what is in those slots, and putting a piece
-- into such a slot takes the covering piece off (charutils::EquipItem). Returns the slots to empty, each with whether the
-- new piece covers it ({ slot, covers }). Global: squad.lua is at the local limit.
function squadCoverOff(worn, slot, info)
    worn = worn or {}
    local off, seen = {}, {}
    local takes = tonumber(info and info.rslot) or 0
    for s = 0, 15 do
        if s ~= slot and worn[s] ~= nil and worn[s] ~= 0 and hasBit(takes, s) then
            off[#off + 1] = { slot = s, covers = true }
            seen[s] = true
        end
    end

    for s = 0, 15 do
        local id = worn[s]
        if s ~= slot and not seen[s] and id ~= nil and id ~= 0 then
            local okI, other = pcall(GetSquadItemInfo, id)
            if okI and type(other) == 'table' and other.valid and hasBit(tonumber(other.rslot) or 0, slot) then
                off[#off + 1] = { slot = s, covers = false }
                seen[s] = true
            end
        end
    end

    table.sort(off, function(a, b) return a.slot < b.slot end)
    return off
end

-- (2026-11-22, the user: with the launcher's "Squad gets all gear" on, auto-equip did nothing, because it only looked
-- at gear that was given) With that switch on every piece counts as given, so auto-equip chooses from everything the
-- job can wear at its level: GetSquadGearPool (squad.cpp) hands over all of it at once, read once per job while the
-- server runs. From that pool a piece is only put on when it adds something for the job: a costume, a fishing rod or
-- a linkshell pearl is "wearable" too. Never put on by itself: the game masters' Judge's set, which every job can
-- wear at level 1 (it stays in the gear picker), a thing with damage but no weapon skill (the Soulgauger), a bow, gun
-- or throwing weapon (and its ammunition) for a job with no skill in it (a Black Mage with a bow), and a piece made
-- for another race (the game's own rule, CItemEquipment::isEquippableByRace). Gear you gave is chosen as before, and
-- wins a tie.
SQUAD_GEAR_POOL = SQUAD_GEAR_POOL or {}
-- (2026-11-30, the user: "when new players or squad mates are starting out the cassie earring should no longer spawn")
-- never put on by auto-equip either: a level 1 earring every new mate took. It can still be given and worn by hand.
SQUAD_AUTO_NEVER = { cassie_earring = true }

function squadAutoSkips(name)
    if type(name) ~= 'string' then
        return false
    end

    local low = name:lower()
    return low:find('^judges_') ~= nil or SQUAD_AUTO_NEVER[low] == true
end

function squadAutoPoolFits(info, race, job)
    local skill = info.skill or 0
    if squadAutoSkips(info.name) or ((info.dmg or 0) > 0 and skill == 0) then
        return false
    end

    if skill >= 25 and skill <= 27 then
        local ranks = type(SQUAD_GEAR_SCORE) == 'table' and type(SQUAD_GEAR_SCORE.ranks) == 'table' and SQUAD_GEAR_SCORE.ranks[job] or nil
        if ranks == nil or ranks[skill] == nil then
            return false
        end
    end

    local only = type(info.mods) == 'table' and xi.mod and info.mods[xi.mod.EQUIPMENT_ONLY_RACE] or 0
    return not (only > 0 and math.floor(only / 2 ^ (race - 1)) % 2 == 0)
end

function squadGearPool(job)
    if SQUAD_GEAR_POOL[job] == nil and type(GetSquadGearPool) == 'function' then
        local ok, pool = pcall(GetSquadGearPool, job, 99)
        SQUAD_GEAR_POOL[job] = ok and type(pool) == 'table' and pool or false
    end

    return SQUAD_GEAR_POOL[job] or nil
end

-- (2026-12-01, the owner: "very much gear that is not era") with "Squad gets all gear" on, only gear a player of this
-- server could get: squad_gear_era.lua (tools/make_squad_gear_era.py) names for each piece the earliest expansion with a
-- source here (a drop, a recipe, a shop, a quest...), and that expansion must be on, as the server's own content check
-- does it (luautils::IsContentEnabled: ENABLE_<TAG>, or RESTRICT_CONTENT off). A piece with no source here is out.
-- Gear you gave the squad, or carry and keep, is never held back by this. Globals: squad.lua is at Lua's local limit.
SQUAD_GEAR_ERA = nil
function squadGearEraTable()
    if SQUAD_GEAR_ERA == nil then
        package.loaded['modules/custom/lua/squad_gear_era'] = nil
        local ok, data = pcall(require, 'modules/custom/lua/squad_gear_era')
        SQUAD_GEAR_ERA = false
        if ok and type(data) == 'table' then
            SQUAD_GEAR_ERA = {}
            for tag, ids in pairs(data) do
                for _, id in ipairs(type(ids) == 'table' and ids or {}) do
                    SQUAD_GEAR_ERA[id] = tag
                end
            end
        end
    end

    return SQUAD_GEAR_ERA or nil
end

function squadContentOn(tag)
    if tag == 'none' or tag == 'rotz' then
        return true
    end

    local main = xi and xi.settings and xi.settings.main or {}
    local function on(value)
        return value == true or (type(value) == 'number' and value ~= 0)
    end

    return not on(main.RESTRICT_CONTENT) or on(main['ENABLE_' .. string.upper(tag)])
end

function squadGearEraFits(itemId)
    local era = squadGearEraTable()
    if era == nil then
        return true -- (no table: as before)
    end

    local tag = era[itemId]
    if tag == nil and itemId < 23000 and type(isRareItem) == 'function' and isRareItem(itemId) then
        -- (2026-12-04, krazy: Warlock's Chapeau missing with "Squad gets all gear") the era table's generator misses
        -- quest rewards a script names by number: Warlock's Chapeau, Hunter's Beret and Socks, Drachen Armet, Beast
        -- Trousers, Temple Earring. The one-of-a-kind list (squad_copy_items.lua) is base-game quest gear; its
        -- XIFO gifts (23867 and up: Forever Patch, Track Pants, Gloves, Beta Shirt) stay given-only.
        return true
    end

    return tag ~= nil and squadContentOn(tag)
end

-- (2026-12-01) !squad equip / lockstyle with "Squad gets all gear" on: an era piece, or one the player carries or keeps
function squadAllGearAllows(player, itemId)
    if not squadAllGear() then
        return false
    end

    if squadGearEraFits(itemId) then
        return true
    end

    local ok, has = pcall(function()
        return player:hasItem(itemId)
    end)
    return ok and has == true
end

function squadNotGivenWhy(info, itemText)
    if squadAllGear() then
        return string.format('%s cannot be had on this server (not from this era): give it to your squad first if you have it (!squad give %s).', info.name, itemText)
    end

    return string.format('%s has not been given to your squad yet. Use !squad give %s first.', info.name, itemText)
end

-- (2026-12-01) every piece of the pool a mate can wear in one slot at its level, era only, best level first
function squadPoolSlotFits(job, eq, level, skip)
    local pool = squadGearPool(job)
    if pool == nil then
        return nil
    end

    local out = {}
    for itemId, info in pairs(pool) do
        if not (skip and skip[itemId]) and not SQUAD_SHELVED_GEAR[itemId] and info.valid ~= false and
            hasBit(info.slot or 0, eq) and (info.level or 0) <= level and squadGearEraFits(itemId)
        then
            out[#out + 1] = { id = itemId, level = info.level or 0, name = info.name or tostring(itemId) }
        end
    end

    table.sort(out, function(x, y)
        return x.level > y.level or (x.level == y.level and x.name < y.name)
    end)

    return out
end

-- (2026-11-28, Dream: Garrison Hose and Voyager's Sallet never showed with "Squad gets all gear" on) the gear lists show
-- 40 pieces, highest level first, so low-level pieces never made it in: with all gear on, the pieces that fit and that
-- you carry or keep (bags, Mog Safe, storage, wardrobes) come right after the given ones. (global: see squadGmSetLevel)
function squadOwnedFits(player, eq, job, level)
    local out, seen = {}, {}
    SQUAD_ITEM_INFO = SQUAD_ITEM_INFO or {}
    if type(GetSquadItemInfo) ~= 'function' then
        return out
    end

    for container = 0, 16 do
        pcall(function()
            for _, item in ipairs(player:getItems(container) or {}) do
                local id = item:getID()
                if not seen[id] then
                    seen[id] = true
                    local info = SQUAD_ITEM_INFO[id]
                    if info == nil then
                        info = GetSquadItemInfo(id)
                        SQUAD_ITEM_INFO[id] = info
                    end

                    if type(info) == 'table' and info.valid and bit.band(info.slot or 0, bit.lshift(1, eq)) ~= 0 and
                        bit.band(info.jobs or 0, bit.lshift(1, job - 1)) ~= 0 and (info.level or 0) <= level
                    then
                        out[#out + 1] = { id = id, level = info.level or 0, name = info.name or tostring(id) }
                    end
                end
            end
        end)
    end

    table.sort(out, function(x, y)
        return x.level > y.level or (x.level == y.level and x.name < y.name)
    end)

    return out
end

-- (2026-11-29 night, "Squad missing bodies": auto-equip put the FOXI Polo on mates, and its look is not in players' game
-- files, so they showed no body) shelved gear auto-equip never picks; sql/shelved_gear.sql takes it off mates too.
-- A global: squad.lua is at Lua's local limit.
SQUAD_SHELVED_GEAR = { [25723] = true } -- FOXI Polo (shelved by the user, 2026-11-29)
function squadAutoEquip(player, mate)
    local job, lvl = mate.mjob, levelsFor(mate)
    -- (2026-11-22, lilibun: a Warrior in a Silver Hairpin, the highest-level piece it could wear) every piece is rated
    -- for the job: what it adds, and for a weapon how hard it hits in that job's hands (SQUAD_GEAR_SCORE,
    -- modules/custom/late/squad_gear_score.lua). The best rated goes first; a piece that only hurts the job is left
    -- off. Without ratings (an xi_map that sends no stats) the highest level goes first, as before.
    local rate = type(SQUAD_GEAR_SCORE) == 'table' and SQUAD_GEAR_SCORE.rate or nil
    SQUAD_ITEM_INFO = SQUAD_ITEM_INFO or {} -- (what an item is does not change while the server runs)
    local cand, scored = {}, rate ~= nil
    local given = GetSquadUnlocks(player:getID()) or {}
    -- (2026-12-03, step 2) level 3: only the pieces in this mate's own bag (squadAllGear() is false there)
    local bagCount = nil
    if xi.squad.bagGear and xi.squad.bagGear.on(player) then
        given = xi.squad.bagGear.candidates(player, mate.id)
        bagCount = xi.squad.bagGear.stock(player, mate.id)
    end

    for itemId in pairs(given) do
        local info = not SQUAD_SHELVED_GEAR[itemId] and SQUAD_ITEM_INFO[itemId] or nil
        if info == nil and not SQUAD_SHELVED_GEAR[itemId] then
            info = GetSquadItemInfo(itemId)
            SQUAD_ITEM_INFO[itemId] = info
        end

        if info and info.valid and info.level <= lvl and hasBit(info.jobs, job - 1) and squadRaceFits(info, mate.race) then
            local score = nil
            if scored then
                local ok, value = pcall(rate, info, job, lvl)
                score = ok and type(value) == 'number' and value or nil
                scored = score ~= nil
            end

            cand[#cand + 1] = { id = itemId, info = info, score = score, given = true }
        end
    end

    -- "Squad gets all gear": the rest of what the job can wear, only the pieces that add something for it
    local pool = scored and squadAllGear() and squadGearPool(job) or nil
    if pool then
        local race = (mate.race or 0) > 0 and mate.race or 1 -- (a mate with no race chosen is a Hume male)
        for itemId, info in pairs(pool) do
            if not given[itemId] and not SQUAD_SHELVED_GEAR[itemId] and info.valid and info.level <= lvl and squadAutoPoolFits(info, race, job) and squadGearEraFits(itemId) then
                local ok, value = pcall(rate, info, job, lvl)
                if ok and type(value) == 'number' and value > (info.level or 0) * 0.005 + 0.0001 then
                    cand[#cand + 1] = { id = itemId, info = info, score = value }
                end
            end
        end
    end

    if #cand == 0 then
        return 0
    end

    table.sort(cand, function(a, b)
        if scored and a.score ~= b.score then
            return a.score > b.score
        end

        if (a.given == true) ~= (b.given == true) then
            return a.given == true -- (as good as each other: the piece you gave)
        end

        if a.info.level ~= b.info.level then
            return a.info.level > b.info.level
        end

        return a.id < b.id
    end)

    -- (2026-11-27) gear lock: a locked slot keeps its piece, that piece is not put on anywhere else, and the hands and
    -- ammunition are chosen to go with a locked weapon
    mate.equip[job] = mate.equip[job] or {}
    local locks = squadGearLocks(player, mate.id, job)
    local function locked(slot) return hasBit(locks, slot) end
    local function infoOf(itemId)
        if itemId == nil or itemId == 0 then
            return nil
        end

        local info = SQUAD_ITEM_INFO[itemId]
        if info == nil then
            info = GetSquadItemInfo(itemId)
            SQUAD_ITEM_INFO[itemId] = info
        end

        return info and info.valid and info or nil
    end

    -- (2026-11-28) a piece is kept out of a second slot only when it is Rare, as for gear chosen by hand
    -- (squadGearConflict): two of the same dagger (Main and Sub), ring or earring are fine. Given gear is unlocked
    -- for the whole squad, so there is no count of copies to run out of.
    SQUAD_RARE = SQUAD_RARE or {}
    local function rare(itemId)
        if SQUAD_RARE[itemId] == nil then SQUAD_RARE[itemId] = squadGearIsRare(itemId) == true end
        return SQUAD_RARE[itemId]
    end
    -- (2026-12-03, step 2) level 3: the pieces are real, so each is put on only as often as the bag holds it (bagCount)
    local used, pick, usedN = {}, {}, {}
    local function use(itemId)
        if itemId and itemId ~= 0 and rare(itemId) then used[itemId] = true end
        if bagCount and itemId and itemId ~= 0 then
            usedN[itemId] = (usedN[itemId] or 0) + 1
            if usedN[itemId] >= (bagCount[itemId] or 0) then used[itemId] = true end
        end
    end
    for slot = 0, 15 do
        if locked(slot) and mate.equip[job][slot] then
            use(mate.equip[job][slot])
        end
    end

    local function best(slot, ok)
        for _, c in ipairs(cand) do
            if scored and c.score < 0 then
                break -- (sorted: everything from here on would make this job worse)
            end

            if hasBit(c.info.slot, slot) and not used[c.id] and (ok == nil or ok(c.info)) then
                use(c.id)
                return c.id, c.info
            end
        end

        return nil
    end

    -- (2026-11-27) weapon type: Main only of the chosen kind (none of it to wear: Main stays as it is), Sub as chosen
    -- when that goes with Main
    local wantMain, wantSub = squadWeaponType(player, mate.id, job)
    -- (2026-11-27) a locked Sub decides what Main may hold: beside a shield or a second weapon a one-handed weapon, beside a
    -- grip a two-handed one (a Great Axe was put beside a locked shield). Nothing that fits: Main stays as it is.
    local subLockInfo = locked(1) and infoOf(mate.equip[job][1]) or nil
    local function mainFits(i) return subLockInfo == nil or squadSubConflict(i, subLockInfo, nil) == nil end
    local mainId, mainInfo
    if locked(0) then
        mainId = mate.equip[job][0]
        mainInfo = infoOf(mainId)
        mainId = mainInfo and mainId or nil
    elseif wantMain > 0 then
        mainId, mainInfo = best(0, function(i) return (i.skill or 0) == wantMain and mainFits(i) end)
        pick[0] = mainId
        if mainId == nil then
            mainId = mate.equip[job][0]
            mainInfo = infoOf(mainId)
            mainId = mainInfo and mainId or nil
            if mainId then use(mainId) end
        end
    else
        -- (2026-11-28) Main on Any, Sub chosen: Main is picked to go with that choice when a piece of it is there
        -- (a shield or a second weapon: a one-handed Main; a grip: a two-handed Main). Before, Main took the best weapon
        -- of any kind, often two-handed, and the shield chosen for Sub was then ignored. Nothing that fits: as before.
        local subKind = nil
        if not locked(1) and wantSub == 1 then
            subKind = function(i) return (i.shield or 0) > 0 end
        elseif not locked(1) and wantSub == 2 then
            subKind = function(i) return (i.shield or 0) == 0 and (i.skill or 0) == 0 end
        elseif not locked(1) and wantSub > 10 and squadCanDualWield(job, levelsFor(mate, nil, player)) then
            subKind = function(i) return (i.shield or 0) == 0 and (i.skill or 0) == wantSub - 10 end
        end

        local subThere = false
        for _, c in ipairs(cand) do
            if subKind and not (scored and c.score < 0) and hasBit(c.info.slot, 1) and subKind(c.info) then
                subThere = true
                break
            end
        end

        if subThere then
            local twoHanded = wantSub == 2
            mainId, mainInfo = best(0, function(i)
                local sk = i.skill or 0
                local fits = twoHanded and SQUAD_TWO_HANDED[sk] == true or (not twoHanded and sk ~= 1 and not SQUAD_TWO_HANDED[sk])
                return fits and mainFits(i)
            end)
        end

        if mainId == nil then
            mainId, mainInfo = best(0, mainFits)
        end
        pick[0] = mainId
    end

    local typedSub = false
    if mainId and not locked(1) and wantSub > 0 then
        local skill = mainInfo.skill or 0
        local isShield = function(i) return (i.shield or 0) > 0 end
        local isGrip = function(i) return (i.shield or 0) == 0 and (i.skill or 0) == 0 end
        if skill == 1 then
            -- (hand-to-hand takes both hands: the usual choice below)
        elseif wantSub == 3 then
            pick[1], typedSub = 0, true
        elseif SQUAD_TWO_HANDED[skill] then
            if wantSub == 2 then pick[1], typedSub = best(1, isGrip) or 0, true end
        elseif wantSub == 1 then
            pick[1], typedSub = best(1, isShield) or 0, true
        elseif wantSub > 10 and squadCanDualWield(job, levelsFor(mate, nil, player)) then
            local ws = wantSub - 10
            pick[1], typedSub = best(1, function(i) return (i.skill or 0) == ws end) or 0, true
        end
    end

    if mainId and not locked(1) and not typedSub then
        local skill = mainInfo.skill or 0
        if SQUAD_TWO_HANDED[skill] then
            pick[1] = best(1, function(i) return (i.shield or 0) == 0 and (i.skill or 0) == 0 end) or 0 -- (a grip)
        elseif skill == 1 then
            pick[1] = 0 -- (hand-to-hand: both hands)
        elseif job == 13 and lvl >= 10 then
            pick[1] = best(1, function(i) return (i.skill or 0) > 1 and not SQUAD_TWO_HANDED[i.skill] and i.skill < 25 end)
                or best(1, function(i) return (i.shield or 0) > 0 end) or 0
        else
            pick[1] = best(1, function(i) return (i.shield or 0) > 0 end) or 0
        end
    end

    local rangeId, rangeInfo
    if locked(2) then
        rangeId = mate.equip[job][2]
        rangeInfo = infoOf(rangeId)
        rangeId = rangeInfo and rangeId or nil
    else
        -- (2026-11-27) locked arrows or bolts: only a bow or crossbow of the same kind (nothing that fits: Ranged stays as it is)
        local ammoLock = locked(3) and infoOf(mate.equip[job][3]) or nil
        local ammoSkill = ammoLock and (ammoLock.skill or 0) or 0
        if ammoSkill == 25 or ammoSkill == 26 then
            rangeId, rangeInfo = best(2, function(i) return (i.skill or 0) == ammoSkill end)
        else
            rangeId, rangeInfo = best(2)
        end
        pick[2] = rangeId
    end

    if rangeId and not locked(3) then
        local rs = rangeInfo.skill or 0
        if rs == 25 or rs == 26 then
            pick[3] = best(3, function(i) return (i.skill or 0) == rs end) or 0
        end
    end

    -- (2026-11-27, R1PFake: a hat on a mate in a robe that covers the head) a piece that takes other slots away (rslot: a
    -- robe the head, Track Pants the feet) leaves them empty, and is not chosen over something already in them. Body and
    -- legs are chosen first, so a covered slot is known before it would be filled. (An xi_map without rslot: as before.)
    local covered, filled = 0, 0
    local function takes(info) return info and tonumber(info.rslot) or 0 end
    for slot = 4, 15 do
        if locked(slot) then
            local id = mate.equip[job][slot]
            if id and id ~= 0 then filled = bit.bor(filled, bit.lshift(1, slot)) end
            covered = bit.bor(covered, takes(infoOf(id)))
        end
    end
    for _, slot in ipairs({ 5, 7, 4, 6, 8, 9, 10, 11, 12, 13, 14, 15 }) do
        if not locked(slot) then
            if bit.band(covered, bit.lshift(1, slot)) ~= 0 then
                pick[slot] = 0
            else
                local id, info = best(slot, function(i) return bit.band(takes(i), bit.bor(filled, covered)) == 0 end)
                pick[slot] = id
                if id and id ~= 0 then
                    filled = bit.bor(filled, bit.lshift(1, slot))
                    covered = bit.bor(covered, takes(info))
                end
            end
        end
    end

    local worn, changed = mate.equip[job], 0
    for slot = 0, 15 do
        local want = pick[slot]
        if want ~= nil and not locked(slot) and want ~= (worn[slot] or 0) then
            SetSquadEquip(mate.id, job, slot, want)
            worn[slot] = want ~= 0 and want or nil
            changed = changed + 1
        end
    end

    return changed
end

-- (2026-11-19, from Jon Tanta's Squad Update) once a second per mate: its range from the foe (squad_space.lua) and the
-- skillchain wait (squad_chain.lua). A module that is missing is skipped; an error is printed at most every 20 seconds.
SQUAD_TEAM_ERR = SQUAD_TEAM_ERR or 0
function squadTeamTick(mob)
    local now = os.time()
    if mob:getLocalVar('SQUAD_TEAM_T') == now or not mob:isAlive() then
        return
    end

    mob:setLocalVar('SQUAD_TEAM_T', now)
    local boss = mob:getMaster()
    if boss == nil or boss:getObjType() ~= xi.objType.PC then
        return
    end

    local foe = nil
    if mob:isEngaged() then
        foe = mob:getTarget()
    end

    if type(foe) ~= 'userdata' and type(foe) ~= 'table' then
        foe = nil
    end

    local fighting = foe ~= nil and foe:isAlive() and foe:getObjType() == xi.objType.MOB
    for _, mod in ipairs({ SQUAD_SPACE, SQUAD_CHAIN }) do
        if type(mod) == 'table' and mod.tick ~= nil then
            local ok, err = pcall(mod.tick, mob, boss, foe, fighting, now, mob:getMainLvl(), mob:getMainJob())
            if not ok and now - SQUAD_TEAM_ERR >= 20 then
                SQUAD_TEAM_ERR = now
                print('[squad] team tick error: ' .. tostring(err))
            end
        end
    end
end

local function callMate(player, mate)
    -- (2026-11-26, ChocoKings: "calling the squad after being charmed: your squad shows up dead and 20-30 sec d/c after")
    -- A charmed player fights for the monster for as long as the charm lasts, and a mate made for them then comes out
    -- on the wrong side: it arrived dead and the server went down shortly after. No calls until the charm is over.
    if player:hasStatusEffect(xi.effect.CHARM_I) or player:hasStatusEffect(xi.effect.CHARM_II) then
        say(player, 'You cannot call your squad while you are charmed.')
        return
    end

    -- (2026-11-25) Ventures: a mate out on a venture from the XIFO app can't be called (squad_ventures.lua)
    if type(xi.squad.ventures) == 'table' then
        local away = xi.squad.ventures.away(player, mate)
        if away then
            say(player, away)
            return
        end
    end

    local present = summonedMate(player, mate.id)
    if present ~= nil and not present:isAlive() then
        -- (2026-11-23) its fallen body is still here, waiting for a Raise: take it away and call the mate fresh
        pcall(SquadDismissMate, present)
        player:timer(1500, function(entity)
            callMate(entity, mate)
        end)
        return
    end

    if isSummoned(player, mate.id) then
        say(player, string.format('%s is already with you.', mate.name))
        return
    end

    if #player:getPartyWithTrusts() >= MAX_ACTIVE + 1 then
        say(player, 'Your party is full.')
        return
    end

    -- (2026-11-24, Randomized round 4) the random squad switch: the mate's own rolled jobs and looks (hardcore.lua)
    local fateLook = nil
    if xi.hardcore ~= nil and type(xi.hardcore.randomSquadPrepare) == 'function' then
        local okFate, look = pcall(xi.hardcore.randomSquadPrepare, player, mate)
        fateLook = okFate and type(look) == 'table' and look or nil
    end

    local cap = syncCap(player)
    local main, sub, subLevel = levelsFor(mate, cap, player)
    local synced = main < jobLevel(mate, mate.mjob)

    ensureStarterGear(player, mate)
    if player:getCharVar('SQUAD_AUTOEQUIP') == 1 then
        local okA, errA = pcall(squadAutoEquip, player, mate)
        if not okA then print('[squad] auto-equip failed for ' .. tostring(mate.name) .. ': ' .. tostring(errA)) end   -- (2026-11-28: was silent)
    end

    -- (2026-11-19, Meli, lilibun: synced mates came out naked and unarmed) under a Level Sync a piece above the synced
    -- level used to be left off entirely. Now: weapons and ammo (slots 0-3) stay on, so the mate can fight and use
    -- weapon skills; armour above the level gives no stats but still shows (as a look), unless a lockstyle is set there.
    -- (2026-12-03, step 2) level 3: only what lies in the mate's own bag is worn or shown; the saved outfit stays as it is
    local savedLooks = squadLockstyleGet(player, mate.id)
    if xi.squad.bagGear and xi.squad.bagGear.on(player) then
        local okB, kept, shown, dropped = pcall(xi.squad.bagGear.fit, player, mate, mate.equip[mate.mjob], savedLooks)
        if okB then
            mate.equip[mate.mjob], savedLooks = kept, shown
            if #dropped > 0 then
                local names = {}
                for _, id in ipairs(dropped) do
                    local okI, info = pcall(GetSquadItemInfo, id)
                    names[#names + 1] = okI and type(info) == 'table' and info.name or tostring(id)
                end

                say(player, string.format('%s does not have %s in its bag and goes without.', mate.name, table.concat(names, ', ')))
            end
        else
            mate.equip[mate.mjob], savedLooks = {}, {}
            print('[squad] squad bags: the bag gear of ' .. tostring(mate.name) .. ' could not be read: ' .. tostring(kept))
        end
    end

    local outfit, looks = require('modules/custom/lua/squad_equipment').projectSpawnGear(
        mate.equip[mate.mjob], squadLookFitsSub(savedLooks, mate.equip[mate.mjob]), main, synced,
        itemLevel, SQUAD_LS_SLOTS, STARTER_MARK)

    local okFix, _, fixed, raceGone = pcall(function() return squadOutfitFix(outfit, squadCanDualWield(mate.mjob, main, sub, subLevel), mate.race, looks) end)
    if okFix and fixed then
        say(player, string.format('%s: some saved gear cannot be worn together (a Rare item twice, Sub not fitting Main, a second weapon without Dual Wield, or a piece another piece covers, like a hat under a cloak) and was left off. Check !squad gear.', mate.name))
    end

    -- (2026-11-30, Jaymz) gear made for another race, saved before the check: taken off for good (race is chosen once)
    if okFix and type(raceGone) == 'table' then
        for _, gone in ipairs(raceGone) do
            if gone.look then
                pcall(squadLockstyleSet, player, mate.id, gone.slot, 0)
            else
                pcall(SetSquadEquip, mate.id, mate.mjob, gone.slot, 0)
                if type(mate.equip[mate.mjob]) == 'table' then
                    mate.equip[mate.mjob][gone.slot] = nil
                end
            end

            say(player, string.format('%s took off %s: %s.', mate.name, equipSlotNames[gone.slot] or 'a piece', gone.why))
        end
    end

    -- (Gambits weapon skill settings) per mate and main job; without a Gambits setting the !squad ws vars, as before
    local okWs, wsSettings = pcall(require, 'modules/custom/lua/squad_ws')
    wsSettings = okWs and type(wsSettings) == 'table' and wsSettings or nil
    -- (2026-12-03) a Cipher look: the mate is drawn as a story character of its race (squad_ciphers.lua); 0 = its own look
    local okCipher, cipherLook = pcall(function()
        return rawget(_G, 'SQUAD_CIPHERS') ~= nil and SQUAD_CIPHERS.spawnModel(player, mate, fateLook and fateLook.race or nil) or 0
    end)
    cipherLook = okCipher and tonumber(cipherLook) or 0
    local trust = SpawnSquadMate(player,
    {
        id       = mate.id,
        mjob     = mate.mjob,
        sjob     = sub,
        mlevel   = main,
        slevel   = subLevel,
        template = mate.template,
        race     = fateLook and fateLook.race or (mate.race > 0 and mate.race or 1),
        face     = fateLook and fateLook.face or mate.face,
        size     = fateLook and fateLook.size or player:getCharVar('SQUAD_SIZE_' .. mate.id), -- 0 = not chosen, 1-3 = small / medium / large
        ws       = wsSettings and wsSettings.spawnWs(player, mate)  -- 0 = every weapon skill it can use, else only this one
                   or player:getCharVar('SQUAD_WS_' .. mate.id),
        scrolls  = squadScrollsOn(player),                              -- spells 18+ only when the squad learned them
        blueSet    = squadBlueSetSpawn(player, mate.id),          -- (a Blue Mage) your chosen set; empty = automatic; { 0 } = your own empty set
        bluePrefer = squadBluePrefer(),
        equip    = outfit,
        lockstyle = looks,  -- (the look shown over the real gear, if any)
        cipher    = cipherLook, -- (a Cipher look: the whole body of a story character, instead of all of the above)
    })

    if trust == nil then
        say(player, string.format('Could not call %s (see the map server log).', mate.name))
        return
    end

    trust:renameEntity(mate.name, true)
    trust:setLocalVar('SQUAD_ID', mate.id) -- make sure the tag is there after spawning
    trust:setLocalVar('SQUAD_CIPHER', cipherLook) -- (0 = its own look; mounts.lua reads it)
    -- (2026-11-30) "Out of combat" rules (the WHM's Protectra) wait until the squad is out: every arrival pushes this a few
    -- seconds on, and mates of one call come CALL_GAP_MS apart, so it holds until the last one is there (gambits_container.cpp)
    player:setLocalVar('SQUAD_SETTLE_UNTIL', os.time() + SQUAD_SETTLE_SECS)
    if meals then
        pcall(meals.onSpawn, player, trust, mate) -- the food it was told to eat (!squad food <slot>)
    end

    -- (2026-12-05, the owner) what it had on before a zone change or re-call comes back: effects, meal, pet (squad_buffs.lua)
    if xi.squad.buffs then
        local okR, errR = pcall(xi.squad.buffs.restore, player, trust, mate)
        if not okR then print('[squad] squad_buffs restore failed for ' .. tostring(mate.name) .. ': ' .. tostring(errR)) end
    end

    -- (2026-12-03, D16) level 3: medicines and juices this mate carries in the old counters (traded at levels 1-2 or on
    -- the co-op Hub) go into its bag, every time it is called (squad_bags.lua B.convert; nothing happens below level 3)
    if xi.squad.bags then
        local counters = {}
        if xi.squad.meds then
            counters[#counters + 1] = { var = xi.squad.meds.varName, items = xi.squad.meds.items }
        end

        if xi.squad.juice then
            counters[#counters + 1] = { var = xi.squad.juice.varName, items = xi.squad.juice.items }
        end

        local okConvert, convertErr = pcall(xi.squad.bags.convert, player, mate, counters, say)
        if not okConvert then
            print('[squad] squad bags: the counters of ' .. tostring(mate.name) .. ' were not moved: ' .. tostring(convertErr))
        end
    end

    -- (2026-11-22) the "damage you and your squad take" rule (modules/custom/late/comforts.lua)
    if type(xi.comforts) == 'table' and type(xi.comforts.damageTaken) == 'function' then
        pcall(xi.comforts.damageTaken, trust)
    end
    trust:setLocalVar('SQUAD_WSTP', player:getCharVar('SQUAD_WSTP_' .. mate.id)) -- its own weapon skill timing (!squad ws)
    if wsSettings then
        -- Gambits weapon skill settings for this job (Custom / Squad default), else the !squad ws timing just set
        local okApply, applyErr = pcall(wsSettings.onSpawn, player, trust, mate)
        if not okApply then
            print('[squad] weapon skill settings: ' .. tostring(applyErr))
        end
    end
    do
        -- (F12) the mate's WS gear set for this job (squad_wsset.lua), checked against this call's outfit and level
        local okWx, wx = pcall(require, 'modules/custom/lua/squad_wsset')
        if okWx and type(wx) == 'table' then
            local okSet, setErr = pcall(wx.onSpawn, player, trust, mate, outfit, main)
            if not okSet then
                print('[squad] WS gear set: ' .. tostring(setErr))
            end
        end
    end
    -- (2026-12-03, step 3) level 3: its ammunition is counted per shot and taken out of its bag (squad_bag_gear.lua)
    if xi.squad.bagGear then
        local okAm, amErr = pcall(xi.squad.bagGear.armAmmo, player, trust, mate, outfit)
        if not okAm then
            print('[squad] squad bags: the ammunition of ' .. tostring(mate.name) .. ' was not counted: ' .. tostring(amErr))
        end
    end
    -- (2026-12-03, step 4) level 3: jugs, pet food, ninja tools and cards are counted from its bag (squad_bag_items.lua)
    if xi.squad.bagItems then
        local okIt, itErr = pcall(xi.squad.bagItems.arm, player, trust, mate.id)
        if not okIt then
            print('[squad] squad bags: the bag items of ' .. tostring(mate.name) .. ' were not counted: ' .. tostring(itErr))
        end
    end
    -- The party list was sent while the mate still had its template's name (the last one called kept showing "Shantotto"):
    -- send the party list again now, and once more a moment later, so it shows the new name.
    player:reloadParty()
    player:timer(1500, function(entity)
        entity:reloadParty()
    end)
    -- (2026-11-23, Jker_s81, Rysan, Meli: the first mate out after zoning or a warp had no armor or the wrong outfit)
    -- the look is in the spawn packet only; a client still loading the area loses it. Send it again a little later.
    if SquadRefreshLook then
        -- (2026-12-05, Discord Tetsu: the first mate still showed the wrong outfit for a moment) also 1.5 s after the spawn
        for _, wait in ipairs({ 1500, 4000, 10000 }) do
            trust:timer(wait, function(mob)
                pcall(SquadRefreshLook, mob)
                -- (2026-11-23, Hasuko: after zoning the mates were gone from the party list while still in the party) the
                -- party list sent while the area was loading is lost the same way: send it again with the look
                pcall(function()
                    local master = mob:getMaster()
                    if master ~= nil and master:isPC() then
                        master:reloadParty()
                    end
                end)
            end)
        end
    end
    trust:setLocalVar('SQUAD_CAP', cap or 0)  -- the level it was synced to, to notice when yours changes
    trust:setLocalVar('SQUAD_OWN', jobLevel(mate, mate.mjob))

    if dialogue.speakOnSpawn then
        local okPack, saidPack = false, false
        -- (2026-11-23, Waxworks: "only the first one I summon uses my greetings") the pack's recruit / bond / race lines
        -- came first and the mate's own greetings were skipped. A mate with its own greeting lines always uses them.
        local own = dialogue.linesByName and dialogue.linesByName[mate.name] and dialogue.linesByName[mate.name].spawn
        if type(xi.squad.pack) == 'table' and not (type(own) == 'table' and #own > 0) then
            okPack, saidPack = pcall(xi.squad.pack.onCall, player, trust, mate.name, mate.race, mate.mjob, jobLevel(mate, mate.mjob))
        end

        if not (okPack and saidPack) then
            speak(player, mate.name, 'spawn', { job = jobTitles[mate.mjob] or '' })
        end
    end

    campApply(player, trust)

    trust:addListener('WEAPONSKILL_USE', 'SQUAD_SC', function(mobArg, target, skill)
        pcall(skillchainCall, mobArg, target, skill)
    end)

    trust:addListener('COMBAT_TICK', 'SQUAD_FOOD', function(mobArg)
        campTick(mobArg)
        pcall(skillchainTick, mobArg)
        eatIfNeeded(mobArg)
        petTick(mobArg)
        if rawget(_G, 'SQUAD_PUPPET') ~= nil then
            pcall(SQUAD_PUPPET.tick, mobArg:getMaster(), mobArg) -- (2026-12-03) a Puppetmaster's automaton: sent at her target, repaired, maneuvers (squad_puppet.lua)
        end
        -- Also poll the chat bridge here: a trust in combat still gets COMBAT_TICK,
        -- and this makes sure replies are not held back if the idle tick is late.
        chatTick(mobArg)
    end)

    -- Every AI tick, fighting or not (COMBAT_TICK only fires while you fight): resting with you, and following your level
    trust:addListener('TICK', 'SQUAD_IDLE', function(mobArg)
        local owner = mobArg:getMaster()
        if owner ~= nil and mobArg:isAlive() then -- (who is out, for the call back after zoning)
            local seen = zoneOut[owner:getID()] or {}
            zoneOut[owner:getID()] = seen
            seen[mobArg:getLocalVar('SQUAD_ID')] = os.time()
        end

        if xi.squad.buffs then
            pcall(xi.squad.buffs.tick, mobArg) -- (2026-12-05) what it has on, every few seconds, for after a re-call (squad_buffs.lua)
        end

        -- (2026-12-05, Discord Tetsu: "my puller occasionally respawns naked while running back to camp") a mate more than 50
        -- yalms away (or 20 up or down) leaves your client's view and is drawn anew when it comes back, from a spawn packet the
        -- client can draw without its armor. Once it is back in view, its look is sent again (as after zoning, SquadRefreshLook).
        if owner ~= nil and SquadRefreshLook ~= nil and mobArg:isAlive() then
            pcall(function()
                local okPos, mp, op = pcall(function() return mobArg:getPos(), owner:getPos() end)
                if not okPos or type(mp) ~= 'table' or type(op) ~= 'table' then
                    return
                end

                local dx, dz, dy = (mp.x or 0) - (op.x or 0), (mp.z or 0) - (op.z or 0), math.abs((mp.y or 0) - (op.y or 0))
                local d = math.sqrt(dx * dx + dz * dz)
                local wasFar = mobArg:getLocalVar('SQUAD_VIEW_FAR') == 1
                if not wasFar and (d > 50 or dy > 20) then
                    mobArg:setLocalVar('SQUAD_VIEW_FAR', 1)
                elseif wasFar and d < 46 and dy < 18 then
                    mobArg:setLocalVar('SQUAD_VIEW_FAR', 0)
                    for _, wait in ipairs({ 1500, 5000 }) do
                        mobArg:timer(wait, function(mob)
                            pcall(SquadRefreshLook, mob)
                        end)
                    end
                end
            end)
        end

        pcall(squadCutsceneTick, mobArg, owner)
        if xi.squad.juice then
            pcall(xi.squad.juice.tick, mobArg) -- drinks a juice when its MP runs low (squad_juice.lua)
        end
        if xi.squad.meds then
            pcall(xi.squad.meds.tick, mobArg) -- uses a medicine the healers could not replace (squad_meds.lua)
        end
        campTick(mobArg)
        if restTick ~= nil then
            restTick(mobArg)
        end
        if SQUAD_IDLEFUN ~= nil then
            pcall(SQUAD_IDLEFUN.tick, mobArg, owner) -- (2026-11-30) idle emotes and /sit while you stand still
        end
        if SQUAD_RESTPOSE ~= nil then
            pcall(SQUAD_RESTPOSE.tick, mobArg, owner) -- (2026-11-30) tells servermenu when this mate sits down or gets up
        end
        if rawget(_G, 'SQUAD_PUPPET') ~= nil then
            pcall(SQUAD_PUPPET.tick, owner, mobArg) -- (2026-12-03) a Puppetmaster calls her automaton and keeps it out (squad_puppet.lua)
        end
        if owner ~= nil and xi.squad.summonerIdle ~= nil then
            xi.squad.summonerIdle(mobArg, owner) -- (F13: a Summoner between fights)
        end
        if resyncSquad ~= nil then
            resyncSquad(mobArg)
        end
        -- (Jon Tanta, 2026-11-21) SQUAD_IDLE (trust_controller.cpp): a mate the player has stopped gets no built-in Thief positioning
        if squadThiefTick ~= nil and mobArg:getLocalVar('GAMBITS_OWNED') == 0 and mobArg:getLocalVar('ADDON_OWNED') == 0 and mobArg:getLocalVar('SQUAD_IDLE') == 0 and mobArg:isAlive() and mobArg:getMaster() ~= nil then
            pcall(squadThiefTick, mobArg)
        end
        -- SQUAD_SEAM v2 begin sr_tick
        if type(rawget(_G, 'SQUAD_PROFILE')) == 'table' and type(SQUAD_PROFILE.tick) == 'function' then
            pcall(SQUAD_PROFILE.tick, mobArg)
        end
        -- SQUAD_SEAM v2 end sr_tick
        -- SQUAD_SEAM v1 (team tick): an add-on owns this mate, so Squads' spacing (TRUST_DISTANCE), chain and ext chain stay off it
        if mobArg:getLocalVar('ADDON_OWNED') == 0 then
            -- GAMBITS_SEAM v1 (team tick): Gambits owns this mate, so Squads' spacing (TRUST_DISTANCE), chain and ext chain stay off it
            if mobArg:getLocalVar('GAMBITS_OWNED') == 0 then
                squadTeamTick(mobArg) -- (spacing and the skillchain wait, once a second)
            end
        end
        chatTick(mobArg)
        if type(xi.squad.pack) == 'table' then
            pcall(xi.squad.pack.tick, mobArg) -- (pack lines: fights and quiet moments while the AI is quiet)
        end
    end)

    trust:addListener('WEAPONSKILL_USE', 'SQUAD_WS_SHOUT', function(mobArg, target, skill, tp, action)
        -- 2026-11-19: every mate weapon skill goes in the log with the chain state of the foe, so the chains can be read back
        pcall(function()
            local fx = target and target:getStatusEffect(xi.effect.SKILLCHAIN)
            print(string.format('[ws] %s used %s at %d TP; chain on foe: %s', mobArg:getPacketName(), wsName(skill and skill.getID and skill:getID() or 0),
                tp or 0, fx and ('tier ' .. tostring(fx:getTier())) or 'none'))
        end)
        if (dialogue.wsShoutChance or 0) > 0 and math.random(100) <= dialogue.wsShoutChance then
            speakFromMob(mobArg, 'weaponskill')
        end
    end)

    return trust
end

-- (2026-11-21, lilibun: mates standing in the middle of cutscenes) while you are in a cutscene or talking to an NPC for
-- more than a moment, your squad mates are hidden; they show again the moment it ends. (The short wait keeps them from
-- blinking out for a one-line chat.) A global: squad.lua is near Lua's 200-local limit.
SQUAD_CS_HIDE_AFTER = 2 -- seconds in an event before the mates are hidden
-- (2026-11-22, Ricc, Altair, Yumainai, Dugahst, Meli: "opening a chest makes my party respawn") a menu is not a
-- cutscene: at a home point, a survival guide, a treasure casket, chest or coffer, a Fields or Grounds book and a
-- conquest guard (Signet) the mates stay where they are. Looked up once per event and kept on the player
-- (SQUAD_CS_KIND: 0 = not looked at yet, 1 = cutscene or talk, 2 = menu), so every mate out gets the same answer.
SQUAD_CS_MENU_NAMES = { 'HomePoint', 'Survival_Guide', 'Casket', '^Treasure_', '^Field_Manual', '^Grounds_Tome',
    '_TK$', '_RK$', '_IM$', '_WW$' }
function squadEventIsMenu(owner)
    local kind = owner:getLocalVar('SQUAD_CS_KIND')
    if kind == 0 then
        kind = 1
        local ok, name = pcall(function()
            local npc = owner:getEventTarget()
            return npc ~= nil and npc:getName() or ''
        end)
        if ok and type(name) == 'string' then
            for _, pattern in ipairs(SQUAD_CS_MENU_NAMES) do
                if string.find(name, pattern) then
                    kind = 2
                    break
                end
            end
        end

        owner:setLocalVar('SQUAD_CS_KIND', kind)
    end

    return kind == 2
end

function squadCutsceneTick(mob, owner)
    local hidden = mob:getLocalVar('SQUAD_CS_HIDDEN') == 1
    local inEvent = owner ~= nil and owner:isInEvent() and mob:isAlive()
    if owner ~= nil and not owner:isInEvent() and owner:getLocalVar('SQUAD_CS_KIND') ~= 0 then
        owner:setLocalVar('SQUAD_CS_KIND', 0) -- (the event is over: the next one is looked at again)
    end

    if inEvent and squadEventIsMenu(owner) then
        inEvent = false
    end

    if inEvent then
        local since = mob:getLocalVar('SQUAD_CS_SINCE')
        if since == 0 then
            mob:setLocalVar('SQUAD_CS_SINCE', os.time())
        elseif not hidden and os.time() - since >= SQUAD_CS_HIDE_AFTER and mob:getStatus() == xi.status.NORMAL then
            mob:setLocalVar('SQUAD_CS_HIDDEN', 1)
            mob:setStatus(xi.status.INVISIBLE)
        end
    else
        mob:setLocalVar('SQUAD_CS_SINCE', 0)
        if hidden then
            mob:setLocalVar('SQUAD_CS_HIDDEN', 0)
            if mob:getStatus() == xi.status.INVISIBLE then
                mob:setStatus(xi.status.NORMAL)
            end
        end
    end
end

-- Summon cooldown: after a squad mate is called with !squad call, that mate cannot be called again for
-- the call timer (each mate has their own timer, kept across logouts): the launcher's "Squad call timer" (squad_config.lua,
-- minutes, 0-30, default 5). Following your level, a mate's level up, zoning and the Squad menu's "Apply now"
-- (!squad reapply) re-call mates without the cooldown.
local function callCooldownSec()
    local ok, c = pcall(function()
        package.loaded['modules/custom/lua/squad_config'] = nil
        return require('modules/custom/lua/squad_config')
    end)
    local minutes = ok and type(c) == 'table' and tonumber(c.call_cooldown_min) or 5
    return math.max(0, math.min(30, minutes)) * 60
end

-- (2026-11-17) the launcher's "Squad mates learn spells from scrolls (18+)" switch (squad_config.lua spell_scrolls,
-- off by default). On: spells a mate's jobs learn at level 18 or above need their scroll given to the squad once
-- (trade it to a mate or !squad give); blue magic from 18 is learned from monsters instead (a squad Blue Mage out with
-- you may learn a spell when the party defeats a monster that knows it). Below 18 everything stays automatic.
-- Learned spells are squad_unlock rows 60000 + spell id. (Globals: squad.lua is near Lua's 200-local limit.)
SQUAD_SPELL_KEY = 60000
SQUAD_BLUE_LEARN_CHANCE = 15 -- percent per spell, per defeated monster

-- (2026-11-17) A squad Blue Mage's set blue magic (trustutils.cpp sets it with a player's slots and points and gives
-- its traits). Automatic until you pick spells yourself (!squad blu, or the Squad window): your set is kept in char
-- vars SQUAD_BLUN_<mate id> (how many, 0 = automatic) and SQUAD_BLU_<mate id>_<n> (the spell ids).
SQUAD_BLUE_PREFER = { 'MAGIC_FRUIT', 'WILD_CARROT', 'HEALING_BREEZE', 'POLLEN', 'COCOON', 'METALLIC_BODY', 'JET_STREAM',
    'UPPERCUT', 'SCREWDRIVER', 'BLUDGEON', 'HEAD_BUTT', 'BATTLE_DANCE', 'POWER_ATTACK', 'SPROUT_SMACK', 'WILD_OATS' }

function squadBluePrefer()
    local out = {}
    local spells = xi.magic and type(xi.magic.spell) == 'table' and xi.magic.spell or {}
    for _, name in ipairs(SQUAD_BLUE_PREFER) do
        local id = spells[name]
        if id then
            out[#out + 1] = id
        end
    end

    return out
end

-- (2026-11-25) SQUAD_BLUN_<mate id> = SQUAD_BLU_EMPTY: your own set, with nothing in it (!squad blu <slot> clear, or the
-- last spell unset). 0 stays "automatic".
SQUAD_BLU_EMPTY = 21

function squadBlueSetGet(player, mateId)
    local out = {}
    if player:getCharVar('SQUAD_BLUN_' .. mateId) == SQUAD_BLU_EMPTY then
        return out
    end

    for n = 1, math.min(20, player:getCharVar('SQUAD_BLUN_' .. mateId)) do
        local id = player:getCharVar('SQUAD_BLU_' .. mateId .. '_' .. n)
        if id > 0 then
            out[#out + 1] = id
        end
    end

    return out
end

-- list nil = automatic; an empty list = your own set with nothing in it (SQUAD_BLU_EMPTY)
function squadBlueSetPut(player, mateId, list)
    local old = player:getCharVar('SQUAD_BLUN_' .. mateId)
    old = old == SQUAD_BLU_EMPTY and 20 or old
    for n = 1, 20 do
        local id = list and list[n] or 0
        if id > 0 or n <= old then
            player:setCharVar('SQUAD_BLU_' .. mateId .. '_' .. n, id)
        end
    end

    local count = list and math.min(#list, 20) or 0
    player:setCharVar('SQUAD_BLUN_' .. mateId, (list ~= nil and count == 0) and SQUAD_BLU_EMPTY or count)
end

-- What the engine gets when the mate is called (squad.cpp blueSet): your set, or { 0 } for your own empty set (a list
-- that is not empty, so trustutils.cpp does not pick one itself, with no spell in it), or {} = automatic
function squadBlueSetSpawn(player, mateId)
    if player:getCharVar('SQUAD_BLUN_' .. mateId) == SQUAD_BLU_EMPTY then
        return { 0 }
    end

    return squadBlueSetGet(player, mateId)
end

-- (2026-11-25) Saved blue magic builds, per character (any of its Blue Mage mates can load one): !squad blu <slot>
-- save | load | delete <name>, and builds (the list). Up to MAX_BUILDS, each a name (a-z, 0-9, up to MAX_NAME characters)
-- and up to 20 spell ids. Kept in char vars (they go with the character):
--   SQUAD_BLUB_<n>_A / _B   the name, 5 characters per number (base 37, 0 = no character)
--   SQUAD_BLUB_<n>_C        how many spells (0 = a free place)
--   SQUAD_BLUB_<n>_<k>      the spell ids
-- Loading fits the build to the mate as it is now: spells it does not know (yet), or that do not fit its slots and set
-- points, are left out and named. (A global table: squad.lua is near Lua's limits of locals and upvalues.)
SQUAD_BLUX = SQUAD_BLUX or {}
SQUAD_BLUX.MAX_BUILDS = 10
SQUAD_BLUX.MAX_NAME   = 10
SQUAD_BLUX.ALPHABET   = 'abcdefghijklmnopqrstuvwxyz0123456789'

function SQUAD_BLUX.encode(name)
    name = string.lower(tostring(name or ''))
    if name == '' or #name > SQUAD_BLUX.MAX_NAME or name:find('[^a-z0-9]') then
        return nil
    end

    local parts = { 0, 0 }
    for i = 1, #name do
        local digit = SQUAD_BLUX.ALPHABET:find(name:sub(i, i), 1, true) -- 1..36
        local p = i <= 5 and 1 or 2
        parts[p] = parts[p] * 37 + digit
    end

    -- left-aligned in each number, so "ab" and "ab0..." differ: pad the rest of the 5 places with 0
    local firstLen, secondLen = math.min(#name, 5), math.max(#name - 5, 0)
    parts[1] = parts[1] * 37 ^ (5 - firstLen)
    parts[2] = parts[2] * 37 ^ (5 - secondLen)
    return math.floor(parts[1]), math.floor(parts[2])
end

function SQUAD_BLUX.decode(a, b)
    local out = {}
    for _, value in ipairs({ a, b }) do
        local digits = {}
        value = math.floor(tonumber(value) or 0)
        for _ = 1, 5 do
            digits[#digits + 1] = value % 37
            value = math.floor(value / 37)
        end

        for i = 5, 1, -1 do
            if digits[i] > 0 then
                out[#out + 1] = SQUAD_BLUX.ALPHABET:sub(digits[i], digits[i])
            end
        end
    end

    return table.concat(out)
end

-- every saved build: { { n = place, name = ..., ids = { ... } }, ... } in place order
function SQUAD_BLUX.list(player)
    local out = {}
    for n = 1, SQUAD_BLUX.MAX_BUILDS do
        local count = player:getCharVar('SQUAD_BLUB_' .. n .. '_C')
        if count > 0 then
            local ids = {}
            for k = 1, math.min(count, 20) do
                local id = player:getCharVar('SQUAD_BLUB_' .. n .. '_' .. k)
                if id > 0 then
                    ids[#ids + 1] = id
                end
            end

            out[#out + 1] = { n = n, ids = ids,
                name = SQUAD_BLUX.decode(player:getCharVar('SQUAD_BLUB_' .. n .. '_A'), player:getCharVar('SQUAD_BLUB_' .. n .. '_B')) }
        end
    end

    return out
end

function SQUAD_BLUX.find(player, name)
    name = string.lower(tostring(name or ''))
    for _, b in ipairs(SQUAD_BLUX.list(player)) do
        if b.name == name then
            return b
        end
    end

    return nil
end

-- save (or replace) a build; returns true, or false and why ('name' | 'empty' | 'full')
function SQUAD_BLUX.save(player, name, ids)
    local a, bPart = SQUAD_BLUX.encode(name)
    if a == nil then
        return false, 'name'
    end

    if #ids == 0 then
        return false, 'empty'
    end

    local same = SQUAD_BLUX.find(player, name)
    local place = same and same.n or nil
    if place == nil then
        for n = 1, SQUAD_BLUX.MAX_BUILDS do
            if player:getCharVar('SQUAD_BLUB_' .. n .. '_C') == 0 then
                place = n
                break
            end
        end
    end

    if place == nil then
        return false, 'full'
    end

    local old = player:getCharVar('SQUAD_BLUB_' .. place .. '_C')
    for k = 1, 20 do
        if ids[k] ~= nil or k <= old then
            player:setCharVar('SQUAD_BLUB_' .. place .. '_' .. k, ids[k] or 0)
        end
    end

    player:setCharVar('SQUAD_BLUB_' .. place .. '_A', a)
    player:setCharVar('SQUAD_BLUB_' .. place .. '_B', bPart)
    player:setCharVar('SQUAD_BLUB_' .. place .. '_C', math.min(#ids, 20))
    return true
end

function SQUAD_BLUX.delete(player, name)
    local b = SQUAD_BLUX.find(player, name)
    if b == nil then
        return false
    end

    for k = 1, 20 do
        player:setCharVar('SQUAD_BLUB_' .. b.n .. '_' .. k, 0)
    end

    for _, suffix in ipairs({ 'A', 'B', 'C' }) do
        player:setCharVar('SQUAD_BLUB_' .. b.n .. '_' .. suffix, 0)
    end

    return true
end

-- the set a change builds on: your own set as stored (also an empty one), or, while automatic is stored, what the mate
-- has set now (st = squadBlueState)
function SQUAD_BLUX.current(player, mate, st)
    if player:getCharVar('SQUAD_BLUN_' .. mate.id) ~= 0 then
        return squadBlueSetGet(player, mate.id)
    end

    local copy = {}
    for _, id in ipairs(st.set) do
        copy[#copy + 1] = id
    end

    return copy
end

-- a spell's name from xi.magic.spell ("SHEEP_SONG" -> "Sheep Song"), or "spell <id>"
function SQUAD_BLUX.spellName(id)
    local spells = xi.magic and type(xi.magic.spell) == 'table' and xi.magic.spell or {}
    for name, sid in pairs(spells) do
        if sid == id then
            local words = {}
            for word in string.lower(name):gmatch('[^_]+') do
                words[#words + 1] = word:sub(1, 1):upper() .. word:sub(2)
            end
            return table.concat(words, ' ')
        end
    end

    return 'spell ' .. tostring(id)
end

-- the build fitted to this mate now (st = squadBlueState): kept ids, and the names of what was left out, with why
function SQUAD_BLUX.fit(st, ids)
    local byId = {}
    for _, k in ipairs(st.known) do
        byId[k.spell] = k
    end

    local kept, skipped, used = {}, {}, 0
    for _, id in ipairs(ids) do
        local k = byId[id]
        local spellName = k and k.name or SQUAD_BLUX.spellName(id)
        if k == nil then
            skipped[#skipped + 1] = spellName .. ' (not known)'
        elseif #kept >= st.slots or used + k.points > st.points then
            skipped[#skipped + 1] = spellName .. ' (no room)'
        else
            kept[#kept + 1] = id
            used = used + k.points
        end
    end

    return kept, skipped, used
end

-- the mate's blue magic now: { slots, points, used, auto, known = SquadKnownBlue list, set = { ids } } (nil if not out)
function squadBlueState(player, mate)
    if not SquadKnownBlue then
        return nil
    end

    for _, member in pairs(player:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') == mate.id then
            local st = {
                slots = member:getLocalVar('SQUAD_BLU_SLOTS'), points = member:getLocalVar('SQUAD_BLU_POINTS'),
                used = member:getLocalVar('SQUAD_BLU_USED'), auto = member:getLocalVar('SQUAD_BLU_AUTO') == 1,
                known = SquadKnownBlue(member, squadScrollsOn(player)) or {}, set = {},
            }
            for n = 1, member:getLocalVar('SQUAD_BLU_COUNT') do
                st.set[#st.set + 1] = member:getLocalVar('SQUAD_BLU_' .. n)
            end

            return st
        end
    end

    return nil
end

-- player (optional): a Randomized character's squad always learns its spells from scrolls, whatever the switch says
-- (2026-11-30, Discord Altair) a Hardcore character's squad follows its mode's profile (xi.hardcore.squadScrolls), so the
-- rule goes with the character: a normal character in a world that a Hardcore character started keeps the world's own
-- switch (the launcher writes your own value there), and a Hardcore character keeps its rule in any world.
function squadScrollsOn(player)
    if player ~= nil and xi.hardcore ~= nil and type(xi.hardcore.mode) == 'function' then
        local okM, mode = pcall(xi.hardcore.mode, player)
        if okM and mode == 4 then
            return true
        end

        if okM and type(mode) == 'number' and mode >= 1 and mode <= 3 and type(xi.hardcore.squadScrolls) == 'function' then
            local okR, on = pcall(xi.hardcore.squadScrolls, mode)
            if okR and type(on) == 'boolean' then
                return on
            end
        end
    end

    local ok, c = pcall(function()
        package.loaded['modules/custom/lua/squad_config'] = nil
        return require('modules/custom/lua/squad_config')
    end)
    return ok and type(c) == 'table' and c.spell_scrolls == true
end

-- a spell scroll given to the squad: true when it was dealt with here (learned, or why not)
function squadLearnScroll(owner, tell, itemId, takeOne)
    local sc = SquadScrollSpell and SquadScrollSpell(itemId)
    if sc == nil then
        return false
    end

    local name = prettySpellName and prettySpellName(sc.name) or sc.name
    if not squadScrollsOn(owner) then
        tell(string.format('Your squad learns %s by itself (spells come automatically on this world).', name))
        return true
    -- (2026-11-30, mark devlin) per job: refused only when every job learns it below 18 (Fire: BLM 13 but RDM 19).
    -- sc.highest comes with the 2026-11-30 map server; an older one gives only the lowest level.
    elseif (sc.highest or sc.level) < 18 then
        tell(string.format('%s comes by itself (spells below level 18 are automatic).', name))
        return true
    elseif GetSquadUnlocks(owner:getID())[SQUAD_SPELL_KEY + sc.spell] then
        tell(string.format('Your squad already knows %s.', name))
        return true
    elseif not takeOne() then
        tell('Could not take the scroll.')
        return true
    end

    UnlockSquadItem(owner:getID(), SQUAD_SPELL_KEY + sc.spell)
    if sc.level < 18 then -- (2026-11-29, UnNamedKiller) some jobs had it already
        tell(string.format('Your squad learns %s. Jobs that get it below level 18 already had it; the rest can cast it from their next call once their level fits.', name))
        return true
    end
    tell(string.format('Your squad learns %s. Every mate whose job and level fit can cast it from their next call.', name))
    return true
end

local function cooldownLeft(player, mate)
    local calledAt = player:getCharVar('SQUAD_CALLED_' .. mate.id)
    if calledAt <= 0 then
        return 0
    end

    return math.max(0, calledAt + callCooldownSec() - os.time())
end

local function callWithCooldown(player, mate)
    if not isSummoned(player, mate.id) then
        local left = cooldownLeft(player, mate)
        if left > 0 then
            say(player, string.format('%s is not ready to come out yet: %d min %02d s left.', mate.name, math.floor(left / 60), left % 60))
            return nil
        end
    end

    local trust = callMate(player, mate)
    if trust ~= nil then
        player:setCharVar('SQUAD_CALLED_' .. mate.id, os.time())
    end

    return trust
end

-----------------------------------
-- Resting with you (v1.8): while you rest (/heal), mates who are not fighting sit down too and recover HP and MP:
-- the first time after REST_FIRST_SEC, then every REST_EVERY_SEC. They stand up when you do.
-----------------------------------
local REST_FIRST_SEC = 10   -- the game makes you wait 20 seconds; mates are a little quicker
local REST_EVERY_SEC = 10
local REST_HP_PERCENT = 10  -- of their max HP per tick
local REST_MP_PERCENT = 10  -- of their max MP per tick

-- your camp, if it is in the zone you are in
local function campHere(player)
    local c = camps[player:getID()]
    return c and c.zone == player:getZoneID() and c or nil
end

-- (2026-11-22, Hasuko) !squad attack / !squad stop: see the command. Returns true when the squad was sent.
xi.squad.ATTACK_REACH = 50      -- yalms from you: as far as you can target
xi.squad.ATTACK_CAMP_REACH = 20 -- at a camp the squad only fights this close to it (CampFightRadius in trust_controller.cpp)
xi.squad.attackOrder = function(player, stop)
    local mates = squadTrusts(player)
    if stop then
        local had = player:getLocalVar('SQUAD_ATTACK_TARGET') ~= 0
        player:setLocalVar('SQUAD_ATTACK_TARGET', 0)
        if xi.bots and xi.bots.squadOrder then
            local okBots, n = pcall(xi.bots.squadOrder, player, 'stop')
            had = had or (okBots and (n or 0) > 0)
        end
        if not player:isEngaged() then
            for _, mate in ipairs(mates) do
                if mate:isEngaged() and not campHere(player) then
                    pcall(function() mate:disengage() end)
                end
            end
        end

        say(player, had and 'Your squad breaks off.' or 'Your squad has no attack order. (!squad attack sends it at your target.)')
        return false
    end

    local mob = player:getCursorTarget()
    if mob == nil or mob:getObjType() ~= xi.objType.MOB or
        (xi.allegiance and xi.allegiance.MOB and mob:getAllegiance() ~= xi.allegiance.MOB)
    then
        say(player, 'Target a monster first, then !squad attack (or the Attack button in the Squads menu). You do not have to draw your weapon.')
        return false
    end

    local name = (tostring(mob:getName()):gsub('_', ' '))
    if not mob:isAlive() then
        say(player, 'The ' .. name .. ' is already dead.')
        return false
    end

    -- (2026-11-23, Yenkei) bot players in your party take the order too
    local botCount = 0
    for _, member in pairs(player:getParty() or {}) do
        if member:getObjType() == xi.objType.PC and BotIsBot and BotIsBot(member:getID()) then
            botCount = botCount + 1
        end
    end

    if #mates == 0 and botCount == 0 then
        say(player, 'None of your squad mates is out. Call them first (!squad call all).')
        return false
    end

    if player:checkDistance(mob) > xi.squad.ATTACK_REACH then
        say(player, string.format('The %s is too far away (%d yalms; up to %d).', name, math.floor(player:checkDistance(mob)), xi.squad.ATTACK_REACH))
        return false
    end

    local c = campHere(player)
    if c then
        local p = mob:getPos()
        local away = math.sqrt((p.x - c.x) ^ 2 + (p.z - c.z) ^ 2)
        if away > xi.squad.ATTACK_CAMP_REACH then
            say(player, string.format('At a camp your squad only fights within %d yalms of it, and the %s is %d away. !squad camp off lets them roam with you.',
                xi.squad.ATTACK_CAMP_REACH, name, math.floor(away)))
            return false
        end
    end

    player:setLocalVar('SQUAD_ATTACK_TARGET', mob:getTargID())
    player:setLocalVar('SQUAD_ATTACK_ZONE', player:getZoneID())
    player:setLocalVar('SQUAD_ATTACK_SEEN', os.time())
    for _, mate in ipairs(mates) do
        if mate:getAnimation() == xi.animation.HEALING then
            mate:setAnimation(xi.animation.NONE) -- (sitting with you: up, the fight is on)
        end
    end

    if botCount > 0 and xi.bots and xi.bots.squadOrder then
        pcall(xi.bots.squadOrder, player, 'attack', mob)
    end

    say(player, 'Your squad attacks the ' .. name .. '. Stay out of it if you like: no need to draw your weapon. !squad stop calls them back.')
    return true
end

-----------------------------------
-- (F18, 2026-11-27) Rest in fights (!squad restfight, the Squads menu). Global table: this file is at Lua's limit for locals.
-- Below its MP setting, with nothing attacking it, a mate sits down while the party fights (at its camp, or near you when it
-- follows): the trust controller keeps it out of the fight while SQUAD_REST_FIGHT_ON is set and runs only its rules marked
-- Wake to act. One that acts stands it up for that action (SQUAD_REST_FIGHT_ON = 2, SQUAD_REST_WOKE = when): it stays out of
-- the fight, still only its Wake to act rules run, and it sits down again RESIT_SEC after the action, once it is done (as a
-- player who stops /heal for a Cure and rests again: the 20 s start over). Like a player's /heal: the first recovery after
-- 20 s, then every 10 s (the squad's resting amount). It stands up when hit, when moved, when you go away, when the fight is over, or at the
-- setting + BAND % MP (or full); after an interruption it waits COOLDOWN s before it sits again, so it never bobs at the
-- threshold. A resting healer still counts for the camp's Healer MP (B10). A Summoner releases its avatar first.
-----------------------------------
SQUAD_F18 = SQUAD_F18 or {}
SQUAD_F18.FIRST_SEC = 20
SQUAD_F18.EVERY_SEC = 10
SQUAD_F18.BAND      = 20
SQUAD_F18.COOLDOWN  = 15
SQUAD_F18.RESIT_SEC = 3    -- after a Wake to act action: down again this long after it started, once the action is over
-- (2026-11-28, Discord "Rest in Fights": mages keep their Range spot, 15-20 yalms out, so an 8-yalm rule almost never let
-- them sit) it sits where it stands, within the fight's reach: the camp's fight reach (20 yalms, as the trust controller's
-- CampFightReach) or this far from you when it follows you; it gets up when YOU move AWAY yalms from where you stood as it
-- sat down. Only a hit interrupts: a monster that only turns to it does not (a player must be hit too).
SQUAD_F18.CAMP_REACH   = 20
SQUAD_F18.FOLLOW_REACH = 25
SQUAD_F18.AWAY         = 10

function SQUAD_F18.partyFighting(master)
    if master:isEngaged() then
        return true
    end

    for _, mate in ipairs(squadTrusts(master)) do
        if mate:isEngaged() then
            return true
        end
    end

    return false
end

function SQUAD_F18.stop(mob, why, interrupted)
    if mob:getLocalVar('SQUAD_REST_FIGHT_ON') == 0 and mob:getAnimation() ~= xi.animation.HEALING then
        return
    end

    mob:setLocalVar('SQUAD_REST_FIGHT_ON', 0)
    if mob:getAnimation() == xi.animation.HEALING then
        mob:setAnimation(xi.animation.NONE)
    end

    if interrupted then
        mob:setLocalVar('SQUAD_RF_NEXT', os.time() + SQUAD_F18.COOLDOWN)
    end

    print(string.format('[squad] %s stops resting in the fight: %s', mob:getPacketName(), tostring(why)))
end

-- one tick; true while the mate rests in a fight (the rest of restTick waits)
function SQUAD_F18.tick(mob, master, campHere)
    local threshold = mob:getLocalVar('SQUAD_RESTFIGHT')
    local state = mob:getLocalVar('SQUAD_REST_FIGHT_ON') -- 0 = not resting, 1 = sitting, 2 = up for a Wake to act action
    local on = state ~= 0
    if threshold <= 0 or type(rawget(_G, 'SquadFoesOn')) ~= 'function' then
        if on then
            SQUAD_F18.stop(mob, 'turned off', false)
        end

        return false
    end

    local now = os.time()
    local fighting = SQUAD_F18.partyFighting(master)
    local maxMp = mob:getMaxMP()
    local mpp = maxMp > 0 and math.floor(mob:getMP() * 100 / maxMp) or 100
    local p, mp = mob:getPos(), master:getPos()
    local c = campHere(master)
    local function inReach()
        if c then
            return math.sqrt((p.x - c.x) ^ 2 + (p.z - c.z) ^ 2) <= SQUAD_F18.CAMP_REACH
        end

        return math.sqrt((p.x - mp.x) ^ 2 + (p.z - mp.z) ^ 2) <= SQUAD_F18.FOLLOW_REACH
    end

    if on then
        local why = nil
        if not fighting then
            why = 'the fight is over'
        elseif mob:getHP() < mob:getLocalVar('SQUAD_RF_HP') then
            why = 'it was hit'
        elseif math.sqrt((p.x - (mob:getLocalVar('SQUAD_RF_X') / 100 - 1000)) ^ 2 + (p.z - (mob:getLocalVar('SQUAD_RF_Z') / 100 - 1000)) ^ 2) > 1.5 then
            why = 'it was moved'
        elseif not c and math.sqrt((mp.x - (mob:getLocalVar('SQUAD_RF_MX') / 100 - 1000)) ^ 2
            + (mp.z - (mob:getLocalVar('SQUAD_RF_MZ') / 100 - 1000)) ^ 2) > SQUAD_F18.AWAY then
            why = 'you went away'
        elseif mpp >= math.min(100, threshold + SQUAD_F18.BAND) then
            why = 'its MP is back'
        end

        if why then
            SQUAD_F18.stop(mob, why, why ~= 'its MP is back' and why ~= 'the fight is over')
            return false
        end

        if state == 2 then
            -- (up for a Wake to act action) down again once the action is over: still out of the fight meanwhile, and only
            -- its Wake to act rules run (the trust controller); no recovery while it stands
            local okA, action = pcall(function() return mob:getCurrentAction() end)
            local idle = not okA or action == 16 or action == 1 or action == 0
            if idle and now - mob:getLocalVar('SQUAD_REST_WOKE') >= SQUAD_F18.RESIT_SEC then
                mob:setLocalVar('SQUAD_REST_FIGHT_ON', 1)
                mob:setLocalVar('SQUAD_REST_AT', now + SQUAD_F18.FIRST_SEC)
                mob:setAnimation(xi.animation.HEALING)
                print(string.format('[squad] %s rests again after its Wake to act rule', mob:getPacketName()))
            end

            mob:setLocalVar('SQUAD_RF_HP', mob:getHP())
            return true
        end

        if now >= mob:getLocalVar('SQUAD_REST_AT') then
            mob:setLocalVar('SQUAD_REST_AT', now + SQUAD_F18.EVERY_SEC)
            local lvl = mob:getMainLvl()
            if mob:getHP() < mob:getMaxHP() then
                mob:addHP(math.max(10 + lvl, math.floor(mob:getMaxHP() * 10 / 100)))
            end

            if maxMp > 0 and mob:getMP() < maxMp then
                mob:addMP(math.max(12 + math.floor(lvl / 2), math.floor(maxMp * 10 / 100)))
            end
        end

        mob:setLocalVar('SQUAD_RF_HP', mob:getHP()) -- (what it has now: any drop from here is a hit)
        return true
    end

    -- (an older map server cleared SQUAD_REST_FIGHT_ON for a Wake to act action: then it fights, and not down again right away)
    local woke = mob:getLocalVar('SQUAD_REST_WOKE')
    if woke > 0 and now - woke < SQUAD_F18.COOLDOWN then
        if mob:getAnimation() == xi.animation.HEALING then
            mob:setAnimation(xi.animation.NONE)
        end

        return false
    end

    if not fighting or mpp >= threshold or now < mob:getLocalVar('SQUAD_RF_NEXT') or mob:getLocalVar('SQUAD_PULL_PHASE') ~= 0
        or not inReach() then
        return false
    end

    local okA, action = pcall(function() return mob:getCurrentAction() end)
    if okA and action ~= 16 and action ~= 1 and action ~= 0 then
        return false -- (casting, a weapon skill ...: not in the middle of it)
    end

    if xi.squad.summoner and type(xi.squad.summoner.onRest) == 'function' and SquadHasPet(mob) then
        pcall(xi.squad.summoner.onRest, mob)
    end

    mob:setLocalVar('SQUAD_REST_FIGHT_ON', 1)
    mob:setLocalVar('SQUAD_REST_WOKE', 0)
    mob:setLocalVar('SQUAD_REST_AT', now + SQUAD_F18.FIRST_SEC)
    mob:setLocalVar('SQUAD_RF_HP', mob:getHP())
    mob:setLocalVar('SQUAD_RF_X', math.floor((p.x + 1000) * 100))
    mob:setLocalVar('SQUAD_RF_Z', math.floor((p.z + 1000) * 100))
    mob:setLocalVar('SQUAD_RF_MX', math.floor((mp.x + 1000) * 100)) -- (where you stood: you moving away gets it up)
    mob:setLocalVar('SQUAD_RF_MZ', math.floor((mp.z + 1000) * 100))
    mob:setAnimation(xi.animation.HEALING)
    -- (no percent sign: the server's print reads the text as a format and drops a line with one)
    print(string.format('[squad] %s rests in the fight (MP %d of 100, setting %d)', mob:getPacketName(), mpp, threshold))
    return true
end

-----------------------------------
-- (2026-11-28, Discord "Rest in Fights": TheGreatCacnea, Tetsu) Rest when idle: out of a fight, once you have stood still
-- STILL_SEC seconds, a mate below full HP or MP that is standing still too sits down and rests to full, with the same
-- amounts as resting with you. It gets up when you move MOVE yalms, when a fight starts, when it is engaged, or when it is
-- full. Not the puller on its way, not a mate sent to attack, not a Summoner with its avatar out (its "between pulls"
-- setting decides about the avatar). On by default; !squad idlerest off turns it off (SQUAD_IDLEREST_OFF).
-- Global table: this file is at Lua's limit for locals.
-----------------------------------
-- XI: Forever Offline (2026-11-28, Discord "mage threat"): the engage delay (!squad delay). A mate whose player never chose
-- one waits by its job: the mages 3 s, so the tank's first hits land before their first cure or debuff draws the monster.
-- A choice the player made, 0 included, always wins (char var SQUAD_DELAYSET_<id> = 1 marks it as chosen; a delay above 0
-- set before this marker existed counts as chosen too).
SQUAD_DELAY = SQUAD_DELAY or {}
SQUAD_DELAY.MAGE_SECS = 3
SQUAD_DELAY.MAGE_JOBS = { [3] = true, [4] = true, [5] = true, [20] = true, [21] = true } -- WHM BLM RDM SCH GEO

function SQUAD_DELAY.chosen(player, mateId)
    return player:getCharVar('SQUAD_DELAYSET_' .. mateId) ~= 0 or player:getCharVar('SQUAD_DELAY_' .. mateId) ~= 0
end

function SQUAD_DELAY.secs(player, mateId, job)
    if SQUAD_DELAY.chosen(player, mateId) then
        return player:getCharVar('SQUAD_DELAY_' .. mateId)
    end
    return SQUAD_DELAY.MAGE_JOBS[job or 0] and SQUAD_DELAY.MAGE_SECS or 0
end

-----------------------------------
-- (2026-11-30, Discord: "there are no animations for /heal") The rest pose. A resting mate has the HEALING pose (with you,
-- Rest in fights, idle rest), and the game client never shows a pose on a squad mate: it drops the pose from the
-- update. Ashita can set it in the client, so the server tells the player's servermenu which mates sit:
-- squadpanel:rest|<the mate's target index>|<1 sits, 0 stands>, once per change, only after the menu asked for it
-- (!squad restpose on, offered as the cap word restpose). A player without the menu never sees these lines.
-- Global table: this file is at Lua's limit for locals.
-----------------------------------
SQUAD_RESTPOSE = SQUAD_RESTPOSE or {}

SQUAD_RESTPOSE.HEAL = 33 -- (the /heal pose: resting)
SQUAD_RESTPOSE.SIT  = 47 -- (the /sit pose: idle, SQUAD_IDLEFUN below; only shown, the mate's real pose stays as it is)

-- the pose the client should show for this mate: 0 standing
function SQUAD_RESTPOSE.pose(mob)
    if not mob:isAlive() then
        return 0
    end

    if mob:getAnimation() == xi.animation.HEALING then
        return SQUAD_RESTPOSE.HEAL
    end

    return mob:getLocalVar('SQUAD_IDLE_SIT') == 1 and SQUAD_RESTPOSE.SIT or 0
end

-- one mate's TICK: squadpanel:rest|<target index>|<pose> when it changes. SQUAD_REST_SHOWN: the pose said + 1 (0 = not
-- said yet)
function SQUAD_RESTPOSE.tick(mob, owner)
    if owner == nil or owner:getObjType() ~= xi.objType.PC or owner:getLocalVar('SQUAD_RESTPOSE') == 0 then
        return
    end

    local pose = SQUAD_RESTPOSE.pose(mob)
    local shown = mob:getLocalVar('SQUAD_REST_SHOWN')
    if shown == pose + 1 then
        return
    end

    mob:setLocalVar('SQUAD_REST_SHOWN', pose + 1)
    if shown == 0 and pose == 0 then
        return -- (standing, as the client already shows it: nothing to say)
    end

    say(owner, string.format('squadpanel:rest|%d|%d', mob:getTargID(), pose))
end

-----------------------------------
-- (2026-11-30) Idle: out of a fight, while you stand still, the squad looks alive. After IDLE_EMOTE_AFTER seconds a
-- mate now and then does a calm emote (one mate every EMOTE_GAP seconds, for the whole squad; motion only, nothing in
-- the chat log); after about SIT_AFTER seconds each mate may sit down (/sit, SIT_CHANCE of them, at their own moment).
-- The /sit is only shown (SQUAD_RESTPOSE: servermenu sets it in the client); the mate's real pose is untouched, so
-- nothing it does changes. A mate that needs HP or MP rests (/heal) as before, which takes over. Everything stops when
-- you move, a fight starts or the mate has something to do. !squad idle on | off (char var SQUAD_IDLE_OFF), on by default.
-- Global table: this file is at Lua's limit for locals.
-----------------------------------
SQUAD_IDLEFUN = SQUAD_IDLEFUN or {}
SQUAD_IDLEFUN.EMOTE_AFTER = 20
SQUAD_IDLEFUN.EMOTE_GAP   = { 30, 90 }
SQUAD_IDLEFUN.SIT_AFTER   = { 45, 120 } -- (r17, the owner: "they all sit a little too soon")
SQUAD_IDLEFUN.SIT_CHANCE  = 60
SQUAD_IDLEFUN.MATE_MOVE   = 0.3
-- xi.emote ids (data/enums/emote.yaml): BOW, WAVE, JOY, STAGGER, SIGH, THINK, HURRAY
SQUAD_IDLEFUN.EMOTES = { 1, 8, 11, 18, 19, 32, 43 }
-- seated (/sit): the ones a seated character does in the game (WAVE, YES, LAUGH). (2026-12-03, Discord Frost; the owner)
-- no CLAP (13): its sound, again and again at a camp, was the one people found annoying
SQUAD_IDLEFUN.SEATED_EMOTES = { 8, 7, 4 }
SQUAD_IDLEFUN.SEATED_FOR  = { 120, 240 } -- a seated mate gets up after this long, does an emote ...
SQUAD_IDLEFUN.UP_FOR      = { 20, 60 }   -- ... and sits down again after this long
SQUAD_IDLEFUN.UP_EMOTE    = 2            -- (seconds after it got up: the client shows it standing first)
-- The ring (trust_controller.cpp RingHold, squad_ring.h): while you stand still (or rest with /heal) the mates stand
-- around you, each RING_R yalms x 100 out, instead of in the follow line. Each mate joins at its own moment, RING_JOIN
-- seconds after the ring began (the owner: "not all at once"); one that wants to rest goes at once. A mate's SQUAD_RING
-- (read by the map server) lapses RING_SEC after the last tick that kept it; it sits or rests only RING_SETTLE seconds
-- after it joined and once it stands still.
SQUAD_IDLEFUN.RING_SEC    = 3
SQUAD_IDLEFUN.RING_SETTLE = 2
SQUAD_IDLEFUN.RING_R      = { 250, 400 }
SQUAD_IDLEFUN.RING_JOIN   = { 0, 20 }
-- (r18, the owner: the even ring "did not feel random or natural") a loose group instead: each mate its own random spot
-- GROUP_R yalms from you, never within GROUP_AHEAD degrees of straight ahead, GROUP_GAP from you and the others; a mate
-- already within STAY_WITHIN stays where it is. Facing: FACE_YOU % you, FACE_MATE % the nearest other mate, the rest
-- anywhere. Now and then (WANDER) a standing mate takes a few steps to a new spot.
SQUAD_IDLEFUN.GROUP_R     = { 2.0, 5.0 }
SQUAD_IDLEFUN.GROUP_AHEAD = 50
SQUAD_IDLEFUN.GROUP_GAP   = 1.5
SQUAD_IDLEFUN.STAY_WITHIN = 4.5
SQUAD_IDLEFUN.FACE_YOU    = 45
SQUAD_IDLEFUN.FACE_MATE   = 30
SQUAD_IDLEFUN.WANDER      = { 120, 300 }
-- (r19, the owner: players may think a seated squad will not fight, and not everyone reads tooltips) a one-time hint
-- per character the first time a mate sits (char var SQUAD_IDLE_HINT), and a short line in party chat now and then
-- (UP_CHANCE %, at most one per UP_GAP seconds for the squad; not with !squad chat off) when a fight gets a seated mate up
SQUAD_IDLEFUN.HINT = 'Your squad relaxes while you wait. They get up and fight the moment a fight starts. ' ..
    '(Idle in the Squads menu, or !squad idle off, turns it off.)'
SQUAD_IDLEFUN.UP_CHANCE = 35
SQUAD_IDLEFUN.UP_GAP    = 60
SQUAD_IDLEFUN.UP_LINES  = {
    'Up we go!', 'Finally, some action.', 'Right, break\'s over.', 'On my feet!', 'I was just getting comfortable...',
    'Here they come!', 'Coming!', 'Already? Fine, fine.',
}

-- a fight got this seated mate up: now and then it says so
function SQUAD_IDLEFUN.upLine(mob, master)
    local now = os.time()
    if master:getCharVar('SQUAD_CHAT_OFF') == 1 or now < master:getLocalVar('SQUAD_IDLE_UPLINE_AT') or
        math.random(1, 100) > SQUAD_IDLEFUN.UP_CHANCE
    then
        return
    end

    master:setLocalVar('SQUAD_IDLE_UPLINE_AT', now + SQUAD_IDLEFUN.UP_GAP)
    local lines = SQUAD_IDLEFUN.UP_LINES
    pcall(function() master:printToPlayer(lines[math.random(1, #lines)], 4, mob:getPacketName()) end)
end

function SQUAD_IDLEFUN.on(master)
    return master:getCharVar('SQUAD_IDLE_OFF') ~= 1
end

-- true while this mate may sit or do an emote: out of every fight, with nothing to do
function SQUAD_IDLEFUN.free(mob, master)
    if not master:isAlive() or master:isEngaged() or mob:isEngaged() or SQUAD_F18.partyFighting(master) then
        return false
    end

    if mob:getLocalVar('SQUAD_PULL_PHASE') ~= 0 or master:getLocalVar('SQUAD_ATTACK_TARGET') ~= 0 or
        mob:getLocalVar('SQUAD_REST_FIGHT_ON') ~= 0 or mob:getAnimation() ~= xi.animation.NONE
    then
        return false
    end

    local enc, dec = SQUAD_IDLEREST.enc, SQUAD_IDLEREST.dec
    local p = mob:getPos()
    local still = math.sqrt((p.x - dec(mob:getLocalVar('SQUAD_IF_X'))) ^ 2 + (p.z - dec(mob:getLocalVar('SQUAD_IF_Z'))) ^ 2)
        <= SQUAD_IDLEFUN.MATE_MOVE
    mob:setLocalVar('SQUAD_IF_X', enc(p.x))
    mob:setLocalVar('SQUAD_IF_Z', enc(p.z))
    if not still then
        return false
    end

    local okA, action = pcall(function() return mob:getCurrentAction() end)
    return not okA or action == 16 or action == 0
end

-- true while the squad should stand in the ring around you: Idle on, out of every fight, no camp here, and you have stood
-- still STILL_SEC seconds or rest (/heal)
function SQUAD_IDLEFUN.ringWanted(master, stillFor)
    if not SQUAD_IDLEFUN.on(master) or not master:isAlive() or master:isEngaged() or SQUAD_F18.partyFighting(master) or
        master:getLocalVar('SQUAD_ATTACK_TARGET') ~= 0 or campHere(master)
    then
        return false
    end

    return stillFor >= SQUAD_IDLEREST.STILL_SEC or master:getAnimation() == xi.animation.HEALING
end

-- keeps the ring on (SQUAD_RING) and lays it out once per still spell: where you stand and face then (it stays put while
-- you turn)
function SQUAD_IDLEFUN.ringTick(master, now, stillAt, stillFor)
    if not SQUAD_IDLEFUN.ringWanted(master, stillFor) then
        return
    end

    if master:getLocalVar('SQUAD_RING_FOR') ~= stillAt then
        local p = master:getPos()
        master:setLocalVar('SQUAD_RING_FOR', stillAt)
        master:setLocalVar('SQUAD_RING_SINCE', now)
        master:setLocalVar('SQUAD_RING_X', SQUAD_IDLEREST.enc(p.x))
        master:setLocalVar('SQUAD_RING_Z', SQUAD_IDLEREST.enc(p.z))
        master:setLocalVar('SQUAD_RING_ROT', (p.rot or 0) + 1)
    end

    master:setLocalVar('SQUAD_RING', now + SQUAD_IDLEFUN.RING_SEC)
end

-- this mate's moment to join the ring of this still spell; pull: it wants to rest, so it goes now
function SQUAD_IDLEFUN.joinAt(mob, now, stillAt, pull)
    if pull then
        if mob:getLocalVar('SQUAD_RING_JOIN_FOR') ~= stillAt or mob:getLocalVar('SQUAD_RING_JOIN') > now then
            mob:setLocalVar('SQUAD_RING_JOIN_FOR', stillAt)
            mob:setLocalVar('SQUAD_RING_JOIN', now)
        end
    elseif mob:getLocalVar('SQUAD_RING_JOIN_FOR') ~= stillAt then
        mob:setLocalVar('SQUAD_RING_JOIN_FOR', stillAt)
        mob:setLocalVar('SQUAD_RING_JOIN', now + math.random(SQUAD_IDLEFUN.RING_JOIN[1], SQUAD_IDLEFUN.RING_JOIN[2]))
    end

    return mob:getLocalVar('SQUAD_RING_JOIN')
end

-- true while this mate must not sit down yet: the ring is due or on and it is not on its spot yet (it would glide there
-- seated). key: the caller's own local vars for "where it stood last time" (restTick and the idle tick both ask, in one
-- AI tick). pull: it wants to rest: it joins the ring now instead of at its own moment.
function SQUAD_IDLEFUN.holdSit(mob, master, key, pull)
    local now = os.time()
    local stillAt = master:getLocalVar('SQUAD_STILL_AT')
    local stillFor = stillAt > 0 and now - stillAt or 0
    if SQUAD_IDLEFUN.ringWanted(master, stillFor) and master:getLocalVar('SQUAD_RING_FOR') ~= stillAt then
        if pull then
            SQUAD_IDLEFUN.joinAt(mob, now, stillAt, true)
        end

        return true -- (due, not laid out yet: this tick's idle step does it)
    end

    if master:getLocalVar('SQUAD_RING') <= now then
        return false
    end

    if mob:getLocalVar('SQUAD_RING') <= now then
        SQUAD_IDLEFUN.joinAt(mob, now, stillAt, pull)
        return true -- (not in the ring yet: its idle step brings it in)
    end

    local enc, dec = SQUAD_IDLEREST.enc, SQUAD_IDLEREST.dec
    local p = mob:getPos()
    local moved = math.sqrt((p.x - dec(mob:getLocalVar(key .. '_X'))) ^ 2 + (p.z - dec(mob:getLocalVar(key .. '_Z'))) ^ 2)
        > SQUAD_IDLEFUN.MATE_MOVE
    mob:setLocalVar(key .. '_X', enc(p.x))
    mob:setLocalVar(key .. '_Z', enc(p.z))
    return moved or now - mob:getLocalVar('SQUAD_RING_SINCE') < SQUAD_IDLEFUN.RING_SETTLE
end

-- the game's rotation (0-255) from a to b (utils.cpp worldAngle)
function SQUAD_IDLEFUN.rotTo(ax, az, bx, bz)
    local r = math.floor(-(math.atan2 or math.atan)(bz - az, bx - ax) * 128 / math.pi)
    return (r % 256 + 256) % 256
end

-- this mate's spot and facing in the loose group (SQUAD_RING_SX/SZ/FACE, read by the map server). stay: a mate already
-- close enough (and clear of the others) keeps where it stands.
function SQUAD_IDLEFUN.pickSpot(mob, master, stay)
    local F, enc, dec = SQUAD_IDLEFUN, SQUAD_IDLEREST.enc, SQUAD_IDLEREST.dec
    local cx, cz = dec(master:getLocalVar('SQUAD_RING_X')), dec(master:getLocalVar('SQUAD_RING_Z'))
    local now = os.time()
    local others = {}
    for _, other in ipairs(squadTrusts(master)) do
        if other:getID() ~= mob:getID() then
            local ox, oz = other:getLocalVar('SQUAD_RING_SX'), other:getLocalVar('SQUAD_RING_SZ')
            if ox ~= 0 and oz ~= 0 and other:getLocalVar('SQUAD_RING') > now then
                others[#others + 1] = { x = dec(ox), z = dec(oz) }
            else
                local op = other:getPos()
                others[#others + 1] = { x = op.x, z = op.z }
            end
        end
    end

    local function clear(x, z)
        if math.sqrt((x - cx) ^ 2 + (z - cz) ^ 2) < F.GROUP_GAP then
            return false
        end

        for _, o in ipairs(others) do
            if math.sqrt((x - o.x) ^ 2 + (z - o.z) ^ 2) < F.GROUP_GAP then
                return false
            end
        end

        return true
    end

    local p = mob:getPos()
    local sx, sz = p.x, p.z
    if not (stay and math.sqrt((p.x - cx) ^ 2 + (p.z - cz) ^ 2) <= F.STAY_WITHIN and clear(p.x, p.z)) then
        local forward = -(master:getLocalVar('SQUAD_RING_ROT') - 1) * math.pi / 128
        for _ = 1, 10 do
            local a = math.rad(math.random(F.GROUP_AHEAD, 360 - F.GROUP_AHEAD))
            local r = F.GROUP_R[1] + math.random() * (F.GROUP_R[2] - F.GROUP_R[1])
            sx, sz = cx + r * math.cos(forward + a), cz + r * math.sin(forward + a)
            if clear(sx, sz) then
                break
            end
        end
    end

    mob:setLocalVar('SQUAD_RING_SX', enc(sx))
    mob:setLocalVar('SQUAD_RING_SZ', enc(sz))

    local roll, face = math.random(1, 100), nil
    if roll <= F.FACE_YOU then
        face = F.rotTo(sx, sz, cx, cz)
    elseif roll <= F.FACE_YOU + F.FACE_MATE and #others > 0 then
        local best, bestD = nil, math.huge
        for _, o in ipairs(others) do
            local d = (o.x - sx) ^ 2 + (o.z - sz) ^ 2
            if d < bestD then
                best, bestD = o, d
            end
        end

        face = F.rotTo(sx, sz, best.x, best.z)
    else
        face = math.random(0, 255)
    end

    mob:setLocalVar('SQUAD_RING_FACE', face + 1)
end

function SQUAD_IDLEFUN.emote(mob, list)
    local mode = xi.emoteMode and xi.emoteMode.MOTION or 2
    pcall(function() mob:sendEmote(nil, list[math.random(1, #list)], mode, false) end)
end

function SQUAD_IDLEFUN.tick(mob, master)
    -- GAMBITS_SEAM v1 (move gate): idlefun_tick
    if mob:getLocalVar('GAMBITS_OWNED') ~= 0 then return end
    if master == nil or master:getObjType() ~= xi.objType.PC or not mob:isAlive() then
        return
    end

    local now = os.time()
    SQUAD_IDLEREST.playerStill(master, now) -- (keeps SQUAD_STILL_AT: when you last moved)
    local stillAt = master:getLocalVar('SQUAD_STILL_AT')
    local stillFor = stillAt > 0 and now - stillAt or 0
    SQUAD_IDLEFUN.ringTick(master, now, stillAt, stillFor)

    -- this mate in the ring: from its own moment on, while the ring is on (the map server reads the mate's SQUAD_RING)
    if master:getLocalVar('SQUAD_RING') > now and now >= SQUAD_IDLEFUN.joinAt(mob, now, stillAt, false) then
        if mob:getLocalVar('SQUAD_RING') <= now or mob:getLocalVar('SQUAD_RING_PICK_FOR') ~= stillAt then
            mob:setLocalVar('SQUAD_RING_PICK_FOR', stillAt)
            mob:setLocalVar('SQUAD_RING_SINCE', now)
            mob:setLocalVar('SQUAD_RING_MOVE_AT', now + math.random(SQUAD_IDLEFUN.WANDER[1], SQUAD_IDLEFUN.WANDER[2]))
            SQUAD_IDLEFUN.pickSpot(mob, master, true)
        end

        mob:setLocalVar('SQUAD_RING', now + SQUAD_IDLEFUN.RING_SEC)
    end

    -- a new still spell (you moved: SQUAD_STILL_AT changed): this mate's ring radius and when it first sits
    if mob:getLocalVar('SQUAD_IDLE_FOR') ~= stillAt then
        mob:setLocalVar('SQUAD_IDLE_FOR', stillAt)
        mob:setLocalVar('SQUAD_RING_R', math.random(SQUAD_IDLEFUN.RING_R[1], SQUAD_IDLEFUN.RING_R[2]))
        local sits = math.random(1, 100) <= SQUAD_IDLEFUN.SIT_CHANCE
        mob:setLocalVar('SQUAD_IDLE_NEXT', sits and stillAt + math.random(SQUAD_IDLEFUN.SIT_AFTER[1], SQUAD_IDLEFUN.SIT_AFTER[2]) or 0)
        mob:setLocalVar('SQUAD_IDLE_SIT', 0)
        mob:setLocalVar('SQUAD_IDLE_UP_EMOTE', 0)
    end

    local free = SQUAD_IDLEFUN.on(master) and SQUAD_IDLEFUN.free(mob, master)
    if not free or stillFor < SQUAD_IDLEREST.STILL_SEC or SQUAD_IDLEFUN.holdSit(mob, master, 'SQUAD_RI') then
        if mob:getLocalVar('SQUAD_IDLE_SIT') == 1 then
            if master:isEngaged() or mob:isEngaged() or SQUAD_F18.partyFighting(master) then
                SQUAD_IDLEFUN.upLine(mob, master) -- (r19) a fight got it up
            end

            mob:setLocalVar('SQUAD_IDLE_SIT', 0)
            mob:setLocalVar('SQUAD_IDLE_NEXT', now + math.random(5, 15)) -- (it sits again a little later)
        end

        return
    end

    -- seated for SEATED_FOR, up for UP_FOR (with an emote as it gets up), seated again ...
    local seated = mob:getLocalVar('SQUAD_IDLE_SIT') == 1
    local nextAt = mob:getLocalVar('SQUAD_IDLE_NEXT')
    if nextAt > 0 and now >= nextAt then
        if seated then
            mob:setLocalVar('SQUAD_IDLE_SIT', 0)
            mob:setLocalVar('SQUAD_IDLE_NEXT', now + math.random(SQUAD_IDLEFUN.UP_FOR[1], SQUAD_IDLEFUN.UP_FOR[2]))
            mob:setLocalVar('SQUAD_IDLE_UP_EMOTE', now + SQUAD_IDLEFUN.UP_EMOTE)
        else
            mob:setLocalVar('SQUAD_IDLE_SIT', 1)
            mob:setLocalVar('SQUAD_IDLE_NEXT', now + math.random(SQUAD_IDLEFUN.SEATED_FOR[1], SQUAD_IDLEFUN.SEATED_FOR[2]))
            if master:getCharVar('SQUAD_IDLE_HINT') == 0 then
                master:setCharVar('SQUAD_IDLE_HINT', 1) -- (r19) once per character
                say(master, SQUAD_IDLEFUN.HINT)
            end
        end

        return
    end

    local upEmote = mob:getLocalVar('SQUAD_IDLE_UP_EMOTE')
    if upEmote > 0 and now >= upEmote and not seated then
        mob:setLocalVar('SQUAD_IDLE_UP_EMOTE', 0)
        SQUAD_IDLEFUN.emote(mob, SQUAD_IDLEFUN.EMOTES)
        return
    end

    -- (r18) now and then a standing mate in the group takes a few steps to a new spot (and looks another way)
    local moveAt = mob:getLocalVar('SQUAD_RING_MOVE_AT')
    if not seated and moveAt > 0 and now >= moveAt and mob:getLocalVar('SQUAD_RING') > now then
        mob:setLocalVar('SQUAD_RING_MOVE_AT', now + math.random(SQUAD_IDLEFUN.WANDER[1], SQUAD_IDLEFUN.WANDER[2]))
        mob:setLocalVar('SQUAD_RING_SINCE', now)
        SQUAD_IDLEFUN.pickSpot(mob, master, false)
        return
    end

    -- an emote: one for the whole squad every EMOTE_GAP seconds (kept on you), by whichever free mate comes first; a
    -- seated mate picks one a seated character can do
    if master:getLocalVar('SQUAD_IDLE_EMOTE_FOR') ~= stillAt then
        master:setLocalVar('SQUAD_IDLE_EMOTE_FOR', stillAt)
        master:setLocalVar('SQUAD_IDLE_EMOTE_AT', stillAt + SQUAD_IDLEFUN.EMOTE_AFTER + math.random(0, 15))
    end

    if now < master:getLocalVar('SQUAD_IDLE_EMOTE_AT') or math.random(1, 2) == 1 then
        return -- (half the time the next mate's tick gets it: not always the same mate)
    end

    master:setLocalVar('SQUAD_IDLE_EMOTE_AT', now + math.random(SQUAD_IDLEFUN.EMOTE_GAP[1], SQUAD_IDLEFUN.EMOTE_GAP[2]))
    SQUAD_IDLEFUN.emote(mob, seated and SQUAD_IDLEFUN.SEATED_EMOTES or SQUAD_IDLEFUN.EMOTES)
end

SQUAD_IDLEREST = SQUAD_IDLEREST or {}
SQUAD_IDLEREST.STILL_SEC = 5
SQUAD_IDLEREST.MOVE      = 2
SQUAD_IDLEREST.MATE_MOVE = 0.3 -- (the mate itself, from one tick to the next: still walking up to you)

function SQUAD_IDLEREST.enc(v) return math.floor((v + 1000) * 100) end
function SQUAD_IDLEREST.dec(v) return v / 100 - 1000 end

-- true once the player has been still STILL_SEC seconds (the spot is kept on the player; every mate's tick updates it)
function SQUAD_IDLEREST.playerStill(master, now)
    local idleEnc, idleDec = SQUAD_IDLEREST.enc, SQUAD_IDLEREST.dec
    local p = master:getPos()
    local at = master:getLocalVar('SQUAD_STILL_AT')
    local dx = p.x - idleDec(master:getLocalVar('SQUAD_STILL_X'))
    local dz = p.z - idleDec(master:getLocalVar('SQUAD_STILL_Z'))
    if at == 0 or math.sqrt(dx * dx + dz * dz) > SQUAD_IDLEREST.MOVE then
        master:setLocalVar('SQUAD_STILL_X', idleEnc(p.x))
        master:setLocalVar('SQUAD_STILL_Z', idleEnc(p.z))
        master:setLocalVar('SQUAD_STILL_AT', now)
        return false
    end

    return now - at >= SQUAD_IDLEREST.STILL_SEC
end

function SQUAD_IDLEREST.wants(mob, master, now)
    if master:getCharVar('SQUAD_IDLEREST_OFF') == 1 or not master:isAlive() then
        return false
    end

    local idleEnc, idleDec = SQUAD_IDLEREST.enc, SQUAD_IDLEREST.dec
    local still = SQUAD_IDLEREST.playerStill(master, now)
    local p = mob:getPos()
    local mateStill = math.sqrt((p.x - idleDec(mob:getLocalVar('SQUAD_IR_X'))) ^ 2 + (p.z - idleDec(mob:getLocalVar('SQUAD_IR_Z'))) ^ 2)
        <= SQUAD_IDLEREST.MATE_MOVE
    mob:setLocalVar('SQUAD_IR_X', idleEnc(p.x))
    mob:setLocalVar('SQUAD_IR_Z', idleEnc(p.z))
    if not still or master:isEngaged() or mob:isEngaged() or SQUAD_F18.partyFighting(master) then
        return false
    end

    if mob:getLocalVar('SQUAD_PULL_PHASE') ~= 0 or master:getLocalVar('SQUAD_ATTACK_TARGET') ~= 0 or SquadHasPet(mob) then
        return false
    end

    local hurt = mob:getHP() < mob:getMaxHP() or (mob:getMaxMP() > 0 and mob:getMP() < mob:getMaxMP())
    if not hurt then
        return false
    end

    -- already sitting: it stays down while you stay still; else only once it stands still and does nothing
    if mob:getAnimation() == xi.animation.HEALING then
        return true
    end

    local okA, action = pcall(function() return mob:getCurrentAction() end)
    return mateStill and (not okA or action == 16 or action == 0)
end

restTick = function(mob)
    -- GAMBITS_SEAM v1 (move gate): rest_tick
    if mob:getLocalVar('GAMBITS_OWNED') ~= 0 then return end
    local master = mob:getMaster()
    if master == nil or master:getObjType() ~= xi.objType.PC or not mob:isAlive() then
        return
    end

    -- (F18) resting while the party fights comes first; when it is not on, everything below is as before
    if SQUAD_F18.tick(mob, master, campHere) then
        return
    end

    local sitting = mob:getAnimation() == xi.animation.HEALING
    -- (2026-11-22: the camp pulls while you rest now, so the puller on its way out must not be sat down with you)
    local resting = master:getAnimation() == xi.animation.HEALING and not mob:isEngaged() and not master:isEngaged() and
        mob:getLocalVar('SQUAD_PULL_PHASE') == 0 and
        master:getLocalVar('SQUAD_ATTACK_TARGET') == 0 -- (!squad attack: sent in while you rest, so not sitting with you)

    -- At camp (unless !squad camp rest off): rest between fights while the pull is out, until full again
    local c = camps[master:getID()]
    if not resting and c and c.zone == master:getZoneID() and master:getCharVar('SQUAD_CAMP_NOREST') == 0 and not mob:isEngaged() and
        mob:getLocalVar('SQUAD_PULL_PHASE') == 0
    then
        local p = mob:getPos()
        local hurt = mob:getHP() < mob:getMaxHP() or (mob:getMaxMP() > 0 and mob:getMP() < mob:getMaxMP())
        resting = hurt and math.sqrt((p.x - c.x) ^ 2 + (p.z - c.z) ^ 2) <= 8
    end

    -- (2026-11-28) Rest when idle: out of a fight while you stand still (SQUAD_IDLEREST above)
    if not resting then
        local okIdle, idle = pcall(SQUAD_IDLEREST.wants, mob, master, os.time())
        resting = okIdle and idle == true
    end

    if not resting then
        if sitting then
            mob:setAnimation(xi.animation.NONE)
        end

        return
    end

    local now = os.time()
    if not sitting and SQUAD_IDLEFUN ~= nil and SQUAD_IDLEFUN.holdSit(mob, master, 'SQUAD_RS', true) then
        return -- (2026-11-30) the idle ring is forming: it sits down once it stands on its spot
    end

    if not sitting then
        -- (F13) as a player must, a Summoner releases its avatar before it sits down (and calls none while it rests)
        if xi.squad.summoner and type(xi.squad.summoner.onRest) == 'function' and SquadHasPet(mob) then
            pcall(xi.squad.summoner.onRest, mob)
        end

        mob:setAnimation(xi.animation.HEALING)
        mob:setLocalVar('SQUAD_REST_AT', now + REST_FIRST_SEC)
        return
    end

    if now < mob:getLocalVar('SQUAD_REST_AT') then
        return
    end

    mob:setLocalVar('SQUAD_REST_AT', now + REST_EVERY_SEC)
    -- 10% of the max, but never less than a resting player of that level gets (a low-level mate has little MP,
    -- and 10% of 20 MP was 2 a tick)
    local lvl = mob:getMainLvl()
    if mob:getHP() < mob:getMaxHP() then
        mob:addHP(math.max(10 + lvl, math.floor(mob:getMaxHP() * REST_HP_PERCENT / 100)))
    end

    if mob:getMaxMP() > 0 and mob:getMP() < mob:getMaxMP() then
        mob:addMP(math.max(12 + math.floor(lvl / 2), math.floor(mob:getMaxMP() * REST_MP_PERCENT / 100)))
    end
end

-- Called from each mate's tick: when your level no longer matches the level the squad came out at, or a mate who is out
-- levelled up (SQUAD_RELEVEL = their new level, set by grantSquadExp), call everyone again once the fight is over
resyncSquad = function(mob)
    local master = mob:getMaster()
    if master == nil or master:getObjType() ~= xi.objType.PC then
        return
    end

    local cap = master:getMainLvl()
    local relevel = mob:getLocalVar('SQUAD_RELEVEL')
    if relevel > 0 and (SYNC_TO_PLAYER and math.min(relevel, cap) or relevel) == mob:getMainLvl() then
        mob:setLocalVar('SQUAD_RELEVEL', 0) -- (synced below their new level: nothing would change)
        relevel = 0
    end

    if relevel == 0 then
        if not SYNC_TO_PLAYER or mob:getLocalVar('SQUAD_CAP') == cap then
            return
        end

        -- your level changed, but would this mate's? (a mate below both levels stays as it is)
        local own = mob:getLocalVar('SQUAD_OWN')
        if own > 0 and math.min(own, cap) == mob:getMainLvl() then
            mob:setLocalVar('SQUAD_CAP', cap)
            return
        end
    end

    local now = os.time()
    if now - master:getLocalVar('SQUAD_RESYNC_AT') < RESYNC_EVERY_SEC or master:isEngaged() then
        return
    end

    master:setLocalVar('SQUAD_RESYNC_AT', now)

    local out = {}
    for _, member in pairs(master:getPartyWithTrusts()) do
        if member:getObjType() == xi.objType.TRUST then
            if member:isEngaged() then
                return -- someone is still fighting: try again in a moment
            end

            local squadId = member:getLocalVar('SQUAD_ID')
            if squadId > 0 then
                out[squadId] = true
            end
        end
    end

    local squad = GetSquad(master:getID())
    local again = {}
    for _, mate in ipairs(squad) do
        if out[mate.id] then
            again[#again + 1] = mate
        end
    end

    if #again == 0 then
        return
    end

    master:clearTrusts()
    if relevel > 0 then
        say(master, string.format('%s comes back at level %d.', mob:getPacketName(), relevel))
    else
        say(master, string.format('Your squad matches your level (%d).', cap))
    end
    for index, mate in ipairs(again) do
        master:timer(RECALL_WAIT_MS + (index - 1) * CALL_GAP_MS, function(entity)
            callMate(entity, mate)
        end)
    end
end

-- Trading gear to a squad mate: every new piece of equipment is kept by the squad for good and every mate can
-- wear it (the same collection !squad give fills). Called from squad.cpp when you trade with one of your mates.
xi = xi or {}
xi.squad = xi.squad or {}

local function prettyItem(name)
    return (string.gsub(string.gsub(name, '_', ' '), '(%a)([%w]*)', function(first, rest)
        return string.upper(first) .. rest
    end))
end

-- Spell commands typed in party chat (see squad.cpp). result: cast, unknown, notready, notarget or busy
xi.squad.onSpellCommand = function(player, trust, spellName, result)
    -- (B9 / B11) far / approach / stepin come from the rebuilt squad.cpp; squad_requests.lua says them in its own words, and with
    -- its fixes off they map to the nearest old line
    local events = { cast = 'spellcast', unknown = 'spellunknown', notready = 'spellnotready', notarget = 'spellnotarget', busy = 'spellbusy',
        far = 'spellnotarget', approach = 'spellcast', stepin = 'spellcast', refused = 'spellrefused' }
    local event = events[result]
    if result == 'refused' then
        -- (squad.cpp trySquadCast: SQUAD_REFUSED_WHY 1 a Raise waiting, 2 not a valid target, 3 out of reach, 4 the spell's script)
        event = ({ [1] = 'spellraisewaiting', [2] = 'spellrefusedtarget', [3] = 'spellrefusedreach', [4] = 'spellrefusedscript' })[trust:getLocalVar('SQUAD_REFUSED_WHY')] or event
    end
    if event ~= nil then
        speak(player, trust:getPacketName(), event, { spell = prettySpellName(spellName) })
    end
end

-- Job abilities typed in party chat (see squad.cpp). result: cast, unknown, notready, notarget or busy.
-- Busy (mid-swing or mid-cast) is tried again every second for a few seconds, so the ability still goes off.
local ABILITY_RETRIES = 6

xi.squad.onAbilityCommand = function(player, trust, abilityName, result, abilityId)
    local who  = trust:getPacketName()
    local vars = { ability = prettySpellName(abilityName), job = xi.job and tostring(trust:getMainJob()) or '' }
    for jobName, id in pairs(xi.job or {}) do
        if id == trust:getMainJob() then
            vars.job = jobName
        end
    end

    if result ~= 'busy' then
        speak(player, who, 'ability' .. result, vars)
        return
    end

    local tries = 0
    local function again(mate)
        tries = tries + 1
        local now = SquadUseAbility(player, mate, abilityId)
        if now == 'busy' and tries < ABILITY_RETRIES then
            mate:timer(1000, again)
        else
            speak(player, who, 'ability' .. now, vars)
        end
    end

    trust:timer(1000, again)
end

-- One-of-a-kind gear (squad_copy_items.lua: quest, mission and artifact pieces you can only get once): the squad gets
-- its own copy and you keep yours. Anything you can buy or get again is taken as before.
squadCopyItems = nil -- (globals: 200-local limit)
isRareItem = function(itemId)
    if squadCopyItems == nil then
        local ok, list = pcall(require, 'modules/custom/lua/squad_copy_items')
        squadCopyItems = (ok and type(list) == 'table') and list or {}
    end

    return squadCopyItems[itemId] ~= nil
end

-- (2026-11-20) the launcher's "Squad gear: you keep the item" switch (squad_config.lua keep_gear, off by default):
-- giving gear to the squad unlocks it for every mate and you keep the piece, the way one-of-a-kind gear always works.
-- (2026-11-21, Yache) the launcher's "Squad gets all gear" switch (squad_config.lua all_gear, off by default): every
-- piece of gear counts as given to the squad, so mates can wear anything their job and level allow without a trade.
function squadAllGear()
    -- (2026-12-03, D10) level 3 (squad bags): no free gear at all; the launcher switch keeps its value for level 2
    if xi.squad and xi.squad.bags and xi.squad.bags.worldOn() then
        return false
    end

    local ok, c = pcall(function()
        package.loaded['modules/custom/lua/squad_config'] = nil
        return require('modules/custom/lua/squad_config')
    end)
    return ok and type(c) == 'table' and c.all_gear == true
end

function squadKeepGear()
    local ok, c = pcall(function()
        package.loaded['modules/custom/lua/squad_config'] = nil
        return require('modules/custom/lua/squad_config')
    end)
    return ok and type(c) == 'table' and c.keep_gear == true
end

-- (2026-11-23, Meli; the user: "when squad mates die you should be able to raise them") a fallen mate stays where it fell,
-- in your party (trust_entity.cpp Die, main.SQUAD_MATES_RAISABLE), until it is raised or RAISE_WAIT_SECONDS pass.
-- Raise, Raise II, Raise III and Arise (scripts/actions/spells/white) call xi.squad.onRaised: the body leaves and the
-- mate is called back at once (no call cooldown) with the HP that raise gives a player: 10 / 25 / 50 / 100%.
xi.squad.RAISE_WAIT_SECONDS = 300
xi.squad.RAISE_HP = { 0.10, 0.25, 0.50, 1.00 }

xi.squad.onMateFell = function(mob)
    local owner = mob:getMaster()
    local mateId = mob:getLocalVar('SQUAD_ID')
    if owner == nil or owner:getObjType() ~= xi.objType.PC or mateId == 0 then
        return
    end

    local token = os.time()
    mob:setLocalVar('SQUAD_FELL_AT', token)
    owner:printToPlayer(string.format('%s has fallen. Raise them within %d minutes, or call them again.', mob:getPacketName(),
        math.floor(xi.squad.RAISE_WAIT_SECONDS / 60)), xi.msg.channel.SYSTEM_3)
    owner:timer(xi.squad.RAISE_WAIT_SECONDS * 1000, function(entity)
        local body = summonedMate(entity, mateId)
        if body ~= nil and not body:isAlive() and body:getLocalVar('SQUAD_FELL_AT') == token then
            pcall(SquadDismissMate, body)
        end
    end)
end

xi.squad.onRaised = function(caster, target, level)
    local owner = target:getMaster()
    local mateId = target:getLocalVar('SQUAD_ID')
    if owner == nil or owner:getObjType() ~= xi.objType.PC or mateId == 0 or target:isAlive() then
        return false
    end

    local mate = nil
    for _, m in ipairs(GetSquad(owner:getID()) or {}) do
        if m.id == mateId then
            mate = m
        end
    end

    if mate == nil then
        return false
    end

    local share = xi.squad.RAISE_HP[level] or xi.squad.RAISE_HP[1]
    pcall(SquadDismissMate, target)
    owner:timer(1500, function(entity)
        if isSummoned(entity, mateId) then
            return
        end

        callMate(entity, mate)
        local back = summonedMate(entity, mateId)
        if back ~= nil then
            back:setHP(math.max(1, math.floor(back:getMaxHP() * share)))
            back:setMP(0)
            entity:printToPlayer(string.format('%s is back on their feet.', mate.name), xi.msg.channel.SYSTEM_3)
        end
    end)

    return true
end

xi.squad.onTrade = function(player, trust, items)
    local who = trust:getPacketName()
    -- the squad belongs to the trust's master; the items come from whoever traded (maybe the dualbox character)
    local owner = trust:getMaster()
    if owner == nil or owner:getObjType() ~= xi.objType.PC then
        owner = player
    end

    if player:checkDistance(trust) > 6 then
        speak(player, who, 'closer')
        return
    end

    local unlocked = GetSquadUnlocks(owner:getID())
    local took = 0

    for _, offer in ipairs(items) do
        local info = GetSquadItemInfo(offer.itemId)

        if xi.squad.juice and xi.squad.juice.isJuice(offer.itemId) then
            -- (2026-11-23) juices: this mate keeps them and drinks one when its MP runs low (squad_juice.lua)
            xi.squad.juice.onTrade(player, owner, trust, offer, function(event, vars)
                speak(player, who, event, vars)
            end)
        elseif xi.squad.meds and xi.squad.meds.isMedicine(offer.itemId) then
            -- (2026-11-25) medicines: this mate keeps them and uses one when the healers cannot cure it (squad_meds.lua)
            xi.squad.meds.onTrade(player, owner, trust, offer, function(event, vars)
                speak(player, who, event, vars)
            end)
        elseif xi.squad.bags and xi.squad.bags.mode(owner) and xi.squad.bags.mealOf(food, food.meals, offer.itemId) then
            -- (2026-12-03) bag mode: a food goes into that mate's bag and is eaten from there (nothing is unlocked)
            xi.squad.bags.onTrade(player, owner, trust, offer, xi.squad.bags.mealOf(food, food.meals, offer.itemId).name, function(event, vars)
                speak(player, who, event, vars)
            end)
        elseif food.meals and food.meals.giveFood and food.meals.giveFood(player, owner, offer, food, function(event, vars)
            speak(player, who, event, vars)
        end) then
            -- (2026-11-23, FalconX51) a food: unlocked for the squad's food menu (squad_meals.lua)
        elseif squadLearnScroll(owner, function(text) player:printToPlayer(text, xi.msg.channel.SYSTEM_3) end, offer.itemId,
            function() return player:delItemAt(offer.itemId, 1, xi.inv.INVENTORY, offer.slot) end) then
            -- (a spell scroll: learned or told why not)
        elseif rawget(_G, 'SQUAD_CIPHERS') ~= nil and SQUAD_CIPHERS.isCipher(offer.itemId) then
            -- (2026-12-03) a Cipher: that story character's look is unlocked for the squad (squad_ciphers.lua)
            SQUAD_CIPHERS.onTrade(player, owner, trust, offer, function(event, vars)
                speak(player, who, event, vars)
            end)
        elseif rawget(_G, 'SQUAD_PUPPET') ~= nil and SQUAD_PUPPET.isPart(offer.itemId) then
            -- (2026-12-03) an automaton attachment: the squad's Puppetmasters can attach it from now on (squad_puppet.lua)
            SQUAD_PUPPET.onTrade(player, owner, trust, offer, function(event, vars)
                speak(player, who, event, vars)
            end)
        elseif xi.squad.bagItems and xi.squad.bags and xi.squad.bags.mode(owner) and xi.squad.bagItems.isTool(offer.itemId) then
            -- (2026-12-03, step 4) level 3: ninja tools and Quick Draw cards go into this mate's bag (counted at once)
            xi.squad.bags.onTrade(player, owner, trust, offer, xi.squad.bagItems.itemName(offer.itemId), function(event, vars)
                speak(player, who, event, vars)
            end)
            pcall(xi.squad.bagItems.refill, owner, trust, offer.itemId)
        elseif info.valid and xi.squad.bagGear and xi.squad.bagGear.on(owner) then
            -- (2026-12-03, step 2, D18) level 3: gear goes into this mate's own bag (no squad-wide unlock)
            xi.squad.bagGear.onTrade(player, owner, trust, offer, prettyItem(info.name), function(event, vars)
                speak(player, who, event, vars)
            end)
        elseif not info.valid then
            speak(player, who, 'cannotuse')
        elseif unlocked[offer.itemId] then
            speak(player, who, 'alreadyhave', { item = prettyItem(info.name) })
        elseif isRareItem(offer.itemId) then
            UnlockSquadItem(owner:getID(), offer.itemId) -- (you keep it: Rare)
            unlocked[offer.itemId] = true
            took = took + 1
            speak(player, who, 'thanks', { item = prettyItem(info.name) })
            player:printToPlayer(string.format('%s is one of a kind: the squad gets its own and you keep yours.', prettyItem(info.name)))
        elseif squadKeepGear() then
            UnlockSquadItem(owner:getID(), offer.itemId) -- (you keep it: the launcher switch)
            unlocked[offer.itemId] = true
            took = took + 1
            speak(player, who, 'thanks', { item = prettyItem(info.name) })
            player:printToPlayer(string.format('The squad gets its own %s and you keep yours.', prettyItem(info.name)))
        elseif player:delItemAt(offer.itemId, 1, xi.inv.INVENTORY, offer.slot) then
            UnlockSquadItem(owner:getID(), offer.itemId)
            unlocked[offer.itemId] = true
            took = took + 1
            speak(player, who, 'thanks', { item = prettyItem(info.name) })
        else
            speak(player, who, 'failed')
        end
    end

    if took > 0 then
        owner:printToPlayer('Use the Squad tab in the launcher, or !squad equip, to dress your squad.')
        if owner:getID() ~= player:getID() then
            player:printToPlayer(string.format('Added to %s\'s squad collection.', owner:getName()))
        end
    end
end

-- (2026-11-21) an item as players type it, for !squad give / equip / lockstyle (squad_item_names.lua): several words, any
-- capitals, full in-game names, and a name several items share answered with "use the id" unless exactly one is yours.
-- mode 'give': yours = what you carry; 'wear': what your squad was given, and what you carry. withSlot: the last word may
-- be the equip slot; wearable: the "not found" line says "or not something you can wear" (lockstyle). Returns itemId
-- (0 = none), why ('notfound', 'ambiguous', ...), the message to say when 0, the item text as typed, the equip slot word
-- or nil. (global: squad.lua is at the local limit)
function squadFindItem(player, typed, mode, withSlot, wearable)
    local words = {}
    for i = 1, 9 do
        if typed[i] ~= nil and typed[i] ~= '' then
            words[#words + 1] = typed[i]
        end
    end

    local okN, names = pcall(require, 'modules/custom/lua/squad_item_names')
    if not okN or type(names) ~= 'table' then
        local id = FindSquadItem(words[1] or '') -- (the helper is missing: the old one-word lookup)
        return id, id ~= 0 and 'name' or 'notfound', 'Item not found. Use the item name (like bronze_harness) or its id.', words[1] or '', words[2]
    end

    local env = { find = FindSquadItem, byName = rawget(_G, 'GetItemIDByName'), info = GetSquadItemInfo, item = rawget(_G, 'GetReadOnlyItem') }
    local function owned()
        local ids = {}
        if mode == 'wear' then
            for id in pairs(GetSquadUnlocks(player:getID()) or {}) do
                if id < SQUAD_SPELL_KEY then
                    ids[#ids + 1] = id
                end
            end

            -- (2026-12-03, step 2) level 3: what lies in the mates' own bags counts as owned too
            if xi.squad.bagGear and xi.squad.bagGear.on(player) then
                pcall(function()
                    for _, m in ipairs(GetSquad(player:getID()) or {}) do
                        for bid in pairs(xi.squad.bagGear.candidates(player, m.id)) do
                            ids[#ids + 1] = bid
                        end
                    end
                end)
            end
        end

        for container = 0, 16 do -- (inventory, Mog Safe, storage, satchel, sack, case, the wardrobes; getItems treats an unknown one as the inventory)
            pcall(function()
                for _, item in ipairs(player:getItems(container) or {}) do
                    ids[#ids + 1] = item:getID()
                end
            end)
        end

        return ids
    end

    local id, why, extra, text, slotWord
    if withSlot then
        id, why, extra, text, slotWord = names.resolveWithSlot(words, function(w) return equipSlots[string.lower(w)] ~= nil end, env, owned)
    else
        text = table.concat(words, ' ')
        id, why, extra = names.resolve(text, env, owned)
    end

    if id == nil then
        return 0, why, why == 'ambiguous' and names.ambiguous(text, extra) or names.notFound(wearable), text, slotWord
    end

    return id, why, nil, text, slotWord
end

local function save(player, mate)
    SaveSquadMate(player:getID(), mate.slot, mate)
    say(player, 'Saved: ' .. describe(mate, player) .. '  (dismiss and call them again to apply)')
end

-- (2026-11-23, ChazDingle, Sirloinofbeef; the user: only a GM character) !squad setlevel <slot> <job> <level>: set a mate's
-- level in one job (its exp starts over at that level). Takes effect the next time the mate is called. (global: the
-- command function below is at LuaJIT's limit of outside names)
function squadGmSetLevel(player, squad, slotArg, jobArg, levelArg)
    if player:getGMLevel() <= 0 then
        say(player, 'Only a GM character can set a squad mate\'s level (SYSTEM > GM and testing in the launcher).')
        return
    end

    local mate = findMate(squad, tonumber(slotArg) or 0)
    local wanted = string.upper(tostring(jobArg or ''))
    local job = nil
    for id, name in pairs(jobNames) do
        if name == wanted then
            job = id
        end
    end

    local level = math.floor(tonumber(levelArg) or 0)
    if mate == nil or job == nil or level < 1 or level > MAX_LEVEL then
        say(player, string.format('!squad setlevel <slot> <job> <1-%d>   e.g. !squad setlevel 2 WHM 30 (GM only)', MAX_LEVEL))
        return
    end

    SetSquadJob(mate.id, job, level, 0)
    say(player, string.format('%s is now a level %d %s. Dismiss and call them again to see it.', mate.name, level, wanted))
end

commandObj.onTrigger = function(player, action, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9)
    local charId = player:getID()
    if action ~= 'panel' and action ~= 'sheet' and not ((action == 'puppet' or action == 'food' or action == 'reward') and arg1 == 'ui') then
        print(string.format('[squad] %s: !squad %s %s %s', player:getName(), tostring(action or ''), tostring(arg1 or ''), tostring(arg2 or '')))
    end
    local squad = GetSquad(charId)
    action = action and string.lower(action) or nil

    -- (2026-12-03) !squad puppet ...: a squad Puppetmaster's automaton, its frame, head, attachments and maneuvers
    -- (squad_puppet.lua, from Levi Masterson's file; the Squads menu's Automaton view asks with "puppet ui")
    if action == 'puppet' or action == 'automaton' then
        if rawget(_G, 'SQUAD_PUPPET') == nil then
            say(player, 'Squad automatons are not available (squad_puppet.lua did not load).')
            return
        end

        SQUAD_PUPPET.command(player, squad, arg1, arg2, arg3, arg4, arg5, arg6)
        return
    end

    -- (2026-12-03) !squad cipher ...: a mate drawn as a story character of its own race, once its Cipher was given to the
    -- squad or the story unlocked it (squad_ciphers.lua; the Squads menu's Gear view, Look)
    if action == 'cipher' or action == 'ciphers' then
        if rawget(_G, 'SQUAD_CIPHERS') == nil then
            say(player, 'Cipher looks are not available (squad_ciphers.lua did not load).')
            return
        end

        SQUAD_CIPHERS.command(player, squad, arg1, arg2, arg3, arg4, arg5)
        return
    end

    -- (2026-11-24) !squad avatar [mate] [avatar|auto]: which avatar a squad Summoner brings (squad_summoner.lua)
    if action == 'avatar' then
        if xi.squad.summoner == nil then
            say(player, 'Avatar choice is not available (squad_summoner.lua did not load).')
            return
        end

        local out = {}
        for _, member in pairs(player:getPartyWithTrusts()) do
            if member:getObjType() == xi.objType.TRUST and member:getLocalVar('SQUAD_ID') > 0 then
                out[member:getLocalVar('SQUAD_ID')] = member
            end
        end

        xi.squad.summoner.command(player, squad, arg1, arg2, out, xi.squad.avatarHas(player))
        return
    end

    -- (2026-11-24) !squad random on | off: a Randomized character's random squad (hardcore.lua)
    if action == 'random' then
        if xi.hardcore ~= nil and type(xi.hardcore.randomSquadCommand) == 'function' then
            xi.hardcore.randomSquadCommand(player, arg1, arg2, arg3, arg4)
        else
            say(player, 'The random squad needs the hardcore module.')
        end

        return
    end

    if action == nil or action == 'list' or action == 'call' then
        chatRoster(player, squad)
    end

    if action == nil or action == 'list' then
        if #squad == 0 then
            say(player, 'You have no squad mates yet. Try: !squad new Bob WAR')
            return
        end

        for _, mate in ipairs(squad) do
            say(player, describe(mate, player))
        end

        return
    end

    -- (Gambits v2, milestone 1) !squad ruleset [slot] [number|off]: a Rule Set per mate and main job (squad_rulesets.lua)
    if action == 'ruleset' or action == 'rulesets' then
        local okRs, rulesets = pcall(require, 'modules/custom/lua/squad_rulesets')
        if okRs and type(rulesets) == 'table' then
            rulesets.command(player, squad, arg1, arg2, { say = say, findMate = findMate, jobNames = jobNames })
        else
            say(player, 'Rule Sets are not available: ' .. tostring(rulesets))
        end

        return
    end

    -- (job expansion) !squad partyrole [slot|me] [tank|melee|mage|ranged|auto]: who the Rule Sets' Tank/Melee/Mage/Ranged
    -- targets (and a squad Bard's role songs) mean
    if action == 'partyrole' then
        local okJ, J = pcall(require, 'modules/custom/lua/squad_jobs')
        if okJ and type(J) == 'table' then
            J.partyRoleCommand(player, squad, arg1, arg2, { say = say, findMate = findMate, more = { arg3, arg4, arg5 } }) -- (2026-12-01: several roles)
        else
            say(player, 'Party roles are not available: ' .. tostring(J))
        end

        return
    end

    -- squad mates on your linkshell (squad_shell.lua)
    if action == 'ls' or action == 'linkshell' or action == 'shell' then
        if type(xi.squad.shell) == 'table' then
            xi.squad.shell.command(player, say, arg1, arg2)
        else
            say(player, 'Squad mates on the linkshell are not available (squad_shell.lua did not load).')
        end

        return
    end

    if action == 'setlevel' then
        squadGmSetLevel(player, squad, arg1, arg2, arg3)
        return
    end

    -- (2026-11-25) !squad meds: the medicines each mate carries (squad_meds.lua)
    if action == 'meds' or action == 'medicine' or action == 'medicines' then
        if xi.squad.meds then
            xi.squad.meds.command(player, GetSquad(player:getID()) or {})
        else
            say(player, 'Squad medicines are not available (squad_meds.lua did not load).')
        end

        return
    end

    -- (2026-12-03) !squad bags: how full the mates' bags are (squad_bags.lua). Only at level 3 (the world's choice in the
    -- launcher); below it the word is not known here at all, so nothing about bags shows (D15).
    if (action == 'bags' or action == 'bag') and xi.squad.bags and xi.squad.bags.worldOn() then
        xi.squad.bags.command(player, GetSquad(player:getID()) or {}, arg1, { say = say })
        return
    end

    -- (2026-12-04, step 6b, D23) !squad reward <slot> [buy <id>] and the menu's Rewards tab (!squad reward ui <slot> ...).
    -- Chat words only at level 3 (D15); the tab answers "not in this world" itself.
    if (action == 'reward' or action == 'rewards') and xi.squad.rewards then
        if arg1 == 'ui' then
            xi.squad.rewards.ui(player, GetSquad(player:getID()) or {}, arg2, arg3, arg4, say)
            return
        end

        if xi.squad.rewards.level3() then
            xi.squad.rewards.command(player, GetSquad(player:getID()) or {}, arg1, arg2, arg3, say)
            return
        end
    end

    -- (2026-11-23) !squad juice: the juices each mate carries (squad_juice.lua)
    if action == 'juice' or action == 'juices' then
        if xi.squad.juice then
            xi.squad.juice.command(player, GetSquad(player:getID()) or {})
        else
            say(player, 'Squad juices are not available (squad_juice.lua did not load).')
        end

        return
    end

    -- what each mate out with you has eaten, and how long it lasts
    if action == 'food' then
        -- (2026-12-04, squad bags step 6) !squad food ui <slot> [change]: the Squads menu's Food tab (squad_meals.lua M.ui;
        -- it answers "switched off" itself)
        if arg1 == 'ui' and food.meals and food.meals.ui then
            food.meals.ui(player, GetSquad(player:getID()) or {}, arg2, arg3, arg4,
                { food = food, say = say, trusts = squadTrusts(player), chooseFood = chooseFood })
            return
        end

        if not food.enabled then
            say(player, 'Squad food is switched off (squad_food.lua).')
            return
        end

        -- !squad food <slot> [auto]: choose what that mate eats (squad_meals.lua)
        if food.meals and arg1 ~= nil and arg1 ~= '' then
            local handled = food.meals.command(player, GetSquad(player:getID()) or {}, arg1, arg2,
                { food = food, say = say, trusts = squadTrusts(player) })
            if handled then
                return
            end
        end

        local any = false
        for _, trust in ipairs(squadTrusts(player)) do
            any = true
            local mealId, left = trust:getLocalVar('SQUAD_FOOD_ID'), trust:getLocalVar('SQUAD_FOOD_UNTIL') - GetSystemTime()
            local name
            for _, meal in pairs(food.foods) do
                if meal.id == mealId then
                    name = meal.name
                end
            end

            if mealId ~= 0 and name and left > 0 then
                say(player, string.format('%s: %s, %d min left', trust:getPacketName(), name, math.floor(left / 60)))
            elseif trust:getMainLvl() < (food.minLevel or 10) then
                say(player, string.format('%s: no food yet (mates eat from level %d)', trust:getPacketName(), food.minLevel or 10))
            else
                local meal = (food.meals and food.meals.chosen(trust, food)) or chooseFood(trust:getMainJob(), trust:getMainLvl())
                say(player, string.format('%s: nothing right now, eats %s when the next fight starts', trust:getPacketName(), meal and meal.name or '(no food for this job)'))
            end
        end

        if not any then
            say(player, 'None of your squad mates are out.')
        end

        if food.meals then
            say(player, 'Choose a mate\'s food: !squad food <slot>')
        end

        return
    end

    if action == 'ai' then
        if #squad == 0 then
            say(player, 'You have no squad mates yet. Try: !squad new Bob WAR')
            return
        end

        for _, mate in ipairs(squad) do
            local role, mode = decodeBehavior(player:getCharVar('SQUAD_AI_' .. mate.id))
            say(player, string.format('%d: %s - role %s, mode %s', mate.slot, mate.name, role, mode))
            say(player, string.format('     %s', switchSummary(switchesOf(player, mate.id))))
        end

        say(player, 'Change with: !squad role <slot> <auto|tank|damage|healer|support>   |   !squad mode <slot> <balanced|aggressive|conserve>')
        say(player, 'Switches: !squad sw <slot> <melee|ranged|ja|magic|all> <on|off>')
        return
    end

    if action == 'chat' then
        local mode = arg1 and string.lower(arg1) or nil
        if mode == 'off' then
            player:setCharVar('SQUAD_CHAT_OFF', 1)
            chatSend('CHAT_STATE', 0)
            say(player, 'Squad chat off. Your mates will still fight; they just will not talk in party chat.')
        elseif mode == 'on' then
            player:setCharVar('SQUAD_CHAT_OFF', 0)
            chatSend('CHAT_STATE', 1)
            say(player, 'Squad chat on. Talk in party chat and they will answer.')
        elseif mode == 'test' then
            local handle = io.open(CHAT_OUT, 'r')
            local count, last = 0, nil
            if handle ~= nil then
                for line in handle:lines() do
                    count = count + 1
                    last = line
                end
                handle:close()
            end
            say(player, string.format('Chat is %s. The sidecar has written %d line(s)%s.', chatEnabled(player) and 'on' or 'off', count,
                last and ('; last: ' .. last) or ''))
            local tester = (chatActiveNames(player):match('^([^,]+)')) or 'Squad'   -- the first mate who is out
            say(player, 'Here is a direct test; it should appear in party chat as ' .. tester .. '.')
            player:printToPlayer('This is a test line from your squad chat.', 4, tester)
        else
            say(player, 'Squad chat is ' .. (chatEnabled(player) and 'on' or 'off') .. '. Use !squad chat on or !squad chat off.')
        end

        return
    end

    if action == 'lore' then
        if #squad == 0 then
            say(player, 'You have no squad mates yet. Try: !squad new Bob WAR')
            return
        end

        local mate = arg1 ~= nil and findMate(squad, tonumber(arg1) or 0) or nil
        if mate == nil then
            say(player, '!squad lore <slot> - write (or rewrite) that mate\'s backstory.')
            for _, member in ipairs(squad) do
                say(player, string.format('  [%d] %s', member.slot, member.name))
            end

            return
        end

        chatSend('LORE', mate.name)
        say(player, string.format('Writing %s\'s backstory. This takes a moment; you will get a note when it is ready.', mate.name))
        return
    end

    -- SQUAD_SEAM v2 begin sr_command
    if (action == 'profile' or action == 'export' or action == 'version') and type(rawget(_G, 'SQUAD_PROFILE')) == 'table'
        and type(SQUAD_PROFILE.command) == 'function' then
        local okSr, handledSr = pcall(SQUAD_PROFILE.command, player, squad, action, arg1, arg2, arg3, arg4, arg5,
            { say = say, findMate = findMate, jobNames = jobNames, summonedMate = summonedMate,
              dev = function(a, x, y, z) return SQUAD_DEV_CMD(player, a, x, y, z) end })
        if okSr and handledSr then return end
    end
    -- SQUAD_SEAM v2 end sr_command
    if action == 'panel' then
        -- For the in-game Squad panel addon, which reads these lines and hides them from the chat log:
        --   squadpanel:<slot>|<name>|<main job>|<main level>|<sub job or ->|<sub level>|<role>|<mode>|<1 if the mate is out now>|<switch mask>
        local rsCache = {} -- (the Rule Set store, read once for this answer)
        for _, mate in ipairs(squad) do
            local main, sub, subLevel = levelsFor(mate, nil, player)
            local role, mode = decodeBehavior(player:getCharVar('SQUAD_AI_' .. mate.id))
            say(player, string.format('squadpanel:%d|%s|%s|%d|%s|%d|%s|%s|%d|%d', mate.slot, mate.name, jobNames[mate.mjob] or '???', main,
                sub ~= 0 and jobNames[sub] or '-', subLevel, role, mode, isSummoned(player, mate.id) and 1 or 0,
                switchesOf(player, mate.id)))
            -- (2026-11-23, Dugahst) jl|<slot>|<JOB>:<level>,...: each job's own level, for the Job and Sub lists
            -- (servermenu 1.26m shows "WHM (34)"); an older menu ignores the line
            local levels = {}
            for job, info in pairs(mate.jobs or {}) do
                if jobNames[job] and info and (info.level or 0) > 0 then
                    levels[#levels + 1] = string.format('%s:%d', jobNames[job], info.level)
                end
            end
            if #levels > 0 then
                table.sort(levels)
                say(player, string.format('squadpanel:jl|%d|%s', mate.slot, table.concat(levels, ',')))
            end
            -- (2026-11-27, Billy, Hasuko) fj|<slot>|<JOB>,...: a random squad mate's fated jobs (servermenu 1.38 offers only
            -- these in the Job and Sub lists); "-" when the random squad is off. An older menu ignores the line.
            if xi.hardcore ~= nil and type(xi.hardcore.randomSquadJobs) == 'function' then
                local okFated, fated = pcall(xi.hardcore.randomSquadJobs, player, mate)
                local names = {}
                for _, job in ipairs(okFated and fated or {}) do
                    names[#names + 1] = jobNames[job]
                end
                say(player, string.format('squadpanel:fj|%d|%s', mate.slot, #names > 0 and table.concat(names, ',') or '-'))
            end
            -- (2026-11-24) rs|...: the rules this mate really runs (a Rule Set or its job rules) and what is chosen for its
            -- next call, for the menu's "Rules" line (squad_rulesets.lua R.panelLine; servermenu 1.26n). An older menu
            -- ignores it; without squad_rulesets.lua nothing is said (the menu then shows no Rules line).
            pcall(function()
                local rsMod = require('modules/custom/lua/squad_rulesets')
                rsCache.store = rsCache.store or rsMod.load()
                say(player, 'squadpanel:' .. (rsMod.panelLine(player, mate, summonedMate(player, mate.id), rsCache.store,
                    function(job) return jobNames[job] end)))
            end)
        end

        -- the menu's Camp row (servermenu 1.6): camp|<on>|<puller slot, 0 = you>|<paused>|<pulls>
        local c = camps[charId]
        local pullerSlot = 0
        if c and c.puller ~= 0 then
            for _, mate in ipairs(squad) do
                if mate.id == c.puller then
                    pullerSlot = mate.slot
                end
            end
        end

        say(player, string.format('squadpanel:camp|%d|%d|%d|%d', c and 1 or 0, pullerSlot, c and c.paused and 1 or 0, c and c.pulls or 0))
        -- (F5-F7, 2026-11-25) campst|...: the camp's state and the two pull settings, also said by itself when the camp changes
        -- (SQUAD_CAMPX.push) so the compact controls follow commands and the server; an older menu ignores the line
        player:setLocalVar('SQUAD_PANEL_SEEN', os.time())
        -- (2026-12-03) what the puller waits for and Avoid links, before campst
        say(player, SQUAD_CAMPX.waitLine(player))
        say(player, SQUAD_CAMPX.linksLine(player))
        SQUAD_CAMPX.pushReadySpell(player, true) -- (2026-12-05, servermenu 1.58) Ready HP and Opener spell
        say(player, SQUAD_CAMPX.line(player))
        SQUAD_CAMPX.last = SQUAD_CAMPX.last or {}
        SQUAD_CAMPX.last[player:getID()] = SQUAD_CAMPX.line(player)
        -- (F23) the pull range
        say(player, SQUAD_CAMPX.rangeLine(player))
        SQUAD_CAMPX.lastRange = SQUAD_CAMPX.lastRange or {}
        SQUAD_CAMPX.lastRange[player:getID()] = SQUAD_CAMPX.rangeLine(player)
        say(player, SQUAD_CAMPX.openerLine(player)) -- (2026-12-01) the puller's opener
        SQUAD_CAMPX.lastOpener = SQUAD_CAMPX.lastOpener or {}
        SQUAD_CAMPX.lastOpener[player:getID()] = SQUAD_CAMPX.openerLine(player)

        -- (servermenu 1.17) the bot players in your party, for the Puller list: campbots|<names, comma list or ->|<pulling bot or ->
        if BotIsBot then
            local botNames, pullerName = {}, '-'
            for _, member in pairs(player:getParty() or {}) do
                if BotIsBot(member:getID()) and member:getZoneID() == player:getZoneID() then
                    botNames[#botNames + 1] = member:getName()
                    if c and c.pullerBot == member:getID() then
                        pullerName = member:getName()
                    end
                end
            end

            say(player, string.format('squadpanel:campbots|%s|%s', #botNames > 0 and table.concat(botNames, ',') or '-', pullerName))
        end

        -- (servermenu 1.10) engage timing, and per mate: opt|<slot>|<size 0-3>|<ws TP, 0 = chain>|<chosen WS or ->|<range 0-3>|<usable WS, comma list or ->
        say(player, string.format('squadpanel:engage|%d', player:getCharVar('TrustEngageType') ~= 2 and 1 or 0))
        say(player, string.format('squadpanel:auto|%d', player:getCharVar('SQUAD_AUTOEQUIP') == 1 and 1 or 0))
        -- (servermenu 1.42, 2026-11-30) !squad fighton: the Fight row's "Fight on" toggle
        say(player, string.format('squadpanel:fighton|%d', player:getCharVar('SQUAD_FIGHT_ON') ~= 0 and 1 or 0))
        -- (servermenu 1.11) adv|<follow 0 normal, 1 close, 2 far>|<camp rest 1 on>|<call order, slots, or ->  and  delay|<slot>|<seconds>
        local orderCode = player:getCharVar('SQUAD_ORDER')
        say(player, string.format('squadpanel:adv|%d|%d|%s', player:getCharVar('SQUAD_FOLLOW'), player:getCharVar('SQUAD_CAMP_NOREST') == 1 and 0 or 1,
            orderCode > 0 and tostring(orderCode) or '-'))
        local pullLow, pullHigh, pullOwn = squadCampLevels(player)
        say(player, string.format('squadpanel:plvl|%d|%d|%d', pullLow, pullHigh, pullOwn and 1 or 0))
        pcall(function() say(player, SQUAD_CAMPX.fromLine(player)) end) -- (servermenu 1.59; an older menu ignores it)
        for _, mate in ipairs(squad) do
            say(player, string.format('squadpanel:delay|%d|%d', mate.slot, SQUAD_DELAY.secs(player, mate.id, mate.mjob)))
        end
        -- (servermenu 1.12) cd|<slot>|<seconds before this mate can be called again>: a mate who is away waits that long; for a
        -- mate who is out (1.13) it is how long before a dismiss and call works straight away
        for _, mate in ipairs(squad) do
            local left = cooldownLeft(player, mate)
            if left > 0 then
                say(player, string.format('squadpanel:cd|%d|%d', mate.slot, left))
            end
        end
        for _, mate in ipairs(squad) do
            local wsList = '-'
            for _, trust in ipairs(squadTrusts(player)) do
                if trust:getLocalVar('SQUAD_ID') == mate.id and GetSquadWeaponSkills then
                    local ok, names = pcall(GetSquadWeaponSkills, trust)
                    if ok and type(names) == 'table' and #names > 0 then
                        -- the strongest last; a chat line holds about 200 characters, so the weakest are left out if needed
                        local kept = {}
                        for i = #names, 1, -1 do
                            if #table.concat(kept, ',') + #names[i] > 150 then
                                break
                            end
                            table.insert(kept, 1, names[i])
                        end
                        wsList = table.concat(kept, ',')
                    end
                end
            end

            local chosen = player:getCharVar('SQUAD_WS_' .. mate.id)
            say(player, string.format('squadpanel:opt|%d|%d|%d|%s|%d|%s', mate.slot, player:getCharVar('SQUAD_SIZE_' .. mate.id),
                player:getCharVar('SQUAD_WSTP_' .. mate.id), chosen > 0 and wsName(chosen):gsub(' ', '_') or '-',
                player:getCharVar('SQUAD_RANGE_' .. mate.id), wsList))
            -- (2026-11-25) pos|<slot>|<0 normal, 1 behind, 2 ta>: the position chosen with !squad position; an older menu
            -- ignores the line
            say(player, string.format('squadpanel:pos|%d|%d', mate.slot, player:getCharVar('SQUAD_POS_' .. mate.id)))
            -- (F18, 2026-11-27) rf|<slot>|<0 off, else the MP % under which it rests in fights>|<Wake to act rules of the mate
            -- that is out, -1 when it is not out>: the menu warns when a mate out has none; an older menu ignores the line
            local wakeRules = -1
            for _, trust in ipairs(squadTrusts(player)) do
                if trust:getLocalVar('SQUAD_ID') == mate.id then
                    wakeRules = trust:getLocalVar('SQUAD_WAKE_RULES')
                end
            end
            say(player, string.format('squadpanel:rf|%d|%d|%d', mate.slot, player:getCharVar('SQUAD_RESTFIGHT_' .. mate.id), wakeRules))
        end
        -- The addon channel (packets/c2s/0x1f0_addon_channel.h): when this build handles it, say so, so a window may send its commands as that packet
        -- instead of as chat lines. A build without the packet has no xi.addonChannel and says nothing, so the window keeps typing.
        if type(xi.addonChannel) == 'table' then
            say(player, 'squadpanel:chan|' .. tostring(xi.addonChannel.version))
        end

        -- (UI milestone, SV-1) what this server can do beyond the first menus: cap|<words>. reapply1 = !squad reapply <slot>
        -- re-calls one mate. A menu uses that form only after it has read this line; an older menu ignores the line.
        -- (2026-11-25) campmove = !squad camp move keeps the puller, the picks and Start / Pause (servermenu 1.33)
        -- (2026-11-25) matepos = !squad position (normal / behind / ta) and the pos| lines (servermenu 1.35), only with a
        -- map server that places mates by it (SquadPositionEngine, squad.cpp)
        local capPos = rawget(_G, 'SquadPositionEngine') ~= nil and ',matepos' or ''
        -- (2026-11-27) restfight = !squad restfight and the rf| lines (needs the map server that keeps a resting mate out of
        -- the fight: SquadFoesOn); camprange = campst carries the pull range (F23)
        local capRf = rawget(_G, 'SquadFoesOn') ~= nil and ',restfight' or ''
        -- (2026-11-27) gearlock = !squad gearlock and the squadsheet:lock line (servermenu 1.38: a lock on each gear slot);
        -- weapontype = !squad weapon and the squadsheet:wtype line (servermenu 1.39: the Gear view's Weapon type)
        -- (2026-11-30) restpose = !squad restpose and the rest| lines (servermenu 1.43 sits a resting mate down in the client);
        -- idlefun = !squad idle and the idle| line (idle emotes and /sit while you stand still)
        say(player, 'squadpanel:cap|' .. (SquadDismissMate ~= nil and 'reapply1,campmove' or 'campmove') .. capPos .. capRf .. ',camprange,gearlock,weapontype,restpose,idlefun,range7,pullopener')
        -- (2026-12-03) the cap line is full (the game cuts a chat line after 150 bytes: with the words below it was 154 and
        -- lost "withyou"), so words added from now on go on cap2 lines, which servermenu 1.52+ adds to the cap words and an
        -- older menu ignores. campwait = the campwait| line; avoidlinks = !squad camp avoidlinks and camplinks|;
        -- idlerest = !squad idlerest and idlerest|; withyou = !squad position <slot> withyou (needs SquadHealerEngine)
        -- (2026-12-03) puppet = !squad puppet ui and the squadpup: lines (servermenu 1.53: a Puppetmaster's Automaton view)
        say(player, 'squadpanel:cap2|campwait,avoidlinks,idlerest' .. (rawget(_G, 'SquadHealerEngine') ~= nil and ',withyou' or '')
            .. ',readyhp' .. (rawget(_G, 'SquadPullSpellChoices') ~= nil and ',pullspell' or '') .. ',pullfrom' -- (2026-12-05) pullfrom = !squad camp levels from, plvlfrom|
            .. ((rawget(_G, 'SQUAD_PUPPET') ~= nil and SQUAD_PUPPET.engineReady()) and ',puppet' or '')
            .. (rawget(_G, 'SQUAD_CIPHERS') ~= nil and ',cipher' or '') -- (2026-12-03) cipher = !squad cipher and the squadsheet:cipher lines (servermenu 1.54)
            -- (2026-12-04, squad bags step 6) food1 = !squad food ui and the squadfood: lines (servermenu 1.55: the profile's
            -- Food tab); bags3 = this world is at level 3 (squad bags): the menu shows each mate's Bag only then (D15)
            .. ((food.meals and food.meals.ui) and ',food1' or '')
            .. ((xi.squad.bags and xi.squad.bags.worldOn()) and ',bags3' or '')
            -- (step 6b) reward1 = !squad reward ui and the squadreward: lines (the profile's Rewards tab, level 3 only)
            .. ((xi.squad.rewards and xi.squad.rewards.level3()) and ',reward1' or ''))
        say(player, 'squadpanel:idle|' .. (player:getCharVar('SQUAD_IDLE_OFF') ~= 1 and 1 or 0))
        say(player, 'squadpanel:idlerest|' .. (player:getCharVar('SQUAD_IDLEREST_OFF') == 0 and 1 or 0)) -- (2026-12-03)

        -- (servermenu 1.8) what the puller goes for, and the kinds of monster around the camp
        if c then
            say(player, 'squadpanel:campwant|' .. (c.want or '-'))
            for _, k in ipairs(campKinds(player, c)) do
                say(player, string.format('squadpanel:campmob|%s|%d|%d|%d|%d', k.name, k.lo, k.hi, k.count, k.fits and 1 or 0))
            end
        end

        -- SQUAD_SEAM v2 begin sr_panel
        if type(rawget(_G, 'SQUAD_PROFILE')) == 'table' and type(SQUAD_PROFILE.panelLines) == 'function' then
            pcall(SQUAD_PROFILE.panelLines, player, squad, say)
        end
        -- SQUAD_SEAM v2 end sr_panel
        say(player, 'squadpanel:end')
        return
    end

    if action == 'sheet' then
        -- The stat sheet behind the panel's Sheet window (the idea is borrowed from TitanXI's trust profiles).
        -- Same channel as 'panel': lines the addon reads and hides from your chat log.
        --   squadsheet:hdr|<name>|<main job>|<main level>|<sub job or ->|<sub level>|<role>|<mode>|<race>|<switch mask>
        --   squadsheet:job|<job>|<level>                               every job the mate has
--   squadsheet:exp|<job>|<own level>|<exp>|<needed>          main job exp (needed 0 = level cap)
        --   squadsheet:vital|<HP|MP|TP>|<current>|<max>                only while the mate is called
        --   squadsheet:stat|<STR..CHR>|<value>
        --   squadsheet:combat|<Attack|Accuracy|Defense|Evasion|Ranged attack|Ranged accuracy>|<value>
        --   squadsheet:haste|<gear|magic|ability>|<hundredths of a percent>
        --   squadsheet:eq|<slot index>|<slot name>|<item name>|<item id>
        --   squadsheet:lock|<mask>   the slots auto-equip leaves alone for the main job (bit n = slot n; 2026-11-27)
        --   squadsheet:wtype|<main weapon skill, 0 any>|<sub: 0 any, 1 shield, 2 grip, 3 empty, 10 + skill>   (2026-11-27)
        --   squadsheet:note|<text>
        --   squadsheet:spell|<name>|<MP>   squadsheet:ability|<name>|<level>   (a called mate's; 2026-11-23)
        --   squadsheet:end
        local mate = arg1 ~= nil and findMate(squad, tonumber(arg1) or 0) or nil
        if mate == nil then
            say(player, '!squad sheet <slot> - the stat sheet of one squad mate, for the squad panel.')
            return
        end

        local main, sub, subLevel = levelsFor(mate, nil, player)
        local role, mode         = decodeBehavior(player:getCharVar('SQUAD_AI_' .. mate.id))
        local live               = summonedMate(player, mate.id)
        local clean              = function(text) return tostring(text or '?'):gsub('|', '/') end
        -- (2026-12-03) a Randomized squad mate's sheet shows its rolled race, not the placeholder Hume male
        local sheetRace          = mate.race
        if xi.hardcore ~= nil and type(xi.hardcore.randomSquadLook) == 'function' then
            local okL, fateRace = pcall(xi.hardcore.randomSquadLook, player, mate)
            if okL and fateRace then
                sheetRace = fateRace
            end
        end

        -- (2026-12-04, Dexee, P2: the squadexp box asked for a whole sheet every 6 seconds, and with the Cipher lines a
        -- sheet is 100+ hidden chat lines: the game lagged) `!squad sheet <slot> exp` answers in one line instead:
        --   squadexp:<slot>|<main job>|<main level>|<sub job or ->|<sub level>|<own level>|<exp>|<exp needed, 0 at the cap>
        if arg2 ~= nil and tostring(arg2):lower() == 'exp' then
            local info  = mate.jobs[mate.mjob] or {}
            local own   = tonumber(info.level) or 0
            local need  = 0
            if own < MAX_LEVEL then
                local okN, value = pcall(GetSquadExpNeeded, own)
                need = okN and (tonumber(value) or 0) or 0
            end
            say(player, string.format('squadexp:%d|%s|%d|%s|%d|%d|%d|%d', tonumber(mate.slot) or 0, jobNames[mate.mjob] or '???', main,
                sub ~= 0 and jobNames[sub] or '-', subLevel, own, tonumber(info.exp) or 0, need))
            return
        end

        -- squadsheet:slot|<slot> first (UI milestone): the menu's Profile window can go to another mate while this
        -- answer is on its way, and must know whose it is. A menu that does not know the line skips it.
        say(player, string.format('squadsheet:slot|%d', tonumber(mate.slot) or 0))
        say(player, string.format('squadsheet:hdr|%s|%s|%d|%s|%d|%s|%s|%s|%d', clean(mate.name), jobNames[mate.mjob] or '???', main,
            sub ~= 0 and jobNames[sub] or ((mate.sjob ~= 0 and mate.sjob ~= mate.mjob) and jobNames[mate.sjob] or '-'), subLevel, role, mode, raceNames[sheetRace] or '?', switchesOf(player, mate.id))) -- (a support job set but not active yet: level 0)

        local jobs = {}
        for job = 1, 18 do
            if mate.jobs[job] ~= nil then
                jobs[#jobs + 1] = { job, mate.jobs[job].level }
            end
        end

        table.sort(jobs, function(a, b) return a[2] > b[2] or (a[2] == b[2] and a[1] < b[1]) end)
        for _, entry in ipairs(jobs) do
            say(player, string.format('squadsheet:job|%s|%d', jobNames[entry[1]] or '???', entry[2]))
        end

        -- 1.15: exp toward the next level of the main job. This is the mate's own level, not the synced one.
        --   squadsheet:exp|<job>|<own level>|<exp>|<exp needed, 0 at the level cap>
        local mainInfo = mate.jobs[mate.mjob]
        if mainInfo ~= nil then
            local ownLevel = tonumber(mainInfo.level) or 0
            local needed   = 0
            if ownLevel < MAX_LEVEL then
                local ok, value = pcall(GetSquadExpNeeded, ownLevel)
                needed = ok and (tonumber(value) or 0) or 0
            end
            say(player, string.format('squadsheet:exp|%s|%d|%d|%d', jobNames[mate.mjob] or '???', ownLevel, tonumber(mainInfo.exp) or 0, needed))
        end

        if live ~= nil then
            -- Every reading is wrapped: a missing binding must not stop the rest of the sheet.
            local function read(method, arg)
                local fn = live[method]
                if type(fn) ~= 'function' then
                    return 0
                end

                local ok, value
                if arg == nil then
                    ok, value = pcall(fn, live)
                else
                    ok, value = pcall(fn, live, arg)
                end

                return ok and (tonumber(value) or 0) or 0
            end

            say(player, string.format('squadsheet:vital|HP|%d|%d', read('getHP'), read('getMaxHP')))
            say(player, string.format('squadsheet:vital|MP|%d|%d', read('getMP'), read('getMaxMP')))
            say(player, string.format('squadsheet:vital|TP|%d|%d', read('getTP'), 3000))

            local stats = { { 'STR', xi.mod.STR }, { 'DEX', xi.mod.DEX }, { 'VIT', xi.mod.VIT }, { 'AGI', xi.mod.AGI },
                            { 'INT', xi.mod.INT }, { 'MND', xi.mod.MND }, { 'CHR', xi.mod.CHR } }
            for _, entry in ipairs(stats) do
                say(player, string.format('squadsheet:stat|%s|%d', entry[1], read('getStat', entry[2])))
            end

            -- The numbers the game works hit rates and damage out from. Attack and defense are the totals (getStat, the
            -- same CBattleEntity::ATT/DEF combat uses): a squad mate has no trust base rating in its ATT/DEF modifiers.
            local combat = { { 'Attack', 'getStat', xi.mod.ATT }, { 'Accuracy', 'getACC' }, { 'Defense', 'getStat', xi.mod.DEF },
                             { 'Evasion', 'getEVA' }, { 'Ranged attack', 'getRATT' }, { 'Ranged accuracy', 'getRACC' } }
            for _, entry in ipairs(combat) do
                say(player, string.format('squadsheet:combat|%s|%d', entry[1], read(entry[2], entry[3])))
            end

            local haste = { { 'gear', xi.mod.HASTE_GEAR }, { 'magic', xi.mod.HASTE_MAGIC }, { 'ability', xi.mod.HASTE_ABILITY } }
            for _, entry in ipairs(haste) do
                say(player, string.format('squadsheet:haste|%s|%d', entry[1], read('getMod', entry[2])))
            end
        else
            say(player, 'squadsheet:note|Not called right now, so there are no live stats. The gear below is what they wear as ' ..
                (jobNames[mate.mjob] or '???') .. '.')
        end

        local worn = mate.equip[mate.mjob] or {}
        for slot = 0, 15 do
            local itemId = worn[slot]
            if itemId ~= nil and itemId ~= 0 then
                local info = GetSquadItemInfo(itemId)
                say(player, string.format('squadsheet:eq|%d|%s|%s|%d', slot, equipSlotNames[slot], clean(info.valid and info.name or itemId), itemId))
            end
        end

        say(player, string.format('squadsheet:lock|%d', squadGearLocks(player, mate.id, mate.mjob)))
        say(player, string.format('squadsheet:wtype|%d|%d', squadWeaponType(player, mate.id, mate.mjob)))

        for slot, itemId in pairs((squadLockstyleGet(player, mate.id))) do
            local info = GetSquadItemInfo(itemId)
            say(player, string.format('squadsheet:ls|%d|%s|%s|%d', slot, equipSlotNames[slot], clean(info.valid and info.name or itemId), itemId))
        end

        -- (2026-12-03) Cipher looks (squad_ciphers.lua; servermenu 1.54): squadsheet:cipher|<model>|<name>|<engine>, then
        -- cipheropt|<model>|<name> for each look this mate can wear and cipherlock|<name>|<how> for the ones still to find
        if rawget(_G, 'SQUAD_CIPHERS') ~= nil then
            pcall(SQUAD_CIPHERS.sheet, player, mate, say)
        end

        -- (2026-11-23, Frost) the spells and job abilities a called mate can use now (squad.cpp SquadKnownActions):
        --   squadsheet:spell|<name>|<MP cost>      squadsheet:ability|<name>|<level>
        if live ~= nil and SquadKnownActions then
            local okKnown, known = pcall(SquadKnownActions, live)
            if okKnown and type(known) == 'table' then
                for _, sp in ipairs(known.spells or {}) do
                    say(player, string.format('squadsheet:spell|%s|%d', clean(sp.name), tonumber(sp.mp) or 0))
                end

                for _, ab in ipairs(known.abilities or {}) do
                    -- the player rules (main job only, two hour, pets, merits) live in sq_logic.lua
                    local allowed = true
                    if type(SQ_LOGIC) == 'table' and type(SQ_LOGIC.mayUse) == 'function' then
                        local okRule, may = pcall(SQ_LOGIC.mayUse, live, ab.id)
                        allowed = not okRule or may == true
                    end

                    if allowed then
                        say(player, string.format('squadsheet:ability|%s|%d', clean(ab.name), tonumber(ab.level) or 0))
                    end
                end
            end
        end

        -- (2026-12-02, Hasuko) the spells this mate could cast now but still needs a scroll for (spells from scrolls on):
        --   squadsheet:lockedspell|<spell>|<level>|<job>   squadsheet:lockedlater|<n>   (squad_spells_locked.lua)
        if squadScrollsOn(player) then
            pcall(function()
                require('modules/custom/lua/squad_spells_locked').sheet(player, mate, main, sub, subLevel,
                    GetSquadUnlocks(player:getID()) or {}, { say = say, jobNames = jobNames, spellKey = SQUAD_SPELL_KEY })
            end)
        end

        say(player, 'squadsheet:end')
        return
    end

    if action == 'new' then
        local name = arg1
        local job = parseJob(arg2)
        -- A new mate may start at a level up to 12 (and never above your own main level), so a mate made later
        -- can catch up a little; after that they level up by fighting with you. A GM may give any level, for testing.
        local wanted = math.floor(tonumber(arg3) or 1)
        local level = wanted
        if player:getGMLevel() == 0 then
            level = math.max(1, math.min(wanted, NEW_MATE_MAX_LEVEL, player:getMainLvl()))
            if wanted > level then
                say(player, string.format('New mates start at level %d at most (up to %d, and not above your own level).', level, NEW_MATE_MAX_LEVEL))
            end
        end

        if not validName(name) then
            say(player, 'Name must be 3-15 letters. Example: !squad new Bob WAR')
            return
        elseif job == nil then
            say(player, 'Unknown job. Jobs: ' .. jobList)
            return
        elseif not jobUnlocked(player, job) then
            say(player, lockedMessage(player, job))
            return
        end

        local slot = nil
        for s = 1, MAX_SLOTS do
            if findMate(squad, s) == nil then
                slot = s
                break
            end
        end

        if slot == nil then
            say(player, string.format('Your squad is full (%d). Use !squad delete <slot> first.', MAX_SLOTS))
            return
        end

        local id = SaveSquadMate(charId, slot, { name = name, race = 1, face = 0, nation = 0, mjob = job, sjob = 0, template = 0 })
        SetSquadJob(id, job, clampLevel(level), 0)
        chatNewMate(name, 1, jobNames[job], clampLevel(level), "San d'Oria")
        say(player, string.format('Created %s in slot %d. Use !squad call %d to bring them out.', name, slot, slot))
        return
    end

    if action == 'debug' then
        say(player, 'Party members that are trusts (name shown / internal / squad id / job / level):')
        for _, member in pairs(player:getPartyWithTrusts()) do
            if member:getObjType() == xi.objType.TRUST then
                say(player, string.format('  %s / %s / SQUAD_ID %d / job %d / level %d', member:getPacketName(), member:getName(), member:getLocalVar('SQUAD_ID'), member:getMainJob(), member:getMainLvl()))
            end
        end

        return
    end

    if action == 'camp' then
        local what = arg1 and string.lower(arg1) or nil
        if what == 'off' then
            camps[charId] = nil
            player:setLocalVar('SQUAD_CAMP_FOCUS', 0)
            campApplyAll(player)
            say(player, 'Camp lifted. Your squad follows you again.')
            if type(xi.squad.pack) == 'table' then
                pcall(xi.squad.pack.onCommand, player, 'follow')
            end
        elseif what == 'status' then
            say(player, campStatus(player))
        elseif what == 'want' then
            local c = camps[charId]
            local raw = arg2 and arg2 ~= '' and arg2 or 'any'
            if c == nil then
                say(player, 'Set a camp first (!squad camp), then pick what to pull.')
                return
            end

            raw = raw:match('^%s*(.-)%s*$')
            local marker, name = raw:sub(1, 1), raw
            if marker ~= '+' and marker ~= '-' then
                marker = ''
            else
                name = raw:sub(2):match('^%s*(.-)%s*$')
            end

            if marker == '' and string.lower(name) == 'any' then
                c.want = nil
                say(player, 'Your puller goes for anything of a good level again.')
                return
            end

            local list = campWants(c)
            local at = nil
            for i, existing in ipairs(list) do
                if campNameMatches(existing, name) then
                    at = i
                end
            end

            -- A menu pick toggles: picking a kind that is already on the list takes it off.
            if marker == '-' or (marker == '' and at ~= nil) then
                if at ~= nil then
                    table.remove(list, at)
                end
            elseif not at then
                list[#list + 1] = name
            end

            if #list == 0 then
                c.want = nil
                say(player, 'Nothing picked: your puller is back to anything of a good level.')
            else
                c.want = table.concat(list, ',')
                -- (2026-12-05) the limit campPick uses: from the camp's base level (the lowest in the party, or yours), not always yours
                local baseLvl = squadCampBase(player)
                say(player, string.format('Your puller goes for %s now (up to level %d, counted from %s).', campWantLabel(c), baseLvl + CAMP_WANT_ABOVE,
                    SQUAD_CAMPX.fromText(player)))
            end
        elseif what == 'range' then
            local n = tonumber(arg2 or '')
            if n and n >= CAMP_RANGE_LIMITS[1] and n <= CAMP_RANGE_LIMITS[2] then
                player:setCharVar('SQUAD_PULL_RANGE', math.floor(n))
                say(player, string.format('Your puller now goes for monsters up to %d yalms from camp.', math.floor(n)))
                SQUAD_CAMPX.push(player, true) -- (F23: the menu's Pull range follows the command)
            else
                say(player, string.format('Pull range is %d yalms. Change it with !squad camp range <%d-%d>.', campRange(player), CAMP_RANGE_LIMITS[1], CAMP_RANGE_LIMITS[2]))
            end
        elseif what == 'opener' then
            -- (2026-12-01, Discord Josh / FalconX51) how the puller opens: !squad camp opener <auto|ranged|spell|provoke> [mate slot];
            -- without a slot, the current puller. Kept per mate (SQUAD_CAMPX.OPENERS).
            local c = camps[charId]
            local who = tonumber(arg3 or '') or (c and c.puller or 0)
            local pick = SQUAD_CAMPX.OPENERS[string.lower(arg2 or '')]
            -- (2026-12-04) !squad camp opener spell <name> [slot]: which spell (also sets the opener to Spell); "spell auto" clears it
            local spellWords, spellWho = SQUAD_CAMPX.openerSpellArgs({ arg3, arg4, arg5, arg6 }, c and c.puller or 0)
            if pick == 2 and #spellWords > 0 then
                who = spellWho
                local word = string.lower(spellWords[1])
                local id = (word == 'auto' or word == 'list' or word == 'default') and 0 or SQUAD_CAMPX.spellIdOf(spellWords)
                if who == 0 then
                    say(player, 'Choose a mate as the puller first (!squad camp puller <slot>), or name one: !squad camp opener spell <name> <slot>.')
                elseif id == nil then
                    say(player, string.format('No spell called "%s". Write it as in game, e.g. !squad camp opener spell foe_lullaby (or "auto" for the usual list).',
                        table.concat(spellWords, ' ')))
                else
                    player:setCharVar('SQUAD_PULLOPEN_' .. who, 2)
                    for _, trust in ipairs(squadTrusts(player)) do
                        if trust:getLocalVar('SQUAD_ID') == who then
                            trust:setLocalVar('SQUAD_PULL_OPENER', 2)
                        end
                    end
                    SQUAD_CAMPX.setOpenerSpell(player, who, id)
                    say(player, id == 0 and 'The puller opens with a spell from the usual list (Elegy / Requiem for a Bard, then Dia, Bio, Poison, a tier one nuke).'
                        or string.format('The puller opens with %s when it knows it and it is ready; else a spell from the usual list, else as on Auto.',
                            table.concat(spellWords, ' ')))
                end
                pick = nil
                who = -1 -- (said)
            end

            if who == -1 then
                SQUAD_CAMPX.push(player, true)
            elseif who == 0 then
                say(player, 'Choose a mate as the puller first (!squad camp puller <slot>), or name one: !squad camp opener <auto|ranged|spell|provoke> <slot>.')
            elseif pick ~= nil then
                player:setCharVar('SQUAD_PULLOPEN_' .. who, pick)
                for _, trust in ipairs(squadTrusts(player)) do
                    if trust:getLocalVar('SQUAD_ID') == who then
                        trust:setLocalVar('SQUAD_PULL_OPENER', pick)
                    end
                end

                say(player, string.format('The puller opens with: %s%s.', SQUAD_CAMPX.OPENER_NAMES[pick],
                    pick == 0 and ' (a pull spell, else a shot)' or ' (when it cannot, it opens as on Auto)'))
                SQUAD_CAMPX.push(player, true)
            else
                say(player, string.format('The puller opens with: %s. Change: !squad camp opener <auto|ranged|spell|provoke> [mate slot].',
                    SQUAD_CAMPX.OPENER_NAMES[player:getCharVar('SQUAD_PULLOPEN_' .. who)] or 'Auto'))
            end
        elseif what == 'links' then
            -- 2026-11-19: how many other monsters may come along with the one the puller goes for (0 = none: a monster with a same-kind
            -- neighbour close by is skipped). Hornflies, Crawlers and the like stand in swarms: 1 or 2 lets the puller take them.
            local n = tonumber(arg2 or '')
            if n and n >= 0 and n <= 5 then
                SQUAD_LINK.max = math.floor(n)
            end

            say(player, string.format('The puller may bring up to %d extra monster(s) along with its target (!squad camp links 0-5; 0 skips any monster with a neighbour close by).', SQUAD_LINK.max or 0))
        elseif what == 'avoidlinks' then
            -- (2026-12-03, Discord Fishsticks) !squad camp avoidlinks <off | yalms>: never pull a monster with another one that
            -- close to it (it could link). It can slow the pulls: in a crowded area fewer monsters qualify.
            local word = string.lower(arg2 or '')
            local n = tonumber(word)
            if word == 'off' or n == 0 then
                player:setCharVar('SQUAD_LINK_AVOID', 0)
            elseif n and n >= 5 and n <= 50 then
                player:setCharVar('SQUAD_LINK_AVOID', math.floor(n))
            elseif word ~= '' then
                say(player, 'Avoid links: !squad camp avoidlinks <off | yalms 5-50>')
                return
            end

            local v = SQUAD_CAMPX.linkAvoid(player)
            say(player, v > 0
                and string.format('Avoid links: the puller never goes for a monster with another one within %d yalms of it. Fewer monsters qualify, so pulls can come slower (!squad camp avoidlinks off).', v)
                or 'Avoid links: off. The puller prefers a monster standing alone, but takes one with neighbours when nothing else is close (!squad camp avoidlinks <yalms> to never do that).')
            SQUAD_CAMPX.push(player, true)
        elseif what == 'levels' then
            local low, high = tonumber(arg2 or ''), tonumber(arg3 or '')
            local fromWord = string.lower(arg3 or '')
            if string.lower(arg2 or '') == 'from' and (fromWord == 'you' or fromWord == 'me' or fromWord == 'lowest') then
                -- (2026-12-05, Discord notsensible) !squad camp levels from you | lowest
                player:setCharVar('SQUAD_PULL_FROM', fromWord == 'lowest' and 0 or 1)
                say(player, string.format('Pull levels are now counted from %s: %s.', SQUAD_CAMPX.fromText(player), squadCampWindowText(player)))
                pcall(function() say(player, SQUAD_CAMPX.fromLine(player)) end)
            elseif string.lower(arg2 or '') == 'reset' then
                player:setCharVar('SQUAD_PULL_LOW', 0)
                player:setCharVar('SQUAD_PULL_HIGH', 0)
                say(player, string.format('Your puller is back to monsters from %d below to %d above %s: %s.',
                    -CAMP_LEVELS[1], CAMP_LEVELS[2], SQUAD_CAMPX.fromText(player), squadCampWindowText(player)))
            elseif low and high and low >= -30 and high <= 30 and low <= high then
                player:setCharVar('SQUAD_PULL_LOW', math.floor(low) + 100)
                player:setCharVar('SQUAD_PULL_HIGH', math.floor(high) + 100)
                say(player, string.format('Your puller now goes for monsters from %+d to %+d against %s: %s.',
                    math.floor(low), math.floor(high), SQUAD_CAMPX.fromText(player), squadCampWindowText(player, math.floor(low), math.floor(high))))
            else
                local l, h = squadCampLevels(player)
                say(player, string.format('Pull levels: %+d to %+d against %s, now %s. Change: !squad camp levels <low> <high> (e.g. -10 0, from -30 to +10), reset, or from you / from lowest.',
                    l, h, SQUAD_CAMPX.fromText(player), squadCampWindowText(player)))
            end
        elseif what == 'rest' then
            -- mates sit and rest at camp while the pull is out (char var SQUAD_CAMP_NOREST: 0 = on, the default; 1 = off)
            local on = string.lower(arg2 or '')
            if on == 'on' or on == 'off' then
                player:setCharVar('SQUAD_CAMP_NOREST', on == 'off' and 1 or 0)
            end

            say(player, player:getCharVar('SQUAD_CAMP_NOREST') == 1 and 'At camp your mates stay standing between fights (!squad camp rest on to change).'
                or 'At camp your mates sit and rest between fights while the pull is out (!squad camp rest off to change).')
        elseif what == 'wait' then
            -- (2026-11-22) the puller keeps pulling while you rest or are low on MP (char var SQUAD_CAMP_WAIT 0, the
            -- default); on = the old rule: it waits for you
            local on = string.lower(arg2 or '')
            if on == 'on' or on == 'off' then
                player:setCharVar('SQUAD_CAMP_WAIT', on == 'on' and 1 or 0)
            end

            say(player, player:getCharVar('SQUAD_CAMP_WAIT') == 1
                and 'The puller waits while you rest or are low on HP or MP (!squad camp wait off to change).'
                or 'The puller keeps pulling while you rest; it waits only while you are on your feet and hurt, or a mate needs HP or MP (!squad camp wait on to change).')
        elseif what == 'pause' or what == 'resume' or what == 'start' then
            local c = camps[charId]
            if c then
                c.paused = what == 'pause'
                say(player, what == 'pause' and 'Pulls paused (the squad still holds camp).' or (what == 'start' and 'Pulling starts.' or 'Pulls resume.'))
            else
                say(player, campStatus(player))
            end
        elseif what == 'pullat' then
            -- (F5, 2026-11-25) the puller fetches the next monster while the squad finishes this one, once it is at or under
            -- this much HP (char var SQUAD_PULL_AT_HP, 0 = off, the default: one monster at a time, as before)
            local n = tonumber(arg2 or '')
            if string.lower(arg2 or '') == 'off' then
                n = 0
            end

            if n and n >= 0 and n <= 90 then
                player:setCharVar('SQUAD_PULL_AT_HP', math.floor(n))
            end

            local at = player:getCharVar('SQUAD_PULL_AT_HP')
            say(player, at > 0 and string.format('The puller goes for the next monster once this one is at %d%% HP or less, if nothing else is on the party and the puller is not the one it is hitting (!squad camp pullat off to stop).', at)
                or 'The puller waits until the fight is over before the next pull (!squad camp pullat <10-90> to pull earlier).')
        elseif what == 'healermp' then
            -- (F6, 2026-11-25) the MP (%) the healers need before a pull (char var SQUAD_PULL_HEALER_MP, 0 = default: every
            -- mate with MP needs SQUAD_CAMPX.READY_MP). Healers: mates with the Role Healer, else the White Mages.
            local n = tonumber(arg2 or '')
            if string.lower(arg2 or '') == 'off' or string.lower(arg2 or '') == 'default' then
                n = 0
            end

            if n and n >= 0 and n <= 100 then
                player:setCharVar('SQUAD_PULL_HEALER_MP', math.floor(n))
            end

            local want = player:getCharVar('SQUAD_PULL_HEALER_MP')
            local names = {}
            -- (B10) you and your second character count too when your main job is White Mage (resting or not); with a healer mate
            -- as well, everyone listed must reach it
            for _, member in pairs(player:getPartyWithTrusts() or {}) do
                if SQUAD_CAMPX.personHealerNeed(player, member) then
                    names[#names + 1] = member:getName() .. ' (White Mage)'
                end
            end
            for _, trust in ipairs(SQUAD_CAMPX.healers(player, squadTrusts(player))) do
                names[#names + 1] = trust:getPacketName()
            end

            if want > 0 then
                say(player, string.format('Before a pull the healers need %d%% MP (the other mates %d%%). Healers now: %s. (!squad camp healermp default to go back)',
                    want, SQUAD_CAMPX.READY_MP, #names > 0 and table.concat(names, ', ') or 'none (no White Mage in the party and no mate with the Role Healer): the setting does nothing'))
            else
                say(player, string.format('Before a pull every mate with MP needs %d%% MP. !squad camp healermp <0-100> sets the healers\' own need.', SQUAD_CAMPX.READY_MP))
            end
        elseif what == 'readyhp' then
            -- (2026-12-04, Discord Jaymz) the HP (%) everyone needs before a pull (char var SQUAD_CAMP_READY_HP = value + 1; unset:
            -- SQUAD_CAMPX.READY_HP). 0 = never wait for HP. While the camp waits for someone's HP, a healer mate cures them.
            local word = string.lower(arg2 or '')
            local n = tonumber(word)
            if word == 'default' then
                player:setCharVar('SQUAD_CAMP_READY_HP', 0)
            elseif n and n >= 0 and n <= 100 then
                player:setCharVar('SQUAD_CAMP_READY_HP', math.floor(n) + 1)
            elseif word ~= '' then
                say(player, 'Ready HP: !squad camp readyhp <0-100 | default>')
                return
            end

            local need = SQUAD_CAMPX.readyHp(player)
            SQUAD_CAMPX.push(player, true) -- (servermenu 1.58: the menu's Ready HP follows the command)
            say(player, need > 0
                and string.format('Before a pull everyone needs %d%% HP (a player who rests is not waited for). While the camp waits, a healer mate cures who is short. (!squad camp readyhp <0-100>, 0 = do not wait, default = %d)', need, SQUAD_CAMPX.READY_HP)
                or 'The puller does not wait for anyone\'s HP before a pull (!squad camp readyhp <1-100> or default to wait again).')
        elseif what == 'move' then -- (not 'here': "!squad camp here" sets a new camp, as it always did)
            -- (F7, 2026-11-25) the camp moves to where you stand; the puller, the picks and Start / Pause stay as they were
            local c = camps[charId]
            if c == nil then
                say(player, campStatus(player))
            else
                local pos = player:getPos()
                c.zone, c.x, c.y, c.z = player:getZoneID(), pos.x, pos.y, pos.z
                campApplyAll(player)
                say(player, 'Camp moved here. Same puller and settings' .. (c.paused and ' (still paused).' or '.'))
            end
        else
            local pos = player:getPos()
            local old = camps[charId]
            camps[charId] = { zone = player:getZoneID(), x = pos.x, y = pos.y, z = pos.z, puller = old and old.puller or 0, state = 'idle', pulls = old and old.pulls or 0,
                              want = old and old.zone == player:getZoneID() and old.want or nil,
                              paused = true } -- (waits for Start: !squad camp start, or the Start button)
            campApplyAll(player)
            say(player, 'Camp set here. Your squad holds this spot and fights whatever comes within 20 yalms of it. Nothing is pulled until you press Start (!squad camp start).')
            if type(xi.squad.pack) == 'table' then
                pcall(xi.squad.pack.onCommand, player, 'hold')
            end
            say(player, 'Who pulls: !squad pull <slot>  (a mate)  or  !squad pull <bot name>  or  !squad pull me  |  !squad camp off  |  !squad camp pause|resume|status|move|range <yalms>|want <Monster_Name or any>|pullat <HP %>|healermp <MP %>|readyhp <HP %>|opener spell <name>')
        end

        SQUAD_CAMPX.push(player, true) -- (F7) the menu's compact controls follow the command
        return
    end

    if action == 'pull' then
        local who = arg1 and string.lower(arg1) or 'me'
        local mate = nil
        -- a bot player in your party can pull too (bots.lua runs it)
        local pullBot = nil
        if who ~= 'me' and who ~= 'off' and BotIsBot then
            for _, member in pairs(player:getParty() or {}) do
                if BotIsBot(member:getID()) and string.lower(member:getName()) == who then
                    pullBot = member
                end
            end
        end

        if pullBot then
            local c = camps[charId]
            if c == nil then
                local pos = player:getPos()
                c = { zone = player:getZoneID(), x = pos.x, y = pos.y, z = pos.z, puller = 0, state = 'idle', pulls = 0 }
                camps[charId] = c
                campApplyAll(player)
                say(player, 'Camp set here (where you stand).')
            end

            for _, trust in ipairs(squadTrusts(player)) do
                if trust:getLocalVar('SQUAD_ID') == c.puller then
                    campStop(trust)
                end
            end

            c.puller, c.pullerBot, c.state, c.nextPull = 0, pullBot:getID(), 'idle', os.time() + 2
            say(player, string.format('%s pulls. Monsters %s within %d yalms of camp, one at a time.',
                pullBot:getName(), squadCampWindowText(player), campRange(player)))
            return
        elseif who ~= 'me' and who ~= 'off' then
            mate = findMate(squad, tonumber(who) or -1)
            for _, m in ipairs(squad) do
                if mate == nil and string.lower(m.name) == who then
                    mate = m
                end
            end

            if mate == nil or not isSummoned(player, mate.id) then
                say(player, 'Call that mate first (!squad call <slot>), then: !squad pull <slot>')
                return
            end
        end

        local c = camps[charId]
        if c == nil then
            local pos = player:getPos()
            c = { zone = player:getZoneID(), x = pos.x, y = pos.y, z = pos.z, puller = 0, state = 'idle', pulls = 0 }
            camps[charId] = c
            campApplyAll(player)
            say(player, 'Camp set here (where you stand).')
        end

        for _, trust in ipairs(squadTrusts(player)) do
            if trust:getLocalVar('SQUAD_ID') == c.puller then
                campStop(trust)
            end
        end

        c.state = 'idle'
        c.pullerBot = nil
        if mate == nil then
            c.puller = 0
            say(player, 'You pull. Bring them back within 20 yalms of camp and the squad joins in.')
            return
        end

        c.puller, c.nextPull = mate.id, os.time() + 2
        say(player, string.format('%s pulls. Monsters %s within %d yalms of camp, one at a time when everyone is ready.',
            mate.name, squadCampWindowText(player), campRange(player)))
        SQUAD_CAMPX.push(player, true)
        return
    end

    if action == 'idlerest' then
        -- (2026-11-28, Discord "Rest in Fights": rest to full out of a fight when you stand still) on by default
        local word = arg1 and string.lower(arg1) or ''
        if word == 'off' then
            player:setCharVar('SQUAD_IDLEREST_OFF', 1)
        elseif word == 'on' then
            player:setCharVar('SQUAD_IDLEREST_OFF', 0)
        end

        say(player, player:getCharVar('SQUAD_IDLEREST_OFF') == 0
            and string.format('Idle rest: out of a fight, once you stand still %d s, your mates sit and rest to full; they get up when you move (!squad idlerest off).',
                SQUAD_IDLEREST.STILL_SEC)
            or 'Idle rest: off. Your mates rest out of a fight only when you rest, or at a camp (!squad idlerest on).')
        -- (2026-12-03, Discord Frost / TheGreatCacnea) the menu's own Rest button, beside Idle (emotes and /sit)
        say(player, 'squadpanel:idlerest|' .. (player:getCharVar('SQUAD_IDLEREST_OFF') == 0 and 1 or 0))
        return
    end

    -- (2026-11-30, Tetsu) the mates wait while you ride (squad_mount.lua) ...
    -- (2026-12-03, the user: "riding along should be the default") ... or, by default now, ride along on chocobos at your
    -- pace (mounts.lua rideLoop). SQUAD_MOUNT_WAIT = 1 is the waiting choice. !squad mount on|off still work (on = wait).
    if action == 'mount' then
        local word = arg1 and string.lower(arg1) or ''
        if word == 'wait' or word == 'on' then
            player:setCharVar('SQUAD_MOUNT_WAIT', 1)
        elseif word == 'ride' or word == 'off' then
            player:setCharVar('SQUAD_MOUNT_WAIT', 0)
        end

        say(player, player:getCharVar('SQUAD_MOUNT_WAIT') == 1
            and 'Mount: your squad waits while you ride and comes back when you get off (!squad mount ride: they ride along with you).'
            or 'Mount: your squad rides along with you on chocobos (!squad mount wait: they wait and come back when you get off).')
        return
    end

    if action == 'town' then
        local word = arg1 and string.lower(arg1) or ''
        if word == 'off' then
            player:setCharVar('SQUAD_TOWN_FOLLOW', 1)
        elseif word == 'on' then
            player:setCharVar('SQUAD_TOWN_FOLLOW', 0)
        end

        say(player, player:getCharVar('SQUAD_TOWN_FOLLOW') == 0
            and 'Town: your squad waits outside towns and rejoins you when you leave (!squad town off: they come in with you).'
            or 'Town: your squad comes into towns with you (!squad town on: they wait outside).')
        return
    end

    if action == 'dismiss' and arg1 ~= nil and string.lower(arg1) ~= 'all' then
        -- one mate leaves, the others stay (needs the squad.cpp of v0.1.27: SquadDismissMate)
        local mate = findMate(squad, tonumber(arg1) or 0)
        local trust = mate and summonedMate(player, mate.id)
        if mate == nil then
            say(player, 'No squad mate in that slot. Use !squad to list them.')
        elseif trust == nil then
            say(player, string.format('%s is not out.', mate.name))
        elseif SquadDismissMate == nil then
            say(player, 'Dismissing one mate needs the newer server: press UPDATE in the launcher. (!squad dismiss sends everyone off.)')
        elseif SquadDismissMate(trust) then
            if type(xi.squad.pack) == 'table' then
                pcall(xi.squad.pack.onBench, player, mate.name)
            end

            if zoneOut[player:getID()] then
                zoneOut[player:getID()][mate.id] = nil
            end
            say(player, string.format('%s has been dismissed.', mate.name))
        end

        return
    end

    if action == 'dismiss' then
        zoneOut[player:getID()] = nil
        -- (2026-11-18) a party of you and your mates no longer breaks up (and so stays synced) while they are away for a
        -- moment; dismissing them all for good ends a Level Sync that only they were part of
        if player:hasStatusEffect(xi.effect.LEVEL_SYNC) and type(SquadLevelSync) == 'function' then
            local others = 0
            for _, member in pairs(player:getParty() or {}) do
                if member:getID() ~= player:getID() then
                    others = others + 1
                end
            end
            if others == 0 then
                pcall(SquadLevelSync, player, '')
            end
        end
        player:clearTrusts()
        chatSend('CTX', player:getZoneName(), player:getMainLvl(), 0, '', player:getName(), player:getRace())
        say(player, 'Your trusts and squad mates have been dismissed.')
        return
    end

    if action == 'call' then
        if #squad == 0 then
            say(player, 'You have no squad mates yet.')
            return
        end

        if arg1 == nil or string.lower(arg1) == 'all' then
            -- One at a time, a moment apart. Several characters appearing in the very same instant can leave the last ones undressed.
            -- (2026-11-27, seven mates to keep) only as many as the party has room for, in your order; the mates already
            -- with you are skipped, and the ones left at home are named once (it used to say "Your party is full." for each).
            local room = (xi.squad.MAX_ACTIVE or 5) + 1 - #player:getPartyWithTrusts() -- (a field, not MAX_ACTIVE: this function is at Lua's 60-upvalue limit)
            local index, home = 0, {}
            for _, mate in ipairs(orderedSquad(player, squad)) do
                if not isSummoned(player, mate.id) then
                    if index >= room then
                        home[#home + 1] = mate.name
                    else
                        index = index + 1
                        if index == 1 then
                            callWithCooldown(player, mate)
                        else
                            player:timer((index - 1) * CALL_GAP_MS, function(entity)
                                callWithCooldown(entity, mate)
                            end)
                        end
                    end
                end
            end

            if #home > 0 then
                say(player, string.format('Your party has room for %d more, so %s stay%s home. (!squad order sets who comes first.)',
                    math.max(0, room), table.concat(home, ', '), #home == 1 and 's' or ''))
            end

            return
        end

        local mate = findMate(squad, tonumber(arg1) or 0)
        if mate == nil then
            say(player, 'No squad mate in that slot. Use !squad to list them.')
            return
        end

        callWithCooldown(player, mate)
        return
    end

    -- The Squad menu's "Apply now": the mates who are out come back with their new settings (no cooldown)
    if action == 'reapply' then
        -- (UI milestone, SV-1) !squad reapply <slot>: only that mate leaves and is called again with its new settings (no
        -- cooldown, like the squad-wide form below, which is unchanged). The others stay out: player:clearTrusts() is not
        -- used here. A mate an add-on owns is never touched. A second request for the same mate while its re-call is
        -- under way is refused, so two re-calls can never overlap.
        if arg1 ~= nil and arg1 ~= '' and string.lower(tostring(arg1)) ~= 'all' then
            local one = findMate(squad, tonumber(arg1) or 0)
            if one == nil then
                say(player, 'No squad mate in that slot. Use !squad to list them.')
                return
            end

            local busyVar = 'SQUAD_REAPPLY_' .. one.id
            if player:getLocalVar(busyVar) > os.time() then
                say(player, string.format('%s is already being called again.', one.name))
                return
            end

            local oneTrust = summonedMate(player, one.id)
            if oneTrust == nil then
                say(player, string.format('%s is not out: its settings apply when it is called.', one.name))
                return
            end

            if type(rawget(_G, 'ADDON_OWNER')) == 'table' and type(ADDON_OWNER.owns) == 'function' then
                local oneOk, oneOwned = pcall(ADDON_OWNER.owns, player, oneTrust)
                if oneOk and oneOwned == true then
                    say(player, string.format('An add-on owns %s: Squads reapply skipped', one.name))
                    return
                end
            end

            if SquadDismissMate == nil or not SquadDismissMate(oneTrust) then
                say(player, string.format('%s could not be sent off: nothing was changed.', one.name))
                return
            end

            player:setLocalVar(busyVar, os.time() + math.ceil(RECALL_WAIT_MS / 1000) + 2)
            player:timer(RECALL_WAIT_MS, function(entity)
                entity:setLocalVar(busyVar, 0)
                if not isSummoned(entity, one.id) then
                    callMate(entity, one)
                end
            end)

            return
        end

        local out = {}
        -- SQUAD_SEAM v1 (reapply gate): Apply now never dismisses, calls or applies a Rule Set to a mate an add-on owns
        local addonSkipped = {}
        for _, mate in ipairs(orderedSquad(player, squad)) do
            if isSummoned(player, mate.id) then
                local addonOk, addonOwned = false, false
                if type(rawget(_G, 'ADDON_OWNER')) == 'table' and type(ADDON_OWNER.owns) == 'function' then
                    addonOk, addonOwned = pcall(ADDON_OWNER.owns, player, summonedMate(player, mate.id))
                end
                if addonOk and addonOwned == true then
                    addonSkipped[#addonSkipped + 1] = mate
                else
                    out[#out + 1] = mate
                end
            end
        end

        if #addonSkipped == 0 then
            player:clearTrusts()
        else
            -- only the mates an add-on does not own leave and come back (one by one); without SquadDismissMate they stay as they are
            for _, mate in ipairs(addonSkipped) do
                say(player, string.format('An add-on owns %s: Squads reapply skipped', mate.name))
            end
            local addonKept = {}
            for _, mate in ipairs(out) do
                local addonTrust = summonedMate(player, mate.id)
                if addonTrust ~= nil and SquadDismissMate ~= nil and SquadDismissMate(addonTrust) then addonKept[#addonKept + 1] = mate end
            end
            out = addonKept
        end
        for index, mate in ipairs(out) do
            player:timer(RECALL_WAIT_MS + (index - 1) * CALL_GAP_MS, function(entity)
                callMate(entity, mate)
            end)
        end

        if #out == 0 and #addonSkipped == 0 then
            say(player, 'None of your squad mates are out.')
        end

        return
    end

    if action == 'give' then
        -- (2026-12-03) an automaton attachment by its name or id (squad_puppet.lua): the item finder below knows equipment
        -- and scrolls, and "strobe" is two items to it (the one you trade and the automaton's own)
        local part = rawget(_G, 'SQUAD_PUPPET') ~= nil and SQUAD_PUPPET.typedPart({ arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9 }) or nil
        if part ~= nil then
            SQUAD_PUPPET.give(player, part)
            return
        end

        local itemId, _, why = squadFindItem(player, { arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9 }, 'give', false)
        if itemId == 0 then
            say(player, why)
            return
        end

        if squadLearnScroll(player, function(text) say(player, text) end, itemId, function()
            return player:hasItem(itemId) and player:delItem(itemId, 1)
        end) then
            return
        end

        if rawget(_G, 'SQUAD_PUPPET') ~= nil and SQUAD_PUPPET.isPart(itemId) then
            SQUAD_PUPPET.give(player, itemId) -- (2026-12-03) an automaton attachment (squad_puppet.lua)
            return
        end

        if rawget(_G, 'SQUAD_CIPHERS') ~= nil and SQUAD_CIPHERS.isCipher(itemId) then
            SQUAD_CIPHERS.give(player, itemId) -- (2026-12-03) a Cipher: a story character's look (squad_ciphers.lua)
            return
        end

        local info = GetSquadItemInfo(itemId)
        if not info.valid then
            say(player, 'Your squad can only be given equipment, spell scrolls and automaton attachments.')
            return
        end

        if xi.squad.bagGear and xi.squad.bagGear.on(player) then
            -- (2026-12-03, step 2, D18) level 3: gear belongs to one mate's bag, never to the whole squad
            say(player, string.format('At this level gear is not given to the whole squad. Trade %s to the mate who should wear it, or put it in its bag with the Bag window (Squads menu -> Bag).', info.name))
            return
        end

        if GetSquadUnlocks(charId)[itemId] then
            say(player, string.format('Your squad already has %s. Every mate can wear it.', info.name))
            return
        end

        if not player:hasItem(itemId) then
            say(player, string.format('You do not have %s with you.', info.name))
            return
        end

        if isRareItem(itemId) then
            UnlockSquadItem(charId, itemId) -- (you keep it: Rare)
            say(player, string.format('%s is one of a kind: your squad gets its own and you keep yours. Every squad mate can wear it now.', info.name))
            return
        end

        if squadKeepGear() then
            UnlockSquadItem(charId, itemId) -- (you keep it: the launcher switch)
            say(player, string.format('Your squad gets its own %s and you keep yours. Every squad mate can wear it now.', info.name))
            return
        end

        player:delItem(itemId, 1)
        UnlockSquadItem(charId, itemId)
        say(player, string.format('You give %s to your squad. Every squad mate can wear it now.', info.name))
        return
    elseif action == 'unlocked' then
        local count = 0
        local names = {}
        for itemId in pairs(GetSquadUnlocks(charId)) do
            if itemId < SQUAD_SPELL_KEY then -- (learned spells are listed by !squad spells)
                count = count + 1
                if #names < 15 then
                    local info = GetSquadItemInfo(itemId)
                    names[#names + 1] = info.valid and info.name
                        or (rawget(_G, 'SQUAD_PUPPET') ~= nil and SQUAD_PUPPET.tradeName(itemId))
                        or (rawget(_G, 'SQUAD_CIPHERS') ~= nil and SQUAD_CIPHERS.tradeName(itemId)) or tostring(itemId)
                end
            end
        end

        say(player, string.format('Your squad has been given %d item(s).', count))
        if count > 0 then
            say(player, table.concat(names, ', ') .. (count > #names and ', ...' or ''))

        end

        return
    end

    -- Everything below works on one slot: !squad <action> <slot> ...
    if action == 'diag' then
        -- what each mate out is doing right now (for bug reports): engaged, AI state, target, effects
        for _, trust in ipairs(squadTrusts(player)) do
            local ok, line = pcall(function()
                local t = trust:getTarget()
                local effects = {}
                for _, e in ipairs(trust:getStatusEffects() or {}) do
                    effects[#effects + 1] = tostring(e:getEffectType())
                end
                local walking = trust:isFollowingPath()
                if arg1 == 'clear' then
                    trust:clearPath() -- (test: does a mate swing again once its path is dropped?)
                end
                return string.format('%s lv%d: engaged %s, action %d, target %s %.1f yalms, walking %s, distance mod %d, TP %d, effects [%s]%s',
                    trust:getPacketName(), trust:getMainLvl(), tostring(trust:isEngaged()), trust:getCurrentAction(),
                    t and t:getName() or 'none', t and trust:checkDistance(t) or -1, tostring(walking),
                    trust:getMobMod(xi.mobMod.TRUST_DISTANCE), trust:getTP(), table.concat(effects, ' '), arg1 == 'clear' and ' (path cleared)' or '')
            end)
            say(player, ok and line or ('diag failed: ' .. tostring(line)))
            print('[squad] diag ' .. (ok and line or tostring(line)))
        end
        return
    end

    if action == 'follow' then
        -- How closely mates follow you out of combat (trust_controller.cpp reads SQUAD_FOLLOW: 0 normal, 1 close, 2 far)
        local styles = { normal = 0, close = 1, near = 1, far = 2, loose = 2 }
        local style = styles[string.lower(arg1 or '')]
        if style == nil then
            local now = ({ [0] = 'normal', 'close', 'far' })[player:getCharVar('SQUAD_FOLLOW')] or 'normal'
            say(player, '!squad follow close | normal | far   - how closely your mates follow you. Now: ' .. now)
            return
        end

        player:setCharVar('SQUAD_FOLLOW', style)
        say(player, 'Your mates now follow you ' .. ({ [0] = 'at the normal distance.', 'close behind.', 'from further back.' })[style])
        return
    end

    if action == 'order' then
        -- Who "call all" brings out first: !squad order 3 1 2  (slots not listed come after, in slot order)
        local words = {}
        local given = { arg1, arg2, arg3, arg4 }
        for i = 1, 4 do
            for w in tostring(given[i] or ''):gmatch('[^%s,]+') do
                words[#words + 1] = w
            end
        end

        if words[1] and string.lower(words[1]) == 'reset' then
            player:setCharVar('SQUAD_ORDER', 0)
            say(player, '"Call all" brings your mates out in slot order again.')
            return
        end

        local code, seen = '', {}
        for _, w in ipairs(words) do
            local slot = tonumber(w)
            if slot and slot >= 1 and slot <= 9 and findMate(squad, slot) and not seen[slot] then
                seen[slot] = true
                code = code .. slot
            end
        end

        if code == '' then
            local names = {}
            for _, mate in ipairs(orderedSquad(player, squad)) do
                names[#names + 1] = mate.slot .. ' ' .. mate.name
            end

            say(player, '!squad order <slots, e.g. 3 1 2> | reset   - who "call all" brings out first. Now: ' .. table.concat(names, ', '))
            return
        end

        player:setCharVar('SQUAD_ORDER', tonumber(code))
        local names = {}
        for _, mate in ipairs(orderedSquad(player, squad)) do
            names[#names + 1] = mate.name
        end

        say(player, '"Call all" order: ' .. table.concat(names, ', ') .. '. Dismiss and call everyone to use it now.')
        return
    end

    if action == 'spells' then
        if not squadScrollsOn(player) then
            say(player, 'Squad mates know every spell their jobs learn at their level (the launcher option "learn spells from scrolls" is off).')
            return
        end

        -- (2026-11-30, Cove) !squad spells locked: what the mates' jobs could cast now but still need a scroll for
        if string.lower(arg1 or '') == 'locked' then
            require('modules/custom/lua/squad_spells_locked')(player, squad or {}, GetSquadUnlocks(charId) or {},
                { say = say, pretty = prettySpellName, jobNames = jobNames, levelsFor = levelsFor, spellKey = SQUAD_SPELL_KEY })
            return
        end

        local byId = {}
        for name, id in pairs(xi.magic.spell or {}) do
            byId[id] = name
        end

        local names = {}
        for key in pairs(GetSquadUnlocks(charId) or {}) do
            if key >= SQUAD_SPELL_KEY then
                local raw = byId[key - SQUAD_SPELL_KEY]
                names[#names + 1] = raw and prettySpellName(string.lower(raw)) or tostring(key - SQUAD_SPELL_KEY)
            end
        end

        table.sort(names)
        -- (2026-11-29, UnNamedKiller, squadtrade 1.3.3+) the same list as spell ids, for a window to read exactly (names can
        -- differ from the game's own spell names). servermenu hides a squadpanel: line it does not know.
        -- (byId is done with: reused for the ids, so this adds no local; squad.lua is near Lua's limits)
        byId = {}
        for key in pairs(GetSquadUnlocks(charId) or {}) do
            if key >= SQUAD_SPELL_KEY then
                byId[#byId + 1] = key - SQUAD_SPELL_KEY
            end
        end

        table.sort(byId)
        say(player, 'squadpanel:spl|' .. table.concat(byId, ','))
        say(player, string.format('Your squad has learned %d spell(s) of level 18 or above%s', #names, #names > 0 and ':' or '. Give them scrolls (trade to a mate or !squad give scroll_of_<spell>).'))
        for i = 1, #names, 12 do
            say(player, table.concat(names, ', ', i, math.min(i + 11, #names)))
        end
        say(player, '!squad spells locked   - the spells your mates could cast now but still need the scroll for')

        return
    end

    if action == 'autoequip' or action == 'auto' then
        local wanted = string.lower(arg1 or '')
        -- (2026-11-22) with "Squad gets all gear" on the choice is from everything their jobs can wear, and the lines say so
        local allGear = squadAllGear()
        local fromWhat = allGear and 'the best gear their jobs and levels can wear ("Squad gets all gear" is on)' or 'the best gear you have given them'
        local noPool = allGear and type(GetSquadGearPool) ~= 'function'
            and ' This server build cannot list all gear yet (update or rebuild it), so only the gear you gave was looked at.' or ''
        if wanted == 'on' or wanted == '1' then
            player:setCharVar('SQUAD_AUTOEQUIP', 1)
            local total = 0
            for _, m in ipairs(GetSquad(player:getID()) or {}) do
                local ok, n = pcall(squadAutoEquip, player, m)
                total = total + ((ok and n) or 0)
            end

            say(player, string.format('Auto-equip is on: your squad wears %s (%d piece(s) changed), and picks again each time they are called. Apply now (or dismiss and call) to see it. !squad autoequip off to choose by hand.%s', fromWhat, total, noPool))
        elseif wanted == 'off' or wanted == '0' then
            player:setCharVar('SQUAD_AUTOEQUIP', 0)
            say(player, 'Auto-equip is off: your squad keeps what it wears now, and you choose gear by hand.')
        elseif wanted == 'now' or wanted == 'once' or wanted == 'best' then
            -- (2026-11-22, FalconX51) one press: the best given gear right now, for every mate or one slot. Auto-equip
            -- itself stays as it is, so with it off the pieces are yours to change by hand afterwards.
            local only = tonumber(arg2)
            local total, mates = 0, 0
            for _, m in ipairs(GetSquad(player:getID()) or {}) do
                if only == nil or m.slot == only then
                    mates = mates + 1
                    local ok, n = pcall(squadAutoEquip, player, m)
                    total = total + ((ok and n) or 0)
                end
            end

            if mates == 0 then
                say(player, string.format('You have no squad mate in slot %s.', tostring(arg2)))
            else
                say(player, string.format('Best gear put on %s%s: %d piece(s) changed. Apply now (or dismiss and call) to see it. Auto-equip stays %s.%s',
                    only and ('slot ' .. only) or 'every mate', allGear and ', from everything their jobs can wear' or '', total,
                    player:getCharVar('SQUAD_AUTOEQUIP') == 1 and 'on' or 'off, so you can still change any piece by hand', noPool))
            end
        else
            say(player, '!squad autoequip on | off | now [slot]   - mates wear ' .. (allGear and 'the best gear their job and level can wear' or 'the best given gear for their job and level') .. ' (now = once, right away). Now: ' .. (player:getCharVar('SQUAD_AUTOEQUIP') == 1 and 'on' or 'off'))
        end

        return
    end

    if action == 'sync' then
        -- Level Sync to anyone in your party: a player, a bot or a squad mate (the party menu's Level Sync does the same;
        -- needs the server of 2026-11-17 or later)
        local who = arg1 or ''
        if who == '' then
            say(player, '!squad sync <name> | off   - Level Sync your party to a player, bot or squad mate in it (or use the party menu)')
            return
        end

        if not SquadLevelSync then
            say(player, 'Level Sync to squad mates needs the latest update (UPDATE in the launcher).')
            return
        end

        local off = string.lower(who) == 'off'
        local r = SquadLevelSync(player, off and '' or who)
        if r == 0 then
            say(player, 'You are not in a party (call a squad mate or invite someone first).')
        elseif r < 0 then
            say(player, 'Only the party leader can set Level Sync.')
        end

        return
    end

    if action == 'engage' then
        -- When mates join a fight. The game reads the char var TrustEngageType (trust_controller.cpp). (2026-11-22, the
        -- user: "when you press attack it will send your squad to attack even if you don't hit them, so mages can do
        -- this apart") for squad mates 0 (nothing set) and 1 = as soon as you engage; 2 = retail: you engage AND swing.
        local wanted = string.lower(arg1 or '')
        if wanted == 'first' or wanted == 'on' or wanted == '1' then
            player:setCharVar('TrustEngageType', 1)
            say(player, 'Your squad now joins the fight as soon as you engage (draw your weapon), without waiting for your first swing.')
        elseif wanted == 'normal' or wanted == 'off' or wanted == '0' then
            player:setCharVar('TrustEngageType', 2)
            say(player, 'Your squad now joins the fight after your first swing, like retail trusts.')
        else
            local now = player:getCharVar('TrustEngageType') ~= 2 and 'first (as soon as you engage)' or 'normal (after your first swing)'
            say(player, '!squad engage first | normal   - when your mates join a fight. Now: ' .. now)
        end

        return
    end

    if action == 'fighton' then
        -- (2026-11-30, the owner) opt-in: with your weapon sheathed (outside a camp) the squad keeps fighting the party's fight
        -- (a monster on you or a mate, or with enmity on one) within 25 yalms of you, and joins one that hits you or that you
        -- started with a spell or a shot. Never a monster nobody has touched. Walk away, !squad stop (30 s) or turn it off to
        -- call them off. The char var SQUAD_FIGHT_ON is read by trust_controller.cpp (FightOnTarget).
        local wanted = string.lower(arg1 or '')
        if wanted == 'on' or wanted == '1' then
            player:setCharVar('SQUAD_FIGHT_ON', 1)
            say(player, 'Your squad now keeps fighting without your weapon drawn: monsters on you or your party within 25 yalms of you. ' ..
                'Walk away, !squad stop or !squad fighton off to call them off.')
        elseif wanted == 'off' or wanted == '0' then
            player:setCharVar('SQUAD_FIGHT_ON', 0)
            say(player, 'Your squad fights again only while your weapon is drawn (outside a camp).')
        else
            local now = player:getCharVar('SQUAD_FIGHT_ON') ~= 0 and 'on' or 'off'
            say(player, '!squad fighton on | off   - the squad keeps fighting without your weapon drawn. Now: ' .. now)
        end

        return
    end

    if action == 'attack' or action == 'stop' then
        -- (2026-11-22, Hasuko: "I'm a WHM. I shouldn't have to pull my weapon. I should be as far back as possible
        -- and/or resting during pulls". Yenkei: "I was hoping to get a squad attack button too") !squad attack sends the
        -- squad at the monster you have targeted, without you engaging; !squad stop calls it back. The order is three
        -- local vars on the player that trust_controller.cpp reads (OrderedTarget) and drops by itself when the monster
        -- is dead or gone. Bot players in your party get the same order through their own party orders.
        local wanted = string.lower(arg1 or '')
        local stop = action == 'stop' or wanted == 'off' or wanted == 'stop'
        if stop then
            -- (2026-11-30, !squad fighton) stop also calls off the party's fight for 30 s (trust_controller.cpp FightOnTarget)
            player:setLocalVar('SQUAD_FIGHT_ON_HOLD', os.time() + 30)
        end
        local result = xi.squad.attackOrder(player, stop)
        if xi.bots and type(xi.bots.partyOrder) == 'function' then
            if stop or result == true then
                pcall(xi.bots.partyOrder, player, stop and 'stop' or 'attack')
            end
        end

        return
    end

    if action == 'pose' and player:getGMLevel() > 0 then
        -- (GM test: which animation id shows a sitting mate in the game client, e.g. 33 healing, 47 sit)
        local id = tonumber(arg1) or 0
        for _, trust in ipairs(squadTrusts(player)) do
            trust:setAnimation(id)
        end
        say(player, 'Squad mates set to animation ' .. id .. ' (0 stands them up).')
        return
    end

    if action == 'emote' and player:getGMLevel() > 0 then
        -- (2026-11-30, GM test: does the game client show an emote on a squad mate? The animation field (pose) shows
        -- nothing on them.) !squad emote <NAME | number>: every called mate does that emote (motion only, no text)
        local word = string.upper(arg1 or '')
        local id = xi.emote and (xi.emote[word] or tonumber(arg1 or ''))
        if id == nil then
            local names = {}
            for name in pairs(xi.emote or {}) do names[#names + 1] = name end
            table.sort(names)
            say(player, '!squad emote <name>: ' .. table.concat(names, ' '))
            return
        end

        local mode = xi.emoteMode and xi.emoteMode.MOTION or 2
        local n = 0
        for _, trust in ipairs(squadTrusts(player)) do
            local ok = pcall(function() trust:sendEmote(nil, id, mode, false) end)
            n = n + (ok and 1 or 0)
        end
        say(player, string.format('Emote %s (%d) sent for %d squad mate(s).', word ~= '' and word or tostring(id), id, n))
        return
    end

    if action == 'restpose' then
        -- (2026-11-30) servermenu asks for the rest lines (SQUAD_RESTPOSE below): on, or off. Its answer is a hidden
        -- squadpanel: line; a mate sitting right now is said again.
        local on = string.lower(arg1 or 'on') ~= 'off'
        player:setLocalVar('SQUAD_RESTPOSE', on and 1 or 0)
        for _, trust in ipairs(squadTrusts(player)) do
            trust:setLocalVar('SQUAD_REST_SHOWN', 0)
        end

        say(player, 'squadpanel:restpose|' .. (on and 1 or 0))
        return
    end

    if action == 'idle' then
        -- (2026-11-30) idle emotes and /sit while you stand still (SQUAD_IDLEFUN): on (the default) or off
        local word = string.lower(arg1 or '')
        if word == 'on' or word == 'off' then
            player:setCharVar('SQUAD_IDLE_OFF', word == 'off' and 1 or 0)
        end

        local on = player:getCharVar('SQUAD_IDLE_OFF') ~= 1
        say(player, 'squadpanel:idle|' .. (on and 1 or 0))
        say(player, on and 'Idle on: while you stand still out of a fight, your squad mates do a calm emote now and then and may sit down. !squad idle off stops it.'
            or 'Idle off: your squad mates just stand while you wait. !squad idle on brings the emotes and sitting back.')
        return
    end

    local mate = findMate(squad, tonumber(arg1) or 0)
    if mate == nil then
        usage(player)
        return
    end

    if action == 'role' or action == 'mode' then
        local list = action == 'role' and ROLES or MODES
        local wanted = string.lower(arg2 or '')
        local synonyms = { dps = 'damage', attacker = 'damage', heal = 'healer', buffer = 'support', normal = 'balanced', aggro = 'aggressive', careful = 'conserve' }
        wanted = synonyms[wanted] or wanted
        local index = nil
        for i, word in ipairs(list) do
            if word == wanted then
                index = i
            end
        end

        if index == nil then
            say(player, string.format('Use: !squad %s <slot> <%s>', action, table.concat(list, '|')))
            return
        end

        local currentRole, currentMode = decodeBehavior(player:getCharVar('SQUAD_AI_' .. mate.id))
        local roleIndex, modeIndex = 1, 1
        for i, word in ipairs(ROLES) do
            if word == currentRole then
                roleIndex = i
            end
        end

        for i, word in ipairs(MODES) do
            if word == currentMode then
                modeIndex = i
            end
        end

        if action == 'role' then
            roleIndex = index
        else
            modeIndex = index
        end

        player:setCharVar('SQUAD_AI_' .. mate.id, (roleIndex - 1) * 10 + (modeIndex - 1))
        say(player, string.format('%s: role %s, mode %s  (dismiss and call them again to apply)', mate.name, ROLES[roleIndex], MODES[modeIndex]))
        if action == 'role' then
            -- (party roles) this Role is not the Gambits party role: say so for "tank" (squad_jobs.lua J.squadRoleHint)
            local okHint, hint = pcall(function()
                return require('modules/custom/lua/squad_jobs').squadRoleHint(player, mate, ROLES[roleIndex], arg1)
            end)

            if okHint and hint then
                say(player, hint)
            end
        end

        return
    end

    if action == 'sw' or action == 'switch' or action == 'switches' then
        local wanted = string.lower(arg2 or '')
        local state  = string.lower(arg3 or '')

        if wanted == '' then
            say(player, string.format('%s: %s', mate.name, switchSummary(switchesOf(player, mate.id))))
            say(player, 'Use: !squad sw <slot> <melee|ranged|ja|magic|all> <on|off>')
            return
        end

        local targets = nil
        if wanted == 'all' then
            targets = SWITCHES
        elseif SW_BIT[wanted] ~= nil then
            targets = { wanted }
        end

        local on = (state == 'on' or state == 'yes' or state == '1')
        if targets == nil or (not on and state ~= 'off' and state ~= 'no' and state ~= '0') then
            say(player, 'Use: !squad sw <slot> <melee|ranged|ja|magic|all> <on|off>')
            return
        end

        local mask = switchesOf(player, mate.id)
        for _, name in ipairs(targets) do
            mask = withBit(mask, SW_BIT[name], on)
        end

        player:setCharVar('SQUAD_SW_' .. mate.id, mask + 1)

        -- Melee off takes effect right away on a mate who is already out; everything else is built when they are called.
        local live = summonedMate(player, mate.id)
        local liveMask = SQUAD_SWITCHES.effective(mask, live ~= nil and live:getLocalVar('SQUAD_RS_LIVE') ~= 0)
        if live ~= nil and not hasBit(liveMask, SW_BIT.melee) then
            live:setAutoAttackEnabled(false)
            if live:getMobMod(xi.mobMod.TRUST_DISTANCE) == 0 then
                live:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MID_RANGE)
            end
        end

        say(player, string.format('%s: %s', mate.name, switchSummary(mask)))
        -- (2026-11-30) under a live Rule Set only "all off" counts (SQUAD_SWITCHES.effective)
        local swNote = SQUAD_SWITCHES.note(mask, live ~= nil and live:getLocalVar('SQUAD_RS_LIVE') ~= 0)
        if swNote then
            say(player, swNote)
        end
        say(player, 'Dismiss and call them again to apply everything else.')
        return
    end

    if action == 'gearlist' then
        -- (servermenu 1.14's gear picker) the given gear this mate can wear in one slot, as panel lines (2026-12-01: up to
        -- SQUAD_CAMPX.GEAR_LIST_MAX, was 40: rings, earrings and body pieces were cut off; servermenu 1.46 scrolls them):
        -- squadpanel:gl|<mate slot>|<equip slot>|<item id>|<level>|<name>, then squadpanel:gle|<mate slot>|<equip slot>|<count>
        local eq = tonumber(arg2 or '')
        if eq == nil or eq < 0 or eq > 15 then
            say(player, 'squadpanel:gle|' .. mate.slot .. '|-1|0')
            return
        end

        local mainLevel = levelsFor(mate)
        local found = {}
        -- (2026-12-03, step 2) level 3: only what lies in this mate's own bag (squadAllGear() is false there)
        local bagList = xi.squad.bagGear and xi.squad.bagGear.on(player) and xi.squad.bagGear.listFor(player, mate, mate.mjob, eq, mainLevel) or nil
        for itemId in pairs(bagList and {} or GetSquadUnlocks(charId) or {}) do
            local info = GetSquadItemInfo(itemId)
            if info and info.valid and hasBit(info.slot, eq) and info.level <= mainLevel and hasBit(info.jobs, mate.mjob - 1) then
                found[#found + 1] = { id = itemId, level = info.level, name = info.name }
            end
        end

        for _, f in ipairs(bagList or {}) do
            found[#found + 1] = f
        end

        table.sort(found, function(x, y)
            return x.level > y.level or (x.level == y.level and x.name < y.name)
        end)

        -- (2026-11-21, Tasou/Yache) with "Squad gets all gear" on, the rest of the list is every piece this mate can
        -- wear in the slot, best first, after the pieces you gave (needs the xi_map with GetSquadGearChoices)
        if squadAllGear() and type(GetSquadGearChoices) == 'function' then
            local listed = {}
            for _, f in ipairs(found) do
                listed[f.id] = true
            end

            for _, c in ipairs(squadOwnedFits(player, eq, mate.mjob, mainLevel)) do
                if #found < SQUAD_CAMPX.GEAR_LIST_MAX and not listed[c.id] then
                    listed[c.id] = true
                    found[#found + 1] = c
                end
            end

            -- (2026-12-01) era only (squadGearEraFits), from the job's pool, so a filtered list is still full; an xi_map
            -- without GetSquadGearPool asks GetSquadGearChoices as before (also era only)
            local ok, choices = true, squadPoolSlotFits(mate.mjob, eq, mainLevel, listed)
            if choices == nil then
                ok, choices = pcall(GetSquadGearChoices, eq, mate.mjob, mainLevel, SQUAD_CAMPX.GEAR_LIST_MAX + 40)
                if ok and type(choices) == 'table' then
                    local kept = {}
                    for _, c in ipairs(choices) do
                        if squadGearEraFits(c.id) then
                            kept[#kept + 1] = c
                        end
                    end
                    choices = kept
                end
            end

            if ok and type(choices) == 'table' then
                for _, c in ipairs(choices) do
                    if #found >= SQUAD_CAMPX.GEAR_LIST_MAX then
                        break
                    end

                    if not listed[c.id] then
                        listed[c.id] = true
                        found[#found + 1] = { id = c.id, level = c.level, name = c.name }
                    end
                end
            end
        end

        -- (2026-11-30, Jaymz) only what this mate's race can wear
        local fits = {}
        for _, f in ipairs(found) do
            if squadRaceFitsId(f.id, mate.race) then
                fits[#fits + 1] = f
            end
        end
        found = fits

        for k = 1, math.min(#found, SQUAD_CAMPX.GEAR_LIST_MAX) do
            say(player, string.format('squadpanel:gl|%d|%d|%d|%d|%s', mate.slot, eq, found[k].id, found[k].level, found[k].name))
        end

        say(player, string.format('squadpanel:gle|%d|%d|%d', mate.slot, eq, #found))
        return
    elseif action == 'equip' then
        -- !squad equip <slot> <item name or id, any number of words> [equip slot]
        local itemId, _, why, itemText, slotWord = squadFindItem(player, { arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9 }, 'wear', true, false)
        if itemId == 0 then
            say(player, why)
            return
        end

        local info = GetSquadItemInfo(itemId)
        if not info.valid then
            say(player, 'That is not an equippable item.')
            return
        end

        -- (2026-12-03, step 2) level 3: no unlocks; the piece must be in this mate's bag (checked once the slot is known)
        local bagGear = xi.squad.bagGear and xi.squad.bagGear.on(player) and xi.squad.bagGear or nil
        if bagGear == nil and REQUIRE_UNLOCK and not GetSquadUnlocks(charId)[itemId] and not squadAllGearAllows(player, itemId) then
            say(player, squadNotGivenWhy(info, itemText))
            return
        end

        local mainLevel = levelsFor(mate)
        if info.level > mainLevel then
            say(player, string.format('%s needs level %d, but %s is level %d as %s.', info.name, info.level, mate.name, mainLevel, jobNames[mate.mjob]))
            return
        elseif not hasBit(info.jobs, mate.mjob - 1) then
            say(player, string.format('%s cannot be worn by %s.', info.name, jobNames[mate.mjob]))
            return
        end

        local slotIndex = nil
        if slotWord ~= nil then
            slotIndex = equipSlots[string.lower(slotWord)]
            if slotIndex == nil or not hasBit(info.slot, slotIndex) then
                say(player, string.format('%s does not fit that slot.', info.name))
                return
            end
        else
            local worn = mate.equip[mate.mjob] or {}
            for s = 0, 15 do
                if hasBit(info.slot, s) then
                    if slotIndex == nil then
                        slotIndex = s
                    end

                    if worn[s] == nil then
                        slotIndex = s
                        break
                    end
                end
            end
        end

        if slotIndex == nil then
            say(player, 'Could not find a slot for that item.')
            return
        end

        if bagGear then
            local okW, whyW = bagGear.canWear(player, mate, mate.mjob, itemId, slotIndex, info.name)
            if not okW then
                say(player, whyW)
                return
            end
        end

        -- (2026-11-22) checked against the rest of the outfit: a Rare item once, Sub that fits Main
        local wornNow = mate.equip[mate.mjob] or {}
        local canDual = squadCanDualWield(mate.mjob, levelsFor(mate, nil, player)) -- (main level, support job, its level)
        local okC, clash = pcall(squadGearConflict, wornNow, slotIndex, itemId, info, canDual, mate.race)
        if okC and clash then
            say(player, string.format('%s cannot wear that: %s.', mate.name, clash))
            return
        end

        SetSquadEquip(mate.id, mate.mjob, slotIndex, itemId)
        say(player, string.format('%s now wears %s (%s) as %s. Dismiss and call them again to apply.', mate.name, info.name, equipSlotNames[slotIndex], jobNames[mate.mjob]))
        -- (2026-12-02, Discord Tetsu) a cloak takes off the hat, a hat takes off the cloak, as for a player
        local okCv, covers = pcall(squadCoverOff, wornNow, slotIndex, info)
        for _, c in ipairs(okCv and type(covers) == 'table' and covers or {}) do
            SetSquadEquip(mate.id, mate.mjob, c.slot, 0)
            say(player, string.format(c.covers and '%s took off the %s piece: %s covers that slot.' or '%s took off the %s piece: it covers %s.',
                mate.name, equipSlotNames[c.slot] or 'other', c.covers and info.name or equipSlotNames[slotIndex]))
        end
        if slotIndex == 0 and wornNow[1] ~= nil and wornNow[1] ~= 0 then
            -- a new Main takes off a Sub that no longer fits, like the game does for you
            local okS, why = pcall(function() return squadSubConflict(info, GetSquadItemInfo(wornNow[1]), canDual) end)
            if okS and why then
                SetSquadEquip(mate.id, mate.mjob, 1, 0)
                say(player, string.format('%s took off the Sub piece (%s).', mate.name, why))
            end
        end
        -- (2026-11-27) Auto-equip stays on: the slot chosen by hand is locked, so auto-equip keeps this piece there
        if player:getCharVar('SQUAD_AUTOEQUIP') == 1 and not squadGearLocked(player, mate.id, mate.mjob, slotIndex) then
            squadGearLockSet(player, mate.id, mate.mjob, slotIndex, true)
            say(player, string.format('Auto-equip stays on; %s is now locked, so it keeps this piece (!squad gearlock %d %s off to let auto-equip choose it again).',
                equipSlotNames[slotIndex], mate.slot, equipSlotNames[slotIndex]))
        end
        return
    elseif action == 'gearlock' or action == 'glock' then
        -- (2026-11-27) !squad gearlock <slot> [<equip slot> | all] [on | off]: the slots auto-equip leaves alone, for the
        -- mate's main job. With no equip slot: which are locked. With no on / off: switches it.
        local which, onOff = string.lower(arg2 or ''), string.lower(arg3 or '')
        local job = mate.mjob
        if which == '' then
            local names = {}
            for s = 0, 15 do
                if squadGearLocked(player, mate.id, job, s) then names[#names + 1] = equipSlotNames[s] end
            end

            say(player, string.format('%s (%s) - gear locked: %s. !squad gearlock <slot> <equip slot | all> [on | off]', mate.name,
                jobNames[job] or '???', #names > 0 and table.concat(names, ' ') or 'none'))
            return
        end

        local slots = {}
        if which == 'all' then
            for s = 0, 15 do slots[#slots + 1] = s end
        elseif equipSlots[which] ~= nil then
            slots[1] = equipSlots[which]
        else
            say(player, 'Which slot? head body hands legs feet main sub range ammo neck waist ear1 ear2 ring1 ring2 back, or all')
            return
        end

        local on
        if onOff == 'on' or onOff == '1' then
            on = true
        elseif onOff == 'off' or onOff == '0' then
            on = false
        else
            on = not squadGearLocked(player, mate.id, job, slots[1])
        end

        for _, s in ipairs(slots) do
            squadGearLockSet(player, mate.id, job, s, on)
        end

        say(player, string.format('%s (%s): %s %s. %s', mate.name, jobNames[job] or '???', which == 'all' and 'every slot' or equipSlotNames[slots[1]],
            on and 'locked' or 'unlocked', on and 'Auto-equip leaves it as it is.' or 'Auto-equip chooses it again.'))
        return
    elseif action == 'weapon' or action == 'wtype' then
        -- (2026-11-27) !squad weapon <slot> main <type> | sub <type>: the kind of weapon auto-equip uses (for the main job).
        -- Choosing one unlocks that slot (a gear lock would keep one piece), and with Auto-equip on it is put on now.
        local which, word = string.lower(arg2 or ''), string.lower(arg3 or ''):gsub('[%s_%-]', '')
        local job = mate.mjob
        local wm, wsub = squadWeaponType(player, mate.id, job)
        if which ~= 'main' and which ~= 'sub' then
            say(player, string.format('%s (%s) - Main: %s, Sub: %s. !squad weapon <slot> main any|h2h|dagger|sword|greatsword|axe|greataxe|scythe|polearm|katana|greatkatana|club|staff   |   sub any|shield|grip|empty|dagger|sword|axe|katana|club',
                mate.name, jobNames[job] or '???', SQUAD_WTYPE_NAME[wm] or 'any weapon', squadSubTypeName(wsub)))
            return
        end

        local code = (which == 'main' and SQUAD_WTYPE_MAIN or SQUAD_WTYPE_SUB)[word]
        if code == nil then
            say(player, which == 'main' and 'Main: any h2h dagger sword greatsword axe greataxe scythe polearm katana greatkatana club staff'
                or 'Sub: any shield grip empty dagger sword axe katana club (a second weapon needs Dual Wield)')
            return
        end

        local slotIndex = which == 'main' and 0 or 1
        squadWeaponTypeSet(player, mate.id, job, which, code)
        squadGearLockSet(player, mate.id, job, slotIndex, false)
        local what = which == 'main' and (code == 0 and 'any weapon' or ('the best ' .. SQUAD_WTYPE_NAME[code])) or (code == 0 and 'the usual choice' or squadSubTypeName(code))
        if player:getCharVar('SQUAD_AUTOEQUIP') == 1 then
            local okA, errA = pcall(squadAutoEquip, player, mate)
            if not okA then say(player, '(Auto-equip failed: ' .. tostring(errA) .. ')') end   -- (2026-11-28: was silent)
            local worn = mate.equip[job] or {}
            local id = worn[slotIndex]
            local info = id and GetSquadItemInfo(id) or nil
            say(player, string.format('%s (%s) %s: %s. Now: %s. Apply now (or dismiss and call) to see it.', mate.name, jobNames[job] or '???',
                which == 'main' and 'Main' or 'Sub', what, (info and info.valid) and info.name or 'nothing'))
            if which == 'main' and code > 0 and (info == nil or not info.valid or (info.skill or 0) ~= code) then
                say(player, string.format('(No %s that %s can wear has been given to the squad yet: Main stays as it is.)', SQUAD_WTYPE_NAME[code], mate.name))
            end
            -- (2026-11-28) a second weapon for Sub that was not put on: say why (it used to just fall back to a shield)
            if which == 'sub' and code > 10 then
                local m1, s1, sl1 = levelsFor(mate, nil, player)
                local okW, why = pcall(squadSubWhy, { job, m1, s1, sl1, names = jobNames }, worn, code, squadGearLocks(player, mate.id, job))
                if okW and why then
                    say(player, string.format('(%s: Sub is not %s: %s.)', mate.name, squadSubTypeName(code), why))
                elseif not okW then
                    say(player, '(Sub check failed: ' .. tostring(why) .. ')')
                end
            end
        else
            say(player, string.format('%s (%s) %s: %s. It is used when Auto-equip is on (or with !squad autoequip now %d).', mate.name,
                jobNames[job] or '???', which == 'main' and 'Main' or 'Sub', what, mate.slot))
        end
        return
    elseif action == 'lockstyle' or action == 'ls' then
        -- !squad lockstyle <slot> <item> [equip slot] | set | off [equip slot]
        local what = string.lower(arg2 or '')
        if what == '' then
            local locked, any = squadLockstyleGet(player, mate.id)
            say(player, string.format('%s - lockstyle:%s', mate.name, any and '' or ' off (shows the gear it wears)'))
            for slot, itemId in pairs(locked) do
                local info = GetSquadItemInfo(itemId)
                say(player, string.format('  %s: %s', equipSlotNames[slot], info.valid and info.name or tostring(itemId)))
            end
            say(player, 'Use: !squad lockstyle <slot> <item> [slot] | set | off [slot]')
            return
        elseif what == 'off' or what == 'clear' then
            local slotIndex = arg3 and equipSlots[string.lower(arg3)]
            if slotIndex ~= nil then
                squadLockstyleSet(player, mate.id, slotIndex, 0)
                say(player, string.format('%s shows its own %s gear again. Dismiss and call them again to apply.', mate.name, equipSlotNames[slotIndex]))
            else
                squadLockstyleClear(player, mate.id)
                say(player, string.format('Lockstyle off: %s shows the gear it wears. Dismiss and call them again to apply.', mate.name))
            end
            return
        elseif what == 'set' then
            -- lock the look it has right now (its current job's gear)
            squadLockstyleClear(player, mate.id)
            local n = 0
            for slot, itemId in pairs(mate.equip[mate.mjob] or {}) do
                if SQUAD_LS_SLOTS[slot] and itemId ~= 0 then -- (the starter mark is slot 255, not a lockstyle slot)
                    squadLockstyleSet(player, mate.id, slot, itemId)
                    n = n + 1
                end
            end
            say(player, string.format('%s keeps this look (%d pieces) whatever it wears from now on. Dismiss and call them again to apply.', mate.name, n))
            return
        end

        -- !squad lockstyle <slot> <item name or id, any number of words> [equip slot]
        local itemId, _, notFound, itemText, slotWord = squadFindItem(player, { arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9 }, 'wear', true, true)
        local info = itemId ~= 0 and GetSquadItemInfo(itemId) or { valid = false }
        if not info.valid then
            say(player, notFound or 'Item not found, or not something you can wear. Use the item name (like leather_vest) or its id.')
            return
        end

        if xi.squad.bagGear and xi.squad.bagGear.on(player) then
            -- (2026-12-03, step 2, D19) level 3: a look must lie in the mate's own bag too
            local okS, whyS = xi.squad.bagGear.canShow(player, mate, itemId, info.name)
            if not okS then
                say(player, whyS)
                return
            end
        elseif REQUIRE_UNLOCK and not GetSquadUnlocks(charId)[itemId] and not squadAllGearAllows(player, itemId) then
            say(player, squadNotGivenWhy(info, itemText))
            return
        end

        if not squadRaceFits(info, mate.race) then -- (2026-11-30) as in the game: no lockstyle with another race's gear
            say(player, string.format('%s cannot show that: %s.', mate.name, squadRaceWhy(info)))
            return
        end

        local slotIndex = slotWord and equipSlots[string.lower(slotWord)] or nil
        if slotIndex == nil then
            for s2 = 0, 8 do
                if SQUAD_LS_SLOTS[s2] and hasBit(info.slot, s2) then
                    slotIndex = s2
                    break
                end
            end
        end

        if slotIndex == nil or not SQUAD_LS_SLOTS[slotIndex] or not hasBit(info.slot, slotIndex) then
            say(player, string.format('%s does not show in that slot (lockstyle covers main, sub, range, head, body, hands, legs, feet).', info.name))
            return
        end

        squadLockstyleSet(player, mate.id, slotIndex, itemId)
        say(player, string.format('%s now looks like it wears %s (%s). Dismiss and call them again to apply.', mate.name, info.name, equipSlotNames[slotIndex]))
        return
    elseif action == 'unequip' then
        local which = string.lower(arg2 or '')
        -- (2026-11-27) Auto-equip stays on: a slot emptied by hand is locked, so auto-equip leaves it empty
        local autoOn = player:getCharVar('SQUAD_AUTOEQUIP') == 1
        if which == 'all' then
            for s = 0, 15 do
                SetSquadEquip(mate.id, mate.mjob, s, 0)
                if autoOn then
                    squadGearLockSet(player, mate.id, mate.mjob, s, true)
                end
            end

            say(player, string.format('%s took off everything (%s gear).%s', mate.name, jobNames[mate.mjob],
                autoOn and string.format(' Auto-equip stays on, and every slot is locked empty (!squad gearlock %d all off to let it choose again).', mate.slot) or ''))
            return
        end

        local slotIndex = equipSlots[which]
        if slotIndex == nil then
            say(player, 'Which slot? head body hands legs feet main sub range ammo neck waist ear1 ear2 ring1 ring2 back, or all')
            return
        end

        if autoOn and not squadGearLocked(player, mate.id, mate.mjob, slotIndex) then
            squadGearLockSet(player, mate.id, mate.mjob, slotIndex, true)
            say(player, string.format('Auto-equip stays on; %s is now locked, so it stays empty.', equipSlotNames[slotIndex]))
        end

        SetSquadEquip(mate.id, mate.mjob, slotIndex, 0)
        say(player, string.format('%s took off the %s item. Dismiss and call them again to apply.', mate.name, equipSlotNames[slotIndex]))
        return
    elseif action == 'gear' then
        local worn = mate.equip[mate.mjob] or {}
        say(player, string.format('%s - %s gear:', mate.name, jobNames[mate.mjob]))

        local any = false
        for s = 0, 15 do
            if worn[s] ~= nil then
                local info = GetSquadItemInfo(worn[s])
                say(player, string.format('  %s: %s', equipSlotNames[s], info.valid and info.name or tostring(worn[s])))
                any = true
            end
        end

        if not any then
            say(player, '  (nothing equipped)')
        end

        return
    elseif action == 'delete' then
        -- (2026-12-03) squad bags: a mate with anything in its bag is not deleted (the items would be left with no owner)
        local bagBlock = xi.squad.bags and xi.squad.bags.deleteBlock(player, mate)
        if bagBlock then
            say(player, bagBlock)
            return
        end

        player:setCharVar('SQUAD_LOOK_' .. mate.id, 0)
        squadLockstyleClear(player, mate.id)
        for job = 1, 22 do
            player:setCharVar(string.format('SQUAD_GLOCK_%d_%d', mate.id, job), 0)
            player:setCharVar(string.format('SQUAD_WMAIN_%d_%d', mate.id, job), 0)
            player:setCharVar(string.format('SQUAD_WSUB_%d_%d', mate.id, job), 0)
        end
        player:setCharVar('SQUAD_SIZE_' .. mate.id, 0)
        player:setCharVar('SQUAD_WSTP_' .. mate.id, 0)
        player:setCharVar('SQUAD_WS_' .. mate.id, 0)
        player:setCharVar('SQUAD_RANGE_' .. mate.id, 0)
        player:setCharVar('SQUAD_POS_' .. mate.id, 0)
        player:setCharVar('SQUAD_DELAY_' .. mate.id, 0)
        player:setCharVar('SQUAD_DELAYSET_' .. mate.id, 0)
        -- (2026-11-27) and the rest of what is kept per mate: rest in fights, role and mode, the switches, the call timer
        player:setCharVar('SQUAD_RESTFIGHT_' .. mate.id, 0)
        player:setCharVar('SQUAD_AI_' .. mate.id, 0)
        player:setCharVar('SQUAD_SW_' .. mate.id, 0)
        player:setCharVar('SQUAD_CALLED_' .. mate.id, 0)
        player:setCharVar('SQUAD_CIPHER_' .. mate.id, 0) -- (2026-12-03) its Cipher look (squad_ciphers.lua)
        pcall(function() require('modules/custom/lua/squad_jobs').clearJobSettings(player, mate.id) end) -- (2026-11-29) per job
        squadBlueSetPut(player, mate.id, nil)
        chatSend('DELETE', mate.name)
        DeleteSquadMate(charId, mate.slot)
        say(player, string.format('Deleted %s.', mate.name))
        return
    elseif action == 'levels' then
        say(player, string.format('%s - job levels (unlisted jobs are level 1):', mate.name))
        for id = 1, 18 do
            local info = mate.jobs[id]
            if info ~= nil then
                say(player, string.format('  %s %d  (%d exp)', jobNames[id], info.level, info.exp))
            end
        end

        return
    elseif action == 'setlevel' then
        if player:getGMLevel() == 0 then
            say(player, 'Squad mates level up by fighting with you, like any character.')
            return
        end

        local job = parseJob(arg2)
        local level = tonumber(arg3)
        if job == nil or level == nil then
            say(player, '!squad setlevel <slot> <job> <level>')
            return
        elseif not jobUnlocked(player, job) then
            say(player, lockedMessage(player, job))
            return
        end

        SetSquadJob(mate.id, job, clampLevel(level), 0)
        chatSend('UPDATE', mate.name, 'level', clampLevel(level))
        say(player, string.format('%s: %s is now level %d.', mate.name, jobNames[job], clampLevel(level)))
        return
    elseif action == 'job' then
        local job = parseJob(arg2)
        if job == nil then
            say(player, 'Unknown job. Jobs: ' .. jobList)
            return
        elseif not jobUnlocked(player, job, mate) and job ~= mate.mjob and job ~= mate.sjob then
            say(player, lockedMessage(player, job))
            return
        elseif xi.hardcore ~= nil and xi.hardcore.randomSquadJobAllowed ~= nil and not xi.hardcore.randomSquadJobAllowed(player, mate, job) then
            say(player, string.format('%s can only be the jobs fate gave them (random squad is on).', mate.name))
            return
        end

        -- (role clarity) the Role is kept per mate across jobs: say so once, here, when the main job really changes
        -- (squad_jobs.lua J.roleKeptHint; nothing is changed by it)
        -- (2026-11-29) Role, mode, party role, range and position are kept per main job: the new job's saved ones are loaded
        -- (squad_jobs.lua J.swapJobSettings); a job without saved ones keeps the mate's, and the hint says so
        local okKept, kept = pcall(function()
            local Jobs = require('modules/custom/lua/squad_jobs')
            if Jobs.swapJobSettings and Jobs.swapJobSettings(player, mate.id, mate.mjob, job) then
                return string.format('Squad: %s changed to %s. Its %s settings restored.', mate.name, jobNames[job], jobNames[job])
            end

            return Jobs.roleKeptHint(mate, (decodeBehavior(player:getCharVar('SQUAD_AI_' .. mate.id))), mate.mjob, job, jobNames[job])
        end)
        mate.mjob = job
        if mate.sjob == job then
            mate.sjob = 0
        end
        chatSend('UPDATE', mate.name, 'job', jobNames[job])
        if okKept and kept then
            say(player, kept)
        end
    elseif action == 'sub' then
        if arg2 ~= nil and string.lower(arg2) == 'none' then
            mate.sjob = 0
        else
            local job = parseJob(arg2)
            if job == nil or job == mate.mjob then
                say(player, 'Pick a different job than the main job, or "none".')
                return
            elseif not jobUnlocked(player, job, mate) and job ~= mate.sjob then
                say(player, lockedMessage(player, job))
                return
            elseif xi.hardcore ~= nil and xi.hardcore.randomSquadJobAllowed ~= nil and not xi.hardcore.randomSquadJobAllowed(player, mate, job) then
                say(player, string.format('%s can only use the jobs fate gave them (random squad is on).', mate.name))
                return
            end

            mate.sjob = job
        end
    elseif action == 'look' then
        local race = raceIds[string.lower(arg2 or '')]
        local face = tonumber(arg3)
        if race == nil or face == nil or face < 1 or face > 16 then
            say(player, '!squad look <slot> <race> <face 1-16>   races: humem humef elvm elvf tarum taruf mithra galka')
            return
        end

        -- A look is picked once (in game or in the launcher, which sets the same var); a GM may still change it
        local lookVar = 'SQUAD_LOOK_' .. mate.id
        if player:getCharVar(lookVar) == 1 and player:getGMLevel() == 0 then
            say(player, string.format('%s\'s look is already set for good.', mate.name))
            return
        end

        mate.race = race
        mate.face = math.floor(face) - 1
        player:setCharVar(lookVar, 1)
        say(player, string.format('%s\'s look is now set for good.', mate.name))
        chatSend('UPDATE', mate.name, 'race', race)
    elseif action == 'blu' then
        -- A Blue Mage's set blue magic: !squad blu <slot> [set | unset <spell>] | auto (the Squad window does the same)
        local sub, what = string.lower(arg2 or ''), string.lower(table.concat({ arg3 or '', arg4 or '' }, ' '))
        local st = squadBlueState(player, mate)
        if st == nil or st.slots == 0 then
            say(player, string.format('%s needs to be out, on Blue Mage (main or sub job), to set blue magic.', mate.name))
            return
        end

        local function find(text)
            local key = text:gsub('[%s_\'%-]', '')
            for _, k in ipairs(st.known) do
                if tostring(k.spell) == key or string.lower(k.name):gsub('[%s_\'%-]', '') == key then
                    return k
                end
            end

            return nil
        end

        local buildName = string.lower(arg3 or '')
        if sub == 'auto' then
            squadBlueSetPut(player, mate.id, nil)
            say(player, string.format('%s picks their own blue magic again. Dismiss and call them again to apply it.', mate.name))
        elseif sub == 'clear' then
            -- (2026-11-25) your own set with nothing in it, to build one from a clean slate
            squadBlueSetPut(player, mate.id, {})
            say(player, string.format('%s\'s set is empty now (your own set). !squad blu %d set <spell> adds spells, or load <build>. Dismiss and call them again to apply it.',
                mate.name, mate.slot))
        elseif sub == 'save' then
            -- (2026-11-25) save the set as a named build: your own set as you made it, or what the automatic set holds now
            local ids = SQUAD_BLUX.current(player, mate, st)
            local ok, why = SQUAD_BLUX.save(player, buildName, ids)
            if ok then
                say(player, string.format('Saved build "%s" (%d spells). !squad blu <slot> load %s puts it on a Blue Mage mate.', buildName, #ids, buildName))
            elseif why == 'name' then
                say(player, string.format('!squad blu %d save <name>: a name of 1-%d letters or digits (a-z, 0-9).', mate.slot, SQUAD_BLUX.MAX_NAME))
            elseif why == 'empty' then
                say(player, string.format('%s has nothing set to save.', mate.name))
            else
                say(player, string.format('You have %d builds saved already. !squad blu %d delete <name> makes room.', SQUAD_BLUX.MAX_BUILDS, mate.slot))
            end
        elseif sub == 'load' and buildName ~= '' then
            -- (2026-11-25) a saved build as this mate's own set, fitted to what it knows and to its slots and points now
            local b = SQUAD_BLUX.find(player, buildName)
            if b == nil then
                say(player, string.format('No build named "%s". !squad blu %d builds lists them.', buildName, mate.slot))
            else
                local kept, skipped, used = SQUAD_BLUX.fit(st, b.ids)
                squadBlueSetPut(player, mate.id, kept)
                say(player, string.format('%s loads "%s": %d spells, %d/%d slots, %d/%d points. Dismiss and call them again to apply it.',
                    mate.name, buildName, #kept, #kept, st.slots, used, st.points))
                if #skipped > 0 then
                    say(player, 'Left out: ' .. table.concat(skipped, ', '))
                end
            end
        elseif sub == 'delete' then
            if SQUAD_BLUX.delete(player, buildName) then
                say(player, string.format('Deleted build "%s".', buildName))
            else
                say(player, string.format('No build named "%s". !squad blu %d builds lists them.', buildName, mate.slot))
            end
        elseif sub == 'builds' or sub == 'load' then
            local builds = SQUAD_BLUX.list(player)
            if #builds == 0 then
                say(player, string.format('No saved builds. !squad blu %d save <name> saves %s\'s set.', mate.slot, mate.name))
            else
                for _, b in ipairs(builds) do
                    local names = {}
                    for _, id in ipairs(b.ids) do
                        names[#names + 1] = SQUAD_BLUX.spellName(id)
                    end
                    say(player, string.format('%s (%d): %s', b.name, #b.ids, table.concat(names, ', ')))
                end
                say(player, string.format('!squad blu %d load <name> | save <name> | delete <name>', mate.slot))
            end
        elseif sub == 'set' or sub == 'unset' then
            local k = find(what)
            if k == nil then
                say(player, string.format('%s doesn\'t know "%s" (or isn\'t high enough for it). !squad blu %d lists what they know.', mate.name, what, mate.slot))
                return
            end

            -- (from automatic: start from what is set now; 2026-11-25: "automatic" is what is STORED, not what the mate had at
            -- its last call, so several set / unset / clear before a re-call build on one another)
            local list = SQUAD_BLUX.current(player, mate, st)
            local copy, has = {}, false
            for _, id in ipairs(list) do
                if id == k.spell then
                    has = true
                    if sub == 'set' then
                        copy[#copy + 1] = id
                    end
                else
                    copy[#copy + 1] = id
                end
            end

            if sub == 'set' and not has then
                local used = 0
                for _, kk in ipairs(st.known) do
                    for _, id in ipairs(copy) do
                        if kk.spell == id then
                            used = used + kk.points
                        end
                    end
                end

                if #copy >= st.slots or used + k.points > st.points then
                    say(player, string.format('No room for %s: %d/%d slots, %d/%d points. Unset something first.', k.name, #copy, st.slots, used, st.points))
                    return
                end

                copy[#copy + 1] = k.spell
            end

            squadBlueSetPut(player, mate.id, copy)
            say(player, string.format('%s %s %s (your own set now; !squad blu %d auto to let them choose). Dismiss and call them again to apply it.',
                mate.name, sub == 'set' and 'sets' or 'unsets', k.name, mate.slot))
        else
            -- the list, also for the Squad window: blu|slot|slots|points|used|auto, blus|slot|id|name|level|points|set, blue|slot
            say(player, string.format('squadpanel:blu|%d|%d|%d|%d|%d', mate.slot, st.slots, st.points, st.used, st.auto and 1 or 0))
            for _, k in ipairs(st.known) do
                say(player, string.format('squadpanel:blus|%d|%d|%s|%d|%d|%d', mate.slot, k.spell, string.gsub(k.name, ' ', '_'), k.level, k.points, k.set and 1 or 0))
            end

            say(player, 'squadpanel:blue|' .. mate.slot)
            local names = {}
            for _, k in ipairs(st.known) do
                if k.set then
                    names[#names + 1] = k.name
                end
            end

            say(player, string.format('%s (%s): %d/%d slots, %d/%d points. Set: %s', mate.name, st.auto and 'automatic' or 'your set',
                #st.set, st.slots, st.used, st.points, #names > 0 and table.concat(names, ', ') or 'nothing'))
            say(player, string.format('!squad blu %d set <spell> | unset <spell> | clear | auto | save <name> | load <name> | builds', mate.slot))
        end

        return
    elseif action == 'delay' then
        -- Seconds this mate waits after you engage before joining (trust_controller.cpp reads local var SQUAD_ENGAGE_DELAY, ms)
        local secs = tonumber(arg2 or '')
        if secs == nil or secs < 0 or secs > 10 then
            say(player, string.format('!squad delay <slot> <0-10>   - seconds %s waits before joining a fight. Now: %d%s', mate.name,
                SQUAD_DELAY.secs(player, mate.id, mate.mjob),
                SQUAD_DELAY.chosen(player, mate.id) and '' or ' (job default)'))
            return
        end

        secs = math.floor(secs)
        player:setCharVar('SQUAD_DELAY_' .. mate.id, secs)
        player:setCharVar('SQUAD_DELAYSET_' .. mate.id, 1)
        say(player, string.format('%s %s. Dismiss and call them again to apply it.', mate.name,
            secs == 0 and 'joins fights right away' or ('waits ' .. secs .. (secs == 1 and ' second' or ' seconds') .. ' before joining a fight')))
        return
    elseif action == 'range' then
        -- How far this mate stands from the monster: !squad range <slot> melee | close | near | mid | long | far | auto (auto = its
        -- job's own). (2026-11-30, owner: more steps) the stored numbers keep their meaning (1 melee, 2 mid, 3 far); close 4,
        -- near 5 and long 6 are new (SQUAD_RANGE_SPEC, cap range7)
        local choice = SQUAD_RANGE_SPEC.byName[string.lower(arg2 or '')]
        if choice == nil then
            say(player, '!squad range <slot> melee | close | near | mid | long | far | auto   - how far this mate stands from the monster (6 / 10 / 15 / 18 / 20 yalms)')
            return
        end

        player:setCharVar('SQUAD_RANGE_' .. mate.id, choice)
        say(player, string.format('%s now fights %s. Dismiss and call them again to apply it.', mate.name, SQUAD_RANGE_SPEC.text[choice]))
        return
    elseif action == 'restfight' or action == 'rf' then
        -- (F18, 2026-11-27) Rest in fights: !squad restfight <slot> off | <10-90>. Below that MP % the mate may stay out of a
        -- fight and rest (nothing attacking it, at its camp spot or near you), first recovery after 20 s, then every 10 s.
        -- It is up again at the setting + 20 % (or full), when hit, when moved, when you go away, when the fight ends, or
        -- for one of its rules marked Wake to act. Stored as SQUAD_RESTFIGHT_<id> (0 = off, the default).
        local said = string.lower(arg2 or '')
        local n = tonumber(said)
        if said ~= 'off' and (n == nil or n < 10 or n > 90) then
            local now = player:getCharVar('SQUAD_RESTFIGHT_' .. mate.id)
            say(player, string.format('%s: rest in fights %s. !squad restfight <slot> off | <10-90>', mate.name,
                now > 0 and string.format('below %d%% MP', now) or 'off'))
            return
        end

        local value = said == 'off' and 0 or math.floor(n)
        player:setCharVar('SQUAD_RESTFIGHT_' .. mate.id, value)
        local live = summonedMate(player, mate.id)
        if live ~= nil then
            live:setLocalVar('SQUAD_RESTFIGHT', value)
            if value == 0 and SQUAD_F18 and SQUAD_F18.stop then
                SQUAD_F18.stop(live, 'turned off', false)
            end
        end

        say(player, value == 0 and string.format('%s fights through, as before (no resting in fights).', mate.name)
            or string.format('%s rests in fights below %d%% MP when nothing attacks it, and is back at %d%%.', mate.name, value,
                math.min(100, value + (SQUAD_F18 and SQUAD_F18.BAND or 20))))
        if rawget(_G, 'SquadFoesOn') == nil then
            say(player, '(This map server cannot keep a resting mate out of the fight yet: the choice is kept for when it can.)')
        end
        return
    elseif action == 'position' or action == 'pos' then
        -- (2026-11-25) Where this mate stands in a fight: !squad position <slot> normal | behind | ta
        --   behind: on the monster's back side (melee next to it, casters at their distance; several share an arc)
        --   ta:     right behind the monster, turned towards you (at most 60 degrees from straight behind), so a Thief (you)
        --           anywhere behind it has a party member in line for Trick Attack; one mate takes that spot, others with
        --           "ta" stand behind
        -- Stored as SQUAD_POS_<id> (0 normal, 1 behind, 2 ta) and given to the mate as its local var SQUAD_POSITION when it
        -- is called; a mate that is out takes it at once. The trust controller places it (squad_position.h).
        --   withyou: (2026-12-03, Discord Phenomffxi) next to you in a fight, not by the monster (Fafnir's breath, spike fields)
        local choices = { normal = 0, behind = 1, back = 1, ta = 2, partner = 2, withyou = 3, you = 3, me = 3 }
        local words   = { [0] = 'normal', 'behind', 'ta', 'withyou' }
        local said    = string.lower(arg2 or '')
        local choice  = choices[said]
        if choice == 3 and rawget(_G, 'SquadHealerEngine') == nil then
            say(player, 'With you needs the updated map server.')
            return
        end
        if choice == nil then
            say(player, string.format('%s: position %s. !squad position <slot> normal | behind | ta | withyou', mate.name,
                words[player:getCharVar('SQUAD_POS_' .. mate.id)] or 'normal'))
            -- (2026-11-25) what a mate that is out does right now (local vars SQUAD_POS_STATE / SQUAD_POS_ARC, set by the
            -- trust controller each fight tick; squad_position.h State)
            local liveNow = summonedMate(player, mate.id)
            if liveNow ~= nil and player:getCharVar('SQUAD_POS_' .. mate.id) ~= 0 then
                local st = liveNow:isEngaged() and liveNow:getLocalVar('SQUAD_POS_STATE') or 0
                local now = ({
                    [1] = string.format('in the arc behind the monster (spot %d)', liveNow:getLocalVar('SQUAD_POS_ARC')),
                    [2] = 'on the Trick Attack partner spot (right behind the monster, turned towards you)',
                    [3] = 'at its usual place: the monster is attacking it',
                    [4] = 'at its usual place: it is not fighting the monster your party fights here',
                    [5] = 'at its usual place: from behind the monster the tank would be out of a heal\'s reach',
                    [6] = 'placed by its Thief abilities right now (Sneak / Trick Attack)',
                    [7] = 'next to you',
                })[st] or 'not placed right now (not in a fight, or its job does not move in fights)'
                say(player, string.format('Now: %s.', now))
            end
            return
        end

        player:setCharVar('SQUAD_POS_' .. mate.id, choice)
        local live = summonedMate(player, mate.id)
        if live ~= nil then
            if live:getLocalVar('GAMBITS_OWNED') == 0 then -- GAMBITS_SEAM v1 (move gate)
                live:setLocalVar('SQUAD_POSITION', choice)
            end
        end
        say(player, string.format('%s %s.', mate.name, ({ [0] = 'stands where its job usually stands',
            'stands behind the monster in a fight', 'stands right behind the monster, on your side of it, in a fight (your Trick Attack partner: stand behind the monster)',
            'stays next to you in a fight, not by the monster (a melee mate only swings when the monster is in its reach from there)' })[choice]))
        if rawget(_G, 'SquadPositionEngine') == nil then
            say(player, '(This map server does not place mates by it yet: the choice is kept for when it does.)')
        end
        return
    elseif action == 'ws' then
        -- When this mate weapon skills, and which one: !squad ws <slot> chain | <TP 1000-3000> [weapon_skill | best]
        local when = string.lower(arg2 or '')
        local tp = tonumber(when)
        if when ~= 'chain' and (tp == nil or tp < 1000 or tp > 3000) then
            local nowTp, nowWs = player:getCharVar('SQUAD_WSTP_' .. mate.id), player:getCharVar('SQUAD_WS_' .. mate.id)
            say(player, '!squad ws <slot> chain | <TP 1000-3000> [weapon_skill | best]   e.g. !squad ws 1 1000 raging_axe')
            say(player, string.format('%s now: %s, %s.', mate.name, nowTp > 0 and ('at ' .. nowTp .. ' TP') or 'skillchains with the party',
                nowWs > 0 and wsName(nowWs) or 'its best weapon skill'))
            return
        end

        local wsId = 0
        local wanted = string.lower(arg3 or 'best')
        if wanted ~= 'best' then
            -- "Tachi:_Enpi", "ascetic's_fury" -> TACHI_ENPI, ASCETICS_FURY (the enum's spelling)
            local key = string.upper(wanted):gsub("'", ''):gsub('[^%w]+', '_'):gsub('^_+', ''):gsub('_+$', '')
            wsId = xi.weaponskill and xi.weaponskill[key] or nil
            if wsId == nil then
                say(player, string.format('No weapon skill called "%s" (use underscores for spaces, e.g. raging_axe).', arg3))
                return
            end
        end

        tp = when == 'chain' and 0 or math.floor(tp)
        player:setCharVar('SQUAD_WSTP_' .. mate.id, tp)
        player:setCharVar('SQUAD_WS_' .. mate.id, wsId)
        say(player, string.format('%s will use %s %s. Dismiss and call them again to apply it.', mate.name,
            wsId > 0 and wsName(wsId) or 'its best weapon skill',
            tp > 0 and ('at ' .. tp .. ' TP' .. (tp < 1500 and ' (as soon as it has 1000)' or '')) or 'to skillchain with the party'))
        -- (Gambits weapon skill settings) a Gambits setting for the mate's current job comes first: say so
        local okWs, wsSettings = pcall(require, 'modules/custom/lua/squad_ws')
        if okWs and type(wsSettings) == 'table' then
            local okNote, noteText = pcall(wsSettings.legacyNote, player,
                { id = mate.id, mjob = mate.mjob, name = mate.name, jobName = jobNames[mate.mjob] })
            if okNote and noteText then
                say(player, noteText)
            end
        end
        return
    elseif action == 'size' then
        -- Body size, like a player's at character creation. Picked once (part of the look); a GM may still change it.
        local sizes = { small = 1, s = 1, medium = 2, m = 2, large = 3, l = 3 }
        local size = sizes[string.lower(arg2 or '')]
        if size == nil then
            say(player, '!squad size <slot> small | medium | large   (once: the size is for good)')
            return
        end

        local sizeVar = 'SQUAD_SIZE_' .. mate.id
        if player:getCharVar(sizeVar) > 0 and player:getGMLevel() == 0 then
            say(player, string.format('%s\'s size is already set for good.', mate.name))
            return
        end

        player:setCharVar(sizeVar, size)
        say(player, string.format('%s is now %s, for good. Dismiss and call them again to see it.', mate.name, ({ 'small', 'medium', 'large' })[size]))
        return
    elseif action == 'rename' then
        if not validName(arg2) then
            say(player, 'Name must be 3-15 letters.')
            return
        end

        local oldName = mate.name
        mate.name = arg2
        chatSend('RENAME', oldName, arg2)
    else
        usage(player)
        return
    end

    save(player, mate)
end

-- Co-op: a visitor from a friend's world uses !squad for its own squad like anyone else, except that nothing it does
-- goes to this world's squad-chat sidecar (chatSend is silent while its command runs), and the two actions that are
-- about the sidecar are refused with a line (modules/custom/late/coop.lua: xi.coop.blockGuest).
do
    local run = commandObj.onTrigger
    commandObj.onTrigger = function(player, action, ...)
        if not xi.squad.visitor(player) then
            return run(player, action, ...)
        end

        if type(xi.coop.blockGuest) == 'function' and xi.coop.blockGuest(player, 'squad', action) then
            return
        end

        xi.squad.chatMuted = true
        local ok, err = pcall(run, player, action, ...)
        xi.squad.chatMuted = nil
        if not ok then
            error(err, 0)
        end
    end
end

xi.module.registerCommand('squad', commandObj)

-----------------------------------
-- !startergear: the basic level 1 gear for a job (the starter weapon and plain armor)
--   !startergear           you (for the job you are on now) and every one of your squad mates
--   !startergear me        only you
--   !startergear squad     only your squad
-- You get the items in your inventory. Squad mates have their gear saved for their job; it shows up the next time
-- you call them (dismiss and call them again if they are out already). Gear a mate already wears is never replaced.
-----------------------------------
local gearCommand = {}

gearCommand.cmdprops =
{
    permission = 0,
    parameters = 's',
}

local STARTER_SLOT_ORDER = { 0, 4, 5, 6, 7, 8, 10 } -- weapon, head, body, hands, legs, feet, waist (the Monk's White Belt)

local function itemLabel(itemId)
    local info = GetSquadItemInfo(itemId)
    return info.valid and prettyItem(info.name) or ('item ' .. tostring(itemId))
end

local function starterGearForPlayer(player)
    local gear = starterGearFor(player:getMainJob(), player:getMainLvl())
    local added, already = {}, 0

    for _, slot in ipairs(STARTER_SLOT_ORDER) do
        local itemId = gear[slot]
        if itemId ~= nil then
            if player:hasItem(itemId) then
                already = already + 1
            elseif player:getFreeSlotsCount() == 0 then
                say(player, 'Your inventory is full - make some room and use !startergear me again.')
                break
            elseif player:addItem(itemId, 1) then
                added[#added + 1] = itemLabel(itemId)
            end
        end
    end

    if #added == 0 and already == 0 then
        say(player, 'There is no basic level 1 gear for your current job in this game.')
    elseif #added == 0 then
        say(player, string.format('You: you already have all of your starter gear (%d pieces).', already))
    else
        say(player, 'You: added ' .. table.concat(added, ', ') .. (already > 0 and string.format(' (you already had %d more).', already) or '.'))
    end
end

local function starterGearForSquad(player)
    local squad = GetSquad(player:getID())
    if #squad == 0 then
        say(player, 'You have no squad mates yet. Try: !squad new Bob WAR')
        return
    end

    -- (2026-12-03, D21) level 3: nothing is free; each mate got its starter gear once, into its bag, at its first call
    if xi.squad.bagGear and xi.squad.bagGear.on(player) then
        say(player, 'Your mates wear only what is in their own bags. Each one got its starter gear once, in its bag, the first time it was called.')
        return
    end

    for _, mate in ipairs(squad) do
        mate.equip = mate.equip or {}
        local worn = mate.equip[mate.mjob] or {}
        mate.equip[mate.mjob] = worn

        local added = 0
        for slot, itemId in pairs(starterGearFor(mate.mjob, jobLevel(mate, mate.mjob))) do
            if worn[slot] == nil then
                SetSquadEquip(mate.id, mate.mjob, slot, itemId)
                UnlockSquadItem(player:getID(), itemId) -- basic gear is free for the whole squad
                worn[slot] = itemId
                added = added + 1
            end
        end

        SetSquadEquip(mate.id, mate.mjob, STARTER_MARK, 1)
        worn[STARTER_MARK] = 1

        if added > 0 then
            say(player, string.format('%s: %d starter piece(s) added.', mate.name, added))
        else
            say(player, string.format('%s: already has gear in every starter slot.', mate.name))
        end
    end

    if next(squad) ~= nil then
        say(player, 'Squad gear is saved. Dismiss and call your squad again to see it on them.')
    end
end

gearCommand.onTrigger = function(player, who)
    who = who and string.lower(who) or 'all'

    if who == 'me' then
        starterGearForPlayer(player)
    elseif who == 'squad' then
        starterGearForSquad(player)
    elseif who == 'all' then
        starterGearForPlayer(player)
        starterGearForSquad(player)
    else
        say(player, 'Use: !startergear   or   !startergear me   or   !startergear squad')
    end
end

xi.module.registerCommand('startergear', gearCommand)

-----------------------------------
-- Job behavior for squad mates
--
-- Squad mates spawn using a "template" trust, but the template scripts hand out abilities without checking level
-- (a normal Trust always matches your level). So for every squad mate we replace the template's spawn script with
-- level-aware behavior for the mate's main job, plus the sub job's abilities and spells at the sub level.
-- Spells are limited by level through the spell lists; job abilities are limited here, using the levels below.
-- Names are looked up when the server starts. Any ability or spell this server does not know is skipped and logged
-- as "[squad] unknown ...", so a wrong name never breaks a spawn.
-----------------------------------

-- The level job abilities are checked against: the main level for the main job, the sub level for the sub job
local profileLevel = 1

-- A gambit condition from a condition type and an optional argument (an effect name like 'HASTE', or a number)
local function cond(condition, arg)
    local value = 0
    if type(arg) == 'string' then
        value = xi.effect[arg]
        if value == nil then
            print(string.format('[squad] unknown effect %s - skipped', arg))
            return nil
        end
    elseif arg ~= nil then
        value = arg
    end

    return { condition, value }
end

-- Two conditions that must both be true
local function both(first, second)
    if first == nil or second == nil then
        return nil
    end

    return { first, second }
end

local function spell(name)
    local id = xi.magic.spell[name]
    if id == nil then
        print(string.format('[squad] unknown spell %s - skipped', name))
        return nil
    end

    return { ai.r.MA, ai.s.SPECIFIC, id }
end

local function family(name)
    local id = xi.magic.spellFamily[name]
    if id == nil then
        print(string.format('[squad] unknown spell family %s - skipped', name))
        return nil
    end

    return { ai.r.MA, ai.s.HIGHEST, id }
end

-----------------------------------
-- Roles and modes (v1.5)
--
-- Every gambit of a squad mate goes through addGambit below. The mate's ROLE decides which kinds of gambit it keeps, and its MODE
-- decides how early it heals and how much mana it holds back. "auto" and "balanced" change nothing at all.
--   tank     keeps Provoke, Sentinel, Holy Circle, Third Eye, Yonin, Flash and its own buffs. Heals only when someone is in real trouble.
--   damage   keeps attacks, nukes, ranged attacks and its own buffs. Heals only when someone is in real trouble.
--   healer   keeps cures, status removal and buffs for the party. Does not nuke, shoot or weaken the enemy.
--   support  keeps buffs, weakening spells, status removal and normal cures. Does not nuke.
--   aggressive heals earlier (+15% HP) and holds nothing back.   conserve heals later (-15% HP) and keeps 40% mana in reserve.
-- A role and a mode are stored on your character (SQUAD_AI_<mate id>), set with !squad role / !squad mode, and read when the mate is called.
-----------------------------------
local EMERGENCY_HP    = { tank = 40, damage = 30 }
local CONSERVE_MP     = 40
local MODE_HEAL_SHIFT = { aggressive = 15, conserve = -15 }

-- Which kind each spell, spell family and job ability is. Anything not listed counts as 'other' (spells) or 'meleeja' (abilities).
local CATEGORY_NAMES =
{
    family =
    {
        heal   = { 'CURE' },
        buff   = { 'HASTE', 'PHALANX', 'PROTECT', 'PROTECTRA', 'SHELL', 'SHELLRA', 'MARCH', 'VALOR_MINUET', 'UTSUSEMI' },
        debuff = { 'DIA', 'DISTRACT', 'HOJO', 'KURAYAMI', 'PARALYZE', 'SLOW' },
        nuke   = { 'BANISH' },
    },
    spell =
    {
        heal    = { 'CURE' },
        cleanse = { 'BLINDNA', 'CURSNA', 'ERASE', 'PARALYNA', 'POISONA', 'SILENA', 'STONA', 'VIRUNA' },
        buff    = { 'ENFIRE', 'REFRESH' },
        debuff  = { 'FLASH' },
        nuke    = { 'ASPIR', 'DRAIN', 'STONE' },
    },
    ja =
    {
        tankja  = { 'PROVOKE', 'SENTINEL', 'HOLY_CIRCLE', 'THIRD_EYE', 'YONIN' },
        utility = { 'CONVERT', 'CHAKRA' },
        -- (2026-11-23, krazy: a Corsair set to Support never rolled) a Phantom Roll is a buff for the party, not a melee
        -- move: every job ability that was not listed counted as "meleeja", which Support and Healer drop
        buff    = { 'PHANTOM_ROLL', 'CORSAIRS_ROLL', 'CHAOS_ROLL', 'HUNTERS_ROLL', 'FIGHTERS_ROLL', 'MONKS_ROLL', 'HEALERS_ROLL',
                    'WIZARDS_ROLL', 'WARLOCKS_ROLL', 'ROGUES_ROLL', 'GALLANTS_ROLL', 'BEAST_ROLL', 'CHORAL_ROLL', 'SAMURAI_ROLL',
                    'NINJA_ROLL', 'DRACHEN_ROLL', 'EVOKERS_ROLL', 'MAGUSS_ROLL', 'PUPPET_ROLL', 'DANCERS_ROLL', 'SCHOLARS_ROLL',
                    'BOLTERS_ROLL', 'CASTERS_ROLL', 'COURSERS_ROLL', 'BLITZERS_ROLL', 'TACTICIANS_ROLL', 'ALLIES_ROLL', 'MISERS_ROLL',
                    'COMPANIONS_ROLL', 'AVENGERS_ROLL', 'NATURALISTS_ROLL', 'RUNEISTS_ROLL' },
    },
}

-- What each role does with each kind: true keeps it, false drops it, 'emergency' keeps it but only for a badly hurt target, 'self' keeps it only on the mate itself
local ROLE_KEEPS =
{
    heal    = { tank = 'emergency', damage = 'emergency', healer = true,  support = true },
    cleanse = { tank = false,       damage = false,       healer = true,  support = true },
    buff    = { tank = 'self',      damage = 'self',      healer = true,  support = true },
    debuff  = { tank = true,        damage = true,        healer = false, support = true },
    nuke    = { tank = false,       damage = true,        healer = false, support = false },
    ranged  = { tank = false,       damage = true,        healer = false, support = true },
    tankja  = { tank = true,        damage = false,       healer = false, support = false },
    meleeja = { tank = true,        damage = true,        healer = false, support = false },
}

local categoryIds = nil

local function buildCategoryIds()
    categoryIds = { family = {}, spell = {}, ja = {} }
    local sources = { family = xi.magic.spellFamily, spell = xi.magic.spell, ja = xi.ja }
    for kind, byCategory in pairs(CATEGORY_NAMES) do
        for category, names in pairs(byCategory) do
            for _, name in ipairs(names) do
                local id = sources[kind][name]
                if id ~= nil then
                    categoryIds[kind][id] = category
                end
            end
        end
    end
end

-- The kind of a gambit, from its action
local function classify(action)
    if categoryIds == nil then
        buildCategoryIds()
    end

    local reaction, selector, id = action[1], action[2], action[3]
    if reaction == ai.r.JA then
        return categoryIds.ja[id] or 'meleeja'
    end

    if reaction == ai.r.RATTACK then
        return 'ranged'
    end

    if reaction == ai.r.MA then
        if selector == ai.s.MB_ELEMENT or (ai.s.BEST_AGAINST_TARGET ~= nil and selector == ai.s.BEST_AGAINST_TARGET)
            or (ai.s.BEST_AOE_WEAKNESS ~= nil and selector == ai.s.BEST_AOE_WEAKNESS) then
            return 'nuke'
        end

        if selector == ai.s.HIGHEST then
            if id == xi.magic.spellFamily.NONE then
                return 'nuke'
            end

            return categoryIds.family[id] or 'other'
        end

        return categoryIds.spell[id] or 'other'
    end

    return 'other'
end

-- A condition is { condition, value }, or a pair of those (see both). Changes the "HP below" threshold, wherever it is.
-- (F22, 2026-11-27) a list of conditions may hold up to four; every one is mapped (before: only the first two were kept)
local function mapHeal(condition, change)
    if type(condition[1]) == 'table' then
        local out = {}
        for i, part in ipairs(condition) do
            out[i] = mapHeal(part, change)
        end

        return out
    end

    if condition[1] == ai.c.HPP_LT then
        return { ai.c.HPP_LT, change(condition[2]) }
    end

    return condition
end

-- Adds "mana at least floor%" to a condition, or raises the one it already has. A list of other conditions is left alone.
local function withMpFloor(condition, floor)
    if type(condition[1]) == 'table' then
        local out, raised = {}, false
        for i, part in ipairs(condition) do
            if not raised and part[1] == ai.c.MPP_GTE then
                out[i], raised = { ai.c.MPP_GTE, math.max(part[2], floor) }, true
            else
                out[i] = part
            end
        end

        return out
    end

    if condition[1] == ai.c.MPP_GTE then
        return { ai.c.MPP_GTE, math.max(condition[2], floor) }
    end

    return { condition, { ai.c.MPP_GTE, floor } }
end

-- One gambit under a role and a mode. Returns keep (true/false) and the possibly changed condition.
local function behaviorFilter(role, mode, target, condition, action)
    local category = classify(action)
    local keeps = ROLE_KEEPS[category] and ROLE_KEEPS[category][role]
    if keeps == false then
        return false, condition
    end

    if keeps == 'self' and target ~= ai.t.SELF then
        return false, condition
    end

    if keeps == 'emergency' then
        local cap = EMERGENCY_HP[role]
        condition = mapHeal(condition, function(value)
            return math.min(value, cap)
        end)
    end

    if category == 'heal' then
        local shift = MODE_HEAL_SHIFT[mode]
        if shift ~= nil then
            condition = mapHeal(condition, function(value)
                return math.max(15, math.min(90, value + shift))
            end)
        end
    elseif mode == 'conserve' and action[1] == ai.r.MA and (category == 'buff' or category == 'debuff' or category == 'nuke' or category == 'cleanse') then
        -- (a job ability costs no mana: a Phantom Roll is never held back for it)
        condition = withMpFloor(condition, CONSERVE_MP)
    end

    return true, condition
end

-- Set while a mate's behavior is being built (see squadSpawn). Nil, or "auto" and "balanced", mean no change.
local activeBehavior = nil

-- Ditto for the on/off switches: nil means every kind of action is allowed.
local activeSwitches = nil

-- The switch that guards an action, or nil for actions no switch covers (weapon skills belong to the trust template, not to us).
local function switchForAction(action)
    local reaction = action[1]
    if reaction == ai.r.MA then
        return 'magic'
    elseif reaction == ai.r.JA or (ai.r.PACT ~= nil and reaction == ai.r.PACT) then
        return 'ja' -- (a Blood Pact counts as an ability)
    elseif reaction == ai.r.RATTACK then
        return 'ranged'
    end

    return nil
end

local function addGambit(mob, target, condition, action, retry)
    if condition == nil or action == nil then
        return
    end

    -- (Gambits v2 U13) a player's squad mate uses a job ability only as a player could: its main or sub job at the
    -- level, never a two-hour or main-job-only ability from the sub job, and a merit ability only with the merit unlocked
    -- by its owner. One rule for the built-in, launcher-edited and Rule Set rules (squad_ability_rules.lua). A bot's
    -- profile (xi.squad.profileFor: no player owner) is not checked here. Without the rules file: fail closed.
    if action[1] == ai.r.JA and action[2] == ai.s.SPECIFIC then
        local okAr, abilityRules = pcall(require, 'modules/custom/lua/squad_ability_rules')
        if okAr and type(abilityRules) == 'table' then
            if not abilityRules.allowGambit(mob, action[3]) then
                return
            end
        elseif type(mob:getMaster()) == 'userdata' or type(mob:getMaster()) == 'table' then
            return
        end
    end

    if activeSwitches ~= nil then
        local needed = switchForAction(action)
        if needed ~= nil and not hasBit(activeSwitches, SW_BIT[needed]) then
            return
        end
    end

    if activeBehavior ~= nil and (activeBehavior.role ~= 'auto' or activeBehavior.mode ~= 'balanced') then
        local keep, adjusted = behaviorFilter(activeBehavior.role, activeBehavior.mode, target, condition, action)
        if not keep then
            return
        end

        condition = adjusted
    end

    -- SQUAD_SEAM v2 begin sr_gambit
    if type(rawget(_G, 'SQUAD_PROFILE')) == 'table' and type(SQUAD_PROFILE.filter_rule) == 'function' then
        local okSr, keepSr, condSr = pcall(SQUAD_PROFILE.filter_rule, mob, target, condition, action)
        if okSr and keepSr == false then return end
        if okSr and condSr ~= nil then condition = condSr end
    end
    -- SQUAD_SEAM v2 end sr_gambit
    if retry ~= nil then
        mob:addGambit(target, condition, action, retry)
    else
        mob:addGambit(target, condition, action)
    end
end

-- Adds a job ability gambit if the mate's level for that job allows it
local function addJA(mob, minLevel, jaName, target, condition, arg)
    if profileLevel < minLevel then
        return
    end

    local jaId = xi.ja[jaName]
    if jaId == nil then
        print(string.format('[squad] unknown job ability %s - skipped', jaName))
        return
    end

    addGambit(mob, target, cond(condition, arg), { ai.r.JA, ai.s.SPECIFIC, jaId })
end

-- Each job has three parts: ja (job abilities), magic (spells), stance (stat tweaks and where it stands).
-- As a sub job only ja and magic are used, at the sub level.
local jobs = {}

-- Warrior: Provoke 5, Berserk 15, Warcry 35, Aggressor 45
jobs[jobIds.WAR] =
{
    ja = function(mob)
        -- (2026-12-02, Discord tealeah / Sinjuro: a THF/WAR provoked whenever the PLD held hate) Provoke only when this mate
        -- should hold hate: no tank in the party (PLD, RUN, NIN, or a member with the party role Tank), or it is the tank
        -- itself. Main or support WAR alike. (Dormant v0.4.1-0.4.3, when Self top-enmity conditions were always false.)
        if profileLevel >= 5 and xi.ja.PROVOKE ~= nil then
            local provoke = { ai.r.JA, ai.s.SPECIFIC, xi.ja.PROVOKE }
            addGambit(mob, ai.t.SELF, both(cond(ai.c.NOT_HAS_TOP_ENMITY, 0), cond(ai.c.NOT_PT_HAS_TANK, 0)), provoke)
            if ai.c.IN_ROLE_TANK ~= nil then
                addGambit(mob, ai.t.SELF, both(cond(ai.c.NOT_HAS_TOP_ENMITY, 0), cond(ai.c.IN_ROLE_TANK, 0)), provoke)
            end
        end
        addJA(mob, 15, 'BERSERK', ai.t.SELF, ai.c.NOT_STATUS, 'BERSERK')
        addJA(mob, 35, 'WARCRY', ai.t.SELF, ai.c.NOT_STATUS, 'WARCRY')
        addJA(mob, 45, 'AGGRESSOR', ai.t.SELF, ai.c.NOT_STATUS, 'AGGRESSOR')
    end,
}

-- Monk: Boost 5, Dodge 15, Focus 25, Chakra 35, Counterstance 45
jobs[jobIds.MNK] =
{
    ja = function(mob)
        addJA(mob, 5, 'BOOST', ai.t.SELF, ai.c.NOT_STATUS, 'BOOST')
        addJA(mob, 15, 'DODGE', ai.t.SELF, ai.c.ALWAYS, 0)
        addJA(mob, 25, 'FOCUS', ai.t.SELF, ai.c.ALWAYS, 0)
        addJA(mob, 35, 'CHAKRA', ai.t.SELF, ai.c.HPP_LT, 50)
        addJA(mob, 45, 'COUNTERSTANCE', ai.t.SELF, ai.c.HAS_TOP_ENMITY, 0)
    end,
}

-- White Mage: cures, status removal and buffs
jobs[jobIds.WHM] =
{
    magic = function(mob)
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 25), family('CURE'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'SLEEP_I'), spell('CURE'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'SLEEP_II'), spell('CURE'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 75), family('CURE'))
        -- (2026-11-29, Discord tealeah_: Protectra every fight, the others out of reach) out of combat only, when the squad
        -- gathers (the step-in waits for the others); with an older map server as before
        if ai.c.OUT_OF_COMBAT ~= nil and type(rawget(_G, 'SquadEcosystemEngine')) == 'function' then
            addGambit(mob, ai.t.PARTY, both(cond(ai.c.NOT_STATUS, 'PROTECT'), cond(ai.c.OUT_OF_COMBAT, 0)), family('PROTECTRA'))
            addGambit(mob, ai.t.PARTY, both(cond(ai.c.NOT_STATUS, 'SHELL'), cond(ai.c.OUT_OF_COMBAT, 0)), family('SHELLRA'))
        else
            addGambit(mob, ai.t.PARTY, cond(ai.c.NOT_STATUS, 'PROTECT'), family('PROTECTRA'))
            addGambit(mob, ai.t.PARTY, cond(ai.c.NOT_STATUS, 'SHELL'), family('SHELLRA'))
        end
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'POISON'), spell('POISONA'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'PARALYSIS'), spell('PARALYNA'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'BLINDNESS'), spell('BLINDNA'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'SILENCE'), spell('SILENA'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'PETRIFICATION'), spell('STONA'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'DISEASE'), spell('VIRUNA'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.STATUS, 'CURSE_I'), spell('CURSNA'))
        addGambit(mob, ai.t.SELF, (ai.c.ERASABLE ~= nil and cond(ai.c.ERASABLE, 0) or cond(ai.c.STATUS_FLAG, xi.effectFlag.ERASABLE)), spell('ERASE'))
        addGambit(mob, ai.t.PARTY, (ai.c.ERASABLE ~= nil and cond(ai.c.ERASABLE, 0) or cond(ai.c.STATUS_FLAG, xi.effectFlag.ERASABLE)), spell('ERASE'))
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'PARALYSIS'), family('PARALYZE'), 60)
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'SLOW'), family('SLOW'), 60)
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'FLASH'), spell('FLASH'), 60)
        -- Now and then, after everything above: Dia (never when the mob already has it) and Banish, keeping MP for cures
        addGambit(mob, ai.t.TARGET, both(cond(ai.c.MPP_GTE, 40), cond(ai.c.NOT_STATUS, 'DIA')), family('DIA'), 60)
        addGambit(mob, ai.t.TARGET, cond(ai.c.MPP_GTE, 50), family('BANISH'), 30)
    end,
    stance = function(mob)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.NO_MOVE)
    end,
}

-- Black Mage: magic bursts and the strongest nuke available. As a sub job it only nukes with plenty of MP left.
jobs[jobIds.BLM] =
{
    -- Elemental Seal 15: on a magic burst (the burst itself is the first magic rule)
    ja = function(mob)
        addJA(mob, 15, 'ELEMENTAL_SEAL', ai.t.SELF, ai.c.MB_AVAILABLE, 0)
    end,
    magic = function(mob, isSub)
        addGambit(mob, ai.t.TARGET, both(cond(ai.c.MPP_GTE, isSub and 60 or 0), cond(ai.c.MB_AVAILABLE, 0)), { ai.r.MA, ai.s.MB_ELEMENT, xi.magic.spellFamily.NONE })
        -- (2026-11-20, Altair: a level 12 BLM cast once a fight or not at all) the last number is the wait before this rule
        -- may fire again, and 60 seconds is longer than most fights. A Black Mage nukes every 12 seconds now, MP allowing;
        -- as a sub job it stays at 60.
        addGambit(mob, ai.t.TARGET, both(cond(ai.c.MPP_GTE, isSub and 60 or 0), cond(ai.c.NOT_SC_AVAILABLE, 0)), { ai.r.MA, ai.s.BEST_AGAINST_TARGET, 0 }, isSub and 60 or 12)
    end,
    stance = function(mob)
        local power = mob:getMainLvl() / 10
        mob:addMod(xi.mod.MATT, power)
        mob:addMod(xi.mod.MACC, power)
        mob:addMod(xi.mod.HASTE_MAGIC, 1000) -- 10% haste (magic)

        mob:setAutoAttackEnabled(false)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.NO_MOVE)
    end,
}

-- Red Mage: heals, buffs itself and you, and slows or weakens the enemy. Convert at 40.
jobs[jobIds.RDM] =
{
    ja = function(mob)
        addJA(mob, 40, 'CONVERT', ai.t.SELF, ai.c.MPP_LT, 25)
    end,
    magic = function(mob)
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 50), family('CURE'))
        -- 15s, not 60s: the retry timer is global across targets, so a full minute made him skip
        -- every new mob after the first Dia. The NOT_STATUS check still stops him recasting on one mob.
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'DIA'), family('DIA'), 15) -- Dia from level 1 (Dia II at 31)
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'HASTE'), family('HASTE'))
        addGambit(mob, ai.t.MASTER, cond(ai.c.NOT_STATUS, 'HASTE'), family('HASTE'))
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'REFRESH'), spell('REFRESH'))
        addGambit(mob, ai.t.MASTER, cond(ai.c.NOT_STATUS, 'REFRESH'), spell('REFRESH'))
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'PHALANX'), family('PHALANX'))
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'ENFIRE'), spell('ENFIRE'))
        -- (B7, 2026-11-27) no Distract: a Seekers of Adoulin spell (Hurami: era). The mate's spell list still knows it, since
        -- squad spell lists ignore the expansion switches (a separate issue); the default rules just never ask for it.
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'SLOW'), family('SLOW'), 60)
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'PARALYSIS'), family('PARALYZE'), 60)
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'PROTECT'), family('PROTECT'))
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'SHELL'), family('SHELL'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.NOT_STATUS, 'PROTECT'), family('PROTECT'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.NOT_STATUS, 'SHELL'), family('SHELL'))
        -- A skillchain just landed: magic burst it (with MP to spare for cures)
        -- (F22, 2026-11-27) the MP check reads the Red Mage's own MP: it read the enemy's (a monster without MP is 0%, so
        -- the burst never came). An older map server keeps the old rule.
        local selfMp = type(rawget(_G, 'SquadCondSubjectEngine')) == 'function' and ai.SUBJECT_STEP ~= nil
            and (ai.c.MPP_GTE + ai.SUBJECT_STEP * ai.subject.SELF) or ai.c.MPP_GTE
        addGambit(mob, ai.t.TARGET, both(cond(selfMp, 30), cond(ai.c.MB_AVAILABLE, 0)), { ai.r.MA, ai.s.MB_ELEMENT, xi.magic.spellFamily.NONE })
        -- Now and then, after everything above: the best elemental spell the mob is weakest to, keeping MP for the rest
        addGambit(mob, ai.t.TARGET, cond(ai.c.MPP_GTE, 50), { ai.r.MA, ai.s.BEST_AGAINST_TARGET, 0 }, 30)
    end,
    stance = function(mob)
        -- Red Mages fight up close and cast between swings. With the melee switch off (!squad sw / the panel),
        -- the melee-off rule below still sends him to casting range.
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MELEE)
    end,
}

-- Thief: Sneak Attack and Trick Attack are handled by squadThiefTick below (main THF or /THF), the rest is melee
jobs[jobIds.THF] = {}

-- Squad thieves (main or sub THF), every tick: Sneak Attack from behind the target, Trick Attack from behind
-- whoever the target is fighting. SQUAD_FLANK tells the trust controller where to stand (1 behind the target,
-- 2 behind the tank); it is cleared once the hit lands or the fight ends. (global: squad.lua is at the local limit)
function squadThiefTick(mob)
    local lvl = 0
    if mob:getMainJob() == jobIds.THF then
        lvl = mob:getMainLvl()
    elseif mob:getSubJob() == jobIds.THF then
        lvl = mob:getSubLvl()
    end

    local flank  = 0
    local target = mob:isEngaged() and mob:getTarget() or nil
    -- (job expansion) the mate's Rule Set uses Sneak/Trick Attack: it decides when; here only the position is kept
    if mob:getLocalVar('SQUAD_SATA_MANAGED') ~= 0 then
        local okJ, J = pcall(require, 'modules/custom/lua/squad_jobs')
        if okJ and type(J) == 'table' then
            flank = J.thiefManaged(mob, lvl, target, os.time())
            if mob:getLocalVar('SQUAD_FLANK') ~= flank then
                mob:setLocalVar('SQUAD_FLANK', flank)
            end

            return
        end
    end

    if lvl >= 15 and target ~= nil and target:isAlive() then
        local tank     = target:getTarget()
        local tanking  = tank ~= nil and tank:getID() == mob:getID() -- (the target faces us: no getting behind it)
        local otherTank = tank ~= nil and not tanking and tank:isAlive()
        local now      = os.time()
        local tryJA    = now - mob:getLocalVar('SQUAD_THF_T') >= 3

        -- (main.SQUAD_POSITION_FREE_ABILITIES) Sneak Attack works from any side and Trick Attack finds its receiver by role
        -- (battleutils.cpp): no flanking, used from melee reach whenever it is ready
        if (xi.settings and xi.settings.main and xi.settings.main.SQUAD_POSITION_FREE_ABILITIES) == 1 then
            -- (Trick Attack may follow while Sneak Attack is still on: both land on the next hit, SATA)
            local hasSA, hasTA = mob:hasStatusEffect(xi.effect.SNEAK_ATTACK), mob:hasStatusEffect(xi.effect.TRICK_ATTACK)
            if tryJA and mob:checkDistance(target) < 4 and not hasTA then
                if not hasSA and not mob:hasRecast(xi.recast.ABILITY, xi.jobAbility.SNEAK_ATTACK) then
                    mob:setLocalVar('SQUAD_THF_T', now)
                    SquadUseAbility(mob:getMaster(), mob, xi.jobAbility.SNEAK_ATTACK)
                elseif lvl >= 30 and tank ~= nil and not mob:hasRecast(xi.recast.ABILITY, xi.jobAbility.TRICK_ATTACK) then
                    mob:setLocalVar('SQUAD_THF_T', now)
                    SquadUseAbility(mob:getMaster(), mob, xi.jobAbility.TRICK_ATTACK)
                end
            end
        elseif mob:hasStatusEffect(xi.effect.SNEAK_ATTACK) then
            flank = tanking and 0 or 1
        elseif mob:hasStatusEffect(xi.effect.TRICK_ATTACK) then
            flank = (otherTank and mob:checkDistance(target) <= 4) and 2 or 0 -- (too far to swing from there: go in)
        elseif not tanking and not mob:hasRecast(xi.recast.ABILITY, xi.jobAbility.SNEAK_ATTACK) then -- Sneak Attack ready (trust recasts are kept by ability id)
            flank = 1
            if tryJA and mob:isBehind(target) and mob:checkDistance(target) < 4 then
                mob:setLocalVar('SQUAD_THF_T', now)
                SquadUseAbility(mob:getMaster(), mob, xi.jobAbility.SNEAK_ATTACK)
            end
        elseif lvl >= 30 and otherTank and not mob:hasRecast(xi.recast.ABILITY, xi.jobAbility.TRICK_ATTACK) then -- Trick Attack ready (trust recasts are kept by ability id)
            flank = 2
            if tryJA and mob:checkDistance(tank) < 2 and mob:checkDistance(target) <= 4 and target:checkDistance(tank) < target:checkDistance(mob) then
                mob:setLocalVar('SQUAD_THF_T', now)
                SquadUseAbility(mob:getMaster(), mob, xi.jobAbility.TRICK_ATTACK)
            end
        end
    end

    if mob:getLocalVar('SQUAD_FLANK') ~= flank then
        mob:setLocalVar('SQUAD_FLANK', flank)
    end
end

-- Paladin: Holy Circle 5, Sentinel 30; Flash and Cure come from the spell list
jobs[jobIds.PLD] =
{
    ja = function(mob)
        addJA(mob, 5, 'HOLY_CIRCLE', ai.t.SELF, ai.c.NOT_STATUS, 'HOLY_CIRCLE')
        addJA(mob, 30, 'SENTINEL', ai.t.SELF, ai.c.NOT_STATUS, 'SENTINEL')
    end,
    magic = function(mob)
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'FLASH'), spell('FLASH'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 75), family('CURE'))
    end,
}

-- Dark Knight: Arcane Circle 5, Last Resort 15, Souleater 30; Drain heals when hurt, Aspir restores MP
jobs[jobIds.DRK] =
{
    ja = function(mob)
        addJA(mob, 5, 'ARCANE_CIRCLE', ai.t.SELF, ai.c.NOT_STATUS, 'ARCANE_CIRCLE')
        addJA(mob, 15, 'LAST_RESORT', ai.t.SELF, ai.c.NOT_STATUS, 'LAST_RESORT')
        addJA(mob, 30, 'SOULEATER', ai.t.SELF, ai.c.NOT_STATUS, 'SOULEATER')
    end,
    magic = function(mob)
        addGambit(mob, ai.t.TRIGGER_SELF_ACTION_TARGET, cond(ai.c.HPP_LT, 75), spell('DRAIN'), 30)
        addGambit(mob, ai.t.TRIGGER_SELF_ACTION_TARGET, cond(ai.c.MPP_LT, 50), spell('ASPIR'), 60)
    end,
}

-- Beastmaster: Courier Carrie is called by the pet loop; charm and jug items are not supported yet.
-- Aamr is the BST trust template: its axe TP settings are reused, while the pet's own Jug_Crab skills are
-- enabled on the C++ side (see petutils::SpawnPet).
jobs[jobIds.BST] =
{
    ja = function(mob)
        mob:setTrustTPSkillSettings(ai.tp.ASAP, ai.s.HIGHEST, 1000)
    end,
}

-- Bard: Minuet and March for you and the party, ranged attacks from a distance
-- (2026-11-19, user) A bard picks its two songs for the party it plays in (looked at when it is called):
--   mostly casters: Mage's Ballad + Minuet; no healer: Knight's Minne + Army's Paeon; otherwise Minuet + March.
--   A song it doesn't know yet is skipped for the next one in the list (Minne 1, Minuet 3, Paeon 5, Ballad 25,
--   March 29). Era bards hold two songs. On the monster: Battlefield Elegy (39) then Foe Requiem (7).
--   Bots build their list without a party, so they get the Minuet + March list.
SQUAD_BRD_SONGS =
{
    caster   = { 'BALLAD', 'MINUET', 'PAEON', 'MINNE' },
    nohealer = { 'MINNE', 'PAEON', 'MINUET' },
    melee    = { 'MINUET', 'MARCH', 'PAEON', 'MINNE' },
}
SQUAD_BRD_SONG_INFO =
{
    MINNE  = { level = 1,  effect = 'MINNE',  family = 'KNIGHTS_MINNE' },
    MINUET = { level = 3,  effect = 'MINUET', family = 'VALOR_MINUET' },
    PAEON  = { level = 5,  effect = 'PAEON',  family = 'ARMYS_PAEON' },
    BALLAD = { level = 25, effect = 'BALLAD', family = 'MAGES_BALLAD' },
    MARCH  = { level = 29, effect = 'MARCH',  family = 'MARCH' },
}

function squadBardParty(mob)
    local ok, kind = pcall(function()
        local master = mob:getMaster()
        if type(master) ~= 'userdata' then
            return 'melee'
        end

        local casters, melee, healer, tank = 0, 0, false, false
        local members = master:getPartyWithTrusts() or {}
        for _, m in pairs(members) do
            if m:getID() ~= mob:getID() then
                local j = m:getMainJob()
                if j == 3 or j == 4 or j == 5 or j == 15 or j == 20 or j == 21 then
                    casters = casters + 1
                else
                    melee = melee + 1
                end
                healer = healer or j == 3 or j == 5 or j == 20
                tank = tank or j == 1 or j == 7 or j == 13
            end
        end

        if casters > 0 and casters >= melee then
            return 'caster'
        elseif not healer and tank then
            return 'nohealer'
        end

        return 'melee'
    end)
    return ok and kind or 'melee'
end

jobs[jobIds.BRD] =
{
    magic = function(mob)
        local picked = 0
        for _, name in ipairs(SQUAD_BRD_SONGS[squadBardParty(mob)]) do
            local song = SQUAD_BRD_SONG_INFO[name]
            if picked < 2 and profileLevel >= song.level then
                addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, song.effect), family(song.family))
                picked = picked + 1
            end
        end

        if profileLevel >= 39 then
            addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'ELEGY'), family('ELEGY'), 30)
        end
        if profileLevel >= 7 then
            addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'REQUIEM'), family('FOE_REQUIEM'), 30)
        end
        -- (2026-11-19, Yache, ticket kupo-4: with a bard out, monsters went unclaimed and stood still) the bard's
        -- "ranged attack every minute" is gone: its ranged slot holds an instrument, not a weapon. It was harmless
        -- until 0.1.46 made squad mates' ranged weapons real; from then on the bard really fired its flute.
    end,
    stance = function(mob)
        mob:setAutoAttackEnabled(false)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MID_RANGE)
    end,
}

-- Ranger: Sharpshot 20, fires often from a distance
jobs[jobIds.RNG] =
{
    ja = function(mob)
        addJA(mob, 20, 'SHARPSHOT', ai.t.SELF, ai.c.NOT_STATUS, 'SHARPSHOT')
        -- (2026-11-28, Discord: "a Ranger shoots every 10-12 s") 3 s: the shot's own delay paces it, as a player's /ra does
        addGambit(mob, ai.t.TARGET, cond(ai.c.ALWAYS, 0), { ai.r.RATTACK, 0, 0 }, 3)
    end,
    stance = function(mob)
        mob:setAutoAttackEnabled(false)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.LONG_RANGE)
    end,
}

-- Samurai: Third Eye 15, Hasso 25, Meditate 30
jobs[jobIds.SAM] =
{
    ja = function(mob)
        addJA(mob, 15, 'THIRD_EYE', ai.t.SELF, ai.c.HAS_TOP_ENMITY, 0)
        addJA(mob, 25, 'HASSO', ai.t.SELF, ai.c.NOT_STATUS, 'HASSO')
        addJA(mob, 30, 'MEDITATE', ai.t.SELF, ai.c.TP_LT, 1000)
    end,
}

-- Ninja: Yonin 40 when holding the enemy's attention; shadows, blind and slow from the spell list
jobs[jobIds.NIN] =
{
    ja = function(mob)
        addJA(mob, 40, 'YONIN', ai.t.SELF, ai.c.HAS_TOP_ENMITY, 0)
    end,
    magic = function(mob)
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'COPY_IMAGE'), family('UTSUSEMI'))
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'BLINDNESS'), family('KURAYAMI'), 30)
        addGambit(mob, ai.t.TARGET, cond(ai.c.NOT_STATUS, 'SLOW'), family('HOJO'), 30)
    end,
}

-- Dragoon: Jump 1, Ancient Circle 5 (against dragons), High Jump 35, Super Jump 50; the pet loop calls the wyvern.
-- Shikaree Z is the DRG trust template: its polearm TP settings and WHM-sub support spells are reused here.
jobs[jobIds.DRG] =
{
    ja = function(mob)
        addJA(mob, 5, 'ANCIENT_CIRCLE', ai.t.TARGET, ai.c.IS_ECOSYSTEM, xi.ecosystem.DRAGON)
        addJA(mob, 1, 'JUMP', ai.t.TARGET, ai.c.ALWAYS, 0)
        addJA(mob, 35, 'HIGH_JUMP', ai.t.TARGET, ai.c.ALWAYS, 0)
        addJA(mob, 50, 'SUPER_JUMP', ai.t.SELF, ai.c.HAS_TOP_ENMITY, 0)
        mob:setTrustTPSkillSettings(ai.tp.CLOSER_UNTIL_TP, ai.s.HIGHEST, 2000)
    end,
    magic = function(mob)
        -- Only a DRG/WHM has these spells; a DRG/WAR simply skips the block.
        if mob:getSubJob() ~= jobIds.WHM then
            return
        end

        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'HASTE'), family('HASTE'))
        addGambit(mob, ai.t.SELF, (ai.c.ERASABLE ~= nil and cond(ai.c.ERASABLE, 0) or cond(ai.c.STATUS_FLAG, xi.effectFlag.ERASABLE)), spell('ERASE'))
        addGambit(mob, ai.t.PARTY, (ai.c.ERASABLE ~= nil and cond(ai.c.ERASABLE, 0) or cond(ai.c.STATUS_FLAG, xi.effectFlag.ERASABLE)), spell('ERASE'))
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 50), family('CURE'))
    end,
}

-- Summoner: Carbuncle is called by the pet loop; Blood Pacts and the other avatars are not supported yet
jobs[jobIds.SMN] = {}

-- Blue Mage (v1.17): fights with a sword and casts blue magic between swings - its cures and defences first, then
-- the two strongest physical spells its level has. A squad Blue Mage knows every blue spell of its level (no
-- hunting for them, no set points). There is no Blue Mage trust to borrow, so it uses the plain body template.
jobs[jobIds.BLU] =
{
    magic = function(mob)
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 50), spell('MAGIC_FRUIT'))              -- 58
        addGambit(mob, ai.t.PARTY, cond(ai.c.HPP_LT, 50), spell('WILD_CARROT'))              -- 30
        addGambit(mob, ai.t.SELF, cond(ai.c.HPP_LT, 50), spell('HEALING_BREEZE'))            -- 16
        addGambit(mob, ai.t.SELF, cond(ai.c.HPP_LT, 50), spell('POLLEN'))                    -- 1
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'DEFENSE_BOOST'), spell('COCOON'))   -- 8
        addGambit(mob, ai.t.SELF, cond(ai.c.NOT_STATUS, 'STONESKIN'), spell('METALLIC_BODY')) -- 8

        -- (only two attack spells, each on its own timer: with all of them listed it would cast without a pause)
        local attacks = { { 38, 'JET_STREAM' }, { 38, 'UPPERCUT' }, { 26, 'SCREWDRIVER' }, { 18, 'BLUDGEON' }, { 12, 'HEAD_BUTT' },
                          { 12, 'BATTLE_DANCE' }, { 4, 'POWER_ATTACK' }, { 4, 'SPROUT_SMACK' }, { 4, 'WILD_OATS' } }
        local used = 0
        for _, a in ipairs(attacks) do
            if used < 2 and profileLevel >= a[1] then
                used = used + 1
                addGambit(mob, ai.t.TARGET, cond(ai.c.MPP_GTE, 30), spell(a[2]), used == 1 and 20 or 35)
            end
        end
    end,
    stance = function(mob)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MELEE)
    end,
}

-- Corsair (v1.17): Corsair's Roll (more experience for the party) from 5, and one fighting roll - Hunter's Roll
-- (accuracy) from 11, Chaos Roll (attack) from 14. Only two: a third roll would push the first one off, for ever.
-- It fights up close and fires when it has something to fire.
jobs[jobIds.COR] =
{
    ja = function(mob)
        addJA(mob, 5, 'CORSAIRS_ROLL', ai.t.SELF, ai.c.NOT_STATUS, 'CORSAIRS_ROLL')
        if profileLevel >= 14 then
            addJA(mob, 14, 'CHAOS_ROLL', ai.t.SELF, ai.c.NOT_STATUS, 'CHAOS_ROLL')
        else
            addJA(mob, 11, 'HUNTERS_ROLL', ai.t.SELF, ai.c.NOT_STATUS, 'HUNTERS_ROLL')
        end

        -- (2026-11-28) 8 s, was 15: a Corsair fights up close, so it still swings between shots
        addGambit(mob, ai.t.TARGET, cond(ai.c.ALWAYS, 0), { ai.r.RATTACK, 0, 0 }, 8)
    end,
    stance = function(mob)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MELEE)
    end,
}

-- Puppetmaster (v1.17): hand-to-hand, weapon skills as soon as it has the TP. Her automaton (2026-12-03) is not
-- here: the map server builds it for a squad mate (puppetutils::LoadSquadAutomaton) and squad_puppet.lua says which
-- frame, head and attachments, calls it and keeps her maneuvers up. Without that engine she fights alone, as before.
jobs[jobIds.PUP] =
{
    -- (the weapon skill timing sits in stance: an edited PUP rule list from the launcher replaces "ja", 2026-11-17)
    stance = function(mob)
        mob:setTrustTPSkillSettings(ai.tp.ASAP, ai.s.HIGHEST, 1000)
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MELEE)
    end,
}

-----------------------------------
-- Editable job rules (v1.5)
--
-- modules/custom/lua/squad_rules_data.lua (written by the launcher) can replace the rules of a job. For a job it lists, its "ja" (job abilities)
-- and/or "magic" (spells) list is used instead of the built-in one; anything it does not list stays as it is built in. A rule is a table:
--   { on = true, target = 'PARTY', cond = { 'HPP_LT', 25 }, cond2 = { 'MPP_GTE', 10 }, action = { 'family', 'CURE' }, retry = 60, level = 5 }
--   target   SELF, PARTY, MASTER or TARGET                    cond2, retry and level are optional
--   cond     { condition name, argument }: the argument is a number, an effect name (like 'HASTE'), { flag = 'ERASABLE' },
--            { ecosystem = 'DRAGON' }, or { main = 0, sub = 60 } for a different number as a sub job
--   action   { 'spell', NAME } | { 'family', NAME } | { 'ja', NAME } | { 'ranged' } | { 'nuke' } | { 'burst' } | { 'gaweak' }
--   level    the least level a job ability needs (spells are limited by the mate's learned spells instead)
-- A rule with anything wrong in it is skipped and logged as "[squad] ...", it never stops the mate from spawning.
-----------------------------------
local rulesOk, rulesData = pcall(require, 'modules/custom/lua/squad_rules_data')
if not rulesOk then
    if not string.find(tostring(rulesData), 'not found', 1, true) then
        print('[squad] squad_rules_data.lua could not be read: ' .. tostring(rulesData))
    end

    rulesData = {}
elseif type(rulesData) ~= 'table' then
    rulesData = {}
end

local function ruleArg(arg, isSub)
    if type(arg) == 'table' then
        if arg.flag ~= nil then
            return xi.effectFlag[arg.flag]
        end

        if arg.ecosystem ~= nil then
            return xi.ecosystem[arg.ecosystem]
        end

        if arg.main ~= nil or arg.sub ~= nil then
            if isSub then
                return arg.sub or 0
            end

            return arg.main or 0
        end
    end

    return arg
end

local function ruleCondition(spec, isSub)
    if type(spec) ~= 'table' then
        return nil
    end

    local id = ai.c[spec[1]]
    if id == nil then
        print(string.format('[squad] unknown condition %s - rule skipped', tostring(spec[1])))
        return nil
    end

    -- (Gambits WAR/PLD/RDM batch) JA_ON_COOLDOWN names a job ability: the engine wants its id (cond would read a name as
    -- a status effect)
    if spec[1] == 'JA_ON_COOLDOWN' then
        local jaId = type(spec[2]) == 'string' and xi.ja[spec[2]] or nil
        if jaId == nil then
            print(string.format('[squad] unknown job ability %s for JA_ON_COOLDOWN - rule skipped', tostring(spec[2])))
            return nil
        end

        return { id, jaId }
    end

    -- (job expansion) MOD_LT: { mod = 'UTSUSEMI', below = 2 } -> the engine's packed argument (squad_rulesets.lua R.modArg)
    if spec[1] == 'MOD_LT' then
        local okR, R = pcall(require, 'modules/custom/lua/squad_rulesets')
        local packed = okR and type(R) == 'table' and R.modArg and R.modArg(spec[2]) or nil
        if packed == nil then
            print(string.format('[squad] MOD_LT needs { mod = UTSUSEMI|BLINK, below = n } - rule skipped'))
            return nil
        end

        return { id, packed }
    end

    -- (F1/F2, 2026-11-25) ENEMY_FAMILY { family = 'GOBLIN' }, PARTY_COUNT / ENEMY_COUNT { cmp, count, ... } -> the engine's
    -- packed argument (squad_rulesets.lua R.familyArg, R.partyCountArg, R.enemyCountArg)
    if spec[1] == 'ENEMY_FAMILY' or spec[1] == 'PARTY_COUNT' or spec[1] == 'ENEMY_COUNT' then
        local okR, R = pcall(require, 'modules/custom/lua/squad_rulesets')
        local pack = okR and type(R) == 'table' and (spec[1] == 'ENEMY_FAMILY' and R.familyArg or (spec[1] == 'PARTY_COUNT' and R.partyCountArg or R.enemyCountArg)) or nil
        local packed = pack and R.engine3Ready and R.engine3Ready() and pack(spec[2]) or nil
        if packed == nil then
            print(string.format('[squad] %s has a wrong value or needs the updated map server - rule skipped', spec[1]))
            return nil
        end

        return { id, packed }
    end

    -- (2026-11-29) ENEMY_ECOSYSTEM { ecosystem = 'UNDEAD' } -> the ecosystem id (R.ecosystemArg)
    if spec[1] == 'ENEMY_ECOSYSTEM' then
        local okR, R = pcall(require, 'modules/custom/lua/squad_rulesets')
        local packed = okR and type(R) == 'table' and R.ecosystemReady and R.ecosystemReady() and R.ecosystemArg(spec[2]) or nil
        if packed == nil then
            print('[squad] ENEMY_ECOSYSTEM has a wrong value or needs the updated map server - rule skipped')
            return nil
        end

        return { id, packed }
    end

    -- (2026-12-03, S4) IMMUNE_TO / NOT_IMMUNE_TO { immunity = 'SLOW' } -> xi.immunity's bits (R.immunityArg)
    if spec[1] == 'IMMUNE_TO' or spec[1] == 'NOT_IMMUNE_TO' then
        local okR, R = pcall(require, 'modules/custom/lua/squad_rulesets')
        local packed = okR and type(R) == 'table' and R.healerReady and R.healerReady() and R.immunityArg(spec[2]) or nil
        if packed == nil then
            print(string.format('[squad] %s has a wrong value or needs the updated map server - rule skipped', spec[1]))
            return nil
        end

        return { id, packed }
    end

    -- (Bard song tiers) STATUS / NOT_STATUS { effect = 'MARCH', tier = 2 } -> effect id + tier * 65536 (R.effectArg)
    if (spec[1] == 'STATUS' or spec[1] == 'NOT_STATUS') and type(spec[2]) == 'table' then
        local okR, R = pcall(require, 'modules/custom/lua/squad_rulesets')
        local packed = okR and type(R) == 'table' and R.tierReady and R.tierReady() and R.effectArg and R.effectArg(spec[2]) or nil
        if packed == nil then
            print(string.format('[squad] %s with a song tier needs a song effect, tier 1-7 and the updated map server - rule skipped', spec[1]))
            return nil
        end

        return { id, packed }
    end

    return cond(id, ruleArg(spec[2], isSub))
end

local function ruleAction(spec)
    if type(spec) ~= 'table' then
        return nil
    end

    local kind = spec[1]
    if kind == 'spell' then
        return spell(spec[2])
    elseif kind == 'family' then
        return family(spec[2])
    elseif kind == 'ja' then
        local id = xi.ja[spec[2]]
        if id == nil then
            print(string.format('[squad] unknown job ability %s - rule skipped', tostring(spec[2])))
            return nil
        end

        return { ai.r.JA, ai.s.SPECIFIC, id }
    elseif kind == 'ranged' then
        return { ai.r.RATTACK, 0, 0 }
    elseif kind == 'nuke' then
        -- (2026-11-18) the best nuke of the element the monster is weakest to. HIGHEST with no family picked from
        -- every spell without a family, i.e. Shock and Drown (Kennyj2007: a BLM that only cast those). The spell id 0
        -- makes the game always choose by the weakness, at the best tier it knows.
        return { ai.r.MA, ai.s.BEST_AGAINST_TARGET, 0 }
    elseif kind == 'burst' then
        return { ai.r.MA, ai.s.MB_ELEMENT, xi.magic.spellFamily.NONE }
    elseif kind == 'burstcap' then
        -- (F10, 2026-11-27) a magic burst of at most tier spec[2]: the engine's argument (0 = no cap, as 'burst')
        local tier = tonumber(spec[2])
        if tier == nil or tier < 1 or tier > 6 or type(rawget(_G, 'SquadCondSubjectEngine')) ~= 'function' then
            print('[squad] burstcap needs a tier 1-6 and the updated map server - rule skipped')
            return nil
        end

        return { ai.r.MA, ai.s.MB_ELEMENT, math.floor(tier) }
    elseif kind == 'gaweak' then
        -- (2026-11-29, Discord) the best -ga nuke of the element the monster is weakest to (else the mate's strongest -ga)
        if ai.s.BEST_AOE_WEAKNESS == nil or type(rawget(_G, 'SquadEcosystemEngine')) ~= 'function' then
            print('[squad] gaweak needs the updated map server - rule skipped')
            return nil
        end

        return { ai.r.MA, ai.s.BEST_AOE_WEAKNESS, 0 }
    elseif kind == 'pact' then
        -- (2026-11-30) a Blood Pact: the engine asks squad_summoner.lua (S.requestFromEngine) to have the avatar use it
        -- (BURST = "Burst pact": ability 0, the Summoner picks the window's element when the rule fires)
        local id = spec[2] == 'BURST' and 0 or (xi.jobAbility and xi.jobAbility[spec[2]])
        if id == nil or ai.r.PACT == nil or type(rawget(_G, 'SquadPactEngine')) ~= 'function' then
            print(string.format('[squad] Blood Pact %s needs a known pact and the updated map server - rule skipped', tostring(spec[2])))
            return nil
        end

        return { ai.r.PACT, ai.s.SPECIFIC, id }
    elseif kind == 'enweak' then
        -- (2026-12-03, Discord Tetsu; S8) the Enspell of the element the mate's enemy is weakest to, cast on itself (the engine's
        -- EN_MOB_WEAKNESS: EnSpellAgainstTargetWeakness)
        if ai.s.EN_MOB_WEAKNESS == nil or type(rawget(_G, 'SquadHealerEngine')) ~= 'function' then
            print('[squad] enweak needs the updated map server - rule skipped')
            return nil
        end

        return { ai.r.MA, ai.s.EN_MOB_WEAKNESS, 0 }
    elseif kind == 'item' then
        -- (2026-12-03, squad bags step 5, D14) "Use item" on the mate itself: the engine asks squad_item_rule.lua
        local okU, itemRule = pcall(require, 'modules/custom/lua/squad_item_rule')
        local id = okU and type(itemRule) == 'table' and itemRule.itemId(spec[2]) or nil
        if id == nil or ai.r.ITEM == nil or type(rawget(_G, 'SquadItemEngine')) ~= 'function' then
            print(string.format('[squad] Use item %s needs a known item and the updated map server - rule skipped', tostring(spec[2])))
            return nil
        end

        return { ai.r.ITEM, ai.s.SPECIFIC, id }
    end

    print(string.format('[squad] unknown action %s - rule skipped', tostring(kind)))
    return nil
end

-- (2026-11-30, owner: more range steps) !squad range: the stored number (SQUAD_RANGE_<id>), its name and its distance from
-- the monster in yalms (0 = melee). 1-3 keep their old meaning so saved settings stay; 4-6 are new (cap range7). Global:
-- squad.lua is at the local limit.
SQUAD_RANGE_SPEC = {
    byName = { auto = 0, melee = 1, mid = 2, far = 3, close = 4, near = 5, long = 6 },
    name   = { [0] = 'auto', 'melee', 'mid', 'far', 'close', 'near', 'long' },
    yalms  = { 0, 15, 20, 6, 10, 18 },
    text   = { [0] = 'at its job\'s usual distance', 'up close', 'from mid range (15 yalms)', 'from far range (20 yalms)',
               'close behind (6 yalms)', 'from near range (10 yalms)', 'from long range (18 yalms)' },
}

-- the 2-hour abilities: main job only, so a support job's rules never use them (sparkiie, 2026-11-17). Global:
-- squad.lua is at the local limit.
SQUAD_TWO_HOURS = { MIGHTY_STRIKES = true, HUNDRED_FISTS = true, BENEDICTION = true, MANAFONT = true, CHAINSPELL = true,
    PERFECT_DODGE = true, INVINCIBLE = true, BLOOD_WEAPON = true, FAMILIAR = true, SOUL_VOICE = true, EAGLE_EYE_SHOT = true,
    MEIKYO_SHISUI = true, MIJIN_GAKURE = true, CALL_WYVERN = true, ASTRAL_FLOW = true, AZURE_LORE = true, WILD_CARD = true,
    OVERDRIVE = true }

local function applyRules(mob, rules, isSub)
    for _, rule in ipairs(rules) do
        local subTwoHour = isSub and type(rule) == 'table' and type(rule.action) == 'table' and rule.action[1] == 'ja'
            and SQUAD_TWO_HOURS[tostring(rule.action[2])]
        if type(rule) == 'table' and rule.on ~= false and profileLevel >= (rule.level or 0) and not subTwoHour then
            local target = ai.t[rule.target]
            if target == nil then
                print(string.format('[squad] unknown target %s - rule skipped', tostring(rule.target)))
            else
                -- (F22, 2026-11-27) every condition of the rule (cond / cond2, or conds with up to 4), each read on its subject
                -- (of = SELF / ENEMY: the condition id + subject * ai.SUBJECT_STEP); all must hold. One that cannot be built
                -- leaves the whole rule out, as before. (F18) wake = true adds the WAKE marker: the rule may run while the mate
                -- rests in a fight.
                local okRs, Rs = pcall(require, 'modules/custom/lua/squad_rulesets')
                local list = (okRs and type(Rs) == 'table' and Rs.condList) and Rs.condList(rule) or { rule.cond, rule.cond2 }
                local parts, broken = {}, (#list == 0)
                local orGroup = nil -- (2026-12-01: and / or) the "or" group the conditions just built belong to
                for _, spec in ipairs(list) do
                    local c = ruleCondition(spec, isSub)
                    if c == nil then
                        broken = true
                    else
                        if type(spec) == 'table' and spec.of ~= nil and spec.of ~= 'TARGET' then
                            if not (okRs and Rs.subjectReady and Rs.subjectReady()) then
                                print('[squad] a condition about SELF or ENEMY needs the updated map server - rule skipped')
                                broken = true
                            else
                                c = { Rs.subjectId(c[1], spec.of), c[2] }
                            end
                        end

                        -- (2026-12-01) orPrev: joined to the condition before it by "or" (ai.logic.OR: one of the group is
                        -- enough); the groups themselves are joined by "and", as every condition was before
                        if type(spec) == 'table' and spec.orPrev == true and #parts > 0 then
                            if not (okRs and Rs.logicReady and Rs.logicReady()) or ai.logic == nil or ai.logic.OR == nil then
                                print('[squad] conditions joined by "or" need the updated map server - rule skipped')
                                broken = true
                            else
                                if orGroup == nil then
                                    orGroup = ai.logic.OR(parts[#parts])
                                    parts[#parts] = orGroup
                                end

                                table.insert(orGroup.conditions, c)
                            end
                        else
                            orGroup = nil
                            parts[#parts + 1] = c
                        end
                    end
                end

                if rule.wake == true and ai.c.WAKE ~= nil and okRs and Rs.subjectReady and Rs.subjectReady() then
                    parts[#parts + 1] = { ai.c.WAKE, 0 }
                    if not broken then
                        -- (F18) how many rules may run while it rests in a fight: the Squads menu warns when there are none
                        mob:setLocalVar('SQUAD_WAKE_RULES', mob:getLocalVar('SQUAD_WAKE_RULES') + 1)
                    end
                end

                -- (2026-12-05, Discord Tetsu) ooc = true ("Also out of combat"): the engine's mark ALSO_OUT_OF_COMBAT (always true
                -- in a fight) lets the rule run between fights too
                if rule.ooc == true and ai.c.ALSO_OUT_OF_COMBAT ~= nil and okRs and Rs.alsoOocReady and Rs.alsoOocReady() then
                    parts[#parts + 1] = { ai.c.ALSO_OUT_OF_COMBAT, 0 }
                end

                local condition = nil
                if not broken then
                    -- (an "or" group always goes in a list: addGambit reads a bare one as no condition at all)
                    condition = (#parts == 1 and parts[1].logic == nil) and parts[1] or parts
                end

                -- (Gambits 0.3.3, Bard role targeting) include / exclude roles ride in the target argument's high byte
                if rule.include ~= nil or rule.exclude ~= nil then
                    local okR, R = pcall(require, 'modules/custom/lua/squad_rulesets')
                    local packed = okR and type(R) == 'table' and R.roleFilterReady and R.roleFilterReady() and R.roleFilterProblem
                        and R.roleFilterProblem(rule) == nil and R.roleMasks(rule, target) or nil
                    if packed == nil then
                        print(string.format('[squad] the role filter of a %s rule needs valid roles and the updated map server - rule skipped',
                            tostring(rule.target)))
                    end

                    target = packed
                end

                if target ~= nil then
                    addGambit(mob, target, condition, ruleAction(rule.action), rule.retry)
                    -- (2026-11-30) the set has Blood Pact rules: they replace the Summoner section's fight rules and the
                    -- built-in Rage / Ward choice of this mate (squad_summoner.lua plan)
                    if condition ~= nil and type(rule.action) == 'table' and rule.action[1] == 'pact' and ai.r.PACT ~= nil
                        and type(rawget(_G, 'SquadPactEngine')) == 'function' then
                        mob:setLocalVar('SQUAD_PACT_RULES', mob:getLocalVar('SQUAD_PACT_RULES') + 1)
                    end
                end
            end
        end
    end
end

-- Runs one part ('ja' or 'magic') of a job: the edited list if there is one, otherwise the built-in code
local function runPart(mob, jobId, part, isSub)
    local custom = type(rulesData.jobs) == 'table' and rulesData.jobs[jobNames[jobId]]
    if type(custom) == 'table' and custom.enabled ~= false and type(custom[part]) == 'table' then
        applyRules(mob, custom[part], isSub)
        return
    end

    local definition = jobs[jobId]
    if definition ~= nil and definition[part] ~= nil then
        definition[part](mob, isSub)
    end
end

-- A mate's on/off switches, from the number stored on its master
local function switchesForMob(mob)
    local master = mob:getMaster()
    local squadId = mob:getLocalVar('SQUAD_ID')
    if master == nil or squadId == 0 then
        return SW_ALL
    end

    return switchesOf(master, squadId)
end

-- A mate's role and mode, from the number stored on its master
local function behaviorOf(mob)
    local master = mob:getMaster()
    local squadId = mob:getLocalVar('SQUAD_ID')
    if master == nil or squadId == 0 then
        return 'auto', 'balanced'
    end

    return decodeBehavior(master:getCharVar('SQUAD_AI_' .. squadId))
end

-- Runs when a squad mate spawns: the main job at the main level, then the sub job (if any) at the sub level.
-- Returns true if we handled it, false to let the template script run.
local function squadSpawn(mob)
    -- (2026-11-25) the position the player chose for this mate (!squad position), for every job, also one without rules
    local posMaster = mob:getMaster()
    if posMaster ~= nil and mob:getLocalVar('SQUAD_ID') ~= 0 then
        mob:setLocalVar('SQUAD_POSITION', posMaster:getCharVar('SQUAD_POS_' .. mob:getLocalVar('SQUAD_ID')))
        mob:setLocalVar('SQUAD_RESTFIGHT', posMaster:getCharVar('SQUAD_RESTFIGHT_' .. mob:getLocalVar('SQUAD_ID'))) -- (F18)
    end

    local main = jobs[mob:getMainJob()]
    if main == nil then
        -- SQUAD_SEAM v1 (spawn_norules): a job Squads has no rules for (SCH, DNC, RUN, GEO ...) is still marked owned when an add-on owns the mate
        local addonMasterNoRules = mob:getMaster()
        if addonMasterNoRules ~= nil and mob:getLocalVar('SQUAD_ID') ~= 0 and (addonMasterNoRules:getCharVar('ADDON_OWN_' .. mob:getLocalVar('SQUAD_ID')) or 0) > 0 then
            mob:setLocalVar('ADDON_OWNED', 1)
            return true
        end

        -- GAMBITS_SEAM v1 (spawn_norules): a job Squads has no rules for (SCH, DNC, RUN, GEO ...) is still marked owned when Gambits owns the mate
        local gambitsMasterNoRules = mob:getMaster()
        if gambitsMasterNoRules ~= nil and mob:getLocalVar('SQUAD_ID') ~= 0 and (gambitsMasterNoRules:getCharVar('GAMBITS_OWN_' .. mob:getLocalVar('SQUAD_ID')) or 0) > 0 then
            mob:setLocalVar('GAMBITS_OWNED', 1)
            return true
        end

        return false
    end

    -- SQUAD_SEAM v1 (spawn): an add-on owns this mate (charvar ADDON_OWN_<slot> > 0 on its master): Squads builds nothing for it
    local addonMaster = mob:getMaster()
    if addonMaster ~= nil and mob:getLocalVar('SQUAD_ID') ~= 0 and (addonMaster:getCharVar('ADDON_OWN_' .. mob:getLocalVar('SQUAD_ID')) or 0) > 0 then
        mob:setLocalVar('ADDON_OWNED', 1)
        return true
    end

    -- GAMBITS_SEAM v1 (spawn): Gambits owns this mate (charvar GAMBITS_OWN_<slot> > 0 on its master): Squads builds nothing for it
    local gambitsMaster = mob:getMaster()
    if gambitsMaster ~= nil and mob:getLocalVar('SQUAD_ID') ~= 0 and (gambitsMaster:getCharVar('GAMBITS_OWN_' .. mob:getLocalVar('SQUAD_ID')) or 0) > 0 then
        mob:setLocalVar('GAMBITS_OWNED', 1)
        return true
    end

    local role, mode = behaviorOf(mob)
    -- SQUAD_SEAM v2 begin sr_spawn
    if type(rawget(_G, 'SQUAD_PROFILE')) == 'table' and type(SQUAD_PROFILE.onSpawn) == 'function' then
        pcall(SQUAD_PROFILE.onSpawn, mob)
    end
    -- SQUAD_SEAM v2 end sr_spawn
    local switches = switchesForMob(mob)
    activeBehavior = { role = role, mode = mode }

    -- (Gambits v2, milestone 1) a Rule Set chosen for this mate and main job (squad_rulesets.lua) replaces the job
    -- rules of the main AND the sub job, in its own order, untouched by role/mode.
    -- No set chosen, or the module missing: everything below runs exactly as before.
    local okRs, rulesets = pcall(require, 'modules/custom/lua/squad_rulesets')
    local customSet = okRs and type(rulesets) == 'table' and rulesets.forMob(mob) or nil
    -- (2026-11-30, the owner; Discord: a PLD with a Rule Set never healed: its magic switch was off while the card said
    -- "Actions ON") the Rule Set decides what the mate does: the single switches (melee, ranged, ja, magic) are ignored
    -- under it. All switches off ("Actions OFF") still stops everything, as a pause.
    switches = SQUAD_SWITCHES.effective(switches, customSet ~= nil)
    activeSwitches = switches
    mob:setLocalVar('SQUAD_WAKE_RULES', 0) -- (F18) counted again by applyRules; the default job rules have none
    mob:setLocalVar('SQUAD_PACT_RULES', 0) -- (2026-11-30) Blood Pact rules of the set, counted by applyRules
    -- (2026-11-30) a squad Summoner answers the engine's Blood Pact rules (squad_summoner.lua S.requestFromEngine)
    if mob:getMainJob() == xi.job.SMN then
        mob:addListener('SQUAD_PACT_REQUEST', 'SQUAD_PACT_REQUEST', function(m, aim, abilityId, ruleIndex)
            local okS, smn = pcall(require, 'modules/custom/lua/squad_summoner')
            local okR, took = false, false
            if okS and type(smn) == 'table' and type(smn.requestFromEngine) == 'function' then
                okR, took = pcall(smn.requestFromEngine, m, aim, abilityId, ruleIndex)
            end

            m:setLocalVar('SQUAD_PACT_ACCEPTED', (okR and took) and 1 or 0)
        end)
    end
    -- (2026-12-03, squad bags step 5, D14) every squad mate answers the engine's "Use item" rules (squad_item_rule.lua)
    mob:addListener('SQUAD_ITEM_REQUEST', 'SQUAD_ITEM_REQUEST', function(m, itemId)
        local okU, itemRule = pcall(require, 'modules/custom/lua/squad_item_rule')
        if okU and type(itemRule) == 'table' then
            itemRule.onRequest(m, itemId)
        else
            m:setLocalVar('SQUAD_ITEM_USED', 0)
        end
    end)
    if customSet ~= nil then
        activeBehavior = nil
        profileLevel = mob:getMainLvl()
        applyRules(mob, customSet.rules, false)
        if main.stance then
            main.stance(mob)
        end
        -- (job expansion) what the set asks of the squad: managed Sneak/Trick Attack, songs for party roles (squad_jobs.lua)
        pcall(function() require('modules/custom/lua/squad_jobs').analyse(mob, customSet.rules) end)
    else
        pcall(function() require('modules/custom/lua/squad_jobs').analyse(mob, nil) end)
        profileLevel = mob:getMainLvl()
        runPart(mob, mob:getMainJob(), 'ja', false)
        runPart(mob, mob:getMainJob(), 'magic', false)

        if main.stance then
            main.stance(mob)
        end

        local sub = jobs[mob:getSubJob()]
        if sub ~= nil then
            profileLevel = mob:getSubLvl()
            runPart(mob, mob:getSubJob(), 'ja', true)
            runPart(mob, mob:getSubJob(), 'magic', true)
        end
    end

    -- Melee off: the mate swings at nothing and, if its job does not already keep it at a distance, stands at casting range.
    -- Turning melee back on is only done by calling the mate again, so a job that never melees (BLM, WHM) stays that way.
    if not hasBit(switches, SW_BIT.melee) then
        mob:setAutoAttackEnabled(false)
        if mob:getMobMod(xi.mobMod.TRUST_DISTANCE) == 0 then
            mob:setMobMod(xi.mobMod.TRUST_DISTANCE, xi.trust.movementType.MID_RANGE)
        end
    end

    -- (job expansion) the party roles chosen with !squad partyrole, for the engine's Tank/Melee/Mage/Ranged targets
    pcall(function() require('modules/custom/lua/squad_jobs').applyRoles(mob) end)

    -- Engage delay the player chose for this mate (!squad delay), in ms for trust_controller.cpp
    local delayMaster = mob:getMaster()
    if delayMaster then
        mob:setLocalVar('SQUAD_ENGAGE_DELAY', SQUAD_DELAY.secs(delayMaster, mob:getLocalVar('SQUAD_ID'), mob:getMainJob()) * 1000)
    end

    -- (2026-11-25, Frost, Norrec: a Ranger set to mid or far range shot once and then never again) A squad mate is a
    -- monster to the engine, and a monster's bow, gun or throwing weapon reaches 14 yalms (CMobEntity::
    -- GetRangedAttackRange), so from the mid (15) and far (20) spots below it stood out of its own reach. A player's
    -- reaches 25: squad mates get the same.
    mob:setMobMod(xi.mobMod.RANGED_ATTACK_RANGE, 25)

    -- Combat distance the player chose for this mate (!squad range): 1 melee, 2 mid, 3 far, 4 close, 5 near, 6 long; 0 = its
    -- job's own (SQUAD_RANGE_SPEC)
    local rangeMaster = mob:getMaster()
    local rangeChoice = rangeMaster and rangeMaster:getCharVar('SQUAD_RANGE_' .. mob:getLocalVar('SQUAD_ID')) or 0
    local rangeYalms = SQUAD_RANGE_SPEC.yalms[rangeChoice]
    if rangeYalms ~= nil then
        -- (2026-11-23, Jaymz: 6 and 12 yalms still ate every AoE) mid 15 and far 20 yalms: out of most area attacks,
        -- and still inside spell and ranged attack reach (about 20 yalms) of the monster; (2026-11-30) close 6, near 10,
        -- long 18 in between
        mob:setMobMod(xi.mobMod.TRUST_DISTANCE, rangeYalms == 0 and xi.trust.movementType.MELEE or rangeYalms)
    end

    -- (2026-11-20, Badtouch) a mate you set to mid or long range with a bow, gun or throwing weapon shoots with it.
    -- Only Ranger and Corsair had a ranged-attack rule, so a Thief with a bow at range just stood there. The weapon
    -- is put on after this runs (squad.cpp applyEquipment), so this looks a moment later. Not for a chosen Rule Set
    -- (it has its own rules) or with the Ranged switch off; instruments never count.
    local ownJob = mob:getMainJob()
    if rangeYalms ~= nil and rangeYalms > 0 and customSet == nil and ownJob ~= xi.job.RNG and ownJob ~= xi.job.COR
        and hasBit(switches, SW_BIT.ranged)
        and (role == 'auto' or ROLE_KEEPS.ranged[role] ~= false) then
        local shootCond = cond(ai.c.ALWAYS, 0)
        mob:timer(1500, function(m)
            if m == nil or not m:isAlive() then
                return
            end
            local okSk, skill = pcall(function() return m:getWeaponSkillType(xi.slot.RANGED) end)
            if okSk and (skill == xi.skill.ARCHERY or skill == xi.skill.MARKSMANSHIP or skill == xi.skill.THROWING) then
                m:addGambit(ai.t.TARGET, shootCond, { ai.r.RATTACK, 0, 0 }, 3) -- (2026-11-28, was 10: see the Ranger's rule)
            end
        end)
    end

    activeBehavior = nil
    activeSwitches = nil
    return true
end

local m = Module:new('squad')

-- Every trust script, because a squad mate can spawn from any of them. Normal trusts (no SQUAD_ID) are left exactly as they were.
local templates =
{
   'aaev', 'aagk', 'aahm', 'aamr', 'aatt', 'abenzio', 'abquhbah', 'adelheid', 'ajido-marujido', 'aldo', 'aldo_uc',
   'amchuchu', 'apururu_uc', 'arciela', 'arciela_ii', 'areuhat', 'august', 'ayame', 'ayame_uc', 'babban', 'balamor',
   'brygid', 'chacharoon', 'cherukiki', 'cid', 'cornelia', 'curilla', 'd_shantotto', 'darrcuiln', 'elivira',
   'excenmille', 'excenmille_s', 'fablinix', 'ferreous_coffin', 'flaviria_uc', 'gadalar', 'gessho', 'gilgamesh',
   'halver', 'i_shield_uc', 'ingrid', 'ingrid_ii', 'iroha', 'iroha_ii', 'iron_eater', 'jakoh_uc', 'joachim',
   'karaha-baruha', 'kayeel-payeel', 'king_of_hearts', 'klara', 'koru-moru', 'kukki-chebukki', 'kupipi', 'kupofried',
   'kuyin_hathdenna', 'lehko_habhoka', 'leonoyne', 'lhe_lhangavo', 'lhu_mhakaracca', 'lilisette', 'lilisette_ii',
   'lion', 'lion_ii', 'luzaf', 'maat', 'maat_uc', 'makki-chebukki', 'margret', 'matsui-p', 'maximilian', 'mayakov',
   'mihli_aliapoh', 'mildaurion', 'mnejing', 'monberaux', 'moogle', 'morimar', 'mumor', 'mumor_ii', 'naja_salaheem',
   'naja_uc', 'najelith', 'naji', 'nanaa_mihgo', 'nashmeira', 'nashmeira_ii', 'noillurie', 'ovjang', 'pieuje_uc',
   'prishe', 'prishe_ii', 'qultada', 'rahal', 'rainemard', 'robel-akbel', 'romaa_mihgo', 'rongelouts', 'rosulatia',
   'rughadjeen', 'sakura', 'selh_teus', 'semih_lafihna', 'shantotto', 'shantotto_ii', 'shikaree_z', 'star_sibyl',
   'sylvie_uc', 'tenzen', 'tenzen_ii', 'teodor', 'trion', 'uka_totlihn', 'ullegore', 'ulmia', 'valaineral', 'volker',
   'ygnas', 'yoran-oran_uc', 'zazarg', 'zeid', 'zeid_ii',
}

for _, name in ipairs(templates) do
    local base = 'xi.actions.spells.trust.' .. name

    m:addOverride(base .. '.onMobSpawn', function(mob)
        if mob:getLocalVar('SQUAD_ID') > 0 then
            local master = mob:getMaster()
            if master ~= nil then
                mob:setLocalVar('MASTER_ID', master:getID())
            end

            if squadSpawn(mob) then
                return
            end

            -- (2026-11-24) a job Squads has no rules for: the trust's own rules run, never a Rule Set (the menu's Rules line)
            if master ~= nil then
                pcall(function()
                    require('modules/custom/lua/squad_rulesets').markLive(mob, master, mob:getLocalVar('SQUAD_ID'), mob:getMainJob(),
                        nil, 4, 0)
                end)
            end
        end

        super(mob)
    end)

    -- Squad mates use their own lines instead of the template trust's speeches
    m:addOverride(base .. '.onMobDespawn', function(mob)
        if mob:getLocalVar('SQUAD_ID') == 0 then
            super(mob)
        elseif dialogue.speakOnDespawn then
            speakFromMob(mob, 'despawn')
        end
    end)

    m:addOverride(base .. '.onMobDeath', function(mob)
        if mob:getLocalVar('SQUAD_ID') ~= 0 and xi.squad.onMateFell and (tonumber(xi.settings.main.SQUAD_MATES_RAISABLE) or 0) == 1 then
            pcall(xi.squad.onMateFell, mob) -- (the body waits for a Raise)
        end

        if mob:getLocalVar('SQUAD_ID') == 0 then
            super(mob)
        elseif dialogue.speakOnDeath then
            local okPack, saidPack = false, false
            if type(xi.squad.pack) == 'table' then
                okPack, saidPack = pcall(xi.squad.pack.onDown, mob)
            end

            if not (okPack and saidPack) then
                speakFromMob(mob, 'death')
            end
        end
    end)
end

-- Template trust speeches (like Naji's battle cries) are skipped for squad mates, whatever their job
-- (2026-11-21, sparkiie: a Ninja mate's Mijin Gakure did its damage but the mate lived) the ability ends with
-- player:die(), which only works on a player character; for anyone else it only logged a warning. A squad mate (a trust)
-- falls the way a player does: its HP goes to 0 after the blow.
m:addOverride('xi.job_utils.ninja.useMijinGakure', function(player, target, ability, action)
    local dmg = super(player, target, ability, action)
    if player:getObjType() ~= xi.objType.PC and player:isAlive() then
        player:setHP(0)
    end

    return dmg
end)

m:addOverride('xi.trust.message', function(mob, messageOffset)
    if mob:getLocalVar('SQUAD_ID') > 0 then
        return
    end

    return super(mob, messageOffset)
end)

m:addOverride('xi.trust.teamworkMessage', function(mob, teamworkMessages)
    if mob:getLocalVar('SQUAD_ID') > 0 then
        return
    end

    return super(mob, teamworkMessages)
end)

-----------------------------------
-- Experience (v0.3)
--
-- When you gain experience from a kill, each squad mate that is in your party, alive and near the
-- monster earns experience for their own main job, worked out with their own level.
-- Levels gained are saved right away; they apply the next time the mate is called.
-----------------------------------
-- Squad mates earn exp like real party members (user's rule, 2026-11-16):
--   - they count in the party split, for you and for them (2 people = 60% each, 3 = 45%... the era table), and the highest
--     level in the party sets the share, the same as any party;
--   - they get your bonuses too (exp ring / Dedication, Signet, Rhapsodies, gear and food), since their exp is worked out
--     through your character. The ring's bonus is added for them without using up your ring: they see a copy of it.
-- Raise the Rates tab's exp rate for faster leveling; the default stays the Treasures of Aht Urhgan era values.
local warnedProxy = false

-- Your character as the exp calculation sees it for a mate: everything is yours, except that the Dedication (ring) effect is
-- a copy whose cap never runs out and which is never removed.
local function memberForMate(master, ringPower)
    local fakeDedication = nil
    if ringPower ~= nil then
        local power = ringPower
        fakeDedication =
        {
            getPower    = function() return power end,
            getSubPower = function() return 1000000000 end,
            setSubPower = function() end,
        }
    end

    return setmetatable({}, {
        __index = function(_, key)
            if key == 'getStatusEffect' then
                return function(_, effect, ...)
                    if effect == xi.effect.DEDICATION then
                        return fakeDedication
                    end

                    return master:getStatusEffect(effect, ...)
                end
            elseif key == 'delStatusEffect' then
                return function(_, effect, ...)
                    if effect == xi.effect.DEDICATION then
                        return false
                    end

                    return master:delStatusEffect(effect, ...)
                end
            end

            local value = master[key]
            if type(value) == 'function' then
                return function(_, ...)
                    return value(master, ...)
                end
            end

            return value
        end,
    })
end

local function calcForMate(calc, master, mob, mateData)
    local ok, result = pcall(calc, memberForMate(master, mateData.ringPower), mob, mateData)
    if ok then
        return result
    end

    if not warnedProxy then
        warnedProxy = true
        print('[squad] mate exp through the player copy failed (' .. tostring(result) .. '); using the plain calculation')
    end

    -- fallback: your own character; with a ring on, the mate gets no ring bonus and your ring's cap is put back afterwards
    local dedication = master:getStatusEffect(xi.effect.DEDICATION)
    local subPower   = dedication and dedication:getSubPower()
    local ok2, result2 = pcall(calc, master, mob, mateData)
    local current = master:getStatusEffect(xi.effect.DEDICATION)
    if dedication ~= nil and current ~= nil then
        current:setSubPower(subPower)
    end

    if not ok2 then
        print('[squad] exp calculation failed for a mate: ' .. tostring(result2))
        return nil
    end

    return result2
end

local grantSquadExp

local function awardSquadExp(calc, master, mate, mob, data, squadId)
    local level = mate:getMainLvl()

    local mateData = {}
    for key, value in pairs(data) do
        mateData[key] = value
    end

    mateData.memberLevel = level
    mateData.memberTNL = GetSquadExpNeeded(level)

    local result = calcForMate(calc, master, mob, mateData)
    if result == nil or result.exp <= 0 then
        return
    end

    -- The exp rate from the Rates tab (map.EXP_RATE) is applied by the game's core when a player gains exp, so apply it here too
    local expRate = tonumber(xi.settings.map.EXP_RATE) or 1
    -- (2026-11-25, Teutonic84; the hub, the user) the mates earn at their master's own rate: a Steel / Silver mode's,
    -- or on the hub the rate the visitor brought from home (late/hardcore.lua H.rateFor)
    if xi.hardcore and xi.hardcore.rateFor then
        local okRate, own = pcall(xi.hardcore.rateFor, master, 'map.EXP_RATE')
        if okRate and tonumber(own) then
            expRate = tonumber(own)
        end
    end
    local gain    = math.max(math.floor(result.exp * expRate), 0)
    -- (2026-11-30) a monster whose exp a module cut (Horro's Visit slimes: EXP_SHARE_PCT) pays the mates the same share,
    -- unless that cut was already made in the calculation this result came from
    local sharePct = mob and mob:getLocalVar('EXP_SHARE_PCT') or 0
    if sharePct > 0 and not result.expShared then
        gain = math.floor(gain * sharePct / 100)
    end
    grantSquadExp(master, mate, squadId, gain)
end

-- Gives a mate a set amount of exp for their main job, with the level-up lines and new spells. Also used by Fields/Grounds pages.
grantSquadExp = function(master, mate, squadId, gain)
    if gain <= 0 then
        return
    end

    -- (2026-12-05, Discord Jaymz "Squad Genkai") the mates follow your limit breaks: no level above your level cap (a mate
    -- already above it keeps its level; its exp waits one short of the next level, see squad.cpp addSquadExp)
    local cap = MAX_LEVEL
    local okCap, genkai = pcall(function() return master:getLevelCap() end)
    if okCap and tonumber(genkai) and tonumber(genkai) > 0 then
        cap = math.min(MAX_LEVEL, tonumber(genkai))
    end

    local outcome = AddSquadExp(squadId, mate:getMainJob(), gain, cap)
    if cap < MAX_LEVEL and outcome.gained == 0 and outcome.level == cap then
        local toldVar = 'SQUAD_GENKAI_TOLD_' .. tostring(squadId)
        if master:getLocalVar(toldVar) ~= cap then
            master:setLocalVar(toldVar, cap)
            master:printToPlayer(string.format('%s is held at level %d by your level cap (limit break): complete the next limit break quest to let your squad grow too.',
                mate:getPacketName(), cap))
        end
    end
    if outcome.gained > 0 then
        local name = mate:getPacketName()
        master:printToPlayer(string.format('%s reaches level %d!', name, outcome.level))
        if mate:getObjType() == xi.objType.TRUST then
            mate:setLocalVar('SQUAD_RELEVEL', outcome.level) -- (resyncSquad calls them back at it once the fight is over)
            mate:setLocalVar('SQUAD_OWN', outcome.level)
        end
        if type(SquadSyncLevelled) == 'function' then
            SquadSyncLevelled(master, name, outcome.level) -- a Level Sync to this mate follows its new level
        end
        -- (2026-11-24) the random squad: a new rolled job at 18 / 33 / 65 (hardcore.lua)
        if xi.hardcore ~= nil and type(xi.hardcore.randomSquadLevel) == 'function' then
            pcall(xi.hardcore.randomSquadLevel, master, squadId, outcome.level, name)
        end
        if not xi.squad.visitor(master) then
            chatSend('UPDATE', name, 'level', outcome.level)
        end

        if dialogue.speakOnLevelUp then
            speak(master, name, 'levelup', { level = outcome.level, job = jobTitles[mate:getMainJob()] or '' })
        end

        -- Squad mates learn their job's new spells automatically when they level, no scrolls needed
        local learned = SquadNewSpells(mate:getMainJob(), outcome.level - outcome.gained, outcome.level)
        -- (2026-12-01, Hasuko) with spells from scrolls on, a spell at 18+ is named only once its scroll was given
        learned = require('modules/custom/lua/squad_spells_locked').levelUpShown(mate, learned, squadScrollsOn(master),
            GetSquadUnlocks(master:getID()) or {}, SQUAD_SPELL_KEY)
        if #learned > 0 then
            local shown = {}
            for i = 1, math.min(#learned, 8) do
                shown[i] = prettySpellName(learned[i])
            end

            master:printToPlayer(string.format('%s learns: %s%s', name, table.concat(shown, ', '), #learned > 8 and ', ...' or ''), 4, name)
        end
    end
end

-- Zoning takes the Trusts away (the game's rule): the mates who were out come back by themselves in the new area, a
-- moment after you arrive, without the call timer. Through your Mog House (no Trusts inside) they wait for the next area.
m:addOverride('xi.player.onGameIn', function(player, firstLogin, zoning)
    local result = super(player, firstLogin, zoning)

    -- (spells from scrolls) a squad Blue Mage out with you may learn blue magic from what the party defeats
    if not (BotIsBot and BotIsBot(player:getID())) then
        if type(xi.squad.shell) == 'table' then
            pcall(xi.squad.shell.onGameIn, player, zoning) -- (mates on your linkshell: squad_shell.lua)
        end
        -- (2026-11-25) Ventures: send-offs and homecomings while you play (squad_ventures.lua)
        pcall(function()
            if xi.squad.ventures == nil then
                xi.squad.ventures = require('modules/custom/lua/squad_ventures')
            end
            xi.squad.ventures.onGameIn(player, GetSquad, SquadDismissMate, say)
        end)

        player:addListener('DEFEATED_MOB', 'SQUAD_BLU_LEARN', function(mob)
            if mob == nil or not squadScrollsOn(player) or not SquadBlueSpellsOf then
                return
            end

            local blus = {}
            for _, trust in ipairs(squadTrusts(player)) do
                if trust:isAlive() and trust:getMainJob() == xi.job.BLU then
                    blus[#blus + 1] = trust
                end
            end

            if #blus == 0 then
                return
            end

            local learned = GetSquadUnlocks(player:getID()) or {}
            for _, sp in ipairs(SquadBlueSpellsOf(mob) or {}) do
                local key = SQUAD_SPELL_KEY + sp.spell
                if sp.level >= 18 and not learned[key] then
                    for _, trust in ipairs(blus) do
                        if trust:getMainLvl() >= sp.level and math.random(100) <= SQUAD_BLUE_LEARN_CHANCE and not learned[key] then
                            UnlockSquadItem(player:getID(), key)
                            learned[key] = true
                            local name = prettySpellName and prettySpellName(sp.name) or sp.name
                            player:printToPlayer(string.format('%s learned the blue magic %s! (from their next call)', trust:getPacketName(), name), xi.msg.channel.SYSTEM_3)
                        end
                    end
                end
            end
        end)
    end

    -- 2026-11-19: the game takes the Trusts away when you are knocked out. When you are back on your feet (a Raise, or the home point) the mates who
    -- were out come back by themselves a few seconds later, without the call timer.
    player:addListener('DEATH', 'SQUAD_DEATH_RETURN', function(dead)
        local diedAt = os.time()
        if xi.squad.buffs then
            pcall(xi.squad.buffs.forgetAll, dead:getID()) -- (2026-12-05) after you die your mates come back with nothing on, as you do
        end
        dead:setLocalVar('SQUAD_DEATH_TOKEN', diedAt)
        local function poll(entity)
            if entity:getLocalVar('SQUAD_DEATH_TOKEN') ~= diedAt or os.time() - diedAt > 1800 then
                return
            end

            if entity:getHP() > 0 then
                entity:setLocalVar('SQUAD_DEATH_TOKEN', 0)
                local seenNow = zoneOut[entity:getID()]
                if seenNow == nil then
                    return
                end

                local back = {}
                for _, mate in ipairs(orderedSquad(entity, GetSquad(entity:getID()))) do
                    local at = seenNow[mate.id]
                    if at ~= nil and at >= diedAt - 90 then
                        back[#back + 1] = mate
                    end
                end

                for index, mate in ipairs(back) do
                    entity:timer(3000 + (index - 1) * CALL_GAP_MS, function(e)
                        if not e:inMogHouse() and not isSummoned(e, mate.id) then
                            callMate(e, mate)
                        end
                    end)
                end

                print(string.format('[squad] %s is back on his feet: %d mate(s) coming back', entity:getName(), #back))
                return
            end

            entity:timer(2000, poll)
        end

        dead:timer(4000, poll)
    end)

    local seen = zoneOut[player:getID()]
    if not zoning or firstLogin or seen == nil then
        return result
    end

    if player:inMogHouse() then
        seen.mh = true
        return result
    end

    -- (2026-11-25, Neet; the user: "yes, with no penalty on the timer") Towns: the mates who were out wait outside, the
    -- same way they wait through your Mog House, and come back by themselves in the next area that is not a town, with
    -- no call timer. You can still call them in town by hand. !squad town off: they come into towns with you, as before.
    if player:getCharVar('SQUAD_TOWN_FOLLOW') == 0 and squadInTown(player) then
        local waiting = seen.mh == true
        if not waiting then
            local now = os.time()
            for key, at in pairs(seen) do
                if type(key) == 'number' and type(at) == 'number' and now - at <= 60 then
                    waiting = true
                end
            end
        end

        if waiting and not seen.mh then
            player:timer(ZONE_WAIT_MS, function(entity)
                say(entity, 'Your squad waits outside town. They rejoin you when you leave (no call timer).')
            end)
        end

        seen.mh = seen.mh or waiting
        return result
    end

    zoneOut[player:getID()] = nil
    local now = os.time()
    local back = {}
    for _, mate in ipairs(orderedSquad(player, GetSquad(player:getID()))) do
        local at = seen[mate.id]
        if at ~= nil and (seen.mh or now - at <= 60) then
            back[#back + 1] = mate
        end
    end

    for index, mate in ipairs(back) do
        player:timer(ZONE_WAIT_MS + (index - 1) * CALL_GAP_MS, function(entity)
            if not entity:inMogHouse() and not isSummoned(entity, mate.id) then
                callMate(entity, mate)
            end
        end)
    end

    return result
end)

-- (F13, 2026-11-25) a squad Summoner's Blood Pact went off (the player's own MP and recast code just ran on the
-- primary target): squad_summoner.lua starts the recast only now, so a pact that never went costs neither MP nor time
m:addOverride('xi.job_utils.summoner.onUseBloodPact', function(target, pet, petskill, summoner, action)
    local result = super(target, pet, petskill, summoner, action)
    if summoner ~= nil and summoner:getObjType() == xi.objType.TRUST and summoner:getLocalVar('SQUAD_ID') > 0
        and target ~= nil and action ~= nil and target:getID() == action:getPrimaryTargetID()
        and xi.squad.summoner and type(xi.squad.summoner.onPactDone) == 'function' then
        pcall(xi.squad.summoner.onPactDone, summoner, petskill:getID())
    end

    return result
end)

m:addOverride('xi.experiencePoints.calculate', function(member, mob, data)
    -- (2026-11-21, delukard; Hurami: "the same as squad mates") below level 12 bot players in your party don't split
    -- your exp either: the share is worked out as if only the real players were there (party size and highest level).
    -- (2026-11-26, SprinklesAK) and the bot players themselves too: they fell behind you below level 12
    if member:getObjType() == xi.objType.PC and member:getMainLvl() < 12 and BotIsBot then
        local real, highest, hasBot = 0, member:getMainLvl(), false
        for _, p in pairs(member:getParty()) do
            if p:getObjType() == xi.objType.PC and p:getZoneID() == mob:getZoneID() then
                if BotIsBot(p:getID()) then
                    hasBot = true
                else
                    real = real + 1
                    highest = math.max(highest, p:getMainLvl())
                end
            end
        end

        if hasBot then
            local solo = {}
            for key, value in pairs(data) do
                solo[key] = value
            end

            solo.partySize = math.max(1, math.min(tonumber(data.partySize) or 1, real))
            if highest < (tonumber(data.highestMemberLevel) or highest) then
                solo.highestMemberLevel = highest
                solo.highestMemberTNL   = GetSquadExpNeeded(highest)
            end

            data = solo
        end
    end

    -- the squad mates who share this kill: in your party, alive, in the zone and within 100 yalms of the monster
    -- (2026-12-03, Discord Tetsu: the puller fell behind in EXP) the camp's puller shares every kill of its camp's zone, however
    -- far it is: with a wide pull range and "Next pull at" it is usually on its way to the next monster when the last one dies
    local sharing = {}
    if member:getObjType() == xi.objType.PC then
        local camp = camps[member:getID()]
        local pullerId = camp and camp.zone == mob:getZoneID() and (camp.puller or 0) or 0
        for _, mate in pairs(member:getPartyWithTrusts()) do
            if mate:getObjType() == xi.objType.TRUST then
                local squadId = mate:getLocalVar('SQUAD_ID')
                if
                    squadId > 0 and
                    mate:isAlive() and
                    mate:getZoneID() == mob:getZoneID() and
                    (mate:checkDistance(mob) < 100 or (pullerId ~= 0 and squadId == pullerId))
                then
                    table.insert(sharing, { mate = mate, squadId = squadId })
                end
            end
        end
    end

    if #sharing == 0 then
        return super(member, mob, data)
    end

    -- the party as the game would see it with the mates in it: more people share, and the highest level sets the share
    local shared = {}
    for key, value in pairs(data) do
        shared[key] = value
    end

    -- (user's rule) below level 12 the mates don't split the exp: you get your solo share and so does each mate
    local splitFromLevel = 12
    local splitting = member:getMainLvl() >= splitFromLevel
    if splitting then
        shared.partySize = (tonumber(data.partySize) or 1) + #sharing
    end

    -- read before your own share uses the ring up, so the mates still get it on the kill that ends it
    local ring = member:getStatusEffect(xi.effect.DEDICATION)
    shared.ringPower = ring and ring:getPower() or nil
    for _, entry in ipairs(sharing) do
        local level = entry.mate:getMainLvl()
        if splitting and level > (shared.highestMemberLevel or 0) then
            shared.highestMemberLevel = level
            shared.highestMemberTNL   = GetSquadExpNeeded(level)
        end
    end

    local result = super(member, mob, shared)
    if result == nil then
        return result
    end

    for _, entry in ipairs(sharing) do
        -- once per kill: on its own player's share (this runs for every player in the party near the kill)
        if xi.squad.pays(member, entry.mate) then
            awardSquadExp(super, member, entry.mate, mob, shared, entry.squadId)
        end
    end

    return result
end)

-- This player's own squad mates who are out, alive and in the same zone: { { mate = entity, squadId = n }, ... }
-- (page exp: a second character finishing its page does not pay your mates a second time)
local function activeMates(master)
    local out = {}
    for _, mate in pairs(master:getPartyWithTrusts()) do
        if mate:getObjType() == xi.objType.TRUST then
            local squadId = mate:getLocalVar('SQUAD_ID')
            if squadId > 0 and mate:isAlive() and mate:getZoneID() == master:getZoneID() and xi.squad.pays(master, mate) then
                table.insert(out, { mate = mate, squadId = squadId })
            end
        end
    end

    return out
end

-- For other modules (fov_no_buffs.lua: page exp for squad mates)
xi.squad = xi.squad or {}
xi.squad.activeMates = activeMates
-- (2026-11-30, Tetsu) for squad_mount.lua: the mates wait while you ride and come back when you get off
xi.squad.callMate     = callMate
xi.squad.isSummoned   = isSummoned
xi.squad.orderedSquad = orderedSquad
xi.squad.squadTrusts  = squadTrusts
xi.squad.zoneOut      = zoneOut
xi.squad.CALL_GAP_MS  = CALL_GAP_MS
xi.squad.say          = say

-- Camps for the bot players in your party (bots.lua, 2026-11-17): they hold the same camp as your squad, fight what
-- comes within 20 yalms of it, and one of them can be the puller (!squad pull <bot name>, or the menu's Puller list).
xi.squad.campInfo = function(player)
    local c = camps[player:getID()]
    if c == nil or c.zone ~= player:getZoneID() then
        return nil
    end

    return c
end

xi.squad.campPickFor = function(player)
    local c = camps[player:getID()]
    if c == nil then
        return nil
    end

    local ok, mob = pcall(campPick, player, c)
    return ok and mob or nil
end

xi.squad.campRestOn = function(player)
    return player:getCharVar('SQUAD_CAMP_NOREST') == 0
end

xi.squad.campCountPull = function(player)
    local c = camps[player:getID()]
    if c then
        c.pulls = (c.pulls or 0) + 1
    end
end
xi.squad.grantExp    = function(master, mate, squadId, gain)
    grantSquadExp(master, mate, squadId, math.floor(tonumber(gain) or 0))
end

-- For the bot players (bots_party.lua): the same job profiles the squad mates use, as a list of gambits
-- { target, condition, action } for a main job / level and sub job / level. Nothing is spawned or changed.
xi.squad = xi.squad or {}
xi.squad.profileFor = function(mainJob, mainLvl, subJob, subLvl)
    local recorder = { list = {} }
    function recorder:addGambit(target, condition, action)
        self.list[#self.list + 1] = { target = target, condition = condition, action = action }
    end
    -- the job profiles also tune the mate itself (setTrustTPSkillSettings and the like): nothing to record for a bot,
    -- so any other method is a quiet no-op instead of an error that cut the bot's list short
    setmetatable(recorder, { __index = function()
        return function() return 0 end
    end })

    local savedBehavior, savedSwitches, savedLevel = activeBehavior, activeSwitches, profileLevel
    activeBehavior, activeSwitches = nil, nil
    local ok, err = pcall(function()
        if jobs[mainJob] ~= nil then
            profileLevel = mainLvl
            runPart(recorder, mainJob, 'ja', false)
            runPart(recorder, mainJob, 'magic', false)
        end

        if subJob and subJob ~= 0 and jobs[subJob] ~= nil and (subLvl or 0) > 0 then
            profileLevel = subLvl
            runPart(recorder, subJob, 'ja', true)
            runPart(recorder, subJob, 'magic', true)
        end
    end)
    activeBehavior, activeSwitches, profileLevel = savedBehavior, savedSwitches, savedLevel
    if not ok then
        print('[squad] profile for a bot failed: ' .. tostring(err))
    end

    return recorder.list
end

-- (2026-11-27, the user: "a small bots tab in the squads menu ... so they could use the gambits temporarily while in
-- the party") A Rule Set's rules as a bot player's gambit list, the same way a squad mate's chosen set is applied
-- (applyRules), recorded instead of put on a mate. The rules given are already checked for this bot (R.usableRules).
xi.squad.profileFromRules = function(level, rules)
    local recorder = { list = {} }
    function recorder:addGambit(target, condition, action)
        self.list[#self.list + 1] = { target = target, condition = condition, action = action }
    end
    setmetatable(recorder, { __index = function()
        return function() return 0 end
    end })

    local savedBehavior, savedSwitches, savedLevel = activeBehavior, activeSwitches, profileLevel
    activeBehavior, activeSwitches = nil, nil
    profileLevel = level or 1
    local ok, err = pcall(applyRules, recorder, rules or {}, false)
    activeBehavior, activeSwitches, profileLevel = savedBehavior, savedSwitches, savedLevel
    if not ok then
        print('[squad] Rule Set for a bot failed: ' .. tostring(err))
    end

    return recorder.list
end

-- For the automatic tests only: does nothing on a real server, where __SQUAD_TEST does not exist
if rawget(_G, '__SQUAD_TEST') ~= nil then
    __SQUAD_TEST.hooks =
    {
        jobs = jobs, jobIds = jobIds, jobNames = jobNames, squadSpawn = squadSpawn, runPart = runPart, classify = classify,
        behaviorFilter = behaviorFilter, applyRules = applyRules, decodeBehavior = decodeBehavior, commandObj = commandObj,
        setLevel = function(level) profileLevel = level end, setRules = function(data) rulesData = data end,
        ROLES = ROLES, MODES = MODES, SWITCHES = SWITCHES, SW_BIT = SW_BIT, SW_ALL = SW_ALL,
        switchesOf = switchesOf, withBit = withBit, switchSummary = switchSummary, switchForAction = switchForAction,
        chatFight = chatFight, chatWorld = chatWorld, chatHookPlayer = chatHookPlayer,
        skillchainRoles = skillchainRoles, ruleCondition = ruleCondition, -- (Gambits WAR/PLD/RDM/WS batch tests)
        campTick = campTick, camps = camps, -- (community feedback milestone tests: B1, F5-F7)
    }
end

-- 2026-11-19: any error inside a !squad command is written to the log with its traceback (the client only shows "A command error occurred")
if commandObj ~= nil and commandObj.onTrigger ~= nil then
    local innerTrigger = commandObj.onTrigger
    commandObj.onTrigger = function(...)
        local n, args = select('#', ...), { ... }
        local okC, errC = xpcall(function() return innerTrigger(unpack(args, 1, n)) end, debug.traceback)
        if not okC then
            print('[squad] COMMAND ERROR: ' .. tostring(errC):gsub('[{}]', ''):gsub('\n', ' | '))
            error(errC, 0)
        end
    end
end

-- SQUAD_SEAM v2 begin sr_handshake
-- set once, only after the whole file loaded; the profile layer and the window read it to know the hooks survived
SQUAD_SEAM = { version = 2, owners = { base = 0, profile = 1, advanced = 2 }, base = 'v1.15' }
-- the dev handler for the profile layer, reached by a global: the command function is at the engine's limit of 60 upvalues,
-- so the hook inside it must not name `commandObj` (it would be one more)
SQUAD_DEV_CMD = function(...) return commandObj.onTrigger(...) end
-- SQUAD_SEAM v2 end sr_handshake

-- SQUAD_SEAM v1 (handshake): set once, only after the whole file loaded; an add-on reads it to know its hooks survived
SQUAD_SEAM_V1 = { version = 1 }

-- (UI milestone, SV-1) this squad.lua has "!squad reapply <slot>"; gambits_squad.lua reports it to the Gambits editor
-- (hello, capability reapply1) only when this is set and the map server has SquadDismissMate
xi.squad.reapplySlot = true

-- GAMBITS_SEAM v1 (handshake): set once, only after the whole file loaded; Gambits reads it to know its hooks survived
GAMBITS_SEAM = { version = 1 }

return m
