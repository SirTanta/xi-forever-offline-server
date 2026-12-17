-----------------------------------
-- Gambits Revamped: the Dancer as DATA. Every row is a gambit line: Target + ONE visible condition + Action from the fixed vocabulary (gown_rows.lua,
-- gown_jobs/G3_pack.lua, gown_jobs/DNC_vocab.lua). Extra tests that only keep a line safe (the tank holds the foe, the TP an ability costs, the
-- Finishing Moves a Flourish spends) are `guard = true` entries of `when`: the window shows one condition, the engine runs them all.
--   line  = 'Target|condition|Action' (the window text; an empty condition reads 'Always'), help = { left half, right half } (one sentence each, 90
--           characters at most), cat = the colour tag of the workbook: movement, item, heal, buff, song, hate, ws, nuke, enfeeble, pet, never-use, speech, other
-- Levels and names are the server's own (sql/abilities.sql); the cap is 75, so Presto, Feather Step, Climactic Flourish and the rest above it are not here.
--
-- One Samba at a time: no_samba (none of Drain, Aspir, Haste Samba) is the condition of every Samba, so they never overwrite each other. Weapon skill
-- first, then the Samba, the Steps and the Flourishes: the Dancer never opens a fight (every offense line carries holds_hate who = tank, written as
-- the target "Foe: targeting an ally").
--
-- Tiers (data keys Beginner / Intermediate / Advanced = Starter / Standard / Full in the window), top row wins:
--   Starter  the safe set: Drain Samba, Curing Waltz, the weapon skill, food, the holds.
--   Standard + Haste Samba, Box Step and Quickstep, Reverse Flourish, Healing Waltz, Utsusemi from /NIN, the stand behind the foe, the item lines.
--   Full     + Divine Waltz, Violent Flourish on a readying foe, No Foot Rise, Chocobo Jig, Stutter Step, Aspir Samba, Saber Dance (these last four OFF).
-----------------------------------
local function row(id, cat, line, hl, hr, o)
    local t, c, a = line:match('^(.-)|(.-)|(.*)$')
    o.id, o.cat, o.line, o.help = id, cat, line, { hl, hr }
    o.label = c ~= '' and (t .. ': ' .. c .. ' ▶ ' .. a) or (t .. ' ▶ ' .. a)
    return o
end

local TANK = { cond = 'holds_hate', args = { who = 'tank', or_nobody = true }, guard = true }      -- "Foe: targeting an ally": the tank holds the foe (hate level A)
local function tp(n) return { cond = 'tp_at_least', args = { n = n }, guard = true } end

