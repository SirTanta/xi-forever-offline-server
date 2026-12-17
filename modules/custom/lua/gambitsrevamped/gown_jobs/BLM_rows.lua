-----------------------------------
-- Gambits Revamped: the Black Mage as DATA (gambit lines). Every row is Target + Conditions + Action from the vocabulary of gown_rows.lua plus the
-- BLM additions of BLM_vocab.lua (the catalog ids Core does not have yet). gown_jobs/BLM.lua builds the tier tables from this file through the
-- interpreter. Nothing here is code: to add a Black Mage row, add a table to ROWS and its id to the tiers that should run it.
--   target = { rule, args } who the action is about; when = every condition must hold (neg = true flips one); action = { type, args }.
-- Row ids, order and setting names are the U1/U2 BLM rows where a row existed (convert, rescue_raise, rescue_cure, rescue_hold, manafont,
-- protectra_sub, shellra_sub, aspir, burst, nuke, sleep_add, dot_bio, dia_sub; move_healer became the shared backline_line); the others carry the catalog ids (presets/catalog-text/BLM_<Tier>.gambit.txt).
--
-- the player's rules for this job (MASTER_REQUIREMENTS, catalog corrections, job answers):
--   * hate: the shared lines wait_for_tank and back_off (every non-tank, run before these rows) hold what pulls hate. These rows add the hate level
--     of the tank (hate_stable: level A for 3 s, hate_margin) and, for a heavy action, the predicted level after it (hateAfter, inside the action:
--     a lower tier or a wait while she is gaining hate, back up when the tank recovers)
--   * steady nukes are paced by foe level and caster MP; a burst needs the formed chain and a matching spell that fits its remaining time
--   * Convert only with the ability unlocked, low MP and a safe lull. Raise out of combat only, healer first. Two KO'd: stop routine damage, heal survivors
--   * nothing is automatic: Dia, Bio, Stoneskin, Phalanx, Sleep, Bind, Stun and Elemental Seal are lines that ship OFF (a Dia or Bio line also
--     stays off when switched on: the hard rule no_dia_bio, see docs/GAMBIT_VOCABULARY_ADDITIONS.md)
--   * positioning is stand: beside the WHM while fighting. Camping stays in Squads: START hands the lines below to Gambits (camp_started); the pull
--     line is OFF and only acts for the member the Squads Puller dropdown names (i_am_puller)
-- NEW LANGUAGE (docs/GAMBIT_CONDENSE_PROPOSAL.md): a row's label is the new short wording "Target: condition > action". The FIRST entry of a row's
-- `when` is the one condition the player reads (left half = target + one condition, right half = action only). An entry marked guard = true is internal
-- state (hate steady, food worn off, camp and pull checks, thresholds the action will own): still evaluated so behavior is unchanged, hidden in the UI.
-- A row with group = 'guard' is hidden whole (none in BLM today).
-- The shared lines town_quiet, camp_hold, camp_wait and the hate lines are engine rows (every mate, rowsFor), so they are not repeated here.
-----------------------------------
-- TUNE (positioning): how far behind the FOE (past the damage dealers) the healer stands; the numbers are shared in gown_stand.lua (the buff, Protectra and Shellra range is 20)
-- (WHM and BLM on the SAME side, next to each other; slot 0 WHM, slot 1 BLM).
-- (in-game test) the BLM stands 2.0 yalms farther out than the WHM: 14 behind the foe; the shared constant stays 12 for the WHM.
local ST = require('modules/custom/lua/gambitsrevamped/gown_stand')
local HEALER_SPOT = { angle = 'behind_dds', anchor = 'foe', yalms = ST.HEALER_BEHIND_FOE + 2.0, apart = ST.HEALER_APART, side = ST.HEALER_SIDE_OFF, sideSign = ST.HEALER_SIDE_SIGN }

