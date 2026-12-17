-- Optional XI Forever offline local-file exchange. Inputs are bounded data, not Lua.
-- Each (master, mate database id, job) has two banks. Only the next bank is written.
-- A single server charvar selects the complete, checked bank. A failed write leaves
-- the old pointer untouched. No stock tier, row switches, edits or Custom files change.
local N = { inbox = '../Ashita/config/addons/GambitsRevamped/', dir = 'modules/custom/lua/' }
local cache = {}
local function hash(s)
    local n = 1
    for i = 1, #s do n = (n * 257 + s:byte(i)) % 999999937 end
    return n
end
local function number(s)
    if type(s) ~= 'string' or #s > 9 or not s:match('^%d+$') then return nil end
    return tonumber(s)
end
local function read(path)
    local f = io.open(path, 'rb')
    if not f then return end
    local t = f:read(264193)
    f:close()
    if t and #t <= 264192 then return t end
end
local function write(path, data)
    local f = io.open(path, 'wb')
    if not f then return false end
    local ok = f:write(data)
    return f:close() and ok and read(path) == data
end
local function binding(p, key, job)
    local k = string.format('grn_%d_%d_%s', p:getID(), key, job)
    return k, string.format('GOWN_N_%d_%s', key, job)
end
local function bank(k, gen) return N.dir .. k .. '_' .. (gen % 2) .. '.dat' end
local function compile(meta, body)
    if meta.id == 0 then return body == '' end
    local g, def = N.rules, meta.def
    if not g or #body == 0 or #body > 262144 or body:find('%z') then return false end
    local parsed = g.parseText(body)
    local m = parsed.meta
    if #parsed.errors > 0 or m.format ~= '1' or m.kind ~= 'preset' or m.job ~= meta.job or
        not def.tiers[m.tier] or #parsed.rows > 100 then return false end
    local by, rows = {}, {}
    for _, r in ipairs(def.tiers[m.tier]) do by[r.id] = r.spec end
    local seen = {}
    for _, r in ipairs(parsed.rows) do
        if seen[r.id] or #r.id > 32 or not r.target or not r.action or
            (r.level and (r.level < 1 or r.level > 99 or r.level % 1 ~= 0)) then return false end
        local base = by[r.from or r.id] or g.specOf(def, r.from or r.id)
        if not base and (r.from or not r.when) then return false end
        -- Never accept a row alias for a shared system line, or lost template conditions.
        if N.reserved(r.id) then return false end
        local function normalizeLike(x)
            if x and (x.type=='like' or x.cond=='like') and x.args and x.args.tier then
                local t = tostring(x.args.tier):lower()
                x.args.tier = t:sub(1,1):upper() .. t:sub(2)
                if not def.tiers[x.args.tier] then return false end
            end
            return true
        end
        if not normalizeLike(r.action) then return false end
        for _,c in ipairs(r.when or {}) do if not normalizeLike(c) then return false end end
        r.custom, r.src = r.from ~= nil or not base, r.from
        local row = g.buildOne(def, base, r, r.id)
        if not row or row.shared then return false end
        row.custom, row.src, row.namedOn = r.custom, r.from, r.on == true
        row.keys = row.keys or {}
        for k, v in pairs(r.keys) do
            if type(v) ~= 'number' or v < 0 or v > 99999 or not N.keyAllowed(k, row) then return false end
            row.keys[k] = v
        end
        seen[r.id] = true
        rows[#rows+1] = row
    end
    meta.rows, meta.tier = rows, m.tier
    return true
end
local function decode(k, gen, job, def, data)
    if type(data) ~= 'string' then return end
    local h, body = data:match('^([^\n]+)\n(.*)$')
    if not h then return end
    local tag,g,id,del,sig = h:match('^(%w[%w_]*) (%d+) (%d+) (%d+) (%d+)$')
    if tag ~= k or number(g) ~= gen or not number(id) or not number(del) or
        number(sig) ~= hash(h:match('^(.*) %d+$') .. '\n' .. body) then return end
    local meta = { seq=gen, job=job, def=def, id=number(id), del=number(del), text=body, sig=hash(body) }
    if compile(meta, body) then return meta end
end
function N.current(p, key, job, def)
    local k, var = binding(p, key, job)
    local gen = p:getCharVar(var) or 0
    local st = cache[k]
    if st and st.seq == gen and st.def == def then return st end
    if gen == 0 then st = { seq=0, job=job, def=def, id=0, del=0, text='', sig=1 }
    else
        local ok, v = pcall(function() return decode(k, gen, job, def, read(bank(k, gen))) end)
        st = ok and v or { seq=gen, def=def, broken=true, rows={} }
    end
    cache[k] = st
    return st
end
function N.publish(p, key, job, def, old, id, del, body, valid)
    local k, var = binding(p, key, job)
    local nextGen = old.seq + 1
    if nextGen > 999999999 then return nil, 'limit' end
    local head = string.format('%s %d %d %d', k, nextGen, id, del)
    local data = head .. ' ' .. hash(head .. '\n' .. body) .. '\n' .. body
    local pending = decode(k, nextGen, job, def, data)
    if not pending then return nil, 'bad_snapshot' end
    if not valid() or (p:getCharVar(var) or 0) ~= old.seq then return nil, 'stale' end
    if not write(bank(k, nextGen), data) then return nil, 'save_failed' end
    if not valid() or (p:getCharVar(var) or 0) ~= old.seq then return nil, 'stale' end
    p:setCharVar(var, nextGen)
    if p:getCharVar(var) ~= nextGen then return nil, 'pointer_failed' end
    cache[k] = pending
    return pending
end
function N.apply(player, w, env)
    local op, slot, mid, key, job, seq, rev, id, sig = w[1],number(w[2]),number(w[3]),number(w[4]),w[5],number(w[6]),number(w[7]),number(w[8]),number(w[9])
    if #w ~= 9 or not slot or not key or key < 1 or not seq or not rev or not id or id < 1 or not sig or
        (op ~= 'on' and op ~= 'off' and op ~= 'delete') then return nil, 'usage' end
    local function valid()
        return mid == player:getID() and env.valid(slot,key,job,rev)
    end
    if not valid() then return nil,'stale' end
    local def = env.def(key)
    if not def then return nil,'job_unsupported' end
    local old = N.current(player,key,job,def)
    if old.broken then return nil, 'bad_bank' end
    if old.seq ~= seq then return nil, 'stale' end
    local body, active, del = old.text, old.id, 0
    if op == 'on' then
        local k = binding(player,key,job)
        body = read(N.inbox .. k .. '_' .. (seq % 2) .. '.pending')
        if not body or hash(body) ~= sig then return nil,'draft_changed' end
        active = id
    elseif op == 'off' then
        if old.id ~= id then return nil,'not_selected' end
        active, body = 0, ''
    else
        if old.id == id then return nil,'active' end
        del = id
    end
    return N.publish(player,key,job,def,old,active,del,body,valid)
end
return N
