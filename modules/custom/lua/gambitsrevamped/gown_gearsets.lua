--[[
gown_gearsets.lua: the data model of the MATE gear sets (GearSwap, release 1 step 6). SCAFFOLDING ONLY.

Pure Lua. No host calls, no equip, no stat change, no I/O of its own (the caller hands in a read function). Nothing in the engine
requires this file in 1.0: it is inert until a later release wires an applier behind GAMBITS_GEARSWAP_ENABLED (default off).
See docs/GEARSWAP_DESIGN.md.

Mate gear sets are STATS ONLY: a set never changes what the mate looks like (no model, no lockstyle, no worn-slot write, no packet)
and never touches the saved Squads outfit or the Main Gear. A set may name only gear the squad OWNS (squad_unlock); that ownership is
checked by the server at apply time, never here (the addon cannot see squad_unlock).

Schema (a Lua file that returns one table; job-based, never name-based):

  return {
      version = 1,
      jobs = {
          WHM = {
              sets = {
                  { name = 'Cure Potency', abbr = 'CURE', phase = 'midcast',
                    slots = { body = 12345, hands = 23456 } },          -- item ids, one per slot name below
              },
          },
      },
  }

  name   1..32 chars, unique per job (case-insensitive)
  abbr   1..6 chars [A-Z0-9], the short label a gambit row's gear dropdown shows; defaults to the first 6 letters of name
  phase  'precast' | 'midcast' | 'resolve'   (no idle / aftercast: a mate is never re-dressed between actions)
  slots  slot name -> positive integer item id. Unknown slot names are dropped with a problem line.
]]

local GS = { VERSION = 1, ENABLED_DEFAULT = false }

-- the 16 equipment slots, in the game's slot id order (0..15)
GS.SLOTS = { 'main', 'sub', 'range', 'ammo', 'head', 'body', 'hands', 'legs', 'feet', 'neck', 'waist', 'ear1', 'ear2', 'ring1', 'ring2', 'back' }
GS.SLOT_ID = {}
for i, name in ipairs(GS.SLOTS) do GS.SLOT_ID[name] = i - 1 end

GS.PHASES = { precast = true, midcast = true, resolve = true }

GS.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP',
    'DNC', 'SCH', 'GEO', 'RUN' }
local JOB_OK = {}
for _, j in ipairs(GS.JOBS) do JOB_OK[j] = true end

local function clean_name(v)
    if type(v) ~= 'string' then return nil end
    v = v:gsub('^%s+', ''):gsub('%s+$', '')
    if #v < 1 or #v > 32 or v:find('[%z\r\n]') then return nil end
    return v
end

local function clean_abbr(v, name)
    local a = type(v) == 'string' and v:upper() or tostring(name or ''):upper():gsub('[^A-Z0-9]', ''):sub(1, 6)
    if a:match('^[A-Z0-9]+$') and #a <= 6 then return a end
    return nil
end

-- validate one decoded table. Returns the clean model { version, jobs = { JOB = { sets = {...} } } } and a list of problem lines.
-- Never throws; a bad entry is dropped, the rest is kept.
function GS.validate(t)
    local out, problems = { version = GS.VERSION, jobs = {} }, {}
    local function bad(msg) problems[#problems + 1] = msg end
    if type(t) ~= 'table' then
        bad('the gear set file did not return a table')
        return out, problems
    end
    if t.version ~= nil and t.version ~= GS.VERSION then bad('version ' .. tostring(t.version) .. ' is not ' .. GS.VERSION .. '; read as ' .. GS.VERSION) end
    if type(t.jobs) ~= 'table' then
        if t.jobs ~= nil then bad('jobs is not a table') end
        return out, problems
    end
    for job, jt in pairs(t.jobs) do
        local J = type(job) == 'string' and job:upper() or nil
        if not (J and JOB_OK[J]) then
            bad('unknown job ' .. tostring(job))
        elseif type(jt) ~= 'table' or type(jt.sets) ~= 'table' then
            bad(J .. ': no sets list')
        else
            local sets, seen = {}, {}
            for i, s in ipairs(jt.sets) do
                local where = J .. ' set ' .. i
                local name = type(s) == 'table' and clean_name(s.name) or nil
                if not name then
                    bad(where .. ': missing or bad name')
                elseif seen[name:lower()] then
                    bad(where .. ': duplicate name ' .. name)
                elseif not GS.PHASES[s.phase] then
                    bad(J .. ' ' .. name .. ': phase must be precast, midcast or resolve')
                else
                    local abbr = clean_abbr(s.abbr, name)
                    if not abbr then bad(J .. ' ' .. name .. ': bad abbr, using the name') abbr = clean_abbr(nil, name) or 'SET' end
                    local slots, n = {}, 0
                    if type(s.slots) == 'table' then
                        for slot, id in pairs(s.slots) do
                            local sn = type(slot) == 'string' and slot:lower() or nil
                            local iid = tonumber(id)
                            if not (sn and GS.SLOT_ID[sn]) then
                                bad(J .. ' ' .. name .. ': unknown slot ' .. tostring(slot))
                            elseif not iid or iid < 1 or iid ~= math.floor(iid) or iid > 65535 then
                                bad(J .. ' ' .. name .. ' ' .. sn .. ': bad item id ' .. tostring(id))
                            else
                                slots[sn], n = iid, n + 1
                            end
                        end
                    end
                    if n == 0 then bad(J .. ' ' .. name .. ': no gear in this set') end
                    seen[name:lower()] = true
                    sets[#sets + 1] = { name = name, abbr = abbr, phase = s.phase, slots = slots, count = n }
                end
            end
            out.jobs[J] = { sets = sets }
        end
    end
    return out, problems
end

-- load the file at `path` through `read(path) -> text|nil`. The text is run with an EMPTY environment (no functions, no globals):
-- it is data, never rules. Returns model, problems, found (false when there is no file: that is normal, nothing is set up).
function GS.load(read, path)
    if type(read) ~= 'function' or type(path) ~= 'string' then return GS.validate({}), { 'no reader' }, false end
    local ok, text = pcall(read, path)
    if not ok or type(text) ~= 'string' or text == '' then
        local m = GS.validate({ jobs = {} })
        return m, {}, false
    end
    if #text > 262144 then return GS.validate({ jobs = {} }), { 'the gear set file is larger than 256 KB' }, true end
    if text:find('\27', 1, true) then return GS.validate({ jobs = {} }), { 'the gear set file is not text' }, true end
    local chunk, err
    local env = {}
    if setfenv then
        chunk, err = loadstring(text, '=gearsets')
        if chunk then setfenv(chunk, env) end
    else
        chunk, err = load(text, '=gearsets', 't', env)
    end
    if not chunk then return GS.validate({ jobs = {} }), { 'the gear set file does not parse: ' .. tostring(err) }, true end
    local ok2, t = pcall(chunk)
    if not ok2 then return GS.validate({ jobs = {} }), { 'the gear set file failed: ' .. tostring(t) }, true end
    local m, problems = GS.validate(t)
    return m, problems, true
end

-- the sets of one job (an empty list when none)
function GS.sets_of(model, job)
    local J = tostring(job or ''):upper()
    local jt = type(model) == 'table' and type(model.jobs) == 'table' and model.jobs[J] or nil
    return jt and jt.sets or {}
end

return GS
