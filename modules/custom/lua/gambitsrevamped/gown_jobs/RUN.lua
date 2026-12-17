-----------------------------------
-- Gambits Revamped job file: RUN. The Rune Fencer is data: the tank lines (Flash and Swipe to take the foe, the runes, the wards Vallation or Valiance,
-- Pflug, Swordplay, Battuta, Lunge and Gambit, Regen and the other self buffs, the stand in front of the foe) are written as target, condition and
-- action tables in gown_jobs/RUN_rows.lua and built here through the interpreter (gown_rows.lua), the same way as the Bard. gown_jobs/RUN_vocab.lua holds
-- the vocabulary ids Core does not have (the shared ones are in G3_pack.lua). The Rune Fencer is in the tank order (PLD, RUN, NIN, WAR, DRK).
-- `playerTiers` is RUN-PC, the player's own Rune Fencer: stationary actions only, automation OFF until `!gown player RUN on`.
-----------------------------------
local R = require('modules/custom/lua/gambitsrevamped/gown_rows')
local V = require('modules/custom/lua/gambitsrevamped/gown_jobs/RUN_vocab')
local data = require('modules/custom/lua/gambitsrevamped/gown_jobs/RUN_rows')

return {
    job = 'RUN', jobId = 22,
    tiers = R.tiers(data, V.vocab),
    playerTiers = R.tiers(data.pc, V.vocab),
    forget = V.forget,          -- the core prunes a mate that is gone
}
