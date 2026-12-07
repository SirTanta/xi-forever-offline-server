#!/usr/bin/env python3
r"""Verify the Gambits patch-set in a squad.lua. Read-only. The Squads tier's DIAGNOSE runs this after every upstream update.

  verify_patches.py SQUAD_LUA [--only gambits_seam,gear_loader] [--helper-dir DIR | --no-helper] [--parse] [--modules MODULES_DIR]

Prints PASS/FAIL per check and per patch, then WARN lines (upstream markers that suggest overlap; warnings never change the exit code).
Exit 0 only if every selected patch is intact; 1 otherwise (2 = cannot read the file).
--helper-dir: where squad_equipment.lua must sit (default: the folder of SQUAD_LUA; a gear_loader without it fails).
--parse: also load the file with lupa/LuaJIT (needs lupa; skipped with a note if absent).
--modules: also verify the guards (guards.py: squad_actions, squad_bard_walk, squad_rulesets, init.txt) in that server\modules folder.
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import patchset as P  # noqa: E402


def lua_parse(doc):
    try:
        from lupa import luajit21 as lj
    except Exception:
        try:
            from lupa import LuaRuntime as _R
            lj = type('X', (), {'LuaRuntime': _R})
        except Exception:
            return None, 'lupa not available, parse check skipped'
    rt = lj.LuaRuntime(unpack_returned_tuples=True)
    ok, err = rt.eval("function(src) local f, e = loadstring(src, '=squad.lua') if f then return true, '' end return false, e end")(doc.text())
    return bool(ok), str(err)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('squad_lua')
    ap.add_argument('--only', default=','.join(P.DEFAULT))
    ap.add_argument('--helper-dir')
    ap.add_argument('--no-helper', action='store_true')
    ap.add_argument('--parse', action='store_true')
    ap.add_argument('--modules', help='server/modules folder (holds init.txt): also verify the guards (guards.py)')
    a = ap.parse_args(argv)
    names = [n.strip() for n in a.only.split(',') if n.strip()]
    if any(n not in P.PATCHES for n in names):
        print('unknown patch in --only (known: %s)' % ', '.join(P.PATCHES), file=sys.stderr)
        return 2
    try:
        doc = P.Doc.load(a.squad_lua)
    except (OSError, P.PatchError, UnicodeDecodeError) as exc:
        print('FAIL cannot read %s: %s' % (a.squad_lua, exc))
        return 2
    helper_dir = None if a.no_helper else (a.helper_dir or os.path.dirname(os.path.abspath(a.squad_lua)))
    ref = os.path.join(HERE, 'files', 'squad_equipment.lua')

    all_ok = True
    for n in names:
        checks = P.PATCHES[n]['check'](doc, helper_dir=helper_dir, helper_ref=ref)
        for name, ok, detail in checks:
            print('%s  %s.%s  %s' % ('PASS' if ok else 'FAIL', n, name, detail))
        good = all(ok for _, ok, _ in checks)
        all_ok = all_ok and good
        print('%s  patch %s' % ('PASS' if good else 'FAIL', n))
    if a.parse:
        ok, err = lua_parse(doc)
        if ok is None:
            print('NOTE  %s' % err)
        else:
            print('%s  lua parse %s' % ('PASS' if ok else 'FAIL', err))
            all_ok = all_ok and ok
    if a.modules:
        import guards as G
        print('--- guards (%s anchors, %s) ---' % (G.UPSTREAM_TARGET, a.modules))
        all_ok = G.run(a.modules, 'verify') == 0 and all_ok
    for w in P.overlap_warnings(doc):
        print('WARN  %s' % w)
    print('RESULT %s' % ('PASS: patch-set intact' if all_ok else 'FAIL: patch-set broken or missing, run apply_seam.py then verify again'))
    return 0 if all_ok else 1


if __name__ == '__main__':
    sys.exit(main())
