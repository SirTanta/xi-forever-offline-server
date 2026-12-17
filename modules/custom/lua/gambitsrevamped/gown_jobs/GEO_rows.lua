-----------------------------------
-- Gambits Revamped: the Geomancer as DATA. Every row is a gambit line: Target + ONE visible condition + Action from the fixed vocabulary
-- (gown_rows.lua, gown_jobs/G3_pack.lua, gown_jobs/GEO_vocab.lua). Extra tests that only keep a line safe are `guard = true` entries of `when`.
--   line  = 'Target|condition|Action' (the window text; an empty condition reads 'Always'), help = { left half, right half } (one sentence each, 90
--           characters at most), cat = the colour tag of the workbook: movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
-- Levels and names are the server's own (sql/spell_list.sql, sql/abilities.sql); the cap is 75, so Indi-Haste, Geo-Frailty, Fira II and the rest above it
-- are not here. Bubbles: an Indi spell is the aura on HER (effect Colure Active, one at a time, it follows her), a Geo spell makes the LUOPAN (a pet, one
-- at a time) at the foe or at her feet. So the Indi lines ask "lacks Colure Active" and the Geo lines ask "no Luopan".
--
-- Placement is a line like any other: bubble_spot stands her in the middle of the fighters, inside 5.5 yalms of each. An Indi or Geo aura reaches 6 yalms
-- plus the target's hitbox (status_effect_container.cpp, already tested by distance for trusts), NOT 10: the mages' line at 11, or a fixed 6 behind the
-- tank, is out of reach of the damage dealers at the foe. The Geomancer has no healing spell of her own: the cure line is the WHM sub (OFF where the sub is not WHM).
--
-- Tiers (data keys Beginner / Intermediate / Advanced = Starter / Standard / Full in the window), top row wins:
--   Starter  the safe set: one Indi, one Geo, Full Circle when the fight is over, the WHM sub cure, food, the holds.
--   Standard + the stand behind the tank, Geo-Slow, nukes behind the hate gate, Aspir, the item lines.
--   Full     + Bolster, Life Cycle, Indi-Refresh, Geo-Paralysis, Geo-Torpor (the last three OFF).
-----------------------------------
local function row(id, cat, line, hl, hr, o)
    local t, c, a = line:match('^(.-)|(.-)|(.*)$')
    o.id, o.cat, o.line, o.help = id, cat, line, { hl, hr }
    o.label = c ~= '' and (t .. ': ' .. c .. ' ▶ ' .. a) or (t .. ' ▶ ' .. a)
    return o
end

local TANK = { cond = 'holds_hate', args = { who = 'tank', or_nobody = true }, guard = true }      -- "Foe: targeting an ally": the tank holds the foe (hate level A)
local FIGHT = { cond = 'in_combat', args = { foe = true }, guard = true }
local NUKES = { 'THUNDER_III', 'BLIZZARD_III', 'FIRE_III', 'AERO_III', 'WATER_III', 'STONE_III', 'THUNDER_II', 'BLIZZARD_II', 'FIRE_II', 'AERO_II',
                'WATER_II', 'STONE_II', 'THUNDER', 'BLIZZARD', 'FIRE', 'AERO', 'WATER', 'STONE' }

