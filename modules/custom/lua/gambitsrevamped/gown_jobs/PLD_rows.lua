-----------------------------------
-- Gambits Revamped: the Paladin as DATA. Every row is a gambit line: Target + Conditions + Action from the closed vocabulary (gown_rows.lua plus the
-- provisional ids of gown_jobs/PLD_vocab.lua). Nothing here is code: to add a Paladin row, add a table to ROWS and its id to the tiers that run it.
-- NEW SETS (docs/GAMBIT_CONDENSE_PROPOSAL.md): the TIERS keys Beginner / Intermediate / Advanced stay as data keys (the UI shows
-- Starter / Standard / Full); their content and order are the proposal's New Sets. Every visible line is ONE Target + ONE Condition > Action and
-- `label` is that short wording. A `when` entry marked `guard = true` is internal state the proposal moves into the engine (the opening step, the
-- 8 s enmity gap, the "I lack it" tests the action knows): it still runs (the engine core is not changed here) but it is not part of the line the
-- player reads. A row with `group = 'guard'` is a hidden guard row: it runs, the Gambit List hides it.
-- The ids, order, defaults and settings of the old PLD.lua rows are kept; where a line changed on purpose the notes at the bottom say how.
--
-- THE TANK GAMBIT FAMILY ("Hate gambit on every member, and a Tank gambit", "Hate levels"):
--   * open on the pulled foe: Flash, then Provoke (/WAR), then engage that same foe (a step that cannot be done is skipped, the opening never stalls)
--   * re-take hate when enmity slips: the foe is no longer mine (hate level below A) -> Flash it back, Provoke if Flash did not go, Sentinel and
--     Warcry; a member at hate level 3 (about to take it) -> Flash early; Defender and Rampart under pressure while I hold it
--   * Sentinel, Holy Circle, and the cures by HP, right after a hit
--   * hold the foe's facing for the party: stand in front of the foe (stand { target = foe, angle = 0 (front), yalms }) so it turns away from the
--     group; step in front of it for a pull
--   * publish hate: tank_call reads the background hate service and says where the tank stands (holds or not, margin) for the party's hate lines
-- Hate is READ through the background hate service (level A / 3 / 2 / 1 / 0 from the enmity tables, hidden enmity stats in hate_safe); no row here
-- reads a table of its own. The tank is exempt from the shared hold rows (wait_for_tank, back_off): it never waits for the tank.
-- Weapon skills: the tank never opens a chain. It closes one a damage dealer opened (ws_close), or fires at TP when no damage dealer is in the
-- party (ws_solo). Those are the tank's own lines (role = 'tank'), exempt from the damage dealer hate gate.
--
-- The target of a condition (hp_below, missing_status, hit_since_last) is the row's target. A setting written '@name' is the row's key of that
-- name (!gown set <slot> <row> <name> <value>). The core `stand` and `hold` actions take plain numbers, so their distances are written out.
-----------------------------------
local ROWS = {
    -- food (eaten when a fight starts, not at spawn): eat when a fight (or the camp) has
    -- started and her food has worn off. Two lines now (the proposal split): one for a fight, one for the camp. Never at spawn, load, recall or idle.
    { id = 'eat_food', label = 'Self: in combat > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Self: camp started > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    -- after START, offense (the tank's Flash, Provoke, engage) waits until the foe has reached the camp range (Squads' spot). Fight only: the pull
    -- itself (Flash on a clean mob, out of combat) is never held by it. The end of the hold is the visible condition Foe: near camp (12 yalms).
    { id = 'camp_wait_foe', label = 'Self: camp started > Hold (until Foe: near camp, 12 yalms)',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'wait_for_foe' } } },

    -- a visible row now: Self: in combat > Share hate levels. Publish hate never acts, so the rows below run in the same tick.
    { id = 'tank_call', label = 'Self: in combat > Share hate levels',
      target = { rule = 'self' },
      when = { { cond = 'in_combat' } },
      action = { type = 'publish_hate' } },

    -- two-hour (the proposal dropped "I hold hate": a two-hour at low HP is fine whoever holds the foe)
    -- the ORIGINAL Trust row is "Two-hour: Invincible when the foe is on me under 25% HP" (U2, tests/jobs/fixtures/PLD_u2.lua:
    -- onMe(mob, f) AND hpp < hp AND abilReady(INVINCIBLE)), and the original cure_self_red next to it is "Self in the red: biggest Cure I have,
    -- now" (HP only). This row had lost the first and the third condition, so in the shared under-30 band it kept asking for the two-hour
    -- while the emergency cure below it never got the tick (the PC lane proved the starvation: commit f0437b8d, "invincible is ABOVE
    -- cure_self_red in the player's list and has no missing-status guard, so in the same band it takes the ticks"). The two Trust conditions are
    -- put back, as guards (the visible line stays "HP < 30%"): the foe is on me (holds_hate, the same reading sentinel uses) and the two-hour
    -- is off recast (ability_ready, the ledger H.useAbility reads anyway). The two-hour now goes off once, its recast closes the row, and the
    -- red cure owns the band again - the original Trust behaviour, with no row taken away.
    { id = 'invincible', label = 'Self: HP < 30% > Invincible', minLevel = 1, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } },
               { cond = 'holds_hate', args = { who = 'self' }, guard = true },
               { cond = 'ability_ready', args = { ability = 'INVINCIBLE' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'INVINCIBLE' } } },

    { id = 'cure_self_red', label = 'Self: HP < 30% > Cure (best)', minLevel = 5, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp', inclusive = true } } },
      action = { type = 'cast_spell', args = { spells = { 'CURE_IV', 'CURE_III', 'CURE_II', 'CURE' } } } },

    -- opening on the claimed primary (the master's target): Flash, Provoke, engage. The order of the three rows IS the opening; the opening step
    -- stays as a guard until the engine does it by itself ----------------------------------------------------------------------------------
    { id = 'open_flash', label = "Foe: party leader's target > Flash", minLevel = 1,
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'FLASH' } }, guard = true }, { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH', opening = { to = 1 } } } },

    { id = 'open_provoke', label = "Foe: party leader's target > Provoke", minLevel = 1,
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 1, next = 2, tool = { ability = 'PROVOKE' }, skip_if_held = true }, guard = true }, { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE', opening = { to = 2, retry = 2 } } } },

    { id = 'open_engage', label = "Foe: party leader's target > Engage", minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 2 }, guard = true } },
      action = { type = 'engage', args = { opening = { to = 3 } } } },

    -- a second mob hits a party member: Provoke it (Flash it when Provoke is down); the primary stays my target ----------------------------
    { id = 'provoke_add', label = 'Foe: targeting an ally > Provoke', minLevel = 18, sub = 'WAR', keys = { gap = 8, range = 15 },
      target = { rule = 'foe_extra_aggro', args = { range = '@range' } },
      when = { { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true }, { cond = 'ability_ready', args = { ability = 'PROVOKE' }, guard = true },
               { cond = 'foe_exists', args = { kind = 'extra_aggro' }, guard = true }, { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    { id = 'flash_add', label = 'Foe: targeting an ally > Flash', minLevel = 37, keys = { reserve = 25, gap = 8, range = 15 },
      target = { rule = 'foe_extra_aggro', args = { range = '@range' } },
      when = { { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true }, { cond = 'ability_ready', args = { ability = 'PROVOKE' }, neg = true, guard = true },
               { cond = 'foe_exists', args = { kind = 'extra_aggro' }, guard = true }, { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true }, { cond = 'self_mp_at_least', args = { key = 'reserve', default = 25 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH' } } },

    -- Sentinel: it fires WHILE the foe is on me ("Foe: targeting me > Sentinel"), not when hate is lost. The old lost-hate trigger
    -- is gone; Warcry and the Flash / Provoke re-take below keep the lost-hate case.
    -- The two Sentinel rows are now DISJOINT, so they cannot take the same 300 s recast from each other. `sentinel_hp`
    -- (the line under it) is the low-HP case: "Self: HP < 50% > Sentinel", and it holds no hate test at all. Before this the two
    -- rows overlapped: with the foe on her AND her HP under 50 both were true, `sentinel` sits FIRST in every tier, so it took
    -- the Sentinel and `sentinel_hp` was dead for the next five minutes (the F2 window of the official conf_p1 run: the Sentinel
    -- was refreshed at F2 s=24, `sentinel` took it again in the same tick, and `sentinel_hp` never acted: evals=155 when=91
    -- acted=0). The ORIGINAL Trust row was ONE row, "Sentinel when the foe turns off me, or the foe is on me under 50% HP"
    -- (tests/jobs/fixtures/PLD_u2.lua), so the two cases never competed. The split keeps both cases and gives the urgent
    -- (low HP) one to `sentinel_hp`: `sentinel` now only fires when she is NOT in the yellow, and `sentinel_hp` owns the band.
    { id = 'sentinel', label = 'Foe: targeting me: HP 50% or more > Sentinel', minLevel = 30, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'hp_below', args = { n = '@hp' }, neg = true },
               { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'missing_status', args = { effect = 'SENTINEL' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SENTINEL' } } },

    -- the low-HP Sentinel: under the threshold, whatever the hate says. It owns the band with `sentinel` above (the two
    -- are disjoint), so it is the row that acts when she is in the yellow and the foe has turned off her.
    { id = 'sentinel_hp', label = 'Self: HP < 50% > Sentinel', minLevel = 30, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'missing_status', args = { effect = 'SENTINEL' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SENTINEL' } } },

    -- PLD-4 (decided 2026-11-27): Warcry sits AFTER the Provoke rows in every list (reclaim, reclaim_provoke, then warcry): the foe is re-taken first, Warcry is the
    -- spare action when hate is still not on her. It used to sit before them and starved the re-take.
    { id = 'warcry', label = 'Self: hate not on me > Warcry', minLevel = 70, sub = 'WAR',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'missing_status', args = { effect = 'WARCRY' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'WARCRY' } } },

    -- hate kept: the foe is no longer on me (hate level below A) -------------------------------------------------------------------------
    { id = 'reclaim', label = "Foe: party leader's target: hate not on me > Flash", minLevel = 1,
      keys = { reserve = 25, gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true }, { cond = 'self_mp_at_least', args = { key = 'reserve', default = 25 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH' } } },

    { id = 'reclaim_provoke', label = "Foe: party leader's target: hate not on me > Provoke", minLevel = 1, sub = 'WAR',
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    -- 'Foe: hate rising' replaces hate level 3: I still hold the foe but another member just moved up a hate step. Still in Advanced.
    -- (the early Flash that keeps the foe)
    { id = 'reclaim_close', label = 'Foe: party leader\'s target: hate on me and hate rising > Flash', minLevel = 37,
      keys = { reserve = 25, gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 3, or_more = true } }, { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'foe_hate_rising' }, { cond = 'hate_gap_over', args = { key = 'gap' } }, { cond = 'self_mp_at_least', args = { key = 'reserve', default = 25 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH' } } },

    -- defensive cooldowns (the proposal dropped "I hold hate": a cooldown at low HP is fine whoever holds the foe)
    { id = 'defender', label = 'Self: HP < 70% > Defender', minLevel = 50, sub = 'WAR', keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'DEFENDER' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'DEFENDER' } } },

    { id = 'rampart', label = 'Self: HP < 50% > Rampart', minLevel = 62, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'RAMPART' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'RAMPART' } } },

    -- (gambit list quality, 2026-11-23) Reprisal (L61, 24 MP): the spiked buff of a Paladin who is holding the foe; the job's Full set had only the
    -- player's copy. Keeps itself up in a fight, 3 minute recast, never recast while it is on.
    { id = 'reprisal', label = 'Self: in combat > Reprisal', minLevel = 61, keys = { reserve = 25 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'missing_status', args = { effect = 'REPRISAL' }, guard = true }, { cond = 'self_mp_at_least', args = { key = 'reserve', default = 25 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'REPRISAL' } } },

    -- cures, just after a hit ------------------------------------------------------------------------------------------------------------
    -- Shield Bash (2026-11-23, gaps): stuns a foe that is readying a move. OFF by default (it needs a shield). The condition is the core's foe_readying_move
    -- (the one Stun uses); it was the missing piece when this file was first written.
    { id = 'shield_bash', label = "Foe: party leader's target: readying a move > Shield Bash", on = false, minLevel = 15, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' } },
      action = { type = 'use_ability', args = { ability = 'SHIELD_BASH' } } },

    -- (Q19 A,) the label says "Cure (best)", not "Cure III": PLD learns Cure III at 30, so a level 17 to 29 Paladin
    -- casts Cure II while the old label named Cure III. The thresholds stay as built (50 here, 70/50 on cure_party).
    { id = 'cure_self_yellow', label = 'Self: HP < 50% > Cure (best)', minLevel = 17, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hit_since_last', args = { under = '@hp', wait = 2, gap = 4 } } },
      action = { type = 'cast_spell', args = { spells = { 'CURE_III', 'CURE_II' } } } },

    -- merged with the old cure_low: the Cure family action casts the best Cure she knows, so below level 17 it is plain Cure (minLevel 5 now)
    -- this row leaves the TANK to her own rows (`skip_self`): the party list holds the actor too, so this row can pick her. The cure she
    -- leaves behind stamps the member's one cure in flight (curedAt, per member and not per row), and that stamp holds EVERY cure row on that
    -- member for its 4 s gap. So this row curing the tank first delayed her own rows: in the official conf_p1 F2 window she was at 65 percent
    -- (under the party threshold 70, above her own yellow 50) and this row cured her, and the stamp delayed `cure_self_yellow` by 3 s and
    -- `rampart` by 4 s, so both rows failed that run. The Rule Set says the same: priority 2 is the tank's own yellow cure ("do not
    -- indefinitely delay urgent help by design"), priority 3 is "lowest eligible ALLY", and the recovery diagram reads "Prioritize the urgent
    -- tank". Her own rows cover her (cure_self_yellow under 50, cure_self_red under 30), so this row cures the party and leaves her to them.
    { id = 'cure_party', label = 'Ally (any): HP < 70% > Cure (best)', minLevel = 5, keys = { hp = 70, yellow = 50 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20, skip_self = true } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'by_hp', yellow = '@yellow' } } },

    -- DROPPED from the lists (merged into cure_party). Kept only because other files still name the id (UI rows, presets, tests); never in a tier.
    -- it leaves the tank to her own rows too, like the row it merged into: a party cure on the tank holds her own rows back.
    { id = 'cure_low', label = 'Merged into Ally (any): HP < 70% > Cure (best)', on = false, minLevel = 5, keys = { hp = 60 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20, skip_self = true } },
      when = { { cond = 'level_under', args = { n = 17 } } },
      action = { type = 'cast_spell', args = { spell = 'CURE' } } },

    -- ("Holy Circle should only fire when fighting undead") only while the foe is Undead, in a fight, OFF until the player turns it on
    -- (Q18 A,) both lanes need a fight: the player's row below carries `in_combat foe`, so the mate row does too (the Rule Set text, both rows agree)
    { id = 'holy', label = 'Foe: is Undead > Holy Circle', on = false, minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_is_undead' }, { cond = 'in_combat', args = { foe = true } }, { cond = 'missing_status', args = { effect = 'HOLY_CIRCLE' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'HOLY_CIRCLE' } } },

    -- HIDDEN GUARDS (the proposal merges them into the opening Flash and Provoke rows: "fires again every time it is ready"). The opening rows still
    -- stop at the opening step while the engine core is unchanged, so these two keep the repeat running until the merge step moves it into the engine.
    --
    -- These two rows are UNCHANGED on this branch: the `half` clocks are the ALTERNATION and they were never dropped. They came
    -- with the rows: the Flash waits 15 s after the last PROVOKE and the
    -- Provoke waits 22 s after the last FLASH, so the two do not answer each other tick by tick. The recasts (Flash 45 s, Provoke 30 s)
    -- decide WHEN a spell can go -- the cast refuses a spell that is on recast (H.castSpell -> R.ready) -- and the alternation decides WHICH
    -- of the two answers first. The 8 s SPACING stays under both.
    -- The cause of the official conf_p1 miss was in the STIMULUS, not in these rows: after the forced-hate windows the foe never re-picked
    -- its target, so the re-take row (reclaim, earlier in the tier order) took every Flash and the 45 s Flash recast never reached
    -- flash_cycle. With the stimulus fixed (tests/realtest/conformance/conf_p1.lua: clearHate and forceHate now call updateEnmity and
    -- updateTarget) the Flash hands over to the cycle row again. The narrow test is the hand-over between the two rows
    -- (tests/engine/test_job_pld.py, "the cycle row is not starved by the reclaim row").
    { id = 'flash_cycle', label = "Foe: party leader's target > Flash (repeat)", minLevel = 37, group = 'guard',
      keys = { reserve = 25, gap = 8, half = 15 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 3, or_more = true } }, { cond = 'hate_gap_over', args = { key = 'gap' } }, { cond = 'hate_gap_over', args = { since = 'provoke', key = 'half' } }, { cond = 'self_mp_at_least', args = { key = 'reserve', default = 25 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH' } } },

    { id = 'provoke_cycle', label = "Foe: party leader's target > Provoke (repeat)", minLevel = 18, sub = 'WAR', group = 'guard',
      keys = { gap = 8, half = 22 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 3, or_more = true } }, { cond = 'hate_gap_over', args = { key = 'gap' } }, { cond = 'hate_gap_over', args = { since = 'flash', key = 'half' } } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    -- positioning: the foe faces the tank, away from the group (the flank lines of the others work from there) -----------------------------
    -- The two stand rows and their guard now measure ONE thing: the foe's own facing (its rotation byte). They did not before.
    -- The guard (is_in_front, the default rotation frame) and the action (stand with facing = 'toward_target') used two different references:
    -- the guard asked "does the foe face me?" (the rotation byte) while the action walked to "the direction the foe's TARGET is in" (the
    -- tank, the party leader: R.frontOf). In a live fight the two are the same thing -- a mob faces its target -- but on the official conf_p1
    -- the foe is a Dummy at a saved sandbox spot, so its rotation byte (206) is the spot's and never turns, while the tank is on the other
    -- side. The row then never satisfied its own guard: it asked for a spot it was already standing in ("already in place"), so it never
    -- acted (the official run: evals=238 when=45 acted=0) and POSN_front scored 0 of 41 seconds while she stood exactly where the row
    -- wanted her. The action now takes the same frame as the guard (the foe's own facing), so the row walks her to the foe's front and
    -- stops there: the guard, the action and the check now ask the same question.
    { id = 'tank_step_front', label = 'Foe: nearest visible: camp started > Stand in front of the foe', minLevel = 30,
      target = { rule = 'foe' },
      when = { { cond = 'camp_started' }, { cond = 'puller_out', guard = true }, { cond = 'foe_near_camp', args = { n = 12 }, guard = true },
               { cond = 'is_in_front', args = { who = 'self', of = 'foe' }, neg = true, guard = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 0, yalms = 3, facing = 'rotation', tolerance = 20, reach = 3 } } },

    { id = 'tank_hold_front', label = 'Foe: targeting me > Stand in front of the foe', minLevel = 30,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'is_in_front', args = { who = 'self', of = 'foe' }, neg = true, guard = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 0, yalms = 2.5, facing = 'rotation', tolerance = 20, reach = 3 } } },

    -- weapon skills: never inside a chain or its magic burst. Fire at TP after it, or when there is no damage dealer ---------------------------
    -- "Skillchain open" is a new condition that is not in core/server/gown_rows.lua yet: chain_window (2 to 8 s) is the same test
    { id = 'ws_close', label = "Foe: party leader's target: no skillchain running > Weapon skill", minLevel = 1, role = 'tank',
      target = { rule = 'foe' },
      when = { { cond = 'chain_window', args = { max_age = 10 }, neg = true }, { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'tp_at_least', args = { n = 1000 }, guard = true },
               { cond = 'party_tp', args = { who = 'dd', at_least = 1000, count = 1 }, neg = true, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'SWORD', open = true, ladder = {
          { 'VORPAL_BLADE', 200 }, { 'SERAPH_BLADE', 125 }, { 'SHINING_BLADE', 100 }, { 'RED_LOTUS_BLADE', 50 }, { 'BURNING_BLADE', 30 }, { 'FAST_BLADE', 5 } } } } },

    -- split visible: 'no damage dealer in the party' is a visible condition of the row (party_has_job, neg), next to the TP gate
    { id = 'ws_solo', label = "Foe: party leader's target: TP >= 1000 and no damage dealer > Weapon skill", on = false, minLevel = 1, role = 'tank',
      keys = { solo = 1000 },
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = '@solo' } }, { cond = 'opening_step', args = { n = 3, or_more = true }, guard = true },
               { cond = 'party_has_job', args = { role = 'dd' }, neg = true }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'SWORD', open = true, ladder = {
          { 'VORPAL_BLADE', 200 }, { 'SERAPH_BLADE', 125 }, { 'SHINING_BLADE', 100 }, { 'RED_LOTUS_BLADE', 50 }, { 'BURNING_BLADE', 30 }, { 'FAST_BLADE', 5 } } } } },

    -- pull: OFF. Switched ON only for the member the Squads Puller dropdown names; it needs START and acts out of combat only
    { id = 'pull', label = 'Foe: nearest visible: I am the puller > Flash (pull)', on = false, ooc = true, pull = true,
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'i_am_puller' }, { cond = 'in_combat', neg = true, guard = true }, { cond = 'camp_started', guard = true }, { cond = 'puller_out', neg = true, guard = true } },
      action = { type = 'pull_ranged', args = { method = 'spell', spell = 'FLASH' } } },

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

-- the tiers (the proposal's New Sets): ids, in order. Data keys Beginner / Intermediate / Advanced = Starter / Standard / Full in the UI.
-- Starter (16 lines): the opening, Sentinel, the hate re-take, cures, Holy Circle, the weapon skill that only closes.
-- Standard (22): + camp hold, Invincible, Provoke on a second mob, Warcry, Defender, Stand in front of the foe.
-- Full (25): + Flash on a second mob, Rampart, Stand in front of the foe for a pull. The hidden guard rows (group = 'guard': tank_call, the Flash and
-- Provoke repeats, ws_no_aoe) are not lines of the New Sets; they stay where the old tiers ran them, so no behavior is lost.
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'camp_wait_foe', 'tank_call', 'cure_self_red', 'open_flash', 'open_provoke', 'open_engage', 'eat_food', 'eat_food_camp', 'sentinel',
                 'sentinel_hp', 'reclaim', 'reclaim_provoke', 'cure_self_yellow', 'cure_party', 'holy', 'flash_cycle', 'ws_close', 'ws_solo', 'pull' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'camp_wait_foe', 'tank_call', 'invincible', 'cure_self_red', 'open_flash', 'open_provoke', 'open_engage', 'eat_food',
                     'eat_food_camp', 'provoke_add', 'sentinel', 'sentinel_hp', 'reclaim', 'reclaim_provoke', 'warcry', 'defender', 'shield_bash', 'cure_self_yellow',
                     'cure_party', 'holy', 'flash_cycle', 'provoke_cycle', 'tank_step_front', 'tank_hold_front', 'ws_close', 'ws_solo', 'pull' },
    Advanced = { 'ko_hold', 'ko_back_off', 'camp_wait_foe', 'tank_call', 'invincible', 'cure_self_red', 'open_flash', 'open_provoke', 'open_engage', 'eat_food', 'eat_food_camp',
                 'provoke_add', 'flash_add', 'sentinel', 'sentinel_hp', 'reclaim', 'reclaim_provoke', 'warcry', 'reclaim_close', 'defender', 'rampart', 'reprisal', 'shield_bash',
                 'cure_self_yellow', 'cure_party', 'holy', 'flash_cycle', 'provoke_cycle', 'tank_step_front', 'tank_hold_front', 'ws_close', 'ws_solo', 'pull' },
}

-----------------------------------
-- PLD-PC: the player's own Paladin. A SEPARATE set (the engine reads it for the player character only, def.playerTiers): the same tank lines minus
-- everything that moves, faces, engages or pulls (the human is never moved, faced, targeted or engaged), minus the lines that only make sense for
-- a mate (the add scan needs a way to address a second foe without changing the player's selected foe: held, the weapon skill closer: held).
-- Automation is OFF by default: the engine never turns it on; `!gown player PLD on` does, and it stays on until `off`. Actions only: the engine
-- evaluates these rows on a guarded proxy and the only result is a suggestion line (spells, abilities on what the player already has targeted).
-- The opening is Flash, then Provoke, and it is done there (step 2): no engage. New Sets: Starter 7, Standard 10, Full 13 lines.
-----------------------------------
local PC_ROWS = {
    { id = 'cure_self_red', label = 'Self: HP < 30% > Cure (best)', minLevel = 5, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp', inclusive = true } } },
      action = { type = 'cast_spell', args = { spells = { 'CURE_IV', 'CURE_III', 'CURE_II', 'CURE' } } } },

    { id = 'open_flash', label = "Foe: party leader's target > Flash", minLevel = 37,
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'FLASH' } }, guard = true }, { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH', opening = { to = 1 } } } },

    { id = 'open_provoke', label = "Foe: party leader's target > Provoke", minLevel = 1,
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 1, next = 2, tool = { ability = 'PROVOKE' }, skip_if_held = true }, guard = true }, { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE', opening = { to = 2, retry = 2 } } } },

    -- Sentinel: fires while the foe is on me
    { id = 'sentinel', label = 'Foe: targeting me > Sentinel', minLevel = 30,
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'opening_step', args = { n = 2, or_more = true }, guard = true },
               { cond = 'missing_status', args = { effect = 'SENTINEL' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SENTINEL' } } },

    -- PLD-4 (decided 2026-11-27): Warcry sits AFTER the Provoke rows in every list (reclaim, reclaim_provoke, then warcry): the foe is re-taken first, Warcry is the
    -- spare action when hate is still not on her. It used to sit before them and starved the re-take.
    { id = 'warcry', label = 'Self: hate not on me > Warcry', minLevel = 70, sub = 'WAR',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'opening_step', args = { n = 2, or_more = true }, guard = true },
               { cond = 'missing_status', args = { effect = 'WARCRY' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'WARCRY' } } },

    { id = 'reclaim', label = "Foe: party leader's target: hate not on me > Flash", minLevel = 37,
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'opening_step', args = { n = 2, or_more = true }, guard = true },
               { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'FLASH' } } },

    { id = 'reclaim_provoke', label = "Foe: party leader's target: hate not on me > Provoke", minLevel = 1, sub = 'WAR',
      keys = { gap = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'opening_step', args = { n = 2, or_more = true }, guard = true },
               { cond = 'hate_gap_over', args = { key = 'gap' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    { id = 'defender', label = 'Self: HP < 70% > Defender', minLevel = 50, sub = 'WAR', keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'DEFENDER' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'DEFENDER' } } },

    { id = 'rampart', label = 'Self: HP < 50% > Rampart', minLevel = 62, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'RAMPART' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'RAMPART' } } },

    -- (Q19 A,) the label says "Cure (best)", not "Cure III": PLD learns Cure III at 30, so a level 17 to 29 Paladin
    -- casts Cure II while the old label named Cure III. The thresholds stay as built (50 here, 70/50 on cure_party).
    { id = 'cure_self_yellow', label = 'Self: HP < 50% > Cure (best)', minLevel = 17, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hit_since_last', args = { under = '@hp', wait = 2, gap = 4 } } },
      action = { type = 'cast_spell', args = { spells = { 'CURE_III', 'CURE_II' } } } },

    -- merged with the old cure_low (plain Cure below level 17): minLevel 5 now
    { id = 'cure_party', label = 'Ally (any): HP < 70% > Cure (best)', minLevel = 5, keys = { hp = 70, yellow = 50 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'by_hp', yellow = '@yellow' } } },

    -- DROPPED from the lists (merged into cure_party); the id stays because other files name it. Never in a tier.
    { id = 'cure_low', label = 'Merged into Ally (any): HP < 70% > Cure (best)', on = false, minLevel = 5, keys = { hp = 60 },
      target = { rule = 'ally_lowest_hp', args = { under = '@hp', wait = 3, gap = 4, range = 20 } },
      when = { { cond = 'level_under', args = { n = 17 } } },
      action = { type = 'cast_spell', args = { spell = 'CURE' } } },

    -- self buffs (Full only): Reprisal in a fight, Phalanx in and out of a fight
    { id = 'reprisal', label = 'Self: in combat > Reprisal', minLevel = 61,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'missing_status', args = { effect = 'REPRISAL' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'REPRISAL' } } },

    -- HIDDEN GUARDS: the repeat of the opening Flash and Provoke (the proposal merges them into the opening rows; the engine core is unchanged here)
    { id = 'flash_cycle', label = "Foe: party leader's target > Flash (repeat)", minLevel = 37, group = 'guard',
      keys = { gap = 8, half = 15 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 2, or_more = true } }, { cond = 'hate_gap_over', args = { key = 'gap' } }, { cond = 'hate_gap_over', args = { since = 'provoke', key = 'half' } } },
      action = { type = 'cast_spell', args = { spell = 'FLASH' } } },

    { id = 'provoke_cycle', label = "Foe: party leader's target > Provoke (repeat)", minLevel = 18, sub = 'WAR', group = 'guard',
      keys = { gap = 8, half = 22 },
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 2, or_more = true } }, { cond = 'hate_gap_over', args = { key = 'gap' } }, { cond = 'hate_gap_over', args = { since = 'flash', key = 'half' } } },
      action = { type = 'use_ability', args = { ability = 'PROVOKE' } } },

    -- (2026-11-23) the rest of the Paladin set: items from your bag (OFF), Never Use, Invincible, Sentinel under 50%, Holy Circle, Shield Bash, the chain closer and the solo weapon skill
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
    -- the same two ORIGINAL Trust conditions as the mate row above (U2, tests/jobs/fixtures/PLD_u2.lua: onMe AND abilReady), so the
    -- player's own list does not ask for the two-hour in every tick of the shared under-30 band and starve the emergency cure below it (the PC lane
    -- proved that starvation: commit f0437b8d). Guards, so the visible line stays "HP < 30%".
    { id = 'invincible', label = 'Self: HP < 30% > Invincible', minLevel = 1, cat = 'buff', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } },
               { cond = 'holds_hate', args = { who = 'self' }, guard = true },
               { cond = 'ability_ready', args = { ability = 'INVINCIBLE' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'INVINCIBLE' } } },
    { id = 'sentinel_hp', label = 'Self: HP < 50% > Sentinel', minLevel = 30, cat = 'buff', keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'missing_status', args = { effect = 'SENTINEL' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SENTINEL' } } },
    { id = 'shield_bash', label = 'Foe: party leader\'s target: readying a move > Shield Bash', on = false, minLevel = 15, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' } },
      action = { type = 'use_ability', args = { ability = 'SHIELD_BASH' } } },
    { id = 'holy', label = 'Foe: is Undead > Holy Circle', on = false, minLevel = 5, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'foe_is_undead' }, { cond = 'in_combat', args = { foe = true } }, { cond = 'missing_status', args = { effect = 'HOLY_CIRCLE' } } },
      action = { type = 'use_ability', args = { ability = 'HOLY_CIRCLE' } } },
    { id = 'ws_close', label = 'Foe: party leader\'s target: no skillchain running > Weapon skill', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'chain_window', args = { max_age = 10 }, neg = true }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true },
               { cond = 'party_tp', args = { who = 'dd', at_least = 1000, count = 1 }, neg = true, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'VORPAL_BLADE', 200 }, { 'SERAPH_BLADE', 125 }, { 'SHINING_BLADE', 100 }, { 'RED_LOTUS_BLADE', 50 }, { 'BURNING_BLADE', 30 }, { 'FAST_BLADE', 5 } } } } },
    { id = 'ws_solo', label = 'Foe: party leader\'s target: TP >= 1000 + no damage dealer > Weapon skill', on = false, minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, { cond = 'party_has_job', args = { role = 'dd' }, neg = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'VORPAL_BLADE', 200 }, { 'SERAPH_BLADE', 125 }, { 'SHINING_BLADE', 100 }, { 'RED_LOTUS_BLADE', 50 }, { 'BURNING_BLADE', 30 }, { 'FAST_BLADE', 5 } } } } },
}

