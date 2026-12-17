-----------------------------------
-- Gambits Revamped: the Rune Fencer as DATA. Every row is a gambit line: Target + ONE visible condition + Action from the fixed vocabulary
-- (gown_rows.lua, gown_jobs/G3_pack.lua, gown_jobs/RUN_vocab.lua). Extra tests that only keep a line safe are `guard = true` entries of `when`.
--   line  = 'Target|condition|Action' (the window text; an empty condition reads 'Always'), help = { left half, right half } (one sentence each, 90
--           characters at most), cat = the colour tag of the workbook: movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
-- Levels and names are the server's own (sql/abilities.sql, sql/spell_list.sql); the cap is 75, so Liement, One for All, Crusade and the rest above it
-- are not here. The Rune Fencer is a tank: PLD, RUN, NIN, WAR, DRK is the tank order (gown_common.lua TANK_JOBS).
--
-- Runes: up to three at a time (runes_below n = 3). The ON rune line picks Tenebrae; the other seven are OFF lines in Full: switch one on and put it
-- above Tenebrae to carry that element. Wards: one at a time (Vallation, Valiance, Liement overwrite each other), so every ward line asks lacks_ward.
-- Hate: Flash (45) and Swipe (25) take the foe; with no Provoke of her own the /WAR sub line (OFF) adds it. She engages as the trust AI does.
--
-- Tiers (data keys Beginner / Intermediate / Advanced = Starter / Standard / Full in the window), top row wins:
--   Starter  the safe set: Flash, Vallation, a rune, the weapon skill that only closes a chain, food, the holds.
--   Standard + Swipe, Valiance, Swordplay, Pflug, Lunge, Vivacious Pulse, Regen, Aquaveil, Protect and Shell, the stand in front of the foe, the item lines.
--   Full     + Battuta, Gambit, Phalanx, the other seven runes (OFF), Rayke, Stoneskin, Foil, Elemental Sforzo (OFF), the weapon skill with no damage dealer (OFF).
-----------------------------------
local function row(id, cat, line, hl, hr, o)
    local t, c, a = line:match('^(.-)|(.-)|(.*)$')
    o.id, o.cat, o.line, o.help = id, cat, line, { hl, hr }
    o.label = c ~= '' and (t .. ': ' .. c .. ' ▶ ' .. a) or (t .. ' ▶ ' .. a)
    return o
end

local FIGHT = { cond = 'in_combat', args = { foe = true }, guard = true }
local function lacks(effect) return { cond = 'missing_status', args = { effect = effect }, guard = true } end

