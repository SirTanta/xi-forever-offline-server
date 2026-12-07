#!/usr/bin/env python3
"""Gambits guards for the Squads files that upstream ships plain (XI Forever Offline v0.1.55 and newer). Anchored, reversible, idempotent.

Why: upstream's own squad_actions.lua, squad_bard_walk.lua and squad_rulesets.lua do not know that Gambits can own a mate, and the
update replaces our local edits. Without these guards an owned mate freezes (Actions OFF is read from the SQUAD_SW_<id> switches that
Gambits itself writes), an owned Bard gets walked by Squads, and the Gambits editor's "off" for a Rule Set does not hand the mate to Gambits.
docs/release/UPSTREAM_ALIGNMENT.md, M2 to M5.

Steps (name, file):
  actions_gate       squad_actions.lua    isOff() is false for a mate Gambits owns or squadMayAct says no, and for a mate with a Rule Set
  bard_walk_gate     squad_bard_walk.lua  the walk condition also skips a Bard whose GAMBITS_OWN_<id> charvar is above 0
  ruleset_off        squad_rulesets.lua   `!squad ruleset <slot> off` also writes GAMBITS_OWN_<id> = 2 (Gambits owns her, no rules)
  init_gambits_squad init.txt             custom/lua/gambits_squad.lua off (GambitsRevamped replaced the old !gsq editor)
  init_squad_actions init.txt             custom/lua/squad_actions.lua off (one owner per mate); ACTIVATION ONLY: not part of the default apply, `--only init_squad_actions`
  init_gambits_own   init.txt             custom/lua/gambits_own.lua loads AFTER custom/lua/squad_bard_walk.lua

Each Lua step is an exact-text anchor that must match once; its replacement carries the tag `GAMBITS_GUARD v1 <name>`. States per step:
  applied   our tagged text is there          pending  the upstream text is there (apply writes the replacement)
  legacy    an older untagged local edit of the same guard is there (the installed v0.1.54 files): counts as in place, apply and revert leave it
  missing / ambiguous / conflict   the anchor is not (once) there, or the tag is there but edited: apply and revert refuse, nothing is written
Revert puts the exact upstream text back (inverse replacement, so unrelated edits survive). Pure stdlib.

  python -I apply_guards.py apply|verify|revert MODULES_DIR [--dry-run] [--only a,b]
MODULES_DIR is the folder that holds init.txt (<game>\\server\\modules); the Lua files are read from MODULES_DIR\\custom\\lua.
"""
import os
import re

TAG = 'GAMBITS_GUARD v1'
UPSTREAM_TARGET = 'v0.3.3'          # the upstream release the anchors were written and tested against (v0.1.54 installed files also pass, as legacy)
BACKUP_SUFFIX = '.pre-gambits-guards'

APPLIED = 'applied'
PENDING = 'pending'
LEGACY = 'legacy'
MISSING = 'anchor missing'
AMBIG = 'anchor ambiguous'
CONFLICT = 'conflict'
BAD = (MISSING, AMBIG, CONFLICT)

# ---------------------------------------------------------------- Lua steps
ACTIONS_ANCHOR = (
    "local function isOff(player, e)\n"
    "    return tonumber(player:getCharVar('SQUAD_SW_' .. e:getLocalVar('SQUAD_ID'))) == 1\n"
    "end\n"
)
ACTIONS_REPLACEMENT = (
    "local function isOff(player, e)\n"
    "    -- " + TAG + " actions_gate: a mate Gambits owns (charvar GAMBITS_OWN_<id> above 0, or squadMayAct says Squads may not act on her)\n"
    "    -- or a mate with a Rule Set selected is never stopped by the Squads switches: Gambits writes SQUAD_SW_<id> = 1 itself (all four off)\n"
    "    local id = e:getLocalVar('SQUAD_ID')\n"
    "    if (tonumber(player:getCharVar('GAMBITS_OWN_' .. id)) or 0) > 0 then\n"
    "        return false\n"
    "    end\n"
    "\n"
    "    local mayAct = rawget(_G, 'squadMayAct')\n"
    "    if mayAct ~= nil and not mayAct(e) then\n"
    "        return false\n"
    "    end\n"
    "\n"
    "    local ok, set = pcall(function()\n"
    "        local R = require('modules/custom/lua/squad_rulesets')\n"
    "        return R.selectedNum(player, id, e:getMainJob())\n"
    "    end)\n"
    "    if ok and tonumber(set) ~= nil and tonumber(set) > 0 then\n"
    "        return false\n"
    "    end\n"
    "\n"
    "    return tonumber(player:getCharVar('SQUAD_SW_' .. id)) == 1\n"
    "end\n"
)

