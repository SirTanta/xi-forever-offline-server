-----------------------------------
-- Gambits Revamped: the Squad Speaker (docs/SQUAD_SPEAKER.md). The MATES speak, in character, in party chat, the same channel Squads uses
-- for its mate lines (master:printToPlayer(text, 4, mateName)). Every line comes from a gambit row whose action is `say` (gown_rows.lua):
-- Target + Condition + Action 'Say: <topic>'. Nothing is said that is not a row the player switched on.
--
-- Gates, all of them, every line:
--   * the row is ON (rows ship OFF; `!gown row <slot> <id> on`)
--   * the mate's speech switch is ON (GOWN_SPK_<key> = 1 on the master; default OFF; `!gown speak <slot> on`)
--   * the topic is not muted for her (GOWN_SPKM_<key> bit mask; `!gown speak <slot> mute <topic> on|off`)
--   * the condition just became true (one line per episode: a condition that stays true does not repeat)
--   * the topic cooldown (per mate), 8 s between two lines of one mate, 3 lines a minute for the whole squad
--   * at most 80 characters, letters / digits / ., ! ? ' - and spaces only
-- The human player is never made to speak: the player character and its proxy are refused here and in gown_rows.lua.
--
-- Smart: the text is chosen per situation from hand-written, in-character templates (per job and topic, with {foe} {tank} {master} {mate}
-- {mp} {hp} placeholders; no wiki prose). The variant rotates, never the same one twice in a row for a mate. OPTIONAL: a local Ollama model can
-- rephrase a line (switch GOWN_SPK_REFINE on the master, default OFF). That is file based, like the squad tactician: the engine writes
-- gown_speak_in.json and reads gown_speak_out.txt (tools/speech/speak_refine.py). It never waits: a refined line is used the NEXT time that
-- topic fires for that mate; no answer = the template line. Nothing leaves the PC.
-----------------------------------
local SP = { VERSION = 1 }
local os = os
-- auto-translate (gown_at.lua): spell, ability, weapon skill, zone and item names and stock phrases leave as real {auto-translate} phrases; plain text when
-- the module or a table entry is missing. The line the gates, caps and tests see stays the plain text.
local okAT, AT = pcall(require, 'modules/custom/lua/gambitsrevamped/gown_at')
if not okAT or type(AT) ~= 'table' then AT = nil end
SP.AT = AT

SP.MAX_LEN = 80
SP.MATE_GAP = 8          -- seconds between two lines of one mate
SP.SQUAD_CAP = 3         -- lines per SQUAD_WINDOW seconds for the whole squad of one player
SP.SQUAD_WINDOW = 60
SP.EPISODE_GAP = 5       -- a row whose condition passed less than this many seconds ago is the same episode (no repeat)
-- (pull-off step 5) the exchange files live beside the add-on's own, never in the dev team's server tree
SP.REFINE_IN = '../Ashita/config/addons/GambitsRevamped/gown_speak_in.json'
SP.REFINE_OUT = '../Ashita/config/addons/GambitsRevamped/gown_speak_out.txt'
SP.REFINE_TTL = 120      -- a refined line older than this is dropped

-- the topics, their bit in the mute mask and their default cooldown (seconds, per mate)
SP.TOPICS = { 'callout', 'warning', 'low_mp', 'low_hp', 'encounter', 'finish', 'restock' }
SP.COOLDOWN = { callout = 30, warning = 20, low_mp = 90, low_hp = 30, encounter = 600, finish = 120, restock = 120, test = 0 }
SP.TOPIC_BIT = {}
for i, t in ipairs(SP.TOPICS) do SP.TOPIC_BIT[t] = i end
SP.TOPIC_SET = { test = true }
for _, t in ipairs(SP.TOPICS) do SP.TOPIC_SET[t] = true end

