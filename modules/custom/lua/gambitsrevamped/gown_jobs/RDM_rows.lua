-----------------------------------
-- Gambits Revamped: the Red Mage as DATA (gambit lines). Every row is Target + Conditions + Action from the fixed vocabulary
-- (tools/presets/vocab_ids.json; the preset catalog presets/catalog-text/RDM_<Tier>.gambit.txt and RDM-<sub> is the written source). The ids the Core does not
-- have are the Red Mage's own, in gown_jobs/RDM_vocab.lua; ids the Core has (hold, stand, the hate and camp conditions) use the Core's arguments. gown_jobs/RDM.lua builds the
-- tier tables from this file through the interpreter (gown_rows.lua). Nothing here is code: to add a Red Mage row, add a table to ROWS and its id to the
-- tiers that should run it.
--
-- the player's rules for this job (MASTER_REQUIREMENTS):
--   * nothing automatic: Dia and Bio are lines that ship OFF (never on by themselves, for any job); Convert is an EMERGENCY line (low MP and a KO or a
--     member in the red), never a routine row; Chainspell ships OFF
--   * Refresh goes to the mages and the Bard when their MP is under the gate (setting mp), Haste to the melee, Phalanx to the tank
--   * Slow, Paralyze, Blind are offense on the foe: the hate lines (opening hold, back off) hold them until the tank has the foe
--   * cures and removals from the WHM sub are gated by the SUB level (sub = 'WHM'; effective sub level = min(sub level, main / 2), from main 18); the
--     row minLevel is the main level at which that sub level exists (2 x the spell level, 18 at least); the real unlock check is H.unlocked
--   * positioning is stand: beside the casters (any side, close), the tank spot is the alternative (OFF)
--   * the condense proposal (2026-11-22): a row is Target + ONE condition + an action; the tests the old rows kept in their `when` list live with the
--     action (args.guard = must hold, args.with = per candidate; see RDM_vocab.lua). Rows with group = 'guard' are engine guards the proposal moves
--     out of the list (the UI hides them); they stay here until the engine does the waiting itself
--   * camping stays in Squads, START hands the camp lines to Gambits (camp_started); pull lines ship OFF and only act for the chosen puller (i_am_puller)
-- Levels are the real unlock levels of the generated tables (gown_common.lua SPELL / ABILITY, from the server SQL): RDM Cure 3 (II 14, III 26, IV 48),
-- Paralyze 6, Blind 8, Slow 13, Protect 7, Shell 17, Phalanx 33, Convert 40, Refresh 41, Haste 48; WHM sub Poisona 6, Paralyna 9, Blindna 14, Silena 19,
-- Curaga 16, Erase 32.
-----------------------------------
local ROWS = {
    -- food (eaten when a fight starts, not at spawn): two lines, one for the fight and one for
    -- the camp. eat_food skips itself while the food effect or the last meal timer is still running. Never at spawn, load, recall or idle.
    { id = 'eat_fight', label = 'Eat food when a fight starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'eat_food', args = { guard = { { cond = 'food_worn_off' } } } } },

    { id = 'eat_camp', label = 'Eat food when the camp starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' } },
      action = { type = 'eat_food', args = { guard = { { cond = 'food_worn_off' } } } } },

    -- cures: the smallest cure that covers the missing HP, only after a new hit landed (or the gap passed; built into the action). Red = under 30%,
    -- up to Cure IV; yellow = under 50%, up to Cure III. Cure comes from the RDM main list; the WHM sub adds what RDM lacks (see the sub rows)
    { id = 'cure_red', label = 'Cast the smallest Cure that covers it on an ally in the red.', minLevel = 3, ooc = 'both', keys = { hp = 30, gap = 2 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 4,
                 with = { { cond = 'hit_since_last', args = { act = 'cure', gap = '@gap' } } } } } },

    { id = 'cure', label = 'Cast the smallest Cure that covers it on a hurt ally.', minLevel = 3, ooc = 'both', keys = { hp = 50, gap = 4 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 3,
                 with = { { cond = 'hit_since_last', args = { act = 'cure', gap = '@gap' } } } } } },

    -- Convert: EMERGENCY only. Low MP; the reason (a fight, and a member is KO or in the red) is built into the line (guard heal_needed).
    -- The old convert_red line is merged into this one.
    { id = 'convert', label = 'Convert only in an emergency: low MP and someone needs a heal.', minLevel = 40, keys = { mp = 10, hp = 25, ko = 1 },
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { n = '@mp' } } },
      action = { type = 'use_ability', args = { ability = 'CONVERT', cool = 30,
                 guard = { { cond = 'fight_on' }, { cond = 'heal_needed', args = { hp = '@hp', ko = '@ko' } },
                           -- the swap leaves her HP at the MP she had: only from 75 percent HP or more, with MP to swap (not 0), and never with the foe on her
                           { cond = 'convert_safe', args = { hp = 75 } }, { cond = 'holds_hate', args = { who = 'self' }, neg = true },
                           { cond = 'hate_level', args = { who = 'self', at_least = 2 }, neg = true } } } } },

    -- two-hour: ships OFF (a two-hour is the player's call). The target stays self (Chainspell is her own ability); "an ally under 30%" is the condition
    { id = 'chainspell', label = 'Use Chainspell when an ally is in the red; off by default.', on = false, minLevel = 1, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'allies_hp_below', args = { n = '@hp', count = 1 } } },
      action = { type = 'use_ability', args = { ability = 'CHAINSPELL', guard = { { cond = 'fight_on' } } } } },

    -- hate: GUARD row (group = 'guard', hidden in the list; the proposal moves it into the engine). The opening hold waits for the tank to hold the
    -- foe (level A, stable). Healing, buffs and Refresh go on; only offense on the foe waits.
    { id = 'hate_open_hold', label = 'Opening: hold offense until the tank holds hate (guard).', group = 'guard', keys = { stable = 3 },
      target = { rule = 'self' },
      when = { { cond = 'fight_on' }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 }, neg = true } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'opening' } } },

    -- back off holds offense while the foe is on me or my hate is level 2 or more. The player has not decided the new "hate on me" wording yet: unchanged
    { id = 'hate_back_off', label = 'Hold heavy actions while the foe is on you.',
      target = { rule = 'self' },
      when = { { cond = 'fight_on' }, { cond = 'hate_level', args = { who = 'self', at_least = 2 } } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'back off', seconds = 5 } } },

    -- the early warning: a member other than the tank just moved up a step on the foe's hate list ('Foe: hate rising')
    { id = 'hate_close', label = 'Self: hate rising > Hold',
      target = { rule = 'self' },
      when = { { cond = 'fight_on' }, { cond = 'foe_hate_rising' } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'hate rising', seconds = 5 } } },

    -- town: a visible row ('Self: in town'); nobody casts buffs or offense in town, heals and removals go on
    { id = 'town_quiet', label = 'Self: in town > Hold', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'in_town' } },
      action = { type = 'hold', args = { scope = 'all', reason = 'town' } } },

    -- camp: hold offense until Foe: near camp (20 yalms) is true (the visible condition)
    { id = 'camp_wait_foe', label = 'Self: camp started > Hold (until Foe: near camp, 20 yalms)',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'i_am_puller', neg = true }, { cond = 'foe_near_camp_20', neg = true } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'camp' } } },

    -- enfeebles on the party target (offense: held by the hate lines above)
    { id = 'slow', label = 'Cast Slow on the foe the tank holds.', minLevel = 13,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'SLOW' } } },
      action = { type = 'cast_spell', args = { spells = { 'SLOW_II', 'SLOW' } } } },

    -- WHM sub: removals and Curaga, gated by the SUB level (minLevel = main level that has the sub level; H.unlocked checks the real one)
    { id = 'poisona_sub', label = 'Remove Poison from an ally (WHM sub).', sub = 'WHM', minLevel = 18, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'POISON' } } },
      action = { type = 'cast_spell', args = { spell = 'POISONA' } } },

    { id = 'paralyna_sub', label = 'Remove Paralysis from an ally (WHM sub).', sub = 'WHM', minLevel = 18, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'PARALYSIS' } } },
      action = { type = 'cast_spell', args = { spell = 'PARALYNA' } } },

    { id = 'blindna_sub', label = 'Remove Blindness from an ally (WHM sub).', sub = 'WHM', minLevel = 28, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'BLINDNESS' } } },
      action = { type = 'cast_spell', args = { spell = 'BLINDNA' } } },

    { id = 'silena_sub', label = 'Remove Silence from an ally (WHM sub).', sub = 'WHM', minLevel = 38, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'SILENCE' } } },
      action = { type = 'cast_spell', args = { spell = 'SILENA' } } },

    -- Erasable is the proposal's status group (this job's own ERASABLE set until the Core has the group)
    { id = 'erase_sub', label = 'Erase an erasable effect from an ally (WHM sub).', sub = 'WHM', minLevel = 64, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'ERASABLE' } } },
      action = { type = 'cast_spell', args = { spell = 'ERASE' } } },

    -- Curaga: three or more members under 75% (the player's party counts: N 2/3/4, X 75/50); this job's own allies_hp_below until the Core has the condition
    { id = 'curaga_sub', label = 'Cast Curaga when three allies are hurt (WHM sub).', sub = 'WHM', minLevel = 32, ooc = 'both', keys = { hp = 75, count = 3 },
      target = { rule = 'self' },
      when = { { cond = 'allies_hp_below', args = { n = '@hp', count = '@count' } } },
      action = { type = 'cast_family', args = { family = 'CURAGA', pick = 'best_known' } } },

    -- Sleep an extra foe: the "unclaimed foe" target is still the player's open question, the row is unchanged (two conditions)
    { id = 'sleep_extra', label = 'Sleep an extra foe nobody has claimed; off by default.', on = false, minLevel = 25,
      target = { rule = 'foe_extra_unclaimed' },
      when = { { cond = 'foe_exists', args = { kind = 'extra_unclaimed' } }, { cond = 'missing_status', args = { effect = 'SLEEP_I' } } },
      action = { type = 'cast_family', args = { family = 'SLEEP', pick = 'best_known' } } },

    { id = 'paralyze', label = 'Cast Paralyze on the foe the tank holds.', minLevel = 6,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'PARALYSIS' } } },
      action = { type = 'cast_spell', args = { spells = { 'PARALYZE_II', 'PARALYZE' } } } },

    { id = 'blind', label = 'Cast Blind on the foe the tank holds.', minLevel = 8,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'BLINDNESS' } } },
      action = { type = 'cast_spell', args = { spells = { 'BLIND_II', 'BLIND' } } } },

    -- Dia and Bio: never automatic. The lines exist so you can switch them on; they ship OFF in every tier
    { id = 'dia', label = 'Cast Dia on the foe; always off, damage over time is never automatic.', on = false, minLevel = 1,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'DIA' } }, { cond = 'missing_status', args = { effect = 'BIO' }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'DIA_III', 'DIA' }, guard = { { cond = 'fight_on' } } } } },

    { id = 'bio', label = 'Cast Bio on the foe; always off, damage over time is never automatic.', on = false, minLevel = 10,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'BIO' } }, { cond = 'missing_status', args = { effect = 'DIA' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'BIO', guard = { { cond = 'fight_on' } } } } },

    -- buffs: only when the effect is missing (no timers)
    { id = 'haste', label = 'Cast Haste on a melee ally who lacks it.', minLevel = 48, ooc = 'both',
      target = { rule = 'ally_melee' },
      when = { { cond = 'missing_status', args = { effect = 'HASTE' } } },
      action = { type = 'cast_spell', args = { spell = 'HASTE' } } },

    -- Refresh: the mages and the Bard, only when their MP is under the gate (setting mp, percent; lowest MP first); "lacks Refresh" is built into the action
    { id = 'refresh', label = 'Cast Refresh on a mage whose MP is low.', minLevel = 41, ooc = 'both', keys = { mp = 50 },
      target = { rule = 'ally_lowest_mp', args = { jobs = { 'WHM', 'BLM', 'RDM', 'SMN', 'SCH', 'GEO', 'BRD' } } },
      when = { { cond = 'mp_below', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spell = 'REFRESH', with = { { cond = 'missing_status', args = { effect = 'REFRESH' } } } } } },

    { id = 'phalanx', label = 'Cast Phalanx on the tank.', minLevel = 33, ooc = 'both',
      target = { rule = 'ally_tank' },
      when = { { cond = 'missing_status', args = { effect = 'PHALANX' } } },
      action = { type = 'cast_spell', args = { spells = { 'PHALANX_II', 'PHALANX' } } } },

    { id = 'protect', label = 'Cast Protect on any ally who lacks it.', minLevel = 7, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
      action = { type = 'cast_family', args = { family = 'PROTECT', pick = 'best_known' } } },

    { id = 'shell', label = 'Cast Shell on any ally who lacks it.', minLevel = 17, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
      action = { type = 'cast_family', args = { family = 'SHELL', pick = 'best_known' } } },

    -- positioning: the backline line (gown_stand.lua), left of the healer, side by side behind the tank; the tank spot is the alternative and ships OFF
    { id = 'backline_line', label = 'Stand behind the tank with the other casters while fighting.',
      target = { rule = 'ally_tank' },
      when = { { cond = 'fight_on' } },
      action = { type = 'stand', args = { angle = 'backline', anchor = 'tank', yalms = 11, side = 60 } } },

    { id = 'tank_spot', label = 'Stand behind the tank on the left; off by default.', on = false,
      target = { rule = 'ally_tank' },
      when = { { cond = 'fight_on' } },
      action = { type = 'stand', args = { anchor = 'tank', angle = 'rear_left', yalms = 10, facing = 'from_foe', tolerance = 20 } } },

    -- camp (Squads runs the camp, START hands these lines to Gambits). The radius (move_to yalms) and the puller check are built into the action
    { id = 'camp_hold', label = 'Stay at the camp spot unless you are the puller.', ooc = 'both', keys = { yalms = 4 },
      target = { rule = 'camp_spot' },
      when = { { cond = 'camp_started' } },
      action = { type = 'move_to', args = { yalms = '@yalms', guard = { { cond = 'i_am_puller', neg = true } } } } },

    -- the pull: OFF unless the Squads Puller dropdown names this member (i_am_puller); Slow is the pull spell, cast from range, no engage.
    -- The camp, the pull target and "not already out on a pull" are built into the action
    { id = 'pull', label = 'Puller only: pull the camp\'s chosen foe.', on = false, minLevel = 13, ooc = true,
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'i_am_puller' } },
      action = { type = 'cast_spell', args = { spell = 'SLOW',
                 guard = { { cond = 'camp_started' }, { cond = 'pull_target_set' }, { cond = 'self_pulling', neg = true } } } } },

    { id = 'pull_return', label = 'Puller only: walk back to the camp spot after the pull.', on = false, ooc = 'both', keys = { yalms = 2 },
      target = { rule = 'camp_spot' },
      when = { { cond = 'i_am_puller' } },
      action = { type = 'move_to', args = { yalms = '@yalms', guard = { { cond = 'camp_started' }, { cond = 'self_pulling' } } } } },

    -- ANY KO'd ally (headless QA F1; was the party leader only): the Raise on the body from a spot no foe sees (gown_raise.lua). The target is ally_ko = H.koTargets, the one Raise rule of the WHM's
    -- raise rows (a player with the Raise window open and a trust that is no squad mate never; the leader is one of them). The lines above walk her there
    -- (raise_safe_step); this one casts. On the stock engine the mates despawn when the leader falls and this never runs.
    -- ( C1) the two lines that walk her there (WHM has them; RDM had the Raise only, which needs her to stand at the safe spot already)
    { id = 'raise_safe_step', label = 'Ally (any): status = KO + foe near > Walk to a safe spot', on = true, ooc = 'both', minLevel = 38,
      target = { rule = 'ally_ko' },
      when = { { cond = 'ko_exposed' }, { cond = 'ko_safe_spot' } },
      action = { type = 'raise_step_safe' } },
    { id = 'raise_step', label = 'Ally (any): status = KO + not in combat > Walk into Raise range', on = true, ooc = 'both', minLevel = 38,
      target = { rule = 'ally_ko' },
      when = { { cond = 'fight_on', neg = true }, { cond = 'ko_exposed', neg = true } },
      action = { type = 'raise_step_in' } },

    { id = 'ko_raise', label = 'Ally (any): status = KO and safe > Raise (best)', on = true, minLevel = 38, ooc = true, keys = { retry = 30 }, cat = 'heal',
      line = 'Ally (any)|status = KO and safe|Raise (best)',
      help = { 'An ally is KO\'d and she stands where no foe sees her.', 'Casts the best Raise she has learned on him, healers first.' },
      targetText = 'Ally (any)',
      conditionSentence = 'status = KO and safe',
      actionName = "Raise (best)",
      helpLeft = 'An ally is KO\'d and she stands where no foe sees her.',
      helpRight = 'Casts the best Raise she has learned on him, healers first.',
      target = { rule = 'ally_ko' },
      when = { { cond = 'ko_safe_here' } },
      action = { type = 'raise_best', args = { retry = 30 } } },
}

