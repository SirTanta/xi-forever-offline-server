-----------------------------------
-- Gambits Revamped job file: DRK. The Dark Knight is data: his rows are written as target, condition and action tables in gown_jobs/DRK_rows.lua and built
-- here through the interpreter (gown_rows.lua), with the G1 fighter pack's words (gown_jobs/G1_pack.lua: use_ability and cast_spell on herself or the foe,
-- weapon skill ladders, the assist engage, the hate gate, the damage dealer order). DRK is the fourth tank of the tank order (PLD, NIN, WAR, DRK): the tank
-- line carries the guard self_is_tank. `playerTiers` is DRK-PC, the player's own set: stationary actions only, automation OFF until `!gown player DRK on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local P = require('modules/custom/lua/gambitsrevamped/gown_jobs/G1_pack')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/DRK_rows')

-- the words this job's rows use from the pack (what the Gambit screen offers a DRK mate)
local V = P.new('DRK', { skill = 'SCYTHE', targets = { 'ally_tank', 'foe' }, conds = { 'hp_below', 'mp_below', 'tp_at_least', 'has_status' } })

return {
    job = 'DRK', jobId = 8,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