-----------------------------------
-- templates: SP.TEMPLATES[template] = { any = { lines }, <JOB> = { lines } }. A job's own lines are tried first, then `any`.
-- Hand-written. Keep every line short and in character; placeholders are filled from the situation, a line whose placeholder has no value
-- is skipped.
-----------------------------------
SP.TEMPLATES = {
    third_eye = {
        any = { "Third Eye up. Let it swing at me.", "I see it coming. Third Eye's ready.", "Third Eye's up, I'll eat the next hit." },
    },
    hate_slip = {
        any = { "{tank}, it's about to turn on me. Easing off.", "Hate's slipping off {tank}. Grab it back!", "{tank}, it's eyeing me. Pull it back?" },
        BLM = { "{tank}, my nukes are drawing it. Holding a moment.", "Too much heat on me, {tank}. Take it back!" },
        WHM = { "{tank}, my cures are pulling it. Need it back!", "It's coming for the healer, {tank}!" },
        THF = { "{tank}, it's on my back. Grab it!", "Hate's on me, {tank}. Flash or provoke, please." },
    },
    low_mp = {
        any = { "MP's down to {mp} percent. Pacing myself.", "Running low on MP, {mp} percent left.", "Getting dry here, {mp} percent MP.",
                "No more MP!" },
        WHM = { "Only {mp} percent MP. Cures get thin from here.", "{mp} percent MP. Go easy on the pulls, please." },
        BLM = { "Down to {mp} percent MP. Nukes are slowing.", "{mp} percent MP. I need a breather after this." },
        RDM = { "{mp} percent MP. Saving it for the cures.", "Low on MP, {mp} percent. Convert soon." },
        SCH = { "{mp} percent MP. Stretching what I have.", "MP at {mp} percent. Careful, everyone." },
        BRD = { "{mp} percent MP. Songs will be fewer.", "Low on MP, {mp} percent. Keeping the key songs." },
        PLD = { "{mp} percent MP. Fewer cures from me.", "MP's at {mp} percent, {master}. Holding it with the shield." },
    },
    low_hp = {
        any = { "I'm hurting, {hp} percent HP!", "Need a cure here, {hp} percent!", "Ow. {hp} percent HP left.", "Help me out! {hp} percent HP!" },
        PLD = { "{hp} percent HP. Keep the cures coming!", "Taking a beating, {hp} percent!" },
        NIN = { "Shadows are gone, {hp} percent HP!", "{hp} percent HP. Need a cure fast!" },
        WHM = { "{hp} percent HP. Curing myself if I can.", "I'm low too, {hp} percent!" },
    },
    finish = {
        any = { "{foe} is almost done. Push!", "Nearly there, finish {foe}!", "{foe} is on its last legs.", "{foe} is almost down. Full attack!" },
        BLM = { "{foe} is nearly down. One more nuke.", "Almost there. Burning it down." },
    },
    -- generic encounter fallback (a foe with its own lines in SP.ENCOUNTERS uses those)
    encounter = {
        any = { "Careful with this one, {foe} hits hard.", "{foe}. Stay sharp, everyone.", "Here comes {foe}. Watch your spacing.", "Time for work!" },
    },
    -- town restock: said once when the party enters a town and an item an ON 'Use: <item>' line needs is running low. {items} = 'Ethers',
    -- 'Potions and Ethers' ...
    restock = {
        any = { "Running low on {items}. Did you pick some up for us?", "We're short on {items}. Stock up before we leave?",
                "{items} are running thin. Did you get some?", "In {zone}. We're short on {items}.",
                "We're in {zone}. Running low on {items}." },
        WHM = { "I'm nearly out of {items}. Could you buy more?", "Low on {items}, {master}. A few more would help." },
        BLM = { "Running low on {items}. Did you get some for us?", "{items} are almost gone. The shops are right here." },
        RDM = { "We're thin on {items}. Grab a few while in town?" },
        SCH = { "Our stock of {items} is low. Did you restock?", "Noting it: we're short on {items}." },
        BRD = { "Low on {items}, {master}. Shops are right here!" },
        PLD = { "We're short on {items}, {master}. Restock first?" },
        THF = { "Short on {items}. Buy some, I'll haggle.", "Out of {items} soon. Shops are right here." },
        SAM = { "We lack {items}. Buy more before we march out." },
        NIN = { "{items} are running low. Resupply before we leave." },
        RNG = { "Short on {items}. Quick stop at the shops?" },
    },
    -- the one line of "nobody can raise" as a gambit (row say_nobody_raise, condition leader_ko_nobody_raise): no mate of the squad can cast Raise now
    nobody_raise = {
        any = { "None of us can cast Raise. You will need a healer or a home point.", "Nobody here can cast Raise right now. A healer or a home point, then.",
                "No Raise from any of us. A healer or a home point is your way back." },
    },
    test = {
        any = { "{mate} here. Speech is working.", "Testing. {mate} can talk now.", "Can you hear me, {master}? Speech works." },
    },
}

