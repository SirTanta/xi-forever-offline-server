#!/usr/bin/env python3
"""Anchored patch-set for the Squad addon's squad.lua (Gambits Revamped).

Two named patches, each independently applicable / verifiable / idempotent, located by anchor TEXT (never line numbers):

  gambits_seam  spawn hook (+ the same hook for a job Squads has no rules for) + thief gate + team-tick gate + reapply gate + handshake global GAMBITS_SEAM = { version = 1 }
  gear_loader   the lazy require of squad_equipment.lua replacing the inline outfit loop in callMate
  pup_pet       a Puppetmaster row in Squads' pet table (petByJob), live only on an engine that builds a squad mate's automaton (opt in, not in DEFAULT)

(No 'recall' patch: squadRecallAll lives outside squad.lua, see seam_spec.md.)

Pure stdlib. Used by apply_seam.py and verify_patches.py.
"""
import re

SEAM_VERSION = 1
HELPER_REQUIRE = "modules/custom/lua/squad_equipment"

APPLIED = 'already applied'
DONE = 'applied'
MISSING = 'anchor missing'
AMBIG = 'anchor ambiguous'
CONFLICT = 'conflict'

OK_STATES = (APPLIED, DONE)


class PatchError(Exception):
    def __init__(self, status, detail):
        Exception.__init__(self, '%s: %s' % (status, detail))
        self.status = status
        self.detail = detail


# ---------------------------------------------------------------- file i/o
class Doc:
    """squad.lua as a list of lines without line ends, remembering BOM and EOL so a rewrite is lossless."""

    def __init__(self, raw):
        self.bom = raw.startswith(b'\xef\xbb\xbf')
        text = raw[3:].decode('utf-8') if self.bom else raw.decode('utf-8')
        crlf = text.count('\r\n')
        lf = text.count('\n')
        if crlf and crlf != lf:
            raise PatchError(CONFLICT, 'mixed line endings (%d CRLF of %d lines); refusing to guess' % (crlf, lf))
        self.eol = '\r\n' if crlf else '\n'
        self.final_eol = text.endswith('\n')
        body = text.replace('\r\n', '\n')
        if self.final_eol:
            body = body[:-1]
        self.lines = body.split('\n')

    @classmethod
    def load(cls, path):
        with open(path, 'rb') as fh:
            return cls(fh.read())

    def to_bytes(self):
        text = self.eol.join(self.lines) + (self.eol if self.final_eol else '')
        return (b'\xef\xbb\xbf' if self.bom else b'') + text.encode('utf-8')

    def text(self):
        return '\n'.join(self.lines)


def _indent(line):
    return line[:len(line) - len(line.lstrip())]


# ---------------------------------------------------------------- locators
SPAWN_DEF = re.compile(r'^local function squadSpawn\(\s*(\w+)\s*\)\s*$')
SPAWN_ANCHOR = re.compile(r'^(\s*)local role, mode = behaviorOf\(\s*(\w+)\s*\)\s*$')
SPAWN_JOBS = re.compile(r'^(\s*)local\s+(\w+)\s*=\s*jobs\[\s*(\w+):getMainJob\(\)\s*\]\s*$')
NORULES_TAG = 'GAMBITS_SEAM v%d (spawn_norules)'
SPAWN_WIRED = re.compile(r'if squadSpawn\(\w+\) then\s*\n\s*return\b')
THIEF_GATE = re.compile(r'^(\s*if squadThiefTick ~= nil and )(?:(\w+):)')
THIEF_CALL = re.compile(r'squadThiefTick\s*[,(]')
TEAM_CALL = re.compile(r'^(\s*)squadTeamTick\(\s*(\w+)\s*\)')
TEAM_ANY = re.compile(r'squadTeamTick\s*[,(]')
TEAM_GATE_RE = r"^\s*if \w+:getLocalVar\('GAMBITS_OWNED'\) == 0 then\s*$"
HANDSHAKE = re.compile(r'^GAMBITS_SEAM\s*=')
HANDSHAKE_OK = re.compile(r'^GAMBITS_SEAM\s*=\s*\{\s*version\s*=\s*(\d+)\s*\}\s*(--.*)?$')

# the inline outfit loop that squad_equipment.projectSpawnGear replaces (compared with surrounding whitespace stripped)
GEAR_BLOCK = [
    "local outfit = {}",
    "local looks = squadLockstyleGet(player, mate.id)",
    "for slot, itemId in pairs(mate.equip[mate.mjob]) do",
    "if slot ~= STARTER_MARK then",
    "if not synced or itemLevel(itemId) <= main or (type(slot) == 'number' and slot <= 3) then",
    "outfit[slot] = itemId",
    "elseif SQUAD_LS_SLOTS[slot] and looks[slot] == nil then",
    "looks[slot] = itemId",
    "end",
    "end",
    "end",
]
GEAR_CALL_RE = re.compile(
    r"local outfit, looks = require\('" + re.escape(HELPER_REQUIRE) + r"'\)\.projectSpawnGear\(")
GEAR_NEEDS = ('itemLevel', 'SQUAD_LS_SLOTS', 'STARTER_MARK', 'squadLockstyleGet')


def _spawn_span(lines):
    """(start, end) line indexes of squadSpawn's definition and its closing 'end'."""
    starts = [i for i, l in enumerate(lines) if SPAWN_DEF.match(l)]
    if not starts:
        raise PatchError(MISSING, "'local function squadSpawn(mob)' not found")
    if len(starts) > 1:
        raise PatchError(AMBIG, "'local function squadSpawn' found %d times" % len(starts))
    s = starts[0]
    for e in range(s + 1, len(lines)):
        if re.match(r'^end\s*$', lines[e]):
            return s, e
    raise PatchError(MISSING, 'closing end of squadSpawn not found')


def _spawn_wired(doc):
    if not SPAWN_WIRED.search(doc.text()):
        raise PatchError(MISSING, "no 'if squadSpawn(mob) then return' call site: the spawn hook would be dead code")