local ROWS = {
    -- never use: the first line of every tier, ON
    { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills', on = true, minLevel = 1, ooc = 'both', cat = 'never-use',
      note = 'Weapon skills never use area attacks.',
      target = { rule = 'self' }, when = {}, action = { type = 'ws_no_aoe', args = {} } },

    -- food: when a fight starts, and when the camp starts; never at spawn, load, recall or idle
    row('eat_food', 'item', 'Self|in combat|Eat food', 'Target yourself while in combat.', 'Eats your food for its lasting bonus.',
        { on = true, ooc = 'both', minLevel = 1, keys = { power = 0 }, target = { rule = 'self' },
          when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off', guard = true } }, action = { type = 'eat_food' } }),
    row('eat_food_camp', 'item', 'Self|camp started|Eat food', 'Target yourself once the camp has started.', 'Eats your food for its lasting bonus.',
        { on = true, ooc = 'both', minLevel = 1, keys = { power = 0 }, target = { rule = 'self' },
          when = { { cond = 'camp_started' }, { cond = 'food_worn_off', guard = true } }, action = { type = 'eat_food' } }),

    -- town: nobody casts or buffs (healing and rescue lines are exempt). Turn it off while Besieged with the besieged key.
    row('town_hold', 'other', 'Self|in town|Hold', 'Target yourself while in town.', 'Holds offense so you do not draw hate.',
        { ooc = 'both', minLevel = 1, keys = { besieged = 0 }, target = { rule = 'self' }, when = { { cond = 'in_town' } },
          action = { type = 'hold', args = { scope = 'all' } } }),
    row('camp_wait_foe', 'other', 'Self|camp started|Hold', 'Target yourself once the camp has started.', 'Holds offense until the foe is near the camp.',
        { minLevel = 1, target = { rule = 'self' },
          when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true, guard = true } }, action = { type = 'hold', args = { scope = 'offense' } } }),

    -- placement (the movement rework): when the foe is on her and she is not in front of it, she steps in front (reach 3), so it faces away from the party
    row('tank_hold_front', 'movement', 'Foe: targeting me||Stand 2.5 yalms in front of the foe', 'Target a foe that is attacking you.',
        'Moves in front of the foe so it faces away from the party.',
        { on = true, minLevel = 20, target = { rule = 'foe' },
          when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'is_in_front', args = { who = 'self', of = 'foe' }, neg = true, guard = true } },
          action = { type = 'stand', args = { anchor = 'foe', angle = 0, yalms = 2.5, facing = 'toward_target', tolerance = 20, reach = 3 } } }),

    -- hate: Flash (45) takes the foe back when it is not on her; Swipe (25) is the damage and enmity ability that comes first; Provoke is the /WAR sub (OFF)
    row('flash', 'hate', "Foe: party leader's target|hate not on me|Flash", 'Target the foe the party leader attacks while it is not on you.',
        'Blinds the foe and draws its attention to you.',
        { on = true, minLevel = 45, target = { rule = 'foe' }, when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true } },
          action = { type = 'cast_spell', args = { spell = 'FLASH' } } }),
    row('swipe', 'hate', "Foe: party leader's target|hate not on me|Swipe", 'Target the foe the party leader attacks while it is not on you.',
        'Hits the foe and draws its attention to you.',
        { on = true, minLevel = 25, target = { rule = 'foe' }, when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true } },
          action = { type = 'use_ability', args = { ability = 'SWIPE' } } }),
    row('provoke_sub', 'hate', "Foe: party leader's target|hate not on me|Provoke", 'Target the foe the party leader attacks while it is not on you.',
        'Draws the foe attention to you (WAR sub).',
        { on = false, minLevel = 18, target = { rule = 'foe' },
          when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'sub_job_is', args = { job = 'WAR' }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'PROVOKE' } } }),

    -- heal: Vivacious Pulse (65) heals her
    row('vivacious_pulse', 'heal', 'Self|HP < 50%|Vivacious Pulse', 'Target yourself when HP is below 50%.', 'Restores HP and cures an ailment with your runes.',
        { on = true, minLevel = 65, keys = { hp = 50 }, target = { rule = 'self' }, when = { { cond = 'hp_below', args = { n = '@hp' } } },
          action = { type = 'use_ability', args = { ability = 'VIVACIOUS_PULSE' } } }),

    -- the wards: one at a time (lacks_ward). Valiance (50) is the party ward, Vallation (10) the earlier one
    row('valiance', 'buff', 'Self|lacks a ward|Valiance', 'Target yourself when no Vallation or Valiance is on you.', 'Cuts the damage you take from the foe. It does not reach squad mates.',
        { on = true, minLevel = 50, target = { rule = 'self' }, when = { { cond = 'lacks_ward' }, FIGHT }, action = { type = 'use_ability', args = { ability = 'VALIANCE' } } }),
    row('vallation', 'buff', 'Self|lacks a ward|Vallation', 'Target yourself when no Vallation or Valiance is on you.', 'Cuts the damage you take from the foe.',
        { on = true, minLevel = 10, target = { rule = 'self' }, when = { { cond = 'lacks_ward' }, FIGHT }, action = { type = 'use_ability', args = { ability = 'VALLATION' } } }),

    -- the runes: up to three. Tenebrae is the ON one; the other seven are OFF (Full). The same condition: she carries fewer than three, or fewer than her level allows (RUN_vocab runeCap: 1 below level 35, 2 below 65)
    row('rune_tenebrae', 'buff', 'Self|runes < 3|Tenebrae', 'Target yourself while you carry fewer runes than you can (3 from level 65).', 'Carves a Tenebrae rune: resists light and boosts dark.',
        { on = true, ooc = 'both', minLevel = 5, keys = { runes = 3 }, target = { rule = 'self' }, when = { { cond = 'runes_below', args = { n = 3 } } },
          action = { type = 'use_ability', args = { ability = 'TENEBRAE' } } }),

    -- the PLAYER'S OWN KO ("Party leader: KO'd"): with the squad mate engine patch the mates stay when the master falls. Two lines, one visible condition each
    -- (gown_raise.lua): the foe is nearly dead (25% or less): keep fighting and finish it; the foe is not: let go of it and back off to a spot out of its detection and inside
    -- 18 yalms of the body, so the healer can raise him. Pick another value (50 or 75) in the condition list. On the stock engine the mates despawn and these never run.
    { id = 'ko_hold', label = "Party leader: KO'd and foe HP <= 25% > Keep fighting (hold the mob)", on = true, minLevel = 1, ooc = 'both', cat = 'movement',
      line = "Party leader|KO'd and foe HP <= 25%|Keep fighting (hold the mob)",
      help = { "Your leader is KO'd and the foe is at 25% HP or less: finish it.", "Engages the foe when she is not on it; her other lines run on." },
      targetText = "Party leader",
      conditionSentence = "KO'd and foe HP <= 25%",
      actionName = "Keep fighting (hold the mob)",
      helpLeft = "Your leader is KO'd and the foe is at 25% HP or less: finish it.",
      helpRight = "Engages the foe when she is not on it; her other lines run on.",
      target = { rule = 'ally_leader' },
      when = { { cond = 'leader_ko_foe_le_25' } },
      action = { type = 'ko_hold' } },
    { id = 'ko_back_off', label = "Party leader: KO'd and foe HP > 25% > Back off to a safe spot", on = true, minLevel = 1, ooc = 'both', cat = 'movement',
      line = "Party leader|KO'd and foe HP > 25%|Back off to a safe spot",
      help = { "Your leader is KO'd and the foe is above 25% HP: do not fight on.", "Lets go of the foe and walks out of its detection, within 20 yalms of the body." },
      targetText = "Party leader",
      conditionSentence = "KO'd and foe HP > 25%",
      actionName = "Back off to a safe spot",
      helpLeft = "Your leader is KO'd and the foe is above 25% HP: do not fight on.",
      helpRight = "Lets go of the foe and walks out of its detection, within 20 yalms of the body.",
      target = { rule = 'ally_leader' },
      when = { { cond = 'leader_ko_foe_gt_25' } },
      action = { type = 'ko_back_off' } },
}
for _, r in ipairs({ { 'ignis', 'Ignis', 'fire', 'ice' }, { 'gelus', 'Gelus', 'ice', 'wind' }, { 'flabra', 'Flabra', 'wind', 'earth' }, { 'tellus', 'Tellus', 'earth', 'thunder' },
                     { 'sulpor', 'Sulpor', 'thunder', 'water' }, { 'unda', 'Unda', 'water', 'fire' }, { 'lux', 'Lux', 'light', 'dark' } }) do
    ROWS[#ROWS + 1] = row('rune_' .. r[1], 'buff', 'Self|runes < 3|' .. r[2], 'Target yourself while you carry fewer runes than you can (3 from level 65).',
        'Carves a ' .. r[2] .. ' rune: boosts ' .. r[3] .. ' and resists ' .. r[4] .. '.',
        { on = false, ooc = 'both', minLevel = 5, keys = { runes = 3 }, target = { rule = 'self' }, when = { { cond = 'runes_below', args = { n = 3 } } },
          action = { type = 'use_ability', args = { ability = string.upper(r[2]) } } })
