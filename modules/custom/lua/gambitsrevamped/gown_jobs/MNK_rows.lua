-----------------------------------
-- Gambits Revamped: the Monk as DATA. Every row is a gambit line: ONE target, at most ONE visible condition (the first entry of `when` that is not
-- `hidden`), and an action. Every other entry of `when` carries hidden = true: a guard the action cannot carry yet (docs/GAMBIT_CONDENSE_PROPOSAL.md).
-- gown_jobs/MNK.lua builds the tier tables from this file through the interpreter (gown_rows.lua) and the G1 fighter pack (gown_jobs/G1_pack.lua).
--
-- The Monk is a damage dealer with the best self buffs: Boost, Dodge, Focus and Counterstance in a fight, Chakra when hurt, Mantra for the party, and hand-to-hand
-- weapon skills behind the tank (hate gate: a damage dealer never opens). Era (level 75 cap) and ids: the server's sql/abilities.sql (MNK column): BOOST 5,
-- DODGE 15, FOCUS 25, CHAKRA 35, CHI_BLAST 41 (ROTZ), COUNTERSTANCE 45, FOOTWORK 65 (WotG, OFF), MANTRA 75 and FORMLESS_STRIKES 75 (TOAU), HUNDRED_FISTS 2h.
-- Hand-to-hand weapon skills: data/weapon_skills.yaml (Asuran Fists 250, Dragon Kick 225, Howling Fist 200, Raging Fists 125, Backhand Blow 100, One Inch Punch 75,
-- Shoulder Tackle 40, Combo 5). Left out on purpose: Spinning Attack (area).
-- Placement: his home is the foe's rear left inside weapon reach (the rear axis), only while the tank holds the foe in front.
-- Tiers: Starter / Standard / Full (data keys Beginner / Intermediate / Advanced). PC (the player's own Monk) is its own set: stationary actions only.
-----------------------------------
local LADDER = {   -- hand-to-hand weapon skills by skill level, best first
    { 'ASURAN_FISTS', 250 }, { 'DRAGON_KICK', 225 }, { 'HOWLING_FIST', 200 }, { 'RAGING_FISTS', 125 }, { 'BACKHAND_BLOW', 100 },
    { 'ONE_INCH_PUNCH', 75 }, { 'SHOULDER_TACKLE', 40 }, { 'COMBO', 5 },
}

local function tankHolds() return { hidden = true, cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 } } end
local function ws(chain) return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'HAND_TO_HAND', ladder = LADDER, chain = chain } } end
local function hid(c) c.hidden = true return c end
local function ja(name) return { type = 'use_ability', args = { ability = name } } end
local function lacks(effect) return hid({ cond = 'has_status', args = { effect = effect }, neg = true }) end
local function ready(name) return hid({ cond = 'ability_ready', args = { ability = name } }) end

