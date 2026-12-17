-----------------------------------
-- Gambits Revamped job file: GEO. The Geomancer is data: her rows (the Indi and Geo bubbles, the Luopan upkeep, the standing spot behind the tank,
-- the nukes behind the hate gate, Aspir, the WHM sub cure) are written as target, condition and action tables in gown_jobs/GEO_rows.lua and built here
-- through the interpreter (gown_rows.lua), the same way as the Bard. gown_jobs/GEO_vocab.lua holds the vocabulary ids Core does not have (the shared
-- ones are in G3_pack.lua). `playerTiers` is GEO-PC, the player's own Geomancer: stationary actions only, automation OFF until
-- `!gown player GEO on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/GEO_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/GEO_rows')

return {
    job = 'GEO', jobId = 21,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