def _gate_index(lines):
    idx = [i for i, l in enumerate(lines) if 'squadThiefTick ~= nil' in l]
    if not idx:
        raise PatchError(MISSING, "thief gate 'if squadThiefTick ~= nil and ...' not found")
    if len(idx) > 1:
        raise PatchError(AMBIG, "'squadThiefTick ~= nil' found on %d lines" % len(idx))
    return idx[0]


def _gear_matches(lines):
    n = len(GEAR_BLOCK)
    return [i for i in range(len(lines) - n + 1)
            if all(lines[i + k].strip() == GEAR_BLOCK[k] for k in range(n))]


def _defined(text, name):
    return re.search(r'(?m)^\s*(?:local\s+function\s+%s\b|function\s+%s\b|local\s+%s\b|%s\s*=)' % ((re.escape(name),) * 4), text) is not None


# ---------------------------------------------------------------- patch: gambits_seam
def _spawn_state(doc):
    s, e = _spawn_span(doc.lines)
    body = doc.lines[s:e + 1]
    joined = '\n'.join(body)
    has_own = 'GAMBITS_OWN_' in joined
    has_owned = 'GAMBITS_OWNED' in joined
    if not has_own and not has_owned:
        return 'unapplied', s, e
    cut = next((k for k, l in enumerate(body) if 'behaviorOf(' in l), len(body))
    head = '\n'.join(body[:cut])
    ok = (re.search(r"GAMBITS_OWN_'\s*\.\.", head) and
          re.search(r"\)\s*>\s*0", head) and
          re.search(r"setLocalVar\('GAMBITS_OWNED',\s*1\)\s*\n\s*return true", head))
    owned_sets = len(re.findall(r"setLocalVar\('GAMBITS_OWNED'", joined))
    if not ok or owned_sets != (2 if (NORULES_TAG % SEAM_VERSION) in joined else 1):
        raise PatchError(CONFLICT, 'squadSpawn mentions GAMBITS_OWN* but not as the expected hook (owner > 0 -> setLocalVar GAMBITS_OWNED, return true, before behaviorOf)')
    return 'applied', s, e


def _spawn_apply(doc):
    _spawn_wired(doc)
    st, s, e = _spawn_state(doc)
    if st == 'applied':
        return APPLIED, 'squadSpawn already holds the owner hook'
    hits = [i for i in range(s, e + 1) if SPAWN_ANCHOR.match(doc.lines[i])]
    if not hits:
        raise PatchError(MISSING, "'local role, mode = behaviorOf(mob)' not found inside squadSpawn")
    if len(hits) > 1:
        raise PatchError(AMBIG, "'local role, mode = behaviorOf(mob)' found %d times inside squadSpawn" % len(hits))
    i = hits[0]
    ind, var = SPAWN_ANCHOR.match(doc.lines[i]).groups()
    hook = [
        "-- GAMBITS_SEAM v%d (spawn): Gambits owns this mate (charvar GAMBITS_OWN_<slot> > 0 on its master): Squads builds nothing for it" % SEAM_VERSION,
        "local gambitsMaster = %s:getMaster()" % var,
        "if gambitsMaster ~= nil and %s:getLocalVar('SQUAD_ID') ~= 0 and (gambitsMaster:getCharVar('GAMBITS_OWN_' .. %s:getLocalVar('SQUAD_ID')) or 0) > 0 then" % (var, var),
        "    %s:setLocalVar('GAMBITS_OWNED', 1)" % var,
        "    return true",
        "end",
        "",
    ]
    doc.lines[i:i] = [(ind + h) if h else '' for h in hook]
    return DONE, 'spawn hook inserted before behaviorOf in squadSpawn'


def _norules_locate(doc):
    """(index of the 'return false' line, indent, mob variable) of the early return for a job Squads has no rules for, or None.
    squadSpawn does `local main = jobs[mob:getMainJob()]; if main == nil then return false end`: SCH, RUN, DNC and GEO have no entry
    in Squads' job table, so without a second hook there the mate is never marked owned and Gambits cannot run her."""
    s, e = _spawn_span(doc.lines)
    hits = [i for i in range(s, e + 1) if SPAWN_JOBS.match(doc.lines[i])]
    if len(hits) != 1:
        return None
    i = hits[0]
    ind, name, var = SPAWN_JOBS.match(doc.lines[i]).groups()
    nxt = [l.strip() for l in doc.lines[i + 1:i + 5]]
    if len(nxt) >= 3 and nxt[0] == 'if %s == nil then' % name and nxt[1] == 'return false' and nxt[2] == 'end':
        return i + 2, _indent(doc.lines[i + 2]), var
    # v0.4.x: upstream's own add-on hook (ADDON_OWN_) sits inside the block; ours goes right before the closing `return false`
    if len(nxt) >= 1 and nxt[0] == 'if %s == nil then' % name:
        ifind = _indent(doc.lines[i + 1])
        for k in range(i + 2, min(i + 40, len(doc.lines))):
            if doc.lines[k].rstrip() == ifind + 'end':
                if doc.lines[k - 1].strip() == 'return false' and doc.lines[k - 2].strip() == '':
                    return k - 1, _indent(doc.lines[k - 1]), var
                return None
    return None


def _norules_applied(doc):
    s, e = _spawn_span(doc.lines)
    return (NORULES_TAG % SEAM_VERSION) in '\n'.join(doc.lines[s:e + 1])


def _norules_apply(doc):
    _spawn_wired(doc)
    if _norules_applied(doc):
        return APPLIED, 'squadSpawn already marks a mate Gambits owns when Squads has no rules for her job'
    loc = _norules_locate(doc)
    if loc is None:
        return APPLIED, 'squadSpawn has no job-table early return here: nothing to do'
    i, ind, var = loc
    hook = [
        "-- %s: a job Squads has no rules for (SCH, DNC, RUN, GEO ...) is still marked owned when Gambits owns the mate" % (NORULES_TAG % SEAM_VERSION),
        "local gambitsMasterNoRules = %s:getMaster()" % var,
        "if gambitsMasterNoRules ~= nil and %s:getLocalVar('SQUAD_ID') ~= 0 and (gambitsMasterNoRules:getCharVar('GAMBITS_OWN_' .. %s:getLocalVar('SQUAD_ID')) or 0) > 0 then" % (var, var),
        "    %s:setLocalVar('GAMBITS_OWNED', 1)" % var,
        "    return true",
        "end",
        "",
    ]
    doc.lines[i:i] = [(ind + h) if h else '' for h in hook]
    return DONE, 'owner hook added to the early return for a job without Squads rules (SCH, DNC, RUN, GEO)'


