-----------------------------------
-- Gambits Revamped: the Dark Knight as DATA. Every row is a gambit line: ONE target, at most ONE visible condition (the first entry of `when` that is not
-- `hidden`), and an action. Every other entry of `when` carries hidden = true: a guard the action cannot carry yet (docs/GAMBIT_CONDENSE_PROPOSAL.md).
-- gown_jobs/DRK.lua builds the tier tables from this file through the interpreter (gown_rows.lua) and the G1 fighter pack (gown_jobs/G1_pack.lua).
--
-- The Dark Knight is a damage dealer (Last Resort, Souleater, scythe weapon skills behind the tank) with a little dark magic (Drain, Aspir, Stun) and the FOURTH
-- tank of the tank order (PLD, NIN, WAR, DRK): tank_front_drk carries the hidden guard self_is_tank, the damage lines carry self_is_tank = false.
--
-- Era (level 75 cap) and ids: the server's sql/abilities.sql (DRK column): ARCANE_CIRCLE 5, LAST_RESORT 15, WEAPON_BASH 20, SOULEATER 30, DARK_SEAL 75 and
-- DIABOLIC_EYE 75 (TOAU), BLOOD_WEAPON 2h; sql/spell_list.sql (DRK column): DRAIN 10, ASPIR 20, STUN 37, DREAD_SPIKES 71, DRAIN_II 62. Scythe weapon skills:
-- data/weapon_skills.yaml (Spiral Hell 240, Cross Reaper 225, Guillotine 200, Vorpal Scythe 150, Shadow of Death 70, Dark Harvest 30, Slice 5). Left out on
-- purpose: Spinning Scythe (area) and Nightmare Scythe (utility).
-- Placement: his home is the foe's rear right inside weapon reach (the rear axis), only while the tank holds the foe in front.
-- Tiers: Starter / Standard / Full (data keys Beginner / Intermediate / Advanced). PC (the player's own Dark Knight) is its own set: stationary actions only.
-----------------------------------
local LADDER = {   -- scythe weapon skills by skill level, best first
    { 'SPIRAL_HELL', 240 }, { 'CROSS_REAPER', 225 }, { 'GUILLOTINE', 200 }, { 'VORPAL_SCYTHE', 150 }, { 'SHADOW_OF_DEATH', 70 }, { 'DARK_HARVEST', 30 }, { 'SLICE', 5 },
}

local function tankHolds() return { hidden = true, cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 } } end
local function ws(chain) return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'SCYTHE', ladder = LADDER, chain = chain } } end
local function hid(c) c.hidden = true return c end
local function ja(name) return { type = 'use_ability', args = { ability = name } } end
local function lacks(effect) return hid({ cond = 'has_status', args = { effect = effect }, neg = true }) end
local function ready(name) return hid({ cond = 'ability_ready', args = { ability = name } }) end
local function isTank(neg) return hid({ cond = 'self_is_tank', neg = neg }) end
local function spell(...) return { type = 'cast_spell', args = { spells = { ... } } } end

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

    -- the tank holds the foe turned away from the group: in front of it (only while the Dark Knight is the party's tank)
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
    { id = 'tank_front_drk', label = 'Stand in front of the foe while it is on me (tank only).', minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' } }, isTank(), hid({ cond = 'is_in_front', args = { who = 'self', of = 'foe' }, neg = true }) },
      action = { type = 'stand', args = { anchor = 'foe', angle = 0, yalms = 2.5, facing = 'rotation', tolerance = 20, reach = 3 } } },

    -- interrupts: a foe that is readying a move ----------------------------------------------------------------------------------------------
    { id = 'weapon_bash', label = 'Use Weapon Bash on a foe that is readying a move.', minLevel = 20,
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' }, ready('WEAPON_BASH') },
      action = ja('WEAPON_BASH') },

    { id = 'stun', label = 'Cast Stun on a foe that is readying a move.', minLevel = 37,
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' } },
      action = spell('STUN') },

    -- hate: only while the Dark Knight IS the party's tank (no PLD, RUN, NIN or WAR in the party). Her tools are the two the server gives a Dark Knight with real
    -- enmity: Weapon Bash (abilities.sql CE 1 / VE 900, 180 s, two-handed weapon) and Stun (spell_list.sql CE 180 / VE 1280, 45 s recast, 25 MP). Provoke is the
    -- Warrior's, never hers; Last Resort and Souleater carry enmity too (VE 1280 / 1300) but cost her defense and HP, so they stay off while she tanks.
    -- (QA F4) H.isTank ties a Dark Knight mate with a Dark Knight player or with another Dark Knight mate (both "the tank"). The two hate rows therefore also ask
    -- foe_not_on_player (never take a foe off the player) and lowest_of_job (only the mate with the lowest entity id takes it). H.isTank itself is unchanged.
    { id = 'tank_weapon_bash', label = "Foe: party leader's target: hate not on me > Weapon Bash (tank only).", cat = 'hate', minLevel = 20,
      line = "Foe|I do not hold hate and I'm the tank|Weapon Bash",
      help = { "Target the foe the party leader attacks when you do not hold its hate and you tank.", "Weapon Bash to pull the foe's attention back to you." },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, isTank(), hid({ cond = 'foe_not_on_player' }), hid({ cond = 'lowest_of_job' }), ready('WEAPON_BASH') },
      action = ja('WEAPON_BASH') },

    { id = 'tank_stun', label = "Foe: party leader's target: hate not on me > Stun (tank only).", cat = 'hate', minLevel = 37,
      line = "Foe|I do not hold hate and I'm the tank|Cast Stun",
      help = { "Target the foe the party leader attacks when you do not hold its hate and you tank.", "Casts Stun to pull the foe's attention back to you." },
      target = { rule = 'foe' },
      when = { { cond = 'holds_hate', args = { who = 'self' }, neg = true }, isTank(), hid({ cond = 'foe_not_on_player' }), hid({ cond = 'lowest_of_job' }) },
      action = spell('STUN') },

    -- self buffs ----------------------------------------------------------------------------------------------------------------------------
    { id = 'last_resort', label = 'Keep Last Resort up in a fight (not while tanking).', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, isTank(true), lacks('LAST_RESORT'), ready('LAST_RESORT') },
      action = ja('LAST_RESORT') },

    -- Souleater pays HP for damage: never under 60% HP
    { id = 'souleater', label = 'Keep Souleater up in a fight while my HP is healthy.', minLevel = 30, keys = { hp = 60 },
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, hid({ cond = 'hp_below', args = { n = '@hp' }, neg = true }), isTank(true), lacks('SOULEATER'), ready('SOULEATER') },
      action = ja('SOULEATER') },

    -- Arcane Circle only helps against arcana: it fires only while the foe is Arcana
    { id = 'arcane_circle', label = 'Use Arcane Circle when the foe is Arcana; off by default.', on = false, minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_is_arcana' }, lacks('ARCANE_CIRCLE'), ready('ARCANE_CIRCLE') },
      action = ja('ARCANE_CIRCLE') },

    -- dark magic: Drain when hurt, Aspir when low on MP (behind the hate gate: a damage dealer waits for the tank)
    { id = 'drain', label = 'Cast Drain on the foe when my HP is under 70%.', minLevel = 10, keys = { hp = 70 },
      target = { rule = 'foe' },
      when = { { cond = 'hp_below', args = { n = '@hp', who = 'self' } }, tankHolds() },
      action = spell('DRAIN_II', 'DRAIN') },

    { id = 'aspir', label = 'Cast Aspir on the foe when my MP is under 30%.', minLevel = 20, keys = { mp = 30 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_below', args = { n = '@mp', who = 'self' } }, tankHolds() },
      action = spell('ASPIR') },

    -- his HOME: the foe's rear right inside weapon reach (the rear axis), once the tank holds the foe in front; never the front cone or the flank
    { id = 'behind_foe_drk', label = 'Stand at the foe\'s rear right while the tank holds it.', on = true, minLevel = 1,
      target = { rule = 'foe' },
      when = { hid({ cond = 'foe_held' }), isTank(true), hid({ cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3 } }) },
      action = { type = 'stand', args = { anchor = 'foe', angle = 'rear_right', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = 3 } } },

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
    { id = 'dark_seal', label = 'Use Dark Seal just before a dark spell; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('DARK_SEAL'), ready('DARK_SEAL') },
      action = ja('DARK_SEAL') },

    { id = 'diabolic_eye', label = 'Use Diabolic Eye in a fight; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('DIABOLIC_EYE'), ready('DIABOLIC_EYE') },
      action = ja('DIABOLIC_EYE') },

    { id = 'dread_spikes', label = 'Keep Dread Spikes up in a fight; off by default.', on = false, minLevel = 71,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, lacks('DREAD_SPIKES') },
      action = spell('DREAD_SPIKES') },

    { id = 'blood_weapon', label = 'Use Blood Weapon in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'foe_exists' }, ready('BLOOD_WEAPON') },
      action = ja('BLOOD_WEAPON') },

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
    Beginner = { 'ko_hold', 'ko_back_off', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'last_resort', 'behind_foe_drk',
                 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'drain', 'aspir', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'weapon_bash', 'tank_weapon_bash',
                     'tank_front_drk', 'last_resort', 'behind_foe_drk', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
    Advanced = { 'ko_hold', 'ko_back_off', 'dark_seal', 'drain', 'aspir', 'assist_engage', 'assist_engage_fight', 'eat_food_fight', 'eat_food_camp', 'weapon_bash',
                 'tank_weapon_bash', 'stun', 'tank_stun', 'tank_front_drk', 'last_resort', 'souleater', 'arcane_circle', 'diabolic_eye', 'dread_spikes', 'blood_weapon',
                 'behind_foe_drk', 'ws_close', 'ws_first', 'ws_chain', 'ws_alone' },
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
-- the item in your inventory: with none the line does not fire. 60 s between two uses of one item. Ether too: the Dark Knight has MP.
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

-----------------------------------
-- DRK-PC: the player's own Dark Knight. A SEPARATE set (the player path reads it, def.playerTiers): STATIONARY actions only (the human is never moved, faced, targeted
-- or engaged), conditions the client can read (your HP, MP, TP, buffs, recasts, the fight). No stand, no engage, no hate table, no camp, no pull. Actions go
-- out as packets on the target you already have. List name 'PC <Character Name>: DRK Gambits'. Automation is OFF until `!gown player DRK on`.
-- The Stun and Weapon Bash lines need "the foe is readying a move" (read from the foe's action packets); Drain and Aspir cast on the target you have.
-----------------------------------
local function pcws() return { type = 'weapon_skill', args = { ws = 'BEST', skill = 'SCYTHE', ladder = LADDER } } end
local function pclacks(effect) return { cond = 'missing_status', args = { effect = effect }, guard = true } end
local function pcready(name) return { cond = 'ability_ready', args = { ability = name }, guard = true } end

local PC_ROWS = {
    { id = 'pc_last_resort', label = 'Keep Last Resort up in a fight.', minLevel = 15,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('LAST_RESORT'), pcready('LAST_RESORT') },
      action = ja('LAST_RESORT') },

    { id = 'pc_drain', label = 'Cast Drain on the target when my HP is under 70%.', minLevel = 10, keys = { hp = 70 },
      target = { rule = 'foe' },
      when = { { cond = 'hp_below', args = { n = '@hp', who = 'self' } } },
      action = { type = 'cast_spell', args = { spells = { 'DRAIN_II', 'DRAIN' } } } },

    { id = 'pc_aspir', label = 'Cast Aspir on the target when my MP is under 30%.', minLevel = 20, keys = { mp = 30 },
      target = { rule = 'foe' },
      when = { { cond = 'mp_below', args = { n = '@mp' } } },
      action = { type = 'cast_spell', args = { spell = 'ASPIR' } } },

    { id = 'pc_weapon_bash', label = 'Use Weapon Bash on a foe that is readying a move.', minLevel = 20,
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' }, pcready('WEAPON_BASH') },
      action = ja('WEAPON_BASH') },

    { id = 'pc_stun', label = 'Cast Stun on a foe that is readying a move.', minLevel = 37,
      target = { rule = 'foe' },
      when = { { cond = 'foe_readying_move' } },
      action = { type = 'cast_spell', args = { spell = 'STUN' } } },

    { id = 'pc_souleater', label = 'Keep Souleater up in a fight while my HP is healthy; off by default.', on = false, minLevel = 30,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('SOULEATER'), { cond = 'hp_below', args = { n = 60 }, neg = true, guard = true }, pcready('SOULEATER') },
      action = ja('SOULEATER') },

    { id = 'pc_arcane_circle', label = 'Use Arcane Circle when the foe is Arcana; off by default.', on = false, minLevel = 5,
      target = { rule = 'self' },
      when = { { cond = 'foe_is_arcana' }, { cond = 'in_combat', args = { foe = true } }, pclacks('ARCANE_CIRCLE'), pcready('ARCANE_CIRCLE') },
      action = ja('ARCANE_CIRCLE') },

    { id = 'pc_dark_seal', label = 'Use Dark Seal in a fight; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('DARK_SEAL'), pcready('DARK_SEAL') },
      action = ja('DARK_SEAL') },

    { id = 'pc_diabolic_eye', label = 'Use Diabolic Eye in a fight; off by default.', on = false, minLevel = 75,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pclacks('DIABOLIC_EYE'), pcready('DIABOLIC_EYE') },
      action = ja('DIABOLIC_EYE') },

    { id = 'pc_blood_weapon', label = 'Use Blood Weapon in a fight (two-hour); off by default.', on = false, minLevel = 1,
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, pcready('BLOOD_WEAPON') },
      action = ja('BLOOD_WEAPON') },

    { id = 'pc_ws', label = 'Weapon skill at 1000 TP.', minLevel = 1,
      target = { rule = 'foe' },
      when = { { cond = 'tp_at_least', args = { n = 1000 } } },
      action = pcws() },
}

