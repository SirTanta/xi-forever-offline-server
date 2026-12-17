-----------------------------------
-- Gambits Revamped job file: SCH. The Scholar is data: her rows (the Arts, the cures and stratagems, Regen in the yellow, the buffs, the nukes
-- and helix behind the hate gate, Sublimation, the RDM sub lines, positioning beside the healer, the pull lines that ship OFF) are written as
-- target, condition and action tables in gown_jobs/SCH_rows.lua and built here through the interpreter (gown_rows.lua), the same way as the Bard.
-- gown_jobs/SCH_vocab.lua holds the vocabulary ids Core does not have (registered only when absent, private to this job's rows).
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/SCH_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/SCH_rows')

return {
    job = 'SCH', jobId = 20,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
