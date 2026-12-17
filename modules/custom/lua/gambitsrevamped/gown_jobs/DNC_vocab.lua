-----------------------------------
-- Gambits Revamped: DNC job pack, the vocabulary the Dancer rows need that gown_rows.lua (the Core) does not have.
-- The shared words (targets, hp_below, missing_status, tp_at_least, cast_spell, use_ability, weapon_skill ...) come from G3_pack.lua, installed into
-- this job's overlay; the Dancer's own words are below. Every id is registered only where the slot is free (a Core id is never shadowed).
--
-- Conditions no_samba (she has none of Drain, Aspir or Haste Samba: one Samba at a time),
--            finishing_moves_below {n}, finishing_moves_at_least {n} (her Finishing Moves: the power of the FINISHING_MOVE_1 effect, 6 = FINISHING_MOVE_6)
-- The TP cost of every waltz, samba and step is in G3_pack.lua (B.TPCOST): use_ability skips an ability she has not the TP for.
-----------------------------------
local H = require('modules/custom/lua/gambitsrevamped/gown_common')
local Base = require('modules/custom/lua/gambitsrevamped/gown_jobs/G3_pack')

local V = {}
Base.install(V)
V.forget = Base.forget

local try = Base.try

-- her Finishing Moves: 0 when none
local function finishing(mob)
    local me = H.real(mob)
    local e = try(function() return me:getStatusEffect(xi.effect.FINISHING_MOVE_1) end)
    if e ~= nil then return try(function() return e:getPower() end) or 1 end
    if xi.effect.FINISHING_MOVE_6 ~= nil and try(function() return me:hasStatusEffect(xi.effect.FINISHING_MOVE_6) end) == true then return 6 end
    return 0
end
V.finishing = finishing

local function needN(a)
    if type(a.n) ~= 'number' then return 'n', 'n must be a number' end
end

V.cond('finishing_moves_below', function(mob, ctx, a) return finishing(mob) < a.n end, nil, needN)
V.cond('finishing_moves_at_least', function(mob, ctx, a) return finishing(mob) >= a.n end, nil, needN)
V.cond('no_samba', function(mob)
    local me = H.real(mob)
    for _, n in ipairs({ 'DRAIN_SAMBA', 'ASPIR_SAMBA', 'HASTE_SAMBA' }) do
        if xi.effect[n] ~= nil and me:hasStatusEffect(xi.effect[n]) then return false end
    end

    return true
end)

-- drain_samba_tp: the TP Drain Samba waits for. Haste Samba (350 TP, level 45) is listed before it and no_samba lets one Samba stand at a time: with Drain Samba
-- at 100 TP, TP passed 100 long before 350, Drain Samba went up first and Haste Samba never got its turn. Once she can use Haste Samba, Drain Samba waits
-- for the same 350 TP, so the row above wins the tie and Drain Samba goes up only when Haste Samba did not (it is switched off, or on recast).
V.cond('drain_samba_tp', function(mob)
    local need = H.unlocked(mob, 'ability', 'HASTE_SAMBA') and 350 or 100
    return H.tp(mob) >= need
end)

return V
