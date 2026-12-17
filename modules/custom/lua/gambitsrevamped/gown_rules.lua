-----------------------------------
-- Gambits Revamped: live rule edits per mate (`!gown rule ...`, `!gown rules ...`). The player's walkthrough step 3: "Edit, save, reopen to confirm
-- the exact revision." The window's edits (action, target, conditions, fixed numbers, added rows, order) used to live only in the exported text
-- file; this module keeps them on the master and lays them over the job's shipped rows on the next tick.
--
--   !gown rule set  <slot> <row> [action=<id>(k=v,...)|<id>:<Name>] [target=<rule>(k=v,...)] [when=<cond>(k=v);!<cond>] [when+=...]
--                                [on=0|1] [level=<n>] [label=Words_with_underscores] [ooc=fight|both|ooc] [<arg>=<value>...]
--   !gown rule add  <slot> <row> [after=<row>|first|end] [from=<row>] [id=<new>] [the same keys as set]
--   !gown rule move <slot> <row> up|down|to=<n>|after=<row>
--   !gown rule del  <slot> <row>        (rows added with `rule add` only; a shipped row is turned OFF, never deleted)
--   !gown rule reset <slot> <row>       (a shipped row back to its shipped words)
--   !gown rules show|clear <slot>       !gown rules load <slot> [file]   (docs/GAMBIT_TEXT_FORMAT.md, id form)
--
-- Every id is checked against the closed vocabulary (gown_rows.lua plus the job's own ids) by building the row through R.build: an unknown id or bad
-- argument is refused and nothing is stored. The human invariant stays (no row moves, faces, targets or engages the player). No hard-rule checks
-- (dropped). A value in a command has no spaces: `_` in a label is a space, anything else may be written %XX.
--
-- Storage: plain charvars on the master, like GOWN_R_ / GOWN_C_. A record is a short string (the same key=value tokens as the command) packed
-- three bytes per charvar: GOWN_X_<slot>_<name>_0 = length, _1.._n = the bytes. Names: a row id, `_i` (the index of records), `_oB` `_oI` `_oA`
-- (the order of a tier). GOWN_EREV_<slot> counts the edits (the window compares it with the revision written in the saved file).
-----------------------------------
local G = {}
local R
local say = function() end
local post = {}

function G.init(deps)
    R = deps.R
    say = deps.say or say
    post.clearRow = deps.clearRow
    post.retired = deps.retired         -- fn(job, id) -> the tombstone entry of a line removed for good (xk_ready.lua), or nil
    post.jobs = deps.jobs               -- fn() -> the loaded job definitions ([jobId] = def): a copy is removed only when no job ships its source
end

local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function copy(v, seen)
    if type(v) ~= 'table' then return v end
    seen = seen or {}
    if seen[v] then return seen[v] end
    local out = {}
    seen[v] = out
    for k, x in pairs(v) do out[k] = copy(x, seen) end
    return out
end
G.copy = copy

-----------------------------------
-- values and id forms: `id`, `id(k=v,k=v)`; a value is a number, true/false, a|b (a list) or a word
-----------------------------------
local function dec(s) return (s:gsub('%%(%x%x)', function(h) return string.char(tonumber(h, 16)) end)) end
local function enc(s) return (tostring(s):gsub('[^%w_@%.%-:+]', function(c) return string.format('%%%02X', c:byte()) end)) end

local function scalar(s, decode)
    s = s:gsub('^%s+', ''):gsub('%s+$', '')
    if decode then s = dec(s) end
    if s:sub(1, 1) == '"' and s:sub(-1) == '"' and #s >= 2 then return s:sub(2, -2) end
    local l = s:lower()
    if l == 'true' then return true elseif l == 'false' then return false end
    local n = tonumber(s)
    if n ~= nil and s:find('^[%-%d%.]+$') then return n end
    return s
end

function G.value(raw, decode)
    if raw:find('|', 1, true) then
        local t = {}
        for p in raw:gmatch('[^|]+') do t[#t + 1] = scalar(p, decode) end
        return t
    end

    return scalar(raw, decode)
end

local function valueOut(v)
    if type(v) == 'table' then
        local p = {}
        for _, x in ipairs(v) do p[#p + 1] = valueOut(x) end
        return table.concat(p, '|') .. (#p == 1 and '|' or '')      -- a list of one stays a list after a save and a reload
    end
    if type(v) == 'number' then
        if v == math.floor(v) then return string.format('%d', v) end
        return (string.format('%.4f', v):gsub('0+$', ''):gsub('%.$', ''))
    end
    if type(v) == 'boolean' then return v and 'true' or 'false' end
    return enc(v)
end
G.valueOut = valueOut

-- `id` or `id(k=v, ...)` -> id, args (nil, why when it is not an id form)
function G.idform(text, decode)
    text = tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', '')
    local id, inner = text:match('^([%a_][%w_]*)%s*%((.*)%)$')
    if id == nil then
        id = text:match('^([%a_][%w_]*)$')
        if id == nil then return nil, 'not an id form: ' .. text end
        return id, {}
    end

    local args = {}
    for part in (inner .. ','):gmatch('([^,]*),') do
        if part:find('%S') then
            local k, v = part:match('^%s*([%a_][%w_]*)%s*=%s*(.-)%s*$')
            if k == nil then
                local flagName = part:match('^%s*([%a_][%w_]*)%s*$')
                if flagName == nil then return nil, 'bad argument: ' .. part end
                args[flagName] = true
            else
                args[k] = G.value(v, decode)
            end
        end
    end

    return id, args
end

local function argsOut(args)
    local ks = {}
    for k in pairs(args or {}) do ks[#ks + 1] = k end
    table.sort(ks)
    local p = {}
    for _, k in ipairs(ks) do p[#p + 1] = k .. '=' .. valueOut(args[k]) end
    return table.concat(p, ',')
end

function G.fmtId(id, args)
    local a = argsOut(args)
    return a ~= '' and (id .. '(' .. a .. ')') or id
end

-- a condition list in command form: c1(k=v);!c2   (`!` in front = not). `none` = no condition.
function G.parseWhen(text, decode)
    local out = {}
    text = tostring(text or '')
    if text == '' or text:lower() == 'none' or text == '-' then return out end
    for part in (text .. ';'):gmatch('([^;]*);') do
        if part:find('%S') then
            local neg = false
            part = part:gsub('^%s+', '')
            if part:sub(1, 1) == '!' then neg, part = true, part:sub(2)
            elseif part:sub(-1) == '!' then neg, part = true, part:sub(1, -2) end
            local id, args = G.idform(part, decode)
            if id == nil then return nil, args end
            out[#out + 1] = { cond = id, args = args, neg = neg or nil }
        end
    end

    return out
end

function G.fmtWhen(list)
    if list == nil or #list == 0 then return 'none' end
    local p = {}
    for _, c in ipairs(list) do p[#p + 1] = (c.neg and '!' or '') .. G.fmtId(c.cond, c.args) end
    return table.concat(p, ';')
end

-- the action form: id(k=v,...) or the short id:Name (cast_spell:CURE_III, use_ability:THIRD_EYE, cast_family:CURE ...)
local NAME_ARG = { cast_spell = 'spell', use_ability = 'ability', cast_family = 'family', weapon_skill = 'ws', sing_song = 'song', sing_foe = 'song',
    say = 'text', pet_command = 'cmd', use_item = 'item' }
G.NAME_ARG = NAME_ARG
function G.parseAction(text, decode)
    local id, name = tostring(text or ''):match('^([%a_][%w_]*):(.+)$')
    if id ~= nil and not name:find('[%(%)]') then
        local arg = NAME_ARG[id] or 'name'
        return { type = id, args = { [arg] = G.value(name, decode) } }
    end
    local aid, args = G.idform(text, decode)
    if aid == nil then return nil, args end
    return { type = aid, args = args }
end

function G.parseTarget(text, decode)
    local id, args = G.idform(text, decode)
    if id == nil then return nil, args end
    local t = { rule = id }
    if next(args) ~= nil then t.args = args end
    return t
end

-----------------------------------
-- a record (what is stored for one row) <-> its tokens
-----------------------------------

-- tokens (k=v strings) -> changes { ... } or nil, why. decode = values may carry %XX.
function G.parseTokens(tokens, decode)
    local c = {}
    for _, tk in ipairs(tokens) do
        local k, v = tk:match('^([%a_][%w_%.]*%+?)=(.*)$')
        if k == nil then return nil, 'bad_token:' .. tk end
        local lk = k:lower()
        if lk == 'action' or lk == 'a' then
            local a, why = G.parseAction(v, decode)
            if a == nil then return nil, 'bad_action:' .. tostring(why) end
            c.action = a
        elseif lk == 'target' or lk == 't' then
            local t, why = G.parseTarget(v, decode)
            if t == nil then return nil, 'bad_target:' .. tostring(why) end
            c.target = t
        elseif lk == 'when' or lk == 'when+' then
            local w, why = G.parseWhen(v, decode)
            if w == nil then return nil, 'bad_when:' .. tostring(why) end
            if lk == 'when+' then
                c.whenAdd = c.whenAdd or {}
                for _, x in ipairs(w) do c.whenAdd[#c.whenAdd + 1] = x end
            else
                c.when = w
            end
        elseif lk == 'on' then
            local s = v:lower()
            if s == '1' or s == 'on' or s == 'true' then c.on = true
            elseif s == '0' or s == 'off' or s == 'false' then c.on = false
            else return nil, 'bad_on' end
        elseif lk == 'level' then
            local n = tonumber(v)
            if n == nil or n < 1 or n > 99 then return nil, 'bad_level' end
            c.level = math.floor(n)
        elseif lk == 'label' then
            c.label = dec((v:gsub('_', ' '))):sub(1, 120)
        elseif lk == 'pos' or lk:find('^pos%.') then
            -- move first: pos=<spot> (or none / - to clear) and pos.yalms / pos.reach / pos.tolerance / pos.timeout / pos.cooldown / pos.fallback
            if lk == 'pos' then
                local sv = v:lower()
                if sv == 'none' or sv == '-' or sv == '' then c.pos = false
                else c.pos = c.pos or {} c.pos.spot = sv end
            else
                if c.pos == false then return nil, 'bad_pos' end
                c.pos = c.pos or {}
                local pk = lk:sub(5)
                c.pos[pk] = pk == 'fallback' and v:lower() or tonumber(v)
                if pk ~= 'fallback' and c.pos[pk] == nil then return nil, 'bad_pos:' .. pk end
            end
        elseif lk == 'ooc' then
            local s = v:lower()
            if s == 'fight' or s == 'false' or s == '0' then c.ooc = false
            elseif s == 'both' then c.ooc = 'both'
            elseif s == 'ooc' or s == 'true' or s == '1' then c.ooc = true
            else return nil, 'bad_ooc' end
        elseif lk == 'after' or lk == 'from' or lk == 'id' or lk == 'src' or lk == 'to' then
            c[lk] = v
        elseif lk == 'custom' then
            c.custom = v == '1'
        elseif lk ~= 'rev' and lk ~= 'machine' then   -- (those two are the window's own revision counter: informational)
            local ak = k:gsub('^arg%.', '')
            if not ak:find('^[%a_][%w_]*$') then return nil, 'bad_key:' .. k end
            c.args = c.args or {}
            c.args[ak] = G.value(v, decode)
        end
    end

    return c
end

-- record -> one stored string (the same tokens; values encoded)
function G.recOut(rec)
    local p = {}
    if rec.custom then p[#p + 1] = 'custom=1' end
    if rec.src then p[#p + 1] = 'src=' .. rec.src end
    if rec.after then p[#p + 1] = 'after=' .. rec.after end
    if rec.target then p[#p + 1] = 'target=' .. G.fmtId(rec.target.rule, rec.target.args) end
    if rec.action then p[#p + 1] = 'action=' .. G.fmtId(rec.action.type, rec.action.args) end
    if rec.when then p[#p + 1] = 'when=' .. G.fmtWhen(rec.when) end
    if rec.level then p[#p + 1] = 'level=' .. rec.level end
    if rec.pos == false then p[#p + 1] = 'pos=none' end
    if rec.pos then
        p[#p + 1] = 'pos=' .. tostring(rec.pos.spot)
        for _, k in ipairs({ 'yalms', 'reach', 'tolerance', 'apart', 'side', 'timeout', 'cooldown', 'fallback' }) do
            if rec.pos[k] ~= nil then p[#p + 1] = 'pos.' .. k .. '=' .. tostring(rec.pos[k]) end
        end
    end
    if rec.label then p[#p + 1] = 'label=' .. enc((rec.label:gsub(' ', '_'))) end
    if rec.ooc ~= nil then p[#p + 1] = 'ooc=' .. (rec.ooc == 'both' and 'both' or (rec.ooc and 'ooc' or 'fight')) end
    if rec.on ~= nil then p[#p + 1] = 'on=' .. (rec.on and 1 or 0) end
    local ks = {}
    for k in pairs(rec.args or {}) do ks[#ks + 1] = k end
    table.sort(ks)
    for _, k in ipairs(ks) do p[#p + 1] = 'arg.' .. k .. '=' .. valueOut(rec.args[k]) end
    return table.concat(p, ' ')
end

function G.recIn(text)
    local tokens = {}
    for tk in tostring(text or ''):gmatch('%S+') do tokens[#tokens + 1] = tk end
    local c = G.parseTokens(tokens, true)
    if c == nil then return nil end
    return c
end

-----------------------------------
-- the charvar store (3 bytes per charvar, positive, never 0 for a stored chunk)
-----------------------------------
local MEM = {}
G.MEM = MEM
local TIER_L = { Beginner = 'B', Intermediate = 'I', Advanced = 'A' }

local function varName(slot, name, i) return string.format('GOWN_X_%d_%s_%d', slot, name, i) end

local function ownerKey(owner, slot)
    local id = try(function() return owner:getID() end) or 0
    return tostring(id) .. ':' .. tostring(slot)
end

local function getVar(owner, name) return try(function() return owner:getCharVar(name) end) or 0 end
local function setVar(owner, name, v) pcall(function() owner:setCharVar(name, v) end) end

local function readRec(owner, slot, name)
    local len = getVar(owner, varName(slot, name, 0))
    if len <= 0 or len > 4096 then return nil end
    local bytes, n = {}, math.ceil(len / 3)
    for i = 1, n do
        local v = getVar(owner, varName(slot, name, i)) - 1
        if v < 0 then v = 0 end
        local b1, b2, b3 = v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256
        bytes[#bytes + 1] = string.char(b1, b2, b3)
    end
    return table.concat(bytes):sub(1, len)
end

-- writes only the charvars whose value changed (old = the string stored before, or nil)
local function writeRec(owner, slot, name, text, old)
    text = text or ''
    old = old or ''
    if text == old then return end
    local function vals(s)
        local out = {}
        for i = 1, math.ceil(#s / 3) do
            local b1, b2, b3 = s:byte(i * 3 - 2), s:byte(i * 3 - 1) or 0, s:byte(i * 3) or 0
            out[i] = 1 + b1 + b2 * 256 + b3 * 65536
        end
        return out
    end
    local nv, ov = vals(text), vals(old)
    if #text ~= #old then setVar(owner, varName(slot, name, 0), #text) end
    for i = 1, math.max(#nv, #ov) do
        if nv[i] ~= ov[i] then setVar(owner, varName(slot, name, i), nv[i] or 0) end
    end
end

local function split(s, sep)
    local out = {}
    for p in (tostring(s or '') .. sep):gmatch('([^' .. sep .. ']*)' .. sep) do if p ~= '' then out[#out + 1] = p end end
    return out
end

-- the slot's state: { raw = { [name] = string }, rows = { [id] = rec }, idx = { names }, order = { [tier] = { ids } }, ver, built = {} }
function G.state(owner, slot)
    if owner == nil or slot == nil then return nil end
    local k = ownerKey(owner, slot)
    local st = MEM[k]
    if st ~= nil then return st end
    st = { raw = {}, rows = {}, idx = {}, order = {}, ver = 1, built = {} }
    local idx = readRec(owner, slot, '_i')
    st.raw._i = idx
    for _, name in ipairs(split(idx, ',')) do
        local text = readRec(owner, slot, name)
        st.raw[name] = text
        local rec = text and G.recIn(text) or nil
        if rec ~= nil then
            st.rows[name] = rec
            st.idx[#st.idx + 1] = name
        end
    end

    for tier, l in pairs(TIER_L) do
        local text = readRec(owner, slot, '_o' .. l)
        st.raw['_o' .. l] = text
        if text ~= nil and text ~= '' then st.order[tier] = split(text, ',') end
    end

    MEM[k] = st
    return st
end

function G.erev(owner, slot) return getVar(owner, string.format('GOWN_EREV_%d', slot)) end

-- write the changed records back (names = the records touched), bump the edit revision
local function save(owner, slot, st, names)
    local live = {}
    for _, n in ipairs(st.idx) do if st.rows[n] ~= nil then live[#live + 1] = n end end
    st.idx = live
    for _, name in ipairs(names) do
        local text
        if name:sub(1, 2) == '_o' then
            local tier
            for t, l in pairs(TIER_L) do if '_o' .. l == name then tier = t end end
            text = (tier and st.order[tier]) and table.concat(st.order[tier], ',') or ''
        else
            text = st.rows[name] and G.recOut(st.rows[name]) or ''
        end
        writeRec(owner, slot, name, text, st.raw[name])
        st.raw[name] = text ~= '' and text or nil
    end

    local idx = table.concat(st.idx, ',')
    writeRec(owner, slot, '_i', idx, st.raw._i)
    st.raw._i = idx ~= '' and idx or nil
    st.ver, st.built = st.ver + 1, {}
    local n = G.erev(owner, slot) + 1
    setVar(owner, string.format('GOWN_EREV_%d', slot), n)
    return n
end

function G.forget(owner, slot) MEM[ownerKey(owner, slot)] = nil end

-----------------------------------
-- building: the shipped rows with the slot's records laid over them
-----------------------------------
-- the shipped spec of a row id anywhere in the job (all tiers, the player set too)
local function specOf(def, id)
    for _, set in ipairs({ def.tiers or {}, def.playerTiers or {} }) do
        for _, rows in pairs(set) do
            for _, r in ipairs(rows) do if r.id == id and r.spec ~= nil then return r.spec, r end end
        end
    end
end
G.specOf = specOf

-- the job (3 letters) of a loaded job other than def that ships row id (mate set or player set), or nil. nil too when the jobs are not wired.
local function liveElsewhere(def, id)
    local jobs = post.jobs ~= nil and try(post.jobs) or nil
    if type(jobs) ~= 'table' then return nil end
    for _, d in pairs(jobs) do
        if type(d) == 'table' and d ~= def then
            for _, set in ipairs({ d.tiers or {}, d.playerTiers or {} }) do
                for _, rows in pairs(set) do
                    for _, r in ipairs(rows) do if type(r) == 'table' and r.id == id then return tostring(d.job) end end
                end
            end
        end
    end
end

local HUMAN_RULES = { player = true, human = true }

-----------------------------------
-- `when=like(row=<id>)` / `action=like(row=<id>)`: what the window's picker sends for a line of the job's own gambits. It stands for that shipped
-- row's own condition list / action, whole: guard marks, nested tables (guard, ladder, opening tool) and the row settings they read cannot be
-- written in command words. Only the words are borrowed; the shipped rows themselves are not touched.
-----------------------------------
local function mergeKeys(spec, src)
    if type(src.keys) ~= 'table' then return end
    local k = copy(spec.keys or {})
    for n, v in pairs(src.keys) do k[n] = v end
    spec.keys = k
end

local function likeRow(def, args)
    local id = args and args.row
    local src
    -- tier=<name>: a tier's own variant of the row (the same id, other words and gates)
    if type(id) == 'string' and args.tier ~= nil then
        for _, r in ipairs((def.tiers or {})[args.tier] or {}) do if r.id == id then src = r.spec break end end
    end
    if src == nil then src = type(id) == 'string' and specOf(def, id) or nil end
    if src == nil then return nil, 'unknown_row:' .. tostring(id) end
    return src
end

local function expandLike(def, spec, rec)
    -- an added gambit starts from another row (from=): with a like() on it, that row's settings are not hers to carry
    if rec.custom and (type(spec.action) == 'table' and spec.action.type == 'like') then spec.keys = nil end
    for _, c in ipairs(spec.when or {}) do
        if rec.custom and c.cond == 'like' then spec.keys = nil end
    end

    local condSrc
    local when, found = {}, false
    for _, c in ipairs(spec.when or {}) do
        if c.cond == 'like' then
            if c.neg then return 'like_cannot_be_negated' end
            local src, why = likeRow(def, c.args)
            if src == nil then return why end
            for _, x in ipairs(src.when or {}) do when[#when + 1] = copy(x) end
            condSrc, found = src, true
        else
            when[#when + 1] = c
        end
    end

    if found then
        spec.when = when
        mergeKeys(spec, condSrc)
        if rec.ooc == nil then spec.ooc = condSrc.ooc end
        spec.town = condSrc.town
        -- the same target rule written bare keeps the arguments of the row the condition came from (range, lacking, jobs ...)
        local tg = condSrc.target
        if rec.target and rec.target.args == nil and tg and tg.args and tg.rule == rec.target.rule then spec.target = copy(tg) end
    end

    if type(spec.action) == 'table' and spec.action.type == 'like' then
        local over = spec.action.args or {}
        local src, why = likeRow(def, over)
        if src == nil then return why end
        spec.action = copy(src.action)
        for k, v in pairs(over) do
            if k ~= 'row' and k ~= 'tier' then
                spec.action.args = spec.action.args or {}
                spec.action.args[k] = v
            end
        end

        mergeKeys(spec, src)
        spec.sub, spec.heavy, spec.pull = src.sub, src.heavy, src.pull
        if rec.pos == nil then spec.pos = src.pos and copy(src.pos) or nil end
        if rec.level == nil then spec.minLevel = src.minLevel end
    end
end

-- a spec plus a record -> a built engine row, or nil, reason (logged by R.build)
local function buildOne(def, base, rec, id, actor)
    local spec = copy(base or {})
    spec.id = id
    if rec.target then spec.target = copy(rec.target) end
    if rec.action then spec.action = copy(rec.action) end
    if rec.args then
        spec.action = spec.action or {}
        spec.action.args = spec.action.args or {}
        for k, v in pairs(rec.args) do spec.action.args[k] = v end
    end
    if rec.when then spec.when = copy(rec.when) end
    if rec.label then spec.label = rec.label end
    if rec.level then spec.minLevel = rec.level end
    if rec.ooc ~= nil then spec.ooc = rec.ooc end
    if rec.pos ~= nil then spec.pos = rec.pos and copy(rec.pos) or nil end
    if rec.custom and rec.on ~= nil then spec.on = rec.on end
    local unlike = expandLike(def, spec, rec)
    if unlike ~= nil then return nil, unlike end
    if actor ~= nil then spec.actor = actor end
    if type(spec.action) ~= 'table' or spec.action.type == nil then return nil, 'no_action' end
    -- the safety invariant (never a house rule): no row names the human player as its target, and R.build refuses a player-set row that moves,
    -- faces, pulls or engages, and engage / disengage on the master
    local tr = spec.target and spec.target.rule
    if HUMAN_RULES[tr] then return nil, 'human_invariant' end
    if R.humanViolation(spec) then return nil, 'human_invariant' end
    if R.targets[tr or 'self'] == nil then return nil, 'unknown_target:' .. tostring(tr) end
    R.overlay = def.overlay
    local ok, row, why = pcall(R.build, spec)
    R.overlay = nil
    if not ok then return nil, 'build_error:' .. tostring(row) end
    if row == nil then return nil, tostring(why or 'refused') end
    if spec.sub ~= nil then row.sub = spec.sub end
    if type(def.postBuild) == 'function' then pcall(def.postBuild, row) end
    return row
end
G.buildOne = buildOne

local function indexOf(list, id)
    for i, r in ipairs(list) do if (type(r) == 'table' and r.id or r) == id then return i end end
end

-- lay a stored order over a list: the ids in the order first as stored, any other row right after its natural predecessor
local function reorder(list, order)
    local byId, natural = {}, {}
    for i, r in ipairs(list) do byId[r.id], natural[i] = r, r.id end
    local out, used = {}, {}
    for _, id in ipairs(order) do
        if byId[id] ~= nil and not used[id] then out[#out + 1], used[id] = byId[id], true end
    end

    for i, id in ipairs(natural) do
        if not used[id] then
            local at = 0
            for j = i - 1, 1, -1 do
                local p = indexOf(out, natural[j])
                if p ~= nil then at = p break end
            end
            table.insert(out, at + 1, byId[id])
            used[id] = true
        end
    end

    return out
end

-- the job rows of one tier for this slot (base = the shipped built rows of the tier). Cached until the next edit.
function G.rows(owner, slot, def, tier, base, actor)
    local st = G.state(owner, slot)
    if st == nil or (#st.idx == 0 and next(st.order) == nil) then return base end
    local c = st.built[tier]
    if c ~= nil and c.base == base and c.def == def and c.actor == actor then return c.list end
    local list, have = {}, {}
    for _, r in ipairs(base) do
        local rec = st.rows[r.id]
        local row = r
        if rec ~= nil and not rec.custom and r.spec ~= nil then
            local b, why = buildOne(def, r.spec, rec, r.id, actor)
            if b ~= nil then
                b.edited = true
                row = b
            else
                say(string.format('error: slot %s row %s: the stored edit does not build (%s); the shipped row runs', tostring(slot), r.id, tostring(why)))
            end
        end

        list[#list + 1] = row
        have[row.id] = true
    end

    local gone, other = {}, {}
    for _, name in ipairs(st.idx) do
        local rec = st.rows[name]
        if rec ~= nil and rec.custom and not have[name] then
            local baseSpec = rec.src and specOf(def, rec.src) or nil
            local b, why
            -- (live 12/14) a copy of a line removed for good (a tombstone in xk_ready.lua: WHM convert_sub_2 from convert_sub) can never build again;
            -- it warned "no_source_row" on every load. It is removed from the stored edits once, with one plain line. Any other missing source still warns.
            -- The stored edits are per slot, not per job: slot 0 is the player, who changes jobs. A source another loaded job ships (convert: an RDM line, a
            -- BLM tombstone) only leaves the copy out for this job, with one debug line per load of the slot; it is kept and builds again on that job.
            local live = rec.src ~= nil and baseSpec == nil and liveElsewhere(def, rec.src) or nil
            local dead = rec.src ~= nil and baseSpec == nil and live == nil and post.jobs ~= nil and post.retired ~= nil
                and post.retired(def.job, rec.src) or nil
            if live ~= nil then
                other[#other + 1] = string.format('%s (%s, a %s line)', name, rec.src, live)
            elseif dead ~= nil then
                gone[#gone + 1] = name
                print(string.format('[gown] slot %s added row %s copied %s, a line that was removed (%s): the copy is removed from the saved edits',
                    tostring(slot), name, rec.src, tostring(dead.why)))
            elseif rec.src ~= nil and baseSpec == nil then
                why = 'no_source_row:' .. rec.src
            else
                b, why = buildOne(def, baseSpec, rec, name, actor)
            end

            if b ~= nil then
                b.custom, b.src = true, rec.src
                local at = #list + 1
                if rec.after == 'first' then at = 1
                elseif rec.after ~= nil and rec.after ~= 'end' then
                    local p = indexOf(list, rec.after)
                    if p ~= nil then at = p + 1 end
                end
                table.insert(list, at, b)
                have[name] = true
            elseif dead == nil and live == nil then
                say(string.format('error: slot %s added row %s does not build (%s); left out', tostring(slot), name, tostring(why)))
            end
        end
    end

    if #other > 0 and not st.otherSaid then
        st.otherSaid = true             -- the state lives until the slot is read again from the charvars: one line per load of the slot
        say(string.format('slot %s added rows of another job left out for %s (kept): %s', tostring(slot), tostring(def.job), table.concat(other, ', ')))
    end

    -- the one-time cleanup: save() writes the records and bumps GOWN_EREV_<slot> (the window sees a changed revision) during this read. It runs at
    -- most once per record: the record leaves st.rows, the index and the stored order here, so no later load finds it again.
    if #gone > 0 then
        local names, drop = {}, {}
        for _, name in ipairs(gone) do
            st.rows[name], drop[name] = nil, true
            names[#names + 1] = name
        end
        for t, l in pairs(TIER_L) do
            local o = st.order[t]
            if o ~= nil then
                local keep = {}
                for _, id in ipairs(o) do if not drop[id] then keep[#keep + 1] = id end end
                if #keep ~= #o then
                    st.order[t] = #keep > 0 and keep or nil
                    names[#names + 1] = '_o' .. l
                end
            end
        end
        save(owner, slot, st, names)
    end

    if st.order[tier] ~= nil then list = reorder(list, st.order[tier]) end
    st.built[tier] = { base = base, def = def, actor = actor, list = list }
    return list
end

-----------------------------------
-- the commands. ctx = { owner, slot, def, tier, base (the shipped tier rows), actor, setSwitch = fn(rowId, on|nil) }
-- returns ok, info { row, erev, reason, text }
-----------------------------------
local function validId(v) return type(v) == 'string' and #v > 0 and #v <= 32 and v:find('^[%a][%w_]*$') ~= nil end
G.validId = validId

local function shippedIds(ctx)
    local out = {}
    for _, r in ipairs(ctx.base) do out[r.id] = true end
    return out
end

-- the merged record after changes c (on is a switch, never stored in the record of a shipped row)
local function merge(rec, c, base)
    rec = copy(rec or {})
    for _, k in ipairs({ 'target', 'action', 'when', 'level', 'label' }) do if c[k] ~= nil then rec[k] = copy(c[k]) end end
    if c.ooc ~= nil then rec.ooc = c.ooc end
    if c.pos ~= nil then
        if c.pos == false then
            rec.pos = false      -- cleared on purpose: a shipped row's own pos is dropped too
        else
            -- a bare pos.<key> keeps the spot she already has: the stored one, else the shipped row's own (SAM ws_close, WHM cure_red);
            -- with no spot anywhere (or after pos=none) there is nothing to tune: refused, not dropped without a word
            local np
            if c.pos.spot then np = {}
            elseif type(rec.pos) == 'table' then np = copy(rec.pos)
            elseif rec.pos == nil and base and type(base.pos) == 'table' then np = copy(base.pos)
            else np = {} end
            for k, v in pairs(c.pos) do np[k] = v end
            if np.spot == nil then return nil, 'bad_pos:no_spot' end
            rec.pos = np
        end
    end
    if c.whenAdd then
        rec.when = rec.when or nil
        local w = copy(rec.when or rec._baseWhen or {})
        for _, x in ipairs(c.whenAdd) do w[#w + 1] = copy(x) end
        rec.when = w
    end
    if c.args then
        rec.args = rec.args or {}
        for k, v in pairs(c.args) do rec.args[k] = v end
    end
    -- a new action replaces the old one whole: its earlier arg overrides go
    if c.action ~= nil and c.args == nil then rec.args = nil end
    rec._baseWhen = nil
    return rec
end

local function checkBuild(ctx, base, rec, id)
    local row, why = buildOne(ctx.def, base, rec, id, ctx.actor)
    if row == nil then return false, why end
    return true
end

-- the current full order of the slot's tier (ids)
local function currentOrder(ctx)
    local list = G.rows(ctx.owner, ctx.slot, ctx.def, ctx.tier, ctx.base, ctx.actor)
    local ids = {}
    for _, r in ipairs(list) do ids[#ids + 1] = r.id end
    return ids
end

function G.find(ctx, id)
    for _, r in ipairs(G.rows(ctx.owner, ctx.slot, ctx.def, ctx.tier, ctx.base, ctx.actor)) do if r.id == id then return r end end
end

function G.set(ctx, id, tokens)
    local st = G.state(ctx.owner, ctx.slot)
    local c, why = G.parseTokens(tokens, true)
    if c == nil then return false, { reason = why } end
    -- a row that is not ready ("Coming soon") cannot be switched ON: the line is refused, the other lines of a load go on
    if c.on == true and ctx.soon ~= nil and ctx.soon(id) ~= nil then return false, { reason = 'coming_soon' } end
    local shipped = shippedIds(ctx)
    local rec = st.rows[id]
    local base
    if rec ~= nil and rec.custom then
        base = rec.src and specOf(ctx.def, rec.src) or nil
    elseif shipped[id] then
        local r = indexOf(ctx.base, id) and ctx.base[indexOf(ctx.base, id)]
        base = r and r.spec
        if base == nil then return false, { reason = 'row_not_data' } end
    elseif specOf(ctx.def, id) ~= nil then
        -- a row of another tier: the edit is kept and applies whenever that row runs for her
        base = specOf(ctx.def, id)
    else
        return false, { reason = 'unknown_row' }
    end

    if c.whenAdd and (rec == nil or rec.when == nil) then
        rec = copy(rec or {})
        rec._baseWhen = copy(base and base.when or {})
    end
    local new, mwhy = merge(rec, c, base)
    if new == nil then return false, { reason = mwhy } end
    if rec ~= nil and rec.custom then new.custom, new.src, new.after = true, rec.src, rec.after end
    local touched = c.target or c.action or c.when or c.whenAdd or c.level or c.label or c.ooc ~= nil or c.args or c.pos ~= nil
    if touched then
        local ok, w = checkBuild(ctx, base, new, id)
        if not ok then return false, { reason = w } end
    end
    if new.custom and c.on ~= nil then new.on = c.on end
    if touched or (new.custom and c.on ~= nil) then
        if st.rows[id] == nil then st.idx[#st.idx + 1] = id end
        st.rows[id] = new
    end
    if c.on ~= nil and ctx.setSwitch then ctx.setSwitch(id, c.on) end
    local erev = save(ctx.owner, ctx.slot, st, { id })
    return true, { row = id, erev = erev }
end

function G.add(ctx, id, tokens)
    local st = G.state(ctx.owner, ctx.slot)
    local c, why = G.parseTokens(tokens, true)
    if c == nil then return false, { reason = why } end
    local shipped = shippedIds(ctx)
    -- a bare add (nothing but after= / on=) of a line this set already has switches it on: never a second copy of it
    if c.from == nil and c.id == nil and shipped[id] then
        local bare = true
        for _, tk in ipairs(tokens) do
            local k = tk:match('^([%a_]+)=')
            if k ~= 'after' and k ~= 'on' then bare = false end
        end
        if bare then
            local ok, info = G.set(ctx, id, { 'on=' .. (c.on == false and '0' or '1') })
            info = info or {}
            info.row = id
            return ok, info
        end
    end
    local src = c.from
    local newId = c.id
    if src == nil and specOf(ctx.def, id) ~= nil then src = id end
    -- a copy of a row that is not ready is not ready either
    if ctx.soon ~= nil and ((src ~= nil and ctx.soon(src) ~= nil) or (c.on == true and ctx.soon(id) ~= nil)) then return false, { reason = 'coming_soon' } end
    if newId == nil then
        if src == id and shipped[id] then
            -- a row of this tier: a copy under a new id
            for n = 2, 99 do
                local cand = (id:sub(1, 29)) .. '_' .. n
                if not shipped[cand] and st.rows[cand] == nil and specOf(ctx.def, cand) == nil then newId = cand break end
            end
        else
            newId = id
        end
    end

    if not validId(newId) then return false, { reason = 'bad_id' } end
    if shipped[newId] or st.rows[newId] ~= nil then return false, { reason = 'id_in_use' } end
    if src ~= newId and specOf(ctx.def, newId) ~= nil then return false, { reason = 'id_in_use' } end
    local base = nil
    if src ~= nil then
        base = specOf(ctx.def, src)
        if base == nil then return false, { reason = 'unknown_row:' .. src } end
    elseif c.action == nil then
        return false, { reason = 'needs_action_or_from' }
    end

    local rec, mwhy = merge(nil, c, base)
    if rec == nil then return false, { reason = mwhy } end
    rec.custom, rec.src = true, src
    rec.after = c.after
    if c.on ~= nil then rec.on = c.on end
    local ok, w = checkBuild(ctx, base, rec, newId)
    if not ok then return false, { reason = w } end
    st.rows[newId] = rec
    st.idx[#st.idx + 1] = newId
    local names = { newId }
    -- a stored order for this tier: put the new row where `after` says
    if st.order[ctx.tier] ~= nil then
        local o = st.order[ctx.tier]
        local at = #o + 1
        if rec.after == 'first' then at = 1 else
            local p = indexOf(o, rec.after)
            if p ~= nil then at = p + 1 end
        end
        table.insert(o, at, newId)
        names[#names + 1] = '_o' .. TIER_L[ctx.tier]
    end
    if c.on ~= nil and ctx.setSwitch then ctx.setSwitch(newId, c.on) end
    local erev = save(ctx.owner, ctx.slot, st, names)
    return true, { row = newId, erev = erev }
end

function G.move(ctx, id, how)
    local st = G.state(ctx.owner, ctx.slot)
    if TIER_L[ctx.tier] == nil then return false, { reason = 'unknown_tier' } end
    local ids = currentOrder(ctx)
    local i = indexOf(ids, id)
    if i == nil then return false, { reason = 'unknown_row' } end
    local to
    how = tostring(how or '')
    if how == 'up' then to = i - 1
    elseif how == 'down' then to = i + 1
    elseif how:match('^to=%d+$') then to = tonumber(how:match('%d+'))
    elseif how:match('^after=') then
        local a = how:sub(7)
        if a == 'first' then to = 1 else
            local p = indexOf(ids, a)
            if p == nil then return false, { reason = 'unknown_row:' .. a } end
            to = p < i and p + 1 or p
        end
    else
        return false, { reason = 'usage' }
    end

    to = math.max(1, math.min(#ids, to))
    if to ~= i then
        table.remove(ids, i)
        table.insert(ids, to, id)
    end
    st.order[ctx.tier] = ids
    local erev = save(ctx.owner, ctx.slot, st, { '_o' .. TIER_L[ctx.tier] })
    return true, { row = id, erev = erev, order = to }
end

function G.del(ctx, id)
    local st = G.state(ctx.owner, ctx.slot)
    local rec = st.rows[id]
    if rec == nil or not rec.custom then
        if shippedIds(ctx)[id] or specOf(ctx.def, id) ~= nil then return false, { reason = 'shipped_row_turn_it_off' } end
        return false, { reason = 'unknown_row' }
    end

    st.rows[id] = nil
    local names = { id }
    for tier, o in pairs(st.order) do
        local p = indexOf(o, id)
        if p ~= nil then table.remove(o, p) names[#names + 1] = '_o' .. TIER_L[tier] end
    end
    -- rows added after this one keep their place: they follow what it followed
    for _, n in ipairs(st.idx) do
        local r = st.rows[n]
        if r ~= nil and r.after == id then r.after = rec.after names[#names + 1] = n end
    end
    if post.clearRow then pcall(post.clearRow, ctx.owner, ctx.slot, id) end
    local erev = save(ctx.owner, ctx.slot, st, names)
    return true, { row = id, erev = erev }
end

function G.reset(ctx, id)
    local st = G.state(ctx.owner, ctx.slot)
    local rec = st.rows[id]
    if rec == nil then return true, { row = id, erev = G.erev(ctx.owner, ctx.slot) } end
    if rec.custom then return false, { reason = 'added_row_use_del' } end
    st.rows[id] = nil
    local erev = save(ctx.owner, ctx.slot, st, { id })
    return true, { row = id, erev = erev }
end

function G.clear(ctx)
    local st = G.state(ctx.owner, ctx.slot)
    local names = {}
    for _, n in ipairs(st.idx) do
        names[#names + 1] = n
        if st.rows[n] ~= nil and st.rows[n].custom and post.clearRow then pcall(post.clearRow, ctx.owner, ctx.slot, n) end
        st.rows[n] = nil
    end
    for tier, l in pairs(TIER_L) do
        if st.order[tier] ~= nil then st.order[tier] = nil names[#names + 1] = '_o' .. l end
    end
    local erev = save(ctx.owner, ctx.slot, st, names)
    return true, { erev = erev }
end

-- one [gown-rule] description per stored record: { row, custom, src, after, target, action, when, level, label }
function G.describe(ctx)
    local st = G.state(ctx.owner, ctx.slot)
    local out = {}
    for _, n in ipairs(st.idx) do
        local rec = st.rows[n]
        if rec ~= nil then
            local base = rec.custom and (rec.src and specOf(ctx.def, rec.src)) or nil
            if not rec.custom then
                local p = indexOf(ctx.base, n)
                base = p and ctx.base[p].spec or specOf(ctx.def, n)
            end
            local function eff(k) return rec[k] ~= nil and rec[k] or (base and base[k]) end
            local action = copy(eff('action'))
            if rec.args then
                action = action or { type = '-' }
                action.args = action.args or {}
                for k, v in pairs(rec.args) do action.args[k] = v end
            end
            local tg = eff('target') or { rule = 'self' }
            out[#out + 1] = { row = n, custom = rec.custom and 1 or 0, src = rec.src or '-', after = rec.after or '-',
                target = G.fmtId(tg.rule, tg.args), action = action and G.fmtId(action.type, action.args) or '-',
                when = G.fmtWhen(eff('when')), level = rec.level or (base and base.minLevel) or 1 }
        end
    end
    return out
end

-----------------------------------
-- the plain text Rule Set file (docs/GAMBIT_TEXT_FORMAT.md), id forms only (`target: ally_tank`, `when: hp_below(n=25) and not fight_off`,
-- `do: cast_spell(spell=CURE_III)`). Phrases ("ally: lowest HP") are for the tools (tools/presets/gambit_text.py) and are refused here.
-- -> { meta = { k = v }, rows = { { id, on, target, when, action, keys, level, label, from, ooc, line } }, errors = { "line n: ..." } }
-----------------------------------
function G.parseText(text)
    local out = { meta = {}, rows = {}, errors = {} }
    text = tostring(text or ''):gsub('^\239\187\191', '')
    local n, inHead, cur = 0, false, nil
    local function err(msg) out.errors[#out.errors + 1] = string.format('line %d: %s', n, msg) end
    for raw in (text .. '\n'):gmatch('([^\n]*)\n') do
        n = n + 1
        local line = raw:gsub('\r$', '')
        local s = line:gsub('^%s+', ''):gsub('%s+$', '')
        if s == '---' then
            inHead = not inHead
        elseif s:sub(1, 2) == '##' then
            local id = s:match('^##%s*%d*%.?%s*([%a][%w_]*)')
            if id == nil then err('a gambit heading needs a name: ## 1. my_row') cur = nil
            else
                cur = { id = id, on = true, line = n, keys = {} }
                local tail = s:match('%((.-)%)%s*$')
                if tail ~= nil then
                    local l = tail:lower()
                    if l:find('%f[%a]off%f[%A]') then cur.on = false end
                end
                out.rows[#out.rows + 1] = cur
            end
        elseif s ~= '' and s:sub(1, 1) ~= '#' then   -- (an empty line or a # line is a note)
            s = s:gsub('%s+#%s.*$', '')
            local k, v = s:match('^([%a][%w _]-)%s*:%s*(.-)%s*$')
            if k == nil then
                if cur ~= nil and (s:lower() == 'on' or s:lower() == 'off') then cur.on = s:lower() == 'on'
                elseif cur ~= nil then err('not a "key: value" line: ' .. s) end
            else
                k = k:lower():gsub('%s+', ' ')
                if cur == nil then
                    out.meta[k] = v
                elseif k == 'target' then
                    local t, why = G.parseTarget(v, false)
                    if t == nil then err('target: write the id form (ally_tank, foe_party_target): ' .. tostring(why)) else cur.target = t end
                elseif k == 'when' then
                    local list = {}
                    if v:lower() ~= 'none' then
                        for part in (v .. ' and '):gmatch('(.-)%s+[Aa][Nn][Dd]%s+') do
                            local neg = false
                            local p = part:gsub('^%s+', '')
                            if p:lower():sub(1, 4) == 'not ' then neg, p = true, p:sub(5) end
                            local id, args = G.idform(p, false)
                            if id == nil then err('when: write the id form (hp_below(n=25, who=self)): ' .. tostring(args)) list = nil break end
                            list[#list + 1] = { cond = id, args = args, neg = neg or nil }
                        end
                    end
                    if list ~= nil then cur.when = list end
                elseif k == 'do' then
                    local a, why = G.parseAction(v, false)
                    if a == nil then err('do: write the id form (cast_spell(spell=CURE_III)): ' .. tostring(why)) else cur.action = a end
                elseif k == 'set' then
                    for part in (v .. ','):gmatch('([^,]*),') do
                        local kk, vv = part:match('^%s*([%a_][%w_]*)%s+(%S+)%s*$')
                        if kk ~= nil then cur.keys[kk] = tonumber(vv) or vv elseif part:find('%S') then err('set: write "key value": ' .. part) end
                    end
                elseif k == 'level' then
                    cur.level = tonumber(v)
                elseif k == 'label' then
                    cur.label = v
                elseif k == 'from' then
                    cur.from = v:match('^[%a][%w_]*$')
                elseif k == 'ooc' then
                    local l = v:lower()
                    cur.ooc = (l == 'both') and 'both' or ((l == 'out of combat' or l == 'ooc') and true or false)
                elseif k == 'on' or k == 'off' then
                    local l = v:lower()
                    local yes = l == 'yes' or l == 'true' or l == '1' or l == 'on'
                    if k == 'on' then cur.on = yes else cur.on = not yes end
                end
            end
        end
    end

    return out
end

-- one parsed file -> the rule command lines that rebuild it for one slot (`rules clear` first; long lines split at `when+`). The addon sends the
-- same lines through its quiet queue when the server cannot read the file. specOf = fn(id) the shipped spec (nil: unknown row).
-- inTier = fn(id) true when the id is in the mate's running tier.
-- A row of another tier that is OFF is left out (nothing to run). Only the parts the file writes are sent; the rest stays the shipped row.
function G.toCommands(model, slotWord, shippedSpec, inTier, maxLen)
    maxLen = maxLen or 118
    local lines = { '!gown rules clear ' .. slotWord }
    -- the tokens in order, as many per line as fit (a token never moves ahead of an earlier one)
    local function emitAll(head, toks, nextHead)
        local i = 1
        repeat
            local line = head
            while i <= #toks and (line == head or #line + 1 + #toks[i] <= maxLen) do
                line = line .. ' ' .. toks[i]
                i = i + 1
            end
            lines[#lines + 1] = line
            head = nextHead
        until i > #toks
    end
    local prev, kept = 'first', {}
    for _, r in ipairs(model.rows) do
        local id = r.id
        local ship = shippedSpec(id)
        local here = ship ~= nil and inTier(id)
        if here or r.on ~= false or (ship == nil) then
            local toks = {}
            if r.target then toks[#toks + 1] = 'target=' .. G.fmtId(r.target.rule, r.target.args) end
            if r.action then toks[#toks + 1] = 'action=' .. G.fmtId(r.action.type, r.action.args) end
            if r.level then toks[#toks + 1] = 'level=' .. tostring(r.level) end
            if r.label and not here then toks[#toks + 1] = 'label=' .. enc((r.label:gsub(' ', '_'))):sub(1, 60) end
            local whenToks = {}
            if r.when then
                if #r.when == 0 then whenToks[1] = 'when=none' end
                for i, c in ipairs(r.when) do whenToks[#whenToks + 1] = (i == 1 and 'when=' or 'when+=') .. (c.neg and '!' or '') .. G.fmtId(c.cond, c.args) end
            end
            local setHead = '!gown rule set ' .. slotWord .. ' ' .. id
            if here then
                local all = { 'on=' .. (r.on == false and 0 or 1) }
                for _, t in ipairs(toks) do all[#all + 1] = t end
                for _, t in ipairs(whenToks) do all[#all + 1] = t end
                emitAll(setHead, all, setHead)
            else
                -- ship ~= nil: a row of another tier taken into this set; else a row of your own (from = the row it was copied from)
                local from = ship ~= nil and id or r.from
                local all = { 'after=' .. prev, 'on=' .. (r.on == false and 0 or 1) }
                if from ~= nil and from ~= id then all[#all + 1] = 'id=' .. id end
                local addHead = '!gown rule add ' .. slotWord .. ' ' .. (from or id)
                for _, t in ipairs(toks) do all[#all + 1] = t end
                -- the conditions follow in `set` lines once the row exists (an add line stays short)
                emitAll(addHead, all, setHead)
                if #whenToks > 0 then emitAll(setHead, whenToks, setHead) end
            end
            for k, v in pairs(r.keys or {}) do
                if type(v) == 'number' then lines[#lines + 1] = string.format('!gown set %s %s %s %s', slotWord, id, k, valueOut(v)) end
            end
            kept[#kept + 1] = id
            prev = id
        end
    end

    -- the file order is the priority: `rule order` lines (the first one starts the list, `+` lines go on with it)
    local head, first = '!gown rule order ' .. slotWord .. ' ', true
    local cur = ''
    for _, id in ipairs(kept) do
        local word = (cur == '' and '' or ',') .. id
        if cur ~= '' and #head + 1 + #cur + #word > maxLen then
            lines[#lines + 1] = head .. (first and '' or '+') .. cur
            first, cur = false, id
        else
            cur = cur .. word
        end
    end
    if cur ~= '' then lines[#lines + 1] = head .. (first and '' or '+') .. cur end
    return lines
end

-- !gown rule order <slot> id,id,...   (+id,id,... goes on with the list of the last order line). The listed rows lead in that order; any other
-- row follows the row it naturally follows.
function G.order(ctx, text)
    local st = G.state(ctx.owner, ctx.slot)
    if TIER_L[ctx.tier] == nil then return false, { reason = 'unknown_tier' } end
    text = tostring(text or '')
    local more = text:sub(1, 1) == '+'
    if more then text = text:sub(2) end
    local ids = more and copy(st.orderHead and st.orderHead[ctx.tier] or {}) or {}
    for _, id in ipairs(split(text, ',')) do
        if not validId(id) then return false, { reason = 'bad_id:' .. id } end
        ids[#ids + 1] = id
    end
    st.orderHead = st.orderHead or {}
    st.orderHead[ctx.tier] = ids
    st.order[ctx.tier] = copy(ids)
    local erev = save(ctx.owner, ctx.slot, st, { '_o' .. TIER_L[ctx.tier] })
    return true, { erev = erev }
end

return G
