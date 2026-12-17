-----------------------------------
-- Gambits Revamped job file: NIN. The Ninja is data: her rows (the tank family, the damage dealer family, camp and pull) are written as target,
-- condition and action tables in gown_jobs/NIN_rows.lua and built here through the interpreter (gown_rows.lua), the same way as the Bard.
-- The vocabulary ids the Core does not have are the Ninja's own, in gown_jobs/NIN_vocab.lua (looked up only while her rows are built, so they never
-- clash with another job's). NIN is the tank after PLD in the tank order (PLD, NIN, WAR, DRK); NIN/WAR is the test tank (Provoke from the WAR sub,
-- Berserk never).
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/NIN_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/NIN_rows')

return {
    job = 'NIN', jobId = 13,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
