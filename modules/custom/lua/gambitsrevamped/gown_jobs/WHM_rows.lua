-----------------------------------
-- Gambits Revamped: the White Mage as DATA. Every row is a gambit line: Target + ONE visible Condition + Action from the vocabulary in
-- gown_rows.lua and the WHM additions registered by gown_jobs/WHM.lua (docs/GAMBIT_VOCABULARY_ADDITIONS.md, "White Mage vocabulary"). Nothing here
-- is code: to add a WHM row, add a table to ROWS and its id to the sets that should run it.
--
-- The new language (docs/GAMBIT_CONDENSE_PROPOSAL.md, applied for WHM):
--   * left half = Target + ONE visible condition (the first `when` entry); right half = the action only.
--   * a `when` entry with guard = true is an engine guard the player never reads (the UI hides it). It is still evaluated, so the behavior is the
--     same as before; the proposal moves these into the engine later. Guards used here: in_combat, foe_exists, hit_since_last (one cure per hit),
--     camping_or_fight, food_worn_off, in_party, missing_status REGEN and DIVINE_SEAL, hp_above (Convert), ally_down, and the pull's camp tests.
--   * a row with group = 'guard' would be a whole row the UI hides. WHM has none (her old rows are all real choices).
--   * the TIERS keys stay Beginner / Intermediate / Advanced as DATA keys; the UI shows them as Starter / Standard / Full. Their content and order
--     are the proposal's New Sets for WHM (docs/GAMBIT_CONDENSE_PROPOSAL.md, section 5).
-- Changes against the old WHM rows, all from the approved proposal:
--   * eat_food is two lines now: eat_food_fight (Self: in combat) and eat_food_camp (Self: camp started); same action, same worn-off guard.
--   * the HP steps snap to the fixed list: cure_red 25 -> 30, cure 65 -> 70, regen 75 -> 70, Convert 20 -> 10 percent MP. The party counts use the
--     new condition "Party N+ allies under X% HP" (X is 75 or 50): Curaga 65 -> 75, Benediction (group) now 3+ allies under 50 (was the red, 25).
--   * Curable and Erasable are status groups (the new language names them as one condition each); they were data groups already.
--   * the Beginner-only 75 percent Cure override is gone: the Starter set cures at 70 like the others.
-- the player's rules, as data:
--   * Dia and Bio: lines present, OFF, and the hard rule no_dia_bio refuses the switch-on (AGENTS.md: no automatic Dia or Bio, ever).
--   * Cure sized by the missing HP, smallest that covers it; Cure IV and V (Curaga III and IV) only for an ally in the red.
--   * Cure after the hit lands: one cure per target in flight (hit_since_last); the red does not wait for a hit longer than 2 s.
--   * Regen only for an ally in the yellow who lacks it. Buffs only when the effect is missing. No automatic Stoneskin or Blink.
--   * Raise out of combat only, a KO'd player, healer jobs first, never while a Raise prompt is open. No Divine Seal before Raise.
--   * Adaptive hate on every cure outside the red: the cure that would put her within the margin of the holder steps down a tier, or waits.
--   target  = who the action is about:  self | ally_tank | foe | ally_lowest_hp | ally_any | ally_ko | party_area
--   when    = every condition must hold: in_combat, hp_below, hp_above, mp_below, hit_since_last, has_status, missing_status, allies_hp_below,
--             ally_down, foe_exists, camp_started, camping_or_fight, food_worn_off, in_party, i_am_puller, puller_out   (neg = true flips one)
--   action  = cast_family | cast_spell | use_ability | stand | eat_food
-- A set entry is a row id, or { id = <row id>, keys = { ... }, label = ... } to change a default for that set only.
-----------------------------------
-- TUNE (positioning): how far behind the FOE (past the damage dealers) the healer stands; the numbers are shared in gown_stand.lua (the buff, Protectra and Shellra range is 20)
-- (WHM and BLM on the SAME side, next to each other; slot 0 WHM, slot 1 BLM).
local ST = require('modules/custom/lua/gambitsrevamped/gown_stand')
local HEALER_SPOT = { angle = 'behind_dds', anchor = 'foe', yalms = ST.HEALER_BEHIND_FOE, apart = ST.HEALER_APART, side = ST.HEALER_SIDE_OFF, sideSign = ST.HEALER_SIDE_SIGN }