def _thief_apply(doc):
    i = _gate_index(doc.lines)
    line = doc.lines[i]
    if 'GAMBITS_OWNED' in line:
        if not re.search(r"getLocalVar\('GAMBITS_OWNED'\)\s*==\s*0", line):
            raise PatchError(CONFLICT, 'thief gate mentions GAMBITS_OWNED but not as "== 0"')
        return APPLIED, 'thief gate already checks GAMBITS_OWNED'
    m = THIEF_GATE.match(line)
    if not m or not line.rstrip().endswith('then'):
        raise PatchError(MISSING, "thief gate is not 'if squadThiefTick ~= nil and <mob>:... then' on one line")
    var = m.group(2)
    cut = len(m.group(1))
    doc.lines[i] = line[:cut] + "%s:getLocalVar('GAMBITS_OWNED') == 0 and " % var + line[cut:]
    return DONE, 'GAMBITS_OWNED == 0 added to the thief gate'


def _team_calls(lines):
    """Indexes of every call site of squadTeamTick (its definition and comments do not count)."""
    return [k for k, l in enumerate(lines)
            if TEAM_ANY.search(l) and not re.match(r'\s*(?:local\s+)?function\s+squadTeamTick\b', l) and not l.lstrip().startswith('--')]


def _team_apply(doc):
    calls = _team_calls(doc.lines)
    if not calls:
        raise PatchError(MISSING, "no call of squadTeamTick(...) found (the TICK listener line)")
    if len(calls) > 1:
        raise PatchError(AMBIG, "squadTeamTick is called from %d places, expected the single TICK listener call" % len(calls))
    i = calls[0]
    if i > 0 and re.match(TEAM_GATE_RE, doc.lines[i - 1]):
        if not (i + 1 < len(doc.lines) and re.match(r'^\s*end\s*$', doc.lines[i + 1])):
            raise PatchError(CONFLICT, "squadTeamTick gate is present but the call is not its only body line")
        return APPLIED, 'squadTeamTick already gated on GAMBITS_OWNED == 0'
    if i > 0 and 'GAMBITS_OWNED' in doc.lines[i - 1]:
        raise PatchError(CONFLICT, "line above squadTeamTick mentions GAMBITS_OWNED but not as the expected gate")
    m = TEAM_CALL.match(doc.lines[i])
    if not m:
        raise PatchError(MISSING, "squadTeamTick call is not a plain 'squadTeamTick(<mob>)' statement on its own line")
    ind, var = m.groups()
    doc.lines[i:i + 1] = [
        ind + "-- GAMBITS_SEAM v%d (team tick): Gambits owns this mate, so Squads' spacing (TRUST_DISTANCE), chain and ext chain stay off it" % SEAM_VERSION,
        ind + "if %s:getLocalVar('GAMBITS_OWNED') == 0 then" % var,
        ind + "    " + doc.lines[i].lstrip(),
        ind + "end",
    ]
    return DONE, 'squadTeamTick (SPACE, chain, ext chain) gated on GAMBITS_OWNED == 0'


# reapply gate (Jon, 2026-11-22): `!squad reapply` (the Squad menu's Apply now) must not dismiss, call or apply a Rule Set to a mate
# Gambits owns. Anchors inside the one `if action == 'reapply' then` block: `local out = {}`, `out[#out + 1] = mate`,
# `player:clearTrusts()`, `if #out == 0 then` (each exactly once in the block). Gambits is asked through GAMBITS_OWN.owns (nil-safe:
# without Gambits nothing is skipped, so Squads behaves exactly as before).
REAPPLY_HEAD = re.compile(r"^(\s*)if action == 'reapply' then\s*$")
REAPPLY_ASK = "GAMBITS_OWN.owns"


def _reapply_span(lines):
    heads = [i for i, l in enumerate(lines) if REAPPLY_HEAD.match(l)]
    if not heads:
        raise PatchError(MISSING, "the `if action == 'reapply' then` block of the !squad command is not found")
    if len(heads) > 1:
        raise PatchError(AMBIG, "`if action == 'reapply' then` found %d times" % len(heads))
    s = heads[0]
    ind = REAPPLY_HEAD.match(lines[s]).group(1)
    for e in range(s + 1, len(lines)):
        if re.match(r'^' + re.escape(ind) + r'end\s*$', lines[e]):
            return s, e
    raise PatchError(MISSING, 'closing end of the reapply block not found')


def _one_in(lines, s, e, text):
    hits = [k for k in range(s, e + 1) if lines[k].strip() == text]
    if not hits:
        raise PatchError(MISSING, "%r not found in the reapply block" % text)
    if len(hits) > 1:
        raise PatchError(AMBIG, "%r found %d times in the reapply block" % (text, len(hits)))
    return hits[0]


UP_ASK = 'ADDON_OWNER.owns'


def _upstream_reapply(block):
    # v0.4.x ships its own reapply gate (SQUAD_SEAM v1 under the names ADDON_OWNER / addonSkipped): the per-slot branch and the
    # squad-wide branch both ask ADDON_OWNER.owns, and clearTrusts sits under `if #addonSkipped == 0 then`.
    lines = [l.strip() for l in block.split('\n')]
    clr = [k for k, l in enumerate(lines) if l == 'player:clearTrusts()']
    return (block.count('pcall(' + UP_ASK) >= 2 and len(clr) == 1 and clr[0] > 0 and lines[clr[0] - 1] == 'if #addonSkipped == 0 then'
            and 'GAMBITS' not in block)


