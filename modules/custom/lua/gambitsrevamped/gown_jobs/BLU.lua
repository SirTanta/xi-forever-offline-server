-----------------------------------
-- Gambits Revamped job file: BLU. The Blue Mage is data: her rows are written as target, condition and action tables in gown_jobs/BLU_rows.lua and
-- built here through the interpreter (gown_rows.lua) with the words of gown_jobs/BLU_vocab.lua (the shared G2 kit). Era: level 75 cap.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/BLU_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/BLU_rows')

return {
    job = 'BLU', jobId = 16,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
