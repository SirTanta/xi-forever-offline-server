-----------------------------------
-- Gambits Revamped: the Scholar as DATA. Every row is a gambit line: Target + Conditions + Action from the fixed vocabulary (gown_rows.lua).
-- Source: presets/catalog-text/SCH_<Tier>.gambit.txt (the written lines) plus the player's rules in docs/requirements/MASTER_REQUIREMENTS.md. Nothing here is code:
-- to add a Scholar row, add a table to ROWS and its id to the tiers that should run it. gown_jobs/SCH.lua builds the tier tables through the
-- interpreter.
--
-- Level gates are the REAL unlock levels from the generated spell and ability tables (gown_common GOWN_DATA, tests/engine/gen_gown_data.py, SCH is
-- job 20): minLevel is the first level at which the row's spell or ability exists (H.castSpell and H.useAbility check the same tables again).
-- A sub job row (`sub = 'RDM'`) runs only while the effective sub job is that job, and its minLevel is the MAIN level at which the SUB level
-- reaches the unlock: sub level = min(sub job level, floor(main / 2)), the sub job opens at main 18, so minLevel = max(18, 2 * the sub unlock).
-- At level 50 with RDM as the sub job the sub level is 25.
--
-- Group rows are NOT repeated here. The hate holds (opening wait, back off), town_quiet, camp hold and camp wait are the shared group rows that
-- every non-tank mate gets from the engine (gown_common H.SHARED and H.CAMP), exactly as for the Bard. What this file adds for them are the
-- Scholar's own lines that read hate: nukes and helixes need the tank at hate level A and step down with MY hate level (hate_level).
--
-- the player's rules kept here (rows that are ON): no Dia or Bio line is ON (dia_sub ships OFF, also for the RDM sub job); Regen only when someone is
-- yellow (hp_below 75 or less); smallest cure that covers the hurt, big cures only in the red; buffs only when the effect is missing (no timers);
-- Stoneskin ships OFF (no spam); RDM Convert only in an emergency (out of MP while someone needs a heal, through the mp_below gate); every
-- spell aimed at a foe waits for hate (hate_stable: the tank at level A for 3 s, then hate_level: my own level); nothing automatic in town (the shared town_quiet row); no weapon skill row
-- (the Scholar never opens with one); sub job lines use the SUB level; pull lines ship OFF and are switched on for the chosen puller only.
--
--   target  = self | ally_tank | ally_healer | ally_lowest_hp | ally_any | party_area | foe_party_target | foe_pull_target
--   when    = in_combat, standing_still, hp_below, mp_below, mp_above, allies_hp_below, hit_since_last, missing_status, has_status, ability_ready,
--             healer_exists, foes_at_least, chain_window, hate_stable, hate_level, camp_started, i_am_puller, pull_target_set, self_pulling
--   action  = cast_family | cast_spell | use_ability | sequence | stand | move_to
--   The ids the Core has (self, ally_tank, ally_healer, in_combat, chain_window, hate_stable, hate_level, camp_started, i_am_puller, stand) are
--   the Core's; the rest are the Scholar's own, in gown_jobs/SCH_vocab.lua (loaded with this job only).
--   settings (keys) are read as args { key = <name>, n = <default> }: `!gown set <slot> <row> <key> <value>` tunes them live.
-- the player's order, like real gambits: top to bottom, the first row that passes acts.
-- NEW SETS: the three tiers are the proposal's Starter / Standard / Full (docs/GAMBIT_CONDENSE_PROPOSAL.md section 5); `guard = true` on a condition hides it from the UI.
-----------------------------------
local ROWS = {
    -- NEW SETS (2026-11-22, docs/GAMBIT_CONDENSE_PROPOSAL.md): every row reads as ONE line, Target + one visible Condition > Action, and `label` is
    -- that line. A condition marked `guard = true` is an engine guard the player never reads (busy, hate gate, MP gate, Arts, ready checks): the
    -- interpreter runs it exactly as before (behavior unchanged), the UI hides it. A row with group = 'guard' is hidden whole.
    -- food (eaten when a fight starts, not at spawn): eat when a fight (or the camp) has
    -- started and her food has worn off (the FOOD effect is gone AND the last meal's own duration has run out). Never at spawn, load, recall or idle.
    -- Split in two lines: one for the fight, one for the camp.
    { id = 'eat_food_fight', label = 'Self: in combat ▶ Eat food', ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat' }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Self: camp started ▶ Eat food', ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    -- Dark Arts for the burst: only when the chain window is open and a healer is in the party (without a healer she keeps Light Arts and the
    -- white stratagems; the heals and Accession, Celerity, Penury need Light Arts). Out of combat she goes back to Light Arts (light_arts_back)
    { id = 'dark_arts', label = 'Self: skillchain open ▶ Dark Arts', minLevel = 10,
      target = { rule = 'self' },
      when = { { cond = 'chain_window', args = { max_age = 8 } },
               { cond = 'in_combat', guard = true }, { cond = 'healer_exists', guard = true }, { cond = 'foes_at_least', args = { n = 1 }, guard = true },
               { cond = 'missing_status', args = { effect = 'DARK_ARTS' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'DARK_ARTS' } } },

    -- positioning is a line: the backline line (gown_stand.lua), a healer slot in the centre, side by side behind the tank, in a fight; nothing
    -- walks the human player. Not while she is out on a pull: the puller walks home first (pull_return), else the two walks pull her back and forth
    { id = 'backline_line', label = 'Ally: tank: in combat ▶ Stand in the backline', minLevel = 1,
      target = { rule = 'ally_tank' }, when = { { cond = 'in_combat' }, { cond = 'self_pulling', neg = true, guard = true } },
      action = { type = 'stand', args = { angle = 'backline', anchor = 'tank', yalms = 11, side = 60 } } },

    -- emergency: Celerity (fast cast) for someone under 30% (was 25%). The Cure row right below (cure_red) is the second step: two rows in order.
    -- Needs Light Arts (guard). ( C1) The four stratagem rows (Celerity, Accession, Penury, Alacrity) also wait while their own effect is up: the recast
    -- of each is 1 s in the ledger, so they fired again on every tick before the cure row below them got its turn, and burned a stratagem charge each time
    { id = 'celerity_cure', label = 'Ally (any): HP < 30% ▶ Celerity', minLevel = 25, ooc = 'both',
      keys = { hp = 30 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { key = 'hp', n = 30 } },
               { cond = 'has_status', args = { effect = 'LIGHT_ARTS', who = 'self' }, guard = true },
               { cond = 'has_status', args = { effect = 'CELERITY', who = 'self' }, neg = true, guard = true },
               { cond = 'ability_ready', args = { ability = 'CELERITY' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'CELERITY' } } },

    -- in the red (30%, was 35%): the smallest cure that covers, up to the best she has. One cure per hit (hit_since_last, a guard)
    { id = 'cure_red', label = 'Ally (any): HP < 30% ▶ Cure (biggest)', minLevel = 5, ooc = 'both',
      keys = { hp = 30, gap = 2 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { key = 'hp', n = 30 } }, { cond = 'hit_since_last', args = { act = 'cure', key = 'gap', gap = 2 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 5 } } },

    -- Accession: three or more under 70% (was 60%), Light Arts up: the next cure reaches the party. The Cure row below (cure) is the second step
    { id = 'accession', label = 'Party: 3 or more allies: HP < 70% ▶ Accession', minLevel = 40,
      target = { rule = 'party_area' },
      when = { { cond = 'allies_hp_below', args = { count = 3, n = 70 } },
               { cond = 'in_combat', guard = true },
               -- retail range: the next cure goes to the most hurt member and reaches only those within 10 yalms of it (AI_RANGE_ASSUMPTIONS.md fix 4)
               { cond = 'party_in_area', args = { radius = 10, group = 'party', center = 'most_hurt', cast = 20, below = 70, n = 3 }, guard = true },
               { cond = 'has_status', args = { effect = 'LIGHT_ARTS', who = 'self' }, guard = true },
               { cond = 'has_status', args = { effect = 'ACCESSION', who = 'self' }, neg = true, guard = true },
               { cond = 'ability_ready', args = { ability = 'ACCESSION' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'ACCESSION' } } },

    -- Penury: low on MP and someone hurt (70%, was 60%): half the MP for the cure. The Cure row below (cure) is the second step. The MP gate (10 to
    -- 40%) is visible now (split visible: Self MP < 40%; the 10% floor, Light Arts and the ready test stay inside Penury)
    { id = 'penury_cure', label = 'Ally (any): HP < 70% ▶ Penury', minLevel = 10,
      keys = { hp = 70, mp = 40, mp_min = 10 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { key = 'hp', n = 70 } },
               { cond = 'in_combat', guard = true },
               { cond = 'mp_below', args = { key = 'mp', n = 40 } }, { cond = 'mp_above', args = { key = 'mp_min', n = 10 }, guard = true },
               { cond = 'has_status', args = { effect = 'LIGHT_ARTS', who = 'self' }, guard = true },
               { cond = 'has_status', args = { effect = 'PENURY', who = 'self' }, neg = true, guard = true },
               { cond = 'ability_ready', args = { ability = 'PENURY' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PENURY' } } },

    -- light cures: up to Cure III outside the red, one cure per hit (70%, was 60%)
    { id = 'cure', label = 'Ally (any): HP < 70% ▶ Cure (smallest)', minLevel = 5, ooc = 'both',
      keys = { hp = 70, gap = 4 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { key = 'hp', n = 70 } }, { cond = 'hit_since_last', args = { act = 'cure', key = 'gap', gap = 4 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 3 } } },

    -- Regen on the tank when it is hurt (70%, was 75%); standing still is the busy guard, the effect missing is the repeat guard
    { id = 'regen', label = 'Ally: tank: HP < 70% ▶ Regen', minLevel = 18, ooc = 'both',
      keys = { hp = 70 },
      target = { rule = 'ally_tank' },
      when = { { cond = 'hp_below', args = { key = 'hp', n = 70 } },
               { cond = 'standing_still', guard = true }, { cond = 'missing_status', args = { effect = 'REGEN' }, guard = true } },
      action = { type = 'cast_family', args = { family = 'REGEN', pick = 'best_known' } } },

    -- Perpetuance (87): not reachable at 50, written so the line exists for the tier it belongs to (90%, was 80%). The Regen row below is the second step
    { id = 'perpetuance', label = 'Party: 2 or more allies: HP < 90% ▶ Perpetuance', on = false, minLevel = 87,
      target = { rule = 'party_area' },
      when = { { cond = 'allies_hp_below', args = { count = 2, n = 90 } }, { cond = 'in_combat', guard = true },
               { cond = 'ability_ready', args = { ability = 'PERPETUANCE' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PERPETUANCE' } } },

    -- Immanence (87): not reachable at 50. The nuke row below (nuke_window) is the second step
    { id = 'immanence_chain', label = 'Foe: targeting an ally: skillchain open ▶ Immanence', on = false, minLevel = 87,
      keys = { mp = 50 }, offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'chain_window', args = { max_age = 8 } }, { cond = 'in_combat', guard = true },
               { cond = 'mp_above', args = { key = 'mp', n = 50 }, guard = true },
               { cond = 'ability_ready', args = { ability = 'IMMANENCE' }, guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', at_most = 1 }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'IMMANENCE' } } },

    -- Alacrity under Dark Arts, inside the chain window, only with the tank holding hate and my own hate level low. The nuke row below is the second step
    { id = 'alacrity_nuke', label = 'Foe: targeting an ally: skillchain open ▶ Alacrity', minLevel = 25,
      keys = { mp = 50 }, offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'chain_window', args = { max_age = 8 } }, { cond = 'in_combat', guard = true }, { cond = 'standing_still', guard = true },
               { cond = 'mp_above', args = { key = 'mp', n = 50 }, guard = true },
               { cond = 'has_status', args = { effect = 'DARK_ARTS', who = 'self' }, guard = true },
               { cond = 'has_status', args = { effect = 'ALACRITY', who = 'self' }, neg = true, guard = true },
               { cond = 'ability_ready', args = { ability = 'ALACRITY' }, guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', at_most = 1 }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'ALACRITY' } } },

    -- the nuke: in the chain window, the tank holds hate at level A and my own hate level is 0 or 1: best tier (cap 2). At hate level 2 the proposal
    -- has the nuke itself drop to Tier I (needs the engine); until then the hidden guard row nuke_low below does it
    { id = 'nuke_window', label = 'Foe: targeting an ally: skillchain open ▶ Nuke (best)', minLevel = 4,
      keys = { mp = 30 }, offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'chain_window', args = { max_age = 8 } }, { cond = 'in_combat', guard = true }, { cond = 'standing_still', guard = true },
               { cond = 'mp_above', args = { key = 'mp', n = 30 }, guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', at_most = 1 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'NUKE', pick = 'best_known', cap = 2 } } },

    -- HIDDEN GUARD (proposal: merged into nuke_window, "the nuke picks the tier"). Kept so the Tier I nuke at hate level 2 keeps working until the
    -- engine owns the tier choice; the UI hides it (group = 'guard'). It is not one of the visible gambits of any set
    { id = 'nuke_low', label = 'Foe: targeting an ally: skillchain open ▶ Nuke (Tier I, hate level 2)', group = 'guard', minLevel = 4,
      keys = { mp = 30 }, offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'chain_window', args = { max_age = 8 } }, { cond = 'in_combat', guard = true }, { cond = 'standing_still', guard = true },
               { cond = 'mp_above', args = { key = 'mp', n = 30 }, guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', level = 2 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'NUKE', pick = 'best_known', cap = 1 } } },

    -- helix: a damage over time on the foe, once, with the same hate rules
    { id = 'helix', label = 'Foe: targeting an ally: lacks Helix ▶ Helix (best)', minLevel = 18,
      keys = { mp = 40 }, offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'HELIX' } }, { cond = 'in_combat', guard = true }, { cond = 'standing_still', guard = true },
               { cond = 'mp_above', args = { key = 'mp', n = 40 }, guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', at_most = 1 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'HELIX', pick = 'best_known' } } },

    -- enhancing: only when the effect is missing, no timers
    { id = 'protect', label = 'Ally (any): lacks Protect ▶ Protect (best)', minLevel = 10, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
      action = { type = 'cast_family', args = { family = 'PROTECT', pick = 'best_known' } } },

    { id = 'shell', label = 'Ally (any): lacks Shell ▶ Shell (best)', minLevel = 20, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
      action = { type = 'cast_family', args = { family = 'SHELL', pick = 'best_known' } } },

    -- Stoneskin ships OFF (no Stoneskin spam): on the tank only when the effect is missing
    { id = 'stoneskin', label = 'Ally: tank: lacks Stoneskin ▶ Stoneskin', on = false, minLevel = 44, ooc = 'both',
      target = { rule = 'ally_tank' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN' } } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } },

    -- never switches away from Dark Arts (the other two tests are guards)
    { id = 'light_arts', label = 'Self: lacks Light Arts ▶ Light Arts', minLevel = 10, ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'LIGHT_ARTS' } }, { cond = 'standing_still', guard = true },
               { cond = 'missing_status', args = { effect = 'DARK_ARTS' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'LIGHT_ARTS' } } },

    -- back from Dark Arts to Light Arts (only fires while Dark Arts is on). ( C1) It used to wait for the end of the fight: after the first chain window
    -- of a fight she stayed in Dark Arts, and Celerity, Accession and Penury (each needs Light Arts) were dead until the fight was over. Now the chain window
    -- closing is enough (no skillchain open on the foe: the same window dark_arts opened for), in a fight or out of it
    { id = 'light_arts_back', label = 'Self: skillchain closed ▶ Light Arts', minLevel = 10, ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'chain_window', args = { max_age = 8 }, neg = true }, { cond = 'standing_still', guard = true },
               { cond = 'has_status', args = { effect = 'DARK_ARTS', who = 'self' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'LIGHT_ARTS' } } },

    { id = 'sublimation', label = 'Self: MP < 50% ▶ Sublimation', minLevel = 35, ooc = 'both',
      keys = { mp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { key = 'mp', n = 50 } },
               { cond = 'missing_status', args = { effect = 'SUBLIMATION_ACTIVATED' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SUBLIMATION' } } },

    -- RDM as the sub job (SUB level): Slow and Paralyze on the foe. The sub level is about half the main (25 at main 50): Slow 13, Paralyze 6
    { id = 'slow_sub', label = 'Foe: targeting an ally: lacks Slow ▶ Slow', sub = 'RDM', minLevel = 26,
      offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'SLOW' } }, { cond = 'in_combat', guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', at_most = 1 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'SLOW' } } },

    { id = 'paralyze_sub', label = 'Foe: targeting an ally: lacks Paralysis ▶ Paralyze', sub = 'RDM', minLevel = 18,
      offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'PARALYSIS' } }, { cond = 'in_combat', guard = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'hate_level', args = { who = 'self', at_most = 1 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'PARALYZE' } } },

    -- Dia is never automatic for any job: the line exists and ships OFF
    { id = 'dia_sub', label = "Foe: party leader's target: lacks Dia ▶ Dia", sub = 'RDM', on = false, minLevel = 18,
      offense = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'DIA' } }, { cond = 'in_combat', guard = true }, { cond = 'missing_status', args = { effect = 'BIO' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'DIA' } } },

    -- RDM Haste (sub level 48) and Phalanx (sub level 33): the sub level is half the main, so these open at main 96 and 66; not reachable at the
    -- current cap for Haste. Written so the line exists the day the cap allows it
    { id = 'haste_sub', label = 'Ally (any): lacks Haste ▶ Haste', sub = 'RDM', minLevel = 96, ooc = 'both',
      target = { rule = 'ally_any' },
      when = { { cond = 'missing_status', args = { effect = 'HASTE' } } },
      action = { type = 'cast_spell', args = { spell = 'HASTE' } } },

    { id = 'phalanx_sub', label = 'Ally: tank: lacks Phalanx ▶ Phalanx', sub = 'RDM', on = false, minLevel = 66,
      target = { rule = 'ally_tank' },
      when = { { cond = 'missing_status', args = { effect = 'PHALANX' } }, { cond = 'in_combat', guard = true } },
      action = { type = 'cast_spell', args = { spell = 'PHALANX' } } },

    -- pulling: the Scholar pulls with a spell. ON only for the chosen puller (the host switches it on); needs START (camp started)
    { id = 'pull', label = 'Foe: nearest visible: I am the puller ▶ Stone (pull)', on = false, minLevel = 4, ooc = 'both', offense = true,
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'i_am_puller' }, { cond = 'in_combat', neg = true, guard = true }, { cond = 'camp_started', guard = true },
               { cond = 'pull_target_set', guard = true }, { cond = 'self_pulling', neg = true, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'STONE' } } },

    { id = 'pull_return', label = 'Self: I am the puller ▶ Return to the camp spot', on = false, minLevel = 4, ooc = 'both',
      target = { rule = 'camp_spot' },
      when = { { cond = 'i_am_puller' }, { cond = 'camp_started', guard = true }, { cond = 'self_pulling', guard = true } },
      action = { type = 'move_to', args = { yalms = 2 } } },

    -- ANY KO'd ally (headless QA F1; was the party leader only): the Raise on the body from a spot no foe sees (gown_raise.lua). The target is ally_ko = H.koTargets, the one Raise rule of the WHM's
    -- raise rows (a player with the Raise window open and a trust that is no squad mate never; the leader is one of them). The lines above walk her there
    -- (raise_safe_step); this one casts. On the stock engine the mates despawn when the leader falls and this never runs.
    -- ( C1) SCH (and RDM) had the Raise only: ko_raise needs her to be standing at the safe spot already, and nothing walked her there (WHM has these two
    -- lines, raise_safe_step and raise_step). Same actions and conditions as WHM's, aimed at the party leader's body: a foe near it (ko_exposed) and a safe spot
    -- (ko_safe_spot): walk to the safe spot; no foe near and not in combat: walk into Raise range. ko_raise then casts from where she stands
    { id = 'raise_safe_step', label = 'Ally (any): status = KO + foe near > Walk to a safe spot', on = true, ooc = 'both', minLevel = 35,
      target = { rule = 'ally_ko' },
      when = { { cond = 'ko_exposed' }, { cond = 'ko_safe_spot' } },
      action = { type = 'raise_step_safe' } },
    { id = 'raise_step', label = 'Ally (any): status = KO + not in combat > Walk into Raise range', on = true, ooc = 'both', minLevel = 35,
      target = { rule = 'ally_ko' },
      when = { { cond = 'in_combat', neg = true }, { cond = 'ko_exposed', neg = true } },
      action = { type = 'raise_step_in' } },

    { id = 'ko_raise', label = 'Ally (any): status = KO and safe > Raise (best)', on = true, minLevel = 35, ooc = true, keys = { retry = 30 }, cat = 'heal',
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

-- the tiers (data keys Beginner / Intermediate / Advanced; the UI shows Starter / Standard / Full): the NEW SETS of the proposal, in its order.
-- 'nuke_low' is a hidden guard row (group = 'guard') that follows nuke_window; it is not one of the visible gambits. A row whose level is not
-- reached is skipped by the engine (minLevel), so a tier may list rows the mate grows into.
local TIERS = {
    Beginner = { 'ko_raise', 'raise_safe_step', 'raise_step', 'pull', 'cure_red', 'eat_food_fight', 'eat_food_camp', 'cure', 'regen', 'backline_line', 'light_arts', 'protect', 'shell' },
    Intermediate = { 'ko_raise', 'raise_safe_step', 'raise_step', 'pull', 'pull_return', 'celerity_cure', 'cure_red', 'eat_food_fight', 'eat_food_camp', 'accession',
                     'penury_cure', 'cure', 'regen', 'backline_line', 'nuke_window', 'nuke_low', 'helix', 'light_arts', 'protect', 'shell', 'stoneskin', 'sublimation',
                     'slow_sub', 'paralyze_sub', 'dia_sub' },
    Advanced = { 'ko_raise', 'raise_safe_step', 'raise_step', 'pull', 'pull_return', 'celerity_cure', 'cure_red', 'eat_food_fight', 'eat_food_camp', 'accession', 'perpetuance',
                 'penury_cure', 'cure', 'regen', 'dark_arts', 'backline_line', 'immanence_chain', 'alacrity_nuke', 'nuke_window', 'nuke_low', 'helix', 'light_arts',
                 'light_arts_back', 'protect', 'shell', 'stoneskin', 'sublimation', 'slow_sub', 'paralyze_sub', 'dia_sub', 'haste_sub', 'phalanx_sub' },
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
    { id = 'cure_red', label = 'Ally (any): HP < 30% > Cure (best)', minLevel = 5, cat = 'heal', keys = { hp = 30 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = {},
      action = { type = 'cast_family', args = { family = 'CURE' } } },
    { id = 'accession', label = 'Party: 3+ allies HP < 75% > Accession', minLevel = 40, cat = 'buff',
      target = { rule = 'party_area' },
      when = { { cond = 'party_hurt_3_75' } },
      action = { type = 'use_ability', args = { ability = 'ACCESSION' } } },
    { id = 'penury_cure', label = 'Party: 2+ allies HP < 75% > Penury', minLevel = 10, cat = 'buff',
      target = { rule = 'party_area' },
      when = { { cond = 'party_hurt_2_75' } },
      action = { type = 'use_ability', args = { ability = 'PENURY' } } },
    { id = 'cure', label = 'Ally (any): HP < 70% > Cure (smallest)', minLevel = 5, cat = 'heal', keys = { hp = 70 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = {},
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering' } } },
    { id = 'raise', label = 'Ally (any): status = KO + not in combat > Raise (best)', minLevel = 35, cat = 'heal', ooc = 'both',
      target = { rule = 'ally_ko' },
      when = { { cond = 'fight_off' } },
      action = { type = 'cast_family', args = { family = 'RAISE' } } },
    { id = 'poisona', label = 'Self: status = Poison > Poisona', minLevel = 10, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'POISON' } } },
      action = { type = 'cast_spell', args = { spell = 'POISONA' } } },
    { id = 'erase', label = 'Self: status = Erasable > Erase', minLevel = 39, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'status_erasable' } },
      action = { type = 'cast_spell', args = { spell = 'ERASE' } } },
    { id = 'light_arts', label = 'Self: lacks Light Arts > Light Arts', minLevel = 10, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'LIGHT_ARTS' } }, { cond = 'missing_status', args = { effect = 'DARK_ARTS' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'LIGHT_ARTS' } } },
    { id = 'regen', label = 'Self: HP < 70% > Regen (best)', minLevel = 18, cat = 'buff', keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'REGEN' }, guard = true } },
      action = { type = 'cast_family', args = { family = 'REGEN' } } },
    { id = 'protect', label = 'Self: lacks Protect > Protect (best)', minLevel = 10, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
      action = { type = 'cast_family', args = { family = 'PROTECT' } } },
    { id = 'shell', label = 'Self: lacks Shell > Shell (best)', minLevel = 20, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
      action = { type = 'cast_family', args = { family = 'SHELL' } } },
    { id = 'sublimation', label = 'Self: MP < 50% > Sublimation', minLevel = 35, cat = 'buff', ooc = 'both', keys = { mp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { n = '@mp' } } },
      action = { type = 'use_ability', args = { ability = 'SUBLIMATION' } } },
    { id = 'stoneskin', label = 'Self: lacks Stoneskin > Stoneskin', on = false, minLevel = 44, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN' } } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } },
    { id = 'alacrity_nuke', label = 'Foe: party leader\'s target: skillchain open > Alacrity', minLevel = 25, cat = 'buff',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' } },
      action = { type = 'use_ability', args = { ability = 'ALACRITY' } } },
    { id = 'nuke_window', label = 'Foe: party leader\'s target: skillchain open > Nuke (best)', minLevel = 4, cat = 'nuke',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' } },
      action = { type = 'cast_spell', args = { spells = { 'THUNDER_IV', 'BLIZZARD_IV', 'FIRE_IV', 'AERO_IV', 'WATER_IV', 'STONE_IV', 'THUNDER_III', 'BLIZZARD_III', 'FIRE_III', 'AERO_III', 'WATER_III', 'STONE_III', 'THUNDER_II', 'BLIZZARD_II', 'FIRE_II', 'AERO_II', 'STONE_II', 'THUNDER', 'BLIZZARD', 'FIRE', 'STONE' } } } },
    { id = 'helix', label = 'Foe: party leader\'s target > Helix (best)', minLevel = 18, cat = 'nuke',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'NOCTOHELIX' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'NOCTOHELIX', 'LUMINOHELIX', 'IONOHELIX', 'CRYOHELIX', 'PYROHELIX', 'ANEMOHELIX', 'HYDROHELIX', 'GEOHELIX' }, opening = { to = 1 } } } },
}

local PC_TIERS = {
    Beginner = { 'cure_red', 'cure', 'poisona', 'light_arts', 'regen', 'protect', 'shell' },
    Intermediate = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'cure_red', 'accession', 'penury_cure', 'cure', 'raise', 'poisona', 'erase', 'light_arts', 'regen', 'protect', 'shell', 'sublimation', 'nuke_window', 'helix' },
    Advanced = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'cure_red', 'accession', 'penury_cure', 'cure', 'raise', 'poisona', 'erase', 'light_arts', 'regen', 'protect', 'shell', 'sublimation', 'stoneskin', 'alacrity_nuke', 'nuke_window', 'helix' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