local PC_TIERS = {
    Beginner = { 'pc_last_resort', 'pc_drain', 'pc_ws' },
    Intermediate = { 'pc_last_resort', 'pc_drain', 'pc_aspir', 'pc_weapon_bash', 'pc_ws' },
    Advanced = { 'pc_last_resort', 'pc_drain', 'pc_aspir', 'pc_weapon_bash', 'pc_stun', 'pc_souleater', 'pc_arcane_circle', 'pc_dark_seal', 'pc_diabolic_eye',
                 'pc_blood_weapon', 'pc_ws' },
}

-- the category tag of every row (the workbook colours by it): movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
local CAT = {
    arcane_circle = 'buff', aspir = 'nuke', assist_engage = 'movement', assist_engage_fight = 'movement', behind_foe_drk = 'movement',
    blood_weapon = 'buff', dark_seal = 'buff', diabolic_eye = 'buff', drain = 'nuke', dread_spikes = 'buff', eat_food_camp = 'item',
    eat_food_fight = 'item', last_resort = 'buff', pc_arcane_circle = 'buff', pc_aspir = 'nuke', pc_blood_weapon = 'buff', pc_dark_seal = 'buff',
    pc_diabolic_eye = 'buff', pc_drain = 'nuke', pc_last_resort = 'buff', pc_souleater = 'buff', pc_stun = 'enfeeble', pc_weapon_bash = 'enfeeble',
    pc_ws = 'ws', souleater = 'buff', stun = 'enfeeble', tank_front_drk = 'movement', use_antidote = 'item', use_echo_drops = 'item',
    use_ether = 'item', use_hi_potion = 'item', weapon_bash = 'enfeeble', ws_alone = 'ws', ws_chain = 'ws', ws_close = 'ws', ws_first = 'ws',
    ws_no_aoe = 'never-use',
}
for _, set in ipairs({ ROWS, PC_ROWS }) do
    for _, r in ipairs(set) do r.cat = CAT[r.id] or r.cat end
end

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
