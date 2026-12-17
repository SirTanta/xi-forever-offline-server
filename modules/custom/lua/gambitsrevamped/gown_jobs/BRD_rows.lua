-----------------------------------
-- Gambits Revamped: the Bard as DATA. Every row is a gambit line: Target + Conditions + Action from the fixed vocabulary in gown_rows.lua.
-- NEW SETS (docs/GAMBIT_CONDENSE_PROPOSAL.md, BRD): the three tiers (data keys Beginner / Intermediate / Advanced, shown as Starter / Standard / Full)
-- carry the proposal's lists. A visible row is Target + ONE condition + Action: the FIRST entry of `when` is that visible condition, every further
-- entry carries hidden = true (an internal test the engine still needs today; the merge step moves them into the actions). Rows with
-- group = 'guard' are internal (the casting/walking wait, the song trips, the standing sub-rows): the UI hides them, and they stay in the tiers
-- so the Bard acts exactly as before. gown_jobs/BRD.lua builds the tier tables from this file through the interpreter. Nothing here is code: to
-- add a Bard row, add a table to ROWS and its id to the tiers that should run it.
--   target  = who the action is about:  self | ally_tank | ally_healer | ally_caster | foe
--   when    = every condition must hold: phase_is, party_lacks, caster_mp_under, casting_or_walking, trip_over, ballad_trip, in_combat,
--             master_moving, others_lack_speed, last_sung_over, song_slots   (neg = true flips one)
--   action  = song | stand | wait | begin_trip | end_trip | family | eat_food
-- the player's order, like real gambits: top to bottom, the first row that passes acts. A row with `when` only counts while it is true.
-----------------------------------
local ROWS = {
    -- food (eaten when a fight starts, not at spawn), split in two lines (proposal): one when
    -- the fight starts, one when the camp starts. The row only acts once her food has worn off (the FOOD effect is gone AND the last meal's own
    -- duration has run out); that test is hidden until the Eat food action skips itself. Never at spawn, load, recall or idle.
    { id = 'eat_food_fight', label = 'Eat food when a fight starts', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } }, { cond = 'food_worn_off', hidden = true } },
      action = { type = 'eat_food' } },
    { id = 'eat_food_camp', label = 'Eat food when the camp starts', on = true, ooc = 'both', minLevel = 1, keys = { power = 0 },
      target = { rule = 'self' },
      when = { { cond = 'camp_started' }, { cond = 'food_worn_off', hidden = true } },
      action = { type = 'eat_food' } },

    -- BRD-1 (decided 2026-11-27): she stands where the stock Trust AI puts her (MID_RANGE, 6 yalms from the foe) and a song reaches whoever is near. The old walk rows
    -- (reach_fighters, backline_line, end_minuet_trip, minuet_trip) are gone from the lists; xk_ready.lua keeps their ids as tombstones, so an old saved profile cannot bring them back.
    -- BRD-1 left her spot to the STOCK controller, and that is what did not settle: TRUST_DISTANCE = MID_RANGE is a DISTANCE, not a spot, so the
    -- controller paths her to the 6 yalm ring of the foe EVERY tick (conf_p1 POSN_back: 1.9 walk starts a minute) and she drifts inside 4 yalms on the way. A row
    -- that owns a spot holds her (the stand action writes the hold, TRUST_DISTANCE NO_MOVE, so the controller leaves her alone), but a spot would also make her
    -- WALK there, and BRD-1 says she never walks. The movement setting 'stay' is the third way: it writes the same hold through the guarded writer and never
    -- walks of ours, so she stands still where the party put her and the controller keeps its hands off her.
    -- (the setting rides on the song rows: the row that always passes (sing_minuet, its only condition is the party) is the one that holds her every tick)
    -- (positioning, the owner's live test: she did not move at all) the song rows now carry the spot 'song_back': in a fight she stands on the party axis (foe -> tank) on the
    -- side of the healers, opposite the damage dealers, 1.5 yalms beyond the farthest healer and pulled in until every member is inside 9.5 yalms (gown_stand.lua
    -- ST.bardBack). Out of a fight there is no spot: the stock follow keeps her. The song waits for the walk (timeout 10 s, then she sings from where she stands).

    -- one action at a time: while a cast is going or she is walking, later rows wait (engine guard, always on, hidden in the UI)
    { id = 'wait_cast', group = 'guard', label = 'Wait while casting or walking (one action at a time)',
      target = { rule = 'self' },
      when = { { cond = 'casting_or_walking' } },
      action = { type = 'wait' } },

    -- the Squad Tactician's picks (gown_jobs/BRD_vocab.lua): switch the line off and she sings only her own
    { id = 'tactician', label = "Tactician: follow its song and buff picks",
      target = { rule = 'self' }, when = { { cond = 'in_party' } }, action = { type = 'tactician' } },

    -- Pianissimo: a caster low on MP gets Ballad by themselves when an area Ballad would also land on the fighters, or would not reach them
    { id = 'ballad_one', label = 'Mage low on MP: Pianissimo > Ballad II on them (Ballad before 55)', minLevel = 25, keys = { mp = 75 },
      target = { rule = 'ally_caster' }, when = { { cond = 'in_party' } }, action = { type = 'song_one', args = { song = 'BALLAD', mp = 75 } } },

    -- the Paladin gets March and Ballad II from 55: one at a time by Pianissimo, since he stands among the fighters
    { id = 'tank_march', label = 'Paladin lacks March: Pianissimo > March on them (BRD 55+)', ooc = 'both', minLevel = 55,
      target = { rule = 'ally_tank' }, when = { { cond = 'in_party' } }, action = { type = 'song_one', args = { song = 'MARCH', job = 7 } } },
    { id = 'tank_ballad', label = "Paladin lacks Ballad: Pianissimo > Mage's Ballad II on them (BRD 55+)", ooc = 'both', minLevel = 55,
      target = { rule = 'ally_tank' }, when = { { cond = 'in_party' } }, action = { type = 'song_one', args = { song = 'BALLAD', job = 7 } } },

    -- waiting between fights, or healing: Ballad stays on the casters while their MP is not full. Never while the master is on the move
    -- (that is Mazurka's time)
    { id = 'ballad_rest', label = 'Waiting or resting: keep Ballad II on mages low on MP (Ballad before 55)', ooc = true, keys = { mp = 90 },
      target = { rule = 'ally_caster' },
      when = { { cond = 'in_combat', args = { foe = true }, neg = true },
               { cond = 'on_the_move', args = { key = 'moving', default = 3 }, neg = true, hidden = true },
               { cond = 'party_lacks', args = { who = 'caster', song = 'BALLAD' } } },
      action = { type = 'song', args = { song = 'BALLAD' } } },

    { id = 'ballad_rest_two', label = "Waiting or resting: add Mage's Ballad on top of Ballad II (BRD 55+)", ooc = true, minLevel = 55, keys = { mp = 90 },
      target = { rule = 'ally_caster' },
      when = { { cond = 'in_combat', args = { foe = true }, neg = true },
               { cond = 'on_the_move', args = { key = 'moving', default = 3 }, neg = true, hidden = true },
               { cond = 'party_lacks', args = { who = 'caster', song = 'BALLAD1' } } },
      action = { type = 'song', args = { song = 'BALLAD1' } } },

    -- the two hour ability: off until switched on, it is not spent without being asked
    { id = 'soul_voice', label = 'In combat: Soul Voice', on = false, minLevel = 1, target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } }, action = { type = 'soul_voice' } },

    -- BRD-3 (decided 2026-11-27): Minuet is sung whether or not a caster is in reach: the song lands on everyone near, no hidden blocker, no trip. Every party
    -- kind of the stock rule has it. A caster who may not hold it (two song slots) is simply not counted as lacking it.
    -- the movement setting 'stay': she stands where the party put her and the engine holds her there (NO_MOVE), so the stock controller does not
    -- path her to the 6 yalm ring of the foe every tick. This row always passes (its only condition is the party), so it holds her every tick.
    { id = 'sing_minuet', label = 'Sing Minuet for fighters',
      target = { rule = 'self' }, when = { { cond = 'in_party' } },
      pos = { spot = 'song_back', yalms = 1.5, timeout = 10, cover = 'fighters' },
      action = { type = 'song', args = { song = 'MINUET' } } },

    -- BRD-2 (decided 2026-11-27): the default songs follow the stock rule by party kind: March is for a melee party (the caster and no-healer parties of the stock rule do not sing it)
    { id = 'sing_march', label = 'Sing March whenever you lack it',
      target = { rule = 'self' }, when = { { cond = 'in_party' }, { cond = 'party_kind', args = { kinds = { 'melee' } }, hidden = true } },
      pos = { spot = 'song_back', yalms = 1.5, timeout = 10 }, action = { type = 'song', args = { song = 'MARCH' } } },

    -- Ballad is for everyone who uses MP (the bard only sang it when an ally's MP was low): the line fires whenever one lacks it, refreshed before it wears off.
    -- The old MP gate stays as a setting (mp, default 0 = no gate): !gown set <slot> sing_ballad mp <percent>
    { id = 'sing_ballad', label = "Mage lacks Ballad > Mage's Ballad II (Ballad before 55)", keys = { mp = 75 },
      target = { rule = 'ally_caster' },
      -- (positioning, the owner's live test: she sang March but never Ballad) the hidden party_kind 'caster' test is gone: in a party with a WHM and a BLM beside the melee the kind is
      -- 'melee' and Ballad never went out. Ballad now goes to any mage whose MP is at or under 75 percent (the setting mp, 0 = no gate) and who lacks it.
      when = { { cond = 'party_lacks', args = { who = 'caster', song = 'BALLAD' } }, { cond = 'in_party', hidden = true } },
      -- (round 14: the Bard must stand further back for Ballad) Mage's Ballad is for the casters, who stand behind the damage dealers: its spot covers WHM and BLM first
      -- (cover = 'casters'); March and Minuet keep the spot that covers the tank and the melee first.
      pos = { spot = 'song_back', yalms = 1.5, timeout = 10, cover = 'casters' },
      action = { type = 'song', args = { song = 'BALLAD' } } },

    -- two Ballads on the mages from level 55: Ballad II from the line above, plain Ballad from this one (March gives up its place on them)
    { id = 'sing_ballad_two', label = "Mage has Ballad II only > add Mage's Ballad (BRD 55+)", minLevel = 55, keys = { mp = 75 },
      target = { rule = 'ally_caster' },
      when = { { cond = 'party_lacks', args = { who = 'caster', song = 'BALLAD1' } }, { cond = 'in_party', hidden = true } },
      pos = { spot = 'song_back', yalms = 1.5, timeout = 10, cover = 'casters' },
      action = { type = 'song', args = { song = 'BALLAD1' } } },

    -- U2 (additive): movement speed out of combat, in town and outdoors, every tier. Best mazurka by level/unlock:
    -- Chocobo Mazurka (BRD 73) else Raptor Mazurka (BRD 37; TOAU content, level only here). Only while nobody but the Bard has MAZURKA and the
    -- master is moving (setting `moving`, seconds since the master last moved, default 3). Never in combat. A song that landed on the Bard only
    -- is tried again, but not before 40 s. The visible condition is "not in combat" (proposal); the rest is hidden until the action absorbs it.
    { id = 'travel_speed', label = 'On the move (no camp): sing Mazurka out of combat', on = true,
      ooc = true, town = true, minLevel = 37, keys = { moving = 3 },
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true }, neg = true },        -- (round 8b) a foe on one of us is a fight, engaged or not
               { cond = 'in_party', hidden = true },
               { cond = 'on_the_move', args = { key = 'moving', default = 3 }, hidden = true },   -- never in camp
               { cond = 'others_lack_speed', hidden = true },
               { cond = 'last_sung_over', args = { var = 'GOWN_LAST_MAZURKA', seconds = 40 }, hidden = true } },
      action = { type = 'family', args = { spells = { 'CHOCOBO_MAZURKA', 'RAPTOR_MAZURKA' }, mark = 'GOWN_LAST_MAZURKA' } } },

    -- THE STOCK FOE SONGS. The stock Squads Bard pulls with a song when asked: Battlefield Elegy from level 39 and Carnage Elegy at
    -- 59 (the best she knows), Foe Requiem from level 7 (six tiers). Both songs land on the FOE (the party's target), only while that foe
    -- does not have the effect yet (the stock NOT_STATUS ELEGY / REQUIEM), and at most once every 30 s (the stock retry).
    -- Both rows ship OFF by default: a Bard that sings Elegy and Requiem on every foe changes the fight, so the player switches them on.
    -- elegy_foe first, requiem_foe after it (the stock order: Elegy then Requiem).
    -- The words are the Bard's own (gown_jobs/BRD_vocab.lua): missing_status on the target and sing_foe (a song cast AT the foe; the Core
    -- `song` action sings on herself and the song lands on everyone in reach).
    { id = 'elegy_foe', label = "Foe: lacks Elegy > Battlefield Elegy (best known)", on = false, minLevel = 39, cat = 'song',
      targetText = 'Foe',
      conditionSentence = 'lacks Elegy',
      actionName = 'Battlefield Elegy (best known)',
      target = { rule = 'foe' },
      when = { { cond = 'missing_status', args = { effect = 'ELEGY' } }, { cond = 'in_combat', args = { foe = true }, hidden = true } },
      action = { type = 'sing_foe', args = { spells = { 'CARNAGE_ELEGY', 'BATTLEFIELD_ELEGY' }, retry = 30 } } },
    -- Magic Finale (learned at 33): takes a buff off the foe. After every song row in the sets (a song that is due goes first), only once the tank holds the foe
    -- (hate_stable, like the Thief), and not under a MP floor (a percent, the setting `mp_floor`). Once per 12 s at most (retry).
    { id = 'dispel_foe', label = "Foe: has a buff > Magic Finale", on = true, minLevel = 33, cat = 'song', keys = { mp_floor = 40, wait = 3 },
      targetText = 'Foe',
      conditionSentence = 'has a buff',
      actionName = 'Magic Finale',
      target = { rule = 'foe' },
      when = { { cond = 'foe_buffed' }, { cond = 'in_combat', args = { foe = true }, hidden = true },
               { cond = 'hate_stable', args = { who = 'tank', level = 'A', key = 'wait', default = 3, margin_pct = 10 }, guard = true },
               { cond = 'self_mp_below', args = { key = 'mp_floor', default = 40 }, neg = true, guard = true } },
      action = { type = 'sing_foe', args = { spells = { 'MAGIC_FINALE' }, retry = 12 } } },
    { id = 'requiem_foe', label = "Foe: lacks Requiem > Foe Requiem (best known)", on = false, minLevel = 7, cat = 'song',
      targetText = 'Foe',
      conditionSentence = 'lacks Requiem',
      actionName = 'Foe Requiem (best known)',
      target = { rule = 'foe' },
      when = { { cond = 'missing_status', args = { effect = 'REQUIEM' } }, { cond = 'in_combat', args = { foe = true }, hidden = true } },
      action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM_VI', 'FOE_REQUIEM_V', 'FOE_REQUIEM_IV', 'FOE_REQUIEM_III', 'FOE_REQUIEM_II', 'FOE_REQUIEM' }, retry = 30 } } },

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

-- the tiers: ids, in order (guard rows are hidden in the UI and kept so the engine acts as before). All three tiers run the same walk and song lines:
--   reach_fighters (waits while a caster still needs Ballad), backline_line, the Minuet trip guards, then eat x2, Ballad, March, Minuet, Mazurka.
--   Ballad first (stand behind the mages), then the walk to the fighters for March and Minuet, then back to the mages; Minuet from behind the foe when a mage
--   stands in reach (the trip). The Standard and Full sets add the item lines at their head (below).
-- Ballad is for everyone who uses MP (the mage jobs and the PLD, DRK, BLU), at any MP (setting mp 0 = no gate), refreshed before it wears off.
-- the song rows carry the movement setting 'stay' (she stands where the party put her and the engine holds her there), so the Bard needs no
-- walk row of her own: BRD-1 retired the four walk rows and they stay retired.
-- The two stock foe songs come last: they are OFF by default, so they never take her song turn unless the player switches them on, and when they
-- do run they must not sing before her buff songs.
local TIERS = {
    Beginner = { 'ko_hold', 'ko_back_off', 'wait_cast', 'tactician', 'eat_food_fight', 'eat_food_camp', 'ballad_one', 'tank_march', 'tank_ballad', 'ballad_rest', 'ballad_rest_two', 'sing_ballad', 'sing_ballad_two', 'sing_march', 'sing_minuet', 'travel_speed', 'elegy_foe', 'requiem_foe' },
    Intermediate = { 'ko_hold', 'ko_back_off', 'wait_cast', 'tactician', 'ballad_one', 'tank_march', 'tank_ballad', 'ballad_rest', 'ballad_rest_two', 'sing_ballad', 'sing_ballad_two', 'eat_food_fight', 'eat_food_camp', 'sing_march', 'sing_minuet', 'travel_speed', 'elegy_foe', 'requiem_foe', 'dispel_foe', 'soul_voice' },
    Advanced = { 'ko_hold', 'ko_back_off', 'wait_cast', 'tactician', 'ballad_one', 'tank_march', 'tank_ballad', 'ballad_rest', 'ballad_rest_two', 'sing_ballad', 'sing_ballad_two', 'eat_food_fight', 'eat_food_camp', 'sing_march', 'sing_minuet', 'travel_speed', 'elegy_foe', 'requiem_foe', 'dispel_foe', 'soul_voice' },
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

-- THE SONG CATALOG ("it is missing a lot of songs"): one line per song she can learn up to level 75, so the action list offers every song by name (Mage's Ballad and
-- Ballad II apart, Sword and Blade Madrigal apart, Archer's and Hunter's Prelude, every Etude, Carol, Threnody, Paeon, Minne and so on). OFF, and in none of the three sets:
-- they exist to be picked in the editor. Generated from the engine's spell table (gown_common.lua SPELL, BRD column); foe songs sing at the foe (sing_foe).
do
    local SONG_ROWS = {
        { id = 'song_knights_minne', label = "Self: sing Knight's Minne", on = false, minLevel = 1, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Knight's Minne",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'KNIGHTS_MINNE' } } } },
        { id = 'song_valor_minuet', label = "Self: sing Valor Minuet", on = false, minLevel = 3, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Valor Minuet",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VALOR_MINUET' } } } },
        { id = 'song_armys_paeon', label = "Self: sing Army's Paeon", on = false, minLevel = 5, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Army's Paeon",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ARMYS_PAEON' } } } },
        { id = 'song_foe_requiem', label = "Foe: sing Foe Requiem", on = false, minLevel = 7, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Requiem",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM' } } } },
        { id = 'song_herb_pastoral', label = "Self: sing Herb Pastoral", on = false, minLevel = 9, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Herb Pastoral",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'HERB_PASTORAL' } } } },
        { id = 'song_light_threnody', label = "Foe: sing Light Threnody", on = false, minLevel = 10, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Light Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'LIGHT_THRENODY' } } } },
        { id = 'song_sword_madrigal', label = "Self: sing Sword Madrigal", on = false, minLevel = 11, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Sword Madrigal",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SWORD_MADRIGAL' } } } },
        { id = 'song_dark_threnody', label = "Foe: sing Dark Threnody", on = false, minLevel = 12, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Dark Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'DARK_THRENODY' } } } },
        { id = 'song_sheepfoe_mambo', label = "Self: sing Sheepfoe Mambo", on = false, minLevel = 13, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Sheepfoe Mambo",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SHEEPFOE_MAMBO' } } } },
        { id = 'song_earth_threnody', label = "Foe: sing Earth Threnody", on = false, minLevel = 14, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Earth Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'EARTH_THRENODY' } } } },
        { id = 'song_armys_paeon_ii', label = "Self: sing Army's Paeon II", on = false, minLevel = 15, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Army's Paeon II",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ARMYS_PAEON_II' } } } },
        { id = 'song_foe_lullaby', label = "Foe: sing Foe Lullaby", on = false, minLevel = 16, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Lullaby",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_LULLABY' } } } },
        { id = 'song_water_threnody', label = "Foe: sing Water Threnody", on = false, minLevel = 16, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Water Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'WATER_THRENODY' } } } },
        { id = 'song_foe_requiem_ii', label = "Foe: sing Foe Requiem II", on = false, minLevel = 17, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Requiem II",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM_II' } } } },
        { id = 'song_wind_threnody', label = "Foe: sing Wind Threnody", on = false, minLevel = 18, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Wind Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'WIND_THRENODY' } } } },
        { id = 'song_scops_operetta', label = "Self: sing Scop's Operetta", on = false, minLevel = 19, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Scop's Operetta",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SCOPS_OPERETTA' } } } },
        { id = 'song_fire_threnody', label = "Foe: sing Fire Threnody", on = false, minLevel = 20, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Fire Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FIRE_THRENODY' } } } },
        { id = 'song_knights_minne_ii', label = "Self: sing Knight's Minne II", on = false, minLevel = 21, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Knight's Minne II",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'KNIGHTS_MINNE_II' } } } },
        { id = 'song_enchanting_etude', label = "Self: sing Enchanting Etude", on = false, minLevel = 22, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Enchanting Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ENCHANTING_ETUDE' } } } },
        { id = 'song_ice_threnody', label = "Foe: sing Ice Threnody", on = false, minLevel = 22, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Ice Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ICE_THRENODY' } } } },
        { id = 'song_valor_minuet_ii', label = "Self: sing Valor Minuet II", on = false, minLevel = 23, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Valor Minuet II",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VALOR_MINUET_II' } } } },
        { id = 'song_lightning_threnody', label = "Foe: sing Lightning Threnody", on = false, minLevel = 24, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Lightning Threnody",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'LIGHTNING_THRENODY' } } } },
        { id = 'song_spirited_etude', label = "Self: sing Spirited Etude", on = false, minLevel = 24, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Spirited Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SPIRITED_ETUDE' } } } },
        { id = 'song_mages_ballad', label = "Self: sing Mage's Ballad", on = false, minLevel = 25, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Mage's Ballad",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'MAGES_BALLAD' } } } },
        { id = 'song_learned_etude', label = "Self: sing Learned Etude", on = false, minLevel = 26, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Learned Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'LEARNED_ETUDE' } } } },
        { id = 'song_horde_lullaby', label = "Foe: sing Horde Lullaby", on = false, minLevel = 27, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Horde Lullaby",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'HORDE_LULLABY' } } } },
        { id = 'song_quick_etude', label = "Self: sing Quick Etude", on = false, minLevel = 28, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Quick Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'QUICK_ETUDE' } } } },
        { id = 'song_advancing_march', label = "Self: sing Advancing March", on = false, minLevel = 29, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Advancing March",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ADVANCING_MARCH' } } } },
        { id = 'song_vivacious_etude', label = "Self: sing Vivacious Etude", on = false, minLevel = 30, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Vivacious Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VIVACIOUS_ETUDE' } } } },
        { id = 'song_hunters_prelude', label = "Self: sing Hunter's Prelude", on = false, minLevel = 31, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Hunter's Prelude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'HUNTERS_PRELUDE' } } } },
        { id = 'song_dextrous_etude', label = "Self: sing Dextrous Etude", on = false, minLevel = 32, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Dextrous Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'DEXTROUS_ETUDE' } } } },
        { id = 'song_fowl_aubade', label = "Self: sing Fowl Aubade", on = false, minLevel = 33, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Fowl Aubade",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOWL_AUBADE' } } } },
        { id = 'song_sinewy_etude', label = "Self: sing Sinewy Etude", on = false, minLevel = 34, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Sinewy Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SINEWY_ETUDE' } } } },
        { id = 'song_armys_paeon_iii', label = "Self: sing Army's Paeon III", on = false, minLevel = 35, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Army's Paeon III",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ARMYS_PAEON_III' } } } },
        { id = 'song_light_carol', label = "Self: sing Light Carol", on = false, minLevel = 36, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Light Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'LIGHT_CAROL' } } } },
        { id = 'song_foe_requiem_iii', label = "Foe: sing Foe Requiem III", on = false, minLevel = 37, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Requiem III",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM_III' } } } },
        { id = 'song_raptor_mazurka', label = "Self: sing Raptor Mazurka", on = false, minLevel = 37, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Raptor Mazurka",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'RAPTOR_MAZURKA' } } } },
        { id = 'song_earth_carol', label = "Self: sing Earth Carol", on = false, minLevel = 38, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Earth Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'EARTH_CAROL' } } } },
        { id = 'song_battlefield_elegy', label = "Foe: sing Battlefield Elegy", on = false, minLevel = 39, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Battlefield Elegy",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'BATTLEFIELD_ELEGY' } } } },
        { id = 'song_water_carol', label = "Self: sing Water Carol", on = false, minLevel = 40, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Water Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'WATER_CAROL' } } } },
        { id = 'song_knights_minne_iii', label = "Self: sing Knight's Minne III", on = false, minLevel = 41, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Knight's Minne III",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'KNIGHTS_MINNE_III' } } } },
        { id = 'song_wind_carol', label = "Self: sing Wind Carol", on = false, minLevel = 42, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Wind Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'WIND_CAROL' } } } },
        { id = 'song_valor_minuet_iii', label = "Self: sing Valor Minuet III", on = false, minLevel = 43, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Valor Minuet III",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VALOR_MINUET_III' } } } },
        { id = 'song_fire_carol', label = "Self: sing Fire Carol", on = false, minLevel = 44, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Fire Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FIRE_CAROL' } } } },
        { id = 'song_armys_paeon_iv', label = "Self: sing Army's Paeon IV", on = false, minLevel = 45, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Army's Paeon IV",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ARMYS_PAEON_IV' } } } },
        { id = 'song_ice_carol', label = "Self: sing Ice Carol", on = false, minLevel = 46, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Ice Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ICE_CAROL' } } } },
        { id = 'song_foe_requiem_iv', label = "Foe: sing Foe Requiem IV", on = false, minLevel = 47, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Requiem IV",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM_IV' } } } },
        { id = 'song_lightning_carol', label = "Self: sing Lightning Carol", on = false, minLevel = 48, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Lightning Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'LIGHTNING_CAROL' } } } },
        { id = 'song_goblin_gavotte', label = "Self: sing Goblin Gavotte", on = false, minLevel = 49, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Goblin Gavotte",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'GOBLIN_GAVOTTE' } } } },
        { id = 'song_dark_carol', label = "Self: sing Dark Carol", on = false, minLevel = 50, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Dark Carol",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'DARK_CAROL' } } } },
        { id = 'song_blade_madrigal', label = "Self: sing Blade Madrigal", on = false, minLevel = 51, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Blade Madrigal",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'BLADE_MADRIGAL' } } } },
        { id = 'song_dragonfoe_mambo', label = "Self: sing Dragonfoe Mambo", on = false, minLevel = 53, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Dragonfoe Mambo",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'DRAGONFOE_MAMBO' } } } },
        { id = 'song_gold_capriccio', label = "Self: sing Gold Capriccio", on = false, minLevel = 54, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Gold Capriccio",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'GOLD_CAPRICCIO' } } } },
        { id = 'song_mages_ballad_ii', label = "Self: sing Mage's Ballad II", on = false, minLevel = 55, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Mage's Ballad II",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'MAGES_BALLAD_II' } } } },
        { id = 'song_shining_fantasia', label = "Self: sing Shining Fantasia", on = false, minLevel = 56, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Shining Fantasia",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SHINING_FANTASIA' } } } },
        { id = 'song_foe_requiem_v', label = "Foe: sing Foe Requiem V", on = false, minLevel = 57, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Requiem V",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM_V' } } } },
        { id = 'song_carnage_elegy', label = "Foe: sing Carnage Elegy", on = false, minLevel = 59, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Carnage Elegy",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'CARNAGE_ELEGY' } } } },
        { id = 'song_victory_march', label = "Self: sing Victory March", on = false, minLevel = 60, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Victory March",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VICTORY_MARCH' } } } },
        { id = 'song_knights_minne_iv', label = "Self: sing Knight's Minne IV", on = false, minLevel = 61, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Knight's Minne IV",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'KNIGHTS_MINNE_IV' } } } },
        { id = 'song_bewitching_etude', label = "Self: sing Bewitching Etude", on = false, minLevel = 62, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Bewitching Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'BEWITCHING_ETUDE' } } } },
        { id = 'song_valor_minuet_iv', label = "Self: sing Valor Minuet IV", on = false, minLevel = 63, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Valor Minuet IV",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VALOR_MINUET_IV' } } } },
        { id = 'song_logical_etude', label = "Self: sing Logical Etude", on = false, minLevel = 64, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Logical Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'LOGICAL_ETUDE' } } } },
        { id = 'song_armys_paeon_v', label = "Self: sing Army's Paeon V", on = false, minLevel = 65, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Army's Paeon V",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ARMYS_PAEON_V' } } } },
        { id = 'song_sage_etude', label = "Self: sing Sage Etude", on = false, minLevel = 66, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Sage Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SAGE_ETUDE' } } } },
        { id = 'song_foe_requiem_vi', label = "Foe: sing Foe Requiem VI", on = false, minLevel = 67, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Requiem VI",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_REQUIEM_VI' } } } },
        { id = 'song_swift_etude', label = "Self: sing Swift Etude", on = false, minLevel = 68, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Swift Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'SWIFT_ETUDE' } } } },
        { id = 'song_puppets_operetta', label = "Self: sing Puppet's Operetta", on = false, minLevel = 69, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Puppet's Operetta",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'PUPPETS_OPERETTA' } } } },
        { id = 'song_vital_etude', label = "Self: sing Vital Etude", on = false, minLevel = 70, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Vital Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'VITAL_ETUDE' } } } },
        { id = 'song_archers_prelude', label = "Self: sing Archer's Prelude", on = false, minLevel = 71, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Archer's Prelude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ARCHERS_PRELUDE' } } } },
        { id = 'song_goddesss_hymnus', label = "Self: sing Goddess's Hymnus", on = false, minLevel = 71, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Goddess's Hymnus",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'GODDESSS_HYMNUS' } } } },
        { id = 'song_uncanny_etude', label = "Self: sing Uncanny Etude", on = false, minLevel = 72, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Uncanny Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'UNCANNY_ETUDE' } } } },
        { id = 'song_chocobo_mazurka', label = "Self: sing Chocobo Mazurka", on = false, minLevel = 73, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Chocobo Mazurka",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'CHOCOBO_MAZURKA' } } } },
        { id = 'song_warding_round', label = "Self: sing Warding Round", on = false, minLevel = 73, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Warding Round",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'WARDING_ROUND' } } } },
        { id = 'song_herculean_etude', label = "Self: sing Herculean Etude", on = false, minLevel = 74, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Herculean Etude",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'HERCULEAN_ETUDE' } } } },
        { id = 'song_adventurers_dirge', label = "Self: sing Adventurer's Dirge", on = false, minLevel = 75, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Adventurer's Dirge",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'ADVENTURERS_DIRGE' } } } },
        { id = 'song_foe_sirvente', label = "Foe: sing Foe Sirvente", on = false, minLevel = 75, cat = 'song', ooc = 'both', targetText = 'Foe', conditionSentence = 'in a fight', actionName = "Sing Foe Sirvente",
          target = { rule = 'foe' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'FOE_SIRVENTE' } } } },
        { id = 'song_maidens_virelai', label = "Self: sing Maiden's Virelai", on = false, minLevel = 75, cat = 'song', ooc = 'both', targetText = 'Self', conditionSentence = 'always', actionName = "Sing Maiden's Virelai",
          target = { rule = 'self' },
          when = { { cond = 'in_party', hidden = true } },
          action = { type = 'sing_foe', args = { spells = { 'MAIDENS_VIRELAI' } } } },
    }
    for _, r in ipairs(SONG_ROWS) do ROWS[#ROWS + 1] = r end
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
    { id = 'sing_march', label = 'Self: lacks March > Sing March', minLevel = 29, cat = 'song', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'MARCH' } } },
      action = { type = 'cast_spell', args = { spells = { 'VICTORY_MARCH', 'ADVANCING_MARCH' } } } },
    { id = 'sing_minuet', label = 'Self: lacks Minuet > Sing Minuet', minLevel = 3, cat = 'song', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'MINUET' } } },
      action = { type = 'cast_spell', args = { spells = { 'VALOR_MINUET_IV', 'VALOR_MINUET_III', 'VALOR_MINUET_II', 'VALOR_MINUET' } } } },
    { id = 'sing_madrigal', label = 'Self: lacks Madrigal > Sing Madrigal', on = false, minLevel = 11, cat = 'song', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'missing_status', args = { effect = 'MADRIGAL' } } },
      action = { type = 'cast_spell', args = { spells = { 'BLADE_MADRIGAL', 'SWORD_MADRIGAL' } } } },
    { id = 'sing_ballad', label = 'Self: MP < 50% > Sing Ballad', minLevel = 25, cat = 'song', ooc = 'both', keys = { mp = 50 },
      target = { rule = 'self' },
      when = { { cond = 'mp_below', args = { n = '@mp' } }, { cond = 'missing_status', args = { effect = 'BALLAD' }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'MAGES_BALLAD_II', 'MAGES_BALLAD' } } } },
    { id = 'soul_voice', label = 'Self: in combat > Soul Voice', on = false, minLevel = 1, cat = 'song',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'SOUL_VOICE' } } },
    { id = 'nightingale', label = 'Self: in combat > Nightingale', on = false, minLevel = 75, cat = 'song',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'NIGHTINGALE' } } },
    { id = 'troubadour', label = 'Self: in combat > Troubadour', on = false, minLevel = 75, cat = 'song',
      target = { rule = 'self' },
      when = { { cond = 'in_combat', args = { foe = true } } },
      action = { type = 'use_ability', args = { ability = 'TROUBADOUR' } } },
    { id = 'travel_speed', label = 'Self: not in combat > Chocobo Mazurka', on = false, minLevel = 37, cat = 'song', ooc = 'both',
      target = { rule = 'self' },
      when = { { cond = 'fight_off' }, { cond = 'missing_status', args = { effect = 'MAZURKA' }, guard = true } },
      action = { type = 'cast_spell', args = { spells = { 'CHOCOBO_MAZURKA', 'RAPTOR_MAZURKA' } } } },
}

local PC_TIERS = {
    Beginner = { 'sing_march', 'sing_minuet' },
    Intermediate = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'sing_march', 'sing_minuet', 'sing_madrigal', 'sing_ballad' },
    Advanced = { 'use_hi_potion', 'use_ether', 'use_echo_drops', 'use_antidote', 'sing_march', 'sing_minuet', 'sing_madrigal', 'sing_ballad', 'soul_voice', 'nightingale', 'troubadour', 'travel_speed' },
}
-- PC-ROWS-END

return { rows = ROWS, tiers = TIERS, pc = { rows = PC_ROWS, tiers = PC_TIERS } }