local ROWS = {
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

    -- hate: back off heavy actions while the foe is on her, and as soon as another member starts to gain hate
    row('hate_back_off', 'hate', 'Self|hate on me|Hold', 'Target yourself while the foe is on you.', 'Holds offense so you do not draw hate.',
        { minLevel = 1, target = { rule = 'self' }, when = { { cond = 'holds_hate', args = { who = 'self' } } }, action = { type = 'hold', args = { scope = 'heavy' } } }),
    row('hate_close', 'hate', 'Self|hate rising|Hold', 'Target yourself while another member is gaining hate on the foe.', 'Holds offense so you do not draw hate.',
        { minLevel = 1, target = { rule = 'self' }, when = { { cond = 'foe_hate_rising' } }, action = { type = 'hold', args = { scope = 'heavy' } } }),
    row('camp_wait_foe', 'other', 'Self|camp started|Hold', 'Target yourself once the camp has started.', 'Holds offense until the foe is near the camp.',
        { minLevel = 1, target = { rule = 'self' },
          when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true, guard = true } }, action = { type = 'hold', args = { scope = 'offense' } } }),

    -- the WHM sub: Cure on the most hurt ally (the Geomancer has none of her own); the sub level is half the main
    row('cure_sub', 'heal', 'Ally (lowest HP)|HP < 60%|Cure (best)', 'Target an ally with less than 60% HP.', 'Restores HP with the strongest Cure you know.',
        { on = true, ooc = 'both', minLevel = 2, keys = { hp = 60 }, target = { rule = 'ally_lowest_hp' },
          when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'sub_job_is', args = { job = 'WHM' }, guard = true } },
          action = { type = 'cast_family', args = { family = 'CURE' } } }),

    -- placement: the middle of the fighters, inside 5.5 yalms of each (aura 6 yalms minus a half yard of margin), so the Indi aura reaches the tank and the damage
    -- dealers (AI_RANGE_ASSUMPTIONS.md fix 2: a fixed 6 behind the tank left the damage dealers at the foe outside the aura). Retail range only.
    row('bubble_spot', 'movement', 'Ally: tank|in combat|Stand in the middle of the fighters, within 6 yalms', 'Target the tank while in combat.',
        'Moves to the middle of the fighters, within 6 yalms of each, so the Indi reaches them.',
        { on = true, minLevel = 1, target = { rule = 'ally_tank' }, when = { { cond = 'in_combat' } },
          action = { type = 'stand', args = { angle = 'fighters', radius = 6, margin = 0.5 } } }),

    -- the Indi bubble: one aura on her at a time (Colure Active). Fury (attack, 34) first, Regen (15) before it; Refresh (30) is for a party of mages (OFF)
    row('indi_fury', 'buff', 'Self|lacks Colure Active|Indi-Fury', 'Target yourself when no Indi spell is on you.', 'Wraps the party around you in an attack bonus.',
        { on = true, ooc = 'both', minLevel = 34, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'COLURE_ACTIVE' } } }, action = { type = 'cast_spell', args = { spell = 'Indi-Fury' } } }),
    row('indi_regen', 'buff', 'Self|lacks Colure Active|Indi-Regen', 'Target yourself when no Indi spell is on you.', 'Wraps the party around you in Regen.',
        { on = true, ooc = 'both', minLevel = 15, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'COLURE_ACTIVE' } } }, action = { type = 'cast_spell', args = { spell = 'Indi-Regen' } } }),
    row('indi_refresh', 'buff', 'Self|lacks Colure Active|Indi-Refresh', 'Target yourself when no Indi spell is on you.', 'Wraps the party around you in Refresh for the mages.',
        { on = false, ooc = 'both', minLevel = 30, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'COLURE_ACTIVE' } } }, action = { type = 'cast_spell', args = { spell = 'Indi-Refresh' } } }),

    -- Bolster (a two-hour class ability, recast 3600): the next bubble is stronger. It was spent on the first combat tick, before any Geo spell was even
    -- tried; it stays ON and now waits until the tank holds the foe (the Geo rows below are behind the same test).
    row('bolster', 'buff', 'Self|no Luopan|Bolster', 'Target yourself when your Luopan is not out.', 'Strengthens the next Geo spell you cast.',
        { on = true, minLevel = 1, target = { rule = 'self' },
          when = { { cond = 'luopan_out', neg = true }, FIGHT, TANK, { cond = 'missing_status', args = { effect = 'BOLSTER' }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'BOLSTER' } } }),

    -- the Geo bubble on the foe: one Luopan at a time. Slow (52) first, then Paralysis, Torpor (OFF), Poison (5) as the line for a young Geomancer
    row('geo_slow', 'enfeeble', 'Foe: targeting an ally|no Luopan|Geo-Slow', 'Target a foe that is attacking an ally while your Luopan is not out.',
        'Raises a Luopan at the foe that slows everything inside it.',
        { on = true, minLevel = 52, target = { rule = 'foe' }, when = { TANK, { cond = 'luopan_out', neg = true } },
          action = { type = 'cast_spell', args = { spell = 'Geo-Slow' } } }),
    row('geo_paralysis', 'enfeeble', 'Foe: targeting an ally|no Luopan|Geo-Paralysis', 'Target a foe that is attacking an ally while your Luopan is not out.',
        'Raises a Luopan at the foe that paralyzes everything inside it.',
        { on = false, minLevel = 72, target = { rule = 'foe' }, when = { TANK, { cond = 'luopan_out', neg = true } },
          action = { type = 'cast_spell', args = { spell = 'Geo-Paralysis' } } }),
    row('geo_torpor', 'enfeeble', 'Foe: targeting an ally|no Luopan|Geo-Torpor', 'Target a foe that is attacking an ally while your Luopan is not out.',
        'Raises a Luopan at the foe that lowers the evasion of everything inside it.',
        { on = false, minLevel = 56, target = { rule = 'foe' }, when = { TANK, { cond = 'luopan_out', neg = true } },
          action = { type = 'cast_spell', args = { spell = 'Geo-Torpor' } } }),
    row('geo_poison', 'enfeeble', 'Foe: targeting an ally|no Luopan|Geo-Poison', 'Target a foe that is attacking an ally while your Luopan is not out.',
        'Raises a Luopan at the foe that poisons everything inside it.',
        { on = true, minLevel = 5, target = { rule = 'foe' }, when = { TANK, { cond = 'luopan_out', neg = true } },
          action = { type = 'cast_spell', args = { spell = 'Geo-Poison' } } }),

    -- the Luopan lives until it is dismissed: out of a fight, Full Circle takes it back (the bubble is spent, the next one is fresh)
    row('full_circle', 'pet', 'Self|out of combat|Full Circle', 'Target yourself while out of combat.', 'Dismisses your Luopan.',
        { on = true, ooc = true, minLevel = 5, target = { rule = 'self' },
          when = { { cond = 'in_combat', args = { foe = true }, neg = true }, { cond = 'luopan_out', guard = true } },
          action = { type = 'use_ability', args = { ability = 'FULL_CIRCLE' } } }),
    -- Life Cycle (50): ships ON as before. Retail Life Cycle may spend the Geomancer's HP to heal the Luopan (FFXI-MEMORY, the ability script is not in this
    -- repo), which would make this row backwards. The direction check is its own issue; the row is not changed from memory.
    row('life_cycle', 'heal', 'Self|HP < 30%|Life Cycle', 'Target yourself when HP is below 30%.', 'Trades the HP of your Luopan for your own.',
        { on = true, minLevel = 50, keys = { hp = 30 }, target = { rule = 'self' },
          when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'luopan_out', guard = true } }, action = { type = 'use_ability', args = { ability = 'LIFE_CYCLE' } } }),

    -- the nukes: tier III, II, I, the first element she can cast; behind the hate gate (the tank holds the foe) and with MP to spare
    row('nuke', 'nuke', 'Foe: targeting an ally|MP > 40%|Nuke (best)', 'Target a foe that is attacking an ally while your MP is above 40%.',
        'Casts the strongest elemental spell you know.',
        { on = true, minLevel = 4, keys = { mp = 40 }, target = { rule = 'foe' }, when = { TANK, { cond = 'mp_above', args = { n = '@mp' } } },
          action = { type = 'cast_spell', args = { spells = NUKES } } }),
    row('aspir', 'nuke', 'Foe: targeting an ally|MP < 30%|Aspir', 'Target a foe that is attacking an ally while your MP is below 30%.', 'Drains MP from the foe.',
        { on = true, minLevel = 30, keys = { mp = 30 }, target = { rule = 'foe' }, when = { TANK, { cond = 'mp_below', args = { n = '@mp' } } },
          action = { type = 'cast_spell', args = { spell = 'ASPIR' } } }),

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