local ROWS = {
    -- food (eaten when a fight starts, not at spawn): eat when a fight (or the camp) has
    -- started and her food has worn off (the FOOD effect is gone AND the last meal's own duration has run out). Never at spawn, load, recall or idle.
    { id = 'eat_food', label = 'Self: in combat > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Self: camp started > Eat food', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off', guard = true } },
      action = { type = 'eat_food' } },

    -- the pull: a Tier I nuke at the chosen pull target from range. OFF (a pull line is never automatic); acts only for the puller after START
    { id = 'pull_blm', label = 'Foe: nearest visible: I am the puller and a pull target is there > Nuke (Tier I)', on = false, minLevel = 1, ooc = true, pull = true,
      target = { rule = 'foe_pull_target' },
      when = { { cond = 'i_am_puller' }, { cond = 'camp_started', guard = true }, { cond = 'in_combat', neg = true, guard = true },
               { cond = 'pull_target_found' }, { cond = 'self_pulling', neg = true, guard = true } },
      action = { type = 'cast_family', args = { family = 'NUKE', cap = 1, hate = false } } },

    -- Raise: out of combat only, a KO'd player (a mate cannot be raised), healer first. A living WHM raises the others (target ally_ko)
    -- ( C1) Raise is WHM 25 (the sub level is half the main: main 50) and RDM 38 (main 76, above the cap): only a WHM sub can ever cast it, so the row says so
    { id = 'rescue_raise', label = 'Ally (any): status = KO > Raise', minLevel = 50, sub = 'WHM', ooc = true,
      keys = { retry = 30 },
      target = { rule = 'ally_ko' },
      when = { { cond = 'ally_down' }, { cond = 'in_combat', neg = true, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'RAISE', retry_key = 'retry', retry = 30 } } },

    -- two KO'd: heal the living ally in the worst shape (the smallest cure that covers it, up to Cure III), cures from the /RDM or /WHM sub
    { id = 'rescue_cure', label = 'Ally (any): HP < 70% and 2+ allies KO > Cure (best)', minLevel = 18, ooc = 'both', keys = { hp = 70 },
      target = { rule = 'ally_lowest_hp' },
      when = { { cond = 'hp_below', args = { key = 'hp', default = 70 } }, { cond = 'party_ko_2' } },
      action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 3 } } },

    -- two KO'd in a fight: stop routine damage (everything offensive waits; heals, buffs and Raise go on)
    { id = 'rescue_hold', label = 'Self: 2+ allies KO > Hold', minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'party_ko_2' } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'two KO\'d' } } },

    -- camp: after START, offense waits until the foe is near the camp spot (the puller is exempt). Squads keeps the spot and the START state
    { id = 'camp_wait_foe', label = 'Self: camp started > Hold (until Foe: near camp, 15 yalms)', minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'i_am_puller', neg = true, guard = true }, { cond = 'foe_near_camp_15', neg = true } },
      action = { type = 'hold', args = { scope = 'offense', reason = 'camp' } } },

    -- (Ballad) OFF by default: in a fight she keeps her caster spot beside the White Mage, so the Bard's Ballad reaches both; covering
    -- behind the tank walked her 16 yd from the healer. Switch it on to cover instead.
    -- (live 12/14) the foe on her: cover behind the tank. This row replaces the hidden engine rule that froze her where she stood ("stays where she is":
    -- the Black Mage had the dummy's hate for minutes with the tank out of cover reach). No cover spot: no goal, her backline row below keeps her spacing.
    -- Off: no cover and no freeze, the backline row alone. Keys: tank = how near the tank must be, cover = yalms past the tank, clear = how close to
    -- the foe her walk may pass. foe_on reads foe:getTarget() by id: a training dummy and a regular mob answer alike.
    { id = 'cover_tank', label = 'Foe: targeting me > Cover behind the tank', on = false, minLevel = 1, keys = { tank = 14, cover = 2.5, clear = 3 },
      line = 'Foe|Targeting me|Cover behind the tank',
      help = { 'The foe has turned on her.', 'Walks behind the tank, away from the foe; with no tank near, keeps her caster spot.' },
      target = { rule = 'foe' },
      when = { { cond = 'foe_on', args = { who = 'self' } }, { cond = 'camping', neg = true, guard = true } },
      action = { type = 'stand', args = { angle = 'cover', reach = 14, behind = 2.5, clear = 3 } } },

    -- positioning: the backline line (gown_stand.lua), left of the healer, side by side behind the tank; not while a camp is on (camping neg:
    -- Squads holds a camped mate)
    -- the line is the healer's line, so the row
    -- only stands on it while a WHM is in the party: party_has_job { job = 'WHM' } is a living MAIN-job WHM in her zone, not herself. With no
    -- WHM, or a KO'd or out-of-zone one,
    -- the row is silent and she keeps the stock NO_MOVE and nukes from where she stands. The healer set is WHM only (HEALER_JOBS = { 3 }).
    -- The depth is unchanged: 11 yalms behind the tank, as built (the row stays locked by until the mini PC run measures it).
    { id = 'backline_line', label = 'Ally: WHM in party and tank in combat > stand in the caster line', minLevel = 1,
      line = 'Ally|WHM in party and tank in combat|stand in the caster line',
      help = { 'Target the tank while in combat, with a WHM in the party.', 'Stands beside the healer, 14 yalms behind the foe, behind the damage dealers.' },
      target = { rule = 'ally_tank' },
      when = { { cond = 'party_has_job', args = { job = 'WHM' } }, { cond = 'in_combat' }, { cond = 'camping', neg = true, guard = true } },
      action = { type = 'stand', args = { angle = 'behind_dds', anchor = 'foe', yalms = HEALER_SPOT.yalms, apart = HEALER_SPOT.apart, side = HEALER_SPOT.side, sideSign = HEALER_SPOT.sideSign, slot = 1 } } },

    { id = 'manafont', label = 'Self: MP < 10% > Manafont', minLevel = 1, keys = { mp = 10 },
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { key = 'mp', default = 10, who = 'self' } }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true } },
      action = { type = 'use_ability', args = { ability = 'MANAFONT' } } },

    -- /WHM party buffs: the proposal row is unconditional ("Ally (any): lacks Protect > Protectra"). ( C1) The two hidden guards "no WHM in the party" and "foe
    -- above half HP" are gone: with a WHM in the party the row never fired, and a buff has no business waiting for the foe's HP. A WHM who casts first
    -- leaves nobody lacking the effect, so the two never cast the same one twice
    { id = 'protectra_sub', label = 'Ally (any): lacks Protect > Protectra', minLevel = 18, sub = 'WHM', ooc = 'both',
      target = { rule = 'party_area' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } }, { cond = 'in_party', guard = true }, { cond = 'camping_or_fight', guard = true },
               { cond = 'party_has_job', args = { job = 'WHM', within = 20 }, neg = true, guard = true } },      -- (BLM-4 decided (b)) only when no WHM mate is in reach or alive
      action = { type = 'cast_family', args = { family = 'PROTECTRA', pick = 'best_known', retry = 20 } } },

    { id = 'shellra_sub', label = 'Ally (any): lacks Shell > Shellra', minLevel = 34, sub = 'WHM', ooc = 'both',
      target = { rule = 'party_area' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } }, { cond = 'in_party', guard = true }, { cond = 'camping_or_fight', guard = true },
               { cond = 'party_has_job', args = { job = 'WHM', within = 20 }, neg = true, guard = true } },      -- (BLM-4 decided (b)) only when no WHM mate is in reach or alive
      action = { type = 'cast_family', args = { family = 'SHELLRA', pick = 'best_known', retry = 20 } } },

    -- Aspir drains the foe's MP: she never casts it on a foe that has none (a Dummy, a beast): the foe_has_mp guard asks for max and current
    -- MP above 0 (a drained foe has nothing left). The label says "Foe: MP < 30%": the MP under 30 percent is HERS (the MP she has to spend), not the foe's.
    -- `offensive = true`: Aspir is an offensive action, so it waits while the offense hold is on ("hold all nukes while she holds hate"). The
    -- min_gap 'spell' is the minimum gap between two casts, read from the spell table: the cast time plus the recast.
    { id = 'aspir', label = 'Foe: MP < 30% > Aspir', minLevel = 25, keys = { mp = 30 }, offensive = true,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'mp_below', args = { key = 'mp', default = 30, who = 'self' } }, { cond = 'foe_has_mp' },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'burst_pending', neg = true, guard = true } },      -- (QA F3) Aspir never takes the cast a chain is waiting for
      action = { type = 'cast_spell', args = { spell = 'ASPIR', min_gap = 'spell' } } },

    -- A real formed effect, not TP, the foe's HP, or a weapon-skill opening.
    { id = 'burst', label = 'Foe: formed chain, cast fits window > Magic Burst (matching element)', minLevel = 1, heavy = true, keys = { mp = 25 },
      line = 'Foe|A formed chain has time left|Magic Burst', help = { 'Use the chain on this foe, not HP or party TP.', 'Cast a matching element only if it can land before the window ends.' },
      target = { rule = 'foe_party_target' },
      -- (live 12/09) no "tank holds for 3 s" guard here: the closer's weapon skill takes the foe at the moment the chain forms, so that guard
      -- ate the whole window. The burst action still refuses when the foe is on her or the spell would pull it to her.
      when = { { cond = 'burst_open' }, { cond = 'self_mp_at_least', args = { key = 'mp', default = 25 } } },
      action = { type = 'burst', args = { element = 'chain' } } },

    { id = 'nuke', label = 'Foe: stable tank and MP at least 40% > Tier I nuke between skillchains', minLevel = 1, keys = { mp = 40, gap = 12 }, heavy = true,
      line = 'Foe|Tank holds and MP at least 40%|Nuke (Tier I)', help = { 'Tier I only between skillchains.', 'The bigger spells are kept for the Magic Burst.' },
      target = { rule = 'foe_party_target' },
      when = { { cond = 'self_mp_at_least', args = { key = 'mp', default = 40 } },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true },
               { cond = 'burst_pending', neg = true, guard = true } },      -- (12/08) no ordinary nuke while a chain is open or burstable
      -- between skillchains Tier I only; the bigger tiers belong to the burst row above. The nuke still waits for the tank to hold hate (BLM-2 (a))
      action = { type = 'cast_family', args = { family = 'NUKE', element = 'weakness', cap = 1, gap_key = 'gap', gap = 12, mark = 'GOWN_LAST_NUKE' } } },

    -- ( C1) nuke_safe ("never idle": a Tier I nuke while the tank was NOT stable) is gone. It is the opposite of the player's rule, "the BLM nukes after the tank
    -- holds hate" (the foe on the WHM, the SAM or herself: 7 to 9 nukes per conformance run, NEG_blm_hate and NEG_blm_holds, B7 of the report), and the proposal's
    -- New Sets do not carry it (docs/GAMBIT_CONDENSE_PROPOSAL.md: folded into the Nuke line, "the extra never-idle nuke is not in the New Sets"). xk_ready.lua keeps
    -- the id as a tombstone, so an old saved profile cannot bring the row back

    -- crowd control: every line ships OFF (none of these is the player's line; Sleep, Bind and Stun on a claimed or controlled foe are wrong, and they hold
    -- until a player switches them on)
    { id = 'sleep', label = 'Foe: targeting an ally: lacks Sleep and 2+ foes > Sleep', on = false, minLevel = 20,
      target = { rule = 'foe_extra_aggro', args = { lacking = { 'SLEEP_I', 'SLEEP_II', 'LULLABY' } } },
      when = { { cond = 'foe_count_2' }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'SLEEP', pick = 'best_known' } } },

    { id = 'bind', label = 'Foe: targeting an ally: lacks Bind and 2+ foes > Bind', on = false, minLevel = 25,
      target = { rule = 'foe_extra_aggro', args = { lacking = { 'BIND' } } },
      when = { { cond = 'foe_count_2' }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'BIND' } } },

    { id = 'sleepga', label = 'Foe: lacks Sleep and 3+ foes > Sleepga', on = false, minLevel = 31,
      target = { rule = 'foe_any' },
      when = { { cond = 'foe_count_3' }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true } },
      action = { type = 'cast_family', args = { family = 'SLEEPGA', pick = 'best_known' } } },

    { id = 'stun', label = 'Foe: readying a move > Stun', on = false, minLevel = 45,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'foe_readying' }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'STUN' } } },

    -- Optional crowd control, not a free-standing JA that can buff a nuke.
    { id = 'seal', label = 'Extra foe: awake and Sleep ready > Elemental Seal then Sleep', on = false, minLevel = 20,
      line = 'Extra foe|Awake and Sleep ready|Elemental Seal then Sleep', help = { 'Optional crowd control for an awake extra foe in range.', 'Reserve Elemental Seal for Sleep, not a burst.' },
      target = { rule = 'foe_extra_aggro', args = { lacking = { 'SLEEP_I', 'SLEEP_II', 'LULLABY' } } },
      when = { { cond = 'foe_count_2' }, { cond = 'hate_stable', args = { who = 'tank', level = 'A', seconds = 3 }, guard = true } },
      action = { type = 'sealed_sleep' } },

    -- Dia and Bio: never automatic. The lines exist in the Rule Set and ship OFF; the hard rule no_dia_bio also refuses to switch them on
    { id = 'dot_bio', label = "Foe: party leader's target: lacks Bio > Bio", on = false, minLevel = 10,
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'BIO' } }, { cond = 'missing_status', args = { effect = 'DIA' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'BIO' } } },

    { id = 'dia_sub', label = "Foe: party leader's target: lacks Dia > Dia", on = false, minLevel = 18, sub = 'RDM',
      target = { rule = 'foe_party_target' },
      when = { { cond = 'missing_status', args = { effect = 'DIA' } }, { cond = 'missing_status', args = { effect = 'BIO' }, guard = true } },
      action = { type = 'cast_spell', args = { spell = 'DIA' } } },

    -- sub job spells that ship OFF (no automatic Stoneskin; the rest are the player's call)
    { id = 'stoneskin_sub', label = 'Self: lacks Stoneskin > Stoneskin', on = false, minLevel = 68, sub = 'RDM',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN', who = 'self' } } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } },

    { id = 'phalanx_sub', label = 'Self: lacks Phalanx > Phalanx', on = false, minLevel = 66, sub = 'RDM',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PHALANX', who = 'self' } } },
      action = { type = 'cast_spell', args = { spell = 'PHALANX' } } },

    { id = 'paralyna_sub', label = 'Ally (any): status = Paralysis > Paralyna', on = false, minLevel = 18, sub = 'WHM',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'PARALYSIS' } } },
      action = { type = 'cast_spell', args = { spell = 'PARALYNA' } } },

    { id = 'erase_sub', label = 'Ally (any): status = Erasable > Erase', on = false, minLevel = 64, sub = 'WHM',
      target = { rule = 'ally_any' },
      when = { { cond = 'has_status', args = { effect = 'ERASABLE' } } },
      action = { type = 'cast_spell', args = { spell = 'ERASE' } } },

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