-- the tiers: ids in order (top to bottom, the first row that acts wins). TIERS keys stay Beginner / Intermediate / Advanced (data keys; the UI shows
-- Starter / Standard / Full). Content and order are the proposal's New Sets for the Red Mage. The guard rows (hate_open_hold, town_quiet) are not in the
-- proposal's lists: they sit ahead of every offense row and the UI hides them (group = 'guard'). One deviation from the proposal order: the hold lines
-- (hate_back_off, camp_wait_foe) stand ABOVE Slow, because the engine still needs the hold to come before an offense row.
-- Starter: cures, hate, food, Slow and Paralyze, Dia (OFF), buffs, the backline, camp, pull (OFF). Standard: + Convert, camp wait, the WHM-sub removals,
-- extra Sleep (OFF), Blind, Bio (OFF), Phalanx, pull return. Full: + Chainspell (OFF), Erase and Curaga from the sub, the tank spot (OFF).
local TIERS = {
    Beginner = { 'ko_raise', 'cure_red', 'cure', 'raise_safe_step', 'raise_step', 'hate_open_hold', 'hate_back_off', 'hate_close', 'town_quiet', 'eat_fight', 'eat_camp',
                 'camp_wait_foe', 'haste', 'refresh', 'protect', 'shell', 'slow', 'paralyze', 'dia', 'backline_line', 'camp_hold', 'pull' },
    Intermediate = { 'ko_raise', 'cure_red', 'cure', 'convert', 'raise_safe_step', 'raise_step', 'poisona_sub', 'paralyna_sub', 'blindna_sub', 'silena_sub', 'hate_open_hold',
                     'hate_back_off', 'hate_close', 'town_quiet', 'eat_fight', 'eat_camp', 'camp_wait_foe', 'haste', 'refresh', 'phalanx', 'protect', 'shell', 'slow',
                     'sleep_extra', 'paralyze', 'blind', 'dia', 'bio', 'backline_line', 'camp_hold', 'pull', 'pull_return' },
    Advanced = { 'ko_raise', 'cure_red', 'cure', 'convert', 'chainspell', 'curaga_sub', 'raise_safe_step', 'raise_step', 'poisona_sub', 'paralyna_sub', 'blindna_sub',
                 'silena_sub', 'erase_sub', 'hate_open_hold', 'hate_back_off', 'hate_close', 'town_quiet', 'eat_fight', 'eat_camp', 'camp_wait_foe', 'haste', 'refresh',
                 'phalanx', 'protect', 'shell', 'slow', 'sleep_extra', 'paralyze', 'blind', 'dia', 'bio', 'backline_line', 'tank_spot', 'camp_hold', 'pull', 'pull_return' },
}

