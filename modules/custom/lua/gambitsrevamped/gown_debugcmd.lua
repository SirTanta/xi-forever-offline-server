-----------------------------------
-- Gambits Revamped: `!gown debug report`, the engine's half of the add-on's Debug report. READ ONLY.
--
-- It answers one question for the player who asked: what does the engine see right now for my mates. It answers with a few [gown-debug] machine lines to that
-- player only and does nothing else: no charvar or local var is written, no mate is touched, nothing is scheduled, nothing is remembered. It is not on a timer
-- and nothing of it runs for a player who did not type it (or press the add-on's Debug report button). The old `!gown debug` (on/off of the server log) is
-- unchanged: only the word `report` after it comes here.
--
-- The answer, one machine line each (values have no spaces; underscores stand for spaces):
--   [gown-debug] part=engine v=1 build=<id> seam=ok|<text> backend=squads mode=gambits|squads push=0|1 debug=0|1 mates=<n>
--   [gown-debug] part=hooks trust_gate=built_in|not_seen|unknown named=0|1 reload=0|1 raise=0|1 swap=0|1 wear=0|1 castguard=0|1 attach=absent|present
--   [gown-debug] part=switches bard=0|1 raise=0|1 swap=0|1 gear=0|1 var=<GOWN_SW_OFF mask>
--   [gown-debug] part=mate slot=<n> key=<db id> name= job= lvl= owner=0|1|2 state=stock|stopped|ready|armed|active|not_out idle=0|1 hook=0|1 out=0|1
--   [gown-debug] part=why slot=<n> reason=<word> ticking=0|1 rows=<n|-> last=<row|-> last_ago=<s|-> whyrow=<row:reason|...|unknown>
--   [gown-debug] part=end lines=<n> mates=<n>
-- `attach` only looks at package.loaded: the attach registry is never required from here, so it does not have to exist.
-----------------------------------
local D = { VERSION = 1 }

local function tok(v)
    v = tostring(v == nil and '-' or v)
    v = v:gsub('%s+', '_')
    return v
end

local function try(fn, ...)
    local ok, a = pcall(fn, ...)
    if ok then return a end
    return nil
end

-- the reason a mate's rows do not run, as one word: the first of these that holds
D.REASONS = {
    not_out = 'not_in_the_party',
    stock = 'squads_runs_her',
    stopped = 'stopped_held_until_activate',
    needs_call = 'called_before_load_call_her_again',
    ready = 'ready_runs_no_row_until_activate',
    squad_mode = 'squad_mode_is_squads',
    no_rules = 'no_rules_for_her_job',
    not_ticking = 'owned_but_no_recent_tick',
    running = 'running',
}

-- env (all supplied by gambits_own.lua, none of them writes):
--   env.build            the engine build id
--   env.host             gown_host (roster, mates, ownerPeek, hookSeen, seamOk)
--   env.owner(player, key), env.isIdle(player, key), env.modeOf(player), env.pushOn(player), env.debug (boolean), env.swOff(player, name), env.swVar(player)
--   env.jobName(id), env.hasJobFile(id), env.tick(player, key) -> { t =, rev = } or nil, env.rev(player, key), env.last(player, key) -> row, at
--   env.why(mate) -> { row = kind } or nil, env.gate(mate) -> 'built_in' | 'not_seen', env.hooks() -> { name = boolean }, env.now()
function D.read(player, env)
    local host = env.host
    local info = { build = env.build, mates = {} }
    info.seam = host.seamOk() and 'ok' or host.seamInfo()
    info.backend = host.backend
    info.mode = env.modeOf(player)
    info.push = env.pushOn(player) and 1 or 0
    info.debug = env.debug and 1 or 0
    info.hooks = env.hooks()
    info.switches = {}
    for _, name in ipairs({ 'bard', 'raise', 'swap', 'gear' }) do info.switches[name] = env.swOff(player, name) and 0 or 1 end
    info.switch_var = env.swVar(player)
    info.gate = 'unknown'

    local roster = {}
    local pid = try(function() return player:getID() end)
    local getSquad = rawget(_G, 'GetSquad')
    local list = type(getSquad) == 'function' and pid ~= nil and try(getSquad, pid) or nil
    if type(list) == 'table' then
        for _, e in pairs(list) do
            local id, slot = tonumber(e.id), tonumber(e.slot)
            if id ~= nil and slot ~= nil then roster[#roster + 1] = { id = id, slot = slot } end
        end
        table.sort(roster, function(a, b) return a.slot < b.slot end)
    end
    local mates = try(function() return host.mates(player) end) or {}
    for _, r in ipairs(roster) do
        local mate
        for _, e in ipairs(mates) do
            if host.keyOf(e) == r.id then mate = e end
        end
        local m = { slot = r.slot, key = r.id, owner = host.ownerPeek(player, r.id) }
        m.idle = env.isIdle(player, r.id)
        m.out = mate ~= nil
        if mate ~= nil then
            m.name = try(function() return mate:getPacketName() end)
            local jobId = try(function() return mate:getMainJob() end)
            m.job = jobId ~= nil and env.jobName(jobId) or nil
            m.level = try(function() return mate:getMainLvl() end)
            m.hook = host.hookSeen(mate)
            m.has_rules = jobId ~= nil and env.hasJobFile(jobId) or false
            m.why = env.why(mate)
            m.rec = env.rowrec ~= nil and env.rowrec(mate) or nil
            local g = env.gate(mate)
            if g == 'built_in' or info.gate == 'unknown' then info.gate = g end
        end
        local tk = env.tick(player, r.id)
        local rev = env.rev(player, r.id)
        m.ticking = tk ~= nil and (env.now() - (tk.t or 0)) <= 3 and tk.rev == rev
        m.rev = rev
        m.last, m.last_at = env.last(player, r.id)
        m.state = 'not_out'
        if m.owner == 0 then m.state = 'stock'
        elseif m.owner == 2 then m.state = 'stopped'
        elseif m.owner == 1 then
            if m.idle then m.state = 'ready' elseif m.ticking then m.state = 'active' else m.state = 'armed' end
        end
        -- the first reason that holds, in the order the engine decides
        local why
        if not m.out then why = D.REASONS.not_out
        elseif m.owner == 0 then why = D.REASONS.stock
        elseif m.owner == 2 then why = D.REASONS.stopped
        elseif not m.hook then why = D.REASONS.needs_call
        elseif m.idle then why = D.REASONS.ready
        elseif m.ticking then why = D.REASONS.running
        elseif info.mode == 'squads' then why = D.REASONS.squad_mode
        elseif not m.has_rules then why = D.REASONS.no_rules
        else why = D.REASONS.not_ticking end
        m.reason = why
        info.mates[#info.mates + 1] = m
    end
    return info
end

-- the lines of one answer (strings)
function D.lines(info)
    local out = {}
    local function add(parts) out[#out + 1] = '[gown-debug] ' .. table.concat(parts, ' ') end
    add({ 'part=engine', 'v=' .. D.VERSION, 'build=' .. tok(info.build), 'seam=' .. tok(info.seam), 'backend=' .. tok(info.backend), 'mode=' .. tok(info.mode),
        'push=' .. info.push, 'debug=' .. info.debug, 'mates=' .. #info.mates })
    local h = info.hooks or {}
    local function f(name) return h[name] and 1 or 0 end
    add({ 'part=hooks', 'trust_gate=' .. tok(info.gate), 'named=' .. f('named'), 'reload=' .. f('reload'), 'raise=' .. f('raise'), 'swap=' .. f('swap'),
        'wear=' .. f('wear'), 'castguard=' .. f('castguard'), 'attach=' .. (h.attach and 'present' or 'absent') })
    local s = info.switches
    add({ 'part=switches', 'bard=' .. s.bard, 'raise=' .. s.raise, 'swap=' .. s.swap, 'gear=' .. s.gear, 'var=' .. tok(info.switch_var) })
    for _, m in ipairs(info.mates) do
        add({ 'part=mate', 'slot=' .. m.slot, 'key=' .. m.key, 'name=' .. tok(m.name), 'job=' .. tok(m.job), 'lvl=' .. tok(m.level), 'owner=' .. m.owner,
            'state=' .. m.state, 'idle=' .. (m.idle and 1 or 0), 'hook=' .. (m.hook and 1 or 0), 'out=' .. (m.out and 1 or 0) })
        local why = {}
        for row, kind in pairs(m.why or {}) do why[#why + 1] = tok(row) .. ':' .. tok(kind) end
        table.sort(why)
        local whyrow = #why > 0 and table.concat(why, '|', 1, math.min(#why, 2)):sub(1, 70) or 'unknown'
        local rec = m.rec
        add({ 'part=why', 'slot=' .. m.slot, 'reason=' .. tok(m.reason), 'ticking=' .. (m.ticking and 1 or 0), 'last=' .. tok(m.last),
            'last_ago=' .. (m.last_at and tok(math.max(0, info.now - m.last_at)) or '-'), 'whyrow=' .. whyrow,
            'rowrec=' .. (rec == nil and 'none' or ('age_' .. math.max(0, info.now - rec.at))) })
        if rec ~= nil then D.rowLines(add, m.slot, rec) end
    end
    add({ 'part=end', 'lines=' .. (#out + 1), 'mates=' .. #info.mates })
    return out
end

-- the rows of the last recorded decision (`!gown why snap|on` was asked): in list order, the row that acted, every row before it with its reason, and the rows
-- after it as "earlier_won". At most ROWS_MAX rows around the one that acted.
D.ROWS_MAX = 24
function D.rowLines(add, slot, rec)
    local order, winner = rec.order or {}, nil
    for i, id in ipairs(order) do if id == rec.winner then winner = i end end
    local first = 1
    if winner ~= nil then first = math.max(1, winner - 16) end
    local last = math.min(#order, first + D.ROWS_MAX - 1)
    for i = first, last do
        local id = order[i]
        local r = rec.rows[id]
        local k, d = 'not_reached', '-'
        if r ~= nil then k, d = r.k, r.d
        elseif winner ~= nil and i > winner then k, d = 'earlier_won', tok(rec.winner) end
        add({ 'part=row', 'slot=' .. slot, 'n=' .. i, 'id=' .. tok(id), 'k=' .. tok(k), 'd=' .. tok(d):sub(1, 60) })
    end
end

-- `!gown sahold off|on|status`: a diagnostic for one fight. off = Sneak Attack no longer switches the mate's auto attack off while her weapon skill is due
-- (H.saholdOff, in memory, gone on a server restart, never saved to a database, list or charvar). It changes nothing about when Sneak or Trick Attack fire.
function D.sahold(player, word, H)
    local say = function(t) player:printToPlayer('[gown] ' .. t) print('[gown] ' .. t) end
    if word == 'off' then
        H.saholdOff = true
        say('sahold: hold OFF for this session (diagnostic)')
    elseif word == 'on' then
        H.saholdOff = nil
        say('sahold: hold ON (default)')
    else
        say('sahold: hold ' .. (H.saholdOff == true and 'OFF for this session (diagnostic)' or 'ON (default)'))
    end
end

-- read, format and tell the player (only him). One guarded call: a failure says so in one line and changes nothing.
function D.reportCmd(player, env)
    local ok, lines = pcall(function()
        local info = D.read(player, env)
        info.now = env.now()
        return D.lines(info)
    end)
    if not ok then
        lines = { '[gown-debug] part=error reason=' .. tok(tostring(lines):match('^[^\n]*') or 'failed'), '[gown-debug] part=end lines=2 mates=0' }
    end
    for _, l in ipairs(lines) do player:printToPlayer(l) end
    return #lines
end

return D
