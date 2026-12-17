-----------------------------------
-- Gambits Revamped job file: BST. The Beastmaster is data: her rows are written as target, condition and action tables in gown_jobs/BST_rows.lua and
-- built here through the interpreter (gown_rows.lua) with the words of gown_jobs/BST_vocab.lua (the shared G2 kit). Era: level 75 cap.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/BST_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/BST_rows')

return {
    job = 'BST', jobId = 9,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