-- the tiers: ids, in order (top to bottom, the first row that acts wins). The data keys stay Beginner / Intermediate / Advanced; the UI shows them as
-- Starter / Standard / Full and their CONTENT is the proposal's New Sets for BLM (today's order, simplified rows only, merged rows gone, a split row
-- stands as two lines). nuke_safe is gone ( C1: the proposal folds it into Nuke, and the row nuked before the tank held).
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'rescue_cure', 'rescue_hold', 'pull_blm', 'eat_food', 'eat_food_camp', 'camp_wait_foe', 'cover_tank', 'backline_line', 'protectra_sub', 'shellra_sub', 'burst', 'nuke' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'rescue_raise', 'rescue_cure', 'rescue_hold', 'pull_blm', 'eat_food', 'eat_food_camp', 'camp_wait_foe', 'cover_tank', 'backline_line',
                     'manafont', 'protectra_sub', 'shellra_sub', 'seal', 'aspir', 'burst', 'nuke', 'sleep', 'bind', 'dia_sub' },
    Advanced = { 'ko_hold', 'ko_back_off', 'rescue_raise', 'rescue_cure', 'rescue_hold', 'pull_blm', 'eat_food', 'eat_food_camp', 'camp_wait_foe', 'cover_tank', 'backline_line', 'manafont',
                 'protectra_sub', 'shellra_sub', 'seal', 'aspir', 'burst', 'nuke', 'sleep', 'bind', 'sleepga', 'stun', 'dot_bio', 'dia_sub', 'stoneskin_sub', 'phalanx_sub',
                 'paralyna_sub', 'erase_sub' },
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
    { id = 'cure_self', label = 'Self: HP < 30% > Cure (best)', minLevel = 1, cat = 'heal', keys = { hp = 30 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } } },
      action = { type = 'cast_family', args = { family = 'CURE' } } },
    { id = 'manafont', label = 'Self: MP < 10% > Manafont', minLevel = 1, cat = 'buff',
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { n = 10 } } },
      action = { type = 'use_ability', args = { ability = 'MANAFONT' } } },
    { id = 'aspir', label = 'Foe: party leader\'s target: MP < 30% > Aspir', minLevel = 25, cat = 'nuke', keys = { mp = 30 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_below', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spell = 'ASPIR' } } },
    { id = 'stun', label = 'Foe: party leader\'s target: readying a move > Stun', on = false, minLevel = 45, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' } },
      action = { type = 'cast_spell', args = { spell = 'STUN' } } },
    { id = 'burst', label = 'Foe: party leader\'s target: skillchain open > Tier III nuke', minLevel = 38, cat = 'nuke',
      target = { rule = 'foe' },
      when = { { cond = 'skillchain_open' } },
      action = { type = 'cast_spell', args = { spells = { 'THUNDER_III', 'BLIZZARD_III', 'FIRE_III', 'THUNDER_II', 'BLIZZARD_II', 'FIRE_II' } } } },
    { id = 'nuke', label = 'Foe: party leader\'s target: MP >= 50% > Nuke (best)', minLevel = 1, cat = 'nuke', keys = { mp = 50 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_above', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spells = { 'THUNDER_IV', 'BLIZZARD_IV', 'FIRE_IV', 'AERO_IV', 'WATER_IV', 'STONE_IV', 'THUNDER_III', 'BLIZZARD_III', 'FIRE_III', 'AERO_III', 'WATER_III', 'STONE_III', 'THUNDER_II', 'BLIZZARD_II', 'FIRE_II', 'AERO_II', 'WATER_II', 'STONE_II', 'THUNDER', 'BLIZZARD', 'FIRE', 'AERO', 'WATER', 'STONE' } } } },
    { id = 'seal', label = 'Self: MP >= 70% > Elemental Seal', on = false, minLevel = 15, cat = 'buff', keys = { mp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'mp_above', args = { n = '@mp' } } },
      action = { type = 'use_ability', args = { ability = 'ELEMENTAL_SEAL' } } },
    { id = 'protect_sub', label = 'Self: lacks Protect > Protect (best)', minLevel = 7, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'PROTECT' } } },
      action = { type = 'cast_family', args = { family = 'PROTECT' } } },
    { id = 'shell_sub', label = 'Self: lacks Shell > Shell (best)', minLevel = 17, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'SHELL' } } },
      action = { type = 'cast_family', args = { family = 'SHELL' } } },
    { id = 'stoneskin_sub', label = 'Self: lacks Stoneskin > Stoneskin', on = false, minLevel = 28, cat = 'buff', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'STONESKIN' } } },
      action = { type = 'cast_spell', args = { spell = 'STONESKIN' } } },
    { id = 'dot_bio', label = 'Foe: party leader\'s target > Bio', on = false, minLevel = 10, cat = 'enfeeble',
      target = { rule = 'foe' },
      when = { { cond = 'opening_step', args = { n = 0, next = 1, tool = { spell = 'BIO' } }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'BIO_III', 'BIO_II', 'BIO' } } } },
}

local PC_TIERS = {
    Beginner = { 'cure_self', 'nuke', 'protect_sub', 'shell_sub' },
    Intermediate = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'cure_self', 'manafont', 'aspir', 'stun', 'burst', 'nuke', 'seal', 'protect_sub', 'shell_sub' },
    Advanced = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'cure_self', 'manafont', 'aspir', 'stun', 'burst', 'nuke', 'seal', 'protect_sub', 'shell_sub', 'stoneskin_sub', 'dot_bio' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
