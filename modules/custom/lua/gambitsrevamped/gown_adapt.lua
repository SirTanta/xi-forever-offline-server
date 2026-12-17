-----------------------------------
-- Gambits Revamped: the mates adjust their own gambits to the party's make-up (docs/design/PARTY_ADAPTATION.md).
-- One engine, no second rule set: the shipped lists, their order, the tiers and every setting stay as they are. All this does is change the DEFAULT
-- ON / OFF of a few rows while the party looks a certain way, and say one party line when that changes.
--   * the player always wins: a row he switched (GOWN_R_), edited or added himself is never touched, and the player's own list (slot 0) never is
--   * a KO'd member is still a member (she may be raised). Gone = out of the party list or in another zone
--   * a change must hold A.SETTLE seconds, and nothing switches while the mate is casting, using an ability or walking into an action
-----------------------------------
local A = { VERSION = 1 }
local os = os

A.SETTLE = 5          -- seconds a new make-up must hold before the rows switch
A.STALE = 10          -- a mate not ticked this long (stopped, called again) starts over, without a line
A.QUIET = 15          -- no party line this long after she starts (the squad is still being called)

local H
local STATE = {}      -- ['<masterId>:<mate key>'] = state
local BYMOB = {}      -- [mate id] = the same state

-- job ids
local WHM, BLM, RDM, THF, BRD, SAM = 3, 4, 5, 6, 10, 12
-- the role sets come from gown_common.lua H.ROLE (A.init): tank order PLD RUN NIN WAR DRK (as H.tankOf), the casters, the melee jobs that spend
-- MP (the Ballad rule: PLD DRK BLU) and the healers of the party facts (WHM RDM SCH: wider than the engine's healer, WHM only)
local TANKS, CASTERS, MP_MELEE, HEALERS = {}, {}, {}, {}
local RDM_HASTE = 48

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

function A.init(h)
    H = h
    if type(h.ROLE) == 'table' then TANKS, CASTERS, MP_MELEE, HEALERS = h.ROLE.tank, h.ROLE.caster, h.ROLE.mpMelee, h.ROLE.healerAny end
    h.ADAPT = A
    return A
end

-----------------------------------
-- reading the party
-----------------------------------
local function members(mob)
    local out, zone = {}, mob:getZoneID()
    for _, e in ipairs(H.party(mob)) do
        local m = try(function()
            if e:getZoneID() ~= zone then return nil end
            return { id = e:getID(), job = e:getMainJob(), lvl = e:getMainLvl(), name = e:getPacketName(), human = H.isPC(e) == true }
        end)
        if m ~= nil then out[#out + 1] = m end
    end

    table.sort(out, function(a, b) return a.id < b.id end)
    return out
end

local function signature(list)
    local s = {}
    for _, m in ipairs(list) do s[#s + 1] = m.id .. ':' .. tostring(m.job) .. ':' .. tostring(m.lvl) end
    return table.concat(s, ' ')
end

-- what the make-up is, seen by the mate `me` (herself left out)
local function facts(list, me, masterId)
    local f = { mpUsers = 0, healers = 0, partners = 0 }
    local casters, melee, whm = 0, 0, false
    local mine
    for _, m in ipairs(list) do if m.id == me then mine = m end end
    for _, j in ipairs(TANKS) do
        for _, m in ipairs(list) do
            if f.tank == nil and m.id ~= me and m.job == j then f.tank = m end
        end
    end

    for _, m in ipairs(list) do
        if m.id ~= me then
            if CASTERS[m.job] then casters = casters + 1 elseif m.job ~= BRD then melee = melee + 1 end
            if CASTERS[m.job] or MP_MELEE[m.job] then f.mpUsers = f.mpUsers + 1 end
            if HEALERS[m.job] then f.healers = f.healers + 1 end
            if m.job == WHM then whm = true end
            if m.job == RDM and (f.rdm == nil or m.lvl > f.rdm.lvl) then f.rdm = m end
            if m.job == SAM then f.sam = m end
            if H.DD_RANK[m.job] ~= nil and m.id ~= masterId and (f.tank == nil or m.id ~= f.tank.id) then f.partners = f.partners + 1 end
            -- a second White Mage outranks her: the player's character, else the higher level, else the older id
            if m.job == WHM and mine ~= nil and mine.job == WHM then
                local over = m.human or m.lvl > mine.lvl or (m.lvl == mine.lvl and m.id < mine.id)
                if over and (f.senior == nil or m.lvl > f.senior.lvl) then f.senior = m end
            end
        end
    end

    -- the stock Bard's party kind (H.partyKind), with a KO'd member still counted
    if casters > 0 and casters >= melee then
        f.kind = 'caster'
    elseif f.tank ~= nil and not whm then
        f.kind = 'nohealer'
    else
        f.kind = 'melee'
    end

    return f
end

-----------------------------------
-- the adaptations. Per mate job: when(facts) is the make-up; off / on are rows whose default flips; say / back the party line. A rule with no rows is
-- only the line: the rows already follow the party by themselves. by(facts): the level the other member covers the row at (a row above it stays hers).
-----------------------------------
A.RULES = {
    [BRD] = {
        { id = 'no_mp', when = function(f) return f.mpUsers == 0 end, off = { 'sing_ballad', 'sing_ballad_two' },
          say = 'Nobody here uses MP, so no Ballad.', back = 'Someone uses MP again, Ballad is back.' },
        { id = 'no_march', when = function(f) return f.kind ~= 'melee' end, off = { 'sing_march' },
          say = 'Not a melee party now, dropping March.', back = 'Melee party again, March is back.' },
    },
    [WHM] = {
        { id = 'second_whm', when = function(f) return f.senior ~= nil end, by = function(f) return f.senior.lvl end,
          off = { 'protectra', 'protectra_step', 'shellra', 'shellra_step', 'regen', 'haste' },
          say = 'Another White Mage leads. I leave the buffs.', back = 'The buffs are mine again.' },
        { id = 'rdm_haste', when = function(f) return f.rdm ~= nil and f.rdm.lvl >= RDM_HASTE end, off = { 'haste' },
          say = 'Red Mage here. Haste is theirs.', back = 'No Red Mage now. I will Haste.' },
    },
    [BLM] = {
        { id = 'no_healer', when = function(f) return f.healers == 0 end, on = { 'paralyna_sub', 'erase_sub' },
          say = 'No healer. I will cure what I can.', back = 'A healer is here. Status cures are theirs.' },
    },
    [THF] = {
        { id = 'no_tank', level = 30, when = function(f) return f.tank == nil end,
          say = 'No tank. Trick Attack goes onto you.', back = 'We have a tank again for Trick Attack.' },
        { id = 'tank', level = 30, when = function(f) return f.tank ~= nil end, value = function(f) return f.tank.id end,
          say = function(f) return 'Trick Attack goes onto ' .. f.tank.name .. ' now.' end },
        { id = 'sam', level = 30, when = function(f) return f.sam ~= nil end,
          say = 'Samurai here. I will work behind them too.', back = 'No Samurai. Trick Attack stays on the tank.' },
    },
    [SAM] = {
        { id = 'alone', when = function(f) return f.partners == 0 end,
          say = 'No skillchain partner. I take my own shots.', back = 'Skillchain partner here. Back to chains.' },
    },
}

-- the master's own switch for this row (1 on, 2 off, 0 never touched)
local function switch(master, key, id)
    return try(function() return master:getCharVar(string.format('GOWN_R_%d_%s', key, id)) end) or 0
end

-- the plan for a make-up: { rows = { [id] = true | false }, active = { [rule id] = value } }
local function planOf(job, f)
    local p = { rows = {}, active = {} }
    for _, r in ipairs(A.RULES[job] or {}) do
        if r.when(f) then
            p.active[r.id] = r.value ~= nil and r.value(f) or true
            local cover = r.by ~= nil and r.by(f) or nil
            for _, id in ipairs(r.off or {}) do p.rows[id] = { on = false, cover = cover } end
            for _, id in ipairs(r.on or {}) do p.rows[id] = { on = true } end
        end
    end

    return p
end

-- does this rule change anything of hers? (a row of her list that the player did not set or edit, or a line-only rule at her level)
local function matters(r, mob, master, key, lines)
    if r.level ~= nil and mob:getMainLvl() < r.level then return false end
    if r.off == nil and r.on == nil then return true end
    local want = {}
    for _, id in ipairs(r.off or {}) do want[id] = true end
    for _, id in ipairs(r.on or {}) do want[id] = true end
    for _, row in ipairs(lines) do
        if want[row.id] and not row.edited and not row.custom and switch(master, key, row.id) == 0
            and (row.minLevel == nil or mob:getMainLvl() >= row.minLevel)
            and (row.sub == nil or H.subJob(mob) == (H.JOB[row.sub] or tonumber(row.sub))) then
            return true
        end
    end

    return false
end

-- ONE line for the change from `old` to the state's plan: the first rule that came on, else the first that went away
local function lineFor(job, st, old, mob, master, key, lines)
    for _, r in ipairs(A.RULES[job] or {}) do
        local now = st.plan.active[r.id]
        if now ~= nil and now ~= old.active[r.id] and r.say ~= nil and matters(r, mob, master, key, lines) then
            return type(r.say) == 'function' and r.say(st.facts) or r.say
        end
    end

    for _, r in ipairs(A.RULES[job] or {}) do
        if st.plan.active[r.id] == nil and old.active[r.id] ~= nil and r.back ~= nil and matters(r, mob, master, key, lines) then
            return r.back
        end
    end
end

local function differs(a, b)
    for id, v in pairs(a.rows) do if b.rows[id] == nil or b.rows[id].on ~= v.on or b.rows[id].cover ~= v.cover then return true end end
    for id in pairs(b.rows) do if a.rows[id] == nil then return true end end
    return false
end

local function busy(mob)
    if H.inFlight(mob) then return true end
    local r = H.MA ~= nil and H.MA[mob:getID()] or nil
    return r ~= nil and (r.state == 'moving' or r.state == 'in_position' or r.state == 'acting')
end

-- the plan-change notice (reviewed chat line, tools/premerge_check.py CHAT_OK)
function A.sayAdapt(master, text, mob)
    pcall(function() master:printToPlayer(text, 4, mob:getPacketName()) end)
end

-----------------------------------
-- once a tick for a mate Gambits runs. Returns true when her rows switched (the caller sends the window the new list).
-----------------------------------
function A.update(mob, master, key, lines)
    if master == nil or key == nil or H.isPC(mob) then return false end
    local list = members(mob)
    if #list == 0 then return false end
    local sk, id, job, now = tostring(master:getID()) .. ':' .. tostring(key), mob:getID(), mob:getMainJob(), os.time()
    local sig = signature(list)
    local st = STATE[sk]
    if st == nil or st.mob ~= id or st.job ~= job or now - st.seen > A.STALE then
        local f = facts(list, id, master:getID())
        st = { mob = id, job = job, sig = sig, facts = f, plan = planOf(job, f), born = now, seen = now }
        STATE[sk], BYMOB[id] = st, st
        return next(st.plan.rows) ~= nil
    end

    st.seen = now
    if sig == st.sig then
        st.pending = nil
        return false
    end

    if st.pending ~= sig then st.pending, st.since = sig, now return false end
    if now - st.since < A.SETTLE or busy(mob) then return false end

    local old = st.plan
    st.sig, st.pending = sig, nil
    st.facts = facts(list, id, master:getID())
    st.plan = planOf(job, st.facts)
    if now - st.born >= A.QUIET then
        local text = lineFor(job, st, old, mob, master, key, lines or {})
        if text ~= nil then A.sayAdapt(master, text, mob) end
    end

    return differs(old, st.plan)
end

-- the adapted default of a row the player never set: true / false, or nil = the row's own default
function A.rowDefault(master, key, row)
    if master == nil or key == nil or key == 0 or row.edited or row.custom then return nil end
    local st = STATE[tostring(try(function() return master:getID() end)) .. ':' .. tostring(key)]
    local v = st ~= nil and st.plan.rows[row.id] or nil
    if v == nil then return nil end
    if v.cover ~= nil and (row.minLevel or 1) > v.cover then return nil end
    return v.on
end

-- the party_kind condition: the settled kind (a KO does not change her songs), or nil when she is not tracked
function A.kindOf(mob)
    local st = BYMOB[try(function() return mob:getID() end) or -1]
    if st == nil or os.time() - st.seen > A.STALE then return nil end
    return st.facts.kind
end

-- the player switched this row ON himself: the party kind does not hold it back
function A.playerOn(mob, row)
    local master = try(function() return mob:getMaster() end)
    local key = H.host ~= nil and try(function() return H.host.keyOf(mob) end) or nil
    if master == nil or key == nil or row == nil or row.id == nil then return false end
    return switch(master, key, row.id) == 1
end

return A
