-----------------------------------
-- Gambits Revamped job file: RNG. The Ranger is data: her rows are written as target, condition and action tables in gown_jobs/RNG_rows.lua and
-- built here through the interpreter (gown_rows.lua), like the Bard. No automatic Dia or Bio (the Ranger has none), no weapon skill before hate level A.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/RNG_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/RNG_rows')

return {
    job = 'RNG', jobId = 11,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
