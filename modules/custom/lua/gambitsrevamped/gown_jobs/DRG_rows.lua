-----------------------------------
-- Gambits Revamped: the Dragoon as DATA. Every row is a gambit line: ONE target, at most ONE visible condition (the first entry of `when` that is not
-- `hidden`), and an action. Every other entry of `when` carries hidden = true: a guard the action cannot carry yet (docs/GAMBIT_CONDENSE_PROPOSAL.md).
-- gown_jobs/DRG.lua builds the tier tables from this file through the interpreter (gown_rows.lua) and the G1 fighter pack (gown_jobs/G1_pack.lua).
--
-- The Dragoon is a damage dealer: jumps and polearm weapon skills behind the tank (hate gate: a damage dealer never opens), and the WYVERN as lines: Call Wyvern
-- when she has none (also before the pull), Spirit Link when hurt with the wyvern out, Deep Breathing and Spirit Surge with the wyvern out. The wyvern's own
-- attacks and healing breath are the wyvern's (the game's pet AI), not lines.
-- NEEDS REAL ENGINE VERIFICATION: whether a mate (a trust) can call and keep a wyvern is not proven on this build; the lines are written so they do nothing
-- harmful when it cannot (the ability call fails, the row waits).
--
-- Era (level 75 cap) and ids: the server's sql/abilities.sql (DRG column): CALL_WYVERN 1, ANCIENT_CIRCLE 5, JUMP 10, SPIRIT_LINK 25 (ROTZ), HIGH_JUMP 35, SUPER_JUMP 50,
-- DEEP_BREATHING 75 and ANGON 75 (TOAU), SPIRIT_SURGE 2h (COP). Polearm weapon skills: data/weapon_skills.yaml (Impulse Drive 240, Wheeling Thrust 225, Skewer 200,
-- Vorpal Thrust 175, Penta Thrust 150, Raiden Thrust 70, Thunder Thrust 30, Double Thrust 5). Left out on purpose: Sonic Thrust (area, level 300) and Leg Sweep
-- (stun utility).
-- Placement: his home is the foe's rear left inside weapon reach (the rear axis; the polearm reaches a little farther, 3.5), only while the tank holds the foe in front.
-- Tiers: Starter / Standard / Full (data keys Beginner / Intermediate / Advanced). PC (the player's own Dragoon) is its own set: stationary actions only.
-----------------------------------
local LADDER = {   -- polearm weapon skills by skill level, best first
    { 'IMPULSE_DRIVE', 240 }, { 'WHEELING_THRUST', 225 }, { 'SKEWER', 200 }, { 'VORPAL_THRUST', 175 }, { 'PENTA_THRUST', 150 },
    { 'RAIDEN_THRUST', 70 }, { 'THUNDER_THRUST', 30 }, { 'DOUBLE_THRUST', 5 },
}

local function tankHolds() return { hidden = true, cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 } } end
local function ws(chain) return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'POLEARM', ladder = LADDER, chain = chain } } end
local function hid(c) c.hidden = true return c end
local function ja(name) return { type = 'use_ability', args = { ability = name } } end
local function lacks(effect) return hid({ cond = 'has_status', args = { effect = effect }, neg = true }) end
local function ready(name) return hid({ cond = 'ability_ready', args = { ability = name } }) end
local function wyvernOut() return hid({ cond = 'pet_missing', neg = true }) end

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

    -- the wyvern, as lines ----------------------------------------------------------------------------------------------------------------------
    -- call it whenever she has none (out of a fight too: ready before the pull)
    { id = 'call_wyvern', label = 'Call the wyvern when I have none.', ooc = 'both', minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'pet_missing' }, ready('CALL_WYVERN') },
      action = ja('CALL_WYVERN') },

    -- Spirit Link spends her HP to heal the wyvern (docs/jobs/DRG_FLOW.md, the stock rule; design decision): the wyvern under 40% HP and
    -- her own HP 60% or more. New setting names (wyvern_hp, my_hp): a saved `hp` of the old "my HP under 50%" line is not read the other way round
    { id = 'spirit_link', label = 'Use Spirit Link when the wyvern is under 40% HP and my HP is 60% or more.', minLevel = 25,
      keys = { wyvern_hp = 40, my_hp = 60 },
      target = { rule = 'self' },
      when = { { cond = 'pet_hp_below', args = { n = '@wyvern_hp' } }, { cond = 'hp_below', args = { n = '@my_hp', who = 'self' }, neg = true },
               wyvernOut(), ready('SPIRIT_LINK') },
      action = ja('SPIRIT_LINK') },

    { id = 'deep_breathing', label = 'Use Deep Breathing in a fight with the wyvern out; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, wyvernOut(), ready('DEEP_BREATHING') },
      action = ja('DEEP_BREATHING') },

    { id = 'spirit_surge', label = 'Use Spirit Surge in a fight with the wyvern out (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, wyvernOut(), ready('SPIRIT_SURGE') },
      action = ja('SPIRIT_SURGE') },

    -- jumps (damage on the foe): behind the hate gate, a damage dealer waits for the tank ------------------------------------------------------
    { id = 'jump', label = 'Jump at the foe in a fight, once the tank holds it.', minLevel = 10, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'foe_exists' }, tankHolds(), ready('JUMP') },
      action = ja('JUMP') },

    { id = 'high_jump', label = 'High Jump at the foe in a fight, once the tank holds it.', minLevel = 35, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'foe_exists' }, tankHolds(), ready('HIGH_JUMP') },
      action = ja('HIGH_JUMP') },

    -- Super Jump drops hate: when the foe is on me
    { id = 'super_jump', label = 'Super Jump when the foe is on me.', minLevel = 50,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, ready('SUPER_JUMP') },
      action = ja('SUPER_JUMP') },

    -- Ancient Circle only helps against dragons: it fires only while the foe is a Dragon
    { id = 'ancient_circle', label = 'Use Ancient Circle when the foe is a Dragon; off by default.', on = false, minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_is_dragon' }, lacks('ANCIENT_CIRCLE'), ready('ANCIENT_CIRCLE') },
      action = ja('ANCIENT_CIRCLE') },

    -- Angon needs an Angon in the bag: with none the call fails and the row waits
    { id = 'angon', label = 'Throw an Angon at the foe once the tank holds it; off by default.', on = false, minLevel = 75, keys = { wait = 3 },
      target = { rule = 'foe' },
      when = { { cond = 'foe_exists' }, tankHolds(), ready('ANGON') },
      action = ja('ANGON') },

    -- his HOME: the foe's rear left inside weapon reach (the rear axis), once the tank holds the foe in front; never the front cone or the flank
    { id = 'behind_foe_drg', label = 'Stand at the foe\'s rear left while the tank holds it.', on = true, minLevel = 1,
      target = { rule = 'foe' },
      when = { hid({ cond = 'foe_held' }), hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 } }) },
      action = { type = 'stand', args = { anchor = 'foe', angle = 'rear_left', yalms = 3, facing = 'toward_target', tolerance = 25, reach = 3.5 } } },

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
    Beginner = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'call_wyvern', 'jump', 'behind_foe_drg',
                 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'call_wyvern', 'spirit_link', 'super_jump', 'jump',
                     'high_jump', 'behind_foe_drg', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Advanced = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'call_wyvern', 'spirit_link', 'super_jump', 'jump',
                 'high_jump', 'behind_foe_drg', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone', 'ancient_circle', 'deep_breathing', 'angon', 'spirit_surge' },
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
-- DRG-PC: the player's own Dragoon. A SEPARATE set (the player path reads it, def.playerTiers): STATIONARY actions only (the human is never moved, faced, targeted or
-- engaged), conditions the client can read (your HP, TP, buffs, recasts, the fight). No stand, no engage, no hate table, no camp, no pull. Actions go out as
-- packets on the target you already have. List name 'PC <Character Name>: DRG Gambits'. Automation is OFF until `!gown player DRG on`.
-- The client cannot read a wyvern's presence or HP, so the wyvern lines are flagged: Call Wyvern fires when it is ready and you are in a fight or out of one
-- (the recast stops a second call while one is out: the game refuses it), and Spirit Link / Deep Breathing 'need the wyvern read' (engine only).
-----------------------------------
local function pcws() return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'POLEARM', ladder = LADDER } } end
local function pclacks(effect) return { cond = 'missing_status', args = { effect = effect }, guard = true } end
local function pcready(name) return { cond = 'ability_ready', args = { ability = name }, guard = true } end

