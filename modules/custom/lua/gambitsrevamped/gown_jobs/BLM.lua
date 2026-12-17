-----------------------------------
-- Gambits Revamped job file: BLM. The Black Mage is data: her rows (the rescue lines, Convert when safe, Raise, the /WHM buffs, stand beside the
-- WHM, Manafont, Aspir, the paced nuke, the burst timed to a formed chain, the crowd control and Dia/Bio lines that
-- ship OFF, the pull line) are written as target, condition and action tables in gown_jobs/BLM_rows.lua and built here through the interpreter
-- (gown_rows.lua), like the Bard. The catalog ids Core does not have yet are in gown_jobs/BLM_vocab.lua (loaded first, it registers them).
-- No automatic Dia or Bio, no heavy action before the tank holds hate (hate level A), Convert only when learned and safe.
-----------------------------------
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/BLM_vocab')
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/BLM_rows')

return {
    job = 'BLM', jobId = 4,
    tiers = R.tiers(data),
    forget = V.forget,          -- the core prunes a mate that is gone (retry gaps)
}
