-----------------------------------
-- Gambits Revamped: the Samurai as DATA. Every row is a gambit line: Target + Conditions + Action from the fixed vocabulary (gown_rows.lua; the ids
-- it does not have yet are stood in for by gown_jobs/SAM.lua, see the list there). gown_jobs/SAM.lua builds the tier tables from this file.
-- Row ids, order, defaults and keys are the U2 Samurai rows (gown_jobs/SAM.lua before this change) where the behavior is unchanged. Where it changed
-- on purpose the label says so:
--   * Third Eye only while hate is on the SAM (hate level A), never on a timer or at the start of a fight
--   * a weapon skill (ws_close, ws_first, ws_chain, ws_alone) only after the tank holds the foe (hate_stable): a damage dealer never opens with one
--   * the TP 3000 dump of ws_chain is gone: the follow-up is reserved for the partner (new row ws_alone covers "no partner in the party")
--   * Sneak Attack / Trick Attack only when the weapon skill would pass the same hate gate
--   * new OFF rows from the catalog preset: behind_tank_sam (stand), sekkanoki, warcry_sub
--   * (2026-11-22) behind_foe_sam: his home is the foe's rear right in weapon reach (he stood at the flank); eat_food: food when a fight starts
-- (2026-11-22, new sets) the NEW language: each row shows ONE target and at most ONE condition (the first entry of `when` without `hidden`); every other
--   entry of `when` carries hidden = true: a guard the proposal moves into the action (docs/GAMBIT_CONDENSE_PROPOSAL.md). The engine core is not changed
--   here, so the hidden entries still run and the behavior is the same; the merge step drops them when the action carries the test itself.
--   `label` is the short help wording (tools/condense/data_short.py). Rows with group = 'guard' are merged rows the UI hides (their lines still run).
-- target = who the action is about: self | foe | ally_tank.  when = every condition must hold, top to bottom (neg = true flips one).
-- the player's order, like real gambits: top to bottom, the first row that acts ends the tick.
-----------------------------------
local LADDER = {   -- great katana weapon skills by skill level, best first (data/weapon_skills.yaml). Left out on purpose: TACHI_HOBAKU (stun utility,
               -- weak opener) and TACHI_KASHA (quest unlock, cannot be checked from Lua)
    { 'TACHI_GEKKO', 225 }, { 'TACHI_YUKIKAZE', 200 }, { 'TACHI_KOKI', 175 }, { 'TACHI_JINPU', 150 },
    { 'TACHI_KAGERO', 100 }, { 'TACHI_GOTEN', 70 }, { 'TACHI_ENPI', 5 },
}

-- the tank holds the foe at hate level A and has for `wait` seconds (the DD weapon skill gate, a hate condition on every weapon skill line).
-- (round 8b) the holder must be the TANK role (PLD, NIN, WAR, DRK mate or the human playing one; with no tank the human is the designated holder) and
-- its lead over the next member at least 10 percent of its CE+VE (the stable margin)
local function tankHolds() return { hidden = true, cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 } } end
-- (live 12/14) the weapon skill rows: the same wait, only while the tank is run (a mate, or the human with Automate ON; switch `hold tank_run`)
local function wsTankHolds() local c = tankHolds() c.args.run_only = true return c end
local function ws(chain) return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'GREAT_KATANA', ladder = LADDER, chain = chain } } end
local function hid(c) c.hidden = true return c end   -- a guard the UI does not show (the action carries it in the new language)
local function ja(name) return { type = 'use_ability', args = { ability = name } } end