local PC_ROWS = {
    { id = 'pc_call_wyvern', label = 'Call the wyvern when it is ready.', minLevel = 1, ooc = 'both',
      target = { rule = 'self' },
      when = { pcready('CALL_WYVERN') },
      action = ja('CALL_WYVERN') },

    { id = 'pc_jump', label = 'Jump at the target in a fight.', minLevel = 10,
      target = { rule = 'foe' },
      when = { { cond = 'in_combat', args = { foe = true } }, pcready('JUMP') },
      action = ja('JUMP') },

    { id = 'pc_high_jump', label = 'High Jump at the target in a fight.', minLevel = 35,
      target = { rule = 'foe' },
      when = { { cond = 'in_combat', args = { foe = true } }, pcready('HIGH_JUMP') },
      action = ja('HIGH_JUMP') },

    { id = 'pc_super_jump', label = 'Super Jump when the foe is on me.', minLevel = 50,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, pcready('SUPER_JUMP') },
      action = ja('SUPER_JUMP') },

    -- needs the wyvern read: the client cannot see the wyvern's HP, so the row shows 'needs wyvern_hp' and never fires (flagged, not guessed)
    { id = 'pc_spirit_link', label = 'Use Spirit Link when my HP is under 50% and the wyvern is out; needs the wyvern read.', minLevel = 25, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, { cond = 'pet_present', guard = true }, pcready('SPIRIT_LINK') },
      action = ja('SPIRIT_LINK') },

    { id = 'pc_ancient_circle', label = 'Use Ancient Circle when the foe is a Dragon; off by default.', on = false, minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_is_dragon' }, { cond = 'in_combat', args = { foe = true } }, pclacks('ANCIENT_CIRCLE'), pcready('ANCIENT_CIRCLE') },
      action = ja('ANCIENT_CIRCLE') },

    { id = 'pc_deep_breathing', label = 'Use Deep Breathing in a fight with the wyvern out; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'pet_present', guard = true }, pcready('DEEP_BREATHING') },
      action = ja('DEEP_BREATHING') },

    { id = 'pc_angon', label = 'Throw an Angon at the target in a fight; off by default.', on = false, minLevel = 75,
      target = { rule = 'foe' },
      when = { { cond = 'in_combat', args = { foe = true } }, pcready('ANGON') },
      action = ja('ANGON') },

    { id = 'pc_spirit_surge', label = 'Use Spirit Surge in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pcready('SPIRIT_SURGE') },
      action = ja('SPIRIT_SURGE') },

    { id = 'pc_ws', label = 'Weapon skill at 1000 TP.', minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = pcws() },
}

