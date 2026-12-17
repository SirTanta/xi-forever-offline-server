-----------------------------------
-- Gambits Revamped: the Thief as DATA. Every row is a gambit line: Target + Conditions + Action from the vocabulary in gown_rows.lua (and the
-- few ids gown_jobs/THF.lua adds while Core lacks them: see THF.lua, `_vocab`). gown_jobs/THF.lua builds the tier tables from this file through the
-- interpreter. Nothing here is code: to add a Thief row, add a table to ROWS and its id to the tiers that should run it.
--   target  = who the action is about:  self | ally_tank | ally_lowest_hp | ally_sam | foe | foe_of_tank
--   when    = every condition must hold, top to bottom (neg = true flips one)
--   action  = family | cast_first | use_ability | weapon_skill | stand | pull_ranged | engage (the assist, gown_rows R.assistEngage)
-- Row ids, labels and keys are the old THF.lua rows where the behavior is unchanged. Where the player's rules (2026-11-22) changed it, the label says so:
--   * no TP gate on Sneak Attack / Trick Attack (the old rows waited for 1000 TP and never acted: live test)
--   * Trick Attack goes when the party comes in after the pull (the tank holds the pulled foe), from behind the tank
--   * SATA (Sneak Attack, then Trick Attack) goes FOR the SAM: when the SAM has the TP for a weapon skill she stands behind the foe and uses both
--   * every weapon skill waits for hate: the tank holds the foe's attention (hate level A, stable) before she weapon skills
--   * the pull line is OFF and only acts for the puller the camp panel names, after START
--   * (live test) the assist lines engage the foe the tank is fighting once the tank holds it (assist_engage, assist_engage_fight)
--   * (2026-11-22) behind the TANK only so Trick Attack hands the hate to the tank: the opening TA (lineup, ta_hold, ta_open) and SATA when the SAM
--     has hate (behind_tank_sata, sata_tank); her home is the foe's rear left (lineup_sa), the SAM's the rear right; eat_food when a fight starts
-- (2026-11-22, the new sets: docs/GAMBIT_CONDENSE_PROPOSAL.md) every visible row is ONE line: Target + at most one Condition + one Action. The old
-- extra tests of a row are kept as `guard` (conditions in the same form as `when`): they are not part of the line the player sees or edits, but
-- gown_jobs/THF.lua postBuild still requires them, so the Thief behaves as before until the engine carries them inside the actions. A row with
-- group = 'guard' is an internal helper (walks, the opening phase, the pull prime, the area weapon skill switch): the UI hides it.
-- No row names Berserk, Provoke or Warcry. Only the assist lines engage (never during the pull, never before the tank holds the foe).
-----------------------------------
local WS_DAGGER = {   -- best first: { weapon skill, dagger skill needed } (data/weapon_skills.yaml)
    { 'SHARK_BITE', 225 }, { 'DANCING_EDGE', 200 }, { 'VIPER_BITE', 100 }, { 'GUST_SLASH', 40 }, { 'WASP_STING', 5 },
}