local ROWS = {
    -- food (eaten when a fight starts, not at spawn): eat when a fight (or the camp) has
    -- started and her food has worn off (the FOOD effect is gone AND the last meal's own duration has run out). Never at spawn, load, recall or idle.
    -- Split in two lines (new sets): one for the fight, one for the camp.
    { id = 'eat_food_fight', label = 'Eat food when a fight starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, hid({ cond = 'food_worn_off' }) },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Eat food when the camp starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, hid({ cond = 'food_worn_off' }) },
      action = { type = 'eat_food' } },

    -- (owned, he never swung) the assist: engage the foe the tank is fighting once the tank holds it (level A, stable): never
    -- before the pull is in, a damage dealer never opens. Once engaged the row passes nothing and the lines below run; engaged, he walks into weapon reach.
    -- New sets: "Foe: targeting an ally" is the target, no condition; the in-combat test and the 3 s hate settle are hidden guards.
    { id = 'assist_engage', label = 'Engage the foe the tank is fighting, once it holds it.', minLevel = 1,
      keys = { wait = 3 },
      target = { rule = 'foe_of_tank' },
      when = { hid({ cond = 'in_combat', args = { foe = true } }), hid({ cond = 'tank_engaged' }),
               hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, latch = true } }) },
      action = { type = 'engage' } },

    -- MERGED into assist_engage in the new sets (the first Engage line covers it). The engine core is not changed here, so the line still runs
    -- (later in the same fight the foe is on one of us: engage again); the UI hides it (group = 'guard').
    { id = 'assist_engage_fight', label = 'Merged: the Engage line fires again later in the fight.', group = 'guard', minLevel = 1,
      target = { rule = 'foe_of_tank' },
      when = { hid({ cond = 'opening_over' }), hid({ cond = 'in_combat', args = { foe = true } }) },
      action = { type = 'engage' } },

    -- hate is on me: Third Eye. Never while the tank holds the foe. No shadows up (Third Eye's own check only runs for players).
    -- LATE row: it still runs when the row above it only waited. The engage row (assist_engage) stops acting once she is engaged, so it WAITS
    -- from the second second of the fight, and a waiting row makes the engine skip the job rows below it for that tick: without `late` this row
    -- would never fire once the tank holds the foe, which is the finding. The condition is unchanged, so the row still fires only
    -- with hate level A on the SAM.
    { id = 'third_eye', label = 'Use Third Eye while the foe is on you.', minLevel = 15, late = true,
      target = { rule = 'self' },
      when = { { cond = 'hate_level', args = { who = 'self', level = 'A' } },
               hid({ cond = 'has_status', args = { effect = 'THIRD_EYE' }, neg = true }),
               hid({ cond = 'has_status', args = { effect = 'COPY_IMAGE' }, neg = true }),
               hid({ cond = 'has_status', args = { effect = 'BLINK' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'THIRD_EYE' } }) },
      action = ja('THIRD_EYE') },

    -- setup, not offense: once per foe, in the first `window` seconds of the fight
    -- (audit item, SAM-1 decided (a)) whenever TP is under 1000 and Meditate is ready, once she is in the fight (engaged): no once-per-fight window
    { id = 'meditate_open', label = 'Meditate whenever TP is under 1000 and it is ready.', minLevel = 30, keys = { window = 15 },
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' },
               hid({ cond = 'self_engaged' }),
               hid({ cond = 'tp_at_least', args = { n = 1000 }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'MEDITATE' } }) },
      action = ja('MEDITATE') },

    -- text fixed: the row fires in any fight (the old window sentence said an extra foe; it never meant that). Behavior unchanged.
    { id = 'hasso', label = 'Keep Hasso up in a fight, unless Seigan is up.', minLevel = 25,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' },
               hid({ cond = 'has_status', args = { effect = 'HASSO' }, neg = true }),
               hid({ cond = 'has_status', args = { effect = 'SEIGAN' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'HASSO' } }) },
      action = ja('HASSO') },

    -- LATE row, the same as third_eye: it reacts to the hate on the SAM, so it must still run when the engage row above it only waited.
    { id = 'seigan', label = 'Use Seigan when the foe is on you; it replaces Hasso.', on = false, minLevel = 35, late = true,
      target = { rule = 'self' },
      when = { { cond = 'hate_level', args = { who = 'self', level = 'A' } },
               hid({ cond = 'has_status', args = { effect = 'SEIGAN' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'SEIGAN' } }) },
      action = ja('SEIGAN') },

    -- (abilities that only help against one family fire only against it) Warding Circle only helps against demons
    { id = 'warding_circle', label = 'Use Warding Circle when the foe is a Demon; off by default.', on = false, minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_is_demon' },
               hid({ cond = 'has_status', args = { effect = 'WARDING_CIRCLE' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'WARDING_CIRCLE' } }) },
      action = ja('WARDING_CIRCLE') },

    -- ("SAM is still positioned to the side") his HOME: the foe's rear inside weapon reach, like the other damage dealers, once
    -- the tank holds the foe in front. rear_right (135 degrees from the foe's facing toward its target) so he never stacks on the Thief (rear_left);
    -- never the front cone or the flank. The stand primitive keeps the spot (picked once, kept while the foe and the tank move under 3 yalms).
    -- New sets: "Foe: targeting an ally" is the target, no condition; the tank tests are hidden guards.
    -- (2026-11-27,: not in weapon reach for 32 of 100 s) the AXIS stand the Thief's lineup_sa proved: one line through the foe's centre at the rear right,
    -- only forward and back along it, every spot clamped inside weapon reach, so she stays inside reach whatever the foe does (the old sticky bearing let the
    -- spot drift out of reach while the foe or the tank moved). The side (rear right) is unchanged.
    -- (live 12/14) tank_gap: on a foe with no body (a training dummy) his spot 1.5 out was 2.5 yalms from the tank; it stays at least this far from the tank,
    -- pushed out along his line, never past weapon reach (R.axisStand)
    { id = 'behind_foe_sam', label = 'Stand at the foe\'s rear right while the tank holds it.', on = true, minLevel = 1, keys = { tank_gap = 3 },
      target = { rule = 'foe' },
      when = { hid({ cond = 'foe_held' }) },
      -- (positioning, the owner's live test: he stood a bit to the right) straight behind the foe on the line OPPOSITE THE TANK (front = 'tank'), 1.5 yalms from its centre; the Thief stands 3 yalms
      -- out on the same line (behind him), so sep is 1.4 for the pair
      action = { type = 'stand', args = { anchor = 'foe', angle = 180, yalms = 1.5, facing = 'toward_target', front = 'tank', tolerance = 14, reach = 3, arrive = 1.0, axis = true, sep = 1.4 } } },

    -- /THF: stand behind the tank (catalog row, OFF; the position Trick Attack needs)
    { id = 'behind_tank_sam', label = 'Stand behind the tank when TP is ready (THF sub).', on = false, minLevel = 30, sub = 'THF', keys = { tp = 1000 },
      target = { rule = 'ally_tank' },
      when = { { cond = 'tp_at_least', args = { key = 'tp', default = 1000 } } },
      action = { type = 'stand', args = { anchor = 'tank', angle = 180, yalms = 2.5, facing = 'from_foe', reach = 3 } } },

    -- /THF: Sneak Attack / Trick Attack right before my weapon skill, only when the tank is in front (and the weapon skill would pass the hate gate)
    -- New sets: Self, TP >= 1000 (ws_about_to_fire already needs 1000 TP, so the shown test adds nothing); the walk, the tank checks and the ready test are hidden guards.
    -- the "behind the foe" test of sneak_sub gets a 100 degree cone: his own home row (behind_foe_sam) puts him at the foe's rear RIGHT,
    -- exactly 135 degrees off its facing, and the default 90 degree cone of is_behind excludes its own edge (it needs MORE than 135.0 degrees,
    -- tests/engine/test_stand.py pins that 135 is not behind). The retail rear arc of a Sneak Attack is 135 to 225 degrees, so the corner
    -- he stands in IS behind the foe; the cone was narrower than the spot the row itself picks (docs/research/jobs/SAM.md L43 says the same:
    -- "he stands rear right 135 degrees in our row but SA needs a behind cone"). 100 degrees admits the corner and still keeps the foe's
    -- front 100 degree arc out.
    { id = 'sneak_sub', label = 'Sneak Attack from behind the foe just before a weapon skill (THF sub).', minLevel = 30, sub = 'THF', keys = { wait = 3 },
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } },
               hid({ cond = 'ws_about_to_fire' }), tankHolds(),
               hid({ cond = 'foe_on', args = { who = 'tank' } }),
               hid({ cond = 'is_in_front', args = { who = 'tank', of = 'foe' } }),
               hid({ cond = 'is_behind', args = { who = 'self', of = 'foe', tolerance = 100 } }),
               hid({ cond = 'has_status', args = { effect = 'SNEAK_ATTACK' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'SNEAK_ATTACK' } }) },
      action = ja('SNEAK_ATTACK') },

    { id = 'trick_sub', label = 'Trick Attack from behind the tank just before a weapon skill (THF sub).', minLevel = 60, sub = 'THF', keys = { wait = 3 },
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } },
               hid({ cond = 'ws_about_to_fire' }), tankHolds(),
               hid({ cond = 'foe_on', args = { who = 'tank' } }),
               hid({ cond = 'is_in_front', args = { who = 'tank', of = 'foe' } }),
               hid({ cond = 'is_behind', args = { who = 'self', of = 'tank', facing = 'from_foe', tolerance = 52 } }),
               hid({ cond = 'has_status', args = { effect = 'TRICK_ATTACK' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'TRICK_ATTACK' } }) },
      action = ja('TRICK_ATTACK') },

    -- weapon skills ---------------------------------------------------------------------------------
    -- close a chain another damage dealer opened (the window is 2 to 8 s after their weapon skill), once the tank holds the foe.
    -- New sets: the condition is "Skillchain open". The core has no `skillchain_open` condition yet (feat/new-conditions is not merged), so the
    -- shown condition is the existing chain_window (2 to 8 s) that the new one will replace; the TP, opener and hate tests are hidden guards.
    { id = 'ws_close', label = 'Weapon skill only to close a chain another damage dealer opened.', keys = { wait = 3 },
      -- move first: stand within weapon reach of the foe, then the weapon skill (one unit; the action waits until she is there)
      pos = { spot = 'reach_of_target', reach = 3, timeout = 8 },
      target = { rule = 'foe' },
      when = { { cond = 'chain_window', args = { min_age = 4, max_age = 8 } },
               hid({ cond = 'tp_at_least', args = { n = 1000 } }),
               hid({ cond = 'chain_opened_by', args = { who = 'other' } }),
               wsTankHolds() },
      action = ws('close') },

    -- the first weapon skill of the fight: the designated opener only, after the tank holds the foe (never before: damage dealers do not open)
    { id = 'ws_first', label = 'Weapon skill at 1000 TP once the tank holds the foe.', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } },
               hid({ cond = 'is_designated_opener' }),
               hid({ cond = 'ws_done_on_foe', neg = true }), hid({ cond = 'partner_can_close' }),
               wsTankHolds() },
      action = ws('open') },

    -- MERGED into the single Weapon skill line in the new sets (the action holds the TP for a partner). The engine core is not changed here, so the
    -- line still runs; the UI hides it (group = 'guard').
    { id = 'ws_chain', label = 'Merged: the one Weapon skill line holds TP for a partner.', group = 'guard', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { hid({ cond = 'tp_at_least', args = { n = 1000 } }),
               hid({ cond = 'is_designated_opener' }),
               hid({ cond = 'chain_window', args = { max_age = 8 }, neg = true }),
               hid({ cond = 'partner_tp_at_least', args = { n = 1000 } }),
               wsTankHolds() },
      action = ws('open') },

    -- MERGED into the single Weapon skill line (no partner near: weapon skill at 1000 TP). Hidden guard row, same reason as ws_chain.
    { id = 'ws_alone', label = 'Merged: with no partner, the Weapon skill line fires at 1000 TP.', group = 'guard', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { hid({ cond = 'tp_at_least', args = { n = 1000 } }),
               hid({ cond = 'is_designated_opener' }),
               hid({ cond = 'chain_window', args = { max_age = 8 }, neg = true }),
               hid({ cond = 'partners_at_most', args = { n = 0 } }),
               wsTankHolds() },
      action = ws('open') },

    -- held back ---------------------------------------------------------------------------------------
    -- text fixed: fires in any fight when Meikyo Shisui is ready. OFF, behavior unchanged.
    { id = 'meikyo', label = 'Use Meikyo Shisui in a fight; off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, hid({ cond = 'ability_ready', args = { ability = 'MEIKYO_SHISUI' } }) },
      action = ja('MEIKYO_SHISUI') },

    -- WotG content, not loaded on the test server (catalog row, OFF)
    { id = 'sekkanoki', label = 'Use Sekkanoki just before a weapon skill; off by default.', on = false, minLevel = 40, keys = { wait = 3 },
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1500 } }, hid({ cond = 'ws_about_to_fire' }), tankHolds(),      -- (SAM-4 decided (a)) at 1500 TP when switched on
               hid({ cond = 'ability_ready', args = { ability = 'SEKKANOKI' } }) },
      action = ja('SEKKANOKI') },

    -- text fixed: fires in any fight when Berserk is ready (WAR sub). OFF, behavior unchanged.
    { id = 'berserk_sub', label = 'Use Berserk in a fight (WAR sub); off by default.', on = false, minLevel = 30, sub = 'WAR',
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, hid({ cond = 'has_status', args = { effect = 'BERSERK' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'BERSERK' } }) },
      action = ja('BERSERK') },

    { id = 'warcry_sub', label = 'Use Warcry in a fight (WAR sub); off by default.', on = false, minLevel = 70, sub = 'WAR',
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, hid({ cond = 'has_status', args = { effect = 'WARCRY' }, neg = true }),
               hid({ cond = 'ability_ready', args = { ability = 'WARCRY' } }) },
      action = ja('WARCRY') },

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

