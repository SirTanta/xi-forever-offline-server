-----------------------------------
-- Gambits Revamped: the Ranger as DATA. Every row is a gambit line: Target + Conditions + Action from the fixed vocabulary (gown_rows.lua and the
-- vocabulary core). The rows come from the written presets (presets/catalog-text/RNG_<Tier>.gambit.txt) corrected to the player's rules, plus the lines the player asked for:
-- the pull line for the chosen puller (RNG/NIN is the test puller), the backline line behind the tank, /NIN Utsusemi. Nothing here is code: to add a
-- Ranger row, add a table to ROWS and its id to the tiers that should run it.
--   target  = self | ally_tank | foe (the party's foe) | foe_pull_target (the nearest clean mob around the camp spot) | camp_spot
--   when    = every condition must hold (neg = true flips one):
--             core: holds_hate{who}, hate_level{who,level}, camp_started, at_camp{n}, foe_near_camp{n}, i_am_puller, in_combat
--             Ranger (gown_jobs/RNG_vocab.lua): in_town, missing_status{effect}, no_shadows, sub_job_is{job}, tp_at_least{key}, tp_below{key},
--             foe_farther{key}, hp_below{who,key}, self_pulling, pull_target_set
--   action  = core: hold{scope} | stand{angle,yalms} | family{spells}
--             Ranger: use_ability{ability} | weapon_skill{ws} | ranged_attack{how} | pull_ranged{how,fallback} | stand_at{yalms}
-- Settings (keys) are read by name: an arg `key = 'tp'` reads the row's setting tp (default in the row's keys; the player tunes it with !gown set).
--
-- Row ids. A row whose catalog id is also an engine shared row (wait_for_tank, camp_hold, town_quiet) gets its own id here so the two never share a
-- switch: hate_wait (catalog wait_for_tank), camp_stand (camp_hold), town_hold (town_quiet). Catalog ids otherwise: hate_back_off, hate_close,
-- camouflage, shadowbind, sharpshot, scavenge, ws, barrage, shoot, camp_wait_foe, pull_rng, ranged_flank and the *_sub rows.
--
-- Hard rules these rows keep:
--   * a damage dealer never opens a fight with a weapon skill: ws, barrage and shoot all carry holds_hate who = tank (the tank holds the foe at level A),
--     and hate_wait holds offense until then;
--   * the pull row ships OFF, and ON it only fires for the puller the Squads Puller dropdown names (i_am_puller) after START (camp_started);
--   * no Dia or Bio, no Convert (the Ranger has none);
--   * sub job lines use the SUB level: utsusemi_sub and the *_sub rows act only when the sub job is that job AND the sub level has the spell or ability
--     (the engine unlock check reads the real unlock level from the generated tables). The sub rows carry the main level where the sub level
--     (half the main) reaches the unlock level as minLevel, so the editor shows when they can start.
-----------------------------------
local ROWS = {
    -- food (eaten when a fight starts, not at spawn). New sets: two lines, one for a fight
    -- (eat_food), one for the camp (eat_food_camp). food_worn_off stays on both as the skip guard until the engine action skips itself while the
    -- meal runs (the merge step); never at spawn, load, recall or idle.
    { id = 'eat_food', label = 'Self: in combat > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off' } },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Self: camp started > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off' } },
      action = { type = 'eat_food' } },

    -- town: GUARD (group = 'guard', hidden in the UI; the engine owns it, the player decides the visible alternative): nobody casts or buffs (healing and rescue lines are exempt). Turn it off while Besieged with the besieged key.
    { id = 'town_hold', label = 'Self: in town > Hold', ooc = 'both', keys = { besieged = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_town' } },
      action = { type = 'hold', args = { scope = 'all' } } },

    -- hate: back off heavy actions when the foe is on me. (hate_wait, "hold offense until the tank holds the foe", is dropped: the offense
    -- rows ws, barrage and shoot keep holds_hate who = tank, so nothing fires before the tank holds the foe.)
    { id = 'hate_back_off', label = 'Self: hate on me > Hold',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'hold', args = { scope = 'heavy' } } },

    { id = 'hate_close', label = 'Self: hate rising > Hold',
      target = { rule = 'self' },
      when = { { cond = 'foe_hate_rising' } },
      action = { type = 'hold', args = { scope = 'heavy' } } },

    -- /NIN: Utsusemi when no shadows are up, out of combat and in a fight, the best one the SUB level has (Ni 37, Ichi 12: sub level is half the main)
    { id = 'utsusemi_sub', label = 'Self: lacks Shadows > Utsusemi', ooc = 'both', minLevel = 24,
      target = { rule = 'self' },
      when = { { cond = 'sub_job_is', args = { job = 'NIN' } }, { cond = 'no_shadows' } },
      action = { type = 'family', args = { spells = { 'UTSUSEMI_NI', 'UTSUSEMI_ICHI' } } } },

    -- camp: START hands the camp lines to Gambits (camp_started); Squads keeps the spot and the pull cycle switch
    { id = 'camp_stand', label = 'Self: camp started > Stay at the camp spot', ooc = true,
      target = { rule = 'camp_spot' },
      when = { { cond = 'camp_started' }, { cond = 'at_camp', args = { n = 6 }, neg = true }, { cond = 'self_pulling', neg = true } },
      action = { type = 'stand_at', args = { yalms = 6 } } },

    { id = 'camp_wait_foe', label = 'Self: camp started > Hold (until Foe: near camp, 12 yalms)',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true } },
      action = { type = 'hold', args = { scope = 'offense' } } },

    -- the pull line. No Lua call fires a ranged pull on this server (no ranged attack call exists for a mate), so the line asks for the shot and the
    -- core falls back to walking to range and engaging (an engage at range, as the Squads puller does), with one warning chat line the first time.
    -- It ships OFF (switch it on for the Ranger the Puller dropdown in Squads names), and even ON it acts only for that puller after START.
    { id = 'pull_rng', label = 'Foe: nearest visible: I am the puller > Shoot to pull', on = false, ooc = true, keys = { range = 20 },
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'i_am_puller' }, { cond = 'camp_started' }, { cond = 'in_combat', neg = true }, { cond = 'pull_target_set' },
               { cond = 'self_pulling', neg = true } },
      action = { type = 'pull_ranged', args = { how = 'shoot', fallback = 'walk_up_engage', key = 'range', warn_once = true } } },

    -- positioning: the backline line (gown_stand.lua), right of the healer, side by side behind the tank, while a fight is on, she is not the puller
    -- or out pulling and the camp lines are not running. The proposal drops these three extra tests (reason d) once the engine Stand keeps the spot;
    -- until then they stay, or backline_line pulls her off the camp spot every tick (the camp test in the job script proves it).
    -- A row like any other: switch it off to stand still.
    { id = 'backline_line', label = 'Ally: tank: in combat > Stand in the backline',
      target = { rule = 'ally_tank' },
      when = { { cond = 'in_combat' }, { cond = 'i_am_puller', neg = true }, { cond = 'self_pulling', neg = true }, { cond = 'camp_started', neg = true } },
      action = { type = 'stand', args = { angle = 'backline', anchor = 'tank', yalms = 11, apart = 2.5, tolerance = 1.5 } } },

    -- Ranger abilities, each from its real unlock level
    { id = 'camouflage', label = 'Self: hate on me > Camouflage', minLevel = 20,
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'use_ability', args = { ability = 'CAMOUFLAGE' } } },

    { id = 'shadowbind', label = 'Self: HP < 30% > Shadowbind', minLevel = 40, keys = { hp = 30 },
      target = { rule = 'foe' },
      when = { { cond = 'hp_below', args = { who = 'self', key = 'hp' } } },
      action = { type = 'use_ability', args = { ability = 'SHADOWBIND' } } },

    { id = 'sharpshot', label = 'Self: lacks Sharpshot > Sharpshot',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'SHARPSHOT' } } },
      action = { type = 'use_ability', args = { ability = 'SHARPSHOT' } } },

    { id = 'scavenge', label = 'Self > Scavenge', minLevel = 10,
      target = { rule = 'self' },
      action = { type = 'use_ability', args = { ability = 'SCAVENGE' } } },

    -- weapon skill and shots: hate level A first (the tank holds the foe), never an opener
    { id = 'ws', label = 'Foe: targeting an ally: TP >= 1000 > Weapon skill (best)', keys = { tp = 1000 },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'tank' } }, { cond = 'tp_at_least', args = { key = 'tp' } } },
      action = { type = 'weapon_skill', args = { ws = 'best' } } },

    { id = 'barrage', label = 'Self: TP < 1000 > Barrage', minLevel = 30, keys = { tp = 1000 },     -- the proposal's number; the TP < list is 1000 / 2000 / 3000 only
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'tank' } }, { cond = 'tp_below', args = { who = 'self', key = 'tp' } } },
      action = { type = 'use_ability', args = { ability = 'BARRAGE' } } },

    { id = 'shoot', label = 'Foe: targeting an ally > Ranged attack', keys = { yalms = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'tank' } }, { cond = 'foe_farther', args = { key = 'yalms' } } },
      action = { type = 'ranged_attack', args = { how = 'shoot' } } },

    -- sub job lines (OFF by default, as in the catalog): the sub level has to reach the unlock level (main level in minLevel)
    { id = 'hasso_sub', label = 'Self: lacks Hasso > Hasso', on = false, minLevel = 50,
      target = { rule = 'self' },
      when = { { cond = 'sub_job_is', args = { job = 'SAM' } }, { cond = 'missing_status', args = { effect = 'HASSO' } } },
      action = { type = 'use_ability', args = { ability = 'HASSO' } } },

    { id = 'berserk_sub', label = 'Self: lacks Berserk > Berserk', on = false, minLevel = 30,
      target = { rule = 'self' },
      when = { { cond = 'sub_job_is', args = { job = 'WAR' } }, { cond = 'missing_status', args = { effect = 'BERSERK' } } },
      action = { type = 'use_ability', args = { ability = 'BERSERK' } } },

    { id = 'meditate_sub', label = 'Self: TP < 1000 > Meditate', on = false, minLevel = 60, keys = { tp = 1000 },
      target = { rule = 'self' },
      when = { { cond = 'sub_job_is', args = { job = 'SAM' } }, { cond = 'tp_below', args = { key = 'tp' } } },
      action = { type = 'use_ability', args = { ability = 'MEDITATE' } } },

    { id = 'third_eye_sub', label = 'Self: hate on me > Third Eye', on = false, minLevel = 30,
      target = { rule = 'self' },
      when = { { cond = 'sub_job_is', args = { job = 'SAM' } }, { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'use_ability', args = { ability = 'THIRD_EYE' } } },

    { id = 'warcry_sub', label = 'Self: lacks Warcry > Warcry', on = false, minLevel = 70,
      target = { rule = 'self' },
      when = { { cond = 'sub_job_is', args = { job = 'WAR' } }, { cond = 'missing_status', args = { effect = 'WARCRY' } } },
      action = { type = 'use_ability', args = { ability = 'WARCRY' } } },

    -- the other formation from the catalog: on the flank of the foe instead of behind the tank (OFF)
    { id = 'ranged_flank', label = "Foe: party leader's target: in combat > Stand at the side, 12 yalms", on = false, minLevel = 20,
      target = { rule = 'foe' },
      when = { { cond = 'self_pulling', neg = true }, { cond = 'camp_started', neg = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 90, yalms = 12, reach = 14 } } },   -- a reach: the walker keeps the spot, not its 5 yalm slack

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

-- the tiers (data keys Beginner/Intermediate/Advanced; the UI shows Starter/Standard/Full): the proposal's New Sets for the Ranger (docs/
-- GAMBIT_CONDENSE_PROPOSAL.md), top row wins. Order note: the weapon skill stays below the setup rows (a damage dealer never opens with it); the Hold rows (hate_back_off, hate_close, camp_wait_foe) stay ABOVE the offense rows because
-- a Hold only gates the rows below it; the proposal moves that waiting into the target ("Foe: targeting an ally"), which is the engine merge step.
-- Until then every offense row keeps holds_hate who = tank. Decided 2026-11-22: town_hold (visible), hate_close (hate rising), camp_wait_foe (Foe: near camp),
-- shadowbind (my HP), scavenge (no condition, allowed), ws_no_aoe (visible). Still undecided: barrage.
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'camp_stand', 'pull_rng', 'eat_food', 'eat_food_camp', 'sharpshot', 'ws', 'shoot' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'utsusemi_sub', 'camp_stand', 'pull_rng', 'eat_food',
                     'eat_food_camp', 'backline_line', 'camouflage', 'shadowbind', 'sharpshot', 'hasso_sub', 'berserk_sub', 'ws', 'barrage', 'shoot' },
    Advanced = { 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'utsusemi_sub', 'camp_stand', 'pull_rng', 'eat_food', 'eat_food_camp',
                 'backline_line', 'ranged_flank', 'camouflage', 'shadowbind', 'sharpshot', 'hasso_sub', 'berserk_sub', 'warcry_sub', 'third_eye_sub', 'meditate_sub', 'ws',
                 'barrage', 'shoot', 'scavenge' },
}