def _bridge_ok(helper_dir):
    import os
    if helper_dir is None:
        return True, 'bridge not checked (no helper dir)'
    hp = os.path.join(helper_dir, 'addon_owner.lua')
    try:
        t = open(hp, encoding='utf-8').read()
    except OSError:
        return False, 'addon_owner.lua missing beside squad.lua'
    ok = 'GAMBITS_OWN' in t and 'ADDON_OWNER.owns' in t
    return ok, ('addon_owner.lua delegates to GAMBITS_OWN.owns' if ok else 'addon_owner.lua does not ask GAMBITS_OWN.owns: upstream reapply gate would never skip a Gambits mate')


def _reapply_apply(doc):
    s, e = _reapply_span(doc.lines)
    block = '\n'.join(doc.lines[s:e + 1])
    if _upstream_reapply(block):
        return APPLIED, 'reapply gated by upstream ADDON_OWNER hook (v0.4.x); Gambits answers it through addon_owner.lua (GAMBITS_OWN.owns bridge)'
    if 'GAMBITS' in block:
        if REAPPLY_ASK in block and 'if #gownSkipped == 0 then' in block:
            return APPLIED, 'reapply already skips mates Gambits owns'
        raise PatchError(CONFLICT, 'the reapply block mentions GAMBITS but not as the expected gate')
    i_out = _one_in(doc.lines, s, e, 'local out = {}')
    i_add = _one_in(doc.lines, s, e, 'out[#out + 1] = mate')
    i_clr = _one_in(doc.lines, s, e, 'player:clearTrusts()')
    i_none = _one_in(doc.lines, s, e, 'if #out == 0 then')
    if not (i_out < i_add < i_clr < i_none):
        raise PatchError(CONFLICT, 'the reapply block is not in the expected order (out, add, clearTrusts, none-out message)')
    a_ind, c_ind, n_ind = _indent(doc.lines[i_add]), _indent(doc.lines[i_clr]), _indent(doc.lines[i_none])
    # bottom-up, so the earlier indexes stay valid
    doc.lines[i_none] = n_ind + 'if #out == 0 and #gownSkipped == 0 then'
    doc.lines[i_clr:i_clr + 1] = [c_ind + l if l else '' for l in [
        "if #gownSkipped == 0 then",
        "    player:clearTrusts()",
        "else",
        "    -- only the mates Gambits does not own leave and come back (one by one); without SquadDismissMate they stay as they are",
        "    for _, mate in ipairs(gownSkipped) do",
        "        say(player, string.format('Gambits owns %s: Squads reapply skipped', mate.name))",
        "    end",
        "    local gownKept = {}",
        "    for _, mate in ipairs(out) do",
        "        local gownTrust = summonedMate(player, mate.id)",
        "        if gownTrust ~= nil and SquadDismissMate ~= nil and SquadDismissMate(gownTrust) then gownKept[#gownKept + 1] = mate end",
        "    end",
        "    out = gownKept",
        "end",
    ]]
    doc.lines[i_add:i_add + 1] = [a_ind + l for l in [
        "local gownOk, gownOwned = false, false",
        "if type(rawget(_G, 'GAMBITS_OWN')) == 'table' and type(GAMBITS_OWN.owns) == 'function' then",
        "    gownOk, gownOwned = pcall(GAMBITS_OWN.owns, player, summonedMate(player, mate.id))",
        "end",
        "if gownOk and gownOwned == true then",
        "    gownSkipped[#gownSkipped + 1] = mate",
        "else",
        "    out[#out + 1] = mate",
        "end",
    ]]
    o_ind = _indent(doc.lines[i_out])
    doc.lines[i_out + 1:i_out + 1] = [
        o_ind + "-- GAMBITS_SEAM v%d (reapply gate): Apply now never dismisses, calls or applies a Rule Set to a mate Gambits owns" % SEAM_VERSION,
        o_ind + "local gownSkipped = {}",
    ]
    return DONE, 'reapply skips mates Gambits owns (GAMBITS_OWN.owns), one line each'


def _reapply_check(doc, helper_dir=None):
    s, e = _reapply_span(doc.lines)
    if _upstream_reapply('\n'.join(doc.lines[s:e + 1])):
        return _bridge_ok(helper_dir)[0]
    blk = [l.strip() for l in doc.lines[s:e + 1]]
    clr = [k for k, l in enumerate(blk) if l == 'player:clearTrusts()']
    ok = (REAPPLY_ASK in '\n'.join(blk) and len(clr) == 1 and clr[0] > 0 and blk[clr[0] - 1] == 'if #gownSkipped == 0 then'
          and "say(player, string.format('Gambits owns %s: Squads reapply skipped', mate.name))" in blk
          and 'if #out == 0 and #gownSkipped == 0 then' in blk)
    return ok


def _hs_apply(doc):
    idx = [i for i, l in enumerate(doc.lines) if HANDSHAKE.match(l)]
    if len(idx) > 1:
        raise PatchError(AMBIG, 'GAMBITS_SEAM assigned %d times' % len(idx))
    if idx:
        m = HANDSHAKE_OK.match(doc.lines[idx[0]])
        if not m or int(m.group(1)) != SEAM_VERSION:
            raise PatchError(CONFLICT, "GAMBITS_SEAM present but not '{ version = %d }': %r" % (SEAM_VERSION, doc.lines[idx[0]]))
        return APPLIED, 'handshake already set'
    last = max((i for i, l in enumerate(doc.lines) if l.strip()), default=-1)
    if last < 0 or not re.match(r'^return m\s*$', doc.lines[last]):
        raise PatchError(MISSING, "last line of the file is not 'return m'")
    if sum(1 for l in doc.lines if re.match(r'^return m\s*$', l)) != 1:
        raise PatchError(AMBIG, "'return m' at column 0 found more than once")
    doc.lines[last:last] = [
        "-- GAMBITS_SEAM v%d (handshake): set once, only after the whole file loaded; Gambits reads it to know its hooks survived" % SEAM_VERSION,
        "GAMBITS_SEAM = { version = %d }" % SEAM_VERSION,
        "",
    ]
    return DONE, 'handshake global set before the final return'


