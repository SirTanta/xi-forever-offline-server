-----------------------------------
-- Gambits Revamped job file: DNC. The Dancer is data: her rows (Sambas, Steps and Flourishes on the Finishing Moves, the Waltzes, the weapon skill
-- behind the hate gate, the stand behind the foe) are written as target, condition and action tables in gown_jobs/DNC_rows.lua and built here through
-- the interpreter (gown_rows.lua), the same way as the Bard. gown_jobs/DNC_vocab.lua holds the vocabulary ids Core does not have (the shared ones are
-- in G3_pack.lua). `playerTiers` is DNC-PC, the player's own Dancer: stationary actions only, no movement, facing or engage; automation is OFF
-- until `!gown player DNC on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/DNC_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/DNC_rows')

return {
    job = 'DNC', jobId = 19,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