-- encounter lines per foe (key = SP.key(name): lower case, letters and _ only). Hand-written short tactical lines, never wiki text.
SP.ENCOUNTERS = {
    fafnir = { "Fafnir. Nobody stand behind it, the tail sweeps.", "Big wyrm. Keep off its back.", "Fafnir! Watch the breath, stay off its rear." },
    nidhogg = { "Nidhogg. Stay off its back.", "Nidhogg. Spread out and watch the breath." },
    king_behemoth = { "King Behemoth. Spread out for the meteor.", "Big cat. Keep apart, it hits a crowd." },
}

-----------------------------------
-- the gambit rows (built by gambits_own.lua with gown_rows.lua; shared by every job, listed in the Speech tab). All OFF.
-- Mirror for the window: core/addon/GambitsRevamped/gr_speech.lua (ROWS) has the same ids.
-----------------------------------
local CASTERS = { WHM = true, BLM = true, RDM = true, SCH = true, BRD = true, PLD = true, DRK = true, SMN = true, BLU = true, GEO = true, RUN = true }
local TANKS = { PLD = true, NIN = true, RUN = true }
local NOT_TANK = {}
for _, j in ipairs({ 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH',
    'GEO' }) do NOT_TANK[j] = true end
SP.ROWS = {
    { id = 'say_third_eye', label = 'Say it when Third Eye goes up', on = false, ooc = false, jobs = { SAM = true },
      target = { rule = 'self' }, when = { { cond = 'my_status', args = { effect = 'THIRD_EYE' } } },
      action = { type = 'say', args = { topic = 'callout', template = 'third_eye' } } },
    { id = 'say_hate_slip', label = 'Warn the tank when the hate is slipping to me (level 3)', on = false, ooc = false, jobs = NOT_TANK,
      target = { rule = 'ally_tank' }, when = { { cond = 'hate_level', args = { who = 'self', level = 3 } } },
      action = { type = 'say', args = { topic = 'warning', template = 'hate_slip' } } },
    { id = 'say_low_mp', label = 'Say it when my MP is under 20%', on = false, ooc = true, jobs = CASTERS,
      target = { rule = 'self' }, when = { { cond = 'my_mp_under', args = { pct = 20 } } },
      action = { type = 'say', args = { topic = 'low_mp', template = 'low_mp' } } },
    { id = 'say_low_hp', label = 'Call for a cure when my HP is under 30%', on = false, ooc = false,
      target = { rule = 'self' }, when = { { cond = 'my_hp_under', args = { pct = 30 } } },
      action = { type = 'say', args = { topic = 'low_hp', template = 'low_hp' } } },
    { id = 'say_finish', label = 'Call the finish when the foe is under 10% HP', on = false, ooc = false,
      target = { rule = 'foe' }, when = { { cond = 'foe_hp_between', args = { lo = 1, hi = 10 } } },
      action = { type = 'say', args = { topic = 'finish', template = 'finish' } } },
    -- on = true: the Speech tab's per-mate speech switch (default OFF) is the gate; with speech on this line needs no second click. Condition items_short
    -- (gown_rows.lua): in a town, an ON use_item line of her mates has too little stock, once per visit, ONE mate speaks.
    { id = 'say_restock', label = 'Say it when we enter a town and an item I use is running low', on = true, ooc = true,
      target = { rule = 'self' }, when = { { cond = 'items_short' } },
      action = { type = 'say', args = { topic = 'restock', template = 'restock' } } },
    -- added by the "Add as a gambit" box of Gambits Options > KO: the one honest line when nobody of the squad can cast Raise. Ships OFF like the other say rows.
    { id = 'say_nobody_raise', label = 'Say it when you are down and nobody of us can cast Raise', on = false, ooc = true,
      target = { rule = 'self' }, when = { { cond = 'leader_ko_nobody_raise' } },
      action = { type = 'say', args = { topic = 'callout', template = 'nobody_raise' } } },
    { id = 'say_fafnir', label = 'Brief the party when the foe is Fafnir', on = false, ooc = false,
      target = { rule = 'foe' }, when = { { cond = 'foe_named', args = { name = 'Fafnir' } } },
      action = { type = 'say', args = { topic = 'encounter', foe = 'Fafnir' } } },
}
SP.TANKS = TANKS

