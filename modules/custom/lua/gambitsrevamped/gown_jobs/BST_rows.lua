-----------------------------------
-- Gambits Revamped: the Beastmaster as DATA (gambit lines). Pet and jug handling is lines: Call Beast, Pet: Fight, Reward, Snarl, Ready, Familiar.
-- Words the Core does not have are in gown_jobs/BST_vocab.lua (the shared G2 kit, gown_jobs/G2_kit.lua). The pet calls are Squads' own C++ pet
-- functions (feature detected): a mate pet line does nothing, and says so once, in a build that lacks them.
-- Charm is never a line (a mate never charms by itself). Pull lines are not part of this set (see docs/PASSDOWN_G2_JOBS.md).
--   * a row is Target + ONE condition + an action; the other tests the line needs live with the action (args.guard) or are `hidden = true` entries of
--     `when` (the editor shows one condition). Every row carries `cat` (the kind of line the workbook colours: movement, item, heal, buff, song, hate, ws,
--     nuke, enfeeble, pet, never-use, speech, other), `helpLeft` (target + condition, one sentence) and `helpRight` (the action, one sentence)
--   * Starter = a safe small set, Standard = solid play, Full = everything (data keys Beginner / Intermediate / Advanced)
--   * movement is placement lines (stand: anchor, side, yalms in 0.5 steps, next to, apart) and camp lines; nothing here moves the human player
--   * items come from the player's inventory (use_item, 60 s between two uses), OFF by default, Standard and Full only
--   * levels are the real unlock levels of the server's own tables (gown_g2_data.lua, from the server SQL: level 75 cap, era abilities and spells)
--   * the PC set (`pc`) is the player's own Gambit List: stationary actions only (spells, abilities, weapon skills on the target you already have); a
--     line that needs something the client cannot read says `needs` and never fires for the player
-----------------------------------
local ROWS = {
    { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills (Cyclone, Circle Blade, Shockwave ...)', cat = 'never-use', minLevel = 1, ooc = 'both',
      targetText = 'Never Use', conditionSentence = '', actionName = 'Area of Effect Weapon Skills',
      helpLeft = 'Never use area weapon skills; this switch is ON until you turn it off.',
      helpRight = 'Keeps weapon skills to one foe (no Cyclone, Circle Blade ...).',
      target = { rule = 'self' },
      action = { type = 'ws_no_aoe' } },

    { id = 'town_hold', label = 'Self: in town > Hold', cat = 'other', minLevel = 1, ooc = 'both', keys = { besieged = 0 },
      targetText = 'Self', conditionSentence = 'in town', actionName = 'Hold',
      helpLeft = 'Target yourself while you are in town.',
      helpRight = 'Nobody casts or buffs in town; heals still go out.',
      target = { rule = 'self' },
      when = { { cond = 'in_town' } },
      action = { type = 'hold', args = { scope = 'all' } } },

    { id = 'hate_back_off', label = 'Self: hate on me > Hold', cat = 'hate', minLevel = 1,
      targetText = 'Self', conditionSentence = 'hate on me', actionName = 'Hold',
      helpLeft = 'Target yourself while the foe is on you.',
      helpRight = 'Holds heavy actions until the foe is off you.',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'hold', args = { scope = 'heavy' } } },

    { id = 'hate_close', label = 'Self: hate rising > Hold', cat = 'hate', minLevel = 1,
      targetText = 'Self', conditionSentence = 'hate rising', actionName = 'Hold',
      helpLeft = 'Target yourself while another member gains hate on the foe.',
      helpRight = 'Holds heavy actions for a few seconds.',
      target = { rule = 'self' },
      when = { { cond = 'foe_hate_rising' } },
      action = { type = 'hold', args = { scope = 'heavy' } } },

    { id = 'camp_wait_foe', label = 'Self: camp started > Hold', cat = 'movement', minLevel = 1,
      targetText = 'Self', conditionSentence = 'camp started', actionName = 'Hold',
      helpLeft = 'Target yourself once the camp has started.',
      helpRight = 'Holds all offense until a foe is within 12 yalms of the camp.',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true, hidden = true } },
      action = { type = 'hold', args = { scope = 'offense' } } },

    { id = 'camp_stand', label = 'Camp spot: camp started > Stay at the camp spot', cat = 'movement', minLevel = 1, ooc = true,
      targetText = 'Camp spot', conditionSentence = 'camp started', actionName = 'Stay at the camp spot',
      helpLeft = 'Target the camp spot once the camp has started.',
      helpRight = 'Walks back to within 6 yalms of the camp spot.',
      target = { rule = 'camp_spot' },
      when = { { cond = 'camp_started' } },
      action = { type = 'stand_at', args = { yalms = 6, guard = { { cond = 'at_camp', args = { n = 6 }, neg = true } } } } },

    { id = 'eat_food', label = 'Self: in combat > Eat food', cat = 'item', minLevel = 1, ooc = 'both', keys = { power = 0 },
      targetText = 'Self', conditionSentence = 'in combat', actionName = 'Eat food',
      helpLeft = 'Target yourself when a fight starts.',
      helpRight = 'Eats your food if the last meal has worn off.',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'eat_food', args = { guard = { { cond = 'food_worn_off' } } } } },

    { id = 'eat_food_camp', label = 'Self: camp started > Eat food', cat = 'item', minLevel = 1, ooc = 'both', keys = { power = 0 },
      targetText = 'Self', conditionSentence = 'camp started', actionName = 'Eat food',
      helpLeft = 'Target yourself once the camp has started.',
      helpRight = 'Eats your food if the last meal has worn off.',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' } },
      action = { type = 'eat_food', args = { guard = { { cond = 'food_worn_off' } } } } },

    { id = 'assist_engage', label = 'Foe: targeting an ally > Engage', cat = 'movement', minLevel = 1, keys = { wait = 3 },
      targetText = 'Foe: targeting an ally', conditionSentence = '', actionName = 'Engage',
      helpLeft = 'Target the foe the tank is fighting once the tank holds it.',
      helpRight = 'Engages the foe and fights in melee.',
      target = { rule = 'foe_of_tank' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 }, hidden = true } },
      action = { type = 'engage' } },

    { id = 'behind_foe_bst', label = "Foe: targeting an ally > Stand at the foe's side", cat = 'movement', minLevel = 1,
      targetText = 'Foe: targeting an ally', conditionSentence = '', actionName = "Stand at the foe's side",
      helpLeft = 'Target the foe while the tank holds it in front.',
      helpRight = "Moves to the foe's side so the tank keeps the front.",
      target = { rule = 'foe' },
      when = { { cond = 'foe_held', hidden = true }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 }, hidden = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 'flank_left', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = 3 } } },

    { id = 'call_beast', label = 'Self: no pet > Call Beast', cat = 'pet', minLevel = 23, ooc = 'both',
      targetText = 'Self', conditionSentence = 'no pet', actionName = 'Call Beast',
      helpLeft = 'Target yourself while you have no pet.',
      helpRight = 'Calls the best jug pet for your level.',
      target = { rule = 'self' },
      when = { { cond = 'no_pet' } },
      action = { type = 'pet_summon', args = { kind = 'jug' } } },

    { id = 'pet_fight', label = 'Foe: targeting an ally: I have a pet > Pet: Fight', cat = 'pet', minLevel = 1,
      targetText = 'Foe: targeting an ally', conditionSentence = 'I have a pet', actionName = 'Pet: Fight',
      helpLeft = 'Target the foe the tank holds while you have a pet.',
      helpRight = 'Sends your pet at the foe.',
      target = { rule = 'foe' },
      when = { { cond = 'has_pet' } },
      action = { type = 'pet_attack', args = { guard = { { cond = 'holds_hate', args = { who = 'tank' } } } } } },

    { id = 'reward', label = 'Pet: HP < 50% > Reward', cat = 'pet', minLevel = 12, ooc = 'both', keys = { hp = 50 },
      targetText = 'Pet', conditionSentence = 'HP < 50%', actionName = 'Reward',
      helpLeft = 'Target your pet when its HP is under 50%.',
      helpRight = 'Heals the pet (30% of its HP, once every 90 s).',
      target = { rule = 'self_pet' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'pet_tend' } },

    { id = 'snarl', label = 'Self: hate on me > Snarl', cat = 'hate', minLevel = 45,
      targetText = 'Self', conditionSentence = 'hate on me', actionName = 'Snarl',
      helpLeft = 'Target yourself while the foe is on you.',
      helpRight = 'Uses Snarl.',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'use_ability', args = { ability = 'SNARL' } } },

    { id = 'pet_ready', label = 'Foe: targeting an ally: I have a pet > Pet: Ready', cat = 'pet', on = false, minLevel = 25,
      targetText = 'Foe: targeting an ally', conditionSentence = 'I have a pet', actionName = 'Pet: Ready',
      helpLeft = 'Target the foe the tank holds while you have a pet.',
      helpRight = 'Has the pet use a Ready move (needs a call this build lacks; does nothing yet).',
      needs = "a call that makes a mate's pet use a Ready move",
      target = { rule = 'foe' },
      when = { { cond = 'has_pet' } },
      action = { type = 'pet_ready', args = { guard = { { cond = 'holds_hate', args = { who = 'tank' } } } } } },

    { id = 'familiar', label = 'Self: pet HP < 25% > Familiar', cat = 'pet', on = false, minLevel = 1, keys = { hp = 25 },
      targetText = 'Self', conditionSentence = 'pet HP < 25%', actionName = 'Familiar',
      helpLeft = "Target yourself when your pet's HP is under 25%.",
      helpRight = 'Uses Familiar (two-hour). Off by default.',
      target = { rule = 'self' },
      when = { { cond = 'pet_hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'FAMILIAR' } } },

    { id = 'ws', label = 'Foe: targeting an ally: TP >= 1000 > Weapon skill (best)', cat = 'ws', minLevel = 1, keys = { tp = 1000 },
      targetText = 'Foe: targeting an ally', conditionSentence = 'TP >= 1000', actionName = 'Weapon skill (best)',
      helpLeft = 'Target the foe the tank holds when your TP is 1000 or more.',
      helpRight = 'Uses the best weapon skill your skill allows.',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = '@tp' } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'DECIMATION', 240, 'AXE' }, { 'MISTRAL_AXE', 225, 'AXE' }, { 'CALAMITY', 200, 'AXE' }, { 'RAMPAGE', 175, 'AXE' }, { 'SPINNING_AXE', 150, 'AXE' }, { 'AVALANCHE_AXE', 100, 'AXE' }, { 'GALE_AXE', 70, 'AXE' }, { 'SMASH_AXE', 40, 'AXE' }, { 'RAGING_AXE', 5, 'AXE' } }, guard = { { cond = 'holds_hate', args = { who = 'tank' } } } } } },

    { id = 'utsusemi_sub', label = 'Self: lacks Shadows > Utsusemi', cat = 'buff', minLevel = 24, ooc = 'both', sub = 'NIN',
      targetText = 'Self', conditionSentence = 'lacks Shadows', actionName = 'Utsusemi',
      helpLeft = 'Target yourself when no shadows are up (NIN sub).',
      helpRight = 'Casts the best Utsusemi the sub level allows.',
      target = { rule = 'self' },
      when = { { cond = 'no_shadows' }, { cond = 'sub_job_is', args = { job = 'NIN' }, hidden = true } },
      action = { type = 'family', args = { spells = { 'UTSUSEMI_NI', 'UTSUSEMI_ICHI' } } } },

    { id = 'cure_sub', label = 'Ally: lowest HP: HP < 50% > Cure (best)', cat = 'heal', on = false, minLevel = 18, ooc = 'both', sub = 'WHM', keys = { hp = 50 },
      targetText = 'Ally: lowest HP', conditionSentence = 'HP < 50%', actionName = 'Cure (best)',
      helpLeft = 'Target the ally with the lowest HP under 50% (WHM sub).',
      helpRight = 'Casts the smallest Cure that covers it, up to Cure II.',
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'cast_family', args = { family = 'CURE', cap = 2 } } },

    { id = 'use_hi_potion', label = 'Self: HP < 30% > Use: Hi-Potion', cat = 'item', on = false, minLevel = 1, keys = { hp = 30 },
      targetText = 'Self', conditionSentence = 'HP < 30%', actionName = 'Use: Hi-Potion',
      helpLeft = 'Target yourself when your HP is under 30%.',
      helpRight = 'Uses a Hi-Potion from your inventory (60 s between uses).',
      target = { rule = 'self' },
      when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } },
      action = { type = 'use_item', args = { item = 'HI_POTION' } } },

    { id = 'use_echo_drops', label = 'Self: status = Silence > Use: Echo Drops', cat = 'item', on = false, minLevel = 1, ooc = 'both',
      targetText = 'Self', conditionSentence = 'status = Silence', actionName = 'Use: Echo Drops',
      helpLeft = 'Target yourself when you are silenced.',
      helpRight = 'Uses Echo Drops from your inventory (60 s between uses).',
      target = { rule = 'self' },
      when = { { cond = 'self_has_status', args = { effect = 'SILENCE' } } },
      action = { type = 'use_item', args = { item = 'ECHO_DROPS' } } },

    { id = 'use_antidote', label = 'Self: status = Poison > Use: Antidote', cat = 'item', on = false, minLevel = 1, ooc = 'both',
      targetText = 'Self', conditionSentence = 'status = Poison', actionName = 'Use: Antidote',
      helpLeft = 'Target yourself when you are poisoned.',
      helpRight = 'Uses an Antidote from your inventory (60 s between uses).',
      target = { rule = 'self' },
      when = { { cond = 'self_has_status', args = { effect = 'POISON' } } },
      action = { type = 'use_item', args = { item = 'ANTIDOTE' } } },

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
    Beginner = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'camp_stand', 'eat_food', 'eat_food_camp', 'assist_engage', 'call_beast', 'pet_fight', 'reward', 'ws' },
    -- the item lines come first like every other job's (an emergency Hi-Potion never waits behind the pet and weapon skill lines), and the
    -- stand row comes after the weapon skill: a stand row that is walking counts as the action of the tick, so the pet and weapon skill lines waited for her.
    Intermediate = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'camp_stand', 'eat_food', 'eat_food_camp', 'assist_engage', 'call_beast', 'pet_fight', 'reward', 'snarl', 'ws', 'behind_foe_bst', 'utsusemi_sub', 'cure_sub' },
    Advanced = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'camp_stand', 'eat_food', 'eat_food_camp', 'assist_engage', 'call_beast', 'pet_fight', 'reward', 'snarl', 'pet_ready', 'familiar', 'ws', 'behind_foe_bst', 'utsusemi_sub', 'cure_sub' },
}

