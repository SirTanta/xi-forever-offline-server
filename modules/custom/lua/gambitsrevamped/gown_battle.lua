-----------------------------------
-- Gambits Revamped: Battlefield Gambits foundation (read only). What a mate can know about the battlefield she stands in, and the ENCOUNTER LIST
-- layer that stacks on top of her job list while she is in a matching battlefield.
--
--   B.info(mob, master)         { id, name, enc, left, limit, boss, bossHpp, adds, phase, formChanged } or nil outside a battlefield. Read from the
--                               server's own battlefield object (entity:getBattlefield(): getID, getRemainingTime, getTimeLimit, getMobs). Cached
--                               for one second per master, so every mate's row test shares one read.
--   B.cond.<name>(mob, ctx, ...) the tests behind the 'Battle:' and 'Foe:' condition lines (registered by gown_rows.lua from the data).
--   B.rowsFor(mob, master, def, jobName)   the built encounter rows for this mate's job, or nil (no battlefield, no list for it, the player).
--   B.pairs(master)             the key=value pairs of the `[gown-battle]` line (the window's Encounter section).
--
-- Honest reads only: anything the server does not answer is nil / false, never a guess. The named mob move is read from the foe's own
-- WEAPONSKILL_STATE_ENTER event (the server fires it with the mob skill id when the mob starts a move); a listener is added to a foe the first time a
-- condition looks at it, so a move the foe started before that is not seen. NEEDS REAL ENGINE VERIFICATION on a live fight (docs/BATTLEFIELD_GAMBITS.md).
-----------------------------------
local D = require('modules/custom/lua/gambitsrevamped/gown_battle_data')
local B = { data = D, cond = {} }
local R, H

function B.init(deps)
    R, H = deps.R, deps.H
end

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function squash(s) return (tostring(s or ''):lower():gsub('[%s_%-]+', '')) end
B.squash = squash

local function idOf(e) return e ~= nil and try(function() return e:getID() end) or nil end
local function real(m) if H ~= nil and H.real ~= nil and m ~= nil then return H.real(m) or m end return m end

local function nameMatches(e, names)
    if e == nil or names == nil then return false end
    local a, b = squash(try(function() return e:getName() end)), squash(try(function() return e:getPacketName() end))
    for _, n in ipairs(names) do
        local q = squash(n)
        if q ~= '' and (a == q or b == q) then return true end
    end

    return false
end

local function alive(e) return e ~= nil and try(function() return e:isAlive() end) == true end
local function hpp(e) return e ~= nil and try(function() return e:getHPP() end) or nil end

-----------------------------------
-- named mob moves: the foe's own event records the skill id and the time
-----------------------------------
function B.watch(foe)
    if foe == nil then return end
    if try(function() return foe:getLocalVar('GOWN_BFW') end) == 1 then return end
    local ok = pcall(function()
        foe:addListener('WEAPONSKILL_STATE_ENTER', 'GOWN_BF_MOVE', function(m, skillId)
            m:setLocalVar('GOWN_BF_SK', tonumber(skillId) or 0)
            m:setLocalVar('GOWN_BF_SK_T', os.time())
        end)
    end)
    if ok then pcall(function() foe:setLocalVar('GOWN_BFW', 1) end) end
end

local function skillId(name)
    local t = _G.xi ~= nil and _G.xi.mobSkill or nil
    return type(t) == 'table' and t[name] or nil
end

-- is `foe` in the first seconds of the move whose xi.mobSkill name is `skill`?
function B.readying(foe, skill)
    if foe == nil then return false end
    B.watch(foe)
    local want = skillId(skill)
    if want == nil then return false end
    local sk = try(function() return foe:getLocalVar('GOWN_BF_SK') end)
    local t = try(function() return foe:getLocalVar('GOWN_BF_SK_T') end)
    if sk == nil or t == nil or sk ~= want then return false end
    return os.time() - t <= D.READY_SECS
end

-----------------------------------
-- the battlefield read
-----------------------------------
local CACHE, FORM = {}, {}

local function battlefieldOf(mob, master)
    for _, e in ipairs({ real(mob), master }) do
        if e ~= nil then
            local bf = try(function() return e:getBattlefield() end)
            if bf ~= nil then return bf end
        end
    end

    return nil
end

local function mobsOf(bf)
    local list = try(function() return bf:getMobs() end)
    local out = {}
    if type(list) == 'table' then
        for _, m in pairs(list) do out[#out + 1] = m end
    end

    return out
end

local function readInfo(mob, master)
    local bf = battlefieldOf(mob, master)
    if bf == nil then return nil end
    local id = try(function() return bf:getID() end)
    local enc = id ~= nil and D.BY_ID[id] or nil
    local info = { bf = bf, id = id, enc = enc, key = enc and enc.key or nil, name = enc and enc.name or ('Battlefield ' .. tostring(id or '?')),
                   left = try(function() return bf:getRemainingTime() end), limit = try(function() return bf:getTimeLimit() end) or (enc and enc.limit) or nil,
                   adds = 0, phase = 1, formChanged = false }
    local boss = enc ~= nil and D.BOSS_BY_KEY[enc.boss] or nil
    local addsOf = enc ~= nil and enc.addsOf ~= nil and D.BOSS_BY_KEY[enc.addsOf] or nil
    if enc ~= nil then
        for _, m in ipairs(mobsOf(bf)) do
            if alive(m) and try(function() return m:isMob() end) ~= false then
                if boss ~= nil and nameMatches(m, boss.names) then
                    if info.boss == nil then info.boss = m end
                elseif addsOf == nil or nameMatches(m, addsOf.names) then
                    info.adds = info.adds + 1
                end
            end
        end

        if info.boss ~= nil then
            B.watch(info.boss)
            info.bossHpp = hpp(info.boss)
            for i, thr in ipairs(enc.phases or {}) do
                if info.bossHpp ~= nil and info.bossHpp < thr then info.phase = i + 1 end
            end
        end
    end

    -- changed form: the boss (or, with no named boss, nothing) shows a different entity, name or animation than the last look
    local watched = info.boss
    if watched ~= nil then
        local mk = tostring(idOf(master) or idOf(real(mob)) or 0)
        local sig = tostring(idOf(watched)) .. '|' .. squash(try(function() return watched:getName() end)) .. '|' .. tostring(try(function() return watched:getAnimationSub() end))
        local f = FORM[mk]
        local now = os.time()
        if f == nil or f.bf ~= id then
            FORM[mk] = { bf = id, sig = sig, at = nil }
        elseif f.sig ~= sig then
            f.sig, f.at = sig, now
        end

        local rec = FORM[mk]
        info.formChanged = rec.at ~= nil and now - rec.at <= D.FORM_SECS
    end

    return info
end

function B.info(mob, master)
    local m = master or mob
    local k = tostring(idOf(m) or idOf(real(mob)) or 0)
    local now = os.time()
    local c = CACHE[k]
    if c ~= nil and c.t == now then return c.info end
    local info = try(readInfo, mob, master)
    CACHE[k] = { t = now, info = info }
    return info
end

function B.flush() CACHE = {} end
function B.forget() CACHE, FORM = {}, {} end

-----------------------------------
-- the tests behind the condition lines
-----------------------------------
local function pcLike(mob, ctx) return (ctx ~= nil and ctx.isPlayer) or (H ~= nil and H.isPC(mob)) end

function B.cond.in_any(mob, ctx)
    if pcLike(mob, ctx) then return false end
    return B.info(mob, ctx and ctx.master) ~= nil
end

function B.cond.in_encounter(mob, ctx, key)
    if pcLike(mob, ctx) then return false end
    local i = B.info(mob, ctx and ctx.master)
    return i ~= nil and i.key == key
end

function B.cond.boss_hp_below(mob, ctx, n)
    if pcLike(mob, ctx) then return false end
    local i = B.info(mob, ctx and ctx.master)
    return i ~= nil and i.bossHpp ~= nil and i.bossHpp > 0 and i.bossHpp < n
end

function B.cond.phase(mob, ctx, n)
    if pcLike(mob, ctx) then return false end
    local i = B.info(mob, ctx and ctx.master)
    return i ~= nil and i.boss ~= nil and i.phase >= n
end

function B.cond.adds(mob, ctx, n)
    if pcLike(mob, ctx) then return false end
    local i = B.info(mob, ctx and ctx.master)
    return i ~= nil and i.enc ~= nil and i.adds >= n
end

function B.cond.time_left(mob, ctx, secs)
    if pcLike(mob, ctx) then return false end
    local i = B.info(mob, ctx and ctx.master)
    return i ~= nil and type(i.left) == 'number' and i.left < secs
end

function B.cond.form_changed(mob, ctx)
    if pcLike(mob, ctx) then return false end
    local i = B.info(mob, ctx and ctx.master)
    return i ~= nil and i.formChanged == true
end

function B.cond.foe_is(mob, ctx, bossKey)
    if pcLike(mob, ctx) then return false end
    local b = D.BOSS_BY_KEY[bossKey]
    local foe = R ~= nil and R.foeOf(mob, ctx) or nil
    return b ~= nil and alive(foe) and nameMatches(foe, b.names)
end

function B.cond.foe_readying(mob, ctx, skill)
    if pcLike(mob, ctx) then return false end
    local foe = R ~= nil and R.foeOf(mob, ctx) or nil
    if not alive(foe) then return false end
    return B.readying(foe, skill)
end

-----------------------------------
-- the encounter list layer
-----------------------------------
local BUILT = {}

function B.rowsFor(mob, master, def, jobName)
    if R == nil or def == nil or jobName == nil then return nil end
    if H ~= nil and H.isPC(mob) then return nil end
    local info = B.info(mob, master)
    if info == nil or info.enc == nil then return nil end
    local k = info.enc.key .. '|' .. jobName
    local rows = BUILT[k]
    if rows == nil then
        local specs = {}
        for _, s in ipairs(info.enc.rows or {}) do
            if s.jobs == nil or s.jobs[jobName] then
                local c = {}
                for a, v in pairs(s) do c[a] = v end
                c.group = 'encounter'
                specs[#specs + 1] = c
            end
        end

        R.overlay = def.overlay
        local ok, built = pcall(R.buildAll, specs)
        R.overlay = nil
        rows = ok and built or {}
        BUILT[k] = rows
    end

    if #rows == 0 then return nil end
    return rows
end

function B.resetBuilt() BUILT = {} end

-- every line an encounter has for one job (the window shows them): { id, label, on } in order; jobs = nil means every job
function B.lines(enc, jobName)
    local out = {}
    for _, s in ipairs(enc.rows or {}) do
        if jobName == nil or s.jobs == nil or s.jobs[jobName] then out[#out + 1] = { id = s.id, label = s.label, on = s.on ~= false, jobs = s.jobs } end
    end

    return out
end

-----------------------------------
-- the [gown-battle] line
-----------------------------------
local function tok(s) return (tostring(s):gsub('%s+', '_')) end

function B.pairs(master, mob)
    local i = B.info(mob or master, master)
    if i == nil then return { { 'in', 0 } } end
    local boss = i.enc ~= nil and D.BOSS_BY_KEY[i.enc.boss] or nil
    return {
        { 'in', 1 }, { 'id', i.id or 0 }, { 'key', i.key or '-' }, { 'name', tok(i.name) },
        { 'boss', boss and tok(boss.label) or '-' }, { 'hp', i.bossHpp or '-' }, { 'adds', i.adds }, { 'left', i.left or '-' },
        { 'phase', i.phase }, { 'form', i.formChanged and 1 or 0 },
    }
end

return B