local ROWS = {
    -- never use: the first line of every tier, ON
    { id = 'ws_no_aoe', label = 'Never Use: Area of Effect Weapon Skills', on = true, minLevel = 1, ooc = 'both', cat = 'never-use',
      note = 'Weapon skills never use area attacks.',
      target = { rule = 'self' }, when = {}, action = { type = 'ws_no_aoe', args = {} } },

    -- food: when a fight starts, and when the camp starts; never at spawn, load, recall or idle
    row('eat_food', 'item', 'Self|in combat|Eat food', 'Target yourself while in combat.', 'Eats your food for its lasting bonus.',
        { on = true, ooc = 'both', minLevel = 1, keys = { power = 0 }, target = { rule = 'self' },
          when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off', guard = true } }, action = { type = 'eat_food' } }),
    row('eat_food_camp', 'item', 'Self|camp started|Eat food', 'Target yourself once the camp has started.', 'Eats your food for its lasting bonus.',
        { on = true, ooc = 'both', minLevel = 1, keys = { power = 0 }, target = { rule = 'self' },
          when = { { cond = 'camp_started' }, { cond = 'food_worn_off', guard = true } }, action = { type = 'eat_food' } }),

    -- town: nobody casts or buffs (healing and rescue lines are exempt). Turn it off while Besieged with the besieged key.
    row('town_hold', 'other', 'Self|in town|Hold', 'Target yourself while in town.', 'Holds offense so you do not draw hate.',
        { ooc = 'both', minLevel = 1, keys = { besieged = 0 }, target = { rule = 'self' }, when = { { cond = 'in_town' } },
          action = { type = 'hold', args = { scope = 'all' } } }),

    -- hate: a damage dealer backs off while the foe is on her, and as soon as another member starts to gain hate
    row('hate_back_off', 'hate', 'Self|hate on me|Hold', 'Target yourself while the foe is on you.', 'Holds offense so you do not draw hate.',
        { minLevel = 1, target = { rule = 'self' }, when = { { cond = 'holds_hate', args = { who = 'self' } } }, action = { type = 'hold', args = { scope = 'heavy' } } }),
    row('hate_close', 'hate', 'Self|hate rising|Hold', 'Target yourself while another member is gaining hate on the foe.', 'Holds offense so you do not draw hate.',
        { minLevel = 1, target = { rule = 'self' }, when = { { cond = 'foe_hate_rising' } }, action = { type = 'hold', args = { scope = 'heavy' } } }),
    row('camp_wait_foe', 'other', 'Self|camp started|Hold', 'Target yourself once the camp has started.', 'Holds offense until the foe is near the camp.',
        { minLevel = 1, target = { rule = 'self' },
          when = { { cond = 'camp_started' }, { cond = 'foe_near_camp_12', neg = true, guard = true } }, action = { type = 'hold', args = { scope = 'offense' } } }),

    -- /NIN: Utsusemi when no shadows are up, in and out of a fight (the sub level is half the main: Ni 37, Ichi 12)
    row('utsusemi_sub', 'buff', 'Self|lacks Shadows|Utsusemi', 'Target yourself when you have no shadows.', 'Creates shadows that absorb attacks.',
        { ooc = 'both', minLevel = 24, target = { rule = 'self' },
          when = { { cond = 'no_shadows' }, { cond = 'sub_job_is', args = { job = 'NIN' }, guard = true } },
          action = { type = 'family', args = { spells = { 'UTSUSEMI_NI', 'UTSUSEMI_ICHI' } } } }),

    -- placement: her home spot is the foe's rear left, in dagger reach, while the tank holds the foe in front (the movement rework: anchor, side, yalms)
    row('behind_foe', 'movement', "Foe: targeting an ally||Stand 2.5 yalms at the rear left of the foe", 'Target a foe that is attacking an ally.',
        'Moves to the rear left of the foe, in reach of her dagger.',
        { on = true, minLevel = 1, target = { rule = 'foe' },
          when = { { cond = 'foe_held', guard = true } },
          action = { type = 'stand', args = { anchor = 'foe', angle = 'rear_left', yalms = 2.5, facing = 'toward_target', tolerance = 25, reach = 3 } } }),

    -- the Waltzes: the best Curing Waltz her TP pays for (200 / 350 / 500 / 650 TP), on the most hurt ally in reach
    row('waltz_cure', 'heal', 'Ally (lowest HP)|HP < 50%|Curing Waltz (best)', 'Target an ally with less than 50% HP.',
        'Restores HP with the strongest Curing Waltz your TP pays for.',
        { on = true, ooc = 'both', minLevel = 15, keys = { hp = 50 }, target = { rule = 'ally_lowest_hp' },
          when = { { cond = 'hp_below', args = { n = '@hp' } } },
          action = { type = 'use_ability', args = { abilities = { 'CURING_WALTZ_IV', 'CURING_WALTZ_III', 'CURING_WALTZ_II', 'CURING_WALTZ' } } } }),
    row('waltz_party', 'heal', 'Party|3+ allies HP < 75%|Divine Waltz', 'Target the party when 3 or more allies have less than 75% HP.',
        'Heals every member near you with Divine Waltz.',
        { on = true, minLevel = 25, target = { rule = 'party_area' },
          -- retail range: Divine Waltz reaches 10 yalms around her (sql/abilities.sql id 195): the 3 hurt members must be inside it (AI_RANGE_ASSUMPTIONS.md fix 4)
          when = { { cond = 'party_hurt_3_75' }, { cond = 'party_in_area', args = { radius = 10, group = 'party', center = 'self', below = 75, n = 3 }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'DIVINE_WALTZ' } } }),
    row('waltz_healing', 'heal', 'Ally (any)|status = Curable|Healing Waltz', 'Target an ally who has a curable status.',
        'Removes a status effect from the ally with Healing Waltz.',
        { on = true, ooc = 'both', minLevel = 35, target = { rule = 'ally_any' }, when = { { cond = 'status_curable' } },
          action = { type = 'use_ability', args = { ability = 'HEALING_WALTZ' } } }),

    -- weapon skill: never first (the tank holds the foe), never an area one (ws_no_aoe), the best dagger weapon skill her skill allows
    row('ws', 'ws', 'Foe: targeting an ally|TP >= 1000|Weapon skill (best)', 'Target a foe that is attacking an ally with 1000 or more TP.',
        'Uses the strongest weapon skill you have.',
        { minLevel = 1, keys = { tp = 1000 }, target = { rule = 'foe' }, when = { TANK, { cond = 'tp_at_least', args = { n = '@tp' } } },
          action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'DAGGER', ladder = {
              { 'EVISCERATION', 230 }, { 'SHARK_BITE', 225 }, { 'DANCING_EDGE', 200 }, { 'VIPER_BITE', 100 }, { 'GUST_SLASH', 40 }, { 'WASP_STING', 5 } } } } }),

    -- the Sambas: one at a time. Haste Samba first (45), Drain Samba otherwise (5); Aspir Samba is the MP one (OFF)
    row('samba_haste', 'buff', 'Self|lacks a Samba|Haste Samba', 'Target yourself when no Samba is on you.', 'Raises your attack speed for a few minutes.',
        { on = true, minLevel = 45, target = { rule = 'self' },
          when = { { cond = 'no_samba' }, { cond = 'in_combat', args = { foe = true }, guard = true }, tp(350) },
          action = { type = 'use_ability', args = { ability = 'HASTE_SAMBA' } } }),
    row('samba_drain', 'buff', 'Self|lacks a Samba|Drain Samba (best)', 'Target yourself when no Samba is on you.', 'Your hits drain HP from the foe.',
        { on = true, minLevel = 5, target = { rule = 'self' },
          when = { { cond = 'no_samba' }, { cond = 'in_combat', args = { foe = true }, guard = true }, { cond = 'drain_samba_tp', guard = true } },
          action = { type = 'use_ability', args = { abilities = { 'DRAIN_SAMBA_III', 'DRAIN_SAMBA_II', 'DRAIN_SAMBA' } } } }),
    row('samba_aspir', 'buff', 'Self|lacks a Samba|Aspir Samba (best)', 'Target yourself when no Samba is on you.', 'Your hits drain MP from the foe.',
        { on = false, minLevel = 25, target = { rule = 'self' },
          when = { { cond = 'no_samba' }, { cond = 'in_combat', args = { foe = true }, guard = true }, tp(100) },
          action = { type = 'use_ability', args = { abilities = { 'ASPIR_SAMBA_II', 'ASPIR_SAMBA' } } } }),

    -- the Steps: up to three Finishing Moves on the foe (100 TP each). Box Step (30), Quickstep (20), Stutter Step (40, OFF)
    row('step_box', 'enfeeble', 'Foe: targeting an ally|Finishing Moves < 3|Box Step', 'Target a foe that is attacking an ally while you have under 3 Finishing Moves.',
        'Dances a Box Step: lowers the foe defense and builds a Finishing Move.',
        { on = true, minLevel = 30, keys = { moves = 3 }, target = { rule = 'foe' },
          when = { TANK, { cond = 'finishing_moves_below', args = { n = 3 } }, tp(100) },
          action = { type = 'use_ability', args = { ability = 'BOX_STEP' } } }),
    row('step_quick', 'enfeeble', 'Foe: targeting an ally|Finishing Moves < 3|Quickstep', 'Target a foe that is attacking an ally while you have under 3 Finishing Moves.',
        'Dances a Quickstep: lowers the foe evasion and builds a Finishing Move.',
        { on = true, minLevel = 20, target = { rule = 'foe' },
          when = { TANK, { cond = 'finishing_moves_below', args = { n = 3 } }, tp(100) },
          action = { type = 'use_ability', args = { ability = 'QUICKSTEP' } } }),
    row('step_stutter', 'enfeeble', 'Foe: targeting an ally|Finishing Moves < 3|Stutter Step', 'Target a foe that is attacking an ally while you have under 3 Finishing Moves.',
        'Dances a Stutter Step: slows the foe and builds a Finishing Move.',
        { on = false, minLevel = 40, target = { rule = 'foe' },
          when = { TANK, { cond = 'finishing_moves_below', args = { n = 3 } }, tp(100) },
          action = { type = 'use_ability', args = { ability = 'STUTTER_STEP' } } }),

    -- the Flourishes: they spend Finishing Moves. Reverse Flourish turns them into TP, Violent Flourish stuns a foe that readies a move
    row('flourish_reverse', 'ws', 'Self|TP < 1000|Reverse Flourish', 'Target yourself while your TP is under 1000.', 'Turns your Finishing Moves into TP.',
        { on = true, minLevel = 40, target = { rule = 'self' },
          when = { { cond = 'self_tp_under_1000' }, { cond = 'finishing_moves_at_least', args = { n = 2 }, guard = true },
                   { cond = 'in_combat', args = { foe = true }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'REVERSE_FLOURISH' } } }),
    row('flourish_violent', 'enfeeble', 'Foe: readying a move||Violent Flourish', 'Target a foe that is readying a move.', 'Stuns the foe so its move is interrupted.',
        { on = true, minLevel = 45, target = { rule = 'foe' },
          when = { { cond = 'foe_readying_move' }, { cond = 'finishing_moves_at_least', args = { n = 1 }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'VIOLENT_FLOURISH' } } }),

    -- No Foot Rise (75): refills the Finishing Moves when she has none
    row('no_foot_rise', 'buff', 'Self|Finishing Moves < 1|No Foot Rise', 'Target yourself when you have no Finishing Moves.', 'Gives you Finishing Moves.',
        { on = true, minLevel = 75, target = { rule = 'self' },
          when = { { cond = 'finishing_moves_below', args = { n = 1 } }, { cond = 'in_combat', args = { foe = true }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'NO_FOOT_RISE' } } }),

    -- Saber Dance (75, OFF): double attack, but it drains TP
    row('saber_dance', 'buff', 'Self|lacks Saber Dance|Saber Dance', 'Target yourself when you lack Saber Dance.', 'Doubles your attacks but drains your TP.',
        { on = false, minLevel = 75, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'SABER_DANCE' } }, { cond = 'in_combat', args = { foe = true }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'SABER_DANCE' } } }),

    -- travel speed (movement): Chocobo Jig while the master walks and nobody else has speed
    row('jig_travel', 'movement', 'Self|master moving|Chocobo Jig', 'Target yourself while your master is walking.', 'Raises the movement speed of the party.',
        { on = true, ooc = true, town = true, minLevel = 55, keys = { moving = 3 }, target = { rule = 'self' },
          when = { { cond = 'master_moving', args = { key = 'moving', default = 3 } }, { cond = 'in_combat', args = { foe = true }, neg = true, guard = true },
                   { cond = 'others_lack_speed', guard = true }, { cond = 'missing_status', args = { effect = 'QUICKENING' }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'CHOCOBO_JIG' } } }),

    -- /WAR: Berserk (OFF)
    row('berserk_sub', 'buff', 'Self|lacks Berserk|Berserk', 'Target yourself when you lack Berserk.', 'Raises attack and lowers defense.',
        { on = false, minLevel = 30, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'BERSERK' } }, { cond = 'sub_job_is', args = { job = 'WAR' }, guard = true } },
          action = { type = 'use_ability', args = { ability = 'BERSERK' } } }),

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