# move gate (v0.4.15 recon, Jon: no engine change). The engine reads local vars that Lua writes (camp spot, pull phase, position,
# rest-in-fight, idle ring); the Lua drivers of those run from the mate's TICK listener, which the spawn hook cannot reach. Each
# driver gets a one-line early return for a mate Gambits owns, at the head of its function (anchor: the function head, once).
MOVE_TAG = 'GAMBITS_SEAM v%d (move gate)' % SEAM_VERSION
MOVE_HEADS = (
    ('camp_tick', re.compile(r'^(\s*)local function campTick\((\w+)\)\s*$'), ["if {v}:getLocalVar('GAMBITS_OWNED') ~= 0 then return end"]),
    ('rest_tick', re.compile(r'^(\s*)restTick = function\((\w+)\)\s*$'), ["if {v}:getLocalVar('GAMBITS_OWNED') ~= 0 then return end"]),
    ('idlefun_tick', re.compile(r'^(\s*)function SQUAD_IDLEFUN\.tick\((\w+), \w+\)\s*$'), ["if {v}:getLocalVar('GAMBITS_OWNED') ~= 0 then return end"]),
    ('camp_apply', re.compile(r'^(\s*)local function campApply\(\w+, (\w+)\)\s*$'),
     ["if {v}:getLocalVar('GAMBITS_OWNED') ~= 0 then",
      "    {v}:setLocalVar('SQUAD_CAMP', 0)",
      "    {v}:setLocalVar('SQUAD_PULL_PHASE', 0)",
      "    {v}:setLocalVar('SQUAD_PULL_TARGET', 0)",
      "    return",
      "end"]),
)
POSITION_LIVE = re.compile(r"^(\s*)(live):setLocalVar\('SQUAD_POSITION', choice\)\s*$")


def _move_apply(doc):
    done, notes = 0, []
    for name, rx, body in MOVE_HEADS:
        hits = [i for i, l in enumerate(doc.lines) if rx.match(l)]
        if len(hits) != 1:
            raise PatchError(MISSING if not hits else AMBIG, '%s: function head found %d times' % (name, len(hits)))
        i = hits[0]
        if MOVE_TAG in doc.lines[i + 1]:
            continue
        ind, var = rx.match(doc.lines[i]).groups()
        ind2 = ind + '    '
        doc.lines[i + 1:i + 1] = [ind2 + '-- ' + MOVE_TAG + ': ' + name] + [ind2 + b.replace('{v}', var) for b in body]
        done += 1
    hits = [i for i, l in enumerate(doc.lines) if POSITION_LIVE.match(l)]
    if len(hits) != 1:
        raise PatchError(MISSING if not hits else AMBIG, "position_cmd: live:setLocalVar('SQUAD_POSITION', choice) found %d times" % len(hits))
    i = hits[0]
    if 'GAMBITS_OWNED' not in doc.lines[i - 1]:
        ind = POSITION_LIVE.match(doc.lines[i]).group(1)
        doc.lines[i:i + 1] = [ind + "if live:getLocalVar('GAMBITS_OWNED') == 0 then -- " + MOVE_TAG,
                              ind + "    live:setLocalVar('SQUAD_POSITION', choice)", ind + 'end']
        done += 1
    return (DONE if done else APPLIED), ('move gate: %d point(s) added' % done if done else 'move gate already in place')


def _move_check(doc):
    out = []
    for name, rx, _ in MOVE_HEADS:
        hits = [i for i, l in enumerate(doc.lines) if rx.match(l)]
        ok = len(hits) == 1 and MOVE_TAG in doc.lines[hits[0] + 1] and 'GAMBITS_OWNED' in doc.lines[hits[0] + 2]
        out.append(('move_' + name, ok, '%s returns early for a Gambits-owned mate' % name if ok else '%s is not gated' % name))
    hits = [i for i, l in enumerate(doc.lines) if "live:setLocalVar('SQUAD_POSITION', choice)" in l]
    ok = len(hits) == 1 and 'GAMBITS_OWNED' in doc.lines[hits[0] - 1]
    out.append(('move_position_cmd', ok, '!squad position does not write SQUAD_POSITION on an owned mate' if ok else '!squad position writes SQUAD_POSITION on an owned mate'))
    return out


def seam_apply(doc):
    """All-or-nothing for the patch: returns (status, [(point, status, detail)])."""
    work = Doc.__new__(Doc)
    work.__dict__.update(doc.__dict__)
    work.lines = list(doc.lines)
    points = []
    for name, fn in (('spawn_hook', _spawn_apply), ('spawn_norules', _norules_apply), ('thief_gate', _thief_apply), ('team_gate', _team_apply), ('reapply_gate', _reapply_apply),
                     ('move_gate', _move_apply), ('handshake', _hs_apply)):
        try:
            st, detail = fn(work)
        except PatchError as exc:
            return exc.status, points + [(name, exc.status, exc.detail)]
        points.append((name, st, detail))
    status = APPLIED if all(p[1] == APPLIED for p in points) else DONE
    doc.lines = work.lines
    return status, points


