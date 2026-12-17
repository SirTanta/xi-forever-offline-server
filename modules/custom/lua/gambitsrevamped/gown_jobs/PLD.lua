-----------------------------------
-- Gambits Revamped job file: PLD. The Paladin is data: the tank gambit family (open on the pulled foe with Flash, Provoke, engage; re-take hate when
-- it slips; Sentinel, Holy Circle and the cures by HP; hold the foe's facing for the party; publish hate) is written as target, condition and action
-- tables in gown_jobs/PLD_rows.lua and built here through the interpreter (gown_rows.lua), the same way as the Bard.
-- gown_jobs/PLD_vocab.lua holds the few vocabulary ids Core does not have yet (registered only when absent).
-- PLD is the first tank of the tank order (PLD, NIN, WAR, DRK). `playerTiers` is PLD-PC, the player's own set: no movement, facing or engage, and
-- automation is OFF until `!gown player PLD on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/PLD_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/PLD_rows')

return {
    job = 'PLD', jobId = 7,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
