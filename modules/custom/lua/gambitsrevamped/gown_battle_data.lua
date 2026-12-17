-----------------------------------
-- Gambits Revamped: battlefield DATA (the Battlefield Gambits foundation). Pure tables, no code: gown_battle.lua reads them, gown_rows.lua builds
-- the 'Battle:' and 'Foe:' conditions from them (every value is its own line, never a free number), the Encounter section of the window shows them.
--
-- Where the facts come from (read only): the server's own scripts, scripts/battlefields/<zone>/<fight>.lua (battlefield id, time limit, essential
-- mobs), scripts/zones/<zone>/mobs/<mob>.lua (what the mob does) and scripts/enum/mob_skill.lua (the names of the mob skills).
--
-- An ENCOUNTER LIST is the `rows` of an encounter: gambit lines that stack on top of every mate's job list while the mate is inside that battlefield.
-- Encounter lines run FIRST (priority), then the camp lines, the hate lines and the job lines. A line may name `jobs` (a set of job names): it is then
-- built only for those jobs, with that job's own vocabulary (use_ability, cast_family ...). A line without `jobs` uses the core words only (say).
-----------------------------------
local D = {}

-- the values behind the menu lines (one condition id per value)
D.BOSS_HP = { 75, 50, 25, 10 }               -- Battle: boss HP < X%
D.ADDS = { 2, 3 }                            -- Battle: N adds (and `battle_adds_up` = one or more)
D.TIME_LEFT = { 300, 120, 60 }               -- Battle: time left < X seconds
D.READY_SECS = 4                             -- a mob move counts as 'readying' for this long after the mob started it
D.FORM_SECS = 15                             -- 'changed form' stays true this long after the change was seen

-- named mob moves ('Foe: readying <move>'): key = id suffix, skill = the xi.mobSkill name (scripts/enum/mob_skill.lua), label = what the menu says.
-- The skill id is resolved at run time from xi.mobSkill, so a move the server does not know is simply never true.
D.MOVES = {
    { key = 'maat_hundred_fists',   skill = 'HUNDRED_FISTS_MAAT',   label = 'Hundred Fists (Maat)' },
    { key = 'maat_asuran_fists',    skill = 'ASURAN_FISTS_MAAT',    label = 'Asuran Fists (Maat)' },
    { key = 'maat_dragon_kick',     skill = 'DRAGON_KICK_MAAT',     label = 'Dragon Kick (Maat)' },
    { key = 'maat_howling_fist',    skill = 'HOWLING_FIST_MAAT',    label = 'Howling Fist (Maat)' },
    { key = 'maat_spinning_attack', skill = 'SPINNING_ATTACK_MAAT', label = 'Spinning Attack (Maat)' },
    { key = 'maat_backhand_blow',   skill = 'BACKHAND_BLOW_MAAT',   label = 'Backhand Blow (Maat)' },
    { key = 'maat_one_ilm_punch',   skill = 'ONE_ILM_PUNCH_MAAT',   label = 'One Ilm Punch (Maat)' },
    { key = 'maat_tackle',          skill = 'TACKLE_MAAT',          label = 'Tackle (Maat)' },
    { key = 'maat_combo',           skill = 'COMBO_MAAT',           label = 'Combo (Maat)' },
}

-- named foes ('Foe: is <boss>'): key = id suffix, names = the mob names as the server writes them (case, spaces and _ are ignored when compared)
D.BOSSES = {
    { key = 'maat',      label = 'Maat',      names = { 'Maat_mnk', 'Maat' } },
    { key = 'colo_colo', label = 'Colo-colo', names = { 'Colo-colo' } },
    { key = 'furies',    label = 'Furies',    names = { 'Furies' } },
}

