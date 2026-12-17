-----------------------------------
-- Gambits Revamped: the Ninja as DATA (NIN main; NIN/WAR is the test tank). Every row is a gambit line: Target + Conditions + Action from the
-- closed vocabulary (tools/presets/vocab_ids.json, docs/GAMBIT_VOCABULARY_ADDITIONS.md), built by gown_jobs/NIN.lua through the interpreter
-- (gown_rows.lua). Nothing here is code: to add a Ninja row, add a table to ROWS and its id to the tiers that should run it.
--
-- NEW SETS (2026-11-22): the tiers hold the condense proposal's order and rows (see the notes above TIERS).
--
-- Two families, one Rule Set. `self_is_tank` (the party's tank by the tank order PLD, NIN, WAR, DRK: H.isTank) picks which one acts:
--   TANK family (rows `tank_*`, `shadows*`, `kurayami`, `hojo`): open on the pulled foe (Provoke, shadows, engage), re-take hate when enmity
--     slips (Provoke, early Provoke when a member is about to take it, Defender), keep the foe turned away from the group (stand in front of
--     it, so the flank lines of the others work), step in front for a pull, never hold back (the tank never waits for the tank).
--   DD family (rows without the tank_ prefix): nothing heavy until the tank holds hate (hate level A, stable), back off when the foe's
--     attention is on me (level A) or about to be (level 3), stand behind the foe, nukes and weapon skills only behind the hate gate.
-- Levels are the REAL unlock levels of the generated tables (gown_common GOWN_DATA, from sql/spell_list.sql and abilities.sql): Utsusemi Ichi 12,
-- Ni 37, Kurayami Ichi 19 / Ni 44, Hojo Ichi 23 / Ni 48, Katon, Hyoton, Huton, Doton, Raiton, Suiton Ichi 15 / Ni 40, Yonin and Innin 40, Sange 75.
-- WAR sub abilities (sub level = min(sub job level, main / 2)): Provoke 5, Berserk 15, Defender 25 (Warcry 35 and Aggressor 45 are not used).
-- minLevel on a row is the main level at which its action can first unlock; the sub level is checked by the action itself (H.unlocked).
--
-- Hard rules, as data:
--   * never Dia or Bio: no row names them (the engine refuses them for a WHM, and no Ninja row has the family);
--   * Berserk is never a tank line: `berserk_sub` ships OFF and says self_is_tank = false even when a player switches it on;
--   * the elemental Ni wheel (`tank_ni_wheel`) is a nuke to hold hate with and is OFF by default; DD `ninjutsu` nukes stand behind the hate gate;
--   * a weapon skill row always has a hate gate: `tank_ws` needs hate level A on me, `ws` needs hate_stable (the tank at A for `stable` s);
--   * pull lines (`pull`) ship OFF and also need `i_am_puller`: they only ever act for the member the Squads Puller dropdown names;
--   * camp lines only act once the camp is started (`camp_started`), and positioning is `stand`, never the human player.
--
-- Ids the Core (gown_rows.lua) defines keep the Core's meaning; the ids the Core does not have are the Ninja's own, in gown_jobs/NIN_vocab.lua
-- (registered privately for her rows, R.tiers(data, V.vocab)), so the same id may mean something else for another job.
-----------------------------------
-- the katana weapon skills, best first, with the katana skill each needs
local LADDER = { { 'BLADE_KU', 250 }, { 'BLADE_TEN', 225 }, { 'BLADE_JIN', 200 }, { 'BLADE_EI', 175 }, { 'BLADE_CHI', 150 }, { 'BLADE_TO', 100 },
                 { 'BLADE_TEKI', 70 }, { 'BLADE_RETSU', 30 }, { 'BLADE_RIN', 5 } }

local ROWS = {
    -- NEW SETS (2026-11-22, docs/GAMBIT_CONDENSE_PROPOSAL.md). Every label is the new short wording "Target: Condition > Action". The first entry of a
    -- row's `when` is the visible left-half condition. Entries after it are the role guard (tank pack / damage pack, chosen by `self_is_tank` until the player
    -- decides how packs are picked) or a guard the action cannot carry yet (the engine core is not changed here, so behavior stays the same).

    -- food (eaten when a fight starts, not at spawn): two lines, one for a fight and one for the
    -- camp. Eat when her food has worn off (food_worn_off stays as the guard until the action skips itself). Never at spawn, load, recall or idle.
    { id = 'eat_food', label = 'Self: in combat > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off' } },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Self: camp started > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off' } },
      action = { type = 'eat_food' } },

    -- in town only movement speed counts: no buffs, no offense (hold all: everything except heals and rescue). a visible row
    -- (Self: in town > Hold).
    { id = 'town_quiet', label = 'Self: in town > Hold', ooc = 'both', keys = { besieged = 0 },
      target = { rule = 'self' }, when = { { cond = 'in_town' } },
      action = { type = 'hold', args = { scope = 'all', reason = 'town' } } },

    -- at camp, before START nothing is held; after START offense waits until the foe has reached the camp range (Squads' camp spot).
    -- the end of the hold is the visible condition Foe: near camp (12 yalms).
    { id = 'camp_wait_foe', label = 'Self: camp started > Hold (until Foe: near camp, 12 yalms)',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true } },
      action = { type = 'hold', args = { scope = 'offense' } } },

    -- HIDDEN GUARD (group = 'guard', the UI hides it): nothing offensive until the tank holds hate at level A for `stable` seconds. The proposal moves
    -- this into the target "Foe: targeting an ally"; the engine core is not changed here, so the row stays and the UI hides it.
    { id = 'hate_wait_open', label = 'Guard: hold offense until the tank holds hate (level A, stable)', group = 'guard', keys = { stable = 3 },
      target = { rule = 'self' },
      when = { { cond = 'self_is_tank', neg = true }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 }, neg = true } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'the tank does not hold the foe yet' } } },

    -- DD family. "Foe: targeting an ally" = the foe the tank is fighting once the tank holds it (hate_stable is the wait). Merges dd_engage_fight (the
    -- same Engage line, later in the fight: this row fires again whenever the tank holds the foe).
    { id = 'dd_engage', label = 'Foe: targeting an ally > Engage', keys = { stable = 3 },
      target = { rule = 'foe_of_tank' },
      when = { { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 } }, { cond = 'self_is_tank', neg = true },
               { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'engage' } },

    -- the foe's attention is on me: no heavy hate actions until the tank has it back (damage pack). The player has not decided (packs): unchanged.
    { id = 'hate_back_off', label = 'Self: hate on me > Hold',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'self_is_tank', neg = true } },
      action = { type = 'hold', args = { scope = 'heavy', seconds = 5, reason = 'back off' } } },

    -- 'Foe: hate rising' (a member other than the tank moved up a hate step in the last 3 s) replaces hate level 3.
    { id = 'hate_close', label = 'Self: hate rising > Hold (another member is taking the foe)', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'foe_hate_rising' }, { cond = 'self_is_tank', neg = true } },
      action = { type = 'hold', args = { scope = 'heavy', reason = 'hate rising' } } },

    -- TANK family (only while I hold the tank role). A second mob hits a party member: Provoke it off whoever it hits (the primary stays my target).
    -- the player has not decided (packs): unchanged.
    { id = 'tank_provoke_extra', label = 'Foe: targeting an ally > Provoke', minLevel = 18, sub = 'WAR',
      keys = { gap = 8 },
      target = { rule = 'foe_extra_aggro' }, when = { { cond = 'self_is_tank' }, { cond = 'hate_gap_over', args = { key = 'gap' } } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    -- opening and re-take in one line: the pulled foe is not on me -> Provoke it. The 8 s gap test leaves the row (Provoke's own 30 s recast is longer).
    { id = 'tank_provoke', label = 'Foe: party leader\'s target: hate not on me > Provoke', minLevel = 18, sub = 'WAR',
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'self_is_tank' } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    -- enmity is slipping: I still hold the foe but another member just moved up a hate step ('Foe: hate rising').
    { id = 'tank_provoke_close', label = 'Foe: party leader\'s target: hate rising > Provoke (early)', minLevel = 18, sub = 'WAR',
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'self_is_tank' }, { cond = 'foe_hate_rising' }, { cond = 'hate_gap_over', args = { key = 'gap' } } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    -- shadows: none left or one left (key `shadows`); the best Utsusemi she knows (Ni from 37, Ichi from 12). Merges shadows_pre: this one row now
    -- also runs out of combat (ooc), never in town (town_quiet holds first).
    { id = 'shadows', label = 'Self: lacks Shadows > Utsusemi', minLevel = 12, ooc = true, keys = { shadows = 1 },
      target = { rule = 'self' }, when = { { cond = 'no_shadows', args = { n = '@shadows' } } },
      action = { type = 'cast_family', args = { family = 'UTSUSEMI', pick = 'best_known' } } },

    -- Defender (WAR sub 25): the line is Self: HP < 70% (was 60% with "the foe is on me")
    { id = 'tank_defender', label = 'Self: HP < 70% > Defender', minLevel = 50, sub = 'WAR', keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp', who = 'self' } }, { cond = 'self_is_tank' }, { cond = 'missing_status', args = { effect = 'DEFENDER' } } },
      action = { type = 'use_ability', args = { ability = 'DEFENDER' } } },

    -- Yonin (40) keeps the foe's attention on a Ninja who faces it: a tank line (the DD line below is the catalog's, OFF)
    { id = 'tank_yonin', label = 'Self: lacks Yonin > Yonin', minLevel = 40,
      target = { rule = 'self' }, when = { { cond = 'missing_status', args = { effect = 'YONIN' } }, { cond = 'self_is_tank' } },
      action = { type = 'use_ability', args = { ability = 'YONIN' } } },

    -- hold the foe's facing: stand in front of it. The target "Foe: targeting me" is holds_hate.
    -- The guard and the action now measure ONE thing: the foe's own facing (its rotation byte). They did not before.
    -- The guard (is_in_front, the default rotation frame) and the action (stand with facing = 'toward_target') used two different
    -- references: the guard asked "does the foe face me?" (the rotation byte) while the action walked to "the direction the foe's
    -- TARGET is in" (the tank, the party leader: R.frontOf). In a live fight the two are the same thing -- a mob faces its target --
    -- but on the official run the foe is a Dummy at a saved sandbox spot, so its rotation byte is the spot's and never turns, while
    -- the tank is on the other side. The row then never satisfied its own guard: it asked for the spot it was already standing in
    -- ("already in place"), so it never acted. The action now takes the same frame as the guard (the foe's own facing), so the guard,
    -- the action and the check ask the same question. This is the same fix as the PLD rows tank_step_front / tank_hold_front.
    -- The trade-off of the rotation frame: it can chase a foe that turns (the spot follows the foe's rotation). That is covered by
    -- the official run, not here.
    { id = 'tank_turn_foe', label = 'Foe: targeting me > Stand in front of the foe', minLevel = 15,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'self_is_tank' },
               { cond = 'is_in_front', args = { who = 'self', of = 'foe' }, neg = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 0, yalms = 2, facing = 'rotation', tolerance = 20, reach = 3 } } },

    -- engage the pulled foe after Provoke and shadows had their turn (a step that is not learned or on recast is simply skipped)
    { id = 'tank_engage', label = 'Foe: party leader\'s target > Engage',
      target = { rule = 'foe' }, when = { { cond = 'self_is_tank' } },
      action = { type = 'engage' } },

    -- the elemental Ni wheel as a hate nuke when Provoke is not enough. OFF by default.
    { id = 'tank_ni_wheel', label = 'Foe: party leader\'s target: hate not on me > Elemental Ni (best)', on = false, minLevel = 40,   -- no MP gate: every ninjutsu costs 0 MP and a Ninja with a Warrior sub has none, so MP > 20% never passed
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'self_is_tank' } },
      action = { type = 'cast_family', args = { family = 'ELEMENTAL_NI', pick = 'wheel' } } },

    -- debuffs on the foe, both families. They are offense: for a DD the hate_wait_open guard stops them until the tank has the foe.
    { id = 'kurayami', label = 'Foe: party leader\'s target: lacks Blindness > Kurayami', minLevel = 19,
      target = { rule = 'foe' }, when = { { cond = 'missing_status', args = { effect = 'BLINDNESS' } } },
      action = { type = 'cast_family', args = { family = 'KURAYAMI', pick = 'best_known' } } },

    { id = 'hojo', label = 'Foe: party leader\'s target: lacks Slow > Hojo', minLevel = 23,
      target = { rule = 'foe' }, when = { { cond = 'missing_status', args = { effect = 'SLOW' } } },
      action = { type = 'cast_family', args = { family = 'HOJO', pick = 'best_known' } } },

    -- the tank's weapon skill: only with the foe on me (the target "Foe: targeting me" is holds_hate)
    { id = 'tank_ws', label = 'Foe: targeting me: TP >= 1000 > Weapon skill (best)', keys = { tp = 1000 },
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = '@tp' } }, { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'self_is_tank' } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'KATANA', ladder = LADDER } } },

    -- step in front of the pull target at camp so the pulled foe is turned to me
    { id = 'tank_pull_front', label = 'Foe: nearest visible: camp started > Move in front of the pull target', minLevel = 15, ooc = true, keys = { yalms = 3 },
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'camp_started' }, { cond = 'self_is_tank' }, { cond = 'pull_target_set' } },
      action = { type = 'move_to', args = { yalms = '@yalms' } } },

    -- a DD stands behind the foe (the tank keeps it turned away from the group). The target "Foe: targeting an ally" is foe_not_on_self.
    { id = 'behind', label = 'Foe: targeting an ally > Stand behind the foe', minLevel = 15,
      target = { rule = 'foe' }, when = { { cond = 'foe_not_on_self' }, { cond = 'self_is_tank', neg = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 180, yalms = 3, facing = 'toward_target', tolerance = 20, reach = 3.5 } } },

    -- Yonin and Innin as the catalog has them for a DD: OFF, a player switches them on (Innin only while the foe is not on me)
    { id = 'yonin', label = 'Self: hate on me > Yonin', on = false, minLevel = 40,
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'missing_status', args = { effect = 'YONIN' } } },
      action = { type = 'use_ability', args = { ability = 'YONIN' } } },

    { id = 'innin', label = 'Self: hate not on me > Innin', on = false, minLevel = 40,
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'missing_status', args = { effect = 'INNIN' } } },
      action = { type = 'use_ability', args = { ability = 'INNIN' } } },

    -- WAR sub Berserk is NEVER a tank line: OFF, and a tank refuses it even when switched on
    { id = 'berserk_sub', label = 'Self: in combat > Berserk', on = false, minLevel = 30, sub = 'WAR',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'self_is_tank', neg = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 } }, { cond = 'missing_status', args = { effect = 'BERSERK' } } },
      action = { type = 'use_ability', args = { ability = 'BERSERK' } } },

    -- elemental Ni nukes of a damage dealer: behind the hate gate, MP at 30% or more (the foe HP test is gone: the Ni may open the fight)
    { id = 'ninjutsu', label = 'Foe: targeting an ally > Elemental Ni (best)', minLevel = 15,   -- no MP test: ninjutsu costs 0 MP (tools are the cost)
      target = { rule = 'foe' },
      when = { { cond = 'self_is_tank', neg = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 } } },
      action = { type = 'cast_family', args = { family = 'NINJUTSU', pick = 'best_known' } } },

    { id = 'ws', label = 'Foe: targeting an ally: TP >= 1000 > Weapon skill (best)', keys = { tp = 1000 },
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = '@tp' } }, { cond = 'self_is_tank', neg = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'KATANA', ladder = LADDER } } },

    -- Sange (75): the shuriken storm, a damage dealer's ability behind the hate gate (skips itself while up)
    { id = 'sange', label = 'Foe: targeting an ally > Sange', minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'stable', default = 3 } }, { cond = 'self_is_tank', neg = true },
               { cond = 'missing_status', args = { effect = 'SANGE' } } },
      action = { type = 'use_ability', args = { ability = 'SANGE' } } },

    -- camp and pull (Squads supplies the camp spot and START; Gambits runs these lines after START)
    { id = 'camp_hold', label = 'Self: camp started > Stay at the camp spot', ooc = true, keys = { radius = 6 },
      target = { rule = 'camp_spot' },
      when = { { cond = 'camp_started' }, { cond = 'at_camp', args = { n = 6 }, neg = true }, { cond = 'self_pulling', neg = true } },
      action = { type = 'move_to', args = { yalms = '@radius' } } },

    -- the pull: Kurayami (19) on the pull target; OFF, and only for the member the camp panel names as the puller
    { id = 'pull', label = 'Foe: nearest visible: I am the puller > Kurayami (pull)', on = false, minLevel = 19, ooc = true, pull = true,
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'i_am_puller' }, { cond = 'camp_started' }, { cond = 'pull_target_set' }, { cond = 'self_pulling', neg = true } },
      action = { type = 'cast_family', args = { family = 'KURAYAMI', pick = 'best_known' } } },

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