BARD_ANCHOR = " or bard:getLocalVar('SQUAD_ACT_OFF') == 1 then\n"
BARD_REPLACEMENT = (
    " or bard:getLocalVar('SQUAD_ACT_OFF') == 1 or (tonumber(player:getCharVar('GAMBITS_OWN_' .. bard:getLocalVar('SQUAD_ID'))) or 0) > 0 then"
    " -- " + TAG + " bard_walk_gate\n"
)

RULESET_ANCHOR = (
    "        say(player, string.format('%s uses its %s job rules again. Call it again to apply (Apply now).', mate.name, jobName))\n"
)
RULESET_REPLACEMENT = (
    "        if (tonumber(player:getCharVar('GAMBITS_OWN_' .. mate.id)) or 0) > 0 then   -- " + TAG + " ruleset_off: only a mate Gambits already owns\n"
    "            player:setCharVar('GAMBITS_OWN_' .. mate.id, 2)   -- 2 = Gambits owns her, no rules: she does nothing (gambits_own.lua)\n"
    "            say(player, string.format('%s does nothing now: Gambits has no rules for her. Call her again to apply (Apply now).', mate.name))\n"
    "        else\n"
    "            local stockLine = string.format('%s uses its %s job rules again. Call it again to apply (Apply now).', mate.name, jobName)\n"
    "            say(player, stockLine)\n"
    "        end\n"
)

LUA_STEPS = [
    # (name, file, anchor, replacement, legacy regex: the untagged local edit of the installed v0.1.54 files, DOTALL)
    ('actions_gate', 'squad_actions.lua', ACTIONS_ANCHOR, ACTIONS_REPLACEMENT,
     r"local function isOff\(player, e\)(?:(?!\nend\n).)*?GAMBITS_OWN_(?:(?!\nend\n).)*?\nend\n"),
    ('bard_walk_gate', 'squad_bard_walk.lua', BARD_ANCHOR, BARD_REPLACEMENT,
     r"bard:getLocalVar\('SQUAD_ACT_OFF'\) == 1 or [^\n]*GAMBITS_OWN_[^\n]*\bthen\n"),
    ('ruleset_off', 'squad_rulesets.lua', RULESET_ANCHOR, RULESET_REPLACEMENT,
     r"choice == 'off'[^\n]*\n[^\n]*R\.select\(player, mate\.id, mate\.mjob, nil\)\n[^\n]*setCharVar\('GAMBITS_OWN_' \.\. mate\.id, 2\)"),
]
LUA_NAMES = [s[0] for s in LUA_STEPS]

# ---------------------------------------------------------------- init.txt steps
INIT_OFF_PREFIX = '# (off, Gambits Revamped guards v1) '
INIT_OWN_COMMENT = '# Gambits Revamped (guards v1): the engine loads after squad_bard_walk (it reads the Squads state those files set up)'
INIT_LINE_SQUAD = 'custom/lua/gambits_squad.lua'
INIT_LINE_ACTIONS = 'custom/lua/squad_actions.lua'
INIT_LINE_BARD = 'custom/lua/squad_bard_walk.lua'
INIT_LINE_OWN = 'custom/lua/gambits_own.lua'
INIT_LINE_HOT = 'custom/lua/squad_reload.lua'
INIT_STEPS = [
    ('init_gambits_squad', 'off', INIT_LINE_SQUAD),
    ('init_squad_actions', 'off', INIT_LINE_ACTIONS),
    ('init_gambits_own', 'after', INIT_LINE_OWN),
]
INIT_NAMES = [s[0] for s in INIT_STEPS]
ALL_NAMES = LUA_NAMES + INIT_NAMES
# Nothing of ours runs until Squads or Gambits is turned on (no-break gate finding 1): the init line that switches the dev team's Actions module off is NOT
# written when the guards are installed, only on activation (`apply_guards.py apply MODULES --only init_squad_actions`, a server restart takes it up).
# The Lua gate actions_gate already keeps Actions from freezing a mate Gambits owns, so the stock Actions OFF switch works for everybody until then.
ACTIVATION_NAMES = ['init_squad_actions']
DEFAULT_NAMES = [n for n in ALL_NAMES if n not in ACTIVATION_NAMES]


