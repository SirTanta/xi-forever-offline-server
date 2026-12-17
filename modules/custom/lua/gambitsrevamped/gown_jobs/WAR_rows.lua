-----------------------------------
-- Gambits Revamped: the Warrior as DATA. Every row is a gambit line: ONE target, at most ONE visible condition (the first entry of `when` that is not
-- `hidden`), and an action. Every other entry of `when` carries hidden = true: a guard the action cannot carry yet (docs/GAMBIT_CONDENSE_PROPOSAL.md).
-- gown_jobs/WAR.lua builds the tier tables from this file through the interpreter (gown_rows.lua) and the G1 fighter pack (gown_jobs/G1_pack.lua).
--
-- The Warrior is a damage dealer first (Berserk, Warcry, Aggressor, weapon skills behind the tank) and the THIRD tank of the tank order (PLD, NIN, WAR,
-- DRK): the tank lines (provoke_tank, defender_tank, tank_front_war) carry the hidden guard self_is_tank, so they never fire while a Paladin or a Ninja
-- is the party's tank, and the damage lines carry self_is_tank = false.
--
-- Era (level 75 cap) and ids: the server's sql/abilities.sql (WAR column): PROVOKE 5, BERSERK 15, DEFENDER 25, WARCRY 35, AGGRESSOR 45, MIGHTY_STRIKES 2h,
-- RETALIATION 60 (WotG content, OFF), WARRIORS_CHARGE 75 (TOAU, OFF). Great axe weapon skills: data/weapon_skills.yaml (Steel Cyclone 240, Raging Rush 200,
-- Keen Edge 150, Sturmwind 70, Iron Tempest 40, Shield Break 5). Left out on purpose: the three break skills (Armor, Weapon, Full Break: utility, weak
-- openers) and Fell Cleave (area, level 300).
-- Placement: the Warrior's home is the foe's rear right inside weapon reach (the rear axis, like the Samurai), only while the tank holds the foe in front.
-- Tiers: Starter / Standard / Full (data keys Beginner / Intermediate / Advanced). PC (the player's own Warrior) is its own set: stationary actions only.
-----------------------------------
local LADDER = {   -- great axe weapon skills by skill level, best first
    { 'STEEL_CYCLONE', 240 }, { 'RAGING_RUSH', 200 }, { 'KEEN_EDGE', 150 }, { 'STURMWIND', 70 }, { 'IRON_TEMPEST', 40 }, { 'SHIELD_BREAK', 5 },
}

local function tankHolds() return { hidden = true, cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 } } end
local function ws(chain) return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'GREAT_AXE', ladder = LADDER, chain = chain } } end
local function hid(c) c.hidden = true return c end
local function ja(name) return { type = 'use_ability', args = { ability = name } } end
local function lacks(effect) return hid({ cond = 'has_status', args = { effect = effect }, neg = true }) end
local function ready(name) return hid({ cond = 'ability_ready', args = { ability = name } }) end
local function isTank(neg) return hid({ cond = 'self_is_tank', neg = neg }) end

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
      when = { hid({ cond = 'in_combat', args = { foe = true } }), hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, latch = true, self_ok = true } }) },
      action = { type = 'engage' } },

    -- MERGED into assist_engage (it fires again later in the fight); the UI hides it, the engine still runs it
    { id = 'assist_engage_fight', label = 'Merged: the Engage line fires again later in the fight.', group = 'guard', minLevel = 1,
      target = { rule = 'foe_of_tank' },
      when = { hid({ cond = 'opening_over' }), hid({ cond = 'in_combat', args = { foe = true } }) },
      action = { type = 'engage' } },

    -- TANK lines (only while the Warrior is the party's tank: no Paladin, no Ninja) -------------------------------------------------------------
    { id = 'provoke_tank', label = 'Provoke the foe when it is not on me (tank only).', minLevel = 5,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, isTank(), ready('PROVOKE') },
      action = ja('PROVOKE') },

    { id = 'defender_tank', label = 'Use Defender while the foe is on me (tank only).', minLevel = 25,
      target = { rule = 'self' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, isTank(), lacks('DEFENDER'), ready('DEFENDER') },
      action = ja('DEFENDER') },

    -- the tank holds the foe turned away from the group: in front of it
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
    { id = 'tank_front_war', label = 'Stand in front of the foe while it is on me (tank only).', minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, isTank(), hid({ cond = 'is_in_front', args = { who = 'self', of = 'foe' }, neg = true }) },
      action = { type = 'stand', args = { anchor = 'foe', angle = 0, yalms = 2.5, facing = 'rotation', tolerance = 20, reach = 3 } } },

    -- DAMAGE lines -------------------------------------------------------------------------------------------------------------------------------
    { id = 'berserk', label = 'Keep Berserk up in a fight (not while tanking).', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, isTank(true), lacks('BERSERK'), ready('BERSERK') },
      action = ja('BERSERK') },

    { id = 'warcry', label = 'Keep Warcry up in a fight for the party.', minLevel = 35,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('WARCRY'), ready('WARCRY') },
      action = ja('WARCRY') },

    { id = 'aggressor', label = 'Keep Aggressor up in a fight (not while tanking).', minLevel = 45,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, isTank(true), lacks('AGGRESSOR'), ready('AGGRESSOR') },
      action = ja('AGGRESSOR') },

    -- his HOME: the foe's rear right inside weapon reach (the rear axis), once the tank holds the foe in front; never the front cone or the flank
    { id = 'behind_foe_war', label = 'Stand at the foe\'s rear right while the tank holds it.', on = true, minLevel = 1,
      target = { rule = 'foe' },
      when = { hid({ cond = 'foe_held' }), isTank(true), hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 } }) },
      action = { type = 'stand', args = { anchor = 'foe', angle = 'rear_right', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = 3 } } },

    -- weapon skills ---------------------------------------------------------------------------------------------------------------------------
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
    { id = 'warriors_charge', label = 'Use Warrior\'s Charge just before a weapon skill; off by default.', on = false, minLevel = 75, keys = { wait = 3 },
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, hid({ cond = 'ws_about_to_fire' }), tankHolds(), lacks('WARRIORS_CHARGE'), ready('WARRIORS_CHARGE') },
      action = ja('WARRIORS_CHARGE') },

    -- WotG content (level 60): not loaded on every server, so it ships OFF
    { id = 'retaliation', label = 'Keep Retaliation up in a fight; off by default.', on = false, minLevel = 60,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('RETALIATION'), ready('RETALIATION') },
      action = ja('RETALIATION') },

    { id = 'mighty_strikes', label = 'Use Mighty Strikes in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, ready('MIGHTY_STRIKES') },
      action = ja('MIGHTY_STRIKES') },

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
    Beginner = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'provoke_tank', 'berserk', 'behind_foe_war',
                 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'provoke_tank', 'defender_tank', 'tank_front_war',
                     'berserk', 'warcry', 'behind_foe_war', 'warriors_charge', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Advanced = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'provoke_tank', 'defender_tank', 'tank_front_war',
                 'berserk', 'warcry', 'aggressor', 'retaliation', 'mighty_strikes', 'behind_foe_war', 'warriors_charge', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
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
-- WAR-PC: the player's own Warrior. A SEPARATE set (the player path reads it, def.playerTiers): STATIONARY actions only (the human is never moved, faced, targeted or
-- engaged), conditions the client can read (your HP, TP, buffs, recasts, the fight, the foe's target). No stand, no engage, no hate table, no camp, no
-- pull. Actions go out as packets on the target you already have. List name 'PC <Character Name>: WAR Gambits'. Automation is OFF until `!gown player WAR on`.
-----------------------------------
local PC_LADDER = LADDER
local function pcws() return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'GREAT_AXE', ladder = PC_LADDER } } end
local function pclacks(effect) return { cond = 'missing_status', args = { effect = effect }, guard = true } end