-- the NEW SETS (docs/GAMBIT_CONDENSE_PROPOSAL.md section 5, NIN). The keys stay Beginner / Intermediate / Advanced (the UI shows Starter / Standard / Full).
-- Order is top to bottom. The hold rows (town, camp wait, the hate_wait_open guard) sit first so nothing offensive runs before them. Rows the proposal
-- drops stay in: town_quiet, camp_wait_foe, hate_close, tank_provoke_close (and ws_no_aoe below); tank/damage packs are still open (hate_back_off, tank_provoke_extra).
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'town_quiet', 'hate_wait_open', 'dd_engage', 'hate_back_off', 'tank_provoke', 'shadows', 'tank_engage', 'eat_food', 'eat_food_camp',
                 'kurayami', 'hojo', 'tank_ws', 'yonin', 'ws', 'camp_hold', 'pull' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'town_quiet', 'camp_wait_foe', 'hate_wait_open', 'dd_engage', 'hate_back_off', 'hate_close', 'tank_provoke_extra', 'tank_provoke',
                     'tank_provoke_close', 'shadows', 'tank_yonin', 'tank_turn_foe', 'tank_engage', 'eat_food', 'eat_food_camp', 'kurayami', 'hojo',
                     'tank_ws', 'tank_pull_front', 'behind', 'yonin', 'innin', 'berserk_sub', 'ws', 'camp_hold', 'pull' },
    Advanced = { 'ko_hold', 'ko_back_off', 'town_quiet', 'camp_wait_foe', 'hate_wait_open', 'dd_engage', 'hate_back_off', 'hate_close', 'tank_provoke_extra', 'tank_provoke',
                 'tank_provoke_close', 'shadows', 'tank_defender', 'tank_yonin', 'tank_turn_foe', 'tank_engage', 'eat_food', 'eat_food_camp', 'tank_ni_wheel', 'kurayami',
                 'hojo', 'tank_ws', 'tank_pull_front', 'behind', 'yonin', 'innin', 'berserk_sub', 'ws', 'ninjutsu', 'sange', 'camp_hold', 'pull' },
}

