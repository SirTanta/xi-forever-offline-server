#!/usr/bin/env python3
"""Apply the Gambits patch-set to ANY squad.lua, by anchor text. Idempotent. Refuses (exit 2) on a missing/ambiguous anchor.

  apply_seam.py SQUAD_LUA --out OUT.lua            write the patched copy, leave the input alone
  apply_seam.py SQUAD_LUA --in-place               patch the file (first run keeps SQUAD_LUA.pre-gambits as a backup)
  apply_seam.py SQUAD_LUA --dry-run                report only
  --only gambits_seam,gear_loader                  choose patches (default: both)
  --partial                                        write what succeeded even if another patch was refused (default: write nothing)

Per patch it prints: applied | already applied | anchor missing | anchor ambiguous | conflict.
Exit: 0 all selected patches applied or already applied, 2 a patch was refused, 1 usage/io error.
Line endings and a UTF-8 BOM are preserved. Run verify_patches.py afterwards.
"""
import argparse
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import patchset as P  # noqa: E402


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('squad_lua')
    ap.add_argument('--out')
    ap.add_argument('--in-place', action='store_true')
    ap.add_argument('--dry-run', action='store_true')
    ap.add_argument('--only', default=','.join(P.DEFAULT))
    ap.add_argument('--partial', action='store_true')
    a = ap.parse_args(argv)
    names = [n.strip() for n in a.only.split(',') if n.strip()]
    bad = [n for n in names if n not in P.PATCHES]
    if bad:
        print('unknown patch: %s (known: %s)' % (', '.join(bad), ', '.join(P.PATCHES)), file=sys.stderr)
        return 1
    if not (a.out or a.in_place or a.dry_run):
        print('give --out FILE, --in-place or --dry-run', file=sys.stderr)
        return 1
    try:
        doc = P.Doc.load(a.squad_lua)
    except (OSError, P.PatchError, UnicodeDecodeError) as exc:
        print('cannot read %s: %s' % (a.squad_lua, exc), file=sys.stderr)
        return 1
    original = doc.to_bytes()

    refused = 0
    changed = False
    for n in names:
        try:
            st, points = P.PATCHES[n]['apply'](doc)
        except P.PatchError as exc:
            st, points = exc.status, [('-', exc.status, exc.detail)]
        print('%-13s %s' % (n, st.upper() if st in (P.MISSING, P.AMBIG, P.CONFLICT) else st))
        for pt, pst, det in points:
            print('    %-15s %-16s %s' % (pt, pst, det))
        if st in (P.MISSING, P.AMBIG, P.CONFLICT):
            refused += 1
        elif st == P.DONE:
            changed = True
    if refused and not a.partial:
        print('REFUSED: %d patch(es) could not be applied; nothing written.' % refused)
        return 2
    data = doc.to_bytes()
    if data == original:
        changed = False
    if a.dry_run:
        print('dry run: %s' % ('would change the file' if changed else 'no change'))
    elif a.in_place:
        if changed:
            bak = a.squad_lua + '.pre-gambits'
            if not os.path.exists(bak):
                shutil.copyfile(a.squad_lua, bak)
            with open(a.squad_lua, 'wb') as fh:
                fh.write(data)
            print('wrote %s (backup %s)' % (a.squad_lua, bak))
        else:
            print('no change: %s already carries the selected patches' % a.squad_lua)
    else:
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        with open(a.out, 'wb') as fh:
            fh.write(data)
        print('wrote %s (%s)' % (a.out, 'changed' if changed else 'identical to the input'))
    return 2 if refused else 0


if __name__ == '__main__':
    sys.exit(main())