-- the tiers (new sets; the keys stay Beginner / Intermediate / Advanced, the UI shows Starter / Standard / Full). Visible gambits: Starter 9, Standard 13,
-- Full 17 (docs/GAMBIT_CONDENSE_PROPOSAL.md, New Sets). The three merged rows (assist_engage_fight, ws_chain, ws_alone, group = 'guard') keep their place
-- in the order (right after the line they merge into) but the UI hides them; the engine still runs them.
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'third_eye', 'meditate_open', 'hasso', 'behind_foe_sam',
                 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'third_eye', 'meditate_open', 'hasso', 'behind_foe_sam',
                     'behind_tank_sam', 'sneak_sub', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone', 'sekkanoki', 'berserk_sub' },
    Advanced = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'third_eye', 'meditate_open', 'hasso', 'seigan', 'warding_circle', 'behind_foe_sam',
                 'behind_tank_sam', 'sneak_sub', 'trick_sub', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone', 'meikyo', 'sekkanoki', 'berserk_sub', 'warcry_sub' },
}

-- the area weapon skill switch: the first line of every tier, ON by default (core/server/gown_ws_data.lua lists the area ones)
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
    { id = 'third_eye', label = 'Self: hate on me > Third Eye', minLevel = 15, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'missing_status', args = { effect = 'THIRD_EYE' }, guard = true }, { cond = 'no_shadows' } },
      action = { type = 'use_ability', args = { ability = 'THIRD_EYE' } } },
    { id = 'hasso', label = 'Self: lacks Hasso > Hasso', minLevel = 25, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'HASSO' } }, { cond = 'missing_status', args = { effect = 'SEIGAN' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'HASSO' } } },
    { id = 'seigan', label = 'Self: hate on me > Seigan', on = false, minLevel = 35, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, { cond = 'missing_status', args = { effect = 'SEIGAN' }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'SEIGAN' } } },
    { id = 'warding_circle', label = 'Foe: is Demon > Warding Circle', on = false, minLevel = 5, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'foe_is_demon' }, { cond = 'in_combat', args = { foe = true } }, { cond = 'missing_status', args = { effect = 'WARDING_CIRCLE' } } },
      action = { type = 'use_ability', args = { ability = 'WARDING_CIRCLE' } } },
    { id = 'meditate', label = 'Self: TP < 1000 > Meditate', minLevel = 30, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'self_tp_under_1000' } },
      action = { type = 'use_ability', args = { ability = 'MEDITATE' } } },
    { id = 'sekkanoki', label = 'Self: TP >= 1500 > Sekkanoki', on = false, minLevel = 40, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1500 } } },
      action = { type = 'use_ability', args = { ability = 'SEKKANOKI' } } },
    { id = 'meikyo', label = 'Self: TP < 1000 > Meikyo Shisui', on = false, minLevel = 1, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'self_tp_under_1000' } },
      action = { type = 'use_ability', args = { ability = 'MEIKYO_SHISUI' } } },
    { id = 'berserk_sub', label = 'Self: lacks Berserk > Berserk', on = false, minLevel = 30, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'BERSERK' } } },
      action = { type = 'use_ability', args = { ability = 'BERSERK' } } },
    { id = 'warcry_sub', label = 'Self: lacks Warcry > Warcry', on = false, minLevel = 70, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'WARCRY' } } },
      action = { type = 'use_ability', args = { ability = 'WARCRY' } } },
    { id = 'ws_close', label = 'Foe: party leader\'s target: skillchain open > Weapon skill', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' }, { cond = 'tp_at_least', args = { n = 1000 }, guard = true } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'TACHI_GEKKO', 225 }, { 'TACHI_YUKIKAZE', 200 }, { 'TACHI_KOKI', 175 }, { 'TACHI_JINPU', 150 }, { 'TACHI_KAGERO', 100 }, { 'TACHI_GOTEN', 70 }, { 'TACHI_ENPI', 5 } } } } },
    { id = 'ws_first', label = 'Foe: party leader\'s target: TP >= 1000 > Weapon skill (best)', minLevel = 1, cat = 'ws',
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = { type = 'weapon_skill', args = { ws = 'BEST', ladder = { { 'TACHI_GEKKO', 225 }, { 'TACHI_YUKIKAZE', 200 }, { 'TACHI_KOKI', 175 }, { 'TACHI_JINPU', 150 }, { 'TACHI_KAGERO', 100 }, { 'TACHI_GOTEN', 70 }, { 'TACHI_ENPI', 5 } } } } },
}

local PC_TIERS = {
    Beginner = { 'ws_no_aoe', 'third_eye', 'hasso', 'meditate', 'ws_close', 'ws_first' },
    Intermediate = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'third_eye', 'hasso', 'meditate', 'sekkanoki', 'berserk_sub', 'ws_close', 'ws_first' },
    Advanced = { 'ws_no_aoe', 'use_hi_potion', 'use_echo_drops', 'use_antidote', 'third_eye', 'hasso', 'seigan', 'warding_circle', 'meditate', 'sekkanoki', 'meikyo', 'berserk_sub', 'warcry_sub', 'ws_close', 'ws_first' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
