#!/usr/bin/env python3
"""Run modules/custom/tests/test_*.lua offline under lupa LuaJIT (the server's runtime). No server, no database.
usage: run_lua_tests.py REPO_ROOT [glob] [--lua-dir DIR]
REPO_ROOT holds modules/ scripts/ sql/. --lua-dir overrides modules/custom/lua (to run the same tests on another copy of squad.lua).
The arguments each test wants are read from its own usage line."""
import glob
import os
import re
import sys

from lupa import luajit21 as lj

SETUP = r"""
__buf = {}
io.write = function(...)
  local t = {...}
  for i = 1, select('#', ...) do __buf[#__buf + 1] = tostring(t[i]) end
end
print = function(...)
  local t = {...}
  for i = 1, select('#', ...) do __buf[#__buf + 1] = tostring(t[i]) .. ' ' end
  __buf[#__buf + 1] = '\n'
end
os.exit = function() error('__exit__') end
"""
LOADER = "function(src, name, args) local f, e = loadstring(src, '@' .. name); if not f then error(e) end; arg = args; arg[0] = name; return f(unpack(args)) end"


def args_for(src, root, lua_dir):
    usage = ' '.join(re.findall(r"usage: ([^']*)'", src)[:1])
    if 'server folder' in usage or 'server root' in usage:
        return [root]
    if not usage or 'test_squad_item_commands' in usage or '<sql>' in usage:
        return [lua_dir, root + '/scripts/globals/gambits.lua', root + '/scripts/enum/job_ability.lua', root + '/sql']
    out = []
    for tok in usage.split()[1:]:
        t = tok.strip('<>[]')
        if tok.startswith('<lua') or tok.startswith('<modules'):
            out.append(lua_dir)
        elif t == 'gambits.lua':
            out.append(root + '/scripts/globals/gambits.lua')
        elif t == 'job_ability.lua':
            out.append(root + '/scripts/enum/job_ability.lua')
        elif t == 'sql':
            out.append(root + '/sql')
        elif t.startswith('baseline'):
            break
    return out or [lua_dir]


def run_one(path, root, lua_dir):
    rt = lj.LuaRuntime(unpack_returned_tuples=True)
    rt.execute(SETUP)
    rt.execute("package.path = '{0}/?.lua;{1}/?.lua;' .. package.path".format(lua_dir, root))
    with open(path, encoding='utf-8') as fh:
        src = fh.read()
    args = rt.table_from(args_for(src, root, lua_dir))
    name = path.replace(os.sep, '/')
    try:
        rt.eval(LOADER)(src, name, args)
        res = 'ran'
    except lj.LuaError as exc:
        res = 'exit' if '__exit__' in str(exc) else 'ERR ' + str(exc).split('\n')[0][:110]
    text = ''.join(str(v) for v in rt.globals().__buf.values())
    lines = text.split('\n')
    fails = [x for x in lines if x.startswith('FAIL')]
    summ = [x for x in lines if re.search(r'\d+ passed|passed \d+', x)][-1:]
    return res, len(fails), (summ[0].strip() if summ else ''), fails[:3]


def main():
    root = os.path.abspath(sys.argv[1]).replace(os.sep, '/')
    rest = sys.argv[2:]
    lua_dir = root + '/modules/custom/lua'
    if '--lua-dir' in rest:
        i = rest.index('--lua-dir')
        lua_dir = os.path.abspath(rest[i + 1]).replace(os.sep, '/')
        del rest[i:i + 2]
    pat = rest[0] if rest else 'test_squad_*.lua'
    files = tot_pass = tot_fail = 0
    for f in sorted(glob.glob(root + '/modules/custom/tests/' + pat)):
        res, nf, summ, fl = run_one(f, root, lua_dir)
        m = re.search(r'(\d+) passed, (\d+) failed|passed (\d+), failed (\d+)', summ)
        if m:
            g = [int(x) for x in m.groups() if x is not None]
            tot_pass += g[0]
            tot_fail += g[1]
        files += 1
        print('{:<42} {:<5} fails={} {}'.format(os.path.basename(f), res[:100], nf, summ[:40]))
        for x in fl:
            print('       ', x[:150])
    print('TOTAL files={} passed={} failed={}'.format(files, tot_pass, tot_fail))


main()