def seam_check(doc, helper_dir=None, **_):
    out = []

    def add(name, ok, detail):
        out.append((name, bool(ok), detail))

    try:
        _spawn_wired(doc)
        add('spawn_wired', True, 'squadSpawn is still called from the template onMobSpawn override')
    except PatchError as exc:
        add('spawn_wired', False, exc.detail)
    try:
        st, s, e = _spawn_state(doc)
        add('spawn_hook', st == 'applied', 'owner hook present in squadSpawn' if st == 'applied' else 'owner hook not in squadSpawn')
        if st == 'applied':
            head = '\n'.join(doc.lines[s:e + 1])
            cut = head.find('behaviorOf(')
            add('spawn_hook_first', cut > head.rfind("setLocalVar('GAMBITS_OWNED'"), 'hook runs before Squads builds the mate (behaviorOf)')
    except PatchError as exc:
        add('spawn_hook', False, exc.detail)
    try:
        if _norules_applied(doc):
            add('spawn_norules', True, 'owner hook also in the early return for a job without Squads rules')
        elif _norules_locate(doc) is None:
            add('spawn_norules', True, 'no job-table early return in squadSpawn: nothing to do')
        else:
            add('spawn_norules', False, 'a mate whose job Squads has no rules for (SCH, DNC, RUN, GEO) is never owned: run apply_seam again')
    except PatchError as exc:
        add('spawn_norules', False, exc.detail)
    try:
        i = _gate_index(doc.lines)
        line = doc.lines[i]
        add('thief_gate', re.search(r"getLocalVar\('GAMBITS_OWNED'\)\s*==\s*0", line) is not None,
            'thief gate checks GAMBITS_OWNED == 0' if 'GAMBITS_OWNED' in line else 'thief gate lacks GAMBITS_OWNED')
        calls = [k for k, l in enumerate(doc.lines)
                 if THIEF_CALL.search(l) and not re.match(r'\s*function\s+squadThiefTick', l) and 'squadThiefTick ~= nil' not in l]
        add('thief_single_call', len(calls) == 1 and 0 < calls[0] - i <= 3,
            'one squadThiefTick call, directly under the gate' if len(calls) == 1 else '%d squadThiefTick call sites (an ungated one would bypass the gate)' % len(calls))
    except PatchError as exc:
        add('thief_gate', False, exc.detail)
    calls = _team_calls(doc.lines)
    add('team_single_call', len(calls) == 1,
        'one squadTeamTick call (SPACE, chain, ext chain run inside it)' if len(calls) == 1
        else '%d squadTeamTick call sites (an ungated one would bypass the gate)' % len(calls))
    if len(calls) == 1:
        k = calls[0]
        gated = (k > 0 and re.match(TEAM_GATE_RE, doc.lines[k - 1]) is not None
                 and k + 1 < len(doc.lines) and re.match(r'^\s*end\s*$', doc.lines[k + 1]) is not None)
        add('team_gate', gated, 'squadTeamTick call sits directly under "if <mob>:getLocalVar(GAMBITS_OWNED) == 0 then"' if gated
            else 'squadTeamTick is not gated on GAMBITS_OWNED == 0 (SPACE would rewrite TRUST_DISTANCE on owned mates)')
    else:
        add('team_gate', False, 'cannot locate the single squadTeamTick call')
    try:
        good = _reapply_check(doc, helper_dir)
        add('reapply_gate', good, '!squad reapply skips mates Gambits owns (asks GAMBITS_OWN.owns, clearTrusts only when none is owned)' if good
            else '!squad reapply is not gated: Apply now would dismiss and re-call mates Gambits owns and apply a Squads Rule Set to them')
    except PatchError as exc:
        add('reapply_gate', False, exc.detail)
    for nm, ok, dt in _move_check(doc):
        add(nm, ok, dt)
    hs = [l for l in doc.lines if HANDSHAKE.match(l)]
    m = HANDSHAKE_OK.match(hs[0]) if len(hs) == 1 else None
    add('handshake', m is not None and int(m.group(1)) == SEAM_VERSION,
        'GAMBITS_SEAM = { version = %d }' % SEAM_VERSION if m else 'handshake global missing or malformed (%d assignments)' % len(hs))
    last = max((i for i, l in enumerate(doc.lines) if l.strip()), default=-1)
    if hs and last >= 0:
        hi = next(i for i, l in enumerate(doc.lines) if HANDSHAKE.match(l))
        add('handshake_at_end', re.match(r'^return m\s*$', doc.lines[last]) is not None and last - hi <= 3,
            'handshake sits at the end of the file, so it is only set when the whole file loaded')
    return out


# ---------------------------------------------------------------- patch: gear_loader
def _gear_apply(doc):
    text = doc.text()
    if HELPER_REQUIRE in text:
        n = text.count(HELPER_REQUIRE)
        if n == 1 and GEAR_CALL_RE.search(text) and not _gear_matches(doc.lines):
            return APPLIED, 'callMate already uses squad_equipment.projectSpawnGear'
        raise PatchError(CONFLICT, "'%s' is referenced %d time(s) but not as our single projectSpawnGear call (upstream may ship its own)" % (HELPER_REQUIRE, n))
    hits = _gear_matches(doc.lines)
    if not hits:
        raise PatchError(MISSING, "the inline outfit loop ('local outfit = {}' ... pairs(mate.equip[mate.mjob])) is not in callMate as expected")
    if len(hits) > 1:
        raise PatchError(AMBIG, 'the inline outfit loop matches %d times' % len(hits))
    i = hits[0]
    ind = _indent(doc.lines[i])
    doc.lines[i:i + len(GEAR_BLOCK)] = [
        ind + "local outfit, looks = require('%s').projectSpawnGear(" % HELPER_REQUIRE,
        ind + "    mate.equip[mate.mjob], squadLockstyleGet(player, mate.id), main, synced,",
        ind + "    itemLevel, SQUAD_LS_SLOTS, STARTER_MARK)",
    ]
    return DONE, 'outfit loop in callMate replaced by squad_equipment.projectSpawnGear'


def gear_apply(doc):
    work = Doc.__new__(Doc)
    work.__dict__.update(doc.__dict__)
    work.lines = list(doc.lines)
    try:
        st, detail = _gear_apply(work)
    except PatchError as exc:
        return exc.status, [('outfit_require', exc.status, exc.detail)]
    doc.lines = work.lines
    return st, [('outfit_require', st, detail)]