local TIERS = {
    Beginner = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'eat_food', 'eat_food_camp', 'waltz_cure', 'ws', 'samba_drain' },
    Intermediate = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'utsusemi_sub', 'eat_food', 'eat_food_camp', 'behind_foe',
                     'waltz_cure', 'waltz_healing', 'ws', 'samba_haste', 'samba_drain', 'step_box', 'step_quick', 'flourish_reverse' },
    Advanced = { 'ws_no_aoe', 'ko_hold', 'ko_back_off', 'town_hold', 'hate_back_off', 'hate_close', 'camp_wait_foe', 'utsusemi_sub', 'eat_food', 'eat_food_camp', 'behind_foe',
                 'waltz_cure', 'waltz_party', 'waltz_healing', 'ws', 'flourish_violent', 'samba_haste', 'samba_drain', 'samba_aspir', 'step_box', 'step_quick',
                 'step_stutter', 'flourish_reverse', 'no_foot_rise', 'saber_dance', 'jig_travel', 'berserk_sub' },
}

-- ITEM USE ("Use: Potion as a gambit"): an item from the PLAYER's inventory, on herself. OFF by default, Standard and Full only. With none
-- in the bags the line does not fire; 60 s between two uses of one item.
local ITEM_ROWS
do
    ITEM_ROWS = {
        row('use_hi_potion', 'item', 'Self|HP < 30%|Use: Hi-Potion', 'Target yourself when HP is below 30%.', 'Uses a Hi-Potion from your inventory on herself.',
            { on = false, minLevel = 1, keys = { hp = 30 }, target = { rule = 'self' },
              when = { { cond = 'self_hp_below', args = { key = 'hp', default = 30 } } }, action = { type = 'use_item', args = { item = 'HI_POTION' } } }),
        row('use_echo_drops', 'item', 'Self|status = Silence|Use: Echo Drops', 'Target yourself when you have Silence status.',
            'Uses Echo Drops from your inventory to cure her Silence.',
            { on = false, ooc = 'both', minLevel = 1, target = { rule = 'self' },
              when = { { cond = 'self_has_status', args = { effect = 'SILENCE' } } }, action = { type = 'use_item', args = { item = 'ECHO_DROPS' } } }),
        row('use_antidote', 'item', 'Self|status = Poison|Use: Antidote', 'Target yourself when you have Poison status.',
            'Uses an Antidote from your inventory to cure her Poison.',
            { on = false, ooc = 'both', minLevel = 1, target = { rule = 'self' },
              when = { { cond = 'self_has_status', args = { effect = 'POISON' } } }, action = { type = 'use_item', args = { item = 'ANTIDOTE' } } }),
    }
    for _, r in ipairs(ITEM_ROWS) do ROWS[#ROWS + 1] = r end
    for _, set in ipairs({ 'Intermediate', 'Advanced' }) do
        for i = #ITEM_ROWS, 1, -1 do table.insert(TIERS[set], TIERS[set][1] == 'ws_no_aoe' and 2 or 1, ITEM_ROWS[i].id) end
    end
end

-----------------------------------
-- DNC-PC: the player's own Dancer. A SEPARATE set (the player path reads it): stationary actions only, on what the player already has targeted. No
-- stand, no engage, no face, no pull; nothing that needs a camp, the enmity table or a pull target (those would read 'needs ...'). Automation is OFF
-- until `!gown player DNC on`. Waltzes, Sambas, a Step, the weapon skill (OFF). The Flourishes are left out: the client cannot count Finishing Moves.
-----------------------------------
ROWS[#ROWS + 1] = { id = 'sc_partner', label = 'Self: always > Skillchain with the party', on = true, minLevel = 1, ooc = 'both', cat = 'ws',
    line = 'Self|always|Skillchain with the party', help = { 'Weapon skills are picked and timed to chain with the party.', 'Follows the chain on the foe; off = she picks and times her own.' },
    targetText = 'Self', conditionSentence = 'always', actionName = 'Skillchain with the party',
    helpLeft = 'Weapon skills are picked and timed to chain with the party.', helpRight = 'Follows the chain on the foe; off = she picks and times her own.',
    target = { rule = 'self' }, when = {}, action = { type = 'sc_partner', args = {} } }
for _, ids in pairs(TIERS) do table.insert(ids, 2, 'sc_partner') end

local PC_ROWS = {
    row('waltz_cure_iii', 'heal', 'Ally (lowest HP)|HP < 40%|Curing Waltz III', 'Target an ally with less than 40% HP.', 'Restores a good amount of HP (500 TP).',
        { on = true, minLevel = 45, keys = { hp = 40 }, target = { rule = 'ally_lowest_hp', args = { range = 8 } },
          when = { { cond = 'hp_below', args = { n = '@hp' } }, tp(500) }, action = { type = 'use_ability', args = { ability = 'CURING_WALTZ_III' } } }),
    row('waltz_cure', 'heal', 'Ally (lowest HP)|HP < 50%|Curing Waltz', 'Target an ally with less than 50% HP.', 'Restores a little HP (200 TP).',
        { on = true, minLevel = 15, keys = { hp = 50 }, target = { rule = 'ally_lowest_hp', args = { range = 8 } },
          when = { { cond = 'hp_below', args = { n = '@hp' } }, tp(200) }, action = { type = 'use_ability', args = { ability = 'CURING_WALTZ' } } }),
    row('waltz_party', 'heal', 'Party|3+ allies HP < 75%|Divine Waltz', 'Target the party when 3 or more allies have less than 75% HP.',
        'Heals every member near you with Divine Waltz.',
        { on = true, minLevel = 25, target = { rule = 'party_area' }, when = { { cond = 'party_hurt_3_75' }, tp(400) },
          action = { type = 'use_ability', args = { ability = 'DIVINE_WALTZ' } } }),
    row('waltz_healing', 'heal', 'Self|status = Curable|Healing Waltz', 'Target yourself when you have a curable status.', 'Removes a status effect from you.',
        { on = true, ooc = 'both', minLevel = 35, target = { rule = 'self' }, when = { { cond = 'status_curable' }, tp(200) },
          action = { type = 'use_ability', args = { ability = 'HEALING_WALTZ' } } }),
    row('samba_haste', 'buff', 'Self|lacks Haste Samba|Haste Samba', 'Target yourself when you lack Haste Samba.', 'Raises your attack speed for a few minutes.',
        { on = true, minLevel = 45, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'HASTE_SAMBA' } }, { cond = 'missing_status', args = { effect = 'DRAIN_SAMBA' }, guard = true },
                   { cond = 'missing_status', args = { effect = 'ASPIR_SAMBA' }, guard = true }, { cond = 'in_combat', guard = true }, tp(350) },
          action = { type = 'use_ability', args = { ability = 'HASTE_SAMBA' } } }),
    row('samba_drain', 'buff', 'Self|lacks Drain Samba|Drain Samba', 'Target yourself when you lack Drain Samba.', 'Your hits drain HP from the foe.',
        { on = true, minLevel = 5, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'DRAIN_SAMBA' } }, { cond = 'missing_status', args = { effect = 'HASTE_SAMBA' }, guard = true },
                   { cond = 'missing_status', args = { effect = 'ASPIR_SAMBA' }, guard = true }, { cond = 'in_combat', guard = true }, tp(100) },
          action = { type = 'use_ability', args = { ability = 'DRAIN_SAMBA' } } }),
    row('step_box', 'enfeeble', 'Foe|lacks Finishing Moves|Box Step', 'Target the foe the party leader attacks while you have no Finishing Move.',
        'Dances a Box Step: lowers the foe defense and builds a Finishing Move.',
        { on = false, minLevel = 30, target = { rule = 'foe' },
          when = { { cond = 'missing_status', args = { effect = 'FINISHING_MOVE_1' } }, { cond = 'missing_status', args = { effect = 'FINISHING_MOVE_2' }, guard = true },
                   { cond = 'missing_status', args = { effect = 'FINISHING_MOVE_3' }, guard = true }, { cond = 'missing_status', args = { effect = 'FINISHING_MOVE_4' }, guard = true },
                   { cond = 'missing_status', args = { effect = 'FINISHING_MOVE_5' }, guard = true }, tp(100) },
          action = { type = 'use_ability', args = { ability = 'BOX_STEP' } } }),
    row('saber_dance', 'buff', 'Self|lacks Saber Dance|Saber Dance', 'Target yourself when you lack Saber Dance.', 'Doubles your attacks but drains your TP.',
        { on = false, minLevel = 75, target = { rule = 'self' },
          when = { { cond = 'missing_status', args = { effect = 'SABER_DANCE' } }, { cond = 'in_combat', guard = true } },
          action = { type = 'use_ability', args = { ability = 'SABER_DANCE' } } }),
    row('ws', 'ws', 'Foe|TP >= 1000|Weapon skill (best)', 'Target the foe the party leader attacks with 1000 or more TP.', 'Uses the strongest weapon skill you have.',
        { on = true, minLevel = 1, keys = { tp = 1000 }, target = { rule = 'foe' }, when = { { cond = 'tp_at_least', args = { n = '@tp' } } },
          action = { type = 'weapon_skill', args = { ws = 'BEST', skill = 'DAGGER', ladder = {
              { 'EVISCERATION', 230 }, { 'SHARK_BITE', 225 }, { 'DANCING_EDGE', 200 }, { 'VIPER_BITE', 100 }, { 'GUST_SLASH', 40 }, { 'WASP_STING', 5 } } } } }),
}