class GuardError(Exception):
    def __init__(self, status, detail):
        Exception.__init__(self, '%s: %s' % (status, detail))
        self.status = status
        self.detail = detail


# ---------------------------------------------------------------- text helpers
def _split_eol(raw):
    """(bom, text with LF only, eol). Mixed line endings are refused (never guess)."""
    bom = raw.startswith(b'\xef\xbb\xbf')
    text = (raw[3:] if bom else raw).decode('utf-8')
    crlf = text.count('\r\n')
    if crlf and crlf != text.count('\n'):
        raise GuardError(CONFLICT, 'mixed line endings (%d CRLF of %d lines); refusing to guess' % (crlf, text.count('\n')))
    return bom, text.replace('\r\n', '\n'), '\r\n' if crlf else '\n'


def _join(bom, text, eol):
    return (b'\xef\xbb\xbf' if bom else b'') + text.replace('\n', eol).encode('utf-8')


# ---------------------------------------------------------------- Lua step logic (on LF text)
def lua_state(text, step):
    name, _f, anchor, repl, legacy_re = step
    n_a, n_r = text.count(anchor), text.count(repl)
    if n_r > 1:
        return AMBIG, 'the %s text is there %d times' % (name, n_r)
    if n_r == 1:
        if n_a:
            return CONFLICT, 'both the upstream text and our %s text are there' % name
        return APPLIED, 'tagged %s text present' % name
    if n_a > 1:
        return AMBIG, 'the upstream anchor for %s matches %d times' % (name, n_a)
    if n_a == 1:
        return PENDING, 'upstream text present, %s not applied' % name
    if (TAG + ' ' + name) in text:
        return CONFLICT, 'the %s tag is there but the text around it was edited' % name
    if re.search(legacy_re, text, re.S):
        return LEGACY, 'an older untagged local edit of the same guard is in place (installed v0.1.54 file), counts as in place'
    return MISSING, 'neither the upstream anchor nor a known guard for %s is in the file' % name


def lua_apply(text, step):
    st, detail = lua_state(text, step)
    if st in BAD:
        raise GuardError(st, detail)
    if st in (APPLIED, LEGACY):
        return text, st, detail
    return text.replace(step[2], step[3], 1), 'written', 'inserted the %s guard' % step[0]


def lua_revert(text, step):
    st, detail = lua_state(text, step)
    if st in BAD:
        raise GuardError(st, detail)
    if st == PENDING:
        return text, PENDING, 'not applied, nothing to revert'
    if st == LEGACY:
        return text, LEGACY, 'older local edit, not written by this tool: left alone'
    return text.replace(step[3], step[2], 1), 'written', 'upstream text restored'


def lua_check(text, step):
    st, detail = lua_state(text, step)
    return st in (APPLIED, LEGACY), '%s: %s' % (st, detail)


# ---------------------------------------------------------------- init.txt step logic (on LF text, line based)
def _active(lines, path):
    return [i for i, l in enumerate(lines) if l.strip() == path]