end

local MORE = {
    -- the other abilities, each from its real unlock level
    row('swordplay', 'buff', 'Self|lacks Swordplay|Swordplay', 'Target yourself when you lack Swordplay.', 'Raises your accuracy and evasion.',
        { on = true, minLevel = 20, target = { rule = 'self' }, when = { lacks('SWORDPLAY'), FIGHT }, action = { type = 'use_ability', args = { ability = 'SWORDPLAY' } } }),
    row('pflug', 'buff', 'Self|lacks Pflug|Pflug', 'Target yourself when you lack Pflug.', 'Raises your resistance to what your runes resist.',
        { on = true, minLevel = 40, target = { rule = 'self' }, when = { lacks('PFLUG'), FIGHT }, action = { type = 'use_ability', args = { ability = 'PFLUG' } } }),
    row('battuta', 'buff', 'Self|lacks Battuta|Battuta', 'Target yourself when you lack Battuta.', 'Parries more often and hits back.',
        { on = true, minLevel = 75, target = { rule = 'self' }, when = { lacks('BATTUTA'), FIGHT }, action = { type = 'use_ability', args = { ability = 'BATTUTA' } } }),
    row('lunge', 'nuke', "Foe: party leader's target|runes >= 1|Lunge", 'Target the foe the party leader attacks while you carry a rune.', 'Spends your runes on a magic strike.',
        { on = true, minLevel = 25, target = { rule = 'foe' }, when = { { cond = 'runes_at_least', args = { n = 1 } } }, action = { type = 'use_ability', args = { ability = 'LUNGE' } } }),
    row('gambit', 'enfeeble', "Foe: party leader's target|runes >= 1|Gambit", 'Target the foe the party leader attacks while you carry a rune.',
        'Spends your runes to lower the foe resistance.',
        { on = true, minLevel = 70, target = { rule = 'foe' }, when = { { cond = 'runes_at_least', args = { n = 1 } } }, action = { type = 'use_ability', args = { ability = 'GAMBIT' } } }),
    row('rayke', 'enfeeble', "Foe: party leader's target|runes >= 1|Rayke", 'Target the foe the party leader attacks while you carry a rune.',
        'Spends your runes to lower the foe resistance.',
        { on = false, minLevel = 75, target = { rule = 'foe' }, when = { { cond = 'runes_at_least', args = { n = 1 } } }, action = { type = 'use_ability', args = { ability = 'RAYKE' } } }),
    row('sforzo', 'heal', 'Self|HP < 30%|Elemental Sforzo', 'Target yourself when HP is below 30%.', 'Makes you immune to magic for a short while.',
        { on = false, minLevel = 1, keys = { hp = 30 }, target = { rule = 'self' }, when = { { cond = 'hp_below', args = { n = '@hp' } }, FIGHT },
          action = { type = 'use_ability', args = { ability = 'ELEMENTAL_SFORZO' } } }),

    -- the self buffs and the party buffs (spells)
    row('regen', 'buff', 'Self|lacks Regen|Regen (best)', 'Target yourself when you lack Regen.', 'Restores HP over time with the strongest Regen you know.',
        { on = true, ooc = 'both', minLevel = 23, target = { rule = 'self' }, when = { lacks('REGEN') }, action = { type = 'cast_family', args = { family = 'REGEN' } } }),
    row('aquaveil', 'buff', 'Self|lacks Aquaveil|Aquaveil', 'Target yourself when you lack Aquaveil.', 'Stops a hit from interrupting your spell.',
        { on = true, ooc = 'both', minLevel = 15, target = { rule = 'self' }, when = { lacks('AQUAVEIL') }, action = { type = 'cast_spell', args = { spell = 'AQUAVEIL' } } }),
    row('phalanx', 'buff', 'Self|lacks Phalanx|Phalanx', 'Target yourself when you lack Phalanx.', 'Reduces the damage of every hit you take.',
        { on = true, ooc = 'both', minLevel = 68, target = { rule = 'self' }, when = { lacks('PHALANX') }, action = { type = 'cast_spell', args = { spell = 'PHALANX' } } }),
    row('stoneskin', 'buff', 'Self|lacks Stoneskin|Stoneskin', 'Target yourself when you lack Stoneskin.', 'Absorbs a fixed amount of damage.',
        { on = false, ooc = 'both', minLevel = 55, target = { rule = 'self' }, when = { lacks('STONESKIN') }, action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } }),
    row('foil', 'buff', 'Self|foe readying a move|Foil', 'Target yourself when the foe is readying a move.', 'Weakens the next move that hits you.',
        { on = false, minLevel = 58, target = { rule = 'self' }, when = { { cond = 'foe_readying_move' } }, action = { type = 'cast_spell', args = { spell = 'FOIL' } } }),
    row('protect', 'buff', 'Ally (any)|lacks Protect|Protect (best)', 'Target an ally who lacks Protect.', 'Raises defense with the strongest Protect you know.',
        { on = true, ooc = 'both', minLevel = 20, target = { rule = 'ally_any' }, when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
          action = { type = 'cast_family', args = { family = 'PROTECT' } } }),
    row('shell', 'buff', 'Ally (any)|lacks Shell|Shell (best)', 'Target an ally who lacks Shell.', 'Raises magic defense with the strongest Shell you know.',
        { on = true, ooc = 'both', minLevel = 10, target = { rule = 'ally_any' }, when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
          action = { type = 'cast_family', args = { family = 'SHELL' } } }),

    -- weapon skills: the tank waits for a chain and its magic burst to end (ws_close); with no damage dealer in the party she may fire at TP (OFF)
    row('ws_close', 'ws', "Foe: party leader's target|no skillchain running|Weapon skill", 'Target the foe the party leader attacks once any skillchain and burst have ended.',
        'Uses a weapon skill.',
        { on = true, minLevel = 1, role = 'tank', target = { rule = 'foe' },
          when = { { cond = 'chain_window', args = { max_age = 10 }, neg = true }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true },
                   { cond = 'party_tp', args = { who = 'dd', at_least = 1000, count = 1 }, neg = true, guard = true } },
          action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'GREAT_SWORD', open = true, ladder = {
              { 'GROUND_STRIKE', 250 }, { 'SPINNING_SLASH', 225 }, { 'SICKLE_MOON', 200 }, { 'CRESCENT_MOON', 175 }, { 'FREEZEBITE', 100 },
              { 'FROSTBITE', 70 }, { 'POWER_SLASH', 30 }, { 'HARD_SLASH', 5 } } } } }),
    row('ws_solo', 'ws', "Foe: party leader's target|TP >= 1000 and no damage dealer|Weapon skill", 'Target the foe the party leader attacks with 1000 or more TP and no damage dealer near.',
        'Uses a weapon skill.',
        { on = false, minLevel = 1, role = 'tank', keys = { solo = 1000 }, target = { rule = 'foe' },
          when = { { cond = 'party_has_job', args = { role = 'dd' }, neg = true }, { cond = 'tp_at_least', args = { n = '@solo' }, guard = true } },
          action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'GREAT_SWORD', open = true, ladder = {
              { 'GROUND_STRIKE', 250 }, { 'SPINNING_SLASH', 225 }, { 'SICKLE_MOON', 200 }, { 'CRESCENT_MOON', 175 }, { 'FREEZEBITE', 100 },
              { 'FROSTBITE', 70 }, { 'POWER_SLASH', 30 }, { 'HARD_SLASH', 5 } } } } }),
}
for _, r in ipairs(MORE) do ROWS[#ROWS + 1] = r end

local TIERS = {
    Beginner = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'eat_food', 'eat_food_camp', 'flash', 'vallation', 'rune_tenebrae', 'ws_close' },
    Intermediate = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'camp_wait_foe', 'vivacious_pulse', 'eat_food', 'eat_food_camp', 'tank_hold_front', 'flash', 'swipe',
                     'provoke_sub', 'valiance', 'vallation', 'rune_tenebrae', 'swordplay', 'pflug', 'lunge', 'regen', 'aquaveil', 'protect', 'shell', 'ws_close' },
    Advanced = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'camp_wait_foe', 'vivacious_pulse', 'sforzo', 'foil', 'eat_food', 'eat_food_camp', 'tank_hold_front',
                 'flash', 'swipe', 'provoke_sub', 'valiance', 'vallation', 'rune_tenebrae', 'rune_ignis', 'rune_gelus', 'rune_flabra', 'rune_tellus', 'rune_sulpor', 'rune_unda',
                 'rune_lux', 'swordplay', 'pflug', 'battuta', 'gambit', 'rayke', 'lunge', 'regen', 'aquaveil', 'phalanx', 'stoneskin', 'protect', 'shell', 'ws_close', 'ws_solo' },
}

