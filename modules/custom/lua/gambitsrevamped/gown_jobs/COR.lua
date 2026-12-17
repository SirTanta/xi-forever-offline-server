-----------------------------------
-- Gambits Revamped job file: COR. The Corsair is data: her rows are written as target, condition and action tables in gown_jobs/COR_rows.lua and
-- built here through the interpreter (gown_rows.lua) with the words of gown_jobs/COR_vocab.lua (the shared G2 kit). Era: level 75 cap.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/COR_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/COR_rows')

return {
    job = 'COR', jobId = 17,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