-- the tank holds the foe in front of it (the foe is on the tank and the tank stands in the foe's front arc): the party has come in
local TANK_IN = {
    { cond = 'foe_on', args = { who = 'tank' } },
    { cond = 'is_in_front', args = { who = 'tank', of = 'foe' } },
}

-- ("the bard stood next to the player on the SAME side of the Dummy, in front") her home behind the foe no longer waits for the foe to be
-- ON the tank and the tank in its front arc: a foe that has not picked a target (a Dummy, a foe that has not turned yet) has no tank in front, so the
-- row never ran and she stayed wherever auto-attack left her. The spot is measured from the FOE (its facing toward whoever it fights, else its own
-- rotation), never from the player; the only time she does not go there is when the foe is on her (her own pull).
local FOE_NOT_ON_ME = { cond = 'foe_held' }       -- a live foe that is not on her (R.conditions.foe_held)

-- the SAM has the TP for a weapon skill: SATA time. While it holds she stays where she is (behind the foe), the tank line-ups do not pull her away
-- (round 8b) 'about to' is BEFORE 1000: the SAM's own AI fires its weapon skill the moment it reaches 1000 TP, so at 1000 the SATA is too late
local SAM_READY = { cond = 'member_tp', args = { job = 'SAM', key = 'ptp', default = 800 } }

-- the tank has held level A for `wait` seconds with the stable margin (10 percent of its CE+VE over the next member): a weapon skill never opens
-- the fight (the hard rule dd_weapon_skill_gate), and Trick Attack waits for it too (round 8b: Trick Attack at t4 pulled the foe off the tank)
local TANK_HOLDS = { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 } }
-- (live 12/14) the weapon skill rows: the same wait, only while the tank is run (a mate, or the human with Automate ON; switch `hold tank_run`).
-- Sneak Attack and Trick Attack keep TANK_HOLDS.
local WS_TANK_HOLDS = { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10, run_only = true } }
-- the tank has started the fight (engaged on this foe for 5 s: melee rounds landed): Sneak Attack and Trick Attack never open before it
-- the Thief manages hate with Trick Attack from the level she learns it (30): the opener onto the tank, later ones behind the SAM, back onto the
-- tank when the SAM has the foe. This replaces the earlier level 75 hold: with it a level 51 Thief never used Trick Attack at all. THF.lua hands this number
-- to the engine (R.TA_LEVEL)
local TA_LEVEL = 30
local TANK_SWUNG = { cond = 'tank_swung', args = { secs = 5 } }
local TA_UP = { cond = 'has_status', args = { effect = 'TRICK_ATTACK' } }
local TA_NOT_UP = { cond = 'has_status', args = { effect = 'TRICK_ATTACK' }, neg = true }
local SA_NOT_UP = { cond = 'has_status', args = { effect = 'SNEAK_ATTACK' }, neg = true }
-- Sneak Attack went first (on recast) or she has none (below 15): the SATA setup Trick Attack waits for
local SA_DONE = { cond = 'ability_ready', args = { ability = 'SNEAK_ATTACK' }, neg = true }
local TA_READY = { cond = 'ability_ready', args = { ability = 'TRICK_ATTACK' } }
-- SATA is spent for HER weapon skill: SA, then TA, then the weapon skill in one window. Her TP is at the threshold (the 'about to' lead,
-- setting ptp) or she has no weapon skill at all; never on auto-attacks minutes away from a weapon skill
local SATA_DUE = { cond = 'sata_due', args = { key = 'ptp', default = 800 } }
-- Sneak Attack only when a CLOSING weapon skill follows: a partner's chain is open (3 to 6 s old) or this is her second weapon skill of the fight; never before an opener.
-- At 75 and over Trick Attack rides on the same turn (SATA). SA_FIRST_NOT: the weapon skill rows give Sneak Attack its tick first (at most 3 s).
local SA_CLOSE = { cond = 'sa_for_close' }
-- from 60 the closing hit is Trick Attack from behind the tank: while it is due the foe-rear walk and Sneak Attack stand down
local TA_CLOSE = { cond = 'ta_close_due' }
local TA_CLOSE_NOT = { cond = 'ta_close_due', neg = true }
local SA_FIRST_NOT = { cond = 'sa_first', neg = true }
-- the weapon skill after Sneak Attack waits for Trick Attack (up, or on recast / not learned): SA, TA, WS
local TA_SPENT = { cond = 'ta_spent' }
-- (step 5, the stock thief walk) the stock tick is still preparing Sneak Attack / Trick Attack for her: the weapon skill waits so they land on it
local NO_SATA_PENDING = { cond = 'sata_pending', neg = true }
-- the opening: at the start of the fight her first Trick Attack goes alone from directly behind the TANK, so its hate goes to the
-- tank; it is due until it lands, it went on recast, or the fight is `window` (10) seconds old (gown_rows ta_opening). Then her rear spot takes over.
local TA_OPENING = { cond = 'ta_opening', args = { key = 'window', window = 10 } }
local NOT_TA_OPENING = { cond = 'ta_opening', args = { key = 'window', window = 10 }, neg = true }
-- the SAM has hate and the tank does not: the foe is not on the tank and not on her, and the SAM itself holds it (hate level A).
-- Trick Attack from directly behind the tank then hands the hate to the tank. The holder must BE the SAM (the owner's rule: 'if the
-- SAM has hate, the THF can come behind the tank to do SATA', docs/research/jobs/THF.md:11): the older guard took any member who was
-- neither the tank nor the Thief, so it also fired with the foe on a WHM or a BLM (docs/research/jobs/THF.md:47).
local SAM_HAS_HATE = {
    { cond = 'foe_on', args = { who = 'tank' }, neg = true },
    { cond = 'foe_on', args = { who = 'self' }, neg = true },
    { cond = 'member_holds_hate', args = { job = 'SAM' } },
    { cond = 'foe_target_job', args = { job = 'SAM' } },      -- (positioning) the foe is really ON the SAM; hate level A alone sent her behind the tank cycle after cycle
}

local FOOD_WORN = { cond = 'food_worn_off' }
local FLEE_NOT_UP = { cond = 'has_status', args = { effect = 'FLEE' }, neg = true }
local FLEE_READY = { cond = 'ability_ready', args = { ability = 'FLEE' } }

local ROWS = {
    -- ===== the visible rows (one line each) =====================================================================================================
    -- food (eaten when a fight starts, not at spawn): two lines, one for the fight, one for
    -- the camp. Eat only when her food has worn off (the FOOD effect is gone AND the last meal's own duration has run out).
    { id = 'eat_food', label = 'Self: in combat > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      guard = { FOOD_WORN },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Self: camp started > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' } },
      guard = { FOOD_WORN },
      action = { type = 'eat_food' } },

    -- the pre-pull Utsusemi also recasts in the fight when the shadows are gone (it replaces the old `utsusemi` row)
    -- the gate is the camp start WINDOW, not "the camp is running": camp_started is a level, true for every tick of the camp, so the row fired on
    -- the very tick the START button was pressed (before the party had a second of the camp) and the shadow it puts up silenced it for the rest of the camp.
    -- fight_or_camp_start opens the window on the first tick the party can act on the started camp (the same window the WHM's party buffs use).
    { id = 'prepull_utsusemi', label = 'Self: camp started > Utsusemi',
      on = true, ooc = true, minLevel = 24, sub = 'NIN',
      target = { rule = 'self' },
      when = { { cond = 'camp_started' } },
      guard = { { cond = 'no_shadows' }, { cond = 'fight_or_camp_start', args = { seconds = 30 } } },
      action = { type = 'cast_first', args = { spells = { 'UTSUSEMI_NI', 'UTSUSEMI_ICHI' } } } },

    -- THF-5 keeps this saved definition OFF and out of every tier. The optional native proof does not make this row playable.
    { id = 'pull', label = 'Foe: nearest visible: I am the puller and a pull target is there > Pull the foe (OFF: no Lua binding fires a ranged attack, native pull engages first)',
      on = false, ooc = true, minLevel = 20, pull = true, keys = { range = 13 },
      target = { rule = 'foe' },
      when = { { cond = 'i_am_puller' }, { cond = 'pull_target_found' } },
      guard = { { cond = 'camp_started' }, { cond = 'self_pulling', neg = true }, { cond = 'shadows_ready' } },
      action = { type = 'pull_ranged', args = {} } },

    -- late rows: under the Gambits camp pull the camp_pull row waits without a real action and only late rows run
    { id = 'pull_flee', label = 'Self: I am the puller > Flee',
      on = true, ooc = true, minLevel = 25, late = true,
      target = { rule = 'self' },
      when = { { cond = 'i_am_puller' } },
      guard = { { cond = 'self_pulling' }, { cond = 'pull_foe_on', args = { who = 'self' } }, FLEE_NOT_UP, FLEE_READY },
      action = { type = 'use_ability', args = { ability = 'FLEE' } } },

    { id = 'pull_return', label = 'Ally: tank: I am the puller > Stand behind',
      on = true, ooc = true, minLevel = 20,
      target = { rule = 'ally_tank' },
      when = { { cond = 'i_am_puller' } },
      guard = { { cond = 'self_pulling', args = { by = 'squads' } } },     -- the Gambits pull walks her back itself
      action = { type = 'stand', args = { anchor = 'tank', angle = 180, yalms = 3 } } },

    -- in combat: the assist ------------------------------------------------------------------------
    -- (owned, she never swung) engage the foe the tank is fighting once the tank holds it (level A, stable): never before the
    -- pull is in, a damage dealer never opens. Once engaged the row passes nothing and the lines below run; her stand line (lineup_sa) walks her in.
    -- (the old second line assist_engage_fight is dropped: this line covers it)
    { id = 'assist_engage', label = 'Foe: targeting an ally > Engage',
      on = true, minLevel = 1, keys = { wait = 3 },
      target = { rule = 'foe_of_tank' },
      when = {},
      guard = { { cond = 'in_combat', args = { foe = true } }, { cond = 'tank_engaged' },
                { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 } } },
      action = { type = 'engage' } },

    -- in combat: survival (Perfect Dodge and Flee fire on HP alone; Hide waits for the foe on her) ------------------
    -- (the owner's answer of Q23 option A) Hide gets the foe-on-her test back: it only helps against a foe that is
    -- targeting her (a sight-only foe drops her hate; against the rest the invisibility does nothing). Perfect Dodge and Flee stay on
    -- HP alone: they are the panic buttons and must work when the foe is on the tank (an AoE, an add).
    { id = 'perfect_dodge', label = 'Self: HP < 30% > Perfect Dodge',
      on = true, minLevel = 1, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 30 } } },
      guard = { { cond = 'ability_ready', args = { ability = 'PERFECT_DODGE' } } },
      action = { type = 'use_ability', args = { ability = 'PERFECT_DODGE' } } },

    { id = 'flee_low', label = 'Self: HP < 30% > Flee',
      on = true, minLevel = 25, keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 30 } } },
      guard = { FLEE_NOT_UP, FLEE_READY },
      action = { type = 'use_ability', args = { ability = 'FLEE' } } },

    { id = 'hide', label = 'Self: HP < 50% > Hide',
      on = true, minLevel = 45, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 50 } } },
      guard = { { cond = 'foe_on', args = { who = 'self' } }, { cond = 'ability_ready', args = { ability = 'HIDE' } } },
      action = { type = 'use_ability', args = { ability = 'HIDE' } } },

    -- /DNC: Curing Waltz II (sub 30), else Curing Waltz, on the lowest member in the yellow, keeping the TP a chain needs
    { id = 'waltz', label = 'Ally (any): HP < 50% > Curing Waltz',
      on = true, ooc = true, minLevel = 30, sub = 'DNC', keys = { hp = 50 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { who = 'lowest', key = 'hp', default = 50 } } },
      guard = { { cond = 'tp_spare', args = { cost = 200, reserve = 1000, near = 800, red = 25 } } },
      action = { type = 'use_ability', args = { abilities = { 'CURING_WALTZ_II', 'CURING_WALTZ' } } } },

    -- the SAM opens, she closes: while a SAM mate is at or near the weapon skill TP and no chain is open, her own weapon skills (including her first) wait, at most 20 s
    { id = 'wait_sam', group = 'guard', label = 'Guard: the SAM opens first, she waits to close (at most 20 s)', on = true, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'waits_for_sam' } },
      action = { type = 'hold', args = { scope = 'weapon_skill', seconds = 2, reason = 'waits for the SAM opener' } } },

    -- in combat: the chain ------------------------------------------------------------------------
    -- ("Complete a Skillchain THF", "Close with this Skillchain") read from the server's own skillchain state (gown_sc.lua): the window opens 3 s
    -- after the opener's weapon skill landed, as in retail. First Sneak Attack (from behind the foe, when she has it up), then the weapon skill that makes the
    -- best chain with the opener's property. The two lines before `close_chain`: when the state cannot be read (no skillchain effect on this server) they
    -- stay quiet and `close_chain` below does what it always did.
    { id = 'sc_sata', label = 'Foe: my skillchain close is next: lacks Sneak Attack > Sneak Attack',
      on = true, minLevel = 15, keys = { wait = 3 },
      target = { rule = 'self' },
      when = { { cond = 'sc_sa_time' }, SA_NOT_UP },
      guard = { { cond = 'tp_at_least', args = { n = 1000 } }, { cond = 'is_behind', args = { who = 'self', of = 'foe' } }, TANK_HOLDS, TA_CLOSE_NOT,
                { cond = 'ability_ready', args = { ability = 'SNEAK_ATTACK' } } },
      action = { type = 'use_ability', args = { ability = 'SNEAK_ATTACK' } } },

    { id = 'sc_close', label = 'Foe: skillchain window open > WS: close the skillchain',
      on = true, minLevel = 1, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'sc_window_open' } },
      guard = { { cond = 'tp_at_least', args = { n = 1000 } }, WS_TANK_HOLDS, SA_FIRST_NOT },
      action = { type = 'ws_close_chain' } },

    -- closes a chain another damage dealer opened, with or without Sneak Attack, so the burst still lands. The opener already waited for hate.
    -- (live 12/14) run_only: the tank wait is for a tank that is run (a mate, or the owner with Automate on); with nobody holding the foe she closes.
    { id = 'close_chain', label = 'Foe: targeting an ally: skillchain open > Weapon skill',
      on = true, minLevel = 1, keys = { by = 4 },
      target = { rule = 'foe' },
      when = { { cond = 'chain_open', args = { by = 'other', key = 'by', default = 4, early_age = 2, early_below = 15 } } },
      guard = { { cond = 'tp_at_least', args = { n = 1000 } }, { cond = 'holds_hate', args = { who = 'tank', run_only = true } }, SA_FIRST_NOT },
      action = { type = 'weapon_skill', args = { ladder = WS_DAGGER, skill = 'DAGGER' } } },

    -- Weapon skill right after Sneak Attack / Trick Attack: one line per status
    { id = 'ws_sata_sneak', label = 'Self: status = Sneak Attack > Weapon skill',
      on = true, minLevel = 15, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'has_status', args = { effect = 'SNEAK_ATTACK' } } },
      guard = { { cond = 'tp_at_least', args = { n = 1000 } }, TA_SPENT, WS_TANK_HOLDS, { cond = 'sc_closer_waits', neg = true } },      -- (positioning) no chain_turn: with Sneak Attack up her next hit IS her turn (SA, TA, then the weapon skill)
      action = { type = 'weapon_skill', args = { ladder = WS_DAGGER, skill = 'DAGGER' } } },

    { id = 'ws_sata_trick', label = 'Self: status = Trick Attack > Weapon skill',
      on = true, minLevel = TA_LEVEL, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'has_status', args = { effect = 'TRICK_ATTACK' } } },
      guard = { { cond = 'tp_at_least', args = { n = 1000 } }, WS_TANK_HOLDS },      -- (positioning) no chain_turn: with Trick Attack up the weapon skill (Shark Bite first of the ladder) goes at once, so the hit lands with it
      action = { type = 'weapon_skill', args = { ladder = WS_DAGGER, skill = 'DAGGER' } } },

    -- in combat: Sneak Attack and Trick Attack ---------------------------------------------------
    -- SATA FOR the SAM: when the SAM has the TP for a weapon skill and she is behind the foe, Sneak Attack, then Trick Attack (two lines, in this order).
    -- The real rule (battleutils.cpp): both apply to HER next hit. Sneak Attack needs her behind the foe; Trick Attack hands that hit's enmity to the
    -- member standing between her and the foe (closer to it, in line), else she keeps it. Waits for the tank to hold the foe like every heavy hit.
    { id = 'sata_sam_sneak', label = 'Self: a closing weapon skill follows > Sneak Attack',
      on = true, minLevel = 15, keys = { ptp = 800, wait = 3 },
      target = { rule = 'self' },
      when = { SA_CLOSE },
      guard = { { cond = 'is_behind', args = { who = 'self', of = 'foe' } }, TANK_SWUNG, TANK_HOLDS, SA_NOT_UP,
                { cond = 'tp_at_least', args = { n = 1000 } },      -- (round 11, live: Sneak Attack at 800 TP sat 25 s before the weapon skill) only when ws_sata_sneak can follow on the next tick
                { cond = 'ability_ready', args = { ability = 'SNEAK_ATTACK' } } },
      action = { type = 'use_ability', args = { ability = 'SNEAK_ATTACK' } } },

    { id = 'ta_close', label = 'Self: closing from behind the tank > Trick Attack (THF 60+)',
      on = true, minLevel = 60, keys = { wait = 3 },
      target = { rule = 'self' },
      when = { TA_CLOSE },
      guard = { { cond = 'tp_at_least', args = { n = 1000 } }, TANK_HOLDS, TA_NOT_UP, TA_READY,
                { cond = 'is_behind', args = { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 } } },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },

    { id = 'sata_sam_trick', label = 'Self: a closing weapon skill follows > Trick Attack',
      on = true, minLevel = TA_LEVEL, keys = { ptp = 800, wait = 3 },
      target = { rule = 'self' },
      when = { SA_CLOSE },
      guard = { { cond = 'is_behind', args = { who = 'self', of = 'foe' } }, TANK_SWUNG, TANK_HOLDS, SA_DONE, TA_NOT_UP, TA_READY },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },

    -- Trick Attack when the party comes in after the pull: the tank holds the foe in front, she is behind the tank. No TP gate.
    -- (round 8b) only once the tank holds the foe at level A (stable, with margin) and after Sneak Attack went first (the SATA setup); the hit lands
    -- from behind the tank, so the tank is the member in line and the enmity of that hit goes to the tank. The opening Trick Attack (ta_open) and the
    -- SATA to the tank (sata_tank) are guard rows above it in the tier.
    { id = 'trick_attack', label = 'Foe: targeting an ally > Trick Attack',
      on = true, minLevel = TA_LEVEL, keys = { wait = 3, ptp = 800 },
      target = { rule = 'self' },
      when = {},
      guard = { TANK_IN[1], TANK_IN[2], TANK_SWUNG, TANK_HOLDS, TA_OPENING, SA_DONE, SATA_DUE,
                { cond = 'is_behind', args = { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 } },
                TA_NOT_UP, TA_READY },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },

    { id = 'sneak_attack', label = 'Foe: targeting an ally > Sneak Attack',
      on = true, minLevel = 15, keys = { wait = 3, ptp = 800 },
      target = { rule = 'self' },
      when = {},
      guard = { TANK_IN[1], TANK_IN[2], TANK_SWUNG, TANK_HOLDS, SA_CLOSE,
                { cond = 'is_behind', args = { who = 'self', of = 'foe' } }, SA_NOT_UP, { cond = 'ability_ready', args = { ability = 'SNEAK_ATTACK' } } },
      action = { type = 'use_ability', args = { ability = 'SNEAK_ATTACK' } } },

    -- her HOME: straight behind the foe on its rear axis inside weapon reach (2.5 yalms, never farther than 3 from the foe; the SAM takes the rear right; the player 2026-11-23:
    -- only forward and back along that line, through the foe when she changes sides, never outside weapon reach), whenever the
    -- tank holds the foe in front, no SATA is lined up and the opening Trick Attack is over (ta_opening: it landed, or 10 s). Sneak Attack fires here
    -- (live 12/14, "She was too close to the tank": 1.3 yalms behind a training dummy with no body, the tank in front of it) tank_gap: her spot stays at least
    -- this many yalms from the tank, pushed out along her line, never past weapon reach (R.axisStand)
    { id = 'lineup_sa', label = 'Foe: targeting an ally > Stand behind the foe',
      on = true, minLevel = 1, keys = { ptp = 800, window = 10, tank_gap = 3 },
      target = { rule = 'foe' },
      when = {},
      guard = { FOE_NOT_ON_ME, TA_CLOSE_NOT, { cond = 'sata_lineup_due', args = { key = 'ptp', ptp = 800 }, neg = true }, NOT_TA_OPENING, { cond = 'ta_for_tank', neg = true } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 180, yalms = 3, facing = 'toward_target', front = 'tank', tolerance = 14, reach = 3.5, arrive = 1.0, axis = true, sep = 1.4 } } },

    -- the weapon skill when she opens (no other damage dealer) or TP is capped, only after hate level A
    { id = 'ws', label = 'Foe: targeting an ally: TP >= 1000 > Weapon skill (best)',
      on = true, minLevel = 1, keys = { dump = 3000, wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      guard = { { cond = 'chain_turn', args = { open = true, dump_key = 'dump', dump_default = 3000 } }, WS_TANK_HOLDS, NO_SATA_PENDING, SA_FIRST_NOT },
      action = { type = 'weapon_skill', args = { ladder = WS_DAGGER, skill = 'DAGGER' } } },

    -- ===== hidden guard rows (group = 'guard': the UI hides them; the engine does not carry them inside the actions yet) ===============
    -- the pull prime: Trick Attack goes when the party comes in after the pull (the tank holds the pulled foe), not while she runs
    { id = 'pull_prime_ta', label = 'Guard: the party comes in after the pull (the tank has the pulled foe), Trick Attack',
      on = true, ooc = true, minLevel = TA_LEVEL, late = true, group = 'guard',
      target = { rule = 'self' },
      when = { { cond = 'self_pulling' }, { cond = 'pull_foe_on', args = { who = 'tank' } }, TANK_HOLDS,
               { cond = 'is_behind', args = { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 } },
               { cond = 'has_status', args = { effect = 'TRICK_ATTACK' }, neg = true }, { cond = 'ability_ready', args = { ability = 'TRICK_ATTACK' } } },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },

    -- ("behind the one who does NOT have hate") the SAM has hate, the tank does not: SATA from directly behind the tank (as seen
    -- from the foe), so the Trick Attack hit's enmity goes to the tank. behind_tank_sata walks her there.
    -- (save Sneak Attack for weapon skills) Trick Attack alone: no weapon skill follows here (the tank does not hold the foe), so Sneak Attack would go on a plain hit.
    { id = 'sata_tank', label = 'Guard: hate back to the tank: the SAM has hate, the tank does not; Trick Attack from directly behind the tank',
      on = true, minLevel = TA_LEVEL, group = 'guard',
      target = { rule = 'self' },
      when = { SAM_HAS_HATE[1], SAM_HAS_HATE[2], SAM_HAS_HATE[3], SAM_HAS_HATE[4], TA_NOT_UP, TA_READY,
               { cond = 'is_behind', args = { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 } } },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },

    -- the opening Trick Attack, alone, from directly behind the tank at the start of the fight (lineup walks her there)
    { id = 'ta_open', label = 'Guard: opening Trick Attack alone from directly behind the tank at the start of the fight (its hate goes to the tank)',
      on = true, minLevel = TA_LEVEL, keys = { window = 10 }, group = 'guard',
      target = { rule = 'self' },
      when = { TA_OPENING, TANK_IN[1], TANK_IN[2], TANK_SWUNG, TANK_HOLDS, TA_NOT_UP, TA_READY,
               { cond = 'is_behind', args = { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 50 } } },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },

    -- positioning: stand rows. They come after the ability rows: the ability fires as soon as she is in place, these walk her there.
    -- the SATA-for-the-SAM line stands her BEHIND THE FOE, not behind the SAM. The row's own comment above
    -- (sata_sam_sneak) says "Sneak Attack needs her behind the foe" (the retail rule, battleutils.cpp), and
    -- docs/submission/03-job-rows.md L130 says the same ("SATA for the SAM lines her up behind the foe").
    -- The old anchor was the SAM, so the axis stand put her on the line from the FOE through the SAM: the SAM stands at the foe's rear RIGHT
    -- (135 degrees, behind_foe_sam), so she landed on that diagonal, exactly ON the edge of the "behind the foe" cone
    -- (is_behind of the foe with the default 90 degree cone needs MORE than 135 degrees) and sata_sam_sneak / sata_sam_trick could never fire.
    -- The foe's rear axis (180 degrees) is the spot the retail rule and the original Squads thief row want ("the foe's REAR spot", 2.0 yalms).
    { id = 'lineup_sata', label = 'Guard: line up behind the foe when the SAM is about to weapon skill (for SATA)',
      on = true, minLevel = 15, keys = { ptp = 800 }, group = 'guard',
      target = { rule = 'foe' },
      when = { SAM_READY, TANK_IN[1], TA_NOT_UP, TA_CLOSE_NOT,
               { cond = 'has_status', args = { effect = 'SNEAK_ATTACK' }, neg = true }, { cond = 'ability_ready', args = { ability = 'SNEAK_ATTACK' } } },
      action = { type = 'stand', args = { anchor = 'foe', angle = 180, yalms = 3, facing = 'toward_target', front = 'tank', tolerance = 14, reach = 3.5, arrive = 1.0, axis = true, sep = 1.4 } } },

    { id = 'ta_close_line', label = 'Guard: closing is next, get directly behind the tank for Trick Attack (THF 60+)',
      on = true, minLevel = 60, group = 'guard',
      target = { rule = 'ally_tank' },
      when = { TA_CLOSE, TANK_IN[1], TANK_IN[2] },
      action = { type = 'stand', args = { anchor = 'tank', angle = 180, yalms = 1.5, facing = 'from_foe', tolerance = 20, reach = 3.5, arrive = 1.0, axis = true } } },

    { id = 'behind_tank_sata', label = 'Guard: stand directly behind the tank for SATA when the SAM has hate (the tank does not)',
      on = true, minLevel = TA_LEVEL, group = 'guard',
      target = { rule = 'ally_tank' },
      -- (live 12/09) not with a weapon skill ready: she stays at the foe's rear to close the chain
      when = { SAM_HAS_HATE[1], SAM_HAS_HATE[2], SAM_HAS_HATE[3], SAM_HAS_HATE[4], TA_NOT_UP, TA_READY, { cond = 'tp_at_least', args = { n = 1000 }, neg = true } },
      action = { type = 'stand', args = { anchor = 'tank', angle = 180, yalms = 1.5, facing = 'from_foe', tolerance = 20, reach = 3.5, arrive = 1.0, axis = true } } },

    { id = 'ta_hold', label = 'Guard: opening, Trick Attack is up, stay directly behind the tank until the hit lands (at most 10 s into the fight)',
      on = true, minLevel = TA_LEVEL, keys = { window = 10 }, group = 'guard',
      target = { rule = 'ally_tank' },
      when = { TA_OPENING, TANK_IN[1], TANK_IN[2], TA_UP },
      action = { type = 'stand', args = { anchor = 'tank', angle = 180, yalms = 1.5, facing = 'from_foe', tolerance = 20, reach = 3.5, arrive = 1.0, axis = true } } },

    { id = 'lineup', label = 'Guard: opening, get directly behind the tank for the first Trick Attack of the fight (at most 10 s into the fight)',
      on = true, minLevel = TA_LEVEL, keys = { window = 10 }, group = 'guard',
      target = { rule = 'ally_tank' },
      when = { TA_OPENING, TANK_IN[1], TANK_IN[2], TA_NOT_UP, TA_READY },
      action = { type = 'stand', args = { anchor = 'tank', angle = 180, yalms = 1.5, facing = 'from_foe', tolerance = 20, reach = 3.5, arrive = 1.0, axis = true } } },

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

-- THF-5: pull stays in NO tier. The separate proof kit is opt-in and not a playable row or a reason to raise readiness.
-- the tiers: ids, in order (the data keys stay Beginner / Intermediate / Advanced; the UI shows Starter / Standard / Full). The new sets of
-- docs/GAMBIT_CONDENSE_PROPOSAL.md, with the hidden guard rows (group = 'guard') placed where their ability or walk belongs: the abilities first,
-- the walks after them, the weapon skill last.
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'flee_low', 'wait_sam', 'assist_engage', 'lineup_sa', 'eat_food', 'eat_food_camp', 'sc_close', 'close_chain', 'ws' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'flee_low', 'waltz', 'wait_sam', 'prepull_utsusemi', 'pull_flee', 'pull_prime_ta', 'trick_attack', 'pull_return', 'assist_engage',
                     'eat_food', 'eat_food_camp', 'ta_close', 'sc_sata', 'sata_sam_trick', 'sc_close', 'close_chain', 'ws_sata_sneak', 'ws_sata_trick', 'sata_tank',
                     'sata_sam_sneak', 'ta_open', 'sneak_attack', 'ta_close_line', 'behind_tank_sata', 'ta_hold', 'lineup', 'lineup_sata', 'lineup_sa', 'ws' },
    Advanced = { 'ko_hold', 'ko_back_off', 'perfect_dodge', 'flee_low', 'hide', 'waltz', 'wait_sam', 'prepull_utsusemi', 'pull_flee', 'pull_prime_ta', 'trick_attack',
                 'pull_return', 'assist_engage', 'eat_food', 'eat_food_camp', 'ta_close', 'sc_sata', 'sata_sam_trick', 'sc_close', 'close_chain', 'ws_sata_sneak',
                 'ws_sata_trick', 'sata_tank', 'sata_sam_sneak', 'ta_open', 'sneak_attack', 'ta_close_line', 'behind_tank_sata', 'ta_hold', 'lineup', 'lineup_sata', 'lineup_sa',
                 'ws' },
}

