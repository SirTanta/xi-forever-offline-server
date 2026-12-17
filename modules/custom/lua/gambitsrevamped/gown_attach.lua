-----------------------------------
-- The attach registry: every wrapper, override and listener of ours that sits in the path of an upstream (XI Forever) function is installed here, ONLY
-- while at least one player on the server has an Active Gambits mate, and taken off again when the last one is gone ("it doesn't touch
-- their shit unless we flip our switches"; Ready = stock). A server where nobody pressed Activate has none of them in its call paths.
--
--   A.register(name, { install = fn, remove = fn })   idempotent by name (a hot reload of the owning file registers the new functions; the state stays).
--                                                     install() returns a handle (a table with remove()), true, or false/nil = "not possible now"
--                                                     (the target is not defined yet): it is tried again on the next note(). remove() is optional when
--                                                     the handle has one.
--   A.note(id, active)    id = the player's id. A player with an Active mate calls this every pass (a lease of A.TTL seconds); the first one attaches
--                         everything, and a note with active == false (or a lease that ran out) for the last one detaches everything.
--   A.wrap{ get = fn, set = fn, build = fn(orig) -> inner }   wrap one function: the wrapper calls inner(...) and, once dead, goes straight to orig.
--                         remove() puts orig back only when the wrapper is still the current value; when someone stacked a function above ours,
--                         the wrapper stays in their chain as a pass-through to orig (never remove a function that is not ours to remove).
--   A.field(tbl, key, build)  A.wrap on tbl[key];  A.global(name, build)  A.wrap on rawget/rawset(_G, name)
--
-- Pure Lua: no game call. State lives in GOWN_PERSIST.attach (a hot reload of the engine files keeps the handles).
-----------------------------------
local A = {}

local persist = rawget(_G, 'GOWN_PERSIST')
if type(persist) ~= 'table' then persist = {} end
persist.attach = persist.attach or { items = {}, order = {}, live = {}, on = false, errors = {} }
local S = persist.attach
A.state = S

A.TTL = 6                                       -- seconds a player's note stays valid without a renewal (the pass loop renews it once a second)

local function now() return os.time() end

local function note_error(name, what, err)
    S.errors[#S.errors + 1] = tostring(name) .. ' ' .. tostring(what) .. ': ' .. tostring(err)
    if #S.errors > 20 then table.remove(S.errors, 1) end
end

local function install_one(name, it)
    if it.on then return end
    local ok, h = pcall(it.spec.install)
    if ok and h ~= nil and h ~= false then
        it.on, it.handle = true, h
    elseif not ok then
        note_error(name, 'install', h)
    end
end

local function remove_one(name, it)
    if not it.on then return end
    local h = it.handle
    it.on, it.handle = false, nil
    local ok, err
    if type(it.spec.remove) == 'function' then
        ok, err = pcall(it.spec.remove, h)
    elseif type(h) == 'table' and type(h.remove) == 'function' then
        ok, err = pcall(h.remove)
    else
        ok = true
    end
    if not ok then note_error(name, 'remove', err) end
end

function A.attachAll()
    S.on = true
    for _, name in ipairs(S.order) do install_one(name, S.items[name]) end
end

-- listeners on entities of theirs (a mate): added through here, they are taken off again at zero, and the local vars that say "listening" are reset so the
-- code that adds them runs again when a mate is Active again. resets = { { 'LOCALVAR', 0 }, ... }
S.listeners = S.listeners or {}
function A.listen(mob, event, name, fn, resets)
    mob:addListener(event, name, fn)
    local okI, id = pcall(function() return mob:getID() end)
    if not okI or id == nil then return end
    local rec = S.listeners[id]
    if rec == nil or rec.mob ~= mob then
        rec = { mob = mob, names = {}, resets = {} }
        S.listeners[id] = rec
    end
    local seen = false
    for _, n in ipairs(rec.names) do if n == name then seen = true end end
    if not seen then rec.names[#rec.names + 1] = name end
    for _, kv in ipairs(resets or {}) do rec.resets[kv[1]] = kv[2] end
end

-- the body still exists in the world (a mate zoned out or was dismissed while the detach ran: the engine keeps the old handle but reports every call on it
-- as "an entity that no longer exists"). A deleted body answers no zone; there is nothing left to reset on it.
local function body_live(mob)
    local ok, z = pcall(function() return mob:getZone() end)
    return ok and z ~= nil
end

local function reset_vars(rec)
    if not body_live(rec.mob) then return end
    for k, v in pairs(rec.resets) do pcall(function() rec.mob:setLocalVar(k, v) end) end
end

function A.dropListeners()
    local recs = S.listeners
    S.listeners = {}
    for _, rec in pairs(recs) do
        -- a deleted body is gone with its listeners: no call on it at all
        if body_live(rec.mob) then
            for _, name in ipairs(rec.names) do pcall(function() rec.mob:removeListener(name) end) end
            reset_vars(rec)
        end
    end
end

-- one named listener of one body (her Stop): taken off, and the local vars that say "listening" are reset only when it was the last of hers here
function A.dropOne(id, name)
    local rec = S.listeners[id]
    if rec == nil then return false end
    local kept, found = {}, false
    for _, n in ipairs(rec.names) do
        if n == name then found = true else kept[#kept + 1] = n end
    end
    if not found then return false end
    if body_live(rec.mob) then pcall(function() rec.mob:removeListener(name) end) end
    rec.names = kept
    if #kept == 0 then
        S.listeners[id] = nil
        reset_vars(rec)
    end
    return true
end

function A.listenerCount()
    local n = 0
    for _, rec in pairs(S.listeners) do n = n + #rec.names end
    return n
end

function A.detachAll()
    S.on = false
    A.dropListeners()
    for i = #S.order, 1, -1 do
        local name = S.order[i]
        remove_one(name, S.items[name])
    end
end

-- the number of players whose lease is still valid (expired ones are dropped here)
function A.count()
    local t, n = now(), 0
    for id, at in pairs(S.live) do
        if t - at > A.TTL then S.live[id] = nil else n = n + 1 end
    end
    return n
end

-- attach on the first live player, detach at zero; items that could not install yet are tried again while attached
function A.sync()
    local n = A.count()
    if n > 0 and not S.on then
        A.attachAll()
    elseif n == 0 and S.on then
        A.detachAll()
    elseif S.on then
        for _, name in ipairs(S.order) do
            local it = S.items[name]
            if not it.on then install_one(name, it) end
        end
    end
    return S.on
end

function A.note(id, active)
    if id == nil then return S.on end
    if active == true then S.live[id] = now() else S.live[id] = nil end
    return A.sync()
end

-- a wrapper calls this on entry: a lease that ran out (the last Active player left without a note) detaches here
function A.check()
    if S.on and A.count() == 0 then A.detachAll() end
    return S.on
end

function A.on() return S.on end

function A.register(name, spec)
    local it = S.items[name]
    if it == nil then
        it = { spec = spec, on = false }
        S.items[name] = it
        S.order[#S.order + 1] = name
    else
        it.spec = spec                          -- a reload: the new functions, the handle and the state stay
    end
    if S.on and not it.on then install_one(name, it) end
    return it
end

-- take one item off now (a setting turned it off); it stays registered and is tried again at the next sync, where its install() decides
function A.release(name)
    local it = S.items[name]
    if it ~= nil then remove_one(name, it) end
end

function A.attached(name)
    local it = S.items[name]
    return it ~= nil and it.on == true
end

function A.names()
    local out = {}
    for i, name in ipairs(S.order) do out[i] = name end
    return out
end

-- one wrapped function. spec.get() = the current function, spec.set(f) puts a function in its place, spec.build(orig) returns the function the wrapper
-- calls while it is live (inner(...) is the whole behaviour; it calls orig itself). Returns a handle { orig, wrapper, remove, dead() } or nil.
function A.wrap(spec)
    local orig = spec.get()
    if type(orig) ~= 'function' then return nil end
    local h = { orig = orig, off = false }
    local inner = spec.build(orig)
    local function wrapper(...)
        if h.off then return orig(...) end
        A.check()
        if h.off then return orig(...) end
        return inner(...)
    end
    h.wrapper = wrapper
    function h.dead() return h.off end
    function h.remove()
        h.off = true
        if spec.get() == wrapper then spec.set(orig) end
    end
    spec.set(wrapper)
    return h
end

function A.field(tbl, key, build)
    if type(tbl) ~= 'table' then return nil end
    return A.wrap({ get = function() return tbl[key] end, set = function(f) tbl[key] = f end, build = build })
end

function A.global(name, build)
    return A.wrap({ get = function() return rawget(_G, name) end, set = function(f) rawset(_G, name, f) end, build = build })
end

return A