local ROWS = {
    -- food (eaten when a fight starts, not at spawn): two lines now, one for the fight and one
    -- for the camp. Eat when the FOOD effect is gone AND the last meal's own duration has run out (the guard). Never at spawn, load, recall or idle.
    { id = 'eat_food_fight', label = 'Eat food when a fight starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Eat food when the camp starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    -- 1. Benediction: me low (the ability itself unlocks at its own level)
    { id = 'benediction', label = 'Use Benediction when your own HP is very low.', on = true, minLevel = 1, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 30 } }, { cond = 'in_combat', guard = true } },
      action = { type = 'use_ability', args = { ability = 'BENEDICTION' } } },

    -- Party 3+ allies under 50 percent (the new condition "Party N+ allies under X% HP"); was three allies in the red (25)
    { id = 'benediction_group', label = 'Use Benediction when three or more allies are very low.', on = true, minLevel = 1, keys = { count = 3, hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'allies_hp_below', args = { count = 3, count_key = 'count', key = 'hp', default = 50 } }, { cond = 'in_combat', guard = true } },
      action = { type = 'use_ability', args = { ability = 'BENEDICTION' } } },

    { id = 'divine_seal', label = 'Use Divine Seal before a Cure on a badly hurt ally.', on = true, minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'allies_hp_below', args = { count = 1, row = 'cure_red', key = 'hp', default = 35 } },
               { cond = 'in_combat', guard = true },
               { cond = 'missing_status', args = { effect = 'DIVINE_SEAL' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'DIVINE_SEAL' } } },

    -- 2. the red: the most hurt ally under 35 percent, sized to the HP gap, up to Cure V, no hate gate (urgent)
    -- WHM-4 (decided 2026-11-27): this is the stock-shaped rule ("lowest ally under 35 percent: Cure", stock rule 2 of docs/research/jobs/WHM.md) plus the WHEN gate
    -- hit_since_last (one cure per hit, 2 s at the longest). It is no longer "Coming soon": xk_ready.lua flipped it, and the one conf_whm_stage1 run is the proof.
    { id = 'cure_red', label = 'Cure an ally in the red, right after a hit.', on = true, ooc = true, minLevel = 1,
      line = 'Ally (any)|HP below 35%|Emergency Cure', help = { 'Treat the most hurt ally immediately.', 'Size the Cure to missing HP without a hate or Raise reserve gate.' },
      keys = { hp = 35, gap = 2 },
      -- move first: stand within cure reach of the target, then cast (one unit; the cast waits until she is there)
      pos = { spot = 'reach_of_target', reach = 18, timeout = 8 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 35 } }, { cond = 'hit_since_last', args = { act = 'cure', key = 'gap', default = 2 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'gap_midpoint', cap = 5, hate = false } } },

    -- 3. Curaga (Standard and Full): three allies under 75 percent, sized by the average missing HP, Curaga III and IV only when someone is in the red
    { id = 'curaga', label = 'Cast Curaga when three or more allies are hurt.', on = true, ooc = true, minLevel = 16,
      keys = { count = 3, hp = 75, gap = 2, cap = 2 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'allies_hp_below', args = { count = 3, count_key = 'count', key = 'hp', default = 75 } },
               { cond = 'hit_since_last', args = { act = 'cure', key = 'gap', default = 2 }, guard = true },
               -- retail range: Curaga heals the members within 10 yalms of its target, so the 3 must be hurt members inside one area
               { cond = 'party_in_area', args = { radius = 10, group = 'party', center = 'best', cast = 20, below = 75, below_key = 'hp', n = 3, n_key = 'count' }, guard = true } },
      action = { type = 'cast_family', args = { family = 'CURAGA', pick = 'smallest_covering_average', cap = 2, red_cap = 4,
                                                 red_row = 'cure_red', red_key = 'hp', red_default = 35 } } },

    -- The red row runs first. Outside red, treat the tank sooner than other allies.
    { id = 'cure_tank', label = 'Tank: HP under 60% > Cure sized to missing HP', on = true, ooc = true, minLevel = 1,
      line = 'Tank|HP below 60%|Cure by missing HP', help = { 'Treat the designated tank before other routine cures.', 'Step down if the preferred tier is unavailable, too expensive, or would draw hate.' },
      keys = { hp = 60, gap = 4, cap = 5 }, target = { rule = 'ally_tank' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 60 } }, { cond = 'hit_since_last', args = { act = 'cure', key = 'gap', default = 4 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'gap_midpoint', cap = 5 } } },

    { id = 'cure', label = 'Non-tank ally: HP under 40% > Cure sized to missing HP', on = true, ooc = true, minLevel = 1,
      line = 'Non-tank ally|HP below 40%|Cure by missing HP', help = { 'Look for the lowest eligible non-tank ally.', 'Choose a tier by the midpoint between its estimated heal and the next smaller heal.' },
      keys = { hp = 40, gap = 4, cap = 5 }, target = { rule = 'ally_not_tank' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 40 } }, { cond = 'hit_since_last', args = { act = 'cure', key = 'gap', default = 4 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'gap_midpoint', cap = 5 } } },

    -- 5. bad effects: the status group Curable gets the matching -na spell for the most urgent effect, then Erase for the group Erasable
    { id = 'status', label = 'Cure a bad effect with the matching -na spell.', on = true, ooc = true, minLevel = 6,
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'NA_CURABLE' } } },
      action = { type = 'cast_family', args = { family = 'NA', pick = 'matching' } } },

    { id = 'erase', label = 'Cast Erase on an ally with an erasable effect.', on = true, ooc = true, minLevel = 32,
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'ERASABLE' } } },
      action = { type = 'cast_spell', args = { spell = 'ERASE', retry = 6 } } },

    -- 6. Raise: out of combat, a KO'd player (the server prompt reaches players only), healer jobs first, never while a prompt is open.
    --    split visible: the target is the KO'd ally and the second visible condition is 'not in combat' (the row's own test).
    --    Both are conditions of the row, nothing hides inside the action.
    { id = 'raise', label = 'Ally (any): status = KO and out of combat > Raise (best)', on = true, ooc = true, minLevel = 25, keys = { retry = 30 },
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'in_combat', neg = true }, { cond = 'ko_exposed', neg = true } },
      action = { type = 'cast_family', args = { family = 'RAISE', pick = 'healer_first' } } },

    -- 6b. Raise the way the player asked (2026-11-23, beyond retail, every step a visible line). The KO'd ally is a player, a bot or a squad mate (a KO'd mate stays as a body).
    --    A foe near the body (ko_exposed, safe-spot Raise ON by default): she walks to a spot inside 18 yalms of the body and out of every foe's detection
    --    (raise_safe_step), raises from there (raise_safe_cast, in a fight too), or waits for the fight to end. With no such spot and the Raise grace ON (ten seconds
    --    of no damage and no aggro for the raised one) she walks in and raises anyway (raise_grace_step, raise_grace_cast). Out of reach or line of sight she walks in
    --    first (raise_step). The grace and the safe spot are server settings (TRUST_RAISE_GRACE, TRUST_RAISE_SAFE_SPOT).
    { id = 'raise_safe_step', label = 'Ally (any): status = KO + foe near > Walk to a safe spot', on = true, ooc = true, minLevel = 25,
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'ko_exposed' }, { cond = 'ko_safe_spot' } },
      action = { type = 'raise_step_safe' } },
    { id = 'raise_step', label = 'Ally (any): status = KO + not in combat > Walk into Raise range', on = true, ooc = true, minLevel = 25,
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'in_combat', neg = true }, { cond = 'ko_exposed', neg = true } },
      action = { type = 'raise_step_in' } },
    { id = 'raise_grace_step', label = 'Ally (any): status = KO + foe near + no safe spot > Walk into Raise range', on = true, ooc = true, minLevel = 25,
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'ko_exposed' }, { cond = 'ko_safe_spot', neg = true }, { cond = 'raise_grace_on' } },
      action = { type = 'raise_step_in' } },
    { id = 'raise_safe_cast', label = 'Ally (any): status = KO + at a safe spot > Raise (best)', on = true, ooc = true, minLevel = 25, keys = { retry = 30 },
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'ko_exposed' }, { cond = 'ko_safe_here' } },
      action = { type = 'cast_family', args = { family = 'RAISE', pick = 'healer_first' } } },
    { id = 'raise_grace_cast', label = 'Ally (any): status = KO + foe near + no safe spot > Raise (best)', on = true, ooc = true, minLevel = 25, keys = { retry = 30 },
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'ko_exposed' }, { cond = 'ko_safe_spot', neg = true }, { cond = 'raise_grace_on' } },
      action = { type = 'cast_family', args = { family = 'RAISE', pick = 'healer_first' } } },
    -- the raised one is in the grace window: heal her at once, and (OFF by default) put Reraise on herself
    { id = 'raise_cure', label = 'Ally (any): just raised > Cure (best)', on = true, ooc = true, minLevel = 1, keys = { hp = 90 },
      target = { rule = 'ally_just_raised' },
      when = { { cond = 'just_raised' }, { cond = 'hp_below', args = { key = 'hp', default = 90 } } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering' } } },
    -- Sneak and Invisible on the one who just got up: past the ten seconds of the grace she is still weak and the foes are still there
    { id = 'raise_sneak', label = 'Ally (any): just raised and lacks Sneak > Sneak', on = true, ooc = true, minLevel = 20,
      target = { rule = 'ally_just_raised' },
      when = { { cond = 'just_raised' }, { cond = 'missing_status', args = { effect = 'SNEAK' } } },
      action = { type = 'cast_spell', args = { spell = 'SNEAK' } } },
    { id = 'raise_invis', label = 'Ally (any): just raised and lacks Invisible > Invisible', on = true, ooc = true, minLevel = 25,
      target = { rule = 'ally_just_raised' },
      when = { { cond = 'just_raised' }, { cond = 'missing_status', args = { effect = 'INVISIBLE' } } },
      action = { type = 'cast_spell', args = { spell = 'INVISIBLE' } } },
    { id = 'raise_reraise', label = 'Self: an ally just raised and lacks Reraise > Reraise (best)', on = false, ooc = true, minLevel = 25,
      target = { rule = 'self' },
      when = { { cond = 'party_just_raised' }, { cond = 'missing_status', args = { effect = 'RERAISE' } } },
      action = { type = 'cast_spell', args = { spell = 'RERAISE' } } },

    -- Put Regen on the tank as combat starts, even when still at full HP. ( C1: the proposal reads "Ally (any): HP < 70% > Regen"; this row is the build and
    -- its tests; left as it is: the open question is which one the player wants. The conformance check follows THIS row: Regen on the tank within 30 s of the fight start)
    -- the gate is the fight start (or the camp start), not "there is a fight": in_combat was true for the whole fight, so the row re-cast
    -- every time the effect wore off mid-fight. fight_or_camp_start opens the window at the pull and closes it again.
    { id = 'regen', label = 'Tank: in combat and lacks Regen > Regen (best)', on = true, minLevel = 21,
      line = 'Tank|In combat and lacks Regen|Regen (best)', help = { 'Give the tank Regen at the pull, even at full HP.', 'Do not recast while Regen is up.' },
      target = { rule = 'ally_tank' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'missing_status', args = { effect = 'REGEN' } },
               { cond = 'fight_or_camp_start', args = { seconds = 30 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'REGEN', pick = 'best_known', retry = 8 } } },

    -- 8. party buffs: only when somebody within 10 yalms lacks the effect. The retry is a failed-cast guard, not a refresh timer.
    --    only once the camp has started or a fight is on (camping_or_fight): never at spawn, load or idle; again when it wears off.
    -- and only in the window of that start (fight_or_camp_start, 30 s): camping_or_fight alone is true for the WHOLE fight, so the row
    -- re-cast Protectra every 20 s for the whole fight (the NEG_protectra check of conf_p1) and its step rows below walked the healer to the
    -- fighters and back for the whole fight (the backline depth and walk checks). The label says "at fight or camp start": that is the gate now.
    { id = 'protectra', label = 'Cast Protectra at fight or camp start when someone lacks Protect.', on = true, ooc = true, minLevel = 7, keys = { retry = 20 },
      target = { rule = 'party_area', args = { radius = 10 } },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } }, { cond = 'in_party', guard = true },
               { cond = 'fight_or_camp_start', args = { seconds = 30, again = 180 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'PROTECTRA', pick = 'best_known', retry = 20 } } },

    { id = 'shellra', label = 'Cast Shellra at fight or camp start when someone lacks Shell.', on = true, ooc = true, minLevel = 17, keys = { retry = 20 },
      target = { rule = 'party_area', args = { radius = 10 } },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } }, { cond = 'in_party', guard = true },
               { cond = 'fight_or_camp_start', args = { seconds = 30, again = 180 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'SHELLRA', pick = 'best_known', retry = 20 } } },

    -- (range aware, AI_RANGE_ASSUMPTIONS.md fix 3) Protectra and Shellra reach 10 yalms around HER (sql/spell_list.sql id 125), and the two rows above count only
    -- members inside 10 (party_area), so a fighter at the foe, 11 or more from the backline, is never covered. These lines walk her to the middle of the fighters
    -- (inside 9.5 yalms of each) when one of them beyond 10 lacks the effect; the row below then casts, and the backline line walks her home once everybody has it
    -- (it stays quiet during the trip). One trip is at most 30 s, then 60 s of rest if the effect still is not there (no MP, a recast, a spread no spot covers): she
    -- never walks there and back every second. Retail
    -- range only, no branch on the Buff range setting. They sit before the cast rows in every set; a cure still goes first.
    -- the same fight/camp start window as the cast rows above: the trip exists to get the -ra spell in reach, and the spell goes up in
    -- that window. With camping_or_fight alone the trip started again and again through the whole fight (the effect wears off, the trip restarts),
    -- so the healer walked to the fighters and back for the whole fight and never settled on her backline slot.
    { id = 'protectra_step', label = 'Walk to the fighters when one beyond 10 yalms lacks Protect.', on = true, ooc = true, minLevel = 7,
      target = { rule = 'foe' },
      when = { { cond = 'member_beyond_lacks', args = { effect = 'PROTECT', radius = 10, group = 'fighters', row = 'protectra_step' } }, { cond = 'in_party', guard = true },
               { cond = 'fight_or_camp_start', args = { seconds = 30, again = 180 }, guard = true } },
      action = { type = 'stand', args = { angle = 'fighters', radius = 10, margin = 0.5 } } },

    { id = 'shellra_step', label = 'Walk to the fighters when one beyond 10 yalms lacks Shell.', on = true, ooc = true, minLevel = 17,
      target = { rule = 'foe' },
      when = { { cond = 'member_beyond_lacks', args = { effect = 'SHELL', radius = 10, group = 'fighters', row = 'shellra_step' } }, { cond = 'in_party', guard = true },
               { cond = 'fight_or_camp_start', args = { seconds = 30, again = 180 }, guard = true } },
      action = { type = 'stand', args = { angle = 'fighters', radius = 10, margin = 0.5 } } },

    -- Haste is an opener buff (the WHM's opener: Protectra, Shellra, Haste on the tank and the melee, Regen on the tank at the pull,
    -- docs/research/jobs/WHM.md), so the gate is the fight start or the camp start, not "there is a fight". With camping_or_fight the row was eligible
    -- the whole fight but never got its turn: the -ra step and cast rows above took every tick, and it cast 12 times over the whole run, none of them
    -- in the fight-start window the conformance check asks for.
    { id = 'haste', label = 'Cast Haste on the tank and melee who lack it.', on = true, ooc = 'both', minLevel = 40,
      line = 'Tank or melee ally|At camp or in combat, lacks Haste|Haste', help = { 'Check the tank first, then melee allies.', 'Cast Haste only when missing and within reach.' },
      target = { rule = 'ally_frontline' },
      when = { { cond = 'missing_status', args = { effect = 'HASTE' } }, { cond = 'fight_or_camp_start', args = { seconds = 75, again = 180 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'HASTE', retry = 6 } } },

    { id = 'phalanx_sub', label = 'Cast Phalanx when missing (RDM sub); off by default.', on = false, minLevel = 66, sub = 'RDM',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PHALANX' } }, { cond = 'in_combat', guard = true } },
      action = { type = 'cast_spell', args = { spell = 'PHALANX', retry = 20 } } },

    -- 10. Dia and Bio: the lines exist and ship OFF. The hard rule no_dia_bio refuses the switch-on; the engine refuses the cast for a WHM anyway.
    { id = 'dia', label = 'Cast Dia on the foe; always off, damage over time is never automatic.', on = false, minLevel = 3,
      target = { rule = 'foe' },
      when = { { cond = 'missing_status', args = { who = 'foe', effect = 'DIA' } }, { cond = 'in_combat', guard = true },
               { cond = 'missing_status', args = { who = 'foe', effect = 'BIO' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'DIA' } } },

    { id = 'bio', label = 'Cast Bio on the foe; always off, damage over time is never automatic.', on = false, minLevel = 10,
      target = { rule = 'foe' },
      when = { { cond = 'missing_status', args = { who = 'foe', effect = 'BIO' } }, { cond = 'in_combat', guard = true },
               { cond = 'missing_status', args = { who = 'foe', effect = 'DIA' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'BIO' } } },

    -- 11. no automatic Stoneskin or Blink: the lines exist, OFF; switched on they still cast only when the effect is missing
    { id = 'stoneskin', label = 'Cast Stoneskin on yourself when missing; off by default.', on = false, minLevel = 28,
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN' } }, { cond = 'in_combat', guard = true } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN', retry = 20 } } },

    { id = 'blink', label = 'Cast Blink on yourself when missing; off by default.', on = false, minLevel = 19,
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'BLINK' } }, { cond = 'in_combat', guard = true } },
      action = { type = 'cast_spell', args = { spell = 'BLINK', retry = 20 } } },

    -- 12. position: the backline line (gown_stand.lua): the healer takes the centre slot, side by side with the mages 9 yalms from the foe behind the
    -- tank, 2.5 yalms apart; only while the foe is on the tank. After every heal and buff.
    { id = 'backline_line', label = 'Stand behind the tank with the other casters while fighting.', on = true, minLevel = 1, group = 'shared',
      target = { rule = 'ally_tank' },
      when = { { cond = 'in_combat' }, { cond = 'foe_exists', guard = true },
               -- not while a step-in trip (the two lines above) is on: she stays with the fighters until the -ra spell has gone out
               { cond = 'member_beyond_lacks', args = { effect = 'PROTECT', radius = 10, group = 'fighters', row = 'protectra_step' }, neg = true, guard = true },
               { cond = 'member_beyond_lacks', args = { effect = 'SHELL', radius = 10, group = 'fighters', row = 'shellra_step' }, neg = true, guard = true } },
      action = { type = 'stand', args = { angle = 'behind_dds', anchor = 'foe', yalms = HEALER_SPOT.yalms, apart = HEALER_SPOT.apart, side = HEALER_SPOT.side, sideSign = HEALER_SPOT.sideSign, slot = 0 } } },

    -- 13. pull (the camp Puller dropdown names her): Banish, never Dia. OFF; it only acts for the puller, after START, with nobody else out.
    --     'Foe: pull target' is the second visible condition (pull_target_found); the target rule stays the party foe.
    { id = 'pull', label = 'Foe: nearest visible: I am the puller and a pull target is there > Banish (pull)', on = false, minLevel = 5, ooc = true, pull = true, group = 'pull',
      target = { rule = 'foe' },
      when = { { cond = 'i_am_puller' }, { cond = 'pull_target_found' }, { cond = 'camp_started', guard = true }, { cond = 'in_combat', neg = true, guard = true },
               { cond = 'puller_out', neg = true, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'BANISH', retry = 6 } } },

    -- the PLAYER'S OWN KO ("Party leader: KO'd and safe"): the Raise on the leader from a spot no foe sees (gown_raise.lua). The lines above walk her there
    -- (raise_safe_step); this one casts. On the stock engine the mates despawn when the leader falls and this never runs.
    { id = 'ko_raise', label = "Party leader: KO'd and safe > Raise (best)", on = true, minLevel = 25, ooc = true, keys = { retry = 30 }, cat = 'heal',
      line = "Party leader|KO'd and safe|Raise (best)",
      help = { "Your leader is KO'd and she stands where no foe sees her.", "Casts the best Raise she has learned on him." },
      targetText = "Party leader",
      conditionSentence = "KO'd and safe",
      actionName = "Raise (best)",
      helpLeft = "Your leader is KO'd and she stands where no foe sees her.",
      helpRight = "Casts the best Raise she has learned on him.",
      target = { rule = 'ally_leader' },
      when = { { cond = 'leader_ko_safe' } },
      action = { type = 'raise_best', args = { retry = 30 } } },
}

