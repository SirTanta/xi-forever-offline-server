-----------------------------------
-- Mate layer: the small shared helpers of the row families that act on a mate (the speaker, the items, the gear).
-- Plain server API only, every call inside pcall, nothing here moves, faces, targets or engages anyone. The human player is never a mate:
-- isPC() is how every family refuses him.
-----------------------------------
local W = { VERSION = 1 }

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end
W.try = try

function W.now() return os.time() end

function W.isPC(e)
    if e == nil then return false end
    local t = try(function() return e:getObjType() end)
    local pc = rawget(_G, 'xi') and xi.objType and xi.objType.PC
    return pc ~= nil and t == pc
end

function W.name(e)
    if e == nil then return nil end
    return try(function() return e:getPacketName() end) or try(function() return e:getName() end)
end

-- 'nanaa_mihgo' -> 'Nanaa Mihgo'
function W.nice(name)
    local s = tostring(name or ''):gsub('_', ' '):gsub('%s+', ' ')
    s = s:gsub('^%s+', ''):gsub('%s+$', '')
    s = s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)
    return s
end

-- does the entity carry the status effect (by the game's own name, THIRD_EYE)?
function W.hasEffect(e, name)
    local effects = rawget(_G, 'xi') and xi.effect
    local id = effects and effects[name]
    if id == nil then return false end
    return try(function() return e:hasStatusEffect(id) end) == true
end

local INCAP = { 'SLEEP_I', 'SLEEP_II', 'LULLABY', 'STUN', 'PETRIFICATION', 'TERROR', 'AMNESIA', 'CHARM_I', 'CHARM_II' }
function W.incapacitated(e)
    if (try(function() return e:getHP() end) or 1) <= 0 then return true end
    for _, n in ipairs(INCAP) do
        if W.hasEffect(e, n) then return true end
    end
    return false
end

-- casting or acting this very second: a family waits (a mate is not interrupted by a bag item or a line of talk)
function W.busy(e)
    local t = W.now()
    local lock = try(function() return e:getLocalVar('SQ_ACT') end) or 0
    return lock == t
end

function W.markActed(e) pcall(function() e:setLocalVar('SQ_ACT', W.now()) end) end

-- is the entity in a town? (the zone's type mask, bit 0 is the city flag; unknown = no)
function W.inTown(e)
    local mask = try(function() return e:getZone():getTypeMask() end)
    if type(mask) ~= 'number' then return false end
    local city = (rawget(_G, 'xi') and xi.zoneType and xi.zoneType.CITY) or 1
    return math.floor(mask / city) % 2 == 1
end

function W.zoneName(e)
    local z = try(function() return e:getZoneName() end)
    if type(z) == 'string' and z ~= '' then return z end
    return nil
end

-- the foe a mate is fighting right now (its own target when that is a monster), or nil
function W.foeOf(e)
    local t = try(function() return e:getTarget() end)
    if t == nil then return nil end
    local ok = try(function() return t:isMob() and t:isAlive() end)
    if ok then return t end
    return nil
end

function W.say(text)
    pcall(print, '[squad] ' .. tostring(text))
end

return W