-- ITEM USE ("A mage can have Use: Potion as a gambit"). Lines to use an item from the PLAYER's inventory on herself
-- (action use_item, gown_rows.lua): OFF by default, in the Standard and Full sets only (not Starter). She needs the item in your inventory: with none the line
-- does not fire (the window says what she needs). 60 s between two uses of one item. Added in place at the head of the Standard and Full sets.
do
    local ITEM_ROWS = {
        { id = 'use_hi_potion', label = 'Use a Hi-Potion from your inventory when my HP is low (OFF until you switch it on).', on = false, minLevel = 1, keys = { hp = 30 },
          target = { rule = 'self' },
          when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } },
          action = { type = 'use_item', args = { item = 'HI_POTION' } } },
        { id = 'use_ether', label = 'Use an Ether from your inventory when my MP is low (OFF until you switch it on).', on = false, minLevel = 1, keys = { mp = 30 },
          target = { rule = 'self' },
          when = { { cond = 'self_mp_below', args = { key = 'mp', default = 30 } } },
          action = { type = 'use_item', args = { item = 'ETHER' } } },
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

ROWS[#ROWS + 1] = { id = 'sc_partner', label = 'Self: always > Skillchain with the party', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Skillchain with the party', help = { 'Weapon skills are picked and timed to chain with the party.', 'Follows the chain on the foe; off = she picks and times her own.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Skillchain with the party',
    helpLeft = 'Weapon skills are picked and timed to chain with the party.', helpRight = 'Follows the chain on the foe; off = she picks and times her own.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 2, 'sc_partner') end

-- PC-ROWS-BEGIN (generated by tools/condense/emit_pc_rows.py from tools/condense/data_pc.py: change that file and run the tool)
-- The player character (PC) list of this job: STATIONARY actions only (never moves, faces, targets or engages), only conditions the client
-- can read, read by gr_player.lua from gr_engine_rows.lua. Rows are ON by default; the per-job switch is the opt-in. Item lines are OFF.
local PC_ROWS = {
    { id = 'use_hi_potion', label = 'Self: HP < 30% > Use: Hi-Potion', on = false, minLevel = 1, cat = 'item', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } },
      action = { type = 'use_item', args = { item = 'HI_POTION' } } },
    { id = 'use_ether', label = 'Self: MP < 30% > Use: Ether', on = false, minLevel = 1, cat = 'item', keys = { mp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'self_mp_below', args = { key = 'mp', default = 30 } } },
      action = { type = 'use_item', args = { item = 'ETHER' } } },
    { id = 'use_echo_drops', label = 'Self: status = Silence > Use: Echo Drops', on = false, minLevel = 1, cat = 'item', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'self_has_status', args = { effect = 'SILENCE' } } },
      action = { type = 'use_item', args = { item = 'ECHO_DROPS' } } },
    { id = 'use_antidote', label = 'Self: status = Poison > Use: Antidote', on = false, minLevel = 1, cat = 'item', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'self_has_status', args = { effect = 'POISON' } } },
      action = { type = 'use_item', args = { item = 'ANTIDOTE' } } },
    { id = 'chainspell', label = 'Self: HP < 30% > Chainspell', on = false, minLevel = 1, cat = 'buff', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'CHAINSPELL' } } },
    { id = 'cure_red', label = 'Ally (any): HP < 30% > Cure (best)', minLevel = 3, cat = 'heal', keys = { hp = 30 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = {},
      action = { type = 'cast_family', args = { family = 'CURE' } } },
    { id = 'cure', label = 'Ally (any): HP < 70% > Cure (smallest)', minLevel = 3, cat = 'heal', keys = { hp = 70 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = {},
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering' } } },
    { id = 'convert', label = 'Self: MP < 10% > Convert', minLevel = 40, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { n = 10 } } },
      action = { type = 'use_ability', args = { ability = 'CONVERT' } } },
    { id = 'composure', label = 'Self: lacks Composure > Composure', minLevel = 50, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'COMPOSURE' } } },
      action = { type = 'use_ability', args = { ability = 'COMPOSURE' } } },
    { id = 'haste', label = 'Self: lacks Haste > Haste', minLevel = 48, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'HASTE' } } },
      action = { type = 'cast_spell', args = { spell = 'HASTE' } } },
    { id = 'refresh', label = 'Self: MP < 50% > Refresh', minLevel = 41, cat = 'buff', ooc = 'both', keys = { mp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { n = '@mp' } }, { cond = 'missing_status', args = { effect = 'REFRESH' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'REFRESH' } } },
    { id = 'phalanx', label = 'Self: lacks Phalanx > Phalanx', minLevel = 33, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PHALANX' } } },
      action = { type = 'cast_spell', args = { spells = { 'PHALANX_II', 'PHALANX' } } } },
    { id = 'protect', label = 'Self: lacks Protect > Protect (best)', minLevel = 7, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
      action = { type = 'cast_family', args = { family = 'PROTECT' } } },
    { id = 'shell', label = 'Self: lacks Shell > Shell (best)', minLevel = 17, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
      action = { type = 'cast_family', args = { family = 'SHELL' } } },
    { id = 'stoneskin', label = 'Self: lacks Stoneskin > Stoneskin', on = false, minLevel = 34, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN' } } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } },
    { id = 'blink', label = 'Self: lacks Blink > Blink', on = false, minLevel = 23, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'BLINK' } } },
      action = { type = 'cast_spell', args = { spell = 'BLINK' } } },
    { id = 'paralyze', label = 'Foe: party leader\'s target > Paralyze', minLevel = 6, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'PARALYZE' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'PARALYZE_II', 'PARALYZE' }, opening = { to = 1 } } } },
    { id = 'slow', label = 'Foe: party leader\'s target > Slow', minLevel = 13, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 1, next = 2, tool = { spell = 'SLOW' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'SLOW_II', 'SLOW' }, opening = { to = 2 } } } },
    { id = 'blind', label = 'Foe: party leader\'s target > Blind', minLevel = 8, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 2, next = 3, tool = { spell = 'BLIND' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'BLIND_II', 'BLIND' }, opening = { to = 3 } } } },
    { id = 'poisona_sub', label = 'Self: status = Poison > Poisona', minLevel = 6, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'POISON' } } },
      action = { type = 'cast_spell', args = { spell = 'POISONA' } } },
    { id = 'paralyna_sub', label = 'Self: status = Paralysis > Paralyna', minLevel = 9, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'PARALYSIS' } } },
      action = { type = 'cast_spell', args = { spell = 'PARALYNA' } } },
    { id = 'dia', label = 'Foe: party leader\'s target > Dia', on = false, minLevel = 1, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'DIA' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'DIA_III', 'DIA_II', 'DIA' }, opening = { to = 1 } } } },
    { id = 'bio', label = 'Foe: party leader\'s target > Bio', on = false, minLevel = 10, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'BIO' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'BIO_III', 'BIO_II', 'BIO' }, opening = { to = 1 } } } },
    { id = 'nuke', label = 'Foe: party leader\'s target: MP >= 70% > Nuke (best)', on = false, minLevel = 19, cat = 'nuke', keys = { mp = 70 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_above', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spells = { 'THUNDER_III', 'BLIZZARD_III', 'FIRE_III', 'AERO_III', 'THUNDER_II', 'BLIZZARD_II', 'FIRE_II', 'AERO_II', 'THUNDER', 'BLIZZARD', 'FIRE' } } } },
}

local PC_TIERS = {
    Beginner = { 'cure_red', 'cure', 'haste', 'refresh', 'protect', 'shell', 'paralyze', 'slow' },
    Intermediate = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'cure_red', 'cure', 'convert', 'composure', 'haste', 'refresh', 'phalanx', 'protect', 'shell', 'stoneskin', 'blink', 'paralyze', 'slow', 'blind', 'poisona_sub', 'paralyna_sub' },
    Advanced = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'chainspell', 'cure_red', 'cure', 'convert', 'composure', 'haste', 'refresh', 'phalanx', 'protect', 'shell', 'stoneskin', 'blink', 'paralyze', 'slow', 'blind', 'poisona_sub', 'paralyna_sub', 'dia', 'bio', 'nuke' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