local PC_ROWS = {
    { id = 'pc_berserk', label = 'Keep Berserk up in a fight.', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('BERSERK'), { cond = 'ability_ready', args = { ability = 'BERSERK' }, guard = true } },
      action = ja('BERSERK') },

    { id = 'pc_defender', label = 'Use Defender when my HP is under 50%.', minLevel = 25, keys = { hp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'hp_below', args = { n = '@hp' } }, pclacks('DEFENDER'), { cond = 'ability_ready', args = { ability = 'DEFENDER' }, guard = true } },
      action = ja('DEFENDER') },

    { id = 'pc_ws', label = 'Weapon skill at 1000 TP.', minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = pcws() },

    { id = 'pc_warcry', label = 'Keep Warcry up in a fight.', minLevel = 35,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('WARCRY'), { cond = 'ability_ready', args = { ability = 'WARCRY' }, guard = true } },
      action = ja('WARCRY') },

    -- on the target you already have: only when the foe is not on you (the client reads the foe's target)
    { id = 'pc_provoke', label = 'Provoke the foe when it is not on me; off by default.', on = false, minLevel = 5,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, { cond = 'ability_ready', args = { ability = 'PROVOKE' }, guard = true } },
      action = ja('PROVOKE') },

    { id = 'pc_aggressor', label = 'Keep Aggressor up in a fight.', minLevel = 45,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('AGGRESSOR'), { cond = 'ability_ready', args = { ability = 'AGGRESSOR' }, guard = true } },
      action = ja('AGGRESSOR') },

    { id = 'pc_warriors_charge', label = 'Use Warrior\'s Charge at 1000 TP; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } }, pclacks('WARRIOR_S_CHARGE'), { cond = 'ability_ready', args = { ability = 'WARRIORS_CHARGE' }, guard = true } },
      action = ja('WARRIORS_CHARGE') },      -- the id, as the mate row has it: "Warrior's Charge" normalised to WARRIOR_S_CHARGE, a key the ability table does not have, so ability_ready was false for ever. The buff is WARRIOR_S_CHARGE (the client's name)

    { id = 'pc_retaliation', label = 'Keep Retaliation up in a fight; off by default.', on = false, minLevel = 60,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('RETALIATION'), { cond = 'ability_ready', args = { ability = 'RETALIATION' }, guard = true } },
      action = ja('RETALIATION') },

    { id = 'pc_mighty_strikes', label = 'Use Mighty Strikes in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'ability_ready', args = { ability = 'MIGHTY_STRIKES' }, guard = true } },
      action = ja('MIGHTY_STRIKES') },
}

