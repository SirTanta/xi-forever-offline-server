-----------------------------------
-- Gambits Revamped job file: BRD. The Bard is data: her rows (the U1 rows, same ids, labels, order, defaults and keys, plus the U2 travel_speed row)
-- are written as target, condition and action tables in gown_jobs/BRD_rows.lua and built here through the interpreter (gown_rows.lua), which runs
-- them through the proven U1 movement and song engine in gown_common (runMove / runSong). No Protect/Shell/enfeebles/Convert.
-- gown_jobs/BRD_vocab.lua holds the two words the Core does not have yet: missing_status on the row's target and sing_foe (a song cast AT the
-- foe, for the stock Elegy and Requiem rows of). They are the Bard's OWN overlay (V.vocab), handed to R.tiers: while her rows are built
-- her words are looked up first, and no other job's rows change.
-----------------------------------
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/BRD_vocab')
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/BRD_rows')

return {
    job = 'BRD', jobId = 10,
    tiers = R.tiers(data, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone (the retry gaps of the foe songs)
}