def gear_check(doc, helper_dir=None, helper_ref=None, **_):
    out = []
    text = doc.text()
    n = text.count(HELPER_REQUIRE)
    ok = n == 1 and GEAR_CALL_RE.search(text) is not None and not _gear_matches(doc.lines)
    out.append(('outfit_require', ok, "callMate uses require('%s').projectSpawnGear and the inline loop is gone" % HELPER_REQUIRE if ok
                else '%d reference(s) to squad_equipment, call missing or inline loop still present' % n))
    for name in GEAR_NEEDS:
        out.append(('needs_' + name, _defined(text, name), '%s is still defined in squad.lua (the call passes it)' % name))
    if helper_dir is not None:
        import os
        hp = os.path.join(helper_dir, 'squad_equipment.lua')
        if not os.path.isfile(hp):
            out.append(('helper_file', False, 'squad_equipment.lua not found in %s (the require would fail at every call)' % helper_dir))
        else:
            with open(hp, 'rb') as fh:
                data = fh.read()
            good = b'projectSpawnGear' in data
            same = True
            if helper_ref and os.path.isfile(helper_ref):
                with open(helper_ref, 'rb') as fh:
                    same = fh.read() == data
            out.append(('helper_file', good and same,
                        'squad_equipment.lua present and defines projectSpawnGear' + ('' if same else ' BUT differs from the shipped copy') if good
                        else 'squad_equipment.lua present but has no projectSpawnGear'))
    return out


# ---------------------------------------------------------------- patch: pup_pet
# Squads' pet table (petByJob: DRG, SMN, BST) gets a Puppetmaster row. squadPetId then hands the pet id to SquadSpawnPet like any other row, and the
# engine patch "squad mates are party members" (tools/engine/geo_blu) builds the automaton from the mate's own record (core/server/sq_automaton.lua).
# The row is live only when that engine sets the global SQUAD_MATE_AUTOMATON (luautils::init): on any other engine the table has no PUP entry and
# Squads behaves exactly as before. squadPetId must also leave the id alone for a PUP (it would otherwise pick a jug pet by level, like a BST).
PUP_TAG = 'PUP_PET v1'
PUP_ROW_ANCHOR = re.compile(r'^(\s*)\[jobIds\.BST\]\s*=\s*\d+,')
PUP_ROW = re.compile(r"^\s*\[jobIds\.PUP\]\s*=\s*rawget\(_G, 'SQUAD_MATE_AUTOMATON'\) and (\d+) or nil,")
PUP_FIXED_RE = re.compile(r'^(\s*if fixed == nil or not petsData or job == jobIds\.DRG)( or job == jobIds\.PUP)?( then)\s*$')
PUP_FRAME_ID = 69     # PETID_HARLEQUINFRAME: the engine turns it into the frame of the mate's record


def _pup_table(lines):
    starts = [i for i, l in enumerate(lines) if re.match(r'^local petByJob\s*=\s*$', l)]
    if not starts:
        raise PatchError(MISSING, "'local petByJob =' not found")
    if len(starts) > 1:
        raise PatchError(AMBIG, "'local petByJob =' found %d times" % len(starts))
    s = starts[0]
    for e in range(s + 1, len(lines)):
        if re.match(r'^\}\s*$', lines[e]):
            return s, e
    raise PatchError(MISSING, 'closing brace of petByJob not found')


def _pup_fixed_lines(lines):
    return [i for i, l in enumerate(lines) if PUP_FIXED_RE.match(l)]


def _pup_apply(doc):
    s, e = _pup_table(doc.lines)
    rows = [i for i in range(s, e + 1) if PUP_ROW.match(doc.lines[i])]
    fixed = _pup_fixed_lines(doc.lines)
    if len(fixed) != 1:
        raise PatchError(MISSING if not fixed else AMBIG, "'if fixed == nil or not petsData or job == jobIds.DRG then' found %d times" % len(fixed))
    state = []
    if not rows:
        hits = [i for i in range(s, e + 1) if PUP_ROW_ANCHOR.match(doc.lines[i])]
        if not hits:
            raise PatchError(MISSING, "the '[jobIds.BST] = <id>,' row of petByJob not found")
        if len(hits) > 1:
            raise PatchError(AMBIG, "the '[jobIds.BST]' row of petByJob found %d times" % len(hits))
        i = hits[0]
        ind = PUP_ROW_ANCHOR.match(doc.lines[i]).group(1)
        doc.lines[i + 1:i + 1] = [
            ind + "-- %s: a Puppetmaster calls her automaton; live only on an engine that builds it from her own record (it sets SQUAD_MATE_AUTOMATON)" % PUP_TAG,
            ind + "[jobIds.PUP] = rawget(_G, 'SQUAD_MATE_AUTOMATON') and %d or nil," % PUP_FRAME_ID,
        ]
        state.append('row')
    elif len(rows) > 1:
        raise PatchError(AMBIG, "the PUP row of petByJob found %d times" % len(rows))
    j = _pup_fixed_lines(doc.lines)[0]
    m = PUP_FIXED_RE.match(doc.lines[j])
    if not m.group(2):
        doc.lines[j] = m.group(1) + ' or job == jobIds.PUP' + m.group(3)
        state.append('fixed id')
    if not state:
        return APPLIED, 'the PUP row and the fixed pet id are already in'
    return DONE, 'petByJob has a PUP row, squadPetId keeps its id (%s)' % ', '.join(state)


def pup_apply(doc):
    work = Doc.__new__(Doc)
    work.__dict__.update(doc.__dict__)
    work.lines = list(doc.lines)
    try:
        st, detail = _pup_apply(work)
    except PatchError as exc:
        return exc.status, [('pet_row', exc.status, exc.detail)]
    doc.lines = work.lines
    return st, [('pet_row', st, detail)]


def pup_check(doc, **_):
    out = []
    try:
        s, e = _pup_table(doc.lines)
        rows = [doc.lines[i] for i in range(s, e + 1) if PUP_ROW.match(doc.lines[i])]
    except PatchError as exc:
        return [('pet_row', False, exc.detail)]
    ok = len(rows) == 1
    out.append(('pet_row', ok, 'petByJob has one PUP row, behind SQUAD_MATE_AUTOMATON' if ok else 'petByJob has %d PUP row(s)' % len(rows)))
    fixed = _pup_fixed_lines(doc.lines)
    keeps = len(fixed) == 1 and PUP_FIXED_RE.match(doc.lines[fixed[0]]).group(2) is not None
    out.append(('fixed_id', keeps, 'squadPetId keeps the PUP pet id (no jug pick)' if keeps else 'squadPetId would pick a jug pet for a PUP'))
    out.append(('needs_jobIds_PUP', 'PUP' in text_of_jobids(doc), 'jobIds.PUP is defined in squad.lua'))
    return out