D.ENCOUNTERS = {
    -----------------------------------
    -- Wings of Fury: Ghelsba Outpost BCNM20 (scripts/battlefields/Ghelsba_Outpost/wings_of_fury.lua). Up to 3 players, level cap 20, 15 minutes.
    -- Essential mobs: Colo-colo (the boss: casts Drain and Poisonga) and the Furies (bats, cast Drain, can be charmed). The fight is won when both
    -- are down. No named mob moves in the scripts, so the list reads the adds, the boss and the clock.
    -----------------------------------
    {
        key = 'wings_of_fury', id = 34, name = 'Wings of Fury', where = 'Ghelsba Outpost', limit = 900, boss = 'colo_colo', addsOf = 'furies',
        phases = {},
        rows = {
            { id = 'enc_wof_adds', label = 'Say it when the Furies are up.', on = true, minLevel = 1,
              target = { rule = 'foe' },
              when = { { cond = 'battle_adds_up' } },
              action = { type = 'say', args = { topic = 'callout' } } },

            { id = 'enc_wof_cure', label = 'Cure the lowest ally when the boss is down to a quarter and an ally is hurt.', on = true, minLevel = 3,
              jobs = { WHM = true, RDM = true },
              target = { rule = 'ally_lowest_hp' },
              when = { { cond = 'battle_boss_hp_25' }, { cond = 'hp_below', args = { n = 60 }, hidden = true } },
              action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 3 } } },

            { id = 'enc_wof_time', label = 'Warn the party when two minutes are left.', on = true, minLevel = 1,
              target = { rule = 'foe' },
              when = { { cond = 'battle_time_left_120' } },
              action = { type = 'say', args = { topic = 'warning' } } },

            { id = 'enc_wof_finish', label = 'Say it when the boss is nearly down.', on = true, minLevel = 1,
              target = { rule = 'foe' },
              when = { { cond = 'foe_is_colo_colo' }, { cond = 'battle_boss_hp_25', hidden = true } },
              action = { type = 'say', args = { topic = 'finish' } } },
        },
    },

    -----------------------------------
    -- Shattering Stars, Monk (Maat's Genkai 5 fight): Balga's Dais, battlefield 101 (scripts/battlefields/Balgas_Dais/shattering_stars_mnk.lua,
    -- scripts/zones/Balgas_Dais/mobs/Maat_mnk.lua). One player, 10 minutes, no sub job. Maat cannot be killed: he yields at 20 percent HP.
    -- Hundred Fists: once, when his HP drops under a number between 60 and 65 percent. After 5 minutes in the fight he enrages (Regain 3000: he
    -- chains Asuran Fists). His other moves are Combo, Tackle, One Ilm Punch, Backhand Blow, Spinning Attack, Howling Fist and Dragon Kick.
    -- The server allows one player only: the lines below are the list a mate or a helper would run if one is ever allowed in.
    -----------------------------------
    {
        key = 'maat_mnk', id = 101, name = 'Shattering Stars (Maat, Monk)', where = "Balga's Dais", limit = 600, boss = 'maat',
        phases = { 65, 20 },          -- phase 2 = Hundred Fists is due (under 65 percent), phase 3 = he yields (under 20 percent)
        rows = {
            { id = 'enc_maat_fists', label = 'Warn the party when Maat readies Hundred Fists.', on = true, minLevel = 1,
              target = { rule = 'foe' },
              when = { { cond = 'foe_readying_maat_hundred_fists' } },
              action = { type = 'say', args = { topic = 'warning' } } },

            { id = 'enc_maat_enrage', label = 'Warn the party when he is about to enrage (five minutes left).', on = true, minLevel = 1,
              target = { rule = 'foe' },
              when = { { cond = 'battle_time_left_300' } },
              action = { type = 'say', args = { topic = 'warning' } } },

            { id = 'enc_maat_sentinel', label = 'Use Sentinel when Maat readies Asuran Fists.', on = true, minLevel = 30,
              jobs = { PLD = true },
              target = { rule = 'self' },
              when = { { cond = 'foe_readying_maat_asuran_fists' }, { cond = 'ability_ready', args = { ability = 'SENTINEL' }, hidden = true } },
              action = { type = 'use_ability', args = { ability = 'SENTINEL' } } },

            { id = 'enc_maat_dodge', label = 'Use Dodge when Maat readies Hundred Fists.', on = true, minLevel = 15,
              jobs = { MNK = true },
              target = { rule = 'self' },
              when = { { cond = 'foe_readying_maat_hundred_fists' }, { cond = 'ability_ready', args = { ability = 'DODGE' }, hidden = true } },
              action = { type = 'use_ability', args = { ability = 'DODGE' } } },

            { id = 'enc_maat_cure', label = 'Cure the lowest ally while Hundred Fists is due (phase 2).', on = true, minLevel = 3,
              jobs = { WHM = true, RDM = true },
              target = { rule = 'ally_lowest_hp' },
              when = { { cond = 'battle_phase_2' }, { cond = 'hp_below', args = { n = 70 }, hidden = true } },
              action = { type = 'cast_family', args = { family = 'CURE', pick = 'smallest_covering', cap = 4 } } },

            { id = 'enc_maat_yield', label = 'Say it when Maat is about to yield (phase 3).', on = true, minLevel = 1,
              target = { rule = 'foe' },
              when = { { cond = 'battle_phase_3' } },
              action = { type = 'say', args = { topic = 'finish' } } },
        },
    },
}

-- lookups
D.BY_KEY, D.BY_ID = {}, {}
for _, e in ipairs(D.ENCOUNTERS) do
    D.BY_KEY[e.key] = e
    D.BY_ID[e.id] = e
end

D.BOSS_BY_KEY = {}
for _, b in ipairs(D.BOSSES) do D.BOSS_BY_KEY[b.key] = b end

return D