-- ITEM USE ("Use: Potion as a gambit"): an item from the PLAYER's inventory, on herself. OFF by default, Standard and Full only. With none
-- in the bags the line does not fire; 60 s between two uses of one item.
local ITEM_ROWS
do
    ITEM_ROWS = {
        row('use_hi_potion', 'item', 'Self|HP < 30%|Use: Hi-Potion', 'Target yourself when HP is below 30%.', 'Uses a Hi-Potion from your inventory on herself.',
            { on = false, minLevel = 1, keys = { hp = 30 }, target = { rule = 'self' },
              when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } }, action = { type = 'use_item', args = { item = 'HI_POTION' } } }),
        row('use_echo_drops', 'item', 'Self|status = Silence|Use: Echo Drops', 'Target yourself when you have Silence status.',
            'Uses Echo Drops from your inventory to cure her Silence.',
            { on = false, ooc = 'both', minLevel = 1, target = { rule = 'self' },
              when = { { cond = 'self_has_status', args = { effect = 'SILENCE' } } }, action = { type = 'use_item', args = { item = 'ECHO_DROPS' } } }),
        row('use_antidote', 'item', 'Self|status = Poison|Use: Antidote', 'Target yourself when you have Poison status.',
            'Uses an Antidote from your inventory to cure her Poison.',
            { on = false, ooc = 'both', minLevel = 1, target = { rule = 'self' },
              when = { { cond = 'self_has_status', args = { effect = 'POISON' } } }, action = { type = 'use_item', args = { item = 'ANTIDOTE' } } }),
    }
    for _, r in ipairs(ITEM_ROWS) do ROWS[#ROWS + 1] = r end
    for _, set in ipairs({ 'Intermediate', 'Advanced' }) do
        for i = #ITEM_ROWS, 1, -1 do table.insert(TIERS[set], TIERS[set][1] == 'ws_no_aoe' and 2 or 1, ITEM_ROWS[i].id) end
    end
end

-----------------------------------
-- RUN-PC: the player's own Rune Fencer. A SEPARATE set (the player path reads it): stationary actions only, on what the player already has targeted.
-- No stand, no engage, no face, no pull; the lines that need her rune count (the client reads buffs, not the count) read 'needs runes_at_least (engine
-- only)' and do not fire. Automation is OFF until `!gown player RUN on`.
-----------------------------------
ROWS[#ROWS + 1] = { id = 'sc_partner', label = 'Self: always > Skillchain with the party', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Skillchain with the party', help = { 'Weapon skills are picked and timed to chain with the party.', 'Follows the chain on the foe; off = she picks and times her own.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Skillchain with the party',
    helpLeft = 'Weapon skills are picked and timed to chain with the party.', helpRight = 'Follows the chain on the foe; off = she picks and times her own.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 2, 'sc_partner') end

local PC_ROWS = {
    row('flash', 'hate', 'Foe|hate not on me|Flash', 'Target the foe the party leader attacks while it is not on you.', 'Blinds the foe and draws its attention to you.',
        { on = true, minLevel = 45, target = { rule = 'foe' }, when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true } },
          action = { type = 'cast_spell', args = { spell = 'FLASH' } } }),
    row('swipe', 'hate', 'Foe|hate not on me|Swipe', 'Target the foe the party leader attacks while it is not on you.', 'Hits the foe and draws its attention to you.',
        { on = true, minLevel = 25, target = { rule = 'foe' }, when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true } },
          action = { type = 'use_ability', args = { ability = 'SWIPE' } } }),
    row('vivacious_pulse', 'heal', 'Self|HP < 50%|Vivacious Pulse', 'Target yourself when HP is below 50%.', 'Restores HP and cures an ailment with your runes.',
        { on = true, minLevel = 65, keys = { hp = 50 }, target = { rule = 'self' }, when = { { cond = 'hp_below', args = { n = '@hp' } } },
          action = { type = 'use_ability', args = { ability = 'VIVACIOUS_PULSE' } } }),
    row('valiance', 'buff', 'Self|lacks Valiance|Valiance', 'Target yourself when no Vallation or Valiance is on you.', 'Cuts the damage you take from the foe. It does not reach squad mates.',
        { on = true, minLevel = 50, target = { rule = 'self' },
          when = { lacks('VALIANCE'), lacks('VALLATION'), lacks('LIEMENT'), { cond = 'in_combat', guard = true } }, action = { type = 'use_ability', args = { ability = 'VALIANCE' } } }),
    row('vallation', 'buff', 'Self|lacks Vallation|Vallation', 'Target yourself when no Vallation or Valiance is on you.', 'Cuts the damage you take from the foe.',
        { on = true, minLevel = 10, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'VALLATION' } }, lacks('VALIANCE'), lacks('LIEMENT'), { cond = 'in_combat', guard = true } },
          action = { type = 'use_ability', args = { ability = 'VALLATION' } } }),
    row('rune_tenebrae', 'buff', 'Self|lacks Tenebrae|Tenebrae', 'Target yourself when you lack a Tenebrae rune.', 'Carves a Tenebrae rune: resists light and boosts dark.',
        { on = true, ooc = 'both', minLevel = 5, target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'TENEBRAE' } } },
          action = { type = 'use_ability', args = { ability = 'TENEBRAE' } } }),
    row('swordplay', 'buff', 'Self|lacks Swordplay|Swordplay', 'Target yourself when you lack Swordplay.', 'Raises your accuracy and evasion.',
        { on = true, minLevel = 20, target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'SWORDPLAY' } }, { cond = 'in_combat', guard = true } },
          action = { type = 'use_ability', args = { ability = 'SWORDPLAY' } } }),
    row('pflug', 'buff', 'Self|lacks Pflug|Pflug', 'Target yourself when you lack Pflug.', 'Raises your resistance to what your runes resist.',
        { on = true, minLevel = 40, target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'PFLUG' } }, { cond = 'in_combat', guard = true } },
          action = { type = 'use_ability', args = { ability = 'PFLUG' } } }),
    row('battuta', 'buff', 'Self|lacks Battuta|Battuta', 'Target yourself when you lack Battuta.', 'Parries more often and hits back.',
        { on = true, minLevel = 75, target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'BATTUTA' } }, { cond = 'in_combat', guard = true } },
          action = { type = 'use_ability', args = { ability = 'BATTUTA' } } }),
    row('regen', 'buff', 'Self|lacks Regen|Regen (best)', 'Target yourself when you lack Regen.', 'Restores HP over time with the strongest Regen you know.',
        { on = true, ooc = 'both', minLevel = 23, target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'REGEN' } } },
          action = { type = 'cast_family', args = { family = 'REGEN' } } }),
    row('phalanx', 'buff', 'Self|lacks Phalanx|Phalanx', 'Target yourself when you lack Phalanx.', 'Reduces the damage of every hit you take.',
        { on = true, ooc = 'both', minLevel = 68, target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'PHALANX' } } },
          action = { type = 'cast_spell', args = { spell = 'PHALANX' } } }),
    row('ws_close', 'ws', 'Foe|no skillchain running|Weapon skill', 'Target the foe the party leader attacks once any skillchain and burst have ended.', 'Uses a weapon skill.',
        { on = true, minLevel = 1, target = { rule = 'foe' },
          when = { { cond = 'chain_window', args = { max_age = 10 }, neg = true }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true },
                   { cond = 'party_tp', args = { who = 'dd', at_least = 1000, count = 1 }, neg = true, guard = true } },
          action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'GREAT_SWORD', open = true, ladder = {
              { 'GROUND_STRIKE', 250 }, { 'SPINNING_SLASH', 225 }, { 'SICKLE_MOON', 200 }, { 'CRESCENT_MOON', 175 }, { 'FREEZEBITE', 100 },
              { 'FROSTBITE', 70 }, { 'POWER_SLASH', 30 }, { 'HARD_SLASH', 5 } } } } }),
}