def text_of_jobids(doc):
    m = re.search(r'(?ms)^local jobIds\s*=\s*\{(.*?)^\}', doc.text())
    return re.findall(r'(\w+)\s*=', m.group(1)) if m else []


# ---------------------------------------------------------------- overlay: squads_clean (check only)
# The Squads clean overlay (tools/patches/squads-clean.patch, docs/SQUADS_CLEAN_AUDIT.md) is a unified diff applied with
# `git apply` / `patch -p1` from the game root and removed with squads-clean.revert.patch; it is not re-applied by anchor here.
# This only verifies that a squad.lua carries it whole. Not in DEFAULT: a file without the overlay is a valid install.
CLEAN_TAG = 'SQUADS_CLEAN v1'
CLEAN_POINTS = ('food', 'pet', 'sc_roles', 'camp_apply', 'camp_puller', 'camp_hold', 'ws_spawn', 'rest', 'resync',
                'sw_live', 'spawn_idle', 'strip_built')


def clean_check(doc, helper_dir=None, **_):
    out = []
    text = doc.text()
    defs = re.findall(r'(?m)^function squadMayAct\(', text)
    out.append(('gate_fn', len(defs) == 1, 'squadMayAct defined once (global)' if len(defs) == 1
                else 'squadMayAct defined %d time(s)' % len(defs)))
    clears = re.findall(r'(?m)^function squadClearActing\(', text)
    out.append(('clear_fn', len(clears) == 1, 'squadClearActing defined once (global)' if len(clears) == 1
                else 'squadClearActing defined %d time(s)' % len(clears)))
    tagged = [l for l in doc.lines if CLEAN_TAG in l]
    for point in CLEAN_POINTS:
        hit = any(re.search(r'%s %s\b' % (re.escape(CLEAN_TAG), point), l) for l in tagged)
        out.append(('point_' + point, hit, 'gate point %s present' % point if hit else 'gate point %s missing' % point))
    try:
        good = _reapply_check(doc, helper_dir)
    except PatchError:
        good = False
    out.append(('needs_reapply_gate', good, 'the Gambits seam reapply_gate is present (the overlay is built on top of it)' if good
                else 'the Gambits seam reapply_gate is missing: run apply_seam.py first, then apply the overlay'))
    return out


def clean_apply(doc):
    pts = clean_check(doc)
    if all(ok for _, ok, _ in pts):
        return APPLIED, [('overlay', APPLIED, 'SQUADS_CLEAN v1 present')]
    return MISSING, [('overlay', MISSING, 'apply tools/patches/squads-clean.patch with git apply -p1 from the game root (not by anchor)')]


PATCHES = {
    'gambits_seam': {'apply': seam_apply, 'check': seam_check,
                     'about': 'spawn hook + thief gate + team-tick gate + reapply gate + handshake GAMBITS_SEAM {version=1}'},
    'gear_loader': {'apply': gear_apply, 'check': gear_check,
                    'about': 'lazy require of squad_equipment.projectSpawnGear in callMate'},
    'pup_pet': {'apply': pup_apply, 'check': pup_check,
                'about': 'a Puppetmaster row in the pet table (opt in: needs the engine patch that builds the mate automaton)'},
    'squads_clean': {'apply': clean_apply, 'check': clean_check,
                     'about': 'check only: the SQUADS_CLEAN v1 overlay (squadMayAct gates), applied as a diff'},
}
DEFAULT = ('gambits_seam', 'gear_loader')


# ---------------------------------------------------------------- overlap warnings
def overlap_warnings(doc):
    """Upstream markers that suggest it grew something of ours or moved a seam. Warnings only."""
    # our own marker comments do not count, nor the SQUADS_CLEAN v1 overlay (its gate block and its tagged spawn_idle lines)
    kept, in_clean = [], False
    for l in doc.lines:
        if l.strip() == '-- %s begin (shared gate; global on purpose: squad.lua is at the 200-local limit)' % CLEAN_TAG:
            in_clean = True
        if not in_clean and 'GAMBITS_SEAM v' not in l and CLEAN_TAG not in l:
            kept.append(l)
        if in_clean and l.strip() == '-- %s end' % CLEAN_TAG:
            in_clean = False
    text = '\n'.join(kept)
    warns = []
    seam_present = {n: all(ok for _, ok, _ in PATCHES[n]['check'](doc)) for n in PATCHES if n == 'gambits_seam'}
    try:
        extra = 1 if _norules_applied(doc) else 0
    except PatchError:
        extra = 0
    expect = {
        'GAMBITS_OWN_': 1 + extra,       # the spawn hook (and its twin for a job without Squads rules)
        'GAMBITS_OWNED': 3 + extra,      # hook sets it, thief gate and team gate read it
        'GAMBITS_SEAM': 1,       # handshake
        'squad_equipment': 1,    # the gear require
        'projectSpawnGear': 1,
    }
    for token, ours in expect.items():
        have = text.count(token)
        patch_on = (seam_present.get('gambits_seam') if token.startswith('GAMBITS') else (have >= 1 and GEAR_CALL_RE.search(text) is not None))
        allowed = ours if patch_on else 0
        if have > allowed:
            warns.append("marker '%s' appears %d time(s), our patches account for %d: upstream may have added overlapping code" % (token, have, allowed))
    if re.search(r'(?m)^\s*function\s+squadRecallAll\b', text):
        warns.append("squadRecallAll is defined inside squad.lua (the old local patch, or upstream added one): Gambits should not use it, see seam_spec.md 'recall'")
    return warns


def apply_all(doc, names):
    """Apply the named patches. Returns [(patch, status, points)]; the doc is changed only by patches that succeeded."""
    results = []
    for n in names:
        st, pts = PATCHES[n]['apply'](doc)
        results.append((n, st, pts))
    return results
