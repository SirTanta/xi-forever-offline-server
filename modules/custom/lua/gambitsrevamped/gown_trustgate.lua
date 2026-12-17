-----------------------------------
-- Mate layer: the trust AI gate, server side. A mate that the profile layer drives is told to hold the stock engage (bit 1) or the
-- stock weapon skills (bit 2) while one of her own rows says "not yet"; the engine lets go the moment the rows do.
--
-- The engine side is the stock trust controller's hook (trust_hold.h), which reads two local vars of the trust,
--   TRUST_HOLD       bit 1 = hold the stock engage, bit 2 = hold the stock weapon skills
--   TRUST_HOLD_SEQ   a counter raised on every renewal (about once a second). The engine honors a hold only while the counter keeps moving: if
--                    this file stops renewing (stop, reload, crash) the hold runs out after 3 s and the mate is back on the stock AI.
-- and stamps TRUST_HOLD_ENGINE = 1 on every trust of a build that carries the hook. Without the hook the vars are ignored and nothing breaks.
-- This file no longer writes SQUAD_GATE / SQUAD_GATE_SEQ (the retired patched build's names): one writer per variable.
--
-- Rules (the same as the advanced add-on follows, kept separate so neither needs the other):
--   * only a squad mate (SQUAD_ID > 0, a trust), never the player, never a retail trust;
--   * only a mate the profile layer drives (host.owner(mob) == 'profile'); a mate of the dev team's Squads or of the advanced add-on is never held;
--   * a hold that nothing lifts runs out by itself (20 s for the engage, 60 s for weapon skills), so a party with no tank never idles a mate;
--     it comes back only after the row passed once.
--
--   SQUAD_GATE.set(mob, bits, host, now)  bits = mask to hold now (0 releases everything). Returns the mask that is held.
--   SQUAD_GATE.clear(mob)                 release everything (end of a fight, owner change, reload)
--   SQUAD_GATE.built_in(mob)              'built_in' | 'not_seen'
-----------------------------------
local G = { VERSION = 1, ENGAGE = 1, WS = 2, TTL = { [1] = 20, [2] = 60 } }

local function lv(mob, name)
    local ok, v = pcall(mob.getLocalVar, mob, name)
    return ok and tonumber(v) or 0
end

local function is_mate(mob)
    if mob == nil then return false end
    local ok, t = pcall(mob.getObjType, mob)
    if not ok or t ~= (xi and xi.objType and xi.objType.TRUST or 'TRUST') then return false end
    return lv(mob, 'SQUAD_ID') > 0
end

-- bits is the mask the rows want held this second; the result is the mask actually written
function G.set(mob, bits, host, now)
    if not is_mate(mob) then return 0 end
    bits = math.floor(tonumber(bits) or 0) % 4
    if bits ~= 0 and not (host and host.owner and host.owner(mob) == 'profile') then bits = 0 end
    now = now or os.time()
    local held = 0
    for b = 1, 2 do
        local want = (bits % (2 * b)) >= b
        local key = 'SQUAD_GATE' .. b .. 'T'
        local since = lv(mob, key)
        if want then
            if since == 0 then
                since = now
                mob:setLocalVar(key, since)
            end
            if now - since <= G.TTL[b] then
                held = held + b
            end
        elseif since ~= 0 then
            mob:setLocalVar(key, 0)
        end
    end
    -- the stock trust controller reads TRUST_HOLD / TRUST_HOLD_SEQ (trust_hold.h): the one pair this file writes (no SQUAD_GATE / SQUAD_GATE_SEQ,)
    if held ~= 0 then
        mob:setLocalVar('TRUST_HOLD', held)
        mob:setLocalVar('TRUST_HOLD_SEQ', lv(mob, 'TRUST_HOLD_SEQ') % 1000000 + 1)
    elseif lv(mob, 'TRUST_HOLD') ~= 0 then
        mob:setLocalVar('TRUST_HOLD', 0)
        mob:setLocalVar('TRUST_HOLD_SEQ', lv(mob, 'TRUST_HOLD_SEQ') % 1000000 + 1)
    end
    return held
end

function G.clear(mob)
    if not is_mate(mob) then return end
    for _, k in ipairs({ 'SQUAD_GATE1T', 'SQUAD_GATE2T', 'TRUST_HOLD' }) do
        if lv(mob, k) ~= 0 then mob:setLocalVar(k, 0) end
    end
    -- the engine (trust_hold.h) lets go when the mask has no bit; a moved counter makes the clear a renewal it has seen
    mob:setLocalVar('TRUST_HOLD_SEQ', lv(mob, 'TRUST_HOLD_SEQ') % 1000000 + 1)
end

function G.built_in(mob)
    return lv(mob, 'TRUST_HOLD_ENGINE') == 1 and 'built_in' or 'not_seen'
end

SQUAD_GATE = G
return G