local PC_TIERS = {
    Beginner = { 'flash', 'vallation', 'rune_tenebrae', 'ws_close' },
    Intermediate = { 'flash', 'swipe', 'vivacious_pulse', 'valiance', 'vallation', 'rune_tenebrae', 'swordplay', 'pflug', 'regen', 'ws_close' },
    Advanced = { 'flash', 'swipe', 'vivacious_pulse', 'valiance', 'vallation', 'rune_tenebrae', 'swordplay', 'pflug', 'battuta', 'regen', 'phalanx', 'ws_close' },
}

-- Never Use and the item lines of the PC list: the same lines as the mate list. Never Use is the first, ON line (where the list has a weapon skill line);
-- the item lines are OFF, Standard and Full only, from your own bag (the client types /item, no chat line).
do
    local function copy(t)
        if type(t) ~= 'table' then return t end
        local o = {}
        for k, v in pairs(t) do o[k] = copy(v) end
        return o
    end

    local first = true
    if first then
        PC_ROWS[#PC_ROWS + 1] = copy(ROWS[1])
        for _, ids in pairs(PC_TIERS) do table.insert(ids, 1, 'ws_no_aoe') end
    end
    for _, r in ipairs(ITEM_ROWS) do PC_ROWS[#PC_ROWS + 1] = copy(r) end
    for _, set in ipairs({ 'Intermediate', 'Advanced' }) do
        for i = #ITEM_ROWS, 1, -1 do table.insert(PC_TIERS[set], first and 2 or 1, ITEM_ROWS[i].id) end
    end
end

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