local PC_TIERS = {
    Beginner = { 'pc_berserk', 'pc_defender', 'pc_ws' },
    Intermediate = { 'pc_berserk', 'pc_defender', 'pc_warcry', 'pc_provoke', 'pc_ws' },
    Advanced = { 'pc_berserk', 'pc_defender', 'pc_warcry', 'pc_aggressor', 'pc_provoke', 'pc_warriors_charge', 'pc_retaliation', 'pc_mighty_strikes', 'pc_ws' },
}

-- the category tag of every row (the workbook colours by it): movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
local CAT = {
    aggressor = 'buff', assist_engage = 'movement', assist_engage_fight = 'movement', behind_foe_war = 'movement', berserk = 'buff',
    defender_tank = 'buff', eat_food_camp = 'item', eat_food_fight = 'item', mighty_strikes = 'buff', pc_aggressor = 'buff', pc_berserk = 'buff',
    pc_defender = 'buff', pc_mighty_strikes = 'buff', pc_provoke = 'hate', pc_retaliation = 'buff', pc_warcry = 'buff', pc_warriors_charge = 'buff',
    pc_ws = 'ws', provoke_tank = 'hate', retaliation = 'buff', tank_front_war = 'movement', use_antidote = 'item', use_echo_drops = 'item',
    use_ether = 'item', use_hi_potion = 'item', warcry = 'buff', warriors_charge = 'buff', ws_alone = 'ws', ws_chain = 'ws', ws_close = 'ws',
    ws_first = 'ws', ws_no_aoe = 'never-use',
}
for _, set in ipairs({ ROWS, PC_ROWS }) do
    for _, r in ipairs(set) do r.cat = CAT[r.id] or r.cat end
end

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