ROWS[#ROWS + 1] = { id = 'sc_partner', label = 'Self: always > Skillchain with the party', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Skillchain with the party', help = { 'Weapon skills are picked and timed to chain with the party.', 'Follows the chain on the foe; off = she picks and times her own.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Skillchain with the party',
    helpLeft = 'Weapon skills are picked and timed to chain with the party.', helpRight = 'Follows the chain on the foe; off = she picks and times her own.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 2, 'sc_partner') end

local PC_ROWS = {
    { id = 'call_beast', label = 'Self: no pet > Call Beast', cat = 'pet', minLevel = 23,
      targetText = 'Self', conditionSentence = 'no pet', actionName = 'Call Beast',
      helpLeft = 'Target yourself while you have no pet.',
      helpRight = 'Calls your jug pet.',
      target = { rule = 'self' },
      when = { { cond = 'no_pet' } },
      action = { type = 'use_ability', args = { ability = 'CALL_BEAST' } } },

    { id = 'pet_fight', label = 'Foe: your target: I have a pet > Pet: Fight', cat = 'pet', minLevel = 1,
      targetText = 'Foe: your target', conditionSentence = 'I have a pet', actionName = 'Pet: Fight',
      helpLeft = 'Target the foe you have while you have a pet.',
      helpRight = 'Sends your pet at the foe.',
      target = { rule = 'foe' },
      when = { { cond = 'has_pet' } },
      action = { type = 'pet_command', args = { command = 'FIGHT' } } },

    { id = 'pet_ready', label = 'Foe: your target: I have a pet > Pet: Ready', cat = 'pet', on = false, minLevel = 25,
      targetText = 'Foe: your target', conditionSentence = 'I have a pet', actionName = 'Pet: Ready',
      helpLeft = 'Target the foe you have while you have a pet.',
      helpRight = 'Has the pet use a Ready move. Off by default.',
      needs = 'the pet own move list (the client cannot read it)',
      target = { rule = 'foe' },
      when = { { cond = 'has_pet' } },
      action = { type = 'pet_command', args = { command = 'READY' } } },

    { id = 'reward', label = 'Self: pet HP < 50% > Reward', cat = 'pet', minLevel = 12, keys = { hp = 50 },
      targetText = 'Self', conditionSentence = 'pet HP < 50%', actionName = 'Reward',
      helpLeft = "Target yourself when your pet's HP is under 50%.",
      helpRight = 'Heals your pet.',
      needs = "your pet's HP (the client cannot read it yet)",
      target = { rule = 'self' },
      when = { { cond = 'pet_hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'REWARD' } } },

    { id = 'snarl', label = 'Self: hate on me > Snarl', cat = 'hate', minLevel = 45,
      targetText = 'Self', conditionSentence = 'hate on me', actionName = 'Snarl',
      helpLeft = 'Target yourself while the foe is on you.',
      helpRight = 'Uses Snarl.',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'use_ability', args = { ability = 'SNARL' } } },

    { id = 'familiar', label = 'Self: in combat > Familiar', cat = 'pet', on = false, minLevel = 1,
      targetText = 'Self', conditionSentence = 'in combat', actionName = 'Familiar',
      helpLeft = 'Target yourself while in combat.',
      helpRight = 'Uses Familiar (two-hour). Off by default.',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'FAMILIAR' } } },

    { id = 'ws', label = 'Foe: your target: TP >= 1000 > Weapon skill (best)', cat = 'ws', minLevel = 1, keys = { tp = 1000 },
      targetText = 'Foe: your target', conditionSentence = 'TP >= 1000', actionName = 'Weapon skill (best)',
      helpLeft = 'Target the foe you have when your TP is 1000 or more.',
      helpRight = 'Uses the best weapon skill your skill allows.',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = '@tp' } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'DECIMATION', 240, 'AXE' }, { 'MISTRAL_AXE', 225, 'AXE' }, { 'CALAMITY', 200, 'AXE' }, { 'RAMPAGE', 175, 'AXE' }, { 'SPINNING_AXE', 150, 'AXE' }, { 'AVALANCHE_AXE', 100, 'AXE' }, { 'GALE_AXE', 70, 'AXE' }, { 'SMASH_AXE', 40, 'AXE' }, { 'RAGING_AXE', 5, 'AXE' } } } } },
}

local PC_TIERS = {
    Beginner = { 'call_beast', 'pet_fight', 'reward', 'ws' },
    Intermediate = { 'call_beast', 'pet_fight', 'reward', 'snarl', 'ws' },
    Advanced = { 'call_beast', 'pet_fight', 'pet_ready', 'reward', 'snarl', 'familiar', 'ws' },
}

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