local PC_TIERS = {
    Beginner = { 'ws_no_aoe', 'cure_self_red', 'open_provoke', 'open_flash', 'sentinel', 'reclaim', 'cure_self_yellow', 'cure_party', 'holy', 'flash_cycle', 'ws_close' },
    Intermediate = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'invincible', 'cure_self_red', 'open_provoke', 'open_flash', 'sentinel', 'sentinel_hp', 'reclaim', 'reclaim_provoke', 'warcry', 'defender', 'cure_self_yellow', 'cure_party', 'holy', 'flash_cycle', 'provoke_cycle', 'ws_close' },
    Advanced = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'invincible', 'cure_self_red', 'open_provoke', 'open_flash', 'sentinel', 'sentinel_hp', 'reclaim', 'reclaim_provoke', 'warcry', 'defender', 'rampart', 'shield_bash', 'cure_self_yellow', 'cure_party', 'holy', 'reprisal', 'flash_cycle', 'provoke_cycle', 'ws_close', 'ws_solo' },
}

-----------------------------------
-- NEW SETS (this change, the condense proposal + the player's decisions of 2026-11-22):
--   * simplified to one line (one Target + one Condition > Action; the label is the new wording): the guards moved out of the visible line are the
--     `guard = true` entries of `when`. Thresholds snap to the fixed steps: cure_self_red / invincible 25 -> 30, defender 60 -> 70, cure_party 80 -> 70.
--     Defender, Rampart and Invincible no longer test "I hold hate" (the proposal drops it).
--   * Sentinel: fires while the foe is on me (holds_hate), no longer when hate is lost. sentinel_hp stays "Self: HP < 50%" without the hate test.
--   * split: eat_food -> eat_food (in combat) + eat_food_camp (camp started).
--   * merged: cure_low into cure_party (minLevel 17 -> 5; cast_family already falls to plain Cure). cure_low stays as an OFF entry, in no tier, because
--     the UI rows, presets and tests still name the id. flash_cycle / provoke_cycle are hidden guard rows (group = 'guard'): the opening rows stop at the
--     opening step until the engine does the repeat by itself, so the guard rows keep it running.
--   * hidden guard rows: flash_cycle, provoke_cycle (PLD-PC: flash_cycle, provoke_cycle). tank_call and ws_no_aoe are visible rows now.
--   * decided 2026-11-22: reclaim_close (hate rising), camp_wait_foe (Foe: near camp 12 yalms), ws_solo (no damage dealer is visible), tank_call (visible row),
--     tank_call and ws_no_aoe (invisible or a visible row), the reclaim_provoke / ws_close wording of the new condition "skillchain open" (core
--     does not have it yet; chain_window is the same test and is used).
-- What changed against the old PLD.lua rows (git show main:core/server/gown_jobs/PLD.lua), on purpose:
--   * hate levels replace "the foe's target is me": `onMe` and `lostHate` are holds_hate (level A from the enmity tables; the foe's own target when the
--     table cannot be read). invincible, defender, rampart, sentinel, warcry and reclaim read it. A foe with no target at all now counts as "not
--     mine" for sentinel, warcry and reclaim (the old test needed a target that was somebody else).
--   * sentinel is split: `sentinel` is the lost-hate case (the player's trigger), `sentinel_hp` the old "foe on me under 50% HP" case (key hp, default 50).
--   * reclaim is split: `reclaim` Flashes the foe back, `reclaim_provoke` Provokes it back; the order does the old "Flash, or Provoke if Flash is down".
--   * ws_close is split: `ws_close` closes a chain a damage dealer opened (the window 2 to 8 s old), `ws_solo` is the old "no damage dealer in the
--     party" branch (key solo, default 1000). Both stay the tank's own lines. The old branch could never fire (the core refuses a tank weapon skill
--     that does not close a chain), so ws_solo ships OFF with open = true: switched on, it is the one line where the tank opens.
--   * new: camp_wait_foe, tank_call (publish hate), reclaim_close, holy, tank_hold_front, tank_step_front, pull (OFF).
--   * the old playerOn = false rows are gone: the player Paladin is its own set (PC_ROWS), automation OFF by default.
-----------------------------------
-- the area weapon skill switch: the first line of every tier, ON by default (core/server/gown_ws_data.lua lists the area ones)
-- a visible first row in every melee job: ON by default (the Weapon skill action options do not replace it)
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

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