-- the area weapon skill switch: the first line of every tier, ON by default (core/server/gown_ws_data.lua lists the area ones)
ROWS[#ROWS + 1] = { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills', on = true, minLevel = 1, ooc = 'both',
    target = { rule = 'self' }, when = {}, action = { type = 'ws_no_aoe', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 1, 'ws_no_aoe') end

-- ITEM USE ("A mage can have Use: Potion as a gambit"). Lines to use an item from the PLAYER's inventory on herself
-- (action use_item, gown_rows.lua): OFF by default, in the Standard and Full sets only (not Starter). She needs the item in your inventory: with none the line
-- does not fire (the window says what she needs). 60 s between two uses of one item. Added in place at the head of the Standard and Full sets.
do
    local ITEM_ROWS = {
        { id = 'use_hi_potion', label = 'Use a Hi-Potion from your inventory when my HP is low (OFF until you switch it on).', on = false, minLevel = 1, keys = { hp = 30 },
          target = { rule = 'self' },
          when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } },
          action = { type = 'use_item', args = { item = 'HI_POTION' } } },
        { id = 'use_echo_drops', label = 'Use Echo Drops from your inventory when I am silenced (OFF until you switch it on).', on = false, ooc = 'both', minLevel = 1,
          target = { rule = 'self' },
          when = { { cond = 'self_has_status', args = { effect = 'SILENCE' } } },
          action = { type = 'use_item', args = { item = 'ECHO_DROPS' } } },
        { id = 'use_antidote', label = 'Use an Antidote from your inventory when I am poisoned (OFF until you switch it on).', on = false, ooc = 'both', minLevel = 1,
          target = { rule = 'self' },
          when = { { cond = 'self_has_status', args = { effect = 'POISON' } } },
          action = { type = 'use_item', args = { item = 'ANTIDOTE' } } },
    }
    for _, r in ipairs(ITEM_ROWS) do ROWS[#ROWS + 1] = r end
    for _, set in ipairs({ 'Intermediate', 'Advanced' }) do
        for i = #ITEM_ROWS, 1, -1 do table.insert(TIERS[set], 1, ITEM_ROWS[i].id) end
    end
end

-- PC-ROWS-BEGIN (generated by tools/condense/emit_pc_rows.py from tools/condense/data_pc.py: change that file and run the tool)
-- The player character (PC) list of this job: STATIONARY actions only (never moves, faces, targets or engages), only conditions the client
-- can read, read by gr_player.lua from gr_engine_rows.lua. Rows are ON by default; the per-job switch is the opt-in. Item lines are OFF.
local PC_ROWS = {
    { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills (Cyclone, Circle Blade, Shockwave ...)', minLevel = 1, cat = 'never-use', ooc = 'both',
      target = { rule = 'self' },
      when = {},
      action = { type = 'ws_no_aoe', args = {} } },
    { id = 'use_hi_potion', label = 'Self: HP < 30% > Use: Hi-Potion', on = false, minLevel = 1, cat = 'item', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } },
      action = { type = 'use_item', args = { item = 'HI_POTION' } } },
    { id = 'use_echo_drops', label = 'Self: status = Silence > Use: Echo Drops', on = false, minLevel = 1, cat = 'item', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'self_has_status', args = { effect = 'SILENCE' } } },
      action = { type = 'use_item', args = { item = 'ECHO_DROPS' } } },
    { id = 'use_antidote', label = 'Self: status = Poison > Use: Antidote', on = false, minLevel = 1, cat = 'item', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'self_has_status', args = { effect = 'POISON' } } },
      action = { type = 'use_item', args = { item = 'ANTIDOTE' } } },
    { id = 'shadowbind', label = 'Self: HP < 30% > Shadowbind', minLevel = 40, cat = 'buff', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'SHADOWBIND' } } },
    { id = 'camouflage', label = 'Self: hate on me > Camouflage', minLevel = 20, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } } },
      action = { type = 'use_ability', args = { ability = 'CAMOUFLAGE' } } },
    { id = 'utsusemi_sub', label = 'Self: lacks Shadows > Utsusemi', minLevel = 12, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'no_shadows' } },
      action = { type = 'cast_family', args = { family = 'UTSUSEMI' } } },
    { id = 'sharpshot', label = 'Self: lacks Sharpshot > Sharpshot', minLevel = 1, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'SHARPSHOT' } } },
      action = { type = 'use_ability', args = { ability = 'SHARPSHOT' } } },
    { id = 'scavenge', label = 'Self: not in combat > Scavenge', minLevel = 10, cat = 'other', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'fight_off' } },
      action = { type = 'use_ability', args = { ability = 'SCAVENGE' } } },
    { id = 'barrage', label = 'Self: TP < 1000 > Barrage', minLevel = 30, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'self_tp_under_1000' } },
      action = { type = 'use_ability', args = { ability = 'BARRAGE' } } },
    { id = 'unlimited_shot', label = 'Self: in combat > Unlimited Shot', on = false, minLevel = 51, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'UNLIMITED_SHOT' } } },
    { id = 'ws_close', label = 'Foe: party leader\'s target: skillchain open > Weapon skill', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'EMPYREAL_ARROW', 250 }, { 'ARCHING_ARROW', 225 }, { 'BLAST_ARROW', 200 }, { 'SIDEWINDER', 175 }, { 'DULLING_ARROW', 80 }, { 'PIERCING_ARROW', 40 }, { 'FLAMING_ARROW', 5 } } } } },
    { id = 'ws', label = 'Foe: party leader\'s target: TP >= 1000 > Weapon skill (best)', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'EMPYREAL_ARROW', 250 }, { 'ARCHING_ARROW', 225 }, { 'BLAST_ARROW', 200 }, { 'SIDEWINDER', 175 }, { 'DULLING_ARROW', 80 }, { 'PIERCING_ARROW', 40 }, { 'FLAMING_ARROW', 5 } } } } },
    { id = 'shoot', label = 'Foe: party leader\'s target > Ranged attack', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = {},
      action = { type = 'ranged_attack', args = { how = 'shoot' } } },
}

local PC_TIERS = {
    Beginner = { 'ws_no_aoe', 'sharpshot', 'ws_close', 'ws', 'shoot' },
    Intermediate = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'shadowbind', 'camouflage', 'sharpshot', 'scavenge', 'barrage', 'ws_close', 'ws', 'shoot' },
    Advanced = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'shadowbind', 'camouflage', 'utsusemi_sub', 'sharpshot', 'scavenge', 'barrage', 'unlimited_shot', 'ws_close', 'ws', 'shoot' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