-- the sets (data keys Beginner / Intermediate / Advanced = Starter / Standard / Full in the UI): ids in order, first row that acts ends the tick.
-- A table entry overrides keys or the label for that set. The proposal's New Sets for WHM (docs/GAMBIT_CONDENSE_PROPOSAL.md, section 5).
local TIERS = {
    Beginner = { 'ko_raise', 'cure_red', 'raise_cure', 'eat_food_fight', 'eat_food_camp', 'cure_tank', 'cure', 'status', 'raise_safe_step', 'raise_step', 'raise_grace_step', 'raise', 'raise_safe_cast', 'raise_grace_cast', 'protectra_step', 'protectra', 'shellra_step', 'shellra', 'backline_line', 'pull' },
    -- (gambit list quality) Curaga is in the Standard set: a healer at level 16+ who cannot cure three hurt members at once
    -- is not Standard. The Full set only adds Phalanx for an RDM sub.
    Intermediate = { 'ko_raise', 'benediction', 'benediction_group', 'divine_seal', 'cure_red', 'raise_cure', 'eat_food_fight', 'eat_food_camp', 'curaga', 'cure_tank', 'cure', 'status', 'erase',
                     'raise_safe_step', 'raise_step', 'raise_grace_step', 'raise', 'raise_safe_cast', 'raise_grace_cast', 'raise_sneak', 'raise_invis', 'raise_reraise',
                     'regen', 'protectra_step', 'protectra', 'shellra_step', 'shellra', 'haste', 'dia', 'bio', 'stoneskin', 'blink', 'backline_line', 'pull' },
    Advanced = { 'ko_raise', 'benediction', 'benediction_group', 'divine_seal', 'cure_red', 'raise_cure', 'eat_food_fight', 'eat_food_camp', 'curaga', 'cure_tank', 'cure', 'status', 'erase',
                 'raise_safe_step', 'raise_step', 'raise_grace_step', 'raise', 'raise_safe_cast', 'raise_grace_cast', 'raise_sneak', 'raise_invis', 'raise_reraise',
                 'regen', 'protectra_step', 'protectra', 'shellra_step', 'shellra', 'haste', 'phalanx_sub', 'dia', 'bio', 'stoneskin', 'blink', 'backline_line', 'pull' },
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
    { id = 'benediction', label = 'Self: HP < 30% > Benediction', minLevel = 1, cat = 'heal', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'BENEDICTION' } } },
    { id = 'divine_seal', label = 'Party: 2+ allies HP < 50% > Divine Seal', minLevel = 15, cat = 'buff',
      target = { rule = 'party_area' },
      when = { { cond = 'party_hurt_2_50' } },
      action = { type = 'use_ability', args = { ability = 'DIVINE_SEAL' } } },
    { id = 'cure_red', label = 'Ally (any): HP < 30% > Cure (best)', minLevel = 1, cat = 'heal', keys = { hp = 30 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = {},
      action = { type = 'cast_family', args = { family = 'CURE' } } },
    { id = 'curaga', label = 'Party: 3+ allies HP < 75% > Curaga', minLevel = 16, cat = 'heal',
      target = { rule = 'ally_lowest_hp', args = { under = 75, range = 20 } },
      when = { { cond = 'party_hurt_3_75' } },
      action = { type = 'cast_spell', args = { spells = { 'CURAGA_IV', 'CURAGA_III', 'CURAGA_II', 'CURAGA' } } } },
    { id = 'regen', label = 'Self: HP < 70% > Regen (best)', minLevel = 21, cat = 'buff', keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'REGEN' }, guard = true } },
      action = { type = 'cast_family', args = { family = 'REGEN' } } },
    { id = 'cure', label = 'Ally (any): HP < 70% > Cure (smallest)', minLevel = 1, cat = 'heal', keys = { hp = 70 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = {},
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering' } } },
    { id = 'raise', label = 'Ally (any): status = KO + not in combat > Raise (best)', minLevel = 25, cat = 'heal', ooc = 'both',
      target = { rule = 'ally_ko' },
      when = { { cond = 'fight_off' } },
      action = { type = 'cast_family', args = { family = 'RAISE' } } },
    { id = 'na_poison', label = 'Self: status = Poison > Poisona', minLevel = 6, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'POISON' } } },
      action = { type = 'cast_spell', args = { spell = 'POISONA' } } },
    { id = 'na_paralysis', label = 'Self: status = Paralysis > Paralyna', minLevel = 9, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'PARALYSIS' } } },
      action = { type = 'cast_spell', args = { spell = 'PARALYNA' } } },
    { id = 'na_blind', label = 'Self: status = Blindness > Blindna', minLevel = 14, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'BLINDNESS' } } },
      action = { type = 'cast_spell', args = { spell = 'BLINDNA' } } },
    { id = 'na_curse', label = 'Self: status = Curse > Cursna', minLevel = 29, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'has_status', args = { effect = 'CURSE' } } },
      action = { type = 'cast_spell', args = { spell = 'CURSNA' } } },
    { id = 'erase', label = 'Self: status = Erasable > Erase', minLevel = 32, cat = 'heal', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'status_erasable' } },
      action = { type = 'cast_spell', args = { spell = 'ERASE' } } },
    { id = 'protectra', label = 'Self: lacks Protect > Protectra (best)', minLevel = 7, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
      action = { type = 'cast_family', args = { family = 'PROTECTRA' } } },
    { id = 'shellra', label = 'Self: lacks Shell > Shellra (best)', minLevel = 17, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
      action = { type = 'cast_family', args = { family = 'SHELLRA' } } },
    { id = 'haste', label = 'Self: lacks Haste > Haste', minLevel = 40, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'HASTE' } } },
      action = { type = 'cast_spell', args = { spell = 'HASTE' } } },
    { id = 'blink', label = 'Self: lacks Blink > Blink', on = false, minLevel = 19, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'BLINK' } } },
      action = { type = 'cast_spell', args = { spell = 'BLINK' } } },
    { id = 'stoneskin', label = 'Self: lacks Stoneskin > Stoneskin', on = false, minLevel = 28, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN' } } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } },
    { id = 'reraise', label = 'Self: lacks Reraise > Reraise (best)', on = false, minLevel = 25, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'RERAISE' } } },
      action = { type = 'cast_spell', args = { spells = { 'RERAISE_III', 'RERAISE_II', 'RERAISE' } } } },
    { id = 'banish', label = 'Foe: party leader\'s target: MP >= 50% > Banish (best)', on = false, minLevel = 5, cat = 'nuke', keys = { mp = 50 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_above', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spells = { 'BANISH_III', 'BANISH_II', 'BANISH' } } } },
    { id = 'paralyze', label = 'Foe: party leader\'s target > Paralyze', on = false, minLevel = 4, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'PARALYZE' } }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'PARALYZE', opening = { to = 1 } } } },
    { id = 'dia', label = 'Foe: party leader\'s target > Dia', on = false, minLevel = 3, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'DIA' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'DIA_II', 'DIA' } } } },
}

local PC_TIERS = {
    Beginner = { 'cure_red', 'cure', 'raise', 'na_poison', 'na_paralysis', 'protectra', 'shellra' },
    Intermediate = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'benediction', 'divine_seal', 'cure_red', 'curaga', 'regen', 'cure', 'raise', 'na_poison', 'na_paralysis', 'na_blind', 'na_curse', 'erase', 'protectra', 'shellra', 'haste' },
    Advanced = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'benediction', 'divine_seal', 'cure_red', 'curaga', 'regen', 'cure', 'raise', 'na_poison', 'na_paralysis', 'na_blind', 'na_curse', 'erase', 'protectra', 'shellra', 'haste', 'blink', 'stoneskin', 'reraise', 'banish', 'paralyze', 'dia' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
