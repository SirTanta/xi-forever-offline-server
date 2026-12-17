-----------------------------------
-- Gambits Revamped job file: RDM. The Red Mage is data: her rows (cures, Convert in an emergency, the hate holds, the WHM sub removals, enfeebles,
-- Dia and Bio that ship OFF, Haste, Refresh, Phalanx, Protect, Shell, stand, camp and pull) are written as target, condition and action tables in
-- gown_jobs/RDM_rows.lua and built here through the interpreter (gown_rows.lua), like the Bard. The vocabulary ids the Core does not have are
-- the Red Mage's own, in gown_jobs/RDM_vocab.lua (looked up only while her rows are built, so they never clash with another job's).
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/RDM_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/RDM_rows')

return {
    job = 'RDM', jobId = 5,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
