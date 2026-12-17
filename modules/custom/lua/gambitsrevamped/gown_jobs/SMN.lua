-----------------------------------
-- Gambits Revamped job file: SMN. The Summoner is data: her rows are written as target, condition and action tables in gown_jobs/SMN_rows.lua and
-- built here through the interpreter (gown_rows.lua) with the words of gown_jobs/SMN_vocab.lua (the shared G2 kit). Era: level 75 cap.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/SMN_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/SMN_rows')

return {
    job = 'SMN', jobId = 15,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