local PC_TIERS = {
    Beginner = { 'waltz_cure', 'samba_drain', 'ws' },
    Intermediate = { 'waltz_cure_iii', 'waltz_cure', 'waltz_healing', 'samba_haste', 'samba_drain', 'ws', 'step_box' },
    Advanced = { 'waltz_cure_iii', 'waltz_cure', 'waltz_party', 'waltz_healing', 'samba_haste', 'samba_drain', 'ws', 'step_box', 'saber_dance' },
}

-- Never Use and the item lines of the PC list: the same lines as the mate list. Never Use is the first, ON line (where the list has a weapon skill line);
-- the item lines are OFF, Standard and Full only, from your own bag (the client types /item, no chat line).
do
    local function copy(t)
        if type(t) ~= 'table' then return t end
        local o = {}
        for k, v in pairs(t) do o[k] = copy(v) end
        return o
    end

    local first = true
    if first then
        PC_ROWS[#PC_ROWS + 1] = copy(ROWS[1])
        for _, ids in pairs(PC_TIERS) do table.insert(ids, 1, 'ws_no_aoe') end
    end
    for _, r in ipairs(ITEM_ROWS) do PC_ROWS[#PC_ROWS + 1] = copy(r) end
    for _, set in ipairs({ 'Intermediate', 'Advanced' }) do
        for i = #ITEM_ROWS, 1, -1 do table.insert(PC_TIERS[set], first and 2 or 1, ITEM_ROWS[i].id) end
    end
end

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
