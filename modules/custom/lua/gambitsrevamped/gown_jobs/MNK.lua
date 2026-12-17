-----------------------------------
-- Gambits Revamped job file: MNK. The Monk is data: his rows are written as target, condition and action tables in gown_jobs/MNK_rows.lua and built here
-- through the interpreter (gown_rows.lua), with the G1 fighter pack's words (gown_jobs/G1_pack.lua: use_ability on herself or the foe, weapon skill ladders,
-- the assist engage, the hate gate, the damage dealer order). `playerTiers` is MNK-PC, the player's own set: stationary actions only, automation OFF until
-- `!gown player MNK on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local P = require('modules/custom/lua/gambitsrevamped/gown_jobs/G1_pack')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/MNK_rows')

-- the words this job's rows use from the pack (what the Gambit screen offers a MNK mate)
local V = P.new('MNK', { skill = 'HAND_TO_HAND', targets = { 'ally_tank', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'has_status' } })

return {
    job = 'MNK', jobId = 2,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