-- the area weapon skill switch: the first line of every tier, ON by default (core/server/gown_ws_data.lua lists the area ones).
-- decided: it stays a visible first row (ON) in every melee job.
ROWS[#ROWS + 1] = { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills (Cyclone, Circle Blade, Shockwave ...)', on = true, minLevel = 1, ooc = 'both',
    target = { rule = 'self' }, when = {}, action = { type = 'ws_no_aoe', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 1, 'ws_no_aoe') end
ROWS[#ROWS + 1] = { id = 'sc_partner', label = 'Self: always > Skillchain with the party', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Skillchain with the party', help = { 'Weapon skills are picked and timed to chain with the party.', 'Follows the chain on the foe; off = she picks and times her own.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Skillchain with the party',
    helpLeft = 'Weapon skills are picked and timed to chain with the party.', helpRight = 'Follows the chain on the foe; off = she picks and times her own.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 2, 'sc_partner') end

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
    { id = 'shadows', label = 'Self: lacks Shadows > Utsusemi', minLevel = 12, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'no_shadows' } },
      action = { type = 'cast_family', args = { family = 'UTSUSEMI' } } },
    { id = 'yonin', label = 'Self: hate on me > Yonin', minLevel = 40, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'missing_status', args = { effect = 'YONIN' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'YONIN' } } },
    { id = 'innin', label = 'Self: hate not on me > Innin', on = false, minLevel = 40, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'missing_status', args = { effect = 'INNIN' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'INNIN' } } },
    { id = 'defender_sub', label = 'Self: HP < 70% > Defender', minLevel = 50, cat = 'buff', keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'DEFENDER' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'DEFENDER' } } },
    { id = 'tank_provoke', label = 'Foe: party leader\'s target: hate not on me > Provoke', minLevel = 18, cat = 'hate',
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },
    { id = 'kurayami', label = 'Foe: party leader\'s target > Kurayami', minLevel = 19, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'KURAYAMI_NI' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'KURAYAMI_NI', 'KURAYAMI_ICHI' }, opening = { to = 1 } } } },
    { id = 'hojo', label = 'Foe: party leader\'s target > Hojo', minLevel = 23, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 1, next = 2, tool = { spell = 'HOJO_NI' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'HOJO_NI', 'HOJO_ICHI' }, opening = { to = 2 } } } },
    { id = 'ninjutsu', label = 'Foe: party leader\'s target: MP >= 50% > Elemental Ni (best)', on = false, minLevel = 15, cat = 'nuke', keys = { mp = 50 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_above', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spells = { 'RAITON_SAN', 'HYOTON_SAN', 'KATON_SAN', 'RAITON_NI', 'HYOTON_NI', 'KATON_NI', 'RAITON_ICHI', 'HYOTON_ICHI', 'KATON_ICHI' } } } },
    { id = 'ws_close', label = 'Foe: party leader\'s target: skillchain open > Weapon skill', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'BLADE_KU', 250 }, { 'BLADE_TEN', 225 }, { 'BLADE_JIN', 200 }, { 'BLADE_EI', 175 }, { 'BLADE_CHI', 150 }, { 'BLADE_TO', 100 }, { 'BLADE_TEKI', 70 }, { 'BLADE_RETSU', 30 }, { 'BLADE_RIN', 5 } } } } },
    { id = 'ws', label = 'Foe: party leader\'s target: TP >= 1000 > Weapon skill (best)', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'BLADE_KU', 250 }, { 'BLADE_TEN', 225 }, { 'BLADE_JIN', 200 }, { 'BLADE_EI', 175 }, { 'BLADE_CHI', 150 }, { 'BLADE_TO', 100 }, { 'BLADE_TEKI', 70 }, { 'BLADE_RETSU', 30 }, { 'BLADE_RIN', 5 } } } } },
    { id = 'sange', label = 'Foe: party leader\'s target: in combat > Sange', on = false, minLevel = 75, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'SANGE' } } },
}

local PC_TIERS = {
    Beginner = { 'ws_no_aoe', 'shadows', 'yonin', 'ws_close', 'ws' },
    Intermediate = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'shadows', 'yonin', 'defender_sub', 'tank_provoke', 'kurayami', 'hojo', 'ws_close', 'ws' },
    Advanced = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'shadows', 'yonin', 'innin', 'defender_sub', 'tank_provoke', 'kurayami', 'hojo', 'ninjutsu', 'ws_close', 'ws', 'sange' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
