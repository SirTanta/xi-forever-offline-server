-----------------------------------
-- Gambits Revamped: GEO job pack, the vocabulary the Geomancer rows need that gown_rows.lua (the Core) does not have.
-- The shared words (targets, hp_below, mp_above, missing_status, cast_spell, use_ability ...) come from G3_pack.lua, installed into this job's overlay;
-- the Geomancer's own words are below. Every id is registered only where the slot is free (a Core id is never shadowed).
--
-- Conditions luopan_out (her Luopan is out: the pet slot is filled), luopan_hp_below {n} (the Luopan has less than n percent HP, n = 100 means any hurt)
-- A bubble is two things on the server: an Indi spell puts the effect COLURE_ACTIVE on the caster (the aura follows her), a Geo spell makes the
-- Luopan (a pet) at the foe or at her feet. "Lacks Colure Active" and "no Luopan" are therefore the two visible conditions of every bubble line.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local Base = require('modules/custom/lua/gambitsrevamped/gown_jobs/G3_pack')

local V = {}
Base.install(V)
V.forget = Base.forget

local try = Base.try

local function pet(mob)
    return try(function() return H.real(mob):getPet() end)
end

V.cond('luopan_out', function(mob) return pet(mob) ~= nil end)
V.cond('luopan_hp_below', function(mob, ctx, a, row)
    local p = pet(mob)
    return p ~= nil and (try(function() return p:getHPP() end) or 100) < Base.opt(mob, row, a, 50)
end, nil, Base.keyN)

return V