local ROWS = {
    { id = 'eat_food_fight', label = 'Eat food when a fight starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, hid({ cond = 'food_worn_off' }) },
      action = { type = 'eat_food' } },

    { id = 'eat_food_camp', label = 'Eat food when the camp starts and the last meal has worn off.', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, hid({ cond = 'food_worn_off' }) },
      action = { type = 'eat_food' } },

    -- the assist: engage the foe the tank is fighting once it holds it (never before the pull is in: a damage dealer never opens)
    { id = 'assist_engage', label = 'Engage the foe the tank is fighting, once it holds it.', minLevel = 1, keys = { wait = 3 },
      target = { rule = 'foe_of_tank' },
      when = { hid({ cond = 'in_combat', args = { foe = true } }), hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, latch = true } }) },
      action = { type = 'engage' } },

    -- MERGED into assist_engage (it fires again later in the fight); the UI hides it, the engine still runs it
    { id = 'assist_engage_fight', label = 'Merged: the Engage line fires again later in the fight.', group = 'guard', minLevel = 1,
      target = { rule = 'foe_of_tank' },
      when = { hid({ cond = 'opening_over' }), hid({ cond = 'in_combat', args = { foe = true } }) },
      action = { type = 'engage' } },

    -- self buffs, kept up in a fight ---------------------------------------------------------------------------------------------------------
    { id = 'boost', label = 'Keep Boost up in a fight.', minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('BOOST'), ready('BOOST') },
      action = ja('BOOST') },

    { id = 'dodge', label = 'Keep Dodge up in a fight.', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('DODGE'), ready('DODGE') },
      action = ja('DODGE') },

    { id = 'focus', label = 'Keep Focus up in a fight.', minLevel = 25,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('FOCUS'), ready('FOCUS') },
      action = ja('FOCUS') },

    -- Chakra restores HP and cures an ailment: when hurt
    { id = 'chakra', label = 'Use Chakra when my HP is under 50%.', ooc = 'both', minLevel = 35, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp', who = 'self' } }, ready('CHAKRA') },
      action = ja('CHAKRA') },

    -- Counterstance trades defense for counters: only while the foe is on me
    { id = 'counterstance', label = 'Use Counterstance while the foe is on me.', minLevel = 45,
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, lacks('COUNTERSTANCE'), ready('COUNTERSTANCE') },
      action = ja('COUNTERSTANCE') },

    { id = 'mantra', label = 'Keep Mantra up in a fight for the party.', minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('MAX_HP_BOOST'), ready('MANTRA') },
      action = ja('MANTRA') },

    -- his HOME: the foe's rear left inside weapon reach (the rear axis), once the tank holds the foe in front; never the front cone or the flank
    { id = 'behind_foe_mnk', label = 'Stand at the foe\'s rear left while the tank holds it.', on = true, minLevel = 1,
      target = { rule = 'foe' },
      when = { hid({ cond = 'foe_held' }), hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 } }) },
      action = { type = 'stand', args = { anchor = 'foe', angle = 'rear_left', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = 3 } } },

    -- weapon skills: a damage dealer never opens; every line waits until the tank holds the foe (hate gate) ---------------------------------------
    { id = 'ws_close', label = 'Weapon skill only to close a chain another damage dealer opened.', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'chain_window', args = { min_age = 4, max_age = 8 } },
               hid({ cond = 'tp_at_least', args = { n = 1000 } }), hid({ cond = 'chain_opened_by', args = { who = 'other' } }), tankHolds() },
      action = ws('close') },

    { id = 'ws_first', label = 'Weapon skill at 1000 TP once the tank holds the foe.', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, hid({ cond = 'is_designated_opener' }), hid({ cond = 'ws_done_on_foe', neg = true }), hid({ cond = 'partner_can_close' }), tankHolds() },
      action = ws('open') },

    { id = 'ws_chain', label = 'Merged: the one Weapon skill line holds TP for a partner.', group = 'guard', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { hid({ cond = 'tp_at_least', args = { n = 1000 } }), hid({ cond = 'is_designated_opener' }),
               hid({ cond = 'chain_window', args = { max_age = 8 }, neg = true }), hid({ cond = 'partner_tp_at_least', args = { n = 1000 } }), tankHolds() },
      action = ws('open') },

    { id = 'ws_alone', label = 'Merged: with no partner, the Weapon skill line fires at 1000 TP.', group = 'guard', keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { hid({ cond = 'tp_at_least', args = { n = 1000 } }), hid({ cond = 'is_designated_opener' }),
               hid({ cond = 'chain_window', args = { max_age = 8 }, neg = true }), hid({ cond = 'partners_at_most', args = { n = 0 } }), tankHolds() },
      action = ws('open') },

    -- held back (OFF) -------------------------------------------------------------------------------------------------------------------------
    -- Chi Blast hurts by MP and can pull hate: behind the hate gate, OFF
    { id = 'chi_blast', label = 'Use Chi Blast on the foe in a fight; off by default.', on = false, minLevel = 41, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'foe_exists' }, tankHolds(), ready('CHI_BLAST') },
      action = ja('CHI_BLAST') },

    { id = 'formless_strikes', label = 'Use Formless Strikes just before a weapon skill; off by default.', on = false, minLevel = 75, keys = { wait = 3 },
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, hid({ cond = 'ws_about_to_fire' }), tankHolds(), lacks('FORMLESS_STRIKES'), ready('FORMLESS_STRIKES') },
      action = ja('FORMLESS_STRIKES') },

    -- WotG content (level 65): not loaded on every server, so it ships OFF
    { id = 'footwork', label = 'Keep Footwork up in a fight; off by default.', on = false, minLevel = 65,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('FOOTWORK'), ready('FOOTWORK') },
      action = ja('FOOTWORK') },

    { id = 'hundred_fists', label = 'Use Hundred Fists in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, ready('HUNDRED_FISTS') },
      action = ja('HUNDRED_FISTS') },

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

-- the tiers (keys Beginner / Intermediate / Advanced, the UI shows Starter / Standard / Full). The merged rows (assist_engage_fight, ws_chain, ws_alone,
-- group = 'guard') keep their place right after the line they merge into; the UI hides them, the engine runs them.
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'chakra', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'boost', 'behind_foe_mnk', 'ws_close',
                 'ws_first', 'ws_chain', 'ws_alone' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'chakra', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'boost', 'dodge', 'focus', 'behind_foe_mnk',
                     'ws_close', 'ws_first', 'ws_chain', 'ws_alone', 'chi_blast' },
    Advanced = { 'ko_hold', 'ko_back_off', 'chakra', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'boost', 'dodge', 'focus', 'counterstance',
                 'mantra', 'footwork', 'hundred_fists', 'formless_strikes', 'behind_foe_mnk', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone', 'chi_blast' },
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

-- ITEM USE: lines to use an item from the PLAYER's inventory on herself (action use_item): OFF by default, Standard and Full only. She needs
-- the item in your inventory: with none the line does not fire. 60 s between two uses of one item.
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

-----------------------------------
-- MNK-PC: the player's own Monk. A SEPARATE set (the player path reads it, def.playerTiers): STATIONARY actions only (the human is never moved, faced, targeted or
-- engaged), conditions the client can read (your HP, TP, buffs, recasts, the fight). No stand, no engage, no hate table, no camp, no pull. Actions go out
-- as packets on the target you already have. List name 'PC <Character Name>: MNK Gambits'. Automation is OFF until `!gown player MNK on`.
-----------------------------------
local function pcws() return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'HAND_TO_HAND', ladder = LADDER } } end
local function pclacks(effect) return { cond = 'missing_status', args = { effect = effect }, guard = true } end
local function pcready(name) return { cond = 'ability_ready', args = { ability = name }, guard = true } end