local PC_TIERS = {
    Beginner = { 'pc_call_wyvern', 'pc_jump', 'pc_ws' },
    Intermediate = { 'pc_call_wyvern', 'pc_jump', 'pc_high_jump', 'pc_super_jump', 'pc_spirit_link', 'pc_ws' },
    Advanced = { 'pc_call_wyvern', 'pc_jump', 'pc_high_jump', 'pc_super_jump', 'pc_spirit_link', 'pc_ancient_circle', 'pc_deep_breathing', 'pc_angon',
                 'pc_spirit_surge', 'pc_ws' },
}

-- the category tag of every row (the workbook colours by it): movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
local CAT = {
    ancient_circle = 'buff', angon = 'nuke', assist_engage = 'movement', assist_engage_fight = 'movement', behind_foe_drg = 'movement',
    call_wyvern = 'pet', deep_breathing = 'pet', eat_food_camp = 'item', eat_food_fight = 'item', high_jump = 'nuke', jump = 'nuke',
    pc_ancient_circle = 'buff', pc_angon = 'nuke', pc_call_wyvern = 'pet', pc_deep_breathing = 'pet', pc_high_jump = 'nuke', pc_jump = 'nuke',
    pc_spirit_link = 'pet', pc_spirit_surge = 'pet', pc_super_jump = 'hate', pc_ws = 'ws', spirit_link = 'pet', spirit_surge = 'pet',
    super_jump = 'hate', use_antidote = 'item', use_echo_drops = 'item', use_ether = 'item', use_hi_potion = 'item', ws_alone = 'ws',
    ws_chain = 'ws', ws_close = 'ws', ws_first = 'ws', ws_no_aoe = 'never-use',
}
for _, set in ipairs({ ROWS, PC_ROWS }) do
    for _, r in ipairs(set) do r.cat = CAT[r.id] or r.cat end
end

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