local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'eat_food', 'eat_food_camp', 'cure_sub', 'indi_fury', 'indi_regen', 'geo_poison', 'full_circle' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'eat_food', 'eat_food_camp', 'bubble_spot', 'cure_sub', 'indi_fury',
                     'indi_regen', 'geo_slow', 'geo_poison', 'full_circle', 'aspir', 'nuke' },
    Advanced = { 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'eat_food', 'eat_food_camp', 'bubble_spot', 'life_cycle', 'cure_sub', 'indi_fury',
                 'indi_regen', 'indi_refresh', 'bolster', 'geo_slow', 'geo_paralysis', 'geo_torpor', 'geo_poison', 'full_circle', 'aspir', 'nuke' },
}

-- ITEM USE ("A mage can have Use: Potion as a gambit"): an item from the PLAYER's inventory, on herself. OFF by default, Standard and Full
-- only. With none in the bags the line does not fire; 60 s between two uses of one item. The Ether is the mages' own.
local ITEM_ROWS
do
    ITEM_ROWS = {
        row('use_hi_potion', 'item', 'Self|HP < 30%|Use: Hi-Potion', 'Target yourself when HP is below 30%.', 'Uses a Hi-Potion from your inventory on herself.',
            { on = false, minLevel = 1, keys = { hp = 30 }, target = { rule = 'self' },
              when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } }, action = { type = 'use_item', args = { item = 'HI_POTION' } } }),
        row('use_ether', 'item', 'Self|MP < 30%|Use: Ether', 'Target yourself when MP is below 30%.', 'Uses an Ether from your inventory on herself.',
            { on = false, minLevel = 1, keys = { mp = 30 }, target = { rule = 'self' },
              when = { { cond = 'self_mp_below', args = { key = 'mp', default = 30 } } }, action = { type = 'use_item', args = { item = 'ETHER' } } }),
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
-- GEO-PC: the player's own Geomancer. A SEPARATE set (the player path reads it): stationary actions only, on what the player already has targeted. No
-- stand, no engage, no face, no pull; the lines that need her Luopan (the client cannot see a pet) read 'needs luopan_out (engine only)' and do not fire.
-- Automation is OFF until `!gown player GEO on`.
-----------------------------------
local PC_ROWS = {
    row('indi_fury', 'buff', 'Self|lacks Colure Active|Indi-Fury', 'Target yourself when no Indi spell is on you.', 'Wraps the party around you in an attack bonus.',
        { on = true, ooc = 'both', minLevel = 34, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'COLURE_ACTIVE' } } }, action = { type = 'cast_spell', args = { spell = 'Indi-Fury' } } }),
    row('indi_regen', 'buff', 'Self|lacks Colure Active|Indi-Regen', 'Target yourself when no Indi spell is on you.', 'Wraps the party around you in Regen.',
        { on = true, ooc = 'both', minLevel = 15, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'COLURE_ACTIVE' } } }, action = { type = 'cast_spell', args = { spell = 'Indi-Regen' } } }),
    row('indi_refresh', 'buff', 'Self|lacks Colure Active|Indi-Refresh', 'Target yourself when no Indi spell is on you.', 'Wraps the party around you in Refresh for the mages.',
        { on = false, ooc = 'both', minLevel = 30, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'COLURE_ACTIVE' } } }, action = { type = 'cast_spell', args = { spell = 'Indi-Refresh' } } }),
    row('cure_sub', 'heal', 'Ally (lowest HP)|HP < 60%|Cure (best)', 'Target an ally with less than 60% HP.', 'Restores HP with the strongest Cure you know.',
        { on = true, ooc = 'both', minLevel = 2, keys = { hp = 60 }, target = { rule = 'ally_lowest_hp', args = { range = 20 } },
          when = { { cond = 'hp_below', args = { n = '@hp' } } }, action = { type = 'cast_family', args = { family = 'CURE' } } }),
    row('nuke', 'nuke', 'Foe|MP > 40%|Nuke (best)', 'Target the foe the party leader attacks while your MP is above 40%.', 'Casts the strongest elemental spell you know.',
        { on = true, minLevel = 4, keys = { mp = 40 }, target = { rule = 'foe' }, when = { { cond = 'mp_above', args = { n = '@mp' } } },
          action = { type = 'cast_spell', args = { spells = NUKES } } }),
    row('bolster', 'buff', 'Self|lacks Bolster|Bolster', 'Target yourself when you lack Bolster.', 'Strengthens the next Geo spell you cast.',
        { on = true, minLevel = 1, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'BOLSTER' } }, { cond = 'in_combat', guard = true } },
          action = { type = 'use_ability', args = { ability = 'BOLSTER' } } }),
}

local PC_TIERS = {
    Beginner = { 'indi_fury', 'indi_regen' },
    Intermediate = { 'cure_sub', 'indi_fury', 'indi_regen', 'indi_refresh', 'nuke' },
    Advanced = { 'cure_sub', 'indi_fury', 'indi_regen', 'indi_refresh', 'bolster', 'nuke' },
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

    local first = false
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