def init_state(lines, step):
    name, kind, path = step
    act = _active(lines, path)
    marked = [i for i, l in enumerate(lines) if l.strip() == INIT_OFF_PREFIX + path]
    if kind == 'off':
        if len(act) > 1:
            return AMBIG, '%s is listed %d times' % (path, len(act))
        if act:
            return PENDING, '%s is on' % path
        if marked:
            return APPLIED, '%s switched off by this tool' % path
        return LEGACY, '%s is off or absent (commented out by hand)' % path
    # kind == 'after': gambits_own after squad_bard_walk
    bard = _active(lines, INIT_LINE_BARD)
    if not bard:
        return MISSING, '%s is not on in init.txt: gambits_own has nothing to load after' % INIT_LINE_BARD
    if len(bard) > 1:
        return AMBIG, '%s is listed %d times' % (INIT_LINE_BARD, len(bard))
    if len(act) > 1:
        return AMBIG, '%s is listed %d times' % (path, len(act))
    if not act:
        return PENDING, '%s is not in init.txt' % path
    if act[0] < bard[0]:
        return CONFLICT, '%s is listed BEFORE %s: move it below by hand (the tool never moves a line)' % (path, INIT_LINE_BARD)
    own_marked = act[0] > 0 and lines[act[0] - 1] == INIT_OWN_COMMENT
    return (APPLIED, 'added by this tool after %s' % INIT_LINE_BARD) if own_marked else (LEGACY, 'already after %s (placed by hand)' % INIT_LINE_BARD)


def init_apply(lines, step):
    st, detail = init_state(lines, step)
    if st in BAD:
        raise GuardError(st, detail)
    if st != PENDING:
        return lines, st, detail
    name, kind, path = step
    out = list(lines)
    if kind == 'off':
        i = _active(out, path)[0]
        out[i] = INIT_OFF_PREFIX + path
    else:
        # append only (docs/UPSTREAM_STRATEGY.md): the engine must load after squad_bard_walk, and the end of the file is after it, so
        # upstream's own lines keep their order and a reorder upstream can never collide with ours. The hot reload line stays last.
        j = len(out)
        while j > 0 and not out[j - 1].strip():
            j -= 1
        hot = _active(out, INIT_LINE_HOT)
        if hot and hot[-1] == j - 1:
            j -= 1
        out[j:j] = [INIT_OWN_COMMENT, path]
    return out, 'written', 'init.txt edited for %s' % name


def init_revert(lines, step):
    st, detail = init_state(lines, step)
    if st in BAD:
        raise GuardError(st, detail)
    name, kind, path = step
    if st == LEGACY:
        return lines, LEGACY, 'edited by hand, not written by this tool: left alone'
    if st == PENDING:
        return lines, PENDING, 'not applied, nothing to revert'
    out = list(lines)
    if kind == 'off':
        i = [k for k, l in enumerate(out) if l.strip() == INIT_OFF_PREFIX + path][0]
        out[i] = path
    else:
        i = _active(out, path)[0]
        del out[i - 1:i + 1]
    return out, 'written', 'init.txt line restored for %s' % name


def init_check(lines, step):
    st, detail = init_state(lines, step)
    return st in (APPLIED, LEGACY), '%s: %s' % (st, detail)


# ---------------------------------------------------------------- driver
def _read(path):
    with open(path, 'rb') as fh:
        return fh.read()