-- the area weapon skill switch: the first line of every tier, ON by default (core/server/gown_ws_data.lua lists the area ones).
-- The proposal moves it into a checkbox of the Weapon skill action: until the engine has it, it stays a hidden guard row (gambits_own.lua reads it).
ROWS[#ROWS + 1] = { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills (Cyclone, Circle Blade, Shockwave ...)', on = true, minLevel = 1, ooc = 'both',
    target = { rule = 'self' }, when = {}, action = { type = 'ws_no_aoe', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 1, 'ws_no_aoe') end
ROWS[#ROWS + 1] = { id = 'sc_partner', label = 'Self: always > Skillchain with the party', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Skillchain with the party', help = { 'Weapon skills are picked and timed to chain with the party.', 'Follows the chain on the foe; off = she picks and times her own.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Skillchain with the party',
    helpLeft = 'Weapon skills are picked and timed to chain with the party.', helpRight = 'Follows the chain on the foe; off = she picks and times her own.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 2, 'sc_partner') end
ROWS[#ROWS + 1] = { id = 'sc_aim', label = 'Self: always > Aim the skillchain at Fragmentation', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Aim the skillchain at Fragmentation', help = { 'Tachi: Hobaku (Samurai) opens, Shadowstitch (Thief) closes: Fragmentation.', 'Both need this line; off = the strongest chain they share.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Aim the skillchain at Fragmentation',
    helpLeft = 'Tachi: Hobaku (Samurai) opens, Shadowstitch (Thief) closes: Fragmentation.', helpRight = 'Both need this line; off = the strongest chain they share.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = { aim = 'fragmentation' } } }
for _, ids in pairs(TIERS) do table.insert(ids, 3, 'sc_aim') end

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
    { id = 'perfect_dodge', label = 'Self: HP < 30% > Perfect Dodge', minLevel = 1, cat = 'buff', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'PERFECT_DODGE' } } },
    { id = 'flee_low', label = 'Self: HP < 30% > Flee', minLevel = 25, cat = 'buff', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'FLEE' } } },
    { id = 'hide', label = 'Self: HP < 50% > Hide', minLevel = 45, cat = 'buff', keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'holds_hate', args = { who = 'self' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'HIDE' } } },
    { id = 'waltz', label = 'Self: HP < 50% > Curing Waltz', minLevel = 15, cat = 'heal', keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'use_ability', args = { ability = 'CURING_WALTZ' } } },
    { id = 'utsusemi_sub', label = 'Self: lacks Shadows > Utsusemi', minLevel = 12, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'no_shadows' } },
      action = { type = 'cast_family', args = { family = 'UTSUSEMI' } } },
    { id = 'close_chain', label = 'Foe: party leader\'s target: skillchain open > Weapon skill', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'SHARK_BITE', 225 }, { 'DANCING_EDGE', 200 }, { 'VIPER_BITE', 100 }, { 'GUST_SLASH', 40 }, { 'WASP_STING', 5 } } } } },
    { id = 'sneak_attack', label = 'Self: TP >= 1000 > Sneak Attack', on = false, minLevel = 15, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, { cond = 'missing_status', args = { effect = 'SNEAK_ATTACK' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SNEAK_ATTACK' } } },
    { id = 'trick_attack', label = 'Self: TP >= 1000 > Trick Attack', on = false, minLevel = TA_LEVEL, cat = 'hate',
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, { cond = 'missing_status', args = { effect = 'TRICK_ATTACK' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'TRICK_ATTACK' } } },
    { id = 'ws', label = 'Foe: party leader\'s target: TP >= 1000 > Weapon skill (best)', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'SHARK_BITE', 225 }, { 'DANCING_EDGE', 200 }, { 'VIPER_BITE', 100 }, { 'GUST_SLASH', 40 }, { 'WASP_STING', 5 } } } } },
    { id = 'steal', label = 'Foe: party leader\'s target: in combat > Steal', on = false, minLevel = 5, cat = 'other',
      target = { rule = 'foe' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'STEAL' } } },
}

local PC_TIERS = {
    Beginner = { 'ws_no_aoe', 'flee_low', 'close_chain', 'ws' },
    Intermediate = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'perfect_dodge', 'flee_low', 'waltz', 'utsusemi_sub', 'close_chain', 'sneak_attack', 'trick_attack', 'ws' },
    Advanced = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'perfect_dodge', 'flee_low', 'hide', 'waltz', 'utsusemi_sub', 'close_chain', 'sneak_attack', 'trick_attack', 'ws', 'steal' },
}
-- PC-ROWS-END

return { taLevel = TA_LEVEL, rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
