-----------------------------------
-- Gambits Revamped: RUN job pack, the vocabulary the Rune Fencer rows need that gown_rows.lua (the Core) does not have.
-- The shared words (targets, hp_below, missing_status, cast_spell, use_ability, weapon_skill ...) come from G3_pack.lua, installed into this job's
-- overlay; the Rune Fencer's own words are below. Every id is registered only where the slot is free (a Core id is never shadowed).
--
-- Conditions runes_below {n}, runes_at_least {n} (the runes she carries: entity:getActiveRuneCount(), the server's own count, up to 3;
--            n counts up to the limit of her level: 1 rune below level 35, 2 below 65, 3 from 65),
--            lacks_ward (she has none of Vallation, Valiance, Liement: the wards overwrite each other, so every ward line asks this)
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local Base = require('modules/custom/lua/gambitsrevamped/gown_jobs/G3_pack')

local V = {}
Base.install(V)
V.forget = Base.forget

local try = Base.try

local function runes(mob)
    return try(function() return H.real(mob):getActiveRuneCount() end) or 0
end
V.runes = runes

-- the most runes the server lets her carry (job_utils/rune_fencer.lua enforceRuneCounts): 3 at Rune Fencer level 65, 2 from 35, 1 below. The level is the
-- main level as a main Rune Fencer, else the sub level (getRUNLevel). A new rune over the limit only pushes the oldest one out.
local function runeCap(mob)
    local me = H.real(mob)
    local run = xi.job ~= nil and xi.job.RUN or 22
    local lvl
    if try(function() return me:getMainJob() end) == run then
        lvl = try(function() return me:getMainLvl() end)
    elseif try(function() return me:getSubJob() end) == run then
        lvl = try(function() return me:getSubLvl() end)
    end

    if lvl == nil or lvl <= 0 then return 3 end      -- not a Rune Fencer at all (or no level to read): no limit of her own to apply
    return lvl >= 65 and 3 or lvl >= 35 and 2 or 1
end
V.runeCap = runeCap

local function needN(a)
    if type(a.n) ~= 'number' then return 'n', 'n must be a number' end
end

-- n is never held above the limit of her level: "runes below 3" means "below what she can carry", else under level 65 it is true for ever and the rune line
-- re-carves every recast (the server pushes the oldest rune out), while "runes at least 3" could never be true
V.cond('runes_below', function(mob, ctx, a) return runes(mob) < math.min(a.n, runeCap(mob)) end, nil, needN)
V.cond('runes_at_least', function(mob, ctx, a) return runes(mob) >= math.min(a.n, runeCap(mob)) end, nil, needN)
V.cond('lacks_ward', function(mob)
    local me = H.real(mob)
    for _, n in ipairs({ 'VALLATION', 'VALIANCE', 'LIEMENT' }) do
        if xi.effect[n] ~= nil and me:hasStatusEffect(xi.effect[n]) then return false end
    end

    return true
end)

return V