function SP.rowSpecs()
    local out = {}
    for _, r in ipairs(SP.ROWS) do
        local c = {}
        for k, v in pairs(r) do c[k] = v end
        c.group, c.shared, c.speech = 'speech', true, true
        out[#out + 1] = c
    end
    return out
end

-----------------------------------
-- helpers
-----------------------------------
local function try(f, ...)
    local ok, v = pcall(f, ...)
    if ok then return v end
    return nil
end

local function now() return os.time() end

-- 'nanaa_mihgo' -> 'Nanaa Mihgo'
function SP.nice(name)
    local s = tostring(name or ''):gsub('_', ' '):gsub('%s+', ' ')
    s = s:gsub('^%s+', ''):gsub('%s+$', '')
    s = s:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end)
    return s
end

-- the allowed characters only, at most MAX_LEN; nil when nothing usable is left
function SP.clean(text)
    if type(text) ~= 'string' then return nil end
    local t = text:gsub("[^%w %.,!%?'%-]", ''):gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
    if t == '' or #t > SP.MAX_LEN then return nil end
    return t
end

function SP.key(name)
    return (tostring(name or ''):lower():gsub('%s+', '_'):gsub('[^%a_]', ''))
end

-- fill {placeholders}; nil when one has no value
function SP.fill(line, facts)
    local missing = false
    local out = line:gsub('{(%a+)}', function(k)
        local v = facts[k]
        if v == nil or v == '' then missing = true return '' end
        return tostring(v)
    end)
    if missing then return nil end
    return SP.clean(out)
end

local function hash(s)
    local n = 5381
    for i = 1, #s do n = (n * 33 + s:byte(i)) % 2147483647 end
    return n
end

