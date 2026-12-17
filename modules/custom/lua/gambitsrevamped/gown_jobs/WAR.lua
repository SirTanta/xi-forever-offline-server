-----------------------------------
-- Gambits Revamped job file: WAR. The Warrior is data: his rows are written as target, condition and action tables in gown_jobs/WAR_rows.lua and built here
-- through the interpreter (gown_rows.lua), with the G1 fighter pack's words (gown_jobs/G1_pack.lua: use_ability on herself or the foe, weapon skill ladders,
-- the assist engage, the hate gate, the damage dealer order). WAR is the third tank of the tank order (PLD, NIN, WAR, DRK): the tank lines carry the
-- guard self_is_tank. `playerTiers` is WAR-PC, the player's own set: stationary actions only, automation OFF until `!gown player WAR on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local P = require('modules/custom/lua/gambitsrevamped/gown_jobs/G1_pack')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/WAR_rows')

-- the words this job's rows use from the pack (what the Gambit screen offers a WAR mate)
local V = P.new('WAR', { skill = 'GREAT_AXE', targets = { 'ally_tank', 'foe' }, conds = { 'hp_below', 'tp_at_least', 'has_status', 'missing_status' } })

return {
    job = 'WAR', jobId = 1,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