def run(modules, action, only=None, dry=False, out=print):
    """action: apply | verify | revert. Returns the exit code: 0 ok, 1 verify failed, 2 refused (nothing written)."""
    names = list(only) if only else list(ALL_NAMES if action == 'revert' else DEFAULT_NAMES)
    bad = [n for n in names if n not in ALL_NAMES]
    if bad:
        out('unknown step: %s (known: %s)' % (', '.join(bad), ', '.join(ALL_NAMES)))
        return 2
    lua_dir = os.path.join(modules, 'custom', 'lua')
    init_path = os.path.join(modules, 'init.txt')
    pending = {}      # path -> (bom, new text, eol, original raw)
    failed = refused = 0
    cache = {}

    def load(path):
        if path not in cache:
            raw = _read(path)
            bom, text, eol = _split_eol(raw)
            cache[path] = [bom, text, eol, raw]
        return cache[path]

    for name in names:
        is_init = name in INIT_NAMES
        step = next(s for s in (INIT_STEPS if is_init else LUA_STEPS) if s[0] == name)
        path = init_path if is_init else os.path.join(lua_dir, step[1])
        try:
            if not os.path.isfile(path):
                raise GuardError(MISSING, 'cannot find %s' % path)
            ent = load(path)
            if is_init:
                lines = ent[1].split('\n')
                if action == 'verify':
                    ok, detail = init_check(lines, step)
                    new, st = lines, None
                else:
                    new, st, detail = (init_apply if action == 'apply' else init_revert)(lines, step)
                    ent[1] = '\n'.join(new)
            else:
                if action == 'verify':
                    ok, detail = lua_check(ent[1], step)
                else:
                    ent[1], st, detail = (lua_apply if action == 'apply' else lua_revert)(ent[1], step)
        except GuardError as exc:
            if action == 'verify':
                out('FAIL  %-18s %s: %s' % (name, exc.status, exc.detail))
                failed += 1
            else:
                out('REFUSED  %-18s %s: %s' % (name, exc.status, exc.detail))
                refused += 1
            continue
        except (OSError, UnicodeDecodeError) as exc:
            out('REFUSED  %-18s cannot read %s: %s' % (name, path, exc))
            refused += 1
            continue
        if action == 'verify':
            out('%s  %-18s %s' % ('PASS' if ok else 'FAIL', name, detail))
            failed += 0 if ok else 1
        else:
            out('%-9s %-18s %s' % (st, name, detail))
    if action == 'verify':
        out('RESULT %s' % ('PASS: guards in place' if not failed else 'FAIL: %d guard(s) missing or broken, run apply_guards.py apply and verify again' % failed))
        return 1 if failed else 0
    if refused:
        out('REFUSED: %d step(s) could not be %s; nothing written.' % (refused, 'applied' if action == 'apply' else 'reverted'))
        return 2
    wrote = False
    for path, (bom, text, eol, raw) in cache.items():
        data = _join(bom, text, eol)
        if data == raw:
            continue
        wrote = True
        if dry:
            out('dry run: would change %s' % path)
            continue
        if action == 'apply' and not os.path.exists(path + BACKUP_SUFFIX):
            with open(path + BACKUP_SUFFIX, 'wb') as fh:
                fh.write(raw)
        with open(path, 'wb') as fh:
            fh.write(data)
        out('wrote %s%s' % (path, ' (backup %s)' % (path + BACKUP_SUFFIX) if action == 'apply' else ''))
    if not wrote:
        out('no change')
    return 0


def selftest():
    """Round trip every step on its own anchor text (what the release build gates on). Returns a list of problems, empty when fine."""
    problems = []
    for step in LUA_STEPS:
        name, _f, anchor, repl, legacy_re = step
        base = 'before\n' + anchor + 'after\n'
        if lua_state(base, step)[0] != PENDING:
            problems.append('%s: anchor not seen as pending' % name)
            continue
        done, _, _ = lua_apply(base, step)
        if lua_state(done, step)[0] != APPLIED or lua_apply(done, step)[0] != done:
            problems.append('%s: apply is not idempotent' % name)
        if lua_revert(done, step)[0] != base:
            problems.append('%s: revert is not exact' % name)
        if TAG + ' ' + name not in repl:
            problems.append('%s: replacement is not tagged' % name)
        if lua_state('before\nafter\n', step)[0] != MISSING:
            problems.append('%s: a file without the anchor is not reported missing' % name)
        if lua_state(base + base, step)[0] != AMBIG:
            problems.append('%s: a doubled anchor is not reported ambiguous' % name)
    base = ['# Squad mates', INIT_LINE_SQUAD, INIT_LINE_ACTIONS, INIT_LINE_BARD, 'custom/sql/squad.sql']
    cur = list(base)
    for step in INIT_STEPS:
        cur, st, _ = init_apply(cur, step)
        if st != 'written':
            problems.append('%s: apply wrote nothing on the upstream layout' % step[0])
    if any(init_state(cur, s)[0] != APPLIED for s in INIT_STEPS):
        problems.append('init steps are not all applied after apply')
    again = list(cur)
    for step in INIT_STEPS:
        again, _, _ = init_apply(again, step)
    if again != cur:
        problems.append('init apply is not idempotent')
    for step in reversed(INIT_STEPS):
        cur, _, _ = init_revert(cur, step)
    if cur != base:
        problems.append('init revert is not exact')
    return problems