-- the candidate lines for a template (job lines first) or a foe's encounter lines
function SP.candidates(template, job, foeKey)
    local out = {}
    if foeKey ~= nil and SP.ENCOUNTERS[foeKey] ~= nil then
        for _, l in ipairs(SP.ENCOUNTERS[foeKey]) do out[#out + 1] = l end
        return out
    end
    local T = SP.TEMPLATES[template or '']
    if T == nil then return out end
    for _, l in ipairs(T[tostring(job or ''):upper()] or {}) do out[#out + 1] = l end
    for _, l in ipairs(T.any or {}) do out[#out + 1] = l end
    return out
end

-- choose a line: rotate from a per-mate start, skip the one said last time, skip lines with a missing placeholder. Pure (tests call it).
-- st = { last = { [group] = index } } (changed: the chosen index is remembered)
function SP.pick(st, group, list, facts, seedName)
    if #list == 0 then return nil end
    st.last = st.last or {}
    local start = (hash(tostring(seedName or '') .. group) + (st.count or 0)) % #list
    for i = 0, #list - 1 do
        local idx = (start + i) % #list + 1
        if idx ~= st.last[group] or #list == 1 then
            local text = SP.fill(list[idx], facts)
            if text ~= nil then
                st.last[group] = idx
                st.count = (st.count or 0) + 1
                return text, idx
            end
        end
    end
    return nil
end

-----------------------------------
-- state: switches on the master (charvars), timers in memory
-----------------------------------
local ST, SQ, REF = {}, {}, { cache = {}, seq = os.time(), wrote = 0, read = 0, pending = {} }   -- seq starts at the clock: an old answer file never matches
SP.ST, SP.SQ, SP.REF = ST, SQ, REF

local function cv(master, name)
    local v = try(function() return master:getCharVar(name) end)
    return tonumber(v) or 0
end

local function setCv(master, name, v)
    pcall(function() master:setCharVar(name, v) end)
end

function SP.enabled(master, key) return master ~= nil and cv(master, 'GOWN_SPK_' .. tostring(key)) == 1 end
function SP.setEnabled(master, key, on) setCv(master, 'GOWN_SPK_' .. tostring(key), on and 1 or 0) end
function SP.refineOn(master) return master ~= nil and cv(master, 'GOWN_SPK_REFINE') == 1 end
-- auto-translate phrases in the lines: ON unless the master switched it off (`!gown speak at off`; GOWN_SPK_NOAT = 1)
function SP.atOn(master) return AT ~= nil and master ~= nil and cv(master, 'GOWN_SPK_NOAT') ~= 1 end
function SP.setAt(master, on) setCv(master, 'GOWN_SPK_NOAT', on and 0 or 1) end
function SP.setRefine(master, on) setCv(master, 'GOWN_SPK_REFINE', on and 1 or 0) end

function SP.muted(master, key, topic)
    local bit = SP.TOPIC_BIT[topic]
    if bit == nil then return false end
    local mask = cv(master, 'GOWN_SPKM_' .. tostring(key))
    return math.floor(mask / 2 ^ (bit - 1)) % 2 == 1
end

function SP.setMuted(master, key, topic, on)
    local bit = SP.TOPIC_BIT[topic]
    if bit == nil then return false end
    local name = 'GOWN_SPKM_' .. tostring(key)
    local mask = cv(master, name)
    local has = math.floor(mask / 2 ^ (bit - 1)) % 2 == 1
    if on and not has then mask = mask + 2 ^ (bit - 1) elseif not on and has then mask = mask - 2 ^ (bit - 1) end
    setCv(master, name, mask)
    return true
end

local function stOf(mid, key)
    local k = tostring(mid) .. ':' .. tostring(key)
    local s = ST[k]
    if s == nil then
        s = { at = -1000, topic = {}, ep = {}, last = {}, said = 0, lastTopic = '-', lastText = '' }
        ST[k] = s
    end
    return s
end
SP.stOf = stOf

-- may one more line go out for this squad now? (the rolling window of the player's whole squad)
local function squadRoom(mid, t)
    local q = SQ[mid] or {}
    local keep = {}
    for _, at in ipairs(q) do if t - at < SP.SQUAD_WINDOW then keep[#keep + 1] = at end end
    SQ[mid] = keep
    return #keep < SP.SQUAD_CAP
end

-- seconds until each topic may speak again for this mate (for the status line)
function SP.cooldowns(mid, key, t)
    t = t or now()
    local s = stOf(mid, key)
    local out = {}
    for _, topic in ipairs(SP.TOPICS) do
        local due = s.topic[topic]
        local left = due ~= nil and math.max(0, due - t) or 0
        left = math.max(left, s.at + SP.MATE_GAP - t)
        out[#out + 1] = topic .. ':' .. math.max(0, math.floor(left))
    end
    return table.concat(out, ',')
end

-----------------------------------
-- the optional refinement (Ollama, file based, never waits)
-----------------------------------
local function jsonStr(v)
    return '"' .. tostring(v or ''):gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' elseif c == '\\' then return '\\\\' end
        return ' '
    end) .. '"'
end

-- read the answer file at most every 2 s: "seq=<n> text=<line>" per line; a known seq becomes the cached line for its mate and topic
local function refineRead(t)
    if t - REF.read < 2 then return end
    REF.read = t
    local f = io.open(SP.REFINE_OUT, 'r')
    if f == nil then return end
    for line in f:lines() do
        local seq, text = line:match('^seq=(%d+)%s+text=(.*)$')
        local p = seq and REF.pending[tonumber(seq)] or nil
        if p ~= nil then
            REF.pending[tonumber(seq)] = nil
            local clean = SP.clean(text)
            if clean ~= nil and t - p.t <= SP.REFINE_TTL then REF.cache[p.k] = { text = clean, t = t } end
        end
    end
    f:close()
end

-- ask for a rephrasing of `draft` for next time (one request file, rewritten at most every 3 s)
local function refineAsk(t, k, facts, topic, draft)
    if t - REF.wrote < 3 then return end
    REF.wrote = t
    REF.seq = REF.seq + 1
    REF.pending[REF.seq] = { k = k, t = t }
    local f = io.open(SP.REFINE_IN, 'w')
    if f == nil then return end
    f:write(string.format('{"seq":%d,"t":%d,"mate":%s,"job":%s,"topic":%s,"foe":%s,"draft":%s,"max":%d}\n', REF.seq, t, jsonStr(facts.mate),
        jsonStr(facts.job), jsonStr(topic), jsonStr(facts.foe), jsonStr(draft), SP.MAX_LEN))
    f:close()
end

-----------------------------------
-- facts of the situation and the emit
-----------------------------------
local function nameOf(e)
    if e == nil then return nil end
    local n = try(function() return e:getPacketName() end)
    if n == nil or n == '' then n = try(function() return e:getName() end) end      -- the player's packet name is empty
    return n
end

function SP.facts(mob, ctx, H, R)
    local f = {}
    f.mate = SP.nice(nameOf(mob))
    f.job = ctx ~= nil and ctx.job or nil
    if f.job == nil and H ~= nil and H.JOB ~= nil then
        local id = try(function() return mob:getMainJob() end)
        for k, v in pairs(H.JOB) do if v == id then f.job = k end end
    end
    local master = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
    f.master = master ~= nil and SP.nice(try(function() return master:getName() end)) or nil
    local foe = R ~= nil and R.foeOf(mob, ctx) or (ctx ~= nil and ctx.foe) or nil
    f.foe = foe ~= nil and SP.nice(try(function() return foe:getName() end)) or nil
    f.foeKey = foe ~= nil and SP.key(try(function() return foe:getName() end)) or nil
    local tank = H ~= nil and try(function() return H.tankOf(mob) end) or nil
    f.tank = tank ~= nil and SP.nice(nameOf(tank)) or nil
    local mp, hp = try(function() return mob:getMPP() end), try(function() return mob:getHPP() end)
    local zone = try(function() return mob:getZoneName() end)
    if type(zone) == 'string' and zone ~= '' then f.zone = AT ~= nil and AT.zoneName(zone) or (zone:gsub('_', ' ')) end
    f.mp = mp ~= nil and math.floor(mp) or nil
    f.hp = hp ~= nil and math.floor(hp) or nil
    return f
end

-- party chat, as the mate (the channel Squads uses for its mate lines); logged under debug only
-- `wire` is the same line with auto-translate bytes (gown_at.lua); a send that fails with them is tried once more as plain text
local function emit(master, mob, text, debug, wire)
    local name = nameOf(mob)
    local ok = pcall(function() master:printToPlayer(wire or text, 4, name) end)
    if not ok and wire ~= nil and wire ~= text then
        wire = nil
        ok = pcall(function() master:printToPlayer(text, 4, name) end)
    end
    if ok and debug then print(string.format('[gown] chat %s: %s%s', tostring(name), text, wire ~= nil and wire ~= text and (' (auto-translate x' .. AT.count(wire) .. ')') or '')) end
    return ok, wire
end

-- the plain line as it goes out: the names in it as auto-translate phrases. Names that are only facts of the moment (the foe, the tank, the master, the
-- mate) are never turned; items only when the line is about those items (facts.atItems, set by the restock condition).
function SP.wire(master, text, facts)
    if AT == nil or not SP.atOn(master) then return text, 0 end
    facts = facts or {}
    local protect = {}
    for _, k in ipairs({ 'foe', 'tank', 'master', 'mate' }) do if facts[k] ~= nil then protect[#protect + 1] = facts[k] end end
    local ok, wire, n = pcall(AT.apply, text, { protect = protect, items = facts.atItems })
    if not ok or type(wire) ~= 'string' then return text, 0 end
    return wire, n
end

-- one line for this mate and topic, after every gate. Returns the text said, or nil plus why (tests read the why).
-- opts = { row (episode key), template, foe (encounter key), cooldown, test (the Test line button), debug, H, R }
function SP.speak(mob, ctx, topic, opts)
    opts = opts or {}
    local H, R = opts.H, opts.R
    local master = ctx ~= nil and ctx.master or try(function() return mob:getMaster() end)
    if master == nil then return nil, 'no master' end
    if (ctx ~= nil and ctx.isPlayer) or (H ~= nil and H.isPC ~= nil and try(H.isPC, mob)) then return nil, 'the player never speaks' end
    local key = opts.key
    if key == nil and H ~= nil and H.host ~= nil then key = try(H.host.keyOf, mob) end
    if key == nil then return nil, 'no mate key' end
    local mid = try(function() return master:getID() end) or 0
    local t = opts.now or now()
    local s = stOf(mid, key)
    if not opts.test then
        if not SP.enabled(master, key) then return nil, 'speech off' end
        if SP.muted(master, key, topic) then return nil, 'topic muted' end
        -- one line per episode: the condition passed last tick too = still the same situation
        -- (opts.once: the caller keeps its own once-per-event state, so the five second episode rule does not apply: a line that waited
        -- for the 8 s mate gap or the squad cap is tried again on the next tick)
        if not opts.once then
            local ek = opts.row or topic
            local prev = s.ep[ek]
            s.ep[ek] = t
            if prev ~= nil and t - prev < SP.EPISODE_GAP then return nil, 'same episode' end
        end
        local due = s.topic[topic]
        if due ~= nil and t < due then return nil, 'topic cooldown' end
    end
    if t - s.at < SP.MATE_GAP then return nil, 'mate gap' end
    if not squadRoom(mid, t) then return nil, 'squad cap' end
    local facts = SP.facts(mob, ctx, H, R)
    for k, v in pairs(opts.facts or {}) do facts[k] = v end
    local foeKey = opts.foe ~= nil and SP.key(opts.foe) or (topic == 'encounter' and facts.foeKey or nil)
    local group = foeKey and SP.ENCOUNTERS[foeKey] and ('enc_' .. foeKey) or (opts.template or topic)
    local text = SP.pick(s, group, SP.candidates(opts.template or topic, facts.job, foeKey), facts, facts.mate)
    if text == nil then return nil, 'no line fits' end
    -- the optional refinement: a fresh rephrasing waiting for this mate and topic replaces the template line once
    if SP.refineOn(master) and not opts.test then
        local ck = tostring(mid) .. ':' .. tostring(key) .. ':' .. topic
        pcall(refineRead, t)
        local c = REF.cache[ck]
        REF.cache[ck] = nil
        pcall(refineAsk, t, ck, facts, topic, text)
        if c ~= nil and t - c.t <= SP.REFINE_TTL then text = c.text end
    end
    local wire = SP.wire(master, text, facts)
    local sent, sentWire = emit(master, mob, text, opts.debug, wire)
    if not sent then return nil, 'send failed' end
    s.at = t
    s.said = s.said + 1
    s.lastTopic, s.lastText = topic, text
    s.lastWire = sentWire ~= text and sentWire or nil     -- the bytes that went out when auto-translate phrases were in the line (nil = plain)
    local cd = math.max(SP.MATE_GAP, tonumber(opts.cooldown) or SP.COOLDOWN[topic] or 30)
    s.topic[topic] = t + cd
    SQ[mid][#SQ[mid] + 1] = t
    return text
end

-- the `say` action of a row (gown_rows.lua). Always false: a spoken line never takes the tick's one action.
function SP.say(mob, ctx, row, a, H, R)
    a = a or {}
    local once = a.topic == 'restock'
    local ok, text = pcall(SP.speak, mob, ctx, a.topic, { row = row and row.id or nil, template = a.template, foe = a.foe, cooldown = a.cooldown, H = H, R = R,
        debug = SP.debug, facts = ctx ~= nil and ctx.speakFacts or nil, once = once })
    if once and ok and text ~= nil and R ~= nil and R.restockSaid ~= nil then pcall(R.restockSaid, mob, ctx) end     -- the visit's line is said
    return false
end

-- the machine line fields for one mate: on, refine, muted topics, lines said, last topic, seconds since, cooldowns
function SP.statusPairs(master, key)
    local mid = try(function() return master:getID() end) or 0
    local s = stOf(mid, key)
    local muted = {}
    for _, topic in ipairs(SP.TOPICS) do if SP.muted(master, key, topic) then muted[#muted + 1] = topic end end
    local t = now()
    return {
        { 'on', SP.enabled(master, key) and 1 or 0 }, { 'refine', SP.refineOn(master) and 1 or 0 }, { 'at', SP.atOn(master) and 1 or 0 },
        { 'muted', #muted > 0 and table.concat(muted, ',') or '-' }, { 'said', s.said }, { 'last', s.lastTopic },
        { 'ago', s.at > 0 and math.max(0, t - s.at) or '-' }, { 'cd', SP.cooldowns(mid, key, t) },
    }
end

-- prune the timers of mates not heard from for 10 minutes (called by the engine's sweep)
function SP.prune(t)
    t = t or now()
    for k, s in pairs(ST) do
        local newest = s.at
        for _, v in pairs(s.ep) do if v > newest then newest = v end end
        if t - newest > 600 then ST[k] = nil end
    end
end

return SP