local PC_ROWS = {
    { id = 'pc_boost', label = 'Keep Boost up in a fight.', minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('BOOST'), pcready('BOOST') },
      action = ja('BOOST') },

    { id = 'pc_chakra', label = 'Use Chakra when my HP is under 50%.', minLevel = 35, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, pcready('CHAKRA') },
      action = ja('CHAKRA') },

    { id = 'pc_dodge', label = 'Keep Dodge up in a fight.', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('DODGE'), pcready('DODGE') },
      action = ja('DODGE') },

    { id = 'pc_focus', label = 'Keep Focus up in a fight.', minLevel = 25,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('FOCUS'), pcready('FOCUS') },
      action = ja('FOCUS') },

    { id = 'pc_counterstance', label = 'Use Counterstance when my HP is under 70%; off by default.', on = false, minLevel = 45, keys = { hp = 70 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, pclacks('COUNTERSTANCE'), pcready('COUNTERSTANCE') },
      action = ja('COUNTERSTANCE') },

    { id = 'pc_mantra', label = 'Keep Mantra up in a fight for the party.', minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('MAX_HP_BOOST'), pcready('MANTRA') },
      action = ja('MANTRA') },

    { id = 'pc_chi_blast', label = 'Use Chi Blast at 1000 TP; off by default.', on = false, minLevel = 41,
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, pcready('CHI_BLAST') },
      action = ja('CHI_BLAST') },

    { id = 'pc_formless_strikes', label = 'Use Formless Strikes at 1000 TP; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, pclacks('FORMLESS_STRIKES'), pcready('FORMLESS_STRIKES') },
      action = ja('FORMLESS_STRIKES') },

    { id = 'pc_footwork', label = 'Keep Footwork up in a fight; off by default.', on = false, minLevel = 65,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('FOOTWORK'), pcready('FOOTWORK') },
      action = ja('FOOTWORK') },

    { id = 'pc_hundred_fists', label = 'Use Hundred Fists in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pcready('HUNDRED_FISTS') },
      action = ja('HUNDRED_FISTS') },

    { id = 'pc_ws', label = 'Weapon skill at 1000 TP.', minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = pcws() },
}

local PC_TIERS = {
    Beginner = { 'pc_boost', 'pc_chakra', 'pc_ws' },
    Intermediate = { 'pc_boost', 'pc_dodge', 'pc_focus', 'pc_chakra', 'pc_ws' },
    Advanced = { 'pc_boost', 'pc_dodge', 'pc_focus', 'pc_counterstance', 'pc_chakra', 'pc_mantra', 'pc_chi_blast', 'pc_formless_strikes', 'pc_footwork',
                 'pc_hundred_fists', 'pc_ws' },
}

-- the category tag of every row (the workbook colours by it): movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
local CAT = {
    assist_engage = 'movement', assist_engage_fight = 'movement', behind_foe_mnk = 'movement', boost = 'buff', chakra = 'heal', chi_blast = 'nuke',
    counterstance = 'buff', dodge = 'buff', eat_food_camp = 'item', eat_food_fight = 'item', focus = 'buff', footwork = 'buff',
    formless_strikes = 'buff', hundred_fists = 'buff', mantra = 'buff', pc_boost = 'buff', pc_chakra = 'heal', pc_chi_blast = 'nuke',
    pc_counterstance = 'buff', pc_dodge = 'buff', pc_focus = 'buff', pc_footwork = 'buff', pc_formless_strikes = 'buff', pc_hundred_fists = 'buff',
    pc_mantra = 'buff', pc_ws = 'ws', use_antidote = 'item', use_echo_drops = 'item', use_ether = 'item', use_hi_potion = 'item', ws_alone = 'ws',
    ws_chain = 'ws', ws_close = 'ws', ws_first = 'ws', ws_no_aoe = 'never-use',
}
for _, set in ipairs({ ROWS, PC_ROWS }) do
    for _, r in ipairs(set) do r.cat = CAT[r.id] or r.cat end
end

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
